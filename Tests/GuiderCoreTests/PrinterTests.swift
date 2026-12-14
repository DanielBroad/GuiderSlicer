import Darwin
import Foundation
@testable import GuiderCore
import XCTest

final class PrinterTests: XCTestCase {
    func testCRC32MatchesZlib() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(CRC32.checksum(Data()), 0)
    }

    func testPacketLayout() {
        let p = FlashForgePrinter.packet(Data("G1 X1\n".utf8), number: 3)
        XCTAssertEqual(p.count, 16 + 4096)
        XCTAssertEqual([UInt8](p.prefix(16)), [0x5A, 0x5A, 0xA5, 0xA5, 0, 0, 0, 3, 0, 0, 0, 6]
            + withUnsafeBytes(of: CRC32.checksum(Data("G1 X1\n".utf8)).bigEndian) { [UInt8]($0) })
        XCTAssertEqual(String(decoding: p[16..<22], as: UTF8.self), "G1 X1\n")
        XCTAssertTrue(p[22...].allSatisfy { $0 == 0 })
    }

    func testSafeFileName() {
        XCTAssertEqual(FlashForgePrinter.safeFileName("Ring Doorbell (wired) spacer v2.gx"), "Ring Doorbell (wired) spacer v2.gx")
        XCTAssertEqual(FlashForgePrinter.safeFileName("a/b:c é.GX"), "b_c _.gx")
        XCTAssertEqual(FlashForgePrinter.safeFileName(""), "GuiderSlicer.gx")
    }

    /// Replies captured from Daniel's Guider II (firmware V1.5.5) while it was printing.
    func testParseRealReplies() {
        let info = FlashForgePrinter.parseInfo("CMD M115 Received.\r\nMachine Type: Flashforge GuiderII \r\nMachine Name: Guider II\r\nFirmware: V1.5.5.167 g24 20240619\r\nSN: SN: SNFFGB000000\r\nX: 280 Y: 250 Z: 300\r\nTool Count:1\r\nok\r\n")
        XCTAssertEqual(info.name, "Guider II")
        XCTAssertEqual(info.firmware, "V1.5.5.167 g24 20240619")

        let s = FlashForgePrinter.parseStatus(
            m119: "CMD M119 Received.\r\nEndstop: X-max:0 Y-max:0 Z-max:0\r\nStatus: S:0 L:0 J:0 F:0\r\nMachineStatus: BUILDING_FROM_SD\r\nMoveMode: READY\r\nCurrentFile:/data/Line Lok Simple v3.gx\r\nLED:1 \r\nok\r\n",
            m27: "CMD M27 Received.\r\nSD printing byte 124/1000\r\nok\r\n",
            m105: "CMD M105 Received.\r\nT0:210 /210 B:40/40\r\nok\r\n")
        XCTAssertEqual(s.machineStatus, "BUILDING_FROM_SD")
        XCTAssertFalse(s.isReady)
        XCTAssertEqual(s.percentDone, 12)
        XCTAssertEqual(s.nozzleTemp, 210)
        XCTAssertEqual(s.bedTemp, 40)
        XCTAssertEqual(s.summary, "Printing Line Lok Simple v3.gx (12%)")
    }

    func testParseFileList() {
        let list = FakePrinter.fileList(["/data/DuoSpacer v1.gx", "/data/Ring Doorbell (wired) spacer v2.gx"])
        XCTAssertEqual(FlashForgePrinter.parseFileList(list), ["/data/DuoSpacer v1.gx", "/data/Ring Doorbell (wired) spacer v2.gx"])
    }

    func testParseDiscoveryReply() {
        var reply = Data("Guider II".utf8)
        reply.append(Data(count: 131))
        XCTAssertEqual(FlashForgePrinter.parseDiscoveryReply(reply), "Guider II")
        XCTAssertNil(FlashForgePrinter.parseDiscoveryReply(Data(count: 140)))
    }

    func testSendAndPrint() async throws {
        let printer = try FakePrinter()
        let gx = Data((0..<10_000).map { UInt8($0 % 251) })
        try await FlashForgePrinter.send(gx, as: "Test Part.gx", to: "127.0.0.1:\(printer.port)", startPrint: true)
        XCTAssertEqual(printer.received["0:/user/Test Part.gx"], gx)
        XCTAssertEqual(printer.commands.first, "M601 S1")
        XCTAssertEqual(printer.commands.last, "M602")
        XCTAssertTrue(printer.commands.contains("M23 0:/user/Test Part.gx"))
    }

    func testSendRefusedWhilePrinting() async throws {
        let printer = try FakePrinter(status: "BUILDING_FROM_SD")
        do {
            try await FlashForgePrinter.send(Data([1, 2, 3]), as: "x.gx", to: "127.0.0.1:\(printer.port)", startPrint: false)
            XCTFail("sent while printing")
        } catch PrinterError.busy {
        }
        XCTAssertFalse(printer.commands.contains { $0.hasPrefix("M28") })
        XCTAssertEqual(printer.commands.last, "M602")
    }

    func testStatus() async throws {
        let printer = try FakePrinter()
        let s = try await FlashForgePrinter.status(host: "127.0.0.1:\(printer.port)")
        XCTAssertTrue(s.isReady)
        XCTAssertEqual(s.summary, "Ready")
    }
}

