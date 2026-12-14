import Foundation

public enum SlicerError: LocalizedError {
    case engineNotFound
    case engineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .engineNotFound:
            return "PrusaSlicer isn't installed. GuiderSlicer uses it to slice: install it from prusa3d.com or with “brew install --cask prusaslicer”."
        case .engineFailed(let log):
            return "Slicing failed:\n\(log)"
        }
    }
}

public struct SliceOutput: Sendable {
    public var gx: Data
    public var printSeconds: Int
    public var filamentMM: Double
    public var layerCount: Int
    public var warnings: [String]
    /// The extrusion moves, for the layer preview.
    public var toolpath: Toolpath

    /// Filament weight in grams for a 1.75 mm filament.
    public func filamentGrams(density: Double) -> Double {
        let r = 0.175 / 2  // cm
        return Double.pi * r * r * (filamentMM / 10) * density
    }
}

/// Runs PrusaSlicer's command line on a mesh already placed in Guider II bed
/// coordinates, then converts its output to a .gx file.
public enum Slicer {
    public static let enginePathKey = "PrusaSlicerPath"

    public static func findEngine(userPath: String? = UserDefaults.standard.string(forKey: enginePathKey)) -> URL? {
        var candidates = [String]()
        if let userPath, !userPath.isEmpty { candidates.append(userPath) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates += [
            "/Applications/PrusaSlicer.app/Contents/MacOS/PrusaSlicer",
            "\(home)/Applications/PrusaSlicer.app/Contents/MacOS/PrusaSlicer",
            "/opt/homebrew/bin/prusa-slicer",
            "/usr/local/bin/prusa-slicer",
        ]
        for c in candidates {
            var path = c
            if path.hasSuffix(".app") { path += "/Contents/MacOS/PrusaSlicer" }
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// How long a plate will take and how much filament it needs, from a
    /// slice that is thrown away. Cancelling the task stops the slicer.
    public struct Estimate: Sendable, Equatable {
        public var printSeconds: Int
        public var filamentMM: Double
        public var layerCount: Int

        public init(printSeconds: Int, filamentMM: Double, layerCount: Int) {
            self.printSeconds = printSeconds
            self.filamentMM = filamentMM
            self.layerCount = layerCount
        }

        public func filamentGrams(density: Double) -> Double {
            let r = 1.75 / 20  // cm
            return Double.pi * r * r * (filamentMM / 10) * density
        }
    }

    public static func estimate(mesh: Mesh, settings: PrintSettings, engine: URL? = nil) async throws -> Estimate {
        let raw = try await gcode(mesh: mesh, settings: settings, engine: engine)
        try Task.checkCancellation()
        let converted = try FlashForgeGcode.convert(raw)
        return Estimate(printSeconds: converted.printSeconds, filamentMM: converted.filamentMM, layerCount: converted.layerCount)
    }

    public static func slice(mesh: Mesh, settings: PrintSettings, thumbnailBMP: Data?, engine: URL? = nil) async throws -> SliceOutput {
        let raw = try await gcode(mesh: mesh, settings: settings, engine: engine)
        let converted = try FlashForgeGcode.convert(raw)
        var warnings = [String]()
        let unexpected = converted.dropped.keys.filter { !expectedDrops.contains($0) }.sorted()
        if !unexpected.isEmpty {
            warnings.append("Left out commands the Guider II doesn't use: \(unexpected.joined(separator: ", "))")
        }

        let header = GXWriter.Header(settings: settings, printSeconds: converted.printSeconds, filamentMM: converted.filamentMM)
        let gx = GXWriter.data(header: header, thumbnailBMP: thumbnailBMP ?? BMP.blankThumbnail(), gcode: converted.gcode)
        return SliceOutput(gx: gx, printSeconds: converted.printSeconds, filamentMM: converted.filamentMM,
                           layerCount: converted.layerCount, warnings: warnings, toolpath: Toolpath.parse(raw))
    }

    /// PrusaSlicer's G-code for the mesh.
    static func gcode(mesh: Mesh, settings: PrintSettings, engine: URL?) async throws -> String {
        guard let engine = engine ?? findEngine() else { throw SlicerError.engineNotFound }

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("guider-slice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let stl = work.appendingPathComponent("model.stl")
        let ini = work.appendingPathComponent("guider2.ini")
        let gcodeURL = work.appendingPathComponent("model.gcode")
        try STLWriter.write(mesh, to: stl)
        try GuiderProfile.ini(for: settings).write(to: ini, atomically: true, encoding: .utf8)

        let log = try await run(engine, arguments: [
            "--export-gcode", "--load", ini.path, "--dont-arrange", "--output", gcodeURL.path, stl.path,
        ])

        guard let raw = try? String(contentsOf: gcodeURL, encoding: .utf8) else {
            throw SlicerError.engineFailed(log.isEmpty ? "PrusaSlicer wrote no G-code." : log)
        }
        return raw
    }

    /// Marlin set-up commands PrusaSlicer always writes, which FlashForge firmware doesn't need.
    static let expectedDrops: Set<String> = ["M82", "G21", "M73", "M201", "M203", "M204", "M205", "M900", "M486", "M117"]

    /// Runs the engine. Cancelling the calling task terminates it and throws CancellationError.
    static func run(_ exe: URL, arguments: [String]) async throws -> String {
        let p = Process()
        p.executableURL = exe
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let box = ProcessBox(p)
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    // Drain the pipe as output arrives so a chatty engine can't block on a full buffer.
                    let buffer = OutputBuffer()
                    pipe.fileHandleForReading.readabilityHandler = { h in buffer.append(h.availableData) }
                    p.terminationHandler = { proc in
                        pipe.fileHandleForReading.readabilityHandler = nil
                        buffer.append(pipe.fileHandleForReading.readDataToEndOfFile())
                        let out = buffer.text
                        if proc.terminationStatus == 0 {
                            cont.resume(returning: out)
                        } else {
                            cont.resume(throwing: SlicerError.engineFailed(out.trimmingCharacters(in: .whitespacesAndNewlines)))
                        }
                    }
                    do { try box.start() } catch { cont.resume(throwing: error) }
                }
            } onCancel: {
                box.cancel()
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
}

/// Lets a cancellation handler on another thread stop a process, including
/// one that hasn't started yet.
private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var cancelled = false

    init(_ p: Process) { process = p }

    func start() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        try process.run()
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if process.isRunning { process.terminate() }
    }
}

private final class OutputBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ d: Data) {
        lock.lock(); data.append(d); lock.unlock()
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
