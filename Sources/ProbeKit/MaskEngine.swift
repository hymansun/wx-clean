import Foundation
import MaskCore

/// 一帧画面 → 布局、行识别、遮罩。只在单一串行队列上使用。
public final class MaskEngine {
    public struct Output {
        public let layout: ListLayout
        public let recognitions: [RowRecognition]
        public let masks: [MaskRect]
        public let ocrCount: Int
        public let cacheHits: Int
    }

    public var config: MaskConfig
    private let templates: EntryTemplates
    private let cache = NameCache(capacity: 512)
    private var avatars = AvatarMemory()

    public init(config: MaskConfig, templates: EntryTemplates) {
        self.config = config
        self.templates = templates
    }

    public var cachedNames: Int { cache.count }

    /// 应用包内的入口图标模板；缺失或损坏时为空模板（入口不会被判定）
    public static func bundledTemplates() -> EntryTemplates {
        guard let url = Bundle.main.url(forResource: "entry-templates", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let templates = try? JSONDecoder().decode(EntryTemplates.self, from: data)
        else { return .empty }
        return templates
    }

    public func analyze(_ image: RGBImage, gray: GrayImage, scale: Double, now: Date = Date()) -> Result<Output, ListLayoutDetector.Failure> {
        ListLayoutDetector.analyze(gray, scale: scale).map { layout in
            let rules = ActiveRules(config: config, now: now)
            var ocrCount = 0, cacheHits = 0
            let recognitions = layout.rows.filter { $0.visible.height > 0 }.map { row -> RowRecognition in
                let bg = image.medianColor(in: layout.backgroundStrip(for: row))
                    ?? RGB(layout.background, layout.background, layout.background)
                guard row.isTitleVisible else {
                    return RowRecognition(row: row, name: nil, entry: nil, background: bg,
                                          remembered: avatars.match(image: image, row: row))
                }
                let masked = RowFingerprinter.nameImage(image, row: row, background: bg)
                var name: String?
                if let key = NameKey(masked: masked) {
                    if let cached = cache.lookup(key) {
                        name = cached.isEmpty ? nil : cached
                        cacheHits += 1
                    } else {
                        name = TextRecognizer.recognizeName(masked)
                        cache.insert(key, name: name ?? "")
                        ocrCount += 1
                    }
                }
                let entry = entryKind(image: image, gray: gray, row: row, name: name)
                if row.isRecognizable, let name {
                    avatars.remember(rules.match(name: name, entryIcon: entry), image: image, row: row)
                }
                return RowRecognition(row: row, name: name, entry: entry, background: bg)
            }
            return Output(layout: layout, recognitions: recognitions, masks: MaskPlanner.plan(recognitions, rules: rules),
                          ocrCount: ocrCount, cacheHits: cacheHits)
        }
    }

    /// 头像完整时按图标模板判断。头像被裁时模板不可用：先用记住的头像，没有记录时暂按名称判定，头像完整露出后再校验。
    private func entryKind(image: RGBImage, gray: GrayImage, row: ListRow, name: String?) -> EntryKind? {
        if row.isRecognizable { return templates.classify(DHash.compute(RowFingerprinter.avatarImage(gray, row: row))) }
        for case .entry(let kind) in avatars.match(image: image, row: row) { return kind }
        guard let key = name.map(NameNormalizer.matchKey) else { return nil }
        return EntryKind.allCases.first { NameNormalizer.matchKey($0.displayName) == key }
    }
}
