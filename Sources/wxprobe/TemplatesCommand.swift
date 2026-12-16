import CoreGraphics
import Foundation
import MaskCore
import ProbeKit

/// templates <png>... --out <json> [--version 4.1.13]
/// 从样本中提取「公众号」「服务号」入口的头像 dHash 作为模板，并报告与其他头像的最小距离（V5）。
enum TemplatesCommand {
    static func run() {
        let files = arguments.dropFirst().filter { $0.hasSuffix(".png") }
        guard !files.isEmpty, let out = value(of: "--out") else { fail("用法：wxprobe templates <png>... --out <json> [--version 4.1.13]") }
        let scale = Analysis.double("--scale", 2)
        let cache = NameCache(capacity: 4096)
        var entry: [EntryKind: Set<UInt64>] = [:]
        var others: [(UInt64, String)] = []
        var ocrCount = 0

        for path in files {
            guard let cg = try? ImageFiles.readCGImage(URL(fileURLWithPath: path)) else { continue }
            let rgb = ImageFiles.rgbImage(from: cg)
            let gray = rgb.gray()
            guard let layout = ListLayoutDetector.detect(gray, scale: scale) else { continue }
            for row in layout.rows where row.isRecognizable {
                let bg = rgb.medianColor(in: layout.backgroundStrip(for: row)) ?? RGB(238, 238, 240)
                let masked = RowFingerprinter.nameImage(rgb, row: row, background: bg)
                guard let key = NameKey(masked: masked) else { continue }
                let name: String
                if let cached = cache.lookup(key) {
                    name = cached
                } else {
                    name = TextRecognizer.recognizeName(masked) ?? ""
                    cache.insert(key, name: name)
                    ocrCount += 1
                }
                let hash = DHash.compute(RowFingerprinter.avatarImage(gray, row: row))
                switch NameNormalizer.matchKey(name) {
                case "公众号": entry[.officialAccounts, default: []].insert(hash)
                case "服务号": entry[.serviceAccounts, default: []].insert(hash)
                default: others.append((hash, NameNormalizer.matchKey(name)))
                }
            }
        }

        print("样本 \(files.count) 帧，OCR \(ocrCount) 次，其他头像 \(others.count) 个")
        for kind in EntryKind.allCases {
            let hashes = entry[kind] ?? []
            let nearest = others.map { o in (hashes.map { DHash.distance($0, o.0) }.min() ?? Int.max, o.1) }.min { $0.0 < $1.0 }
            print("「\(kind.displayName)」模板 \(hashes.count) 个：\(hashes.map(EntryTemplates.hex).sorted().joined(separator: " "))")
            if let n = nearest { print("   与其他头像最小距离 \(n.0)（「\(n.1)」）") }
        }
        if let a = entry[.officialAccounts], let b = entry[.serviceAccounts] {
            let d = a.flatMap { x in b.map { DHash.distance(x, $0) } }.min() ?? -1
            print("「公众号」与「服务号」模板最小距离 \(d)")
        }

        let templates = EntryTemplates(
            wechatVersion: value(of: "--version") ?? "4.1.13",
            officialAccounts: (entry[.officialAccounts] ?? []).sorted(),
            serviceAccounts: (entry[.serviceAccounts] ?? []).sorted()
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(templates).write(to: URL(fileURLWithPath: out))
            print("已写入 \(out)")
        } catch {
            fail("写入失败：\(error)")
        }
    }
}
