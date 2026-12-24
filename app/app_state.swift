import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class AppState {
    var conversations: [ConversationRecord] = []
    var providers: [ProviderRecord] = []
    var models: [ModelRecord] = []
    var prompts: [PromptTemplate] = []
    var messages: [MessageRecord] = []
    var selectedID: String?
    var draft = ""
    var draftAttachments: [MessageAttachment] = []
    var search = "" { didSet { scheduleSearch() } }
    var searchHits: [ConversationSearchHit] = []
    var sidebarVisible = false
    var isPinned = false
    var slashMenuOpen = false
    var isLoading = true
    var isSwitchingConversation = false
    var activeConversationID: String?
    var liveSearchStatus: String?
    var notice: String?
    var focusRequest = 0
    var searchFocusRequest = 0
    var modelMenuRequest = 0
    var settingsTabRequest: String?
    var webSearchSettings: WebSearchSettings = AppState.loadWebSearchSettings() {
        didSet {
            AppState.persistWebSearchSettings(webSearchSettings)
            refreshWebSearchKeyStatus()
        }
    }
    var webSearchKeyConfigured = false
    var theme: TalkTheme = TalkTheme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .aurora {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "theme")
            onThemeChange?()
        }
    }
    var iconLocked = UserDefaults.standard.object(forKey: "iconLocked") as? Bool ?? true {
        didSet { UserDefaults.standard.set(iconLocked, forKey: "iconLocked") }
    }
    var textScale = UserDefaults.standard.object(forKey: "textScale") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(textScale, forKey: "textScale") }
    }
    var shortcutKey = UserDefaults.standard.object(forKey: "shortcutKey") as? Int ?? 49 {
        didSet { UserDefaults.standard.set(shortcutKey, forKey: "shortcutKey"); onShortcutChange?() }
    }
    var shortcutModifiers = UserDefaults.standard.object(forKey: "shortcutModifiers") as? Int ?? 2048 {
        didSet { UserDefaults.standard.set(shortcutModifiers, forKey: "shortcutModifiers"); onShortcutChange?() }
    }
    var shortcutError: String?
    var onOpenSettings: (() -> Void)?
    var onResetIconPosition: (() -> Void)?
    var onHide: (() -> Void)?
    var onShortcutChange: (() -> Void)?
    var onThemeChange: (() -> Void)?
    var onBeginKeychainAccess: (() -> (() -> Void))?
    @ObservationIgnored let attachmentStore = AttachmentStore.shared
    @ObservationIgnored private let client = ChatClient()
    @ObservationIgnored private let webSearchClient = WebSearchClient()
    @ObservationIgnored private var store: ChatStore?
    @ObservationIgnored private var generation: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var liveMessage: MessageRecord?
    @ObservationIgnored private var selectionVersion = 0
    @ObservationIgnored private var draftAttachmentsByConversation: [String: [MessageAttachment]] = [:]

    var selectedConversation: ConversationRecord? { conversations.first { $0.id == selectedID } }
    var selectedModel: ModelRecord? { models.first { $0.id == selectedConversation?.modelID } }
    var enabledModels: [ModelRecord] {
        models.filter { model in model.enabled && providers.contains { $0.id == model.providerID && $0.enabled } }
    }
    var welcomePrompts: [PromptTemplate] { Array(prompts.filter(\.pinnedToWelcome).prefix(4)) }
    var contextUsage: ContextUsage { ContextBuilder.inspect(messages: messages, draft: draft) }
    var thinkingEnabled: Bool {
        (selectedConversation?.thinkingEnabled ?? false) && (selectedModel?.supportsThinking ?? false)
    }
    enum WebSearchRoute: Equatable {
        case external(WebSearchProviderKind)
        case native(NativeSearchStrategy)
        case unavailable
    }

    var webSearchEnabled: Bool {
        selectedConversation?.webSearchEnabled ?? false
    }
    var externalWebSearchConfigured: Bool {
        webSearchSettings.isExternalConfigured(hasKey: webSearchKeyConfigured)
    }
    func webSearchRoute(for model: ModelRecord?, provider: ProviderRecord?) -> WebSearchRoute {
        if externalWebSearchConfigured {
            return .external(webSearchSettings.provider)
        }
        if let model, let provider, model.supportsNativeSearch {
            return .native(NativeSearchStrategy.detect(provider: provider, model: model))
        }
        return .unavailable
    }
    var currentWebSearchRoute: WebSearchRoute {
        let model = selectedModel
        let provider = model.flatMap { m in providers.first { $0.id == m.providerID } }
        return webSearchRoute(for: model, provider: provider)
    }
    var webSearchNeedsKey: Bool {
        currentWebSearchRoute == .unavailable
    }
    var webSearchStatusSummary: String {
        switch currentWebSearchRoute {
        case .external(let kind):
            return "\(kind.title)（\(webSearchSettings.triggerMode.title)）"
        case .native(let strategy):
            return "模型自带（\(strategy.label)）"
        case .unavailable:
            return "未配置"
        }
    }
    var filteredConversations: [ConversationRecord] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return conversations }
        if searchHits.isEmpty {
            return conversations.filter { $0.title.localizedCaseInsensitiveContains(needle) }
        }
        let lookup = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        return searchHits.compactMap { lookup[$0.conversationID] }
    }
    var isGenerating: Bool { activeConversationID != nil }
    var isCurrentGenerating: Bool { activeConversationID == selectedID && activeConversationID != nil }

    func searchSnippet(for conversationID: String) -> String? {
        searchHits.first { $0.conversationID == conversationID }?.snippet
    }

    func openSettings(tab: String? = nil) {
        if let tab { settingsTabRequest = tab }
        onOpenSettings?()
    }

    func load() async {
        refreshWebSearchKeyStatus()
        do {
            let store = try await Task.detached { try ChatStore() }.value
            self.store = store
            try await reload()
            if let first = conversations.first { await select(first.id) }
            else { await newConversation() }
        } catch { notice = "无法打开本地数据：\(error.localizedDescription)" }
        isLoading = false
    }

    func reload() async throws {
        guard let store else { return }
        let snapshot = try await store.snapshot()
        conversations = snapshot.conversations
        providers = snapshot.providers
        models = snapshot.models
        prompts = snapshot.prompts
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            scheduleSearch()
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let store else { searchHits = []; return }
        searchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(150))
                try Task.checkCancellation()
                let hits = try await store.searchConversations(query: query)
                guard self.search.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                self.searchHits = hits
            } catch is CancellationError { } catch { notice = "搜索失败：\(error.localizedDescription)" }
        }
    }

    func select(_ id: String) async {
        guard let store else { return }
        selectionVersion += 1
        let version = selectionVersion
        isSwitchingConversation = true
        defer { if selectionVersion == version { isSwitchingConversation = false } }
        do {
            if let oldID = selectedID { draftAttachmentsByConversation[oldID] = draftAttachments }
            await flushDraft()
            guard selectionVersion == version else { return }
            selectedID = id
            messages = []
            draft = conversations.first { $0.id == id }?.draft ?? ""
            draftAttachments = draftAttachmentsByConversation[id] ?? []
            let loaded = try await store.messages(for: id)
            guard selectedID == id, selectionVersion == version else { return }
            messages = loaded
            if let liveMessage, liveMessage.conversationID == id { display(liveMessage) }
            focusRequest += 1
        } catch { notice = error.localizedDescription }
    }

    func newConversation(modelID: String? = nil) async {
        guard let store else { return }
        guard let model = enabledModels.first(where: { $0.id == modelID })
            ?? enabledModels.first(where: { $0.isDefault }) ?? enabledModels.first else {
            notice = "请先添加并启用一个模型。"
            onOpenSettings?()
            return
        }
        do {
            await flushDraft()
            let conversation = ConversationRecord(modelID: model.id)
            try await store.saveConversation(conversation)
            try await reload()
            await select(conversation.id)
        } catch { notice = error.localizedDescription }
    }

    func setDraft(_ value: String) {
        draft = value
        guard let id = selectedID, let store else { return }
        if let index = conversations.firstIndex(where: { $0.id == id }) { conversations[index].draft = value }
        draftTask?.cancel()
        draftTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
                try await store.saveDraft(value, for: id)
            } catch is CancellationError { } catch { notice = "草稿保存失败：\(error.localizedDescription)" }
        }
    }

    func flushDraft() async {
        draftTask?.cancel()
        guard let selectedID, let store else { return }
        let value = draft
        do { try await store.saveDraft(value, for: selectedID) }
        catch { notice = "草稿保存失败：\(error.localizedDescription)" }
    }

    func rename(_ id: String, title: String) async {
        guard var conversation = conversations.first(where: { $0.id == id }), let store else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        conversation.title = String(title.prefix(100))
        do { try await store.saveConversation(conversation); try await reload() }
        catch { notice = error.localizedDescription }
    }

    func delete(_ id: String) async {
        guard id != activeConversationID, let store else { return }
        do {
            if let pending = draftAttachmentsByConversation.removeValue(forKey: id) {
                attachmentStore.remove(pending)
            }
            if selectedID == id {
                draftTask?.cancel()
                attachmentStore.remove(draftAttachments)
                draftAttachments = []
                selectedID = nil; draft = ""; messages = []
            }
            let removed = try await store.deleteConversation(id)
            attachmentStore.remove(removed)
            try await reload()
            if selectedID == nil {
                if let next = conversations.first { await select(next.id) }
                else { await newConversation() }
            }
        } catch { notice = error.localizedDescription }
    }

    func togglePin(_ id: String) async {
        guard var conversation = conversations.first(where: { $0.id == id }), let store else { return }
        conversation.isPinned.toggle()
        do { try await store.saveConversation(conversation); try await reload() }
        catch { notice = error.localizedDescription }
    }

    func toggleThinking() async {
        guard !isCurrentGenerating, var conversation = selectedConversation, let store else { return }
        conversation.thinkingEnabled.toggle()
        do { try await store.saveConversation(conversation); try await reload() }
        catch { notice = error.localizedDescription }
    }

    func toggleWebSearch() async {
        guard !isCurrentGenerating, var conversation = selectedConversation, let store else { return }
        conversation.webSearchEnabled.toggle()
        do { try await store.saveConversation(conversation); try await reload() }
        catch { notice = error.localizedDescription }
    }

    private func accessKeychain<T>(_ operation: () throws -> T) rethrows -> T {
        let end = onBeginKeychainAccess?()
        defer { end?() }
        return try operation()
    }

    func refreshWebSearchKeyStatus() {
        let ref = webSearchSettings.provider.keyReference
        webSearchKeyConfigured = (try? KeychainStore.exists(ref)) ?? false
    }

    func saveWebSearchSettings(_ settings: WebSearchSettings, key: String, removeKey: Bool = false) throws {
        var clean = settings
        clean.customBaseURL = clean.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.maxResults = clean.clampedMaxResults
        _ = try WebSearchClient.endpoint(for: clean.provider, customBaseURL: clean.customBaseURL)
        if removeKey {
            try accessKeychain { try KeychainStore.remove(clean.provider.keyReference) }
        } else {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try accessKeychain { try KeychainStore.save(trimmed, reference: clean.provider.keyReference) }
            }
        }
        webSearchSettings = clean
        refreshWebSearchKeyStatus()
    }

    func testWebSearchConnection(settings: WebSearchSettings, pendingKey: String) async throws -> (latencyMS: Int, count: Int) {
        let trimmed = pendingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = try accessKeychain { try KeychainStore.read(settings.provider.keyReference) }
        let key = trimmed.isEmpty ? saved : trimmed
        if settings.provider.requiresAPIKey, (key == nil || key?.isEmpty == true) {
            throw SettingsError.missingKey(settings.provider.title)
        }
        return try await webSearchClient.testConnection(settings: settings, key: key)
    }

    private static func loadWebSearchSettings() -> WebSearchSettings {
        guard let data = UserDefaults.standard.data(forKey: "webSearchSettings"),
              let decoded = try? JSONDecoder().decode(WebSearchSettings.self, from: data) else {
            return WebSearchSettings()
        }
        return decoded
    }

    private static func persistWebSearchSettings(_ settings: WebSearchSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "webSearchSettings")
        }
    }

    func insertContextDivider() async {
        guard !isCurrentGenerating, let store, let conversation = selectedConversation,
              let model = selectedModel ?? enabledModels.first else { return }
        if messages.isEmpty { notice = "当前对话还没有消息，无需分隔上下文。"; return }
        if messages.last?.role == .divider { return }
        let divider = MessageRecord(conversationID: conversation.id, turnID: UUID().uuidString,
                                    role: .divider, content: "", status: .complete,
                                    providerID: model.providerID, modelID: model.id, actualModel: model.modelID)
        do {
            try await store.saveMessage(divider)
            messages.append(divider)
        } catch { notice = error.localizedDescription }
    }

    func deleteMessage(_ id: String) async {
        guard !isCurrentGenerating, let store else { return }
        do {
            let removed = try await store.deleteMessage(id)
            attachmentStore.remove(removed)
            messages.removeAll { $0.id == id }
        } catch { notice = error.localizedDescription }
    }

    func deleteTurn(_ turnID: String) async {
        guard !isCurrentGenerating, let store, let conversationID = selectedID else { return }
        do {
            let removed = try await store.deleteTurn(conversationID: conversationID, turnID: turnID)
            attachmentStore.remove(removed)
            messages.removeAll { $0.turnID == turnID }
        } catch { notice = error.localizedDescription }
    }

    func addAttachment(image: NSImage) {
        guard draftAttachments.count < AttachmentStore.maxAttachmentsPerMessage else {
            notice = ChatError.tooManyAttachments.localizedDescription; return
        }
        do {
            let saved = try attachmentStore.save(image: image)
            draftAttachments.append(saved)
            if let id = selectedID { draftAttachmentsByConversation[id] = draftAttachments }
        } catch { notice = error.localizedDescription }
    }

    func addAttachment(fileURL: URL) {
        guard draftAttachments.count < AttachmentStore.maxAttachmentsPerMessage else {
            notice = ChatError.tooManyAttachments.localizedDescription; return
        }
        do {
            let saved = try attachmentStore.save(fileURL: fileURL)
            draftAttachments.append(saved)
            if let id = selectedID { draftAttachmentsByConversation[id] = draftAttachments }
        } catch { notice = error.localizedDescription }
    }

    func removeDraftAttachment(_ id: String) {
        guard let index = draftAttachments.firstIndex(where: { $0.id == id }) else { return }
        let removed = draftAttachments.remove(at: index)
        attachmentStore.remove([removed])
        if let cid = selectedID { draftAttachmentsByConversation[cid] = draftAttachments }
    }

    func pasteClipboardIntoDraft() {
        let board = NSPasteboard.general
        if let image = NSImage(pasteboard: board) {
            addAttachment(image: image)
            focusRequest += 1
            return
        }
        if let urls = board.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let images = urls.filter { url in
                guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
                return type.conforms(to: .image)
            }
            if !images.isEmpty {
                for url in images.prefix(AttachmentStore.maxAttachmentsPerMessage - draftAttachments.count) {
                    addAttachment(fileURL: url)
                }
                focusRequest += 1
                return
            }
        }
        if let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            let merged = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "\(quoted)\n\n"
                : "\(draft)\n\n\(quoted)\n\n"
            setDraft(merged)
            focusRequest += 1
            return
        }
        notice = "剪贴板中没有可带入的文字或图片。"
    }

    func receiveServiceText(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let merged = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : "\(draft)\n\n\(text)"
        setDraft(merged)
        focusRequest += 1
    }

    func exportMarkdown(conversationID: String? = nil) async -> (title: String, markdown: String)? {
        guard let store,
              let id = conversationID ?? selectedID,
              let conversation = conversations.first(where: { $0.id == id }) else { return nil }
        do {
            let list = (id == selectedID && !messages.isEmpty) ? messages : try await store.messages(for: id)
            return (conversation.title, MarkdownExporter.export(conversation: conversation, messages: list))
        } catch {
            notice = "导出失败：\(error.localizedDescription)"
            return nil
        }
    }

    func exportMarkdownToFile(conversationID: String? = nil) {
        Task {
            guard let exported = await exportMarkdown(conversationID: conversationID) else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            let safeName = exported.title.replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            panel.nameFieldStringValue = "\(safeName.isEmpty ? "CornerTalk对话" : safeName).md"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try exported.markdown.write(to: url, atomically: true, encoding: .utf8)
                notice = "已导出 Markdown：\(url.lastPathComponent)"
            } catch { notice = "写入文件失败：\(error.localizedDescription)" }
        }
    }

    func copyMarkdown(conversationID: String? = nil) {
        Task {
            guard let exported = await exportMarkdown(conversationID: conversationID) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(exported.markdown, forType: .string)
            notice = "已将整段对话复制为 Markdown。"
        }
    }

    func switchModel(_ id: String, newSession: Bool) async {
        guard !isCurrentGenerating else { return }
        if newSession { await newConversation(modelID: id); return }
        guard var conversation = selectedConversation, let store else { return }
        do {
            conversation.modelID = id
            conversation.draft = draft
            try await store.saveConversation(conversation)
            try await reload()
        } catch { notice = error.localizedDescription }
    }

    func saveProvider(_ provider: ProviderRecord, key: String, removeKey: Bool = false) async throws {
        guard let store else { return }
        guard !providerBusy(provider.id) else { return }
        var clean = provider
        clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.baseURL = clean.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.name.isEmpty else { throw SettingsError.emptyProviderName }
        _ = try ChatClient.endpoint(clean.baseURL)
        if removeKey { try accessKeychain { try KeychainStore.remove(clean.keyReference) } }
        else if !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            try accessKeychain { try KeychainStore.save(trimmed, reference: clean.keyReference) }
        }
        try await store.saveProvider(clean)
        try await reload()
    }

    func providerInUse(_ id: String) async -> Bool {
        guard let store else { return true }
        return (try? await store.providerInUse(id)) ?? true
    }

    func deleteProvider(_ id: String) async throws -> Bool {
        guard let store, !providerBusy(id) else { return false }
        let removed = try await store.deleteProvider(id)
        if removed {
            try? accessKeychain { try KeychainStore.remove("provider.\(id)") }
            try await reload()
        }
        return removed
    }

    func testConnection(provider: ProviderRecord, model: ModelRecord, pendingKey: String) async throws -> Int {
        let trimmed = pendingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = try accessKeychain { try KeychainStore.read(provider.keyReference) }
        let key = trimmed.isEmpty ? saved : trimmed
        let isLocal = ChatClient.isLocalEndpoint(provider.baseURL)
        if !isLocal, (key == nil || key?.isEmpty == true) {
            throw SettingsError.missingKey(provider.name)
        }
        return try await client.testConnection(provider: provider, model: model, key: key)
    }

    func savePrompt(_ prompt: PromptTemplate) async throws {
        guard let store else { return }
        var clean = prompt
        clean.title = clean.title.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.subtitle = clean.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var cmd = clean.slashCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if cmd.hasPrefix("/") { cmd.removeFirst() }
        clean.slashCommand = cmd
        guard !clean.title.isEmpty, !clean.slashCommand.isEmpty, !clean.slashCommand.contains(" "),
              !clean.template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SettingsError.invalidPrompt
        }
        if prompts.contains(where: { $0.id != clean.id && $0.slashCommand.caseInsensitiveCompare(clean.slashCommand) == .orderedSame }) {
            throw SettingsError.duplicateCommand(clean.slashCommand)
        }
        try await store.savePrompt(clean)
        try await reload()
    }

    func deletePrompt(_ id: String) async {
        guard let store else { return }
        do { try await store.deletePrompt(id); try await reload() }
        catch { notice = error.localizedDescription }
    }

    func resetDefaultPrompts() async {
        guard let store else { return }
        do { try await store.resetDefaultPrompts(); try await reload() }
        catch { notice = error.localizedDescription }
    }

    func saveModel(_ model: ModelRecord) async throws {
        guard let store, !modelBusy(model.id) else { return }
        guard !model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !model.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SettingsError.emptyModel
        }
        var clean = model
        clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.modelID = clean.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.enabled { clean.isDefault = false }
        try await store.saveModel(clean)
        try await reload()
    }

    func providerBusy(_ id: String) -> Bool { isGenerating && liveMessage?.providerID == id }
    func modelBusy(_ id: String) -> Bool { isGenerating && liveMessage?.modelID == id }

    private func confirmSending(_ provider: ProviderRecord) -> Bool {
        if ChatClient.isLocalEndpoint(provider.baseURL) { return true }
        let consentID = "\(provider.id)|\(provider.baseURL)"
        var approved = UserDefaults.standard.stringArray(forKey: "approvedEndpoints") ?? []
        if approved.contains(consentID) { return true }
        let alert = NSAlert()
        alert.messageText = "将对话发送给\(provider.name)？"
        alert.informativeText = "服务地址：\(provider.baseURL)\n\n本次输入和最近的完整对话将发送给该服务商。API 按账号额度计费，与网页版会员独立。聊天记录保存在本机，未加密。"
        alert.addButton(withTitle: "同意并发送")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        approved.append(consentID)
        UserDefaults.standard.set(approved, forKey: "approvedEndpoints")
        return true
    }

    private func confirmWebSearch(_ settings: WebSearchSettings) -> Bool {
        if WebSearchClient.isLocalEndpoint(for: settings) { return true }
        let consentID = "websearch|\(settings.provider.rawValue)|\(settings.effectiveBaseURL)"
        var approved = UserDefaults.standard.stringArray(forKey: "approvedSearchEndpoints") ?? []
        if approved.contains(consentID) { return true }
        let alert = NSAlert()
        alert.messageText = "通过 \(settings.provider.title) 联网搜索？"
        alert.informativeText = "搜索地址：\(settings.effectiveBaseURL)\n\n本次提问或模型生成的检索词将发送给该搜索引擎，可能会消耗对应的搜索 API 额度。检索来源将随聊天记录以明文保存在本机。"
        alert.addButton(withTitle: "同意并继续")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        approved.append(consentID)
        UserDefaults.standard.set(approved, forKey: "approvedSearchEndpoints")
        return true
    }

    func editAndResend(userMessage: MessageRecord, newContent: String) {
        let trimmed = newContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isGenerating, !isSwitchingConversation, !isLoading,
              !trimmed.isEmpty || !userMessage.attachments.isEmpty,
              let store, let conversationID = selectedID else { return }
        Task {
            do {
                let removed = try await store.deleteMessagesAfter(conversationID: conversationID,
                                                                  messageID: userMessage.id, inclusive: false)
                attachmentStore.remove(removed)
                var updated = userMessage
                updated.content = trimmed
                try await store.saveMessage(updated)
                if let index = messages.firstIndex(where: { $0.id == userMessage.id }) {
                    messages[index] = updated
                    messages = Array(messages.prefix(index + 1))
                }
                send(resendingUser: updated)
            } catch { notice = error.localizedDescription }
        }
    }

    func send(retrying retry: MessageRecord? = nil, resendingUser resentUser: MessageRecord? = nil) {
        guard !isGenerating, !isSwitchingConversation, !isLoading,
              let store, var conversation = selectedConversation else { return }
        guard var model = models.first(where: { $0.id == (retry?.modelID ?? conversation.modelID) }), model.enabled,
              let provider = providers.first(where: { $0.id == model.providerID }), provider.enabled else {
            notice = "当前模型已停用，请切换模型或检查设置。"; onOpenSettings?(); return
        }
        let input: String
        let currentAttachments: [MessageAttachment]
        let historySource: [MessageRecord]
        if let retry {
            guard retry.role == .assistant, retry.status != .generating,
                  messages.last?.id == retry.id,
                  let user = messages.first(where: { $0.turnID == retry.turnID && $0.role == .user }) else { return }
            input = user.content
            currentAttachments = user.attachments
            historySource = messages.filter { $0.turnID != retry.turnID }
            model.modelID = retry.actualModel
        } else if let resentUser {
            input = resentUser.content
            currentAttachments = resentUser.attachments
            historySource = messages.filter { $0.turnID != resentUser.turnID }
        } else {
            input = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            currentAttachments = draftAttachments
            historySource = messages
        }
        guard !input.isEmpty || !currentAttachments.isEmpty else { return }
        do {
            let isLocal = ChatClient.isLocalEndpoint(provider.baseURL)
            let key = try accessKeychain { try KeychainStore.read(provider.keyReference) }
            if !isLocal, (key == nil || key?.isEmpty == true) {
                notice = "请先在设置中保存 \(provider.name) 的 API Key。"; onOpenSettings?(); return
            }
            let activeHistory = ContextBuilder.activeMessages(from: historySource)
            let hasAnyImage = !currentAttachments.isEmpty
                || activeHistory.contains { $0.role == .user && !$0.attachments.isEmpty }
            if hasAnyImage && !model.supportsVision { throw ChatError.visionUnsupported }
            let resolver: (MessageAttachment) -> String? = { [attachmentStore] in attachmentStore.dataURI(for: $0) }
            let useThinking = conversation.thinkingEnabled && model.supportsThinking
            let useWebSearch = conversation.webSearchEnabled
            let searchSettings = webSearchSettings
            var searchKey: String?
            var useExternalSearch = false
            var nativeStrategy: NativeSearchStrategy?
            if useWebSearch {
                searchKey = try accessKeychain { try KeychainStore.read(searchSettings.provider.keyReference) }
                let hasExternalKey = searchKey.map { !$0.isEmpty } ?? false
                if searchSettings.isExternalConfigured(hasKey: hasExternalKey) {
                    _ = try WebSearchClient.endpoint(for: searchSettings.provider, customBaseURL: searchSettings.customBaseURL)
                    useExternalSearch = true
                } else if model.supportsNativeSearch {
                    nativeStrategy = NativeSearchStrategy.detect(provider: provider, model: model)
                } else {
                    notice = "请先在「设置 -> 联网」配置搜索引擎 API Key，或在「设置 -> 模型」为当前模型开启「自带联网」。"
                    openSettings(tab: "search")
                    return
                }
            }
            // 先校验上下文长度与请求构造，确保不合法时在入库前即报错。
            let baseContext = try ContextBuilder.build(messages: historySource, input: input,
                                                       attachments: currentAttachments, dataURIResolver: resolver)
            _ = try ChatClient.request(provider: provider, model: model, key: key,
                                       messages: baseContext, thinkingEnabled: useThinking,
                                       nativeSearch: nativeStrategy)
            guard confirmSending(provider) else { return }
            if useExternalSearch { guard confirmWebSearch(searchSettings) else { return } }
            let turnID = retry?.turnID ?? resentUser?.turnID ?? UUID().uuidString
            let user: MessageRecord?
            if retry == nil && resentUser == nil {
                user = MessageRecord(conversationID: conversation.id, turnID: turnID, role: .user,
                    content: input, providerID: provider.id, modelID: model.id, actualModel: model.modelID,
                    attachments: currentAttachments)
            } else { user = nil }
            var answer = retry ?? MessageRecord(conversationID: conversation.id, turnID: turnID, role: .assistant,
                status: .generating, providerID: provider.id, modelID: model.id, actualModel: model.modelID)
            answer.content = ""; answer.reasoning = ""; answer.error = nil
            answer.finishReason = nil; answer.totalTokens = nil; answer.status = .generating
            answer.sources = []; answer.searchQueries = []
            conversation.updatedAt = Date()
            if !messages.contains(where: { $0.role == .user }) {
                let rawTitle = input.isEmpty ? "图片对话" : input
                conversation.title = String(rawTitle.prefix(20)).replacingOccurrences(of: "\n", with: " ")
            }
            if retry == nil && resentUser == nil {
                conversation.draft = ""; draftTask?.cancel(); draft = ""
                draftAttachments = []
                draftAttachmentsByConversation[conversation.id] = []
            }
            activeConversationID = conversation.id
            liveSearchStatus = nil
            liveMessage = answer
            if let user { messages.append(user) }
            display(answer)
            let savedConversation = conversation
            let initialAnswer = answer
            let resolvedModel = model
            let capturedSearchKey = searchKey
            let capturedUseExternalSearch = useExternalSearch
            let capturedNativeStrategy = nativeStrategy
            generation = Task {
                var answer = initialAnswer
                defer { liveSearchStatus = nil }
                do {
                    try await store.beginTurn(conversation: savedConversation, user: user, assistant: answer)
                    try await reload()
                    try Task.checkCancellation()
                    if !useWebSearch {
                        let request = try ChatClient.request(provider: provider, model: resolvedModel, key: key,
                                                             messages: baseContext, thinkingEnabled: useThinking)
                        _ = try await consumeStream(request, answer: &answer, store: store, accumulatedTokens: 0)
                    } else if capturedUseExternalSearch {
                        let preferTools = searchSettings.triggerMode == .toolCall
                            || (searchSettings.triggerMode == .auto && resolvedModel.supportsTools)
                        if preferTools {
                            try await runToolSearchFlow(
                                provider: provider, model: resolvedModel, key: key,
                                historySource: historySource, input: input,
                                currentAttachments: currentAttachments, resolver: resolver,
                                thinkingEnabled: useThinking, searchSettings: searchSettings,
                                searchKey: capturedSearchKey, answer: &answer, store: store
                            )
                        } else {
                            try await runPreSearchFlow(
                                provider: provider, model: resolvedModel, key: key,
                                historySource: historySource, input: input,
                                currentAttachments: currentAttachments, resolver: resolver,
                                thinkingEnabled: useThinking, searchSettings: searchSettings,
                                searchKey: capturedSearchKey, answer: &answer, store: store
                            )
                        }
                    } else if let capturedNativeStrategy {
                        let isResponses: Bool
                        if case .responsesWebSearch = capturedNativeStrategy { isResponses = true } else { isResponses = false }
                        let request = try ChatClient.request(provider: provider, model: resolvedModel, key: key,
                                                             messages: baseContext, thinkingEnabled: useThinking,
                                                             nativeSearch: capturedNativeStrategy)
                        _ = try await consumeStream(request, isResponsesAPI: isResponses,
                                                    answer: &answer, store: store, accumulatedTokens: 0)
                    }
                    try Task.checkCancellation()
                    guard !answer.content.isEmpty || !answer.reasoning.isEmpty else { throw ChatError.malformedStream }
                    answer.status = .complete
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                        answer.status = .cancelled
                    } else {
                        answer.status = .failed
                        answer.error = Self.friendlyError(error)
                    }
                }
                liveSearchStatus = nil
                liveMessage = answer
                display(answer)
                do { try await store.saveMessage(answer); try await reload() }
                catch { notice = "回答保存失败：\(error.localizedDescription)" }
                display(answer)
                liveMessage = nil; activeConversationID = nil; generation = nil
            }
        } catch { notice = error.localizedDescription }
    }

    private struct StreamStepResult {
        var text: String
        var toolCalls: [WireToolCall]
        var finishReason: String?
        var tokens: Int?
    }

    private func consumeStream(_ request: URLRequest, isResponsesAPI: Bool = false,
                               answer: inout MessageRecord,
                               store: ChatStore, accumulatedTokens: Int) async throws -> StreamStepResult {
        var renderedAt = Date.distantPast
        var savedAt = Date()
        var stepText = ""
        var stepTokens: Int?
        var stepFinish: String?
        var accumulator = ToolCallAccumulator()
        for try await event in client.stream(request, isResponsesAPI: isResponsesAPI) {
            try Task.checkCancellation()
            switch event {
            case .text(let text):
                if liveSearchStatus != nil { liveSearchStatus = nil }
                stepText += text
                answer.content += text
            case .reasoning(let text):
                if liveSearchStatus != nil { liveSearchStatus = nil }
                answer.reasoning += text
            case .toolCall(let delta):
                accumulator.append(delta)
            case .searchStatus(let status):
                liveSearchStatus = status
            case .source(let source):
                mergeSources([source], query: "", into: &answer)
            case .finish(let reason):
                stepFinish = reason
                answer.finishReason = reason
            case .usage(let tokens):
                stepTokens = tokens
                answer.totalTokens = accumulatedTokens + tokens
            case .done: break
            }
            let now = Date()
            if now.timeIntervalSince(renderedAt) >= 0.04 {
                liveMessage = answer; display(answer); renderedAt = now
            }
            if now.timeIntervalSince(savedAt) >= 0.7 {
                try await store.saveMessage(answer); savedAt = now
            }
        }
        return StreamStepResult(text: stepText, toolCalls: accumulator.finalize(),
                                finishReason: stepFinish, tokens: stepTokens)
    }

    private func mergeSources(_ incoming: [WebSearchSource], query: String, into answer: inout MessageRecord) {
        if !query.isEmpty && !answer.searchQueries.contains(query) {
            answer.searchQueries.append(query)
        }
        var seen = Set(answer.sources.map(\.url))
        for item in incoming where seen.insert(item.url).inserted {
            answer.sources.append(item)
        }
    }

    private func runPreSearchFlow(
        provider: ProviderRecord, model: ModelRecord, key: String?,
        historySource: [MessageRecord], input: String,
        currentAttachments: [MessageAttachment], resolver: @escaping (MessageAttachment) -> String?,
        thinkingEnabled: Bool, searchSettings: WebSearchSettings,
        searchKey: String?, answer: inout MessageRecord, store: ChatStore
    ) async throws {
        let rawQuery = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchQuery = String(rawQuery.prefix(240))
        var userAddition: String?
        if !searchQuery.isEmpty {
            let preview = searchQuery.count > 26 ? String(searchQuery.prefix(26)) + "…" : searchQuery
            liveSearchStatus = "正在搜索「\(preview)」…"
            let found = try await webSearchClient.search(query: searchQuery, settings: searchSettings, key: searchKey)
            try Task.checkCancellation()
            mergeSources(found, query: searchQuery, into: &answer)
            liveSearchStatus = nil
            liveMessage = answer
            display(answer)
            try await store.saveMessage(answer)
            userAddition = ContextBuilder.formatSearchResults(query: searchQuery, sources: found)
        }
        let context = try ContextBuilder.build(
            messages: historySource, input: input, attachments: currentAttachments,
            systemAddition: ContextBuilder.webSearchSystemAddition(usesTools: false),
            currentUserAddition: userAddition,
            dataURIResolver: resolver
        )
        let request = try ChatClient.request(provider: provider, model: model, key: key,
                                             messages: context, thinkingEnabled: thinkingEnabled)
        _ = try await consumeStream(request, answer: &answer, store: store, accumulatedTokens: 0)
    }

    private func runToolSearchFlow(
        provider: ProviderRecord, model: ModelRecord, key: String?,
        historySource: [MessageRecord], input: String,
        currentAttachments: [MessageAttachment], resolver: @escaping (MessageAttachment) -> String?,
        thinkingEnabled: Bool, searchSettings: WebSearchSettings,
        searchKey: String?, answer: inout MessageRecord, store: ChatStore
    ) async throws {
        var workingMessages = try ContextBuilder.build(
            messages: historySource, input: input, attachments: currentAttachments,
            systemAddition: ContextBuilder.webSearchSystemAddition(usesTools: true),
            dataURIResolver: resolver
        )
        let maxToolRounds = 3
        var totalTokens = 0
        for round in 0...maxToolRounds {
            try Task.checkCancellation()
            let toolsForRound: [WireTool]? = round < maxToolRounds ? [.webSearch] : nil
            let request = try ChatClient.request(
                provider: provider, model: model, key: key,
                messages: workingMessages, thinkingEnabled: thinkingEnabled,
                tools: toolsForRound
            )
            let step: StreamStepResult
            do {
                step = try await consumeStream(request, answer: &answer, store: store, accumulatedTokens: totalTokens)
            } catch ChatError.http(let code)
                where (code == 400 || code == 422) && round == 0 && searchSettings.triggerMode == .auto
                    && answer.content.isEmpty && answer.sources.isEmpty {
                // 模型或兼容服务商不接受 tools 参数时，在智能模式下自动降级为前置搜索。
                try await runPreSearchFlow(
                    provider: provider, model: model, key: key,
                    historySource: historySource, input: input,
                    currentAttachments: currentAttachments, resolver: resolver,
                    thinkingEnabled: thinkingEnabled, searchSettings: searchSettings,
                    searchKey: searchKey, answer: &answer, store: store
                )
                return
            }
            if let used = step.tokens { totalTokens += used }
            if step.toolCalls.isEmpty { return }
            workingMessages.append(WireMessage(assistantToolCalls: step.toolCalls, content: step.text))
            for call in step.toolCalls {
                try Task.checkCancellation()
                guard call.function.name == WireTool.webSearch.function.name else {
                    workingMessages.append(WireMessage(
                        toolCallID: call.id, name: call.function.name,
                        content: "不支持的工具：\(call.function.name)"
                    ))
                    continue
                }
                let query = WebSearchClient.parseToolQuery(from: call.function.arguments, fallback: input)
                let preview = query.count > 26 ? String(query.prefix(26)) + "…" : query
                liveSearchStatus = "正在搜索「\(preview)」…"
                do {
                    let found = try await webSearchClient.search(query: query, settings: searchSettings, key: searchKey)
                    try Task.checkCancellation()
                    mergeSources(found, query: query, into: &answer)
                    liveMessage = answer
                    display(answer)
                    try await store.saveMessage(answer)
                    let formatted = ContextBuilder.formatSearchResults(query: query, sources: found)
                    workingMessages.append(WireMessage(toolCallID: call.id, name: call.function.name, content: formatted))
                } catch let error as ChatError {
                    if case .searchAuthFailed = error { throw error }
                    if case .searchRateLimited = error { throw error }
                    workingMessages.append(WireMessage(
                        toolCallID: call.id, name: call.function.name,
                        content: "搜索失败：\(error.localizedDescription)"
                    ))
                }
            }
            liveSearchStatus = nil
        }
    }

    static func friendlyError(_ error: Error) -> String {
        if let error = error as? ChatError { return error.localizedDescription }
        if let error = error as? URLError {
            return error.code == .timedOut ? "网络请求超时，可手动重试。" : "网络连接失败，请检查网络后手动重试。"
        }
        return "请求未能完成，请检查服务配置后重试。"
    }

    private func display(_ answer: MessageRecord) {
        guard selectedID == answer.conversationID else { return }
        if let index = messages.firstIndex(where: { $0.id == answer.id }) { messages[index] = answer }
        else { messages.append(answer) }
    }

    func stop() { generation?.cancel() }
    func shutdown() async {
        searchTask?.cancel()
        stop(); await generation?.value; await flushDraft()
        attachmentStore.remove(draftAttachments)
        for pending in draftAttachmentsByConversation.values { attachmentStore.remove(pending) }
        draftAttachments.removeAll()
        draftAttachmentsByConversation.removeAll()
        client.session.invalidateAndCancel()
        webSearchClient.session.invalidateAndCancel()
    }
}

enum SettingsError: LocalizedError {
    case emptyModel
    case emptyProviderName
    case missingKey(String)
    case invalidPrompt
    case duplicateCommand(String)
    var errorDescription: String? {
        switch self {
        case .emptyModel: "显示名称和 model ID 不能为空。"
        case .emptyProviderName: "服务商名称不能为空。"
        case .missingKey(let name): "请先配置 \(name) 的 API Key。"
        case .invalidPrompt: "标题、触发词（不含空格）和提示内容均不能为空。"
        case .duplicateCommand(let cmd): "触发词 /\(cmd) 已存在，请换一个。"
        }
    }
}
