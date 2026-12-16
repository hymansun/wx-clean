import CoreGraphics

/// 采集像素坐标 → 窗口内点坐标 → 全局坐标的换算。
///
/// - 采集图像：像素，左上原点
/// - CGWindowList / ScreenCaptureKit 的窗口 frame：点，全局，左上原点（主屏左上角为 0,0）
/// - NSWindow frame：点，全局，左下原点（以主屏底边为 y=0）
public struct CoordinateMapper: Sendable, Equatable {
    public var windowFrame: CGRect
    public var pixelsPerPoint: CGFloat
    public var primaryScreenHeight: CGFloat

    public init(windowFrame: CGRect, pixelsPerPoint: CGFloat, primaryScreenHeight: CGFloat) {
        precondition(pixelsPerPoint > 0)
        self.windowFrame = windowFrame
        self.pixelsPerPoint = pixelsPerPoint
        self.primaryScreenHeight = primaryScreenHeight
    }

    public func windowPoints(fromPixels r: CGRect) -> CGRect {
        let s = pixelsPerPoint
        return CGRect(x: r.minX / s, y: r.minY / s, width: r.width / s, height: r.height / s)
    }

    public func cgGlobal(fromPixels r: CGRect) -> CGRect {
        windowPoints(fromPixels: r).offsetBy(dx: windowFrame.minX, dy: windowFrame.minY)
    }

    public func cocoaGlobal(fromPixels r: CGRect) -> CGRect {
        let g = cgGlobal(fromPixels: r)
        return CGRect(x: g.minX, y: primaryScreenHeight - g.maxY, width: g.width, height: g.height)
    }
}
