import AppKit
import SwiftUI

@MainActor final class TalkPanel: NSPanel {
    var acceptsKeyboard = false
    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }
}

struct FloatingIconView: View {
    var state: AppState
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 16).fill(state.theme.iconBackground)
            CornerMark(color: state.theme.iconAccent, size: 34).opacity(0.88)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if state.isGenerating {
                Circle().fill(state.theme.iconAccent).frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(state.theme.iconBackground, lineWidth: 2)).padding(3)
            }
        }
        .frame(width: 48, height: 48)
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(state.theme.iconAccent.opacity(0.24)))
        .scaleEffect(hovering && !reduceMotion ? 1.035 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore).accessibilityLabel("CornerTalk，打开或收起聊天")
        .accessibilityAddTraits(.isButton).accessibilityAction { action() }
    }
}

@MainActor final class IconHostingView: NSHostingView<FloatingIconView> {
    var locked: () -> Bool = { true }
    var clicked: (() -> Void)?
    var moved: (() -> Void)?
    private var startMouse = NSPoint.zero
    private var startOrigin = NSPoint.zero
    private var dragged = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard !locked(), let window else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - startMouse.x, dy = mouse.y - startMouse.y
        guard abs(dx) + abs(dy) > 4 || dragged else { return }
        dragged = true
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen ?? NSScreen.main
        guard let screen else { return }
        let origin = WindowPlacement.clamp(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy),
                                           size: window.frame.size,
                                           to: WindowPlacement.iconBounds(screenFrame: screen.frame, visibleFrame: screen.visibleFrame))
        window.setFrameOrigin(origin)
    }
    override func mouseUp(with event: NSEvent) { if dragged { moved?() } else { clicked?() } }
}

/// 透明圆角无边框窗口的 8 方向缩放覆盖层：四条直边与四个圆角弧带均支持拖拽，对角可同时改变宽高。
@MainActor final class ChatResizeOverlayView: NSView {
    private var trackingArea: NSTrackingArea?
    private var hoveredEdges: ResizeEdges = []
    private var isDragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let window, window.sheets.isEmpty, NSApp.modalWindow == nil else { return nil }
        let local = convert(point, from: superview)
        return WindowPlacement.resizeEdges(at: local, in: bounds.size).isEmpty ? nil : self
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(at: event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
        guard !isDragging, let window, window.sheets.isEmpty, NSApp.modalWindow == nil else {
            super.cursorUpdate(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        let edges = WindowPlacement.resizeEdges(at: local, in: bounds.size)
        if !edges.isEmpty {
            hoveredEdges = edges
            Self.cursor(for: edges).set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard !isDragging, !hoveredEdges.isEmpty else { return }
        hoveredEdges = []
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, window.sheets.isEmpty, NSApp.modalWindow == nil else { return }
        let local = convert(event.locationInWindow, from: nil)
        let edges = WindowPlacement.resizeEdges(at: local, in: bounds.size)
        guard !edges.isEmpty else { return }
        let startMouse = NSEvent.mouseLocation
        let startFrame = window.frame
        let minSize = window.minSize
        let maxSize = window.maxSize
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(origin: .zero, size: maxSize)
        isDragging = true
        Self.cursor(for: edges).push()
        defer {
            isDragging = false
            NSCursor.pop()
            updateHoverCursor(at: window.mouseLocationOutsideOfEventStream)
        }
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { next, stop in
            guard let next else { stop.pointee = true; return }
            if next.type == .leftMouseUp {
                stop.pointee = true
                return
            }
            let mouse = NSEvent.mouseLocation
            let delta = NSPoint(x: mouse.x - startMouse.x, y: mouse.y - startMouse.y)
            let frame = WindowPlacement.resizedChatFrame(
                from: startFrame, delta: delta, edges: edges,
                minSize: minSize, maxSize: maxSize, visibleFrame: visibleFrame
            )
            if frame != window.frame {
                window.setFrame(frame, display: true)
            }
        }
    }

    private func updateHoverCursor(at windowPoint: NSPoint) {
        guard !isDragging, let window, window.sheets.isEmpty, NSApp.modalWindow == nil else { return }
        let local = convert(windowPoint, from: nil)
        let edges = WindowPlacement.resizeEdges(at: local, in: bounds.size)
        if !edges.isEmpty {
            hoveredEdges = edges
            Self.cursor(for: edges).set()
        } else if !hoveredEdges.isEmpty {
            hoveredEdges = []
            NSCursor.arrow.set()
        }
    }

    private static func cursor(for edges: ResizeEdges) -> NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch (edges.contains(.left), edges.contains(.right), edges.contains(.top), edges.contains(.bottom)) {
            case (true, _, true, _): position = .topLeft
            case (_, true, true, _): position = .topRight
            case (true, _, _, true): position = .bottomLeft
            case (_, true, _, true): position = .bottomRight
            case (true, _, _, _): position = .left
            case (_, true, _, _): position = .right
            case (_, _, true, _): position = .top
            default: position = .bottom
            }
            return .frameResize(position: position, directions: .all)
        }
        let horizontal = edges.contains(.left) || edges.contains(.right)
        let vertical = edges.contains(.top) || edges.contains(.bottom)
        if horizontal && vertical { return .crosshair }
        return horizontal ? .resizeLeftRight : .resizeUpDown
    }
}

@MainActor final class WindowCoordinator: NSObject, NSWindowDelegate {
    let state: AppState
    let icon: TalkPanel
    let chat: TalkPanel
    private var settings: NSWindow?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var baseChatSize: NSSize
    private var adjustingFrame = false
    private var keychainGuardDepth = 0
    private var suppressOutsideHideUntil: Date = .distantPast

