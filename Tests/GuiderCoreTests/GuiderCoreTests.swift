import XCTest
import simd
@testable import GuiderCore

final class MeshTests: XCTestCase {
    static let tetra = Mesh(vertices: [
        SIMD3(0, 0, 0), SIMD3(0, 10, 0), SIMD3(10, 0, 0),
        SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(0, 0, 10),
        SIMD3(0, 0, 0), SIMD3(0, 0, 10), SIMD3(0, 10, 0),
        SIMD3(10, 0, 0), SIMD3(0, 10, 0), SIMD3(0, 0, 10),
    ])

    func testBinarySTLRoundTrip() throws {
        let data = STLWriter.binaryData(for: Self.tetra)
        XCTAssertEqual(data.count, 84 + 4 * 50)
        let back = try MeshLoader.loadSTL(data: data)
        XCTAssertEqual(back.vertices, Self.tetra.vertices)
    }

    func testBinarySTLStartingWithSolidIsStillBinary() throws {
        var data = STLWriter.binaryData(for: Self.tetra)
        data.replaceSubrange(0..<5, with: Data("solid".utf8))
        XCTAssertEqual(try MeshLoader.loadSTL(data: data).triangleCount, 4)
    }

    func testASCIISTL() throws {
        let text = """
            solid t
              facet normal 0 0 1
                outer loop
                  vertex 0 0 0
                  vertex 1 0 0
                  vertex 0 1.5 0
                endloop
              endfacet
            endsolid t
            """
        let m = try MeshLoader.loadSTL(data: Data(text.utf8))
        XCTAssertEqual(m.vertices, [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1.5, 0)])
    }

    func testOBJQuadIsTriangulated() throws {
        let text = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1/1/1 2/2/2 3/3/3 -1\n"
        let m = try MeshLoader.loadOBJ(data: Data(text.utf8))
        XCTAssertEqual(m.triangleCount, 2)
        XCTAssertEqual(m.vertices[5], SIMD3(0, 1, 0))
    }

    func test3MFUnitsComponentsAndTransforms() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tetra-cm", withExtension: "3mf", subdirectory: "Fixtures"))
        let m = try MeshLoader.load(url: url)
        XCTAssertEqual(m.triangleCount, 4)
        // 1 cm tetra, moved 2 cm in X by its component and 3 cm in Y by the build item.
        XCTAssertEqual(m.bounds.min, SIMD3(20, 30, 0))
        XCTAssertEqual(m.bounds.max, SIMD3(30, 40, 10))
    }

    func testUnsupportedExtension() {
        XCTAssertThrowsError(try MeshLoader.load(url: URL(fileURLWithPath: "/tmp/x.step")))
    }

    func testMirrorFlipsWinding() {
        let mirror = simd_float4x4(diagonal: SIMD4(-1, 1, 1, 1))
        let n0 = Self.tetra.normal(ofTriangle: 3)
        let n1 = Self.tetra.transformed(by: mirror).normal(ofTriangle: 3)
        XCTAssertEqual(n1.x, -n0.x, accuracy: 1e-5)
        XCTAssertEqual(n1.y, n0.y, accuracy: 1e-5)
    }
}

final class PlateTests: XCTestCase {
    func testModelIsCentredAndRestsOnBed() {
        var m = PlacedModel(name: "t", mesh: MeshTests.tetra)
        m.position = SIMD2(20, -10)
        let b = m.placedBounds
        XCTAssertEqual(b.min.z, 0, accuracy: 1e-4)
        XCTAssertEqual(b.center.x, 20, accuracy: 1e-4)
        XCTAssertEqual(b.center.y, -10, accuracy: 1e-4)
    }

