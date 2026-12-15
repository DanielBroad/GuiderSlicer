import Darwin
import Foundation

public enum PrinterError: LocalizedError {
    case noAddress
    case cannotConnect(String, String)
    case timedOut(String)
    case refused(String, String)
    case busy(String)
    case notSaved(String, String)

    public var errorDescription: String? {
        switch self {
        case .noAddress:
            return "No printer address is set. Use Find Printer in Settings, or type the Guider II's IP address."
        case .cannotConnect(let host, let why):
            return "Couldn't reach the printer at \(host): \(why). Check that it's switched on and on the same Wi-Fi network."
        case .timedOut(let what):
            return "The printer stopped answering (\(what))."
        case .refused(let command, let reply):
            return "The printer refused \(command): \(reply.isEmpty ? "no reply" : reply)"
        case .busy(let status):
            return "The printer is busy: \(status). Send the file when it has finished."
        case .notSaved(let name, let why):
            return "The printer didn't save \(name): \(why)"
        }
    }
}

/// What a printer says about itself (M115).
public struct PrinterInfo: Sendable, Equatable {
    public var name: String
    public var machineType: String
    public var firmware: String
}

/// What a printer is doing (M119, M27, M105).
public struct PrinterStatus: Sendable, Equatable {
    /// READY, BUILDING_FROM_SD, BUILDING_COMPLETED, PAUSED, …
    public var machineStatus: String
    public var currentFile: String?
    public var percentDone: Int?
    public var nozzleTemp: Int?
    public var bedTemp: Int?
    /// READY when the axes are still.
    public var moveMode: String = ""
    public var nozzleTarget: Int?
    public var bedTarget: Int?

    /// Free to take a file. Besides READY, the Guider II (V1.5.5) can report a
    /// bare BUILDING after a network upload while its screen says Ready; that
    /// counts as free only with no file open, nothing moving and both heaters off.
    public var isReady: Bool {
        switch machineStatus {
        case "READY", "BUILDING_COMPLETED":
            return true
        case "BUILDING":
            return currentFile == nil && moveMode == "READY" && (nozzleTarget ?? 1) == 0 && (bedTarget ?? 1) == 0
        default:
            return false
        }
    }

    public var summary: String {
        switch machineStatus {
        case "READY": return "Ready"
        case "BUILDING" where isReady: return "Ready"
        case "BUILDING_COMPLETED": return "Finished printing"
        case "BUILDING_FROM_SD":
            let file = currentFile.map { ($0 as NSString).lastPathComponent } ?? "a file"
            return "Printing \(file)" + (percentDone.map { " (\($0)%)" } ?? "")
        case "PAUSED": return "Paused"
        default: return machineStatus.isEmpty ? "Unknown" : machineStatus
        }
    }
}

public struct DiscoveredPrinter: Sendable, Equatable, Identifiable {
    public var name: String
    public var host: String
    public var id: String { host }
}

/// FlashForge's network protocol for the Guider II and its family, as
/// FlashPrint 5 uses it: text commands on TCP port 8899, each "~M…\r\n" and
/// answered with "CMD Mxxx Received." … "ok".
public enum FlashForgePrinter {
    public static let port: UInt16 = 8899
    public static let hostKey = "PrinterHost"

    /// When the next connection may open.
    private static let sessionGap = Locked(Date.distantPast)
    private static let queue = SerialQueue()

    // MARK: Public operations

    public static func info(host: String) async throws -> PrinterInfo {
        try await run(host: host) { c in
            try c.takeControl()
            defer { c.releaseControl() }
            return parseInfo(try c.command("M115"))
        }
    }

    public static func status(host: String) async throws -> PrinterStatus {
        try await run(host: host) { c in
            try c.takeControl()
            defer { c.releaseControl() }
            return try c.status()
        }
    }

    public static func files(host: String) async throws -> [String] {
        try await run(host: host) { c in
            try c.takeControl()
            defer { c.releaseControl() }
            return try c.listFiles()
        }
    }

