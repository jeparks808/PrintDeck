import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A text websocket, as the SDCP client needs it. On iOS it is URLSession's; on Linux (where swift-corelibs'
/// websocket needs a libcurl built with websocket support, which most distributions lack) it is a small RFC 6455
/// client over a plain socket, so the SDCP code can be tested against the simulator.
protocol WebSocketLink: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

func makeWebSocket(host: String, port: Int, path: String, session: URLSession) throws -> WebSocketLink {
    #if canImport(FoundationNetworking)
    return try SocketWebSocket(host: host, port: port, path: path)
    #else
    guard let url = URL(string: "ws://\(host):\(port)\(path)") else { throw PrinterError.badAddress(host) }
    return URLSessionWebSocket(session.webSocketTask(with: url))
    #endif
}

#if !canImport(FoundationNetworking)
final class URLSessionWebSocket: WebSocketLink, @unchecked Sendable {
    let task: URLSessionWebSocketTask
    init(_ task: URLSessionWebSocketTask) {
        self.task = task
        task.resume()
    }
    func send(_ text: String) async throws { try await task.send(.string(text)) }
    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }
    func close() { task.cancel(with: .goingAway, reason: nil) }
}
#endif

#if canImport(FoundationNetworking)
/// RFC 6455 over a blocking socket, read on a thread of its own (Linux only; used for tests and pdcli).
final class SocketWebSocket: WebSocketLink, @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var buffer: [String] = []
    private var waiting: CheckedContinuation<String, Error>?
    private var failure: Error?

    init(host: String, port: Int, path: String) throws {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { throw PrinterError.badAddress(host) }
        defer { freeaddrinfo(res) }
        let s = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard s >= 0 else { throw PrinterError.nothingAnswered(host) }
        var tv = timeval(tv_sec: 4, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard Glibc_connect(s, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 else { _ = Glibc_close(s); throw PrinterError.nothingAnswered(host) }
        fd = s
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let req = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        try write(Array(req.utf8))
        // The handshake reply, up to the blank line.
        var head = [UInt8]()
        while !(head.count >= 4 && head.suffix(4) == [13, 10, 13, 10]) {
            guard let b = try readBytes(1).first else { throw PrinterError.nothingAnswered(host) }
            head.append(b)
            if head.count > 8192 { throw PrinterError.badReply("websocket handshake") }
        }
        guard String(decoding: head, as: UTF8.self).hasPrefix("HTTP/1.1 101") else {
            _ = Glibc_close(fd)
            throw PrinterError.badReply("websocket handshake")
        }
        let t = Thread { [weak self] in self?.readLoop() }
        t.start()
    }

    private func write(_ bytes: [UInt8]) throws {
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { Glibc_send(fd, $0.baseAddress, $0.count, 0) }
            guard n > 0 else { throw PrinterError.badReply("websocket closed") }
            off += n
        }
    }

    private func readBytes(_ count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = out[got...].withUnsafeMutableBytes { Glibc_recv(fd, $0.baseAddress, $0.count, 0) }
            guard n > 0 else { throw PrinterError.badReply("websocket closed") }
            got += n
        }
        return out
    }

    private func readLoop() {
        do {
            while true {
                let h = try readBytes(2)
                let op = h[0] & 0x0F
                var n = Int(h[1] & 0x7F)
                if n == 126 { let b = try readBytes(2); n = Int(b[0]) << 8 | Int(b[1]) }
                else if n == 127 { n = try readBytes(8).reduce(0) { $0 << 8 | Int($1) } }
                let mask = h[1] & 0x80 != 0 ? try readBytes(4) : nil
                var payload = n > 0 ? try readBytes(n) : []
                if let mask { for i in payload.indices { payload[i] ^= mask[i % 4] } }
                if op == 8 { throw PrinterError.badReply("websocket closed") }
                if op == 9 {   // ping: answer with the same payload, or the server hangs up
                    let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
                    try sendFrame([0x8A, 0x80 | UInt8(min(125, payload.count))] + mask + payload.prefix(125).enumerated().map { $1 ^ mask[$0 % 4] })
                }
                if op == 1 { deliver(String(decoding: payload, as: UTF8.self)) }
            }
        } catch { finish(error) }
    }

    private func deliver(_ s: String) {
        lock.lock()
        if let w = waiting { waiting = nil; lock.unlock(); w.resume(returning: s); return }
        buffer.append(s)
        lock.unlock()
    }

    private func finish(_ e: Error) {
        lock.lock()
        failure = e
        let w = waiting
        waiting = nil
        lock.unlock()
        w?.resume(throwing: e)
    }

    func send(_ text: String) async throws {
        let p = Array(text.utf8)
        var frame: [UInt8] = [0x81]
        if p.count < 126 { frame.append(0x80 | UInt8(p.count)) }
        else if p.count < 65536 { frame += [0x80 | 126, UInt8(p.count >> 8), UInt8(p.count & 0xFF)] }
        else { frame.append(0x80 | 127); frame += (0..<8).reversed().map { UInt8((p.count >> ($0 * 8)) & 0xFF) } }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame += mask
        frame += p.enumerated().map { $1 ^ mask[$0 % 4] }
        try sendFrame(frame)
    }

    private func sendFrame(_ frame: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        try write(frame)
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if !buffer.isEmpty { let s = buffer.removeFirst(); lock.unlock(); c.resume(returning: s); return }
            if let failure { lock.unlock(); c.resume(throwing: failure); return }
            waiting = c
            lock.unlock()
        }
    }

    func close() {
        shutdown(fd, Int32(SHUT_RDWR))
        _ = Glibc_close(fd)
    }
}

// The C functions under names that don't clash with the methods above.
@inline(__always) private func Glibc_connect(_ s: Int32, _ a: UnsafePointer<sockaddr>!, _ l: socklen_t) -> Int32 { connect(s, a, l) }
@inline(__always) private func Glibc_close(_ s: Int32) -> Int32 { close(s) }
@inline(__always) private func Glibc_send(_ s: Int32, _ b: UnsafeRawPointer?, _ n: Int, _ f: Int32) -> Int { send(s, b, n, f) }
@inline(__always) private func Glibc_recv(_ s: Int32, _ b: UnsafeMutableRawPointer?, _ n: Int, _ f: Int32) -> Int { recv(s, b, n, f) }
#endif
