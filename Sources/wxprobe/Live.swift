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
    private var printedRows = false
    private var avatars = AvatarMemory()
    private var savedEmpty = 0
    private var consecutiveFailures = 0, savedFailures = 0
    private var lastCallbackSeconds = 0.0
    var tickMeter: TickMeter?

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
        let analysis = ListLayoutDetector.analyze(gray, scale: frame.scale)
        if case .success(let layout) = analysis {
            consecutiveFailures = 0
            listRect = layout.listRect
            capture?.roiX = layout.listRect.x..<layout.listRect.maxX
            let rules = ActiveRules(config: config, now: Date())
            var recognitions: [RowRecognition] = []
            for row in layout.rows where row.visible.height > 0 {
                let bg = frame.image.medianColor(in: layout.backgroundStrip(for: row))
                    ?? RGB(layout.background, layout.background, layout.background)
                guard row.isTitleVisible else {
                    recognitions.append(RowRecognition(row: row, name: nil, entry: nil, background: bg,
                                                       remembered: avatars.match(image: frame.image, row: row)))
                    continue
                }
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
                // 头像被裁时图标模板不可用：先用记住的头像判断入口，没有记录时暂按名称判定，头像完整露出后再校验
                let entry = row.isRecognizable
                    ? templates.classify(DHash.compute(RowFingerprinter.avatarImage(gray, row: row)))
                    : avatars.match(image: frame.image, row: row).compactMap { target -> EntryKind? in
                        if case .entry(let kind) = target { return kind }
                        return nil
                    }.first ?? EntryKind.allCases.first { kind in
                        name.map(NameNormalizer.matchKey) == NameNormalizer.matchKey(kind.displayName)
                    }
                if row.isRecognizable, let name {
                    avatars.remember(rules.match(name: name, entryIcon: entry), image: frame.image, row: row)
                }
                recognitions.append(RowRecognition(row: row, name: name, entry: entry, background: bg))
            }
            masks = MaskPlanner.plan(recognitions, rules: rules)
            if !printedRows {
                printedRows = true
                let names = recognitions.map { r in (r.name ?? "？") + (r.entry.map { "[\($0.displayName)入口]" } ?? "") }
                print("[识别] 首帧 \(layout.rows.count) 行（可识别 \(recognitions.count)）：" + names.joined(separator: "、"))
            }
        } else {
            layoutFailures += 1
            consecutiveFailures += 1
            capture?.roiX = nil
            if case .failure(let reason) = analysis { reportFailedFrame(gray, frame: frame, reason: reason) }
            // 偶发失败沿用上一次遮罩，连续失败才撤罩，避免拖动窗口时闪烁
            if consecutiveFailures < 4 {
                let millis = (CACurrentMediaTime() - t0) * 1000
                windowMillis.append(millis)
                allMillis.append(millis)
                reportIfDue()
                return
            }
        }
        let millis = (CACurrentMediaTime() - t0) * 1000
        windowMillis.append(millis)
        allMillis.append(millis)

        let labels = masks.map(label)
        if labels.isEmpty, !lastLabels.isEmpty, listRect != nil, savedEmpty < 5, let cg = ImageFiles.cgImage(from: gray) {
            savedEmpty += 1
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("wxprobe-empty-\(savedEmpty).png")
            do {
                try ImageFiles.writePNG(cg, to: url)
                print("[诊断] 遮罩变为 0 行，已保存画面 → \(url.path)")
            } catch {
                print("[诊断] 保存画面出错：\(error)")
            }
        }
        if labels != lastLabels {
            print("[遮罩] t=\(elapsed(frame.capturedAt)) 共 \(labels.count) 行：\(labels.isEmpty ? "（无）" : labels.joined(separator: "、"))")
            lastLabels = labels
        }
        seq += 1
        onMasks?(MaskUpdate(seq: seq, masks: masks, listRect: listRect, frameWidth: frame.fullWidth,
                            frameHeight: frame.fullHeight, scale: frame.scale, capturedAt: frame.capturedAt))
        reportIfDue()
    }

    /// 记录布局失败，并保存前 3 帧灰度图供离线分析
    private func reportFailedFrame(_ gray: GrayImage, frame: LiveFrame, reason: ListLayoutDetector.Failure) {
        print("[布局] t=\(elapsed(frame.capturedAt)) 识别失败（累计 \(layoutFailures) 帧，连续 \(consecutiveFailures)），帧 \(frame.fullWidth)×\(frame.fullHeight)px：\(reason)")
        guard savedFailures < 3, let cg = ImageFiles.cgImage(from: gray) else { return }
        savedFailures += 1
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wxprobe-layout-fail-\(savedFailures).png")
        do {
            try ImageFiles.writePNG(cg, to: url)
            print("[布局] 已保存失败帧 → \(url.path)")
        } catch {
            print("[布局] 保存失败帧出错：\(error)")
        }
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
        let span = max(0.001, now - lastReport)
        let ticks = tickMeter?.drain() ?? (seconds: 0, count: 0)
        print(String(format: "[耗时] 每秒：采集回调 %.1f ms，识别 %.1f ms，窗口轮询 %.1f ms（%.0f 次/秒）；当前采集 %d fps",
                     (s.callbackSeconds - lastCallbackSeconds) / span * 1000, windowMillis.reduce(0, +) / span,
                     ticks.seconds / span * 1000, Double(ticks.count) / span, capture?.frameRate ?? 0))
        lastCallbackSeconds = s.callbackSeconds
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
    return String(format: "%d 次 p50 %.1f / p95 %.1f / max %.1f ms", s.count, p(0.5), p(0.95), s.last ?? 0)
}

