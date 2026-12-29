//
//  QueueConflictTests.swift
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

/// Shared setup of the network-free queue tests that need a record soup, a sync manager and the recording target.
class QueueStoreTestCase: XCTestCase {
    class var storeName: String { return "QueueStoreTestCase" }
    static let accounts = "accounts"
    static let contacts = "contacts"

    var store: SmartStore!
    var syncManager: SyncManager!

    override func setUpWithError() throws {
        RecordingQueueTarget.reset()
        SmartStore.removeSharedGlobal(withName: Self.storeName)
        store = try XCTUnwrap(SmartStore.sharedGlobal(withName: Self.storeName))
        try registerRecordSoup(Self.accounts)
        try registerRecordSoup(Self.contacts)
        syncManager = try XCTUnwrap(SyncManager.sharedInstance(store: store))
    }

    override func tearDown() {
        SyncManager.removeSharedInstance(store: store)
        SmartStore.removeSharedGlobal(withName: Self.storeName)
        RecordingQueueTarget.reset()
        super.tearDown()
    }

    func registerRecordSoup(_ soupName: String) throws {
        let paths = ["Id", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]
        let indices = paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: soupName, withIndices: indices)
    }

    func allRecords(_ soupName: String) throws -> [[String: Any]] {
        let querySpec = try XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 1000))
        return try XCTUnwrap(store.query(using: querySpec, startingFromPageIndex: 0) as? [[String: Any]])
    }

    func record(_ soupName: String, _ id: String) throws -> [String: Any]? {
        return try allRecords(soupName).first { $0["Id"] as? String == id }
    }

    func queueEntries() throws -> [[String: Any]] {
        return try allRecords(SyncQueue.soupName).sorted { ($0["sequence"] as? Int ?? 0) < ($1["sequence"] as? Int ?? 0) }
    }

    func status(_ entry: [String: Any]) -> String? { return entry["status"] as? String }

    func flag(_ record: [String: Any]?, _ name: String) -> Bool? {
        return (record?[name] as? NSNumber)?.boolValue
    }

    @discardableResult
    func seedServerRecord(_ soupName: String, id: String, type: String, fields: [String: Any] = [:]) throws -> [String: Any] {
        var record = fields
        record["Id"] = id
        record["attributes"] = ["type": type]
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            record[name] = false
        }
        return try XCTUnwrap(store.upsert(entries: [record], forSoupNamed: soupName).first as? [String: Any])
    }

    func restError(_ code: Int, _ body: [String: Any] = ["error": "rejected"]) -> NSError {
        return NSError(domain: SFRestErrorDomain, code: code, userInfo: body)
    }

    func notFound(_ code: String = "NOT_FOUND") -> NSError {
        return restError(404, ["error": [["errorCode": code, "message": "no such record"]]])
    }

    func labels() -> [String] {
        return RecordingQueueTarget.calls.map { $0.label }
    }

    /// Runs a queue sync and waits for its final state.
    @discardableResult
    func runQueueSync(target: QueueSyncUpTarget? = nil, mergeMode: SyncMergeMode = .overwrite, name: String? = nil) throws -> SyncState {
        let expectation = self.expectation(description: "queue sync finished")
        let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: mergeMode)
        var finished = false
        let started = try syncManager.syncUp(target: target ?? RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: name) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        XCTAssertNotNil(started)
        wait(for: [expectation], timeout: 30)
        let sync = try XCTUnwrap(started)
        return try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: sync.syncId)))
    }

    func lastErrorText(_ entry: [String: Any]) -> String {
        return "\(entry["lastError"] ?? "")"
    }
}

/// Network-free tests of the per-record conflict check of the queue replay (`LEAVE_IF_CHANGED`).
class QueueConflictTests: QueueStoreTestCase {
    override class var storeName: String { return "QueueConflictTests" }

    private let older = "2024-01-01T00:00:00.000+0000"
    private let newer = "2024-02-01T00:00:00.000+0000"

    private func seedAccount(_ id: String, name: String = "a", modified: String? = nil, extra: [String: Any] = [:]) throws {
        var fields: [String: Any] = ["Name": name]
        if let modified = modified { fields["LastModifiedDate"] = modified }
        fields.merge(extra) { _, new in new }
        try seedServerRecord(Self.accounts, id: id, type: "Account", fields: fields)
    }

    private func serverDate(_ date: String, field: String = "LastModifiedDate") {
        RecordingQueueTarget.retrieveResponder = { _ in .success([field: date]) }
    }

    private func update(_ id: String, _ name: String) throws {
        try syncManager.updateLocal(soupName: Self.accounts, id: id, changes: ["Name": name])
    }

    // MARK: 1 - 3 comparison