    init(state: AppState) {
        self.state = state
        let defaults = UserDefaults.standard
        let savedW = defaults.object(forKey: "chatBaseWidth") as? Double ?? WindowPlacement.defaultChatSize.width
        let savedH = defaults.object(forKey: "chatBaseHeight") as? Double ?? WindowPlacement.defaultChatSize.height
        self.baseChatSize = WindowPlacement.sanitizedChatSize(NSSize(width: savedW, height: savedH))
        icon = TalkPanel(contentRect: NSRect(x: 0, y: 0, width: 48, height: 48),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        chat = TalkPanel(contentRect: NSRect(origin: .zero, size: baseChatSize),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        for panel in [icon, chat] {
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
            panel.level = .floating; panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
            panel.isReleasedWhenClosed = false
        }
        chat.acceptsKeyboard = true
        chat.acceptsMouseMovedEvents = true
        chat.delegate = self
        let hosting = IconHostingView(rootView: FloatingIconView(state: state) { [weak self] in self?.toggle() })
        hosting.locked = { [weak state] in state?.iconLocked ?? true }
        hosting.clicked = { [weak self] in self?.toggle() }
        hosting.moved = { [weak self] in self?.savePosition(); self?.positionChat() }
        icon.contentView = hosting
        let chatContainer = NSView(frame: NSRect(origin: .zero, size: baseChatSize))
        let chatHosting = NSHostingView(rootView: ChatView(state: state))
        chatHosting.frame = chatContainer.bounds
        chatHosting.autoresizingMask = [.width, .height]
        let resizeOverlay = ChatResizeOverlayView(frame: chatContainer.bounds)
        resizeOverlay.autoresizingMask = [.width, .height]
        chatContainer.addSubview(chatHosting)
        chatContainer.addSubview(resizeOverlay)
        chat.contentView = chatContainer
        state.onHide = { [weak self] in self?.hide() }
        state.onOpenSettings = { [weak self] in self?.openSettings() }
        state.onResetIconPosition = { [weak self] in self?.resetIconPosition() }
        state.onThemeChange = { [weak self] in self?.applyThemeAppearance() }
        state.onBeginKeychainAccess = { [weak self] in self?.beginKeychainAccess() ?? {} }
        applyThemeAppearance()
        restorePosition()
        icon.orderFrontRegardless()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideIfOutside() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            let isKey = event.type == .keyDown
            let isEscape = isKey && event.keyCode == 53
            let number = event.windowNumber
            let modifiers = isKey ? event.modifierFlags.intersection(.deviceIndependentFlagsMask) : []
            let keyChar = isKey ? event.charactersIgnoringModifiers?.lowercased() : nil
            let discard = MainActor.assumeIsolated {
                guard let self else { return false }
                if isKey && number == self.chat.windowNumber && NSApp.modalWindow == nil && self.chat.sheets.isEmpty {
                    if isEscape {
                        if (self.chat.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
                        if self.state.slashMenuOpen { self.state.slashMenuOpen = false; return true }
                        self.hide(); return true
                    }
                    if modifiers == .command, let keyChar {
                        switch keyChar {
                        case "n": Task { await self.state.newConversation() }; return true
                        case "\\": self.state.sidebarVisible.toggle(); return true
                        case "f":
                            self.state.sidebarVisible = true
                            self.state.searchFocusRequest += 1
                            return true
                        case "m": self.state.modelMenuRequest += 1; return true
                        case "k": Task { await self.state.insertContextDivider() }; return true
                        default: break
                        }
                    } else if modifiers == [.command, .shift], keyChar == "p" {
                        self.state.isPinned.toggle(); return true
                    }
                }
                if !isKey && !self.state.isPinned && number != self.chat.windowNumber && number != self.icon.windowNumber
                    && NSApp.modalWindow == nil && self.chat.sheets.isEmpty { self.hide() }
                return false
            }
            return discard ? nil : event
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restorePosition(); self?.positionChat() }
            }
        observeSidebar()
    }

    func toggle() { if chat.isVisible { hide() } else { show() } }
    func show() {
        positionChat()
        NSApp.activate(ignoringOtherApps: true)
        chat.makeKeyAndOrderFront(nil)
        state.focusRequest += 1
    }
    func hide() {
        guard chat.isVisible, NSApp.modalWindow == nil, chat.sheets.isEmpty else { return }
        chat.orderOut(nil)
        Task { await state.flushDraft() }
    }
    private func hideIfOutside() {
        guard !state.isPinned, keychainGuardDepth == 0, Date() >= suppressOutsideHideUntil else { return }
        let point = NSEvent.mouseLocation
        if !chat.frame.contains(point) && !icon.frame.contains(point) { hide() }
    }

    /// 钥匙串系统授权框关闭后，macOS 会把焦点切回上一个常规应用；这里在确认弹过框时把可见窗口拉回前台。
    private func beginKeychainAccess() -> () -> Void {
        let chatWasVisible = chat.isVisible
        let wasActive = NSApp.isActive
        let start = ContinuousClock.now
        keychainGuardDepth += 1
        return { [weak self] in
            guard let self else { return }
            self.keychainGuardDepth = max(0, self.keychainGuardDepth - 1)
            let elapsed = start.duration(to: .now)
            let likelyPrompted = elapsed >= .milliseconds(150) || (wasActive && !NSApp.isActive)
            guard likelyPrompted else { return }
            self.suppressOutsideHideUntil = Date().addingTimeInterval(0.3)
            Task { @MainActor [weak self] in
                self?.restoreForegroundWindow(preferChat: chatWasVisible)
                try? await Task.sleep(for: .milliseconds(150))
                self?.restoreForegroundWindow(preferChat: chatWasVisible, onlyIfInactive: true)
            }
        }
    }

    private func restoreForegroundWindow(preferChat: Bool, onlyIfInactive: Bool = false) {
        if onlyIfInactive && NSApp.isActive { return }
        if let settings, settings.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            settings.makeKeyAndOrderFront(nil)
        } else if preferChat, chat.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            chat.makeKeyAndOrderFront(nil)
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard !adjustingFrame, chat.isVisible else { return }
        let current = chat.frame.size
        let includesSidebar = state.sidebarVisible && current.width > 500
        let rawBaseW = includesSidebar ? current.width - WindowPlacement.sidebarWidth : current.width
        baseChatSize = WindowPlacement.sanitizedChatSize(NSSize(width: rawBaseW, height: current.height))
        let defaults = UserDefaults.standard
        defaults.set(baseChatSize.width, forKey: "chatBaseWidth")
        defaults.set(baseChatSize.height, forKey: "chatBaseHeight")
    }

