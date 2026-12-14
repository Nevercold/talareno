// SPDX-License-Identifier: MPL-2.0

import Encryption
import Foundation
import Importing
import Money
import Observation
import Splitting
import Storage
import Sync

/// Groups and trips: state for the groups tab and all group actions.
@MainActor
@Observable
final class GroupStore {
    private(set) var groups: [GroupRecord] = []
    /// Requests to join groups this user owns (from the system share sheet).
    private(set) var joinRequests: [GroupJoinRequest] = []
    /// Groups this user asked to join, waiting for the owner.
    private(set) var pendingJoins: [PendingJoin] = []
    private unowned let model: AppModel
    private let keys: any KeyStore

    init(model: AppModel, keys: any KeyStore = KeychainKeyStore()) {
        self.model = model
        self.keys = keys
        refresh()
    }

    func refresh() {
        groups = (try? model.database.groups()) ?? []
        joinRequests = (try? model.database.joinRequests()) ?? []
        pendingJoins = model.cloud.pendingJoins()
        publishIdentityIfNeeded()
        TripActivities.update(store: self)
    }

    /// This user's identity (synchronised through the iCloud Keychain).
    private var identity: MemberIdentity? { try? MemberIdentity.loadOrCreate(in: keys) }

    /// Puts this user's public key into their member entry in every group, so key rotations include them.
    private func publishIdentityIfNeeded() {
        guard let publicKey = identity?.publicKey else { return }
        for group in groups {
            guard let me = try? model.database.groupLocal(group.id)?.myMemberID,
                  var member = try? model.database.members(of: group.id).first(where: { $0.id == me }),
                  member.publicKey != publicKey
            else { continue }
            member.publicKey = publicKey
            try? model.database.save(member)
            model.cloud.localChangesDidHappen()
        }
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
        let summary: TripSummary?
        let joinRequests: [GroupJoinRequest]

        func member(_ id: UUID?) -> GroupMember? { members.first { $0.id == id } }
        var me: GroupMember? { member(local?.myMemberID) }
        var isOwner: Bool { local?.isOwner ?? true }
        var pot: GroupMember? { members.first(where: \.isPot) }
        /// Members who can take part in an expense (everyone but the pot).
        var people: [GroupMember] { members.filter { !$0.isPot } }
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
        let entries = expenses.compactMap { expense -> TripSummary.Entry? in
            guard let rule = Self.decodeRule(expense.splitJSON), expense.currencyCode == currency.code else { return nil }
            return TripSummary.Entry(title: expense.title, amount: expense.amount, payer: expense.payerID, rule: rule, date: expense.date, category: expense.categoryKey)
        }
        let transfersMade = settlements.filter { $0.currencyCode == currency.code }.map { Transfer(from: $0.fromID, to: $0.toID, amount: $0.amount) }
        let balances = (try? Ledger.balances(expenses: splitExpenses, settlements: transfersMade, currency: currency)) ?? [:]
        let total = (try? Money.sum(splitExpenses.map(\.amount), currency: currency)) ?? .zero(currency)

        return Detail(
            group: group, local: try? db.groupLocal(groupID), members: members, expenses: expenses,
            trash: all.filter(\.isDeleted), settlements: settlements, balances: balances,
            transfers: Ledger.settle(balances, currency: currency), total: total,
            summary: try? TripSummary.make(entries, currency: currency),
            joinRequests: joinRequests.filter { $0.groupID == groupID }
        )
    }

    // MARK: Actions

