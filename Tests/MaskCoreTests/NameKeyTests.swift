import Testing
@testable import MaskCore

@Suite("名称精确键与宽哈希")
struct NameKeyTests {
    /// 白底上画若干竖笔画，offset 为整体平移
    func strokes(_ xs: [(Int, Int)], offsetX: Int = 0, offsetY: Int = 0, width: Int = 120, height: Int = 24) -> GrayImage {
        var img = GrayImage(width: width, height: height, fill: 255)
        for (x0, w) in xs {
            for y in (4 + offsetY)..<(16 + offsetY) {
                for x in (x0 + offsetX)..<(x0 + offsetX + w) { img[x, y] = 20 }
            }
        }
        return img
    }

    let base: [(Int, Int)] = [(10, 3), (16, 6), (26, 2), (32, 5), (42, 3), (50, 4)]

    @Test("相同图像键相等")
    func identical() {
        #expect(NameKey(masked: strokes(base)) == NameKey(masked: strokes(base)))
    }

    @Test("整体平移后键相等（包围盒裁剪）")
    func translationInvariant() {
        #expect(NameKey(masked: strokes(base)) == NameKey(masked: strokes(base, offsetX: 7, offsetY: 3)))
    }

    @Test("单个像素差异即不相等")
    func singlePixel() {
        var b = strokes(base)
        b[30, 10] = 20
        #expect(NameKey(masked: strokes(base)) != NameKey(masked: b))
    }

    @Test("末字不同、总宽相同也不相等")
    func lastCharDiffers() {
        var other = base
        other[5] = (50, 2)
        other.append((53, 1))
        #expect(NameKey(masked: strokes(base)) != NameKey(masked: strokes(other)))
    }

    @Test("无墨迹返回 nil")
    func blank() {
        #expect(NameKey(masked: GrayImage(width: 10, height: 10, fill: 255)) == nil)
    }

    @Test("包围盒")
    func boundingBox() {
        #expect(strokes(base).inkBoundingBox() == PixelRect(x: 10, y: 4, width: 44, height: 12))
    }

    @Test("宽哈希：长度与 64 位版本一致")
    func wideBits() {
        #expect(DHash.bits(strokes(base), columns: 33, rows: 8).count == 4)   // 256 位
        #expect(DHash.bits(strokes(base), columns: 9, rows: 8) == [DHash.compute(strokes(base))])
        #expect(DHash.distance([1, 2], [1]) == Int.max)
    }
}
