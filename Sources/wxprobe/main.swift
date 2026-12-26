import AppKit
import Foundation
import MaskCore
import ProbeKit

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "help"

func value(of flag: String) -> String? {
    guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

func has(_ flag: String) -> Bool { arguments.contains(flag) }

/// 可重复出现的参数，如 --group A --group B
func values(of flag: String) -> [String] {
    arguments.indices.compactMap { i in arguments[i] == flag && i + 1 < arguments.count ? arguments[i + 1] : nil }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("错误：" + message + "\n").utf8))
    exit(1)
}

func fmt(_ r: CGRect) -> String {
    String(format: "(%.0f,%.0f %.0f×%.0f)", r.minX, r.minY, r.width, r.height)
}

func ms(_ v: Double) -> String { String(format: "%.1f ms", v) }

func selectInstance() -> WeChatInstance {
    let all = WeChatLocator.instances()
    if let text = value(of: "--pid"), let pid = pid_t(text) {
        guard let hit = all.first(where: { $0.pid == pid }) else { fail("没有找到 pid=\(pid) 的微信进程") }
        return hit
    }
    guard let first = all.first else { fail("微信未运行") }
    if all.count > 1 { print("提示：发现 \(all.count) 个微信进程，使用 pid=\(first.pid)，可用 --pid 指定") }
    return first
}

func runEnv() {
    _ = NSApplication.shared
    print("系统：\(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("本进程：\(Bundle.main.bundleIdentifier ?? "(无 bundle id，权限归属到启动它的应用)")  \(CommandLine.arguments[0])")
    print("屏幕录制权限：\(Permissions.screenRecordingGranted ? "已授权" : "未授权")")
    print("辅助功能权限：\(Permissions.accessibilityTrusted ? "已授权" : "未授权")")
    for (i, s) in NSScreen.screens.enumerated() {
        print("显示器 \(i)：frame=\(fmt(s.frame)) scale=\(s.backingScaleFactor)")
    }
    let list = WeChatLocator.instances()
    if list.isEmpty { print("微信：未运行") }
    for inst in list {
        let gate = VersionGate.default.status(for: inst.version).rawValue
        print("微信：pid=\(inst.pid) 版本=\(inst.version ?? "?")(\(inst.build ?? "?")) 门控=\(gate) 前台=\(inst.isActive) 隐藏=\(inst.isHidden)")
        print("      路径=\(inst.bundleURL?.path ?? "?")")
    }
}

func runWindows() {
    let inst = selectInstance()
    let main = WeChatLocator.mainWindow(pid: inst.pid)
    let wins = WeChatLocator.windows(pid: inst.pid, onScreenOnly: false)
    print("pid=\(inst.pid) 共 \(wins.count) 个窗口（含离屏）")
    for w in wins {
        let mark = w.windowID == main?.windowID ? "  ★主窗口" : ""
        let title = w.title.map { "「\($0)」" } ?? "(无标题或未授权)"
        print("id=\(w.windowID) layer=\(w.layer) 在屏=\(w.isOnScreen) alpha=\(w.alpha) bounds=\(fmt(w.bounds)) \(title)\(mark)")
    }
}

func runRequestPermissions() {
    _ = NSApplication.shared
    if !Permissions.screenRecordingGranted { Permissions.requestScreenRecording() }
    if !Permissions.accessibilityTrusted { Permissions.requestAccessibility() }
    print("屏幕录制：\(Permissions.screenRecordingGranted ? "已授权" : "未授权（请在系统设置中允许 WXProbe）")")
    print("辅助功能：\(Permissions.accessibilityTrusted ? "已授权" : "未授权（请在系统设置中允许 WXProbe）")")
}

func runSnap() async {
    guard Permissions.screenRecordingGranted else {
        Permissions.requestScreenRecording()
        fail("未获得屏幕录制权限。请在 系统设置 → 隐私与安全性 → 屏幕与系统录音 中允许 WXProbe 后重试")
    }
    let inst = selectInstance()
    guard let win = WeChatLocator.mainWindow(pid: inst.pid) else { fail("没有找到在屏的微信主窗口（不小于 600×400 点）") }
    let outDir = URL(fileURLWithPath: value(of: "--out") ?? FileManager.default.currentDirectoryPath + "/samples")
    do {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    } catch {
        fail("无法创建输出目录 \(outDir.path)：\(error)")
    }
    let count = max(1, Int(value(of: "--count") ?? "1") ?? 1)
    let interval = max(0.05, Double(value(of: "--interval") ?? "1") ?? 1)
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = formatter.string(from: Date())

    for n in 0..<count {
        do {
            let frame = try await FrameCapture.captureWindow(id: win.windowID)
            let base = outDir.appendingPathComponent("snap-\(stamp)-\(String(format: "%03d", n))")
            try ImageFiles.writePNG(frame.image, to: base.appendingPathExtension("png"))
            let meta: [String: Any] = [
                "windowID": win.windowID,
                "windowFrame": [frame.windowFrame.minX, frame.windowFrame.minY, frame.windowFrame.width, frame.windowFrame.height],
                "pixelsPerPoint": frame.pixelsPerPoint,
                "imageSize": [frame.image.width, frame.image.height],
                "wechatVersion": inst.version ?? "",
                "wechatActive": inst.isActive,
                "captureMillis": frame.captureMillis,
                "capturedAt": ISO8601DateFormatter().string(from: Date()),
            ]
            let json = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: base.appendingPathExtension("json"))
            print("已保存 \(base.lastPathComponent).png  \(frame.image.width)×\(frame.image.height)px  scale=\(frame.pixelsPerPoint)  窗口=\(fmt(frame.windowFrame))  采集 \(ms(frame.captureMillis))")
        } catch {
            fail("采集失败：\(error)")
        }
        if n + 1 < count { try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000)) }
    }
}

