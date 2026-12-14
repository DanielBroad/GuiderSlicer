import AppKit
import GuiderCore
import simd
import SwiftUI
import UniformTypeIdentifiers

/// The app's state: the models on the bed, the print settings and the last slice.
@MainActor
final class PlateStore: ObservableObject {
    @Published var models: [PlacedModel] = []
    /// The selected models. Shift- or ⌘-click adds and removes; ⌘A selects all.
    @Published var selection: Set<UUID> = []
    /// The selected model when exactly one is selected.
    var selectedID: UUID? { selection.count == 1 ? selection.first : nil }
    /// Set from the window, so changes to the bed can be undone.
    weak var undoManager: UndoManager?
    @Published var layFlatMode = false
    @Published var settings: PrintSettings {
        didSet {
            saveSettings()
            if settings != oldValue {
                clearPreview()
                scheduleEstimate()
            }
        }
    }
    @Published var isSlicing = false
    @Published var lastSlice: SliceSummary?
    @Published var errorMessage: String?
    /// Bumped when geometry changes so the 3D view rebuilds.
    @Published private(set) var revision = 0
    // MARK: Layer preview

    /// The toolpath of the last slice; nil once the models or settings change.
    @Published private(set) var preview: Toolpath?
    /// Bumped whenever `preview` is replaced, so the 3D view rebuilds it.
    @Published private(set) var previewRevision = 0
    /// Showing the toolpath instead of the models.
    @Published var showPreview = false
    /// The highest layer shown, counted from 0.
    @Published var previewLayer = 0
    /// The kinds of extrusion in the preview, for its colour key.
    @Published private(set) var previewKinds: [Toolpath.Kind] = []

    private func setPreview(_ toolpath: Toolpath) {
        preview = toolpath
        previewRevision += 1
        var kinds = Set<Toolpath.Kind>()
        for layer in toolpath.layers {
            for s in layer.segments { kinds.insert(s.kind) }
            if kinds.count == Toolpath.Kind.allCases.count { break }
        }
        previewKinds = kinds.sorted { $0.rawValue < $1.rawValue }
        previewLayer = max(0, toolpath.layers.count - 1)
        showPreview = !toolpath.layers.isEmpty
    }

    private func clearPreview() {
        guard preview != nil else { return }
        preview = nil
        previewRevision += 1
        showPreview = false
    }

    func stepLayer(_ delta: Int) {
        guard let p = preview, !p.layers.isEmpty else { return }
        previewLayer = min(p.layers.count - 1, max(0, previewLayer + delta))
    }

    /// Shows the preview, slicing first if there isn't one.
    func togglePreview() {
        if preview != nil {
            showPreview.toggle()
            return
        }
        guard plateReady else { return }
        Task {
            guard let out = await slicePlate() else { return }
            lastSlice = summary(out, done: "Sliced")
        }
    }

    /// Where the camera can be sent from the View menu.
    enum CameraView { case home, top, front, side }

    /// The latest camera request; `count` changes with each, so asking twice works.
    @Published private(set) var cameraRequest = (view: CameraView.home, count: 0)

    func showView(_ view: CameraView) { cameraRequest = (view, cameraRequest.count + 1) }

    func resetView() { showView(.home) }

    struct SliceSummary {
        /// "Saved Part.gx", "Printing Part.gx", …
        var done: String
        var seconds: Int
        var grams: Double
        var metres: Double
        var layers: Int
        var warnings: [String]
    }

