import Testing
@testable import MaskCore

@Suite("行指纹与缓存")
struct FingerprintTests {
    /// 生成带图案的测试图：左暗右亮的竖条 + 一个方块
    func pattern(_ w: Int = 72, _ h: Int = 32, offset: Int = 0, brightness: Int = 0) -> GrayImage {
        var img = GrayImage(width: w, height: h, fill: 0)
        for y in 0..<h {
            for x in 0..<w {
                var v = 200
                if (x / 8) % 2 == 0 { v = 60 }
                if x > 20 + offset && x < 40 + offset && y > 8 && y < 24 { v = 20 }
                img[x, y] = UInt8(max(0, min(255, v + brightness)))
            }
        }
        return img
    }

    @Test("相同图像距离为 0")
    func identical() {
        #expect(DHash.distance(DHash.compute(pattern()), DHash.compute(pattern())) == 0)
    }

    @Test("整体明暗平移（选中/悬停背景）不改变哈希")
    func brightnessShift() {
        #expect(DHash.distance(DHash.compute(pattern()), DHash.compute(pattern(brightness: 15))) == 0)
    }

    @Test("均匀背景哈希为 0")
    func uniform() {
        #expect(DHash.compute(GrayImage(width: 50, height: 20, fill: 240)) == 0)
    }

    @Test("不同图案距离明显")
    func different() {
        var other = GrayImage(width: 72, height: 32, fill: 240)
        for y in 0..<32 { for x in 0..<72 where x > 50 { other[x, y] = 10 } }
        #expect(DHash.distance(DHash.compute(pattern()), DHash.compute(other)) > 10)
    }

    @Test("小尺寸图像不越界")
    func tinyImage() {
        _ = DHash.compute(GrayImage(width: 3, height: 2, fill: 9))
        _ = DHash.compute(GrayImage(width: 0, height: 0, pixels: []))
    }

    @Test("裁剪越界时被夹紧")
    func cropClamp() {
        let img = pattern(10, 10)
        let c = img.cropped(to: PixelRect(x: 8, y: 8, width: 5, height: 5))
        #expect(c.width == 2 && c.height == 2)
        #expect(c[0, 0] == img[8, 8])
    }

    @Test("缓存：精确命中、近似命中、远离不命中")
    func cacheLookup() {
        let cache = FingerprintCache<String>(capacity: 8, maxDistance: 3)
        let fp = RowFingerprint(avatar: 0b1111_0000, name: 0xFF00)
        cache.insert(fp, value: "群A")
        #expect(cache.lookup(fp) == "群A")
        #expect(cache.lookup(RowFingerprint(avatar: 0b1111_0001, name: 0xFF01)) == "群A")
        #expect(cache.lookup(RowFingerprint(avatar: 0b0000_1111, name: 0xFF00)) == nil, "头像差 8 位不应命中")
        #expect(cache.lookup(RowFingerprint(avatar: 0b1111_0000, name: 0x00FF)) == nil, "名称差 16 位不应命中")
    }

    @Test("缓存：选最近的候选")
    func cacheNearest() {
        let cache = FingerprintCache<String>(capacity: 8, maxDistance: 3)
        cache.insert(RowFingerprint(avatar: 0, name: 0b111), value: "远")
        cache.insert(RowFingerprint(avatar: 0, name: 0b1), value: "近")
        #expect(cache.lookup(RowFingerprint(avatar: 0, name: 0)) == "近")
    }

    @Test("缓存：超容量时淘汰最久未用")
    func cacheEviction() {
        let cache = FingerprintCache<Int>(capacity: 2, maxDistance: 0)
        let a = RowFingerprint(avatar: 1, name: 0), b = RowFingerprint(avatar: 2, name: 0), c = RowFingerprint(avatar: 4, name: 0)
        cache.insert(a, value: 1)
        cache.insert(b, value: 2)
        _ = cache.lookup(a)
        cache.insert(c, value: 3)
        #expect(cache.count == 2)
        #expect(cache.lookup(a) == 1)
        #expect(cache.lookup(b) == nil)
        #expect(cache.lookup(c) == 3)
    }

    @Test("缓存：重复插入覆盖值")
    func cacheOverwrite() {
        let cache = FingerprintCache<Int>(capacity: 2, maxDistance: 0)
        let a = RowFingerprint(avatar: 1, name: 0)
        cache.insert(a, value: 1)
        cache.insert(a, value: 9)
        #expect(cache.count == 1)
        #expect(cache.lookup(a) == 9)
    }
}
