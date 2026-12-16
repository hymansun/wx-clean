import AppKit
import ApplicationServices
import Foundation
import MaskCore
import ProbeKit
import QuartzCore

// MARK: - 识别管线（只在采集队列上运行）

struct MaskUpdate: Sendable {
    let seq: Int
    let masks: [MaskRect]
    let listRect: PixelRect?
    let frameWidth: Int
    let frameHeight: Int
    let scale: Double
    let capturedAt: Double
}

final class LivePipeline: @unchecked Sendable {
    let config: MaskConfig
    let ruleNames: [UUID: String]
    let templates: EntryTemplates
    let cache = NameCache(capacity: 512)
    var onMasks: ((MaskUpdate) -> Void)?
    weak var capture: LiveCapture?

    private let startedAt = CACurrentMediaTime()
    private var seq = 0
    private var windowMillis: [Double] = []
    private var allMillis: [Double] = []
    private var windowOCR = 0, windowHits = 0
    private var totalOCR = 0, totalHits = 0, layoutFailures = 0
    private var lastReport = CACurrentMediaTime()
    private var lastCPU = processCPUSeconds()
    private var lastLabels: [String] = []
    private var printedDirty = false

    init(config: MaskConfig, templates: EntryTemplates) {
        self.config = config
        self.templates = templates
        self.ruleNames = Dictionary(uniqueKeysWithValues: config.groupRules.map { ($0.id, $0.name) })
    }

    func process(_ frame: LiveFrame) {
        let t0 = CACurrentMediaTime()
        let gray = frame.image.gray()
        var masks: [MaskRect] = []
        var listRect: PixelRect?
        if let layout = ListLayoutDetector.detect(gray, scale: frame.scale) {
            listRect = layout.listRect
            capture?.roiX = layout.listRect.x..<layout.listRect.maxX
            let rules = ActiveRules(config: config, now: Date())
            var recognitions: [RowRecognition] = []
            for row in layout.rows where row.isRecognizable {
                let bg = frame.image.medianColor(in: layout.backgroundStrip(for: row))
                    ?? RGB(layout.background, layout.background, layout.background)
                let masked = RowFingerprinter.nameImage(frame.image, row: row, background: bg)
                var name: String?
                if let key = NameKey(masked: masked) {
                    if let cached = cache.lookup(key) {
                        name = cached.isEmpty ? nil : cached
                        windowHits += 1
                    } else {
                        name = TextRecognizer.recognizeName(masked)
                        cache.insert(key, name: name ?? "")
                        windowOCR += 1
                    }
                }
                let entry = templates.classify(DHash.compute(RowFingerprinter.avatarImage(gray, row: row)))
                recognitions.append(RowRecognition(row: row, name: name, entry: entry, background: bg))
            }
            masks = MaskPlanner.plan(recognitions, rules: rules)
        } else {
            layoutFailures += 1
            capture?.roiX = nil
        }
        let millis = (CACurrentMediaTime() - t0) * 1000
        windowMillis.append(millis)
        allMillis.append(millis)

        let labels = masks.map(label)
        if labels != lastLabels {
            print("[遮罩] t=\(elapsed(frame.capturedAt)) 共 \(labels.count) 行：\(labels.isEmpty ? "（无）" : labels.joined(separator: "、"))")
            lastLabels = labels
        }
        seq += 1
        onMasks?(MaskUpdate(seq: seq, masks: masks, listRect: listRect, frameWidth: frame.fullWidth,
                            frameHeight: frame.fullHeight, scale: frame.scale, capturedAt: frame.capturedAt))
        reportIfDue()
    }

    func label(_ mask: MaskRect) -> String {
        mask.targets.map { target -> String in
            switch target {
            case .entry(let kind): return kind.displayName
            case .group(let id): return ruleNames[id] ?? "群"
            }
        }.sorted().joined(separator: "/")
    }

    func elapsed(_ t: Double) -> String { String(format: "%.1fs", t - startedAt) }

    func report() {
        let now = CACurrentMediaTime()
        let cpu = processCPUSeconds()
        let cpuPercent = (cpu - lastCPU) / max(0.001, now - lastReport) * 100
        let s = capture?.stats ?? LiveCapture.Stats()
        if !printedDirty, let samples = capture?.dirtySamples, !samples.isEmpty {
            print("[诊断] 前几帧 dirtyRects：" + samples.joined(separator: " | "))
            printedDirty = true
        }
        print("[统计] t=\(elapsed(now)) CPU \(String(format: "%.1f%%", cpuPercent))；采集累计 收到 \(s.received)、非完整 \(s.notComplete)、暂停 \(s.paused)、"
              + "列表无脏区 \(s.listUnchanged)、内容未变 \(s.contentUnchanged)、处理 \(s.delivered)；"
              + "近期处理 \(windowMillis.count) 帧 \(percentiles(windowMillis))，OCR \(windowOCR) 次，缓存命中 \(windowHits)")
        totalOCR += windowOCR
        totalHits += windowHits
        windowMillis.removeAll()
        windowOCR = 0
        windowHits = 0
        lastReport = now
        lastCPU = cpu
    }

