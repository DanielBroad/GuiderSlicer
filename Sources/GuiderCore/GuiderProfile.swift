import Foundation

/// The FlashForge Guider II, as FlashPrint drives it.
public enum GuiderII {
    /// Build volume in mm. The firmware's origin is the centre of the bed.
    public static let bedWidth: Float = 280
    public static let bedDepth: Float = 250
    public static let maxHeight: Float = 300

    /// Z moves in FlashPrint's output never exceed F420 (7 mm/s).
    public static let maxZFeed = 420.0
    /// FlashPrint's retraction: 1.3 mm at F1800.
    static let retractLength = 1.3
    static let retractSpeed = 30.0
    static let travelSpeed = 100.0

    /// Start G-code in FlashForge's dialect, copied from FlashPrint 5's Guider II
    /// output. `M118` (print extents) is rewritten by `FlashForgeGcode` after slicing.
    static let startGcode = """
        M118 X0 Y0 Z0 T0
        M140 S[first_layer_bed_temperature] T0
        M104 S[first_layer_temperature] T0
        M104 S0 T1
        M107
        G90
        G28
        M132 X Y Z A B
        G1 Z50.000 F420
        G161 X Y F3300
        M7 T0
        M6 T0
        M651 S255
        M108 T0
        G92 E0
        """

    static let endGcode = """
        M107
        M104 S0 T0
        M140 S0 T0
        G162 Z F1800
        G28 X Y
        M132 X Y A B
        M652
        G91
        M18
        """
}

/// Builds the PrusaSlicer config (.ini) for a print.
public enum GuiderProfile {
    public static func ini(for s: PrintSettings) -> String {
        let layer = s.quality.layerHeight
        let firstLayer = max(0.27, min(0.3, layer * 1.5))
        let fan = s.material.fanPercent
        let infill = max(0, min(100, s.infillPercent))
        let speed = Double(max(PrintSettings.speedRange.lowerBound, min(PrintSettings.speedRange.upperBound, s.printSpeed)))
        let t = MaterialTuning(s.material)

        var c: [(String, String)] = [
            // Machine
            ("bed_shape", "-140x-125,140x-125,140x125,-140x125"),
            ("max_print_height", "300"),
            ("nozzle_diameter", "0.4"),
            ("printer_technology", "FFF"),
            ("gcode_flavor", "marlin"),
            ("use_relative_e_distances", "0"),
            ("use_firmware_retraction", "0"),
            ("autoemit_temperature_commands", "0"),
            ("remaining_times", "0"),
            ("machine_limits_usage", "time_estimate_only"),
            ("machine_max_feedrate_x", "200"),
            ("machine_max_feedrate_y", "200"),
            ("machine_max_feedrate_z", "7"),
            ("machine_max_feedrate_e", "30"),
            ("machine_max_acceleration_x", "1000"),
            ("machine_max_acceleration_y", "1000"),
            ("machine_max_acceleration_z", "100"),
            ("machine_max_acceleration_extruding", "1000"),
            ("machine_max_acceleration_retracting", "1000"),
            ("machine_max_acceleration_travel", "1000"),
            ("arc_fitting", "disabled"),
            ("gcode_label_objects", "disabled"),
            ("gcode_comments", "0"),
            ("binary_gcode", "0"),
            ("thumbnails", ""),
            ("z_offset", fmt(s.zOffset)),
            ("start_gcode", escape(GuiderII.startGcode)),
            ("end_gcode", escape(GuiderII.endGcode)),
            ("before_layer_gcode", ""),
            ("layer_gcode", ""),
            ("toolchange_gcode", ""),

            // Retraction and travel (FlashPrint's values)
            ("retract_length", fmt(t.retractLength)),
            ("retract_speed", fmt(GuiderII.retractSpeed)),
            ("deretract_speed", fmt(GuiderII.retractSpeed)),
            ("retract_lift", "0"),
            ("retract_before_travel", "2"),
            ("retract_layer_change", "1"),
            ("wipe", "0"),
            ("travel_speed", fmt(t.travelSpeed)),
            ("travel_speed_z", "7"),

            // Filament
            ("filament_diameter", "1.75"),
            ("filament_density", fmt(s.material.density)),
            ("filament_type", s.material.rawValue),
            ("extrusion_multiplier", fmt(t.flow)),
            ("temperature", "\(s.nozzleTemp)"),
            ("first_layer_temperature", "\(s.nozzleTemp)"),
            ("bed_temperature", "\(s.bedTemp)"),
            ("first_layer_bed_temperature", "\(s.bedTemp)"),
            ("cooling", fan > 0 ? "1" : "0"),
            ("fan_always_on", fan > 0 ? "1" : "0"),
            ("min_fan_speed", "\(fan)"),
            ("max_fan_speed", "\(fan)"),
            ("bridge_fan_speed", "\(fan)"),
            ("disable_fan_first_layers", "1"),
            ("slowdown_below_layer_time", "8"),
            ("min_print_speed", fmt(t.minSpeed)),

            // Layers and walls
            ("layer_height", fmt(layer)),
            ("first_layer_height", fmt(firstLayer)),
            ("perimeters", "\(max(1, s.shells))"),
            ("top_solid_layers", "\(max(3, Int((0.6 / layer).rounded(.up))))"),
            ("bottom_solid_layers", "\(max(3, Int((0.6 / layer).rounded(.up))))"),
            ("fill_density", "\(infill)%"),
            ("fill_pattern", infill >= 100 ? "rectilinear" : t.sparsePattern),
            ("top_fill_pattern", "monotonic"),
            ("bottom_fill_pattern", "monotonic"),
            ("infill_every_layers", "\(t.infillEveryLayers)"),
            ("solid_infill_below_area", fmt(t.solidInfillBelowArea)),
            ("ensure_vertical_shell_thickness", "ensure_all"),
            ("seam_position", t.seam),
            ("avoid_crossing_perimeters", t.avoidCrossingWalls ? "1" : "0"),
            ("complete_objects", "0"),

            // Speeds, mm/s
            ("perimeter_speed", fmt(speed * t.innerWallRatio)),
            ("external_perimeter_speed", fmt(speed * t.outerWallRatio)),
            ("infill_speed", fmt(speed)),
            ("solid_infill_speed", fmt(speed * t.solidInfillRatio)),
            ("top_solid_infill_speed", fmt(speed * t.topSurfaceRatio)),
            ("support_material_speed", fmt(speed * 0.75)),
            ("support_material_interface_speed", "100%"),
            ("bridge_speed", fmt(min(30, speed * 0.8))),
            ("gap_fill_speed", fmt(min(30, speed * 0.7))),
            ("small_perimeter_speed", fmt(min(20, speed * t.outerWallRatio))),
            ("first_layer_speed", fmt(t.firstLayerSpeed)),
            ("first_layer_speed_over_raft", "20"),

            // Supports
            ("support_material", s.supports == .none ? "0" : "1"),
            ("support_material_auto", "1"),
            ("support_material_buildplate_only", s.supports == .buildPlateOnly ? "1" : "0"),
            ("support_material_threshold", "0"),
            ("support_material_style", "grid"),
            ("support_material_contact_distance", "0.2"),
            ("support_material_spacing", "2"),
            ("dont_support_bridges", "1"),

            // Adhesion
            ("skirts", s.skirt ? "1" : "0"),
            ("skirt_distance", "3"),
            ("skirt_height", "1"),
            ("min_skirt_length", "100"),
            ("brim_type", s.adhesion == .brim ? "outer_only" : "no_brim"),
            ("brim_width", s.adhesion == .brim ? "6" : "0"),
            ("raft_layers", s.adhesion == .raft ? "3" : "0"),
            ("raft_contact_distance", "0.2"),
        ]
        c.sort { $0.0 < $1.0 }
        return "# GuiderSlicer profile for the FlashForge Guider II\n"
            + c.map { "\($0.0) = \($0.1)" }.joined(separator: "\n") + "\n"
    }

