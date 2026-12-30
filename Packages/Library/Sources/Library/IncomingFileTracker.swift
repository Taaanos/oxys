import Foundation
import Sidecar

/// Pure state machine that waits for incoming files to settle before ingestion (B-08).
public struct IncomingFileTracker: Sendable, Equatable {
    public struct FileProbeSnapshot: Sendable, Equatable {
        public let format: PhotoFormat
        public let fileSize: Int
        public let modificationDate: Date
        public let signature: FileSignature

        public init(
            format: PhotoFormat,
            fileSize: Int,
            modificationDate: Date,
            signature: FileSignature
        ) {
            self.format = format
            self.fileSize = fileSize
            self.modificationDate = modificationDate
            self.signature = signature
        }
    }

    public enum FileProbeResult: Sendable, Equatable {
        case present(FileProbeSnapshot)
        case emptyFile
        case missingOrUnsupported
    }

    public enum Phase: Sendable, Equatable {
        case needsProbe
        case waitingForBytes(firstSeenMs: UInt64, nextProbeAtMs: UInt64)
        case stabilizing(snapshot: FileProbeSnapshot, stableSinceMs: UInt64, nextProbeAtMs: UInt64)
    }

    public struct ReadyFile: Sendable, Equatable {
        public let name: String
        public let snapshot: FileProbeSnapshot

        public init(name: String, snapshot: FileProbeSnapshot) {
            self.name = name
            self.snapshot = snapshot
        }
    }

    public struct Output: Sendable, Equatable {
        public let ready: [ReadyFile]
        public let nextWakeDelayMs: UInt64?

        public init(ready: [ReadyFile], nextWakeDelayMs: UInt64?) {
            self.ready = ready
            self.nextWakeDelayMs = nextWakeDelayMs
        }
    }

    public let settleIntervalMs: UInt64
    public let zeroByteTimeoutMs: UInt64
    public private(set) var tracked: [String: Phase] = [:]

    public var isEmpty: Bool { tracked.isEmpty }

    public init(settleIntervalMs: UInt64 = 250, zeroByteTimeoutMs: UInt64 = 5_000) {
        self.settleIntervalMs = settleIntervalMs
        self.zeroByteTimeoutMs = zeroByteTimeoutMs
    }

    /// Marks changed filenames for immediate probing and restarts any active stabilization window.
    public mutating func markChanged(_ names: [String], nowMs _: UInt64) -> [String] {
        var unique = Set<String>()
        for name in names where !name.isEmpty && !name.hasPrefix(".") {
            tracked[name] = .needsProbe
            unique.insert(name)
        }
        return unique.sorted()
    }

    /// Returns tracked filenames whose probe timer is due at `nowMs`.
    public func dueNames(at nowMs: UInt64) -> [String] {
        var due: [String] = []
        for (name, phase) in tracked {
            switch phase {
            case .needsProbe:
                due.append(name)
            case .waitingForBytes(_, let nextProbeAtMs):
                if nextProbeAtMs <= nowMs { due.append(name) }
            case .stabilizing(_, _, let nextProbeAtMs):
                if nextProbeAtMs <= nowMs { due.append(name) }
            }
        }
        return due.sorted()
    }

    /// Applies probe results and returns stabilized files plus the next wake delay.
    public mutating func applyProbeResults(
        _ results: [(name: String, result: FileProbeResult)],
        nowMs: UInt64
    ) -> Output {
        var ready: [ReadyFile] = []

        for (name, result) in results {
            guard let phase = tracked[name] else { continue }
            switch (phase, result) {
            case (_, .missingOrUnsupported):
                tracked.removeValue(forKey: name)

            case (.waitingForBytes(let firstSeenMs, _), .emptyFile):
                if nowMs >= firstSeenMs &+ zeroByteTimeoutMs {
                    tracked.removeValue(forKey: name)
                } else {
                    let next = nowMs &+ max(settleIntervalMs, 1)
                    tracked[name] = .waitingForBytes(firstSeenMs: firstSeenMs, nextProbeAtMs: next)
                }

            case (.needsProbe, .emptyFile), (.stabilizing, .emptyFile):
                if zeroByteTimeoutMs == 0 {
                    tracked.removeValue(forKey: name)
                } else {
                    let next = nowMs &+ max(settleIntervalMs, 1)
                    tracked[name] = .waitingForBytes(firstSeenMs: nowMs, nextProbeAtMs: next)
                }

            case (.needsProbe, .present(let snapshot)), (.waitingForBytes, .present(let snapshot)):
                if settleIntervalMs == 0 {
                    tracked.removeValue(forKey: name)
                    ready.append(ReadyFile(name: name, snapshot: snapshot))
                } else {
                    tracked[name] = .stabilizing(
                        snapshot: snapshot,
                        stableSinceMs: nowMs,
                        nextProbeAtMs: nowMs &+ settleIntervalMs
                    )
                }

            case (.stabilizing(let previous, let stableSinceMs, _), .present(let snapshot)):
                if snapshot == previous {
                    let readyAtMs = stableSinceMs &+ settleIntervalMs
                    if nowMs >= readyAtMs {
                        tracked.removeValue(forKey: name)
                        ready.append(ReadyFile(name: name, snapshot: snapshot))
                    } else {
                        tracked[name] = .stabilizing(
                            snapshot: previous,
                            stableSinceMs: stableSinceMs,
                            nextProbeAtMs: readyAtMs
                        )
                    }
                } else if settleIntervalMs == 0 {
                    tracked.removeValue(forKey: name)
                    ready.append(ReadyFile(name: name, snapshot: snapshot))
                } else {
                    tracked[name] = .stabilizing(
                        snapshot: snapshot,
                        stableSinceMs: nowMs,
                        nextProbeAtMs: nowMs &+ settleIntervalMs
                    )
                }
            }
        }

        ready.sort { $0.name < $1.name }
        return Output(ready: ready, nextWakeDelayMs: nextWakeDelayMs(from: nowMs))
    }

    public mutating func remove(_ names: [String]) {
        for name in names {
            tracked.removeValue(forKey: name)
        }
    }

    public mutating func reset() {
        tracked.removeAll()
    }

    private func nextWakeDelayMs(from nowMs: UInt64) -> UInt64? {
        var minWake: UInt64?
        for phase in tracked.values {
            let wakeAt: UInt64
            switch phase {
            case .needsProbe:
                wakeAt = nowMs
            case .waitingForBytes(_, let nextProbeAtMs):
                wakeAt = nextProbeAtMs
            case .stabilizing(_, _, let nextProbeAtMs):
                wakeAt = nextProbeAtMs
            }
            let delay = wakeAt > nowMs ? wakeAt - nowMs : 0
            if let current = minWake {
                minWake = min(current, delay)
            } else {
                minWake = delay
            }
        }
        return minWake
    }
}
