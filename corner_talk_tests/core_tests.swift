import Foundation
import Testing
import GRDB
@testable import CornerTalk

@Suite("核心协议与本地存储")
struct CoreTests {
    @Test("UTF-8 任意分块与 CRLF")
    func byteChunks() throws {
        let stream = "\u{FEFF}: keepalive\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"你好🌿\"}}]}\r\n\r\ndata: [DONE]\r\n\r\n"
        for size in 1...12 {
            var parser = SSEParser()
            var events: [String] = []
            let bytes = Array(stream.utf8)
            for offset in stride(from: 0, to: bytes.count, by: size) {
                events += try parser.feed(Data(bytes[offset..<min(offset + size, bytes.count)]))
            }
            #expect(events.count == 2)
            #expect(try CompletionChunk.events(from: events[0]) == [.text("你好🌿")])
            #expect(try CompletionChunk.events(from: events[1]) == [.done])
        }
    }

    @Test("多 data 行、注释、usage 与 finish_reason")
    func multiLine() throws {
        var parser = SSEParser()
        let events = try parser.feed(Data("event: message\n: comment\ndata: first\ndata: second\n\ndata:\n\n".utf8))
        #expect(events == ["first\nsecond", ""])
        let payload = "{\"choices\":[{\"delta\":{\"reasoning_content\":\"思考\"},\"finish_reason\":\"length\"}],\"usage\":{\"total_tokens\":42}}"
        #expect(try CompletionChunk.events(from: payload) == [.reasoning("思考"), .finish("length"), .usage(42)])
        #expect(throws: ChatError.self) { try CompletionChunk.events(from: "{\"error\":{}}") }
    }