    func testScaleAndRotate() {
        var m = PlacedModel(name: "t", mesh: MeshTests.tetra)
        m.scale = 2
        m.rotate(degrees: 90, axis: SIMD3(1, 0, 0))
        let s = m.placedBounds.size
        XCTAssertEqual(s.x, 20, accuracy: 1e-3)
        XCTAssertEqual(s.y, 20, accuracy: 1e-3)
        XCTAssertEqual(s.z, 20, accuracy: 1e-3)
        XCTAssertEqual(m.placedBounds.min.z, 0, accuracy: 1e-4)
    }

    func testLayFlatPutsChosenFaceOnBed() {
        var m = PlacedModel(name: "t", mesh: MeshTests.tetra)
        // Triangle 3 is the slanted face; after laying flat its normal points down.
        let world = m.placedMesh.normal(ofTriangle: 3)
        m.layFlat(worldNormal: world)
        let n = m.placedMesh.normal(ofTriangle: 3)
        XCTAssertEqual(n.z, -1, accuracy: 1e-4)
        XCTAssertEqual(m.placedBounds.min.z, 0, accuracy: 1e-4)
    }

    func testBedLimits() {
        var m = PlacedModel(name: "Big", mesh: MeshTests.tetra)
        XCTAssertEqual(PlateCheck.problems([m]), [])
        m.position = SIMD2(138, 0)
        XCTAssertEqual(PlateCheck.problems([m]), ["Big hangs over the edge of the bed."])
        m.position = .zero
        m.scale = 31
        XCTAssertTrue(PlateCheck.problems([m]).contains("Big is taller than the printer's 300 mm."))
    }

    func testPlateFileName() {
        let belt = PlacedModel(name: "Belt v7", mesh: MeshTests.tetra)
        let clip = PlacedModel(name: "Clip", mesh: MeshTests.tetra)
        XCTAssertEqual(PlateCheck.fileName([]), "Plate")
        XCTAssertEqual(PlateCheck.fileName([belt]), "Belt v7")
        XCTAssertEqual(PlateCheck.fileName([belt, belt.duplicated(), belt.duplicated(), belt.duplicated()]), "Belt v7 x4")
        XCTAssertEqual(PlateCheck.fileName([belt, clip, clip.duplicated()]), "Belt v7 +2")
        XCTAssertEqual(FlashForgePrinter.safeFileName(PlateCheck.fileName([belt, clip])), "Belt v7 +1.gx")
    }
}

final class GXTests: XCTestCase {
    func flashPrintSample() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "flashprint5-guider2-header", withExtension: "bin", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// FlashPrint 5's header for a Guider II PLA print, rebuilt field by field, must match byte for byte.
    func testHeaderMatchesFlashPrint5() throws {
        let sample = try flashPrintSample()
        let h = GXWriter.Header(printSeconds: 18421, filamentMM: 34133, layerHeightMicrons: 300, shells: 2,
                                printSpeed: 80, bedTemp: 40, nozzleTemp: 210, materialCode: 1)
        let ours = GXWriter.data(header: h, thumbnailBMP: BMP.blankThumbnail(), gcode: "")
        XCTAssertEqual([UInt8](ours.prefix(58)), [UInt8](sample.prefix(58)))
    }

    /// Our BMP header must match the one FlashPrint embeds.
    func testThumbnailHeaderMatchesFlashPrint5() throws {
        let sample = try flashPrintSample()
        let bmp = BMP.blankThumbnail()
        XCTAssertEqual(bmp.count, 14454)
        XCTAssertEqual([UInt8](bmp.prefix(54)), [UInt8](sample[58..<112]))
    }

    func testBMPRowsAreBottomUpBGR() {
        var rgba = [UInt8](repeating: 0, count: 2 * 2 * 4)
        rgba[0...2] = [255, 0, 0]  // top-left red
        let bmp = BMP.data(width: 2, height: 2, rgba: rgba)
        // Row size pads 6 bytes to 8; the top row is stored second.
        XCTAssertEqual(Array(bmp[(54 + 8)..<(54 + 11)]), [0, 0, 255])
    }

