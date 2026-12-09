// The hosts' side of Foundation's networking: what a host implements as
// swift_ffi interfaces (the browser's fetch and WebSocket, Android's
// HttpURLConnection and socket client, Apple's URLSession in a WasmKit shell),
// and the adapters that make them IsomerFoundation's transports. A host
// injects its implementations under `NetworkHostKey`'s keys (the web's boot
// does, as an app injects its own services) or hands them to
// `installIsomerNetworkHosts(http:webSocket:)` (Kotlin, before the runtime
// starts); the platform runtime installs what was injected when it starts
// (`installInjectedNetworkHosts`).
//
// A host reports a failure to get any answer by throwing with a message
// that starts with the reason, `NetworkTransportError.Reason`'s raw value
// ("timedOut: no answer in 60 s"); an answer with an error status is an
// answer.

import Foundation
import IsomerFFI
import IsomerFoundation

/// The keys of Isomer's own entries among the injected dependencies.
@ExportedEnum
public enum NetworkHostKey: String {
    case isomerHTTP
    case isomerWebSocket
    /// An `HTTPStreamHost`, beside the `HTTPHost` (a host that can read a
    /// body as it arrives).
    case isomerHTTPStream
}

/// A host's answer to one HTTP request.
@ExportedStruct
public struct HTTPHostResponse {
    public let status: Int32
    /// The header fields, as JSON: `[["name", "value"], …]`.
    public let headers: String
    public let body: [UInt8]
    /// The URL that answered, after redirects ("" for the request's own).
    public let url: String
}

/// One HTTP exchange, whole bodies both ways, content codings undone.
@ExportedInterface(namespace: "isomer")
public protocol HTTPHost {
    /// `headers` as `HTTPHostResponse.headers` has them; `timeout` in
    /// seconds.
    func send(method: String, url: String, headers: String, body: [UInt8], timeout: Double) async throws
        -> HTTPHostResponse
}

/// The head of a response whose body is read as it arrives: the exchange's
/// id for `HTTPStreamHost.read`, and the response as `HTTPHostResponse` has
/// it.
@ExportedStruct
public struct HTTPHostStreamHead {
    public let id: Int32
    public let status: Int32
    /// The header fields, as JSON: `[["name", "value"], …]`.
    public let headers: String
    /// The URL that answered, after redirects ("" for the request's own).
    public let url: String
}

/// HTTP exchanges whose response bodies are read as they arrive (a browser's
/// `fetch` and its `ReadableStream`): what `URLSession.bytes(for:)` and a
/// data delegate's `didReceive data` are given a part at a time.
@ExportedInterface(namespace: "isomer")
public protocol HTTPStreamHost {
    /// Sends the request and answers once the response's head has come, as
    /// `HTTPHost.send` does but without the body. Throws as `send` does.
    func open(method: String, url: String, headers: String, body: [UInt8], timeout: Double) async throws
        -> HTTPHostStreamHead
    /// The next part of the body, as much as has arrived; empty once it has
    /// ended. Throws (`networkConnectionLost: …`, `timedOut: …`) when the
    /// exchange breaks off.
    func read(id: Int32) async throws -> [UInt8]
    /// Stops the exchange: the app wants no more of it.
    func stop(id: Int32)
}

/// One HTTP exchange whose body the host writes to a file as it arrives,
/// never holding it whole: `URLSession`'s download tasks, for a file of any
/// size. Only a host whose paths are the app's own installs one (Android's
/// compiled runtime): a wasm guest's paths aren't its host's, so there
/// `URLSession` writes the body it was sent.
@ExportedInterface(namespace: "isomer")
public protocol HTTPDownloadHost {
    /// As `HTTPHost.send`, the body (an error status's too) written to the
    /// file at `path`, which it replaces; the answer's `body` empty.
    func download(method: String, url: String, headers: String, body: [UInt8], timeout: Double, path: String)
        async throws -> HTTPHostResponse
}

/// What a WebSocket received: `kind` 0 text, 1 data, 2 closed (then `code`
/// and `text`, the reason).
@ExportedStruct
public struct WebSocketHostEvent {
    public let kind: Int32
    public let text: String
    public let data: [UInt8]
    public let code: Int32
}

/// WebSocket connections, by the id `open` gives each.
@ExportedInterface(namespace: "isomer")
public protocol WebSocketHost {
    /// Opens a connection; `protocols` and `headers` as JSON arrays. Throws
    /// when it cannot.
    func open(url: String, protocols: String, headers: String, timeout: Double) async throws -> Int32
    /// The subprotocol the server chose ("" for none).
    func subprotocol(id: Int32) -> String
    func sendText(id: Int32, text: String) async throws
    func sendData(id: Int32, data: [UInt8]) async throws
    /// The next message, or the close (repeated to every later call).
    func next(id: Int32) async throws -> WebSocketHostEvent
    /// Closes the connection; a pending `next` answers with the close.
    /// (Not `close`: the generated proxies have their own, which releases
    /// them.)
    func disconnect(id: Int32, code: Int32, reason: String)
}

