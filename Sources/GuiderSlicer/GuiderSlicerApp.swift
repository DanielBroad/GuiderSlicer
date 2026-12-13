import AppKit
import GuiderCore
import SwiftUI

@main
struct GuiderSlicerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = PlateStore()

    var body: some Scene {
        Window("GuiderSlicer", id: "main") {
            ContentView(store: store)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear { appDelegate.store = store }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Model…") { store.showOpenPanel() }
                    .keyboardShortcut("o")
                Button("Clear Bed") { store.removeAll() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(store.models.isEmpty)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Slice and Save…") { store.sliceAndSave() }
                    .keyboardShortcut("e")
                    .disabled(store.models.isEmpty || store.isSlicing)
            }
            CommandMenu("Model") {
                Button("Remove") { store.removeSelected() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(store.selectedIndex == nil)
                Button("Centre on Bed") { store.centerSelected() }
                    .keyboardShortcut("k")
                    .disabled(store.selectedIndex == nil)
                Button("Lay Flat…") { store.layFlatMode = true }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(store.selectedIndex == nil)
                Divider()
                Button("Rotate 90° about X") { store.rotateSelected(axis: SIMD3(1, 0, 0)) }
                    .keyboardShortcut("1")
                    .disabled(store.selectedIndex == nil)
                Button("Rotate 90° about Y") { store.rotateSelected(axis: SIMD3(0, 1, 0)) }
                    .keyboardShortcut("2")
                    .disabled(store.selectedIndex == nil)
                Button("Rotate 90° about Z") { store.rotateSelected(axis: SIMD3(0, 0, 1)) }
                    .keyboardShortcut("3")
                    .disabled(store.selectedIndex == nil)
                Button("Reset Rotation and Scale") { store.resetSelected() }
                    .disabled(store.selectedIndex == nil)
            }
        }

        Settings {
            PreferencesView()
        }
    }
}

/// Opens models double-clicked or dropped on the Dock icon.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor weak var store: PlateStore? {
        didSet { flushPending() }
    }
    private var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            pending += urls
            flushPending()
        }
    }

    @MainActor private func flushPending() {
        guard let store, !pending.isEmpty else { return }
        store.add(urls: pending)
        pending.removeAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct PreferencesView: View {
    @AppStorage(Slicer.enginePathKey) private var enginePath = ""

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("PrusaSlicer", text: $enginePath, prompt: Text("Found automatically"))
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.application, .unixExecutable]
                        panel.directoryURL = URL(fileURLWithPath: "/Applications")
                        if panel.runModal() == .OK, let url = panel.url { enginePath = url.path }
                    }
                }
                if let found = Slicer.findEngine(userPath: enginePath) {
                    Text("Using \(found.path)").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("PrusaSlicer not found. Install it from prusa3d.com or with “brew install --cask prusaslicer”.")
                        .font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Slicing engine")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding()
    }
}
