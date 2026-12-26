import AppKit
import MaskCore
import ProbeKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var supervisor: Supervisor?
    private var statusItem: NSStatusItem?
    private var editor: GroupListWindow?
    private var promptedVersions: Set<String> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.mainMenu = Self.editMenu()
        let store = SettingsStore(url: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.slhmac.wxclean/config.json"))
        guard let settings = loadSettings(store) else {
            NSApplication.shared.terminate(nil)
            return
        }
        let supervisor = Supervisor(settings: settings, store: store)
        self.supervisor = supervisor
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        supervisor.onChange = { [weak self] in self?.statusChanged() }
        supervisor.start()
        statusChanged()
        if !Permissions.screenRecordingGranted { requestPermission() }
    }

    func applicationWillTerminate(_ notification: Notification) { supervisor?.shutdown() }

    private func loadSettings(_ store: SettingsStore) -> AppSettings? {
        do {
            switch try store.load() {
            case .loaded(let settings): return settings
            case .missing: return AppSettings()
            case .damaged(let backup):
                let reset = ask("设置文件无法读取", "原文件已备份为 \(backup.lastPathComponent)。可以用默认设置继续，屏蔽名单需要重新填写。",
                                confirm: "用默认设置继续", cancel: "退出")
                return reset ? AppSettings() : nil
            }
        } catch {
            show("无法读取设置", error.localizedDescription)
            return nil
        }
    }

    // MARK: 状态

    private func statusChanged() {
        guard let supervisor else { return }
        let symbol: String
        switch supervisor.status {
        case .running, .background, .starting: symbol = "eye.slash.fill"
        case .off, .paused: symbol = "eye"
        case .needsPermission, .failed, .listNotFound, .unverified: symbol = "exclamationmark.triangle"
        case .waitingForWeChat, .waitingForWindow: symbol = "eye.slash"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "微信专注助手")
        image?.isTemplate = true
        statusItem?.button?.image = image
        statusItem?.button?.toolTip = "微信专注助手：" + statusText(supervisor.status)
        if case .unverified(let version) = supervisor.status, promptedVersions.insert(version).inserted {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.offerTrial() } }
        }
    }

    private func statusText(_ status: Supervisor.Status) -> String {
        switch status {
        case .needsPermission: return "需要屏幕录制权限"
        case .off: return "已关闭"
        case .paused(let until): return "已暂停，还剩 \(max(1, Int((until.timeIntervalSinceNow / 60).rounded(.up)))) 分钟"
        case .waitingForWeChat: return "等待微信启动"
        case .waitingForWindow: return "等待微信主窗口"
        case .unverified(let version): return "微信 \(version) 尚未验证，未启用"
        case .starting: return "正在启动"
        case .background: return "微信在后台，切到微信后遮挡"
        case .listNotFound: return "当前页面没有识别到会话列表"
        case .running(let count): return count == 0 ? "运行中，当前没有要遮挡的行" : "运行中，正在遮挡 \(count) 行"
        case .failed(let message): return "采集中断，正在重试（\(message)）"
        }
    }

    // MARK: 菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let supervisor else { return }
        supervisor.tick()
        let config = supervisor.settings.config
        add(menu, statusText(supervisor.status), enabled: false)
        switch supervisor.status {
        case .needsPermission:
            add(menu, "打开屏幕录制设置…") { [weak self] in self?.openPermissionSettings() }
            add(menu, "已授权，重新打开应用") { [weak self] in self?.relaunch() }
        case .unverified:
            add(menu, "在此版本上试用…") { [weak self] in self?.offerTrial() }
        case .failed, .listNotFound:
            add(menu, "重新检测微信窗口") { supervisor.restart() }
        default: break
        }
        menu.addItem(.separator())
        add(menu, "启用遮挡", on: config.focusEnabled) { [weak self] in
            self?.change { $0.focusEnabled.toggle(); $0.globalPausedUntil = nil }
        }
        add(menu, "微信不在前台时也遮挡", on: supervisor.settings.masksInBackground) { [weak self] in
            guard let self, var next = self.supervisor?.settings else { return }
            next.masksInBackground.toggle()
            _ = self.save(next)
        }
        if let until = config.globalPausedUntil, until > Date() {
            add(menu, "立即恢复") { [weak self] in self?.change { $0.globalPausedUntil = nil } }
        } else {
            for minutes in [5, 30] {
                add(menu, "暂停 \(minutes) 分钟", enabled: config.focusEnabled) { [weak self] in
                    self?.change { $0.globalPausedUntil = Date().addingTimeInterval(Double(minutes) * 60) }
                }
            }
        }
        menu.addItem(.separator())
        for kind in EntryKind.allCases {
            add(menu, "遮挡「\(kind.displayName)」", on: config.blockedEntries.contains(kind)) { [weak self] in
                self?.change { $0.blockedEntries.formSymmetricDifference([kind]) }
            }
        }
        menu.addItem(.separator())
        addGroupItems(menu, config: config, visible: supervisor.session?.visibleNames ?? [])
        menu.addItem(.separator())
        let login = SMAppService.mainApp.status
        add(menu, login == .requiresApproval ? "登录时启动（需在系统设置中允许）" : "登录时启动", on: login == .enabled) { [weak self] in self?.toggleLogin() }
        add(menu, "退出") { NSApplication.shared.terminate(nil) }
    }

    private func addGroupItems(_ menu: NSMenu, config: MaskConfig, visible: [String]) {
        let groups = NSMenu()
        groups.autoenablesItems = false
        for rule in config.groupRules {
            add(groups, rule.name, on: rule.enabled) { [weak self] in
                self?.change { c in c.groupRules = c.groupRules.map { r in
                    var next = r
                    if r.id == rule.id { next.enabled.toggle() }
                    return next
                } }
            }
        }
        if config.groupRules.isEmpty { add(groups, "名单为空", enabled: false) }
        menu.addItem(submenu("已屏蔽的群（\(config.groupRules.filter(\.enabled).count)）", groups))

        let known = Set(config.groupRules.map(\.matchKey))
        let candidates = NSMenu()
        candidates.autoenablesItems = false
        for name in visible where !known.contains(NameNormalizer.matchKey(name)) {
            add(candidates, name) { [weak self] in
                guard let self, let config = self.supervisor?.settings.config else { return }
                self.replace(config.addingGroup(name))
            }
        }
        if candidates.items.isEmpty { add(candidates, "没有可添加的会话，请先打开微信聊天列表", enabled: false) }
        menu.addItem(submenu("从当前列表添加", candidates))
        add(menu, "编辑屏蔽名单…") { [weak self] in self?.editGroups() }
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func add(_ menu: NSMenu, _ title: String, on: Bool = false, enabled: Bool = true, action: (() -> Void)? = nil) {
        let item = NSMenuItem(title: title, action: action == nil ? nil : #selector(runAction(_:)), keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        item.isEnabled = enabled
        item.representedObject = action.map(MenuAction.init)
        menu.addItem(item)
    }

    @objc private func runAction(_ sender: NSMenuItem) { (sender.representedObject as? MenuAction)?.run() }

    // MARK: 修改设置

    private func change(_ edit: (inout MaskConfig) -> Void) {
        guard var config = supervisor?.settings.config else { return }
        edit(&config)
        replace(config)
    }

    @discardableResult
    private func replace(_ config: MaskConfig) -> Bool {
        guard let supervisor else { return false }
        var next = supervisor.settings
        next.config = config
        return save(next)
    }

    private func save(_ settings: AppSettings) -> Bool {
        do {
            try supervisor?.apply(settings)
            statusChanged()
            return true
        } catch {
            show("设置没有保存", error.localizedDescription)
            return false
        }
    }

    private func editGroups() {
        guard let supervisor else { return }
        if let editor, editor.isVisible {
            editor.show()
            return
        }
        let window = GroupListWindow(text: supervisor.settings.config.groupListText) { [weak self] text in
            guard let self, let config = self.supervisor?.settings.config else { return false }
            return self.replace(config.replacingGroups(fromText: text))
        }
        editor = window
        window.show()
    }

    private func offerTrial() {
        guard let supervisor, case .unverified(let version) = supervisor.status else { return }
        guard ask("在微信 \(version) 上试用？", "这个微信版本还没有完成全部验证，可能漏遮或遮错行。遮罩只盖在画面上，不会修改微信。", confirm: "试用", cancel: "暂不") else { return }
        var next = supervisor.settings
        next.trialVersions.insert(version)
        _ = save(next)
    }

    private func toggleLogin() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled: try SMAppService.mainApp.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try SMAppService.mainApp.register()
            }
        } catch {
            show("无法更改登录时启动", error.localizedDescription)
        }
    }

    // MARK: 权限

    private func requestPermission() {
        guard ask("需要屏幕录制权限", "应用要读取微信窗口画面，才能找到需要遮挡的行。画面只在内存中处理，不保存、不联网。\n\n在系统设置里打开「微信专注助手」后，从菜单栏图标选择「已授权，重新打开应用」。",
                  confirm: "去授权", cancel: "稍后") else { return }
        if !Permissions.requestScreenRecording() { openPermissionSettings() }
    }

    private func openPermissionSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    private func relaunch() {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: options) { _, error in
            let message = error?.localizedDescription
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let message { self.show("无法重新打开", message) } else { NSApplication.shared.terminate(nil) }
                }
            }
        }
    }

    // MARK: 提示

    private func ask(_ title: String, _ text: String, confirm: String, cancel: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: cancel)
        NSApplication.shared.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// 菜单栏应用没有主菜单，需要提供“编辑”菜单，名单窗口里的 ⌘C/⌘V 才能用
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(NSMenuItem())
        let item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        return main
    }
}

@MainActor
private final class MenuAction {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}
