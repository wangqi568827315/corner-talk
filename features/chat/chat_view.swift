import SwiftUI
import MarkdownUI
import AppKit

struct ChatView: View {
    @Bindable var state: AppState
    @State private var pendingModel: ModelRecord?
    @State private var showModelPopover = false
    @State private var bottomVisible = true
    @State private var previewAttachment: MessageAttachment?
    @State private var editingMessage: MessageRecord?

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if state.sidebarVisible && geometry.size.width > 500 {
                    ConversationSidebar(state: state)
                    Divider().opacity(0.5)
                }
                VStack(spacing: 0) {
                    header
                    modelBar
                    if state.isLoading || state.isSwitchingConversation {
                        Spacer(); ProgressView().controlSize(.small); Spacer()
                    } else if state.messages.isEmpty {
                        ScrollView { welcome.padding(.top, 28).padding(.bottom, 20) }
                    } else { transcript }
                    if let notice = state.notice {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                            Text(notice).frame(maxWidth: .infinity, alignment: .leading)
                            Button { state.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(10)
                        .background(state.theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 18).padding(.bottom, 8)
                    }
                    ComposerView(state: state)
                    HStack(spacing: 5) {
                        Circle().fill(state.theme.accent.opacity(0.65)).frame(width: 4, height: 4)
                        Text(state.isGenerating ? "\(state.isCurrentGenerating ? "当前对话" : "另一段对话")正在回答 · 收起后仍会继续"
                             : (state.isPinned ? "已图钉固定 · 点击外部不会收起" : "你的桌面一角，随时有回应"))
                    }.font(.system(size: 9)).foregroundStyle(.tertiary).padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .leading) {
                if state.sidebarVisible && geometry.size.width <= 500 {
                    HStack(spacing: 0) {
                        ConversationSidebar(state: state).background(state.theme.background)
                        Color.black.opacity(0.12).onTapGesture { state.sidebarVisible = false }
                    }
                }
            }
        }
        .background {
            ZStack(alignment: .topTrailing) {
                VisualEffect()
                state.theme.background
                Circle().fill(state.theme.accent.opacity(0.07)).frame(width: 220, height: 220)
                    .blur(radius: 45).offset(x: 80, y: -110)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.18)))
        .tint(state.theme.ink)
        .onChange(of: state.modelMenuRequest) { _, _ in
            if !state.isCurrentGenerating { showModelPopover = true }
        }
        .alert("切换到\(pendingModel?.name ?? "新模型")", isPresented: Binding(get: { pendingModel != nil }, set: { if !$0 { pendingModel = nil } })) {
            Button("继续已有上下文") { switchPending(newSession: false) }
            Button("新建对话") { switchPending(newSession: true) }
            Button("取消", role: .cancel) { pendingModel = nil }
        } message: { Text("继续会把最近的完整对话发送给新的模型；新建不会携带已有消息。") }
        .sheet(item: $previewAttachment) { item in
            AttachmentPreviewSheet(store: state.attachmentStore, attachment: item)
        }
        .sheet(item: $editingMessage) { msg in
            EditMessageSheet(message: msg, hasFollowingMessages: state.messages.last?.turnID != msg.turnID) { updated in
                state.editAndResend(userMessage: msg, newContent: updated)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            CornerMark(color: state.theme.accent, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("CornerTalk").font(.system(size: 14, weight: .semibold, design: .rounded))
                Text("DESKTOP COMPANION").font(.system(size: 7, weight: .medium, design: .monospaced)).foregroundStyle(.tertiary)
            }
            Spacer()
            Button { state.isPinned.toggle() } label: {
                Image(systemName: state.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(state.isPinned ? state.theme.ink : .secondary)
                    .frame(width: 28, height: 28)
                    .background(state.isPinned ? state.theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).help(state.isPinned ? "取消固定（⌘⇧P）" : "图钉固定窗口（⌘⇧P）")
            QuietIconButton(symbol: "sidebar.left", help: "会话手记（⌘\\）") { state.sidebarVisible.toggle() }
            QuietIconButton(symbol: "plus", help: "新建对话（⌘N）") { Task { await state.newConversation() } }
            Menu {
                Button("导出为 Markdown…") { state.exportMarkdownToFile() }.disabled(state.messages.isEmpty)
                Button("复制整段为 Markdown") { state.copyMarkdown() }.disabled(state.messages.isEmpty)
                Divider()
                Button("开启新上下文（⌘K）") { Task { await state.insertContextDivider() } }
                    .disabled(state.isCurrentGenerating || state.messages.isEmpty)
            } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary).frame(width: 28, height: 28)
            }.menuStyle(.borderlessButton).fixedSize().help("导出与上下文")
            QuietIconButton(symbol: "slider.horizontal.3", help: "设置（⌘,）") { state.openSettings() }
            QuietIconButton(symbol: "minus", help: "收起（Esc）") { state.onHide?() }
        }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
    }

    private var modelBar: some View {
        HStack {
            Button { showModelPopover.toggle() } label: {
                HStack(spacing: 6) {
                    Circle().fill(state.theme.accent).frame(width: 5, height: 5)
                    Text(state.selectedModel?.name ?? "选择模型").font(.system(size: 11, weight: .medium))
                    if state.selectedModel?.supportsVision == true {
                        Image(systemName: "eye").font(.system(size: 8)).foregroundStyle(.tertiary)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
            }
            .buttonStyle(.plain).disabled(state.isCurrentGenerating)
            .help("切换模型（⌘M）")
            .popover(isPresented: $showModelPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(state.enabledModels) { model in
                        Button {
                            showModelPopover = false
                            if model.id != state.selectedModel?.id {
                                if state.messages.isEmpty { Task { await state.switchModel(model.id, newSession: false) } }
                                else { pendingModel = model }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(model.name).font(.system(size: 12))
                                Spacer()
                                if model.supportsVision {
                                    Image(systemName: "eye").font(.system(size: 9)).foregroundStyle(.tertiary)
                                }
                                if model.id == state.selectedModel?.id {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(state.theme.ink)
                                }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Divider().padding(.vertical, 2)
                    Button {
                        showModelPopover = false
                        state.openSettings(tab: "models")
                    } label: {
                        Text("管理模型…").font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                    }.buttonStyle(.plain)
                }.padding(8).frame(minWidth: 210)
            }
            Spacer()
            Text(state.messages.isEmpty ? "一段新的开始" : state.selectedConversation?.title ?? "")
                .font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 20).padding(.vertical, 9)
        .background(state.theme.accent.opacity(0.035))
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("A LITTLE SPACE FOR BIG IDEAS")
                .font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(1.2).foregroundStyle(state.theme.ink)
            Text("让想法，\n有个落脚的地方。")
                .font(.system(size: 29 * min(state.textScale, 1.15)))
                .lineSpacing(5).foregroundStyle(.primary)
            Text("整理思绪，解开难题，或者只是聊聊。\n我在这里，陪你把下一步想清楚。")
                .font(.system(size: 12 * state.textScale)).lineSpacing(5).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                ForEach(state.welcomePrompts) { item in
                    suggestion(item.symbol, title: item.title, subtitle: item.subtitle,
                               command: "/\(item.slashCommand)", prompt: item.template)
                }
            }.padding(.top, 2)
            HStack(spacing: 14) {
                Button("自定义快捷指令 →") { state.openSettings(tab: "prompts") }
                    .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.tertiary)
                if state.providers.isEmpty || state.selectedModel == nil {
                    Button("先配置你的模型 →") { state.openSettings(tab: "providers") }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(state.theme.ink)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 26)
    }

    private func suggestion(_ symbol: String, title: String, subtitle: String, command: String, prompt: String) -> some View {
        Button { state.setDraft(prompt); state.focusRequest += 1 } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(state.theme.ink)
                    .frame(width: 32, height: 32).background(state.theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 12, weight: .medium))
                        Text(command).font(.system(size: 9, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                Image(systemName: "arrow.up.left").font(.system(size: 9)).foregroundStyle(.tertiary)
            }.padding(11).background(state.theme.card.opacity(0.7), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(state.theme.accent.opacity(0.06)))
        }.buttonStyle(.plain)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(state.messages) { message in
                        MessageView(
                            message: message,
                            state: state,
                            onPreviewAttachment: { previewAttachment = $0 },
                            onEditUserMessage: { editingMessage = $0 }
                        ).id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        .onAppear { bottomVisible = true }.onDisappear { bottomVisible = false }
                }.padding(20)
            }
            .onChange(of: state.messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: state.messages.last?.content) { _, _ in if bottomVisible { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: state.messages.last?.reasoning) { _, _ in if bottomVisible { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: state.messages.last?.sources.count) { _, _ in if bottomVisible { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: state.liveSearchStatus) { _, _ in if bottomVisible { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: state.selectedID) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private func switchPending(newSession: Bool) {
        guard let id = pendingModel?.id else { return }
        pendingModel = nil
        Task { await state.switchModel(id, newSession: newSession) }
    }
}

struct MessageView: View {
    let message: MessageRecord
    var state: AppState
    var onPreviewAttachment: (MessageAttachment) -> Void
    var onEditUserMessage: (MessageRecord) -> Void
    @State private var hovering = false
    @State private var reasoningExpanded: Bool?
    @State private var sourcesExpanded = false

    private var isReasoningOpen: Bool {
        if let reasoningExpanded { return reasoningExpanded }
        return message.status == .generating && message.content.isEmpty
    }

    private var activeSearchStatus: String? {
        guard message.status == .generating, state.isCurrentGenerating else { return nil }
        return state.liveSearchStatus
    }

    var body: some View {
        if message.role == .divider {
            dividerRow
        } else {
            messageBlock
                .onHover { hovering = $0 }
        }
    }

    private var dividerRow: some View {
        HStack(spacing: 8) {
            Rectangle().fill(state.theme.accent.opacity(0.22)).frame(height: 1)
            Text("已开启新上下文").font(.system(size: 9)).foregroundStyle(.tertiary)
            if !state.isCurrentGenerating {
                Button("移除") { Task { await state.deleteMessage(message.id) } }
                    .buttonStyle(.plain).font(.system(size: 9)).foregroundStyle(state.theme.ink)
            }
            Rectangle().fill(state.theme.accent.opacity(0.22)).frame(height: 1)
        }
        .padding(.vertical, 4)
    }

    private var messageBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if message.role == .assistant { CornerMark(color: state.theme.accent, size: 18) }
                Text(message.role == .user ? "你" : "CornerTalk")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if message.role == .assistant {
                    Text(message.actualModel).font(.system(size: 8, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            if message.role == .user {
                VStack(alignment: .leading, spacing: 8) {
                    if !message.attachments.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(message.attachments) { item in
                                Button { onPreviewAttachment(item) } label: {
                                    if let img = state.attachmentStore.image(for: item) {
                                        Image(nsImage: img).resizable().scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    } else {
                                        RoundedRectangle(cornerRadius: 8).fill(state.theme.card)
                                            .frame(width: 72, height: 72)
                                            .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if !message.content.isEmpty {
                        Text(message.content).font(.system(size: 13 * state.textScale)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(12)
                .background(state.theme.accent.opacity(0.075), in: RoundedRectangle(cornerRadius: 13))
                HStack(spacing: 12) {
                    CopyFeedbackButton(title: "复制", content: message.content)
                        .disabled(message.content.isEmpty)
                    if !state.isGenerating {
                        Button("编辑重发") { onEditUserMessage(message) }.buttonStyle(.plain)
                        Button("删除本轮") { Task { await state.deleteTurn(message.turnID) } }.buttonStyle(.plain)
                    }
                    Spacer()
                }
                .font(.system(size: 9)).foregroundStyle(state.theme.ink)
                .opacity(hovering ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: hovering)
            } else {
                if let searchStatus = activeSearchStatus {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(state.theme.ink)
                        Text(searchStatus).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(state.theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                }
                if !message.sources.isEmpty || !message.searchQueries.isEmpty { sourcesCard }
                if !message.reasoning.isEmpty { reasoningCard }
                if message.content.isEmpty && message.reasoning.isEmpty && activeSearchStatus == nil && message.status == .generating {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("正在想一想…").font(.system(size: 12)).foregroundStyle(.tertiary)
                    }
                } else if !message.content.isEmpty {
                    Markdown(message.content)
                        .markdownImageProvider(.asset)
                        .markdownTextStyle { FontSize(13 * state.textScale) }
                        .textSelection(.enabled)
                        .markdownBlockStyle(\.codeBlock) { configuration in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(configuration.language ?? "代码").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                                    Spacer()
                                    CopyFeedbackButton(title: "复制代码", content: configuration.content)
                                        .font(.system(size: 10))
                                }
                                ScrollView(.horizontal) { configuration.label.fixedSize(horizontal: true, vertical: false) }
                            }.padding(12).background(state.theme.card, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .environment(\.openURL, OpenURLAction { url in
                            guard ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
                            NSWorkspace.shared.open(url); return .handled
                        })
                }
                HStack(spacing: 10) {
                    if message.status == .generating {
                        Text(activeSearchStatus != nil
                             ? "正在联网搜索…"
                             : (message.content.isEmpty && !message.reasoning.isEmpty ? "正在深度思考…" : "正在回答…"))
                            .foregroundStyle(state.theme.ink)
                    } else {
                        CopyFeedbackButton(title: "复制回答", content: message.content)
                            .disabled(message.content.isEmpty)
                        if message.id == state.messages.last?.id {
                            Button(message.status == .complete ? "重新生成" : "重试") { state.send(retrying: message) }
                                .buttonStyle(.plain).disabled(state.isGenerating)
                        }
                        if !state.isGenerating {
                            Button("删除") { Task { await state.deleteTurn(message.turnID) } }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        if message.status != .complete {
                            Text(message.status.title).foregroundStyle(.secondary)
                        } else {
                            Text(message.totalTokens.map { "\($0) tokens" } ?? "用量未知").foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                }.font(.system(size: 9)).foregroundStyle(state.theme.ink)
                if let error = message.error { Text(error).font(.system(size: 11)).foregroundStyle(.secondary) }
                if message.finishReason == "length" {
                    Text("已达到服务商输出上限，回答被截断。").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourcesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { sourcesExpanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: sourcesExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                        Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(state.theme.ink)
                        Text(message.sources.isEmpty
                             ? "已联网搜索 · 未找到相关网页"
                             : "联网参考 · \(message.sources.count) 个来源")
                            .font(.system(size: 10, weight: .medium))
                    }.foregroundStyle(.secondary)
                }.buttonStyle(.plain)
                Spacer()
                if !message.searchQueries.isEmpty {
                    Text("\(message.searchQueries.count) 次检索")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            if sourcesExpanded {
                if !message.searchQueries.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.searchQueries, id: \.self) { query in
                                HStack(spacing: 4) {
                                    Image(systemName: "magnifyingglass").font(.system(size: 8))
                                    Text(query).font(.system(size: 9.5)).lineLimit(1)
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(state.theme.accent.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(message.sources.enumerated()), id: \.element.id) { index, source in
                        Button {
                            if let url = URL(string: source.url),
                               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(state.theme.ink)
                                    .frame(width: 16, height: 16)
                                    .background(state.theme.accent.opacity(0.12), in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(source.domain)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                    if !source.snippet.isEmpty {
                                        Text(source.snippet)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 2)
                            }
                            .padding(8)
                            .background(state.theme.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .background(state.theme.card.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(state.theme.accent.opacity(0.12)))
    }

    private var reasoningCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { reasoningExpanded = !isReasoningOpen } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isReasoningOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                        Image(systemName: "brain").font(.system(size: 10))
                        Text(message.status == .generating && message.content.isEmpty ? "正在深度思考…" : "深度思考过程")
                            .font(.system(size: 10, weight: .medium))
                    }.foregroundStyle(.secondary)
                }.buttonStyle(.plain)
                Spacer()
                if isReasoningOpen {
                    CopyFeedbackButton(title: "复制思考", content: message.reasoning)
                        .font(.system(size: 9)).foregroundStyle(state.theme.ink)
                }
            }
            if isReasoningOpen {
                Text(message.reasoning)
                    .font(.system(size: 11.5 * state.textScale))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(state.theme.card.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(state.theme.accent.opacity(0.12)))
    }
}

struct CopyFeedbackButton: View {
    let title: String
    let content: String
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(copied ? "已复制" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(content, forType: .string)
            copied = true
            resetTask?.cancel()
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copied = false }
            }
        }.buttonStyle(.plain)
    }
}

private struct AttachmentPreviewSheet: View {
    let store: AttachmentStore
    let attachment: MessageAttachment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("\(attachment.width) × \(attachment.height)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let image = store.image(for: attachment) {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 680, maxHeight: 520)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Text("无法加载图片文件").foregroundStyle(.secondary).padding(40)
            }
        }.padding(18).frame(minWidth: 360, minHeight: 280)
    }
}

private struct EditMessageSheet: View {
    let message: MessageRecord
    let hasFollowingMessages: Bool
    let onSave: (String) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(message: MessageRecord, hasFollowingMessages: Bool, onSave: @escaping (String) -> Void) {
        self.message = message
        self.hasFollowingMessages = hasFollowingMessages
        self.onSave = onSave
        _text = State(initialValue: message.content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑消息并重发").font(.system(size: 16, weight: .semibold))
            TextEditor(text: $text)
                .font(.system(size: 13))
                .frame(minHeight: 110)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25)))
            if hasFollowingMessages {
                Text("重新发送将删除此轮之后的后续对话，并基于修改后的内容重新生成回答。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存并重发") {
                    onSave(text)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.attachments.isEmpty)
            }
        }.padding(20).frame(width: 400)
    }
}
