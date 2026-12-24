//
//  QueueInspectionTests.swift
//  MobileSync
//
//  Copyright (c) 2026-present, salesforce.com, inc. All rights reserved.
// 
//  Redistribution and use of this software in source and binary forms, with or without modification,
//  are permitted provided that the following conditions are met:
//  * Redistributions of source code must retain the above copyright notice, this list of conditions
//  and the following disclaimer.
//  * Redistributions in binary form must reproduce the above copyright notice, this list of
//  conditions and the following disclaimer in the documentation and/or other materials provided
//  with the distribution.
//  * Neither the name of salesforce.com, inc. nor the names of its contributors may be used to
//  endorse or promote products derived from this software without specific prior written
//  permission of salesforce.com, inc.
// 
//  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
//  IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
//  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
//  CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
//  DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
//  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
//  WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY

import XCTest
@testable import MobileSync
import SalesforceSDKCore
import SmartStore

/// Network-free tests of the queue inspection API: `listParkedEntries`, `retryParkedEntries`, `discardParkedEntries`.
class QueueInspectionTests: QueueStoreTestCase {
    override class var storeName: String { return "QueueInspectionTests" }

    private let older = "2024-01-01T00:00:00.000+0000"
    private let newer = "2024-02-01T00:00:00.000+0000"

    private func update(_ id: String, _ name: String) throws {
        try syncManager.updateLocal(soupName: Self.accounts, id: id, changes: ["Name": name])
    }

    /// acc1 (two updates, the first rejected), acc2 (sent), acc3 (one update, rejected): entries 1 and 2 of acc1 and 4 of acc3 are parked.
    private func parkedScenario() throws {
        for id in ["acc1", "acc2", "acc3"] {
            try seedServerRecord(Self.accounts, id: id, type: "Account", fields: ["Name": "n", "LastModifiedDate": older])
        }
        try update("acc1", "a1")
        try update("acc1", "a2")
        try update("acc2", "b1")
        try update("acc3", "c1")
        RecordingQueueTarget.responder = { call in
            (call.objectId == "acc1" || call.objectId == "acc3") ? .failure(self.restError(400, ["error": "bad \(call.objectId ?? "")"])) : .success(nil)
        }
        let sync = try runQueueSync(mergeMode: .leaveIfChanged)
        XCTAssertEqual(sync.status, .done)
        RecordingQueueTarget.responder = { _ in .success(nil) }
    }

    private func sequences(of recordId: String) throws -> [Int] {
        return try queueEntries().filter { $0["recordId"] as? String == recordId }.compactMap { $0["sequence"] as? Int }
    }

    private func entry(_ sequence: Int) throws -> [String: Any]? {
        return try queueEntries().first { $0["sequence"] as? Int == sequence }
    }

    /// The queue as a comparable value (JSON with sorted keys: the description of a dictionary has no stable key order).
    private func snapshot() throws -> String {
        let data = try JSONSerialization.data(withJSONObject: try queueEntries(), options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func recordSnapshot(_ id: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(try record(Self.accounts, id)), options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// The PATCH calls in wire order with their payloads, e.g. `acc1:Name=a1` (two updates of one record have the same label).
    private func patchWire(_ calls: [RecordingQueueTarget.Call] = RecordingQueueTarget.calls) -> [String] {
        return calls.filter { $0.method == "PATCH" }.map { call in
            let fields = (call.fields as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            return "\(call.objectId ?? ""):\(fields)"
        }
    }

    private func setAttempts(_ sequence: Int, _ attempts: Int) throws {
        var raw = try XCTUnwrap(try entry(sequence))
        raw["attempts"] = attempts
        _ = try store.upsert(entries: [raw], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)
    }

    private func seq(_ values: [Int]) -> [NSNumber] { return values.map { NSNumber(value: $0) } }

    // MARK: 18 list

    func test_givenParkedAndPendingEntries_whenListed_thenOnlyParkedInSequenceOrderWithStoredFields() throws {
        try parkedScenario()
        try update("acc2", "b2")

        let listed = try syncManager.listParkedEntries()

        XCTAssertEqual(listed.compactMap { $0["sequence"] as? Int }, [1, 2, 4])
        XCTAssertTrue(listed.allSatisfy { $0["status"] as? String == "PARKED" })
        XCTAssertEqual(listed[0]["recordId"] as? String, "acc1")
        XCTAssertEqual(listed[0]["kind"] as? String, "UPDATE")
        XCTAssertEqual(listed[0]["sobjectType"] as? String, "Account")
        XCTAssertEqual((listed[0]["changes"] as? [String: Any])?["Name"] as? String, "a1")
        XCTAssertEqual(listed[0]["attempts"] as? Int, 1)
        XCTAssertNotNil(listed[0]["lastError"])
        XCTAssertEqual(listed[0]["soupName"] as? String, Self.accounts)
    }

    func test_givenNoParkedEntriesOrNoQueueSoup_whenListed_thenEmpty() throws {
        XCTAssertTrue(try syncManager.listParkedEntries().isEmpty)
        store.removeSoup(SyncQueue.soupName)
        XCTAssertTrue(try syncManager.listParkedEntries().isEmpty)
    }

    // MARK: 19 - 21 retry

    func test_givenParkedRootWithDependant_whenRetried_thenBothPendingAttemptsResetAndSentInOrderUnchecked() throws {
        try parkedScenario()
        try setAttempts(2, 3)
        try setAttempts(1, 2)
        let before = try XCTUnwrap(try entry(1))
        XCTAssertEqual(try entry(2)?["attempts"] as? Int, 3)

        try syncManager.retryParkedEntries(seq([1]))

        let first = try XCTUnwrap(try entry(1))
        let second = try XCTUnwrap(try entry(2))
        XCTAssertEqual(status(first), "PENDING")
        XCTAssertEqual(status(second), "PENDING")
        XCTAssertEqual(first["attempts"] as? Int, 0)
        XCTAssertEqual(second["attempts"] as? Int, 0)
        XCTAssertEqual(first[SyncQueue.skipConflictCheckField] as? Bool, true)
        XCTAssertNotEqual(second[SyncQueue.skipConflictCheckField] as? Bool, true)
        XCTAssertEqual("\(first["lastError"] ?? "")", "\(before["lastError"] ?? "")", "lastError is kept until the next failure")
        XCTAssertEqual(status(try XCTUnwrap(try entry(4))), "PARKED")

        // the server record changed meanwhile: the retried entries go without a conflict check
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.newer]) }
        let callsBefore = RecordingQueueTarget.calls.count
        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.dropFirst(callsBefore).map { $0.label }, ["PATCH Account/acc1", "PATCH Account/acc1"])
        XCTAssertEqual(patchWire(Array(RecordingQueueTarget.calls.dropFirst(callsBefore))), ["acc1:Name=a1", "acc1:Name=a2"], "sent in queue order")
        XCTAssertEqual(try queueEntries().map { $0["sequence"] as? Int }, [4])
    }

