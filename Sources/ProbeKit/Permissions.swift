import ApplicationServices
import CoreGraphics

/// 权限归属于“负责进程”。从终端或代理进程直接运行时会算到父应用头上，
/// 因此探针需打包为 WXProbe.app 并通过 open 启动（见 scripts/probe.sh）。
public enum Permissions {
    public static var screenRecordingGranted: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    public static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }

    public static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    public static func requestAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}
