import CoreGraphics
import Foundation
import MaskCore
import ProbeKit

/// 离线样本分析命令，不需要任何系统权限，可直接运行 .build/debug/wxprobe。
enum Analysis {
    static func loadGray(_ path: String) -> (CGImage, GrayImage) {
        let url = URL(fileURLWithPath: path)
        do {
            let image = try ImageFiles.readCGImage(url)
            return (image, ImageFiles.grayImage(from: image))
        } catch {
            fail("\(error)")
        }
    }

    static func int(_ flag: String, _ fallback: Int) -> Int { Int(value(of: flag) ?? "") ?? fallback }
    static func double(_ flag: String, _ fallback: Double) -> Double { Double(value(of: flag) ?? "") ?? fallback }

    /// crop <png> --x --y --w --h --out <png>
    static func crop() {
        guard arguments.count >= 2, let out = value(of: "--out") else { fail("用法：wxprobe crop <png> --x N --y N --w N --h N --out <png>") }
        let (image, _) = loadGray(arguments[1])
        let rect = CGRect(x: int("--x", 0), y: int("--y", 0), width: int("--w", image.width), height: int("--h", image.height))
        guard let sub = image.cropping(to: rect) else { fail("裁剪区域无效 \(fmt(rect))") }
        do { try ImageFiles.writePNG(sub, to: URL(fileURLWithPath: out)) } catch { fail("\(error)") }
        print("已裁剪 \(fmt(rect)) → \(out)")
    }

    /// profile <png> --axis x|y [--from N --to N] [--tol 3] [--min 4]
    /// axis x：按列求均值（在 from..<to 行范围内），输出列方向的分段
    /// axis y：按行求均值（在 from..<to 列范围内），输出行方向的分段
    static func profile() {
        guard arguments.count >= 2 else { fail("用法：wxprobe profile <png> --axis x|y [--from N --to N] [--tol 3] [--min 4]") }
        let (_, gray) = loadGray(arguments[1])
        let axis = value(of: "--axis") ?? "x"
        let tol = double("--tol", 3)
        let minLen = int("--min", 4)
        let values: [Double]
        if axis == "x" {
            values = LuminanceProfile.columnMeans(gray, rows: int("--from", 0)..<int("--to", gray.height))
        } else {
            values = LuminanceProfile.rowMeans(gray, columns: int("--from", 0)..<int("--to", gray.width))
        }
        let runs = LuminanceProfile.runs(values, tolerance: tol, minLength: minLen)
        print("axis=\(axis) 共 \(values.count) 个位置，\(runs.count) 段（容差 \(tol)，最短 \(minLen)）")
        for r in runs { print(String(format: "  [%5d, %5d)  长 %4d  均值 %6.1f", r.start, r.end, r.length, r.mean)) }
    }

    /// ink <png> --x0 N --x1 N --bg N [--thr 40] [--frac 0.02] [--min 2]
    /// 在列范围内逐行统计与背景差异明显的像素比例，输出有内容的行区间
    static func ink() {
        guard arguments.count >= 2 else { fail("用法：wxprobe ink <png> --x0 N --x1 N --bg N [--thr 40] [--frac 0.02] [--min 2]") }
        let (_, gray) = loadGray(arguments[1])
        let x0 = int("--x0", 0), x1 = int("--x1", gray.width)
        let bg = UInt8(clamping: int("--bg", 247))
        let thr = int("--thr", 40)
        let frac = double("--frac", 0.02)
        let fractions = LuminanceProfile.inkFraction(gray, columns: x0..<x1, background: bg, threshold: thr)
        let spans = LuminanceProfile.spans(fractions, where: { $0 > frac }, minLength: int("--min", 2))
        print("列 [\(x0), \(x1))  背景 \(bg)  阈值 \(thr)  比例 >\(frac)：\(spans.count) 段")
        var previousEnd: Int?
        for s in spans {
            let peak = fractions[s].max() ?? 0
            let gap = previousEnd.map { "  距上段 \(s.lowerBound - $0)" } ?? ""
            print(String(format: "  [%5d, %5d)  高 %4d  峰值 %.2f", s.lowerBound, s.upperBound, s.count, peak) + gap)
            previousEnd = s.upperBound
        }
    }

    /// pixel <png> --x N --y N [--w N --h N]：打印区域内的灰度与 RGB 均值
    static func pixel() {
        guard arguments.count >= 2 else { fail("用法：wxprobe pixel <png> --x N --y N [--w 1 --h 1]") }
        let (image, gray) = loadGray(arguments[1])
        let rect = PixelRect(x: int("--x", 0), y: int("--y", 0), width: int("--w", 1), height: int("--h", 1))
        let g = gray.cropped(to: rect)
        let mean = g.pixels.isEmpty ? 0 : Double(g.pixels.reduce(0) { $0 + Int($1) }) / Double(g.pixels.count)
        let rgb = averageRGB(image, rect)
        print(String(format: "区域 (%d,%d %d×%d)  灰度均值 %.1f  RGB (%.0f, %.0f, %.0f)", rect.x, rect.y, rect.width, rect.height, mean, rgb.0, rgb.1, rgb.2))
    }

    static func averageRGB(_ image: CGImage, _ rect: PixelRect) -> (Double, Double, Double) {
        guard let sub = image.cropping(to: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)) else { return (0, 0, 0) }
        let w = sub.width, h = sub.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(sub, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var r = 0, g = 0, b = 0
        for i in stride(from: 0, to: buf.count, by: 4) { r += Int(buf[i]); g += Int(buf[i + 1]); b += Int(buf[i + 2]) }
        let n = Double(max(1, w * h))
        return (Double(r) / n, Double(g) / n, Double(b) / n)
    }
}
