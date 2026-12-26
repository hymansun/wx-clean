import Foundation

/// 应用保存的全部设置
public struct AppSettings: Codable, Sendable, Equatable {
    public var config: MaskConfig
    /// 尚未列入已验证、但用户同意试用的微信版本
    public var trialVersions: Set<String>
    /// 微信不在前台但窗口可见时也遮挡
    public var masksInBackground: Bool

    public init(config: MaskConfig = MaskConfig(), trialVersions: Set<String> = [], masksInBackground: Bool = true) {
        self.masksInBackground = masksInBackground
        self.config = config
        self.trialVersions = trialVersions
    }

    /// 旧版设置文件没有 masksInBackground，按默认开启处理
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(config: try values.decode(MaskConfig.self, forKey: .config),
                  trialVersions: try values.decode(Set<String>.self, forKey: .trialVersions),
                  masksInBackground: try values.decodeIfPresent(Bool.self, forKey: .masksInBackground) ?? true)
    }
}

public extension MaskConfig {
    /// 名单文本，一行一个群名
    var groupListText: String { groupRules.map(\.name).joined(separator: "\n") }

    /// 用名单文本替换全部群规则。空行忽略；按匹配键去重；原有规则保留其 id、开关和暂停时间。
    func replacingGroups(fromText text: String) -> MaskConfig {
        let existing = Dictionary(groupRules.map { ($0.matchKey, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var next = self
        next.groupRules = text.split(whereSeparator: \.isNewline).compactMap { line in
            let name = line.trimmingCharacters(in: .whitespaces)
            let key = NameNormalizer.matchKey(name)
            guard !key.isEmpty, seen.insert(key).inserted else { return nil }
            var rule = existing[key] ?? GroupRule(name: name)
            rule.name = name
            return rule
        }
        return next
    }

    func addingGroup(_ name: String) -> MaskConfig {
        replacingGroups(fromText: groupListText + "\n" + name)
    }
}

/// 设置文件：原子写入、权限 0600。损坏时保留原文件副本并报告，不静默覆盖。
public struct SettingsStore: Sendable {
    public enum LoadResult: Sendable, Equatable {
        case loaded(AppSettings)
        case missing
        case damaged(backup: URL)
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() throws -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let data = try Data(contentsOf: url)
        if let settings = try? JSONDecoder().decode(AppSettings.self, from: data),
           settings.config.schemaVersion <= MaskConfig.currentSchemaVersion {
            return .loaded(settings)
        }
        let backup = url.deletingLastPathComponent().appendingPathComponent("config.damaged-\(UUID().uuidString.prefix(8)).json")
        try FileManager.default.copyItem(at: url, to: backup)
        return .damaged(backup: backup)
    }

    public func save(_ settings: AppSettings) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
