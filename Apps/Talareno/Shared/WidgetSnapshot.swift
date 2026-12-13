// SPDX-License-Identifier: MPL-2.0
//
// Shared between the app and the widget extension.

import AppIntents
import Foundation

enum AppGroup {
    static let identifier = "group.digital.wltr.talareno"

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var defaults: UserDefaults? { UserDefaults(suiteName: identifier) }
}

/// Minimal, pre-formatted data for widgets (docs/architecture.md): the extension never opens the
/// database and needs no keys. Written by the app after every refresh.
struct WidgetSnapshot: Codable, Equatable {
    struct Payment: Codable, Equatable, Hashable {
        let name: String
        let date: Date
        let amountText: String
    }

    var updatedAt: Date
    var balanceText: String?
    var projectedText: String?
    var monthEnd: Date?
    var upcoming: [Payment]
    /// Discreet mode: widgets show no amounts.
    var discreet: Bool

    static let placeholder = WidgetSnapshot(
        updatedAt: Date(), balanceText: "2.345,67 €", projectedText: "1.120,40 €", monthEnd: Date(),
        upcoming: [Payment(name: "Miete", date: Date(), amountText: "−850,00 €")], discreet: false
    )

    private static var url: URL? { AppGroup.container?.appending(path: "widget-snapshot.json") }

    static func load() -> WidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    func save() {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: url, options: [.atomic])
        #endif
    }
}

/// Opens the app's quick-entry sheet – used by the Control Center control and the Action button.
/// Runs in the extension, so it only leaves a flag for the app to pick up.
struct OpenQuickEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Ausgabe schnell erfassen"
    static let description = IntentDescription("Öffnet Talareno direkt in der Schnellerfassung.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        AppGroup.defaults?.set(true, forKey: "pendingQuickEntry")
        return .result()
    }
}
