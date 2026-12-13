import Foundation
import simd

public enum STLWriter {
    /// Binary STL with per-triangle normals.
    public static func binaryData(for mesh: Mesh) -> Data {
        var data = Data(count: 80)
        appendLE(&data, UInt32(mesh.triangleCount))
        for t in 0..<mesh.triangleCount {
            let n = mesh.normal(ofTriangle: t)
            for f in [n.x, n.y, n.z] { appendLE(&data, f.bitPattern) }
            for v in 0..<3 {
                let p = mesh.vertices[t * 3 + v]
                for f in [p.x, p.y, p.z] { appendLE(&data, f.bitPattern) }
            }
            appendLE(&data, UInt16(0))
        }
        return data
    }

    public static func write(_ mesh: Mesh, to url: URL) throws {
        try binaryData(for: mesh).write(to: url, options: .atomic)
    }
}

func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
    withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
}