/// 主线程窗口轮询的耗时累计，供采集队列上的报告读取
final class TickMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 0.0
    private var count = 0

    func add(_ value: Double) {
        lock.lock()
        seconds += value
        count += 1
        lock.unlock()
    }

    /// 取出并清零
    func drain() -> (seconds: Double, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let result = (seconds: seconds, count: count)
        seconds = 0
        count = 0
        return result
    }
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
    private var tickCounter = 0
    private var lastMotion = 0.0
    private var lastActivation = -1.0
    private var lastOcclusionCheck = -1.0
    private var occlusionDirty = true
    var onActiveChange: ((Bool) -> Void)?
    let meter = TickMeter()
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

    /// 定时器 30 Hz 触发，按状态降频：
    /// 微信在前台且按着鼠标、0.5 s 内窗口动过或正在改尺寸 → 30 Hz；在前台但静止 → 10 Hz；
    /// 不在前台 → 3 Hz（遮罩本来就隐藏，只需跟上窗口尺寸）
    func timerFired() {
        tickCounter += 1
        let now = CACurrentMediaTime()
        let divisor: Int
        if !active {
            divisor = 10
        } else if resizing || NSEvent.pressedMouseButtons != 0 || now - lastMotion < 0.5 {
            divisor = 1
        } else {
            divisor = 3
        }
        if tickCounter % divisor == 0 { tick() }
    }

    /// 跟踪窗口位置与尺寸、检测遮挡（只做一次窗口列表查询）
    func tick() {
        let t0 = CACurrentMediaTime()
        defer { meter.add(CACurrentMediaTime() - t0) }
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
                lastMotion = now
            } else if b.origin != bounds.origin {
                moves += 1
                lastMotion = now
            }
        }
        bounds = b
        if resizing, now - lastSizeChange > 0.25 {
            resizing = false
            pendingResizeEnd = now
            print("[窗口] 尺寸稳定在 \(Int(b.width))×\(Int(b.height))，重配采集")
            onResizeEnd?(b.size)
        }
        // 只看遮罩矩形本身是否被盖住（标题栏上的微信小窗等不影响）。完整窗口列表查询较贵：
        // 平时 5 Hz；刚激活 0.5 s 内、遮罩更新后每次都查。不在前台时遮罩隐藏，不必检查。
        if active, occlusionDirty || now - lastActivation < 0.5 || now - lastOcclusionCheck >= 0.2 {
            lastOcclusionCheck = now
            occlusionDirty = false
            let rects = maskRectsGlobal()
            let found = rects.isEmpty ? [] : WeChatLocator.occluders(
                in: WeChatLocator.windowsAbove(windowID), intersecting: rects,
                excludingPID: getpid(), maxLayer: Int(NSWindow.Level.floating.rawValue))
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
        }
        render()
    }

    func apply(_ update: MaskUpdate) {
        latest = update
        occlusionDirty = true
        // 只有布局识别成功的更新才算“遮罩恢复”（连续失败时发出的空更新不算）
        if let t = pendingResizeEnd, !bounds.isNull, update.listRect != nil, sizeMatches(update) {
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
        onActiveChange?(isActive)
        if isActive {
            activations += 1
            pendingActivation = t
            lastMotion = CACurrentMediaTime()  // 激活后 0.5 s 内按 30 Hz 轮询并每次查遮挡，尽快确认遮挡解除
            lastActivation = lastMotion
            tick()  // 立即重查位置与遮挡，再决定是否显示
            if panel.isVisible { immediateShows += 1 }
        } else {
            deactivations += 1
            pendingActivation = nil
            render()
            hideMillis.append((CACurrentMediaTime() - t) * 1000)
        }
    }

    func axEvent(_ name: String) {
        axEvents[name, default: 0] += 1
        tick()
    }

    /// 当前遮罩矩形（点，全局，左上原点）
    private func maskRectsGlobal() -> [CGRect] {
        guard let u = latest, !bounds.isNull else { return [] }
        let s = u.scale
        return u.masks.map { m in
            CGRect(x: bounds.minX + Double(m.rect.x) / s, y: bounds.minY + Double(m.rect.y) / s,
                   width: Double(m.rect.width) / s, height: Double(m.rect.height) / s)
        }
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
        if let t = pendingActivation {
            let millis = (CACurrentMediaTime() - t) * 1000
            showMillis.append(millis)
            print(String(format: "[前台] 激活→遮罩可见 %.1f ms", millis))
            pendingActivation = nil
        }
    }

    func summary() {
        print("[汇总] 前台切换：激活 \(activations) 次（其中沿用后台结果立即显示 \(immediateShows) 次），失去前台 \(deactivations) 次")
        print("[汇总] 失去前台通知→撤罩：\(percentiles(hideMillis))")
        print("[汇总] 激活通知→遮罩可见：\(percentiles(showMillis))")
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

/// live [--group 群名]... [--no-official] [--no-service] [--duration 秒] [--fps 15] [--bg-fps 2] [--debug] [--ax]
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
        let bgFps = Analysis.int("--bg-fps", 2)
        let debug = has("--debug")
        var entries: Set<EntryKind> = [.officialAccounts, .serviceAccounts]
        if has("--no-official") { entries.remove(.officialAccounts) }
        if has("--no-service") { entries.remove(.serviceAccounts) }
        let config = MaskConfig(blockedEntries: entries, groupRules: groups.map { GroupRule(name: $0) })
        let templates = loadTemplates()

        print("微信 pid=\(inst.pid) 版本 \(inst.version ?? "?")（门控：\(VersionGate.default.status(for: inst.version).rawValue)） 主窗口 id=\(win.windowID) \(fmt(win.bounds))")
        print("规则：入口 \(entries.map(\.displayName).sorted().joined(separator: "、"))；群 \(groups.isEmpty ? "（无）" : groups.joined(separator: "、"))；模板 公众号 \(templates.officialAccounts.count) / 服务号 \(templates.serviceAccounts.count)")
        print("运行 \(Int(duration)) 秒，前台 \(fps) fps / 后台 \(bgFps) fps，\(debug ? "调试模式（半透明红色）" : "正式模式（背景色）")")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let pid = inst.pid
        let initiallyActive = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let controller = OverlayController(windowID: win.windowID, debug: debug, active: initiallyActive)
        let pipeline = LivePipeline(config: config, templates: templates)
        let capture = LiveCapture(cropWidthPoints: 640) { frame in pipeline.process(frame) }
        pipeline.capture = capture
        pipeline.tickMeter = controller.meter
        pipeline.onMasks = { update in
            DispatchQueue.main.async { MainActor.assumeIsolated { controller.apply(update) } }
        }
        capture.onStop = { error in print("[采集] 已停止：\(error)") }
        controller.onActiveChange = { isActive in
            Task { await capture.setFrameRate(isActive ? fps : bgFps) }
        }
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

        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in MainActor.assumeIsolated { controller.timerFired() } }
        RunLoop.main.add(timer, forMode: .common)
        retained.append(timer)
        // 内容未变时管线不会被调用，统计由定时器驱动
        let reportTimer = Timer(timeInterval: 1, repeats: true) { _ in capture.queue.async { pipeline.reportIfDue() } }
        RunLoop.main.add(reportTimer, forMode: .common)
        retained.append(reportTimer)

        if has("--ax") { print(AXWatcher.attach(pid: pid, controller: controller)) }

        Task {
            do {
                try await capture.start(windowID: win.windowID, fps: initiallyActive ? fps : bgFps)
                print("[采集] 已开始")
            } catch {
                print("[采集] 启动失败：\(error)")
                finish(pipeline: pipeline, capture: capture, controller: controller, code: 1)
            }
        }
        // 遮罩只在微信处于前台时显示，因此从微信首次处于前台起计时；一直未激活则到时退出
        var countdownStarted = false
        func startCountdown() {
            guard !countdownStarted else { return }
            countdownStarted = true
            print("[计时] 微信已在前台，开始 \(Int(duration)) 秒倒计时")
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                MainActor.assumeIsolated { finish(pipeline: pipeline, capture: capture, controller: controller) }
            }
        }
        if initiallyActive { startCountdown() } else { print("[计时] 等待微信切到前台（最多 \(Int(activationWait)) 秒）") }
        tokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier == pid else { return }
            MainActor.assumeIsolated { startCountdown() }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + activationWait) {
            MainActor.assumeIsolated {
                guard !countdownStarted else { return }
                print("[计时] 微信一直未切到前台，结束")
                finish(pipeline: pipeline, capture: capture, controller: controller)
            }
        }
        app.run()
    }

    /// 等待微信首次切到前台的最长秒数
    static let activationWait = 300.0

    static func finish(pipeline: LivePipeline, capture: LiveCapture, controller: OverlayController, code: Int32 = 0) {
        guard !finished else { return }
        finished = true
        controller.panel.orderOut(nil)
        capture.queue.sync { pipeline.summary() }
        controller.summary()
        exit(code)
    }

    static func loadTemplates() -> EntryTemplates {
        guard let url = Bundle.main.url(forResource: "entry-templates", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let t = try? JSONDecoder().decode(EntryTemplates.self, from: data)
        else {
            print("提示：未找到入口图标模板，入口不会被判定（仅群规则生效）")
            return .empty
        }
        return t
    }
}