    func test_givenLeaveIfChangedAndServerNewer_whenUpdateReplayed_thenParkedWithConflictErrorAndNothingSent() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        serverDate(newer)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertTrue(lastErrorText(entries[0]).contains("Server record changed since the last sync down"))
        let stored = try record(Self.accounts, "acc1")
        XCTAssertEqual(flag(stored, kSyncTargetLocallyUpdated), true)
        XCTAssertEqual(flag(stored, kSyncTargetLocal), true)
        XCTAssertNotNil(stored?[kSyncTargetLastError])
        XCTAssertEqual(stored?["Name"] as? String, "a1")
    }

    func test_givenLeaveIfChangedAndServerOlderOrEqual_whenUpdateReplayed_thenSentAndEntryRemoved() throws {
        try seedAccount("acc1", modified: newer)
        try seedAccount("acc2", modified: newer)
        try update("acc1", "a1")
        try update("acc2", "b1")
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc1" ? self.older : self.newer]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1", "PATCH Account/acc1", "RETRIEVE Account/acc2", "PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenLeaveIfChanged_whenDeleteReplayed_thenParkedIfServerNewerAndSentIfOlder() throws {
        try seedAccount("acc1", modified: older)
        try seedAccount("acc2", modified: newer)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "acc1")
        try syncManager.deleteLocal(soupName: Self.accounts, id: "acc2")
        // acc1: server newer than local (conflict); acc2: server strictly older than local (passes)
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc1" ? self.newer : self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1", "RETRIEVE Account/acc2", "DELETE Account/acc2"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0]["recordId"] as? String, "acc1")
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertNotNil(try record(Self.accounts, "acc1"))
        XCTAssertNil(try record(Self.accounts, "acc2"))
    }

    // MARK: 4 - 6 when the check applies

    func test_givenOverwrite_whenUpdateAndDeleteReplayed_thenNoRetrieve() throws {
        try seedAccount("acc1", modified: older)
        try seedAccount("acc2", modified: older)
        try update("acc1", "a1")
        try syncManager.deleteLocal(soupName: Self.accounts, id: "acc2")
        serverDate(newer)

        let sync = try runQueueSync(mergeMode: .overwrite)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "DELETE Account/acc2"])
    }

    func test_givenLeaveIfChanged_whenCreateAndUpsertCreateReplayed_thenNoRetrieve() throws {
        try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "plain", "LastModifiedDate": older])
        try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "up", "ExtId__c": "X1", "LastModifiedDate": older])
        serverDate(newer)
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "UPSERT Account"])
    }

    func test_givenLeaveIfChanged_whenLocalIdDeleteReplayed_thenNoRetrieveAndRecordRemoved() throws {
        let created = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "never", "LastModifiedDate": older])
        let localId = try XCTUnwrap(created["Id"] as? String)
        // the CREATE is rejected (parked), and a DELETE of the never-synced record is queued behind it
        var delete = SyncQueue.buildEntry(sequence: 100, soupName: Self.accounts, recordId: localId, sobjectType: "Account", kind: .delete, changes: nil)
        delete["sequence"] = 100
        _ = store.upsert(entries: [delete], forSoupNamed: SyncQueue.soupName)
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        serverDate(newer)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, localId))
    }

    // MARK: 7 - 9 not found, STOP, dependants

    func test_givenRetrieveAnswers404_whenUpdateReplayed_thenParkedAsDeletedOnServer() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in .failure(self.notFound()) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertTrue(lastErrorText(entries[0]).contains("Server record was deleted"))
    }

    func test_givenRetrieveAnswers404_whenDeleteReplayed_thenSuccessWithoutDeleteRequest() throws {
        try seedAccount("acc1", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "acc1")
        RecordingQueueTarget.retrieveResponder = { _ in .failure(self.notFound("ENTITY_IS_DELETED")) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, "acc1"))
    }

    func test_givenStopPolicy_whenConflict_thenParkedAndSyncContinues() throws {
        try seedAccount("acc1", modified: older)
        try seedAccount("acc2", modified: newer)
        try update("acc1", "a1")
        try update("acc2", "b1")
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.newer]) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1", "RETRIEVE Account/acc2", "PATCH Account/acc2"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(status(entries[0]), "PARKED")
    }

    func test_givenConflict_whenLaterEntriesAndReferencesExist_thenDependantsParkedWithoutError() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        try update("acc1", "a2")
        try syncManager.createLocal(soupName: Self.contacts, record: ["attributes": ["type": "Contact"], "LastName": "c", "AccountId": "acc1"])
        serverDate(newer)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PARKED"])
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertEqual(entries[1]["attempts"] as? Int, 0)
        XCTAssertNil(entries[1]["lastError"])
        XCTAssertEqual(entries[2]["attempts"] as? Int, 0)
    }

    // MARK: 10 - 11 once per record, independent records

    func test_givenTwoUpdatesOfOneRecordAndOlderServer_whenReplayed_thenOneRetrieveAndBothSent() throws {
        try seedAccount("acc1", modified: newer)
        try update("acc1", "a1")
        try update("acc1", "a2")
        serverDate(older)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1", "PATCH Account/acc1", "PATCH Account/acc1"])
        let payloads = RecordingQueueTarget.calls.filter { $0.method == "PATCH" }.map { $0.fields["Name"] as? String }
        XCTAssertEqual(payloads, ["a1", "a2"], "the two updates are sent in queue order")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenConflictOnOneRecord_whenAnotherRecordHasNone_thenOtherRecordSent() throws {
        try seedAccount("acc1", modified: older)
        try seedAccount("acc2", modified: newer)
        try update("acc1", "a1")
        try update("acc2", "b1")
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc1" ? self.newer : self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1", "RETRIEVE Account/acc2", "PATCH Account/acc2"])
        XCTAssertEqual(try queueEntries().count, 1)
    }

    // MARK: 12 - 13 failures of the retrieve

    func test_givenRetrieveFailsWithRecordLevelError_whenParkPolicy_thenEntryParked() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in .failure(self.restError(400, ["error": [["errorCode": "INVALID_FIELD", "message": "no such column"]]])) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertTrue(lastErrorText(entries[0]).contains("INVALID_FIELD"))
    }

    func test_givenRetrieveFailsWithRecordLevelError_whenStopPolicy_thenSyncFailsAndEntryStaysPending() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in .failure(self.restError(400)) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        let entries = try queueEntries()
        XCTAssertEqual(status(entries[0]), "PENDING")
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
    }

    func test_givenRetrieveFailsWithTransientError_whenReplayed_thenSyncFailsEntryPendingAndNothingParked() throws {
        try seedAccount("acc1", modified: older)
        try seedAccount("acc2", modified: older)
        try update("acc1", "a1")
        try update("acc2", "b1")
        var expectedAttempts = 0
        for error in [restError(500), NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)] {
            RecordingQueueTarget.retrieveResponder = { _ in .failure(error) }

            let sync = try runQueueSync(mergeMode: .leaveIfChanged)

            expectedAttempts += 1
            XCTAssertEqual(sync.status, .failed)
            let after = try queueEntries()
            XCTAssertEqual(after.map { status($0) }, ["PENDING", "PENDING"])
            XCTAssertEqual(after.map { $0["attempts"] as? Int }, [expectedAttempts, 0], "one increment after each failed run, none for the entry behind")
        }
        let entries = try queueEntries()
        XCTAssertEqual(entries[0]["attempts"] as? Int, 2, "one attempt per run for the entry that failed")
        XCTAssertEqual(entries[1]["attempts"] as? Int, 0, "the entry behind it was never tried")
        XCTAssertEqual(labels().filter { $0.hasPrefix("PATCH") }.count, 0)
    }

    // MARK: 14 - 15 dates

    func test_givenNoLocalDate_whenUpdateReplayed_thenPasses() throws {
        try seedAccount("acc1")
        try update("acc1", "a1")
        serverDate(newer)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"], "no retrieve is sent when there is no local date")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenCustomModificationDateField_whenReplayed_thenUsedOnBothSides() throws {
        // the default field would pass (local is newer), the custom one is a conflict
        try seedAccount("acc1", modified: newer, extra: ["ModX": older])
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older, "ModX": self.newer]) }
        let target = RecordingQueueTarget()
        target.modificationDateFieldName = "ModX"

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        XCTAssertEqual(status(try queueEntries()[0]), "PARKED")
    }

    // MARK: 16 - 17 skip marker and entry json

    func test_givenEntryWithSkipMarker_whenReplayed_thenSentWithoutRetrieveAndRemoved() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        try update("acc1", "a2")
        var first = try XCTUnwrap(try queueEntries().first)
        first[SyncQueue.skipConflictCheckField] = true
        _ = try store.upsert(entries: [first], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)
        serverDate(newer)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc1"], "the marked entry is sent unchecked and decides for the record")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenEntryJson_whenLoaded_thenSkipConflictCheckDefaultsToFalse() throws {
        var raw = SyncQueue.buildEntry(sequence: 1, soupName: Self.accounts, recordId: "acc1", sobjectType: "Account", kind: .update, changes: ["Name": "n"])
        raw[SmartStore.soupEntryId] = NSNumber(value: 1)
        XCTAssertEqual(QueueEntry(raw)?.skipConflictCheck, false, "entries written before the marker existed load")
        raw[SyncQueue.skipConflictCheckField] = true
        XCTAssertEqual(QueueEntry(raw)?.skipConflictCheck, true)
        raw[SyncQueue.skipConflictCheckField] = false
        XCTAssertEqual(QueueEntry(raw)?.skipConflictCheck, false)
    }

    // MARK: 26b records created in the run

    func test_givenUpsertCreateOntoCachedRecordWithDate_whenUpdatedLaterInTheSameRun_thenNoRetrieve() throws {
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "cached", "LastModifiedDate": older])
        let created = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "n", "ExtId__c": "X1"])
        let localId = try XCTUnwrap(created["Id"] as? String)
        try syncManager.updateLocal(soupName: Self.accounts, id: localId, changes: ["Name": "n1"])
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        serverDate(newer)

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().filter { $0.hasPrefix("RETRIEVE") }, [], "the record was written in this run: exempt although the cached date is older than the server's")
        XCTAssertTrue(labels().contains("PATCH Account/srvS"))
        XCTAssertEqual(try record(Self.accounts, "srvS")?["LastModifiedDate"] as? String, older)
    }

    func test_givenLegacyUpdateOnTempIdWithModificationDate_whenUpsertCreateReplayedOntoCachedRecord_thenCachedDateKept() throws {
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "cached", "LastModifiedDate": older])
        let created = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "n", "ExtId__c": "X1"])
        let localId = try XCTUnwrap(created["Id"] as? String)
        // queued before updateLocal rejected the field
        var legacy = SyncQueue.buildEntry(sequence: 100, soupName: Self.accounts, recordId: localId, sobjectType: "Account", kind: .update,
                                          changes: ["Name": "n1", "LastModifiedDate": "2999-01-01T00:00:00.000+0000"])
        legacy["sequence"] = 100
        _ = store.upsert(entries: [legacy], forSoupNamed: SyncQueue.soupName)
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }

        try runQueueSync(target: target, mergeMode: .overwrite)

        XCTAssertEqual(try record(Self.accounts, "srvS")?["LastModifiedDate"] as? String, older)
    }

    func test_givenSameAccountInTwoSoupsAnd15And18CharIds_whenUpdatesReplayed_thenOneRetrieveAndNoFalseConflict() throws {
        let id15 = "001000000000001"
        let id18 = "001000000000001AAA"
        try seedAccount(id15, modified: older)
        try seedServerRecord(Self.contacts, id: id18, type: "Account", fields: ["Name": "a", "LastModifiedDate": older])
        try update(id15, "a1")
        try syncManager.updateLocal(soupName: Self.contacts, id: id18, changes: ["Name": "a2"])
        var retrieves = 0
        // The first answer is older than the local copy; a second retrieve would see the "newer" date written by the first PATCH
        RecordingQueueTarget.retrieveResponder = { _ in
            retrieves += 1
            return .success(["LastModifiedDate": retrieves == 1 ? self.older : self.newer])
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(retrieves, 1)
        XCTAssertEqual(labels().filter { $0.hasPrefix("PATCH") }.count, 2)
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenSameIdInAnotherObjectType_whenUpdatesReplayed_thenEachTypeIsChecked() throws {
        try seedAccount("acc1", modified: older)
        try seedServerRecord(Self.contacts, id: "acc1", type: "Contact", fields: ["Name": "c", "LastModifiedDate": older])
        try update("acc1", "a1")
        try syncManager.updateLocal(soupName: Self.contacts, id: "acc1", changes: ["Name": "c1"])
        serverDate(older)

        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(labels().filter { $0.hasPrefix("RETRIEVE") }.count, 2)
    }


    func test_givenEntryDroppedWhileConflictLookupInFlight_whenLookupPasses_thenNothingIsSent() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in
            // An overwriting sync down saves the record and drops its entries while the request is in flight
            try? SyncQueue.dropEntries(in: self.store, soupName: Self.accounts, ids: ["acc1"])
            return .success(["LastModifiedDate": self.older])
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenEntryDroppedWhileConflictLookupInFlight_whenLookupFindsConflict_thenEntryNotResurrected() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in
            try? SyncQueue.dropEntries(in: self.store, soupName: Self.accounts, ids: ["acc1"])
            return .success(["LastModifiedDate": self.newer])
        }

        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    // MARK: second-pass additions

    func test_givenOfflineEditTriesToSetTheModificationDate_whenReplayed_thenRejectedAndConflictCheckUsesTheSyncDownValue() throws {
        try seedAccount("acc1", modified: older)
        XCTAssertThrowsError(try syncManager.updateLocal(soupName: Self.accounts, id: "acc1", changes: ["Name": "a1", "LastModifiedDate": "2999-01-01T00:00:00.000+0000"]))
        try update("acc1", "a1")
        serverDate(newer)

        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"], "the server is newer than the last sync down: conflict")
        XCTAssertEqual(status(try queueEntries()[0]), "PARKED")
        XCTAssertEqual(try record(Self.accounts, "acc1")?["LastModifiedDate"] as? String, older)
    }


    // MARK: caller-supplied date on a create

    func test_givenCreateWithCallerDate_whenReplayedThenUpdatedAfterServerChange_thenCallerDateIsNotKeptAndUpdateIsSentWithoutCheck() throws {
        let created = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "n", "LastModifiedDate": "2999-01-01T00:00:00.000+0000"])
        let localId = try XCTUnwrap(created["Id"] as? String)
        try runQueueSync(mergeMode: .leaveIfChanged)
        XCTAssertNil(try record(Self.accounts, "srv_1")?["LastModifiedDate"], "the caller value must not become the last-synced time")
        XCTAssertNil(try record(Self.accounts, localId))

        RecordingQueueTarget.reset()
        try update("srv_1", "n1")
        serverDate(newer)
        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(labels(), ["PATCH Account/srv_1"], "no local date: no fetch, sent")
    }

    func test_givenUpsertCreateOntoCachedRecord_whenReplayedThenUpdatedAfterServerChange_thenCachedDateIsTheBaselineAndConflictDetected() throws {
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "cached", "LastModifiedDate": older])
        try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "up", "ExtId__c": "X1", "LastModifiedDate": "2999-01-01T00:00:00.000+0000"])
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: target, mergeMode: .leaveIfChanged)
        XCTAssertEqual(try record(Self.accounts, "srvS")?["LastModifiedDate"] as? String, older, "the cached sync-down value wins over the caller value")

        RecordingQueueTarget.reset()
        try update("srvS", "n1")
        serverDate(newer)
        try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(labels(), ["RETRIEVE Account/srvS"])
        XCTAssertEqual(status(try queueEntries()[0]), "PARKED")
    }

    func test_givenRetrieveAnswers2xxWithoutTheDate_whenUpdateReplayed_thenCountsAsConflict() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in .success([:]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertTrue(lastErrorText(entries[0]).contains("Server record changed since the last sync down"))
    }

    func test_givenRetrieveAnswers404WithAnotherCode_whenDeleteReplayed_thenRecordLevelPermanentErrorAndNothingCompletedLocally() throws {
        try seedAccount("acc1", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "acc1")
        RecordingQueueTarget.retrieveResponder = { _ in .failure(self.notFound("INVALID_TYPE")) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["RETRIEVE Account/acc1"], "no DELETE is sent")
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertTrue(lastErrorText(entries[0]).contains("INVALID_TYPE"))
        XCTAssertNotNil(try record(Self.accounts, "acc1"), "the delete is not completed locally")
    }

    func test_givenRetrieveAnswers404WithAnotherCode_whenUpdateReplayed_thenParkedAsPermanentErrorNotAsDeletedOnServer() throws {
        try seedAccount("acc1", modified: older)
        try update("acc1", "a1")
        RecordingQueueTarget.retrieveResponder = { _ in .failure(self.notFound("INVALID_TYPE")) }

        try runQueueSync(mergeMode: .leaveIfChanged)

        let entries = try queueEntries()
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertFalse(lastErrorText(entries[0]).contains("Server record was deleted"))
    }

    func test_givenTarget_whenRetrieveRequestBuilt_thenGetOfTheRecordWithTheModificationDateFieldOnly() throws {
        // the REST client only exists for a logged in user; nothing is sent
        let originalUser = UserAccountManager.shared.currentUserAccount
        defer { UserAccountManager.shared.currentUserAccount = originalUser }
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "queue-conflict-tests", clientId: "fakeClientId", encrypted: true))
        credentials.setValue("queueConflictTestsUser", forKey: "userId")
        credentials.setValue("queueConflictTestsOrg", forKey: "organizationId")
        let user = UserAccount(credentials: credentials)
        user.setValue(UserAccount.LoginState.loggedIn.rawValue, forKey: "loginState")
        UserAccountManager.shared.currentUserAccount = user

        let target = QueueSyncUpTarget()
        let request = target.modificationDateRequest("Account", objectId: "acc1")
        XCTAssertEqual(request.method, .GET)
        XCTAssertTrue(request.path.hasSuffix("/sobjects/Account/acc1"), request.path)
        XCTAssertEqual(request.queryParams?["fields"] as? String, "LastModifiedDate")

        target.modificationDateFieldName = "ModX"
        XCTAssertEqual(target.modificationDateRequest("Account", objectId: "acc1").queryParams?["fields"] as? String, "ModX")
    }

}