    /// Creates a group with its own content key (stored in the iCloud Keychain) and "me" as member.
    func createGroup(name: String, kind: GroupRecord.Kind, currency: Currency, myName: String) -> GroupRecord? {
        do {
            let key = ContentKey()
            try keys.save(key)
            let group = GroupRecord(name: name, kind: kind, symbol: kind.symbol, currency: currency, keyID: key.id)
            var me = try model.database.createGroup(group, myName: myName)
            me.publicKey = identity?.publicKey
            try model.database.save(me)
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

    /// Adds the shared pot ("Reisekasse"): members pay into it, expenses can be paid from it.
    func addPot(to groupID: UUID) {
        perform { try model.database.save(GroupMember(groupID: groupID, name: "Reisekasse", isPot: true)) }
    }

    /// Removes a member. If they use the app, the owner rotates the group key so they cannot read
    /// anything new and loses access to the shared zone.
    func remove(_ member: GroupMember, from detail: Detail) async {
        let hasApp = member.userRecordName != nil || member.publicKey != nil
        guard hasApp else {
            var member = member
            member.isRemoved = true
            save(member)
            return
        }
        guard detail.isOwner else {
            model.show("Nur der Besitzer kann Mitglieder mit App entfernen.", isError: true)
            return
        }
        do {
            try await model.cloud.rotateGroupKey(detail.group.id, removing: member.id)
            changed()
            model.show("\(member.name) entfernt. Die Gruppe hat einen neuen Schlüssel.")
        } catch {
            model.show("Entfernen fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    func approve(_ request: GroupJoinRequest) async {
        do {
            try await model.cloud.approveJoinRequest(request.id)
            refresh()
            model.show("\(request.name) ist jetzt in der Gruppe.")
        } catch {
            model.show("Bestätigen fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    func decline(_ request: GroupJoinRequest) async {
        do {
            try await model.cloud.declineJoinRequest(request.id)
            refresh()
        } catch {
            model.show("Ablehnen fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    /// The owner confirmed our request: add "me" unless a placeholder is claimed later.
    func joined(_ groupID: UUID, myName: String) {
        refresh()
        if (try? model.database.groupLocal(groupID)?.myMemberID) ?? nil == nil, groups.contains(where: { $0.id == groupID }) {
            addMe(name: myName, to: groupID)
        }
        model.show("Du bist jetzt Mitglied. Falls dich schon jemand eingetragen hat, wähle unter Mitglieder „Das bin ich“.")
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

    /// Leaves a joined group, or deletes an owned group for everyone.
    func leave(_ groupID: UUID) async {
        do {
            if model.cloud.isRunning {
                try await model.cloud.deleteOrLeaveGroup(groupID)
            } else {
                try model.database.removeGroupLocally(groupID)
            }
            changed()
        } catch {
            model.show("Verlassen fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    /// After the owner deleted a joined group: continue it as a new group owned by this user (with a
    /// new key and zone), then invite the others again.
    func continueAsOwner(_ groupID: UUID) -> GroupRecord? {
        let db = model.database
        guard let old = try? db.groups(includeArchived: true).first(where: { $0.id == groupID }) else { return nil }
        do {
            let key = ContentKey()
            try keys.save(key)
            var group = GroupRecord(name: old.name, kind: old.kind, symbol: old.symbol, currency: old.currency, keyID: key.id)
            group.isArchived = old.isArchived
            let oldLocal = try db.groupLocal(groupID)
            let members = try db.members(of: groupID, includeRemoved: true)
            var ids: [UUID: UUID] = [:]
            for member in members { ids[member.id] = UUID() }
            let myName = members.first(where: { $0.id == oldLocal?.myMemberID })?.name ?? "Ich"
            let placeholderMe = try db.createGroup(group, myName: myName)
            // createGroup adds a fresh "me"; map the old me onto it.
            if let oldMe = oldLocal?.myMemberID { ids[oldMe] = placeholderMe.id }
            for member in members where member.id != oldLocal?.myMemberID {
                var copy = GroupMember(id: ids[member.id]!, groupID: group.id, name: member.name, iban: member.iban,
                                       userRecordName: member.userRecordName, isPot: member.isPot, now: member.createdAt)
                copy.isRemoved = member.isRemoved
                copy.publicKey = member.publicKey
                try db.save(copy)
            }
            var me = placeholderMe
            me.publicKey = identity?.publicKey
            try db.save(me)
            func map(_ id: UUID) -> UUID { ids[id] ?? id }
            for expense in try db.expenses(of: groupID, includeDeleted: true) {
                var copy = expense
                copy.id = UUID()
                copy.groupID = group.id
                copy.payerID = map(expense.payerID)
                copy.createdByID = expense.createdByID.map(map)
                if let rule = Self.decodeRule(expense.splitJSON) { copy.splitJSON = Self.encodeRule(Self.remap(rule, map)) }
                try db.save(copy)
            }
            for settlement in try db.settlements(of: groupID) {
                try db.save(GroupSettlement(groupID: group.id, fromID: map(settlement.fromID), toID: map(settlement.toID),
                                            amount: settlement.amount, date: settlement.date))
            }
            try db.removeGroupLocally(groupID)
            changed()
            model.show("„\(group.name)“ gehört jetzt dir. Lade die anderen neu ein.")
            return group
        } catch {
            model.show("Weiterführen fehlgeschlagen: \(error.localizedDescription)", isError: true)
            return nil
        }
    }

    static func remap(_ rule: SplitRule, _ map: (UUID) -> UUID) -> SplitRule {
        func remapKeys(_ values: [MemberID: Int64]) -> [MemberID: Int64] {
            Dictionary(values.map { (map($0.key), $0.value) }, uniquingKeysWith: +)
        }
        return switch rule {
        case let .equal(ids): .equal(ids.map(map))
        case let .shares(values): .shares(remapKeys(values))
        case let .exact(values): .exact(remapKeys(values))
        case let .percent(values): .percent(remapKeys(values))
        }
    }

    /// Marks which member this device's user is (after joining or for a placeholder).
    func setMe(_ memberID: UUID, in groupID: UUID) {
        if var member = try? model.database.members(of: groupID).first(where: { $0.id == memberID }), let publicKey = identity?.publicKey {
            member.publicKey = publicKey
            save(member)
        }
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
        var member = GroupMember(groupID: groupID, name: name)
        member.publicKey = identity?.publicKey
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
        case .trip: String(localized: "Reise")
        case .household: String(localized: "WG / Haushalt")
        case .couple: String(localized: "Paar")
        case .other: String(localized: "Sonstiges")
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
