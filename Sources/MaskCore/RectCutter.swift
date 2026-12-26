import CoreGraphics

/// 从矩形中扣除若干矩形，返回互不重叠的剩余部分
public enum RectCutter {
    public static func subtract(_ holes: [CGRect], from rect: CGRect) -> [CGRect] {
        holes.reduce([rect]) { parts, hole in parts.flatMap { cut($0, hole) } }.filter { !$0.isEmpty }
    }

    private static func cut(_ r: CGRect, _ hole: CGRect) -> [CGRect] {
        let h = r.intersection(hole)
        guard !h.isNull, !h.isEmpty else { return [r] }
        return [
            CGRect(x: r.minX, y: r.minY, width: r.width, height: h.minY - r.minY),
            CGRect(x: r.minX, y: h.maxY, width: r.width, height: r.maxY - h.maxY),
            CGRect(x: r.minX, y: h.minY, width: h.minX - r.minX, height: h.height),
            CGRect(x: h.maxX, y: h.minY, width: r.maxX - h.maxX, height: h.height),
        ].filter { $0.width > 0 && $0.height > 0 }
    }
}
