import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @Bindable var state: AppState
    @State private var tab = "providers"

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.1"
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    CornerMark(color: state.theme.accent, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("CornerTalk").font(.system(size: 14, weight: .semibold, design: .rounded))
                        Text("把一角留给灵感").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }.padding(.bottom, 20).padding(.top, 8)
                nav("providers", title: "服务商", symbol: "network")
                nav("models", title: "模型", symbol: "square.stack.3d.up")
                nav("search", title: "联网", symbol: "globe")
                nav("prompts", title: "指令", symbol: "command")
                nav("appearance", title: "外观", symbol: "paintpalette")
                nav("general", title: "通用", symbol: "gearshape")
                Spacer()
                Text("CornerTalk  \(appVersion)\n本地优先 · 随点随聊").font(.system(size: 10)).foregroundStyle(.tertiary).lineSpacing(5)
            }.padding(20).frame(width: 170).background(state.theme.accent.opacity(0.035))
            Divider()
            Group {
                switch tab {
                case "models": ModelsSettings(state: state)
                case "search": WebSearchSettingsView(state: state)
                case "prompts": PromptsSettings(state: state)
                case "appearance": appearance
                case "general": GeneralSettings(state: state)
                default: ProvidersSettings(state: state)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 600).background(state.theme.background)
        .tint(state.theme.ink)
        .onAppear { applyTabRequest() }
        .onChange(of: state.settingsTabRequest) { _, _ in applyTabRequest() }
    }

    private func applyTabRequest() {
        if let requested = state.settingsTabRequest {
            tab = requested
            state.settingsTabRequest = nil
        }
    }

    private func nav(_ id: String, title: String, symbol: String) -> some View {
        Button { tab = id } label: {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading).padding(11)
                .background(tab == id ? state.theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var appearance: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                settingsHeading("留一个喜欢的角落", subtitle: "多种气质，同一种安静陪伴。")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(TalkTheme.allCases) { theme in
                        let selected = state.theme == theme
                        Button { state.theme = theme } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10).fill(theme.background)
                                    CornerMark(color: theme.accent, size: 20)
                                }.frame(width: 48, height: 40)
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.gray.opacity(0.18)))
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(theme.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                        Text(theme.modeLabel)
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                                            .background(theme.accent.opacity(0.12), in: Capsule())
                                    }
                                    Text(theme.subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(theme.accent)
                            }
                            .padding(12)
                            .background(state.theme.card, in: RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13)
                                .strokeBorder(selected ? state.theme.accent.opacity(0.45) : .clear, lineWidth: 1))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    Text("聊天字号").font(.system(size: 12))
                    Slider(value: $state.textScale, in: 1...1.4, step: 0.1)
                    Text("\(Int(state.textScale * 100))%").font(.system(size: 11, design: .monospaced)).frame(width: 40)
                }
                Text("标记「跟随系统」的主题会自动响应系统深浅模式，其余主题保持各自的明暗配色。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(28)
        }
    }
}

func settingsHeading(_ title: String, subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.system(size: 22, weight: .medium))
        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading)
}

struct ProvidersSettings: View {
    var state: AppState
    @State private var selectedID = "deepseek"
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                settingsHeading("连接你的 AI", subtitle: "支持自定义 OpenAI 兼容服务商与本机 Ollama / LM Studio，密钥只存钥匙串。")
                Button("新增服务商", systemImage: "plus") { adding = true }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(state.providers) { provider in
                        Button { selectedID = provider.id } label: {
                            HStack(spacing: 6) {
                                Circle().fill(provider.enabled ? state.theme.accent : Color.gray.opacity(0.4))
                                    .frame(width: 6, height: 6)
                                Text(provider.name).font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(selectedID == provider.id ? state.theme.accent.opacity(0.14) : state.theme.card,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(state.theme.accent.opacity(selectedID == provider.id ? 0.35 : 0.08)))
                        }.buttonStyle(.plain)
                    }
                }
            }
            if let provider = state.providers.first(where: { $0.id == selectedID }) ?? state.providers.first {
                ScrollView {
                    ProviderEditor(state: state, provider: provider, onDeleted: {
                        selectedID = state.providers.first?.id ?? "deepseek"
                    }).id(provider.id)
                }
            }
            Text("聊天记录以明文保存在 Application Support/CornerTalk。公网服务商首次发送及地址变化后会征求同意；本机 localhost 地址支持 HTTP 与免密钥。")
                .font(.system(size: 10.5)).foregroundStyle(.secondary).lineSpacing(4)
        }.padding(28)
        .sheet(isPresented: $adding) {
            NewProviderSheet(state: state) { createdID in selectedID = createdID }
        }
    }
}

