import Foundation
import GRDB

enum ProviderKind: String, Codable, CaseIterable, Sendable {
    case deepSeek, doubao, custom
    var title: String {
        switch self {
        case .deepSeek: "DeepSeek"
        case .doubao: "豆包 · 火山方舟"
        case .custom: "自定义（OpenAI 兼容）"
        }
    }
    var isBuiltIn: Bool { self != .custom }
}

struct ProviderRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "providers"
    var id: String
    var kind: ProviderKind
    var name: String
    var baseURL: String
    var enabled: Bool = true
    var keyReference: String { "provider.\(id)" }
}

struct ModelRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Hashable, Sendable {
    static let databaseTableName = "models"
    var id: String = UUID().uuidString
    var providerID: String
    var name: String
    var modelID: String
    var enabled: Bool = true
    var isDefault: Bool = false
    var supportsThinking: Bool = true
    var supportsVision: Bool = false
    var supportsTools: Bool = true
    var supportsNativeSearch: Bool = false
}

struct ConversationRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "conversations"
    var id: String = UUID().uuidString
    var title: String = "新的对话"
    var modelID: String
    var draft: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var isPinned: Bool = false
    var thinkingEnabled: Bool = false
    var webSearchEnabled: Bool = false
}

enum MessageStatus: String, Codable, Sendable {
    case generating, complete, failed, cancelled, interrupted
    var title: String {
        switch self {
        case .generating: "正在回答"
        case .complete: "已完成"
        case .failed: "回答失败"
        case .cancelled: "已停止"
        case .interrupted: "上次回答中断"
        }
    }
}

enum MessageRole: String, Codable, Sendable { case user, assistant, divider }

struct MessageAttachment: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var filename: String
    var mimeType: String
    var width: Int
    var height: Int
}

enum WebSearchProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case tavily, bocha, brave, serper, searxng
    var id: String { rawValue }

    var title: String {
        switch self {
        case .tavily: "Tavily"
        case .bocha: "博查（Bocha）"
        case .brave: "Brave Search"
        case .serper: "Serper（Google）"
        case .searxng: "SearXNG（自建）"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .tavily: "https://api.tavily.com/search"
        case .bocha: "https://api.bochaai.com/v1/web-search"
        case .brave: "https://api.search.brave.com/res/v1/web/search"
        case .serper: "https://google.serper.dev/search"
        case .searxng: "http://localhost:8080/search"
        }
    }

    var requiresAPIKey: Bool { self != .searxng }
    var keyReference: String { "websearch.\(rawValue)" }

    var hint: String {
        switch self {
        case .tavily: "专为 AI 设计的搜索 API，直接返回清洗摘要，提供免费月度额度。"
        case .bocha: "中文网页检索质量高、国内直连稳定，支持 AI 搜索摘要。"
        case .brave: "独立索引的高质量搜索 API，按月提供免费调用额度。"
        case .serper: "返回 Google 实时网页搜索结果，响应速度快。"
        case .searxng: "自建开源聚合搜索引擎，需开启 JSON 输出（format=json），本机允许 HTTP 且免密钥。"
        }
    }
}

enum WebSearchTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, toolCall, always
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "智能结合（推荐）"
        case .toolCall: "模型自主调用"
        case .always: "每次前置搜索"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: "智能"
        case .toolCall: "工具"
        case .always: "前置"
        }
    }

    var summary: String {
        switch self {
        case .auto: "模型支持工具调用时由其自主决定何时搜索（可多轮）；若不支持则自动降级为前置搜索注入。"
        case .toolCall: "向模型暴露 web_search 工具，由模型判断是否需要联网以及构造检索词。"
        case .always: "发送前直接用你的提问执行网页搜索并注入上下文，兼容所有模型与本机小模型。"
        }
    }
}

struct WebSearchSettings: Codable, Equatable, Sendable {
    var provider: WebSearchProviderKind = .tavily
    var triggerMode: WebSearchTriggerMode = .auto
    var customBaseURL: String = ""
    var maxResults: Int = 5

