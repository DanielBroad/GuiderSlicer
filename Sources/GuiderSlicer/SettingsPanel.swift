import GuiderCore
import simd
import SwiftUI

struct SettingsPanel: View {
    @ObservedObject var store: PlateStore

    var body: some View {
        Form {
            if let i = store.selectedIndex {
                Section("Selected model") {
                    PositionField(label: "X", value: Binding(
                        get: { store.models[i].position.x },
                        set: { v in store.updateSelected { $0.position.x = v } }))
                    PositionField(label: "Y", value: Binding(
                        get: { store.models[i].position.y },
                        set: { v in store.updateSelected { $0.position.y = v } }))
                    HStack {
                        Text("Scale")
                        Spacer()
                        TextField("", value: Binding(
                            get: { Double(store.models[i].scale * 100) },
                            set: { v in store.updateSelected { $0.scale = Float(max(1, min(10000, v)) / 100) } }),
                                  format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 70)
                            .multilineTextAlignment(.trailing)
                        Text("%")
                    }
                    Button("Scale to Fit Bed") { store.scaleSelectedToFit() }
                }
            }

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
                Picker("Supports", selection: $store.settings.supports) {
                    ForEach(SupportMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Bed adhesion", selection: $store.settings.adhesion) {
                    ForEach(Adhesion.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Skirt", isOn: $store.settings.skirt)
                    .help("Print an outline round the models first, to get the filament flowing")
            }

            Section("More") {
                Stepper("Walls: \(store.settings.shells)", value: $store.settings.shells, in: 1...6)
                Stepper("Nozzle: \(store.settings.nozzleTemp) °C", value: $store.settings.nozzleTemp,
                        in: PrintSettings.nozzleTempRange, step: 5)
                Stepper("Bed: \(store.settings.bedTemp) °C", value: $store.settings.bedTemp,
                        in: PrintSettings.bedTempRange, step: 5)
                Stepper("Speed: \(store.settings.printSpeed) mm/s", value: $store.settings.printSpeed,
                        in: PrintSettings.speedRange, step: 10)
                Stepper(String(format: "Z offset: %+.2f mm", store.settings.zOffset), value: $store.settings.zOffset,
                        in: PrintSettings.zOffsetRange, step: 0.05)
                    .help("Raise the nozzle if first layers come out squashed")
                Button("Restore Defaults") { store.settings = PrintSettings() }
            }
        }
        .formStyle(.grouped)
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
