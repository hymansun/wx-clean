import Foundation
import Testing
@testable import MaskCore

@Suite("规则与暂停")
struct RulesTests {
    /// 14:00 作为基准时间
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }

    @Test("入口需同时满足名称与图标")
    func entryNeedsIcon() {
        let rules = ActiveRules(config: MaskConfig(), now: base)
        #expect(rules.match(name: "公众号", entryIcon: .officialAccounts) == [.entry(.officialAccounts)])
        #expect(rules.match(name: "服务号", entryIcon: .serviceAccounts) == [.entry(.serviceAccounts)])
        #expect(rules.match(name: "公众号", entryIcon: nil).isEmpty, "好友或群恰好叫“公众号”时不遮挡")
        #expect(rules.match(name: "公众号", entryIcon: .serviceAccounts).isEmpty)
    }

    @Test("入口开关互不影响")
    func entryToggles() {
        let config = MaskConfig(blockedEntries: [.serviceAccounts])
        let rules = ActiveRules(config: config, now: base)
        #expect(rules.match(name: "公众号", entryIcon: .officialAccounts).isEmpty)
        #expect(rules.match(name: "服务号", entryIcon: .serviceAccounts) == [.entry(.serviceAccounts)])
    }

    @Test("群名完整匹配，不做子串匹配")
    func groupExactMatch() {
        let a = GroupRule(name: "项目群")
        let rules = ActiveRules(config: MaskConfig(groupRules: [a]), now: base)
        #expect(rules.match(name: "项目群", entryIcon: nil) == [.group(a.id)])
        #expect(rules.match(name: "项目群二期", entryIcon: nil).isEmpty)
        #expect(rules.match(name: "新项目群", entryIcon: nil).isEmpty)
    }

    @Test("emoji 与全角差异不影响匹配")
    func groupNormalizedMatch() {
        let a = GroupRule(name: "5️⃣示例团购vip云购")
        let b = GroupRule(name: "示例财经（A-2B03群）")
        let rules = ActiveRules(config: MaskConfig(groupRules: [a, b]), now: base)
        #expect(rules.match(name: "示例团购vip云购", entryIcon: nil) == [.group(a.id)])
        #expect(rules.match(name: "示例财经(A-2B03群)", entryIcon: nil) == [.group(b.id)])
    }

    @Test("只含 emoji 的规则被忽略")
    func emptyKeyIgnored() {
        let rules = ActiveRules(config: MaskConfig(groupRules: [GroupRule(name: "🎉")]), now: base)
        #expect(rules.groupsByKey.isEmpty)
        #expect(rules.match(name: "", entryIcon: nil).isEmpty)
    }

    @Test("需求 2.3 示例：全局暂停与单条暂停相互独立")
    func pauseExample() {
        // 14:00 暂停群 A 30 分钟；14:05 全局暂停 5 分钟
        let a = GroupRule(name: "群A", pausedUntil: at(30))
        let b = GroupRule(name: "群B")
        let config = MaskConfig(globalPausedUntil: at(10), groupRules: [a, b])

        #expect(ActiveRules(config: config, now: at(7)).isEmpty, "全局暂停期间不遮挡任何目标")

        let at10 = ActiveRules(config: config, now: at(10))
        #expect(at10.entries == [.officialAccounts, .serviceAccounts])
        #expect(at10.match(name: "群B", entryIcon: nil) == [.group(b.id)])
        #expect(at10.match(name: "群A", entryIcon: nil).isEmpty, "群 A 到 14:30 才恢复")

        #expect(ActiveRules(config: config, now: at(30)).match(name: "群A", entryIcon: nil) == [.group(a.id)])
    }

    @Test("总开关与群聊开关")
    func masterSwitches() {
        let a = GroupRule(name: "群A")
        #expect(ActiveRules(config: MaskConfig(focusEnabled: false, groupRules: [a]), now: base).isEmpty)

        let groupsOff = ActiveRules(config: MaskConfig(groupRulesEnabled: false, groupRules: [a]), now: base)
        #expect(groupsOff.match(name: "群A", entryIcon: nil).isEmpty)
        #expect(groupsOff.match(name: "公众号", entryIcon: .officialAccounts) == [.entry(.officialAccounts)], "群聊开关不影响入口")
    }

    @Test("停用的规则不生效")
    func disabledRule() {
        let a = GroupRule(name: "群A", enabled: false)
        #expect(ActiveRules(config: MaskConfig(groupRules: [a]), now: base).match(name: "群A", entryIcon: nil).isEmpty)
    }

    @Test("配置可编解码")
    func codable() throws {
        let config = MaskConfig(globalPausedUntil: at(5), groupRules: [GroupRule(name: "群A", pausedUntil: at(30))])
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MaskConfig.self, from: data)
        #expect(decoded == config)
        #expect(decoded.schemaVersion == MaskConfig.currentSchemaVersion)
    }
}
