import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var state: AppState
    @State private var editorHeight: CGFloat = 44
    @State private var slashSelection = 0
    @State private var dismissedSlashDraft: String?
    @State private var dropTargeted = false

    private var slashMatches: [PromptTemplate] {
        guard state.draft.hasPrefix("/"), !state.draft.contains("\n"),
              dismissedSlashDraft != state.draft else { return [] }
        let query = String(state.draft.dropFirst()).trimmingCharacters(in: .whitespaces)
        if query.isEmpty { return state.prompts }
        return state.prompts.filter {
            $0.slashCommand.localizedCaseInsensitiveContains(query)
                || $0.title.localizedCaseInsensitiveContains(query)
        }
    }

    private var showSlashMenu: Bool { !slashMatches.isEmpty }
    private var canSend: Bool {
        !state.isGenerating && !state.isLoading && !state.isSwitchingConversation
            && (!state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.draftAttachments.isEmpty)
    }

    var body: some View {
        VStack(spacing: 6) {
            if showSlashMenu { slashMenu }
            VStack(spacing: 6) {
                if !state.draftAttachments.isEmpty { attachmentStrip }
                if state.webSearchEnabled && state.webSearchNeedsKey {
                    HStack(spacing: 6) {
                        Image(systemName: "globe").font(.system(size: 10))
                        Text("未配置搜索 Key，且当前模型未开启自带联网")
                            .font(.system(size: 10))
                        Spacer()
                        Button("配引擎") { state.openSettings(tab: "search") }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                        Text("·").font(.system(size: 10)).foregroundStyle(.orange.opacity(0.6))
                        Button("模型设置") { state.openSettings(tab: "models") }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
                ZStack(alignment: .topLeading) {
                    if state.draft.isEmpty {
                        Text("把想法留在这里…  输入 / 呼出快捷指令")
                            .font(.system(size: 13 * state.textScale))
                            .foregroundStyle(.tertiary).padding(.leading, 5).padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                    ComposerEditor(
                        text: Binding(get: { state.draft }, set: { state.setDraft($0) }),
                        dynamicHeight: $editorHeight,
                        focusRequest: state.focusRequest,
                        fontSize: 13 * state.textScale,
                        onSend: {
                            if showSlashMenu { applySelectedSlash() }
                            else if canSend { state.send() }
                        },
                        onEscape: {
                            if showSlashMenu { dismissedSlashDraft = state.draft; state.slashMenuOpen = false }
                            else { state.onHide?() }
                        },
                        onMoveUp: {
                            guard showSlashMenu else { return false }
                            slashSelection = max(0, slashSelection - 1)
                            return true
                        },
                        onMoveDown: {
                            guard showSlashMenu else { return false }
                            slashSelection = min(slashMatches.count - 1, slashSelection + 1)
                            return true
                        },
                        onTab: {
                            guard showSlashMenu else { return false }
                            applySelectedSlash()
                            return true
                        },
                        onPasteImage: { state.addAttachment(image: $0) },
                        onPasteFileURL: { state.addAttachment(fileURL: $0) }
                    )
                    .frame(height: editorHeight)
                }
                toolbar
            }
            .padding(10)
            .background(state.theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(dropTargeted ? state.theme.accent : state.theme.accent.opacity(0.16),
                              lineWidth: dropTargeted ? 1.5 : 1))
            .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
                handleDrop(providers)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 10)
        .onChange(of: state.draft) { _, newValue in
            if dismissedSlashDraft != nil && dismissedSlashDraft != newValue { dismissedSlashDraft = nil }
            slashSelection = 0
            state.slashMenuOpen = showSlashMenu
        }
        .onChange(of: state.slashMenuOpen) { _, open in
            if !open && showSlashMenu { dismissedSlashDraft = state.draft }
        }
    }

    private var slashMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(slashMatches.prefix(6).enumerated()), id: \.element.id) { index, item in
                Button { applySlash(item) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.symbol).font(.system(size: 11)).foregroundStyle(state.theme.ink)
                            .frame(width: 18)
                        Text("/\(item.slashCommand)").font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(state.theme.ink)
                        Text(item.title).font(.system(size: 11)).lineLimit(1)
                        Spacer()
                        if !item.subtitle.isEmpty {
                            Text(item.subtitle).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(index == slashSelection ? state.theme.accent.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(state.theme.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(state.theme.accent.opacity(0.18)))
    }

    private var attachmentStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(state.draftAttachments) { item in
                        ZStack(alignment: .topTrailing) {
                            if let nsImage = state.attachmentStore.image(for: item) {
                                Image(nsImage: nsImage).resizable().scaledToFill()
                                    .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                RoundedRectangle(cornerRadius: 8).fill(state.theme.accent.opacity(0.1))
                                    .frame(width: 48, height: 48)
                                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                            }
                            Button { state.removeDraftAttachment(item.id) } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                                    .foregroundStyle(.white, .black.opacity(0.65))
                            }.buttonStyle(.plain).offset(x: 4, y: -4)
                        }.padding(.top, 4).padding(.trailing, 4)
                    }
                }
            }
            if state.selectedModel?.supportsVision != true {
                Text("当前模型未开启图片输入，发送前请在设置中开启 Vision 或移除图片。")
                    .font(.system(size: 9)).foregroundStyle(.orange)
            }
        }
    }

    private var toolbar: some View {
        let usage = state.contextUsage
        return HStack(spacing: 6) {
            toolButton("photo", help: "添加图片（也可直接 ⌘V 粘贴或拖入）") { pickImages() }
                .disabled(state.isCurrentGenerating || state.draftAttachments.count >= AttachmentStore.maxAttachmentsPerMessage)
            toolButton("doc.on.clipboard", help: "一键带入剪贴板内容") { state.pasteClipboardIntoDraft() }
                .disabled(state.isCurrentGenerating)
            if state.selectedModel?.supportsThinking == true {
                Button { Task { await state.toggleThinking() } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "brain").font(.system(size: 10))
                        Text("思考").font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(state.thinkingEnabled ? state.theme.ink : .secondary)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(state.thinkingEnabled ? state.theme.accent.opacity(0.16) : .clear,
                                in: Capsule())
                    .overlay(Capsule().strokeBorder(state.theme.accent.opacity(state.thinkingEnabled ? 0.35 : 0.14)))
                }
                .buttonStyle(.plain).disabled(state.isCurrentGenerating)
                .help(state.thinkingEnabled ? "深度思考已开启（点击关闭）" : "开启深度思考模式")
            }
            Button { Task { await state.toggleWebSearch() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe").font(.system(size: 10))
                    Text("联网").font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(state.webSearchEnabled ? state.theme.ink : .secondary)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(state.webSearchEnabled ? state.theme.accent.opacity(0.16) : .clear,
                            in: Capsule())
                .overlay(Capsule().strokeBorder(state.theme.accent.opacity(state.webSearchEnabled ? 0.35 : 0.14)))
            }
            .buttonStyle(.plain).disabled(state.isCurrentGenerating)
            .help(state.webSearchEnabled
                  ? "联网已开启 · \(state.webSearchStatusSummary)（点击关闭）"
                  : "开启联网搜索（当前通道：\(state.webSearchStatusSummary)）")
            toolButton("scissors", help: "开启新上下文（⌘K）") { Task { await state.insertContextDivider() } }
                .disabled(state.isCurrentGenerating || state.messages.isEmpty)
            Spacer()
            if usage.turns > 0 || usage.characters > 400 {
                Text("\(usage.turns)/\(usage.maxTurns) 轮 · \(Int((usage.ratio * 100).rounded()))%")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(usage.exceedsLimit ? Color.red : Color.secondary.opacity(0.75))
                    .help("当前有效上下文：\(usage.turns) 轮，约 \(usage.characters) / \(usage.maxCharacters) 字符")
            } else {
                Text("↵ 发送 · ⇧↵ 换行").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            if state.isCurrentGenerating {
                Button { state.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 12))
                        .frame(width: 28, height: 28)
                }.buttonStyle(.plain).background(state.theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                    .help("停止回答").accessibilityLabel("停止回答")
            } else {
                Button { state.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(state.theme.onAccent).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).background(state.theme.accent, in: RoundedRectangle(cornerRadius: 9))
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.45)
                .help("发送消息").accessibilityLabel("发送消息")
            }
        }
    }

    private func toolButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24).contentShape(RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private func applySelectedSlash() {
        let list = Array(slashMatches.prefix(6))
        guard !list.isEmpty else { return }
        let idx = min(max(0, slashSelection), list.count - 1)
        applySlash(list[idx])
    }

    private func applySlash(_ prompt: PromptTemplate) {
        dismissedSlashDraft = nil
        state.slashMenuOpen = false
        state.setDraft(prompt.template)
        state.focusRequest += 1
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { state.addAttachment(fileURL: url) }
        state.focusRequest += 1
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else if let direct = item as? URL { url = direct }
                    else { url = nil }
                    guard let url, let type = UTType(filenameExtension: url.pathExtension),
                          type.conforms(to: .image) else { return }
                    Task { @MainActor in state.addAttachment(fileURL: url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let image = NSImage(data: data) else { return }
                    Task { @MainActor in state.addAttachment(image: image) }
                }
            }
        }
        return accepted
    }
}

struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var dynamicHeight: CGFloat
    var focusRequest: Int
    var fontSize: Double
    var onSend: () -> Void
    var onEscape: () -> Void
    var onMoveUp: () -> Bool
    var onMoveDown: () -> Bool
    var onTab: () -> Bool
    var onPasteImage: (NSImage) -> Void
    var onPasteFileURL: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = SendingTextView()
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.textContainerInset = NSSize(width: 0, height: 7)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        bind(editor)
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? SendingTextView else { return }
        if editor.string != text {
            editor.string = text
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        editor.font = NSFont.systemFont(ofSize: fontSize)
        bind(editor)
        context.coordinator.recalculateHeight(editor)
        if context.coordinator.lastFocus != focusRequest {
            context.coordinator.lastFocus = focusRequest
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.window?.isVisible == true else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
    }

    private func bind(_ editor: SendingTextView) {
        editor.onSend = onSend
        editor.onEscape = onEscape
        editor.onMoveUp = onMoveUp
        editor.onMoveDown = onMoveDown
        editor.onTab = onTab
        editor.onPasteImage = onPasteImage
        editor.onPasteFileURL = onPasteFileURL
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        var lastFocus = -1
        init(_ parent: ComposerEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            recalculateHeight(view)
        }
        func recalculateHeight(_ view: NSTextView) {
            guard let manager = view.layoutManager, let container = view.textContainer else { return }
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container).height + view.textContainerInset.height * 2 + 4
            let target = min(160, max(44, ceil(used)))
            if abs(parent.dynamicHeight - target) > 1 {
                DispatchQueue.main.async { [weak self] in self?.parent.dynamicHeight = target }
            }
        }
    }
}

@MainActor final class SendingTextView: NSTextView {
    var onSend: (() -> Void)?
    var onEscape: (() -> Void)?
    var onMoveUp: (() -> Bool)?
    var onMoveDown: (() -> Bool)?
    var onTab: (() -> Bool)?
    var onPasteImage: ((NSImage) -> Void)?
    var onPasteFileURL: ((URL) -> Void)?

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let image = NSImage(pasteboard: board) {
            onPasteImage?(image)
            return
        }
        if let urls = board.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let images = urls.filter { url in
                guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
                return type.conforms(to: .image)
            }
            if !images.isEmpty {
                for url in images { onPasteFileURL?(url) }
                return
            }
        }
        super.paste(sender)
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            switch event.keyCode {
            case 36 where !event.modifierFlags.contains(.shift):
                onSend?(); return
            case 53:
                onEscape?(); return
            case 126 where onMoveUp?() == true:
                return
            case 125 where onMoveDown?() == true:
                return
            case 48 where onTab?() == true:
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}
