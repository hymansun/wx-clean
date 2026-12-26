import CoreGraphics
import Testing
@testable import MaskCore

@Suite("后台悬停判断")
struct HoverRuleTests {
    let target = CGRect(x: 100, y: 100, width: 800, height: 700)
    let cover = CGRect(x: 500, y: 0, width: 600, height: 900)

    func hovering(_ x: Double, _ y: Double, down: Bool = false, was: Bool = false) -> Bool {
        HoverRule.isHovering(cursor: CGPoint(x: x, y: y), target: target, covering: [cover], buttonDown: down, wasHovering: was)
    }

    @Test("只有停在微信露出的部分才算")
    func visiblePart() {
        #expect(hovering(200, 200))
        #expect(!hovering(600, 200), "被其他窗口盖住")
        #expect(!hovering(50, 200), "窗口外")
    }

    @Test("按住鼠标期间保持原判断")
    func buttonDown() {
        #expect(hovering(200, 200, down: true, was: true))
        #expect(!hovering(200, 200, down: true, was: false), "拖着别的窗口经过时不提升")
    }
}
