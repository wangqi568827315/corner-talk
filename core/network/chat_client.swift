import Foundation

struct StreamTimeouts: Sendable {
    var firstByte: TimeInterval = 30
    var idle: TimeInterval = 60
    var total: TimeInterval = 600
}

actor StreamClock {
    private let started: Date
    private var lastByte: Date?
    init(started: Date = Date()) { self.started = started }
    func received(at date: Date = Date()) { lastByte = date }
    func check(_ limits: StreamTimeouts, at now: Date = Date()) throws {
        if now.timeIntervalSince(started) >= limits.total { throw ChatError.totalTimeout }
        if let lastByte {
            if now.timeIntervalSince(lastByte) >= limits.idle { throw ChatError.idleTimeout }
        } else if now.timeIntervalSince(started) >= limits.firstByte { throw ChatError.firstByteTimeout }
    }
}

final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ChatClient: Sendable {
    let session: URLSession
    var timeouts = StreamTimeouts()

    init(session: URLSession? = nil, timeouts: StreamTimeouts = StreamTimeouts()) {
        if let session { self.session = session } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 600
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
        }
        self.timeouts = timeouts
    }

    static func isLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]"
    }

    static func isLocalEndpoint(_ base: String) -> Bool {
        guard let components = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = components.host else { return false }
        return isLocalHost(host)
    }

    static func endpoint(_ base: String) throws -> URL {
        guard var components = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              scheme == "https" || (scheme == "http" && isLocalHost(host)),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { throw ChatError.invalidURL }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + (components.path.isEmpty ? "" : components.path + "/") + "chat/completions"
        guard let url = components.url else { throw ChatError.invalidURL }
        return url
    }

    static func request(provider: ProviderRecord, model: ModelRecord, key: String?,
                        messages: [WireMessage], thinkingEnabled: Bool = false,
                        tools: [WireTool]? = nil,
                        stream: Bool = true, maxTokens: Int? = nil) throws -> URLRequest {
        struct Body: Encodable {
            struct Thinking: Encodable { let type: String }
            struct StreamOptions: Encodable { let include_usage = true }
            let model: String
            let messages: [WireMessage]
            let stream: Bool
            let max_tokens: Int?
            let thinking: Thinking?
            let stream_options: StreamOptions?
            let tools: [WireTool]?
            let tool_choice: String?
        }
        var request = URLRequest(url: try endpoint(provider.baseURL))
        request.httpMethod = "POST"
        if let key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        let thinking = model.supportsThinking ? Body.Thinking(type: thinkingEnabled ? "enabled" : "disabled") : nil
        let streamOptions = (stream && provider.kind == .deepSeek) ? Body.StreamOptions() : nil
        let activeTools = (tools?.isEmpty == false) ? tools : nil
        let toolChoice = activeTools != nil ? "auto" : nil
        request.httpBody = try JSONEncoder().encode(Body(model: model.modelID, messages: messages,
            stream: stream, max_tokens: maxTokens, thinking: thinking, stream_options: streamOptions,
            tools: activeTools, tool_choice: toolChoice))
        return request
    }

    func testConnection(provider: ProviderRecord, model: ModelRecord, key: String?) async throws -> Int {
        var req = try Self.request(provider: provider, model: model, key: key,
                                   messages: [WireMessage(role: "user", content: "hi")],
                                   thinkingEnabled: false, stream: false, maxTokens: 1)
        req.timeoutInterval = 15
        let start = Date()
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw ChatError.malformedStream }
        try Self.validateStatus(http.statusCode)
        guard !data.isEmpty, (try? JSONSerialization.jsonObject(with: data)) != nil else {
            throw ChatError.malformedStream
        }
        return max(1, Int(Date().timeIntervalSince(start) * 1000))
    }

    static func validateStatus(_ code: Int) throws {
        switch code {
        case 200..<300: break
        case 401: throw ChatError.unauthorized
        case 403: throw ChatError.forbidden
        case 429: throw ChatError.rateLimited
        case 500..<600: throw ChatError.serverError
        default: throw ChatError.http(code)
        }
    }

    func stream(_ request: URLRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let clock = StreamClock()
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            let (bytes, response) = try await session.bytes(for: request)
                            guard let response = response as? HTTPURLResponse else { throw ChatError.malformedStream }
                            try Self.validateStatus(response.statusCode)
                            var parser = SSEParser()
                            var terminated = false
                            var lastTouch = Date.distantPast
                            var buffer = Data()
                            for try await byte in bytes {
                                try Task.checkCancellation()
                                let now = Date()
                                if now.timeIntervalSince(lastTouch) >= 0.04 {
                                    await clock.received(at: now)
                                    lastTouch = now
                                }
                                buffer.append(byte)
                                if byte != 10 && buffer.count < 4_096 { continue }
                                let payloads = try parser.feed(buffer)
                                buffer.removeAll(keepingCapacity: true)
                                for payload in payloads {
                                    for event in try CompletionChunk.events(from: payload) {
                                        if case .finish = event { terminated = true }
                                        continuation.yield(event)
                                        if event == .done { return }
                                    }
                                }
                            }
                            if !buffer.isEmpty { _ = try parser.feed(buffer) }
                            guard terminated else { throw ChatError.unexpectedEOF }
                        }
                        group.addTask {
                            while !Task.isCancelled {
                                try await Task.sleep(for: .milliseconds(100))
                                try await clock.check(timeouts)
                            }
                        }
                        defer { group.cancelAll() }
                        _ = try await group.next()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}
