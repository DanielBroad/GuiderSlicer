import Foundation

/// Writes FlashForge's .gx container: a 58-byte header, an 80×60 BMP preview
/// for the printer's screen, then the G-code.
///
/// Header layout (little-endian), confirmed against FlashPrint 5 output for the Guider II:
///   0   16 bytes  "xgcode 1.0\n" padded with zeros
///   16  u32       BMP offset (58)
///   20  u32       G-code offset
///   24  u32       G-code offset (repeated)
///   28  u32       print time, seconds
///   32  u32       filament used, right extruder, mm
///   36  u32       filament used, left extruder, mm
///   40  u16       multi-extruder type (11 on the Guider II)
///   42  u16       layer height, microns
///   44  u16       unknown (0)
///   46  u16       perimeter shells
///   48  u16       print speed, mm/s
///   50  u16       bed temperature, °C
///   52  u16       right extruder temperature, °C
///   54  u16       left extruder temperature, °C (FlashPrint 5 repeats the right one)
///   56  u8        right extruder material (0 ABS, 1 PLA)
///   57  u8        left extruder material (0xFF: none)
public enum GXWriter {
    public static let magic = "xgcode 1.0\n"
    public static let headerSize = 58

    public struct Header: Equatable, Sendable {
        public var printSeconds: UInt32
        public var filamentMM: UInt32
        public var layerHeightMicrons: UInt16
        public var shells: UInt16
        public var printSpeed: UInt16
        public var bedTemp: UInt16
        public var nozzleTemp: UInt16
        public var materialCode: UInt8

        public init(printSeconds: UInt32, filamentMM: UInt32, layerHeightMicrons: UInt16, shells: UInt16,
                    printSpeed: UInt16, bedTemp: UInt16, nozzleTemp: UInt16, materialCode: UInt8) {
            self.printSeconds = printSeconds
            self.filamentMM = filamentMM
            self.layerHeightMicrons = layerHeightMicrons
            self.shells = shells
            self.printSpeed = printSpeed
            self.bedTemp = bedTemp
            self.nozzleTemp = nozzleTemp
            self.materialCode = materialCode
        }

        public init(settings: PrintSettings, printSeconds: Int, filamentMM: Double) {
            self.init(
                printSeconds: UInt32(clamping: printSeconds),
                filamentMM: UInt32(clamping: Int(filamentMM.rounded())),
                layerHeightMicrons: UInt16(clamping: Int((settings.quality.layerHeight * 1000).rounded())),
                shells: UInt16(clamping: settings.shells),
                printSpeed: UInt16(clamping: settings.printSpeed),
                bedTemp: UInt16(clamping: settings.bedTemp),
                nozzleTemp: UInt16(clamping: settings.nozzleTemp),
                materialCode: settings.material.gxCode)
        }
    }

    public static func data(header h: Header, thumbnailBMP bmp: Data, gcode: String) -> Data {
        var d = Data(magic.utf8)
        d.append(Data(count: 16 - d.count))
        let gcodeOffset = UInt32(headerSize + bmp.count)
        appendLE(&d, UInt32(headerSize))
        appendLE(&d, gcodeOffset)
        appendLE(&d, gcodeOffset)
        appendLE(&d, h.printSeconds)
        appendLE(&d, h.filamentMM)
        appendLE(&d, UInt32(0))
        appendLE(&d, UInt16(11))
        appendLE(&d, h.layerHeightMicrons)
        appendLE(&d, UInt16(0))
        appendLE(&d, h.shells)
        appendLE(&d, h.printSpeed)
        appendLE(&d, h.bedTemp)
        appendLE(&d, h.nozzleTemp)
        appendLE(&d, h.nozzleTemp)
        d.append(h.materialCode)
        d.append(0xFF)
        assert(d.count == headerSize)
        d.append(bmp)
        d.append(Data(gcode.utf8))
        return d
    }

    /// Reads a .gx header back; used by tests and to check existing files.
    public static func parseHeader(_ d: Data) -> (header: Header, bmp: Data, gcode: Data)? {
        guard d.count >= headerSize, d.prefix(magic.utf8.count) == Data(magic.utf8) else { return nil }
        func u32(_ o: Int) -> UInt32 { d.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) } }
        func u16(_ o: Int) -> UInt16 { d.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt16.self)) } }
        let bmpOffset = Int(u32(16)), gcodeOffset = Int(u32(24))
        guard bmpOffset <= gcodeOffset, gcodeOffset <= d.count else { return nil }
        let h = Header(printSeconds: u32(28), filamentMM: u32(32), layerHeightMicrons: u16(42), shells: u16(46),
                       printSpeed: u16(48), bedTemp: u16(50), nozzleTemp: u16(52), materialCode: d[d.startIndex + 56])
        return (h, d.subdata(in: bmpOffset..<gcodeOffset), d.subdata(in: gcodeOffset..<d.count))
    }
}

/// 24-bit uncompressed BMP, the format of the .gx preview.
public enum BMP {
    public static let thumbnailWidth = 80
    public static let thumbnailHeight = 60

    /// `rgba` is top-down rows of RGBA bytes, `width * height * 4` long.
    public static func data(width: Int, height: Int, rgba: [UInt8]) -> Data {
        precondition(rgba.count == width * height * 4)
        let rowSize = (width * 3 + 3) / 4 * 4
        let imageSize = rowSize * height
        var d = Data()
        d.append(contentsOf: Array("BM".utf8))
        appendLE(&d, UInt32(54 + imageSize))
        appendLE(&d, UInt32(0))
        appendLE(&d, UInt32(54))
        appendLE(&d, UInt32(40))
        appendLE(&d, Int32(width))
        appendLE(&d, Int32(height))
        appendLE(&d, UInt16(1))
        appendLE(&d, UInt16(24))
        appendLE(&d, UInt32(0))
        appendLE(&d, UInt32(imageSize))
        appendLE(&d, Int32(2835))
        appendLE(&d, Int32(2835))
        appendLE(&d, UInt32(0))
        appendLE(&d, UInt32(0))
        let pad = [UInt8](repeating: 0, count: rowSize - width * 3)
        for row in (0..<height).reversed() {  // BMP rows run bottom-up
            for col in 0..<width {
                let i = (row * width + col) * 4
                d.append(contentsOf: [rgba[i + 2], rgba[i + 1], rgba[i]])
            }
            d.append(contentsOf: pad)
        }
        return d
    }

    /// A plain black preview, used when no rendered thumbnail is available.
    public static func blankThumbnail() -> Data {
        data(width: thumbnailWidth, height: thumbnailHeight,
             rgba: [UInt8](repeating: 0, count: thumbnailWidth * thumbnailHeight * 4))
    }
}
