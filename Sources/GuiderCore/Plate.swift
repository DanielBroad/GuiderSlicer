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
    /// The free position nearest `near` for a model of `model`'s footprint: on
    /// the bed and at least `gap` mm from every model in `others` (footprints
    /// compared as rectangles). Searches the whole bed in 1 mm steps; nil when
    /// the bed has no room. Ties go to the right, then behind.
    public static func freeSpot(for model: PlacedModel, near: SIMD2<Float>, among others: [PlacedModel],
                                gap: Float = 5) -> SIMD2<Float>? {
        let b = model.placedBounds
        let half = SIMD2(b.size.x, b.size.y) / 2
        let halfBed = SIMD2(GuiderII.bedWidth, GuiderII.bedDepth) / 2
        let lo = -halfBed + half, hi = halfBed - half
        guard lo.x <= hi.x, lo.y <= hi.y else { return nil }
        // Footprints grown by the gap, so a spot is free when its own rectangle misses them all.
        let taken = others.map { o -> (SIMD2<Float>, SIMD2<Float>) in
            let ob = o.placedBounds
            return (SIMD2(ob.min.x, ob.min.y) - gap, SIMD2(ob.max.x, ob.max.y) + gap)
        }
        func isFree(_ p: SIMD2<Float>) -> Bool {
            let a = p - half, z = p + half
            return taken.allSatisfy { z.x <= $0.0.x || a.x >= $0.1.x || z.y <= $0.0.y || a.y >= $0.1.y }
        }
        // Whole-millimetre offsets from `near`, clamped to where the model fits on the bed.
        let start = SIMD2(near.x.rounded(), near.y.rounded())
        var candidates = [(d: Float, p: SIMD2<Float>)]()
        let xs = Int((lo.x - start.x).rounded(.up))...Int((hi.x - start.x).rounded(.down))
        let ys = Int((lo.y - start.y).rounded(.up))...Int((hi.y - start.y).rounded(.down))
        guard !xs.isEmpty, !ys.isEmpty else { return nil }
        candidates.reserveCapacity(xs.count * ys.count)
        for dx in xs {
            for dy in ys {
                let o = SIMD2(Float(dx), Float(dy))
                candidates.append((simd_length_squared(o), start + o))
            }
        }
        candidates.sort { a, b in
            a.d != b.d ? a.d < b.d : (a.p.x != b.p.x ? a.p.x > b.p.x : a.p.y > b.p.y)
        }
        return candidates.first { isFree($0.p) }?.p
    }

    /// Problems that stop a model printing on the Guider II, or an empty list.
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
