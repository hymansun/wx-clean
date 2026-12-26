/// 记住已命中目标的头像（只在内存中）。行滚到列表边缘、标题被裁掉时无法 OCR，
/// 用露出的那部分头像与记住的头像逐像素比较，判断是不是同一个目标。
public struct AvatarMemory: Sendable {
    public static let maxMeanDifference = 12.0
    /// 露出的头像少于该像素行数时不判断
    public static let minStripRows = 8
    private static let inset = 4

    private var avatars: [Set<MaskTarget>: RGBImage] = [:]

    public init() {}

    public var count: Int { avatars.count }

    /// 仅在头像完整可见时记录
    public mutating func remember(_ targets: Set<MaskTarget>, image: RGBImage, row: ListRow) {
        guard !targets.isEmpty, row.visible.contains(row.avatar) else { return }
        avatars[targets] = image.cropped(to: row.avatar)
    }

    public func match(image: RGBImage, row: ListRow) -> Set<MaskTarget> {
        let scored = avatars.compactMap { targets, avatar in
            Self.difference(avatar, image: image, row: row).map { (targets, $0) }
        }
        guard let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= Self.maxMeanDifference else { return [] }
        return best.0
    }

    /// 露出部分的平均通道差；行位置取整可能差 1 px，上下各试 1 px 取最小。露出太少时为 nil。
    public static func difference(_ avatar: RGBImage, image: RGBImage, row: ListRow) -> Double? {
        let badgeX = Int(Double(avatar.width) * (1 - RowFingerprinter.badgeWidthFraction))
        let badgeY = Int(Double(avatar.height) * RowFingerprinter.badgeHeightFraction)
        let first = max(inset, row.visible.y - row.avatar.y + 1)
        let last = min(avatar.height - inset, row.visible.maxY - row.avatar.y - 1)
        guard last - first >= minStripRows, row.avatar.x >= 0, row.avatar.x + avatar.width <= image.width else { return nil }
        return (-1...1).compactMap { shift -> Double? in
            var sum = 0, n = 0
            for y in first..<last {
                let sy = row.avatar.y + y + shift
                guard sy >= 0, sy < image.height else { continue }
                for x in inset..<(avatar.width - inset) where !(x >= badgeX && y < badgeY) {
                    let a = avatar[x, y], b = image[row.avatar.x + x, sy]
                    sum += abs(Int(a.r) - Int(b.r)) + abs(Int(a.g) - Int(b.g)) + abs(Int(a.b) - Int(b.b))
                    n += 3
                }
            }
            return n > 0 ? Double(sum) / Double(n) : nil
        }.min()
    }
}
