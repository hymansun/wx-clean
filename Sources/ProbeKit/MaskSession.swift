import AppKit
import MaskCore
import QuartzCore

/// 对一个微信窗口持续采集、识别并显示遮罩。不保存画面，日志不含会话名。
@MainActor
public final class MaskSession {
    public enum State: Sendable, Equatable {
        case starting
        case running
        /// 窗口里没有认出会话列表（如停在通讯录页）
        case listNotFound
        case failed(String)
    }

    public static let activeFPS = 15
    public static let backgroundFPS = 2
    /// 微信不在前台但仍要遮挡时
    public static let visibleBackgroundFPS = 8

    public let windowID: CGWindowID
    public private(set) var state: State = .starting
    public private(set) var stateChangedAt = CACurrentMediaTime()
    /// 当前可见的普通会话名（不含入口），只在内存中，用于“从当前列表添加”
    public private(set) var visibleNames: [String] = []
    public private(set) var maskCount = 0
    public var isPanelVisible: Bool { controller.panel.isVisible }
    public var onStateChange: (() -> Void)?

    private let controller: OverlayController
    private let pipeline: SessionPipeline
    private let capture: LiveCapture
    private var timer: Timer?
    private var active: Bool
    private var masksInBackground: Bool
    private var frameRate: Int {
        active ? Self.activeFPS : masksInBackground ? Self.visibleBackgroundFPS : Self.backgroundFPS
    }
    /// 诊断用：后台遮罩是否紧贴在微信窗口之上
    public var isDirectlyAboveTarget: Bool { controller.isDirectlyAboveTarget }
    private var stopped = false

    public init(windowID: CGWindowID, config: MaskConfig, templates: EntryTemplates, active: Bool, masksInBackground: Bool) {
        self.windowID = windowID
        self.active = active
        self.masksInBackground = masksInBackground
        controller = OverlayController(windowID: windowID, debug: false, active: active)
        controller.masksInBackground = masksInBackground
        let pipeline = SessionPipeline(engine: MaskEngine(config: config, templates: templates))
        self.pipeline = pipeline
        capture = LiveCapture(cropWidthPoints: 640) { pipeline.process($0) }
        pipeline.capture = capture
    }

    public func start(log: @escaping (String) -> Void = { _ in }) {
        controller.log = log
        pipeline.onResult = { [weak self] update, names in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(update, names: names) } }
        }
        capture.onStop = { [weak self] error in
            let text = error.localizedDescription
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.fail(text) } }
        }
        let capture = capture
        controller.onResizeBegin = { capture.setPaused(true) }
        controller.onResizeEnd = { size in
            Task {
                await capture.resize(to: size)
                capture.setPaused(false)
            }
        }
        capture.queue.async { _ = TextRecognizer.warmUp() }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.timerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let windowID = windowID
        Task {
            do {
                try await capture.start(windowID: windowID, fps: frameRate)
                // 启动期间可能已被停止或切换了前后台
                if stopped { await capture.stop() } else { await capture.setFrameRate(frameRate) }
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        timer?.invalidate()
        controller.panel.orderOut(nil)
        controller.panel.close()
        let capture = capture
        Task { await capture.stop() }
    }

    public func setActive(_ isActive: Bool) {
        guard !stopped, isActive != active else { return }
        active = isActive
        controller.setActive(isActive, at: CACurrentMediaTime())
        applyFrameRate()
    }

    public func setMasksInBackground(_ value: Bool) {
        guard !stopped, value != masksInBackground else { return }
        masksInBackground = value
        controller.masksInBackground = value
        applyFrameRate()
    }

    private func applyFrameRate() {
        let capture = capture, rate = frameRate
        Task { await capture.setFrameRate(rate) }
    }

    /// 规则变化后立即用最近一帧重算，不等画面变化
    public func update(config: MaskConfig) {
        let pipeline = pipeline
        capture.queue.async { pipeline.update(config: config) }
    }

    private func receive(_ update: MaskUpdate, names: [String]) {
        guard !stopped else { return }
        visibleNames = names
        maskCount = update.masks.count
        controller.apply(update)
        setState(update.listRect == nil ? .listNotFound : .running)
    }

    private func fail(_ message: String) {
        guard !stopped else { return }
        stop()
        setState(.failed(message))
    }

    private func setState(_ next: State) {
        guard next != state else { return }
        state = next
        stateChangedAt = CACurrentMediaTime()
        onStateChange?()
    }
}

/// 只在采集队列上运行
final class SessionPipeline: @unchecked Sendable {
    /// 布局识别失败持续超过该时长才撤罩，避免动画中间帧造成闪烁
    static let failureGrace = 0.25

    var onResult: ((MaskUpdate, [String]) -> Void)?
    weak var capture: LiveCapture?

    private let engine: MaskEngine
    private var seq = 0
    private var lastFrame: LiveFrame?
    private var failing = false
    private var failureGeneration = 0

    init(engine: MaskEngine) { self.engine = engine }

    func update(config: MaskConfig) {
        engine.config = config
        if let frame = lastFrame { process(frame) }
    }

    func process(_ frame: LiveFrame) {
        lastFrame = frame
        switch engine.analyze(frame.image, gray: frame.image.gray(), scale: frame.scale) {
        case .success(let output):
            failing = false
            failureGeneration += 1
            let list = output.layout.listRect
            capture?.roiX = list.x..<list.maxX
            let names = output.recognitions.compactMap { $0.entry == nil && $0.row.isRecognizable ? $0.name : nil }
            publish(output.masks, listRect: list, names: names, frame: frame)
        case .failure:
            capture?.roiX = nil
            guard !failing else { return }
            failing = true
            failureGeneration += 1
            let generation = failureGeneration
            capture?.queue.asyncAfter(deadline: .now() + Self.failureGrace) { [weak self] in
                guard let self, self.failing, self.failureGeneration == generation else { return }
                self.publish([], listRect: nil, names: [], frame: frame)
            }
        }
    }

    private func publish(_ masks: [MaskRect], listRect: PixelRect?, names: [String], frame: LiveFrame) {
        seq += 1
        onResult?(MaskUpdate(seq: seq, masks: masks, listRect: listRect, frameWidth: frame.fullWidth,
                             frameHeight: frame.fullHeight, scale: frame.scale), names)
    }
}
