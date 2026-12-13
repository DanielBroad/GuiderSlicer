import Foundation
import simd

/// Reads the geometry of a 3MF file: every build item, with its components
/// and transforms applied, in millimetres.
enum ThreeMFLoader {
    static func load(url: URL) throws -> Mesh {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("guider-3mf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", url.path, dir.path]
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else { throw MeshLoaderError.malformed("not a 3MF (zip) archive") }

        let rootModel = try findRootModel(in: dir)
        var cache = [String: ModelFile]()
        func modelFile(_ path: String) throws -> ModelFile {
            if let m = cache[path] { return m }
            let fileURL = dir.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path)
            let m = try ModelFile.parse(Data(contentsOf: fileURL))
            cache[path] = m
            return m
        }

        let root = try modelFile(rootModel)
        var out = [SIMD3<Float>]()

        func emit(objectID: String, in path: String, transform: simd_float4x4, depth: Int) throws {
            guard depth < 16 else { throw MeshLoaderError.malformed("components nested too deeply") }
            let file = try modelFile(path)
            guard let object = file.objects[objectID] else {
                throw MeshLoaderError.malformed("missing object \(objectID)")
            }
            let scale = file.unitScale
            for tri in object.triangles {
                for i in [tri.0, tri.1, tri.2] {
                    guard object.vertices.indices.contains(i) else { throw MeshLoaderError.malformed("triangle index out of range") }
                    let p = transform * SIMD4<Float>(object.vertices[i] * scale, 1)
                    out.append(SIMD3(p.x, p.y, p.z))
                }
            }
            for c in object.components {
                try emit(objectID: c.objectID, in: c.path ?? path, transform: transform * c.transform.scaledTranslation(scale), depth: depth + 1)
            }
        }

        for item in root.buildItems {
            try emit(objectID: item.objectID, in: item.path ?? rootModel, transform: item.transform.scaledTranslation(root.unitScale), depth: 0)
        }
        return Mesh(vertices: out)
    }

    /// The root model's path, from _rels/.rels, falling back to 3D/3dmodel.model.
    static func findRootModel(in dir: URL) throws -> String {
        let rels = dir.appendingPathComponent("_rels/.rels")
        if let data = try? Data(contentsOf: rels), let text = String(data: data, encoding: .utf8),
           let range = text.range(of: #"Target="([^"]+\.model)""#, options: [.regularExpression, .caseInsensitive]) {
            let match = String(text[range])
            let path = match.dropFirst("Target=\"".count).dropLast()
            return String(path.hasPrefix("/") ? path.dropFirst() : path[...])
        }
        return "3D/3dmodel.model"
    }
}

extension simd_float4x4 {
    /// 3MF transforms are in the model's units; convert the translation to millimetres.
    fileprivate func scaledTranslation(_ scale: Float) -> simd_float4x4 {
        var m = self
        m.columns.3 = SIMD4(columns.3.x * scale, columns.3.y * scale, columns.3.z * scale, 1)
        return m
    }
}

/// One parsed .model XML file.
private struct ModelFile {
    struct Object {
        var vertices: [SIMD3<Float>] = []
        var triangles: [(Int, Int, Int)] = []
        var components: [Component] = []
    }
    struct Component {
        var objectID: String
        var path: String?
        var transform: simd_float4x4
    }
    struct Item {
        var objectID: String
        var path: String?
        var transform: simd_float4x4
    }

    var unitScale: Float = 1
    var objects: [String: Object] = [:]
    var buildItems: [Item] = []

    static func parse(_ data: Data) throws -> ModelFile {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse() else {
            throw MeshLoaderError.malformed(parser.parserError?.localizedDescription ?? "invalid XML")
        }
        if let e = delegate.error { throw e }
        return delegate.model
    }

    /// Parses a 3MF transform: 12 numbers, row-vector convention (p' = p · M).
    static func transform(_ attr: String?) throws -> simd_float4x4 {
        guard let attr, !attr.isEmpty else { return matrix_identity_float4x4 }
        let n = attr.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
        guard n.count == 12 else { throw MeshLoaderError.malformed("bad transform '\(attr)'") }
        return simd_float4x4(columns: (
            SIMD4(n[0], n[1], n[2], 0),
            SIMD4(n[3], n[4], n[5], 0),
            SIMD4(n[6], n[7], n[8], 0),
            SIMD4(n[9], n[10], n[11], 1)))
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var model = ModelFile()
        var error: Error?
        private var currentID: String?
        private var current = Object()

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String]) {
            do {
                switch name {
                case "model":
                    model.unitScale = Self.scale(for: a["unit"] ?? "millimeter")
                case "object":
                    currentID = a["id"]
                    current = Object()
                case "vertex":
                    guard let x = a["x"].flatMap(Float.init), let y = a["y"].flatMap(Float.init), let z = a["z"].flatMap(Float.init) else {
                        throw MeshLoaderError.malformed("bad vertex")
                    }
                    current.vertices.append(SIMD3(x, y, z))
                case "triangle":
                    guard let v1 = a["v1"].flatMap(Int.init), let v2 = a["v2"].flatMap(Int.init), let v3 = a["v3"].flatMap(Int.init) else {
                        throw MeshLoaderError.malformed("bad triangle")
                    }
                    current.triangles.append((v1, v2, v3))
                case "component":
                    guard let id = a["objectid"] else { throw MeshLoaderError.malformed("component without objectid") }
                    current.components.append(Component(objectID: id, path: a["path"], transform: try ModelFile.transform(a["transform"])))
                case "item":
                    guard let id = a["objectid"] else { throw MeshLoaderError.malformed("build item without objectid") }
                    model.buildItems.append(Item(objectID: id, path: a["path"], transform: try ModelFile.transform(a["transform"])))
                default:
                    break
                }
            } catch {
                self.error = error
                parser.abortParsing()
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "object", let id = currentID {
                model.objects[id] = current
                currentID = nil
            }
        }

        static func scale(for unit: String) -> Float {
            switch unit {
            case "micron": return 0.001
            case "centimeter": return 10
            case "inch": return 25.4
            case "foot": return 304.8
            case "meter": return 1000
            default: return 1
            }
        }
    }
}
