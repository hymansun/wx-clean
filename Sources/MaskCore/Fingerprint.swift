/// 64 位差值哈希（dHash）：区域按面积平均缩到 9×8，比较水平相邻格。
/// 对整体明暗平移（选中、悬停导致的背景色变化）不敏感。
public enum DHash {
    /// - Parameter margin: 相邻格亮度差超过该值才记为 1，抑制近似均匀背景上的噪声翻转
    public static func compute(_ image: GrayImage, margin: Double = 2.0) -> UInt64 {
        guard image.width > 0, image.height > 0 else { return 0 }
        let cols = 9, rows = 8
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
        var hash: UInt64 = 0
        var bit: UInt64 = 0
        for cy in 0..<rows {
            for cx in 0..<(cols - 1) {
                if cells[cy * cols + cx + 1] - cells[cy * cols + cx] > margin {
                    hash |= (1 << bit)
                }
                bit += 1
            }
        }
        return hash
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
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
