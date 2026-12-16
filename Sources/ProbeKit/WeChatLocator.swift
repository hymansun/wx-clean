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
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { d -> WindowInfo? in
            guard let owner = d[kCGWindowOwnerPID as String] as? Int32, owner == pid,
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

    /// 主窗口启发式：layer 0、在屏、不小于 600×400 点、面积最大。阶段 0 验证其可靠性（V1）。
    public static func mainWindow(pid: pid_t) -> WindowInfo? {
        windows(pid: pid, onScreenOnly: true)
            .filter { $0.layer == 0 && $0.bounds.width >= 600 && $0.bounds.height >= 400 && $0.alpha > 0 }
            .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}
