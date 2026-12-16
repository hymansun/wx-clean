import CoreGraphics
import Foundation
import MaskCore
import ProbeKit

/// fpstats <png>...：对多帧样本统计行指纹距离（V4）。
/// 以 OCR 得到的匹配键作为“同一会话”的标签：
/// - 同标签：不同帧之间的最大距离（应小于缓存阈值，否则重排后会重复 OCR）
/// - 异标签：两两之间距离（若头像和名称都不超过阈值，缓存会把它们混淆，必须为 0 例）
enum FingerprintStats {
    struct Sample {
        let file: Int
        let label: String
        let fingerprint: RowFingerprint
        let selected: Bool
    }

    static func run() {
        let files = arguments.dropFirst().filter { $0.hasSuffix(".png") }
        guard !files.isEmpty else { fail("用法：wxprobe fpstats <png>... [--scale 2]") }
        let scale = Analysis.double("--scale", 2)
        var samples: [Sample] = []
        var fpMillis: [Double] = []

        for (i, path) in files.enumerated() {
            guard let cg = try? ImageFiles.readCGImage(URL(fileURLWithPath: path)) else { print("跳过（读取失败）：\(path)"); continue }
            let rgb = ImageFiles.rgbImage(from: cg)
            let gray = rgb.gray()
            guard let layout = ListLayoutDetector.detect(gray, scale: scale) else { print("跳过（布局识别失败）：\(path)"); continue }
            for row in layout.rows where row.isRecognizable {
                let bg = rgb.medianColor(in: layout.backgroundStrip(for: row)) ?? RGB(238, 238, 240)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let fp = RowFingerprinter.fingerprint(gray: gray, rgb: rgb, row: row, background: bg)
                fpMillis.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                let masked = RowFingerprinter.nameImage(rgb, row: row, background: bg)
                guard let img = ImageFiles.cgImage(from: masked), let ocr = try? TextRecognizer.recognize(img) else { continue }
                let label = NameNormalizer.matchKey(ocr.lines.sorted { $0.pixelRect.minX < $1.pixelRect.minX }.map(\.text).joined())
                guard !label.isEmpty else { continue }
                samples.append(Sample(file: i, label: label, fingerprint: fp, selected: bg.chroma > 60))
            }
        }

        let byLabel = Dictionary(grouping: samples, by: \.label)
        print("帧数 \(files.count)，可识别行样本 \(samples.count)，不同会话 \(byLabel.count)")
        if !fpMillis.isEmpty {
            let s = fpMillis.sorted()
            print("单行指纹耗时：中位数 \(ms(s[s.count / 2]))，最大 \(ms(s.last ?? 0))")
        }

        // 同一会话跨帧
        var intra: [(Int, Int)] = []
        print("\n同一会话跨帧的最大距离（头像/名称），出现帧数：")
        for (label, group) in byLabel.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            var maxA = 0, maxN = 0
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    let d = group[i].fingerprint.distance(to: group[j].fingerprint)
                    intra.append((d.avatar, d.name))
                    maxA = max(maxA, d.avatar)
                    maxN = max(maxN, d.name)
                }
            }
            let sel = group.contains(where: \.selected) ? "（含选中态）" : ""
            print("  \(maxA)/\(maxN)  ×\(group.count)  「\(label)」\(sel)")
        }

        // 不同会话两两
        let reps = byLabel.map { ($0.key, $0.value) }
        var inter: [(Int, Int, String, String)] = []
        for i in 0..<reps.count {
            for j in (i + 1)..<reps.count {
                var best = (Int.max, Int.max)
                for a in reps[i].1 {
                    for b in reps[j].1 {
                        let d = a.fingerprint.distance(to: b.fingerprint)
                        if max(d.avatar, d.name) < max(best.0, best.1) { best = (d.avatar, d.name) }
                    }
                }
                inter.append((best.0, best.1, reps[i].0, reps[j].0))
            }
        }
        inter.sort { max($0.0, $0.1) < max($1.0, $1.1) }
        print("\n最接近的不同会话（头像/名称）：")
        for p in inter.prefix(5) { print("  \(p.0)/\(p.1)  「\(p.2)」 vs 「\(p.3)」") }

        print("\n阈值 T：同会话漏命中对数 / 不同会话误命中对数（头像与名称都 ≤ T 视为命中）")
        for t in 0...10 {
            let miss = intra.filter { $0.0 > t || $0.1 > t }.count
            let falseHit = inter.filter { $0.0 <= t && $0.1 <= t }.count
            print("  T=\(t)：\(miss)/\(intra.count)  \(falseHit)/\(inter.count)")
        }
    }
}
