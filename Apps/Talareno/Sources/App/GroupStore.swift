// SPDX-License-Identifier: MPL-2.0

import Encryption
import Foundation
import Importing
import Money
import Observation
import Splitting
import Storage

/// Groups and trips: state for the groups tab and all group actions.
@MainActor
@Observable
final class GroupStore {
    private(set) var groups: [GroupRecord] = []
    private unowned let model: AppModel
    private let keys: any KeyStore

    init(model: AppModel, keys: any KeyStore = KeychainKeyStore()) {
        self.model = model
        self.keys = keys
        refresh()
    }

    func refresh() {
        groups = (try? model.database.groups()) ?? []
    }

    // MARK: Snapshot of one group

    struct Detail {
        let group: GroupRecord
        let local: GroupLocal?
        let members: [GroupMember]
        let expenses: [GroupExpense]
        let trash: [GroupExpense]
        let settlements: [GroupSettlement]
        let balances: [MemberID: Money]
        let transfers: [Transfer]
        let total: Money

        func member(_ id: UUID?) -> GroupMember? { members.first { $0.id == id } }
        var me: GroupMember? { member(local?.myMemberID) }
    }

    func detail(_ groupID: UUID) -> Detail? {
        let db = model.database
        guard let group = try? db.groups(includeArchived: true).first(where: { $0.id == groupID }) else { return nil }
        let members = (try? db.members(of: groupID)) ?? []
        let all = (try? db.expenses(of: groupID, includeDeleted: true)) ?? []
        let expenses = all.filter { !$0.isDeleted }
        let settlements = (try? db.settlements(of: groupID)) ?? []
        let currency = group.currency

        let splitExpenses = expenses.compactMap { expense -> SplitExpense? in
            guard let rule = Self.decodeRule(expense.splitJSON), expense.currencyCode == currency.code else { return nil }
            return SplitExpense(payer: expense.payerID, amount: expense.amount, rule: rule)
        }
        let transfersMade = settlements.filter { $0.currencyCode == currency.code }.map { Transfer(from: $0.fromID, to: $0.toID, amount: $0.amount) }
        let balances = (try? Ledger.balances(expenses: splitExpenses, settlements: transfersMade, currency: currency)) ?? [:]
        let total = (try? Money.sum(splitExpenses.map(\.amount), currency: currency)) ?? .zero(currency)

        return Detail(
            group: group, local: try? db.groupLocal(groupID), members: members, expenses: expenses,
            trash: all.filter(\.isDeleted), settlements: settlements, balances: balances,
            transfers: Ledger.settle(balances, currency: currency), total: total
        )
    }

    // MARK: Actions

    /// Creates a group with its own content key (stored in the iCloud Keychain) and "me" as member.
    func createGroup(name: String, kind: GroupRecord.Kind, currency: Currency, myName: String) -> GroupRecord? {
        do {
            let key = ContentKey()
            try keys.save(key)
            let group = GroupRecord(name: name, kind: kind, symbol: kind.symbol, currency: currency, keyID: key.id)
            try model.database.createGroup(group, myName: myName)
            changed()
            return group
        } catch {
            model.show("Gruppe konnte nicht angelegt werden: \(error.localizedDescription)", isError: true)
            return nil
        }
    }

    func addPlaceholder(name: String, to groupID: UUID) {
        perform { try model.database.save(GroupMember(groupID: groupID, name: name)) }
    }

    func save(_ member: GroupMember) {
        perform { try model.database.save(member) }
    }

    func save(_ expense: GroupExpense) {
        perform { try model.database.save(expense) }
    }

    func setDeleted(_ deleted: Bool, expense: GroupExpense) {
        perform { try model.database.setDeleted(deleted, expense: expense.id) }
    }

    func recordPayment(_ transfer: Transfer, in groupID: UUID) {
        perform {
            try model.database.save(GroupSettlement(groupID: groupID, fromID: transfer.from, toID: transfer.to, amount: transfer.amount, date: BankDate.today.description))
        }
        model.show("Zahlung eingetragen")
    }

    func archive(_ group: GroupRecord, _ archived: Bool) {
        var group = group
        group.isArchived = archived
        perform { try model.database.save(group) }
    }

    /// Leaves a group on this device (the owner can delete the shared zone from the share settings).
    func leave(_ groupID: UUID) {
        perform { try model.database.removeGroupLocally(groupID) }
    }

    /// Marks which member this device's user is (after joining or for a placeholder).
    func setMe(_ memberID: UUID, in groupID: UUID) {
        do {
            var local = try model.database.groupLocal(groupID) ?? GroupLocal(groupID: groupID, myMemberID: nil, zoneOwnerName: nil)
            local.myMemberID = memberID
            try model.database.saveLocal(local)
            refresh()
        } catch {
            model.show("Speichern fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
        // Mark the member as "has the app" so others no longer see "ohne App".
        Task {
            guard let recordName = await model.cloud.currentUserRecordName(),
                  var member = try? model.database.members(of: groupID).first(where: { $0.id == memberID }),
                  member.userRecordName == nil
            else { return }
            member.userRecordName = recordName
            save(member)
        }
    }

    /// Adds "me" as a new member (when joining and no placeholder fits).
    func addMe(name: String, to groupID: UUID) {
        let member = GroupMember(groupID: groupID, name: name)
        perform { try model.database.save(member) }
        setMe(member.id, in: groupID)
    }

    // MARK: Helpers

    static func encodeRule(_ rule: SplitRule) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(rule)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func decodeRule(_ json: String) -> SplitRule? {
        try? JSONDecoder().decode(SplitRule.self, from: Data(json.utf8))
    }

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            changed()
        } catch {
            model.show("Speichern fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    private func changed() {
        model.cloud.localChangesDidHappen()
        refresh()
    }
}

extension GroupRecord.Kind {
    var title: String {
        switch self {
        case .trip: "Reise"
        case .household: "WG / Haushalt"
        case .couple: "Paar"
        case .other: "Sonstiges"
        }
    }

    var symbol: String {
        switch self {
        case .trip: "airplane"
        case .household: "house"
        case .couple: "heart"
        case .other: "person.3"
        }
    }
}