    func test_givenParkedDependantOnly_whenRetried_thenPendingAndReparkedWithoutRequestWhileRootStaysParked() throws {
        try parkedScenario()
        let callsBefore = RecordingQueueTarget.calls.count

        try syncManager.retryParkedEntries(seq([2]))
        XCTAssertEqual(status(try XCTUnwrap(try entry(2))), "PENDING")
        XCTAssertEqual(status(try XCTUnwrap(try entry(1))), "PARKED")
        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, callsBefore)
        XCTAssertEqual(status(try XCTUnwrap(try entry(2))), "PARKED")
        XCTAssertEqual(status(try XCTUnwrap(try entry(1))), "PARKED")
    }

    func test_givenUnknownOrPendingSequence_whenRetried_thenErrorAndNothingChanged() throws {
        try parkedScenario()
        try update("acc2", "b2")   // sequence 5, pending
        let before = try snapshot()

        XCTAssertThrowsError(try syncManager.retryParkedEntries(seq([1, 999])))
        XCTAssertThrowsError(try syncManager.retryParkedEntries(seq([1, 5])))

        XCTAssertEqual(try snapshot(), before)
    }

    // MARK: 22 - 24 discard

    func test_givenParkedCreateRoot_whenDiscarded_thenClosureRemovedAndLocalRecordsDeleted() throws {
        let created = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "n"])
        let localId = try XCTUnwrap(created["Id"] as? String)
        try update(localId, "n1")
        let contact = try syncManager.createLocal(soupName: Self.contacts, record: ["attributes": ["type": "Contact"], "LastName": "c", "AccountId": localId])
        let contactId = try XCTUnwrap(contact["Id"] as? String)
        try seedServerRecord(Self.accounts, id: "acc9", type: "Account", fields: ["Name": "z"])
        try update("acc9", "z1")
        RecordingQueueTarget.responder = { call in call.method == "POST" && call.fields["Name"] as? String == "n" ? .failure(self.restError(400)) : .success(nil) }
        try runQueueSync()
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])

        try syncManager.discardParkedEntries(seq([1]))

        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, localId))
        XCTAssertNil(try record(Self.contacts, contactId))
        XCTAssertNotNil(try record(Self.accounts, "acc9"))
    }

    func test_givenParkedUpdate_whenDiscarded_thenEntriesRemovedFlagsClearedAndValuesKept() throws {
        try parkedScenario()

        try syncManager.discardParkedEntries(seq([1]))

        XCTAssertEqual(try queueEntries().map { $0["sequence"] as? Int }, [4])
        let stored = try XCTUnwrap(try record(Self.accounts, "acc1"))
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            XCTAssertEqual(flag(stored, name), false, name)
        }
        XCTAssertNil(stored[kSyncTargetLastError])
        XCTAssertEqual(stored["Name"] as? String, "a2", "the edited values stay until the next sync down")
        XCTAssertEqual(flag(try record(Self.accounts, "acc3"), kSyncTargetLocallyUpdated), true)
    }

    func test_givenRecordWithAnotherEntryLeft_whenParkedEntryDiscarded_thenRecordStaysDirty() throws {
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try update("acc1", "a1")
        try update("acc1", "a2")
        // entry 2 is a parked root (hand-made), entry 1 stays pending before it
        var second = try XCTUnwrap(try entry(2))
        second["status"] = "PARKED"
        second["lastError"] = ["message": "bad"]
        _ = try store.upsert(entries: [second], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)

        try syncManager.discardParkedEntries(seq([2]))

        XCTAssertEqual(try queueEntries().map { $0["sequence"] as? Int }, [1])
        let stored = try XCTUnwrap(try record(Self.accounts, "acc1"))
        XCTAssertEqual(flag(stored, kSyncTargetLocal), true)
        XCTAssertEqual(flag(stored, kSyncTargetLocallyUpdated), true)
    }

    func test_givenUnknownOrPendingSequence_whenDiscarded_thenErrorAndNothingChanged() throws {
        try parkedScenario()
        try update("acc2", "b2")
        let before = try snapshot()
        let recordBefore = try recordSnapshot("acc1")

        XCTAssertThrowsError(try syncManager.discardParkedEntries(seq([1, 999])))
        XCTAssertThrowsError(try syncManager.discardParkedEntries(seq([1, 5])))

        XCTAssertEqual(try snapshot(), before)
        XCTAssertEqual(try recordSnapshot("acc1"), recordBefore)
    }

    // MARK: 25 empty

    func test_givenEmptyArray_whenRetriedOrDiscarded_thenNoOp() throws {
        try parkedScenario()
        let before = try snapshot()

        try syncManager.retryParkedEntries([])
        try syncManager.discardParkedEntries([])

        XCTAssertEqual(try snapshot(), before)
        store.removeSoup(SyncQueue.soupName)
        XCTAssertNoThrow(try syncManager.retryParkedEntries([]))
        XCTAssertNoThrow(try syncManager.discardParkedEntries([]))
    }

    // MARK: 26 replay and discard

    func test_givenReplayWithListReadBeforeDiscard_whenParkedRootDiscarded_thenDiscardedEntrySkippedWithoutRequest() throws {
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc3", type: "Account", fields: ["Name": "n"])
        try update("acc3", "c1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync()
        XCTAssertEqual(status(try XCTUnwrap(try entry(1))), "PARKED")
        // a pending update of acc2 first in the replay list, then a newer edit of the parked record
        try update("acc2", "b1")
        try update("acc3", "c2")
        RecordingQueueTarget.responder = { _ in .success(nil) }
        var discarded = false
        let manager = syncManager!
        RecordingQueueTarget.onCall = { _ in
            if !discarded {
                discarded = true
                do {
                    try manager.discardParkedEntries([NSNumber(value: 1)])
                } catch {
                    XCTFail("discard failed: \(error)")
                }
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().suffix(1), ["PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    // MARK: Review fixes

    func test_givenOlderParkedAndNewerPendingUpdate_whenRetryHappensRightAfterTheStartupSnapshot_thenNewerIsNotSentBeforeOlder() throws {
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n", "LastModifiedDate": older])
        try update("acc1", "a1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync(mergeMode: .leaveIfChanged)
        RecordingQueueTarget.responder = { _ in .success(nil) }
        RecordingQueueTarget.reset()
        let olderSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        XCTAssertEqual(status(try XCTUnwrap(try entry(olderSequence))), "PARKED")
        try update("acc1", "a2")
        QueueSyncUpTask.afterStartupSnapshot = {
            do { try self.syncManager.retryParkedEntries([NSNumber(value: olderSequence)]) } catch { XCTFail("retry failed: \(error)") }
        }
        defer { QueueSyncUpTask.afterStartupSnapshot = nil }

        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertFalse(labels().contains("PATCH Account/acc1"), "the newer update must not be sent while the older one is not")
        // The newer entry waits for the next run: it is left pending, not parked
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"])

        QueueSyncUpTask.afterStartupSnapshot = nil
        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc1"])
        XCTAssertEqual(patchWire(), ["acc1:Name=a1", "acc1:Name=a2"], "the older update goes first")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenSequenceListedBefore_whenQueueDrainsAndNewEntryParks_thenOldSequenceRejectedAndNewEntryUntouched() throws {
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n", "LastModifiedDate": older])
        try update("acc1", "a1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync(mergeMode: .leaveIfChanged)
        let listed = try syncManager.listParkedEntries()
        let oldSequence = try XCTUnwrap((listed.first?["sequence"] as? NSNumber))
        try syncManager.discardParkedEntries([oldSequence])
        XCTAssertTrue(try queueEntries().isEmpty)
        try update("acc1", "a2")
        try runQueueSync(mergeMode: .leaveIfChanged)
        let before = try snapshot()
        XCTAssertEqual(try queueEntries().count, 1)
        XCTAssertEqual(status(try XCTUnwrap(try queueEntries().first)), "PARKED")

        XCTAssertThrowsError(try syncManager.retryParkedEntries([oldSequence])) { error in
            XCTAssertEqual((error as NSError).code, LocalWriteError.entryNotParked.rawValue)
        }
        XCTAssertThrowsError(try syncManager.discardParkedEntries([oldSequence]))

        XCTAssertEqual(try snapshot(), before)
        XCTAssertNotEqual(try queueEntries().first?["sequence"] as? Int, oldSequence.intValue)
    }

    func test_givenEntryAppendedBetweenPages_whenQueueRead_thenSnapshotExcludesIt() throws {
        for id in ["acc1", "acc2", "acc3", "acc4", "acc5"] {
            try seedServerRecord(Self.accounts, id: id, type: "Account", fields: ["Name": "n"])
            try update(id, "x")
        }
        SyncQueue.entriesPageSize = 2
        let appended = DispatchSemaphore(value: 0)
        var started = false
        SyncQueue.afterEntriesPage = {
            if !started {
                started = true
                // Another thread writes an entry while the read is between two pages
                DispatchQueue.global().async {
                    try? self.update("acc1", "late")
                    appended.signal()
                }
                // Not reached by the write while the read holds its transaction: the wait times out
                _ = appended.wait(timeout: .now() + 0.5)
            }
        }
        defer { SyncQueue.entriesPageSize = 1000; SyncQueue.afterEntriesPage = nil }

        let sequences = try SyncQueue.entries(in: store).map { $0.sequence }
        SyncQueue.afterEntriesPage = nil

        XCTAssertEqual(sequences, [1, 2, 3, 4, 5], "an entry written during the read is not part of the snapshot")
        // The late write completes once the read is over
        _ = appended.wait(timeout: .now() + 10)
        XCTAssertEqual(try queueEntries().count, 6)
    }

    func test_givenBlockerRetriedAfterReplayLoadedIt_whenLaterEditOfItsRecordReached_thenEditLeftPendingAndNextRunSendsBothInOrder() throws {
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc1", "a1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync()
        let olderSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        XCTAssertEqual(status(try XCTUnwrap(try entry(olderSequence))), "PARKED")
        try update("acc2", "b1")
        try update("acc1", "a2")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.responder = { call in
            // The unrelated request is in flight: the app retries the parked entry
            if call.objectId == "acc2" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: olderSequence)]) } catch { XCTFail("retry failed: \(error)") }
            }
            return .success(nil)
        }

        try runQueueSync()

        XCTAssertEqual(labels(), ["PATCH Account/acc2"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING"])

        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync()

        XCTAssertEqual(labels(), ["PATCH Account/acc2", "PATCH Account/acc1", "PATCH Account/acc1"])
        XCTAssertEqual(patchWire(), ["acc2:Name=b1", "acc1:Name=a1", "acc1:Name=a2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedUpsertRetriedBeforeReplayLoadsIt_whenNewerUpdateOfItsDestination_thenUpdateWaitsAndNextRunSendsUpsertFirst() throws {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "older", "ExtId__c": "e1"])
        try runQueueSync(target: target)
        let upsertSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        XCTAssertEqual(status(try XCTUnwrap(try entry(upsertSequence))), "PARKED")
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try update("srvS", "newer")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        QueueSyncUpTask.afterStartupSnapshot = {
            do { try self.syncManager.retryParkedEntries([NSNumber(value: upsertSequence)]) } catch { XCTFail("retry failed: \(error)") }
        }
        defer { QueueSyncUpTask.afterStartupSnapshot = nil }

        try runQueueSync(target: target)

        XCTAssertFalse(labels().contains("PATCH Account/srvS"), "the newer update must not overtake the retried upsert")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING"])

        QueueSyncUpTask.afterStartupSnapshot = nil
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: target)

        let order = labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }
        XCTAssertEqual(order, ["UPSERT Account", "PATCH Account/srvS"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    private func parkUpsert(_ target: RecordingQueueTarget) throws -> Int {
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "older", "ExtId__c": "e1"])
        try runQueueSync(target: target)
        let sequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        XCTAssertEqual(status(try XCTUnwrap(try entry(sequence))), "PARKED")
        return sequence
    }

    func test_givenRetriedUpsertAndLaterWriteMovingItsExternalId_whenNextUpdateOfNewDestination_thenUpdateWaitsAndNextRunSendsUpsertFirst() throws {
        let target = RecordingQueueTarget()
        let upsertSequence = try parkUpsert(target)
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try seedServerRecord(Self.accounts, id: "srvT", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc2", "w")
        try update("srvT", "newer")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        var lookups = 0
        RecordingQueueTarget.lookupResponder = { _ in
            lookups += 1
            return .success(["id": lookups == 1 ? "srvS" : "srvT"])
        }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        QueueSyncUpTask.afterStartupSnapshot = {
            do { try self.syncManager.retryParkedEntries([NSNumber(value: upsertSequence)]) } catch { XCTFail("retry failed: \(error)") }
        }
        defer { QueueSyncUpTask.afterStartupSnapshot = nil }

        try runQueueSync(target: target)

        XCTAssertFalse(labels().contains("PATCH Account/srvT"), "the newer update must not overtake the retried upsert")

        QueueSyncUpTask.afterStartupSnapshot = nil
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvT"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: target)

        let order = labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }
        XCTAssertEqual(order, ["UPSERT Account", "PATCH Account/srvT"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedUpsertRetriedDuringUnrelatedRequest_whenUpdateOfItsDestinationReached_thenUpdateLeftPendingNotParked() throws {
        let target = RecordingQueueTarget()
        let upsertSequence = try parkUpsert(target)
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc2", "w")
        try update("srvS", "newer")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in
            if call.objectId == "acc2" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: upsertSequence)]) } catch { XCTFail("retry failed: \(error)") }
            }
            return .success(nil)
        }

        try runQueueSync(target: target)

        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING"])

        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: target)

        let order = labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }
        XCTAssertEqual(order, ["UPSERT Account", "PATCH Account/srvS"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedEntryRetriedDuringUnrelatedRequest_whenThatRequestRejected_thenPendingDependantOfRetriedEntryNotParked() throws {
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc1", "a1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync()
        let olderSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        try update("acc2", "u")
        try update("acc1", "a2")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.responder = { call in
            if call.objectId == "acc2" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: olderSequence)]) } catch { XCTFail("retry failed: \(error)") }
                return .failure(self.restError(400))
            }
            return .success(nil)
        }

        try runQueueSync()

        XCTAssertEqual(labels(), ["PATCH Account/acc2"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PARKED", "PENDING"])

        RecordingQueueTarget.reset()
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync()

        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc1"])
        XCTAssertEqual(patchWire(), ["acc1:Name=a1", "acc1:Name=a2"])
    }

    func test_givenPendingUpsertBehindRetriedEntry_whenNewerUpdateOfItsDestination_thenUpdateWaitsAndNextRunSendsInOrder() throws {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try update("acc1", "a1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync(target: target)
        let blockerSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "older", "ExtId__c": "e1", "ParentId": "acc1"])
        try update("srvS", "newer")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        QueueSyncUpTask.afterStartupSnapshot = {
            do { try self.syncManager.retryParkedEntries([NSNumber(value: blockerSequence)]) } catch { XCTFail("retry failed: \(error)") }
        }
        defer { QueueSyncUpTask.afterStartupSnapshot = nil }

        try runQueueSync(target: target)

        XCTAssertFalse(labels().contains("PATCH Account/srvS"), "the newer update must not overtake the pending upsert")

        QueueSyncUpTask.afterStartupSnapshot = nil
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: target)

        let order = labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }
        XCTAssertEqual(order, ["PATCH Account/acc1", "UPSERT Account", "PATCH Account/srvS"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenTransitiveChainBehindParkedEntry_whenRetriedDuringUnrelatedRequestThatIsRejected_thenWholeChainStaysPendingAndNextRunSendsInOrder() throws {
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc3", type: "Account", fields: ["Name": "n"])
        try update("acc1", "a")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync()
        let aSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        try update("acc3", "u")
        try syncManager.updateLocal(soupName: Self.accounts, id: "acc2", changes: ["ParentId": "acc1"])
        try update("acc2", "c")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.responder = { call in
            if call.objectId == "acc3" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: aSequence)]) } catch { XCTFail("retry failed: \(error)") }
                return .failure(self.restError(400))
            }
            return .success(nil)
        }

        try runQueueSync()

        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PARKED", "PENDING", "PENDING"])

        RecordingQueueTarget.reset()
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync()

        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc2"])
        XCTAssertEqual(patchWire(), ["acc1:Name=a", "acc2:ParentId=acc1", "acc2:Name=c"])
    }

    func test_givenParkedEntryRetriedAfterReplayLoadedIt_whenUpsertBehindItResolvedAndLeftPending_thenUpdateOfItsDestinationNotParked() throws {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc3", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try update("acc1", "a1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync(target: target)
        let aSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        try update("acc3", "u")
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "older", "ExtId__c": "e1", "ParentId": "acc1"])
        try update("srvS", "newer")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in
            if call.objectId == "acc3" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: aSequence)]) } catch { XCTFail("retry failed: \(error)") }
            }
            return .success(nil)
        }

        try runQueueSync(target: target)

        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING", "PENDING"])

        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: target)

        let order = labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }
        XCTAssertEqual(order, ["PATCH Account/acc1", "UPSERT Account", "PATCH Account/srvS"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedUpsertDiscardedDuringItsDestinationLookup_whenLookupFailsWithTransportError_thenNoFailureAndReplayGoesOn() throws {
        let target = RecordingQueueTarget()
        let upsertSequence = try parkUpsert(target)
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc2", "later")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in
            do { try self.syncManager.discardParkedEntries([NSNumber(value: upsertSequence)]) } catch { XCTFail("discard failed: \(error)") }
            return .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: nil))
        }
        RecordingQueueTarget.responder = { _ in .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().filter { $0.hasPrefix("PATCH") }, ["PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedUpsertDiscardedDuringItsDestinationLookup_whenLookupInconclusive_thenUnrelatedUpdateOfSameTypeSentInSameRun() throws {
        let target = RecordingQueueTarget()
        let upsertSequence = try parkUpsert(target)
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc2", "later")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in
            do { try self.syncManager.discardParkedEntries([NSNumber(value: upsertSequence)]) } catch { XCTFail("discard failed: \(error)") }
            return .failure(self.restError(400))
        }
        RecordingQueueTarget.responder = { _ in .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().filter { $0.hasPrefix("PATCH") }, ["PATCH Account/acc2"], "no blocker may come from a discarded entry")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedUpsertDiscardedDuringItsLookup_whenLaterUpsertSharesItsExternalId_thenLaterUpsertSentWithoutExtraLookup() throws {
        let target = RecordingQueueTarget()
        let upsertSequence = try parkUpsert(target)
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "b", "ExtId__c": "e1"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc2", "c")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = true
        var lookups = 0
        RecordingQueueTarget.lookupResponder = { _ in
            lookups += 1
            if lookups > 1 { return .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: nil)) }
            do { try self.syncManager.discardParkedEntries([NSNumber(value: upsertSequence)]) } catch { XCTFail("discard failed: \(error)") }
            return .failure(self.restError(400))
        }
        RecordingQueueTarget.responder = { _ in .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(lookups, 1, "no lookup for the later upsert: the discarded entry keeps nothing blocked")
        XCTAssertEqual(labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }, ["UPSERT Account", "PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenPendingUpdateAndParkedUpsertLookup_whenDiscardRemovesTheUpdateDuringTheLookup_thenUpdateNotSent() throws {
        let target = RecordingQueueTarget()
        let upsertSequence = try parkUpsert(target)
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try update("acc1", "r")
        RecordingQueueTarget.responder = { call in call.objectId == "acc1" ? .failure(self.restError(400)) : .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.upsertCreates = false
        try runQueueSync(target: target)
        let rSequence = try XCTUnwrap(try queueEntries().first { ($0["sequence"] as? Int) != upsertSequence }?["sequence"] as? Int)
        try update("acc1", "b")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.responder = { _ in .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in
            do { try self.syncManager.discardParkedEntries([NSNumber(value: upsertSequence), NSNumber(value: rSequence)]) } catch { XCTFail("discard failed: \(error)") }
            return .success(["id": "srvS"])
        }

        _ = try runQueueSync(target: target)

        XCTAssertFalse(labels().contains("PATCH Account/acc1"), "the update removed by the discard must not be sent from a stale copy")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenDeferredUpsertLookup_whenDiscardRemovesTheUpsertDuringItsOwnLookup_thenNothingParkedOrSent() throws {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc1", "r")
        RecordingQueueTarget.responder = { call in call.objectId == "acc1" ? .failure(self.restError(400)) : .success(nil) }
        try runQueueSync(target: target)
        let rSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "b", "ExtId__c": "e1", "ParentId": "acc1"])
        try update("acc2", "c")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.responder = { _ in .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in
            do { try self.syncManager.discardParkedEntries([NSNumber(value: rSequence)]) } catch { XCTFail("discard failed: \(error)") }
            return .success(["id": "srvS"])
        }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }, ["PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenRetriedUpsertDiscardedDuringItsLookup_whenLaterUpsertSharesItsExternalId_thenLaterUpsertNotDeferredByIt() throws {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        try seedServerRecord(Self.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(Self.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        try update("acc1", "r")
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "a", "ExtId__c": "e1", "ParentId": "acc1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        try runQueueSync(target: target)
        let all = try queueEntries().compactMap { $0["sequence"] as? Int }
        XCTAssertEqual(all.count, 2)
        let rSequence = all[0], aSequence = all[1]
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "b", "ExtId__c": "e1"])
        try update("acc2", "c")
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = true
        var lookups = 0
        RecordingQueueTarget.lookupResponder = { _ in
            lookups += 1
            if lookups > 1 { return .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: nil)) }
            do { try self.syncManager.discardParkedEntries([NSNumber(value: rSequence)]) } catch { XCTFail("discard failed: \(error)") }
            return .failure(self.restError(400))
        }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        QueueSyncUpTask.afterStartupSnapshot = {
            do { try self.syncManager.retryParkedEntries([NSNumber(value: aSequence)]) } catch { XCTFail("retry failed: \(error)") }
        }
        defer { QueueSyncUpTask.afterStartupSnapshot = nil }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(lookups, 1, "the discarded root and its dependant keep nothing blocked: no second GET")
        XCTAssertEqual(labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }, ["UPSERT Account", "PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenFractionOrBooleanSequence_whenRetryOrDiscard_thenRejectedAndNothingChanged() throws {
        try parkedScenario()
        let before = try snapshot()
        for bad in [NSNumber(value: 1.9), NSNumber(value: true), NSNumber(value: 1.5)] {
            XCTAssertThrowsError(try syncManager.retryParkedEntries([bad]))
            XCTAssertThrowsError(try syncManager.discardParkedEntries([bad]))
        }
        XCTAssertThrowsError(try syncManager.retryParkedEntries([NSNumber(value: 1), NSNumber(value: 1.5)])) { error in
            XCTAssertEqual((error as NSError).code, LocalWriteError.entryNotParked.rawValue)
        }
        XCTAssertEqual(try snapshot(), before)
    }

    func test_givenIntegralSequenceAsDouble_whenRetried_thenAccepted() throws {
        try parkedScenario()
        let sequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)

        try syncManager.retryParkedEntries([NSNumber(value: Double(sequence))])

        XCTAssertEqual(status(try XCTUnwrap(try entry(sequence))), "PENDING")
    }

    func test_givenRecordSoupLookupFails_whenParkedEntryDiscarded_thenDiscardFailsAndEntryStays() throws {
        let plain = "plain_no_id_index"
        let indices = [SoupIndex(path: "Name", indexType: kSoupIndexTypeString, columnName: nil)].compactMap { $0 }
        try store.registerSoup(withName: plain, withIndices: indices)
        SyncQueue.setupQueueSoupIfNeeded(store)
        var raw = SyncQueue.buildEntry(sequence: 1, soupName: plain, recordId: "r1", sobjectType: "Account", kind: .update, changes: ["Name": "x"])
        raw["status"] = "PARKED"
        _ = try store.upsert(entries: [raw], forSoupNamed: SyncQueue.soupName)
        let before = try snapshot()

        XCTAssertThrowsError(try syncManager.discardParkedEntries([NSNumber(value: 1)]))

        XCTAssertEqual(try snapshot(), before)
    }

    // MARK: second-pass additions

    /// An upsert parked only because its resolved destination (srvS) is the record of a parked update: the queue alone does not link them.
    private func parkUpsertBehindParkedUpdate(_ target: RecordingQueueTarget) throws -> (root: Int, upsert: Int) {
        target.externalIdFieldName = "ExtId__c"
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try update("srvS", "edit")
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "u", "ExtId__c": "e1"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(400)) : .success(nil) }
        try runQueueSync(target: target)
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertEqual(entries.map { $0["kind"] as? String }.count, 2)
        XCTAssertFalse(labels().contains("UPSERT Account"), "the upsert is not sent")
        let root = try XCTUnwrap(entries[0]["sequence"] as? Int)
        let upsert = try XCTUnwrap(entries[1]["sequence"] as? Int)
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        return (root, upsert)
    }

    func test_givenUpsertParkedOnlyThroughItsDestination_whenRootRetried_thenUpsertStaysParkedUntilRetriedItself() throws {
        let target = RecordingQueueTarget()
        let (root, upsert) = try parkUpsertBehindParkedUpdate(target)

        try syncManager.retryParkedEntries(seq([root]))

        XCTAssertEqual(status(try XCTUnwrap(try entry(root))), "PENDING")
        XCTAssertEqual(status(try XCTUnwrap(try entry(upsert))), "PARKED", "an upsert external-id dependant is not in the closure of the root")

        try runQueueSync(target: target)
        XCTAssertEqual(labels().filter { $0.hasPrefix("UPSERT") || $0.hasPrefix("PATCH") }, ["PATCH Account/srvS"])
        XCTAssertEqual(try queueEntries().map { $0["sequence"] as? Int }, [upsert])
        XCTAssertEqual(status(try XCTUnwrap(try entry(upsert))), "PARKED")

        try syncManager.retryParkedEntries(seq([upsert]))
        try runQueueSync(target: target)

        XCTAssertTrue(labels().contains("UPSERT Account"), "the explicit retry sends it")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenUpsertParkedOnlyThroughItsDestination_whenRootDiscarded_thenUpsertStaysParkedUntilRetriedItself() throws {
        let target = RecordingQueueTarget()
        let (root, upsert) = try parkUpsertBehindParkedUpdate(target)

        try syncManager.discardParkedEntries(seq([root]))

        XCTAssertNil(try entry(root))
        XCTAssertEqual(status(try XCTUnwrap(try entry(upsert))), "PARKED")

        try syncManager.retryParkedEntries(seq([upsert]))
        try runQueueSync(target: target)

        XCTAssertTrue(labels().contains("UPSERT Account"), "the explicit retry sends it")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenEntryRemovedByAnotherThreadAtAPageBoundary_whenQueueRead_thenNoEntryIsSkipped() throws {
        for id in ["acc1", "acc2", "acc3", "acc4", "acc5"] {
            try seedServerRecord(Self.accounts, id: id, type: "Account", fields: ["Name": "n"])
            try update(id, "x")
        }
        try runQueueSync()
        for id in ["acc1", "acc2", "acc3", "acc4", "acc5"] { try update(id, "y") }
        let sequences = try queueEntries().compactMap { $0["sequence"] as? Int }
        XCTAssertEqual(sequences.count, 5)
        SyncQueue.entriesPageSize = 2
        let removed = DispatchSemaphore(value: 0)
        var fired = false
        SyncQueue.afterEntriesPage = {
            if !fired {
                fired = true
                // The first page (the two first entries) was read: another thread removes the first one of them
                DispatchQueue.global().async {
                    try? self.store.remove(entryIds: [self.firstQueueRowId()], forSoupNamed: SyncQueue.soupName)
                    removed.signal()
                }
                _ = removed.wait(timeout: .now() + 0.5)
            }
        }
        defer { SyncQueue.entriesPageSize = 1000; SyncQueue.afterEntriesPage = nil }

        let read = try SyncQueue.entries(in: store).map { $0.sequence }
        SyncQueue.afterEntriesPage = nil

        XCTAssertEqual(read, sequences, "the read is one snapshot: no entry is skipped or repeated")
        _ = removed.wait(timeout: .now() + 10)
        XCTAssertEqual(try queueEntries().count, 4)
    }

    private func firstQueueRowId() -> NSNumber {
        let rows = (try? queueEntries()) ?? []
        return (rows.first?[SmartStore.soupEntryId] as? NSNumber) ?? 0
    }

    func test_givenWriteFailsAfterTheEntriesWereUpdated_whenParkedEntriesRetried_thenNothingChanges() throws {
        try parkedScenario()
        let before = try snapshot()
        struct Boom: Error {}
        SyncQueue.afterRetryWrite = { throw Boom() }
        defer { SyncQueue.afterRetryWrite = nil }

        XCTAssertThrowsError(try syncManager.retryParkedEntries(seq([1, 4])))

        SyncQueue.afterRetryWrite = nil
        XCTAssertEqual(try snapshot(), before, "the retry is all or nothing")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    // MARK: parent links: parking, retry and discard over a parentRef tree

    private func newAccount(_ name: String) throws -> String {
        let saved = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": name])
        return try XCTUnwrap(saved["Id"] as? String)
    }

    private func newContact(_ name: String, parent: LocalParent) throws -> String {
        let saved = try syncManager.createLocal(soupName: Self.contacts, record: ["attributes": ["type": "Contact"], "Name": name], parent: parent)
        return try XCTUnwrap(saved["Id"] as? String)
    }

    private func underAccount(_ id: String) -> LocalParent { return LocalParent(soupName: Self.accounts, id: id, referenceField: "AccountId") }
    private func underContact(_ id: String) -> LocalParent { return LocalParent(soupName: Self.contacts, id: id, referenceField: "ReportsToId") }

    /// Rejects (400) the POST of the record with this name.
    private func reject(posts names: [String]) {
        RecordingQueueTarget.responder = { call in
            (call.method == "POST" && names.contains(call.fields["Name"] as? String ?? "")) ? .failure(self.restError(400, ["error": "bad"])) : .success(nil)
        }
    }

    /// A (account) with C (contact) and G (contact under C), an UPDATE of C, and an unrelated account U.
    private func tree() throws -> (a: String, c: String, g: String, u: String) {
        let a = try newAccount("A")
        let c = try newContact("C", parent: underAccount(a))
        let g = try newContact("G", parent: underContact(c))
        try syncManager.updateLocal(soupName: Self.contacts, id: c, changes: ["Phone": "1"])
        let u = try newAccount("U")
        return (a, c, g, u)
    }

    func test_givenParentCreateRejected_whenSynced_thenWholeTreeParkedNoneSentAndUnrelatedSent() throws {
        let t = try tree()
        reject(posts: ["A"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Account"], "only A (rejected) and U")
        let entries = try queueEntries()
        XCTAssertEqual(entries.compactMap { $0["recordId"] as? String }, [t.a, t.c, t.g, t.c])
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PARKED", "PARKED"])
        XCTAssertNotNil(entries[0]["lastError"], "the root carries the error")
        for dependant in entries.dropFirst() {
            XCTAssertNil(dependant["lastError"])
            XCTAssertEqual(dependant["attempts"] as? Int, 0)
        }
    }

    func test_givenChildCreateRejected_whenSynced_thenGrandchildParkedAndParentSent() throws {
        let t = try tree()
        reject(posts: ["C"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact", "POST Account"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.compactMap { $0["recordId"] as? String }, [t.c, t.g, t.c])
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PARKED"])
        XCTAssertNil(try queueEntries().first { $0["recordId"] as? String == t.a })
    }

    func test_givenParkedUpdateOfServerParent_whenSynced_thenChildrenCreatedUnderItAndTheirDescendantsParked() throws {
        try seedServerRecord(Self.accounts, id: "001000000000001AAA", type: "Account", fields: ["Name": "s"])
        try syncManager.updateLocal(soupName: Self.accounts, id: "001000000000001AAA", changes: ["Name": "edited"])
        let c = try newContact("C", parent: underAccount("001000000000001AAA"))
        let g = try newContact("G", parent: underContact(c))
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/001000000000001AAA"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.compactMap { $0["recordId"] as? String }, ["001000000000001AAA", c, g])
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    /// Removes the reference field from the CREATE entry and the row of the record, so that only `parentRef` links it.
    private func keepOnlyParentRef(_ id: String, soupName: String, field: String) throws {
        var entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == id && $0["kind"] as? String == "CREATE" })
        var changes = try XCTUnwrap(entry["changes"] as? [String: Any])
        changes[field] = nil
        entry["changes"] = changes
        _ = try store.upsert(entries: [entry], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)
        var row = try XCTUnwrap(try record(soupName, id))
        row[field] = nil
        _ = try store.upsert(entries: [row], forSoupNamed: soupName, withExternalIdPath: SmartStore.soupEntryId)
    }

    func test_givenParentParkedByAnEarlierRun_whenDescendantWrittenAndSyncedLater_thenStillHeldBack() throws {
        let a = try newAccount("A")
        let c = try newContact("C", parent: underAccount(a))
        reject(posts: ["A"])
        try runQueueSync()
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
        let g = try newContact("G", parent: underContact(c))
        let callsBefore = RecordingQueueTarget.calls.count

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, callsBefore, "nothing is sent")
        XCTAssertEqual(try queueEntries().compactMap { $0["recordId"] as? String }, [a, c, g])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    func test_givenDependantWhoseOnlyReferenceToTheBlockedParentIsParentRef_whenSynced_thenParkedAndNotSent() throws {
        let a = try newAccount("A")
        let c = try newContact("C", parent: underAccount(a))
        // the create no longer holds the parent id: only parentRef links it
        try keepOnlyParentRef(c, soupName: Self.contacts, field: "AccountId")
        reject(posts: ["A"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenParkedTree_whenRootRetried_thenWholeTreePendingAndSentInOrder() throws {
        let t = try tree()
        try keepOnlyParentRef(t.c, soupName: Self.contacts, field: "AccountId")
        try keepOnlyParentRef(t.g, soupName: Self.contacts, field: "ReportsToId")
        reject(posts: ["A"])
        try runQueueSync()
        let rootSequence = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == t.a }?["sequence"] as? Int)

        try syncManager.retryParkedEntries([NSNumber(value: rootSequence)])

        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING", "PENDING", "PENDING"])
        RecordingQueueTarget.responder = { _ in .success(nil) }
        let callsBefore = RecordingQueueTarget.calls.count
        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.dropFirst(callsBefore).map { $0.label }, ["POST Account", "POST Contact", "POST Contact", "PATCH Contact/srv_3"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedTree_whenRootDiscarded_thenTreeRemovedRowsRevertedAndUnrelatedKept() throws {
        let t = try tree()
        try keepOnlyParentRef(t.c, soupName: Self.contacts, field: "AccountId")
        try keepOnlyParentRef(t.g, soupName: Self.contacts, field: "ReportsToId")
        reject(posts: ["A"])
        try runQueueSync()
        let rootSequence = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == t.a }?["sequence"] as? Int)

        try syncManager.discardParkedEntries([NSNumber(value: rootSequence)])

        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, t.a))
        XCTAssertNil(try record(Self.contacts, t.c))
        XCTAssertNil(try record(Self.contacts, t.g))
    }

    func test_givenParkedServerRootWithChildren_whenRootDiscarded_thenRowKeptWithDirtyFlagsClearedAndChildrenRemoved() throws {
        let serverId = "001000000000001AAA"
        try seedServerRecord(Self.accounts, id: serverId, type: "Account", fields: ["Name": "s"])
        try syncManager.updateLocal(soupName: Self.accounts, id: serverId, changes: ["Name": "edited"])
        let c = try newContact("C", parent: underAccount(serverId))
        let g = try newContact("G", parent: underContact(c))
        try keepOnlyParentRef(c, soupName: Self.contacts, field: "AccountId")
        try keepOnlyParentRef(g, soupName: Self.contacts, field: "ReportsToId")
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(400)) : .success(nil) }
        try runQueueSync()
        let rootSequence = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == serverId }?["sequence"] as? Int)

        try syncManager.discardParkedEntries([NSNumber(value: rootSequence)])

        XCTAssertTrue(try queueEntries().isEmpty)
        let row = try XCTUnwrap(try record(Self.accounts, serverId), "the server row is retained")
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            XCTAssertNotEqual((row[name] as? NSNumber)?.boolValue, true, name)
        }
        XCTAssertNil(try record(Self.contacts, c))
        XCTAssertNil(try record(Self.contacts, g))
    }
}