    func openSettings() {
        if settings == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "CornerTalk · 设置"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(state: state))
            window.center()
            settings = window
        }
        applyThemeAppearance()
        hide()
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    private func applyThemeAppearance() {
        for window in [icon, chat, settings].compactMap({ $0 }) {
            window.appearance = state.theme.appearance
            // SwiftUI 不再设置外观偏好；宿主只继承窗口，避免深色残留。
            window.contentView?.appearance = nil
            window.contentView?.needsDisplay = true
        }
    }

    func positionChat() {
        guard let screen = icon.screen ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        let target = WindowPlacement.chatFrame(iconFrame: icon.frame, visibleFrame: frame,
                                               baseSize: baseChatSize, sidebarVisible: state.sidebarVisible)
        let minWidth = state.sidebarVisible && frame.width >= WindowPlacement.minBaseChatSize.width + WindowPlacement.sidebarWidth
            ? WindowPlacement.minBaseChatSize.width + WindowPlacement.sidebarWidth
            : WindowPlacement.minBaseChatSize.width
        adjustingFrame = true
        defer { adjustingFrame = false }
        chat.minSize = NSSize(width: min(minWidth, frame.width), height: min(WindowPlacement.minBaseChatSize.height, frame.height))
        chat.maxSize = frame.size
        chat.setFrame(target, display: true)
    }