    func testRoundTrip() throws {
        var s = PrintSettings()
        s.material = .abs
        s.quality = .fine
        let h = GXWriter.Header(settings: s, printSeconds: 3600, filamentMM: 1234.4)
        let d = GXWriter.data(header: h, thumbnailBMP: BMP.blankThumbnail(), gcode: "N1 M107\n")
        let parsed = try XCTUnwrap(GXWriter.parseHeader(d))
        XCTAssertEqual(parsed.header, h)
        XCTAssertEqual(h.bedTemp, 105)
        XCTAssertEqual(h.nozzleTemp, 230)
        XCTAssertEqual(h.layerHeightMicrons, 120)
        XCTAssertEqual(h.materialCode, 0)
        XCTAssertEqual(String(decoding: parsed.gcode, as: UTF8.self), "N1 M107\n")
    }
}

final class GcodeTests: XCTestCase {
    let prusa = """
        ; generated by PrusaSlicer
        M118 X0 Y0 Z0 T0
        M140 S40 T0
        M104 S210 T0
        G90
        G1 Z50.000 F420
        M6 T0
        G92 E0
        M107
        G21 ; set units to millimeters
        M82 ; use absolute distances for extrusion
        G92 E0
        ;LAYER_CHANGE
        ;Z:0.3
        G1 Z.3 F720
        G1 X-10 Y-20 F6000
        G1 X10 Y-20 E1.5 F900
        G1 X12 Y5 E3.0
        G1 E1.7 F1800
        ;LAYER_CHANGE
        ;Z:0.48
        G1 X5 Y5 Z.48 F6000
        M106 S255
        G0 X-3 Y4
        G1 E3.0 F1800
        G1 X-3 Y-30 E4.25 F1200
        M104 S205
        M109 S215
        M190 R50
        M106 S0
        G92 E0
        G1 X0 Y0 E2.0
        M84
        ; estimated printing time (normal mode) = 1h 2m 3s
        """

    func testConversion() throws {
        let r = try FlashForgeGcode.convert(prusa)
        let lines = r.gcode.split(separator: "\n").map(String.init)
        let body = lines.filter { $0.hasPrefix("N") }.map { String($0.drop(while: { $0 != " " }).dropFirst()) }

        XCTAssertEqual(body.first, "M118 X12.00 Y30.00 Z0.48 T0")
        XCTAssertTrue(lines[0].hasPrefix(";generated by GuiderSlicer"))
        XCTAssertTrue(lines.contains(";machine_type: Guider II"))
        XCTAssertEqual(r.layerCount, 2)
        XCTAssertEqual(r.printSeconds, 3723)
        XCTAssertEqual(r.dropped, ["G21": 1, "M82": 1])

        // Z moves are capped at F420 and split from XY moves.
        XCTAssertTrue(body.contains("G1 Z.3 F420"))
        XCTAssertTrue(body.contains("G1 Z.48 F420"))
        XCTAssertTrue(body.contains("G1 X5 Y5 F6000"))
        // The first move after a Z move restores the previous feed rate.
        let afterZ = try XCTUnwrap(body.firstIndex(of: "G1 Z.3 F420"))
        XCTAssertEqual(body[afterZ + 1], "G1 X-10 Y-20 F6000")
        // G0 becomes G1; the fan is on/off only.
        XCTAssertTrue(body.contains("G1 X-3 Y4"))
        XCTAssertTrue(body.contains("M106"))
        XCTAssertTrue(body.contains("M107"))
        // Temperatures carry T0, and set-and-wait becomes set + FlashForge wait.
        XCTAssertTrue(body.contains("M104 S205 T0"))
        XCTAssertEqual(Array(body[body.firstIndex(of: "M104 S215 T0")!...].prefix(2)), ["M104 S215 T0", "M6 T0"])
        XCTAssertEqual(Array(body[body.firstIndex(of: "M140 S50 T0")!...].prefix(2)), ["M140 S50 T0", "M7 T0"])
        XCTAssertEqual(body.last, "M18")
        // Filament: 4.25 mm before the reset, then 2.0 more.
        XCTAssertEqual(r.filamentMM, 6.25, accuracy: 1e-9)
        // Line numbers run from 1 without gaps.
        let numbers = lines.filter { $0.hasPrefix("N") }.map { Int($0.dropFirst().prefix { $0 != " " })! }
        XCTAssertEqual(numbers, Array(1...numbers.count))
    }

