import Foundation
import simd

/// One model on the bed. Its mesh is stored centred on the origin; the
/// placement is rotation, then uniform scale, then a move to (x, y) with the
/// lowest point resting on the bed.
public struct PlacedModel: Identifiable, Sendable {
    public let id = UUID()
    public var name: String
    public let source: Mesh
    public var rotation: simd_quatf = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
    public var scale: Float = 1
    public var position: SIMD2<Float> = .zero

    public init(name: String, mesh: Mesh) {
        self.name = name
        let c = mesh.bounds.center
        self.source = mesh.transformed(by: Self.translation(-c))
    }

    /// Rotation and scale only, before dropping to the bed.
    var orientMatrix: simd_float4x4 {
        simd_float4x4(rotation) * simd_float4x4(diagonal: SIMD4(scale, scale, scale, 1))
    }

    /// Full transform into Guider II bed coordinates (origin at bed centre, Z up).
    public var matrix: simd_float4x4 {
        let oriented = source.transformed(by: orientMatrix).bounds
        let c = oriented.center
        return Self.translation(SIMD3(position.x - c.x, position.y - c.y, -oriented.min.z)) * orientMatrix
    }

    public var placedMesh: Mesh { source.transformed(by: matrix) }
    public var placedBounds: BoundingBox { placedMesh.bounds }

    /// A new model (its own id) with the same shape, name, rotation, scale and position.
    public func duplicated() -> PlacedModel {
        var copy = PlacedModel(name: name, mesh: source)
        copy.rotation = rotation
        copy.scale = scale
        copy.position = position
        return copy
    }

    public mutating func rotate(degrees: Float, axis: SIMD3<Float>) {
        rotation = (simd_quatf(angle: degrees * .pi / 180, axis: simd_normalize(axis)) * rotation).normalized
    }

    /// Turns the model so the face with outward normal `worldNormal` (in bed
    /// coordinates) rests on the bed.
    public mutating func layFlat(worldNormal: SIMD3<Float>) {
        let n = simd_normalize(worldNormal)
        let down = SIMD3<Float>(0, 0, -1)
        let d = simd_dot(n, down)
        if d > 0.9999 { return }
        let q: simd_quatf = d < -0.9999
            ? simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
            : simd_quatf(from: n, to: down)
        rotation = (q * rotation).normalized
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }
}

public enum PlateCheck {
    /// The name a plate's .gx file gets, without the extension: the model's
    /// name for one model, "Belt x4" for copies of one model, and "Belt +2"
    /// when other models share the bed (the first model's name, plus how many
    /// others).
    public static func fileName(_ models: [PlacedModel]) -> String {
        guard let first = models.first?.name else { return "Plate" }
        if models.count == 1 { return first }
        if models.allSatisfy({ $0.name == first }) { return "\(first) x\(models.count)" }
        return "\(first) +\(models.count - 1)"
    }

    /// A model's outline on the bed, as a rectangle.
    public struct Footprint: Sendable {
        public var min: SIMD2<Float>
        public var max: SIMD2<Float>
        public var size: SIMD2<Float> { max - min }

        public init(_ m: PlacedModel) {
            let b = m.placedBounds
            min = SIMD2(b.min.x, b.min.y)
            max = SIMD2(b.max.x, b.max.y)
        }

        public init(centre: SIMD2<Float>, size: SIMD2<Float>) {
            min = centre - size / 2
            max = centre + size / 2
        }
    }

    /// The free position nearest `near` for a model of `model`'s footprint: on
    /// the bed and at least `gap` mm from every model in `others` (footprints
    /// compared as rectangles). Searches the whole bed in 1 mm steps; nil when
    /// the bed has no room. Ties go to the right, then behind.
    public static func freeSpot(for model: PlacedModel, near: SIMD2<Float>, among others: [PlacedModel],
                                gap: Float = 5) -> SIMD2<Float>? {
        freeSpot(size: Footprint(model).size, near: near, taken: others.map(Footprint.init), gap: gap)
    }

