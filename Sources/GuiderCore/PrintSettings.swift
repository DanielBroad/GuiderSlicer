import Foundation

public enum Material: String, CaseIterable, Codable, Identifiable, Sendable {
    case pla = "PLA"
    case petg = "PETG"
    case abs = "ABS"
    case tpu = "TPU"

    public var id: String { rawValue }

    public var defaultNozzleTemp: Int {
        switch self {
        case .pla: return 210
        case .petg: return 240
        case .abs: return 230
        case .tpu: return 230  // FlashPrint 5's TPU profile (Flashforge TPU 95A)
        }
    }

    public var defaultBedTemp: Int {
        switch self {
        case .pla: return 40   // FlashPrint 5's Guider II PLA default, as in FlashPrint 5 files from 2024
        case .petg: return 70
        case .abs: return 105
        case .tpu: return 50
        }
    }

    /// Part-cooling fan speed in percent (the Guider II fan is on/off).
    var fanPercent: Int {
        switch self {
        case .pla: return 100
        case .petg: return 50
        case .abs: return 0
        case .tpu: return 100
        }
    }

    /// Infill print speed in mm/s. TPU is flexible and buckles in the
    /// extruder if pushed fast: FlashPrint's TPU profile uses 20 mm/s.
    public var defaultSpeed: Int {
        switch self {
        case .tpu: return 20
        case .pla, .petg, .abs: return 80
        }
    }

    /// Material byte in the .gx header. FlashPrint writes 0 for ABS and 1 for
    /// PLA, and its profiles give TPU material ID 4. Its code for PETG is
    /// unknown, so PETG uses PLA's; the printer only shows it on screen.
    var gxCode: UInt8 {
        switch self {
        case .abs: return 0
        case .pla, .petg: return 1
        case .tpu: return 4
        }
    }

    /// Filament density in g/cm³, for the weight estimate.
    public var density: Double {
        switch self {
        case .pla: return 1.24
        case .petg: return 1.27
        case .abs: return 1.04
        case .tpu: return 1.12
        }
    }
}

public enum Quality: String, CaseIterable, Codable, Identifiable, Sendable {
    case fine = "Fine"
    case standard = "Standard"
    case fast = "Fast"
    case draft = "Draft"

    public var id: String { rawValue }

    public var layerHeight: Double {
        switch self {
        case .fine: return 0.12
        case .standard: return 0.18
        case .fast: return 0.25
        case .draft: return 0.30
        }
    }
}

public enum SupportMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case none = "None"
    case buildPlateOnly = "From bed only"
    case everywhere = "Everywhere"

    public var id: String { rawValue }
}

public enum Adhesion: String, CaseIterable, Codable, Identifiable, Sendable {
    case none = "None"
    case brim = "Brim"
    case raft = "Raft"

    public var id: String { rawValue }
}

/// Everything the user can change. Kept deliberately short, like FlashPrint's basic mode.
public struct PrintSettings: Codable, Equatable, Sendable {
    public var material: Material = .pla {
        didSet {
            if material != oldValue {
                nozzleTemp = material.defaultNozzleTemp
                bedTemp = material.defaultBedTemp
                printSpeed = material.defaultSpeed
            }
        }
    }
    public var quality: Quality = .standard
    public var infillPercent: Int = 15
    public var shells: Int = 2
    public var supports: SupportMode = .none
    public var adhesion: Adhesion = .none
    /// An outline round the models on the first layer, to prime the nozzle.
    public var skirt: Bool = true
    public var nozzleTemp: Int = Material.pla.defaultNozzleTemp
    public var bedTemp: Int = Material.pla.defaultBedTemp
    /// Print speed for infill, mm/s; walls run slower (see GuiderProfile).
    public var printSpeed: Int = 80
    /// Added to every Z: positive lifts the nozzle if first layers are squashed.
    public var zOffset: Double = 0

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case material, quality, infillPercent, shells, supports, adhesion, skirt
        case nozzleTemp, bedTemp, printSpeed, zOffset
    }

    /// Missing or unknown values fall back to the defaults, so settings saved
    /// by an older version still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PrintSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        material = value(.material, d.material)
        quality = value(.quality, d.quality)
        infillPercent = value(.infillPercent, d.infillPercent)
        shells = value(.shells, d.shells)
        supports = value(.supports, d.supports)
        // Older versions stored "None (skirt)" here: it fails to decode, so it
        // becomes .none with the skirt on, which is what it meant.
        adhesion = value(.adhesion, d.adhesion)
        skirt = value(.skirt, d.skirt)
        nozzleTemp = value(.nozzleTemp, d.nozzleTemp)
        bedTemp = value(.bedTemp, d.bedTemp)
        printSpeed = value(.printSpeed, d.printSpeed)
        zOffset = value(.zOffset, d.zOffset)
    }

    public static let nozzleTempRange = 170...240  // Guider II hot end maximum is 240 °C
    public static let bedTempRange = 0...110
    public static let speedRange = 10...120
    public static let zOffsetRange = -0.5...0.5
}
