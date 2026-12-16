import CoreGraphics
import Foundation
import MaskCore
import Vision

public struct RecognizedText: Sendable {
    public let text: String
    public let confidence: Float
    /// 原图像素坐标，左上原点
    public let pixelRect: CGRect
}

public enum TextRecognizer {
    public enum Level: Sendable {
        case accurate
        case fast
    }

    /// 对图像指定区域做中文 OCR。先裁剪再识别，避免整窗参与计算。
    public static func recognize(_ image: CGImage, in region: CGRect? = nil, level: Level = .accurate) throws -> (lines: [RecognizedText], millis: Double) {
        let fullRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = (region ?? fullRect).integral.intersection(fullRect)
        guard !crop.isNull, crop.width >= 1, crop.height >= 1, let sub = image.cropping(to: crop) else { return ([], 0) }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == .accurate ? .accurate : .fast
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cgImage: sub, options: [:])
        let start = DispatchTime.now().uptimeNanoseconds
        try handler.perform([request])
        let millis = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000

        let w = CGFloat(sub.width), h = CGFloat(sub.height)
        let lines: [RecognizedText] = (request.results ?? []).compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            let bb = observation.boundingBox   // 归一化，左下原点
            let rect = CGRect(
                x: crop.minX + bb.minX * w,
                y: crop.minY + (1 - bb.maxY) * h,
                width: bb.width * w,
                height: bb.height * h
            )
            return RecognizedText(text: top.string, confidence: top.confidence, pixelRect: rect)
        }
        return (lines, millis)
    }

    /// 对 TextMask 输出的白底黑字名称图做 OCR，按横向顺序拼接；为空时返回 nil。
    public static func recognizeName(_ masked: GrayImage) -> String? {
        guard let image = ImageFiles.cgImage(from: masked), let result = try? recognize(image) else { return nil }
        let text = result.lines.sorted { $0.pixelRect.minX < $1.pixelRect.minX }.map(\.text).joined()
        return text.isEmpty ? nil : text
    }

    /// 用合成图触发一次识别，完成模型加载。返回耗时（毫秒）。
    public static func warmUp() -> Double {
        var img = GrayImage(width: 160, height: 40, fill: 255)
        for y in 12..<28 { for x in stride(from: 20, to: 140, by: 9) { img[x, y] = 0; img[x + 1, y] = 0 } }
        let start = DispatchTime.now().uptimeNanoseconds
        _ = recognizeName(img)
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}