    /// 采集队列上的定时报告（内容未变时 process 不会被调用）
    func reportIfDue() {
        if CACurrentMediaTime() - lastReport >= 5 { report() }
    }

    func summary() {
        report()
        print("[汇总] 识别管线：处理 \(allMillis.count) 帧 \(percentiles(allMillis))；OCR \(totalOCR) 次，缓存命中 \(totalHits)，缓存条目 \(cache.count)，布局失败 \(layoutFailures) 帧")
    }
}

/// 本进程累计 CPU 时间（用户态 + 内核态，秒）
func processCPUSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
    let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    return user + system
}

func percentiles(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "—" }
    let s = values.sorted()
    func p(_ q: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * q + 0.5))] }
    return String(format: "p50 %.1f / p95 %.1f / max %.1f ms", p(0.5), p(0.95), s.last ?? 0)
}

// MARK: - 遮罩窗口

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class MaskView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// rects 为视图坐标（左下原点）
    func show(_ rects: [(CGRect, NSColor)], debug: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        for (rect, color) in rects {
            let l = CALayer()
            l.frame = rect
            if debug {
                l.backgroundColor = NSColor.systemRed.withAlphaComponent(0.35).cgColor
                l.borderColor = NSColor.systemRed.cgColor
                l.borderWidth = 1
            } else {
                l.backgroundColor = color.cgColor
            }
            layer?.addSublayer(l)
        }
        CATransaction.commit()
    }
}

// MARK: - 主线程控制：前台、窗口跟随、遮挡避让

@MainActor
final class OverlayController {
    let panel: OverlayPanel
    let maskView = MaskView(frame: .zero)
    let windowID: CGWindowID
    let debug: Bool
    var onResizeBegin: (() -> Void)?
    var onResizeEnd: ((CGSize) -> Void)?

    private var resizing = false
    private var lastSizeChange = 0.0
    private var pendingResizeEnd: Double?
    private var resizeMillis: [Double] = []
    private var resizes = 0
    private var latest: MaskUpdate?
    private var shownSeq = -1
    private var shownSize = CGSize.zero
    private var bounds = CGRect.null
    private var active: Bool
    private var occluded = false
    private var pendingActivation: Double?
    private var hideMillis: [Double] = []
    private var showMillis: [Double] = []
    private var activations = 0, deactivations = 0, immediateShows = 0
    private var axEvents: [String: Int] = [:]
    private var moves = 0

    init(windowID: CGWindowID, debug: Bool, active: Bool) {
        self.windowID = windowID
        self.debug = debug
        self.active = active
        panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = maskView
    }

    /// 30 Hz：跟踪窗口位置与尺寸、检测遮挡
    func tick() {
        guard let b = WeChatLocator.bounds(of: windowID) else {
            bounds = .null
            render()
            return
        }
        let now = CACurrentMediaTime()
        if !bounds.isNull {
            if b.size != bounds.size {
                if !resizing {
                    resizing = true
                    resizes += 1
                    pendingResizeEnd = nil
                    print("[窗口] 开始改变尺寸，撤罩并暂停识别")
                    onResizeBegin?()
                }
                lastSizeChange = now
            } else if b.origin != bounds.origin {
                moves += 1
            }
        }
        bounds = b
        if resizing, now - lastSizeChange > 0.25 {
            resizing = false
            pendingResizeEnd = now
            print("[窗口] 尺寸稳定在 \(Int(b.width))×\(Int(b.height))，重配采集")
            onResizeEnd?(b.size)
        }
        let area = listRectGlobal() ?? b
        let found = WeChatLocator.occluders(above: windowID, intersecting: area, excludingPID: getpid(),
                                            maxLayer: Int(NSWindow.Level.floating.rawValue))
        let nowOccluded = !found.isEmpty
        if nowOccluded != occluded {
            if nowOccluded {
                let desc = found.map { "pid=\($0.ownerPID) layer=\($0.layer) \(fmt($0.bounds))" }.joined(separator: "；")
                print("[遮挡] 有 \(found.count) 个窗口压在会话列表上，撤罩：\(desc)")
            } else {
                print("[遮挡] 解除")
            }
            occluded = nowOccluded
        }
        render()
    }