/// Network-free tests of the `type: "queue"` target of the JSON sync config (`usersyncs.json` of the test app).
class QueueSyncConfigTests: QueueStoreTestCase {
    override class var storeName: String { return "QueueSyncConfigTests" }

    private func createSyncsFromConfig() throws {
        let config = try XCTUnwrap(SyncsConfig(resourceAtPath: "usersyncs.json"))
        config.createSyncs(store)
    }

    func test_givenQueueTargetWithoutSoupName_whenSyncsCreated_thenSyncUpOnQueueSoupWithTargetOptions() throws {
        try createSyncsFromConfig()

        let sync = try XCTUnwrap(syncManager.syncStatus(forName: "queueSyncUp"))
        XCTAssertEqual(sync.type, .up)
        XCTAssertEqual(sync.soupName, SyncQueue.soupName)
        let target = try XCTUnwrap(sync.target as? QueueSyncUpTarget)
        XCTAssertEqual(target.onPermanentError, .stop)
        XCTAssertEqual(target.maxAttempts, 3)
        XCTAssertEqual(sync.mergeMode, .leaveIfChanged)
    }

    func test_givenQueueTargetWithSoupName_whenSyncsCreated_thenSoupNameKeptAndDefaultsRead() throws {
        try createSyncsFromConfig()

        let sync = try XCTUnwrap(syncManager.syncStatus(forName: "queueSyncUpWithSoup"))
        XCTAssertEqual(sync.soupName, "my_queue")
        let target = try XCTUnwrap(sync.target as? QueueSyncUpTarget)
        XCTAssertEqual(target.onPermanentError, .park)
        XCTAssertEqual(target.maxAttempts, 0)
        XCTAssertEqual(sync.mergeMode, .overwrite)
    }

