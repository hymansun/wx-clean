import AppKit
import MaskCore
import QuartzCore

/// 一帧的识别结果，交给主线程显示
public struct MaskUpdate: Sendable {
    public let seq: Int
    public let masks: [MaskRect]
    public let listRect: PixelRect?
    public let frameWidth: Int
    public let frameHeight: Int
    public let scale: Double

    public init(seq: Int, masks: [MaskRect], listRect: PixelRect?, frameWidth: Int, frameHeight: Int, scale: Double) {
        self.seq = seq
        self.masks = masks
        self.listRect = listRect
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.scale = scale
    }
}

public final class TickMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 0.0
    private var count = 0

    public func add(_ value: Double) {
        lock.lock()
        seconds += value
        count += 1
        lock.unlock()
    }

    /// 取出并清零
    public func drain() -> (seconds: Double, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let result = (seconds: seconds, count: count)
        seconds = 0
        count = 0
        return result
    }
}

// MARK: - 遮罩窗口

public final class OverlayPanel: NSPanel {
    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }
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
public final class OverlayController {
    /// 微信不在前台时是否也显示。此时遮罩排在微信窗口正上方，其他应用的窗口自然盖住它，不需要让位计算
    public var masksInBackground = false {
        didSet {
            guard masksInBackground != oldValue else { return }
            render()
        }
    }
    private var floats: Bool?
    /// 微信在后台，但鼠标停在它露出的部分上
    private var hovering = false
    private var lastCursor = CGPoint(x: CGFloat.infinity, y: 0)
    private lazy var targetPID = WeChatLocator.owner(of: windowID)
    /// 遮罩使用浮动层级，并为上层窗口让位
    private var elevated: Bool { active || hovering }
    private var lastOrderCheck = -1.0
    /// 运行日志；不含会话名
    public var log: (String) -> Void = { _ in }
    public let panel: OverlayPanel
    let maskView = MaskView(frame: .zero)
    let windowID: CGWindowID
    let debug: Bool
    public var onResizeBegin: (() -> Void)?
    public var onResizeEnd: ((CGSize) -> Void)?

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
    /// 压在遮罩上的其他窗口（点，全局，左上原点），遮罩在这些位置让开
    private var holes: [CGRect] = []
    private var shownHoles: [CGRect] = []
    private var pendingActivation: Double?
    private var tickCounter = 0
    private var lastMotion = 0.0
    private var lastActivation = -1.0
    private var lastOcclusionCheck = -1.0
    private var occlusionDirty = true
    public var onActiveChange: ((Bool) -> Void)?
    public let meter = TickMeter()
    private var hideMillis: [Double] = []
    private var showMillis: [Double] = []
    private var activations = 0, deactivations = 0, immediateShows = 0
    private var axEvents: [String: Int] = [:]
    private var moves = 0

    public init(windowID: CGWindowID, debug: Bool, active: Bool) {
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
    public func timerFired() {
        tickCounter += 1
        updateHover()
        let now = CACurrentMediaTime()
        let divisor: Int
        if !active, !masksInBackground {
            divisor = 10
        } else if resizing || NSEvent.pressedMouseButtons != 0 || now - lastMotion < 0.5 {
            divisor = 1
        } else {
            divisor = 3
        }
        if tickCounter % divisor == 0 { tick() }
    }

    /// 跟踪窗口位置与尺寸、检测遮挡（只做一次窗口列表查询）
    public func tick() {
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
                    log("[窗口] 开始改变尺寸，撤罩并暂停识别")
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
            log("[窗口] 尺寸稳定在 \(Int(b.width))×\(Int(b.height))，重配采集")
            onResizeEnd?(b.size)
        }
        // 只看遮罩矩形本身是否被盖住（标题栏上的微信小窗等不影响）。完整窗口列表查询较贵：
        // 平时 5 Hz；刚激活 0.5 s 内、遮罩更新后每次都查。不在前台时遮罩隐藏，不必检查。
        if elevated, occlusionDirty || !active || now - lastActivation < 0.5 || now - lastOcclusionCheck >= 0.2 {
            lastOcclusionCheck = now
            occlusionDirty = false
            let rects = maskRectsGlobal()
            let found = rects.isEmpty ? [] : WeChatLocator.occluders(
                in: WeChatLocator.windowsAbove(windowID), intersecting: rects,
                excludingPID: getpid(), maxLayer: Int(NSWindow.Level.floating.rawValue))
            let current = found.map(\.bounds)
            if current != holes {
                if holes.isEmpty != current.isEmpty {
                    log(current.isEmpty ? "[遮挡] 解除" : "[遮挡] \(current.count) 个窗口压在遮罩上，让开重叠部分")
                }
                holes = current
            }
        }
        // 其他窗口的前后次序变化可能让遮罩离开微信窗口正上方，定期纠正
        if !elevated, masksInBackground, panel.isVisible, now - lastOrderCheck >= 0.3 {
            lastOrderCheck = now
            if !isDirectlyAboveTarget { panel.order(.above, relativeTo: Int(windowID)) }
        }
        render()
    }