    /// The same, for a footprint `size` among outlines worked out already.
    ///
    /// The nearest free point is `near` itself or lies on the edge of the free
    /// area, which runs along the bed's edges and the gap-widened outlines. So
    /// only spots lined up with one of those edges, or with `near`, need testing.
    public static func freeSpot(size: SIMD2<Float>, near: SIMD2<Float>, taken: [Footprint],
                                gap: Float = 5) -> SIMD2<Float>? {
        let half = size / 2
        let halfBed = SIMD2(GuiderII.bedWidth, GuiderII.bedDepth) / 2
        let lo = -halfBed + half, hi = halfBed - half
        guard lo.x <= hi.x, lo.y <= hi.y else { return nil }
        // Outlines grown by the gap and by half this model, so a centre is free when it's outside them all.
        let blocked = taken.map { (lo: $0.min - gap - half, hi: $0.max + gap + half) }
        let slack: Float = 1e-3
        func isFree(_ p: SIMD2<Float>) -> Bool {
            blocked.allSatisfy { p.x <= $0.lo.x + slack || p.x >= $0.hi.x - slack || p.y <= $0.lo.y + slack || p.y >= $0.hi.y - slack }
        }
        func lines(_ k: Int) -> [Float] {
            var v = [lo[k], hi[k], Swift.min(Swift.max(near[k], lo[k]), hi[k])]
            for b in blocked { v += [b.lo[k], b.hi[k]] }
            return Array(Set(v.filter { $0 >= lo[k] - slack && $0 <= hi[k] + slack }))
        }
        let xs = lines(0), ys = lines(1)
        var best: (d: Float, p: SIMD2<Float>)?
        for x in xs {
            for y in ys {
                let p = SIMD2(Swift.min(Swift.max(x, lo.x), hi.x), Swift.min(Swift.max(y, lo.y), hi.y))
                let d = simd_length_squared(p - near)
                if let b = best {
                    // Nearer wins; on a tie, further right, then further back.
                    let tie = abs(d - b.d) < slack
                    guard (d < b.d && !tie) || (tie && (p.x > b.p.x + slack || (abs(p.x - b.p.x) <= slack && p.y > b.p.y))) else { continue }
                }
                if isFree(p) { best = (d, p) }
            }
        }
        return best?.p
    }

    /// Lays the models out on the bed: largest footprint first, each in the free
    /// spot nearest the front-left corner (turned 90° if that's the only way it
    /// fits), which keeps the leftover space in one piece; then the group is centred.
    /// Models that can't fit are left to the right of the bed and counted in
    /// `unplaced`. Order and ids are kept.
    public static func arrange(_ models: [PlacedModel], gap: Float = 5) -> (models: [PlacedModel], unplaced: Int) {
        // Each outline once: turning 90° about Z just swaps its width and depth.
        let sizes = models.map { Footprint($0).size }
        let order = models.indices.sorted { sizes[$0].x * sizes[$0].y > sizes[$1].x * sizes[$1].y }
        var out = models
        var taken = [Footprint]()
        var unplaced = [Int]()
        let corner = -SIMD2(GuiderII.bedWidth, GuiderII.bedDepth) / 2
        for i in order {
            let size = sizes[i], turned = SIMD2(size.y, size.x)
            if let spot = freeSpot(size: size, near: corner, taken: taken, gap: gap) {
                out[i].position = spot
                taken.append(Footprint(centre: spot, size: size))
            } else if let spot = freeSpot(size: turned, near: corner, taken: taken, gap: gap) {
                out[i].rotate(degrees: 90, axis: SIMD3(0, 0, 1))
                out[i].position = spot
                taken.append(Footprint(centre: spot, size: turned))
            } else {
                unplaced.append(i)
            }
        }
        // Centre the group, moving whole millimetres towards the centre so nothing crosses an edge.
        if let first = taken.first {
            let lo = taken.reduce(first.min) { simd_min($0, $1.min) }
            let hi = taken.reduce(first.max) { simd_max($0, $1.max) }
            let mid = (lo + hi) / 2
            let shift = SIMD2(-mid.x.rounded(.towardZero), -mid.y.rounded(.towardZero))
            for i in out.indices where !unplaced.contains(i) { out[i].position += shift }
        }
        // Anything that didn't fit goes in a row to the right of the bed, where it shows red.
        var x = GuiderII.bedWidth / 2 + gap
        for i in unplaced {
            out[i].position = SIMD2(x + sizes[i].x / 2, 0)
            x += sizes[i].x + gap
        }
        return (out, unplaced.count)
    }

    public static func problems(_ models: [PlacedModel]) -> [String] {
        models.flatMap(problems)
    }

    public static func problems(_ m: PlacedModel) -> [String] {
        var out = [String]()
        let hx = GuiderII.bedWidth / 2, hy = GuiderII.bedDepth / 2
        let b = m.placedBounds
        if b.min.x < -hx - 0.01 || b.max.x > hx + 0.01 || b.min.y < -hy - 0.01 || b.max.y > hy + 0.01 {
            out.append("\(m.name) hangs over the edge of the bed.")
        }
        if b.max.z > GuiderII.maxHeight + 0.01 {
            out.append("\(m.name) is taller than the printer's 300 mm.")
        }
        return out
    }

    public static func mergedMesh(_ models: [PlacedModel]) -> Mesh {
        Mesh.merged(models.map(\.placedMesh))
    }
}
