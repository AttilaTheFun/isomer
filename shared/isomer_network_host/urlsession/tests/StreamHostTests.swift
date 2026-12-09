// URLSessionHTTPStreamHost against a server of the test's own on the
// loopback: a body sent in parts some time apart is read a part at a time,
// as it arrives, not at its end; a stopped exchange reads nothing more; and
// a refused connection fails `open` with the reason the guest's URLError
// takes.

import Foundation
import IsomerNetworkWasmHost
import IsomerURLSessionNetwork
import Testing
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@Suite struct StreamHostTests {
    @Test func aBodyIsReadAsItArrives() async throws {
        let server = try DripServer(parts: 3, gap: .milliseconds(400))
        let host: any HTTPStreamHost = URLSessionHTTPStreamHost()
        let head = try await host.open(method: "GET", url: server.url, headers: "[]", body: [], timeout: 10)
        #expect(head.status == 200)
        // The fields as JSON (whose encoder writes "/" as "\/").
        #expect(head.headers.lowercased().contains("content-type"))
        let clock = ContinuousClock()
        let start = clock.now
        var text = ""
        var firstAfter: Duration?
        while true {
            let part = try await host.read(id: head.id)
            if part.isEmpty { break }
            if firstAfter == nil { firstAfter = start.duration(to: clock.now) }
            text += String(decoding: part, as: UTF8.self)
        }
        #expect(text == "part 0;part 1;part 2;")
        // The first part came well before the last was sent (800 ms after it).
        let first = try #require(firstAfter)
        #expect(first < .milliseconds(600), "the first part came after \(first): the body was handed over whole")
        // Once ended, the exchange is gone: reading again reads nothing.
        #expect(try await host.read(id: head.id).isEmpty)
    }

    @Test func stopEndsAReadWaitingForTheNextPart() async throws {
        let server = try DripServer(parts: 5, gap: .milliseconds(400))
        let host: any HTTPStreamHost = URLSessionHTTPStreamHost()
        let head = try await host.open(method: "GET", url: server.url, headers: "[]", body: [], timeout: 10)
        let first = try await host.read(id: head.id)
        #expect(String(decoding: first, as: UTF8.self).hasPrefix("part 0;"))
        // A read waiting for the next part (400 ms off): stopped, it ends
        // empty at once. (Without the stop it would read "part 1;".)
        async let waiting = host.read(id: head.id)
        try await Task.sleep(for: .milliseconds(50))
        host.stop(id: head.id)
        let next = try await waiting
        #expect(next.isEmpty, "the waiting read got \(String(decoding: next, as: UTF8.self)) after the stop")
        #expect(try await host.read(id: head.id).isEmpty, "a stopped exchange reads nothing more")
    }

    @Test func aBodyLeftUnreadIsReapedAndItsNextReadFails() async throws {
        let server = try DripServer(parts: 5, gap: .milliseconds(100))
        let host: any HTTPStreamHost = URLSessionHTTPStreamHost(idleLimit: .milliseconds(300))
        let head = try await host.open(method: "GET", url: server.url, headers: "[]", body: [], timeout: 10)
        _ = try await host.read(id: head.id)
        // Unread past the limit: the sweep (a timer, no other traffic) closes
        // it, and the next read fails rather than looking like the body's end.
        try await Task.sleep(for: .milliseconds(1500))
        do {
            let part = try await host.read(id: head.id)
            Issue.record("a reaped exchange read \(part.count) bytes")
        } catch {
            #expect("\(error)".hasPrefix("timedOut"), "\(error)")
        }
    }

    @Test func twoReadsAtOnceAreEachAnswered() async throws {
        let server = try DripServer(parts: 3, gap: .milliseconds(300))
        let host: any HTTPStreamHost = URLSessionHTTPStreamHost()
        let head = try await host.open(method: "GET", url: server.url, headers: "[]", body: [], timeout: 10)
        // Two reads before either is answered: each takes a part, in turn,
        // neither left waiting for good.
        async let first = host.read(id: head.id)
        async let second = host.read(id: head.id)
        let parts = try await [first, second].map { String(decoding: $0, as: UTF8.self) }
        #expect(Set(parts) == ["part 0;", "part 1;"], "\(parts)")
        host.stop(id: head.id)
    }

    @Test func aRefusedConnectionFailsToOpen() async throws {
        // A port the test held and let go of: nothing listens there.
        let port = try DripServer.freePort()
        let host: any HTTPStreamHost = URLSessionHTTPStreamHost()
        do {
            _ = try await host.open(method: "GET", url: "http://127.0.0.1:\(port)/", headers: "[]", body: [], timeout: 10)
            Issue.record("open answered with no server there")
        } catch {
            #expect("\(error)".hasPrefix("cannotConnectToHost"), "\(error)")
        }
    }
}

#if canImport(Glibc)
private let cSend = Glibc.send
private let cListen = Glibc.listen
#else
private let cSend = Darwin.send
private let cListen = Darwin.listen
#endif

/// One HTTP/1.1 exchange on the loopback: `parts` chunks ("part <n>;") of
/// a chunked body, `gap` apart, the first `gap` after the head.
final class DripServer: @unchecked Sendable {
    let port: Int
    var url: String { "http://127.0.0.1:\(port)/drip" }
    private let listener: Int32

    init(parts: Int, gap: Duration) throws {
        // A client that stops reading closes its end: a write after that
        // fails rather than ending the test process.
        signal(SIGPIPE, SIG_IGN)
        let made = try Self.listen()
        listener = made.socket
        port = made.port
        let listener = listener
        Thread.detachNewThread {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            // The request, to its blank line.
            var request = [UInt8]()
            var byte: UInt8 = 0
            while recv(client, &byte, 1, 0) == 1 {
                request.append(byte)
                if request.suffix(4) == [13, 10, 13, 10] { break }
            }
            Self.send(client, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
            for n in 0..<parts {
                Thread.sleep(forTimeInterval: Double(gap.components.attoseconds) / 1e18 + Double(gap.components.seconds))
                let part = "part \(n);"
                guard Self.send(client, String(part.utf8.count, radix: 16) + "\r\n" + part + "\r\n") else { return }
            }
            _ = Self.send(client, "0\r\n\r\n")
        }
    }

    deinit {
        close(listener)
    }

    /// A port nothing listens on.
    static func freePort() throws -> Int {
        let made = try listen()
        close(made.socket)
        return made.port
    }

    @discardableResult
    private static func send(_ client: Int32, _ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBytes { cSend(client, $0.baseAddress, $0.count, 0) } == bytes.count
    }

    /// A socket listening on 127.0.0.1, on a port of the system's choosing.
    private static func listen() throws -> (socket: Int32, port: Int) {
        #if canImport(Glibc)
        let socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard socket >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) }
        }
        guard bound == 0, cListen(socket, 1) == 0 else { close(socket); throw POSIXError(.EADDRINUSE) }
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) }
        }
        return (socket, Int(UInt16(bigEndian: address.sin_port)))
    }
}
