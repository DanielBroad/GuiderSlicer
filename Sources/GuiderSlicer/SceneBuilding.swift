import AppKit
import GuiderCore
import SceneKit

enum Palette {
    static let model = NSColor(calibratedRed: 0.93, green: 0.74, blue: 0.10, alpha: 1)
    static let selected = NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.12, alpha: 1)
    static let outOfBounds = NSColor(calibratedRed: 0.90, green: 0.20, blue: 0.20, alpha: 1)
    static let bed = NSColor(calibratedWhite: 0.20, alpha: 1)
    static let grid = NSColor(calibratedWhite: 0.36, alpha: 1)
    static let volume = NSColor(calibratedWhite: 0.55, alpha: 1)
    static let background = NSColor(calibratedWhite: 0.11, alpha: 1)
}

enum SceneBuilding {
    /// Flat-shaded geometry: each triangle gets its own vertices and face normal.
    static func geometry(for mesh: Mesh) -> SCNGeometry {
        var normals = [SIMD3<Float>]()
        normals.reserveCapacity(mesh.vertices.count)
        for t in 0..<mesh.triangleCount {
            let n = mesh.normal(ofTriangle: t)
            normals.append(n); normals.append(n); normals.append(n)
        }
        let vData = mesh.vertices.withUnsafeBufferPointer { Data(buffer: $0) }
        let nData = normals.withUnsafeBufferPointer { Data(buffer: $0) }
        let stride = MemoryLayout<SIMD3<Float>>.stride
        let vSource = SCNGeometrySource(data: vData, semantic: .vertex, vectorCount: mesh.vertices.count,
                                        usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                        dataOffset: 0, dataStride: stride)
        let nSource = SCNGeometrySource(data: nData, semantic: .normal, vectorCount: normals.count,
                                        usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                        dataOffset: 0, dataStride: stride)
        let indices = Array(0..<UInt32(mesh.vertices.count))
        let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
        return SCNGeometry(sources: [vSource, nSource], elements: [element])
    }

    static func material(_ color: NSColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .blinn
        m.specular.contents = NSColor(white: 0.25, alpha: 1)
        m.isDoubleSided = true
        return m
    }

    /// The Guider II bed (280 × 250 mm, origin at its centre) with a 10 mm grid
    /// and the outline of the 300 mm build volume. Built in bed coordinates.
    static func bedNode() -> SCNNode {
        let node = SCNNode()
        let w = CGFloat(GuiderII.bedWidth), d = CGFloat(GuiderII.bedDepth), h = CGFloat(GuiderII.maxHeight)

        let plate = SCNBox(width: w, height: d, length: 2, chamferRadius: 0)
        plate.firstMaterial = material(Palette.bed)
        let plateNode = SCNNode(geometry: plate)
        plateNode.position = SCNVector3(0, 0, -1.05)
        node.addChildNode(plateNode)

        var lines = [SIMD3<Float>]()
        let hw = Float(w / 2), hd = Float(d / 2)
        var x = -hw
        while x <= hw + 0.01 { lines += [SIMD3(x, -hd, 0), SIMD3(x, hd, 0)]; x += 10 }
        var y = -hd
        while y <= hd + 0.01 { lines += [SIMD3(-hw, y, 0), SIMD3(hw, y, 0)]; y += 10 }
        node.addChildNode(lineNode(lines, color: Palette.grid))

        let hz = Float(h)
        let corners: [SIMD3<Float>] = [SIMD3(-hw, -hd, 0), SIMD3(hw, -hd, 0), SIMD3(hw, hd, 0), SIMD3(-hw, hd, 0)]
        var box = [SIMD3<Float>]()
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            box += [a + SIMD3(0, 0, hz), b + SIMD3(0, 0, hz), a, a + SIMD3(0, 0, hz)]
        }
        node.addChildNode(lineNode(box, color: Palette.volume))

        // A marker on the front edge so it's clear which side faces you.
        let front = SCNText(string: "FRONT", extrusionDepth: 0)
        front.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        front.firstMaterial = material(Palette.volume)
        let frontNode = SCNNode(geometry: front)
        let (minB, maxB) = frontNode.boundingBox
        frontNode.position = SCNVector3(-(maxB.x - minB.x) / 2, CGFloat(-hd) - 16, 0.1)
        node.addChildNode(frontNode)
        return node
    }

    static func lineNode(_ points: [SIMD3<Float>], color: NSColor) -> SCNNode {
        let data = points.withUnsafeBufferPointer { Data(buffer: $0) }
        let source = SCNGeometrySource(data: data, semantic: .vertex, vectorCount: points.count,
                                       usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                       dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
        let element = SCNGeometryElement(indices: (0..<UInt32(points.count)).map { $0 }, primitiveType: .line)
        let g = SCNGeometry(sources: [source], elements: [element])
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        g.firstMaterial = m
        return SCNNode(geometry: g)
    }

    static func addLights(to root: SCNNode) {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light!.type = .ambient
        ambient.light!.color = NSColor(white: 0.35, alpha: 1)
        root.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light!.type = .directional
        key.light!.color = NSColor(white: 0.85, alpha: 1)
        key.eulerAngles = SCNVector3(-CGFloat.pi / 3, CGFloat.pi / 5, 0)
        root.addChildNode(key)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light!.type = .directional
        fill.light!.color = NSColor(white: 0.3, alpha: 1)
        fill.eulerAngles = SCNVector3(-CGFloat.pi / 6, -CGFloat.pi * 0.8, 0)
        root.addChildNode(fill)
    }
}
