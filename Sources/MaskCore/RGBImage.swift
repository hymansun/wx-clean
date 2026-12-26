public struct RGB: Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// BT.601 亮度，0...255
    public var luminance: Double { 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b) }

    /// 彩度：最大通道减最小通道。黑白灰接近 0，emoji、图标、红点、绿色选中背景较大。
    public var chroma: Int { Int(max(r, g, b)) - Int(min(r, g, b)) }
}

/// RGBA 8 位图像，行优先，左上原点。
public struct RGBImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public private(set) var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width >= 0 && height >= 0 && pixels.count == width * height * 4, "像素数与尺寸不符")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: RGB) {
        var buffer = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: buffer.count, by: 4) {
            buffer[i] = fill.r
            buffer[i + 1] = fill.g
            buffer[i + 2] = fill.b
        }
        self.init(width: width, height: height, pixels: buffer)
    }

    public subscript(x: Int, y: Int) -> RGB {
        get {
            let i = (y * width + x) * 4
            return RGB(pixels[i], pixels[i + 1], pixels[i + 2])
        }
        set {
            let i = (y * width + x) * 4
            pixels[i] = newValue.r
            pixels[i + 1] = newValue.g
            pixels[i + 2] = newValue.b
        }
    }

    public func gray() -> GrayImage {
        var out = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let p = i * 4
            let l = 0.299 * Double(pixels[p]) + 0.587 * Double(pixels[p + 1]) + 0.114 * Double(pixels[p + 2])
            out[i] = UInt8(min(255, max(0, l.rounded())))
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    public func cropped(to rect: PixelRect) -> RGBImage {
        let r = rect.clamped(width: width, height: height)
        var out = [UInt8]()
        out.reserveCapacity(r.width * r.height * 4)
        for row in r.y..<r.maxY {
            let start = (row * width + r.x) * 4
            out.append(contentsOf: pixels[start..<(start + r.width * 4)])
        }
        return RGBImage(width: r.width, height: r.height, pixels: out)
    }

    /// 区域内逐通道中位数。用于取行背景色，对少量文字和图标不敏感。
    public func medianColor(in rect: PixelRect) -> RGB? {
        let r = rect.clamped(width: width, height: height)
        guard r.width > 0, r.height > 0 else { return nil }
        var rs = [UInt8](), gs = [UInt8](), bs = [UInt8]()
        rs.reserveCapacity(r.width * r.height)
        gs.reserveCapacity(r.width * r.height)
        bs.reserveCapacity(r.width * r.height)
        for y in r.y..<r.maxY {
            for x in r.x..<r.maxX {
                let c = self[x, y]
                rs.append(c.r)
                gs.append(c.g)
                bs.append(c.b)
            }
        }
        rs.sort()
        gs.sort()
        bs.sort()
        let mid = rs.count / 2
        return RGB(rs[mid], gs[mid], bs[mid])
    }
}

/// OCR 前的文字提取：输出白底黑字灰度图。
public enum TextMask {
    /// 1. 像素级：只保留“低彩度且与背景亮度差足够大”的像素（黑字或选中行的白字）。
    /// 2. 字段级（以空白列分隔的连续列）：
    ///    - 最大对比度不足的整段丢弃：右侧时间（「昨天 22:15」「星期四」）是浅色字。
    ///      普通行用 minPeakContrast；选中行（彩色背景）时间最高 95、群名约 121–135，
    ///      改用满对比度的 minPeakFractionOnColor；
    ///    - 彩色像素占比高的整段丢弃：emoji 的灰色描边彩度不足，单靠像素级过滤会残留成假字。
    public static func render(
        _ image: RGBImage,
        rect: PixelRect,
        background: RGB,
        maxChroma: Int = 48,
        minContrast: Double = 40,
        minPeakContrast: Double = 80,
        minPeakFractionOnColor: Double = 0.8,
        maxColoredFraction: Double = 0.3
    ) -> GrayImage {
        let r = rect.clamped(width: image.width, height: image.height)
        let bgLuma = background.luminance
        let fullContrast = max(bgLuma, 255 - bgLuma, 1)
        let textLevel: Double = background.chroma > maxChroma || bgLuma < 128 ? 255 : 0
        let requiredPeak = background.chroma > maxChroma ? fullContrast * minPeakFractionOnColor : minPeakContrast
        var out = [UInt8](repeating: 255, count: r.width * r.height)
        var inkCount = [Int](repeating: 0, count: r.width)
        var coloredCount = [Int](repeating: 0, count: r.width)
        var peak = [Double](repeating: 0, count: r.width)
        for y in 0..<r.height {
            for x in 0..<r.width {
                let c = image[r.x + x, r.y + y]
                let contrast = abs(c.luminance - bgLuma)
                let colored = isColored(c, background: background, textLevel: textLevel)
                if colored { coloredCount[x] += 1 }
                if colored || contrast >= minContrast { inkCount[x] += 1 }
                guard c.chroma <= maxChroma, contrast >= minContrast else { continue }
                peak[x] = max(peak[x], contrast)
                out[y * r.width + x] = UInt8((255 * (1 - min(1, contrast / fullContrast))).rounded())
            }
        }
        for run in LuminanceProfile.spans(inkCount.map(Double.init), where: { $0 > 0 }) {
            let ink = inkCount[run].reduce(0, +), colored = coloredCount[run].reduce(0, +)
            let isEmoji = Double(colored) > maxColoredFraction * Double(ink)
            guard isEmoji || (peak[run].max() ?? 0) < requiredPeak else { continue }
            for y in 0..<r.height { for x in run { out[y * r.width + x] = 255 } }
        }
        return GrayImage(width: r.width, height: r.height, pixels: out)
    }

    /// 文字及其抗锯齿边缘都落在“背景色—文字色”连线上；明显偏离连线的是彩色内容。
    static func isColored(_ c: RGB, background b: RGB, textLevel: Double) -> Bool {
        let d = [textLevel - Double(b.r), textLevel - Double(b.g), textLevel - Double(b.b)]
        let v = [Double(c.r) - Double(b.r), Double(c.g) - Double(b.g), Double(c.b) - Double(b.b)]
        let length = d[0] * d[0] + d[1] * d[1] + d[2] * d[2]
        let t = length > 0 ? min(1, max(0, (v[0] * d[0] + v[1] * d[1] + v[2] * d[2]) / length)) : 0
        return max(abs(v[0] - t * d[0]), abs(v[1] - t * d[1]), abs(v[2] - t * d[2])) > 24
    }
}
