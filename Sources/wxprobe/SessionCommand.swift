import AppKit
import Foundation
import MaskCore
import ProbeKit

/// session [--duration 秒] [--group 群名]... [--background]：用应用的 MaskSession 运行一段时间，每秒输出状态和数量，不输出会话名。
/// --background 始终按“微信不在前台”处理，检查遮罩是否紧贴微信窗口之上。
/// 中途清空规则再恢复，检查静止画面下规则变化能否立即生效。
@MainActor
enum SessionCommand {
    static var retained: [AnyObject] = []

    static func run() {
        guard Permissions.screenRecordingGranted else { fail("未获得屏幕录制权限") }
        let inst = selectInstance()
        guard let window = WeChatLocator.mainWindowCandidates(pid: inst.pid).first else { fail("没有找到在屏的微信主窗口") }
        let duration = Analysis.int("--duration", 12)
        let config = MaskConfig(groupRules: values(of: "--group").map { GroupRule(name: $0) })
        NSApplication.shared.setActivationPolicy(.accessory)
        let background = has("--background")
        let isFront = { !background && NSWorkspace.shared.frontmostApplication?.processIdentifier == inst.pid }
        let session = MaskSession(windowID: window.windowID, config: config, templates: MaskEngine.bundledTemplates(), active: isFront(), masksInBackground: background)
        session.start(log: { print($0) })
        var second = 0
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                second += 1
                session.setActive(isFront())
                print("t=\(second)s 状态 \(session.state) 遮罩 \(session.maskCount) 行 可见会话 \(session.visibleNames.count) 个 前台 \(isFront()) 遮罩窗口可见 \(session.isPanelVisible) 紧贴微信之上 \(session.isDirectlyAboveTarget)")
                if second == duration / 2 { print("清空规则"); session.update(config: MaskConfig(blockedEntries: [])) }
                if second == duration / 2 + 2 { print("恢复规则"); session.update(config: config) }
                if second >= duration {
                    session.stop()
                    exit(0)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        retained = [session, timer]
        NSApplication.shared.run()
    }
}
