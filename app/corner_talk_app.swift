import AppKit

@main
struct CornerTalkApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    private var windows: WindowCoordinator?
    private var statusItem: NSStatusItem?
    private let hotKey = HotKeyManager()
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditingMenu()
        windows = WindowCoordinator(state: state)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "quote.bubble", accessibilityDescription: "CornerTalk")
        item.button?.toolTip = "CornerTalk"
        let menu = NSMenu()
        menu.addItem(menuItem("打开 CornerTalk", action: #selector(openChat)))
        menu.addItem(menuItem("新建对话", action: #selector(newChat)))
        menu.addItem(.separator())
        menu.addItem(menuItem("设置…", action: #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(menuItem("退出 CornerTalk", action: #selector(quit), key: "q"))
        item.menu = menu
        statusItem = item
        hotKey.onPress = { [weak self] in self?.windows?.toggle() }
        state.onShortcutChange = { [weak self] in self?.registerShortcut() }
        registerShortcut()
        NSApp.servicesProvider = self
        Task { await state.load() }
    }

    @objc func sendSelectionToCornerTalk(_ pboard: NSPasteboard, userData: String?,
                                         error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let text = pboard.string(forType: .string)
            ?? (pboard.readObjects(forClasses: [NSString.self])?.first as? String)
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        state.receiveServiceText(text)
        windows?.show()
    }

    private func registerShortcut() {
        let result = hotKey.register(key: state.shortcutKey, modifiers: state.shortcutModifiers)
        state.shortcutError = result == noErr ? nil : "快捷键注册失败（\(result)），可能已被其他应用占用。请更换组合。"
        if result != noErr { state.notice = state.shortcutError }
    }
    private func menuItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }
    private func installEditingMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(menuItem("设置…", action: #selector(openSettings), key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("退出 CornerTalk", action: #selector(quit), key: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"),
                                     ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key))
        }
        editItem.submenu = edit; main.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }
    @objc private func openChat() { windows?.show() }
    @objc private func newChat() { Task { await state.newConversation(); windows?.show() } }
    @objc private func openSettings() { windows?.openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        Task {
            await state.shutdown()
            windows?.cleanup(); hotKey.cleanup()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