    func test_givenSyncsAlreadyCreated_whenCreatedAgain_thenSameSyncs() throws {
        try createSyncsFromConfig()
        let syncId = try XCTUnwrap(syncManager.syncStatus(forName: "queueSyncUp")).syncId

        try createSyncsFromConfig()

        XCTAssertEqual(try XCTUnwrap(syncManager.syncStatus(forName: "queueSyncUp")).syncId, syncId)
    }

    func test_givenTargetDictionaries_whenBuilt_thenQueueTypeAndImplKeyBuildQueueTargetAndOthersUnchanged() {
        XCTAssertTrue(SyncUpTarget.build(dict: ["type": "queue"]) is QueueSyncUpTarget)
        XCTAssertTrue(SyncUpTarget.build(dict: ["iOSImpl": "SFQueueSyncUpTarget"]) is QueueSyncUpTarget)
        XCTAssertFalse(SyncUpTarget.build(dict: ["type": "rest"]) is QueueSyncUpTarget)
        XCTAssertTrue(SyncUpTarget.build(dict: ["type": "rest"]) is CollectionSyncUpTarget)
        XCTAssertTrue(SyncUpTarget.build(dict: nil) is CollectionSyncUpTarget)
        XCTAssertTrue(SyncUpTarget.build(dict: ["iOSImpl": "SFParentChildrenSyncUpTarget"]) is ParentChildrenSyncUpTarget)
        XCTAssertNil(SyncUpTarget.build(dict: ["type": "unknown"]))
    }
}
