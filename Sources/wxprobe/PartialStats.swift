import CoreGraphics
import Foundation
import MaskCore
import ProbeKit

/// partialstats <png>...：把完整行模拟裁到只露一部分，与其他帧里记住的头像比对。
/// 同名会话的差值应低于阈值，不同名的应高于阈值。会输出会话名，仅供本地调试。
enum PartialStats {
    private struct Sample {
        let file: Int
        let name: String
        let row: ListRow
        let avatar: RGBImage
    }

    static func run() {
        let files = arguments.dropFirst().filter { $0.hasSuffix(".png") }
        guard !files.isEmpty else { fail("用法：wxprobe partialstats <png>...") }
        let images = files.compactMap { try? ImageFiles.readCGImage(URL(fileURLWithPath: $0)) }.map(ImageFiles.rgbImage(from:))
        let samples = images.enumerated().flatMap { collect($0.element, file: $0.offset) }
        // 每个名称只取首次出现的头像作为“记住的头像”
        let remembered = Dictionary(samples.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let limit = AvatarMemory.maxMeanDifference
        var same: [Double] = [], differentCount = 0
        var missed: [String: Int] = [:], confused: [String: Double] = [:]
        for s in samples {
            for exposed in [12, 20, 30, 60] {
                for fromTop in [true, false] {
                    let y = fromTop ? s.row.avatar.y : s.row.avatar.maxY - exposed
                    let visible = PixelRect(x: s.row.frame.x, y: y, width: s.row.frame.width, height: exposed)
                    let cut = ListRow(index: s.row.index, frame: s.row.frame, visible: visible,
                                      avatar: s.row.avatar, title: s.row.title, isRecognizable: false)
                    for (name, m) in remembered where m.file != s.file {
                        guard let d = AvatarMemory.difference(m.avatar, image: images[s.file], row: cut) else { continue }
                        if name == s.name {
                            same.append(d)
                            if d > limit { missed[name, default: 0] += 1 }
                        } else {
                            differentCount += 1
                            if d <= limit {
                                let key = "\(name) ← \(s.name) 露出\(exposed)\(fromTop ? "上" : "下")"
                                confused[key] = min(confused[key] ?? .infinity, d)
                            }
                        }
                    }
                }
            }
        }
        same.sort()
        func p(_ q: Double) -> String { same.isEmpty ? "-" : String(format: "%.1f", same[Int(Double(same.count - 1) * q)]) }
        print("同名跨帧 \(same.count) 次：p50 \(p(0.5)) p95 \(p(0.95)) p99 \(p(0.99)) max \(p(1))，超过阈值 \(limit) 的 \(missed.values.reduce(0, +)) 次 \(missed)")
        print("不同名 \(differentCount) 次，低于阈值的组合 \(confused.count) 种：")
        for (key, d) in confused.sorted(by: { $0.value < $1.value }).prefix(40) { print(String(format: "  %.1f ", d) + key) }
    }

    private static func collect(_ rgb: RGBImage, file: Int) -> [Sample] {
        guard let layout = ListLayoutDetector.detect(rgb.gray(), scale: 2) else { return [] }
        return layout.rows.filter(\.isRecognizable).compactMap { row in
            guard let bg = rgb.medianColor(in: layout.backgroundStrip(for: row)),
                  let name = TextRecognizer.recognizeName(RowFingerprinter.nameImage(rgb, row: row, background: bg)) else { return nil }
            return Sample(file: file, name: NameNormalizer.matchKey(name), row: row, avatar: rgb.cropped(to: row.avatar))
        }
    }
}
