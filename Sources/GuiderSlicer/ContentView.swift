import AppKit
import GuiderCore
import simd
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var store: PlateStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager
    @State private var dropTargeted = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    BedView(store: store)
                    if store.models.isEmpty {
                        emptyHint
                    }
                    if store.showPreview, let preview = store.preview {
                        PreviewControls(store: store, toolpath: preview)
                    }
                    if store.layFlatMode {
                        Text("Click the face that should rest on the bed")
                            .padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .padding(12)
                    }
                }
                .overlay {
                    if dropTargeted {
                        RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 3).padding(4)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
                StatusBar(store: store)
            }
            .frame(minWidth: 520)

            SettingsPanel(store: store)
                .frame(minWidth: 280, idealWidth: 300, maxWidth: 360)
        }
        .toolbar { toolbar }
        .background(ToolbarLabels())
        .onAppear { store.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in store.undoManager = manager }
        .alert("GuiderSlicer", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 6) {
            Text("Drop STL, OBJ or 3MF files here").font(.title3)
            Text("or press ⌘O").foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    /// Three groups, left to right: the bed, the selected models, the output.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { store.showOpenPanel() } label: { Label("Add", systemImage: "plus") }
                .help("Add models to the bed (⌘O)")
            Button { store.arrange() } label: { Label("Arrange", systemImage: "square.grid.3x3.square") }
                .help("Lay out all the models on the bed, 5 mm apart (⇧⌘A)")
                .disabled(store.models.isEmpty)
        }
        // The window's name, centred between the bed and selection groups; the
        // system title is hidden (ToolbarLabels). Before macOS 26 there are no
        // flexible spaces, so it goes in the centre slot instead. The macOS 26 SDK
        // comes with Swift 6.2 (Xcode 26); older SDKs build only the fallback.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible)
            ToolbarItem { windowTitle }.sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
        } else {
            ToolbarItem(placement: .principal) { windowTitle }
        }
        #else
        ToolbarItem(placement: .principal) { windowTitle }
        #endif
        ToolbarItemGroup {
            let none = !store.hasSelection || store.showPreview
            Button { store.duplicateSelected() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                .help("Add a copy of each selected model beside it (⌘D)").disabled(none)
            Button { store.deleteSelected() } label: { Label("Delete", systemImage: "trash") }
                .help("Take the selected models off the bed (⌫)").disabled(none)
            Button { store.centerSelected() } label: { Label("Centre", systemImage: "scope") }
                .help("Move the selection to the middle of the bed (⌘K)").disabled(none)
            Button { store.layFlatMode.toggle() } label: {
                Label("Lay Flat", systemImage: store.layFlatMode ? "square.stack.3d.down.forward.fill" : "square.stack.3d.down.forward")
            }
            .help("Click a face of a model to put it on the bed (⌥⌘F)").disabled(store.models.isEmpty || store.showPreview)
            Menu {
                Button("90° about X") { store.rotateSelected(axis: SIMD3(1, 0, 0)) }
                Button("90° about Y") { store.rotateSelected(axis: SIMD3(0, 1, 0)) }
                Button("90° about Z") { store.rotateSelected(axis: SIMD3(0, 0, 1)) }
                Divider()
                Button("Reset Rotation and Scale") { store.resetSelected() }
            } label: { Label("Rotate", systemImage: "rotate.3d") }
                .help("Turn the selected models").disabled(none)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            let busy = store.models.isEmpty || store.isSlicing || store.sendProgress != nil
            if store.isSlicing {
                ProgressView().controlSize(.small)
            }
            Button { store.togglePreview() } label: {
                Label("Preview", systemImage: store.showPreview ? "square.3.layers.3d.top.filled" : "square.3.layers.3d")
            }
            .help(store.showPreview ? "Back to the models (⌘L)" : "Slice and show the print layer by layer (⌘L)")
            .disabled(busy)
            Button { store.sliceAndSave() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .help("Slice and save a .gx print file, for a USB stick (⌘S)")
                .disabled(busy)
            Button { store.sliceAndSend() } label: { Label("Print", systemImage: "printer") }
                .help("Slice and send to the Guider II over Wi-Fi (⌘P)")
                .disabled(busy)
            Button { openWindow(id: PrinterFilesCommand.windowID) } label: { Label("Printer Files", systemImage: "tray.full") }
                .help("See and print the files stored on the printer (⇧⌘P)")
        }
    }

    private var windowTitle: some View {
        // Toolbar items line up with the icons; the labels below them make the
        // bar taller, so move the title down to its middle.
        Text("GuiderSlicer").font(.headline).fixedSize().offset(y: 8)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url, MeshLoader.supportedExtensions.contains(url.pathExtension.lowercased()) else { return }
                Task { @MainActor in store.add(urls: [url]) }
            }
        }
        return true
    }
}

