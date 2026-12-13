// SPDX-License-Identifier: MPL-2.0

import Foundation

/// A JSON value that round-trips integers exactly (amounts are Int64 minor units).
public enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .int(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    static func object(fromJSON data: Data) throws -> [String: JSONValue] {
        guard case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw SyncError.malformedPayload
        }
        return fields
    }

    static func json(fromObject fields: [String: JSONValue]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(JSONValue.object(fields))
    }
}

public enum SyncError: Error, Equatable, Sendable {
    case malformedPayload
    case unknownRecordType(String)
    case malformedRecordName(String)
    case missingKey(UUID)
}

/// What is encrypted into the record: all fields plus one clock per field.
struct RecordPayload: Codable, Equatable {
    var version: Int = 1
    var fields: [String: JSONValue]
    var clocks: [String: String]
}

enum FieldMerge {
    /// Last-writer-wins per field. A field present on only one side is taken from that side.
    /// Ties (identical clocks) keep the local value – both sides then converge after upload.
    static func merge(
        local: [String: JSONValue], localClocks: [String: HybridLogicalClock],
        remote: [String: JSONValue], remoteClocks: [String: HybridLogicalClock],
        now: Date
    ) -> (fields: [String: JSONValue], clocks: [String: HybridLogicalClock]) {
        var fields: [String: JSONValue] = [:]
        var clocks: [String: HybridLogicalClock] = [:]
        for key in Set(local.keys).union(remote.keys) {
            let localClock = localClocks[key]
            let remoteClock = remoteClocks[key]?.clamped(now: now)
            switch (local[key], remote[key]) {
            case let (l?, nil):
                fields[key] = l
                clocks[key] = localClock
            case let (nil, r?):
                fields[key] = r
                clocks[key] = remoteClock
            case let (l?, r?):
                if let remoteClock, localClock.map({ remoteClock > $0 }) ?? true {
                    fields[key] = r
                    clocks[key] = remoteClock
                } else {
                    fields[key] = l
                    clocks[key] = localClock
                }
            case (nil, nil):
                break
            }
        }
        return (fields, clocks)
    }

    /// Clocks for an upload: fields that differ from the last server-confirmed state get a new
    /// tick, unchanged fields keep their clock.
    static func clocksForUpload(
        current: [String: JSONValue], lastSynced: [String: JSONValue]?, previousClocks: [String: HybridLogicalClock],
        tick: () -> HybridLogicalClock
    ) -> [String: HybridLogicalClock] {
        var clocks: [String: HybridLogicalClock] = [:]
        var fresh: HybridLogicalClock?
        for (key, value) in current {
            if let previous = previousClocks[key], lastSynced?[key] == value {
                clocks[key] = previous
            } else {
                if fresh == nil { fresh = tick() }
                clocks[key] = fresh
            }
        }
        return clocks
    }

    static func encodeClocks(_ clocks: [String: HybridLogicalClock]) -> [String: String] {
        clocks.mapValues(\.description)
    }

    static func decodeClocks(_ strings: [String: String]) -> [String: HybridLogicalClock] {
        strings.compactMapValues(HybridLogicalClock.init)
    }
}
