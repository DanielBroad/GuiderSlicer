import GuiderCore
import simd
import SwiftUI

struct SettingsPanel: View {
    @ObservedObject var store: PlateStore

    var body: some View {
        Form {
            modelSection

            Section("Print") {
                Picker("Material", selection: $store.settings.material) {
                    ForEach(Material.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Quality", selection: $store.settings.quality) {
                    ForEach(Quality.allCases) { q in
                        Text("\(q.rawValue) (\(String(format: "%.2f", q.layerHeight)) mm)").tag(q)
                    }
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Infill")
                        Spacer()
                        Text("\(store.settings.infillPercent)%").monospacedDigit()
                    }
                    Slider(value: Binding(get: { Double(store.settings.infillPercent) },
                                          set: { store.settings.infillPercent = Int($0.rounded()) }),
                           in: 0...100, step: 5)
                }
                Stepper("Walls: \(store.settings.shells)", value: $store.settings.shells, in: 1...6)
                    .help("Outlines round each layer: more walls make a stronger part")
            }

            Section("Support and adhesion") {
                Picker("Supports", selection: $store.settings.supports) {
                    ForEach(SupportMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Bed adhesion", selection: $store.settings.adhesion) {
                    ForEach(Adhesion.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Skirt", isOn: $store.settings.skirt)
                    .help("Print an outline round the models first, to get the filament flowing")
            }

            Section("Temperature and speed") {
                Stepper("Nozzle: \(store.settings.nozzleTemp) °C", value: $store.settings.nozzleTemp,
                        in: PrintSettings.nozzleTempRange, step: 5)
                Stepper("Bed: \(store.settings.bedTemp) °C", value: $store.settings.bedTemp,
                        in: PrintSettings.bedTempRange, step: 5)
                Stepper("Speed: \(store.settings.printSpeed) mm/s", value: $store.settings.printSpeed,
                        in: PrintSettings.speedRange, step: 10)
            }

            Section("Calibration") {
                Stepper(String(format: "Z offset: %+.2f mm", store.settings.zOffset), value: $store.settings.zOffset,
                        in: PrintSettings.zOffsetRange, step: 0.05)
                    .help("Raise the nozzle if first layers come out squashed")
                Button("Restore Defaults") { store.settings = PrintSettings() }
                    .help("Put every print setting back to its default, PLA included")
            }
        }
        .formStyle(.grouped)
    }

    /// Always shown, so the sections below don't jump as the selection changes.
    @ViewBuilder private var modelSection: some View {
        Section("Model") {
            if let id = store.selectedID, let model = store.model(id) {
                Text(model.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                // Looked up by id on every read and write, so a model that has
                // just been deleted can't be indexed after it's gone.
                PositionField(label: "X", value: Binding(
                    get: { store.model(id)?.position.x ?? 0 },
                    set: { v in store.update(id, "Move") { $0.position.x = v } }))
                PositionField(label: "Y", value: Binding(
                    get: { store.model(id)?.position.y ?? 0 },
                    set: { v in store.update(id, "Move") { $0.position.y = v } }))
                HStack {
                    Text("Scale")
                    Spacer()
                    TextField("", value: Binding(
                        get: { Double((store.model(id)?.scale ?? 1) * 100) },
                        set: { v in store.update(id, "Scale") { $0.scale = Float(max(1, min(10000, v)) / 100) } }),
                              format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 70)
                        .multilineTextAlignment(.trailing)
                    Text("%")
                }
                Button("Scale to Fit Bed") { store.scaleSelectedToFit() }
            } else if store.selection.count > 1 {
                Text("\(store.selection.count) models selected")
                Text("Drag one to move them together. Shift-click to add or remove one.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if store.models.isEmpty {
                Text("No models on the bed").foregroundStyle(.secondary)
            } else {
                Text("\(store.models.count) model\(store.models.count == 1 ? "" : "s") on the bed")
                Text("Click one to edit it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PositionField: View {
    let label: String
    @Binding var value: Float

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", value: Binding(get: { Double(value) }, set: { value = Float($0) }),
                      format: .number.precision(.fractionLength(0...1)))
                .frame(width: 70)
                .multilineTextAlignment(.trailing)
            Text("mm")
        }
    }
}