    func testRelativeExtrusionIsRejected() {
        XCTAssertThrowsError(try FlashForgeGcode.convert("M83\nG1 X1 Y1 E1"))
    }

    func testEstimateParsing() {
        XCTAssertEqual(FlashForgeGcode.parseEstimate("; estimated printing time (normal mode) = 1d 0h 0m 5s"), 86405)
        XCTAssertNil(FlashForgeGcode.parseEstimate("; estimated first layer printing time = 5m"))
    }
}

final class ProfileTests: XCTestCase {
    func value(_ key: String, in ini: String) -> String? {
        ini.split(separator: "\n").first { $0.hasPrefix(key + " = ") }.map { String($0.dropFirst(key.count + 3)) }
    }

    func testProfileFollowsSettings() {
        var s = PrintSettings()
        s.material = .abs
        s.supports = .buildPlateOnly
        s.adhesion = .brim
        s.infillPercent = 30
        s.zOffset = 0.1
        let ini = GuiderProfile.ini(for: s)
        XCTAssertEqual(value("bed_shape", in: ini), "-140x-125,140x-125,140x125,-140x125")
        XCTAssertEqual(value("temperature", in: ini), "230")
        XCTAssertEqual(value("bed_temperature", in: ini), "105")
        XCTAssertEqual(value("cooling", in: ini), "0")
        XCTAssertEqual(value("support_material", in: ini), "1")
        XCTAssertEqual(value("support_material_buildplate_only", in: ini), "1")
        XCTAssertEqual(value("brim_width", in: ini), "6")
        XCTAssertEqual(value("fill_density", in: ini), "30%")
        XCTAssertEqual(value("z_offset", in: ini), "0.1")
        XCTAssertEqual(value("use_relative_e_distances", in: ini), "0")
        XCTAssertTrue(value("start_gcode", in: ini)!.contains("M651 S255\\nM108 T0"))
        XCTAssertFalse(ini.contains("\n\n"))
    }

    func testTPUUsesTheFlashPrintProfile() {
        var s = PrintSettings()
        s.material = .tpu
        XCTAssertEqual(s.nozzleTemp, 230)
        XCTAssertEqual(s.bedTemp, 50)
        XCTAssertEqual(s.printSpeed, 20)
        let ini = GuiderProfile.ini(for: s)
        XCTAssertEqual(value("retract_length", in: ini), "1.6")
        XCTAssertEqual(value("retract_lift", in: ini), "0")
        XCTAssertEqual(value("avoid_crossing_perimeters", in: ini), "1")
        XCTAssertEqual(value("extrusion_multiplier", in: ini), "1.03")
        XCTAssertEqual(value("perimeter_speed", in: ini), "20")
        XCTAssertEqual(value("seam_position", in: ini), "nearest")
        XCTAssertEqual(value("fill_pattern", in: ini), "rectilinear")
        XCTAssertEqual(value("infill_every_layers", in: ini), "2")
        XCTAssertEqual(value("solid_infill_below_area", in: ini), "0")
        XCTAssertEqual(value("infill_speed", in: ini), "20")
        XCTAssertEqual(value("external_perimeter_speed", in: ini), "14")
        XCTAssertEqual(value("first_layer_speed", in: ini), "10")
        XCTAssertEqual(value("travel_speed", in: ini), "70")
        XCTAssertEqual(value("max_fan_speed", in: ini), "100")
        XCTAssertEqual(GXWriter.Header(settings: s, printSeconds: 1, filamentMM: 1).materialCode, 4)

        // Back to PLA restores its speed and the usual retraction.
        s.material = .pla
        XCTAssertEqual(s.printSpeed, 80)
        let pla = GuiderProfile.ini(for: s)
        XCTAssertEqual(value("avoid_crossing_perimeters", in: pla), "0")
        XCTAssertEqual(value("extrusion_multiplier", in: pla), "1")
        XCTAssertEqual(value("seam_position", in: pla), "aligned")
        XCTAssertEqual(value("fill_pattern", in: pla), "gyroid")
        XCTAssertEqual(value("solid_infill_below_area", in: pla), "70")
    }

