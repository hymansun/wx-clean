import AppKit
import ApplicationServices
import Foundation
import MaskCore
import ProbeKit
import QuartzCore

// MARK: - 识别管线（只在采集队列上运行）

final class LivePipeline: @unchecked Sendable {
    let engine: MaskEngine
    let ruleNames: [UUID: String]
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
    private var savedEmpty = 0
    private var consecutiveFailures = 0, savedFailures = 0
    private var lastCallbackSeconds = 0.0
    var tickMeter: TickMeter?

    init(config: MaskConfig, templates: EntryTemplates) {
        self.engine = MaskEngine(config: config, templates: templates)
        self.ruleNames = Dictionary(uniqueKeysWithValues: config.groupRules.map { ($0.id, $0.name) })
    }

    func process(_ frame: LiveFrame) {
        let t0 = CACurrentMediaTime()
        let gray = frame.image.gray()
        var masks: [MaskRect] = []
        var listRect: PixelRect?
        let analysis = engine.analyze(frame.image, gray: gray, scale: frame.scale)
        if case .success(let output) = analysis {
            let layout = output.layout, recognitions = output.recognitions
            consecutiveFailures = 0
            listRect = layout.listRect
            capture?.roiX = layout.listRect.x..<layout.listRect.maxX
            windowOCR += output.ocrCount
            windowHits += output.cacheHits
            masks = output.masks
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
                            frameHeight: frame.fullHeight, scale: frame.scale))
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
        print("[汇总] 识别管线：处理 \(allMillis.count) 帧 \(percentiles(allMillis))；OCR \(totalOCR) 次，缓存命中 \(totalHits)，缓存条目 \(engine.cachedNames)，布局失败 \(layoutFailures) 帧")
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


/// 主线程窗口轮询的耗时累计，供采集队列上的报告读取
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
        controller.log = { print($0) }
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
        let templates = MaskEngine.bundledTemplates()
        if templates.isEmpty { print("提示：未找到入口图标模板，入口不会被判定（仅群规则生效）") }
        return templates
    }
}