    func restorePosition() {
        let saved = UserDefaults.standard.string(forKey: "screenID")
        guard let screen = NSScreen.screens.first(where: { screenID($0) == saved }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let defaults = UserDefaults.standard
        // 新键采用物理屏幕坐标；旧版基于可用区域的偏移不再恢复。
        let right = defaults.object(forKey: "iconRightFromScreen") as? Double ?? WindowPlacement.defaultIconInset
        let bottom = defaults.object(forKey: "iconBottomFromScreen") as? Double ?? WindowPlacement.defaultIconInset
        let bounds = WindowPlacement.iconBounds(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
        icon.setFrameOrigin(WindowPlacement.iconOrigin(right: right, bottom: bottom, size: icon.frame.size, frame: bounds))
    }
    func savePosition() {
        guard let screen = icon.screen else { return }
        let defaults = UserDefaults.standard
        defaults.set(screenID(screen), forKey: "screenID")
        defaults.set(screen.frame.maxX - icon.frame.maxX, forKey: "iconRightFromScreen")
        defaults.set(icon.frame.minY - screen.frame.minY, forKey: "iconBottomFromScreen")
    }
    private func resetIconPosition() {
        let defaults = UserDefaults.standard
        defaults.set(WindowPlacement.defaultIconInset, forKey: "iconRightFromScreen")
        defaults.set(WindowPlacement.defaultIconInset, forKey: "iconBottomFromScreen")
        if let screen = icon.screen ?? NSScreen.main { defaults.set(screenID(screen), forKey: "screenID") }
        restorePosition()
        positionChat()
    }

    private func screenID(_ screen: NSScreen) -> String {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? screen.localizedName
    }
    private func observeSidebar() {
        withObservationTracking { _ = state.sidebarVisible } onChange: { [weak self] in
            Task { @MainActor in self?.positionChat(); self?.observeSidebar() }
        }
    }
    func cleanup() {
        state.onThemeChange = nil
        state.onBeginKeychainAccess = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }
}