private struct NewProviderSheet: View {
    var state: AppState
    var onCreated: (String) -> Void
    @State private var name = ""
    @State private var baseURL = "https://"
    @State private var key = ""
    @State private var error: String?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("添加自定义服务商").font(.system(size: 18, weight: .medium))
            Text("兼容 OpenAI Chat Completions 协议，本机 Ollama / LM Studio 允许 HTTP。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("填 Ollama 本机") { name = "Ollama 本机"; baseURL = "http://localhost:11434/v1" }
                Button("填 LM Studio 本机") { name = "LM Studio"; baseURL = "http://localhost:1234/v1" }
            }.font(.system(size: 11))
            TextField("服务商名称（如 OpenRouter / Ollama）", text: $name)
            TextField("Base URL（如 https://…/v1 或 http://localhost:11434/v1）", text: $baseURL)
            SecureField("API Key（本机模型可留空）", text: $key)
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("添加") {
                    saving = true
                    let id = "custom-" + UUID().uuidString.prefix(8).lowercased()
                    let record = ProviderRecord(id: id, kind: .custom, name: name, baseURL: baseURL, enabled: true)
                    Task {
                        do {
                            try await state.saveProvider(record, key: key)
                            onCreated(id)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }.buttonStyle(.borderedProminent).disabled(saving)
            }
        }.padding(24).frame(width: 440).textFieldStyle(.roundedBorder)
    }
}

struct ProviderEditor: View {
    var state: AppState
    @State var provider: ProviderRecord
    var onDeleted: () -> Void
    @State private var key = ""
    @State private var hasKey = false
    @State private var inUse = true
    @State private var result: String?
    @State private var removing = false
    @State private var deletingProvider = false
    @State private var confirmingTest = false
    @State private var testing = false
    @State private var saving = false
    @State private var testModelID = ""

    private var providerModels: [ModelRecord] {
        state.models.filter { $0.providerID == provider.id && $0.enabled }
    }
    private var isLocal: Bool { ChatClient.isLocalEndpoint(provider.baseURL) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("名称").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("服务商名称", text: $provider.name)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Base URL（公网需 HTTPS，本机 localhost / 127.0.0.1 允许 HTTP）")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("https://… 或 http://localhost:11434/v1", text: $provider.baseURL)
                Text("保留服务路径，不需要添加 /chat/completions。")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("API Key").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Label(hasKey ? "已存入钥匙串" : (isLocal ? "本机可留空" : "尚未配置"),
                          systemImage: hasKey ? "checkmark.shield" : "key")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                SecureField(hasKey ? "留空保留已有密钥；输入以替换" : (isLocal ? "本机服务可留空" : "粘贴服务商 API Key"), text: $key)
            }
            Toggle("启用服务商", isOn: $provider.enabled).font(.system(size: 12))
            if !providerModels.isEmpty {
                HStack {
                    Text("测试模型").font(.system(size: 11)).foregroundStyle(.secondary)
                    Picker("测试模型", selection: $testModelID) {
                        ForEach(providerModels) { Text($0.name).tag($0.id) }
                    }.labelsHidden()
                    Button(testing ? "测试中…" : "测试连接") { confirmingTest = true }
                        .disabled(testing || saving || testModelID.isEmpty)
                }
            } else {
                Text("在「模型」页为该服务商添加并启用至少一个模型后，即可测试连接。")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            HStack {
                Button("保存配置") { save(remove: false) }.buttonStyle(.borderedProminent).disabled(saving || testing)
                Spacer()
                if hasKey {
                    Button("移除密钥", role: .destructive) { removing = true }.disabled(saving || testing)
                }
                if !provider.kind.isBuiltIn {
                    Button("删除服务商", role: .destructive) { deletingProvider = true }
                        .disabled(inUse || saving || testing)
                }
            }
            if !provider.kind.isBuiltIn && inUse {
                Text("该服务商已被模型或历史记录引用，仅支持停用。").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            if let result { Text(result).font(.system(size: 11)).foregroundStyle(.secondary) }
            if state.providerBusy(provider.id) { Text("正在生成，暂时不能修改此服务商。").font(.system(size: 11)) }
        }
        .textFieldStyle(.roundedBorder).disabled(state.providerBusy(provider.id))
        .task {
            testModelID = providerModels.first?.id ?? ""
            inUse = await state.providerInUse(provider.id)
            do { hasKey = try KeychainStore.exists(provider.keyReference) } catch { result = error.localizedDescription }
        }
        .alert("从钥匙串移除 API Key？", isPresented: $removing) {
            Button("取消", role: .cancel) { }
            Button("移除", role: .destructive) { save(remove: true) }
        } message: { Text("不会删除聊天记录，重新配置密钥后仍可继续使用。") }
        .alert("删除自定义服务商？", isPresented: $deletingProvider) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) {
                Task {
                    do {
                        if try await state.deleteProvider(provider.id) { onDeleted() }
                        else { result = "服务商仍被模型或历史引用，无法删除。" }
                    } catch { result = error.localizedDescription }
                }
            }
        } message: { Text("将同时移除该服务商保存在钥匙串中的密钥。") }
        .alert("确认测试连接？", isPresented: $confirmingTest) {
            Button("取消", role: .cancel) { }
            Button("立即测试") { runConnectionTest() }
        } message: {
            Text(isLocal
                 ? "将向本机地址 \(provider.baseURL) 发送一次极短探活请求。"
                 : "将向 \(provider.baseURL) 发送一次极短的 API 请求（max_tokens=1），可能会产生极小额账号费用。")
        }
    }

    private func save(remove: Bool) {
        saving = true
        Task {
            do {
                try await state.saveProvider(provider, key: key, removeKey: remove)
                key = ""; hasKey = try KeychainStore.exists(provider.keyReference)
                result = remove ? "密钥已移除。" : "配置已保存。"
            } catch { result = error.localizedDescription }
            saving = false
        }
    }

    private func runConnectionTest() {
        guard let model = providerModels.first(where: { $0.id == testModelID }) else { return }
        testing = true
        result = "正在连接 \(provider.name)…"
        Task {
            do {
                let ms = try await state.testConnection(provider: provider, model: model, pendingKey: key)
                result = "连接成功 · 响应耗时 \(ms) ms（模型：\(model.modelID)）"
            } catch {
                result = "连接失败：\(AppState.friendlyError(error))"
            }
            testing = false
        }
    }
}

