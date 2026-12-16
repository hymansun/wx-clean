import CoreGraphics
import Foundation
import ImageIO
import MaskCore
import UniformTypeIdentifiers

public enum ImageFiles {
    public enum Failure: Error, CustomStringConvertible {
        case cannotCreate(URL)
        case cannotFinalize(URL)
        case cannotRead(URL)

        public var description: String {
            switch self {
            case .cannotCreate(let u): return "无法创建文件 \(u.path)"
            case .cannotFinalize(let u): return "无法写入文件 \(u.path)"
            case .cannotRead(let u): return "无法读取图片 \(u.path)"
            }
        }
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.cannotCreate(url)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure.cannotFinalize(url) }
    }

    public static func readCGImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure.cannotRead(url) }
        return image
    }

    /// 转为 RGBA。位图上下文的内存首行即图像顶行，因此结果为左上原点。
    public static func rgbImage(from image: CGImage) -> RGBImage {
        let w = image.width, h = image.height
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return RGBImage(width: w, height: h, pixels: buffer)
    }

    /// 灰度统一由 RGBImage.gray()（BT.601）得到，保证与 TextMask 的亮度口径一致。
    public static func grayImage(from image: CGImage) -> GrayImage {
        rgbImage(from: image).gray()
    }

    /// 灰度图转 CGImage，供 Vision 使用。
    public static func cgImage(from gray: GrayImage) -> CGImage? {
        guard gray.width > 0, gray.height > 0,
              let provider = CGDataProvider(data: Data(gray.pixels) as CFData)
        else { return nil }
        return CGImage(
            width: gray.width, height: gray.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: gray.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