    var effectiveBaseURL: String {
        let trimmed = customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? provider.defaultBaseURL : trimmed
    }

    var clampedMaxResults: Int { min(10, max(1, maxResults)) }

    func isExternalConfigured(hasKey: Bool) -> Bool {
        provider.requiresAPIKey ? hasKey : true
    }
}

enum NativeSearchStrategy: Equatable, Sendable {
    case responsesWebSearch(toolType: String)
    case chatCompletionsEnableSearch
    case chatCompletionsOpenRouterPlugin
    case chatCompletionsZhipuTool
    case chatCompletionsWebSearchOptions
    case chatCompletionsPassthrough

    var label: String {
        switch self {
        case .responsesWebSearch: "Responses 原生联网"
        case .chatCompletionsEnableSearch: "百炼原生联网"
        case .chatCompletionsOpenRouterPlugin: "OpenRouter 联网插件"
        case .chatCompletionsZhipuTool: "智谱内置联网"
        case .chatCompletionsWebSearchOptions: "OpenAI 搜索模式"
        case .chatCompletionsPassthrough: "模型内置联网"
        }
    }

    static func detect(provider: ProviderRecord, model: ModelRecord) -> NativeSearchStrategy {
        let components = URLComponents(string: provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        let host = components?.host?.lowercased() ?? ""
        let path = components?.path.lowercased() ?? ""
        let modelID = model.modelID.lowercased()

        if provider.kind == .doubao || host.contains("volces.com") {
            if path.contains("/bots") { return .chatCompletionsPassthrough }
            return .responsesWebSearch(toolType: "web_search")
        }
        if host.contains("dashscope") {
            return .chatCompletionsEnableSearch
        }
        if host.contains("openrouter.ai") {
            return .chatCompletionsOpenRouterPlugin
        }
        if host.contains("bigmodel.cn") {
            return .chatCompletionsZhipuTool
        }
        if host.contains("api.openai.com") {
            if modelID.contains("search") { return .chatCompletionsWebSearchOptions }
            return .responsesWebSearch(toolType: "web_search_preview")
        }
        return .chatCompletionsPassthrough
    }
}

struct WebSearchSource: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var title: String
    var url: String
    var snippet: String
    var query: String? = nil

    var domain: String {
        guard let host = URL(string: url)?.host else { return url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct MessageRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "messages"
    var id: String = UUID().uuidString
    var conversationID: String
    var turnID: String
    var role: MessageRole
    var content: String = ""
    var reasoning: String = ""
    var status: MessageStatus = .complete
    var providerID: String
    var modelID: String
    var actualModel: String
    var createdAt: Date = Date()
    var error: String?
    var finishReason: String?
    var totalTokens: Int?
    var attachments: [MessageAttachment] = []
    var sources: [WebSearchSource] = []
    var searchQueries: [String] = []
}

struct PromptTemplate: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Hashable, Sendable {
    static let databaseTableName = "prompts"
    var id: String = UUID().uuidString
    var title: String
    var subtitle: String = ""
    var slashCommand: String
    var symbol: String = "sparkles"
    var template: String
    var pinnedToWelcome: Bool = false
    var sortOrder: Int = 0

    static let defaults: [PromptTemplate] = [
        PromptTemplate(id: "preset-idea", title: "接住一个灵感", subtitle: "把零散的念头，理成清晰的方向",
                       slashCommand: "idea", symbol: "lightbulb",
                       template: "我有一个想法，想请你帮我一起梳理：", pinnedToWelcome: true, sortOrder: 0),
        PromptTemplate(id: "preset-polish", title: "让表达更清楚", subtitle: "写作、润色，找到恰好的措辞",
                       slashCommand: "polish", symbol: "text.alignleft",
                       template: "请帮我润色下面这段文字，保留我的语气：\n", pinnedToWelcome: true, sortOrder: 1),
        PromptTemplate(id: "preset-debug", title: "拆开一个难题", subtitle: "代码与问题，一步一步来",
                       slashCommand: "debug", symbol: "curlybraces",
                       template: "我遇到了一个问题，请帮我分析可能的原因：\n", pinnedToWelcome: true, sortOrder: 2),
        PromptTemplate(id: "preset-tr", title: "自然翻译", subtitle: "中英互译，表达地道准确",
                       slashCommand: "tr", symbol: "globe",
                       template: "请将以下内容翻译成自然流畅的中文（若已是中文则译为地道英文）：\n", pinnedToWelcome: false, sortOrder: 3)
    ]
}

struct ConversationSearchHit: Sendable, Equatable {
    var conversationID: String
    var snippet: String?
}

struct StoreSnapshot: Sendable {
    var conversations: [ConversationRecord]
    var providers: [ProviderRecord]
    var models: [ModelRecord]
    var prompts: [PromptTemplate]
}

enum WireContentPart: Codable, Equatable, Sendable {
    case text(String)
    case imageURL(String)

    private enum CodingKeys: String, CodingKey { case type, text, image_url }
    private struct ImageURL: Codable, Equatable { let url: String }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode("text", forKey: .type)
            try container.encode(value, forKey: .text)
        case .imageURL(let url):
            try container.encode("image_url", forKey: .type)
            try container.encode(ImageURL(url: url), forKey: .image_url)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        if type == "image_url" {
            self = .imageURL(try container.decode(ImageURL.self, forKey: .image_url).url)
        } else {
            self = .text(try container.decode(String.self, forKey: .text))
        }
    }
}

enum WireContent: Codable, Equatable, Sendable {
    case text(String)
    case parts([WireContentPart])

