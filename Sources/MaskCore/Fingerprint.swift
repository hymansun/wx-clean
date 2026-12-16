/// 64 位差值哈希（dHash）：区域按面积平均缩到 9×8，比较水平相邻格。
/// 对整体明暗平移（选中、悬停导致的背景色变化）不敏感。
public enum DHash {
    /// - Parameter margin: 相邻格亮度差超过该值才记为 1，抑制近似均匀背景上的噪声翻转
    public static func compute(_ image: GrayImage, margin: Double = 2.0) -> UInt64 {
        bits(image, columns: 9, rows: 8, margin: margin).first ?? 0
    }

    /// 任意分辨率的差值哈希，共 (columns - 1) × rows 位，按 64 位打包。
    public static func bits(_ image: GrayImage, columns cols: Int, rows: Int, margin: Double = 2.0) -> [UInt64] {
        precondition(cols >= 2 && rows >= 1)
        let total = (cols - 1) * rows
        var words = [UInt64](repeating: 0, count: (total + 63) / 64)
        guard image.width > 0, image.height > 0 else { return words }
        var cells = [Double](repeating: 0, count: cols * rows)
        for cy in 0..<rows {
            let y0 = cy * image.height / rows
            let y1 = min(image.height, max(y0 + 1, (cy + 1) * image.height / rows))
            for cx in 0..<cols {
                let x0 = cx * image.width / cols
                let x1 = min(image.width, max(x0 + 1, (cx + 1) * image.width / cols))
                var sum = 0, n = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        sum += Int(image[x, y])
                        n += 1
                    }
                }
                cells[cy * cols + cx] = n > 0 ? Double(sum) / Double(n) : 0
            }
        }
        var bit = 0
        for cy in 0..<rows {
            for cx in 0..<(cols - 1) {
                if cells[cy * cols + cx + 1] - cells[cy * cols + cx] > margin {
                    words[bit / 64] |= (1 << UInt64(bit % 64))
                }
                bit += 1
            }
        }
        return words
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    /// 长度不同视为不可比，返回 Int.max
    public static func distance(_ a: [UInt64], _ b: [UInt64]) -> Int {
        guard a.count == b.count else { return Int.max }
        return zip(a, b).reduce(0) { $0 + ($1.0 ^ $1.1).nonzeroBitCount }
    }
}

/// 名称图精确键：二值化后裁到墨迹包围盒，对尺寸与位图做 FNV-1a 哈希。
/// 只有像素级一致才相等，因此作为缓存键时不会把两个不同名称混淆；
/// 渲染差异（如选中态抗锯齿）只会造成漏命中，代价是多一次 OCR。
public struct NameKey: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let hash: UInt64

    /// - Returns: 名称区没有墨迹时为 nil
    public init?(masked: GrayImage, threshold: UInt8 = 128) {
        guard let box = masked.inkBoundingBox(threshold: threshold) else { return nil }
        width = box.width
        height = box.height
        hash = Self.digest(masked, box: box, threshold: threshold)
    }

    static func digest(_ image: GrayImage, box: PixelRect, threshold: UInt8) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ byte: UInt8) {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        for v in [box.width, box.height] {
            for shift in stride(from: 0, to: 32, by: 8) { mix(UInt8(truncatingIfNeeded: v >> shift)) }
        }
        for y in box.y..<box.maxY {
            var byte: UInt8 = 0
            var n = 0
            for x in box.x..<box.maxX {
                byte = (byte << 1) | (image[x, y] < threshold ? 1 : 0)
                n += 1
                if n == 8 {
                    mix(byte)
                    byte = 0
                    n = 0
                }
            }
            if n > 0 { mix(byte << UInt8(8 - n)) }
        }
        return h
    }
}

/// 一行会话的指纹：头像区 + 会话名区。不含红点、时间和预览。
public struct RowFingerprint: Hashable, Sendable {
    public let avatar: UInt64
    public let name: UInt64

    public init(avatar: UInt64, name: UInt64) {
        self.avatar = avatar
        self.name = name
    }

    public init(avatarImage: GrayImage, nameImage: GrayImage) {
        self.init(avatar: DHash.compute(avatarImage), name: DHash.compute(nameImage))
    }

    public func distance(to other: RowFingerprint) -> (avatar: Int, name: Int) {
        (DHash.distance(avatar, other.avatar), DHash.distance(name, other.name))
    }
}

/// 以行指纹为键缓存识别结果（LRU）。会话重排时同一行换了位置，按指纹命中即可复用，不重复 OCR。
/// maxDistance 需由阶段 0 的实测分布确定：同一行在不同状态下的距离必须小于它，不同行之间的距离必须大于它。
public final class FingerprintCache<Value> {
    public let capacity: Int
    public let maxDistance: Int

    private struct Entry {
        var fingerprint: RowFingerprint
        var value: Value
        var lastUsed: UInt64
    }

    private var entries: [Entry] = []
    private var clock: UInt64 = 0

    public init(capacity: Int = 512, maxDistance: Int = 3) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.maxDistance = maxDistance
    }

    public var count: Int { entries.count }

    public func lookup(_ fingerprint: RowFingerprint) -> Value? {
        var bestIndex: Int?
        var bestScore = Int.max
        for (index, entry) in entries.enumerated() {
            let d = entry.fingerprint.distance(to: fingerprint)
            guard d.avatar <= maxDistance, d.name <= maxDistance else { continue }
            let score = d.avatar + d.name
            if score < bestScore {
                bestScore = score
                bestIndex = index
                if score == 0 { break }
            }
        }
        guard let index = bestIndex else { return nil }
        clock += 1
        entries[index].lastUsed = clock
        return entries[index].value
    }

    public func insert(_ fingerprint: RowFingerprint, value: Value) {
        clock += 1
        if let index = entries.firstIndex(where: { $0.fingerprint == fingerprint }) {
            entries[index].value = value
            entries[index].lastUsed = clock
            return
        }
        if entries.count >= capacity,
           let lru = entries.indices.min(by: { entries[$0].lastUsed < entries[$1].lastUsed }) {
            entries.remove(at: lru)
        }
        entries.append(Entry(fingerprint: fingerprint, value: value, lastUsed: clock))
    }

    public func removeAll() {
        entries.removeAll()
    }
}
