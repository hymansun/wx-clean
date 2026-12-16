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
    /// 只保留“低彩度且与背景亮度差足够大”的像素（黑字或选中行的白字）；
    /// emoji、名称后的蓝色图标、红点等彩色像素和背景一律置白。
    public static func render(
        _ image: RGBImage,
        rect: PixelRect,
        background: RGB,
        maxChroma: Int = 48,
        minContrast: Double = 40
    ) -> GrayImage {
        let r = rect.clamped(width: image.width, height: image.height)
        let bgLuma = background.luminance
        let fullContrast = max(bgLuma, 255 - bgLuma, 1)
        var out = [UInt8](repeating: 255, count: r.width * r.height)
        for y in 0..<r.height {
            for x in 0..<r.width {
                let c = image[r.x + x, r.y + y]
                guard c.chroma <= maxChroma else { continue }
                let contrast = abs(c.luminance - bgLuma)
                guard contrast >= minContrast else { continue }
                let darkness = min(1, contrast / fullContrast)
                out[y * r.width + x] = UInt8((255 * (1 - darkness)).rounded())
            }
        }
        return GrayImage(width: r.width, height: r.height, pixels: out)
    }
}