    /// 遮罩在微信窗口之上，且两者之间没有其他窗口与遮挡位置重叠（列表按从前到后排列）。
    /// 微信主窗口自带一个 66×20 的附属小窗，总在主窗口之上，不与会话行重叠。
    public var isDirectlyAboveTarget: Bool {
        let above = WeChatLocator.windowsAbove(windowID)
        guard let index = above.firstIndex(where: { $0.windowID == CGWindowID(panel.windowNumber) }) else { return false }
        let rects = maskRectsGlobal()
        return !above[(index + 1)...].contains { w in w.alpha > 0.01 && rects.contains { $0.intersects(w.bounds) } }
    }

    /// 鼠标位置很便宜，每次定时器触发都查；窗口次序只在鼠标移动或每 0.1 s 时查
    private func updateHover() {
        var next = false
        if !active, masksInBackground, !bounds.isNull {
            let location = NSEvent.mouseLocation
            let cursor = CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.height ?? 0) - location.y)
            if bounds.contains(cursor) {
                guard cursor != lastCursor || tickCounter % 3 == 0 else { return }
                let covering = WeChatLocator.windowsAbove(windowID).filter {
                    $0.ownerPID != getpid() && $0.ownerPID != targetPID && $0.alpha > 0.01
                        && $0.layer <= Int(NSWindow.Level.floating.rawValue)
                }.map(\.bounds)
                next = HoverRule.isHovering(cursor: cursor, target: bounds, covering: covering,
                                            buttonDown: NSEvent.pressedMouseButtons != 0, wasHovering: hovering)
            }
            lastCursor = cursor
        }
        guard next != hovering else { return }
        hovering = next
        guard !active else { return }  // 刚激活：层级本来就是浮动，无需重排
        occlusionDirty = true
        tick()
    }

    /// 前台或悬停：浮动层级，盖住列表。后台：普通层级，紧贴微信窗口之上。
    private func place() {
        guard !panel.isVisible || floats != elevated else { return }
        floats = elevated
        if elevated {
            panel.level = .floating
            panel.orderFrontRegardless()
        } else {
            panel.level = .normal
            panel.order(.above, relativeTo: Int(windowID))
        }
    }

    public func apply(_ update: MaskUpdate) {
        latest = update
        occlusionDirty = true
        // 只有布局识别成功的更新才算“遮罩恢复”（连续失败时发出的空更新不算）
        if let t = pendingResizeEnd, !bounds.isNull, update.listRect != nil, sizeMatches(update) {
            let millis = (CACurrentMediaTime() - t) * 1000
            resizeMillis.append(millis)
            log(String(format: "[窗口] 尺寸稳定后遮罩恢复 %.1f ms", millis))
            pendingResizeEnd = nil
        }
        render()
    }

    public func setActive(_ isActive: Bool, at t: Double) {
        guard isActive != active else { return }
        if isActive, masksInBackground { log("[前台] 激活时遮罩\(floats == true && panel.isVisible ? "已" : "未")在浮动层级") }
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

    public func axEvent(_ name: String) {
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
        guard active || masksInBackground, !resizing, !bounds.isNull, let u = latest, sizeMatches(u) else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let localHoles = (elevated ? holes : []).map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
        if u.seq != shownSeq || bounds.size != shownSize || localHoles != shownHoles {
            let h = bounds.height, s = u.scale
            let rects = u.masks.flatMap { m -> [(CGRect, NSColor)] in
                let r = CGRect(x: Double(m.rect.x) / s, y: Double(m.rect.y) / s,
                               width: Double(m.rect.width) / s, height: Double(m.rect.height) / s)
                let c = NSColor(srgbRed: Double(m.color.r) / 255, green: Double(m.color.g) / 255, blue: Double(m.color.b) / 255, alpha: 1)
                return RectCutter.subtract(localHoles, from: r).map { p in
                    (CGRect(x: p.minX, y: h - p.maxY, width: p.width, height: p.height), c)
                }
            }
            maskView.show(rects, debug: debug)
            shownSeq = u.seq
            shownSize = bounds.size
            shownHoles = localHoles
        }
        place()
        if let t = pendingActivation {
            let millis = (CACurrentMediaTime() - t) * 1000
            showMillis.append(millis)
            log(String(format: "[前台] 激活→遮罩可见 %.1f ms", millis))
            pendingActivation = nil
        }
    }

    public func summary() {
        log("[汇总] 前台切换：激活 \(activations) 次（其中沿用后台结果立即显示 \(immediateShows) 次），失去前台 \(deactivations) 次")
        log("[汇总] 失去前台通知→撤罩：\(percentiles(hideMillis))")
        log("[汇总] 激活通知→遮罩可见：\(percentiles(showMillis))")
        log("[汇总] 改变尺寸 \(resizes) 次，尺寸稳定→遮罩恢复：\(percentiles(resizeMillis))")
        log("[汇总] 窗口移动检测 \(moves) 次；AX 通知：\(axEvents.isEmpty ? "无" : axEvents.map { "\($0.key)×\($0.value)" }.sorted().joined(separator: " "))")
    }
}

public func percentiles(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "—" }
    let s = values.sorted()
    func p(_ q: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * q + 0.5))] }
    return String(format: "%d 次 p50 %.1f / p95 %.1f / max %.1f ms", s.count, p(0.5), p(0.95), s.last ?? 0)
}