    private static let settingsKey = "PrintSettings"
    private static let lastFolderKey = "LastSaveFolder"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(PrintSettings.self, from: data) {
            settings = s
        } else {
            settings = PrintSettings()
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    var hasSelection: Bool { !selection.isEmpty }
    var problems: [String] { PlateCheck.problems(models) }
    var engineInstalled: Bool { Slicer.findEngine() != nil }

    func model(_ id: UUID) -> PlacedModel? { models.first { $0.id == id } }

    // MARK: Models

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MeshLoader.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "Choose STL, OBJ or 3MF models to add to the bed"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func add(urls: [URL]) {
        recordUndo(urls.count == 1 ? "Add Model" : "Add Models")
        var added = Set<UUID>()
        for url in urls {
            do {
                let mesh = try MeshLoader.load(url: url)
                var model = PlacedModel(name: url.deletingPathExtension().lastPathComponent, mesh: mesh)
                model.position = freeSpot(for: model)
                models.append(model)
                added.insert(model.id)
                recent.add(url)
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            } catch {
                errorMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        recentFiles = recent.urls
        if !added.isEmpty { selection = added }
        changed()
    }

    // MARK: Recent files

    private let recent = RecentFiles()
    /// Model files added lately, newest first, for File > Open Recent.
    @Published private(set) var recentFiles: [URL] = RecentFiles().urls

    /// Adds a recent file to the bed again; drops it from the list if it has gone.
    func openRecent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            recent.remove(url)
            recentFiles = recent.urls
            errorMessage = "\(url.lastPathComponent) isn't at \(url.deletingLastPathComponent().path) any more, so it's been taken off the list."
            return
        }
        add(urls: [url])
    }

    func clearRecentFiles() {
        recent.clear()
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentFiles = []
    }

    /// The free spot nearest the centre of the bed. When there's none, to the
    /// right of the others, where it shows red as off the bed.
    private func freeSpot(for model: PlacedModel) -> SIMD2<Float> {
        guard !models.isEmpty else { return .zero }
        if let spot = PlateCheck.freeSpot(for: model, near: .zero, among: models) { return spot }
        let used = models.map(\.placedBounds).reduce(models[0].placedBounds) { $0.union($1) }
        return SIMD2(used.max.x + 5 + model.placedBounds.size.x / 2, 0)
    }

    // MARK: Undo

    private struct Snapshot {
        var models: [PlacedModel]
        var selection: Set<UUID>
    }

    /// Call before changing the bed: Undo puts it back as it is now.
    func recordUndo(_ action: String) {
        guard let undoManager else { return }
        let before = Snapshot(models: models, selection: selection)
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.restore(before, action: action) }
        }
        undoManager.setActionName(action)
    }

    private func restore(_ snapshot: Snapshot, action: String) {
        recordUndo(action)  // while undoing, this registers the redo
        models = snapshot.models
        selection = snapshot.selection.filter { id in models.contains { $0.id == id } }
        layFlatMode = false
        changed()
    }

    // MARK: Selection

    func select(_ id: UUID?) { selection = id.map { [$0] } ?? [] }

    /// Shift- or ⌘-click: adds the model to the selection, or takes it out.
    func toggleSelection(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    func selectAll() { selection = Set(models.map(\.id)) }

    // MARK: Editing

    /// Applies `body` to each selected model, as one undoable action.
    func updateSelected(_ action: String, _ body: (inout PlacedModel) -> Void) {
        guard hasSelection else { return }
        recordUndo(action)
        for i in models.indices where selection.contains(models[i].id) { body(&models[i]) }
        changed()
    }

    /// Changes one model, from the side panel's fields. Does nothing if it has gone.
    func update(_ id: UUID, _ action: String, _ body: (inout PlacedModel) -> Void) {
        guard let i = models.firstIndex(where: { $0.id == id }) else { return }
        recordUndo(action)
        body(&models[i])
        changed()
    }

    /// Adds a copy of each selected model beside it and selects the copies.
    func duplicateSelected() {
        let originals = models.filter { selection.contains($0.id) }
        guard !originals.isEmpty else { return }
        recordUndo("Duplicate")
        var copies = Set<UUID>()
        for original in originals {
            var copy = original.duplicated()
            guard let spot = PlateCheck.freeSpot(for: copy, near: original.position, among: models) else {
                errorMessage = "There's no room left on the bed for another \(original.name)."
                break
            }
            copy.position = spot
            models.append(copy)
            copies.insert(copy.id)
        }
        if !copies.isEmpty { selection = copies }
        changed()
    }

    /// Lays out every model on the bed, centred, 5 mm apart.
    func arrange() {
        guard !models.isEmpty else { return }
        recordUndo("Arrange All")
        let result = PlateCheck.arrange(models)
        models = result.models
        changed()
        if result.unplaced > 0 {
            errorMessage = result.unplaced == 1
                ? "One model doesn't fit on the bed with the others; it's been left beside the bed."
                : "\(result.unplaced) models don't fit on the bed with the others; they've been left beside the bed."
        }
    }

    func deleteSelected() {
        guard hasSelection else { return }
        recordUndo(selection.count == 1 ? "Delete Model" : "Delete Models")
        models.removeAll { selection.contains($0.id) }
        selection = []
        changed()
    }

    /// Removes every model, after asking.
    func clearBed() {
        guard !models.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = models.count == 1 ? "Remove the model from the bed?" : "Remove all \(models.count) models from the bed?"
        alert.informativeText = "You can undo this with Edit > Undo."
        alert.addButton(withTitle: "Clear Bed").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        recordUndo("Clear Bed")
        models.removeAll()
        selection = []
        changed()
    }

    func rotateSelected(axis: SIMD3<Float>, degrees: Float = 90) {
        updateSelected("Rotate") { $0.rotate(degrees: degrees, axis: axis) }
    }

    /// Moves the selection to the middle of the bed: one model, or a group kept together.
    func centerSelected() {
        let chosen = models.filter { selection.contains($0.id) }
        guard let first = chosen.first else { return }
        let b = chosen.dropFirst().reduce(first.placedBounds) { $0.union($1.placedBounds) }
        let shift = -SIMD2(b.center.x, b.center.y)
        updateSelected("Centre on Bed") { $0.position = SIMD2(($0.position.x + shift.x).rounded(), ($0.position.y + shift.y).rounded()) }
    }

    func resetSelected() {
        updateSelected("Reset Rotation and Scale") {
            $0.rotation = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
            $0.scale = 1
        }
    }

    func layFlat(id: UUID, worldNormal: SIMD3<Float>) {
        select(id)
        updateSelected("Lay Flat") { $0.layFlat(worldNormal: worldNormal) }
        layFlatMode = false
    }

    /// Starts a drag of the selected models: one undo step for the whole drag.
    func beginMove() { recordUndo("Move") }

    /// Puts models where a drag has taken them.
    func setPositions(_ positions: [UUID: SIMD2<Float>]) {
        for i in models.indices {
            if let p = positions[models[i].id] { models[i].position = p }
        }
        changed()
    }

    /// Fits the selected model to the largest size that stays on the bed, centred.
    func scaleSelectedToFit() {
        guard let id = selectedID else { return }
        update(id, "Scale to Fit Bed") { m in
            let size = m.source.transformed(by: simd_float4x4(m.rotation)).bounds.size
            let fit = min((GuiderII.bedWidth - 4) / size.x, (GuiderII.bedDepth - 4) / size.y, (GuiderII.maxHeight - 1) / size.z)
            m.scale = max(0.01, fit)
            m.position = .zero
        }
    }

    private func changed() {
        lastSlice = nil
        clearPreview()
        revision += 1
        scheduleEstimate()
    }

    // MARK: Print time estimate

    /// How long the plate will take, from a background slice after each change.
    @Published private(set) var estimate: Slicer.Estimate?
    /// True from a change until its estimate arrives; `estimate` is then the old one.
    @Published private(set) var estimateIsStale = false
    private var estimateTask: Task<Void, Never>?

    /// Re-estimates a second after the last change, cancelling any estimate still running.
    private func scheduleEstimate() {
        estimateTask?.cancel()
        guard !models.isEmpty, problems.isEmpty, engineInstalled else {
            estimate = nil
            estimateIsStale = false
            return
        }
        estimateIsStale = true
        let models = self.models, settings = self.settings
        estimateTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            // Off the main thread; a newer change cancels it, which stops the slicer.
            let work = Task.detached(priority: .utility) {
                try await Slicer.estimate(mesh: PlateCheck.mergedMesh(models), settings: settings)
            }
            let result = try? await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.estimate = result
            self.estimateIsStale = false
        }
    }

    private func useForEstimate(_ out: SliceOutput) {
        estimateTask?.cancel()
        estimate = Slicer.Estimate(printSeconds: out.printSeconds, filamentMM: out.filamentMM, layerCount: out.layerCount)
        estimateIsStale = false
    }

    // MARK: Slicing

    /// Checks the plate, then slices it. Nil after showing an error.
    private func slicePlate() async -> SliceOutput? {
        let mesh = PlateCheck.mergedMesh(models)
        let thumbnail = ThumbnailRenderer.bmp(for: mesh)
        let settings = self.settings
        isSlicing = true
        defer { isSlicing = false }
        do {
            let out = try await Slicer.slice(mesh: mesh, settings: settings, thumbnailBMP: thumbnail)
            setPreview(out.toolpath)
            useForEstimate(out)
            return out
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private var plateName: String { models.count == 1 ? models[0].name : "Plate" }

    private var plateReady: Bool {
        guard !models.isEmpty, !isSlicing, sendProgress == nil else { return false }
        if let p = problems.first {
            errorMessage = p
            return false
        }
        return true
    }

    private func summary(_ out: SliceOutput, done: String) -> SliceSummary {
        SliceSummary(done: done, seconds: out.printSeconds,
                     grams: out.filamentGrams(density: settings.material.density),
                     metres: out.filamentMM / 1000, layers: out.layerCount, warnings: out.warnings)
    }

    func sliceAndSave() {
        guard plateReady else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gx") ?? .data]
        panel.nameFieldStringValue = plateName + ".gx"
        panel.message = "Save the print file for the Guider II"
        if let folder = UserDefaults.standard.string(forKey: Self.lastFolderKey) {
            panel.directoryURL = URL(fileURLWithPath: folder)
        } else {
            let models = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/3d Models")
            if FileManager.default.fileExists(atPath: models.path) { panel.directoryURL = models }
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: Self.lastFolderKey)

        Task {
            guard let out = await slicePlate() else { return }
            do {
                try out.gx.write(to: url, options: .atomic)
                lastSlice = summary(out, done: "Saved \(url.lastPathComponent)")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Printer

    /// Upload progress, 0…1, while a file is going to the printer.
    @Published var sendProgress: Double?

    var printerHost: String {
        get { UserDefaults.standard.string(forKey: FlashForgePrinter.hostKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: FlashForgePrinter.hostKey) }
    }

    /// Slices, asks whether to start printing, then sends the file over Wi-Fi.
    func sliceAndSend() {
        guard plateReady else { return }
        let name = plateName + ".gx"
        isSlicing = true
        Task {
            do {
                // Find the printer and check it's free before spending time slicing.
                if printerHost.isEmpty {
                    let found = await FlashForgePrinter.discover()
                    guard found.count == 1 else {
                        isSlicing = false
                        errorMessage = found.isEmpty
                            ? "No printer found on the network. Check the Guider II is switched on and connected to Wi-Fi, or type its address in Settings (⌘,)."
                            : "Found several printers. Choose one in Settings (⌘,)."
                        return
                    }
                    printerHost = found[0].host
                }
                let host = printerHost
                let status = try await FlashForgePrinter.status(host: host)
                guard status.isReady else { throw PrinterError.busy(status.summary) }
                isSlicing = false

                guard let out = await slicePlate() else { return }
                let s = summary(out, done: "")
                let alert = NSAlert()
                alert.messageText = "Send \(FlashForgePrinter.safeFileName(name)) to the Guider II?"
                alert.informativeText = "\(StatusBar.duration(s.seconds)), \(String(format: "%.1f m (%.0f g)", s.metres, s.grams)) of \(settings.material.rawValue), nozzle \(settings.nozzleTemp) °C, bed \(settings.bedTemp) °C.\n\nMake sure the bed is clear before printing."
                alert.addButton(withTitle: "Send and Print")
                alert.addButton(withTitle: "Send Only")
                alert.addButton(withTitle: "Cancel")
                let answer = alert.runModal()
                guard answer != .alertThirdButtonReturn else { return }
                let startPrint = answer == .alertFirstButtonReturn

                sendProgress = 0
                defer { sendProgress = nil }
                try await FlashForgePrinter.send(out.gx, as: name, to: host, startPrint: startPrint) { p in
                    Task { @MainActor in
                        if self.sendProgress != nil { self.sendProgress = p }
                    }
                }
                lastSlice = summary(out, done: startPrint ? "Printing \(name)" : "Sent \(name) to the printer")
            } catch {
                isSlicing = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