    func testSkirtIsSeparateFromAdhesion() {
        var s = PrintSettings()
        XCTAssertEqual(value("skirts", in: GuiderProfile.ini(for: s)), "1")
        s.skirt = false
        var ini = GuiderProfile.ini(for: s)
        XCTAssertEqual(value("skirts", in: ini), "0")
        XCTAssertEqual(value("brim_width", in: ini), "0")
        XCTAssertEqual(value("raft_layers", in: ini), "0")
        s.adhesion = .raft
        s.skirt = true
        ini = GuiderProfile.ini(for: s)
        XCTAssertEqual(value("skirts", in: ini), "1")
        XCTAssertEqual(value("raft_layers", in: ini), "3")
    }

    func testOldSavedSettingsStillLoad() throws {
        let json = #"{"material":"ABS","quality":"Fine","infillPercent":40,"shells":3,"supports":"None","adhesion":"None (skirt)","nozzleTemp":235,"bedTemp":100,"printSpeed":60,"zOffset":0.05}"#
        let s = try JSONDecoder().decode(PrintSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.material, .abs)
        XCTAssertEqual(s.infillPercent, 40)
        XCTAssertEqual(s.nozzleTemp, 235)
        XCTAssertEqual(s.adhesion, .none)
        XCTAssertTrue(s.skirt)
        let again = try JSONDecoder().decode(PrintSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again, s)
    }

    func testMaterialChangeResetsTemperatures() {
        var s = PrintSettings()
        s.nozzleTemp = 199
        s.material = .petg
        XCTAssertEqual(s.nozzleTemp, 240)
        XCTAssertEqual(s.bedTemp, 70)
    }
}

final class ToolpathTests: XCTestCase {
    func testParsesLayersTypesAndExtrusion() {
        let gcode = """
        M82
        G1 Z5 F420
        G1 X0 Y0 E1
        ;LAYER_CHANGE
        ;Z:0.3
        ;HEIGHT:0.3
        G1 Z0.3
        ;TYPE:Skirt/Brim
        ;WIDTH:0.5
        G1 X10 Y0 E2
        G1 X10 Y10
        G1 E1.5
        G1 E2
        ;TYPE:External perimeter
        ;WIDTH:0.42
        G1 X0 Y10 E3 ; comment
        G92 E0
        ;LAYER_CHANGE
        ;Z:0.5
        ;HEIGHT:0.2
        ;LAYER_CHANGE
        ;Z:0.7
        ;HEIGHT:0.2
        M83
        ;TYPE:Internal infill
        G1 X5 Y5 E0.4
        G1 X6 Y5 E-0.8
        """
        let t = Toolpath.parse(gcode)
        // The start-up line before the first layer and the empty layer are left out.
        XCTAssertEqual(t.layers.count, 2)
        XCTAssertEqual(t.layers[0].z, 0.3)
        XCTAssertEqual(t.layers[0].segments.map(\.kind), [.skirt, .outerWall])
        XCTAssertEqual(t.layers[0].segments[0].width, 0.5)
        XCTAssertEqual(t.layers[0].segments[1].from, SIMD2(10, 10))
        XCTAssertEqual(t.layers[0].segments[1].to, SIMD2(0, 10))
        XCTAssertEqual(t.layers[1].z, 0.7)
        XCTAssertEqual(t.layers[1].height, 0.2)
        XCTAssertEqual(t.layers[1].segments.count, 1)
        XCTAssertEqual(t.layers[1].segments[0].kind, .infill)
    }
}