struct ModelsSettings: View {
    var state: AppState
    @State private var editing: ModelRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsHeading("选择思考的搭档", subtitle: "模型 ID 以账号已开通或本机已下载的模型为准，可随时编辑。")
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(state.models) { model in
                        Button { editing = model } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(model.name).font(.system(size: 13, weight: .medium))
                                        if model.isDefault { Text("默认").font(.system(size: 9)).foregroundStyle(state.theme.ink) }
                                        if model.supportsThinking { Text("思考").font(.system(size: 9)).foregroundStyle(.secondary) }
                                        if model.supportsVision { Text("识图").font(.system(size: 9)).foregroundStyle(.secondary) }
                                        if model.supportsTools { Text("工具").font(.system(size: 9)).foregroundStyle(.secondary) }
                                        if model.supportsNativeSearch { Text("自带联网").font(.system(size: 9)).foregroundStyle(state.theme.ink) }
                                        if !model.enabled { Text("已停用").font(.system(size: 9)).foregroundStyle(.tertiary) }
                                    }
                                    Text("\(state.providers.first { $0.id == model.providerID }?.name ?? "")  ·  \(model.modelID)")
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(.tertiary)
                            }.padding(14).background(state.theme.card, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).disabled(state.modelBusy(model.id))
                    }
                }
            }
            Button("添加模型", systemImage: "plus") {
                let defaultProvider = state.providers.first { $0.id == "doubao" }?.id
                    ?? state.providers.first?.id ?? "deepseek"
                editing = ModelRecord(providerID: defaultProvider, name: "", modelID: "", supportsThinking: false)
            }
            Text("历史引用的配置仅允许停用，保留所有对话。豆包或本机模型请填写实际已开通/已拉取的 model ID。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }.padding(28)
        .sheet(item: $editing) { ModelEditor(state: state, model: $0) }
    }
}