/// Installs the hosts' implementations as Foundation's transports (what a
/// Kotlin host calls before the runtime starts).
@ExportedFunction(namespace: "isomer")
public func installIsomerNetworkHosts(http: any HTTPHost, webSocket: any WebSocketHost) {
    IsomerNetwork.http = HostHTTPTransport(host: http)
    IsomerNetwork.webSocket = HostWebSocketTransport(host: webSocket)
}

/// Installs the host's streams beside the HTTP host `installIsomerNetworkHosts`
/// installed (what a Kotlin host calls after it, before the runtime starts):
/// `URLSession` then reads a body as it arrives, a part at a time.
@ExportedFunction(namespace: "isomer")
public func installIsomerHTTPStreamHost(stream: any HTTPStreamHost) {
    guard let installed = IsomerNetwork.http as? HostHTTPTransport else { return }
    IsomerNetwork.http = HostHTTPTransport(host: installed.host, streamHost: stream)
}

/// Installs the host's downloads to a file (what a Kotlin host calls before
/// the runtime starts): `URLSession`'s download tasks then go through it,
/// whatever HTTP host is installed.
@ExportedFunction(namespace: "isomer")
public func installIsomerDownloadHost(download: any HTTPDownloadHost) {
    downloadHost.set(download)
}

/// The host's downloads to a file, when one was installed. (A lock, not
/// Synchronization's Mutex, which Apple's platforms have from iOS 18 and
/// macOS 15 alone.)
private let downloadHost = InstalledDownloadHost()

private final class InstalledDownloadHost: @unchecked Sendable {
    private let lock = NSLock()
    private var host: (any HTTPDownloadHost)?

    func set(_ host: any HTTPDownloadHost) {
        lock.lock()
        defer { lock.unlock() }
        self.host = host
    }

    func get() -> (any HTTPDownloadHost)? {
        lock.lock()
        defer { lock.unlock() }
        return host
    }
}

/// Installs what the host injected under `NetworkHostKey`'s keys, keeping
/// transports already installed where it injected none.
public func installInjectedNetworkHosts() {
    if let http = injected(.isomerHTTP, as: (any HTTPHost).self) {
        IsomerNetwork.http = HostHTTPTransport(
            host: http, streamHost: injected(.isomerHTTPStream, as: (any HTTPStreamHost).self))
    }
    if let webSocket = injected(.isomerWebSocket, as: (any WebSocketHost).self) {
        IsomerNetwork.webSocket = HostWebSocketTransport(host: webSocket)
    }
}

private func injected<T>(_ key: NetworkHostKey, as type: T.Type) -> T? {
    (dependencies[key] as? Lazy<T>)?.value ?? dependencies[key] as? T
}

/// The reason a host's error names, `.unknown` when it names none.
func transportError(_ error: any Error) -> NetworkTransportError {
    if let error = error as? NetworkTransportError { return error }
    let message = "\(error)"
    for reason in [NetworkTransportError.Reason.timedOut, .cannotFindHost, .cannotConnectToHost,
                   .networkConnectionLost, .notConnectedToInternet, .secureConnectionFailed,
                   .cancelled, .badServerResponse] where message.contains(reason.rawValue + ":")
        || message.hasSuffix(reason.rawValue) {
        return NetworkTransportError(reason, message: message)
    }
    return NetworkTransportError(.unknown, message: message)
}

/// Header fields as the JSON the hosts read and write.
func headersJSON(_ fields: [(name: String, value: String)]) -> String {
    (try? String(decoding: JSONEncoder().encode(fields.map { [$0.name, $0.value] }), as: UTF8.self)) ?? "[]"
}

func headerFields(_ json: String) -> [(name: String, value: String)] {
    guard let pairs = try? JSONDecoder().decode([[String]].self, from: Data(json.utf8)) else { return [] }
    return pairs.compactMap { $0.count == 2 ? (name: $0[0], value: $0[1]) : nil }
}

// The host objects are used from the runtime's tasks: a JavaScript one only
// ever from its one thread, a Kotlin or Swift one is safe from any.
final class HostHTTPTransport: HTTPTransport, @unchecked Sendable {
    let host: any HTTPHost
    /// Reads bodies as they arrive, where the host can.
    let streamHost: (any HTTPStreamHost)?

    init(host: any HTTPHost, streamHost: (any HTTPStreamHost)? = nil) {
        self.host = host
        self.streamHost = streamHost
    }