func runOCR() {
    guard arguments.count >= 2 else { fail("用法：wxprobe ocr <png> [--x0 像素] [--x1 像素] [--y0 像素] [--y1 像素] [--fast] [--runs N]") }
    let url = URL(fileURLWithPath: arguments[1])
    let image: CGImage
    do { image = try ImageFiles.readCGImage(url) } catch { fail("\(error)") }
    let x0 = Double(value(of: "--x0") ?? "") ?? 0
    let x1 = Double(value(of: "--x1") ?? "") ?? Double(image.width)
    let y0 = Double(value(of: "--y0") ?? "") ?? 0
    let y1 = Double(value(of: "--y1") ?? "") ?? Double(image.height)
    let region = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    let level: TextRecognizer.Level = has("--fast") ? .fast : .accurate
    let runs = max(1, Int(value(of: "--runs") ?? "3") ?? 3)

    var result: [RecognizedText] = []
    var timings: [Double] = []
    for _ in 0..<runs {
        do {
            let r = try TextRecognizer.recognize(image, in: region, level: level)
            result = r.lines
            timings.append(r.millis)
        } catch {
            fail("OCR 失败：\(error)")
        }
    }
    print("区域 \(fmt(region))px  级别=\(level == .accurate ? "accurate" : "fast")  耗时（首次为冷启动）：\(timings.map(ms).joined(separator: " / "))")
    for line in result.sorted(by: { ($0.pixelRect.minY, $0.pixelRect.minX) < ($1.pixelRect.minY, $1.pixelRect.minX) }) {
        let key = NameNormalizer.matchKey(line.text)
        print(String(format: "%.2f ", line.confidence) + "\(fmt(line.pixelRect))  「\(line.text)」 → 「\(key)」")
    }
}

func usage() {
    print("""
    wxprobe — 微信专注助手阶段 0 探针

      env                     系统、权限、显示器、微信进程与版本门控
      windows [--pid N]       列出微信窗口，标出主窗口
      request-permissions     发起屏幕录制与辅助功能授权
      snap [--out 目录] [--count N] [--interval 秒]   采集微信主窗口为 PNG（仅本地保存）
      ocr <png> [--x0 --x1 --y0 --y1 像素] [--fast] [--runs N]   OCR 指定区域并计时

    离线分析（无需权限）：
      crop <png> --x --y --w --h --out <png>           裁剪
      profile <png> --axis x|y [--from --to] [--tol] [--min]   亮度剖面分段
      ink <png> --x0 --x1 --bg [--thr] [--frac] [--min]        逐行内容区间
      pixel <png> --x --y [--w --h]                     区域灰度与 RGB 均值
      layout <png> [--scale 2] [--ocr] [--out png] [--dump 目录]   布局识别、标题 OCR、标注图
      fpstats <png>...                                  行指纹与缓存键统计
      templates <png>... --out <json>                   提取入口图标模板

    实时原型（需屏幕录制权限，经 scripts/probe.sh 启动）：
      live [--group 群名]... [--no-official] [--no-service] [--duration 秒] [--fps 15] [--debug] [--ax]
    """)
}

switch command {
case "env": runEnv()
case "windows": runWindows()
case "request-permissions": runRequestPermissions()
case "snap": await runSnap()
case "ocr": runOCR()
case "crop": Analysis.crop()
case "profile": Analysis.profile()
case "ink": Analysis.ink()
case "pixel": Analysis.pixel()
case "layout": LayoutCommand.run()
case "fpstats": FingerprintStats.run()
case "templates": TemplatesCommand.run()
case "session": SessionCommand.run()
case "partialstats": PartialStats.run()
case "live": LiveCommand.run()
default: usage()
}
exit(0)