struct ModelEditor: View {
    var state: AppState
    @State var model: ModelRecord
    @State private var error: String?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("模型配置").font(.system(size: 20, weight: .medium))
            Picker("服务商", selection: $model.providerID) { ForEach(state.providers) { Text($0.name).tag($0.id) } }
                .disabled(state.models.contains { $0.id == model.id })
            TextField("显示名称", text: $model.name)
            TextField("model ID（如 deepseek-chat / qwen2.5:7b）", text: $model.modelID)
            Toggle("启用模型", isOn: $model.enabled)
            Toggle("作为新对话的默认模型", isOn: $model.isDefault).disabled(!model.enabled)
            Toggle("支持深度思考（thinking 参数）", isOn: $model.supportsThinking)
            Toggle("支持图片输入（Vision 多模态）", isOn: $model.supportsVision)
            Toggle("支持工具调用（Function Calling）", isOn: $model.supportsTools)
            Toggle("模型自带联网（未配外部搜索时自动使用）", isOn: $model.supportsNativeSearch)
            if model.supportsNativeSearch, let provider = state.providers.first(where: { $0.id == model.providerID }) {
                let detected = NativeSearchStrategy.detect(provider: provider, model: model)
                Text("自动适配协议：\(detected.label)。若在「设置 -> 联网」配置了外部搜索 API Key，则会优先使用外部搜索引擎。")
                    .font(.system(size: 10.5)).foregroundStyle(state.theme.ink)
            }
            Text("开启 thinking 后可在输入框切换思考模式；开启工具调用后，使用外部搜索的「智能结合」模式由模型自主决定何时搜索。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") {
                    saving = true
                    Task {
                        do { try await state.saveModel(model); dismiss() }
                        catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }.buttonStyle(.borderedProminent).disabled(saving || state.modelBusy(model.id))
            }
        }.padding(26).frame(width: 440).textFieldStyle(.roundedBorder)
    }
}

struct WebSearchSettingsView: View {
    var state: AppState
    @State private var draft = WebSearchSettings()
    @State private var key = ""
    @State private var hasKey = false
    @State private var result: String?
    @State private var testing = false
    @State private var confirmingTest = false
    @State private var removingKey = false

