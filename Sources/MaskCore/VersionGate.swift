/// 只在已验证的微信版本上自动启用。版本号必须取自正在运行的进程，不能取 /Applications 中的副本。
public struct VersionGate: Sendable {
    public enum Status: String, Sendable {
        case verified = "已验证"
        case unverified = "未验证"
        case unknown = "未知"
    }

    public let verifiedVersions: Set<String>

    public init(verifiedVersions: Set<String>) {
        self.verifiedVersions = verifiedVersions
    }

    public static let `default` = VersionGate(verifiedVersions: ["4.1.13"])

    public func status(for version: String?) -> Status {
        guard let v = version?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return .unknown }
        return verifiedVersions.contains(v) ? .verified : .unverified
    }
}
