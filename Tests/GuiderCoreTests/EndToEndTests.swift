import XCTest
import simd
@testable import GuiderCore

/// Slices a real model with the installed PrusaSlicer. Skipped when it isn't installed.
/// Set GUIDER_E2E_OUT to a folder to keep the .gx files for inspection.
final class EndToEndTests: XCTestCase {
    func cube(_ size: Float) -> Mesh {
        let s = size
        let p: [SIMD3<Float>] = [
            SIMD3(0, 0, 0), SIMD3(s, 0, 0), SIMD3(s, s, 0), SIMD3(0, s, 0),
            SIMD3(0, 0, s), SIMD3(s, 0, s), SIMD3(s, s, s), SIMD3(0, s, s),
        ]
        let faces: [(Int, Int, Int)] = [
            (0, 2, 1), (0, 3, 2), (4, 5, 6), (4, 6, 7), (0, 1, 5), (0, 5, 4),
            (1, 2, 6), (1, 6, 5), (2, 3, 7), (2, 7, 6), (3, 0, 4), (3, 4, 7),
        ]
        return Mesh(vertices: faces.flatMap { [p[$0.0], p[$0.1], p[$0.2]] })
    }

    func slice(_ model: PlacedModel, _ settings: PrintSettings, name: String) async throws -> (SliceOutput, String) {
        guard let engine = Slicer.findEngine(userPath: nil) else { throw XCTSkip("PrusaSlicer not installed") }
        let out = try await Slicer.slice(mesh: model.placedMesh, settings: settings, thumbnailBMP: nil, engine: engine)
        if let dir = ProcessInfo.processInfo.environment["GUIDER_E2E_OUT"] {
            try out.gx.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".gx"))
        }
        let parsed = try XCTUnwrap(GXWriter.parseHeader(out.gx))
        return (out, String(decoding: parsed.gcode, as: UTF8.self))
    }

    func testEstimateMatchesTheFullSlice() async throws {
        guard let engine = Slicer.findEngine(userPath: nil) else { throw XCTSkip("PrusaSlicer not installed") }
        let m = PlacedModel(name: "cube", mesh: cube(20))
        let est = try await Slicer.estimate(mesh: m.placedMesh, settings: PrintSettings(), engine: engine)
        let (out, _) = try await slice(m, PrintSettings(), name: "cube-estimate")
        XCTAssertEqual(est.printSeconds, out.printSeconds)
        XCTAssertEqual(est.filamentMM, out.filamentMM, accuracy: 0.01)
        XCTAssertEqual(est.layerCount, out.layerCount)
        XCTAssertEqual(est.filamentGrams(density: 1.24), out.filamentGrams(density: 1.24), accuracy: 0.001)
    }

    func testCancellingAnEstimateStopsTheSlicer() async throws {
        guard let engine = Slicer.findEngine(userPath: nil) else { throw XCTSkip("PrusaSlicer not installed") }
        // Big enough to take several seconds to slice.
        var models = [PlacedModel]()
        for i in 0..<9 {
            var m = PlacedModel(name: "c\(i)", mesh: cube(60))
            m.position = SIMD2(Float(i % 3 - 1) * 80, Float(i / 3 - 1) * 75)
            models.append(m)
        }
        let mesh = PlateCheck.mergedMesh(models)
        let task = Task { try await Slicer.estimate(mesh: mesh, settings: PrintSettings(), engine: engine) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("finished despite being cancelled")
        } catch is CancellationError {
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "the slicer should stop promptly")
    }

    func testCubeOffCentre() async throws {
        var m = PlacedModel(name: "cube", mesh: cube(20))
        m.position = SIMD2(30, -40)
        let (out, gcode) = try await slice(m, PrintSettings(), name: "cube-pla")

        XCTAssertEqual(out.warnings, [])
        XCTAssertGreaterThan(out.printSeconds, 300)
        XCTAssertGreaterThan(out.filamentMM, 500)
        // 20 mm at 0.18 mm layers after a thicker first layer: about 110 layers.
        XCTAssertGreaterThan(out.layerCount, 100)

        let body = gcode.split(separator: "\n").filter { $0.hasPrefix("N") }
            .map { String($0.drop { $0 != " " }.dropFirst()) }
        XCTAssertEqual(Array(body.prefix(3)).dropFirst(), ["M140 S40 T0", "M104 S210 T0"])
        XCTAssertTrue(body[0].hasPrefix("M118 X"))
        XCTAssertEqual(body.suffix(7), ["M104 S0 T0", "M140 S0 T0", "G162 Z F1800", "G28 X Y", "M132 X Y A B", "M652", "G91", "M18"].suffix(7))

        // The preview's toolpath: one layer per layer change, walls and fill in place.
        XCTAssertEqual(out.toolpath.layers.count, out.layerCount)
        let kinds = Set(out.toolpath.layers.flatMap { $0.segments.map(\.kind) })
        XCTAssertTrue(kinds.isSuperset(of: [.outerWall, .innerWall, .infill, .topSurface, .skirt]), "\(kinds)")
        let walls = out.toolpath.layers[5].segments.filter { $0.kind == .outerWall }
        XCTAssertFalse(walls.isEmpty)
        for s in walls {
            XCTAssertEqual(s.to.x, 30, accuracy: 10.5)
            XCTAssertEqual(s.to.y, -40, accuracy: 10.5)
        }
        XCTAssertEqual(out.toolpath.layers.last!.z, 20, accuracy: 0.2)

        // Only commands the Guider II firmware knows.
        let allowed = FlashForgeGcode.passThrough
        let used = Set(body.map { String($0.split(separator: " ")[0]) })
        XCTAssertTrue(used.isSubset(of: allowed), "unexpected: \(used.subtracting(allowed))")

        // The cube spans X 20…40, Y −50…−30. Extrusion stays inside that plus the
        // skirt, which loops out to about 11 mm to reach its 100 mm minimum length.
        var x = 0.0, y = 0.0
        for line in body where line.hasPrefix("G1 ") && line.contains(" E") {
            for w in line.split(separator: " ") {
                if w.hasPrefix("X") { x = Double(w.dropFirst())! }
                if w.hasPrefix("Y") { y = Double(w.dropFirst())! }
            }
            if line.contains("X") || line.contains("Y") {
                XCTAssert((8...52).contains(x) && (-62 ... -18).contains(y), "extruding at \(x),\(y): \(line)")
            }
        }
        // No Z move faster than the Z axis allows.
        for line in body where line.hasPrefix("G1 Z") {
            XCTAssertTrue(line.hasSuffix("F420"), line)
        }
    }

    func testABSWithBrimAndSupports() async throws {
        var m = PlacedModel(name: "cube", mesh: cube(15))
        m.rotate(degrees: 45, axis: SIMD3(1, 0, 0))  // overhangs, so supports appear
        var s = PrintSettings()
        s.material = .abs
        s.adhesion = .brim
        s.supports = .everywhere
        s.quality = .fast
        let (out, gcode) = try await slice(m, s, name: "cube-abs")
        XCTAssertEqual(out.warnings, [])
        XCTAssertTrue(gcode.contains(" M140 S105 T0\n"))
        XCTAssertTrue(gcode.contains(" M104 S230 T0\n"))
        XCTAssertFalse(gcode.contains(" M106\n"), "ABS prints with the fan off")
    }

    func testTPU() async throws {
        var s = PrintSettings()
        s.material = .tpu
        let (out, gcode) = try await slice(PlacedModel(name: "cube", mesh: cube(15)), s, name: "cube-tpu")
        XCTAssertEqual(out.warnings, [])
        XCTAssertTrue(gcode.contains(" M140 S50 T0\n"))
        XCTAssertTrue(gcode.contains(" M104 S230 T0\n"))
        XCTAssertTrue(gcode.contains(" M106\n"), "TPU prints with the fan on")
        XCTAssertEqual(GXWriter.parseHeader(out.gx)?.header.materialCode, 4)
        // Nothing printed faster than 20 mm/s (F1200), where PLA goes faster; travel is 70 mm/s.
        XCTAssertEqual(maxPrintFeed(gcode), 1200)
        XCTAssertTrue(gcode.contains("F4200"))
        let (_, plaGcode) = try await slice(PlacedModel(name: "cube", mesh: cube(15)), PrintSettings(), name: "cube-pla15")
        XCTAssertGreaterThan(maxPrintFeed(plaGcode), 1200)
    }

    /// The fastest feed rate (mm/min) of any move that extrudes.
    func maxPrintFeed(_ gcode: String) -> Double {
        var f = 0.0, top = 0.0
        for line in gcode.split(separator: "\n") {
            let words = line.split(separator: " ").dropFirst()  // the N line number
            guard words.first == "G1" else { continue }
            if let fw = words.first(where: { $0.hasPrefix("F") }), let v = Double(fw.dropFirst()) { f = v }
            if words.contains(where: { $0.hasPrefix("E") }) && words.contains(where: { $0.hasPrefix("X") || $0.hasPrefix("Y") }) {
                top = max(top, f)
            }
        }
        return top
    }
}
