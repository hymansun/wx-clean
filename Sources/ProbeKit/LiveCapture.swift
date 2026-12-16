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
        public var listUnchanged = 0
        public var delivered = 0

        public init() {}
    }

    public let queue = DispatchQueue(label: "wxmask.capture", qos: .userInteractive)
    /// 仅在 queue 上读写
    public private(set) var stats = Stats()
    public var onStop: ((Error) -> Void)?

    private let cropWidthPoints: Double
    private let handler: (LiveFrame) -> Void
    private var stream: SCStream?
    private var scale: CGFloat = 2
    private var fps = 15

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
        let s = SCStream(filter: filter, configuration: Self.configuration(size: window.frame.size, scale: scale, fps: fps), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    /// 窗口尺寸变化后重配输出尺寸
    public func resize(to size: CGSize) async {
        guard let s = stream else { return }
        try? await s.updateConfiguration(Self.configuration(size: size, scale: scale, fps: fps))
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
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus)
        else { return }
        guard status == .complete else {
            stats.notComplete += 1
            return
        }
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let fullWidth = CVPixelBufferGetWidth(pixelBuffer)
        let fullHeight = CVPixelBufferGetHeight(pixelBuffer)
        let cropWidth = min(fullWidth, Int(cropWidthPoints * Double(scale)))
        let dirty = (info[.dirtyRects] as? [NSDictionary] ?? []).compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        // 空的 dirtyRects 视为整帧变化
        if !dirty.isEmpty, !dirty.contains(where: { $0.minX < CGFloat(cropWidth) }) {
            stats.listUnchanged += 1
            return
        }
        guard let image = Self.copyRGBA(pixelBuffer, width: cropWidth) else { return }
        stats.delivered += 1
        handler(LiveFrame(image: image, fullWidth: fullWidth, fullHeight: fullHeight, scale: Double(scale), capturedAt: CACurrentMediaTime()))
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop?(error)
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
