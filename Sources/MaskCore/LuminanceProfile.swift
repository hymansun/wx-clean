/// 一段亮度近似恒定的区间，[start, end)
public struct ProfileRun: Sendable, Equatable {
    public let start: Int
    public let end: Int
    public let mean: Double

    public init(start: Int, end: Int, mean: Double) {
        self.start = start
        self.end = end
        self.mean = mean
    }

    public var length: Int { end - start }
}

/// 亮度剖面：用于定位会话列表的列边界和行边界（V2）。
public enum LuminanceProfile {
    /// 每一列在给定行范围内的平均灰度
    public static func columnMeans(_ image: GrayImage, rows: Range<Int>) -> [Double] {
        let r = rows.clamped(to: 0..<image.height)
        guard !r.isEmpty else { return [Double](repeating: 0, count: image.width) }
        var sums = [Int](repeating: 0, count: image.width)
        for y in r {
            let base = y * image.width
            for x in 0..<image.width { sums[x] += Int(image.pixels[base + x]) }
        }
        return sums.map { Double($0) / Double(r.count) }
    }

    /// 每一列在给定行范围内的灰度中位数（直方图法）。对选中行、悬停行和稀疏文字不敏感。
    public static func columnMedians(_ image: GrayImage, rows: Range<Int>) -> [UInt8] {
        let r = rows.clamped(to: 0..<image.height)
        var out = [UInt8](repeating: 0, count: image.width)
        guard !r.isEmpty else { return out }
        let half = (r.count + 1) / 2
        var hist = [Int](repeating: 0, count: 256)
        for x in 0..<image.width {
            for i in 0..<256 { hist[i] = 0 }
            for y in r { hist[Int(image.pixels[y * image.width + x])] += 1 }
            var acc = 0
            for v in 0..<256 {
                acc += hist[v]
                if acc >= half {
                    out[x] = UInt8(v)
                    break
                }
            }
        }
        return out
    }

    /// 每一行在给定列范围内的平均灰度
    public static func rowMeans(_ image: GrayImage, columns: Range<Int>) -> [Double] {
        let c = columns.clamped(to: 0..<image.width)
        guard !c.isEmpty else { return [Double](repeating: 0, count: image.height) }
        return (0..<image.height).map { y in
            let base = y * image.width
            var sum = 0
            for x in c { sum += Int(image.pixels[base + x]) }
            return Double(sum) / Double(c.count)
        }
    }

    /// 每一行中与背景灰度相差超过阈值的像素比例
    public static func inkFraction(_ image: GrayImage, columns: Range<Int>, background: UInt8, threshold: Int) -> [Double] {
        let c = columns.clamped(to: 0..<image.width)
        guard !c.isEmpty else { return [Double](repeating: 0, count: image.height) }
        let bg = Int(background)
        return (0..<image.height).map { y in
            let base = y * image.width
            var n = 0
            for x in c where abs(Int(image.pixels[base + x]) - bg) > threshold { n += 1 }
            return Double(n) / Double(c.count)
        }
    }

    /// 把相邻且与当前段均值相差不超过 tolerance 的值合并为一段；只返回长度不小于 minLength 的段。
    public static func runs(_ values: [Double], tolerance: Double, minLength: Int = 1) -> [ProfileRun] {
        var out: [ProfileRun] = []
        var start = 0
        var sum = 0.0
        for (i, v) in values.enumerated() {
            let count = i - start
            if count > 0, abs(v - sum / Double(count)) > tolerance {
                if count >= minLength { out.append(ProfileRun(start: start, end: i, mean: sum / Double(count))) }
                start = i
                sum = 0
            }
            sum += v
        }
        let count = values.count - start
        if count > 0, count >= minLength {
            out.append(ProfileRun(start: start, end: values.count, mean: sum / Double(count)))
        }
        return out
    }

    /// 取满足条件的连续区间，[start, end)
    public static func spans(_ values: [Double], where predicate: (Double) -> Bool, minLength: Int = 1) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        for (i, v) in values.enumerated() {
            if predicate(v) {
                if start == nil { start = i }
            } else if let s = start {
                if i - s >= minLength { out.append(s..<i) }
                start = nil
            }
        }
        if let s = start, values.count - s >= minLength { out.append(s..<values.count) }
        return out
    }
}
