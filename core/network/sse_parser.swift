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
    case text(String), reasoning(String), toolCall(ToolCallDelta), finish(String), usage(Int), done
}

struct CompletionChunk: Decodable {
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
        }
        var delta: Delta?
        var finish_reason: String?
    }
    struct Usage: Decodable { var total_tokens: Int? }
    var choices: [Choice]?
    var usage: Usage?

    static func events(from payload: String) throws -> [ChatEvent] {
        if payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" { return [.done] }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(Self.self, from: data),
              chunk.choices != nil || chunk.usage != nil else { throw ChatError.malformedStream }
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
            if let finish = choice.finish_reason { events.append(.finish(finish)) }
        }
        if let tokens = chunk.usage?.total_tokens { events.append(.usage(tokens)) }
        return events
    }
}
