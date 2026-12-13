// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Entry point for file imports: picks CAMT (XML) or CSV by content, not by file extension.
public enum StatementImporter {
    public enum Format: Sendable, Equatable {
        case csv
        case camt
    }

    public static func detectFormat(_ data: Data) -> Format {
        let head = String(decoding: data.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        return head.hasPrefix("<") ? .camt : .csv
    }

    public static func read(_ data: Data, options: ImportOptions = ImportOptions()) throws -> ImportResult {
        switch detectFormat(data) {
        case .camt: try CAMTImporter.read(data, options: options)
        case .csv: try CSVImporter.read(data, options: options)
        }
    }

    /// Removes transactions whose fingerprint is already known (re-import of an overlapping export).
    public static func newTransactions(in result: ImportResult, knownFingerprints: Set<String>) -> [ImportedTransaction] {
        result.transactions.filter { !knownFingerprints.contains($0.fingerprint) }
    }
}