/// A stand-in Guider II on localhost that accepts FlashPrint-style packets.
final class FakePrinter: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var _commands = [String]()
    private var _received = [String: Data]()
    private let status: String

    var commands: [String] { lock.withLock { _commands } }
    var received: [String: Data] { lock.withLock { _received } }

    init(status: String = "READY") throws {
        self.status = status
        let l = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &addr) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard bind(l, $0, len) == 0, listen(l, 4) == 0,
                      getsockname(l, $0, &len) == 0 else { throw POSIXError(.EADDRINUSE) }
            }
        }
        listener = l
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in serve() }
    }

    deinit { close(listener) }

    static func fileList(_ names: [String]) -> Data {
        var d = Data([0x44, 0xAA, 0xAA, 0x44]) + withUnsafeBytes(of: UInt32(names.count).bigEndian) { Data($0) }
        for n in names {
            d += Data([0x3A, 0x3A, 0xA3, 0xA3]) + withUnsafeBytes(of: UInt32(n.utf8.count).bigEndian) { Data($0) } + Data(n.utf8)
        }
        return d
    }

    private func serve() {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            handle(fd)
            close(fd)
        }
    }

    private func handle(_ fd: Int32) {
        var buf = Data()
        var upload: (path: String, size: Int, data: Data, next: UInt32)?
        func reply(_ s: String) { reply(Data(s.utf8)) }
        func reply(_ d: Data) { _ = d.withUnsafeBytes { send(fd, $0.baseAddress, d.count, 0) } }

        while true {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = recv(fd, &chunk, chunk.count, 0)
            guard n > 0 else { return }
            buf.append(contentsOf: chunk[0..<n])

            while true {
                if var u = upload, u.data.count < u.size {
                    guard buf.count >= 4112 else { break }
                    let header = [UInt8](buf.prefix(16))
                    let word = { (i: Int) in header[i..<i + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
                    let len = Int(word(8))
                    let payload = buf.subdata(in: buf.startIndex + 16..<buf.startIndex + 16 + len)
                    guard word(0) == 0x5A5A_A5A5, word(4) == u.next, word(12) == CRC32.checksum(payload) else { return }
                    u.data.append(payload)
                    u.next += 1
                    upload = u
                    buf.removeFirst(4112)
                    continue
                }
                guard let nl = buf.range(of: Data("\r\n".utf8)) else { break }
                let line = String(decoding: buf[buf.startIndex..<nl.lowerBound], as: UTF8.self)
                buf.removeSubrange(buf.startIndex..<nl.upperBound)
                guard line.hasPrefix("~") else { continue }
                let cmd = String(line.dropFirst())
                lock.withLock { _commands.append(cmd) }
                let code = String(cmd.split(separator: " ")[0])
                let head = "CMD \(code) Received.\r\n"
                switch code {
                case "M601": reply(head + "Control Success V2.1.\r\nok\r\n")
                case "M602": reply(head + "Control Release.\r\nok\r\n")
                case "M119": reply(head + "MachineStatus: \(status)\r\nMoveMode: READY\r\nok\r\n")
                case "M27": reply(head + "SD printing byte 0/100\r\nok\r\n")
                case "M105": reply(head + "T0:25 /0 B:22/0\r\nok\r\n")
                case "M28":
                    let parts = cmd.split(separator: " ", maxSplits: 2)
                    upload = (String(parts[2]), Int(parts[1]) ?? 0, Data(), 0)
                    reply(head + "ok\r\n")
                case "M29":
                    if let u = upload, u.data.count == u.size {
                        lock.withLock { _received[u.path] = u.data }
                        reply(head + "ok\r\n")
                    } else {
                        reply(head + "File Is Not Aviable\r\n")
                    }
                    upload = nil
                case "M661":
                    let names = lock.withLock { _received.keys.map { $0.replacingOccurrences(of: "0:/user/", with: "/data/") } }
                    reply(head + "ok\r\n")
                    reply(Self.fileList(names))
                default: reply(head + "ok\r\n")
                }
            }
        }
    }
}

/// Read-only checks against a real printer: GUIDER_PRINTER_HOST=192.168.x.y swift test --filter LivePrinterTests
final class LivePrinterTests: XCTestCase {
    func testRealPrinter() async throws {
        guard let host = ProcessInfo.processInfo.environment["GUIDER_PRINTER_HOST"] else {
            throw XCTSkip("GUIDER_PRINTER_HOST not set")
        }
        let found = await FlashForgePrinter.discover()
        print("Discovered:", found)
        XCTAssertTrue(found.contains { $0.host == host })
        let info = try await FlashForgePrinter.info(host: host)
        print("Info:", info)
        let status = try await FlashForgePrinter.status(host: host)
        print("Status:", status.summary, status)
        let files = try await FlashForgePrinter.files(host: host)
        print("Files:", files.count, files.prefix(3))
        XCTAssertFalse(files.isEmpty)
    }
}

extension LivePrinterTests {
    func testSubnetScanFindsPrinter() throws {
        guard let host = ProcessInfo.processInfo.environment["GUIDER_PRINTER_HOST"] else {
            throw XCTSkip("GUIDER_PRINTER_HOST not set")
        }
        XCTAssertTrue(FlashForgePrinter.scanLocalSubnets().contains(host))
    }
}
