import AppKit
import GuiderCore
import SceneKit
import simd

/// Turns a toolpath into SceneKit nodes: one node per layer, each extrusion a
/// small ribbon (top and two sides) as wide and tall as the printed line.
enum PreviewBuilding {
    static func colour(_ kind: Toolpath.Kind) -> NSColor {
        func rgb(_ h: UInt32) -> NSColor {
            NSColor(calibratedRed: CGFloat(h >> 16 & 0xFF) / 255, green: CGFloat(h >> 8 & 0xFF) / 255,
                     blue: CGFloat(h & 0xFF) / 255, alpha: 1)
        }
        switch kind {
        case .outerWall: return rgb(0xFF8A1F)
        case .innerWall: return rgb(0xFFD23F)
        case .infill: return rgb(0xD9483B)
        case .solidInfill: return rgb(0xA64DFF)
        case .topSurface: return rgb(0xFF5C8A)
        case .bridge: return rgb(0x4DA6FF)
        case .support: return rgb(0x5CD65C)
        case .skirt: return rgb(0x33CCCC)
        case .other: return rgb(0x9A9A9A)
        }
    }

    /// Geometry data for one layer, built off the main thread.
    struct LayerMesh: Sendable {
        var positions: Data
        var normals: Data
        var vertexCount: Int
        /// Triangle indices per kind.
        var parts: [(kind: Toolpath.Kind, indices: Data, count: Int)]
    }

    static func mesh(for layer: Toolpath.Layer) -> LayerMesh {
        var positions = [SIMD3<Float>]()
        var normals = [SIMD3<Float>]()
        positions.reserveCapacity(layer.segments.count * 8)
        normals.reserveCapacity(layer.segments.count * 8)
        var indices = [Toolpath.Kind: [UInt32]]()
        let top = layer.z
        let bottom = layer.z - max(layer.height, 0.05)

        for s in layer.segments {
            let d = s.to - s.from
            let len = simd_length(d)
            guard len > 1e-4 else { continue }
            let n = SIMD2(-d.y, d.x) / len
            let hw = max(s.width, 0.1) / 2
            let base = UInt32(positions.count)
            for p in [s.from, s.to] {
                let l = p + n * hw, r = p - n * hw
                positions += [SIMD3(l.x, l.y, top), SIMD3(r.x, r.y, top), SIMD3(l.x, l.y, bottom), SIMD3(r.x, r.y, bottom)]
                normals += [simd_normalize(SIMD3(n.x, n.y, 1)), simd_normalize(SIMD3(-n.x, -n.y, 1)),
                            SIMD3(n.x, n.y, 0), SIMD3(-n.x, -n.y, 0)]
            }
            // 0 TL0, 1 TR0, 2 BL0, 3 BR0, 4 TL1, 5 TR1, 6 BL1, 7 BR1
            let faces: [UInt32] = [0, 1, 5, 0, 5, 4,   // top
                                   2, 0, 4, 2, 4, 6,   // left side
                                   1, 3, 7, 1, 7, 5]   // right side
            indices[s.kind, default: []] += faces.map { base + $0 }
        }

        let parts = indices.sorted { $0.key.rawValue < $1.key.rawValue }.map { kind, idx in
            (kind: kind, indices: idx.withUnsafeBufferPointer { Data(buffer: $0) }, count: idx.count)
        }
        return LayerMesh(positions: positions.withUnsafeBufferPointer { Data(buffer: $0) },
                         normals: normals.withUnsafeBufferPointer { Data(buffer: $0) },
                         vertexCount: positions.count, parts: parts)
    }

    static func node(for mesh: LayerMesh, materials: [Toolpath.Kind: SCNMaterial]) -> SCNNode {
        guard mesh.vertexCount > 0 else { return SCNNode() }
        let stride = MemoryLayout<SIMD3<Float>>.stride
        let v = SCNGeometrySource(data: mesh.positions, semantic: .vertex, vectorCount: mesh.vertexCount,
                                  usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                  dataOffset: 0, dataStride: stride)
        let n = SCNGeometrySource(data: mesh.normals, semantic: .normal, vectorCount: mesh.vertexCount,
                                  usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                  dataOffset: 0, dataStride: stride)
        let elements = mesh.parts.map {
            SCNGeometryElement(data: $0.indices, primitiveType: .triangles, primitiveCount: $0.count / 3, bytesPerIndex: 4)
        }
        let geometry = SCNGeometry(sources: [v, n], elements: elements)
        geometry.materials = mesh.parts.map { materials[$0.kind] ?? SCNMaterial() }
        return SCNNode(geometry: geometry)
    }

    @MainActor static let materials: [Toolpath.Kind: SCNMaterial] = {
        var out = [Toolpath.Kind: SCNMaterial]()
        for k in Toolpath.Kind.allCases {
            let m = SceneBuilding.material(colour(k))
            m.specular.contents = NSColor(white: 0.35, alpha: 1)
            out[k] = m
        }
        return out
    }()
}