    /// Through the host's streams when it has them (the body read a part at
    /// a time); else sent, and the body handed over in one part.
    func stream(_ request: HTTPTransportRequest) async throws -> (response: HTTPTransportResponse, body: any HTTPTransportBody) {
        guard let streamHost else {
            var response = try await send(request)
            let body = HTTPTransportWholeBody(response.body)
            response.body = Data()
            return (response, body)
        }
        let head: HTTPHostStreamHead
        do {
            head = try await streamHost.open(
                method: request.method, url: request.url.absoluteString,
                headers: headersJSON(request.headerFields), body: [UInt8](request.body),
                timeout: request.timeoutInterval)
        } catch {
            throw transportError(error)
        }
        let response = HTTPTransportResponse(
            statusCode: Int(head.status), headerFields: headerFields(head.headers),
            body: Data(), url: head.url.isEmpty ? nil : URL(string: head.url))
        return (response, HostStreamBody(host: streamHost, id: head.id))
    }

    func send(_ request: HTTPTransportRequest) async throws -> HTTPTransportResponse {
        let answer: HTTPHostResponse
        do {
            answer = try await host.send(
                method: request.method, url: request.url.absoluteString,
                headers: headersJSON(request.headerFields), body: [UInt8](request.body),
                timeout: request.timeoutInterval)
        } catch {
            throw transportError(error)
        }
        return HTTPTransportResponse(
            statusCode: Int(answer.status), headerFields: headerFields(answer.headers),
            body: Data(answer.body), url: answer.url.isEmpty ? nil : URL(string: answer.url))
    }

    /// Through the host's downloads to a file when it has them (the body
    /// written as it arrives); else sent, and the body written here.
    func download(_ request: HTTPTransportRequest, to file: URL) async throws -> HTTPTransportResponse {
        guard let downloads = downloadHost.get() else {
            var response = try await send(request)
            try response.body.write(to: file)
            response.body = Data()
            return response
        }
        let answer: HTTPHostResponse
        do {
            answer = try await downloads.download(
                method: request.method, url: request.url.absoluteString,
                headers: headersJSON(request.headerFields), body: [UInt8](request.body),
                timeout: request.timeoutInterval, path: file.path)
        } catch {
            throw transportError(error)
        }
        return HTTPTransportResponse(
            statusCode: Int(answer.status), headerFields: headerFields(answer.headers),
            body: Data(), url: answer.url.isEmpty ? nil : URL(string: answer.url))
    }
}

/// A body read from the host's stream a part at a time.
final class HostStreamBody: HTTPTransportBody, @unchecked Sendable {
    let host: any HTTPStreamHost
    let id: Int32
    private let lock = NSLock()
    private var ended = false

    init(host: any HTTPStreamHost, id: Int32) {
        self.host = host
        self.id = id
    }

    func next() async throws -> Data? {
        if isEnded { return nil }
        let part: [UInt8]
        do {
            part = try await host.read(id: id)
        } catch {
            markEnded()
            throw transportError(error)
        }
        if part.isEmpty {
            markEnded()
            return nil
        }
        return Data(part)
    }

    func cancel() {
        guard !isEnded else { return }
        markEnded()
        host.stop(id: id)
    }

    private var isEnded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ended
    }

    private func markEnded() {
        lock.lock()
        ended = true
        lock.unlock()
    }

    deinit {
        if !ended { host.stop(id: id) }
    }
}

final class HostWebSocketTransport: WebSocketTransport, @unchecked Sendable {
    let host: any WebSocketHost

    init(host: any WebSocketHost) { self.host = host }

    func connect(_ request: WebSocketTransportRequest) async throws -> any WebSocketTransportConnection {
        let encoder = JSONEncoder()
        let protocols = (try? String(decoding: encoder.encode(request.protocols), as: UTF8.self)) ?? "[]"
        do {
            let id = try await host.open(
                url: request.url.absoluteString, protocols: protocols,
                headers: headersJSON(request.headerFields), timeout: request.timeoutInterval)
            return HostWebSocketConnection(host: host, id: id)
        } catch {
            throw transportError(error)
        }
    }
}

final class HostWebSocketConnection: WebSocketTransportConnection, @unchecked Sendable {
    let host: any WebSocketHost
    let id: Int32

    init(host: any WebSocketHost, id: Int32) {
        self.host = host
        self.id = id
    }

    var subprotocol: String? {
        let chosen = host.subprotocol(id: id)
        return chosen.isEmpty ? nil : chosen
    }

    func send(text: String) async throws {
        do { try await host.sendText(id: id, text: text) } catch { throw transportError(error) }
    }

    func send(data: Data) async throws {
        do { try await host.sendData(id: id, data: [UInt8](data)) } catch { throw transportError(error) }
    }

    func receive() async throws -> WebSocketTransportEvent {
        let event: WebSocketHostEvent
        do { event = try await host.next(id: id) } catch { throw transportError(error) }
        switch event.kind {
        case 0: return .text(event.text)
        case 1: return .data(Data(event.data))
        default: return .closed(code: Int(event.code), reason: Data(event.text.utf8))
        }
    }

    func close(code: Int, reason: Data) {
        host.disconnect(id: id, code: Int32(code), reason: String(decoding: reason, as: UTF8.self))
    }
}