final class DuplicateTests: XCTestCase {
    func box(_ x: Float, _ y: Float, _ z: Float) -> Mesh {
        let p: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(x, 0, 0), SIMD3(x, y, 0), SIMD3(0, y, 0),
                                 SIMD3(0, 0, z), SIMD3(x, 0, z), SIMD3(x, y, z), SIMD3(0, y, z)]
        let f = [(0, 2, 1), (0, 3, 2), (4, 5, 6), (4, 6, 7), (0, 1, 5), (0, 5, 4),
                 (1, 2, 6), (1, 6, 5), (2, 3, 7), (2, 7, 6), (3, 0, 4), (3, 4, 7)]
        return Mesh(vertices: f.flatMap { [p[$0.0], p[$0.1], p[$0.2]] })
    }

    func testCopyKeepsShapeButNotIdentity() {
        var m = PlacedModel(name: "part", mesh: box(20, 10, 5))
        m.rotate(degrees: 90, axis: SIMD3(0, 0, 1))
        m.scale = 1.5
        m.position = SIMD2(12, -7)
        let c = m.duplicated()
        XCTAssertNotEqual(c.id, m.id)
        XCTAssertEqual(c.name, "part")
        XCTAssertEqual(c.scale, 1.5)
        XCTAssertEqual(c.position, m.position)
        XCTAssertEqual(c.placedBounds.size.x, m.placedBounds.size.x, accuracy: 1e-3)
        XCTAssertEqual(c.placedBounds.size.y, m.placedBounds.size.y, accuracy: 1e-3)
    }

    func testFreeSpotIsNearestClearPlace() {
        let m = PlacedModel(name: "a", mesh: box(20, 10, 5))  // at the centre
        // Behind (10 + 5 mm away) is nearer than beside (20 + 5 mm).
        XCTAssertEqual(PlateCheck.freeSpot(for: m, near: m.position, among: [m]), SIMD2(0, 15))
        var behind = m.duplicated(); behind.position = SIMD2(0, 15)
        var front = m.duplicated(); front.position = SIMD2(0, -15)
        // Ties between left and right go right.
        XCTAssertEqual(PlateCheck.freeSpot(for: m, near: m.position, among: [m, behind, front]), SIMD2(25, 0))

        // Too big for the bed at all: nil.
        let huge = PlacedModel(name: "big", mesh: box(300, 20, 5))
        XCTAssertNil(PlateCheck.freeSpot(for: huge, near: .zero, among: []))
    }

    /// Duplicating over and over fills the bed and never leaves it (a user's
    /// 14 Dec bug: copies marched off the right-hand edge).
    func testRepeatedCopiesFillTheBedThenStop() {
        var models = [PlacedModel(name: "clip", mesh: box(40, 12, 10))]
        var last = models[0]
        while let spot = PlateCheck.freeSpot(for: last, near: last.position, among: models) {
            var copy = last.duplicated()
            copy.position = spot
            models.append(copy)
            last = copy
            XCTAssertLessThan(models.count, 500)
        }
        XCTAssertTrue(PlateCheck.problems(models).isEmpty, "\(PlateCheck.problems(models))")
        // 40 × 12 mm with 5 mm gaps, in a grid centred on the first: 5 columns
        // 45 mm apart across 280 mm (a 6th would overhang) and 15 rows 17 mm apart.
        XCTAssertEqual(models.count, 75)
        for (i, a) in models.enumerated() {
            for b in models[(i + 1)...] {
                let ab = a.placedBounds, bb = b.placedBounds
                let apart = ab.max.x + 5 <= bb.min.x + 1e-3 || bb.max.x + 5 <= ab.min.x + 1e-3
                    || ab.max.y + 5 <= bb.min.y + 1e-3 || bb.max.y + 5 <= ab.min.y + 1e-3
                XCTAssertTrue(apart, "models \(a.position) and \(b.position) are closer than 5 mm")
            }
        }
    }
}

