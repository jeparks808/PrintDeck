import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A printer found on the local network.
public struct FoundPrinter: Sendable, Equatable, Identifiable, Hashable {
    /// What to connect to: "192.168.0.185", or "host:port" when the port isn't the usual one.
    public var address: String
    public var name: String
    public var kind: PrinterKind
    /// Firmware version or Moonraker version, when it says.
    public var detail: String
    public var id: String { address }
}

/// Finds printers on the phone's Wi-Fi: Elegoo printers answer SDCP's UDP discovery ("M99999" to port 3000), and
/// Moonraker printers answer `/server/info` on port 80 (COSMOS) or 7125. iOS only lets apps broadcast with a special
/// entitlement, so the discovery message also goes to every address on the local /24, one by one, as plain UDP.
public enum PrinterDiscovery {
    /// The device's own IPv4 address on the local network (Wi-Fi first), e.g. "192.168.0.23".
    public static func localIPv4() -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        var best: (rank: Int, ip: String)?
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let sa = i.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) || Int32(sa.pointee.sa_family) == AF_INET else { continue }
            let name = String(cString: i.pointee.ifa_name)
            var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: 32)
            inet_ntop(AF_INET, &addr, &buf, 32)
            let ip = String(cString: buf)
            guard !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { continue }
            let rank = name == "en0" ? 0 : name.hasPrefix("wl") ? 1 : name.hasPrefix("en") || name.hasPrefix("eth") ? 2 : 3
            if best == nil || rank < best!.rank { best = (rank, ip) }
        }
        return best?.ip
    }

    /// Every other address on the same /24 as `ip`.
    public static func neighbours(of ip: String) -> [String] {
        let parts = ip.split(separator: ".")
        guard parts.count == 4, let me = Int(parts[3]) else { return [] }
        let base = parts[0..<3].joined(separator: ".")
        return (1...254).filter { $0 != me }.map { "\(base).\($0)" }
    }

    /// Looks for `seconds` and returns what answered, SDCP printers first.
    public static func scan(seconds: Double = 3, sdcpPort: UInt16 = 3000, moonrakerPorts: [Int] = [80, 7125],
                            hosts: [String]? = nil) async -> [FoundPrinter] {
        let targets = hosts ?? localIPv4().map(neighbours) ?? []
        async let sdcp = Task.detached { sdcpScan(targets, port: sdcpPort, seconds: seconds) }.value
        async let moon = moonrakerScan(targets, ports: moonrakerPorts, seconds: seconds)
        var found = await sdcp
        // An SDCP printer that also runs Moonraker is COSMOS: prefer Moonraker for it.
        for m in await moon {
            let host = splitAddress(m.address)?.host
            found.removeAll { splitAddress($0.address)?.host == host }
            found.append(m)
        }
        return found.sorted { $0.address.compare($1.address, options: .numeric) == .orderedAscending }
    }

    /// SDCP discovery: "M99999" to each address (and the broadcast address, where allowed); replies are JSON
    /// {"Id", "Data": {"Name", "MachineName", "MainboardIP", "FirmwareVersion", …}}.
    static func sdcpScan(_ hosts: [String], port: UInt16, seconds: Double) -> [FoundPrinter] {
        let fd = socket(AF_INET, Int32(SOCK_DGRAM_VALUE), 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        let msg = Array("M99999".utf8)
        func sendTo(_ ip: String) {
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return }
            _ = withUnsafePointer(to: &a) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, msg, msg.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var found: [String: FoundPrinter] = [:]
        let end = Date().addingTimeInterval(seconds)
        var round = 0
        while Date() < end {
            if round < 2 {   // twice, in case a packet is lost
                sendTo("255.255.255.255")
                for h in hosts { sendTo(h) }
                round += 1
            }
            var buf = [UInt8](repeating: 0, count: 8192)
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            var ipBuf = [CChar](repeating: 0, count: 32)
            inet_ntop(AF_INET, &from.sin_addr, &ipBuf, 32)
            if let p = parseDiscovery(Data(buf[0..<n]), from: String(cString: ipBuf)) { found[p.address] = p }
        }
        return Array(found.values)
    }

    /// One SDCP discovery reply. The printer's websocket is on 3030; the simulator (which answers on another port)
    /// gives its own in "Port".
    public static func parseDiscovery(_ data: Data, from ip: String) -> FoundPrinter? {
        guard let j = (try? J.parse(data)) as? [String: Any] else { return nil }
        let d = J.dict(j, "Data") ?? j
        guard d["MainboardID"] != nil || d["MachineName"] != nil || d["Name"] != nil else { return nil }
        var host = J.string(d, "MainboardIP") ?? ""
        if host.isEmpty { host = ip }
        let port = J.int(d, "Port").map { $0 == 3030 ? "" : ":\($0)" } ?? ""
        return FoundPrinter(address: host + port, name: J.string(d, "Name") ?? J.string(d, "MachineName") ?? "Elegoo printer",
                            kind: .sdcp, detail: J.string(d, "FirmwareVersion") ?? "")
    }

    /// Moonraker: a quick TCP check of each port on every address, then `/server/info` on the ones that are open.
    static func moonrakerScan(_ hosts: [String], ports: [Int], seconds: Double) async -> [FoundPrinter] {
        let open = await Task.detached { openPorts(hosts, ports: ports, ms: Int32(min(seconds, 2) * 1000)) }.value
        return await withTaskGroup(of: FoundPrinter?.self) { g in
            for (h, p) in open {
                g.addTask {
                    let addr = p == 80 ? h : "\(h):\(p)"
                    guard let c = try? MoonrakerClient(address: addr, session: PrinterConnector.quickSession),
                          let info = try? await c.serverInfo() else { return nil }
                    return FoundPrinter(address: addr, name: "Klipper printer", kind: .moonraker,
                                        detail: info.version.isEmpty || info.version == "?" ? "Moonraker" : "Moonraker \(info.version)")
                }
            }
            var out: [FoundPrinter] = []
            for await f in g { if let f { out.append(f) } }
            return out
        }
    }

    /// Non-blocking connects to every (host, port) at once; those that connect within `ms` are open.
    static func openPorts(_ hosts: [String], ports: [Int], ms: Int32) -> [(String, Int)] {
        var socks: [(fd: Int32, host: String, port: Int)] = []
        defer { for s in socks { close(s.fd) } }
        for h in hosts {
            for port in ports {
                let fd = socket(AF_INET, Int32(SOCK_STREAM_VALUE), 0)
                guard fd >= 0 else { continue }
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
                var a = sockaddr_in()
                a.sin_family = sa_family_t(AF_INET)
                a.sin_port = UInt16(port).bigEndian
                guard inet_pton(AF_INET, h, &a.sin_addr) == 1 else { close(fd); continue }
                _ = withUnsafePointer(to: &a) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                socks.append((fd, h, port))
            }
        }
        var open: [(String, Int)] = []
        var pending = socks.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
        let end = Date().addingTimeInterval(Double(ms) / 1000)
        var done = Set<Int32>()
        while Date() < end, done.count < socks.count {
            let left = Int32(max(1, end.timeIntervalSinceNow * 1000))
            guard poll(&pending, nfds_t(pending.count), left) > 0 else { break }
            for (i, p) in pending.enumerated() where p.revents != 0 && !done.contains(p.fd) {
                done.insert(p.fd)
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(p.fd, SOL_SOCKET, SO_ERROR, &err, &len)
                if err == 0 && p.revents & Int16(POLLOUT) != 0 { open.append((socks[i].host, socks[i].port)) }
                pending[i].events = 0
                pending[i].fd = -1
            }
        }
        return open
    }
}

#if canImport(Glibc)
private let SOCK_DGRAM_VALUE = Int(SOCK_DGRAM.rawValue)
private let SOCK_STREAM_VALUE = Int(SOCK_STREAM.rawValue)
#else
private let SOCK_DGRAM_VALUE = Int(SOCK_DGRAM)
private let SOCK_STREAM_VALUE = Int(SOCK_STREAM)
#endif
