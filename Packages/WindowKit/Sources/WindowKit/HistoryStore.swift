/// Per-window state with least-recently-used eviction: setting a key (new or existing) makes it
/// the most recent, and the oldest key goes once there are more than `limit`.
struct HistoryStore<Key: Hashable> {
    let limit: Int
    private var values: [Key: WindowHistory] = [:]
    /// Keys from least to most recently set.
    private(set) var order: [Key] = []

    init(limit: Int) { self.limit = max(1, limit) }

    var count: Int { values.count }

    subscript(key: Key) -> WindowHistory? {
        get { values[key] }
        set {
            order.removeAll { $0 == key }
            guard let newValue else {
                values.removeValue(forKey: key)
                return
            }
            values[key] = newValue
            order.append(key)
            while order.count > limit {
                values.removeValue(forKey: order.removeFirst())
            }
        }
    }

    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }
}