/// Network-free tests of the batched replay: consecutive independent entries sent in one Composite request, and the conflict checks
/// fetched in one Composite request. The recording target answers a Composite request like the single requests (`responder`,
/// `retrieveResponder`), unless `compositeOutcome` says otherwise.
class QueueBatchedReplayTests: QueueStoreTestCase {
    override class var storeName: String { return "QueueBatchedReplayTests" }

    private var originalUser: UserAccount?
    private let older = "2024-01-01T00:00:00.000+0000"
    private let newer = "2024-02-01T00:00:00.000+0000"

    override func setUpWithError() throws {
        try super.setUpWithError()
        RecordingQueueTarget.defaultBatchSize = QueueSyncUpTarget.compositeLimit
        // The request objects of the batches need a REST client, which only exists for a logged in user; nothing is sent
        originalUser = UserAccountManager.shared.currentUserAccount
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "queue-batched-replay-tests", clientId: "fakeClientId", encrypted: true))
        credentials.setValue("queueBatchedReplayTestsUser", forKey: "userId")
        credentials.setValue("queueBatchedReplayTestsOrg", forKey: "organizationId")
        let user = UserAccount(credentials: credentials)
        user.setValue(UserAccount.LoginState.loggedIn.rawValue, forKey: "loginState")
        UserAccountManager.shared.currentUserAccount = user
    }

    override func tearDown() {
        QueueSyncUpTask.beforeCreateRegistered = nil
        QueueSyncUpTask.createRereadFault = nil
        QueueSyncUpTask.beforeBatchDispatch = nil
        QueueSyncUpTask.beforeLookupOutcomeSaved = nil
        QueueSyncUpTask.afterStartupSnapshot = nil
        UserAccountManager.shared.currentUserAccount = originalUser
        super.tearDown()
    }

    // MARK: helpers

    /// The requests that were sent: `C<n>` for a Composite request of n sub-requests, the label of a single request otherwise.
    private func requests() -> [String] {
        var result: [String] = []
        var skip = 0
        for call in RecordingQueueTarget.calls {
            if skip > 0 { skip -= 1; continue }
            if call.method == "COMPOSITE" {
                let count = (call.fields["count"] as? Int) ?? 0
                skip = count
                result.append("C\(count)")
            } else {
                result.append(call.label)
            }
        }
        return result
    }

    private func composite(_ index: Int) -> [String] {
        let all = RecordingQueueTarget.composites
        return index < all.count ? all[index].map { $0.label } : []
    }

    private func seedAccount(_ id: String, modified: String? = nil, name: String = "a") throws {
        var fields: [String: Any] = ["Name": name]
        if let modified = modified { fields["LastModifiedDate"] = modified }
        try seedServerRecord(Self.accounts, id: id, type: "Account", fields: fields)
    }

    /// Seeds the accounts and queues an update of each
    private func seedUpdates(_ ids: [String], modified: String? = nil) throws {
        for id in ids {
            try seedAccount(id, modified: modified)
            try syncManager.updateLocal(soupName: Self.accounts, id: id, changes: ["Name": "x_\(id)"])
        }
    }

    @discardableResult
    private func createAccount(_ name: String) throws -> String {
        let saved = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": name])
        return try XCTUnwrap(saved["Id"] as? String)
    }

    @discardableResult
    private func createContact(_ name: String, parent: String) throws -> String {
        let link = LocalParent(soupName: Self.accounts, id: parent, referenceField: "AccountId")
        let saved = try syncManager.createLocal(soupName: Self.contacts, record: ["attributes": ["type": "Contact"], "LastName": name], parent: link)
        return try XCTUnwrap(saved["Id"] as? String)
    }

    private func entry(for recordId: String) throws -> [String: Any]? {
        return try queueEntries().first { $0["recordId"] as? String == recordId }
    }

    private func removeQueueRow(for recordId: String) throws {
        let row = try XCTUnwrap(try entry(for: recordId))
        let id = try XCTUnwrap(row[SmartStore.soupEntryId] as? NSNumber)
        try store.remove(entryIds: [id], forSoupNamed: SyncQueue.soupName)
    }

    private func rewriteQueueRow(for recordId: String, _ change: (inout [String: Any]) -> Void) throws {
        var row = try XCTUnwrap(try entry(for: recordId))
        change(&row)
        _ = store.upsert(entries: [row], forSoupNamed: SyncQueue.soupName)
    }

    private var inFlightIds: Set<NSNumber> { return QueueInFlightCreates.entryIds(store: ObjectIdentifier(store)) }

    /// Starts a queue sync without waiting for it
    private func startQueueSync(target: QueueSyncUpTarget? = nil, mergeMode: SyncMergeMode = .overwrite, fieldlist: [String] = [], finished: XCTestExpectation) throws -> SyncState {
        let options = SyncOptions.newSyncOptions(forSyncUp: fieldlist, mergeMode: mergeMode)
        var done = false
        return try XCTUnwrap(try syncManager.syncUp(target: target ?? RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !done {
                done = true
                finished.fulfill()
            }
        })
    }

    private func finalState(_ sync: SyncState) throws -> SyncState {
        return try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: sync.syncId)))
    }

    private func subResultFailure(_ status: Int, _ body: Any? = nil) -> CompositeSubResult {
        return CompositeSubResult(referenceId: "r", httpStatusCode: status, body: body)
    }

    // MARK: 1 - 3 batches and the batch size

    func test_givenThreeIndependentUpdatesWithoutStoredDate_whenReplayed_thenOneCompositeOfThreePatches() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3"])
        XCTAssertEqual(composite(0), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc3"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertEqual(try record(Self.accounts, "acc2")?["Name"] as? String, "x_acc2")
        XCTAssertEqual(flag(try record(Self.accounts, "acc2"), kSyncTargetLocal), false)
    }

    func test_givenSixtyCreates_whenReplayed_thenCompositesOf25And25And10CompletedInOrder() throws {
        for n in 1...60 { try createAccount("n\(n)") }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.composites.map { $0.count }, [25, 25, 10])
        XCTAssertEqual(requests(), ["C25", "C25", "C10"])
        XCTAssertTrue(try queueEntries().isEmpty)
        let records = try allRecords(Self.accounts)
        XCTAssertEqual(records.count, 60)
        for n in 1...60 {
            let stored = try XCTUnwrap(records.first { $0["Name"] as? String == "n\(n)" })
            XCTAssertEqual(stored["Id"] as? String, "srv_\(n)")
        }
    }

    func test_givenMaxBatchSizeOne_whenReplayed_thenOneRequestPerEntry() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        let target = RecordingQueueTarget()
        target.maxBatchSize = 1

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc3"])
    }

    func test_givenMaxBatchSize_whenSetSerializedAndBuilt_thenClampedAndKept() throws {
        let target = QueueSyncUpTarget()
        XCTAssertEqual(target.maxBatchSize, 25)
        target.maxBatchSize = 0
        XCTAssertEqual(target.maxBatchSize, 1)
        target.maxBatchSize = -4
        XCTAssertEqual(target.maxBatchSize, 1)
        target.maxBatchSize = 100
        XCTAssertEqual(target.maxBatchSize, 25)
        target.maxBatchSize = 7

        let dict = target.asDict()
        XCTAssertEqual(dict["maxBatchSize"] as? Int, 7)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: dict as? [AnyHashable: Any]).maxBatchSize, 7)
        // as it comes from a JSON configuration
        XCTAssertEqual(QueueSyncUpTarget.build(dict: ["maxBatchSize": 3]).maxBatchSize, 3)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: ["maxBatchSize": 99]).maxBatchSize, 25)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: ["maxBatchSize": 0]).maxBatchSize, 1)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: [:]).maxBatchSize, 25)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: ["maxBatchSize": "ten"]).maxBatchSize, 25)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: ["maxBatchSize": true]).maxBatchSize, 25)
        XCTAssertEqual(QueueSyncUpTarget.build(dict: ["maxBatchSize": 2.5]).maxBatchSize, 25)
    }

    // MARK: 4 - 9 which entries are batched

    func test_givenCreateThenUpdateOfTheSameLocalRecord_whenReplayed_thenTwoRequests() throws {
        let id = try createAccount("a")
        try syncManager.updateLocal(soupName: Self.accounts, id: id, changes: ["Name": "b"])

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["POST Account", "PATCH Account/srv_1"])
    }

    func test_givenChildCreatedBehindItsParent_whenReplayed_thenParentAloneThenChildWithRemappedParent() throws {
        let account = try createAccount("parent")
        try createContact("child", parent: account)

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["POST Account", "POST Contact"])
        let contactCall = try XCTUnwrap(RecordingQueueTarget.calls.last)
        XCTAssertEqual(contactCall.fields["AccountId"] as? String, "srv_1")
    }

    func test_givenParentThenUnrelatedUpdateThenChild_whenReplayed_thenBatchOfParentAndUpdateThenChild() throws {
        let account = try createAccount("parent")
        try seedUpdates(["u1"])
        try createContact("child", parent: account)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "POST Contact"])
        XCTAssertEqual(composite(0), ["POST Account", "PATCH Account/u1"])
        XCTAssertEqual(RecordingQueueTarget.calls.last?.fields["AccountId"] as? String, "srv_1")
    }

    func test_givenMixedUnrelatedEntries_whenReplayed_thenOneRequestAndOutcomesLikeSingleRequests() throws {
        try createAccount("new")
        try seedUpdates(["u1"])
        try seedAccount("d1")
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d1")

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3"])
        XCTAssertEqual(composite(0), ["POST Account", "PATCH Account/u1", "DELETE Account/d1"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, "d1"))
        XCTAssertNotNil(try record(Self.accounts, "srv_1"))
        XCTAssertEqual(try record(Self.accounts, "u1")?["Name"] as? String, "x_u1")
    }

    func test_givenDeletesAroundAnUpsert_whenReplayed_thenBatchUpsertAloneBatch() throws {
        for id in ["d1", "d2", "d3", "d4"] { try seedAccount(id) }
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d1")
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d2")
        try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "up", "ExtId__c": "X1"])
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d3")
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d4")
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "UPSERT Account", "C2"])
        XCTAssertEqual(composite(0), ["DELETE Account/d1", "DELETE Account/d2"])
        XCTAssertEqual(composite(1), ["DELETE Account/d3", "DELETE Account/d4"])
    }

    func test_givenUpsertThatWasRejected_whenReplayed_thenNoBatchForTheRestOfTheRun() throws {
        try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "up", "ExtId__c": "X1"])
        try seedUpdates(["u1", "u2", "u3"])
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(requests().contains { $0.hasPrefix("C") }, "\(requests())")
        XCTAssertEqual(requests().filter { $0.hasPrefix("PATCH") }.count, 3)
    }

    func test_givenDeleteOfLocalIdInsideTheSpan_whenReplayed_thenCompletedLocallyAndBatchFlushedAroundIt() throws {
        try seedUpdates(["u1", "u2"])
        let localId = "local_000000042"
        _ = store.upsert(entries: [["Id": localId, "attributes": ["type": "Account"], "Name": "never", kSyncTargetLocal: true, kSyncTargetLocallyCreated: true,
                                    kSyncTargetLocallyUpdated: false, kSyncTargetLocallyDeleted: true]], forSoupNamed: Self.accounts)
        let sequence = (try queueEntries().compactMap { $0["sequence"] as? Int }.max() ?? 0) + 1
        _ = store.upsert(entries: [SyncQueue.buildEntry(sequence: sequence, soupName: Self.accounts, recordId: localId, sobjectType: "Account", kind: .delete, changes: nil)], forSoupNamed: SyncQueue.soupName)
        try seedUpdates(["u3", "u4"])

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "C2"])
        XCTAssertEqual(composite(0), ["PATCH Account/u1", "PATCH Account/u2"])
        XCTAssertEqual(composite(1), ["PATCH Account/u3", "PATCH Account/u4"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, localId))
    }

    func test_givenEntryOfTheSpanIsParked_whenBatchBuilt_thenBatchEndsThere() throws {
        let first = try createAccount("first")
        try syncManager.updateLocal(soupName: Self.accounts, id: first, changes: ["Name": "again"])
        try seedUpdates(["u1", "u2", "u3"])
        RecordingQueueTarget.onCall = { [self] call in
            if call.method == "POST" {
                try? rewriteQueueRow(for: "u2") { $0["status"] = "PARKED" }
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["POST Account", "C2", "PATCH Account/u3"])
        XCTAssertEqual(composite(0), ["PATCH Account/srv_1", "PATCH Account/u1"])
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["u2"])
    }

    func test_givenSpanHoldsARemovedEntry_whenReplayed_thenSkippedAndProgressCoversTheSpan() throws {
        try seedUpdates(["u1", "u2", "u3"])
        try removeQueueRow(for: "u2")

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2"])
        XCTAssertEqual(composite(0), ["PATCH Account/u1", "PATCH Account/u3"])
        XCTAssertEqual(sync.progress, 100)
    }

    func test_givenRemovedEntryTrailsTheBatch_whenReplayed_thenProgressReaches100() throws {
        try seedUpdates(["u1", "u2", "u3"])
        try removeQueueRow(for: "u3")

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(composite(0), ["PATCH Account/u1", "PATCH Account/u2"])
        XCTAssertEqual(sync.progress, 100)
    }

    func test_givenFirstLookupEntryRewrittenWhileWholeLookupFails_whenReplayed_thenNoAttemptChargedNotParkedAndReplayRestartsAtIt() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }
        var fired = false
        RecordingQueueTarget.onComposite = { [self] calls in
            if !fired, calls.contains(where: { $0.method == "RETRIEVE" }) {
                fired = true
                try? rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "rewritten"] }
            }
        }
        RecordingQueueTarget.compositeOutcome = { [self] calls, subs in
            // only the first lookup request fails as a whole
            fired && calls.contains(where: { $0.method == "RETRIEVE" }) && RecordingQueueTarget.composites.count == 1 ? .whole(restError(503)) : .subs(subs)
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done, "the replay restarted at the rewritten entry")
        XCTAssertEqual(requests(), ["C2", "C2", "C2"], "failed lookup, lookup again, then the writes")
        XCTAssertTrue(try queueEntries().isEmpty, "nothing was parked, no attempt stopped it")
        let patch = try XCTUnwrap(RecordingQueueTarget.calls.first { $0.method == "PATCH" && $0.objectId == "acc1" })
        XCTAssertEqual(patch.fields["Name"] as? String, "rewritten")
    }

    func test_givenFirstLookupEntryRemovedWhileWholeLookupFails_whenReplayed_thenNothingChargedAndReplayRestartsAtTheBatchStartAndFinishes() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }
        var fired = false
        RecordingQueueTarget.onComposite = { [self] calls in
            if !fired, calls.contains(where: { $0.method == "RETRIEVE" }) {
                fired = true
                try? removeQueueRow(for: "acc1")
            }
        }
        RecordingQueueTarget.compositeOutcome = { calls, subs in
            // only the first lookup request fails as a whole
            calls.contains(where: { $0.method == "RETRIEVE" }) && RecordingQueueTarget.composites.count == 1 ? .whole(self.restError(503)) : .subs(subs)
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3", "C2", "C2"], "failed lookup, lookup of the remaining entries, then their writes")
        XCTAssertEqual(composite(1), ["RETRIEVE Account/acc2", "RETRIEVE Account/acc3"])
        XCTAssertEqual(composite(2), ["PATCH Account/acc2", "PATCH Account/acc3"])
        XCTAssertTrue(try queueEntries().isEmpty, "nothing was parked and nothing is left")
    }

    func test_givenLaterMemberTouchedByTheWriteOfAnEarlierOne_whenReplayed_thenItIsSentAndCompletedWithoutALookupAfterTheWrites() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        // The lookups see the old date of both; once acc1 is written the server reports a newer date for acc2 (an automation
        // of the write of acc1 touched it)
        RecordingQueueTarget.retrieveResponder = { call in
            let touched = RecordingQueueTarget.calls.contains { $0.method == "PATCH" && $0.objectId == "acc1" }
            return .success(["LastModifiedDate": call.objectId == "acc2" && touched ? self.newer : self.older])
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "C2"])
        XCTAssertEqual(composite(1), ["PATCH Account/acc1", "PATCH Account/acc2"], "acc2 is sent in the same batch")
        XCTAssertEqual(RecordingQueueTarget.composites.filter { $0.contains { $0.method == "RETRIEVE" } }.count, 1, "one lookup request, none after the writes")
        XCTAssertTrue(try queueEntries().isEmpty, "acc2 is completed, not parked")
    }

    /// Today's behavior, specified: when the local completion of an accepted CREATE fails (a store error), the entry stays pending
    /// with nothing recorded, so the next run sends the CREATE again and can duplicate the server record. Same exposure as a single send.
    func test_givenStoreFailureCompletingFirstCreateOfABatch_whenReplayed_thenOthersPersistedSyncFailsAndNextRunSendsTheCreateAgain() throws {
        let accountId = try createAccount("a")
        let contactId = try syncManager.createLocal(soupName: Self.contacts, record: ["attributes": ["type": "Contact"], "LastName": "c"])["Id"] as? String
        let contact = try XCTUnwrap(contactId)
        let accountRow = try XCTUnwrap(try record(Self.accounts, accountId))
        var fired = false
        RecordingQueueTarget.onComposite = { [self] _ in
            // The server has answered; the completion of the first CREATE fails in the store: its record soup is gone
            if !fired {
                fired = true
                store.removeSoup(Self.accounts)
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, [accountId], "the second CREATE was completed, the first one is still queued")
        XCTAssertEqual(status(entries[0]), "PENDING")
        XCTAssertEqual(entries[0]["attempts"] as? Int ?? 0, 0, "no attempt is charged")
        XCTAssertNil(entries[0]["lastError"] as? String)
        XCTAssertNotEqual(entries[0][SyncQueue.acceptedUnresolvedField] as? Bool, true, "nothing records that the server accepted it")
        XCTAssertNil(try record(Self.contacts, contact), "the second CREATE got its server id")
        XCTAssertEqual(try allRecords(Self.contacts).count, 1)
        XCTAssertTrue(inFlightIds.isEmpty)

        // The gate is released: the next run starts. The record soup is back (as the app would have it) and the CREATE is sent again
        try registerRecordSoup(Self.accounts)
        var restored = accountRow
        restored[SmartStore.soupEntryId] = nil
        restored["_soupLastModifiedDate"] = nil
        _ = store.upsert(entries: [restored], forSoupNamed: Self.accounts)
        RecordingQueueTarget.onComposite = { _ in }
        let next = try runQueueSync()
        let remaining = try queueEntries()

        XCTAssertEqual(next.status, .done, "\(String(describing: next.error))")
        let accountPosts = RecordingQueueTarget.calls.filter { $0.fields["Name"] as? String == "a" }
        XCTAssertEqual(accountPosts.count, 2, "the accepted CREATE is sent a second time: \(labels())")
        XCTAssertTrue(remaining.isEmpty, "\(remaining)")
    }

    func test_givenCreateSubResponsesInReverseOrder_whenReplayed_thenEachRecordGetsItsOwnServerIdAndLaterEditsFollow() throws {
        let first = try createAccount("a")
        let second = try createAccount("b")
        try syncManager.updateLocal(soupName: Self.accounts, id: first, changes: ["Name": "a2"])
        try syncManager.updateLocal(soupName: Self.accounts, id: second, changes: ["Name": "b2"])
        var serverIds: [String: String] = [:]
        RecordingQueueTarget.compositeOutcome = { calls, subs in
            guard calls.contains(where: { $0.method == "POST" }) else { return .subs(subs) }
            // The answer lists the sub-responses in reverse order, as an envelope, and goes through the parser of the request helper
            var entries: [[String: Any]] = []
            for call in calls.reversed() {
                let sub = subs[call.refId ?? ""]
                if let name = call.fields["Name"] as? String, let id = (sub?.body as? [String: Any])?["id"] as? String { serverIds[name] = id }
                entries.append(["referenceId": call.refId ?? "", "httpStatusCode": sub?.httpStatusCode ?? 0, "body": sub?.body ?? NSNull()])
            }
            return .subs(CompositeRequestHelper.parseSubResults(["compositeResponse": entries]) ?? [:])
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        let idA = try XCTUnwrap(serverIds["a"])
        let idB = try XCTUnwrap(serverIds["b"])
        XCTAssertNotEqual(idA, idB)
        let rows = try allRecords(Self.accounts)
        XCTAssertEqual(rows.first { $0["Name"] as? String == "a2" }?["Id"] as? String, idA, "the row of a got the id that the server gave to a")
        XCTAssertEqual(rows.first { $0["Name"] as? String == "b2" }?["Id"] as? String, idB)
        let patches = RecordingQueueTarget.calls.filter { $0.method == "PATCH" }
        XCTAssertEqual(patches.first { $0.fields["Name"] as? String == "a2" }?.objectId, idA, "the later edit of a targets the server id of a")
        XCTAssertEqual(patches.first { $0.fields["Name"] as? String == "b2" }?.objectId, idB)
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenDeleteAlreadyGoneOnTheServerAndUpdateRejectedUnderStop_whenReplayed_thenDeleteIsCompletedBeforeTheWritesAndUpdateStaysPending() throws {
        try seedUpdates(["acc1"], modified: older)
        try seedAccount("d1", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d1")
        RecordingQueueTarget.retrieveResponder = { [self] call in call.objectId == "d1" ? .failure(notFound()) : .success(["LastModifiedDate": older]) }
        RecordingQueueTarget.responder = { [self] call in call.objectId == "acc1" ? .failure(restError(400)) : .success(nil) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2", "PATCH Account/acc1"], "one lookup, no DELETE request")
        XCTAssertNil(try entry(for: "d1"), "the DELETE entry was completed locally")
        XCTAssertNil(try record(Self.accounts, "d1"), "and its local row is gone")
        let update = try XCTUnwrap(try entry(for: "acc1"))
        XCTAssertEqual(status(update), "PENDING")
        XCTAssertEqual(update["attempts"] as? Int, 1)
        XCTAssertNotNil(update["lastError"])
    }

    func test_givenEntryRewrittenBetweenRevalidateAndSaveOfItsConflict_whenReplayed_thenNotParkedAndCheckedAgain() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        // The first lookup of acc1 finds a conflict; the lookup of the rewritten entry does not
        RecordingQueueTarget.retrieveResponder = { call in
            let lookups = RecordingQueueTarget.calls.filter { $0.method == "RETRIEVE" && $0.objectId == call.objectId }.count
            return .success(["LastModifiedDate": call.objectId == "acc1" && lookups == 1 ? self.newer : self.older])
        }
        var fired = false
        QueueSyncUpTask.beforeLookupOutcomeSaved = { [self] entry in
            if !fired, entry.recordId == "acc1" {
                fired = true
                try? rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "rewritten"] }
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        let left = try queueEntries()
        XCTAssertTrue(fired)
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "C2", "C2"], "lookup, lookup again, then the writes \(left)")
        XCTAssertEqual(composite(2), ["PATCH Account/acc1", "PATCH Account/acc2"], "the rewritten entry was not parked by the earlier decision")
        XCTAssertEqual(RecordingQueueTarget.calls.first { $0.method == "PATCH" && $0.objectId == "acc1" }?.fields["Name"] as? String, "rewritten")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenParkedLookupThenRewrittenLookup_whenLaterUpsertRejectedUnderPark_thenEditOfItsDestinationStaysBehindIt() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        try seedServerRecord(Self.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1", "LastModifiedDate": older])
        _ = try syncManager.createLocal(soupName: Self.accounts, record: ["attributes": ["type": "Account"], "Name": "c", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: Self.accounts, id: "srvS", changes: ["Name": "edit"])
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        // The first lookup of acc1 and of acc2 finds a conflict; the lookups after the restart do not
        RecordingQueueTarget.retrieveResponder = { call in
            let lookups = RecordingQueueTarget.calls.filter { $0.method == "RETRIEVE" && $0.objectId == call.objectId }.count
            return .success(["LastModifiedDate": (call.objectId == "acc1" || call.objectId == "acc2") && lookups == 1 ? self.newer : self.older])
        }
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        var fired = false
        QueueSyncUpTask.beforeLookupOutcomeSaved = { [self] entry in
            if !fired, entry.recordId == "acc2" {
                fired = true
                try? rewriteQueueRow(for: "acc2") { $0["changes"] = ["Name": "rewritten"] }
            }
        }

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertTrue(fired)
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(status(try XCTUnwrap(try entry(for: "acc1"))), "PARKED", "the earlier conflict stays parked")
        XCTAssertFalse(RecordingQueueTarget.calls.contains { $0.method == "PATCH" && $0.objectId == "srvS" }, "the edit of the rejected upsert's destination was sent ahead of it: \(requests())")
        let edit = try XCTUnwrap(try entry(for: "srvS"))
        XCTAssertEqual(status(edit), "PARKED", "it waits behind the parked upsert")
        XCTAssertEqual(edit["attempts"] as? Int, 0)
    }

    func test_givenDeleteRewrittenToAnotherRecordBetweenRevalidateAndSave_whenReplayed_thenNothingCompletedAndCheckedAgain() throws {
        try seedAccount("d1", modified: older)
        try seedAccount("d2", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d1")
        try seedUpdates(["acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { [self] call in call.objectId == "d1" ? .failure(notFound()) : .success(["LastModifiedDate": older]) }
        var fired = false
        QueueSyncUpTask.beforeLookupOutcomeSaved = { [self] entry in
            if !fired, entry.recordId == "d1" {
                fired = true
                try? rewriteQueueRow(for: "d1") { $0["recordId"] = "d2" }
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertTrue(fired)
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "C2", "C2"], "lookup, lookup again, then the writes")
        XCTAssertEqual(composite(1), ["RETRIEVE Account/d2", "RETRIEVE Account/acc2"])
        XCTAssertEqual(composite(2), ["DELETE Account/d2", "PATCH Account/acc2"], "the rewritten entry was not consumed by the answer for d1")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenEntryRewrittenWhileWholeLookupFails_whenReplayed_thenAttemptNotCountedAndEntryStillPendingAfterRestart() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        var fired = false
        RecordingQueueTarget.onComposite = { [self] calls in
            if !fired, calls.contains(where: { $0.method == "RETRIEVE" }) {
                fired = true
                try? rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "rewritten"] }
            }
        }
        // Every lookup request fails as a whole: the second one is blamed on the (now unchanged) first participant
        RecordingQueueTarget.compositeOutcome = { [self] calls, subs in
            calls.contains(where: { $0.method == "RETRIEVE" }) ? .whole(restError(503)) : .subs(subs)
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2", "C2"], "restarted once, then stopped on the unchanged entry")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 0], "only the second failure is charged")
    }

    /// Runs a queue sync and records the progress of each update it publishes
    private func runRecordingProgress(mergeMode: SyncMergeMode) throws -> (sync: SyncState, progress: [Int]) {
        let finished = expectation(description: "queue sync finished")
        let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: mergeMode)
        var done = false
        var progress: [Int] = []
        let started = try XCTUnwrap(try syncManager.syncUp(target: RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: nil) { sync in
            progress.append(Int(sync.progress))
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !done {
                done = true
                finished.fulfill()
            }
        })
        wait(for: [finished], timeout: 30)
        return (try finalState(started), progress)
    }

    func test_givenEntryRemovedAfterTheSnapshotInsideTheSpan_whenReplayed_thenSkippedAndProgressCoversTheSpan() throws {
        try seedUpdates(["u1", "u2", "u3"])
        QueueSyncUpTask.afterStartupSnapshot = { [self] in try? removeQueueRow(for: "u2") }

        let (sync, progress) = try runRecordingProgress(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(composite(0), ["PATCH Account/u1", "PATCH Account/u3"])
        XCTAssertEqual(sync.progress, 100)
        XCTAssertEqual(progress.last, 100)
        XCTAssertFalse(progress.contains(33), "no update for the skipped entry: \(progress)")
    }

    func test_givenEntryRemovedAfterTheSnapshotTrailingTheBatch_whenReplayed_thenProgressReaches100() throws {
        try seedUpdates(["u1", "u2", "u3"])
        QueueSyncUpTask.afterStartupSnapshot = { [self] in try? removeQueueRow(for: "u3") }

        let (sync, progress) = try runRecordingProgress(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(composite(0), ["PATCH Account/u1", "PATCH Account/u2"])
        XCTAssertEqual(sync.progress, 100)
        XCTAssertEqual(progress.last, 100)
        XCTAssertFalse(progress.contains(66), "no update for the skipped entry: \(progress)")
    }

    func test_givenBatchWithLookups_whenReplayed_thenReferenceIdsStartWithALetterAndAreDistinct() throws {
        try seedUpdates(["u1", "u2", "u3"], modified: older)

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertGreaterThanOrEqual(RecordingQueueTarget.composites.count, 2, "lookups and writes: \(requests())")
        for batch in RecordingQueueTarget.composites {
            let refIds = batch.compactMap { $0.refId }
            XCTAssertEqual(refIds.count, batch.count)
            XCTAssertEqual(Set(refIds).count, refIds.count)
            XCTAssertTrue(refIds.allSatisfy { $0.first?.isLetter == true }, "\(refIds)")
        }
    }

    func test_givenOverwrite_whenUpdatesReplayed_thenNotBatched() throws {
        try seedUpdates(["u1", "u2", "u3"])

        let sync = try runQueueSync(mergeMode: .overwrite)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["PATCH Account/u1", "PATCH Account/u2", "PATCH Account/u3"])
    }

    func test_givenOverwriteUpdateOfRecordDeletedOnServer_whenReplayed_thenSentAloneAndTheOthersBatchAroundIt() throws {
        try createAccount("a")
        try createAccount("b")
        try seedUpdates(["u1"])
        try createAccount("c")
        try createAccount("d")
        RecordingQueueTarget.responder = { call in call.objectId == "u1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        let finished = expectation(description: "finished")
        let started = try startQueueSync(fieldlist: ["Name"], finished: finished)
        wait(for: [finished], timeout: 30)

        XCTAssertEqual(try finalState(started).status, .done)
        XCTAssertEqual(requests(), ["C2", "PATCH Account/u1", "RECREATE Account", "C2"])
    }

    // MARK: 10 - 15, 36, 39, 40 conflict checks

    func test_givenThreeUpdatesNoneChanged_whenReplayed_thenOneLookupCompositeThenOneSend() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3", "C3"])
        XCTAssertEqual(composite(0), ["RETRIEVE Account/acc1", "RETRIEVE Account/acc2", "RETRIEVE Account/acc3"])
        XCTAssertEqual(composite(1), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc3"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenOneOfThreeChanged_whenReplayed_thenItIsParkedWithDependantsAndTheOthersAreSent() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        try syncManager.updateLocal(soupName: Self.accounts, id: "acc2", changes: ["Name": "again"])
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc2" ? self.newer : self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3", "C2"])
        XCTAssertEqual(composite(1), ["PATCH Account/acc1", "PATCH Account/acc3"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2", "acc2"])
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertTrue(lastErrorText(entries[0]).contains("Server record changed since the last sync down"))
    }

    func test_givenLookupAnswers404_whenReplayed_thenGoneOnlyForNotFoundCodesAndBareNotFoundIsRecordLevel() throws {
        try seedUpdates(["u1"], modified: older)
        try seedAccount("d2", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d2")
        try seedUpdates(["u3"], modified: older)
        try seedAccount("d4", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d4")
        try seedUpdates(["u5"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in
            switch call.objectId {
            case "u1": return .failure(self.notFound("NOT_FOUND"))
            case "d2": return .failure(self.notFound("ENTITY_IS_DELETED"))
            case "u3", "d4": return .failure(self.restError(404))
            default: return .success(["LastModifiedDate": self.older])
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C5", "PATCH Account/u5"])
        XCTAssertNil(try record(Self.accounts, "d2"), "the delete of a record that is gone completes locally, without a request")
        XCTAssertNotNil(try record(Self.accounts, "d4"), "a bare 404 is not 'gone'")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["u1", "u3", "d4"])
        XCTAssertTrue(lastErrorText(entries[0]).contains("Server record was deleted"))
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    func test_givenLookupRecordLevelErrorUnderPark_whenReplayed_thenItIsParkedAndTheOthersContinue() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in call.objectId == "acc2" ? .failure(self.restError(400)) : .success(["LastModifiedDate": self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3", "C2"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    func test_givenLookupRecordLevelErrorUnderStop_whenReplayed_thenSyncStopsBeforeAnyWrite() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in call.objectId == "acc2" ? .failure(self.restError(400)) : .success(["LastModifiedDate": self.older]) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C3"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING", "PENDING"])
    }

    func test_givenLookupTransportErrorForTheSecondEntry_whenReplayed_thenStopsBeforeAnyWriteAndOnlyItGetsTheAttempt() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in call.objectId == "acc2" ? .failure(self.restError(503)) : .success(["LastModifiedDate": self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [0, 1])
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"])
    }

    func test_givenWholeLookupRequestFails_whenReplayedWithLeadingCreate_thenFirstEntryOfTheLookupGetsTheAttempt() throws {
        try createAccount("lead")
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.compositeOutcome = { _, _ in .whole(self.restError(503)) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }.count, 3)
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [0, 1, 0])
    }

    func test_givenThirtyUpdates_whenReplayed_thenLookupsAndSendsInBatchesOf25And5() throws {
        let ids = (1...30).map { String(format: "acc%02d", $0) }
        try seedUpdates(ids, modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C25", "C25", "C5", "C5"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenLookupsAndWrites_whenReplayed_thenEveryLookupPrecedesTheFirstWrite() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        try createAccount("new")
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "C3"])
        XCTAssertEqual(composite(0).filter { $0.hasPrefix("RETRIEVE") }.count, 2)
        XCTAssertEqual(composite(1), ["PATCH Account/acc1", "PATCH Account/acc2", "POST Account"])
    }

    func test_givenLookupLeavesOneSurvivor_whenReplayed_thenSingleSendAndExactlyOneLookupRequest() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc2" ? self.newer : self.older]) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "PATCH Account/acc1"])
        XCTAssertEqual(RecordingQueueTarget.calls.filter { $0.method == "RETRIEVE" }.count, 2)
    }

    func test_givenLookupFailureReachingMaxAttemptsForALaterEntry_whenReplayed_thenItIsParkedAndNothingIsWritten() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        try rewriteQueueRow(for: "acc2") { $0["attempts"] = 1 }
        RecordingQueueTarget.retrieveResponder = { call in call.objectId == "acc2" ? .failure(self.restError(503)) : .success(["LastModifiedDate": self.older]) }
        let target = RecordingQueueTarget()
        target.maxAttempts = 2

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C3"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PARKED", "PENDING"])
    }

    // MARK: 16, 38, 41 the queue changes while a batch is prepared

    func test_givenEntryRemovedDuringTheLookup_whenReplayed_thenDroppedAndTheRestSent() throws {
        try seedUpdates(["acc1", "acc2", "acc3"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }
        RecordingQueueTarget.onComposite = { [self] calls in
            if calls.first?.method == "RETRIEVE" { try? removeQueueRow(for: "acc2") }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3", "C2"])
        XCTAssertEqual(composite(1), ["PATCH Account/acc1", "PATCH Account/acc3"])
    }

    func test_givenMemberRemovedBetweenBuildAndDispatch_whenReplayed_thenDroppedAndTheRestSent() throws {
        try createAccount("a")
        let second = try createAccount("b")
        try createAccount("c")
        var fired = false
        QueueSyncUpTask.beforeCreateRegistered = { [self] _ in
            if !fired {
                fired = true
                try? removeQueueRow(for: second)
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2"])
        XCTAssertEqual(RecordingQueueTarget.composites[0].compactMap { $0.fields["Name"] as? String }, ["a", "c"])
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenMemberRewrittenBetweenBuildAndDispatch_whenReplayed_thenBatchAbandonedUnsentAndBuiltAgain() throws {
        try createAccount("a")
        let second = try createAccount("b")
        var fired = false
        QueueSyncUpTask.beforeCreateRegistered = { [self] _ in
            if !fired {
                fired = true
                try? rewriteQueueRow(for: second) { row in
                    var changes = row["changes"] as? [String: Any] ?? [:]
                    changes["Name"] = "rewritten"
                    row["changes"] = changes
                }
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2"], "the first batch was never sent")
        XCTAssertEqual(RecordingQueueTarget.composites[0].compactMap { $0.fields["Name"] as? String }, ["a", "rewritten"])
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenMemberRewrittenAfterItsLookup_whenReplayed_thenDecisionsDiscardedAndCheckedAgain() throws {
        try createAccount("lead")
        try seedUpdates(["acc1"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }
        var fired = false
        QueueSyncUpTask.beforeCreateRegistered = { [self] _ in
            if !fired {
                fired = true
                try? rewriteQueueRow(for: "acc1") { row in row["changes"] = ["Name": "rewritten"] }
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.filter { $0.method == "RETRIEVE" }.count, 2, "checked again: \(requests())")
        XCTAssertEqual(RecordingQueueTarget.composites.last?.compactMap { $0.fields["Name"] as? String }.contains("rewritten"), true)
    }

    // MARK: 17 - 24 outcomes of the sub-responses

    func test_givenPermanentFailureOfOneUpdateUnderPark_whenReplayed_thenParkedOthersCompletedAndDependantParked() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        try syncManager.updateLocal(soupName: Self.accounts, id: "acc2", changes: ["Name": "again"])
        RecordingQueueTarget.responder = { call in call.objectId == "acc2" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C3"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2", "acc2"])
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertNotNil(entries[0]["lastError"])
        XCTAssertEqual(flag(try record(Self.accounts, "acc1"), kSyncTargetLocal), false)
    }

    func test_givenPermanentFailureUnderStop_whenReplayed_thenAllPersistedBeforeTheFailedStatusAndLaterFailureUntouched() throws {
        try seedUpdates(["acc1", "acc2", "acc3", "acc4"])
        try syncManager.updateLocal(soupName: Self.accounts, id: "acc1", changes: ["Name": "again"])
        RecordingQueueTarget.responder = { call in ["acc2", "acc3"].contains(call.objectId ?? "") ? .failure(self.restError(400)) : .success(nil) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop
        let finished = expectation(description: "failed")
        var queueAtFailure: [String]?
        let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .leaveIfChanged)
        let started = try syncManager.syncUp(target: target, options: options, soupName: SyncQueue.soupName, syncName: nil) { [self] sync in
            if sync.status == .failed && queueAtFailure == nil {
                queueAtFailure = (try? queueEntries().map { "\($0["recordId"] ?? "")/\(self.status($0) ?? "")/\($0["attempts"] ?? "")" }) ?? []
                finished.fulfill()
            }
        }
        wait(for: [finished], timeout: 30)

        XCTAssertNotNil(started)
        XCTAssertEqual(requests(), ["C4"], "nothing is sent after the batch")
        // acc4 completed, acc2 stopped the sync (attempt counted), acc3 failed after the stop and is left untouched, acc1 completed
        XCTAssertEqual(queueAtFailure, ["acc2/PENDING/1", "acc3/PENDING/0", "acc1/PENDING/0"])
    }

    func test_givenTransportClassSubResponse_whenReplayed_thenSyncStopsAttemptCountedAndSuccessesPersisted() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        RecordingQueueTarget.responder = { call in call.objectId == "acc2" ? .failure(self.restError(503)) : .success(nil) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2"])
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertEqual(status(entries[0]), "PENDING")
    }

    func test_givenWholeCompositeFails_whenReplayed_thenSyncStopsAndOnlyTheFirstEntryGetsTheAttempt() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        for error in [restError(503), restError(400), NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)] {
            RecordingQueueTarget.reset()
            RecordingQueueTarget.defaultBatchSize = 25
            RecordingQueueTarget.compositeOutcome = { _, _ in .whole(error) }

            let sync = try runQueueSync(mergeMode: .leaveIfChanged)

            XCTAssertEqual(sync.status, .failed)
            XCTAssertEqual(try queueEntries().count, 3)
        }
        XCTAssertEqual(try queueEntries().map { $0["attempts"] as? Int }, [3, 0, 0])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING", "PENDING"])
    }

    func test_givenAnswerWithoutTheSubResponseOfAnEntry_whenReplayed_thenTransportClassFailureOfThatEntry() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        RecordingQueueTarget.compositeOutcome = { calls, subs in
            var answered = subs
            answered.removeValue(forKey: calls[1].refId ?? "")
            return .subs(answered)
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2"])
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
    }

    func test_givenMalformedAnswer_whenReplayed_thenTransportClassFailureAndRegistrationsClearedAndNextSyncRuns() throws {
        try createAccount("a")
        try createAccount("b")
        RecordingQueueTarget.compositeOutcome = { _, _ in .whole(NSError(domain: CompositeRequestHelper.malformedAnswerDomain, code: 0)) }

        let failed = try runQueueSync()

        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(inFlightIds.isEmpty)
        XCTAssertEqual(try queueEntries().map { $0["attempts"] as? Int }, [1, 0])
        RecordingQueueTarget.compositeOutcome = { _, subs in .subs(subs) }
        let next = try runQueueSync()
        XCTAssertEqual(next.status, .done)
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenMalformedAndWellFormedEnvelopes_whenParsed_thenOnlyWellFormedYieldsResults() throws {
        let good: [String: Any] = ["compositeResponse": [["referenceId": "1", "httpStatusCode": 204, "body": NSNull()], ["referenceId": "2", "httpStatusCode": 404, "body": [["errorCode": "NOT_FOUND", "message": "m"]]]]]
        let parsed = try XCTUnwrap(CompositeRequestHelper.parseSubResults(good))
        XCTAssertEqual(parsed["1"]?.httpStatusCode, 204)
        XCTAssertEqual(parsed["1"]?.isSuccess, true)
        XCTAssertEqual(parsed["2"]?.httpStatusCode, 404)
        XCTAssertEqual(parsed["2"]?.isSuccess, false)
        XCTAssertNil(CompositeRequestHelper.parseSubResults(nil))
        XCTAssertNil(CompositeRequestHelper.parseSubResults("text"))
        XCTAssertNil(CompositeRequestHelper.parseSubResults([String: Any]()))
        XCTAssertNil(CompositeRequestHelper.parseSubResults(["compositeResponse": "x"]))
        XCTAssertNil(CompositeRequestHelper.parseSubResults(["compositeResponse": [["referenceId": "1"]]]))
        XCTAssertNil(CompositeRequestHelper.parseSubResults(["compositeResponse": [["httpStatusCode": 200]]]))
    }

    func test_givenMaxAttemptsReachedAfterWholeFailure_whenReplayedUnderPark_thenFirstEntryParkedOthersPending() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        try rewriteQueueRow(for: "acc1") { $0["attempts"] = 1 }
        RecordingQueueTarget.compositeOutcome = { _, _ in .whole(self.restError(503)) }
        let target = RecordingQueueTarget()
        target.maxAttempts = 2

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PENDING", "PENDING"])
    }

    func test_givenUpdateSubResponseSaysRecordGone_whenReplayedUnderLeaveIfChanged_thenParkedLikeASingleWrite() throws {
        try seedUpdates(["acc1", "acc2", "acc3"])
        RecordingQueueTarget.responder = { call in call.objectId == "acc2" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done, "a vanished record is parked even under STOP")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2"])
        XCTAssertEqual(status(entries[0]), "PARKED")
        XCTAssertNotNil(entries[0]["lastError"])
    }

    func test_givenDeleteSubResponseIs404_whenReplayed_thenDeleteCompletes() throws {
        for id in ["d1", "d2"] {
            try seedAccount(id)
            try syncManager.deleteLocal(soupName: Self.accounts, id: id)
        }
        RecordingQueueTarget.responder = { call in call.objectId == "d1" ? .failure(self.notFound()) : .success(nil) }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, "d1"))
    }

    // MARK: 25 classification

    func test_givenFailedSubResponses_whenClassified_thenSameAsTheSingleRequestFailure() {
        let notFoundBody: [String: Any] = ["error": [["errorCode": "NOT_FOUND", "message": "m"]]]
        let arrayBody: [[String: Any]] = [["errorCode": "NOT_FOUND", "message": "m"]]
        let table: [(status: Int, body: [String: Any], array: [[String: Any]]?, kind: SyncQueue.Kind, expected: QueueSyncUpTarget.WriteFailure)] = [
            (503, ["error": "x"], nil, .update, .transport),
            (401, ["error": "x"], nil, .create, .transport),
            (429, ["error": "x"], nil, .delete, .transport),
            (400, ["error": "x"], nil, .update, .permanent),
            (404, notFoundBody, arrayBody, .update, .recordGone),
            (404, notFoundBody, arrayBody, .delete, .alreadyDeleted),
            (404, notFoundBody, arrayBody, .create, .permanent),
            (404, ["error": "x"], nil, .update, .permanent),
            (404, ["error": "x"], nil, .delete, .alreadyDeleted),
        ]
        for row in table {
            let single = NSError(domain: SFRestErrorDomain, code: row.status, userInfo: row.body)
            let sub = CompositeSubResult(referenceId: "r", httpStatusCode: row.status, body: row.array ?? row.body)
            XCTAssertEqual(QueueSyncUpTarget.classifyWriteFailure(single, kind: row.kind), row.expected, "single \(row)")
            XCTAssertEqual(QueueSyncUpTarget.classifyWriteFailure(sub.asError, kind: row.kind), row.expected, "sub-response \(row)")
        }
        XCTAssertEqual(QueueSyncUpTarget.classifyWriteFailure(QueueSyncUpTarget.missingSubResponseError(), kind: .update), .transport)
    }

    // MARK: 26 - 35 in flight

    func test_givenCreateInABatchInFlight_whenDeleteLocalOfItsRecord_thenQueuedDeleteRemappedToTheServerId() throws {
        let first = try createAccount("first")
        try createAccount("second")
        let hold = DispatchSemaphore(value: 0)
        let inFlight = expectation(description: "composite in flight")
        RecordingQueueTarget.holdComposite = { _ in hold }
        RecordingQueueTarget.onComposite = { _ in inFlight.fulfill() }
        let finished = expectation(description: "sync finished")
        let started = try startQueueSync(finished: finished)
        wait(for: [inFlight], timeout: 30)

        try syncManager.deleteLocal(soupName: Self.accounts, id: first)
        hold.signal()
        wait(for: [finished], timeout: 30)

        XCTAssertEqual(try finalState(started).status, .done)
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["srv_1"], "the DELETE was queued and remapped")
        XCTAssertEqual(try queueEntries().map { $0["kind"] as? String }, ["DELETE"])
        XCTAssertTrue(inFlightIds.isEmpty)

        RecordingQueueTarget.reset()
        RecordingQueueTarget.defaultBatchSize = 25
        let next = try runQueueSync()
        XCTAssertEqual(next.status, .done)
        XCTAssertEqual(requests(), ["DELETE Account/srv_1"])
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(Self.accounts, "srv_1"))
    }

    func test_givenStopWhileBatchInFlight_whenAnswered_thenResponsePersistedAndNothingFurtherSent() throws {
        try seedUpdates(["acc1", "acc2"])
        try syncManager.updateLocal(soupName: Self.accounts, id: "acc1", changes: ["Name": "again"])
        RecordingQueueTarget.onComposite = { [self] _ in syncManager.stop() }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .stopped)
        XCTAssertEqual(requests(), ["C2"])
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["acc1"], "the batch was persisted, the dependant entry was not sent")
    }

    func test_givenTwoSyncsOnTheSameStore_whenTheFirstIsInFlight_thenTheSecondWaits() throws {
        try createAccount("a")
        try createAccount("b")
        let hold = DispatchSemaphore(value: 0)
        let inFlight = expectation(description: "composite in flight")
        RecordingQueueTarget.holdComposite = { _ in hold }
        RecordingQueueTarget.onComposite = { _ in inFlight.fulfill() }
        let firstDone = expectation(description: "first finished")
        let secondDone = expectation(description: "second finished")
        let first = try startQueueSync(finished: firstDone)
        wait(for: [inFlight], timeout: 30)
        let second = try startQueueSync(finished: secondDone)
        XCTAssertEqual(RecordingQueueTarget.composites.count, 1)

        hold.signal()
        wait(for: [firstDone, secondDone], timeout: 30)

        XCTAssertEqual(try finalState(first).status, .done)
        XCTAssertEqual(try finalState(second).status, .done)
        XCTAssertEqual(RecordingQueueTarget.composites.count, 1)
    }

    func test_givenTransportFailureOfAnUpdateAndSuccessfulCreateWithDeleteLocalQueued_whenSecondSyncWaits_thenCreatePersistedGateReleasedOnceAndNotResent() throws {
        try seedUpdates(["y"])
        let created = try createAccount("x")
        let hold = DispatchSemaphore(value: 0)
        let inFlight = expectation(description: "composite in flight")
        var fired = false
        RecordingQueueTarget.holdComposite = { _ in fired ? nil : hold }
        RecordingQueueTarget.onComposite = { _ in
            if !fired { fired = true; inFlight.fulfill() }
        }
        var yCalls = 0
        RecordingQueueTarget.responder = { call in
            guard call.objectId == "y" else { return .success(nil) }
            yCalls += 1
            return yCalls == 1 ? .failure(self.restError(503)) : .success(nil)
        }
        let firstDone = expectation(description: "first finished")
        let secondDone = expectation(description: "second finished")
        let first = try startQueueSync(mergeMode: .leaveIfChanged, finished: firstDone)
        wait(for: [inFlight], timeout: 30)
        let second = try startQueueSync(mergeMode: .leaveIfChanged, finished: secondDone)
        try syncManager.deleteLocal(soupName: Self.accounts, id: created)

        hold.signal()
        wait(for: [firstDone, secondDone], timeout: 30)

        XCTAssertEqual(try finalState(first).status, .failed)
        XCTAssertEqual(try finalState(second).status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.filter { $0.method == "POST" }.count, 1, "the create is not sent again: \(requests())")
        XCTAssertTrue(RecordingQueueTarget.calls.contains { $0.label == "DELETE Account/srv_1" }, "\(requests())")
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenCreatesAreInTheBatch_whenRereadFails_thenSyncFailsNothingSentRegistryEmpty() throws {
        try createAccount("a")
        try createAccount("b")
        QueueSyncUpTask.createRereadFault = { NSError(domain: "test", code: 1) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), [])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING"])
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenSubclassWithBatchSizeOne_whenUpdatesReplayed_thenItsUpdateOnServerIsCalledForEveryUpdate() throws {
        try seedUpdates(["u1", "u2", "u3"])
        RecordingQueueTarget.defaultBatchSize = 1

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.filter { $0.method == "PATCH" }.count, 3)
        XCTAssertTrue(RecordingQueueTarget.composites.isEmpty)
    }

    // MARK: review follow-ups

    func test_givenMemberRewrittenToReferenceAnotherMembersCreateDuringTheLookup_whenReplayed_thenNeverSentTogether() throws {
        let created = try createAccount("lead")
        try seedUpdates(["acc1"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }
        var fired = false
        RecordingQueueTarget.onComposite = { [self] calls in
            if calls.first?.method == "RETRIEVE" && !fired {
                fired = true
                try? rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "x", "ParentId": created] }
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(composite(1).contains { $0.hasPrefix("POST") } && composite(1).contains { $0.hasPrefix("PATCH") }, "\(requests())")
        let patch = try XCTUnwrap(RecordingQueueTarget.calls.last { $0.method == "PATCH" })
        XCTAssertEqual(patch.fields["ParentId"] as? String, "srv_1", "the reference is remapped: the create was sent first")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenSoleSurvivorRewrittenBeforeItIsSent_whenReplayed_thenItsConflictIsCheckedAgain() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc2" ? self.newer : self.older]) }
        var fired = false
        QueueSyncUpTask.beforeBatchDispatch = { [self] in
            if !fired {
                fired = true
                try? rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "rewritten"] }
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.filter { $0.method == "RETRIEVE" && $0.objectId == "acc1" }.count, 2, "\(requests())")
        let patch = try XCTUnwrap(RecordingQueueTarget.calls.last { $0.method == "PATCH" })
        XCTAssertEqual(patch.fields["Name"] as? String, "rewritten")
    }

    func test_givenStoppingOutcomeBeforeAnAlreadyDeletedDelete_whenBatchAnswered_thenTheDeleteStillCompletesLocally() throws {
        try seedUpdates(["acc1"])
        try seedAccount("d1")
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d1")
        RecordingQueueTarget.responder = { call in
            switch call.objectId {
            case "acc1": return .failure(self.restError(503))
            case "d1": return .failure(self.notFound())
            default: return .success(nil)
            }
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2"])
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["acc1"])
        XCTAssertNil(try record(Self.accounts, "d1"))
    }

    func test_givenCreateAnsweredWithoutIdAfterTheBatchStopped_whenMaxAttemptsIsOne_thenAcceptanceKeptWithoutAnotherAttemptAndDeleteLocalKeepsTheRecord() throws {
        try seedUpdates(["acc1"])
        let created = try createAccount("new")
        RecordingQueueTarget.responder = { call in
            if call.method == "PATCH" { return .failure(self.restError(503)) }
            return .success(["success": true])
        }
        let target = RecordingQueueTarget()
        target.maxAttempts = 1

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C2"])
        let row = try XCTUnwrap(try entry(for: created))
        XCTAssertEqual(status(row), "PENDING", "not parked by a second attempt")
        XCTAssertEqual(row["attempts"] as? Int ?? 0, 0)
        XCTAssertEqual(row[SyncQueue.acceptedUnresolvedField] as? Bool, true)

        try syncManager.deleteLocal(soupName: Self.accounts, id: created)

        XCTAssertNotNil(try record(Self.accounts, created), "the create may exist on the server: the record is kept")
    }

    func test_givenConflictOfSecondEntryAndRecordLevelErrorOfFirstUnderStop_whenReplayed_thenSyncStopsAndConflictIsParked() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { call in .success(["LastModifiedDate": call.objectId == "acc2" ? self.newer : self.older]) }
        RecordingQueueTarget.responder = { call in call.objectId == "acc1" ? .failure(self.restError(400)) : .success(nil) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed, "the sync stops on the rejection of the first entry")
        XCTAssertEqual(requests(), ["C2", "PATCH Account/acc1"], "one lookup, then the write of the first entry only (a batch of one is a single request)")
        let first = try XCTUnwrap(try entry(for: "acc1"))
        XCTAssertEqual(first["attempts"] as? Int, 1)
        XCTAssertNotNil(first["lastError"], "the stop rule applies to the first entry")
        XCTAssertEqual(status(first), "PENDING")
        XCTAssertEqual(status(try XCTUnwrap(try entry(for: "acc2"))), "PARKED", "the conflict decision was persisted before the writes (a single replay would have left it PENDING)")
    }

    func test_givenLaterEntryIsTheParentRefOfAnEarlierMember_whenReplayed_thenNotInTheSameBatch() throws {
        try seedUpdates(["acc1", "acc2"])
        try rewriteQueueRow(for: "acc1") { $0["parentRef"] = "acc2" }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["PATCH Account/acc1", "PATCH Account/acc2"], "sent one after the other, in sequence order")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenLaterEntryIsAValueInTheChangesOfAnEarlierMember_whenReplayed_thenNotInTheSameBatch() throws {
        try seedUpdates(["acc1", "acc2"])
        try rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "x", "ParentId": "acc2"] }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["PATCH Account/acc1", "PATCH Account/acc2"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenIndependentEntries_whenReplayed_thenTheyShareABatch() throws {
        try seedUpdates(["acc1", "acc2"])

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2"])
    }

    func test_givenWriteAndLookupBatches_whenCompositeRequestsBuilt_thenBodyStatesCollateSubrequestsFalse() throws {
        try seedUpdates(["acc1", "acc2"], modified: older)
        let target = QueueSyncUpTarget()
        let entries = try queueEntries().map { try XCTUnwrap(QueueEntry($0)) }
        let writes = try entries.map { try XCTUnwrap(target.batchRestRequest(for: $0)) }
        let lookups = entries.map { target.modificationDateRequest($0.sobjectType ?? "", objectId: $0.recordId) }
        let user = try XCTUnwrap(UserAccountManager.shared.currentUserAccount)
        user.credentials.setValue(URL(string: "https://example.invalid"), forKey: "instanceUrl")
        user.credentials.setValue("token", forKey: "accessToken")

        for requests in [writes, lookups] {
            let request = CompositeRequestHelper.compositeRequest(allOrNone: false, restRequests: requests, refIds: ["e1", "e2"])
            let prepared = try XCTUnwrap(request.prepare(forSend: user))
            // The body as the request sends it
            let stream = try XCTUnwrap(prepared.httpBodyStream)
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
            let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual((sent["compositeRequest"] as? [[String: Any]])?.count, 2)
            XCTAssertEqual(sent["allOrNone"] as? Bool, false)
            XCTAssertEqual(sent["collateSubrequests"] as? Bool, false, "the key is present and false on the wire")
            XCTAssertEqual(prepared.value(forHTTPHeaderField: "Content-Length"), String(data.count))
            XCTAssertEqual(prepared.url?.path.hasSuffix("/composite"), true)
        }
    }

    func test_givenLeadingCreateAndRewrittenFirstLookupEntry_whenWholeLookupFails_thenReplayRestartsAtTheCreate() throws {
        let created = try createAccount("lead")
        try seedUpdates(["acc1", "acc2"], modified: older)
        RecordingQueueTarget.retrieveResponder = { _ in .success(["LastModifiedDate": self.older]) }
        var fired = false
        RecordingQueueTarget.onComposite = { [self] calls in
            if !fired, calls.contains(where: { $0.method == "RETRIEVE" }) {
                fired = true
                try? rewriteQueueRow(for: "acc1") { $0["changes"] = ["Name": "rewritten"] }
            }
        }
        RecordingQueueTarget.compositeOutcome = { [self] calls, subs in
            calls.contains(where: { $0.method == "RETRIEVE" }) && RecordingQueueTarget.composites.count == 1 ? .whole(restError(503)) : .subs(subs)
        }

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests(), ["C2", "C2", "C3"], "failed lookup, lookup again, then the writes")
        XCTAssertEqual(composite(2), ["POST Account", "PATCH Account/acc1", "PATCH Account/acc2"], "the create goes first: the order of the queue is kept")
        XCTAssertNotNil(created)
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    // MARK: lookup outcomes decided before a lookup that stops the sync

    /// [acc1: conflict, d1: DELETE of a record already deleted on the server, stopper, after: conflict]
    private func seedLookupsWithAStopper() throws {
        try seedUpdates(["acc1"], modified: older)
        try seedAccount("d1", modified: older)
        try syncManager.deleteLocal(soupName: Self.accounts, id: "d1")
        try seedUpdates(["stopper", "after"], modified: older)
        RecordingQueueTarget.retrieveResponder = { [self] call in
            switch call.objectId {
            case "acc1", "after": return .success(["LastModifiedDate": newer])
            case "d1": return .failure(notFound())
            case "stopper": return .failure(restError(503))
            default: return .success(["LastModifiedDate": older])
            }
        }
    }

    func test_givenTransportFailureOfALaterLookup_whenEarlierLookupsDecided_thenTheirOutcomesArePersistedAndLaterEntriesUntouched() throws {
        try seedLookupsWithAStopper()

        let sync = try runQueueSync(mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C4"], "only the lookup was sent")
        let acc1 = try XCTUnwrap(try entry(for: "acc1"))
        XCTAssertEqual(status(acc1), "PARKED", "the earlier conflict stays parked")
        XCTAssertNil(try entry(for: "d1"), "the earlier gone DELETE was completed")
        XCTAssertNil(try record(Self.accounts, "d1"))
        let stopper = try XCTUnwrap(try entry(for: "stopper"))
        XCTAssertEqual(status(stopper), "PENDING")
        XCTAssertEqual(stopper["attempts"] as? Int, 1, "the stopping entry is charged")
        let after = try XCTUnwrap(try entry(for: "after"))
        XCTAssertEqual(status(after), "PENDING", "its conflict was not evaluated")
        XCTAssertEqual(after["attempts"] as? Int, 0)
    }

    func test_givenRecordLevelFailureOfALaterLookupUnderStop_whenEarlierLookupsDecided_thenTheirOutcomesArePersistedAndLaterEntriesUntouched() throws {
        try seedLookupsWithAStopper()
        let earlier = RecordingQueueTarget.retrieveResponder
        RecordingQueueTarget.retrieveResponder = { [self] call in call.objectId == "stopper" ? .failure(restError(400)) : earlier(call) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests(), ["C4"])
        XCTAssertEqual(status(try XCTUnwrap(try entry(for: "acc1"))), "PARKED")
        XCTAssertNil(try entry(for: "d1"))
        XCTAssertNil(try record(Self.accounts, "d1"))
        let stopper = try XCTUnwrap(try entry(for: "stopper"))
        XCTAssertEqual(status(stopper), "PENDING")
        XCTAssertEqual(stopper["attempts"] as? Int, 1)
        XCTAssertNotNil(stopper["lastError"])
        let after = try XCTUnwrap(try entry(for: "after"))
        XCTAssertEqual(status(after), "PENDING")
        XCTAssertEqual(after["attempts"] as? Int, 0)
        XCTAssertNil(after["lastError"])
    }
}