final class ArrangeTests: XCTestCase {
    private func box(_ x: Float, _ y: Float, _ z: Float) -> Mesh { DuplicateTests().box(x, y, z) }

    private func assertApart(_ models: [PlacedModel], gap: Float = 5, file: StaticString = #filePath, line: UInt = #line) {
        for (i, a) in models.enumerated() {
            for b in models[(i + 1)...] {
                let ab = a.placedBounds, bb = b.placedBounds
                let apart = ab.max.x + gap <= bb.min.x + 1e-3 || bb.max.x + gap <= ab.min.x + 1e-3
                    || ab.max.y + gap <= bb.min.y + 1e-3 || bb.max.y + gap <= ab.min.y + 1e-3
                XCTAssertTrue(apart, "\(a.name) and \(b.name) are closer than \(gap) mm", file: file, line: line)
            }
        }
    }

    func testScatteredModelsAllEndUpOnTheBedApart() {
        // Mixed sizes, piled on top of each other and off the bed.
        let sizes: [(Float, Float)] = [(120, 80), (60, 60), (40, 12), (40, 12), (90, 30), (25, 25), (25, 25), (70, 50), (15, 100)]
        var models = sizes.enumerated().map { i, s -> PlacedModel in
            var m = PlacedModel(name: "m\(i)", mesh: box(s.0, s.1, 10))
            m.position = SIMD2(Float(i) * 40 - 60, i.isMultiple(of: 2) ? 200 : 0)
            return m
        }
        let ids = models.map(\.id)
        let result = PlateCheck.arrange(models)
        models = result.models
        XCTAssertEqual(result.unplaced, 0)
        XCTAssertEqual(models.map(\.id), ids, "order and identity kept")
        XCTAssertTrue(PlateCheck.problems(models).isEmpty, "\(PlateCheck.problems(models))")
        assertApart(models)
        // Centred: the group's middle is within a millimetre of the bed's.
        let b = models.dropFirst().reduce(models[0].placedBounds) { $0.union($1.placedBounds) }
        XCTAssertEqual(b.center.x, 0, accuracy: 1)
        XCTAssertEqual(b.center.y, 0, accuracy: 1)
    }

    func testTurnsAModelWhenThatIsTheOnlyWayItFits() {
        // On the 280 × 250 bed, a 270 × 150 slab leaves a 95 mm strip; an
        // 80 × 240 part only fits there turned to 240 × 80.
        let big = PlacedModel(name: "big", mesh: box(270, 150, 5))
        let tall = PlacedModel(name: "tall", mesh: box(80, 240, 5))
        let result = PlateCheck.arrange([big, tall])
        XCTAssertEqual(result.unplaced, 0)
        XCTAssertTrue(PlateCheck.problems(result.models).isEmpty, "\(PlateCheck.problems(result.models))")
        assertApart(result.models)
        let t = result.models[1].placedBounds.size
        XCTAssertEqual(t.x, 240, accuracy: 0.01, "turned to lie across the bed")
    }

    func testPacksIdenticalPartsAsTightlyAsAGrid() {
        // 40 × 12 mm parts 5 mm apart: a grid from the corner holds 6 × 15 = 90.
        let part = PlacedModel(name: "clip", mesh: box(40, 12, 10))
        let models = (0..<90).map { _ in part.duplicated() }
        let result = PlateCheck.arrange(models)
        XCTAssertEqual(result.unplaced, 0)
        XCTAssertTrue(PlateCheck.problems(result.models).isEmpty)
    }

    func testWhatCannotFitIsLeftOffTheBedAndCounted() {
        let models = (0..<4).map { PlacedModel(name: "slab\($0)", mesh: box(200, 150, 5)) }
        let result = PlateCheck.arrange(models)
        XCTAssertEqual(result.unplaced, 3)
        XCTAssertEqual(PlateCheck.problems(result.models).count, 3)
        assertApart(result.models)
    }
}
