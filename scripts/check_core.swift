import Foundation
import AppKit
import GRDB

// 不启动应用，不访问真实服务商；可在仅安装 Command Line Tools 时运行。
@main
struct CoreChecks {
    static func require(_ condition: Bool, _ title: String) throws {
        guard condition else { throw CheckFailure(title: title) }
        print("✓ \(title)")
    }

    static func main() async throws {
        let source = ": 心跳\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"你好🌿\"}}]}\r\n\r\ndata: [DONE]\r\n\r\n"
        let bytes = Array(source.utf8)
        for size in 1...16 {
            var parser = SSEParser()
            var events: [String] = []
            for index in stride(from: 0, to: bytes.count, by: size) {
                events += try parser.feed(Data(bytes[index..<min(index + size, bytes.count)]))
            }
            guard events.count == 2, try CompletionChunk.events(from: events[0]) == [.text("你好🌿")],
                  try CompletionChunk.events(from: events[1]) == [.done] else { throw CheckFailure(title: "UTF-8 分块") }
        }
        try require(true, "16 种分块大小下的 UTF-8 / CRLF / 注释 / DONE")
        var parser = SSEParser()
        try require(try parser.feed(Data("data: 一\ndata: 二\n\n".utf8)) == ["一\n二"], "多 data 行合并")
        try require(try CompletionChunk.events(from: "{\"choices\":[{\"delta\":{\"reasoning\":\"思路\"}}]}") == [.reasoning("思路")], "兼容 reasoning 思考字段")
        try require(try CompletionChunk.events(from: "{\"choices\":[],\"usage\":{\"total_tokens\":8}}") == [.usage(8)], "API 用量解析")
        let toolChunk1 = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"web_search\",\"arguments\":\"{\\\"query\\\":\\\"Swift\"}}]}}]}"
        let toolChunk2 = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\" 6\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}"
        var acc = ToolCallAccumulator()
        for payload in [toolChunk1, toolChunk2] {
            for event in try CompletionChunk.events(from: payload) {
                if case .toolCall(let delta) = event { acc.append(delta) }
            }
        }
        let finalizedTools = acc.finalize()
        try require(finalizedTools.count == 1
                    && finalizedTools[0].id == "call_1"
                    && finalizedTools[0].function.name == "web_search"
                    && WebSearchClient.parseToolQuery(from: finalizedTools[0].function.arguments) == "Swift 6",
                    "流式 tool_calls 增量解析与参数聚合")
        let toolReq = try ChatClient.request(provider: ProviderRecord(id: "p", kind: .custom, name: "P", baseURL: "https://example.com/v1"),
                                             model: ModelRecord(providerID: "p", name: "M", modelID: "m", supportsThinking: false),
                                             key: "k",
                                             messages: [WireMessage(assistantToolCalls: finalizedTools),
                                                        WireMessage(toolCallID: "call_1", name: "web_search", content: "结果")],
                                             tools: [.webSearch])
        let toolBody = try JSONSerialization.jsonObject(with: toolReq.httpBody!) as! [String: Any]
        try require((toolBody["tool_choice"] as? String) == "auto" && (toolBody["tools"] as? [[String: Any]])?.count == 1,
                    "请求编码 tools 与 tool_choice")
        try require(try WebSearchClient.endpoint(for: .searxng, customBaseURL: "http://localhost:8080").absoluteString == "http://localhost:8080/search", "SearXNG 自动补全 /search 路径")
        do { _ = try WebSearchClient.endpoint(for: .tavily, customBaseURL: "http://example.com/search"); throw CheckFailure(title: "搜索公网 HTTP") }
        catch is ChatError { }
        try require(true, "搜索端点拒绝公网 HTTP")
        let tavilyJSON = Data("{\"results\":[{\"title\":\"Swift 官网\",\"url\":\"https://www.swift.org\",\"content\":\"Swift 编程语言\"}]}".utf8)
        let bochaJSON = Data("{\"data\":{\"webPages\":{\"value\":[{\"name\":\"博查结果\",\"url\":\"https://example.com/a\",\"summary\":\"摘要内容\"}]}}}".utf8)
        let braveJSON = Data("{\"web\":{\"results\":[{\"title\":\"Brave 结果\",\"url\":\"https://example.com/b\",\"description\":\"描述\"}]}}".utf8)
        let serperJSON = Data("{\"organic\":[{\"title\":\"Serper 结果\",\"link\":\"https://example.com/c\",\"snippet\":\"片段\"}]}".utf8)
        let searxJSON = Data("{\"results\":[{\"title\":\"SearX 结果\",\"url\":\"https://example.com/d\",\"content\":\"内容\"}]}".utf8)
        let parsedTavily = try WebSearchClient.parseResults(data: tavilyJSON, provider: .tavily, query: "swift", limit: 5)
        let parsedBocha = try WebSearchClient.parseResults(data: bochaJSON, provider: .bocha, query: "q", limit: 5)
        let parsedBrave = try WebSearchClient.parseResults(data: braveJSON, provider: .brave, query: "q", limit: 5)
        let parsedSerper = try WebSearchClient.parseResults(data: serperJSON, provider: .serper, query: "q", limit: 5)
        let parsedSearx = try WebSearchClient.parseResults(data: searxJSON, provider: .searxng, query: "q", limit: 5)
        try require(parsedTavily.first?.domain == "swift.org"
                    && parsedBocha.first?.snippet == "摘要内容"
                    && parsedBrave.first?.title == "Brave 结果"
                    && parsedSerper.first?.url == "https://example.com/c"
                    && parsedSearx.first?.title == "SearX 结果",
                    "五种搜索引擎响应解析与域名提取")
        let formattedSearch = ContextBuilder.formatSearchResults(query: "swift", sources: parsedTavily)
        try require(formattedSearch.contains("Swift 官网") && formattedSearch.contains("https://www.swift.org"),
                    "搜索结果上下文格式化")
        try require(try ChatClient.endpoint("https://ark.cn-beijing.volces.com/api/v3/").path == "/api/v3/chat/completions", "保留方舟 Base URL 路径")
        try require(try ChatClient.endpoint("http://localhost:11434/v1").absoluteString == "http://localhost:11434/v1/chat/completions", "本机 localhost 允许 HTTP")
        try require(try ChatClient.endpoint("http://127.0.0.1:1234/v1/").absoluteString == "http://127.0.0.1:1234/v1/chat/completions", "本机 127.0.0.1 允许 HTTP")
        try require(try ChatClient.endpoint("http://[::1]:8080/v1").path == "/v1/chat/completions", "本机 IPv6 回环允许 HTTP")
        for url in ["http://example.com", "https://user:secret@example.com", "https://example.com?key=x"] {
            do { _ = try ChatClient.endpoint(url); throw CheckFailure(title: "拒绝不安全地址") }
            catch is ChatError { }
        }
        try require(true, "拒绝公网 HTTP、URL 内凭据与查询参数")
        let provider = ProviderRecord(id: "doubao", kind: .doubao, name: "豆包", baseURL: "https://example.com/api/v3")
        let model = ModelRecord(providerID: provider.id, name: "测试", modelID: "opened-model")
        let request = try ChatClient.request(provider: provider, model: model, key: "test-placeholder", messages: [])
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        try require(body["stream_options"] == nil && (body["thinking"] as? [String: String])?["type"] == "disabled", "服务商支持字段与默认非思考模式")
        let thinkingReq = try ChatClient.request(provider: provider, model: model, key: "test-placeholder", messages: [], thinkingEnabled: true)
        let thinkingBody = try JSONSerialization.jsonObject(with: thinkingReq.httpBody!) as! [String: Any]
        try require((thinkingBody["thinking"] as? [String: String])?["type"] == "enabled", "开启深度思考发送 enabled")
        let localProvider = ProviderRecord(id: "ollama", kind: .custom, name: "Ollama", baseURL: "http://localhost:11434/v1")
        let localModel = ModelRecord(providerID: "ollama", name: "Qwen", modelID: "qwen2.5", supportsThinking: false, supportsVision: true)
        let localReq = try ChatClient.request(provider: localProvider, model: localModel, key: nil, messages: [])
        let localBody = try JSONSerialization.jsonObject(with: localReq.httpBody!) as! [String: Any]
        try require(localReq.value(forHTTPHeaderField: "Authorization") == nil && localBody["thinking"] == nil, "本机免密钥请求头与无 thinking 字段")
        var history: [MessageRecord] = []
        for index in 0..<25 {
            history.append(MessageRecord(conversationID: "c", turnID: "\(index)", role: .user, content: "问\(index)", providerID: "p", modelID: "m", actualModel: "m"))
            history.append(MessageRecord(conversationID: "c", turnID: "\(index)", role: .assistant, content: "答\(index)", status: index == 24 ? .failed : .complete, providerID: "p", modelID: "m", actualModel: "m"))
        }
        let context = try ContextBuilder.build(messages: history, input: "当前")
        try require(context.count == 42 && context[1].textContent == "问4" && !context.contains { $0.textContent == "答24" }, "20 个完整轮次，排除失败回答")
        let cropped = try ContextBuilder.build(messages: history, input: "当前", maxCharacters: ContextBuilder.system.count + 10)
        try require(cropped.reduce(0) { $0 + $1.content.characterCount } <= ContextBuilder.system.count + 10 && (cropped.count - 2).isMultiple(of: 2), "字符预算按完整轮次裁剪")
        var withDivider = history
        withDivider.append(MessageRecord(conversationID: "c", turnID: "div", role: .divider, providerID: "p", modelID: "m", actualModel: "m"))
        withDivider.append(MessageRecord(conversationID: "c", turnID: "after", role: .user, content: "新问题", providerID: "p", modelID: "m", actualModel: "m"))
        withDivider.append(MessageRecord(conversationID: "c", turnID: "after", role: .assistant, content: "新回答", status: .complete, providerID: "p", modelID: "m", actualModel: "m"))
        let divided = try ContextBuilder.build(messages: withDivider, input: "接着聊")
        try require(divided.count == 4 && divided[1].textContent == "新问题", "上下文分隔线截断旧历史")
        let usage = ContextBuilder.inspect(messages: withDivider, draft: "接着聊")
        try require(usage.turns == 1 && !usage.exceedsLimit, "上下文透明化统计")
        let dummyAttachment = MessageAttachment(id: "a1", filename: "a1.jpg", mimeType: "image/jpeg", width: 100, height: 100)
        let visionContext = try ContextBuilder.build(messages: [], input: "看图", attachments: [dummyAttachment],
                                                     dataURIResolver: { _ in "data:image/jpeg;base64,AAAA" })
        let visionReq = try ChatClient.request(provider: localProvider, model: localModel, key: nil, messages: visionContext)
        let visionBody = try JSONSerialization.jsonObject(with: visionReq.httpBody!) as! [String: Any]
        let wireMsgs = visionBody["messages"] as? [[String: Any]]
        let userParts = wireMsgs?.last?["content"] as? [[String: Any]]
        try require(userParts?.count == 2 && (userParts?[1]["type"] as? String) == "image_url", "多模态 image_url 请求编码")
        do { _ = try ContextBuilder.build(messages: [], input: String(repeating: "字", count: 24_001)); throw CheckFailure(title: "超限输入") }
        catch is ChatError { }
        try require(true, "超限输入不暗中截断")
        for code in [401, 403, 429, 503, 404] {
            do { try ChatClient.validateStatus(code); throw CheckFailure(title: "HTTP 错误映射") }
            catch is ChatError { }
        }
        try require(true, "HTTP 鉴权、限流与服务端错误映射")
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/check-\(UUID()).sqlite").path
        let store = try ChatStore(path: path)
        let snapshot = try await store.snapshot()
        try require(snapshot.providers.count == 2 && snapshot.models.count == 2 && snapshot.prompts.count == 4, "SQLite v2 迁移、模型与默认指令预置")
        var conversation = ConversationRecord(modelID: "deepseek-flash")
        let user = MessageRecord(conversationID: conversation.id, turnID: "t", role: .user, content: "请帮我排查 Swift 并发报错", providerID: "deepseek", modelID: "deepseek-flash", actualModel: "deepseek-flash")
        var answer = MessageRecord(conversationID: conversation.id, turnID: "t", role: .assistant, content: "部分", status: .generating, providerID: "deepseek", modelID: "deepseek-flash", actualModel: "deepseek-flash")
        try await store.beginTurn(conversation: conversation, user: user, assistant: answer)
        try await store.saveDraft("草稿", for: conversation.id)
        let reopened = try ChatStore(path: path)
        let recovered = try await reopened.messages(for: conversation.id)
        let recoveredSnapshot = try await reopened.snapshot()
        try require(recovered.last?.status == .interrupted && recoveredSnapshot.conversations.first?.draft == "草稿", "重启恢复草稿并标记中断")
        answer.status = .complete; answer.content = "重试成功，关于 Actor 隔离机制说明"; answer.reasoning = "先检查并发域"
        answer.sources = parsedTavily; answer.searchQueries = ["swift"]
        try await reopened.beginTurn(conversation: conversation, user: nil, assistant: answer)
        let savedMessages = try await reopened.messages(for: conversation.id)
        try require(savedMessages.count == 2 && savedMessages.last?.sources.first?.domain == "swift.org"
                    && savedMessages.last?.searchQueries == ["swift"], "重试替换原回答并持久化联网来源")
        let ftsHits = try await reopened.searchConversations(query: "Actor")
        let shortHits = try await reopened.searchConversations(query: "报错")
        try require(ftsHits.first?.conversationID == conversation.id && ftsHits.first?.snippet != nil && shortHits.first?.conversationID == conversation.id, "FTS5 长词与中文短词全文搜索")
        let conv2 = ConversationRecord(title: "第二段对话", modelID: "deepseek-flash", updatedAt: Date().addingTimeInterval(60))
        try await reopened.saveConversation(conv2)
        conversation.isPinned = true
        try await reopened.saveConversation(conversation)
        let orderedConvs = try await reopened.snapshot().conversations
        try require(orderedConvs.first?.id == conversation.id, "置顶会话排在最前")
        let exported = MarkdownExporter.export(conversation: conversation, messages: try await reopened.messages(for: conversation.id))
        try require(exported.contains("# \(conversation.title)") && exported.contains("<summary>深度思考</summary>")
                    && exported.contains("<summary>参考来源（1）</summary>") && exported.contains("https://www.swift.org")
                    && exported.contains("Actor 隔离机制"), "Markdown 导出含思考与参考来源折叠块")
        let custom = ProviderRecord(id: "custom-local", kind: .custom, name: "本机 Ollama", baseURL: "http://localhost:11434/v1")
        try await reopened.saveProvider(custom)
        let deletedCustom = try await reopened.deleteProvider("custom-local")
        let deletedBuiltIn = try await reopened.deleteProvider("deepseek")
        try require(deletedCustom && !deletedBuiltIn, "自定义服务商无引用可删，内置不可删")
        let prompt = PromptTemplate(title: "写正则", slashCommand: "regex", template: "请写一个正则：")
        try await reopened.savePrompt(prompt)
        try require(try await reopened.snapshot().prompts.contains { $0.slashCommand == "regex" }, "快捷指令保存")
        try await reopened.deletePrompt(prompt.id)
        try await reopened.resetDefaultPrompts()
        try require(try await reopened.snapshot().prompts.count == 4, "快捷指令删除与重置")
        let attDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/att-\(UUID())")
        let attStore = AttachmentStore(directory: attDir)
        let sampleImg = NSImage(size: NSSize(width: 24, height: 24))
        sampleImg.lockFocus(); NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 24, height: 24).fill(); sampleImg.unlockFocus()
        let savedAtt = try attStore.save(image: sampleImg)
        try require(attStore.dataURI(for: savedAtt)?.hasPrefix("data:image/") == true, "图片附件落盘与 data URI 编码")
        let turnUser = MessageRecord(conversationID: conversation.id, turnID: "turn-att", role: .user,
                                     content: "看这张图", providerID: "deepseek", modelID: "deepseek-flash",
                                     actualModel: "deepseek-flash", attachments: [savedAtt])
        let turnAns = MessageRecord(conversationID: conversation.id, turnID: "turn-att", role: .assistant,
                                    content: "收到", status: .complete,
                                    providerID: "deepseek", modelID: "deepseek-flash", actualModel: "deepseek-flash")
        try await reopened.beginTurn(conversation: conversation, user: turnUser, assistant: turnAns)
        let removedAtts = try await reopened.deleteTurn(conversationID: conversation.id, turnID: "turn-att")
        attStore.remove(removedAtts)
        try require(removedAtts.map(\.id) == [savedAtt.id] && !FileManager.default.fileExists(atPath: attStore.url(for: savedAtt).path), "单轮删除同步清理附件文件")
        try? FileManager.default.removeItem(at: attDir)
        try await v1MigrationCheck()
        var disabled = snapshot.models.first { $0.id == "deepseek-flash" }!
        disabled.enabled = false; disabled.isDefault = false
        try await reopened.saveModel(disabled)
        try require(try await reopened.messages(for: conversation.id).last?.content.contains("重试成功") == true, "停用模型保留历史")
        _ = try await reopened.deleteConversation(conversation.id)
        try require(try await reopened.messages(for: conversation.id).isEmpty, "删除会话级联删除消息")
        let frame = NSRect(x: -1200, y: 40, width: 1200, height: 760)
        try require(WindowPlacement.iconOrigin(right: 24, bottom: 24, size: NSSize(width: 48, height: 48), frame: frame) == NSPoint(x: -72, y: 64), "多屏坐标与右下偏移")
        try require(WindowPlacement.clamp(NSPoint(x: 900, y: -500), size: NSSize(width: 48, height: 48), to: frame) == NSPoint(x: -48, y: 40), "窗口 visibleFrame 边界钳制")
        let screen = NSRect(x: -1200, y: -200, width: 1200, height: 900)
        let visible = NSRect(x: -1200, y: -100, width: 1200, height: 776)
        let iconBounds = WindowPlacement.iconBounds(screenFrame: screen, visibleFrame: visible)
        let iconSize = NSSize(width: 48, height: 48)
        try require(iconBounds == NSRect(x: -1200, y: -200, width: 1200, height: 876), "图标忽略底部 Dock 占位，保留菜单栏边界")
        let defaultOrigin = WindowPlacement.iconOrigin(right: WindowPlacement.defaultIconInset,
            bottom: WindowPlacement.defaultIconInset, size: iconSize, frame: iconBounds)
        try require(defaultOrigin == NSPoint(x: -60, y: -188), "图标默认距物理屏幕右下各 12pt")
        let sideDock = NSRect(x: -1200, y: -200, width: 1100, height: 876)
        try require(WindowPlacement.iconBounds(screenFrame: screen, visibleFrame: sideDock) == iconBounds, "侧边 Dock 不改变图标位置")
        let hiddenDock = NSRect(x: -1200, y: -200, width: 1200, height: 876)
        try require(WindowPlacement.iconBounds(screenFrame: screen, visibleFrame: hiddenDock) == iconBounds, "Dock 自动隐藏不改变图标位置")
        try require(WindowPlacement.iconOrigin(right: .nan, bottom: .infinity, size: iconSize, frame: iconBounds) == defaultOrigin, "无效位置偏好回退默认右下角")
        let chatOrigin = WindowPlacement.clamp(NSPoint(x: -420, y: -128), size: NSSize(width: 420, height: 600), to: visible)
        try require(chatOrigin == NSPoint(x: -420, y: -100), "聊天窗口仍避让 Dock，不受图标定位变更影响")
        let expandedFrame = WindowPlacement.chatFrame(iconFrame: NSRect(x: -60, y: -188, width: 48, height: 48),
            visibleFrame: visible, baseSize: NSSize(width: 500, height: 680), sidebarVisible: true)
        try require(expandedFrame.width == 680 && expandedFrame.height == 680, "聊天窗口基础尺寸与侧栏增宽计算")
        let panelSize = NSSize(width: 460, height: 640)
        try require(WindowPlacement.resizeEdges(at: NSPoint(x: 8, y: 632), in: panelSize) == [.left, .top]
                    && WindowPlacement.resizeEdges(at: NSPoint(x: 452, y: 632), in: panelSize) == [.right, .top]
                    && WindowPlacement.resizeEdges(at: NSPoint(x: 8, y: 8), in: panelSize) == [.left, .bottom]
                    && WindowPlacement.resizeEdges(at: NSPoint(x: 452, y: 8), in: panelSize) == [.right, .bottom],
                    "四个圆角弧带命中对角缩放热区")
        try require(WindowPlacement.resizeEdges(at: NSPoint(x: 200, y: 637), in: panelSize) == [.top]
                    && WindowPlacement.resizeEdges(at: NSPoint(x: 3, y: 300), in: panelSize) == [.left]
                    && WindowPlacement.resizeEdges(at: NSPoint(x: 442, y: 624), in: panelSize).isEmpty,
                    "直边命中单向缩放且不遮挡右上按钮")
        let startChat = NSRect(x: 600, y: 120, width: 460, height: 640)
        let diagResized = WindowPlacement.resizedChatFrame(
            from: startChat, delta: NSPoint(x: -80, y: 60), edges: [.left, .top],
            minSize: WindowPlacement.minBaseChatSize, maxSize: NSSize(width: 1200, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
        )
        try require(diagResized == NSRect(x: 520, y: 120, width: 540, height: 700), "左上角拖动同时改变宽高并锚定右下角")
        let clampedResized = WindowPlacement.resizedChatFrame(
            from: startChat, delta: NSPoint(x: 300, y: 400), edges: [.left, .top],
            minSize: WindowPlacement.minBaseChatSize, maxSize: NSSize(width: 1200, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875)
        )
        try require(clampedResized.width == WindowPlacement.minBaseChatSize.width
                    && clampedResized.maxX == startChat.maxX
                    && clampedResized.maxY == 875,
                    "对角缩放独立钳制最小尺寸与屏幕顶边")
        let start = Date(timeIntervalSince1970: 0)
        let clock = StreamClock(started: start)
        do { try await clock.check(StreamTimeouts(), at: start.addingTimeInterval(31)); throw CheckFailure(title: "首字节超时") }
        catch is ChatError { }
        await clock.received(at: start.addingTimeInterval(20))
        do { try await clock.check(StreamTimeouts(), at: start.addingTimeInterval(81)); throw CheckFailure(title: "空闲超时") }
        catch is ChatError { }
        await clock.received(at: start.addingTimeInterval(599))
        do { try await clock.check(StreamTimeouts(), at: start.addingTimeInterval(601)); throw CheckFailure(title: "总时长超时") }
        catch is ChatError { }
        try require(true, "首字节 / 流空闲 / 总时长超时")
        try themeChecks()
        try await transportChecks()
        print("核心检查全部通过。")
    }

