import CoreGraphics
import Foundation
import Testing
@testable import MaskCore

@Suite("应用设置")
struct AppSettingsTests {
    func store() -> SettingsStore {
        SettingsStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("wxclean-test-\(UUID().uuidString)/config.json"))
    }

    @Test("保存后读回一致，文件仅本人可读写")
    func roundTrip() throws {
        let s = store()
        defer { try? FileManager.default.removeItem(at: s.url.deletingLastPathComponent()) }
        #expect(try s.load() == .missing)
        let settings = AppSettings(config: MaskConfig(globalPausedUntil: Date(timeIntervalSince1970: 1_800_000_000),
                                                      groupRules: [GroupRule(name: "项目群", enabled: false)]), trialVersions: ["9.9"])
        try s.save(settings)
        #expect(try s.load() == .loaded(settings))
        let mode = try FileManager.default.attributesOfItem(atPath: s.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("读取旧版设置文件时保留名单，后台遮挡默认开启")
    func migratesOldFile() throws {
        let s = store()
        defer { try? FileManager.default.removeItem(at: s.url.deletingLastPathComponent()) }
        let settings = AppSettings(config: MaskConfig(groupRules: [GroupRule(name: "项目群")]), trialVersions: ["9.9"], masksInBackground: false)
        try s.save(settings)
        #expect(try s.load() == .loaded(settings))
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: s.url)) as? [String: Any])
        json["masksInBackground"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: s.url)
        #expect(try s.load() == .loaded(AppSettings(config: settings.config, trialVersions: ["9.9"], masksInBackground: true)))
    }

    @Test("设置损坏时保留副本，不覆盖原文件")
    func damaged() throws {
        let s = store()
        defer { try? FileManager.default.removeItem(at: s.url.deletingLastPathComponent()) }
        try s.save(AppSettings())
        let broken = Data("{oops".utf8)
        try broken.write(to: s.url)
        guard case .damaged(let backup) = try s.load() else {
            Issue.record("应报告损坏")
            return
        }
        #expect(try Data(contentsOf: backup) == broken)
        #expect(try Data(contentsOf: s.url) == broken)
    }

    @Test("名单按行替换：去空行、去重，保留原规则状态")
    func groupText() {
        let a = GroupRule(name: "项目群", enabled: false)
        let config = MaskConfig(groupRules: [a, GroupRule(name: "旧群")])
        let next = config.replacingGroups(fromText: "\n 项目 群 \n新群\n\n新群\n🎉\n")
        #expect(next.groupRules.map(\.name) == ["项目 群", "新群"])
        #expect(next.groupRules.first?.id == a.id)
        #expect(next.groupRules.first?.enabled == false)
        #expect(config.addingGroup("旧群").groupRules.count == 2)
        #expect(config.addingGroup("新群").groupRules.count == 3)
    }

    @Test("截断名称末尾的省略号识别成几个点都能匹配，且不等于无省略号的群名")
    func truncatedNames() {
        #expect(NameNormalizer.matchKey("项目讨论…") == NameNormalizer.matchKey("项目讨论."))
        #expect(NameNormalizer.matchKey("项目讨论....") == NameNormalizer.matchKey("项目讨论..."))
        #expect(NameNormalizer.matchKey("项目讨论…") != NameNormalizer.matchKey("项目讨论"))
    }

    @Test("遮罩扣除上层窗口后只留下未重叠部分")
    func cutter() {
        let r = CGRect(x: 0, y: 0, width: 100, height: 60)
        #expect(RectCutter.subtract([], from: r) == [r])
        #expect(RectCutter.subtract([CGRect(x: 200, y: 0, width: 10, height: 10)], from: r) == [r])
        #expect(RectCutter.subtract([CGRect(x: -5, y: -5, width: 200, height: 200)], from: r).isEmpty)
        let holes = [CGRect(x: 40, y: 20, width: 20, height: 20), CGRect(x: 50, y: 30, width: 100, height: 100)]
        let parts = RectCutter.subtract(holes, from: r)
        let area = parts.reduce(0) { $0 + $1.width * $1.height }
        #expect(area == CGFloat(4200))  // 6000 − 400 − 1500 + 重叠 100
        #expect(!parts.contains { p in holes.contains { !$0.intersection(p).isEmpty } })
    }
}