    /// The 80 × 60 BMP thumbnails of files on the printer (paths as `files` gives
    /// them), fetched in one connection. Files without one are left out.
    public static func thumbnails(host: String, paths: [String]) async throws -> [String: Data] {
        try await run(host: host, timeout: 10) { c in
            try c.takeControl()
            defer { c.releaseControl() }
            var out = [String: Data]()
            for path in paths {
                if let bmp = try c.preview(path) { out[path] = bmp }
            }
            return out
        }
    }

    /// Starts printing a file already on the printer. Refuses while it's busy.
    public static func print(host: String, path: String) async throws {
        let name = (path as NSString).lastPathComponent
        try await run(host: host) { c in
            try c.takeControl()
            defer { c.releaseControl() }
            let status = try c.status()
            guard status.isReady else { throw PrinterError.busy(status.summary) }
            try c.expectOK(c.command("M23 0:/user/\(name)"), command: "the print")
        }
    }

    /// Copies a .gx file to the printer's storage and, if asked, starts printing it.
    /// Refuses while the printer is printing. `progress` is called with 0…1.
    public static func send(_ data: Data, as fileName: String, to host: String, startPrint: Bool,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let name = safeFileName(fileName)
        try await run(host: host, timeout: 15) { c in
            try c.takeControl()
            defer { c.releaseControl() }
            let status = try c.status()
            guard status.isReady else { throw PrinterError.busy(status.summary) }

            let reply = try c.upload(data, name: name, progress: progress)
            guard reply.contains("Done saving") else {
                throw PrinterError.notSaved(name, Connection.message(reply).isEmpty ? "no confirmation" : Connection.message(reply))
            }
            // A just-saved file can take a moment to appear in the list.
            var files = try c.listFiles()
            for _ in 0..<3 where !files.contains("/data/\(name)") {
                Thread.sleep(forTimeInterval: 1)
                files = try c.listFiles()
            }
            guard files.contains("/data/\(name)") else {
                throw PrinterError.notSaved(name, "it isn't in the printer's file list (\(files.count) files)")
            }
            if startPrint {
                try c.expectOK(c.command("M23 0:/user/\(name)"), command: "the print")
            }
        }
    }

    /// Finds printers by FlashPrint's multicast probe. Takes about `seconds`.
    /// If the probe gets no answer (macOS can block multicast for an app),
    /// looks for port 8899 across the Mac's local subnets instead.
    public static func discover(seconds: Double = 2) async -> [DiscoveredPrinter] {
        let found = await Task.detached { discoverBlocking(seconds: seconds) }.value
        if !found.isEmpty { return found }
        var scanned = [DiscoveredPrinter]()
        let hosts = await Task.detached { scanLocalSubnets() }.value
        for host in hosts {
            let name = (try? await info(host: host))?.name ?? "FlashForge printer"
            scanned.append(DiscoveredPrinter(name: name, host: host))
        }
        return scanned
    }

    /// Addresses on the Mac's private IPv4 subnets (up to /24 each) with port 8899 open.
    static func scanLocalSubnets(timeout: Double = 1.5) -> [String] {
        var candidates = [UInt32]()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0 else { return [] }
        defer { freeifaddrs(ifap) }
        var p = ifap
        while let ifa = p?.pointee {
            defer { p = ifa.ifa_next }
            guard let a = ifa.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), let m = ifa.ifa_netmask,
                  ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0, ifa.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let addr = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            var mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let isPrivate = addr >> 24 == 10 || addr >> 20 == 0xAC1 || addr >> 16 == 0xC0A8
            guard isPrivate else { continue }
            mask = max(mask, 0xFFFF_FF00)  // at most 254 hosts per interface
            let net = addr & mask
            for h in 1..<(~mask) where net | h != addr { candidates.append(net | h) }
        }

