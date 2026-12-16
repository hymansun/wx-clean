/// 名称缓存：名称精确键 → OCR 得到的名称（空串表示识别为空）。LRU 淘汰。
/// 只在单一串行队列上使用，不跨隔离域共享。
public final class NameCache {
    public let capacity: Int

    private struct Entry {
        var name: String
        var lastUsed: UInt64
    }

    private var storage: [NameKey: Entry] = [:]
    private var clock: UInt64 = 0

    public init(capacity: Int = 512) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    public var count: Int { storage.count }

    public func lookup(_ key: NameKey) -> String? {
        guard var entry = storage[key] else { return nil }
        clock += 1
        entry.lastUsed = clock
        storage[key] = entry
        return entry.name
    }

    public func insert(_ key: NameKey, name: String) {
        clock += 1
        if storage[key] == nil, storage.count >= capacity,
           let oldest = storage.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            storage.removeValue(forKey: oldest)
        }
        storage[key] = Entry(name: name, lastUsed: clock)
    }

    public func removeAll() {
        storage.removeAll()
    }
}
