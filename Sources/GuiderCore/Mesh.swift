import Foundation
import simd

/// A triangle soup: every three vertices form one triangle.
public struct Mesh: Sendable {
    public var vertices: [SIMD3<Float>]

    public init(vertices: [SIMD3<Float>]) {
        precondition(vertices.count % 3 == 0, "vertex count must be a multiple of 3")
        self.vertices = vertices
    }

    public var triangleCount: Int { vertices.count / 3 }
    public var isEmpty: Bool { vertices.isEmpty }

    public var bounds: BoundingBox {
        BoundingBox(points: vertices)
    }

    /// Returns the mesh with every vertex multiplied by `matrix`.
    /// A matrix that mirrors (negative determinant) also flips the winding so
    /// normals keep pointing outwards.
    public func transformed(by matrix: simd_float4x4) -> Mesh {
        var out = [SIMD3<Float>]()
        out.reserveCapacity(vertices.count)
        for v in vertices {
            let p = matrix * SIMD4<Float>(v, 1)
            out.append(SIMD3<Float>(p.x, p.y, p.z))
        }
        let m3 = simd_float3x3(
            SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
            SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
            SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z))
        if simd_determinant(m3) < 0 {
            for t in stride(from: 0, to: out.count, by: 3) {
                out.swapAt(t + 1, t + 2)
            }
        }
        return Mesh(vertices: out)
    }

    /// Joins several meshes into one.
    public static func merged(_ meshes: [Mesh]) -> Mesh {
        Mesh(vertices: meshes.flatMap(\.vertices))
    }

    /// Unit normal of triangle `index` (counter-clockwise winding).
    public func normal(ofTriangle index: Int) -> SIMD3<Float> {
        let a = vertices[index * 3], b = vertices[index * 3 + 1], c = vertices[index * 3 + 2]
        let n = simd_cross(b - a, c - a)
        let len = simd_length(n)
        return len > 0 ? n / len : SIMD3(0, 0, 1)
    }
}

public struct BoundingBox: Equatable, Sendable {
    public var min: SIMD3<Float>
    public var max: SIMD3<Float>

    public init(min: SIMD3<Float>, max: SIMD3<Float>) {
        self.min = min
        self.max = max
    }

    public init(points: [SIMD3<Float>]) {
        guard let first = points.first else {
            self.init(min: .zero, max: .zero)
            return
        }
        var lo = first, hi = first
        for p in points {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        self.init(min: lo, max: hi)
    }

    public var size: SIMD3<Float> { max - min }
    public var center: SIMD3<Float> { (min + max) / 2 }

    public func union(_ other: BoundingBox) -> BoundingBox {
        BoundingBox(min: simd_min(min, other.min), max: simd_max(max, other.max))
    }
}
