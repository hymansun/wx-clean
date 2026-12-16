import Foundation
import Testing
@testable import MaskCore

@Suite("名称缓存")
struct NameCacheTests {
    func key(_ seed: Int) -> NameKey {
        var img = GrayImage(width: 16, height: 4, fill: 255)
        img[seed % 16, seed % 4] = 0
        img[(seed * 7) % 16, (seed + 1) % 4] = 0
        return NameKey(masked: img)!
    }

    @Test("命中与未命中")
    func lookup() {
        let cache = NameCache(capacity: 4)
        cache.insert(key(1), name: "群A")
        #expect(cache.lookup(key(1)) == "群A")
        #expect(cache.lookup(key(2)) == nil)
    }

    @Test("空名称也缓存，避免重复 OCR")
    func emptyName() {
        let cache = NameCache(capacity: 4)
        cache.insert(key(3), name: "")
        #expect(cache.lookup(key(3)) == "")
    }

    @Test("超容量淘汰最久未用")
    func eviction() {
        let cache = NameCache(capacity: 2)
        cache.insert(key(1), name: "1")
        cache.insert(key(2), name: "2")
        _ = cache.lookup(key(1))
        cache.insert(key(5), name: "5")
        #expect(cache.count == 2)
        #expect(cache.lookup(key(1)) == "1")
        #expect(cache.lookup(key(2)) == nil)
    }
}

@Suite("入口图标模板")
struct EntryTemplatesTests {
    let templates = EntryTemplates(wechatVersion: "4.1.13", officialAccounts: [0b1111_0000], serviceAccounts: [0b1111_0000_0011_1100])

    @Test("十六进制往返")
    func hexRoundTrip() {
        #expect(EntryTemplates.hex(0xAB) == "00000000000000ab")
        #expect(templates.hashes(for: .officialAccounts) == [0b1111_0000])
    }

    @Test("距离在阈值内且更接近某一类时判定")
    func classify() {
        #expect(templates.classify(0b1111_0000) == .officialAccounts)
        #expect(templates.classify(0b1111_0001) == .officialAccounts)
        #expect(templates.classify(0b1111_0000_0011_1100) == .serviceAccounts)
    }

    @Test("远离所有模板时不判定（同名好友的照片头像）")
    func farAway() {
        #expect(templates.classify(0xFFFF_FFFF_0000_0000) == nil)
    }

    @Test("与两类距离相同时不判定")
    func tie() {
        let t = EntryTemplates(wechatVersion: "", officialAccounts: [0b01], serviceAccounts: [0b10])
        #expect(t.classify(0b00) == nil)
    }

    @Test("空模板不判定")
    func empty() {
        #expect(EntryTemplates.empty.classify(0) == nil)
        #expect(EntryTemplates.empty.isEmpty)
    }

    @Test("可编解码")
    func codable() throws {
        let data = try JSONEncoder().encode(templates)
        #expect(try JSONDecoder().decode(EntryTemplates.self, from: data) == templates)
    }
}

@Suite("遮罩规划")
struct MaskPlannerTests {
    func row(_ y: Int, visibleHeight: Int = 60) -> ListRow {
        ListRow(
            index: y / 60,
            frame: PixelRect(x: 0, y: y, width: 200, height: 60),
            visible: PixelRect(x: 0, y: y, width: 200, height: visibleHeight),
            avatar: PixelRect(x: 6, y: y + 12, width: 36, height: 36),
            title: PixelRect(x: 50, y: y + 8, width: 120, height: 20),
            isRecognizable: true
        )
    }

    let bg = RGB(238, 238, 240)

    @Test("只遮挡命中规则的行")
    func plan() {
        let a = GroupRule(name: "群A")
        let rules = ActiveRules(config: MaskConfig(groupRules: [a]), now: Date())
        let recs = [
            RowRecognition(row: row(0), name: "公众号", entry: .officialAccounts, background: bg),
            RowRecognition(row: row(60), name: "群A", entry: nil, background: RGB(22, 172, 113)),
            RowRecognition(row: row(120), name: "群C", entry: nil, background: bg),
            RowRecognition(row: row(180), name: nil, entry: nil, background: bg),
        ]
        let masks = MaskPlanner.plan(recs, rules: rules)
        #expect(masks.map(\.rect.y) == [0, 60])
        #expect(masks[0].targets == [.entry(.officialAccounts)])
        #expect(masks[1].targets == [.group(a.id)])
        #expect(masks[1].color == RGB(22, 172, 113), "填充该行自身背景色")
    }

    @Test("规则为空或全局暂停时不遮挡")
    func noRules() {
        let recs = [RowRecognition(row: row(0), name: "公众号", entry: .officialAccounts, background: bg)]
        let paused = MaskConfig(globalPausedUntil: Date().addingTimeInterval(60))
        #expect(MaskPlanner.plan(recs, rules: ActiveRules(config: paused, now: Date())).isEmpty)
    }

    @Test("可见高度为 0 的行不遮挡")
    func invisible() {
        let rules = ActiveRules(config: MaskConfig(), now: Date())
        let recs = [RowRecognition(row: row(0, visibleHeight: 0), name: "公众号", entry: .officialAccounts, background: bg)]
        #expect(MaskPlanner.plan(recs, rules: rules).isEmpty)
    }
}
