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
