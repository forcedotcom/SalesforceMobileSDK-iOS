//
//  LocalWriteTests.swift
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
//  WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

import XCTest
@testable import MobileSync
import SalesforceSDKCore
import SmartStore

/// Network-free tests of the local write API (`createLocal`, `updateLocal`, `deleteLocal`) on a global store.
class LocalWriteTests: XCTestCase {
    private static let storeName = "LocalWriteTests"
    private static let accounts = "accounts"
    private static let contacts = "contacts"

    private var store: SmartStore!
    private var syncManager: SyncManager!

    override func setUpWithError() throws {
        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: nil)
        store = try XCTUnwrap(SmartStore.sharedGlobal(withName: LocalWriteTests.storeName))
        try registerRecordSoup(LocalWriteTests.accounts)
        try registerRecordSoup(LocalWriteTests.contacts)
        syncManager = try XCTUnwrap(SyncManager.sharedInstance(store: store))
    }

    override func tearDown() {
        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: nil)
        LocalIdGenerator.generate = { SyncTarget.createLocalId() }
        SyncManager.removeSharedInstance(store: store)
        SmartStore.removeSharedGlobal(withName: LocalWriteTests.storeName)
        super.tearDown()
    }

    // MARK: helpers

    private func registerRecordSoup(_ soupName: String, withIdIndex: Bool = true) throws {
        var paths = ["Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]
        if withIdIndex {
            paths.insert("Id", at: 0)
        }
        let indices = paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: soupName, withIndices: indices)
    }

    private func account(_ name: String, extra: [String: Any] = [:]) -> [String: Any] {
        var record: [String: Any] = ["attributes": ["type": "Account"], "Name": name]
        record.merge(extra) { _, new in new }
        return record
    }

    private func allRecords(_ soupName: String) throws -> [[String: Any]] {
        let querySpec = try XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 1000))
        return try XCTUnwrap(store.query(using: querySpec, startingFromPageIndex: 0) as? [[String: Any]])
    }

    private func queueEntries() throws -> [[String: Any]] {
        return try allRecords(SyncQueue.soupName).sorted { ($0["sequence"] as? Int ?? 0) < ($1["sequence"] as? Int ?? 0) }
    }

    private func flag(_ record: [String: Any], _ name: String) -> Bool? {
        return (record[name] as? NSNumber)?.boolValue
    }

    private func assertFlags(_ record: [String: Any], created: Bool, updated: Bool, deleted: Bool, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(flag(record, kSyncTargetLocal), true, "local", file: file, line: line)
        XCTAssertEqual(flag(record, kSyncTargetLocallyCreated), created, "created", file: file, line: line)
        XCTAssertEqual(flag(record, kSyncTargetLocallyUpdated), updated, "updated", file: file, line: line)
        XCTAssertEqual(flag(record, kSyncTargetLocallyDeleted), deleted, "deleted", file: file, line: line)
    }

    /// Snapshot of both soups, to check that a failed call changed nothing.
    private func snapshot() throws -> (records: [NSDictionary], accounts: [NSDictionary], queue: [NSDictionary]) {
        return (try allRecords(LocalWriteTests.accounts).map { $0 as NSDictionary },
                try allRecords(LocalWriteTests.contacts).map { $0 as NSDictionary },
                try queueEntries().map { $0 as NSDictionary })
    }

    private func assertFails(code: LocalWriteError, file: StaticString = #filePath, line: UInt = #line, _ call: () throws -> Any) throws {
        let before = try snapshot()
        XCTAssertThrowsError(try call(), file: file, line: line) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, kSFMobileSyncErrorDomain, file: file, line: line)
            XCTAssertEqual(nsError.code, code.rawValue, "\(nsError)", file: file, line: line)
            XCTAssertNotNil(nsError.userInfo[NSLocalizedDescriptionKey], file: file, line: line)
        }
        let after = try snapshot()
        XCTAssertEqual(before.records, after.records, "records changed", file: file, line: line)
        XCTAssertEqual(before.accounts, after.accounts, "records changed", file: file, line: line)
        XCTAssertEqual(before.queue, after.queue, "queue changed", file: file, line: line)
    }

    /// Makes every insert in the queue soup fail, after the record write succeeded.
    private func makeQueueInsertsFail() throws {
        try makeWritesFail(soupName: SyncQueue.soupName, event: "INSERT")
    }

    /// Makes every `event` (INSERT, UPDATE or DELETE) on a soup fail: a SQLite BEFORE trigger on the soup's table raises ABORT.
    /// SmartStore's internals (store queue, soup table name) are reached through the Objective-C runtime, so no production code is
    /// exposed for this.
    private func makeWritesFail(soupName: String, event: String) throws {
        let queue = try XCTUnwrap(store.value(forKey: "storeQueue") as AnyObject?)
        var created = false
        let work: @convention(block) (AnyObject) -> Void = { [store] database in
            guard let store = store,
                  let table = store.perform(NSSelectorFromString("tableNameForSoup:withDb:"), with: soupName, with: database)?.takeUnretainedValue() as? String else {
                return
            }
            let sql = "CREATE TRIGGER fail_\(event.lowercased())_\(table) BEFORE \(event) ON \(table) BEGIN SELECT RAISE(ABORT, 'injected failure'); END"
            _ = database.perform(NSSelectorFromString("executeStatements:"), with: sql)
            created = true
        }
        _ = queue.perform(NSSelectorFromString("inDatabase:"), with: work)
        XCTAssertTrue(created, "trigger could not be created")
    }

    // MARK: createLocal

    func test_givenLocalWrites_whenCalled_thenSyncQueueFeatureRegistered() throws {
        let registered = { SFSDKAppFeatureMarkers.appFeatures(forUser: nil).contains(kSFAppFeatureSyncQueue) }
        XCTAssertFalse(registered())
        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        XCTAssertTrue(registered())
        let id = try XCTUnwrap(saved["Id"] as? String)

        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: nil)
        try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "Acme2"])
        XCTAssertTrue(registered())

        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: nil)
        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id)
        XCTAssertTrue(registered())
    }

    private func fakeUser(_ name: String) throws -> UserAccount {
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "local-write-tests-\(name)", clientId: "fakeClientId", encrypted: true))
        credentials.setValue("localWriteTests\(name)User", forKey: "userId")
        credentials.setValue("localWriteTests\(name)Org", forKey: "organizationId")
        let user = UserAccount(credentials: credentials)
        user.setValue(UserAccount.LoginState.loggedIn.rawValue, forKey: "loginState")
        return user
    }

    func test_givenTwoUsersWithOwnStores_whenCreateLocalForUserA_thenOnlyUserAMarked() throws {
        let userA = try fakeUser("A")
        let userB = try fakeUser("B")
        let userStoreName = "LocalWriteTestsUserStore"
        defer {
            SmartStore.removeShared(withName: userStoreName, forUserAccount: userA)
            SmartStore.removeShared(withName: userStoreName, forUserAccount: userB)
            SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: userA)
            SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: userB)
        }
        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: userA)
        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: userB)
        let storeA = try XCTUnwrap(SmartStore.shared(withName: userStoreName, forUserAccount: userA))
        _ = try XCTUnwrap(SmartStore.shared(withName: userStoreName, forUserAccount: userB))
        let paths = ["Id", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]
        try storeA.registerSoup(withName: LocalWriteTests.accounts, withIndices: paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) })
        let managerA = try XCTUnwrap(SyncManager.sharedInstance(store: storeA))
        defer { SyncManager.removeSharedInstance(store: storeA) }

        try managerA.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))

        XCTAssertTrue(SFSDKAppFeatureMarkers.appFeatures(forUser: userA).contains(kSFAppFeatureSyncQueue))
        XCTAssertFalse(SFSDKAppFeatureMarkers.appFeatures(forUser: userB).contains(kSFAppFeatureSyncQueue))
        XCTAssertFalse(SFSDKAppFeatureMarkers.appFeatures(forUser: nil).contains(kSFAppFeatureSyncQueue))
    }

    func test_givenRecord_whenCreateLocal_thenRecordAndCreateEntryAreSaved() throws {
        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme", extra: ["Phone": "123"]))

        let id = try XCTUnwrap(saved["Id"] as? String)
        XCTAssertTrue(SyncTarget.isLocalId(id))
        XCTAssertEqual(saved["Name"] as? String, "Acme")
        assertFlags(saved, created: true, updated: false, deleted: false)
        XCTAssertNil(saved[kSyncTargetLastError])
        XCTAssertNotNil(saved[SmartStore.soupEntryId])

        let stored = try allRecords(LocalWriteTests.accounts)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?["Id"] as? String, id)

        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry["sequence"] as? Int, 1)
        XCTAssertEqual(entry["soupName"] as? String, LocalWriteTests.accounts)
        XCTAssertEqual(entry["recordId"] as? String, id)
        XCTAssertEqual(entry["sobjectType"] as? String, "Account")
        XCTAssertEqual(entry["kind"] as? String, "CREATE")
        XCTAssertEqual(entry["status"] as? String, "PENDING")
        XCTAssertEqual(entry["attempts"] as? Int, 0)
        XCTAssertEqual(entry["changes"] as? NSDictionary, ["Name": "Acme", "Phone": "123"])
        XCTAssertNil(entry["lastError"])
        XCTAssertNil(entry["base"])
        XCTAssertNil(entry["parentRef"])
    }

    func test_givenLocalId_whenCreateLocal_thenGivenIdIsUsed() throws {
        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme", extra: ["Id": "local_42"]))

        XCTAssertEqual(saved["Id"] as? String, "local_42")
        XCTAssertEqual(try queueEntries().first?["recordId"] as? String, "local_42")
    }

    func test_givenRecordWithInternalFields_whenCreateLocal_thenChangesExcludeThem() throws {
        let record = account("Acme", extra: [
            "Id": "local_1", "__sync_id__": 5, "__display__": "x", kSyncTargetLastError: "boom",
            kSyncTargetLocallyDeleted: true, kSyncTargetLocallyUpdated: true
        ])

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: record)

        assertFlags(saved, created: true, updated: false, deleted: false)
        XCTAssertNil(saved[kSyncTargetLastError], "last error cleared")
        XCTAssertEqual(try queueEntries().first?["changes"] as? NSDictionary, ["Name": "Acme"])
    }

    func test_givenRecord_whenCreateLocal_thenCallerDictionaryIsNotModified() throws {
        let record = account("Acme")
        let copy = record as NSDictionary

        _ = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: record)

        XCTAssertEqual(record as NSDictionary, copy)
    }

    func test_givenFlagsStoredAsStringIndexes_whenCreateLocal_thenFlagQueriesMatch() throws {
        _ = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))

        let created = try XCTUnwrap(QuerySpec.buildExactQuerySpec(soupName: LocalWriteTests.accounts, path: kSyncTargetLocallyCreated, matchKey: "1", orderPath: "Name", order: .ascending, pageSize: 10))
        let updated = try XCTUnwrap(QuerySpec.buildExactQuerySpec(soupName: LocalWriteTests.accounts, path: kSyncTargetLocallyUpdated, matchKey: "0", orderPath: "Name", order: .ascending, pageSize: 10))
        XCTAssertEqual(try store.query(using: created, startingFromPageIndex: 0).count, 1)
        XCTAssertEqual(try store.query(using: updated, startingFromPageIndex: 0).count, 1)
    }

    func test_givenTwoCreates_whenCreateLocalWithoutId_thenIdsAreDistinctAndSequencesIncrease() throws {
        let first = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A"))
        let second = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("B"))

        XCTAssertNotEqual(first["Id"] as? String, second["Id"] as? String)
        XCTAssertEqual(try queueEntries().compactMap { $0["sequence"] as? Int }, [1, 2])
    }

    // MARK: createLocal errors

    func test_givenMissingSoup_whenCreateLocal_thenFailsWithSoupNotFound() throws {
        try assertFails(code: .soupNotFound) { try syncManager.createLocal(soupName: "nope", record: account("A")) }
    }

    func test_givenSoupWithoutIdIndex_whenWriteApis_thenFailWithIdIndexMissing() throws {
        try registerRecordSoup("noid", withIdIndex: false)

        try assertFails(code: .idIndexMissing) { try syncManager.createLocal(soupName: "noid", record: account("A")) }
        try assertFails(code: .idIndexMissing) { try syncManager.updateLocal(soupName: "noid", id: "x", changes: ["Name": "B"]) }
        try assertFails(code: .idIndexMissing) { try syncManager.deleteLocal(soupName: "noid", id: "x") }
    }

    func test_givenRecordWithoutObjectType_whenCreateLocal_thenFailsWithInvalidRecord() throws {
        try assertFails(code: .invalidRecord) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: ["Name": "A"]) }
        try assertFails(code: .invalidRecord) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: ["Name": "A", "attributes": ["type": ""]]) }
    }

    func test_givenRecordWithSoupKey_whenCreateLocal_thenFailsWithInvalidRecord() throws {
        let first = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A"))
        let entryId = try XCTUnwrap(first[SmartStore.soupEntryId])

        try assertFails(code: .invalidRecord) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("B", extra: [SmartStore.soupEntryId: entryId])) }
    }

    func test_givenRecordNotSerializableToJson_whenCreateLocal_thenFailsWithInvalidRecord() throws {
        try assertFails(code: .invalidRecord) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A", extra: ["When": Date()])) }
    }

    func test_givenServerId_whenCreateLocal_thenFailsWithInvalidId() throws {
        try assertFails(code: .invalidId) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A", extra: ["Id": "001000000000001AAA"])) }
        try assertFails(code: .invalidId) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A", extra: ["Id": 12])) }
    }

    func test_givenExistingLocalId_whenCreateLocal_thenFailsAndExistingRecordIsNotOverwritten() throws {
        try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Original", extra: ["Id": "local_1"]))

        try assertFails(code: .recordAlreadyExists) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Other", extra: ["Id": "local_1"])) }

        XCTAssertEqual(try allRecords(LocalWriteTests.accounts).first?["Name"] as? String, "Original")
    }

    func test_givenSeveralRecordsWithSameId_whenCreateLocal_thenFailsWithMultipleRecordsFound() throws {
        _ = store.upsert(entries: [["Id": "local_9", "Name": "a"], ["Id": "local_9", "Name": "b"]], forSoupNamed: LocalWriteTests.accounts)

        try assertFails(code: .multipleRecordsFound) { try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A", extra: ["Id": "local_9"])) }
    }

    // MARK: updateLocal

    func test_givenLocallyCreatedRecord_whenUpdateLocal_thenMergedFlagsKeepCreatedAndEntryHasOnlyChanges() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme", extra: ["Phone": "123"]))
        let id = try XCTUnwrap(created["Id"] as? String)

        let saved = try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Phone": "456", "Fax": "789"])

        XCTAssertEqual(saved["Name"] as? String, "Acme")
        XCTAssertEqual(saved["Phone"] as? String, "456")
        XCTAssertEqual(saved["Fax"] as? String, "789")
        assertFlags(saved, created: true, updated: true, deleted: false)
        XCTAssertEqual(saved[SmartStore.soupEntryId] as? NSNumber, created[SmartStore.soupEntryId] as? NSNumber, "same entry updated")
        XCTAssertEqual(try allRecords(LocalWriteTests.accounts).count, 1)

        let entry = try XCTUnwrap(try queueEntries().last)
        XCTAssertEqual(entry["sequence"] as? Int, 2)
        XCTAssertEqual(entry["kind"] as? String, "UPDATE")
        XCTAssertEqual(entry["recordId"] as? String, id)
        XCTAssertEqual(entry["sobjectType"] as? String, "Account")
        XCTAssertEqual(entry["changes"] as? NSDictionary, ["Phone": "456", "Fax": "789"])
    }

    func test_givenServerRecord_whenUpdateLocal_thenUpdatedFlagSetAndCreatedNotSet() throws {
        _ = store.upsert(entries: [["Id": "001000000000001AAA", "Name": "Server", "attributes": ["type": "Account"]]], forSoupNamed: LocalWriteTests.accounts)

        let saved = try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: "001000000000001AAA", changes: ["Name": "Edited"])

        XCTAssertEqual(saved["Name"] as? String, "Edited")
        XCTAssertEqual(flag(saved, kSyncTargetLocal), true)
        XCTAssertEqual(flag(saved, kSyncTargetLocallyUpdated), true)
        XCTAssertNotEqual(flag(saved, kSyncTargetLocallyCreated), true)
        XCTAssertEqual(try queueEntries().first?["sobjectType"] as? String, "Account")
    }

    func test_givenNullChange_whenUpdateLocal_thenFieldIsClearedAndEntryHoldsNull() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme", extra: ["Phone": "123"]))
        let id = try XCTUnwrap(created["Id"] as? String)

        let saved = try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Phone": NSNull()])

        XCTAssertTrue(saved["Phone"] is NSNull)
        XCTAssertTrue((try queueEntries().last?["changes"] as? [String: Any])?["Phone"] is NSNull)
    }

    func test_givenStoredRecordWithoutValidObjectType_whenUpdateLocalOrDeleteLocal_thenFailsAtomically() throws {
        let rows: [[String: Any]] = [
            ["Id": "001", "Name": "NoAttributes"],
            ["Id": "002", "Name": "EmptyType", "attributes": ["type": ""]],
            ["Id": "003", "Name": "NoType", "attributes": [String: Any]()],
            ["Id": "004", "Name": "AttributesNotDict", "attributes": "Account"],
            ["Id": "005", "Name": "TypeNotString", "attributes": ["type": 5]]
        ]
        _ = store.upsert(entries: rows, forSoupNamed: LocalWriteTests.accounts)
        for id in ["001", "002", "003", "004", "005"] {
            try assertFails(code: .invalidRecord) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "Edited"]) }
            try assertFails(code: .invalidRecord) { try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id) }
        }
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertEqual(try allRecords(LocalWriteTests.accounts).filter { $0[kSyncTargetLocal] != nil }.count, 0, "rows keep no dirty flag")
    }

    func test_givenStoredRecordWithoutObjectType_whenUpdateLocal_thenErrorMentionsObjectType() throws {
        _ = store.upsert(entries: [["Id": "001", "Name": "Server"]], forSoupNamed: LocalWriteTests.accounts)
        XCTAssertThrowsError(try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: "001", changes: ["Name": "Edited"])) { error in
            XCTAssertTrue(error.localizedDescription.contains("attributes.type"), error.localizedDescription)
        }
    }

    // MARK: updateLocal errors

    func test_givenMissingRecord_whenUpdateLocalOrDeleteLocal_thenFailsWithRecordNotFound() throws {
        try assertFails(code: .recordNotFound) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: "local_1", changes: ["Name": "B"]) }
        try assertFails(code: .recordNotFound) { try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: "local_1") }
    }

    func test_givenMissingSoup_whenUpdateLocalOrDeleteLocal_thenFailsWithSoupNotFound() throws {
        try assertFails(code: .soupNotFound) { try syncManager.updateLocal(soupName: "nope", id: "x", changes: ["Name": "B"]) }
        try assertFails(code: .soupNotFound) { try syncManager.deleteLocal(soupName: "nope", id: "x") }
    }

    func test_givenEmptyChanges_whenUpdateLocal_thenFailsWithInvalidChanges() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        let id = try XCTUnwrap(created["Id"] as? String)

        try assertFails(code: .invalidChanges) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: [:]) }
    }

    func test_givenInternalFieldInChanges_whenUpdateLocal_thenFailsWithInvalidChanges() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        let id = try XCTUnwrap(created["Id"] as? String)

        for field in ["Id", "attributes", "_soupEntryId", "_soupLastModifiedDate", "__local__", "__locally_created__", "__locally_updated__", "__locally_deleted__", "__last_error__", "__sync_id__", "__display__"] {
            try assertFails(code: .invalidChanges) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B", field: "x"]) }
        }
    }

    func test_givenModificationDateInChanges_whenUpdateLocal_thenFailsBeforeAnyWriteAndOtherFieldsStillWork() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        let id = try XCTUnwrap(created["Id"] as? String)
        let before = try snapshot()

        try assertFails(code: .invalidChanges) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B", "LastModifiedDate": "2999-01-01T00:00:00.000+0000"]) }
        try assertFails(code: .invalidChanges) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["LastModifiedDate": NSNull()]) }

        XCTAssertThrowsError(try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["LastModifiedDate": "x"])) { error in
            XCTAssertEqual((error as NSError).localizedDescription, "changes must not contain LastModifiedDate: the modification date is set by sync down")
        }
        let after = try snapshot()
        XCTAssertEqual(after.records, before.records)
        XCTAssertEqual(after.queue, before.queue)
        // Other fields, including similar names, are fine
        let saved = try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B", "lastmodifieddate": "x", "CreatedDate": "y"])
        XCTAssertEqual(saved["Name"] as? String, "B")
    }

    func test_givenModificationDateInRecord_whenCreateLocal_thenAllowed() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme", extra: ["LastModifiedDate": "2024-01-01T00:00:00.000+0000"]))
        XCTAssertEqual(created["LastModifiedDate"] as? String, "2024-01-01T00:00:00.000+0000")
    }

    func test_givenChangesNotSerializableToJson_whenUpdateLocal_thenFailsWithInvalidChanges() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        let id = try XCTUnwrap(created["Id"] as? String)

        try assertFails(code: .invalidChanges) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["When": Date()]) }
    }

    func test_givenDeletedRecord_whenUpdateLocalOrDeleteLocal_thenFailsWithRecordAlreadyDeleted() throws {
        let id = "001_server"
        _ = store.upsert(entries: [["Id": id, "Name": "Server", "attributes": ["type": "Account"]]], forSoupNamed: LocalWriteTests.accounts)
        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id)

        try assertFails(code: .recordAlreadyDeleted) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B"]) }
        try assertFails(code: .recordAlreadyDeleted) { try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id) }
    }

    func test_givenRecordDeletedFlagStoredAsString_whenUpdateLocalOrDeleteLocal_thenFailsWithRecordAlreadyDeleted() throws {
        for (index, value) in ["1", "true", "TRUE", "yes"].enumerated() {
            let id = "001_string_\(index)"
            _ = store.upsert(entries: [["Id": id, "Name": "Server", "attributes": ["type": "Account"], kSyncTargetLocallyDeleted: value]], forSoupNamed: LocalWriteTests.accounts)

            try assertFails(code: .recordAlreadyDeleted) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B"]) }
            try assertFails(code: .recordAlreadyDeleted) { try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id) }
        }
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenRecordDeletedFlagStoredAsStringZero_whenUpdateLocal_thenSucceeds() throws {
        _ = store.upsert(entries: [["Id": "001", "Name": "Server", "attributes": ["type": "Account"], kSyncTargetLocallyDeleted: "0"]], forSoupNamed: LocalWriteTests.accounts)

        let saved = try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: "001", changes: ["Name": "B"])

        XCTAssertEqual(saved["Name"] as? String, "B")
    }

    func test_givenSeveralRecordsWithSameId_whenUpdateLocal_thenFailsWithMultipleRecordsFound() throws {
        _ = store.upsert(entries: [["Id": "dup", "Name": "a"], ["Id": "dup", "Name": "b"]], forSoupNamed: LocalWriteTests.accounts)

        try assertFails(code: .multipleRecordsFound) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: "dup", changes: ["Name": "c"]) }
    }

    // MARK: deleteLocal

    func test_givenLocallyUpdatedServerRecord_whenDeleteLocal_thenRecordKeptFlaggedDeletedAndEntryHasNoChanges() throws {
        let id = "001_server"
        _ = store.upsert(entries: [["Id": id, "Name": "Server", "attributes": ["type": "Account"]]], forSoupNamed: LocalWriteTests.accounts)
        try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B"])

        let saved = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id)

        XCTAssertNotEqual(flag(saved, kSyncTargetLocallyCreated), true)
        XCTAssertEqual(flag(saved, kSyncTargetLocallyUpdated), true)
        XCTAssertEqual(flag(saved, kSyncTargetLocallyDeleted), true)
        XCTAssertEqual(saved["Name"] as? String, "B")
        XCTAssertEqual(try allRecords(LocalWriteTests.accounts).count, 1)
        let entry = try XCTUnwrap(try queueEntries().last)
        XCTAssertEqual(entry["sequence"] as? Int, 2)
        XCTAssertEqual(entry["kind"] as? String, "DELETE")
        XCTAssertEqual(entry["recordId"] as? String, id)
        XCTAssertEqual(entry["sobjectType"] as? String, "Account")
        XCTAssertNil(entry["changes"])
        XCTAssertEqual(entry["status"] as? String, "PENDING")
    }

    func test_givenServerRecord_whenDeleteLocal_thenFlaggedDeletedOnly() throws {
        _ = store.upsert(entries: [["Id": "001", "Name": "Server", "attributes": ["type": "Account"]]], forSoupNamed: LocalWriteTests.accounts)

        let saved = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: "001")

        XCTAssertEqual(flag(saved, kSyncTargetLocal), true)
        XCTAssertEqual(flag(saved, kSyncTargetLocallyDeleted), true)
        XCTAssertNotEqual(flag(saved, kSyncTargetLocallyCreated), true)
        XCTAssertNotEqual(flag(saved, kSyncTargetLocallyUpdated), true)
    }

    // MARK: ordering

    func test_givenWritesToAThenBThenA_whenQueriedBySequence_thenThreeEntriesInWriteOrder() throws {
        let a = try XCTUnwrap(try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A"))["Id"] as? String)
        let b = try XCTUnwrap(try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: ["attributes": ["type": "Contact"], "Name": "B"])["Id"] as? String)
        try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: a, changes: ["Name": "A2"])

        let entries = try queueEntries()
        XCTAssertEqual(entries.compactMap { $0["sequence"] as? Int }, [1, 2, 3])
        XCTAssertEqual(entries.compactMap { $0["recordId"] as? String }, [a, b, a])
        XCTAssertEqual(entries.compactMap { $0["soupName"] as? String }, [LocalWriteTests.accounts, LocalWriteTests.contacts, LocalWriteTests.accounts])
        XCTAssertEqual(entries.compactMap { $0["kind"] as? String }, ["CREATE", "CREATE", "UPDATE"])
    }

    func test_givenMoreThanTenWrites_whenQueriedBySequence_thenSequencesAreNumericallyOrdered() throws {
        let id = try XCTUnwrap(try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A"))["Id"] as? String)
        for i in 2...12 {
            try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "A\(i)"])
        }

        let querySpec = try XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: SyncQueue.soupName, orderPath: SyncQueue.sequenceField, order: .ascending, pageSize: 100))
        let entries = try XCTUnwrap(store.query(using: querySpec, startingFromPageIndex: 0) as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["sequence"] as? Int }, Array(1...12))
        XCTAssertEqual(entries.last?["changes"] as? NSDictionary, ["Name": "A12"])
    }

    // MARK: queue soup lifecycle

    func test_givenQueueSoupDroppedAfterManagerCreated_whenCreateLocal_thenQueueSoupIsRegisteredAgain() throws {
        store.removeSoup(SyncQueue.soupName)

        _ = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A"))

        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenQueueSoupDropped_whenUpdateLocalRejected_thenQueueSoupIsNotRegistered() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        let id = try XCTUnwrap(created["Id"] as? String)
        store.removeSoup(SyncQueue.soupName)

        XCTAssertThrowsError(try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["LastModifiedDate": "x"]))
        XCTAssertThrowsError(try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: [:]))

        XCTAssertFalse(store.soupExists(forName: SyncQueue.soupName))
    }

    // MARK: atomicity

    func test_givenQueueInsertFailing_whenCreateLocal_thenNoRecordIsSaved() throws {
        try makeQueueInsertsFail()

        XCTAssertThrowsError(try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A")))

        XCTAssertEqual(try allRecords(LocalWriteTests.accounts).count, 0)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenQueueInsertFailing_whenUpdateLocal_thenRecordIsUnchanged() throws {
        let created = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("Acme"))
        let id = try XCTUnwrap(created["Id"] as? String)
        let before = try snapshot()
        try makeQueueInsertsFail()

        XCTAssertThrowsError(try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: id, changes: ["Name": "B"]))

        let after = try snapshot()
        XCTAssertEqual(before.records, after.records)
        XCTAssertEqual(before.queue, after.queue)
        XCTAssertEqual(flag(try XCTUnwrap(allRecords(LocalWriteTests.accounts).first), kSyncTargetLocallyUpdated), false)
    }

    func test_givenQueueInsertFailing_whenDeleteLocal_thenRecordIsNotFlaggedDeleted() throws {
        let id = "001_server"
        _ = store.upsert(entries: [["Id": id, "Name": "Server", "attributes": ["type": "Account"]]], forSoupNamed: LocalWriteTests.accounts)
        try makeQueueInsertsFail()

        XCTAssertThrowsError(try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: id))

        XCTAssertNotEqual(flag(try XCTUnwrap(allRecords(LocalWriteTests.accounts).first), kSyncTargetLocallyDeleted), true)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenFailedWrite_whenNextWrite_thenSequenceNumberIsNotConsumed() throws {
        try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A"))
        try assertFails(code: .recordNotFound) { try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: "missing", changes: ["Name": "B"]) }

        try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("C"))

        XCTAssertEqual(try queueEntries().compactMap { $0["sequence"] as? Int }, [1, 2])
    }

    // MARK: Objective-C selectors

    func test_givenObjectiveCSelectors_whenResolved_thenWriteApisAreExposed() {
        XCTAssertTrue(syncManager.responds(to: NSSelectorFromString("createLocalInSoup:record:error:")))
        XCTAssertTrue(syncManager.responds(to: NSSelectorFromString("updateLocalInSoup:id:changes:error:")))
        XCTAssertTrue(syncManager.responds(to: NSSelectorFromString("deleteLocalInSoup:id:error:")))
    }

    // MARK: generated local ids are unique store-wide

    /// Makes the generator answer `ids` in order (then fresh ids).
    private func generate(_ ids: [String]) {
        var remaining = ids
        LocalIdGenerator.generate = { remaining.isEmpty ? SyncTarget.createLocalId() : remaining.removeFirst() }
    }

    func test_givenGeneratedIdUsedByRecordOfAnotherSoup_whenCreateLocal_thenAnotherIdGenerated() throws {
        _ = try XCTUnwrap(store.upsert(entries: [["Id": "local_taken", "attributes": ["type": "Contact"], "Name": "c"]], forSoupNamed: LocalWriteTests.contacts))
        generate(["local_taken", "local_free"])

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("acme"))

        XCTAssertEqual(saved["Id"] as? String, "local_free")
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["local_free"])
    }

    func test_givenGeneratedIdUsedByQueueEntryOfAnotherSoup_whenCreateLocal_thenAnotherIdGenerated() throws {
        let foreign = SyncQueue.buildEntry(sequence: 1, soupName: LocalWriteTests.contacts, recordId: "local_taken", sobjectType: "Contact", kind: .update, changes: ["Name": "x"])
        _ = try XCTUnwrap(store.upsert(entries: [foreign], forSoupNamed: SyncQueue.soupName))
        generate(["local_taken", "local_taken", "local_free"])

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("acme"))

        XCTAssertEqual(saved["Id"] as? String, "local_free")
    }

    func test_givenGeneratedIdUsedInSameSoup_whenCreateLocal_thenAnotherIdGenerated() throws {
        try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("first", extra: ["Id": "local_taken"]))
        generate(["local_taken", "local_free"])

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("second"))

        XCTAssertEqual(saved["Id"] as? String, "local_free")
    }

    // MARK: parent links (createLocal with a parent)

    private static let serverAccountId = "001000000000001AAA"

    private func contact(_ name: String, extra: [String: Any] = [:]) -> [String: Any] {
        var record: [String: Any] = ["attributes": ["type": "Contact"], "Name": name]
        record.merge(extra) { _, new in new }
        return record
    }

    private func accountParent(_ id: String, field: String = "AccountId") -> LocalParent {
        return LocalParent(soupName: LocalWriteTests.accounts, id: id, referenceField: field)
    }

    private func contactParent(_ id: String, field: String = "ReportsToId") -> LocalParent {
        return LocalParent(soupName: LocalWriteTests.contacts, id: id, referenceField: field)
    }

    /// A record as sync down leaves it: server id, no dirty flags.
    @discardableResult
    private func seedServerAccount(_ id: String = LocalWriteTests.serverAccountId, extra: [String: Any] = [:]) throws -> [String: Any] {
        var record: [String: Any] = ["Id": id, "attributes": ["type": "Account"], "Name": "server"]
        record.merge(extra) { _, new in new }
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            record[name] = false
        }
        return try XCTUnwrap(store.upsert(entries: [record], forSoupNamed: LocalWriteTests.accounts).first as? [String: Any])
    }

    @discardableResult
    private func newAccountId(_ name: String = "Acme") throws -> String {
        return try XCTUnwrap(try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account(name))["Id"] as? String)
    }

    private func newContactId(_ name: String, parent: LocalParent) throws -> String {
        return try XCTUnwrap(try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact(name), parent: parent)["Id"] as? String)
    }

    private func entries(of recordId: String) throws -> [[String: Any]] {
        return try queueEntries().filter { $0["recordId"] as? String == recordId }
    }

    private func row(_ soupName: String, _ id: String) throws -> [String: Any]? {
        return try allRecords(soupName).first { $0["Id"] as? String == id }
    }

    func test_givenLocalParent_whenCreateLocalWithParent_thenRowAndCreateHoldReferenceAndEntryHasParentRef() throws {
        let accountId = try newAccountId()

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("smith"), parent: accountParent(accountId))

        let id = try XCTUnwrap(saved["Id"] as? String)
        XCTAssertEqual(saved["AccountId"] as? String, accountId)
        assertFlags(saved, created: true, updated: false, deleted: false)
        let stored = try XCTUnwrap(try row(LocalWriteTests.contacts, id))
        XCTAssertEqual(stored["AccountId"] as? String, accountId)
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 2)
        let child = try XCTUnwrap(entries.last)
        XCTAssertEqual(child["recordId"] as? String, id)
        XCTAssertEqual(child["kind"] as? String, "CREATE")
        XCTAssertEqual(child["parentRef"] as? String, accountId)
        XCTAssertEqual((child["changes"] as? [String: Any])?["AccountId"] as? String, accountId)
        XCTAssertEqual((child["changes"] as? [String: Any])?["Name"] as? String, "smith")
        XCTAssertNil(entries.first?["parentRef"], "the parent entry has no parentRef")
        XCTAssertGreaterThan(try XCTUnwrap(child["sequence"] as? Int), try XCTUnwrap(entries.first?["sequence"] as? Int))
        XCTAssertEqual(child["sobjectType"] as? String, "Contact")
        XCTAssertEqual(child["status"] as? String, "PENDING")
    }

    func test_givenServerIdParent_whenCreateLocalWithParent_thenParentRefIsTheServerId() throws {
        try seedServerAccount()
        try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: LocalWriteTests.serverAccountId, changes: ["Name": "edited"])

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("smith"), parent: accountParent(LocalWriteTests.serverAccountId))

        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["kind"] as? String }, ["UPDATE", "CREATE"])
        XCTAssertEqual(entries[1]["parentRef"] as? String, LocalWriteTests.serverAccountId)
        XCTAssertNil(entries[0]["parentRef"], "updateLocal never writes parentRef")
        XCTAssertEqual(saved["AccountId"] as? String, LocalWriteTests.serverAccountId)
        XCTAssertGreaterThan(try XCTUnwrap(entries[1]["sequence"] as? Int), try XCTUnwrap(entries[0]["sequence"] as? Int))
    }

    func test_givenServerIdParentOf15Characters_whenCreateLocalWithParent_thenParentRefKeepsTheStoredForm() throws {
        let short = "001000000000001"
        try seedServerAccount(short)

        try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("smith"), parent: accountParent(short))

        XCTAssertEqual(try queueEntries().last?["parentRef"] as? String, short)
    }

    func test_givenParentInSameSoup_whenCreateLocalWithParent_thenWorks() throws {
        let first = try newContactId("boss", parent: accountParent(try newAccountId()))

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("report"), parent: contactParent(first))

        XCTAssertEqual(saved["ReportsToId"] as? String, first)
        XCTAssertEqual(try queueEntries().last?["parentRef"] as? String, first)
    }

    func test_givenThreeLevels_whenWrittenInThreeCalls_thenParentRefChainIsCorrect() throws {
        let accountId = try newAccountId()
        let boss = try newContactId("boss", parent: accountParent(accountId))
        let report = try newContactId("report", parent: contactParent(boss))

        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, [accountId, boss, report])
        XCTAssertEqual(entries.map { $0["parentRef"] as? String }, [nil, accountId, boss])
        let sequences = entries.compactMap { $0["sequence"] as? Int }
        XCTAssertEqual(sequences, sequences.sorted())
    }

    func test_givenNoParent_whenCreateLocal_thenEntryHasNoParentRef() throws {
        try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("a"))
        try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("b"), parent: nil)

        for entry in try queueEntries() {
            XCTAssertFalse(entry.keys.contains("parentRef"))
        }
    }

    func test_givenCallerDictionary_whenCreateLocalWithParent_thenNotModified() throws {
        let accountId = try newAccountId()
        let record = contact("smith")

        try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: record, parent: accountParent(accountId))

        XCTAssertEqual(record.keys.sorted(), ["Name", "attributes"])
    }

    func test_givenReferenceFieldAlreadySetToTheParent_whenCreateLocalWithParent_thenKept() throws {
        let accountId = try newAccountId()

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("smith", extra: ["AccountId": accountId]), parent: accountParent(accountId))

        XCTAssertEqual(saved["AccountId"] as? String, accountId)
    }

    func test_givenReferenceFieldNull_whenCreateLocalWithParent_thenSetToTheParent() throws {
        let accountId = try newAccountId()

        let saved = try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("smith", extra: ["AccountId": NSNull()]), parent: accountParent(accountId))

        XCTAssertEqual(saved["AccountId"] as? String, accountId)
        XCTAssertEqual((try queueEntries().last?["changes"] as? [String: Any])?["AccountId"] as? String, accountId)
    }

    // MARK: validation of the parent

    func test_givenParentSoupMissing_whenCreateLocalWithParent_thenFailsWithSoupNotFound() throws {
        let accountId = try newAccountId()
        let parent = LocalParent(soupName: "nope", id: accountId, referenceField: "AccountId")
        try assertFails(code: .soupNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: parent) }
    }

    func test_givenParentSoupWithoutIdIndex_whenCreateLocalWithParent_thenFailsWithIdIndexMissing() throws {
        try registerRecordSoup("noid", withIdIndex: false)
        let parent = LocalParent(soupName: "noid", id: "local_x", referenceField: "AccountId")
        try assertFails(code: .idIndexMissing) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: parent) }
    }

    func test_givenParentRowMissing_whenCreateLocalWithParent_thenFailsWithParentNotFound() throws {
        try newAccountId()
        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent("local_missing")) }
        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent(LocalWriteTests.serverAccountId)) }
    }

    func test_givenParentRowInAnotherSoup_whenCreateLocalWithParent_thenFailsWithParentNotFound() throws {
        let accountId = try newAccountId()
        let parent = LocalParent(soupName: LocalWriteTests.contacts, id: accountId, referenceField: "AccountId")
        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: parent) }
    }

    func test_givenParentIdWithDifferentCase_whenCreateLocalWithParent_thenFailsWithParentNotFound() throws {
        try seedServerAccount()
        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent(LocalWriteTests.serverAccountId.lowercased())) }
    }

    func test_givenLocalParentRowWithoutQueuedCreate_whenCreateLocalWithParent_thenFailsWithParentNotFound() throws {
        _ = try XCTUnwrap(store.upsert(entries: [["Id": "local_orphan", "attributes": ["type": "Account"], "Name": "o"]], forSoupNamed: LocalWriteTests.accounts))
        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent("local_orphan")) }
    }

    func test_givenLocalParentWhoseCreateIsForAnotherSoup_whenCreateLocalWithParent_thenFailsWithParentNotFound() throws {
        _ = try XCTUnwrap(store.upsert(entries: [["Id": "local_orphan", "attributes": ["type": "Account"], "Name": "o"]], forSoupNamed: LocalWriteTests.accounts))
        let foreign = SyncQueue.buildEntry(sequence: 1, soupName: LocalWriteTests.contacts, recordId: "local_orphan", sobjectType: "Account", kind: .create, changes: ["Name": "o"])
        _ = try XCTUnwrap(store.upsert(entries: [foreign], forSoupNamed: SyncQueue.soupName))
        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent("local_orphan")) }
    }

    func test_givenParentLocallyDeleted_whenCreateLocalWithParent_thenFailsWithParentDeleted() throws {
        try seedServerAccount()
        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: LocalWriteTests.serverAccountId)
        try assertFails(code: .parentDeleted) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent(LocalWriteTests.serverAccountId)) }
    }

    func test_givenInvalidReferenceField_whenCreateLocalWithParent_thenFailsWithInvalidReferenceField() throws {
        let accountId = try newAccountId()
        let fields = ["", "Id", "attributes", "__display__", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted,
                      kSyncTargetLastError, kSyncTargetSyncId, "_soupEntryId", "_soup", "Account.Id", kLastModifiedDate]
        for field in fields {
            try assertFails(code: .invalidReferenceField) {
                try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent(accountId, field: field))
            }
        }
    }

    func test_givenReferenceFieldHoldingAnotherValue_whenCreateLocalWithParent_thenFailsWithReferenceFieldConflict() throws {
        let accountId = try newAccountId()
        for value in [("001other" as Any), 5, true, [String]()] {
            try assertFails(code: .referenceFieldConflict) {
                try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c", extra: ["AccountId": value]), parent: accountParent(accountId))
            }
        }
    }

    func test_givenRecordIdEqualToParentId_whenCreateLocalWithParent_thenFailsWithSelfParent() throws {
        let accountId = try newAccountId()
        try assertFails(code: .selfParent) {
            try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c", extra: ["Id": accountId]), parent: accountParent(accountId))
        }
    }

    func test_givenFailedParentWrite_whenNextWrite_thenNoQueueEntryAndExistingRulesForRecordFirst() throws {
        let accountId = try newAccountId()
        // the existing validation runs first: a record without type fails with invalidRecord even with a bad parent
        try assertFails(code: .invalidRecord) {
            try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: ["Name": "c"], parent: accountParent("local_missing"))
        }
        try assertFails(code: .invalidId) {
            try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c", extra: ["Id": "001notlocal"]), parent: accountParent("local_missing"))
        }
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenValidChildWithInvalidParent_whenCreateLocalFails_thenNoSequenceConsumed() throws {
        let accountId = try newAccountId()
        try seedServerAccount()
        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: LocalWriteTests.serverAccountId)
        let parentSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        let deleteSequence = try XCTUnwrap(try queueEntries().last?["sequence"] as? Int)
        XCTAssertEqual(deleteSequence, parentSequence + 1)

        try assertFails(code: .parentNotFound) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent("local_missing")) }
        try assertFails(code: .parentDeleted) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent(LocalWriteTests.serverAccountId)) }
        try assertFails(code: .referenceFieldConflict) { try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c", extra: ["AccountId": "001other"]), parent: accountParent(accountId)) }
        XCTAssertEqual(try queueEntries().count, 2)

        _ = try newContactId("ok", parent: accountParent(accountId))
        XCTAssertEqual(try queueEntries().last?["sequence"] as? Int, deleteSequence + 1, "the rejected writes consumed no sequence number")
    }

    func test_givenQueueInsertFailing_whenCreateLocalWithParent_thenNoRecordIsSaved() throws {
        let accountId = try newAccountId()
        try makeQueueInsertsFail()
        XCTAssertThrowsError(try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("c"), parent: accountParent(accountId)))
        XCTAssertTrue(try allRecords(LocalWriteTests.contacts).isEmpty)
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenObjectiveCSelectors_whenResolved_thenParentOverloadAndOldSelectorAreExposed() {
        XCTAssertTrue(syncManager.responds(to: NSSelectorFromString("createLocalInSoup:record:parent:error:")))
        XCTAssertTrue(syncManager.responds(to: NSSelectorFromString("createLocalInSoup:record:error:")))
        let parent = accountParent("local_x")
        XCTAssertEqual(parent.soupName, LocalWriteTests.accounts)
        XCTAssertEqual(parent.id, "local_x")
        XCTAssertEqual(parent.referenceField, "AccountId")
    }

    /// Calls the Objective-C selectors through their implementations, as an Objective-C caller would.
    func test_givenObjectiveCCallPath_whenCreateLocalSelectorsInvoked_thenRowAndQueueEntrySaved() throws {
        typealias Create = @convention(c) (AnyObject, Selector, NSString, NSDictionary, AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSDictionary?
        typealias CreateWithParent = @convention(c) (AnyObject, Selector, NSString, NSDictionary, LocalParent?, AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSDictionary?
        let plain = NSSelectorFromString("createLocalInSoup:record:error:")
        let withParent = NSSelectorFromString("createLocalInSoup:record:parent:error:")
        let createImp = unsafeBitCast(syncManager.method(for: plain), to: Create.self)
        let parentImp = unsafeBitCast(syncManager.method(for: withParent), to: CreateWithParent.self)

        var error: NSError?
        let account = try XCTUnwrap(createImp(syncManager, plain, LocalWriteTests.accounts as NSString, account("objc") as NSDictionary, &error))
        XCTAssertNil(error)
        let accountId = try XCTUnwrap(account["Id"] as? String)
        let child = try XCTUnwrap(parentImp(syncManager, withParent, LocalWriteTests.contacts as NSString, contact("child") as NSDictionary, accountParent(accountId), &error))
        XCTAssertNil(error)
        let childId = try XCTUnwrap(child["Id"] as? String)
        let nilParent = try XCTUnwrap(parentImp(syncManager, withParent, LocalWriteTests.contacts as NSString, contact("loose") as NSDictionary, nil, &error))
        XCTAssertNil(error)
        XCTAssertEqual(child["AccountId"] as? String, accountId)

        XCTAssertNotNil(try row(LocalWriteTests.accounts, accountId))
        XCTAssertEqual(try row(LocalWriteTests.contacts, childId)?["AccountId"] as? String, accountId)
        let entries = try queueEntries()
        XCTAssertEqual(entries.compactMap { $0["recordId"] as? String }, [accountId, childId, try XCTUnwrap(nilParent["Id"] as? String)])
        XCTAssertNil(entries[0]["parentRef"])
        XCTAssertEqual(entries[1]["parentRef"] as? String, accountId)
        XCTAssertNil(entries[2]["parentRef"])

        var failure: NSError?
        let rejected = parentImp(syncManager, withParent, LocalWriteTests.contacts as NSString, contact("bad") as NSDictionary, accountParent("local_missing"), &failure)
        XCTAssertNil(rejected)
        XCTAssertEqual(failure?.code, LocalWriteError.parentNotFound.rawValue)
    }

    // MARK: cascade delete of an unsent parent

    /// accounts: A (with the contacts C1 and C2, and the grandchild G under C1), plus an unrelated account B with a contact D.
    private struct Tree {
        var a = "", c1 = "", c2 = "", g = "", b = "", d = ""
    }

    private func buildTree() throws -> Tree {
        var tree = Tree()
        tree.a = try newAccountId("A")
        tree.c1 = try newContactId("C1", parent: accountParent(tree.a))
        tree.c2 = try newContactId("C2", parent: accountParent(tree.a))
        tree.g = try newContactId("G", parent: contactParent(tree.c1))
        tree.b = try newAccountId("B")
        tree.d = try newContactId("D", parent: accountParent(tree.b))
        try syncManager.updateLocal(soupName: LocalWriteTests.contacts, id: tree.c1, changes: ["Name": "C1 edited"])
        try syncManager.updateLocal(soupName: LocalWriteTests.contacts, id: tree.g, changes: ["Name": "G edited"])
        try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: tree.a, changes: ["Name": "A edited"])
        return tree
    }

    private func recordIds(_ soupName: String) throws -> Set<String> {
        return Set(try allRecords(soupName).compactMap { $0["Id"] as? String })
    }

    private func entryIds(_ ids: [String]) throws -> [NSNumber] {
        return try queueEntries().filter { ids.contains($0["recordId"] as? String ?? "") }.compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
    }

    private func park(_ ids: [String]) throws {
        let entryIds = try self.entryIds(ids)
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: entryIds, in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
    }

    func test_givenUnsentParentWithDescendants_whenDeleteLocal_thenAllEntriesAndRowsOfTheTreeAreGone() throws {
        let tree = try buildTree()
        let before = try XCTUnwrap(try row(LocalWriteTests.accounts, tree.a))

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertEqual(returned["Id"] as? String, tree.a)
        XCTAssertEqual(returned["Name"] as? String, "A edited", "the record as stored before the removal")
        XCTAssertEqual(returned[SmartStore.soupEntryId] as? NSNumber, before[SmartStore.soupEntryId] as? NSNumber)
        XCTAssertEqual(try recordIds(LocalWriteTests.accounts), [tree.b])
        XCTAssertEqual(try recordIds(LocalWriteTests.contacts), [tree.d])
        let remaining = try queueEntries()
        XCTAssertEqual(Set(remaining.compactMap { $0["recordId"] as? String }), [tree.b, tree.d])
        XCTAssertFalse(remaining.contains { $0["kind"] as? String == "DELETE" })
    }

    func test_givenParkedUnsentParentAndDescendants_whenDeleteLocal_thenAllGone() throws {
        let tree = try buildTree()
        try park([tree.a, tree.c1, tree.c2, tree.g])

        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertEqual(try recordIds(LocalWriteTests.accounts), [tree.b])
        XCTAssertEqual(try recordIds(LocalWriteTests.contacts), [tree.d])
        XCTAssertEqual(Set(try queueEntries().compactMap { $0["recordId"] as? String }), [tree.b, tree.d])
    }

    func test_givenUnsentRecordWithoutDescendants_whenDeleteLocal_thenRowAndEntriesGoNoDeleteQueuedAndSecondDeleteFails() throws {
        let accountId = try newAccountId()

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: accountId)

        assertFlags(returned, created: true, updated: false, deleted: false)
        XCTAssertNil(try row(LocalWriteTests.accounts, accountId))
        XCTAssertEqual(try queueEntries().count, 0)
        try assertFails(code: .recordNotFound) { try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: accountId) }
    }

    func test_givenUnsentMiddleNode_whenDeleteLocal_thenItsSubtreeGoesAndTheRestStays() throws {
        let tree = try buildTree()

        try syncManager.deleteLocal(soupName: LocalWriteTests.contacts, id: tree.c1)

        XCTAssertEqual(try recordIds(LocalWriteTests.contacts), [tree.c2, tree.d])
        XCTAssertEqual(try recordIds(LocalWriteTests.accounts), [tree.a, tree.b])
        let remaining = try queueEntries()
        XCTAssertEqual(remaining.compactMap { $0["recordId"] as? String }.filter { $0 == tree.c1 || $0 == tree.g }, [])
        XCTAssertEqual(try entries(of: tree.a).count, 2, "the parent keeps its create and its update")
        XCTAssertEqual(try entries(of: tree.c2).count, 1)
    }

    func test_givenSentParent_whenDeleteLocal_thenNormalDeleteAndChildrenUntouched() throws {
        try seedServerAccount()
        let child = try newContactId("child", parent: accountParent(LocalWriteTests.serverAccountId))

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: LocalWriteTests.serverAccountId)

        XCTAssertEqual(flag(returned, kSyncTargetLocallyDeleted), true)
        XCTAssertNotNil(try row(LocalWriteTests.accounts, LocalWriteTests.serverAccountId))
        XCTAssertNotNil(try row(LocalWriteTests.contacts, child))
        XCTAssertEqual(try queueEntries().map { $0["kind"] as? String }, ["CREATE", "DELETE"])
        XCTAssertEqual(try entries(of: child).count, 1)
    }

    /// Marks the CREATE entries of the record as accepted, unresolved (what a replay does when the server may hold the record).
    private func markAccepted(_ id: String) throws {
        var entry = try XCTUnwrap(try entries(of: id).first { $0["kind"] as? String == "CREATE" })
        entry["acceptedUnresolved"] = true
        _ = try store.upsert(entries: [entry], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)
    }

    func test_givenAcceptedUnresolvedParent_whenDeleteLocal_thenDeleteQueuedAsBefore() throws {
        let tree = try buildTree()
        try markAccepted(tree.a)

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertEqual(flag(returned, kSyncTargetLocallyDeleted), true)
        XCTAssertEqual(try entries(of: tree.a).map { $0["kind"] as? String }, ["CREATE", "UPDATE", "DELETE"])
        XCTAssertNotNil(try row(LocalWriteTests.contacts, tree.c1))
        XCTAssertNotNil(try row(LocalWriteTests.contacts, tree.g))
    }

    func test_givenAcceptedUnresolvedDescendant_whenDeleteLocal_thenDeleteQueuedAsBefore() throws {
        let tree = try buildTree()
        try markAccepted(tree.g)

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertEqual(flag(returned, kSyncTargetLocallyDeleted), true)
        XCTAssertEqual(try entries(of: tree.a).last?["kind"] as? String, "DELETE")
        XCTAssertNotNil(try row(LocalWriteTests.contacts, tree.g))
        XCTAssertEqual(try entries(of: tree.g).count, 2)
    }

    func test_givenLocalIdHeldByTwoSoups_whenDeleteLocalOfItsParent_thenDeleteQueuedAsBefore() throws {
        let tree = try buildTree()
        // legacy: the id of a descendant is also held by a row of another soup
        _ = try XCTUnwrap(store.upsert(entries: [["Id": tree.g, "attributes": ["type": "Account"], "Name": "twin"]], forSoupNamed: LocalWriteTests.accounts))

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertEqual(flag(returned, kSyncTargetLocallyDeleted), true)
        XCTAssertEqual(try entries(of: tree.a).last?["kind"] as? String, "DELETE")
        XCTAssertNotNil(try row(LocalWriteTests.contacts, tree.c1))
    }

    func test_givenQueueEntryOfAnotherSoupWithADescendantId_whenDeleteLocalOfItsParent_thenDeleteQueuedAsBefore() throws {
        let tree = try buildTree()
        let foreign = SyncQueue.buildEntry(sequence: 0, soupName: LocalWriteTests.accounts, recordId: tree.c2, sobjectType: "Account", kind: .update, changes: ["Name": "x"])
        _ = try XCTUnwrap(store.upsert(entries: [foreign], forSoupNamed: SyncQueue.soupName))

        let returned = try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertEqual(flag(returned, kSyncTargetLocallyDeleted), true)
        XCTAssertNotNil(try row(LocalWriteTests.contacts, tree.c2))
    }

    func test_givenCascadedIds_whenReused_thenCreateLocalAcceptsThem() throws {
        let tree = try buildTree()
        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        let again = try syncManager.createLocal(soupName: LocalWriteTests.accounts, record: account("A again", extra: ["Id": tree.a]))
        let child = try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("C1 again", extra: ["Id": tree.c1]), parent: accountParent(tree.a))

        XCTAssertEqual(again["Id"] as? String, tree.a)
        XCTAssertEqual(child["Id"] as? String, tree.c1)
        XCTAssertEqual(try entries(of: tree.c1).first?["parentRef"] as? String, tree.a)
    }

    func test_givenHandSetLookupAndServerRecordUpdate_whenParentCascaded_thenTheirEntriesStay() throws {
        let tree = try buildTree()
        let handSet = try XCTUnwrap(try syncManager.createLocal(soupName: LocalWriteTests.contacts, record: contact("hand", extra: ["AccountId": tree.a]))["Id"] as? String)
        try seedServerAccount()
        try syncManager.updateLocal(soupName: LocalWriteTests.accounts, id: LocalWriteTests.serverAccountId, changes: ["ParentId": tree.a])

        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a)

        XCTAssertNil(try row(LocalWriteTests.accounts, tree.a))
        XCTAssertNotNil(try row(LocalWriteTests.contacts, handSet))
        XCTAssertEqual(try entries(of: handSet).count, 1)
        let update = try XCTUnwrap(try entries(of: LocalWriteTests.serverAccountId).first)
        XCTAssertEqual((update["changes"] as? [String: Any])?["ParentId"] as? String, tree.a)
    }

    func test_givenWriteFailingOnTheRowsOfTheTree_whenDeleteLocal_thenRowsAndEntriesUnchanged() throws {
        let tree = try buildTree()
        try makeWritesFail(soupName: LocalWriteTests.contacts, event: "DELETE")
        let before = try snapshot()

        XCTAssertThrowsError(try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a))

        let after = try snapshot()
        XCTAssertEqual(before.records, after.records)
        XCTAssertEqual(before.accounts, after.accounts)
        XCTAssertEqual(before.queue, after.queue)
        XCTAssertEqual(try recordIds(LocalWriteTests.accounts), [tree.a, tree.b])
    }

    func test_givenWriteFailingOnTheQueue_whenDeleteLocal_thenRowsAndEntriesUnchanged() throws {
        let tree = try buildTree()
        try makeWritesFail(soupName: SyncQueue.soupName, event: "DELETE")
        let before = try snapshot()

        XCTAssertThrowsError(try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: tree.a))

        let after = try snapshot()
        XCTAssertEqual(before.records, after.records)
        XCTAssertEqual(before.accounts, after.accounts)
        XCTAssertEqual(before.queue, after.queue)
    }

    func test_givenDescendantSoupDroppedOrWithoutIdIndex_whenDeleteLocal_thenTheirRowsSkippedAndTheCallSucceeds() throws {
        try registerRecordSoup("gone")
        try registerRecordSoup("unindexed")
        let a = try newAccountId("A")
        let inGone = try XCTUnwrap(try syncManager.createLocal(soupName: "gone", record: contact("x"), parent: accountParent(a))["Id"] as? String)
        let inUnindexed = try XCTUnwrap(try syncManager.createLocal(soupName: "unindexed", record: contact("y"), parent: accountParent(a))["Id"] as? String)
        let kept = try newContactId("kept", parent: accountParent(a))
        store.removeSoup("gone")
        let specs = ["Name"].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        store.alterSoup(named: "unindexed", indexSpecs: specs, reIndexData: true)

        try syncManager.deleteLocal(soupName: LocalWriteTests.accounts, id: a)

        XCTAssertNil(try row(LocalWriteTests.accounts, a))
        XCTAssertNil(try row(LocalWriteTests.contacts, kept))
        XCTAssertEqual(try allRecords("unindexed").count, 1, "the row of a soup without an Id index is skipped")
        XCTAssertTrue(try queueEntries().isEmpty, "their entries are removed")
        XCTAssertFalse(try queueEntries().contains { [inGone, inUnindexed].contains($0["recordId"] as? String ?? "") })
    }
}
