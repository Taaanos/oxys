/// A value-type cache bounded by total byte cost.
/// It evicts least recently used entries first.
/// Lookup, insert, remove, and eviction run in amortized O(1) time.
public struct ByteBudgetCache<Key: Hashable, Value> {
    fileprivate struct Node {
        var key: Key
        var value: Value
        var cost: Int
        var prev: Int?
        var next: Int?
    }

    fileprivate enum Slot {
        case occupied(Node)
        case vacant
    }

    private var slots: [Slot] = []
    private var freeList: [Int] = []
    private var indexByKey: [Key: Int] = [:]
    private var head: Int?
    private var tail: Int?

    public private(set) var totalCost = 0
    public var budget: Int { didSet { evict() } }
    public var maxCount: Int? { didSet { evict() } }
    public let minimumEntries: Int

    public init(budget: Int, maxCount: Int? = nil, minimumEntries: Int = 0) {
        self.budget = budget
        self.maxCount = maxCount.map { max(0, $0) }
        self.minimumEntries = max(0, minimumEntries)
    }

    public var count: Int { indexByKey.count }

    /// Returns the value for `key` and marks it as most recently used.
    public mutating func value(for key: Key) -> Value? {
        guard let index = indexByKey[key], case .occupied(let node) = slots[index] else { return nil }
        moveToTail(index)
        return node.value
    }

    public func contains(_ key: Key) -> Bool { indexByKey[key] != nil }

    /// Stores `value` for `key`. Removes an existing entry for `key` first.
    /// When `minimumEntries` is 0, skips storing entries that exceed `budget` or a zero `maxCount`.
    public mutating func insert(_ value: Value, cost: Int, for key: Key) {
        remove(key)
        if minimumEntries == 0 {
            if cost > budget { return }
            if let maxCount, maxCount <= 0 { return }
        }
        let node = Node(key: key, value: value, cost: cost, prev: tail, next: nil)
        let index: Int
        if let recycled = freeList.popLast() {
            slots[recycled] = .occupied(node)
            index = recycled
        } else {
            index = slots.count
            slots.append(.occupied(node))
        }
        if let oldTail = tail, case .occupied(var tailNode) = slots[oldTail] {
            tailNode.next = index
            slots[oldTail] = .occupied(tailNode)
        } else {
            head = index
        }
        tail = index
        indexByKey[key] = index
        totalCost += cost
        evict()
    }

    public mutating func remove(_ key: Key) {
        guard let index = indexByKey[key] else { return }
        removeSlot(at: index)
        compactIfNeeded()
    }

    public mutating func removeAll() {
        slots.removeAll()
        freeList.removeAll()
        indexByKey.removeAll()
        head = nil
        tail = nil
        totalCost = 0
    }

    /// Keeps only the entries in `keys` and preserves their LRU order.
    public mutating func retain(_ keys: Set<Key>) {
        var cursor = head
        while let index = cursor {
            guard case .occupied(let node) = slots[index] else {
                head = nil
                tail = nil
                break
            }
            cursor = node.next
            if !keys.contains(node.key) {
                removeSlot(at: index)
            }
        }
        compactIfNeeded()
    }

    private mutating func moveToTail(_ index: Int) {
        guard tail != index, case .occupied(var node) = slots[index] else { return }
        let prevIndex = node.prev
        let nextIndex = node.next

        if let prevIndex, case .occupied(var prevNode) = slots[prevIndex] {
            prevNode.next = nextIndex
            slots[prevIndex] = .occupied(prevNode)
        } else {
            head = nextIndex
        }

        if let nextIndex, case .occupied(var nextNode) = slots[nextIndex] {
            nextNode.prev = prevIndex
            slots[nextIndex] = .occupied(nextNode)
        }

        node.prev = tail
        node.next = nil
        slots[index] = .occupied(node)

        if let oldTail = tail, case .occupied(var tailNode) = slots[oldTail] {
            tailNode.next = index
            slots[oldTail] = .occupied(tailNode)
        } else {
            head = index
        }
        tail = index
    }

    private mutating func removeSlot(at index: Int) {
        guard case .occupied(let node) = slots[index] else { return }
        if let prevIndex = node.prev, case .occupied(var prevNode) = slots[prevIndex] {
            prevNode.next = node.next
            slots[prevIndex] = .occupied(prevNode)
        } else {
            head = node.next
        }
        if let nextIndex = node.next, case .occupied(var nextNode) = slots[nextIndex] {
            nextNode.prev = node.prev
            slots[nextIndex] = .occupied(nextNode)
        } else {
            tail = node.prev
        }
        // Release retained key and value references immediately when evicted or removed.
        slots[index] = .vacant
        indexByKey.removeValue(forKey: node.key)
        totalCost -= node.cost
        freeList.append(index)
    }

    private mutating func evict() {
        let countLimit = maxCount.map { max(0, $0) } ?? .max
        while count > minimumEntries, totalCost > budget || count > countLimit, let oldest = head {
            guard case .occupied = slots[oldest] else {
                head = nil
                tail = nil
                break
            }
            removeSlot(at: oldest)
        }
        compactIfNeeded()
    }

    private mutating func compactIfNeeded() {
        let liveCount = indexByKey.count
        if liveCount == 0 {
            if !slots.isEmpty { slots.removeAll() }
            if !freeList.isEmpty { freeList.removeAll() }
            head = nil
            tail = nil
            return
        }
        // Reclaim vacant arena slots after large budget shrinks without risking O(N^2) churn.
        guard slots.count > 1024, liveCount * 4 < slots.count else { return }
        var compacted: [Slot] = []
        compacted.reserveCapacity(liveCount)
        var newIndexByKey: [Key: Int] = [:]
        newIndexByKey.reserveCapacity(liveCount)

        var cursor = head
        var newIndex = 0
        while let index = cursor {
            guard case .occupied(var node) = slots[index] else { break }
            cursor = node.next
            node.prev = newIndex > 0 ? newIndex - 1 : nil
            node.next = cursor != nil ? newIndex + 1 : nil
            newIndexByKey[node.key] = newIndex
            compacted.append(.occupied(node))
            newIndex += 1
        }
        slots = compacted
        freeList.removeAll()
        indexByKey = newIndexByKey
        head = compacted.isEmpty ? nil : 0
        tail = compacted.isEmpty ? nil : compacted.count - 1
    }
}

extension ByteBudgetCache: Sendable where Key: Sendable, Value: Sendable {}
extension ByteBudgetCache.Node: Sendable where Key: Sendable, Value: Sendable {}
extension ByteBudgetCache.Slot: Sendable where Key: Sendable, Value: Sendable {}
