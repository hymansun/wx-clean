import AppKit
import CoreGraphics

public struct WeChatInstance: Sendable {
    public let pid: pid_t
    public let bundleURL: URL?
    public let version: String?
    public let build: String?
    public let isActive: Bool
    public let isHidden: Bool
}

public struct WindowInfo: Sendable {
    public let windowID: CGWindowID
    public let ownerPID: pid_t
    public let layer: Int
    /// 点，全局，左上原点
    public let bounds: CGRect
    /// 需要屏幕录制权限才能读到
    public let title: String?
    public let isOnScreen: Bool
    public let alpha: Double
}

public enum WeChatLocator {
    public static let bundleID = "com.tencent.xinWeChat"

    /// 正在运行的微信主进程。版本号从进程自身的 bundle 读取（本机 /Applications 与 ~/Applications 各有一份不同版本）。
    public static func instances() -> [WeChatInstance] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map { app in
            let info = app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary }
            return WeChatInstance(
                pid: app.processIdentifier,
                bundleURL: app.bundleURL,
                version: info?["CFBundleShortVersionString"] as? String,
                build: info?["CFBundleVersion"] as? String,
                isActive: app.isActive,
                isHidden: app.isHidden
            )
        }
    }

    public static func windows(pid: pid_t, onScreenOnly: Bool) -> [WindowInfo] {
        let options: CGWindowListOption = onScreenOnly
            ? [.optionOnScreenOnly, .excludeDesktopElements]
            : [.optionAll, .excludeDesktopElements]
        return list(options, relativeTo: kCGNullWindowID).filter { $0.ownerPID == pid }
    }

    /// 可能是主窗口的窗口，最可能的在前：标题为“微信”的优先，其次按面积。
    public static func mainWindowCandidates(pid: pid_t) -> [WindowInfo] {
        func score(_ w: WindowInfo) -> (Int, CGFloat) {
            (["微信", "WeChat", "Weixin"].contains(w.title ?? "") ? 1 : 0, w.bounds.width * w.bounds.height)
        }
        return windows(pid: pid, onScreenOnly: true)
            .filter { $0.layer == 0 && $0.bounds.width >= 500 && $0.bounds.height >= 400 && $0.alpha > 0 }
            .sorted { score($0) > score($1) }
    }

    /// 主窗口启发式：layer 0、在屏、不小于 600×400 点、面积最大（V1 已验证）。
    public static func mainWindow(pid: pid_t) -> WindowInfo? {
        windows(pid: pid, onScreenOnly: true)
            .filter { $0.layer == 0 && $0.bounds.width >= 600 && $0.bounds.height >= 400 && $0.alpha > 0 }
            .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// 指定窗口当前的位置（点，全局，左上原点）；窗口不在屏（最小化、隐藏、关闭）时为 nil。
    public static func bounds(of windowID: CGWindowID) -> CGRect? {
        guard let info = list(.optionIncludingWindow, relativeTo: windowID).first, info.isOnScreen else { return nil }
        return info.bounds
    }

    public static func owner(of windowID: CGWindowID) -> pid_t? {
        list(.optionIncludingWindow, relativeTo: windowID).first?.ownerPID
    }

    /// z 序上位于指定窗口之上的在屏窗口。会列出菜单栏图标等所有上层窗口，查询较贵，不宜高频调用。
    public static func windowsAbove(_ windowID: CGWindowID) -> [WindowInfo] {
        list([.optionOnScreenAboveWindow, .excludeDesktopElements], relativeTo: windowID)
    }

    /// 从 snapshot 的 above 中筛出需要避让的窗口：与任一给定矩形相交、层级不高于 maxLayer。
    public static func occluders(in above: [WindowInfo], intersecting rects: [CGRect], excludingPID: pid_t, maxLayer: Int) -> [WindowInfo] {
        above.filter { w in
            w.ownerPID != excludingPID && w.layer <= maxLayer && w.alpha > 0.01 && rects.contains { w.bounds.intersects($0) }
        }
    }

    /// 在 z 序上位于指定窗口之上、与给定区域相交、且层级不高于 maxLayer 的窗口。
    /// 层级更高的窗口（菜单、Dock、菜单栏等）本来就画在遮罩之上，不需要避让。
    public static func occluders(above windowID: CGWindowID, intersecting rect: CGRect, excludingPID: pid_t, maxLayer: Int) -> [WindowInfo] {
        list([.optionOnScreenAboveWindow, .excludeDesktopElements], relativeTo: windowID).filter {
            $0.ownerPID != excludingPID && $0.layer <= maxLayer && $0.alpha > 0.01 && $0.bounds.intersects(rect)
        }
    }

    static func list(_ options: CGWindowListOption, relativeTo windowID: CGWindowID) -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo(options, windowID) as? [[String: Any]] else { return [] }
        return raw.compactMap(parse)
    }

    static func parse(_ d: [String: Any]) -> WindowInfo? {
        guard let owner = d[kCGWindowOwnerPID as String] as? Int32,
              let number = d[kCGWindowNumber as String] as? UInt32,
              let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
        else { return nil }
        return WindowInfo(
            windowID: number,
            ownerPID: owner,
            layer: d[kCGWindowLayer as String] as? Int ?? 0,
            bounds: bounds,
            title: d[kCGWindowName as String] as? String,
            isOnScreen: d[kCGWindowIsOnscreen as String] as? Bool ?? false,
            alpha: d[kCGWindowAlpha as String] as? Double ?? 1
        )
    }
}
