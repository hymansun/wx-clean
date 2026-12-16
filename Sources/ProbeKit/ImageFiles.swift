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

    /// 转为 8 位灰度。位图上下文的内存首行即图像顶行，因此结果为左上原点。
    public static func grayImage(from image: CGImage) -> GrayImage {
        let w = image.width, h = image.height
        var buffer = [UInt8](repeating: 0, count: w * h)
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return GrayImage(width: w, height: h, pixels: buffer)
    }
}
