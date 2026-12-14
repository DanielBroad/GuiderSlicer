import SwiftUI

/// Help > Mouse and Keyboard Controls: how to work the 3D view, and the shortcuts.
struct ControlsView: View {
    private static let groups: [(title: String, rows: [(String, String)])] = [
        ("3D view", [
            ("Drag a model", "Move it (all selected models move together)"),
            ("Drag empty space", "Pan the view"),
            ("Right-drag, or ⌥-drag", "Rotate the view"),
            ("Scroll, or pinch", "Zoom"),
            ("⌘0 · ⌘1 · ⌘2 · ⌘3", "Reset view · Top · Front · Side"),
        ]),
        ("Selecting", [
            ("Click a model", "Select it"),
            ("Shift-click or ⌘-click", "Add a model to the selection, or take it out"),
            ("Click empty space, or Esc", "Select nothing"),
            ("⌘A", "Select all"),
        ]),
        ("Editing", [
            ("⌘Z · ⇧⌘Z", "Undo · Redo"),
            ("⌘D", "Duplicate"),
            ("⌫", "Delete the selected models"),
            ("⌘K", "Centre on the bed"),
            ("⌥⌘F", "Lay Flat: then click the face to put down"),
            ("⌥⌘1 · ⌥⌘2 · ⌥⌘3", "Rotate 90° about X · Y · Z"),
            ("⇧⌘A", "Arrange all models"),
            ("⇧⌘⌫", "Clear the bed"),
        ]),
        ("Files and printing", [
            ("⌘O", "Add models"),
            ("⌘L", "Layer preview (↑ and ↓ step through the layers)"),
            ("⌘S", "Save a print file, for a USB stick"),
            ("⌘P", "Print over Wi-Fi"),
            ("⇧⌘P", "Files on the printer"),
        ]),
    ]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(Self.groups, id: \.title) { group in
                GridRow {
                    Text(group.title).font(.headline).gridCellColumns(2)
                }
                .padding(.top, group.title == Self.groups[0].title ? 0 : 10)
                ForEach(group.rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).monospacedDigit().foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(row.1)
                    }
                }
            }
        }
        .padding(20)
        .fixedSize()
    }
}
