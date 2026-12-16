/// 「公众号」「服务号」入口图标模板（头像区 9×8 dHash，已遮蔽右上角角标）。
/// 以十六进制字符串保存，避免 JSON 数字精度问题。按微信版本维护。
public struct EntryTemplates: Codable, Sendable, Equatable {
    public var wechatVersion: String
    public var officialAccounts: [String]
    public var serviceAccounts: [String]

    public init(wechatVersion: String, officialAccounts: [UInt64], serviceAccounts: [UInt64]) {
        self.wechatVersion = wechatVersion
        self.officialAccounts = officialAccounts.map(Self.hex)
        self.serviceAccounts = serviceAccounts.map(Self.hex)
    }

    public static let empty = EntryTemplates(wechatVersion: "", officialAccounts: [], serviceAccounts: [])

    public var isEmpty: Bool { officialAccounts.isEmpty && serviceAccounts.isEmpty }

    public func hashes(for kind: EntryKind) -> [UInt64] {
        let strings = kind == .officialAccounts ? officialAccounts : serviceAccounts
        return strings.compactMap { UInt64($0, radix: 16) }
    }

    /// 头像与某类模板的最小距离不超过 maxDistance，且严格小于与另一类模板的最小距离，才判定为该入口。
    public func classify(_ avatarHash: UInt64, maxDistance: Int = 2) -> EntryKind? {
        var best: (kind: EntryKind, distance: Int)?
        var runnerUp = Int.max
        for kind in EntryKind.allCases {
            let d = hashes(for: kind).map { DHash.distance($0, avatarHash) }.min() ?? Int.max
            if let b = best {
                if d < b.distance {
                    runnerUp = b.distance
                    best = (kind, d)
                } else {
                    runnerUp = min(runnerUp, d)
                }
            } else {
                best = (kind, d)
            }
        }
        guard let b = best, b.distance <= maxDistance, b.distance < runnerUp else { return nil }
        return b.kind
    }

    public static func hex(_ value: UInt64) -> String {
        let s = String(value, radix: 16)
        return String(repeating: "0", count: max(0, 16 - s.count)) + s
    }
}
