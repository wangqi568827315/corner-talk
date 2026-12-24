import Foundation

/// 按字节处理 SSE，避免网络分块切断 UTF-8 字符。
struct SSEParser: Sendable {
    private var line = Data()
    private var dataLines: [String] = []
    private var eventSize = 0
    private var firstLine = true

    mutating func feed(_ bytes: Data) throws -> [String] {
        var events: [String] = []
        for byte in bytes {
            if byte == 10 {
                if line.last == 13 { line.removeLast() }
                guard var text = String(data: line, encoding: .utf8) else { throw ChatError.malformedStream }
                if firstLine {
                    firstLine = false
                    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
                }
                line.removeAll(keepingCapacity: true)
                if text.isEmpty {
                    if !dataLines.isEmpty { events.append(dataLines.joined(separator: "\n")) }
                    dataLines.removeAll(keepingCapacity: true)
                    eventSize = 0
                } else if text == "data" || text.hasPrefix("data:") {
                    var value = text == "data" ? "" : String(text.dropFirst(5))
                    if value.first == " " { value.removeFirst() }
                    eventSize += value.utf8.count
                    guard eventSize <= 4_194_304 else { throw ChatError.malformedStream }
                    dataLines.append(value)
                }
            } else {
                line.append(byte)
                guard line.count <= 1_048_576 else { throw ChatError.malformedStream }
            }
        }
        return events
    }
}

struct ToolCallDelta: Sendable, Equatable {
    var index: Int
    var id: String?
    var type: String?
    var functionName: String?
    var argumentsFragment: String?
}

struct ToolCallAccumulator: Sendable {
    private struct Slot {
        var id = ""
        var type = "function"
        var name = ""
        var arguments = ""
    }
    private var slots: [Int: Slot] = [:]

    var isEmpty: Bool { slots.isEmpty }

    mutating func append(_ delta: ToolCallDelta) {
        var slot = slots[delta.index] ?? Slot()
        if let id = delta.id, !id.isEmpty { slot.id = id }
        if let type = delta.type, !type.isEmpty { slot.type = type }
        if let name = delta.functionName, !name.isEmpty { slot.name += name }
        if let args = delta.argumentsFragment, !args.isEmpty { slot.arguments += args }
        slots[delta.index] = slot
    }

    func finalize() -> [WireToolCall] {
        slots.keys.sorted().compactMap { index in
            guard let slot = slots[index], !slot.name.isEmpty else { return nil }
            let callID = slot.id.isEmpty ? "call_\(index)" : slot.id
            return WireToolCall(id: callID, type: slot.type,
                                function: .init(name: slot.name, arguments: slot.arguments))
        }
    }
}

enum ChatEvent: Sendable, Equatable {
    case text(String), reasoning(String), toolCall(ToolCallDelta)
    case searchStatus(String), source(WebSearchSource)
    case finish(String), usage(Int), done
}

struct CompletionChunk: Decodable {
    struct Annotation: Decodable {
        struct URLCitation: Decodable {
            var title: String?
            var url: String?
            var content: String?
        }
        var type: String?
        var title: String?
        var url: String?
        var url_citation: URLCitation?
    }
    struct ReferenceItem: Decodable {
        var title: String?
        var url: String?
        var link: String?
        var summary: String?
        var snippet: String?
        var content: String?
    }
    struct SearchInfo: Decodable {
        var search_results: [ReferenceItem]?
    }
    struct Choice: Decodable {
        struct Delta: Decodable {
            struct ToolCall: Decodable {
                struct Function: Decodable {
                    var name: String?
                    var arguments: String?
                }
                var index: Int?
                var id: String?
                var type: String?
                var function: Function?
            }
            var content: String?
            var reasoning_content: String?
            var reasoning: String?
            var tool_calls: [ToolCall]?
            var annotations: [Annotation]?
        }
        struct Message: Decodable {
            var annotations: [Annotation]?
        }
        var delta: Delta?
        var message: Message?
        var finish_reason: String?
    }
    struct Usage: Decodable { var total_tokens: Int? }
    var choices: [Choice]?
    var usage: Usage?
    var citations: [String]?
    var references: [ReferenceItem]?
    var web_search: [ReferenceItem]?
    var search_info: SearchInfo?