    func apply(_ update: MaskUpdate) {
        latest = update
        if let t = pendingActivation, update.capturedAt >= t {
            let millis = (CACurrentMediaTime() - t) * 1000
            showMillis.append(millis)
            print(String(format: "[前台] 激活后首个新帧就位 %.1f ms", millis))
            pendingActivation = nil
        }
        if let t = pendingResizeEnd, !bounds.isNull, sizeMatches(update) {
            let millis = (CACurrentMediaTime() - t) * 1000
            resizeMillis.append(millis)
            print(String(format: "[窗口] 尺寸稳定后遮罩恢复 %.1f ms", millis))
            pendingResizeEnd = nil
        }
        render()
    }

    func setActive(_ isActive: Bool, at t: Double) {
        guard isActive != active else { return }
        active = isActive
        if isActive {
            activations += 1
            pendingActivation = t
            render()
            if panel.isVisible { immediateShows += 1 }
        } else {
            deactivations += 1
            render()
            hideMillis.append((CACurrentMediaTime() - t) * 1000)
        }
    }

    func axEvent(_ name: String) {
        axEvents[name, default: 0] += 1
        tick()
    }

    private func listRectGlobal() -> CGRect? {
        guard let u = latest, let lr = u.listRect, !bounds.isNull else { return nil }
        let s = u.scale
        return CGRect(x: bounds.minX + Double(lr.x) / s, y: bounds.minY + Double(lr.y) / s,
                      width: Double(lr.width) / s, height: Double(lr.height) / s)
    }

    private func sizeMatches(_ u: MaskUpdate) -> Bool {
        abs(u.frameWidth - Int((bounds.width * u.scale).rounded())) <= 2
            && abs(u.frameHeight - Int((bounds.height * u.scale).rounded())) <= 2
    }

