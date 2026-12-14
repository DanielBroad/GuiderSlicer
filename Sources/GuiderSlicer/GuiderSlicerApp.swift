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
                Menu("Open Recent") {
                    let titles = RecentFiles.titles(for: store.recentFiles)
                    ForEach(Array(store.recentFiles.enumerated()), id: \.element) { i, url in
                        Button(titles[i]) { store.openRecent(url) }
                            .help(url.path)
                    }
                    if !store.recentFiles.isEmpty { Divider() }
                    Button("Clear Menu") { store.clearRecentFiles() }
                        .disabled(store.recentFiles.isEmpty)
                }
                // The menu bar can miss a reorder; rebuild the submenu whenever the list changes.
                .id(store.recentFiles)
                Button("Clear Bed") { store.removeAll() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(store.models.isEmpty)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Slice and Save…") { store.sliceAndSave() }
                    .keyboardShortcut("e")
                    .disabled(store.models.isEmpty || store.isSlicing || store.sendProgress != nil)
            }
            CommandGroup(replacing: .printItem) {
                Button("Slice and Send to Printer…") { store.sliceAndSend() }
                    .keyboardShortcut("p")
                    .disabled(store.models.isEmpty || store.isSlicing || store.sendProgress != nil)
                PrinterFilesCommand()
            }
            CommandGroup(before: .toolbar) {
                Button(store.showPreview ? "Show Models" : "Show Layer Preview") { store.togglePreview() }
                    .keyboardShortcut("l")
                    .disabled(store.models.isEmpty || store.isSlicing || store.sendProgress != nil)
                Button("Reset View") { store.resetView() }
                    .keyboardShortcut("0")
                Divider()
            }
            CommandMenu("Model") {
                Button("Arrange All") { store.arrange() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(store.models.isEmpty)
                Divider()
                Button("Duplicate") { store.duplicateSelected() }
                    .keyboardShortcut("d")
                    .disabled(store.selectedIndex == nil)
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

        Window("Printer Files", id: PrinterFilesCommand.windowID) {
            PrinterFilesView()
        }
        .defaultSize(width: 720, height: 520)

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
            PrinterSection()
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding()
    }
}

/// The printer's network address, with a search and a connection test.
private struct PrinterSection: View {
    @AppStorage(FlashForgePrinter.hostKey) private var host = ""
    @State private var found: [DiscoveredPrinter] = []
    @State private var message = ""
    @State private var messageIsError = false
    @State private var working = false

    var body: some View {
        Section {
            HStack {
                TextField("Address", text: $host, prompt: Text("Found automatically"))
                Button("Find") { find() }.disabled(working)
                Button("Test") { test() }.disabled(working || host.isEmpty)
            }
            if found.count > 1 {
                Picker("Printer", selection: $host) {
                    ForEach(found) { Text("\($0.name) (\($0.host))").tag($0.host) }
                }
            }
            if working {
                ProgressView().controlSize(.small)
            } else if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(messageIsError ? .red : .secondary)
            }
        } header: {
            Text("Printer")
        } footer: {
            Text("The Guider II's IP address on your network, as its network settings screen shows it. Leave it empty to find the printer when you first print.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func find() {
        working = true
        Task {
            found = await FlashForgePrinter.discover()
            working = false
            if let first = found.first {
                if !found.contains(where: { $0.host == host }) { host = first.host }
                message = found.count == 1 ? "Found \(first.name) at \(first.host)" : "Found \(found.count) printers"
                messageIsError = false
            } else {
                message = "No printer answered. Check it's on and connected to the same network."
                messageIsError = true
            }
        }
    }

    private func test() {
        working = true
        Task {
            defer { working = false }
            do {
                let info = try await FlashForgePrinter.info(host: host)
                let status = try await FlashForgePrinter.status(host: host)
                message = "\(info.name), firmware \(info.firmware): \(status.summary)"
                messageIsError = false
            } catch {
                message = error.localizedDescription
                messageIsError = true
            }
        }
    }
}

/// Opens the Printer Files window (⇧⌘P).
struct PrinterFilesCommand: View {
    static let windowID = "printer-files"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Printer Files…") { openWindow(id: Self.windowID) }
            .keyboardShortcut("p", modifiers: [.command, .shift])
    }
}