    @Test("HTTPS 地址保留方舟路径、放行本机 HTTP 并拒绝敏感 URL")
    func endpoints() throws {
        #expect(try ChatClient.endpoint("https://ark.cn-beijing.volces.com/api/v3/").absoluteString
                == "https://ark.cn-beijing.volces.com/api/v3/chat/completions")
        #expect(try ChatClient.endpoint("https://api.deepseek.com").path == "/chat/completions")
        #expect(try ChatClient.endpoint("http://localhost:11434/v1").absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(try ChatClient.endpoint("http://127.0.0.1:1234/v1").absoluteString == "http://127.0.0.1:1234/v1/chat/completions")
        for url in ["http://example.com", "https://user:secret@example.com", "https://example.com?key=x", "https://example.com/#fragment"] {
            #expect(throws: ChatError.self) { try ChatClient.endpoint(url) }
        }
    }

    @Test("只发送支持的字段，思考开关、本机免密钥与多模态编码")
    func requestBody() throws {
        let provider = ProviderRecord(id: "doubao", kind: .doubao, name: "豆包", baseURL: "https://example.com/api/v3")
        let model = ModelRecord(providerID: provider.id, name: "测试", modelID: "user-model")
        let request = try ChatClient.request(provider: provider, model: model, key: "unit-test-placeholder", messages: [])
        let body = try #require(JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any])
        #expect(body["stream_options"] == nil)
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        #expect(body["model"] as? String == "user-model")
        let enabledReq = try ChatClient.request(provider: provider, model: model, key: "unit-test-placeholder", messages: [], thinkingEnabled: true)
        let enabledBody = try #require(JSONSerialization.jsonObject(with: #require(enabledReq.httpBody)) as? [String: Any])
        #expect((enabledBody["thinking"] as? [String: String])?["type"] == "enabled")
        let local = ProviderRecord(id: "ollama", kind: .custom, name: "Ollama", baseURL: "http://localhost:11434/v1")
        let localModel = ModelRecord(providerID: "ollama", name: "Local", modelID: "llama3", supportsThinking: false, supportsVision: true)
        let attachment = MessageAttachment(id: "1", filename: "1.jpg", mimeType: "image/jpeg", width: 10, height: 10)
        let visionMessages = try ContextBuilder.build(messages: [], input: "看图", attachments: [attachment],
                                                      dataURIResolver: { _ in "data:image/jpeg;base64,AA==" })
        let localReq = try ChatClient.request(provider: local, model: localModel, key: nil, messages: visionMessages)
        #expect(localReq.value(forHTTPHeaderField: "Authorization") == nil)
        let localBody = try #require(JSONSerialization.jsonObject(with: #require(localReq.httpBody)) as? [String: Any])
        #expect(localBody["thinking"] == nil)
        let msgs = try #require(localBody["messages"] as? [[String: Any]])
        let parts = try #require(msgs.last?["content"] as? [[String: Any]])
        #expect(parts.count == 2)
        #expect(parts[1]["type"] as? String == "image_url")
    }

    @Test("错误状态不自动重试")
    func statusCodes() throws {
        try ChatClient.validateStatus(200)
        for code in [401, 403, 429, 500, 503, 404, 302] {
            #expect(throws: ChatError.self) { try ChatClient.validateStatus(code) }
        }
    }

    @Test("上下文按完整轮次裁剪，失败和停止不进入上下文")
    func context() throws {
        var history: [MessageRecord] = []
        for index in 0..<25 {
            let turn = "\(index)"
            history.append(MessageRecord(conversationID: "c", turnID: turn, role: .user, content: "问\(index)",
                providerID: "p", modelID: "m", actualModel: "model"))
            history.append(MessageRecord(conversationID: "c", turnID: turn, role: .assistant, content: "答\(index)",
                status: index == 24 ? .failed : .complete, providerID: "p", modelID: "m", actualModel: "model"))
        }
        let context = try ContextBuilder.build(messages: history, input: "当前")
        #expect(context.count == 42)
        #expect(context[1].textContent == "问4")
        #expect(context.last?.textContent == "当前")
        #expect(!context.contains { $0.textContent == "答24" })
        let small = try ContextBuilder.build(messages: history, input: "当前", maxCharacters: ContextBuilder.system.count + 10)
        #expect(small.reduce(0) { $0 + $1.content.characterCount } <= ContextBuilder.system.count + 10)
        #expect((small.count - 2).isMultiple(of: 2))
        var withDivider = history
        withDivider.append(MessageRecord(conversationID: "c", turnID: "d", role: .divider, providerID: "p", modelID: "m", actualModel: "model"))
        withDivider.append(MessageRecord(conversationID: "c", turnID: "n", role: .user, content: "新问", providerID: "p", modelID: "m", actualModel: "model"))
        withDivider.append(MessageRecord(conversationID: "c", turnID: "n", role: .assistant, content: "新答", status: .complete, providerID: "p", modelID: "m", actualModel: "model"))
        let divided = try ContextBuilder.build(messages: withDivider, input: "继续")
        #expect(divided.count == 4)
        #expect(divided[1].textContent == "新问")
        #expect(ContextBuilder.inspect(messages: withDivider, draft: "继续").turns == 1)
        #expect(throws: ChatError.self) {
            try ContextBuilder.build(messages: [], input: String(repeating: "字", count: 24_001))
        }
    }

    @Test("数据库迁移、草稿、重试替换、停用保留历史及重启恢复")
    func persistence() async throws {
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/cornertalk-\(UUID()).sqlite").path
        let store = try ChatStore(path: path)
        let initial = try await store.snapshot()
        #expect(initial.providers.count == 2)
        #expect(initial.models.count == 2)
        #expect(initial.prompts.count == 4)
        var conversation = ConversationRecord(modelID: "deepseek-flash")
        let user = MessageRecord(conversationID: conversation.id, turnID: "turn", role: .user,
            content: "你好 Swift 并发", providerID: "deepseek", modelID: "deepseek-flash", actualModel: "deepseek-flash")
        var answer = MessageRecord(conversationID: conversation.id, turnID: "turn", role: .assistant,
            content: "部分回答", status: .generating, providerID: "deepseek", modelID: "deepseek-flash", actualModel: "deepseek-flash")
        try await store.beginTurn(conversation: conversation, user: user, assistant: answer)
        try await store.saveDraft("我的草稿", for: conversation.id)
        let reopened = try ChatStore(path: path)
        let recovered = try await reopened.messages(for: conversation.id)
        #expect(recovered.last?.status == .interrupted)
        #expect(try await reopened.snapshot().conversations.first?.draft == "我的草稿")
        answer.status = .complete
        answer.content = "重试成功"
        try await reopened.beginTurn(conversation: conversation, user: nil, assistant: answer)
        #expect(try await reopened.messages(for: conversation.id).count == 2)
        #expect(try await reopened.searchConversations(query: "Swift").first?.conversationID == conversation.id)
        #expect(try await reopened.searchConversations(query: "重试").first?.conversationID == conversation.id)
        conversation.isPinned = true
        try await reopened.saveConversation(conversation)
        let newer = ConversationRecord(title: "较新", modelID: "deepseek-flash", updatedAt: Date().addingTimeInterval(60))
        try await reopened.saveConversation(newer)
        #expect(try await reopened.snapshot().conversations.first?.id == conversation.id)
        var model = try #require(initial.models.first { $0.id == "deepseek-flash" })
        model.enabled = false; model.isDefault = false
        try await reopened.saveModel(model)
        #expect(try await reopened.messages(for: conversation.id).last?.content == "重试成功")
        _ = try await reopened.deleteConversation(conversation.id)
        #expect(try await reopened.messages(for: conversation.id).isEmpty)
    }

    @Test("v1 旧库升级至 v2_enhancements 保留历史数据并回填全文索引")
    func legacyV1Migration() async throws {
        let legacyPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/legacy-\(UUID()).sqlite").path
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
        #expect(snap.conversations.first?.id == "legacy-conv")
        #expect(snap.conversations.first?.isPinned == false)
        #expect(snap.conversations.first?.thinkingEnabled == false)
        #expect(snap.conversations.first?.webSearchEnabled == false)
        #expect(snap.models.first?.supportsVision == false)
        #expect(snap.models.first?.supportsTools == true)
        #expect(snap.prompts.count == 4)
        let msgs = try await upgraded.messages(for: "legacy-conv")
        #expect(msgs.first?.attachments.isEmpty == true)
        #expect(msgs.first?.sources.isEmpty == true)
        #expect(try await upgraded.searchConversations(query: "迁移关键词").first?.conversationID == "legacy-conv")
    }

    @Test("流式 tool_calls 解析、工具请求编码与多搜索引擎结果解析")
    func webSearchProtocol() throws {
        let c1 = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_42\",\"type\":\"function\",\"function\":{\"name\":\"web_search\",\"arguments\":\"{\\\"query\\\":\\\"macOS\"}}]}}]}"
        let c2 = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\" SwiftUI\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}"
        var acc = ToolCallAccumulator()
        for payload in [c1, c2] {
            for event in try CompletionChunk.events(from: payload) {
                if case .toolCall(let delta) = event { acc.append(delta) }
            }
        }
        let calls = acc.finalize()
        #expect(calls.count == 1)
        #expect(calls[0].id == "call_42")
        #expect(WebSearchClient.parseToolQuery(from: calls[0].function.arguments) == "macOS SwiftUI")
        let req = try ChatClient.request(
            provider: ProviderRecord(id: "p", kind: .custom, name: "P", baseURL: "https://example.com/v1"),
            model: ModelRecord(providerID: "p", name: "M", modelID: "m", supportsThinking: false),
            key: "k",
            messages: [WireMessage(assistantToolCalls: calls),
                       WireMessage(toolCallID: "call_42", name: "web_search", content: "ok")],
            tools: [.webSearch]
        )
        let body = try #require(JSONSerialization.jsonObject(with: #require(req.httpBody)) as? [String: Any])
        #expect(body["tool_choice"] as? String == "auto")
        #expect((body["tools"] as? [[String: Any]])?.count == 1)
        let parsed = try WebSearchClient.parseResults(
            data: Data("{\"results\":[{\"title\":\"Swift\",\"url\":\"https://www.swift.org\",\"content\":\"官网\"}]}".utf8),
            provider: .tavily, query: "swift", limit: 5
        )
        #expect(parsed.first?.domain == "swift.org")
        #expect(try WebSearchClient.endpoint(for: .searxng, customBaseURL: "http://localhost:8080").absoluteString == "http://localhost:8080/search")
        #expect(throws: ChatError.self) {
            try WebSearchClient.endpoint(for: .tavily, customBaseURL: "http://example.com/search")
        }
        let doubao = ProviderRecord(id: "doubao", kind: .doubao, name: "豆包", baseURL: "https://ark.cn-beijing.volces.com/api/v3")
        let model = ModelRecord(providerID: "doubao", name: "Doubao", modelID: "doubao-seed", supportsNativeSearch: true)
        #expect(NativeSearchStrategy.detect(provider: doubao, model: model) == .responsesWebSearch(toolType: "web_search"))
        let bocha = WebSearchSettings(provider: .bocha)
        #expect(bocha.isExternalConfigured(hasKey: true))
        #expect(!bocha.isExternalConfigured(hasKey: false))
        let rEvents = try ResponsesChunk.events(from: #"{"type":"response.output_text.delta","delta":"hello"}"#)
        #expect(rEvents == [.text("hello")])
    }

    @Test("首字节、流空闲与总时长分别限制")
    func timeouts() async throws {
        let start = Date(timeIntervalSince1970: 0)
        let clock = StreamClock(started: start)
        let limits = StreamTimeouts()
        try await clock.check(limits, at: start.addingTimeInterval(29))
        await #expect(throws: ChatError.self) { try await clock.check(limits, at: start.addingTimeInterval(31)) }
        await clock.received(at: start.addingTimeInterval(20))
        try await clock.check(limits, at: start.addingTimeInterval(79))
        await #expect(throws: ChatError.self) { try await clock.check(limits, at: start.addingTimeInterval(81)) }
        await clock.received(at: start.addingTimeInterval(599))
        await #expect(throws: ChatError.self) { try await clock.check(limits, at: start.addingTimeInterval(601)) }
    }
}
