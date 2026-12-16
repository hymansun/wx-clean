import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct CapturedFrame {
    public let image: CGImage
    /// SCWindow.frame：点，全局，左上原点
    public let windowFrame: CGRect
    public let pixelsPerPoint: CGFloat
    public let captureMillis: Double
}

public enum FrameCaptureError: Error, CustomStringConvertible {
    case windowNotFound(CGWindowID)

    public var description: String {
        switch self {
        case .windowNotFound(let id): return "可共享内容中没有窗口 \(id)（窗口可能已关闭、最小化或未授权）"
        }
    }
}

public enum FrameCapture {
    /// 单窗口一次性采集。采集结果只含该窗口，天然不含本工具的遮罩。
    public static func captureWindow(id: CGWindowID) async throws -> CapturedFrame {
        let start = DispatchTime.now().uptimeNanoseconds
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else {
            throw FrameCaptureError.windowNotFound(id)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((window.frame.width * scale).rounded())
        config.height = Int((window.frame.height * scale).rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let millis = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return CapturedFrame(image: image, windowFrame: window.frame, pixelsPerPoint: scale, captureMillis: millis)
    }
}