    private var isLocal: Bool { WebSearchClient.isLocalEndpoint(for: draft) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                settingsHeading("联网搜索", subtitle: "已配置外部搜索引擎时优先使用外部引擎；未配置时自动走模型自带联网。")
                HStack(spacing: 8) {
                    Image(systemName: state.externalWebSearchConfigured ? "magnifyingglass.circle.fill" : "sparkles")
                        .font(.system(size: 13))
                        .foregroundStyle(state.theme.ink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.externalWebSearchConfigured
                             ? "当前优先走外部引擎：\(state.webSearchSettings.provider.title)"
                             : "未配置外部搜索：若模型已开启「自带联网」，将自动走模型原生联网")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("移除外部密钥后即可自动回落到模型自带联网；为模型开启自带联网请前往「模型」页。")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(11)
                .background(state.theme.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(state.theme.accent.opacity(0.16)))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(WebSearchProviderKind.allCases) { item in
                            Button {
                                draft.provider = item
                                draft.customBaseURL = ""
                                key = ""
                                result = nil
                                reloadKeyStatus()
                            } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(draft.provider == item ? state.theme.accent : Color.gray.opacity(0.35))
                                        .frame(width: 6, height: 6)
                                    Text(item.title).font(.system(size: 12, weight: .medium))
                                }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(draft.provider == item ? state.theme.accent.opacity(0.14) : state.theme.card,
                                            in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(state.theme.accent.opacity(draft.provider == item ? 0.35 : 0.08)))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Text(draft.provider.hint).font(.system(size: 11)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("触发方式").font(.system(size: 11)).foregroundStyle(.secondary)
                    Picker("触发方式", selection: $draft.triggerMode) {
                        ForEach(WebSearchTriggerMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(draft.triggerMode.summary).font(.system(size: 10.5)).foregroundStyle(.secondary).lineSpacing(3)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(draft.provider == .searxng
                         ? "SearXNG 实例地址（本机允许 HTTP，公网需 HTTPS）"
                         : "接口地址（留空使用官方默认地址）")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField(draft.provider.defaultBaseURL, text: $draft.customBaseURL)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("API Key").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Label(hasKey ? "已存入钥匙串" : (draft.provider.requiresAPIKey ? "尚未配置" : "可留空"),
                              systemImage: hasKey ? "checkmark.shield" : "key")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    SecureField(
                        hasKey ? "留空保留已有密钥；输入以替换"
                            : (draft.provider.requiresAPIKey ? "粘贴 \(draft.provider.title) API Key" : "可选：若自建实例开启了鉴权可填写"),
                        text: $key
                    )
                }
                HStack {
                    Text("单次返回网页数").font(.system(size: 12))
                    Spacer()
                    Stepper(value: $draft.maxResults, in: 3...10) {
                        Text("\(draft.maxResults) 条").font(.system(size: 12, design: .monospaced))
                    }
                }
                HStack(spacing: 10) {
                    Button("保存配置") { save(remove: false) }
                        .buttonStyle(.borderedProminent).disabled(testing)
                    Button(testing ? "测试中…" : "测试搜索") { confirmingTest = true }
                        .disabled(testing)
                    Spacer()
                    if hasKey {
                        Button("移除密钥", role: .destructive) { removingKey = true }
                            .disabled(testing)
                    }
                }
                if let result {
                    Text(result).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text("在聊天输入框底部点击「联网」即可按对话开启或关闭。首次使用公网搜索引擎时会征求同意；检索来源会随消息以明文保存在本机。")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineSpacing(4)
            }.padding(28)
        }
        .textFieldStyle(.roundedBorder)
        .onAppear {
            draft = state.webSearchSettings
            reloadKeyStatus()
        }
        .alert("从钥匙串移除搜索引擎 API Key？", isPresented: $removingKey) {
            Button("取消", role: .cancel) { }
            Button("移除", role: .destructive) { save(remove: true) }
        } message: { Text("移除后需重新填写密钥才能继续使用 \(draft.provider.title)。") }
        .alert("确认测试搜索？", isPresented: $confirmingTest) {
            Button("取消", role: .cancel) { }
            Button("立即测试") { runTest() }
        } message: {
            Text(isLocal
                 ? "将向本机地址 \(draft.effectiveBaseURL) 发送一次短查询测试连通性。"
                 : "将向 \(draft.effectiveBaseURL) 发送一次短查询，可能会消耗 1 次搜索 API 额度。")
        }
    }

    private func reloadKeyStatus() {
        do { hasKey = try KeychainStore.exists(draft.provider.keyReference) }
        catch { result = error.localizedDescription }
    }

    private func save(remove: Bool) {
        do {
            try state.saveWebSearchSettings(draft, key: key, removeKey: remove)
            key = ""
            reloadKeyStatus()
            result = remove ? "密钥已移除。" : "联网搜索配置已保存。"
        } catch {
            result = error.localizedDescription
        }
    }

    private func runTest() {
        testing = true
        result = "正在连接 \(draft.provider.title)…"
        let snapshot = draft
        let pending = key
        Task {
            do {
                let outcome = try await state.testWebSearchConnection(settings: snapshot, pendingKey: pending)
                result = "连接成功 · 耗时 \(outcome.latencyMS) ms · 返回 \(outcome.count) 条结果"
            } catch {
                result = "测试失败：\(AppState.friendlyError(error))"
            }
            testing = false
        }
    }
}

struct PromptsSettings: View {
    var state: AppState
    @State private var editing: PromptTemplate?
    @State private var confirmingReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsHeading("轻量快捷指令", subtitle: "在输入框敲 / 快速填入常用提问前缀，置顶项会展示在欢迎页。")
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(state.prompts) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.symbol).font(.system(size: 14)).foregroundStyle(state.theme.ink)
                                .frame(width: 30, height: 30).background(state.theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text("/\(item.slashCommand)").font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(state.theme.ink)
                                    Text(item.title).font(.system(size: 12.5, weight: .medium))
                                    if item.pinnedToWelcome {
                                        Text("欢迎页").font(.system(size: 9)).foregroundStyle(.secondary)
                                    }
                                }
                                Text(item.template.replacingOccurrences(of: "\n", with: " "))
                                    .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button { editing = item } label: {
                                Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                            Button { Task { await state.deletePrompt(item.id) } } label: {
                                Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                        .padding(12).background(state.theme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            HStack {
                Button("添加指令", systemImage: "plus") {
                    editing = PromptTemplate(title: "", subtitle: "", slashCommand: "",
                                             symbol: "sparkles", template: "",
                                             pinnedToWelcome: false, sortOrder: state.prompts.count)
                }
                Spacer()
                Button("恢复默认模板") { confirmingReset = true }
            }
        }.padding(28)
        .sheet(item: $editing) { PromptEditor(state: state, prompt: $0) }
        .alert("恢复默认快捷指令？", isPresented: $confirmingReset) {
            Button("取消", role: .cancel) { }
            Button("恢复", role: .destructive) { Task { await state.resetDefaultPrompts() } }
        } message: { Text("将用内置的 4 条默认指令替换当前指令列表。") }
    }
}

private struct PromptEditor: View {
    var state: AppState
    @State var prompt: PromptTemplate
    @State private var error: String?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    private let symbols = ["sparkles", "lightbulb", "text.alignleft", "curlybraces", "globe", "doc.text", "terminal", "wand.and.stars"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("快捷指令").font(.system(size: 18, weight: .medium))
            HStack(spacing: 10) {
                TextField("标题（如 翻译成英文）", text: $prompt.title)
                TextField("触发词（不含 /）", text: $prompt.slashCommand).frame(width: 140)
            }
            TextField("副标题（可选，用于欢迎页展示）", text: $prompt.subtitle)
            HStack(spacing: 8) {
                Text("图标").font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(symbols, id: \.self) { sym in
                    Button { prompt.symbol = sym } label: {
                        Image(systemName: sym).font(.system(size: 12))
                            .frame(width: 26, height: 26)
                            .background(prompt.symbol == sym ? state.theme.accent.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("填入输入框的前缀内容").font(.system(size: 11)).foregroundStyle(.secondary)
                TextEditor(text: $prompt.template)
                    .font(.system(size: 12)).frame(height: 96).padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25)))
            }
            Toggle("置顶为欢迎页卡片（最多显示 4 张）", isOn: $prompt.pinnedToWelcome).font(.system(size: 12))
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") {
                    saving = true
                    Task {
                        do { try await state.savePrompt(prompt); dismiss() }
                        catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }.buttonStyle(.borderedProminent).disabled(saving)
            }
        }.padding(24).frame(width: 440).textFieldStyle(.roundedBorder)
    }
}