    private func render() {
        guard active, !occluded, !resizing, !bounds.isNull, let u = latest, sizeMatches(u) else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if u.seq != shownSeq || bounds.size != shownSize {
            let h = bounds.height, s = u.scale
            let rects = u.masks.map { m -> (CGRect, NSColor) in
                let r = CGRect(x: Double(m.rect.x) / s, y: h - Double(m.rect.maxY) / s,
                               width: Double(m.rect.width) / s, height: Double(m.rect.height) / s)
                let c = NSColor(srgbRed: Double(m.color.r) / 255, green: Double(m.color.g) / 255, blue: Double(m.color.b) / 255, alpha: 1)
                return (r, c)
            }
            maskView.show(rects, debug: debug)
            shownSeq = u.seq
            shownSize = bounds.size
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func summary() {
        print("[汇总] 前台切换：激活 \(activations) 次（其中沿用后台结果立即显示 \(immediateShows) 次），失去前台 \(deactivations) 次")
        print("[汇总] 失去前台通知→撤罩：\(percentiles(hideMillis))")
        print("[汇总] 激活通知→首个新帧就位：\(percentiles(showMillis))")
        print("[汇总] 改变尺寸 \(resizes) 次，尺寸稳定→遮罩恢复：\(percentiles(resizeMillis))")
        print("[汇总] 窗口移动检测 \(moves) 次；AX 通知：\(axEvents.isEmpty ? "无" : axEvents.map { "\($0.key)×\($0.value)" }.sorted().joined(separator: " "))")
    }
}

// MARK: - 辅助功能窗口通知（V8）

@MainActor
enum AXWatcher {
    static var observer: AXObserver?

    static func attach(pid: pid_t, controller: OverlayController) -> String {
        guard Permissions.accessibilityTrusted else { return "辅助功能未授权，跳过 AX 验证" }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let target = Unmanaged<OverlayController>.fromOpaque(refcon).takeUnretainedValue()
            let name = notification as String
            MainActor.assumeIsolated { target.axEvent(name) }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let obs = created else { return "AXObserverCreate 失败" }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(controller).toOpaque()
        let names = [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXFocusedWindowChangedNotification]
        let results = names.map { n in "\(n)=\(AXObserverAddNotification(obs, app, n as CFString, refcon).rawValue)" }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        return "AX 已订阅（0 为成功）：" + results.joined(separator: " ")
    }
}

// MARK: - 命令

/// live [--group 群名]... [--no-official] [--no-service] [--duration 秒] [--fps 15] [--debug] [--ax]
@MainActor
enum LiveCommand {
    static var retained: [AnyObject] = []
    static var tokens: [NSObjectProtocol] = []
    static var finished = false

    static func run() {
        guard Permissions.screenRecordingGranted else { fail("未获得屏幕录制权限") }
        let inst = selectInstance()
        guard let win = WeChatLocator.mainWindow(pid: inst.pid) else { fail("没有找到在屏的微信主窗口") }
        let groups = values(of: "--group")
        let duration = Analysis.double("--duration", 60)
        let fps = Analysis.int("--fps", 15)
        let debug = has("--debug")
        var entries: Set<EntryKind> = [.officialAccounts, .serviceAccounts]
        if has("--no-official") { entries.remove(.officialAccounts) }
        if has("--no-service") { entries.remove(.serviceAccounts) }
        let config = MaskConfig(blockedEntries: entries, groupRules: groups.map { GroupRule(name: $0) })
        let templates = loadTemplates()

        print("微信 pid=\(inst.pid) 版本 \(inst.version ?? "?")（门控：\(VersionGate.default.status(for: inst.version).rawValue)） 主窗口 id=\(win.windowID) \(fmt(win.bounds))")
        print("规则：入口 \(entries.map(\.displayName).sorted().joined(separator: "、"))；群 \(groups.isEmpty ? "（无）" : groups.joined(separator: "、"))；模板 公众号 \(templates.officialAccounts.count) / 服务号 \(templates.serviceAccounts.count)")
        print("运行 \(Int(duration)) 秒，\(fps) fps，\(debug ? "调试模式（半透明红色）" : "正式模式（背景色）")")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let pid = inst.pid
        let controller = OverlayController(windowID: win.windowID, debug: debug,
                                           active: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
        let pipeline = LivePipeline(config: config, templates: templates)
        let capture = LiveCapture(cropWidthPoints: 640) { frame in pipeline.process(frame) }
        pipeline.capture = capture
        pipeline.onMasks = { update in
            DispatchQueue.main.async { MainActor.assumeIsolated { controller.apply(update) } }
        }
        capture.onStop = { error in print("[采集] 已停止：\(error)") }
        controller.onResizeBegin = { capture.setPaused(true) }
        controller.onResizeEnd = { size in
            Task {
                await capture.resize(to: size)
                capture.setPaused(false)
            }
        }
        retained = [controller, pipeline, capture]

        // 预热在采集队列上进行，不阻塞主线程；预热完成前到达的帧会被排队或丢弃
        let launchedAt = CACurrentMediaTime()
        capture.queue.async {
            let warm = TextRecognizer.warmUp()
            print(String(format: "[初始化] OCR 预热 %.1f ms（启动后 %.1f s 可用）", warm, CACurrentMediaTime() - launchedAt))
        }

        let nc = NSWorkspace.shared.notificationCenter
        tokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let t = CACurrentMediaTime()
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isWeChat = app?.processIdentifier == pid
            MainActor.assumeIsolated { controller.setActive(isWeChat, at: t) }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) { note in
            let t = CACurrentMediaTime()
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier == pid { MainActor.assumeIsolated { controller.setActive(false, at: t) } }
        })
        tokens.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier == pid {
                print("[前台] 微信已退出")
                MainActor.assumeIsolated { finish(pipeline: pipeline, capture: capture, controller: controller) }
            }
        })

        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in MainActor.assumeIsolated { controller.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        retained.append(timer)
        // 内容未变时管线不会被调用，统计由定时器驱动
        let reportTimer = Timer(timeInterval: 1, repeats: true) { _ in capture.queue.async { pipeline.reportIfDue() } }
        RunLoop.main.add(reportTimer, forMode: .common)
        retained.append(reportTimer)

        if has("--ax") { print(AXWatcher.attach(pid: pid, controller: controller)) }

        Task {
            do {
                try await capture.start(windowID: win.windowID, fps: fps)
                print("[采集] 已开始")
            } catch {
                print("[采集] 启动失败：\(error)")
                finish(pipeline: pipeline, capture: capture, controller: controller, code: 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            MainActor.assumeIsolated { finish(pipeline: pipeline, capture: capture, controller: controller) }
        }
        app.run()
    }

    static func finish(pipeline: LivePipeline, capture: LiveCapture, controller: OverlayController, code: Int32 = 0) {
        guard !finished else { return }
        finished = true
        controller.panel.orderOut(nil)
        capture.queue.sync { pipeline.summary() }
        controller.summary()
        exit(code)
    }

    static func loadTemplates() -> EntryTemplates {
        guard let url = Bundle.main.url(forResource: "entry-templates-4.1.13", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let t = try? JSONDecoder().decode(EntryTemplates.self, from: data)
        else {
            print("提示：未找到入口图标模板，入口不会被判定（仅群规则生效）")
            return .empty
        }
        return t
    }
}