    var textValue: String {
        switch self {
        case .text(let value): value
        case .parts(let parts):
            parts.compactMap { if case .text(let value) = $0 { return value }; return nil }.joined(separator: "\n")
        }
    }

    var characterCount: Int { textValue.count }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value): try container.encode(value)
        case .parts(let parts): try container.encode(parts)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) { self = .text(text) }
        else { self = .parts(try container.decode([WireContentPart].self)) }
    }
}

struct WireToolCall: Codable, Equatable, Sendable {
    struct Function: Codable, Equatable, Sendable {
        var name: String
        var arguments: String
    }
    var id: String
    var type: String = "function"
    var function: Function
}

struct WireTool: Encodable, Equatable, Sendable {
    struct Function: Encodable, Equatable, Sendable {
        struct Parameters: Encodable, Equatable, Sendable {
            struct Property: Encodable, Equatable, Sendable {
                var type: String
                var description: String
            }
            var type: String = "object"
            var properties: [String: Property]
            var required: [String]
        }
        var name: String
        var description: String
        var parameters: Parameters
    }
    var type: String = "function"
    var function: Function

    static let webSearch = WireTool(
        function: Function(
            name: "web_search",
            description: "搜索互联网以获取最新动态、实时数据、版本信息或核实事实。仅在需要外部实时资料时调用，查询词应简洁精准。",
            parameters: Function.Parameters(
                properties: [
                    "query": .init(type: "string", description: "发往搜索引擎的简明查询关键词，支持中英文。")
                ],
                required: ["query"]
            )
        )
    )
}

struct WireMessage: Codable, Equatable, Sendable {
    var role: String
    var content: WireContent
    var tool_calls: [WireToolCall]?
    var tool_call_id: String?
    var name: String?

    init(role: String, content: String) {
        self.role = role
        self.content = .text(content)
    }

    init(role: String, content: WireContent) {
        self.role = role
        self.content = content
    }

    init(assistantToolCalls: [WireToolCall], content: String = "") {
        self.role = "assistant"
        self.content = .text(content)
        self.tool_calls = assistantToolCalls
    }

    init(toolCallID: String, name: String, content: String) {
        self.role = "tool"
        self.content = .text(content)
        self.tool_call_id = toolCallID
        self.name = name
    }

    var textContent: String { content.textValue }
}

struct ContextUsage: Sendable, Equatable {
    var turns: Int
    var maxTurns: Int
    var characters: Int
    var maxCharacters: Int
    var exceedsLimit: Bool
    var ratio: Double { min(1, Double(characters) / Double(max(1, maxCharacters))) }
}

