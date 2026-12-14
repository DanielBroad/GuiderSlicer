# GuiderSlicer

A small, native Apple silicon replacement for FlashPrint, for one printer: the
FlashForge Guider II. Open a model, place it on the bed, pick a handful of
settings, and save a `.gx` file the printer accepts.

FlashPrint for Mac is Intel-only, its last release (5.8.7) is final, and macOS 28
removes the Rosetta support it needs.

## How it works

- **Window and placement:** SwiftUI and SceneKit. The bed is the Guider II's
  280 × 250 mm, with a 300 mm build volume.
- **Slicing:** PrusaSlicer's command line, with a Guider II profile generated
  from the settings (`GuiderProfile.swift`). PrusaSlicer must be installed:

  ```bash
  brew install --cask prusaslicer
  ```

- **FlashForge dialect:** PrusaSlicer writes Marlin G-code; `FlashForgeGcode.swift`
  turns it into what FlashPrint 5 writes for the Guider II. It uses FlashPrint's
  start and end sequence (`M118`, `M132`, `G161`/`G162`, `M6`/`M7` waits,
  `M651`/`M652`), absolute extrusion, Z moves no faster than F420, an on/off
  fan, and numbered lines.
- **`.gx` container:** `GXWriter.swift` writes the 58-byte header, the 80 × 60
  BMP preview the printer shows, then the G-code. The header is checked byte for
  byte against a FlashPrint 5 file in the tests.
- **Wi-Fi:** `FlashForgePrinter.swift` speaks FlashPrint's network protocol:
  discovery by a multicast probe to `225.0.0.9:19000`, then `~M…` commands on
  TCP port 8899 (`M601` take control, `M119`/`M27`/`M105` status, `M28 <size>`
  then exactly that many raw bytes, `M29` save, `M661` file list, `M23` print,
  `M602` release, `M662` thumbnail). It refuses to send while the printer is printing.

## Build

```bash
swift test
GUIDER_PRINTER_HOST=192.168.86.37 swift test --filter LivePrinterTests  # read-only checks against the printer
GUIDER_PRINTER_HOST=192.168.86.37 GUIDER_PRINTER_UPLOAD=1 swift test --filter testRealUpload  # uploads a test cube, no print
swift scripts/make-icon.swift     # redraw Resources/AppIcon.icns
./scripts/build-app.sh            # build/GuiderSlicer.app
./scripts/build-app.sh --install  # and copy it to /Applications
```

## Using it

Help → Mouse and Keyboard Controls lists every control and shortcut.

The menus: **File** for files in and out (Add Models, Open Recent, Save Print
File), **Edit** for Undo and changes to the selection, **View** for the camera
and layer preview, **Model** for the selected models (with Arrange All, for the
whole bed, at the bottom), and **Printer** for the Guider II.

- **Add models:** ⌘O, or drop STL, OBJ or 3MF files on the window. Added files go
  in the free space nearest the centre. File → Open Recent lists the last 10,
  newest first; they also show in the Dock menu.
- **View (as FlashPrint):** drag empty space to pan, right-drag to rotate (or
  ⌥-drag on a trackpad), and scroll or pinch to zoom. ⌘0 resets the view; ⌘1,
  ⌘2 and ⌘3 look from the top, front and side.
- **Select:** click a model; Shift- or ⌘-click adds or removes one; ⌘A selects
  all; Esc or a click on empty space selects nothing. Dragging a selected model
  moves the whole selection.
- **Undo:** ⌘Z and ⇧⌘Z undo and redo every change to the bed: adding, deleting,
  moving, rotating, scaling, Lay Flat, Arrange and Clear Bed (⇧⌘⌫, which asks).
- **Edit:** Duplicate (⌘D) puts a copy of each selected model in the nearest free
  space; ⌫ deletes the selection when the bed has focus (in a side panel field it
  edits the text).
- **Model menu:** Centre on Bed (⌘K), Lay Flat (⌥⌘F, then click the face to put
  down), Rotate 90° about X, Y or Z (⌥⌘1, ⌥⌘2, ⌥⌘3), Scale to Fit Bed, Reset
  Rotation and Scale, and Arrange All (⇧⌘A): every model 5 mm apart and centred,
  largest first, turned 90° if that's the only way it fits.
- **Print time:** the status bar shows the estimated time, filament length and
  weight, from a background PrusaSlicer run a second after each change.
- **Materials:** PLA, PETG, ABS and TPU. Choosing one sets its temperatures and
  speed. TPU follows Daniel's FlashPrint 5 profile (Flashforge TPU 95A): 230 °C
  nozzle, 50 °C bed, 20 mm/s with walls at 70%, 10 mm/s first layer, 1.6 mm
  retraction with a 0.2 mm Z-hop, 98% flow, fan on.
- **Side panel:** Model (the selection), Print (material, quality, infill,
  walls), Support and adhesion (supports; bed adhesion None, Brim or Raft; the
  skirt is a separate switch), Temperature and speed, Calibration (Z offset).
- **Save Print File (⌘S):** writes the `.gx`, for a USB stick.
- **Printer → Print (⌘P):** slices, asks whether to start printing, and sends the
  file over Wi-Fi. The printer is found automatically the first time; its address
  is in Printer → Printer Settings, with Find and Test buttons.
- **Printer → Printer Files (⇧⌘P):** the files stored on the printer, with their
  thumbnails and the printer's status. Select one and press Print (or
  double-click it) to print it; Upload copies `.gx` files from the Mac without
  printing. Deleting has to be done on the printer's screen: the firmware
  accepts `M30` but deletes nothing, and no delete command is known.
- **Layer preview:** ⌘L slices and shows the toolpath, coloured by feature
  (walls, infill, top surface, support, skirt). Drag the slider or press ↑ and ↓
  to step through the layers; Edit Models (or ⌘L) goes back. Save and Print
  show the preview too.

Models turn red when they overhang the bed or are too tall.

## Not yet

- The `.gx` material code for PETG. It is unknown, so PETG prints are labelled
  PLA on the printer's screen.
