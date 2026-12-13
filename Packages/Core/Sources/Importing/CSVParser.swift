// SPDX-License-Identifier: MPL-2.0

import Foundation

/// RFC 4180-style CSV parser: quoted fields, `""` escapes, line breaks inside quotes,
/// CRLF/LF line endings, configurable delimiter.
enum CSVParser {
    static func parse(_ text: String, delimiter: Character, maxRows: Int) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character?

        func endField() {
            row.append(field)
            field = ""
        }
        func endRow() throws {
            endField()
            if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
            row = []
            if rows.count > maxRows { throw ImportError.tooManyRows(limit: maxRows) }
        }

        while let character = pending ?? iterator.next() {
            pending = nil
            if inQuotes {
                if character == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" {
                            field.append("\"")
                        } else {
                            inQuotes = false
                            pending = next
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
                continue
            }
            switch character {
            case "\"" where field.isEmpty:
                inQuotes = true
            case delimiter:
                endField()
            case "\n", "\r\n", "\r":
                try endRow()
            default:
                field.append(character)
            }
        }
        if inQuotes { throw ImportError.unterminatedQuote }
        if !field.isEmpty || !row.isEmpty { try endRow() }
        return rows
    }

    /// Picks the delimiter that yields the most consistent column count over the first lines.
    static func detectDelimiter(_ text: String) -> Character {
        let sample = text.split(whereSeparator: \.isNewline).prefix(40)
        var best: (delimiter: Character, score: Int) = (";", -1)
        for candidate: Character in [";", ",", "\t", "|"] {
            let counts = sample.map { line in line.filter { $0 == candidate }.count }.filter { $0 > 0 }
            guard let mostCommon = Dictionary(grouping: counts, by: { $0 }).max(by: { $0.value.count < $1.value.count }) else { continue }
            let score = mostCommon.value.count * 100 + mostCommon.key
            if score > best.score { best = (candidate, score) }
        }
        return best.delimiter
    }
}
