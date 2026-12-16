import CoreGraphics
import Foundation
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
}
