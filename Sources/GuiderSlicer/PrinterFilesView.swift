import AppKit
import GuiderCore
import SwiftUI
import UniformTypeIdentifiers

/// What's stored on the printer, for the Printer Files window.
@MainActor
final class PrinterFiles: ObservableObject {
    @Published private(set) var files: [String] = []
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    @Published private(set) var info: PrinterInfo?
    @Published private(set) var status: PrinterStatus?
    @Published private(set) var loading = false
    @Published private(set) var uploadProgress: Double?
    @Published var selection: String?
    @Published var errorMessage: String?

    private var host: String {
        get { UserDefaults.standard.string(forKey: FlashForgePrinter.hostKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: FlashForgePrinter.hostKey) }
    }

    /// The printer's address, searching the network the first time.
    private func resolvedHost() async throws -> String {
        if !host.isEmpty { return host }
        let found = await FlashForgePrinter.discover()
        guard found.count == 1 else {
            throw PrinterError.noAddress
        }
        host = found[0].host
        return host
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let host = try await resolvedHost()
            if info == nil { info = try await FlashForgePrinter.info(host: host) }
            status = try await FlashForgePrinter.status(host: host)
            files = try await FlashForgePrinter.files(host: host)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            if let s = selection, !files.contains(s) { selection = nil }
            let missing = files.filter { thumbnails[$0] == nil }
            if !missing.isEmpty {
                let bmps = try await FlashForgePrinter.thumbnails(host: host, paths: missing)
                for (path, data) in bmps { thumbnails[path] = NSImage(data: data) }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Status only, for the periodic update while the window is open.
    func refreshStatus() async {
        guard !loading, uploadProgress == nil, !host.isEmpty else { return }
        status = try? await FlashForgePrinter.status(host: host)
    }

    func printSelected() {
        guard let path = selection else { return }
        let alert = NSAlert()
        alert.messageText = "Print \(Self.displayName(path))?"
        alert.informativeText = "Make sure the bed is clear before printing."
        alert.addButton(withTitle: "Print")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do {
                try await FlashForgePrinter.print(host: try await resolvedHost(), path: path)
                await refreshStatus()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Sends .gx files from the Mac to the printer without printing them.
    func uploadFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gx") ?? .data]
        panel.allowsMultipleSelection = true
        panel.message = "Choose .gx files to copy to the printer"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task {
            do {
                let host = try await resolvedHost()
                for (i, url) in urls.enumerated() {
                    let data = try Data(contentsOf: url)
                    uploadProgress = Double(i) / Double(urls.count)
                    let count = Double(urls.count)
                    try await FlashForgePrinter.send(data, as: url.lastPathComponent, to: host, startPrint: false) { p in
                        Task { @MainActor in
                            if self.uploadProgress != nil { self.uploadProgress = (Double(i) + p) / count }
                        }
                    }
                }
                uploadProgress = nil
                await refresh()
                selection = urls.last.map { "/data/" + FlashForgePrinter.safeFileName($0.lastPathComponent) }
            } catch {
                uploadProgress = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    static func displayName(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}

struct PrinterFilesView: View {
    @StateObject private var model = PrinterFiles()
    @State private var filter = ""

    private var shown: [String] {
        filter.isEmpty ? model.files : model.files.filter { PrinterFiles.displayName($0).localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.files.isEmpty {
                VStack(spacing: 8) {
                    if model.loading { ProgressView() }
                    Text(model.loading ? "Reading the printer…" : "No files on the printer")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(shown, id: \.self) { path in
                            FileCard(name: PrinterFiles.displayName(path), image: model.thumbnails[path],
                                     selected: model.selection == path)
                                .onTapGesture(count: 2) {
                                    model.selection = path
                                    model.printSelected()
                                }
                                .onTapGesture { model.selection = path }
                        }
                    }
                    .padding(12)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 380)
        .searchable(text: $filter, placement: .toolbar, prompt: "Filter")
        .toolbar {
            ToolbarItemGroup {
                Button { model.uploadFromDisk() } label: { Label("Upload", systemImage: "square.and.arrow.up") }
                    .help("Copy .gx files from this Mac to the printer")
                    .disabled(model.uploadProgress != nil)
                Button { Task { await model.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Read the printer's files again (⌘R)")
                    .keyboardShortcut("r")
                    .disabled(model.loading)
            }
        }
        .task {
            await model.refresh()
            // Keep the status line current while the window is open.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                await model.refreshStatus()
            }
        }
        .alert("Printer", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "printer.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.info?.name ?? "Printer").font(.headline)
                if let s = model.status {
                    Text(statusLine(s)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            if model.loading { ProgressView().controlSize(.small) }
            Text("\(model.files.count) file\(model.files.count == 1 ? "" : "s")").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func statusLine(_ s: PrinterStatus) -> String {
        var parts = [s.summary]
        if let n = s.nozzleTemp { parts.append("Nozzle \(n) °C" + (s.nozzleTarget.map { $0 > 0 ? " → \($0)" : "" } ?? "")) }
        if let b = s.bedTemp { parts.append("Bed \(b) °C" + (s.bedTarget.map { $0 > 0 ? " → \($0)" : "" } ?? "")) }
        return parts.joined(separator: " · ")
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let p = model.uploadProgress {
                Text("Uploading…")
                ProgressView(value: p).frame(width: 160)
            } else {
                Text("To delete files, use the printer's screen: it doesn't accept deleting over the network.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let s = model.status, !s.isReady {
                Text("Printer busy: \(s.summary)")
                    .font(.caption).foregroundStyle(.orange).lineLimit(1)
            } else if model.selection == nil, !model.files.isEmpty {
                Text("Select a file to print it").font(.caption).foregroundStyle(.secondary)
            }
            Button("Print") { model.printSelected() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.selection == nil || model.status?.isReady != true)
                .help(model.status?.isReady == false ? "The printer is busy" : "Print the selected file")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct FileCard: View {
    let name: String
    let image: NSImage?
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.black)
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(4 / 3, contentMode: .fit)
                } else {
                    Image(systemName: "cube").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            Text(name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.25) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2))
        .contentShape(Rectangle())
    }
}
