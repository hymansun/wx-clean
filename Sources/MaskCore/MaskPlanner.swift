/// 一行的识别结果
public struct RowRecognition: Sendable, Equatable {
    public let row: ListRow
    /// OCR 名称；识别失败或为空时为 nil（不遮挡）
    public let name: String?
    public let entry: EntryKind?
    public let background: RGB
    /// 标题不可见时，由头像比对得到的目标
    public let remembered: Set<MaskTarget>

    public init(row: ListRow, name: String?, entry: EntryKind?, background: RGB, remembered: Set<MaskTarget> = []) {
        self.row = row
        self.name = name
        self.entry = entry
        self.background = background
        self.remembered = remembered
    }
}

/// 一块遮罩：像素坐标（相对采集图像，左上原点）与填充色
public struct MaskRect: Sendable, Equatable {
    public let rect: PixelRect
    public let color: RGB
    public let targets: Set<MaskTarget>
}

public enum MaskPlanner {
    /// 只遮挡识别出名称且命中规则的行；遮罩范围为该行与列表可见区的交集，填充该行背景色。
    public static func plan(_ recognitions: [RowRecognition], rules: ActiveRules) -> [MaskRect] {
        guard !rules.isEmpty else { return [] }
        return recognitions.compactMap { r in
            guard r.row.visible.width > 0, r.row.visible.height > 0 else { return nil }
            let hits = r.name.map { rules.match(name: $0, entryIcon: r.entry) } ?? r.remembered.filter(rules.isActive)
            guard !hits.isEmpty else { return nil }
            return MaskRect(rect: r.row.visible, color: r.background, targets: hits)
        }
    }
}