        var open = [String]()
        var pending = [(fd: Int32, ip: UInt32)]()
        for ip in Set(candidates) {
            let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = port.bigEndian
            sa.sin_addr.s_addr = ip.bigEndian
            let r = withUnsafePointer(to: &sa) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if r == 0 || errno == EINPROGRESS { pending.append((fd, ip)) } else { Darwin.close(fd) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !pending.isEmpty, Date() < deadline {
            var fds = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            guard poll(&fds, nfds_t(fds.count), Int32(max(1, deadline.timeIntervalSinceNow * 1000))) > 0 else { break }
            var still = [(fd: Int32, ip: UInt32)]()
            for (i, entry) in pending.enumerated() {
                guard fds[i].revents != 0 else { still.append(entry); continue }
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(entry.fd, SOL_SOCKET, SO_ERROR, &err, &len)
                if err == 0 {
                    let ip = entry.ip
                    open.append("\(ip >> 24).\(ip >> 16 & 0xFF).\(ip >> 8 & 0xFF).\(ip & 0xFF)")
                }
                Darwin.close(entry.fd)
            }
            pending = still
        }
        pending.forEach { Darwin.close($0.fd) }
        return open.sorted()
    }

    // MARK: Helpers, internal for tests

    /// Names the printer stores safely: ASCII, no path separators, ending .gx.
    public static func safeFileName(_ name: String) -> String {
        var base = (name as NSString).lastPathComponent
        if base.lowercased().hasSuffix(".gx") { base = String(base.dropLast(3)) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_()+,."))
        base = String(base.unicodeScalars.map { $0.isASCII && allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "GuiderSlicer" }
        return String(base.prefix(60)) + ".gx"
    }

    static func parseInfo(_ reply: String) -> PrinterInfo {
        let f = fields(reply)
        return PrinterInfo(name: f["Machine Name"] ?? "FlashForge printer",
                           machineType: f["Machine Type"] ?? "",
                           firmware: f["Firmware"] ?? "")
    }

    static func parseStatus(m119: String, m27: String, m105: String) -> PrinterStatus {
        let f = fields(m119)
        var s = PrinterStatus(machineStatus: f["MachineStatus"] ?? "")
        s.moveMode = f["MoveMode"] ?? ""
        if let file = f["CurrentFile"], !file.isEmpty { s.currentFile = file }
        if let r = m27.range(of: #"byte (\d+)/(\d+)"#, options: .regularExpression) {
            let nums = m27[r].dropFirst(5).split(separator: "/").compactMap { Int($0) }
            if nums.count == 2, nums[1] > 0 { s.percentDone = nums[0] * 100 / nums[1] }
        }
        func temp(_ key: String) -> Int? {
            guard let r = m105.range(of: key + #":\s*(\d+)"#, options: .regularExpression) else { return nil }
            return Int(m105[r].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        s.nozzleTemp = temp("T0")
        s.bedTemp = temp("B")
        // "T0:53 /0 B:34/0": the target follows each "/".
        func target(_ key: String) -> Int? {
            guard let r = m105.range(of: key + #":\s*\d+\s*/\s*(\d+)"#, options: .regularExpression) else { return nil }
            return Int(m105[r].split(separator: "/").last!.trimmingCharacters(in: .whitespaces))
        }
        s.nozzleTarget = target("T0")
        s.bedTarget = target("B")
        return s
    }

    /// The M661 file list: entries each follow a "::" and 0xA3A3 plus a
    /// 4-byte length.
    static func parseFileList(_ bytes: Data) -> [String] {
        let marker: [UInt8] = [0x3A, 0x3A, 0xA3, 0xA3]
        let b = [UInt8](bytes)
        var names = [String]()
        var i = 0
        while i + 8 <= b.count {
            if Array(b[i..<i + 4]) == marker {
                let len = b[(i + 4)..<(i + 8)].reduce(0) { $0 << 8 | Int($1) }
                let start = i + 8
                if len > 0, start + len <= b.count, let s = String(bytes: b[start..<start + len], encoding: .utf8) {
                    names.append(s)
                    i = start + len
                    continue
                }
            }
            i += 1
        }
        return names
    }

    /// The image in an M662 reply's data: "**\u{A2}\u{A2}", a 4-byte length, then
    /// the bytes. Nil until all of it has arrived.
    static func parsePreview(_ bytes: Data) -> Data? {
        let b = [UInt8](bytes)
        let magic: [UInt8] = [0x2A, 0x2A, 0xA2, 0xA2]
        guard b.count >= 8, let i = (0...(b.count - 8)).first(where: { Array(b[$0..<$0 + 4]) == magic }) else { return nil }
        let len = b[(i + 4)..<(i + 8)].reduce(0) { $0 << 8 | Int($1) }
        guard len > 0, i + 8 + len <= b.count else { return nil }
        return Data(b[(i + 8)..<(i + 8 + len)])
    }

    /// The entry count in an M661 list's header, once the header has arrived.
    static func fileListCount(_ bytes: Data) -> Int? {
        let b = [UInt8](bytes)
        let magic: [UInt8] = [0x44, 0xAA, 0xAA, 0x44]
        guard b.count >= 8, let i = (0...(b.count - 8)).first(where: { Array(b[$0..<$0 + 4]) == magic }) else { return nil }
        return b[(i + 4)..<(i + 8)].reduce(0) { $0 << 8 | Int($1) }
    }

    private static func fields(_ reply: String) -> [String: String] {
        var out = [String: String]()
        for line in reply.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if out[key] == nil { out[key] = value }
        }
        // M119 packs several on one line: "Status: S:0 L:0 …"; MachineStatus and
        // CurrentFile have lines of their own.
        return out
    }

    // MARK: Connection

    private static func run<T: Sendable>(host: String, timeout: Double = 5,
                                         _ body: @escaping @Sendable (Connection) throws -> T) async throws -> T {
        var host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { throw PrinterError.noAddress }
        // "address:port" is accepted, for testing against a stand-in printer.
        var tcpPort = port
        if let colon = host.lastIndex(of: ":"), let p = UInt16(host[host.index(after: colon)...]) {
            tcpPort = p
            host = String(host[..<colon])
        }
        // One connection at a time: a second one (the file list, say) opened
        // during an upload takes control and leaves the printer stuck mid-file.
        await queue.acquire()
        defer { queue.release() }
        // A connection opened just after the last one closed loses its first
        // command, so keep them half a second apart.
        let gap = sessionGap.withLock { $0.timeIntervalSinceNow }
        if gap > 0 { try await Task.sleep(nanoseconds: UInt64(gap * 1e9)) }
        return try await Task.detached { [host, tcpPort] in
            let c = try Connection(host: host, port: tcpPort, timeout: timeout)
            defer {
                c.close()
                sessionGap.withLock { $0 = Date().addingTimeInterval(0.5) }
            }
            return try body(c)
        }.value
    }

    final class Connection: @unchecked Sendable {
        private let fd: Int32
        private let timeout: Double
        private var buffer = Data()

        init(host: String, port: UInt16, timeout: Double) throws {
            self.timeout = timeout
            var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                                 ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var res: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else {
                throw PrinterError.cannotConnect(host, "unknown address")
            }
            defer { freeaddrinfo(res) }
            fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            guard fd >= 0 else { throw PrinterError.cannotConnect(host, String(cString: strerror(errno))) }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

            // Non-blocking connect, so an absent printer fails in seconds.
            let flags = fcntl(fd, F_GETFL)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0 && errno != EINPROGRESS {
                let why = String(cString: strerror(errno))
                Darwin.close(fd)
                throw PrinterError.cannotConnect(host, why)
            }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            if poll(&p, 1, Int32(min(timeout, 5) * 1000)) <= 0 {
                Darwin.close(fd)
                throw PrinterError.cannotConnect(host, "no answer")
            }
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
            if err != 0 {
                Darwin.close(fd)
                throw PrinterError.cannotConnect(host, String(cString: strerror(err)))
            }
            _ = fcntl(fd, F_SETFL, flags)
        }

        func close() { Darwin.close(fd) }

        func write(_ data: Data) throws {
            try data.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    guard poll(&p, 1, Int32(timeout * 1000)) > 0 else { throw PrinterError.timedOut("sending") }
                    let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                    if n < 0 {
                        if errno == EINTR || errno == EAGAIN { continue }
                        throw PrinterError.cannotConnect("the printer", String(cString: strerror(errno)))
                    }
                    sent += n
                }
            }
        }

        /// Reads what has arrived, waiting up to `wait` seconds for the first byte.
        @discardableResult
        func read(wait: Double) throws -> Int {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, Int32(wait * 1000)) > 0 else { return 0 }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = recv(fd, &chunk, chunk.count, 0)
            if n == 0 { throw PrinterError.cannotConnect("the printer", "it closed the connection") }
            if n < 0 { return 0 }
            buffer.append(contentsOf: chunk[0..<n])
            return n
        }

        /// Sends "~<command>" and returns the reply from "CMD Mxx Received." to "ok".
        /// Anything before the echo (late replies to earlier writes) is dropped.
        @discardableResult
        func commandData(_ command: String, wait: Double? = nil) throws -> Data {
            let code = command.split(separator: " ").first.map(String.init) ?? command
            try write(Data("~\(command)\r\n".utf8))
            let echo = Data("CMD \(code) Received.".utf8)
            let deadline = Date().addingTimeInterval(wait ?? timeout)
            while Date() < deadline {
                if let start = buffer.range(of: echo) {
                    let rest = buffer[start.upperBound...]
                    if let ok = rest.range(of: Data("\r\nok\r\n".utf8)) ?? rest.range(of: Data("\nok\n".utf8)) {
                        let reply = buffer[start.lowerBound..<ok.upperBound]
                        buffer.removeSubrange(buffer.startIndex..<ok.upperBound)
                        return Data(reply)
                    }
                    // An error reply has no "ok": give it a moment to finish.
                    if rest.count > 2, String(decoding: rest, as: UTF8.self).localizedCaseInsensitiveContains("error"),
                       try read(wait: 0.3) == 0 {
                        let reply = buffer[start.lowerBound...]
                        buffer.removeAll()
                        return Data(reply)
                    }
                }
                try read(wait: max(0.05, min(0.5, deadline.timeIntervalSinceNow)))
            }
            throw PrinterError.timedOut(code)
        }

        func command(_ command: String, wait: Double? = nil) throws -> String {
            String(decoding: try commandData(command, wait: wait), as: UTF8.self)
        }

        func expectOK(_ reply: String, command: String) throws {
            guard reply.hasSuffix("ok\r\n") || reply.hasSuffix("ok\n") else {
                throw PrinterError.refused(command, Self.message(reply))
            }
        }

        static func message(_ reply: String) -> String {
            reply.split(whereSeparator: \.isNewline).dropFirst().filter { $0 != "ok" }.joined(separator: " ")
        }

        func takeControl() throws {
            // The Guider II sometimes ignores the first M601 on a fresh connection.
            let reply = try (try? command("M601 S1", wait: 3)) ?? command("M601 S1")
            guard reply.contains("Control Success") else {
                throw PrinterError.refused("the connection", Self.message(reply) + " (is FlashPrint connected to it?)")
            }
        }

        func releaseControl() { _ = try? command("M602", wait: 2) }

        func status() throws -> PrinterStatus {
            FlashForgePrinter.parseStatus(m119: try command("M119"), m27: try command("M27"), m105: try command("M105"))
        }

        func listFiles() throws -> [String] {
            _ = try commandData("M661")
            // The list follows the "ok": "D\u{AA}\u{AA}D", a 4-byte count, then
            // the entries. Read until all of them are in, or it stops arriving.
            let deadline = Date().addingTimeInterval(timeout)
            var list = FlashForgePrinter.parseFileList(buffer)
            while list.count < (FlashForgePrinter.fileListCount(buffer) ?? 0) || FlashForgePrinter.fileListCount(buffer) == nil,
                  Date() < deadline, try read(wait: 0.5) > 0 {
                list = FlashForgePrinter.parseFileList(buffer)
            }
            buffer.removeAll()
            return list
        }

        func preview(_ path: String) throws -> Data? {
            _ = try commandData("M662 \(path)")
            let deadline = Date().addingTimeInterval(3)
            var image = FlashForgePrinter.parsePreview(buffer)
            while image == nil, Date() < deadline, try read(wait: 0.5) > 0 {
                image = FlashForgePrinter.parsePreview(buffer)
            }
            buffer.removeAll()
            return image
        }

        /// About how long the printer takes to store what it has been sent.
        static func saveDelay(bytes: Int) -> Double { 1 + Double(bytes) / 200_000 }

        /// Sends the file's bytes, exactly as many as M28 announced: the Guider II
        /// counts them and reads whatever follows as commands. (FlashForge's
        /// older 4096-byte packets with a CRC header are NOT what this firmware
        /// takes: their extra bytes swallow the M29 and leave it stuck in BUILDING.)
        /// Returns the printer's reply to M29: "Done saving file." when it worked.
        func upload(_ data: Data, name: String, progress: @Sendable (Double) -> Void) throws -> String {
            try expectOK(command("M28 \(data.count) 0:/user/\(name)"), command: "the upload")
            progress(0)
            var offset = 0, chunks = 0
            while offset < data.count {
                let end = min(offset + 4096, data.count)
                try write(data.subdata(in: offset..<end))
                offset = end
                chunks += 1
                if chunks % 16 == 0 {
                    // The printer doesn't acknowledge chunks; just keep the receive side drained.
                    try read(wait: 0)
                    if buffer.count > 65536 { buffer.removeAll() }
                    progress(Double(offset) / Double(data.count))
                }
            }
            progress(1)
            // The printer ignores an M29 that arrives while it is still writing
            // the file to storage (seen on V1.5.5: 350 KB sent in 0.1 s, M29 lost;
            // the same M29 three seconds later answered at once). Give it time to
            // catch up, then ask, and ask again if it stays quiet.
            Thread.sleep(forTimeInterval: Self.saveDelay(bytes: data.count))
            for _ in 0..<4 {
                if let reply = try? command("M29", wait: 8) { return reply }
            }
            throw PrinterError.timedOut("M29")
        }
    }

    // MARK: Discovery

    private static func discoverBlocking(seconds: Double) -> [DiscoveredPrinter] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { Darwin.close(fd) }
        var ttl: UInt8 = 2
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))

        // FlashPrint's probe; any 20 bytes seem to do, but send what it sends.
        let probe: [UInt8] = [0x77, 0x77, 0x77, 0x2E, 0x75, 0x73, 0x72, 0x22, 0x65, 0x36, 0xC0] + Array(repeating: 0, count: 9)
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(19000).bigEndian
        inet_pton(AF_INET, "225.0.0.9", &dest.sin_addr)
        for _ in 0..<2 {
            _ = withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, probe, probe.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var found = [String: DiscoveredPrinter]()
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, Int32(max(1, deadline.timeIntervalSinceNow * 1000))) > 0 else { break }
            var buf = [UInt8](repeating: 0, count: 1024)
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &fromLen) }
            }
            guard n > 0 else { continue }
            var addr = from.sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &text, socklen_t(INET_ADDRSTRLEN))
            let host = String(cString: text)
            if let name = parseDiscoveryReply(Data(buf[0..<n])) {
                found[host] = DiscoveredPrinter(name: name, host: host)
            }
        }
        return found.values.sorted { $0.host < $1.host }
    }

    /// The reply starts with the printer's name, zero-padded.
    static func parseDiscoveryReply(_ data: Data) -> String? {
        guard data.count >= 32 else { return nil }
        let nameBytes = data.prefix(128).prefix { $0 != 0 }
        let name = String(decoding: nameBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Lets one task in at a time, the rest in the order they asked.
final class SerialQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if busy {
                waiting.append(c)
                lock.unlock()
            } else {
                busy = true
                lock.unlock()
                c.resume()
            }
        }
    }

    func release() {
        lock.lock()
        if waiting.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = waiting.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}