    @MainActor
    static func themeChecks() throws {
        let systemThemes: [TalkTheme] = [.aurora, .lavender]
        let lightThemes: [TalkTheme] = [.paper, .matcha, .sakura]
        let darkThemes: [TalkTheme] = [.graphite, .amber, .obsidian]
        try require(systemThemes.allSatisfy { $0.appearance == nil }
            && lightThemes.allSatisfy { $0.appearance?.name == .aqua }
            && darkThemes.allSatisfy { $0.appearance?.name == .darkAqua }
            && systemThemes.count + lightThemes.count + darkThemes.count == TalkTheme.allCases.count,
            "主题原生外观映射：系统 / 浅色 / 深色")
        // 仅用离屏视图验证继承，不创建窗口或启动应用。
        let parent = NSView()
        let content = NSView()
        parent.addSubview(content)
        for system: NSAppearance.Name in [.aqua, .darkAqua] {
            parent.appearance = NSAppearance(named: system)
            for _ in 0..<3 {
                for theme in TalkTheme.allCases + [.aurora, .lavender] {
                    content.appearance = theme.appearance
                    let expected = theme.appearance?.name ?? system
                    guard content.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == expected else {
                        throw CheckFailure(title: "切换主题后恢复系统外观")
                    }
                }
            }
            for adaptiveTheme in systemThemes {
                content.appearance = adaptiveTheme.appearance
                var background: NSColor?
                content.effectiveAppearance.performAsCurrentDrawingAppearance {
                    background = NSColor(adaptiveTheme.background).usingColorSpace(.sRGB)
                }
                guard let background,
                      system == .aqua ? background.redComponent > 0.9 : background.redComponent < 0.2 else {
                    throw CheckFailure(title: "\(adaptiveTheme.title)背景跟随恢复后的系统外观")
                }
            }
            try require(true, system == .aqua ? "反复切回跟随系统主题恢复浅色背景" : "跟随系统主题仍正确跟随系统深色")
            for theme in TalkTheme.allCases {
                var iconColor: NSColor?
                var iconBackground: NSColor?
                var accent: NSColor?
                content.effectiveAppearance.performAsCurrentDrawingAppearance {
                    iconColor = NSColor(theme.iconAccent).usingColorSpace(.sRGB)
                    iconBackground = NSColor(theme.iconBackground).usingColorSpace(.sRGB)
                    accent = NSColor(theme.accent).usingColorSpace(.sRGB)
                }
                guard let iconColor, let iconBackground, let accent,
                      iconColor.alphaComponent == 1, iconBackground.alphaComponent == 1 else {
                    throw CheckFailure(title: "悬浮图标及底板为不透明实色")
                }
                if theme == .aurora {
                    try require(iconColor.redComponent < accent.redComponent
                        && iconColor.blueComponent - iconColor.redComponent > accent.blueComponent - accent.redComponent,
                        "悬浮图标使用更浓的蓝色，聊天强调色保持不变")
                }
            }
            try require(true, system == .aqua ? "浅色模式下全部主题的悬浮图标均不透明" : "深色模式下全部主题的悬浮图标均不透明")
        }
    }

