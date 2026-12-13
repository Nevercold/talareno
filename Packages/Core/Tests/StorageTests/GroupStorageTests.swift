// SPDX-License-Identifier: MPL-2.0

import Foundation
import Money
import Testing
@testable import Storage

@Suite struct GroupStorageTests {
    @Test func createGroupWithMeAsFirstMember() throws {
        let db = try AppDatabase.inMemory()
        let group = GroupRecord(name: "Mallorca 2027", keyID: UUID())
        let me = try db.createGroup(group, myName: "Moritz")

        #expect(try db.groups().map(\.name) == ["Mallorca 2027"])
        #expect(try db.members(of: group.id).map(\.id) == [me.id])
        let local = try #require(try db.groupLocal(group.id))
        #expect(local.isOwner)
        #expect(local.myMemberID == me.id)
        #expect(group.zoneName == "G-\(group.id.uuidString)")

        let pending = try db.pendingUploads()
        #expect(pending.contains { $0.type == "Group" && $0.id == group.id })
        #expect(pending.contains { $0.type == "GroupMember" && $0.id == me.id })
    }

    @Test func expensesTrashAndSettlements() throws {
        let db = try AppDatabase.inMemory()
        let group = GroupRecord(name: "WG", kind: .household, keyID: UUID())
        let me = try db.createGroup(group, myName: "A")
        let ben = GroupMember(groupID: group.id, name: "Ben")
        try db.save(ben)

        let expense = GroupExpense(groupID: group.id, title: "Einkauf", amount: Money(minorUnits: 4200, currency: .eur), date: "2026-12-14", payerID: me.id, splitJSON: "{}", createdByID: me.id)
        try db.save(expense)
        #expect(try db.expenses(of: group.id).count == 1)

        try db.setDeleted(true, expense: expense.id)
        #expect(try db.expenses(of: group.id).isEmpty)
        #expect(try db.expenses(of: group.id, includeDeleted: true).count == 1)
        try db.setDeleted(false, expense: expense.id)
        #expect(try db.expenses(of: group.id).count == 1)

        try db.save(GroupSettlement(groupID: group.id, fromID: ben.id, toID: me.id, amount: Money(minorUnits: 2100, currency: .eur), date: "2026-12-14"))
        #expect(try db.settlements(of: group.id).first?.amountMinor == 2100)

        #expect(try db.groupID(type: .groupExpense, id: expense.id) == group.id)
        #expect(try db.groupID(type: .groupMember, id: ben.id) == group.id)
        #expect(try db.groupID(type: .transaction, id: expense.id) == nil)
    }

    @Test func removeLocallyCascades() throws {
        let db = try AppDatabase.inMemory()
        let group = GroupRecord(name: "Trip", keyID: UUID())
        let me = try db.createGroup(group, myName: "A")
        try db.save(GroupExpense(groupID: group.id, title: "X", amount: Money(minorUnits: 1, currency: .eur), date: "2026-12-14", payerID: me.id, splitJSON: "{}", createdByID: me.id))
        try db.removeGroupLocally(group.id)
        #expect(try db.groups().isEmpty)
        #expect(try db.members(of: group.id).isEmpty)
        #expect(try db.pendingUploads().allSatisfy { !["Group", "GroupMember", "GroupExpense"].contains($0.type) })
    }

    @Test func groupRecordsRoundTripThroughSyncJSON() throws {
        let db = try AppDatabase.inMemory()
        let group = GroupRecord(name: "Trip", keyID: UUID())
        try db.createGroup(group, myName: "A")
        let json = try #require(try db.recordJSON(type: .group, id: group.id))
        let other = try AppDatabase.inMemory()
        try other.applyRemote(type: .group, json: json, state: SyncState(systemFields: nil, lastSyncedFields: json, fieldClocks: nil, needsUpload: false, isDeleted: false))
        #expect(try other.groups().first?.keyID == group.keyID)
    }
}
