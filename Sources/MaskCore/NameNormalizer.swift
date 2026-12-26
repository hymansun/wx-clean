import Foundation

/// 会话名规范化。名单与 OCR 结果两侧必须使用同一套函数，才能保证可比。
public enum NameNormalizer {
    /// 展示给用户的“实际参与匹配的名称”：
    /// NFKC（折叠全角/半角、兼容字符）→ 剔除 emoji → 连续空白折叠为一个空格 → 去首尾空白。
    public static func displayKey(_ raw: String) -> String {
        let nfkc = raw.precomposedStringWithCompatibilityMapping
        var out = ""
        out.reserveCapacity(nfkc.count)
        var lastWasSpace = false
        for ch in nfkc {
            if isEmoji(ch) { continue }
            if ch.isWhitespace {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(ch)
                lastWasSpace = false
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 匹配键：在 displayKey 基础上去掉全部空白。
    /// 原因：OCR 对中文之间的空格输出不稳定（阶段 0 发现项，待写回需求文档）。
    /// 末尾的点统一为三个：被截断的名称以省略号结尾，OCR 读成几个点不固定。
    public static func matchKey(_ raw: String) -> String {
        let key = String(displayKey(raw).filter { !$0.isWhitespace })
        guard key.hasSuffix(".") else { return key }
        let body = String(key.reversed().drop { $0 == "." }.reversed())
        return body.isEmpty ? key : body + "..."
    }

    /// 判断一个字素簇是否为 emoji（含数字键帽、ZWJ 组合、旗帜、肤色修饰）。
    /// ASCII 数字、#、* 本身不算 emoji，只有组成键帽序列时才剔除。
    static func isEmoji(_ ch: Character) -> Bool {
        let scalars = Array(ch.unicodeScalars)
        guard let first = scalars.first else { return false }
        if scalars.contains(where: { $0.value == 0x20E3 }) { return true }            // 键帽 5️⃣
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
        let hasNonASCIIEmoji = scalars.contains { $0.properties.isEmoji && $0.value > 0x7F }
        if hasNonASCIIEmoji && scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x200D }) {
            return true                                                                // ☀️、ZWJ 序列
        }
        // 默认文本样式的符号类 emoji（如 ☀ U+2600、✈ U+2708）。© ® 等 Latin-1 符号保留。
        if scalars.count == 1, first.properties.isEmoji, first.value >= 0x2190 { return true }
        return false
    }
}
