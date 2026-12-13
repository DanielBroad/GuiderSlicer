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

## Build

```bash
swift test
./scripts/build-app.sh            # build/GuiderSlicer.app
./scripts/build-app.sh --install  # and copy it to /Applications
```

## Using it

- **Add models:** ⌘O, or drop STL, OBJ or 3MF files on the window.
- **Move:** drag a model. Drag empty space to orbit the view, and scroll to zoom.
- **Lay flat:** choose Lay Flat (⌥⌘F), then click the face that should sit on the bed.
- **Rotate:** turn 90° about X, Y or Z (⌘1, ⌘2, ⌘3); Centre on Bed is ⌘K. Scale from the side panel.
- **Slice and Save:** ⌘E writes the `.gx`. Copy it to a USB stick for the printer.

Models turn red when they overhang the bed or are too tall.

## Not yet

- Sending the file to the printer over Wi-Fi.
- A layer-by-layer preview of the sliced file.
- The `.gx` material code for PETG. It is unknown, so PETG prints are labelled
  PLA on the printer's screen.
