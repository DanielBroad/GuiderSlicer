import AppKit
import GuiderCore
import SceneKit
import SwiftUI
import simd

/// The 3D bed, with FlashPrint's mouse controls: left-drag a model to move it,
/// left-drag empty space to pan, right-drag (or ⌥-drag) to rotate, scroll or pinch to zoom.
struct BedView: NSViewRepresentable {
    @ObservedObject var store: PlateStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> BedSCNView {
        let view = BedSCNView(frame: .zero, options: nil)
        view.coordinator = context.coordinator
        view.scene = context.coordinator.scene
        view.backgroundColor = Palette.background
        view.allowsCameraControl = false
        view.antialiasingMode = .multisampling4X
        view.pointOfView = context.coordinator.cameraNode
        context.coordinator.update(view: view)
        return view
    }

    func updateNSView(_ view: BedSCNView, context: Context) {
        context.coordinator.update(view: view)
    }

    @MainActor
    final class Coordinator {
        let store: PlateStore
        let scene = SCNScene()
        /// Bed coordinates (X right, Y back, Z up) inside SceneKit's Y-up world.
        let bedRoot = SCNNode()
        let cameraNode = SCNNode()
        private var nodes: [UUID: SCNNode] = [:]
        private var lastRevision = -1
        private var lastSelection: UUID?

        init(store: PlateStore) {
            self.store = store
            bedRoot.eulerAngles.x = -CGFloat.pi / 2
            scene.rootNode.addChildNode(bedRoot)
            bedRoot.addChildNode(SceneBuilding.bedNode())
            SceneBuilding.addLights(to: scene.rootNode)

            let camera = SCNCamera()
            camera.zNear = 1
            camera.zFar = 5000
            camera.fieldOfView = 40
            cameraNode.camera = camera
            scene.rootNode.addChildNode(cameraNode)
            placeCamera()
        }

        // MARK: Camera

        /// The camera circles `target` (SceneKit world, Y up) at `distance`;
        /// yaw turns it round the vertical, pitch raises it above the bed.
        private static let home = (target: SIMD3<Float>(0, 40, 0), yaw: Float(0), pitch: Float(34), distance: Float(520))
        private var target = home.target
        private var yaw = home.yaw
        private var pitch = home.pitch
        private var distance = home.distance
        private var lastViewReset = 0