    static func events(from payload: String) throws -> [ChatEvent] {
        if payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return [.done] }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(Self.self, from: data),
              chunk.choices != nil || chunk.usage != nil || chunk.citations != nil
                  || chunk.references != nil || chunk.web_search != nil || chunk.search_info != nil else {
            throw ChatError.malformedStream
        }
        var events: [ChatEvent] = []
        if let choice = chunk.choices?.first {
            if let text = choice.delta?.content, !text.isEmpty { events.append(.text(text)) }
            if let reasoning = choice.delta?.reasoning_content ?? choice.delta?.reasoning, !reasoning.isEmpty {
                events.append(.reasoning(reasoning))
            }
            if let toolCalls = choice.delta?.tool_calls {
                for (offset, item) in toolCalls.enumerated() {
                    events.append(.toolCall(ToolCallDelta(
                        index: item.index ?? offset,
                        id: item.id,
                        type: item.type,
                        functionName: item.function?.name,
                        argumentsFragment: item.function?.arguments
                    )))
                }
            }
            for annotation in (choice.delta?.annotations ?? []) + (choice.message?.annotations ?? []) {
                if let source = makeSource(from: annotation) { events.append(.source(source)) }
            }
            if let finish = choice.finish_reason { events.append(.finish(finish)) }
        }
        for citation in chunk.citations ?? [] {
            if let source = makeSource(title: citation, url: citation, snippet: "") {
                events.append(.source(source))
            }
        }
        let allRefs = (chunk.references ?? []) + (chunk.web_search ?? []) + (chunk.search_info?.search_results ?? [])
        for ref in allRefs {
            if let rawURL = ref.url ?? ref.link,
               let source = makeSource(title: ref.title ?? rawURL, url: rawURL,
                                       snippet: ref.summary ?? ref.snippet ?? ref.content ?? "") {
                events.append(.source(source))
            }
        }
        if let tokens = chunk.usage?.total_tokens { events.append(.usage(tokens)) }
        return events
    }

    static func makeSource(from annotation: Annotation) -> WebSearchSource? {
        let rawURL = annotation.url_citation?.url ?? annotation.url
        guard let rawURL else { return nil }
        let title = annotation.url_citation?.title ?? annotation.title ?? rawURL
        let snippet = annotation.url_citation?.content ?? ""
        return makeSource(title: title, url: rawURL, snippet: snippet)
    }

    static func makeSource(title: String, url: String, snippet: String) -> WebSearchSource? {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: cleanURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebSearchSource(
            title: cleanTitle.isEmpty ? cleanURL : cleanTitle,
            url: cleanURL,
            snippet: cleanSnippet
        )
    }
}

/// 解析 OpenAI / 火山方舟 Responses API 的流式事件负载。
struct ResponsesChunk {
    static func events(from payload: String) throws -> [ChatEvent] {
        if payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return [.done] }
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ChatError.malformedStream
        }
        guard let type = root["type"] as? String else { return [] }
        var events: [ChatEvent] = []
        switch type {
        case "response.output_text.delta":
            if let delta = root["delta"] as? String, !delta.isEmpty {
                events.append(.text(delta))
            }
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            if let delta = root["delta"] as? String, !delta.isEmpty {
                events.append(.reasoning(delta))
            }
        case "response.web_search_call.in_progress", "response.web_search_call.searching":
            events.append(.searchStatus("模型正在联网搜索…"))
        case "response.output_text.annotation.added":
            if let ann = root["annotation"] as? [String: Any],
               let source = extractAnnotation(ann) {
                events.append(.source(source))
            }
        case "response.content_part.done":
            if let part = root["part"] as? [String: Any],
               let annotations = part["annotations"] as? [[String: Any]] {
                for ann in annotations {
                    if let source = extractAnnotation(ann) { events.append(.source(source)) }
                }
            }
        case "response.output_item.done":
            if let item = root["item"] as? [String: Any],
               let content = item["content"] as? [[String: Any]] {
                for part in content {
                    if let annotations = part["annotations"] as? [[String: Any]] {
                        for ann in annotations {
                            if let source = extractAnnotation(ann) { events.append(.source(source)) }
                        }
                    }
                }
            }
        case "response.completed", "response.incomplete":
            if let response = root["response"] as? [String: Any] {
                if let output = response["output"] as? [[String: Any]] {
                    for item in output {
                        if let content = item["content"] as? [[String: Any]] {
                            for part in content {
                                if let annotations = part["annotations"] as? [[String: Any]] {
                                    for ann in annotations {
                                        if let source = extractAnnotation(ann) { events.append(.source(source)) }
                                    }
                                }
                            }
                        }
                    }
                }
                if let usage = response["usage"] as? [String: Any],
                   let total = usage["total_tokens"] as? Int {
                    events.append(.usage(total))
                }
            }
            events.append(.finish(type == "response.incomplete" ? "length" : "stop"))
        case "response.failed", "error":
            if let err = (root["response"] as? [String: Any])?["error"] as? [String: Any],
               let message = err["message"] as? String, !message.isEmpty {
                throw ChatError.searchFailed(message)
            }
            if let err = root["error"] as? [String: Any],
               let message = err["message"] as? String, !message.isEmpty {
                throw ChatError.searchFailed(message)
            }
            throw ChatError.malformedStream
        default:
            break
        }
        return events
    }

    private static func extractAnnotation(_ dict: [String: Any]) -> WebSearchSource? {
        let nested = dict["url_citation"] as? [String: Any]
        guard let url = (nested?["url"] as? String) ?? (dict["url"] as? String) else { return nil }
        let title = (nested?["title"] as? String) ?? (dict["title"] as? String) ?? url
        let snippet = (nested?["content"] as? String) ?? (dict["summary"] as? String) ?? ""
        return CompletionChunk.makeSource(title: title, url: url, snippet: snippet)
    }
}
