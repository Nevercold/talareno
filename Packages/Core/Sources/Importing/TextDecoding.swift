// SPDX-License-Identifier: MPL-2.0

import Foundation

enum TextDecoding {
    /// Decodes bank exports: UTF-8 (with or without BOM), UTF-16 with BOM, otherwise Windows-1252
    /// (German banks still commonly export "ANSI").
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(data: data, encoding: .windowsCP1252)
    }
}
