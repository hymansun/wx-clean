import AppKit
import MaskCore
import OSLog
import ProbeKit
import QuartzCore

/// 决定何时运行遮罩会话：权限、微信进程与版本、窗口、总开关与暂停。
@MainActor
final class Supervisor {
    enum Status: Equatable {
        case needsPermission
        case off
        case paused(until: Date)
        case waitingForWeChat
        case waitingForWindow
        case unverified(version: String)
        case starting
        case background
        case listNotFound
        case running(count: Int)
        case failed(String)
    }

    private(set) var settings: AppSettings
    private(set) var session: MaskSession?
    private(set) var status: Status = .waitingForWeChat
    var onChange: (() -> Void)?

    private let store: SettingsStore
    private let templates = MaskEngine.bundledTemplates()
    private let logger = Logger(subsystem: "com.slhmac.wxclean", category: "session")
    private var pid: pid_t?
    private var retryAfter = 0.0
    private var lastFailure: String?
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []

    init(settings: AppSettings, store: SettingsStore) {
        self.settings = settings
        self.store = store
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        tokens = [
            workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let activated = app?.processIdentifier
                MainActor.assumeIsolated { self?.applicationActivated(activated) }
            },
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restart() }
            },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restart() }
            },
        ]
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    /// 保存成功后才生效，保证界面与磁盘一致
    func apply(_ next: AppSettings) throws {
        try store.save(next)
        settings = next
        session?.update(config: next.config)
        session?.setMasksInBackground(next.masksInBackground)
        tick()
    }

    func restart() {
        endSession()
        retryAfter = 0
        lastFailure = nil
        tick()
    }

    func shutdown() {
        timer?.invalidate()
        endSession()
    }

    private func applicationActivated(_ activated: pid_t?) {
        session?.setActive(activated != nil && activated == pid)
        tick()
    }

    func tick() {
        let next = evaluate()
        if next != status {
            status = next
            onChange?()
        }
    }

    private func evaluate() -> Status {
        guard Permissions.screenRecordingGranted else { return ended(.needsPermission) }
        guard settings.config.focusEnabled else { return ended(.off) }
        if let until = settings.config.globalPausedUntil, until > Date() { return ended(.paused(until: until)) }

        let instances = WeChatLocator.instances()
        guard let app = instances.first(where: { $0.pid == pid && session != nil && !instances.contains(where: \.isActive) })
                ?? instances.first(where: \.isActive) ?? instances.first else { return ended(.waitingForWeChat) }
        if app.pid != pid {
            endSession()
            pid = app.pid
        }
        let version = app.version ?? "未知"
        guard VersionGate.default.status(for: app.version) == .verified || settings.trialVersions.contains(version) else {
            return ended(.unverified(version: version))
        }

        let now = CACurrentMediaTime()
        if let current = session, case .failed(let message) = current.state {
            logger.error("采集停止：\(message, privacy: .public)")
            lastFailure = message
            endSession()
            retryAfter = now + 3
        }
        let candidates = WeChatLocator.mainWindowCandidates(pid: app.pid)
        if let current = session, let better = replacement(for: current, in: candidates, now: now) {
            endSession()
            begin(better, active: app.isActive)
        } else if session == nil {
            guard let window = candidates.first else { return .waitingForWindow }
            guard now >= retryAfter else { return .failed(lastFailure ?? "采集中断") }
            begin(window, active: app.isActive)
        }
        guard let session else { return .waitingForWindow }
        // 激活通知偶有遗漏时由轮询纠正
        session.setActive(NSWorkspace.shared.frontmostApplication?.processIdentifier == app.pid)
        switch session.state {
        case .starting: return .starting
        case .failed(let message): return .failed(message)
        case .listNotFound: return app.isActive || settings.masksInBackground ? .listNotFound : .background
        case .running:
            lastFailure = nil
            return app.isActive || settings.masksInBackground ? .running(count: session.maskCount) : .background
        }
    }

    /// 当前窗口已不在屏，或持续认不出会话列表时，换到另一个候选窗口
    private func replacement(for current: MaskSession, in candidates: [WindowInfo], now: Double) -> WindowInfo? {
        let others = candidates.filter { $0.windowID != current.windowID }
        guard let index = candidates.firstIndex(where: { $0.windowID == current.windowID }) else {
            return WeChatLocator.bounds(of: current.windowID) == nil ? others.first : nil
        }
        guard current.state == .listNotFound, now - current.stateChangedAt > 4, !others.isEmpty else { return nil }
        return candidates[(index + 1) % candidates.count]
    }

    private func begin(_ window: WindowInfo, active: Bool) {
        let next = MaskSession(windowID: window.windowID, config: settings.config, templates: templates, active: active,
                               masksInBackground: settings.masksInBackground)
        next.onStateChange = { [weak self] in self?.tick() }
        session = next
        let logger = logger
        next.start(log: { logger.info("\($0, privacy: .public)") })
        logger.info("开始采集")
    }

    private func endSession() {
        session?.onStateChange = nil
        session?.stop()
        session = nil
    }

    private func ended(_ status: Status) -> Status {
        endSession()
        return status
    }
}
