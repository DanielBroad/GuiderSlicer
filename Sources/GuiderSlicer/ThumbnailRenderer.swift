import AppKit
import GuiderCore
import Metal
import SceneKit

/// Renders the 80×60 preview the Guider II shows while printing: the model in
/// gold on black, seen from the front and above, like FlashPrint's.
enum ThumbnailRenderer {
    @MainActor
    static func bmp(for mesh: Mesh) -> Data? {
        guard !mesh.isEmpty, let device = MTLCreateSystemDefaultDevice() else { return nil }
        let w = BMP.thumbnailWidth, h = BMP.thumbnailHeight

        let scene = SCNScene()
        scene.background.contents = NSColor.black
        let root = SCNNode()
        root.eulerAngles.x = -CGFloat.pi / 2  // bed Z up
        scene.rootNode.addChildNode(root)
        let b = mesh.bounds
        let node = SCNNode(geometry: SceneBuilding.geometry(for: mesh))
        node.geometry?.firstMaterial = SceneBuilding.material(NSColor(calibratedRed: 0.85, green: 0.70, blue: 0.0, alpha: 1))
        node.simdPosition = -b.center
        root.addChildNode(node)
        SceneBuilding.addLights(to: scene.rootNode)

        let radius = max(simd_length(b.size) / 2, 1)
        let camera = SCNCamera()
        camera.fieldOfView = 30
        camera.zNear = 0.1
        camera.zFar = Double(radius * 20)
        let cam = SCNNode()
        cam.camera = camera
        let distance = radius / sin(Float(camera.fieldOfView) * .pi / 360) * 1.05
        let dir = simd_normalize(SIMD3<Float>(0.45, 0.65, 1))  // right, up, towards the front
        cam.simdPosition = dir * distance
        cam.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cam)

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cam
        renderer.autoenablesDefaultLighting = false
        // Render larger and scale down for smooth edges.
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: w * 4, height: h * 4), antialiasingMode: .multisampling4X)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? BMP.data(width: w, height: h, rgba: rgba) : nil
    }
}