struct GeneralSettings: View {
    @Bindable var state: AppState
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsHeading("随时可达，不打扰", subtitle: "无需辅助功能权限，不占用 Dock。")
            Toggle("锁定悬浮图标位置", isOn: $state.iconLocked)
            Text("默认距屏幕右边和底边各 12pt；解锁后可拖动，不再避让整个 Dock 区域。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Button("恢复到屏幕右下角") { state.onResetIconPosition?() }
            Divider()
            HStack {
                Text("全局快捷键")
                Spacer()
                Picker("修饰键", selection: $state.shortcutModifiers) {
                    Text("⌥").tag(2048)
                    Text("⌃⌥").tag(6144)
                    Text("⌘⇧").tag(768)
                }.labelsHidden().frame(width: 85)
                Picker("按键", selection: $state.shortcutKey) {
                    Text("Space").tag(49); Text("K").tag(40); Text("J").tag(38); Text("Return").tag(36)
                }.labelsHidden().frame(width: 100)
            }
            if let shortcutError = state.shortcutError { Text(shortcutError).font(.system(size: 11)).foregroundStyle(.red) }
            Text("应用内快捷键：⌘N 新建 · ⌘\\ 侧栏 · ⌘F 搜索 · ⌘M 模型 · ⌘⇧P 固定 · ⌘K 新上下文")
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
            Divider()
            Toggle("登录时启动 CornerTalk", isOn: Binding(get: { loginStatus == .enabled }, set: { setLogin($0) }))
            Text(loginDescription).font(.system(size: 11)).foregroundStyle(.secondary)
            if loginStatus == .requiresApproval {
                Button("打开系统登录项设置") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            Spacer()
            Text("安装至 /Applications/CornerTalk.app 后，可在其他应用选中文本右键「服务 -> 发送到 CornerTalk」。")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineSpacing(4)
        }.padding(28).font(.system(size: 12))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
        }
    }
    private var loginDescription: String {
        switch loginStatus {
        case .enabled: "系统已注册登录项。"
        case .requiresApproval: "需要在系统设置中批准，当前未视为已开启。"
        case .notFound: "系统尚未找到已安装的应用，请先安装签名构建。"
        default: "建议将签名构建安装到 /Applications/CornerTalk.app 后开启。"
        }
    }
    private func setLogin(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            error = "命令行运行不支持可靠的登录项，请使用安装后的 .app。"; return
        }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch { self.error = error.localizedDescription }
        loginStatus = SMAppService.mainApp.status
    }
}

