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

    public struct ProbeRequest: Sendable, Equatable {
        public let name: String
        public let epoch: UInt64

        public init(name: String, epoch: UInt64) {
            self.name = name
            self.epoch = epoch
        }
    }

    public struct ProbeOutcome: Sendable, Equatable {
        public let name: String
        public let epoch: UInt64
        public let result: FileProbeResult

        public init(name: String, epoch: UInt64, result: FileProbeResult) {
            self.name = name
            self.epoch = epoch
            self.result = result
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

    private struct Entry: Sendable, Equatable {
        var phase: Phase
        var epoch: UInt64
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
    private var entries: [String: Entry] = [:]
    private var nextEpoch: UInt64 = 1

    public var tracked: [String: Phase] {
        entries.mapValues(\.phase)
    }

    public var isEmpty: Bool { entries.isEmpty }

    public init(settleIntervalMs: UInt64 = 250, zeroByteTimeoutMs: UInt64 = 5_000) {
        self.settleIntervalMs = settleIntervalMs
        self.zeroByteTimeoutMs = zeroByteTimeoutMs
    }

    private mutating func allocateEpoch() -> UInt64 {
        let epoch = nextEpoch
        nextEpoch &+= 1
        return epoch
    }

    /// Marks changed filenames for immediate probing and restarts any active stabilization window.
    public mutating func markChanged(_ names: [String], nowMs _: UInt64) -> [ProbeRequest] {
        var unique = Set<String>()
        for name in names where !name.isEmpty && !name.hasPrefix(".") {
            unique.insert(name)
        }
        return unique.sorted().map { name in
            let epoch = allocateEpoch()
            entries[name] = Entry(phase: .needsProbe, epoch: epoch)
            return ProbeRequest(name: name, epoch: epoch)
        }
    }

    /// Returns tracked filenames whose probe timer is due at `nowMs`, advancing their probe epoch.
    public mutating func dueRequests(at nowMs: UInt64) -> [ProbeRequest] {
        var due: [String] = []
        for (name, entry) in entries {
            switch entry.phase {
            case .needsProbe:
                due.append(name)
            case .waitingForBytes(_, let nextProbeAtMs):
                if nextProbeAtMs <= nowMs { due.append(name) }
            case .stabilizing(_, _, let nextProbeAtMs):
                if nextProbeAtMs <= nowMs { due.append(name) }
            }
        }
        return due.sorted().map { name in
            let epoch = allocateEpoch()
            entries[name]?.epoch = epoch
            return ProbeRequest(name: name, epoch: epoch)
        }
    }

    /// Applies probe results matching each file's current epoch and returns stabilized files plus the next wake delay.
    public mutating func applyProbeResults(
        _ results: [ProbeOutcome],
        nowMs: UInt64
    ) -> Output {
        var ready: [ReadyFile] = []

        for outcome in results {
            guard var entry = entries[outcome.name], entry.epoch == outcome.epoch else { continue }
            switch (entry.phase, outcome.result) {
            case (_, .missingOrUnsupported):
                entries.removeValue(forKey: outcome.name)

            case (.waitingForBytes(let firstSeenMs, _), .emptyFile):
                if nowMs >= firstSeenMs &+ zeroByteTimeoutMs {
                    entries.removeValue(forKey: outcome.name)
                } else {
                    let next = nowMs &+ max(settleIntervalMs, 1)
                    entry.phase = .waitingForBytes(firstSeenMs: firstSeenMs, nextProbeAtMs: next)
                    entries[outcome.name] = entry
                }

            case (.needsProbe, .emptyFile), (.stabilizing, .emptyFile):
                if zeroByteTimeoutMs == 0 {
                    entries.removeValue(forKey: outcome.name)
                } else {
                    let next = nowMs &+ max(settleIntervalMs, 1)
                    entry.phase = .waitingForBytes(firstSeenMs: nowMs, nextProbeAtMs: next)
                    entries[outcome.name] = entry
                }

            case (.needsProbe, .present(let snapshot)), (.waitingForBytes, .present(let snapshot)):
                if settleIntervalMs == 0 {
                    entries.removeValue(forKey: outcome.name)
                    ready.append(ReadyFile(name: outcome.name, snapshot: snapshot))
                } else {
                    entry.phase = .stabilizing(
                        snapshot: snapshot,
                        stableSinceMs: nowMs,
                        nextProbeAtMs: nowMs &+ settleIntervalMs
                    )
                    entries[outcome.name] = entry
                }

            case (.stabilizing(let previous, let stableSinceMs, _), .present(let snapshot)):
                if snapshot == previous {
                    let readyAtMs = stableSinceMs &+ settleIntervalMs
                    if nowMs >= readyAtMs {
                        entries.removeValue(forKey: outcome.name)
                        ready.append(ReadyFile(name: outcome.name, snapshot: snapshot))
                    } else {
                        entry.phase = .stabilizing(
                            snapshot: previous,
                            stableSinceMs: stableSinceMs,
                            nextProbeAtMs: readyAtMs
                        )
                        entries[outcome.name] = entry
                    }
                } else if settleIntervalMs == 0 {
                    entries.removeValue(forKey: outcome.name)
                    ready.append(ReadyFile(name: outcome.name, snapshot: snapshot))
                } else {
                    entry.phase = .stabilizing(
                        snapshot: snapshot,
                        stableSinceMs: nowMs,
                        nextProbeAtMs: nowMs &+ settleIntervalMs
                    )
                    entries[outcome.name] = entry
                }
            }
        }

        ready.sort { $0.name < $1.name }
        return Output(ready: ready, nextWakeDelayMs: nextWakeDelayMs(from: nowMs))
    }

    public mutating func remove(_ names: [String]) {
        for name in names {
            entries.removeValue(forKey: name)
        }
    }

    public mutating func reset() {
        entries.removeAll()
    }

    private func nextWakeDelayMs(from nowMs: UInt64) -> UInt64? {
        var minWake: UInt64?
        for entry in entries.values {
            let wakeAt: UInt64
            switch entry.phase {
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
