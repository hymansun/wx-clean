import Testing
@testable import MaskCore

@Suite("名称规范化")
struct NameNormalizerTests {
    @Test("全角与半角括号视为相同")
    func fullWidthParentheses() {
        #expect(NameNormalizer.matchKey("示例财经（A-2B03群）") == NameNormalizer.matchKey("示例财经(A-2B03群)"))
    }

    @Test("全角字母数字折叠为半角")
    func fullWidthAlnum() {
        #expect(NameNormalizer.matchKey("ＶＩＰ群１") == "VIP群1")
    }

    @Test("剔除数字键帽 emoji，保留普通数字")
    func keycap() {
        #expect(NameNormalizer.displayKey("5️⃣示例团购vip云购") == "示例团购vip云购")
        #expect(NameNormalizer.displayKey("2024届校友") == "2024届校友")
    }

    @Test("剔除 ZWJ 组合、旗帜、肤色修饰和文本样式符号")
    func emojiSequences() {
        #expect(NameNormalizer.displayKey("👨‍👩‍👧家庭群") == "家庭群")
        #expect(NameNormalizer.displayKey("🇨🇳中国") == "中国")
        #expect(NameNormalizer.displayKey("👍🏽点赞群") == "点赞群")
        #expect(NameNormalizer.displayKey("☀️晨跑") == "晨跑")
        #expect(NameNormalizer.displayKey("☀晨跑") == "晨跑")
    }

    @Test("ASCII 符号不当作 emoji")
    func asciiSymbolsKept() {
        #expect(NameNormalizer.displayKey("C#开发群") == "C#开发群")
        #expect(NameNormalizer.displayKey("A*B") == "A*B")
        #expect(NameNormalizer.displayKey("©版权群") == "©版权群")
    }

    @Test("空白：展示键折叠，匹配键全部去除")
    func whitespace() {
        #expect(NameNormalizer.displayKey("  A \u{3000} B  ") == "A B")
        #expect(NameNormalizer.matchKey("项目 群") == NameNormalizer.matchKey("项目群"))
    }

    @Test("相似名不相等")
    func similarNamesDiffer() {
        #expect(NameNormalizer.matchKey("项目群") != NameNormalizer.matchKey("项目群二期"))
    }

    @Test("只有 emoji 的名称规范化后为空")
    func emojiOnly() {
        #expect(NameNormalizer.matchKey("🎉🎉").isEmpty)
    }

    @Test("保留大小写")
    func caseKept() {
        #expect(NameNormalizer.matchKey("VIP群") != NameNormalizer.matchKey("vip群"))
    }
}