    /// What changes with the material, beyond temperatures and fan.
    struct MaterialTuning {
        var retractLength = GuiderII.retractLength
        var travelSpeed = GuiderII.travelSpeed
        var flow = 1.0
        var avoidCrossingWalls = false
        var seam = "aligned"
        var sparsePattern = "gyroid"
        var infillEveryLayers = 1
        /// PrusaSlicer fills regions smaller than this (mm²) solid.
        var solidInfillBelowArea = 70.0
        var minSpeed = 10.0
        var firstLayerSpeed = 15.0
        var innerWallRatio = 0.75
        var outerWallRatio = 0.5
        var solidInfillRatio = 0.75
        var topSurfaceRatio = 0.5

        init(_ m: Material) {
            if m == .tpu {
                // FlashPrint 5's built-in Guider II profile, "TPU 95A-1.75",
                // and its G-code for the same model: 1.6 mm retraction, inner
                // walls at the base speed, outer walls and solid infill at 70%,
                // first layer at 10 mm/s. Its profile says 109% flow, but its
                // walls come out about 5% fuller than ours at 100%, so 103%.
                // Travel stays over the part, the nozzle doesn't lift on
                // each travel, and each wall starts at the nearest point
                // (an aligned seam doubles the travel): TPU oozes, so all
                // three cut strings and blobs.
                // Narrow gaps between walls get sparse straight infill every
                // second layer, as FlashPrint does, not solid infill: in thin
                // walls that became hundreds of short zig-zags per layer.
                retractLength = 1.6
                travelSpeed = 70
                flow = 1.03
                avoidCrossingWalls = true
                seam = "nearest"
                sparsePattern = "rectilinear"
                infillEveryLayers = 2
                solidInfillBelowArea = 0
                minSpeed = 5
                firstLayerSpeed = 10
                innerWallRatio = 1.0
                outerWallRatio = 0.7
                solidInfillRatio = 0.7
                topSurfaceRatio = 0.7
            }
        }
    }

    static func fmt(_ v: Double) -> String {
        var s = String(format: "%.3f", v)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s.isEmpty ? "0" : s
    }

    /// PrusaSlicer stores multi-line G-code with literal "\n".
    static func escape(_ gcode: String) -> String {
        gcode.replacingOccurrences(of: "\n", with: "\\n")
    }
}
