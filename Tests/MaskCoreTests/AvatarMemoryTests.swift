import Foundation
import Testing
@testable import MaskCore

@Suite("残行头像比对")
struct AvatarMemoryTests {
    let bg = RGB(238, 238, 240)
    let target: Set<MaskTarget> = [.entry(.officialAccounts)]

    func row(visibleY: Int, visibleHeight: Int, top: Int = 0) -> ListRow {
        ListRow(index: 0, frame: PixelRect(x: 0, y: top, width: 100, height: 60),
                visible: PixelRect(x: 0, y: visibleY, width: 100, height: visibleHeight),
                avatar: PixelRect(x: 6, y: top + 12, width: 36, height: 36),
                title: PixelRect(x: 50, y: top + 8, width: 40, height: 20), isRecognizable: false)
    }

    func image(seed: Int, top: Int = 0) -> RGBImage {
        var img = RGBImage(width: 100, height: 120, fill: bg)
        for y in 0..<36 { for x in 0..<36 {
            let v = UInt8((x * seed + y * (seed + 4)) % 200 + 20)
            img[6 + x, top + 12 + y] = RGB(v, v / 2, 255 - v)
        } }
        return img
    }

    func memory() -> AvatarMemory {
        var m = AvatarMemory()
        m.remember(target, image: image(seed: 5), row: row(visibleY: 0, visibleHeight: 60))
        return m
    }

    @Test("上缘或下缘被裁、位置差 1 px 时仍能认出")
    func partial() {
        #expect(memory().match(image: image(seed: 5), row: row(visibleY: 30, visibleHeight: 30)) == target)
        #expect(memory().match(image: image(seed: 5), row: row(visibleY: 0, visibleHeight: 30)) == target)
        #expect(memory().match(image: image(seed: 5, top: 41), row: row(visibleY: 40, visibleHeight: 30, top: 40)) == target)
    }

    @Test("其他头像不命中")
    func other() {
        #expect(memory().match(image: image(seed: 11), row: row(visibleY: 30, visibleHeight: 30)).isEmpty)
    }

    @Test("露出太少时不判断；头像不完整时不记录")
    func limits() {
        #expect(memory().match(image: image(seed: 5), row: row(visibleY: 0, visibleHeight: 20)).isEmpty)
        var m = AvatarMemory()
        m.remember(target, image: image(seed: 5), row: row(visibleY: 30, visibleHeight: 30))
        #expect(m.count == 0)
    }

    @Test("规则停用后，记住的目标不再遮挡")
    func inactive() {
        let r = RowRecognition(row: row(visibleY: 30, visibleHeight: 30), name: nil, entry: nil, background: bg, remembered: target)
        #expect(MaskPlanner.plan([r], rules: ActiveRules(config: MaskConfig(), now: Date())).count == 1)
        #expect(MaskPlanner.plan([r], rules: ActiveRules(config: MaskConfig(blockedEntries: [.serviceAccounts]), now: Date())).isEmpty)
    }
}
