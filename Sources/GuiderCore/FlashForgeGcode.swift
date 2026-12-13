import Foundation

/// Converts PrusaSlicer's Marlin-flavoured G-code into the dialect FlashPrint
/// writes for the Guider II, and gathers the numbers the .gx header needs.
public enum FlashForgeGcode {
    public struct Result: Sendable {
        public var gcode: String
        public var printSeconds: Int
        public var filamentMM: Double
        public var layerCount: Int
        /// Commands that had no FlashForge equivalent and were left out, with counts.
        public var dropped: [String: Int]
    }

    public enum ConversionError: LocalizedError {
        case relativeExtrusion
        case noMoves

        public var errorDescription: String? {
            switch self {
            case .relativeExtrusion: return "The slicer produced relative extrusion (M83), which the Guider II firmware doesn't use."
            case .noMoves: return "The slicer produced no print moves."
            }
        }
    }

    /// Commands the Guider II's firmware accepts, as seen in FlashPrint's output.
    static let passThrough: Set<String> = [
        "G1", "G28", "G90", "G91", "G92", "G161", "G162",
        "M6", "M7", "M18", "M104", "M106", "M107", "M108", "M118", "M132", "M140", "M651", "M652",
    ]

    public static func convert(_ input: String) throws -> Result {
        var out = [String]()
        out.reserveCapacity(input.count / 20)
        var dropped = [String: Int]()
        var currentF: String?
        var restoreF = false
        var maxAbsX = 0.0, maxAbsY = 0.0, maxZ = 0.0, maxE = 0.0
        var x = 0.0, y = 0.0, z = 0.0, e = 0.0, eBase = 0.0
        var sawMove = false
        var layers = 0
        var seconds = 0

        for rawLine in input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix(";") {
                if line.hasPrefix(";LAYER_CHANGE") { layers += 1 }
                if let t = parseEstimate(line) { seconds = t }
                continue
            }
            let code = String(line.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces)
            var words = code.split(separator: " ").map(String.init)
            guard var cmd = words.first?.uppercased() else { continue }
            if cmd == "G0" { cmd = "G1"; words[0] = "G1" }

            switch cmd {
            case "M83":
                throw ConversionError.relativeExtrusion
            case "M109", "M190":
                // Set-and-wait becomes set, then FlashForge's wait (M6 extruder, M7 bed).
                let s = words.first { $0.hasPrefix("S") || $0.hasPrefix("R") }.map { "S" + $0.dropFirst() } ?? "S0"
                if cmd == "M109" {
                    out.append("M104 \(s) T0")
                    out.append("M6 T0")
                } else {
                    out.append("M140 \(s) T0")
                    out.append("M7 T0")
                }
                continue
            case "M104", "M140":
                if !words.contains(where: { $0.hasPrefix("T") }) { words.append("T0") }
                out.append(words.joined(separator: " "))
                continue
            case "M106":
                // The Guider II fan is on/off; FlashPrint never sends a speed.
                let speed = words.first { $0.hasPrefix("S") }.flatMap { Double($0.dropFirst()) } ?? 255
                out.append(speed > 0 ? "M106" : "M107")
                continue
            case "M84":
                out.append("M18")
                continue
            case "G92":
                if let ev = words.first(where: { $0.hasPrefix("E") }).flatMap({ Double($0.dropFirst()) }) {
                    eBase += e - ev
                    e = ev
                }
                out.append(words.joined(separator: " "))
                continue
            case "G1":
                break
            default:
                if passThrough.contains(cmd) {
                    out.append(words.joined(separator: " "))
                } else {
                    dropped[cmd, default: 0] += 1
                }
                continue
            }

            // G1: track position and keep Z moves within the Z axis's speed limit.
            var hasXY = false, hasE = false, zWord: String?, fWord: String?
            var rest = [String]()
            for w in words.dropFirst() {
                guard let axis = w.first?.uppercased(), let v = Double(w.dropFirst()) else { continue }
                switch axis {
                case "X": x = v; hasXY = true; rest.append(w)
                case "Y": y = v; hasXY = true; rest.append(w)
                case "Z": z = v; zWord = w
                case "E": e = v; hasE = true; rest.append(w)
                case "F": fWord = w
                default: rest.append(w)
                }
            }
            if let f = fWord { currentF = f; }
            if let zw = zWord {
                out.append("G1 \(zw) F\(Int(GuiderII.maxZFeed))")
                restoreF = true
                if !hasXY && !hasE { continue }
            }
            if hasXY || hasE {
                if hasXY { sawMove = true }
                if hasE {
                    maxE = max(maxE, eBase + e)
                    if hasXY {
                        // Extents of the printed part only, not travel or the start-up lift.
                        maxAbsX = max(maxAbsX, abs(x))
                        maxAbsY = max(maxAbsY, abs(y))
                        maxZ = max(maxZ, z)
                    }
                }
                var line = "G1 " + rest.joined(separator: " ")
                if let f = fWord ?? (restoreF ? currentF : nil) { line += " " + f }
                restoreF = false
                out.append(line)
            } else if let f = fWord {
                out.append("G1 \(f)")
                restoreF = false
            }
        }

        guard sawMove else { throw ConversionError.noMoves }

        // FlashPrint's M118 carries the print's extents; fill in the placeholder.
        if let i = out.firstIndex(where: { $0.hasPrefix("M118") }) {
            out[i] = String(format: "M118 X%.2f Y%.2f Z%.2f T0", maxAbsX, maxAbsY, maxZ)
        }

        var numbered = ";generated by GuiderSlicer\n;machine_type: Guider II\n;layer_total_count: \(layers)\n"
        for (n, l) in out.enumerated() {
            numbered += "N\(n + 1) \(l)\n"
        }
        return Result(gcode: numbered, printSeconds: seconds, filamentMM: maxE, layerCount: layers, dropped: dropped)
    }

    /// Parses PrusaSlicer's "; estimated printing time (normal mode) = 1d 2h 3m 4s".
    static func parseEstimate(_ line: String) -> Int? {
        guard line.contains("estimated printing time (normal mode)"), let eq = line.firstIndex(of: "=") else { return nil }
        var total = 0
        for part in line[line.index(after: eq)...].split(separator: " ") {
            guard let unit = part.last, let n = Int(part.dropLast()) else { continue }
            switch unit {
            case "d": total += n * 86400
            case "h": total += n * 3600
            case "m": total += n * 60
            case "s": total += n
            default: break
            }
        }
        return total
    }
}
