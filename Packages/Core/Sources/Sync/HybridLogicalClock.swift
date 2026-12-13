// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Hybrid Logical Clock (Kulkarni et al.): wall-clock milliseconds + logical counter + node id.
/// Gives every field change a timestamp that is totally ordered across devices, even with
/// skewed clocks, and is used for last-writer-wins per field.
///
/// Serialised as a fixed-width string that sorts lexicographically in clock order:
/// `0001765600000000-00000-<node>`.
public struct HybridLogicalClock: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let wallMillis: Int64
    public let counter: UInt32
    public let node: String

    public init(wallMillis: Int64, counter: UInt32, node: String) {
        self.wallMillis = wallMillis
        self.counter = counter
        self.node = node
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.wallMillis, lhs.counter, lhs.node) < (rhs.wallMillis, rhs.counter, rhs.node)
    }

    public var description: String {
        String(format: "%016lld-%05u-%@", wallMillis, counter, node)
    }

    public init?(_ string: String) {
        let parts = string.split(separator: "-", maxSplits: 2)
        guard parts.count == 3, let wall = Int64(parts[0]), let counter = UInt32(parts[1]), !parts[2].isEmpty else { return nil }
        self.init(wallMillis: wall, counter: counter, node: String(parts[2]))
    }

    /// Defence against a peer (e.g. a manipulated group member) sending clocks far in the future,
    /// which would otherwise win every merge forever (docs/architecture.md).
    public func clamped(now: Date, maximumDrift: TimeInterval = 300) -> HybridLogicalClock {
        let limit = Int64((now.timeIntervalSince1970 + maximumDrift) * 1000)
        guard wallMillis > limit else { return self }
        return HybridLogicalClock(wallMillis: limit, counter: 0, node: node)
    }
}

/// Generates monotonically increasing clocks for this device.
public final class ClockGenerator: @unchecked Sendable {
    private let lock = NSLock()
    private var last: HybridLogicalClock
    public let node: String
    private let now: @Sendable () -> Date

    public init(node: String, last: HybridLogicalClock? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.node = node
        self.now = now
        self.last = last ?? HybridLogicalClock(wallMillis: 0, counter: 0, node: node)
    }

    public var current: HybridLogicalClock { lock.withLock { last } }

    /// New local event.
    public func tick() -> HybridLogicalClock {
        lock.withLock {
            let physical = Int64(now().timeIntervalSince1970 * 1000)
            if physical > last.wallMillis {
                last = HybridLogicalClock(wallMillis: physical, counter: 0, node: node)
            } else {
                last = HybridLogicalClock(wallMillis: last.wallMillis, counter: last.counter &+ 1, node: node)
            }
            return last
        }
    }

    /// Incorporates a clock received from another device (after clamping).
    public func observe(_ remote: HybridLogicalClock) {
        lock.withLock {
            let remote = remote.clamped(now: now())
            let physical = Int64(now().timeIntervalSince1970 * 1000)
            let wall = max(physical, last.wallMillis, remote.wallMillis)
            let counter: UInt32
            if wall == last.wallMillis, wall == remote.wallMillis {
                counter = max(last.counter, remote.counter) &+ 1
            } else if wall == last.wallMillis {
                counter = last.counter &+ 1
            } else if wall == remote.wallMillis {
                counter = remote.counter &+ 1
            } else {
                counter = 0
            }
            last = HybridLogicalClock(wallMillis: wall, counter: counter, node: node)
        }
    }
}
