import Foundation
import Imaging

/// UserDefaults persistence for decoded frame and RAW cache budgets.
enum CacheSettings {
    static let prefetchBudgetMBKey = "prefetchBudgetMB"
    static let rawCacheCountKey = "rawCacheCount"
    static let automaticRawCount = 5

    static var automaticBudgetBytes: Int {
        FrameCacheBudgetGuidance.automaticBudgetBytes(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
    }

    static func memoryBudgetBytes(defaults: UserDefaults = .standard) -> Int {
        if let mb = defaults.object(forKey: prefetchBudgetMBKey) as? Int, mb > 0 {
            return mb << 20
        }
        return automaticBudgetBytes
    }

    static func rawCacheCount(defaults: UserDefaults = .standard) -> Int {
        if let count = defaults.object(forKey: rawCacheCountKey) as? Int, count > 0 {
            return count
        }
        return automaticRawCount
    }
}