    static func transportChecks() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CheckProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = ChatClient(session: session)
        var events: [ChatEvent] = []
        for try await event in client.stream(URLRequest(url: URL(string: "https://cornertalk.unit.test/success")!)) { events.append(event) }
        try require(events == [.text("你好🌿"), .finish("stop"), .usage(7), .done], "URLProtocol 流式请求与 usage 完整链路")
        do {
            for try await _ in client.stream(URLRequest(url: URL(string: "https://cornertalk.unit.test/eof")!)) { }
            throw CheckFailure(title: "异常 EOF")
        } catch is ChatError { }
        try require(true, "异常 EOF 不误判完成")
        for code in [401, 403, 429, 503] {
            do {
                for try await _ in client.stream(URLRequest(url: URL(string: "https://cornertalk.unit.test/\(code)")!)) { }
                throw CheckFailure(title: "HTTP 错误链路")
            } catch is ChatError { }
        }
        try require(true, "URLProtocol HTTP 错误链路")
        let waiting = URLRequest(url: URL(string: "https://cornertalk.unit.test/waiting")!)
        let limited = ChatClient(session: session, timeouts: StreamTimeouts(firstByte: 0.1, idle: 1, total: 2))
        do { for try await _ in limited.stream(waiting) { }; throw CheckFailure(title: "超时取消") }
        catch is ChatError { }
        try require(true, "首字节超时取消底层请求")
        let task = Task { for try await _ in client.stream(waiting) { }; try Task.checkCancellation() }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        do { try await task.value; throw CheckFailure(title: "停止请求") }
        catch is CancellationError { }
        catch let error as URLError where error.code == .cancelled { }
        try require(true, "用户停止取消消费者与底层流")
        let testProvider = ProviderRecord(id: "t", kind: .custom, name: "测试", baseURL: "https://cornertalk.unit.test/ping")
        let testModel = ModelRecord(providerID: "t", name: "M", modelID: "m", supportsThinking: false)
        let latency = try await client.testConnection(provider: testProvider, model: testModel, key: "k")
        try require(latency >= 1, "测试连接成功链路返回耗时")
        let badProvider = ProviderRecord(id: "b", kind: .custom, name: "坏", baseURL: "https://cornertalk.unit.test/401")
        do { _ = try await client.testConnection(provider: badProvider, model: testModel, key: "k"); throw CheckFailure(title: "测试连接 401") }
        catch is ChatError { }
        try require(true, "测试连接 401 错误映射")
        let searchClient = WebSearchClient(session: session)
        let searchSettings = WebSearchSettings(provider: .tavily, customBaseURL: "https://cornertalk.unit.test/websearch", maxResults: 3)
        let searchOutcome = try await searchClient.testConnection(settings: searchSettings, key: "unit-key")
        try require(searchOutcome.latencyMS >= 1 && searchOutcome.count == 1, "URLProtocol 联网搜索测试连接与解析链路")
        try await nativeSearchChecks()
    }

    static func nativeSearchChecks() async throws {
        let doubao = ProviderRecord(id: "doubao", kind: .doubao, name: "豆包", baseURL: "https://ark.cn-beijing.volces.com/api/v3")
        let doubaoModel = ModelRecord(providerID: "doubao", name: "Doubao", modelID: "doubao-seed", supportsNativeSearch: true)
        let doubaoBot = ProviderRecord(id: "bot", kind: .doubao, name: "豆包Bot", baseURL: "https://ark.cn-beijing.volces.com/api/v3/bots")
        let qwen = ProviderRecord(id: "qwen", kind: .custom, name: "百炼", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1")
        let openRouter = ProviderRecord(id: "or", kind: .custom, name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1")
        let zhipu = ProviderRecord(id: "zp", kind: .custom, name: "智谱", baseURL: "https://open.bigmodel.cn/api/paas/v4")
        let openai = ProviderRecord(id: "oa", kind: .custom, name: "OpenAI", baseURL: "https://api.openai.com/v1")
        let searchModel = ModelRecord(providerID: "oa", name: "Search", modelID: "gpt-4o-search-preview", supportsNativeSearch: true)
        let gptModel = ModelRecord(providerID: "oa", name: "GPT", modelID: "gpt-4.1", supportsNativeSearch: true)
        try require(NativeSearchStrategy.detect(provider: doubao, model: doubaoModel) == .responsesWebSearch(toolType: "web_search")
                    && NativeSearchStrategy.detect(provider: doubaoBot, model: doubaoModel) == .chatCompletionsPassthrough
                    && NativeSearchStrategy.detect(provider: qwen, model: doubaoModel) == .chatCompletionsEnableSearch
                    && NativeSearchStrategy.detect(provider: openRouter, model: doubaoModel) == .chatCompletionsOpenRouterPlugin
                    && NativeSearchStrategy.detect(provider: zhipu, model: doubaoModel) == .chatCompletionsZhipuTool
                    && NativeSearchStrategy.detect(provider: openai, model: searchModel) == .chatCompletionsWebSearchOptions
                    && NativeSearchStrategy.detect(provider: openai, model: gptModel) == .responsesWebSearch(toolType: "web_search_preview"),
                    "多服务商模型自带联网协议自动匹配")

        let respReq = try ChatClient.request(provider: doubao, model: doubaoModel, key: "k",
                                             messages: [WireMessage(role: "user", content: "今日新闻")],
                                             thinkingEnabled: true,
                                             nativeSearch: .responsesWebSearch(toolType: "web_search"))
        let respJSON = try JSONSerialization.jsonObject(with: respReq.httpBody!) as? [String: Any]
        try require(respReq.url?.path.hasSuffix("/responses") == true
                    && (respJSON?["tools"] as? [[String: Any]])?.first?["type"] as? String == "web_search"
                    && (respJSON?["input"] as? [[String: Any]])?.count == 1,
                    "豆包 Responses API 原生联网请求构造")

        let qwenReq = try ChatClient.request(provider: qwen, model: doubaoModel, key: "k",
                                             messages: [WireMessage(role: "user", content: "hi")],
                                             nativeSearch: .chatCompletionsEnableSearch)
        let qwenBody = String(data: qwenReq.httpBody!, encoding: .utf8) ?? ""
        let orReq = try ChatClient.request(provider: openRouter, model: doubaoModel, key: "k",
                                           messages: [WireMessage(role: "user", content: "hi")],
                                           nativeSearch: .chatCompletionsOpenRouterPlugin)
        let orBody = String(data: orReq.httpBody!, encoding: .utf8) ?? ""
        let zpReq = try ChatClient.request(provider: zhipu, model: doubaoModel, key: "k",
                                           messages: [WireMessage(role: "user", content: "hi")],
                                           nativeSearch: .chatCompletionsZhipuTool)
        let zpBody = String(data: zpReq.httpBody!, encoding: .utf8) ?? ""
        try require(qwenBody.contains("\"enable_search\":true")
                    && orBody.contains("\"plugins\":[{\"id\":\"web\"}]")
                    && zpBody.contains("\"web_search\""),
                    "百炼 / OpenRouter / 智谱原生联网参数编码")

        let rStatus = try ResponsesChunk.events(from: #"{"type":"response.web_search_call.searching"}"#)
        let rDelta = try ResponsesChunk.events(from: #"{"type":"response.output_text.delta","delta":"你好"}"#)
        let rCite = try ResponsesChunk.events(from: #"{"type":"response.output_text.annotation.added","annotation":{"type":"url_citation","title":"官方公告","url":"https://example.com/news"}}"#)
        let rDone = try ResponsesChunk.events(from: #"{"type":"response.completed","response":{"usage":{"total_tokens":42}}}"#)
        try require(rStatus == [.searchStatus("模型正在联网搜索…")]
                    && rDelta == [.text("你好")]
                    && rCite.count == 1
                    && rDone == [.usage(42), .finish("stop")],
                    "Responses API 流式事件与引用来源解析")

        let cEvents = try CompletionChunk.events(from: #"{"choices":[{"delta":{"content":"答案","annotations":[{"type":"url_citation","url_citation":{"title":"来源A","url":"https://example.com/a"}}]}}],"citations":["https://example.com/b"]}"#)
        let extractedURLs = cEvents.compactMap { event -> String? in
            if case .source(let src) = event { return src.url }
            return nil
        }
        try require(extractedURLs == ["https://example.com/a", "https://example.com/b"],
                    "Chat Completions 通用引用来源（annotations/citations）解析")

        let bocha = WebSearchSettings(provider: .bocha)
        let searx = WebSearchSettings(provider: .searxng)
        try require(bocha.isExternalConfigured(hasKey: true) == true
                    && bocha.isExternalConfigured(hasKey: false) == false
                    && searx.isExternalConfigured(hasKey: false) == true,
                    "外部搜索与模型自带联网优先级判定")
    }

    static func v1MigrationCheck() async throws {
        let legacyPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/legacy-v1-\(UUID()).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: legacyPath) }
        do {
            let dbQueue = try DatabaseQueue(path: legacyPath)
            var v1 = DatabaseMigrator()
            v1.registerMigration("initial_schema") { db in
                try db.execute(sql: """
                    CREATE TABLE providers (id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, baseURL TEXT NOT NULL, enabled BOOLEAN NOT NULL);
                    CREATE TABLE models (id TEXT PRIMARY KEY, providerID TEXT NOT NULL REFERENCES providers(id) ON DELETE RESTRICT, name TEXT NOT NULL, modelID TEXT NOT NULL, enabled BOOLEAN NOT NULL, isDefault BOOLEAN NOT NULL, supportsThinking BOOLEAN NOT NULL);
                    CREATE TABLE conversations (id TEXT PRIMARY KEY, title TEXT NOT NULL, modelID TEXT NOT NULL REFERENCES models(id) ON DELETE RESTRICT, draft TEXT NOT NULL, createdAt DATETIME NOT NULL, updatedAt DATETIME NOT NULL);
                    CREATE TABLE messages (id TEXT PRIMARY KEY, conversationID TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE, turnID TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, reasoning TEXT NOT NULL, status TEXT NOT NULL, providerID TEXT NOT NULL REFERENCES providers(id) ON DELETE RESTRICT, modelID TEXT NOT NULL REFERENCES models(id) ON DELETE RESTRICT, actualModel TEXT NOT NULL, createdAt DATETIME NOT NULL, error TEXT, finishReason TEXT, totalTokens INTEGER);
                    INSERT INTO providers VALUES ('deepseek', 'deepSeek', 'DeepSeek', 'https://api.deepseek.com', 1);
                    INSERT INTO models VALUES ('deepseek-flash', 'deepseek', 'DeepSeek Flash', 'deepseek-flash', 1, 1, 1);
                    INSERT INTO conversations VALUES ('legacy-conv', '旧版本对话', 'deepseek-flash', '旧草稿', '2025-01-01 00:00:00', '2025-01-01 00:00:00');
                    INSERT INTO messages VALUES ('m1', 'legacy-conv', 't1', 'user', '历史迁移关键词测试', '', 'complete', 'deepseek', 'deepseek-flash', 'deepseek-flash', '2025-01-01 00:00:00', NULL, NULL, NULL);
                    """)
            }
            try v1.migrate(dbQueue)
        }
        let upgraded = try ChatStore(path: legacyPath)
        let snap = try await upgraded.snapshot()
        let msgs = try await upgraded.messages(for: "legacy-conv")
        let hits = try await upgraded.searchConversations(query: "迁移关键词")
        try require(snap.conversations.first?.id == "legacy-conv"
                    && snap.conversations.first?.isPinned == false
                    && snap.conversations.first?.thinkingEnabled == false
                    && snap.conversations.first?.webSearchEnabled == false
                    && snap.models.first?.supportsVision == false
                    && snap.models.first?.supportsTools == true
                    && snap.models.first?.supportsNativeSearch == false
                    && snap.prompts.count == 4
                    && msgs.first?.attachments.isEmpty == true
                    && msgs.first?.sources.isEmpty == true
                    && hits.first?.conversationID == "legacy-conv",
                    "v1 旧库无缝升级至 v4_native_search 并回填 FTS5")
    }
}

struct CheckFailure: Error { let title: String }

final class CheckProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "cornertalk.unit.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let components = request.url!.pathComponents.filter { $0 != "/" }
        let mode = components.first ?? ""
        if mode == "waiting" { return }
        if mode == "ping" {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if mode == "websearch" {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{\"results\":[{\"title\":\"CornerTalk Docs\",\"url\":\"https://example.com/docs\",\"content\":\"本地优先桌面助手\"}]}".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Int(mode) ?? 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var text = "data: {\"choices\":[{\"delta\":{\"content\":\"你好🌿\"}}]}\r\n\r\n"
        if mode != "eof" {
            text += "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
                + "data: {\"choices\":[],\"usage\":{\"total_tokens\":7}}\n\n"
                + "data: [DONE]\n\n"
        }
        for byte in text.utf8 { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
