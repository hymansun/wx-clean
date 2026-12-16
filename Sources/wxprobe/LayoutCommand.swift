import CoreGraphics
import Foundation
import MaskCore
import ProbeKit

/// layout <png> [--scale 2] [--ocr] [--out 标注图.png] [--dump 目录]
/// 识别会话列表布局；--ocr 时对每个完整行的标题做“去彩色 + 白底黑字”后 OCR。
enum LayoutCommand {
    static func run() {
        guard arguments.count >= 2 else { fail("用法：wxprobe layout <png> [--scale 2] [--ocr] [--out png] [--dump 目录]") }
        let url = URL(fileURLWithPath: arguments[1])
        let cg: CGImage
        do { cg = try ImageFiles.readCGImage(url) } catch { fail("\(error)") }
        let scale = Analysis.double("--scale", 2)

        let t0 = DispatchTime.now().uptimeNanoseconds
        let rgb = ImageFiles.rgbImage(from: cg)
        let gray = rgb.gray()
        let t1 = DispatchTime.now().uptimeNanoseconds
        let layout: ListLayout
        switch ListLayoutDetector.analyze(gray, scale: scale) {
        case .success(let l): layout = l
        case .failure(let reason): fail("未能识别会话列表布局：\(reason)")
        }
        let t2 = DispatchTime.now().uptimeNanoseconds

        print("列表区 \(r(layout.listRect))  背景灰度 \(layout.background)  相位 \(String(format: "%.1f", layout.phase))px  行数 \(layout.rows.count)")
        print("耗时：解码与灰度 \(ms(Double(t1 - t0) / 1e6))，布局识别 \(ms(Double(t2 - t1) / 1e6))")

        let dumpDir = value(of: "--dump").map { URL(fileURLWithPath: $0) }
        if let dir = dumpDir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var ocrTimes: [Double] = []

        for row in layout.rows {
            var line = String(format: "#%02d ", row.index) + "\(r(row.frame)) \(row.isComplete ? "完整" : "部分")"
            line += row.isRecognizable ? " 可识别" : ""
            if has("--ocr"), row.isRecognizable {
                let bg = rgb.medianColor(in: layout.backgroundStrip(for: row)) ?? RGB(layout.background, layout.background, layout.background)
                let masked = TextMask.render(rgb, rect: row.title, background: bg)
                if let dir = dumpDir, let img = ImageFiles.cgImage(from: masked) {
                    try? ImageFiles.writePNG(img, to: dir.appendingPathComponent(String(format: "title-%02d.png", row.index)))
                }
                if let img = ImageFiles.cgImage(from: masked), let result = try? TextRecognizer.recognize(img) {
                    let text = result.lines.sorted { $0.pixelRect.minX < $1.pixelRect.minX }.map(\.text).joined(separator: " ")
                    let conf = result.lines.map(\.confidence).min() ?? 0
                    ocrTimes.append(result.millis)
                    line += "  背景(\(bg.r),\(bg.g),\(bg.b))  \(ms(result.millis))  " + String(format: "%.2f", conf) + " 「\(text)」→「\(NameNormalizer.matchKey(text))」"
                } else {
                    line += "  OCR 失败"
                }
            }
            print(line)
        }
        if !ocrTimes.isEmpty {
            let sorted = ocrTimes.sorted()
            print("单行 OCR：首次 \(ms(ocrTimes[0]))，其余中位数 \(ms(sorted[sorted.count / 2]))，最大 \(ms(sorted.last ?? 0))")
        }
        if let out = value(of: "--out") { annotate(cg, layout, to: URL(fileURLWithPath: out)) }
    }

    static func r(_ p: PixelRect) -> String { "(\(p.x),\(p.y) \(p.width)×\(p.height))" }

    /// 在原图上画出列表区（绿）、行（品红）、头像（蓝）、标题区（红）
    static func annotate(_ image: CGImage, _ layout: ListLayout, to url: URL) {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func flip(_ p: PixelRect) -> CGRect { CGRect(x: p.x, y: h - p.maxY, width: p.width, height: p.height) }
        ctx.setLineWidth(3)
        ctx.setStrokeColor(red: 0, green: 0.7, blue: 0, alpha: 1)
        ctx.stroke(flip(layout.listRect))
        for row in layout.rows {
            ctx.setLineWidth(2)
            ctx.setStrokeColor(red: 0.9, green: 0, blue: 0.9, alpha: 1)
            ctx.stroke(flip(row.visible).insetBy(dx: 2, dy: 2))
            ctx.setStrokeColor(red: 0, green: 0.3, blue: 1, alpha: 1)
            ctx.stroke(flip(row.avatar))
            ctx.setStrokeColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.stroke(flip(row.title))
        }
        if let out = ctx.makeImage() {
            do { try ImageFiles.writePNG(out, to: url) } catch { print("标注图写入失败：\(error)") }
        }
    }
}