        private func placeCamera() {
            let y = yaw * .pi / 180, p = pitch * .pi / 180
            let offset = SIMD3(sin(y) * cos(p), sin(p), cos(y) * cos(p)) * distance
            cameraNode.simdPosition = target + offset
            cameraNode.simdLook(at: target, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        }

        func resetCamera() {
            (target, yaw, pitch, distance) = Self.home
            placeCamera()
        }

        func rotate(dx: CGFloat, dy: CGFloat) {
            yaw -= Float(dx) * 0.4
            pitch = min(89, max(-89, pitch + Float(dy) * 0.4))
            placeCamera()
        }

        /// Moves the view so the bed follows the mouse.
        func pan(dx: CGFloat, dy: CGFloat, viewHeight: CGFloat) {
            let fov = Float(cameraNode.camera?.fieldOfView ?? 40) * .pi / 180
            let perPoint = 2 * distance * tan(fov / 2) / Float(max(viewHeight, 1))
            let right = cameraNode.simdWorldRight
            let up = cameraNode.simdWorldUp
            target -= (right * Float(dx) - up * Float(dy)) * perPoint
            placeCamera()
        }

        /// factor > 1 zooms in.
        func zoom(by factor: CGFloat) {
            distance = min(2500, max(40, distance / Float(factor)))
            placeCamera()
        }

        // MARK: Layer preview

        private let previewRoot = SCNNode()
        private var layerNodes: [SCNNode] = []
        private var lastPreviewRevision = 0
        private var shownLayer = -1
        private var buildTask: Task<Void, Never>?

        private func updatePreview() {
            if store.previewRevision != lastPreviewRevision {
                lastPreviewRevision = store.previewRevision
                buildTask?.cancel()
                previewRoot.childNodes.forEach { $0.removeFromParentNode() }
                layerNodes = []
                shownLayer = -1
                if previewRoot.parent == nil { bedRoot.addChildNode(previewRoot) }
                if let toolpath = store.preview { build(toolpath) }
            }
            previewRoot.isHidden = !store.showPreview
            for node in nodes.values { node.isHidden = store.showPreview }
            if store.previewLayer != shownLayer { showLayers() }
        }

        /// Builds the layers' geometry in the background, a batch at a time,
        /// so big prints appear bottom first instead of freezing the window.
        private func build(_ toolpath: Toolpath) {
            let layers = toolpath.layers
            buildTask = Task { [weak self] in
                var start = 0
                while start < layers.count {
                    let batch = Array(layers[start..<min(start + 20, layers.count)])
                    let meshes = await Task.detached(priority: .userInitiated) { batch.map(PreviewBuilding.mesh(for:)) }.value
                    guard let self, !Task.isCancelled else { return }
                    for mesh in meshes {
                        let node = PreviewBuilding.node(for: mesh, materials: PreviewBuilding.materials)
                        node.isHidden = self.layerNodes.count > self.store.previewLayer
                        self.layerNodes.append(node)
                        self.previewRoot.addChildNode(node)
                    }
                    start += batch.count
                }
            }
        }

        private func showLayers() {
            shownLayer = store.previewLayer
            for (i, node) in layerNodes.enumerated() { node.isHidden = i > shownLayer }
        }

        func update(view: SCNView) {
            if store.viewResetCount != lastViewReset {
                lastViewReset = store.viewResetCount
                resetCamera()
            }
            updatePreview()
            guard store.revision != lastRevision || store.selectedID != lastSelection else { return }
            lastRevision = store.revision
            lastSelection = store.selectedID
            let live = Set(store.models.map(\.id))
            for (id, node) in nodes where !live.contains(id) {
                node.removeFromParentNode()
                nodes[id] = nil
            }
            for model in store.models {
                let node: SCNNode
                if let existing = nodes[model.id] {
                    node = existing
                } else {
                    node = SCNNode(geometry: SceneBuilding.geometry(for: model.source))
                    node.name = model.id.uuidString
                    node.categoryBitMask = 2
                    node.isHidden = store.showPreview
                    bedRoot.addChildNode(node)
                    nodes[model.id] = node
                }
                node.simdTransform = model.matrix
                let bad = !PlateCheck.problems(model).isEmpty
                let color = bad ? Palette.outOfBounds : (model.id == store.selectedID ? Palette.selected : Palette.model)
                node.geometry?.firstMaterial = SceneBuilding.material(color)
            }
        }

        // MARK: Mouse

        private var dragID: UUID?
        private var dragStart = SIMD2<Float>.zero
        private var dragOrigin = SIMD2<Float>.zero
        private var dragPlaneZ: Float = 0

        /// Returns true when the click was on a model (so the camera shouldn't move).
        func mouseDown(at point: CGPoint, in view: SCNView) -> Bool {
            if store.showPreview { return false }
            let hits = view.hitTest(point, options: [.categoryBitMask: 2, .searchMode: SCNHitTestSearchMode.closest.rawValue])
            guard let hit = hits.first, let name = hit.node.name, let id = UUID(uuidString: name),
                  let model = store.models.first(where: { $0.id == id }) else {
                if store.layFlatMode { store.layFlatMode = false }
                store.select(nil)
                return false
            }
            if store.layFlatMode {
                let n = bedRoot.simdConvertVector(hit.simdWorldNormal, from: nil)
                store.layFlat(id: id, worldNormal: n)
                return true
            }
            store.select(id)
            let local = bedRoot.simdConvertPosition(hit.simdWorldCoordinates, from: nil)
            dragID = id
            dragPlaneZ = local.z
            dragStart = SIMD2(local.x, local.y)
            dragOrigin = model.position
            return true
        }

        func mouseDragged(to point: CGPoint, in view: SCNView) {
            guard let id = dragID, let p = bedPoint(at: point, in: view, z: dragPlaneZ) else { return }
            var pos = dragOrigin + (p - dragStart)
            // Snap to whole millimetres.
            pos = SIMD2(pos.x.rounded(), pos.y.rounded())
            store.move(id: id, to: pos)
        }

        func mouseUp() { dragID = nil }

        /// Where the mouse ray meets the horizontal plane at height `z`, in bed coordinates.
        private func bedPoint(at point: CGPoint, in view: SCNView, z: Float) -> SIMD2<Float>? {
            let near = view.unprojectPoint(SCNVector3(point.x, point.y, 0))
            let far = view.unprojectPoint(SCNVector3(point.x, point.y, 1))
            let a = bedRoot.simdConvertPosition(SIMD3(Float(near.x), Float(near.y), Float(near.z)), from: nil)
            let b = bedRoot.simdConvertPosition(SIMD3(Float(far.x), Float(far.y), Float(far.z)), from: nil)
            let dz = b.z - a.z
            guard abs(dz) > 1e-6 else { return nil }
            let t = (z - a.z) / dz
            guard t > 0 else { return nil }
            let p = a + (b - a) * t
            return SIMD2(p.x, p.y)
        }
    }
}

final class BedSCNView: SCNView {
    weak var coordinator: BedView.Coordinator?

    private enum Drag { case none, model, pan, rotate }
    private var drag = Drag.none
    private var last = CGPoint.zero

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        last = p
        if event.modifierFlags.contains(.option) {
            drag = .rotate  // for trackpads without a right button
        } else if coordinator?.mouseDown(at: p, in: self) == true {
            drag = .model
        } else {
            drag = .pan
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { last = p }
        switch drag {
        case .model: coordinator?.mouseDragged(to: p, in: self)
        case .pan: coordinator?.pan(dx: p.x - last.x, dy: last.y - p.y, viewHeight: bounds.height)
        case .rotate: coordinator?.rotate(dx: p.x - last.x, dy: last.y - p.y)
        case .none: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if drag == .model { coordinator?.mouseUp() }
        drag = .none
    }

    override func rightMouseDown(with event: NSEvent) {
        last = convert(event.locationInWindow, from: nil)
        drag = .rotate
    }

    override func rightMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func rightMouseUp(with event: NSEvent) { drag = .none }

    override func scrollWheel(with event: NSEvent) {
        // A mouse wheel gives a few whole steps; a trackpad gives many small deltas.
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        coordinator?.zoom(by: pow(1.006, dy))
    }

    override func magnify(with event: NSEvent) {
        coordinator?.zoom(by: 1 + event.magnification)
    }
}
