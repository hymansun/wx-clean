import Foundation

/// 左侧会话列表中的聚合入口。
public enum EntryKind: String, Codable, Sendable, CaseIterable {
    case officialAccounts   // 公众号
    case serviceAccounts    // 服务号

    public var displayName: String {
        switch self {
        case .officialAccounts: return "公众号"
        case .serviceAccounts: return "服务号"
        }
    }
}

public struct GroupRule: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    /// 绝对截止时间。nil 表示未暂停。
    public var pausedUntil: Date?

    public init(id: UUID = UUID(), name: String, enabled: Bool = true, pausedUntil: Date? = nil) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.pausedUntil = pausedUntil
    }

    public var matchKey: String { NameNormalizer.matchKey(name) }

    public func isActive(at now: Date) -> Bool {
        guard enabled else { return false }
        if let until = pausedUntil { return until <= now }
        return true
    }
}

public struct MaskConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var focusEnabled: Bool
    public var globalPausedUntil: Date?
    public var blockedEntries: Set<EntryKind>
    public var groupRulesEnabled: Bool
    public var groupRules: [GroupRule]

    public init(
        focusEnabled: Bool = true,
        globalPausedUntil: Date? = nil,
        blockedEntries: Set<EntryKind> = [.officialAccounts, .serviceAccounts],
        groupRulesEnabled: Bool = true,
        groupRules: [GroupRule] = []
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.focusEnabled = focusEnabled
        self.globalPausedUntil = globalPausedUntil
        self.blockedEntries = blockedEntries
        self.groupRulesEnabled = groupRulesEnabled
        self.groupRules = groupRules
    }
}

public enum MaskTarget: Hashable, Sendable {
    case entry(EntryKind)
    case group(UUID)
}

/// 某一时刻生效的规则快照。每帧构建一次，单行匹配为 O(1)。
public struct ActiveRules: Sendable {
    public let entries: Set<EntryKind>
    public let groupsByKey: [String: [UUID]]

    public init(config: MaskConfig, now: Date) {
        let globallyPaused = config.globalPausedUntil.map { $0 > now } ?? false
        guard config.focusEnabled, !globallyPaused else {
            entries = []
            groupsByKey = [:]
            return
        }
        entries = config.blockedEntries
        var map: [String: [UUID]] = [:]
        if config.groupRulesEnabled {
            for rule in config.groupRules where rule.isActive(at: now) {
                let key = rule.matchKey
                guard !key.isEmpty else { continue }
                map[key, default: []].append(rule.id)
            }
        }
        groupsByKey = map
    }

    public var isEmpty: Bool { entries.isEmpty && groupsByKey.isEmpty }

    public func isActive(_ target: MaskTarget) -> Bool {
        switch target {
        case .entry(let kind): return entries.contains(kind)
        case .group(let id): return groupsByKey.values.contains { $0.contains(id) }
        }
    }

    /// - Parameters:
    ///   - name: 会话名区域的 OCR 结果
    ///   - entryIcon: 头像与入口图标模板的匹配结果；nil 表示不是入口图标
    public func match(name: String, entryIcon: EntryKind?) -> Set<MaskTarget> {
        let key = NameNormalizer.matchKey(name)
        guard !key.isEmpty else { return [] }
        var hits = Set<MaskTarget>()
        if let kind = entryIcon, entries.contains(kind), key == NameNormalizer.matchKey(kind.displayName) {
            hits.insert(.entry(kind))
        }
        for id in groupsByKey[key] ?? [] {
            hits.insert(.group(id))
        }
        return hits
    }
}
