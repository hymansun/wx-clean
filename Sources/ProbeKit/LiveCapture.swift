import CoreMedia
import CoreVideo
import Foundation
import MaskCore
import QuartzCore
import ScreenCaptureKit

public struct LiveFrame: Sendable {
    /// 仅含窗口左侧 cropWidth 列（会话列表及其右侧少量区域），RGBA
    public let image: RGBImage
    public let fullWidth: Int
    public let fullHeight: Int
    public let scale: Double
    public let capturedAt: Double
}

/// 单窗口持续采集。按 SCStreamFrameInfo 过滤：status 非 complete（如 idle）直接丢弃；
/// dirtyRects 不与左侧列表区域相交的帧也丢弃。只把左侧区域拷贝为 RGBImage。
///
/// 线程：回调在 `queue` 上串行执行；start/resize/stop 可在任意线程调用。
public final class LiveCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public struct Stats: Sendable {
        public var received = 0
        public var notComplete = 0
        public var paused = 0
        /// dirtyRects 不与会话列表相交
        public var listUnchanged = 0
        /// 会话列表区抽样校验和未变
        public var contentUnchanged = 0
        public var delivered = 0
        /// 采集回调累计耗时（秒），不含识别管线
        public var callbackSeconds = 0.0

        public init() {}
    }

    public let queue = DispatchQueue(label: "wxmask.capture", qos: .userInteractive)
    /// 仅在 queue 上读写
    public private(set) var stats = Stats()
    /// 前几帧的 dirtyRects，用于诊断（仅在 queue 上读写）
    public private(set) var dirtySamples: [String] = []
    /// 会话列表的像素横向范围，由识别管线在 queue 上更新；nil 时用整个裁剪宽度
    public var roiX: Range<Int>?
    public var onStop: ((Error) -> Void)?

    private var paused = false
    private var lastChecksum: UInt64?

    private let cropWidthPoints: Double
    private let handler: (LiveFrame) -> Void
    private var stream: SCStream?
    private var scale: CGFloat = 2
    private var fps = 15
    private var size = CGSize.zero

    /// 当前采集帧率（诊断用）
    public var frameRate: Int { fps }

    public init(cropWidthPoints: Double, handler: @escaping (LiveFrame) -> Void) {
        self.cropWidthPoints = cropWidthPoints
        self.handler = handler
    }

    public func start(windowID: CGWindowID, fps: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw FrameCaptureError.windowNotFound(windowID)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        scale = CGFloat(filter.pointPixelScale)
        self.fps = fps
        size = window.frame.size
        let s = SCStream(filter: filter, configuration: Self.configuration(size: window.frame.size, scale: scale, fps: fps), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    /// 窗口尺寸变化后重配输出尺寸
    public func resize(to size: CGSize) async {
        self.size = size
        guard let s = stream else { return }
        try? await s.updateConfiguration(Self.configuration(size: size, scale: scale, fps: fps))
    }

    /// 切换采集帧率（微信前台/后台）
    public func setFrameRate(_ value: Int) async {
        guard value != fps else { return }
        fps = value
        guard let s = stream else { return }
        try? await s.updateConfiguration(Self.configuration(size: size, scale: scale, fps: fps))
    }

    /// 暂停期间丢弃所有帧（如窗口正在改变尺寸）
    public func setPaused(_ value: Bool) {
        queue.async {
            self.paused = value
            self.lastChecksum = nil
        }
    }

    public func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    static func configuration(size: CGSize, scale: CGFloat, fps: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = max(2, Int((size.width * scale).rounded()))
        c.height = max(2, Int((size.height * scale).rounded()))
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.queueDepth = 4
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        return c
    }

    // MARK: SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        stats.received += 1
        let t0 = CACurrentMediaTime()
        var handlerSeconds = 0.0
        defer { stats.callbackSeconds += CACurrentMediaTime() - t0 - handlerSeconds }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus)
        else { return }
        guard status == .complete else {
            stats.notComplete += 1
            return
        }
        if paused {
            stats.paused += 1
            return
        }
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let fullWidth = CVPixelBufferGetWidth(pixelBuffer)
        let fullHeight = CVPixelBufferGetHeight(pixelBuffer)
        let cropWidth = min(fullWidth, Int(cropWidthPoints * Double(scale)))
        let region = (roiX ?? 0..<cropWidth).clamped(to: 0..<cropWidth)
        let dirty = (info[.dirtyRects] as? [NSDictionary] ?? []).compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        if dirtySamples.count < 6 {
            dirtySamples.append(dirty.isEmpty ? "（空）" : dirty.prefix(4).map {
                "(\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height)))"
            }.joined(separator: " ") + (dirty.count > 4 ? " …共 \(dirty.count) 个" : ""))
        }
        // 空的 dirtyRects 视为整帧变化
        if !dirty.isEmpty, !dirty.contains(where: { $0.maxX > CGFloat(region.lowerBound) && $0.minX < CGFloat(region.upperBound) }) {
            stats.listUnchanged += 1
            return
        }
        let sum = Self.checksum(pixelBuffer, xRange: region)
        if sum == lastChecksum {
            stats.contentUnchanged += 1
            return
        }
        lastChecksum = sum
        guard let image = Self.copyRGBA(pixelBuffer, width: cropWidth) else { return }
        stats.delivered += 1
        let h0 = CACurrentMediaTime()
        handler(LiveFrame(image: image, fullWidth: fullWidth, fullHeight: fullHeight, scale: Double(scale), capturedAt: h0))
        handlerSeconds = CACurrentMediaTime() - h0
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop?(error)
    }

    /// 会话列表区抽样校验和（每 4 行、每 4 列取 1 个像素，即 2 pt 网格，FNV-1a）。用于跳过内容未变的帧，无需拷贝。
    /// 会话重排、新增角标都会让头像与名称区大面积变化，2 pt 网格足以发现。
    static func checksum(_ pixelBuffer: CVPixelBuffer, xRange: Range<Int>) -> UInt64 {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return 0 }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let xs = xRange.clamped(to: 0..<width)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        hash = (hash ^ UInt64(width)) &* 0x0000_0100_0000_01b3
        hash = (hash ^ UInt64(height)) &* 0x0000_0100_0000_01b3
        for y in stride(from: 0, to: height, by: 4) {
            let row = (base + y * bytesPerRow).assumingMemoryBound(to: UInt32.self)
            for x in stride(from: xs.lowerBound, to: xs.upperBound, by: 4) {
                hash = (hash ^ UInt64(row[x])) &* 0x0000_0100_0000_01b3
            }
        }
        return hash
    }

    /// BGRA 像素缓冲 → RGBA，只拷贝左侧 width 列
    static func copyRGBA(_ pixelBuffer: CVPixelBuffer, width: Int) -> RGBImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer), width > 0 else { return nil }
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 255, count: width * height * 4)
        out.withUnsafeMutableBufferPointer { dst in
            for y in 0..<height {
                let row = src + y * bytesPerRow
                let d = y * width * 4
                for x in 0..<width {
                    let s = x * 4
                    dst[d + s] = row[s + 2]
                    dst[d + s + 1] = row[s + 1]
                    dst[d + s + 2] = row[s]
                }
            }
        }
        return RGBImage(width: width, height: height, pixels: out)
    }
}
