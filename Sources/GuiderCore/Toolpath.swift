import Foundation

/// The extrusion moves of a sliced print, layer by layer, for the preview.
/// Read from PrusaSlicer's G-code, which marks layers and feature types in comments.
public struct Toolpath: Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case outerWall, innerWall, infill, solidInfill, topSurface, bridge, support, skirt, other

        public var label: String {
            switch self {
            case .outerWall: return "Outer wall"
            case .innerWall: return "Inner wall"
            case .infill: return "Infill"
            case .solidInfill: return "Solid infill"
            case .topSurface: return "Top surface"
            case .bridge: return "Bridge"
            case .support: return "Support"
            case .skirt: return "Skirt, brim, raft"
            case .other: return "Other"
            }
        }

        init(prusaType t: Substring) {
            switch t {
            case "External perimeter", "Overhang perimeter": self = .outerWall
            case "Perimeter": self = .innerWall
            case "Internal infill": self = .infill
            case "Solid infill", "Gap fill", "Ironing": self = .solidInfill
            case "Top solid infill": self = .topSurface
            case "Bridge infill", "Internal bridge infill": self = .bridge
            case "Support material", "Support material interface": self = .support
            case "Skirt/Brim", "Skirt", "Brim": self = .skirt
            default: self = .other
            }
        }
    }

    public struct Segment: Sendable {
        public var from: SIMD2<Float>
        public var to: SIMD2<Float>
        public var width: Float
        public var kind: Kind
    }

    public struct Layer: Sendable {
        /// Top of the layer, mm above the bed.
        public var z: Float
        public var height: Float
        public var segments: [Segment]
    }

    public var layers: [Layer]

    public var segmentCount: Int { layers.reduce(0) { $0 + $1.segments.count } }

    public static func parse(_ gcode: String) -> Toolpath {
        var layers = [Layer]()
        var current = Layer(z: 0, height: 0.2, segments: [])
        var started = false
        var kind = Kind.other
        var width: Float = 0.45
        var x: Float = 0, y: Float = 0, z: Float = 0, e: Double = 0
        var relativeE = false

        func finishLayer() {
            if !current.segments.isEmpty { layers.append(current) }
        }

        for rawLine in gcode.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            guard let first = line.first else { continue }

            if first == ";" {
                if line.hasPrefix(";LAYER_CHANGE") {
                    if started { finishLayer() }
                    started = true
                    current = Layer(z: z, height: current.height, segments: [])
                } else if line.hasPrefix(";Z:"), let v = Float(line.dropFirst(3)) {
                    current.z = v
                } else if line.hasPrefix(";HEIGHT:"), let v = Float(line.dropFirst(8)) {
                    current.height = v
                } else if line.hasPrefix(";WIDTH:"), let v = Float(line.dropFirst(7)) {
                    width = v
                } else if line.hasPrefix(";TYPE:") {
                    kind = Kind(prusaType: line.dropFirst(6))
                }
                continue
            }

            let code = line.prefix { $0 != ";" }
            var words = code.split(separator: " ").makeIterator()
            guard let cmd = words.next() else { continue }
            switch cmd {
            case "M82": relativeE = false
            case "M83": relativeE = true
            case "G92":
                while let w = words.next() {
                    if w.first == "E", let v = Double(w.dropFirst()) { e = v }
                }
            case "G0", "G1":
                var nx = x, ny = y, ne: Double?
                while let w = words.next() {
                    guard let axis = w.first else { continue }
                    let rest = w.dropFirst()
                    switch axis {
                    case "X": nx = Float(rest) ?? nx
                    case "Y": ny = Float(rest) ?? ny
                    case "Z": z = Float(rest) ?? z
                    case "E": ne = Double(rest)
                    default: break
                    }
                }
                let moved = nx != x || ny != y
                if let ne {
                    let extruded = relativeE ? ne : ne - e
                    e = relativeE ? e + ne : ne
                    if moved && extruded > 1e-6 && started {
                        current.segments.append(Segment(from: SIMD2(x, y), to: SIMD2(nx, ny), width: width, kind: kind))
                    }
                }
                x = nx
                y = ny
            default:
                break
            }
        }
        finishLayer()
        return Toolpath(layers: layers)
    }
}
