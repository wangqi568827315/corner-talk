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

    static func endpoint(_ base: String, pathSuffix: String = "chat/completions") throws -> URL {
        guard var components = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              scheme == "https" || (scheme == "http" && isLocalHost(host)),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { throw ChatError.invalidURL }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + (components.path.isEmpty ? "" : components.path + "/") + pathSuffix
        guard let url = components.url else { throw ChatError.invalidURL }
        return url
    }

    static func request(provider: ProviderRecord, model: ModelRecord, key: String?,
                        messages: [WireMessage], thinkingEnabled: Bool = false,
                        tools: [WireTool]? = nil,
                        nativeSearch: NativeSearchStrategy? = nil,
                        stream: Bool = true, maxTokens: Int? = nil) throws -> URLRequest {
        if case .responsesWebSearch(let toolType) = nativeSearch {
            return try responsesRequest(provider: provider, model: model, key: key,
                                        messages: messages, thinkingEnabled: thinkingEnabled,
                                        webSearchToolType: toolType, stream: stream, maxTokens: maxTokens)
        }
        struct Body: Encodable {
            struct Thinking: Encodable { let type: String }
            struct StreamOptions: Encodable { let include_usage = true }
            struct OpenRouterPlugin: Encodable { let id: String }
            struct EmptyObject: Encodable {}
            struct ZhipuWebSearchTool: Encodable {
                struct Config: Encodable { let enable = true; let search_result = true }
                let type = "web_search"
                let web_search = Config()
            }
            let model: String
            let messages: [WireMessage]
            let stream: Bool
            let max_tokens: Int?
            let thinking: Thinking?
            let stream_options: StreamOptions?
            let tools: [WireTool]?
            let tool_choice: String?
            let enable_search: Bool?
            let plugins: [OpenRouterPlugin]?
            let web_search_options: EmptyObject?
            let zhipuTools: [ZhipuWebSearchTool]?

            private enum CodingKeys: String, CodingKey {
                case model, messages, stream, max_tokens, thinking, stream_options
                case tools, tool_choice, enable_search, plugins, web_search_options
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(model, forKey: .model)
                try container.encode(messages, forKey: .messages)
                try container.encode(stream, forKey: .stream)
                try container.encodeIfPresent(max_tokens, forKey: .max_tokens)
                try container.encodeIfPresent(thinking, forKey: .thinking)
                try container.encodeIfPresent(stream_options, forKey: .stream_options)
                if let zhipuTools {
                    try container.encode(zhipuTools, forKey: .tools)
                } else {
                    try container.encodeIfPresent(tools, forKey: .tools)
                    try container.encodeIfPresent(tool_choice, forKey: .tool_choice)
                }
                try container.encodeIfPresent(enable_search, forKey: .enable_search)
                try container.encodeIfPresent(plugins, forKey: .plugins)
                try container.encodeIfPresent(web_search_options, forKey: .web_search_options)
            }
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
        let enableSearch: Bool? = nativeSearch == .chatCompletionsEnableSearch ? true : nil
        let plugins: [Body.OpenRouterPlugin]? = nativeSearch == .chatCompletionsOpenRouterPlugin ? [.init(id: "web")] : nil
        let webSearchOptions: Body.EmptyObject? = nativeSearch == .chatCompletionsWebSearchOptions ? .init() : nil
        let zhipuTools: [Body.ZhipuWebSearchTool]? = nativeSearch == .chatCompletionsZhipuTool ? [.init()] : nil
        request.httpBody = try JSONEncoder().encode(Body(
            model: model.modelID, messages: messages, stream: stream, max_tokens: maxTokens,
            thinking: thinking, stream_options: streamOptions, tools: activeTools, tool_choice: toolChoice,
            enable_search: enableSearch, plugins: plugins, web_search_options: webSearchOptions,
            zhipuTools: zhipuTools
        ))
        return request
    }

    private static func responsesRequest(
        provider: ProviderRecord, model: ModelRecord, key: String?,
        messages: [WireMessage], thinkingEnabled: Bool,
        webSearchToolType: String, stream: Bool, maxTokens: Int?
    ) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(provider.baseURL, pathSuffix: "responses"))
        request.httpMethod = "POST"
        if let key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        var inputItems: [[String: Any]] = []
        for msg in messages {
            switch msg.content {
            case .text(let value):
                inputItems.append(["role": msg.role, "content": value])
            case .parts(let parts):
                let mapped: [[String: Any]] = parts.map { part in
                    switch part {
                    case .text(let text): ["type": "input_text", "text": text]
                    case .imageURL(let url): ["type": "input_image", "image_url": url]
                    }
                }
                inputItems.append(["role": msg.role, "content": mapped])
            }
        }
        var payload: [String: Any] = [
            "model": model.modelID,
            "input": inputItems,
            "stream": stream,
            "tools": [["type": webSearchToolType]]
        ]
        if let maxTokens { payload["max_output_tokens"] = maxTokens }
        if model.supportsThinking && (provider.kind == .doubao || provider.baseURL.lowercased().contains("volces.com")) {
            payload["thinking"] = ["type": thinkingEnabled ? "enabled" : "disabled"]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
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

    func stream(_ request: URLRequest, isResponsesAPI: Bool = false) -> AsyncThrowingStream<ChatEvent, Error> {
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
                                    let events = isResponsesAPI
                                        ? try ResponsesChunk.events(from: payload)
                                        : try CompletionChunk.events(from: payload)
                                    for event in events {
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
