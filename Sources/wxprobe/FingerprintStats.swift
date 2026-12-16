import CoreGraphics
import Foundation
import MaskCore
import ProbeKit

/// fpstats <png>...：对多帧样本统计行指纹距离（V4）。
/// 以 OCR 得到的匹配键作为“同一会话”的标签，比较三种缓存键：
/// - 行指纹（头像 dHash 9×8 + 名称 dHash 9×8）
/// - 名称精确键（二值化 + 包围盒 + FNV）
/// - 名称宽哈希（包围盒内 33×8 dHash）
enum FingerprintStats {
    struct Sample {
        let frame: Int
        let label: String
        let fingerprint: RowFingerprint
        let nameKey: NameKey?
        let wide: [UInt64]
        let inkWidth: Int
        let selected: Bool
    }

    static func run() {
        let files = arguments.dropFirst().filter { $0.hasSuffix(".png") }
        guard !files.isEmpty else { fail("用法：wxprobe fpstats <png>... [--scale 2]") }
        let scale = Analysis.double("--scale", 2)
        var samples: [Sample] = []
        var fpMillis: [Double] = []
        var phases: [String] = []

        for (i, path) in files.enumerated() {
            guard let cg = try? ImageFiles.readCGImage(URL(fileURLWithPath: path)) else { print("跳过（读取失败）：\(path)"); continue }
            let rgb = ImageFiles.rgbImage(from: cg)
            let gray = rgb.gray()
            guard let layout = ListLayoutDetector.detect(gray, scale: scale) else { print("跳过（布局识别失败）：\(path)"); continue }
            phases.append(String(format: "%.0f", layout.phase))
            for row in layout.rows where row.isRecognizable {
                let bg = rgb.medianColor(in: layout.backgroundStrip(for: row)) ?? RGB(238, 238, 240)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let fp = RowFingerprinter.fingerprint(gray: gray, rgb: rgb, row: row, background: bg)
                let masked = RowFingerprinter.nameImage(rgb, row: row, background: bg)
                let key = NameKey(masked: masked)
                let box = masked.inkBoundingBox()
                let wide = box.map { DHash.bits(masked.cropped(to: $0), columns: 33, rows: 8) } ?? []
                fpMillis.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
                guard let img = ImageFiles.cgImage(from: masked), let ocr = try? TextRecognizer.recognize(img) else { continue }
                let label = NameNormalizer.matchKey(ocr.lines.sorted { $0.pixelRect.minX < $1.pixelRect.minX }.map(\.text).joined())
                guard !label.isEmpty else { continue }
                samples.append(Sample(frame: i, label: label, fingerprint: fp, nameKey: key, wide: wide,
                                      inkWidth: box?.width ?? 0, selected: bg.chroma > 60))
            }
        }

        let byLabel = Dictionary(grouping: samples, by: \.label)
        print("帧数 \(files.count)，可识别行样本 \(samples.count)，不同会话 \(byLabel.count)")
        print("各帧行相位(px)：\(compress(phases))")
        if !fpMillis.isEmpty {
            let s = fpMillis.sorted()
            print("单行全部键计算耗时：中位数 \(ms(s[s.count / 2]))，最大 \(ms(s.last ?? 0))")
        }

        // 1. 行指纹
        var intra: [(Int, Int)] = []
        print("\n[行指纹] 同一会话跨帧最大距离（头像/名称）、精确键种数、出现帧数：")
        for (label, group) in byLabel.sorted(by: { $0.key < $1.key }) {
            var maxA = 0, maxN = 0
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    let d = group[i].fingerprint.distance(to: group[j].fingerprint)
                    intra.append((d.avatar, d.name))
                    maxA = max(maxA, d.avatar)
                    maxN = max(maxN, d.name)
                }
            }
            let keys = Set(group.compactMap(\.nameKey)).count
            let sel = group.contains(where: \.selected) ? "（含选中态）" : ""
            print("  \(maxA)/\(maxN)  键×\(keys)  ×\(group.count)  「\(label)」\(sel)")
        }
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
        print("  最接近的不同会话：" + inter.prefix(3).map { "\($0.0)/\($0.1)「\($0.2)」vs「\($0.3)」" }.joined(separator: "；"))

        // 2. 名称精确键
        var keyOwners: [NameKey: Set<String>] = [:]
        for s in samples { if let k = s.nameKey { keyOwners[k, default: []].insert(s.label) } }
        let collisions = keyOwners.values.filter { $0.count > 1 }
        let totalKeys = keyOwners.count
        let hits = samples.count - Set(samples.compactMap(\.nameKey)).count
        print("\n[名称精确键] 共 \(totalKeys) 个不同键，跨会话碰撞 \(collisions.count) 例\(collisions.isEmpty ? "" : "：\(collisions)")")
        print("  按帧顺序回放的缓存命中率：\(String(format: "%.1f%%", Double(hits) / Double(max(1, samples.count)) * 100))（首次出现记为未命中）")

        // 3. 名称宽哈希
        var wideIntra = 0
        for (_, g) in byLabel {
            for i in 0..<g.count { for j in (i + 1)..<g.count { wideIntra = max(wideIntra, DHash.distance(g[i].wide, g[j].wide)) } }
        }
        var wideInter: [(Int, Int, String, String)] = []
        for i in 0..<reps.count {
            for j in (i + 1)..<reps.count {
                guard let a = reps[i].1.first, let b = reps[j].1.first else { continue }
                wideInter.append((DHash.distance(a.wide, b.wide), abs(a.inkWidth - b.inkWidth), reps[i].0, reps[j].0))
            }
        }
        wideInter.sort { $0.0 < $1.0 }
        print("\n[名称宽哈希 33×8] 同会话最大距离 \(wideIntra)；最接近的不同会话（距离/宽度差 px）：")
        for p in wideInter.prefix(5) { print("  \(p.0)/\(p.1)  「\(p.2)」 vs 「\(p.3)」") }
    }

    /// 把连续相同的值压缩为“值×次数”
    static func compress(_ values: [String]) -> String {
        var out: [String] = []
        var last: String?
        var n = 0
        for v in values {
            if v == last { n += 1; continue }
            if let l = last { out.append(n > 1 ? "\(l)×\(n)" : l) }
            last = v
            n = 1
        }
        if let l = last { out.append(n > 1 ? "\(l)×\(n)" : l) }
        return out.joined(separator: " ")
    }
}