enum ContextBuilder {
    static let system = "你是 CornerTalk，一位细心、直接、友好的个人 AI 助手。默认使用中文回答，代码和专有名词保留原文。"

    static func currentDateString(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func webSearchSystemAddition(usesTools: Bool, now: Date = Date()) -> String {
        let today = currentDateString(now)
        if usesTools {
            return """
                当前日期：\(today)。你可以使用 web_search 工具检索最新互联网信息。
                - 当问题涉及近期动态、实时数据、具体版本或需要核实事实时，调用 web_search 并给出精准查询词；常识或纯推理问题可直接回答，无需多余搜索。
                - 基于检索结果作答时，请在关键事实处使用 Markdown 内联链接（如 [来源名](URL)）标注出处，不要编造未出现的链接。
                """
        } else {
            return """
                当前日期：\(today)。用户开启了联网搜索，下方会附带本次检索到的网页摘要。
                - 请优先结合这些最新参考资料作答，若资料不足或与问题无关请如实说明。
                - 引用参考资料时，请在关键处使用 Markdown 内联链接（如 [来源名](URL)）标明出处，不要编造未提供的链接。
                """
        }
    }

    static func formatSearchResults(query: String, sources: [WebSearchSource], maxCharacters: Int = 5_000) -> String {
        guard !sources.isEmpty else {
            return "[网页搜索结果] 查询「\(query)」未找到相关网页，请基于已有知识回答并说明未查到最新资料。"
        }
        var lines: [String] = ["[网页搜索结果 · 查询：\(query)]"]
        var used = lines[0].count
        for (index, item) in sources.enumerated() {
            let cleanSnippet = item.snippet
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clippedSnippet = cleanSnippet.count > 420 ? String(cleanSnippet.prefix(420)) + "…" : cleanSnippet
            let block = "[\(index + 1)] \(item.title)\nURL: \(item.url)\n摘要: \(clippedSnippet)"
            if used + block.count + 2 > maxCharacters { break }
            lines.append(block)
            used += block.count + 2
        }
        return lines.joined(separator: "\n\n")
    }

    static func activeMessages(from messages: [MessageRecord]) -> ArraySlice<MessageRecord> {
        if let lastDivider = messages.lastIndex(where: { $0.role == .divider }) {
            return messages[(lastDivider + 1)...]
        }
        return messages[...]
    }

    private static func makeUserContent(text: String, attachments: [MessageAttachment],
                                        dataURIResolver: ((MessageAttachment) -> String?)?) -> WireContent {
        guard !attachments.isEmpty, let resolver = dataURIResolver else { return .text(text) }
        let uris = attachments.compactMap(resolver)
        guard !uris.isEmpty else { return .text(text) }
        var parts: [WireContentPart] = []
        if !text.isEmpty { parts.append(.text(text)) }
        for uri in uris { parts.append(.imageURL(uri)) }
        return .parts(parts)
    }

    static func inspect(messages: [MessageRecord], draft: String = "", maxTurns: Int = 20,
                        maxCharacters: Int = 24_000) -> ContextUsage {
        let active = activeMessages(from: messages)
        var turns: [(Int)] = []
        for user in active where user.role == .user {
            guard let assistant = active.first(where: {
                $0.turnID == user.turnID && $0.role == .assistant && $0.status == .complete
            }) else { continue }
            turns.append(user.content.count + assistant.content.count)
        }
        turns = Array(turns.suffix(max(0, maxTurns)))
        let base = system.count + draft.count
        var count = base + turns.reduce(0, +)
        while count > maxCharacters, !turns.isEmpty {
            count -= turns.removeFirst()
        }
        return ContextUsage(turns: turns.count, maxTurns: maxTurns, characters: count,
                            maxCharacters: maxCharacters, exceedsLimit: base > maxCharacters)
    }

    static func build(messages: [MessageRecord], input: String, attachments: [MessageAttachment] = [],
                      maxTurns: Int = 20, maxCharacters: Int = 24_000,
                      systemAddition: String? = nil, currentUserAddition: String? = nil,
                      dataURIResolver: ((MessageAttachment) -> String?)? = nil) throws -> [WireMessage] {
        guard system.count + input.count <= maxCharacters else { throw ChatError.inputTooLong }
        let fullSystem: String
        if let systemAddition, !systemAddition.isEmpty {
            fullSystem = "\(system)\n\n\(systemAddition)"
        } else {
            fullSystem = system
        }
        let fullInput: String
        if let currentUserAddition, !currentUserAddition.isEmpty {
            fullInput = input.isEmpty ? currentUserAddition : "\(input)\n\n\(currentUserAddition)"
        } else {
            fullInput = input
        }
        let active = activeMessages(from: messages)
        var turns: [[WireMessage]] = []
        for user in active where user.role == .user {
            guard let assistant = active.first(where: {
                $0.turnID == user.turnID && $0.role == .assistant && $0.status == .complete
            }) else { continue }
            let userContent = makeUserContent(text: user.content, attachments: user.attachments, dataURIResolver: dataURIResolver)
            turns.append([WireMessage(role: "user", content: userContent),
                          WireMessage(role: "assistant", content: assistant.content)])
        }
        turns = Array(turns.suffix(max(0, maxTurns)))
        let historyBudget = max(0, maxCharacters - system.count - input.count)
        var historyCount = turns.flatMap { $0 }.reduce(0) { $0 + $1.content.characterCount }
        while historyCount > historyBudget, !turns.isEmpty {
            historyCount -= turns.removeFirst().reduce(0) { $0 + $1.content.characterCount }
        }
        let current = makeUserContent(text: fullInput, attachments: attachments, dataURIResolver: dataURIResolver)
        return [WireMessage(role: "system", content: fullSystem)] + turns.flatMap { $0 }
            + [WireMessage(role: "user", content: current)]
    }
}

enum ChatError: LocalizedError, Sendable {
    case invalidURL, inputTooLong, unauthorized, forbidden, rateLimited, serverError
    case http(Int), malformedStream, unexpectedEOF, firstByteTimeout, idleTimeout, totalTimeout
    case visionUnsupported, tooManyAttachments, invalidAttachment
    case searchAuthFailed, searchRateLimited, searchFailed(String)
    var errorDescription: String? {
        switch self {
        case .invalidURL: "服务地址必须是有效的 HTTPS 地址（本机 localhost / 127.0.0.1 允许 HTTP），且不能包含账号、查询参数或片段。"
        case .inputTooLong: "当前输入超过 24,000 字符的上下文限制，请缩短内容后重试。"
        case .unauthorized: "API Key 无效或已过期，请在设置中检查。"
        case .forbidden: "账号没有该模型的访问权限，请检查模型开通状态。"
        case .rateLimited: "服务商请求限流或额度不足，请稍后手动重试。"
        case .serverError: "服务商暂时不可用，请稍后手动重试。"
        case .http(let code): "服务商返回 HTTP \(code)，请检查服务地址与模型配置。"
        case .malformedStream: "收到无法解析的流式响应。"
        case .unexpectedEOF: "连接提前结束，回答尚未完成。"
        case .firstByteTimeout: "30 秒内未收到响应，请检查网络后重试。"
        case .idleTimeout: "服务商超过 60 秒未返回内容，回答已中止。"
        case .totalTimeout: "本次回答超过 10 分钟，已中止。"
        case .visionUnsupported: "当前模型未开启图片输入（Vision），请在设置中启用或移除图片。"
        case .tooManyAttachments: "单条消息最多附加 4 张图片。"
        case .invalidAttachment: "无法读取所选图片，请确认文件格式有效。"
        case .searchAuthFailed: "搜索引擎 API Key 无效或未授权，请在「设置 -> 联网」中检查。"
        case .searchRateLimited: "搜索引擎请求限流或额度不足，请稍后重试。"
        case .searchFailed(let detail): "网页搜索失败：\(detail)"
        }
    }
}
