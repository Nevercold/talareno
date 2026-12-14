// SPDX-License-Identifier: MPL-2.0

import Foundation
import UserNotifications

/// Local reminders before a warranty ends. Permission is requested only when someone sets a
/// warranty date (HIG privacy.md: ask in context). Nothing leaves the device.
enum WarrantyReminders {
    static let leadDays = 30

    static func schedule(receiptID: UUID, until date: Date?, label: String) async {
        let center = UNUserNotificationCenter.current()
        let identifier = "warranty-\(receiptID.uuidString)"
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard let date,
              let fireDate = Calendar.current.date(byAdding: .day, value: -leadDays, to: date),
              fireDate > Date()
        else { return }

        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "Garantie läuft bald ab")
        content.body = String(localized: "Die Garantie für „\(label)“ endet am \(date.formatted(date: .long, time: .omitted)).")
        content.sound = .default
        var components = Calendar.current.dateComponents([.year, .month, .day], from: fireDate)
        components.hour = 10
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        try? await center.add(request)
    }
}
