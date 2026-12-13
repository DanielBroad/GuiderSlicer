import Foundation
import simd

public enum MeshLoaderError: LocalizedError, Equatable {
    case unsupportedFormat(String)
    case malformed(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext): return "Can't open .\(ext) files. Use STL, OBJ or 3MF."
        case .malformed(let why): return "The model file is damaged or unreadable: \(why)"
        case .empty: return "The model file has no triangles in it."
        }
    }
}

/// Reads STL (binary and ASCII), OBJ and 3MF into a `Mesh` in millimetres.
public enum MeshLoader {
    public static let supportedExtensions = ["stl", "obj", "3mf"]

    public static func load(url: URL) throws -> Mesh {
        let ext = url.pathExtension.lowercased()
        let mesh: Mesh
        switch ext {
        case "stl": mesh = try loadSTL(data: Data(contentsOf: url))
        case "obj": mesh = try loadOBJ(data: Data(contentsOf: url))
        case "3mf": mesh = try ThreeMFLoader.load(url: url)
        default: throw MeshLoaderError.unsupportedFormat(ext)
        }
        guard !mesh.isEmpty else { throw MeshLoaderError.empty }
        return mesh
    }

    // MARK: STL

    public static func loadSTL(data: Data) throws -> Mesh {
        if isBinarySTL(data) {
            return try loadBinarySTL(data)
        }
        return try loadASCIISTL(data)
    }

    static func isBinarySTL(_ data: Data) -> Bool {
        guard data.count >= 84 else { return false }
        let count = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) }
        let littleCount = Int(UInt32(littleEndian: count))
        // An exact size match is the reliable test: some binary STLs start with "solid".
        return 84 + littleCount * 50 == data.count
    }

    static func loadBinarySTL(_ data: Data) throws -> Mesh {
        let count = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self))) }
        var vertices = [SIMD3<Float>]()
        vertices.reserveCapacity(count * 3)
        data.withUnsafeBytes { raw in
            for t in 0..<count {
                let base = 84 + t * 50 + 12  // skip the stored normal
                for v in 0..<3 {
                    let o = base + v * 12
                    let x = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
                    let y = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self)))
                    let z = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self)))
                    vertices.append(SIMD3(x, y, z))
                }
            }
        }
        return Mesh(vertices: vertices)
    }

    static func loadASCIISTL(_ data: Data) throws -> Mesh {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw MeshLoaderError.malformed("not text")
        }
        var vertices = [SIMD3<Float>]()
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 4, parts[0].lowercased() == "vertex" else { continue }
            guard let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) else {
                throw MeshLoaderError.malformed("bad vertex line '\(line)'")
            }
            vertices.append(SIMD3(x, y, z))
        }
        guard vertices.count % 3 == 0 else { throw MeshLoaderError.malformed("incomplete triangle") }
        return Mesh(vertices: vertices)
    }

    // MARK: OBJ

    public static func loadOBJ(data: Data) throws -> Mesh {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw MeshLoaderError.malformed("not text")
        }
        var positions = [SIMD3<Float>]()
        var vertices = [SIMD3<Float>]()
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let tag = parts.first else { continue }
            if tag == "v", parts.count >= 4 {
                guard let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) else {
                    throw MeshLoaderError.malformed("bad vertex line '\(line)'")
                }
                positions.append(SIMD3(x, y, z))
            } else if tag == "f", parts.count >= 4 {
                var idx = [Int]()
                for p in parts.dropFirst() {
                    guard let raw = Int(p.split(separator: "/", omittingEmptySubsequences: false)[0]) else {
                        throw MeshLoaderError.malformed("bad face line '\(line)'")
                    }
                    let i = raw < 0 ? positions.count + raw : raw - 1
                    guard positions.indices.contains(i) else { throw MeshLoaderError.malformed("face index out of range") }
                    idx.append(i)
                }
                // Fan-triangulate polygons.
                for k in 1..<(idx.count - 1) {
                    vertices.append(positions[idx[0]])
                    vertices.append(positions[idx[k]])
                    vertices.append(positions[idx[k + 1]])
                }
            }
        }
        return Mesh(vertices: vertices)
    }
}