struct StatusBar: View {
    @ObservedObject var store: PlateStore

    var body: some View {
        HStack(spacing: 14) {
            if let id = store.selectedID, let model = store.model(id) {
                let s = model.placedBounds.size
                Text(model.name).fontWeight(.medium).lineLimit(1)
                Text(String(format: "%.1f × %.1f × %.1f mm", s.x, s.y, s.z)).monospacedDigit()
            } else if store.selection.count > 1 {
                Text("\(store.selection.count) of \(store.models.count) models selected")
            } else {
                Text(store.models.isEmpty ? "No models" : "\(store.models.count) model\(store.models.count == 1 ? "" : "s")")
            }
            Spacer()
            if let p = store.problems.first {
                Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(1)
            } else if let p = store.sendProgress {
                Text("Sending to printer…")
                ProgressView(value: p).frame(width: 140)
            } else if let s = store.lastSlice {
                Label("\(s.done): \(Self.duration(s.seconds)), \(String(format: "%.1f m · %.0f g", s.metres, s.grams))",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .help(s.warnings.joined(separator: "\n"))
            } else if let e = store.estimate {
                if store.estimateIsStale { ProgressView().controlSize(.mini) }
                Label("\(Self.duration(e.printSeconds)) · \(String(format: "%.1f m · %.0f g", e.filamentMM / 1000, e.filamentGrams(density: store.settings.material.density)))",
                      systemImage: "clock")
                    .monospacedDigit()
                    .lineLimit(1)
                    .opacity(store.estimateIsStale ? 0.5 : 1)
                    .help("Estimated print time and filament (\(e.layerCount) layers), from PrusaSlicer. It updates a second after each change.")
            } else if store.estimateIsStale {
                ProgressView().controlSize(.mini)
                Text("Estimating print time…").foregroundStyle(.secondary)
            } else if !store.engineInstalled {
                Label("PrusaSlicer not found: needed for slicing", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60
        return h > 0 ? "\(h) h \(m) min" : "\(max(m, 1)) min"
    }
}

/// The layer slider and colour key shown over the 3D view in preview.
private struct PreviewControls: View {
    @ObservedObject var store: PlateStore
    let toolpath: Toolpath

    var body: some View {
        let count = toolpath.layers.count
        let layer = min(store.previewLayer, count - 1)
        VStack {
            HStack(alignment: .top) {
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.previewKinds, id: \.self) { kind in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: PreviewBuilding.colour(kind)))
                                .frame(width: 14, height: 8)
                            Text(kind.label)
                        }
                    }
                }
                .font(.caption)
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
            HStack(spacing: 10) {
                Button { store.stepLayer(-1) } label: { Image(systemName: "chevron.down") }
                    .help("Down a layer (↓)")
                Slider(value: Binding(get: { Double(layer) }, set: { store.previewLayer = Int($0.rounded()) }),
                       in: 0...Double(max(count - 1, 1)))
                Button { store.stepLayer(1) } label: { Image(systemName: "chevron.up") }
                    .help("Up a layer (↑)")
                Text("Layer \(layer + 1) of \(count) · \(String(format: "%.2f", toolpath.layers[layer].z)) mm")
                    .monospacedDigit()
                    .frame(minWidth: 170, alignment: .leading)
                Button("Edit Models") { store.showPreview = false }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(12)
        .disabled(count == 0)
    }
}

/// Shows the window's toolbar with a label under each icon, and hides the system
/// title, which the toolbar shows centred instead. Right-clicking the toolbar
/// can still switch to icons only.
private struct ToolbarLabels: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var done = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !done, let window else { return }
            done = true
            window.titleVisibility = .hidden
            // SwiftUI attaches the toolbar after the window appears and may set
            // its display mode as it does, so set it once that has settled.
            for delay in [0.0, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    // A centred item makes AppKit pick the compact style, which has no labels.
                    window.toolbarStyle = .unified
                    window.toolbar?.displayMode = .iconAndLabel
                }
            }
        }
    }
}
