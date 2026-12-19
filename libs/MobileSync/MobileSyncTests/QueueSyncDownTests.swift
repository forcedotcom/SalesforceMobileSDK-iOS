//
//  QueueSyncDownTests.swift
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

/// Sync down target that serves canned pages of records (no network).
class StubSyncDownTarget: SyncDownTarget {
    var pages: [[[String: Any]]] = []
    private var position = 0
    /// Called with the page index before the page is served (so before it is saved). Static: the sync rebuilds the target.
    static var beforePage: ((Int) -> Void)?

    override init() {
        super.init()
        queryType = .custom
    }

    // The sync rebuilds its target from the dictionary: the pages travel in it.
    override init(dict: [AnyHashable: Any]) {
        super.init(dict: dict)
        queryType = .custom
        pages = (dict["pages"] as? [[[String: Any]]]) ?? []
    }

    override func asDict() -> NSMutableDictionary {
        let dict: NSMutableDictionary = super.asDict()
        dict["pages"] = pages
        return dict
    }

    convenience init(pages: [[[String: Any]]], idFieldName: String? = nil) {
        self.init()
        self.pages = pages
        if let idFieldName = idFieldName { self.idFieldName = idFieldName }
    }

    override func startFetch(syncManager: SyncManager, maxTimeStamp: Int64, onFail: @escaping SyncDownErrorBlock, onComplete: @escaping SyncDownCompletionBlock) {
        position = 0
        totalSize = UInt(pages.reduce(0) { $0 + $1.count })
        serveNextPage(onComplete)
    }

    override func continueFetch(syncManager: SyncManager, onFail: @escaping SyncDownErrorBlock, onComplete: SyncDownCompletionBlock? = nil) {
        serveNextPage(onComplete)
    }

    private func serveNextPage(_ onComplete: SyncDownCompletionBlock?) {
        guard position < pages.count else { onComplete?(nil); return }
        StubSyncDownTarget.beforePage?(position)
        let page = pages[position]
        position += 1
        onComplete?(page)
    }
}

/// A target whose records are fetched from older to newer (the max time stamp of the sync follows each page)
final class TimedStubSyncDownTarget: StubSyncDownTarget {
    override func isSyncDownSortedByLatestModification() -> Bool { return true }
}

/// A custom target written against the original API: it only overrides the 4-argument save (here it routes a page by dropping one record).
final class LegacySaveSyncDownTarget: StubSyncDownTarget {
    static var saveCalls = 0

    override func cleanAndSaveRecordsToLocalStore(syncManager: SyncManager, soupName: String, records: [Any], syncId: NSNumber) {
        LegacySaveSyncDownTarget.saveCalls += 1
        let routed = records.filter { ($0 as? [String: Any])?["Id"] as? String != "dropped" }
        super.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: soupName, records: routed, syncId: syncId)
    }
}

/// A custom target written against the original API: it overrides getIdsToSkip (its own policy: never overwrite "a1") but not the in-transaction variant.
final class PolicySkipSyncDownTarget: StubSyncDownTarget {
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        return NSOrderedSet(object: "a1")
    }
}

/// A target keyed by another field whose getIdsToSkip override answers with record Ids
final class IdPolicySkipSyncDownTarget: StubSyncDownTarget {
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        return NSOrderedSet(object: "B")
    }
}

/// A custom target whose getIdsToSkip reads the store (calls super) and adds its own policy, without overriding the in-transaction variant.
final class StoreBackedSkipSyncDownTarget: StubSyncDownTarget {
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        let ids = NSMutableOrderedSet(orderedSet: super.getIdsToSkip(syncManager, soupName: soupName))
        ids.add("a1")
        return ids
    }
}

/// A briefcase target whose app policy leaves one clean record alone.
final class SkippingBriefcaseSyncDownTarget: BriefcaseSyncDownTarget {
    override init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) { super.init(infos: infos, countIdsPerRetrieve: countIdsPerRetrieve) }
    required convenience init(dict: [AnyHashable: Any]) { self.init(infos: [], countIdsPerRetrieve: nil) }
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        let ids = NSMutableOrderedSet(orderedSet: super.getIdsToSkip(syncManager, soupName: soupName))
        ids.add("a2")
        return ids
    }
}

final class SkippingKeyBriefcaseSyncDownTarget: BriefcaseSyncDownTarget {
    override init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) { super.init(infos: infos, countIdsPerRetrieve: countIdsPerRetrieve) }
    required convenience init(dict: [AnyHashable: Any]) { self.init(infos: [], countIdsPerRetrieve: nil) }
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        let ids = NSMutableOrderedSet(orderedSet: super.getIdsToSkip(syncManager, soupName: soupName))
        ids.add("42")
        return ids
    }
}

final class EmptySkipBriefcaseSyncDownTarget: BriefcaseSyncDownTarget {
    override init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) { super.init(infos: infos, countIdsPerRetrieve: countIdsPerRetrieve) }
    required convenience init(dict: [AnyHashable: Any]) { self.init(infos: [], countIdsPerRetrieve: nil) }
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet { return NSOrderedSet() }
}

/// Overrides only the original save, and hands it to another thread (waiting for it) before calling super.
final class CrossThreadSaveSyncDownTarget: StubSyncDownTarget {
    override func cleanAndSaveRecordsToLocalStore(syncManager: SyncManager, soupName: String, records: [Any], syncId: NSNumber) {
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            super.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: soupName, records: records, syncId: syncId)
            done.signal()
        }
        done.wait()
    }
}

/// Parent-children sync down target that serves canned record trees (no network).
class StubParentChildrenSyncDownTarget: ParentChildrenSyncDownTarget {
    var trees: [[String: Any]] = []
    private var served = false
    /// Called before the trees are served (so before they are saved). Static: the sync rebuilds the target.
    static var beforeServe: (() -> Void)?

    // The sync rebuilds its target from the dictionary: the trees travel in it.
    override init(dict: [AnyHashable: Any]) {
        super.init(dict: dict)
        trees = (dict["trees"] as? [[String: Any]]) ?? []
    }

    override func asDict() -> NSMutableDictionary {
        let dict: NSMutableDictionary = super.asDict()
        dict["trees"] = trees
        return dict
    }

    override func startFetch(syncManager: SyncManager, maxTimeStamp: Int64, onFail: @escaping SyncDownErrorBlock, onComplete: @escaping SyncDownCompletionBlock) {
        served = false
        totalSize = UInt(trees.count)
        serve(onComplete)
    }

    override func continueFetch(syncManager: SyncManager, onFail: @escaping SyncDownErrorBlock, onComplete: SyncDownCompletionBlock? = nil) {
        serve(onComplete)
    }

    private func serve(_ onComplete: SyncDownCompletionBlock?) {
        if served { onComplete?(nil); return }
        served = true
        StubParentChildrenSyncDownTarget.beforeServe?()
        onComplete?(trees)
    }
}

final class EmptySkipParentChildrenSyncDownTarget: StubParentChildrenSyncDownTarget {
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet { return NSOrderedSet() }
}

/// Network-free tests of the queue consistency of sync down: records overwritten by a sync down lose their queue entries.
class QueueSyncDownTests: XCTestCase {
    private static let storeName = "QueueSyncDownTests"
    private static let accounts = "accounts"
    private static let contacts = "contacts"
    private static let custom = "customs"
    private static let custom2 = "customs2"

    private var store: SmartStore!
    private var syncManager: SyncManager!

    override func setUpWithError() throws {
        RecordingQueueTarget.reset()
        SmartStore.removeSharedGlobal(withName: QueueSyncDownTests.storeName)
        store = try XCTUnwrap(SmartStore.sharedGlobal(withName: QueueSyncDownTests.storeName))
        try registerRecordSoup(QueueSyncDownTests.accounts)
        try registerRecordSoup(QueueSyncDownTests.contacts, extraPaths: ["AccountId"])
        try registerRecordSoup(QueueSyncDownTests.custom, idPath: "ExtId")
        try registerRecordSoup(QueueSyncDownTests.custom2, idPath: "ExtId", extraPaths: ["Id"])
        syncManager = try XCTUnwrap(SyncManager.sharedInstance(store: store))
    }

    override func tearDown() {
        StubSyncDownTarget.beforePage = nil
        StubParentChildrenSyncDownTarget.beforeServe = nil
        SyncManager.removeSharedInstance(store: store)
        SmartStore.removeSharedGlobal(withName: QueueSyncDownTests.storeName)
        RecordingQueueTarget.reset()
        super.tearDown()
    }

    // MARK: helpers

    private func registerRecordSoup(_ soupName: String, idPath: String = "Id", extraPaths: [String] = []) throws {
        let paths = [idPath, "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] + extraPaths
        let indices = paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: soupName, withIndices: indices)
    }

    private func allRecords(_ soupName: String) throws -> [[String: Any]] {
        let querySpec = try XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 1000))
        return try XCTUnwrap(store.query(using: querySpec, startingFromPageIndex: 0) as? [[String: Any]])
    }

    private func record(_ soupName: String, _ id: String, idField: String = "Id") throws -> [String: Any]? {
        return try allRecords(soupName).first { $0[idField] as? String == id }
    }

    private func queueEntries() throws -> [[String: Any]] {
        return try allRecords(SyncQueue.soupName).sorted { ($0["sequence"] as? Int ?? 0) < ($1["sequence"] as? Int ?? 0) }
    }

    /// "soup/recordId/kind/status" of each entry, in sequence order.
    private func entryLabels() throws -> [String] {
        return try queueEntries().map { "\($0["soupName"] as? String ?? "?")/\($0["recordId"] as? String ?? "?")/\($0["kind"] as? String ?? "?")/\($0["status"] as? String ?? "?")" }
    }

    @discardableResult
    private func seedServerRecord(_ soupName: String, id: String, type: String, idField: String = "Id", fields: [String: Any] = [:]) throws -> [String: Any] {
        var record = fields
        record[idField] = id
        record["attributes"] = ["type": type]
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            record[name] = false
        }
        return try XCTUnwrap(store.upsert(entries: [record], forSoupNamed: soupName).first as? [String: Any])
    }

    /// A record as the server sends it.
    private func serverAccount(_ id: String, _ name: String, idField: String = "Id") -> [String: Any] {
        return [idField: id, "Name": name, "attributes": ["type": "Account"]]
    }

    private func edit(_ soupName: String, _ id: String, _ name: String) throws {
        try syncManager.updateLocal(soupName: soupName, id: id, changes: ["Name": name])
    }

    private func parkAll() throws {
        let ids = try queueEntries().compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: ids, in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
    }

    private func isClean(_ record: [String: Any]?) -> Bool {
        return [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].allSatisfy { (record?[$0] as? NSNumber)?.boolValue == false }
    }

    private func name(_ record: [String: Any]?) -> String? {
        return record?["Name"] as? String
    }

    @discardableResult
    private func runSyncDown(_ target: SyncDownTarget, soupName: String = QueueSyncDownTests.accounts, mergeMode: SyncMergeMode, file: StaticString = #filePath, line: UInt = #line) throws -> SyncState {
        let expectation = self.expectation(description: "sync down finished")
        var finished = false
        let options = SyncOptions.newSyncOptions(forSyncDown: mergeMode)
        let started = try syncManager.syncDown(target: target, options: options, soupName: soupName, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)
        let sync = try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started, file: file, line: line).syncId)), file: file, line: line)
        XCTAssertEqual(sync.status, .done, file: file, line: line)
        return sync
    }

    // MARK: AC17 overwrite

    func test_givenPendingAndParkedEntries_whenSyncDownOverwrite_thenRecordOverwrittenAndItsEntriesDropped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old1"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old2"])
        try edit(QueueSyncDownTests.accounts, "a1", "local1")
        try edit(QueueSyncDownTests.accounts, "a2", "local2")
        try edit(QueueSyncDownTests.accounts, "a1", "local1b")
        // the first two entries are parked, the last one stays pending
        let firstTwo = try queueEntries().prefix(2).compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: Array(firstTwo), in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
        XCTAssertEqual(try entryLabels(), ["accounts/a1/UPDATE/PARKED", "accounts/a2/UPDATE/PARKED", "accounts/a1/UPDATE/PENDING"])

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server1")]]), mergeMode: .overwrite)

        let a1 = try record(QueueSyncDownTests.accounts, "a1")
        XCTAssertEqual(name(a1), "server1")
        XCTAssertTrue(isClean(a1))
        XCTAssertEqual(try entryLabels(), ["accounts/a2/UPDATE/PARKED"], "only the entries of the saved record are dropped")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "local2")
    }

    // MARK: AC18 leave if changed

    func test_givenDirtyRecordWithEntry_whenSyncDownLeaveIfChanged_thenRecordAndEntryKeptAndCleanRecordSaved() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "dirty", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "clean", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "dirty", "local")

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("dirty", "server"), serverAccount("clean", "server")]]), mergeMode: .leaveIfChanged)

        let dirty = try record(QueueSyncDownTests.accounts, "dirty")
        XCTAssertEqual(name(dirty), "local")
        XCTAssertFalse(isClean(dirty))
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "clean")), "server")
        XCTAssertEqual(try entryLabels(), ["accounts/dirty/UPDATE/PENDING"])
    }

    func test_givenDirtyRecordWithParkedEntry_whenSyncDownLeaveIfChanged_thenEntryKeptParked() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "dirty", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "dirty", "local")
        try parkAll()

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("dirty", "server")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "dirty")), "local")
        XCTAssertEqual(try entryLabels(), ["accounts/dirty/UPDATE/PARKED"])
    }

    // MARK: AC19 pending delete

    func test_givenPendingDeleteEntry_whenSyncDownOverwrite_thenRecordUndeletedAndEntryDropped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try syncManager.deleteLocal(soupName: QueueSyncDownTests.accounts, id: "a1")
        XCTAssertEqual(try entryLabels(), ["accounts/a1/DELETE/PENDING"])
        XCTAssertEqual((try record(QueueSyncDownTests.accounts, "a1")?[kSyncTargetLocallyDeleted] as? NSNumber)?.boolValue, true)

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server")]]), mergeMode: .overwrite)

        let a1 = try record(QueueSyncDownTests.accounts, "a1")
        XCTAssertEqual(name(a1), "server")
        XCTAssertTrue(isClean(a1))
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenPendingDeleteEntry_whenSyncDownLeaveIfChanged_thenRecordAndEntryKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try syncManager.deleteLocal(soupName: QueueSyncDownTests.accounts, id: "a1")

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual((try record(QueueSyncDownTests.accounts, "a1")?[kSyncTargetLocallyDeleted] as? NSNumber)?.boolValue, true)
        XCTAssertEqual(try entryLabels(), ["accounts/a1/DELETE/PENDING"])
    }

    // MARK: AC20 parent-children and briefcase

    private func parentChildrenTarget(trees: [[String: Any]]) throws -> StubParentChildrenSyncDownTarget {
        let parentInfo = ParentInfo.new(withSObjectType: "Account", soupName: QueueSyncDownTests.accounts)
        let childrenInfo = ChildrenInfo.new(withSObjectType: "Contact", sobjectTypePlural: "Contacts", soupName: QueueSyncDownTests.contacts, parentIdFieldName: "AccountId")
        // the factory of the real target builds the real class: the stub is built from its dictionary
        let real = ParentChildrenSyncDownTarget.newSyncTarget(with: parentInfo, parentFieldlist: ["Name"], parentSoqlFilter: "", childrenInfo: childrenInfo, childrenFieldlist: ["Name"], relationshipType: RelationshipType.relationpshipLookup)
        var dict = try XCTUnwrap(real.asDict() as? [AnyHashable: Any])
        dict["trees"] = trees
        return StubParentChildrenSyncDownTarget(dict: dict)
    }

    private func tree(_ id: String, _ children: [String]) -> [String: Any] {
        var tree = serverAccount(id, "serverParent")
        tree["Contacts"] = children.map { ["Id": $0, "Name": "serverChild", "attributes": ["type": "Contact"]] as [String: Any] }
        return tree
    }

    func test_givenEntriesOfParentAndChildren_whenParentChildrenSyncDownOverwrite_thenEntriesDroppedInTheirSoups() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p2", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c2", type: "Contact", fields: ["Name": "old", "AccountId": "p2"])
        try edit(QueueSyncDownTests.accounts, "p1", "localP1")
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")
        try edit(QueueSyncDownTests.accounts, "p2", "localP2")
        try edit(QueueSyncDownTests.contacts, "c2", "localC2")
        // same id as the child in the parent soup: must not be matched by the contacts drop
        try edit(QueueSyncDownTests.accounts, "p2", "localP2b")

        try runSyncDown(try parentChildrenTarget(trees: [tree("p1", ["c1"])]), mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "serverParent")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "serverChild")
        XCTAssertEqual(try entryLabels(), ["accounts/p2/UPDATE/PENDING", "contacts/c2/UPDATE/PENDING", "accounts/p2/UPDATE/PENDING"])
    }

    func test_givenChildMovedToOtherParent_whenTreeOfFormerParentSyncDownLeaveIfChanged_thenTreeSkipped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p2", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try syncManager.updateLocal(soupName: QueueSyncDownTests.contacts, id: "c1", changes: ["AccountId": "p2"])

        try runSyncDown(try parentChildrenTarget(trees: [tree("p1", ["c1"])]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(try record(QueueSyncDownTests.contacts, "c1")?["AccountId"] as? String, "p2", "the move is not undone")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "old", "a tree with a dirty child is skipped")
        XCTAssertEqual(try entryLabels(), ["contacts/c1/UPDATE/PENDING"])
    }

    func test_givenLocalCreateWithExternalKey_whenSyncDownOverwriteOnThatKey_thenReferencesOfOtherEntriesRemapped() throws {
        let indices = ["Id", "MyKey", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "keyed", withIndices: indices)
        let created = try syncManager.createLocal(soupName: "keyed", record: ["Name": "a", "MyKey": "X", "attributes": ["type": "Thing"]])
        let localId = try XCTUnwrap(created["Id"] as? String)
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c9", type: "Contact", fields: ["Name": "old"])
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncDownTests.contacts, recordId: "c9", sobjectType: "Contact", kind: .update, changes: ["AccountId": localId])], forSoupNamed: SyncQueue.soupName)

        try runSyncDown(StubSyncDownTarget(pages: [[["Id": "001X", "MyKey": "X", "Name": "server", "attributes": ["type": "Thing"]]]], idFieldName: "MyKey"), soupName: "keyed", mergeMode: .overwrite)

        let remaining = try queueEntries()
        XCTAssertEqual(remaining.count, 1, "the create of the replaced row is gone")
        XCTAssertEqual((remaining.first?["changes"] as? [String: Any])?["AccountId"] as? String, "001X", "the reference follows the saved record")
    }

    func test_givenDirtyChild_whenParentChildrenSyncDownLeaveIfChanged_thenParentChildrenAndEntriesKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p2", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c2", type: "Contact", fields: ["Name": "old", "AccountId": "p2"])
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")

        try runSyncDown(try parentChildrenTarget(trees: [tree("p1", ["c1"]), tree("p2", ["c2"])]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "localC1", "a dirty child protects its tree")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "old")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p2")), "serverParent")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c2")), "serverChild")
        XCTAssertEqual(try entryLabels(), ["contacts/c1/UPDATE/PENDING"])
    }

    func test_givenEntriesInTwoSoups_whenBriefcaseSaveOfBothSoups_thenEntriesDroppedPerSoup() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c2", type: "Contact", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "localA1")
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")
        try edit(QueueSyncDownTests.contacts, "c2", "localC2")
        let accountInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])
        let contactInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.contacts, sobjectType: "Contact", fieldlist: ["Name"])
        let target = BriefcaseSyncDownTarget(infos: [accountInfo, contactInfo])
        let records: [[String: Any]] = [serverAccount("a1", "serverA1"),
                                        ["Id": "c1", "Name": "serverC1", "attributes": ["type": "Contact"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: records, syncId: NSNumber(value: 1))

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "serverA1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "serverC1")
        XCTAssertEqual(try entryLabels(), ["contacts/c2/UPDATE/PENDING"])
    }

    func test_givenDirtyRecordInSecondSoup_whenBriefcaseLeaveIfChangedSavesPage_thenDirtyEntryKeptAndSavedRecordEntryDropped() throws {
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c3", type: "Contact", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")
        // stale entry of a clean record (e.g. left by a crash between a save and the drop)
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 50, soupName: QueueSyncDownTests.contacts, recordId: "c3", sobjectType: "Contact", kind: .update, changes: ["Name": "n"])], forSoupNamed: SyncQueue.soupName)
        let accountInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])
        let contactInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.contacts, sobjectType: "Contact", fieldlist: ["Name"])
        let target = BriefcaseSyncDownTarget(infos: [accountInfo, contactInfo])
        // leave-if-changed removes the ids to skip before saving
        let toSkip = target.getIdsToSkip(syncManager, soupName: QueueSyncDownTests.contacts)
        XCTAssertTrue(toSkip.contains("c1"))
        XCTAssertFalse(toSkip.contains("c3"))
        let page: [[String: Any]] = [["Id": "c1", "Name": "serverC1", "attributes": ["type": "Contact"]],
                                     ["Id": "c3", "Name": "serverC3", "attributes": ["type": "Contact"]]]
        let toSave = page.filter { !toSkip.contains($0["Id"] as Any) }

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.contacts, records: toSave, syncId: NSNumber(value: 1))

        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "localC1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c3")), "serverC3")
        XCTAssertEqual(try entryLabels(), ["contacts/c1/UPDATE/PENDING"])
    }

    // MARK: AC21 other soup

    func test_givenSameRecordIdInAnotherSoup_whenSyncDownOverwrite_thenOtherSoupEntryKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "same", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "same", type: "Contact", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "same", "localA")
        try edit(QueueSyncDownTests.contacts, "same", "localC")

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("same", "server")]]), mergeMode: .overwrite)

        XCTAssertEqual(try entryLabels(), ["contacts/same/UPDATE/PENDING"])
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "same")), "localC")
    }

    // MARK: AC22 no queue soup

    func test_givenStoreWithoutQueueSoup_whenSyncDown_thenRecordsSavedAndNoQueueSoupCreated() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        store.removeSoup(SyncQueue.soupName)
        XCTAssertFalse(store.soupExists(forName: SyncQueue.soupName))

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server"), serverAccount("a2", "server2")]]), mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2")
        XCTAssertFalse(store.soupExists(forName: SyncQueue.soupName), "sync down does not create the queue soup")
    }

    func test_givenStoreWithoutQueueSoupAndCustomIdFieldOnLocalRow_whenSyncDownOverwrite_thenRecordSavedAndNoQueueSoupCreated() throws {
        try seedServerRecord(QueueSyncDownTests.custom, id: "x1", type: "Custom__c", idField: "ExtId", fields: ["Name": "old", "Id": "local_123_456"])
        store.removeSoup(SyncQueue.soupName)
        var server = serverAccount("x1", "server", idField: "ExtId")
        server["Id"] = "a00000000000001AAA"

        let sync = try runSyncDown(StubSyncDownTarget(pages: [[server]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom, mergeMode: .overwrite)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(name(try record(QueueSyncDownTests.custom, "x1", idField: "ExtId")), "server")
        XCTAssertFalse(store.soupExists(forName: SyncQueue.soupName), "sync down does not create the queue soup")
    }

    private func replayQueue() throws -> SyncState {
        RecordingQueueTarget.reset()
        let expectation = self.expectation(description: "queue sync finished")
        var finished = false
        let started = try syncManager.syncUp(target: RecordingQueueTarget(), options: SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite), soupName: SyncQueue.soupName, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished { finished = true; expectation.fulfill() }
        }
        wait(for: [expectation], timeout: 30)
        return try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started).syncId)))
    }

    private func seedClash() throws -> [String: Any] {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "X", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "X", "localX")
        let placeholder = try XCTUnwrap(store.upsert(entries: [["Name": "placeholder", "attributes": ["type": "Account"]]], forSoupNamed: QueueSyncDownTests.accounts).first as? [String: Any])
        var incoming = serverAccount("X", "server")
        incoming[SmartStore.soupEntryId] = placeholder[SmartStore.soupEntryId]
        return incoming
    }

    func test_givenCarriedRowWithOtherIdAndIncomingIdHeldByAnotherRow_whenSyncDownOverwriteThenSyncUp_thenSavedByIdNoDuplicateAndQueueEmpty() throws {
        let incoming = try seedClash()

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]]), mergeMode: .overwrite)

        let rows = try allRecords(QueueSyncDownTests.accounts).filter { $0["Id"] as? String == "X" }
        XCTAssertEqual(rows.count, 1, "an Id is never held by two rows")
        XCTAssertEqual(name(rows.first), "server", "the server version wins on the row that holds the Id")
        XCTAssertEqual(try entryLabels(), [], "the overwrite drops the queued edit of that row")
        let sync = try replayQueue()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, 0)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenCarriedRowWithOtherIdAndIncomingIdHeldByDirtyRow_whenSyncDownLeaveIfChangedThenSyncUp_thenEditKeptAndSent() throws {
        let incoming = try seedClash()

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]]), mergeMode: .leaveIfChanged)

        let rows = try allRecords(QueueSyncDownTests.accounts).filter { $0["Id"] as? String == "X" }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(name(rows.first), "localX")
        XCTAssertEqual(try entryLabels(), ["accounts/X/UPDATE/PENDING"])
        let sync = try replayQueue()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.label }, ["PATCH Account/X"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    private func seedKeyedClash() throws -> [String: Any] {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "eA"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "old", "ExtId": "eB"])
        try edit(c, "B", "localB")
        let carried = try XCTUnwrap(try record(c, "A", idField: "Id"))
        return ["Id": "B", "ExtId": "eNew", "Name": "server", "attributes": ["type": "Custom__c"], SmartStore.soupEntryId: carried[SmartStore.soupEntryId] as Any]
    }

    func test_givenTargetKeyedByOtherFieldAndClashingSoupEntryId_whenSyncDownOverwriteThenSyncUp_thenHolderRowSavedNoDuplicate() throws {
        let incoming = try seedKeyedClash()

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom2, mergeMode: .overwrite)

        let rows = try allRecords(QueueSyncDownTests.custom2).filter { $0["Id"] as? String == "B" }
        XCTAssertEqual(rows.count, 1, "an Id is never held by two rows")
        XCTAssertEqual(name(rows.first), "server")
        XCTAssertEqual(name(try record(QueueSyncDownTests.custom2, "A")), "a", "the carried row is left alone")
        XCTAssertEqual(try entryLabels(), [])
        let sync = try replayQueue()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenTargetKeyedByOtherFieldAndClashingSoupEntryId_whenSyncDownLeaveIfChangedThenSyncUp_thenDirtyHolderKeptAndSent() throws {
        let incoming = try seedKeyedClash()

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom2, mergeMode: .leaveIfChanged)

        let rows = try allRecords(QueueSyncDownTests.custom2).filter { $0["Id"] as? String == "B" }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(name(rows.first), "localB")
        XCTAssertEqual(try entryLabels(), ["customs2/B/UPDATE/PENDING"])
        let sync = try replayQueue()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.label }, ["PATCH Custom__c/B"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    private func seedKeyedHolder() throws -> [String: Any] {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "old", "ExtId": "eOld"])
        try edit(c, "B", "localB")
        return ["Id": "B", "ExtId": "eNew", "Name": "server", "attributes": ["type": "Custom__c"]]
    }

    func test_givenTargetKeyedByOtherFieldAndNoSoupEntryId_whenIncomingIdHeldByRowWithOtherKeyAndSyncDownOverwrite_thenHolderSavedNoDuplicate() throws {
        let incoming = try seedKeyedHolder()

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom2, mergeMode: .overwrite)

        let rows = try allRecords(QueueSyncDownTests.custom2).filter { $0["Id"] as? String == "B" }
        XCTAssertEqual(rows.count, 1, "an Id is never held by two rows")
        XCTAssertEqual(name(rows.first), "server")
        XCTAssertEqual(try entryLabels(), [])
        let sync = try replayQueue()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenTargetKeyedByOtherFieldAndNoSoupEntryId_whenIncomingIdHeldByDirtyRowWithOtherKeyAndSyncDownLeaveIfChanged_thenDirtyRowKeptAndSent() throws {
        let incoming = try seedKeyedHolder()

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom2, mergeMode: .leaveIfChanged)

        let rows = try allRecords(QueueSyncDownTests.custom2).filter { $0["Id"] as? String == "B" }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(name(rows.first), "localB")
        XCTAssertEqual(try entryLabels(), ["customs2/B/UPDATE/PENDING"])
        let sync = try replayQueue()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.label }, ["PATCH Custom__c/B"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenTargetKeyedByOtherFieldAndNoSoupEntryId_whenIncomingKeyHeldByOtherRowThanIdHolderAndSyncDownOverwrite_thenHolderSavedAndStaleKeyOfOtherRowCleared() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        let incoming: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "attributes": ["type": "Custom__c"]]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        let rows = try allRecords(c)
        XCTAssertEqual(rows.filter { $0["ExtId"] as? String == "K" }.count, 1, "a key is never held by two rows: \(rows)")
        XCTAssertEqual(rows.filter { $0["Id"] as? String == "B" }.count, 1, "an Id is never held by two rows: \(rows)")
        XCTAssertEqual(rows.first { $0["Id"] as? String == "B" }?["ExtId"] as? String, "K", "the holder of the Id gets the record: \(rows)")
        XCTAssertNil(rows.first { $0["Id"] as? String == "A" }?["ExtId"], "the stale key of the other row is cleared: \(rows)")
        XCTAssertEqual(name(rows.first { $0["Id"] as? String == "B" }), "server")
    }

    func test_givenTargetOverridingGetIdsToSkipWithRecordIdsAndKeyedByOtherField_whenIncomingIdIsInItsSet_thenRecordSkipped() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "old", "ExtId": "eOld"])
        let incoming: [String: Any] = ["Id": "B", "ExtId": "eNew", "Name": "server", "attributes": ["type": "Custom__c"]]

        try runSyncDown(IdPolicySkipSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(c, "B", idField: "Id")), "old", "the override names the record by its Id")
    }

    func test_givenOtherRowHoldingIncomingKeyIsDirty_whenRedirectedSaveOverwrite_thenDirtyRowKeepsItsKey() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        try edit(c, "A", "localA")
        let incoming: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "attributes": ["type": "Custom__c"]]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        XCTAssertEqual(try record(c, "A", idField: "Id")?["ExtId"] as? String, "K", "the key of a row with a local change is never cleared")
        XCTAssertEqual(try entryLabels(), ["customs2/A/UPDATE/PENDING"])
    }

    func test_givenOtherRowHoldsIncomingDottedKey_whenRedirectedSaveOverwrite_thenStaleDottedKeyCleared() throws {
        try registerRecordSoup("dotted", idPath: "Parent.Id", extraPaths: ["Id"])
        _ = try seedServerRecord("dotted", id: "A", type: "Thing", fields: ["Name": "a", "Parent": ["Id": "P1"]])
        _ = try seedServerRecord("dotted", id: "B", type: "Thing", fields: ["Name": "b", "Parent": ["Id": "P2"]])
        let incoming: [String: Any] = ["Id": "B", "Parent": ["Id": "P1"], "Name": "server", "attributes": ["type": "Thing"]]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "Parent.Id"), soupName: "dotted", mergeMode: .overwrite)

        let rows = try allRecords("dotted")
        XCTAssertEqual(rows.filter { ($0["Parent"] as? [String: Any])?["Id"] as? String == "P1" }.count, 1, "\(rows)")
        XCTAssertEqual(rows.filter { $0["Id"] as? String == "B" }.count, 1)
        XCTAssertEqual(name(try record("dotted", "B", idField: "Id")), "server")
        let store = try XCTUnwrap(self.store)
        let query = try XCTUnwrap(QuerySpec.buildExactQuerySpec(soupName: "dotted", path: "Parent.Id", matchKey: "P1", orderPath: "Id", order: .ascending, pageSize: 10))
        XCTAssertEqual(try store.query(using: query, startingFromPageIndex: 0).count, 1)
    }

    func test_givenRowAndQueuedEditUnderFifteenCharacterId_whenSyncDownOverwriteWithEighteenCharacterForm_thenOneRowAndEditDropped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "001000000000001", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "001000000000001", "local")

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("001000000000001AAA", "server")]]), mergeMode: .overwrite)

        let rows = try allRecords(QueueSyncDownTests.accounts)
        XCTAssertEqual(rows.count, 1, "\(rows)")
        XCTAssertEqual(name(rows.first), "server")
        XCTAssertEqual(try entryLabels(), [])
    }

    func test_givenDirtyRowUnderFifteenCharacterId_whenSyncDownLeaveIfChangedWithEighteenCharacterForm_thenRowAndEditKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "001000000000001", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "001000000000001", "local")

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("001000000000001AAA", "server")]]), mergeMode: .leaveIfChanged)

        let rows = try allRecords(QueueSyncDownTests.accounts)
        XCTAssertEqual(rows.count, 1, "\(rows)")
        XCTAssertEqual(name(rows.first), "local")
        XCTAssertEqual(try entryLabels().count, 1)
    }

    // MARK: round 21

    func test_givenFlagsIndexedAsIntegers_whenSyncDownLeaveIfChangedOnEditedRow_thenRowAndEntryKept() throws {
        let soup = "intflags"
        let paths = ["Id", "Name"]
        let flags = [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]
        let indices = paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) } + flags.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeInteger, columnName: nil) }
        try store.registerSoup(withName: soup, withIndices: indices)
        try seedServerRecord(soup, id: "i1", type: "Account", fields: ["Name": "old"])
        try edit(soup, "i1", "local")

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("i1", "server")]]), soupName: soup, mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(soup, "i1")), "local", "the edit is read from the row, whatever the index of the flags")
        XCTAssertEqual(try entryLabels(), ["intflags/i1/UPDATE/PENDING"])
    }

    func test_givenRowWithQueueEntryAndNoFlagSet_whenSyncDownLeaveIfChanged_thenRowAndEntryKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "local")
        var row = try XCTUnwrap(try record(QueueSyncDownTests.accounts, "a1"))
        for flag in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] { row[flag] = false }
        _ = try store.upsert(entries: [row], forSoupNamed: QueueSyncDownTests.accounts)

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "local")
        XCTAssertEqual(try entryLabels().count, 1)
    }

    func test_givenKeyMovesFromARowWithLocalEdit_whenSyncDownOverwrite_thenSkippedRecordKeepsTimeStampBelowIt() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        try edit(c, "A", "localA")
        let skipped: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "LastModifiedDate": "2020-01-02T00:00:00.000+0000", "attributes": ["type": "Custom__c"]]
        let saved: [String: Any] = ["Id": "C", "ExtId": "L", "Name": "c", "LastModifiedDate": "2020-01-01T00:00:00.000+0000", "attributes": ["type": "Custom__c"]]
        let skippedMillis: Int64 = 1577923200000 // 2020-01-02T00:00:00Z

        let sync = try runSyncDown(TimedStubSyncDownTarget(pages: [[saved, skipped]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        XCTAssertEqual(try record(c, "B")?["ExtId"] as? String, "J", "B is not saved while A has a local change")
        XCTAssertNotNil(try record(c, "C"))
        XCTAssertLessThan(Int64(sync.maxTimeStamp), skippedMillis, "a later re-sync fetches the skipped record again")
    }

    func test_givenKeyMovesAndNothingSkipped_whenSyncDownOverwrite_thenTimeStampAdvances() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        let moved: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "LastModifiedDate": "2020-01-02T00:00:00.000+0000", "attributes": ["type": "Custom__c"]]

        let sync = try runSyncDown(TimedStubSyncDownTarget(pages: [[moved]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        XCTAssertEqual(try record(c, "B")?["ExtId"] as? String, "K")
        XCTAssertEqual(Int64(sync.maxTimeStamp), 1577923200000)
    }

    func test_givenQueuedContactUpdateReferencingCleanHolder_whenKeyMovesFromHolder_thenRecordSavedAndHolderKeyCleared() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "c", "AccountId": "A"])
        try syncManager.updateLocal(soupName: QueueSyncDownTests.contacts, id: "c1", changes: ["AccountId": "A"])
        let incoming: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "attributes": ["type": "Custom__c"]]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        XCTAssertEqual(try record(c, "B")?["ExtId"] as? String, "K", "a reference to A in an edit of another record is not an edit of A")
        XCTAssertNil(try record(c, "A")?["ExtId"])
    }

    func test_givenHolderOfKeyHasQueueEntryButNoFlag_whenKeyMovesToOtherRow_thenOtherRowSkipped() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        try edit(c, "A", "localA")
        var row = try XCTUnwrap(try record(c, "A"))
        for flag in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] { row[flag] = false }
        _ = try store.upsert(entries: [row], forSoupNamed: c)
        let incoming: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "attributes": ["type": "Custom__c"]]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        XCTAssertEqual(try record(c, "A")?["ExtId"] as? String, "K", "the row with a queue entry keeps its key")
        XCTAssertEqual(try record(c, "B")?["ExtId"] as? String, "J")
    }

    func test_givenPayloadCarriesOwnSoupEntryIdAndKeyHeldByOtherRow_whenSyncDownOverwrite_thenOneRowHoldsTheKey() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        let own = try XCTUnwrap(try record(c, "B"))
        let incoming: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "attributes": ["type": "Custom__c"], SmartStore.soupEntryId: own[SmartStore.soupEntryId] as Any]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        let holders = try allRecords(c).filter { $0["ExtId"] as? String == "K" }
        XCTAssertEqual(holders.count, 1, "\(holders)")
        XCTAssertEqual(holders.first?["Id"] as? String, "B")
    }

    func test_givenPayloadCarriesOwnSoupEntryIdAndHolderOfKeyHasLocalEdit_whenSyncDownOverwrite_thenRecordSkipped() throws {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "K"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "b", "ExtId": "J"])
        try edit(c, "A", "localA")
        let own = try XCTUnwrap(try record(c, "B"))
        let incoming: [String: Any] = ["Id": "B", "ExtId": "K", "Name": "server", "attributes": ["type": "Custom__c"], SmartStore.soupEntryId: own[SmartStore.soupEntryId] as Any]

        try runSyncDown(StubSyncDownTarget(pages: [[incoming]], idFieldName: "ExtId"), soupName: c, mergeMode: .overwrite)

        XCTAssertEqual(try record(c, "A")?["ExtId"] as? String, "K")
        XCTAssertEqual(try record(c, "B")?["ExtId"] as? String, "J")
        XCTAssertEqual(try entryLabels(), ["customs2/A/UPDATE/PENDING"])
    }

    func test_givenTargetOverridingGetIdsToSkip_whenIncomingNewKeyAddressesRowOfSkippedOldKey_thenRecordSaved() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        let row = try XCTUnwrap(try record(QueueSyncDownTests.accounts, "a1"))
        var incoming = serverAccount("a1new", "server")
        incoming[SmartStore.soupEntryId] = row[SmartStore.soupEntryId]

        try runSyncDown(PolicySkipSyncDownTarget(pages: [[incoming]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1new")), "server", "the override compares the incoming key only")
        XCTAssertNil(try record(QueueSyncDownTests.accounts, "a1"))
    }

    // MARK: AC23 more than a chunk

    func test_givenMoreIdsThanChunk_whenSyncDownOverwrite_thenAllEntriesDropped() throws {
        let count = SyncQueue.dropChunkSize + 120
        let ids = (0..<count).map { "bulk\($0)" }
        let seeded = ids.map { id -> [String: Any] in
            var record: [String: Any] = ["Id": id, "Name": "old", "attributes": ["type": "Account"]]
            for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] { record[name] = false }
            return record
        }
        _ = try store.upsert(entries: seeded, forSoupNamed: QueueSyncDownTests.accounts)
        let entries = ids.enumerated().map { SyncQueue.buildEntry(sequence: $0.offset + 1, soupName: QueueSyncDownTests.accounts, recordId: $0.element, sobjectType: "Account", kind: .update, changes: ["Name": "n"]) }
        _ = try store.upsert(entries: entries + [SyncQueue.buildEntry(sequence: count + 1, soupName: QueueSyncDownTests.accounts, recordId: "kept", sobjectType: "Account", kind: .update, changes: ["Name": "n"])], forSoupNamed: SyncQueue.soupName)

        try runSyncDown(StubSyncDownTarget(pages: [ids.map { serverAccount($0, "server") }]), mergeMode: .overwrite)

        XCTAssertEqual(try entryLabels(), ["accounts/kept/UPDATE/PENDING"])
    }

    // MARK: ids with quotes, custom id field

    func test_givenQuotedIdAndCustomIdField_whenSyncDownOverwrite_thenEntriesDropped() throws {
        let quoted = "o'neil\"; DROP--"
        try seedServerRecord(QueueSyncDownTests.accounts, id: quoted, type: "Account", fields: ["Name": "old"])
        // Queue entries are keyed by Id: the rows of the custom soup have one, besides their ExtId
        try seedServerRecord(QueueSyncDownTests.custom, id: "x1", type: "Custom__c", idField: "ExtId", fields: ["Name": "old", "Id": "i1"])
        try seedServerRecord(QueueSyncDownTests.custom, id: "x2", type: "Custom__c", idField: "ExtId", fields: ["Name": "old", "Id": "i2"])
        try syncManager.updateLocal(soupName: QueueSyncDownTests.accounts, id: quoted, changes: ["Name": "local"])
        let customEntries = ["i1", "i2"].enumerated().map { SyncQueue.buildEntry(sequence: 10 + $0.offset, soupName: QueueSyncDownTests.custom, recordId: $0.element, sobjectType: "Custom__c", kind: .update, changes: ["Name": "n"]) }
        _ = try store.upsert(entries: customEntries, forSoupNamed: SyncQueue.soupName)

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount(quoted, "server")]]), mergeMode: .overwrite)
        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("x1", "server", idField: "ExtId")]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom, mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, quoted)), "server")
        XCTAssertEqual(try entryLabels(), ["customs/i2/UPDATE/PENDING"])
    }

    func test_givenCustomIdFieldDifferentFromId_whenSyncDown_thenEntriesOfReplacedRowDroppedAndOtherRowKept() throws {
        // Queue entries are keyed by Id; the target saves by ExtId. Row 1: Id=A, ExtId=B (replaced by the save).
        // Row 2: Id=B, ExtId=C (unrelated row whose Id happens to equal the ExtId of row 1)
        try seedServerRecord(QueueSyncDownTests.custom, id: "B", type: "Custom__c", idField: "ExtId", fields: ["Name": "old", "Id": "A"])
        try seedServerRecord(QueueSyncDownTests.custom, id: "C", type: "Custom__c", idField: "ExtId", fields: ["Name": "old", "Id": "B"])
        let customEntries = ["A", "B"].enumerated().map { SyncQueue.buildEntry(sequence: 10 + $0.offset, soupName: QueueSyncDownTests.custom, recordId: $0.element, sobjectType: "Custom__c", kind: .update, changes: ["Name": "edit-for-\($0.element)"]) }
        _ = try store.upsert(entries: customEntries, forSoupNamed: SyncQueue.soupName)

        var server = serverAccount("B", "server", idField: "ExtId")
        server["Id"] = "A"
        try runSyncDown(StubSyncDownTarget(pages: [[server]], idFieldName: "ExtId"), soupName: QueueSyncDownTests.custom, mergeMode: .overwrite)

        XCTAssertEqual(try entryLabels(), ["customs/B/UPDATE/PENDING"], "only the entries of the replaced row (Id A) are dropped")
        XCTAssertEqual(try queueEntries().first?["changes"] as? [String: String], ["Name": "edit-for-B"])
    }

    func test_givenNestedCustomIdPath_whenSyncDownOverwrite_thenEntriesOfReplacedRowDropped() throws {
        // SmartStore follows dotted paths: the row of Parent.Id = P is replaced, its Id (A) is the queue key
        let indices = ["Id", "Parent.Id", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "nested", withIndices: indices)
        try seedServerRecord("nested", id: "A", type: "Thing", fields: ["Parent": ["Id": "P"], "Name": "old"])
        try seedServerRecord("nested", id: "B", type: "Thing", fields: ["Parent": ["Id": "Q"], "Name": "old"])
        try edit("nested", "A", "localA")
        try edit("nested", "B", "localB")

        try runSyncDown(StubSyncDownTarget(pages: [[["Id": "A", "Parent": ["Id": "P"], "Name": "server", "attributes": ["type": "Thing"]]]], idFieldName: "Parent.Id"), soupName: "nested", mergeMode: .overwrite)

        XCTAssertEqual(name(try record("nested", "A")), "server")
        XCTAssertEqual(try entryLabels(), ["nested/B/UPDATE/PENDING"], "the stale edit of the replaced row is dropped, the other one stays")
    }

    // MARK: AC24 ghosts

    func test_givenDirtyRecordWithEntryAndCleanGhost_whenCleanGhosts_thenOnlyCleanGhostDeleted() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "dirty", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "ghost", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "dirty", "local")
        let target = try XCTUnwrap(TestSyncDownTarget(prefix: "remote", numberOfRecords: 1, numberOfRecordsPerPage: 1, sleepPerFetch: 0))
        let expectation = self.expectation(description: "ghosts cleaned")

        target.cleanGhosts(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, syncId: NSNumber(value: 1), onFail: { _ in XCTFail("clean ghosts failed"); expectation.fulfill() }, onComplete: { _ in expectation.fulfill() })
        wait(for: [expectation], timeout: 30)

        XCTAssertNil(try record(QueueSyncDownTests.accounts, "ghost"))
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "dirty")), "local")
        XCTAssertEqual(try entryLabels(), ["accounts/dirty/UPDATE/PENDING"])
    }

    // MARK: AC25 stale list in a running replay

    func test_givenReplayRunning_whenSyncDownOverwritesLaterRecord_thenReplaySkipsDroppedEntry() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "local1")
        try edit(QueueSyncDownTests.accounts, "a2", "local2")
        // the entry list of the replay is read at the start: a2 is dropped while a1 is being sent
        let target = StubSyncDownTarget()
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectId == "a1" {
                target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: [serverAccount("a2", "server2")], syncId: NSNumber(value: 1))
            }
        }
        let expectation = self.expectation(description: "queue sync finished")
        var finished = false
        let started = try syncManager.syncUp(target: RecordingQueueTarget(), options: SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite), soupName: SyncQueue.soupName, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)

        let sync = try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started).syncId)))
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.label }, ["PATCH Account/a1"], "the dropped entry is skipped: no request for a2")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    // MARK: edit during sync down

    func test_givenRecordEditedBetweenPages_whenSyncDownOverwrite_thenLaterPageOverwritesEditAndDropsEntry() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        let target = StubSyncDownTarget(pages: [[serverAccount("a1", "server1")], [serverAccount("a2", "server2")]])
        // the user edits a2 before the second page is saved
        try edit(QueueSyncDownTests.accounts, "a2", "local2")

        try runSyncDown(target, mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2")
        XCTAssertEqual(try queueEntries().count, 0, "overwrite wins: record and entry are consistent")
    }

    // MARK: edit during a sync down (LEAVE_IF_CHANGED re-checks inside the save transaction)

    func test_givenRecordEditedAfterSnapshotBeforeItsPageSaved_whenSyncDownLeaveIfChanged_thenEditAndEntryKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        StubSyncDownTarget.beforePage = { [self] index in
            // the snapshot of the dirty ids was taken before the first page: the user edits a2 before its page is saved
            if index == 1 { try? edit(QueueSyncDownTests.accounts, "a2", "local2") }
        }

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server1")], [serverAccount("a2", "server2")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server1", "the clean record is saved")
        let a2 = try record(QueueSyncDownTests.accounts, "a2")
        XCTAssertEqual(name(a2), "local2", "the edit made during the sync down is not overwritten")
        XCTAssertFalse(isClean(a2))
        XCTAssertEqual(try entryLabels(), ["accounts/a2/UPDATE/PENDING"], "and its entry is still there to replay")
    }

    func test_givenTargetOverridingOnlyTheOriginalSave_whenSyncDownInEitherMergeMode_thenItsOverrideIsUsed() throws {
        for mode in [SyncMergeMode.overwrite, .leaveIfChanged] {
            LegacySaveSyncDownTarget.saveCalls = 0
            try store.clearSoup(QueueSyncDownTests.accounts)
            try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])

            try runSyncDown(LegacySaveSyncDownTarget(pages: [[serverAccount("a1", "server1"), serverAccount("dropped", "x")]]), mergeMode: mode)

            XCTAssertEqual(LegacySaveSyncDownTarget.saveCalls, 1, "\(mode)")
            XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server1", "\(mode)")
            XCTAssertNil(try record(QueueSyncDownTests.accounts, "dropped"), "the override's routing must apply (\(mode))")
        }
    }

    func test_givenOverrideHandingTheSaveToAnotherThread_whenSyncDownLeaveIfChanged_thenLocalEditKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        StubSyncDownTarget.beforePage = { [self] index in
            if index == 1 { try? edit(QueueSyncDownTests.accounts, "a2", "local2") }
        }

        try runSyncDown(CrossThreadSaveSyncDownTarget(pages: [[serverAccount("a1", "server1")], [serverAccount("a2", "server2")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "local2", "the merge mode must follow the save to the other thread")
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenTargetOverridingGetIdsToSkip_whenSavedWithLeaveIfChanged_thenItsOwnSkipPolicyApplies() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        let target = PolicySkipSyncDownTarget()

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts,
                                               records: [serverAccount("a1", "server1"), serverAccount("a2", "server2")],
                                               syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "old", "the override of getIdsToSkip must still decide")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2")
    }

    func test_givenStoreBackedGetIdsToSkipOverride_whenRecordEditedBeforeItsPageSaved_thenOwnPolicyAndLateEditBothKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a3", type: "Account", fields: ["Name": "old"])
        StubSyncDownTarget.beforePage = { [self] index in
            if index == 1 { try? edit(QueueSyncDownTests.accounts, "a2", "local2") }
        }

        try runSyncDown(StoreBackedSkipSyncDownTarget(pages: [[serverAccount("a1", "server1")], [serverAccount("a2", "server2")], [serverAccount("a3", "server3")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "old", "the override's own policy applies")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "local2", "an edit made after the snapshot is still protected")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a3")), "server3")
    }

    func test_givenRecordEditedAfterSnapshotBeforeItsPageSaved_whenSyncDownOverwrite_thenServerVersionWinsAndEntryDropped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        StubSyncDownTarget.beforePage = { [self] index in
            if index == 1 { try? edit(QueueSyncDownTests.accounts, "a2", "local2") }
        }

        try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server1")], [serverAccount("a2", "server2")]]), mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenChildEditedAfterSnapshotBeforeTreesSaved_whenParentChildrenSyncDownLeaveIfChanged_thenWholeTreeAndEntryKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p2", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c2", type: "Contact", fields: ["Name": "old", "AccountId": "p2"])
        StubParentChildrenSyncDownTarget.beforeServe = { [self] in try? edit(QueueSyncDownTests.contacts, "c1", "localC1") }

        try runSyncDown(try parentChildrenTarget(trees: [tree("p1", ["c1"]), tree("p2", ["c2"])]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "localC1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "old", "the parent of a dirty child is not saved")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p2")), "serverParent")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c2")), "serverChild")
        XCTAssertEqual(try entryLabels(), ["contacts/c1/UPDATE/PENDING"])
    }

    func test_givenParentEditedAfterSnapshotBeforeTreesSaved_whenParentChildrenSyncDownLeaveIfChanged_thenChildrenNotSavedEither() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        StubParentChildrenSyncDownTarget.beforeServe = { [self] in try? edit(QueueSyncDownTests.accounts, "p1", "localP1") }

        try runSyncDown(try parentChildrenTarget(trees: [tree("p1", ["c1"])]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "localP1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "old")
        XCTAssertEqual(try entryLabels(), ["accounts/p1/UPDATE/PENDING"])
    }

    func test_givenRecordEditedAfterSnapshot_whenBriefcaseLeaveIfChangedSavesPage_thenEditAndEntryKept() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c2", type: "Contact", fields: ["Name": "old"])
        let accountInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])
        let contactInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.contacts, sobjectType: "Contact", fieldlist: ["Name"])
        let target = BriefcaseSyncDownTarget(infos: [accountInfo, contactInfo])
        // nothing is dirty when the page is fetched; the user edits c1 (second soup) before the page is saved
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")
        let records: [[String: Any]] = [serverAccount("a1", "serverA1"),
                                        ["Id": "c1", "Name": "serverC1", "attributes": ["type": "Contact"]],
                                        ["Id": "c2", "Name": "serverC2", "attributes": ["type": "Contact"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: records, syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "serverA1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "localC1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c2")), "serverC2")
        XCTAssertEqual(try entryLabels(), ["contacts/c1/UPDATE/PENDING"])
    }

    func test_givenDirtyRowWithIdAndOtherIdField_whenBriefcaseLeaveIfChangedSavesPage_thenRowAndEntryKept() throws {
        // Row Id=A, MyId=B is dirty; the briefcase object is configured with MyId as its id field
        let indices = ["Id", "MyId", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "briefs", withIndices: indices)
        try seedServerRecord("briefs", id: "A", type: "Thing", fields: ["MyId": "B", "Name": "old"])
        try syncManager.updateLocal(soupName: "briefs", id: "A", changes: ["Name": "local"])
        let info = BriefcaseObjectInfo(soupName: "briefs", sobjectType: "Thing", fieldlist: ["Name"], idFieldName: "MyId", modificationDateFieldName: nil)
        let target = BriefcaseSyncDownTarget(infos: [info])
        let records: [[String: Any]] = [["Id": "A", "MyId": "B", "Name": "server", "attributes": ["type": "Thing"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: "briefs", records: records, syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record("briefs", "A")), "local")
        XCTAssertEqual(try entryLabels(), ["briefs/A/UPDATE/PENDING"])
    }

    func test_givenSameKeyInTwoSoups_whenBriefcaseSaveLeaveIfChanged_thenOnlyDirtySoupSkipped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "42", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "42", type: "Contact", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "42", "localA")
        let target = BriefcaseSyncDownTarget(infos: [BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"]),
                                                     BriefcaseObjectInfo(soupName: QueueSyncDownTests.contacts, sobjectType: "Contact", fieldlist: ["Name"])])
        let page: [[String: Any]] = [["Id": "42", "Name": "serverA", "attributes": ["type": "Account"]],
                                     ["Id": "42", "Name": "serverC", "attributes": ["type": "Contact"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: page, syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "42")), "localA")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "42")), "serverC", "the clean contact is not skipped because an account has the same key")
    }

    func test_givenEmptyCustomKey_whenSyncDownOverwrite_thenStaleEntryDropped() throws {
        let indices = ["Id", "MyKey", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "keyed", withIndices: indices)
        try seedServerRecord("keyed", id: "A", type: "Thing", fields: ["MyKey": "", "Name": "old"])
        try edit("keyed", "A", "localA")

        try runSyncDown(StubSyncDownTarget(pages: [[["Id": "A", "MyKey": "", "Name": "server", "attributes": ["type": "Thing"]]]], idFieldName: "MyKey"), soupName: "keyed", mergeMode: .overwrite)

        XCTAssertEqual(name(try record("keyed", "A")), "server")
        XCTAssertEqual(try entryLabels(), [])
    }

    func test_givenIntegerCustomKeyDirty_whenSyncDownLeaveIfChangedWithDecimalKey_thenRowAndEntryKept() throws {
        let indices = [SoupIndex(path: "Id", indexType: kSoupIndexTypeString, columnName: nil), SoupIndex(path: "MyKey", indexType: kSoupIndexTypeInteger, columnName: nil)] +
            [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].map { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "numkeyed", withIndices: indices.compactMap { $0 })
        try seedServerRecord("numkeyed", id: "A", type: "Thing", fields: ["MyKey": 42, "Name": "old"])
        try edit("numkeyed", "A", "localA")
        let page: [[String: Any]] = [["Id": "A", "MyKey": NSNumber(value: 42.0), "Name": "server", "attributes": ["type": "Thing"]]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page], idFieldName: "MyKey"), soupName: "numkeyed", mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record("numkeyed", "A")), "localA")
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenDecimalCustomKeyDirtyIndexedAsInteger_whenSyncDownLeaveIfChangedWithWholeKey_thenRowAndEntryKept() throws {
        let indices = [SoupIndex(path: "Id", indexType: kSoupIndexTypeString, columnName: nil), SoupIndex(path: "MyKey", indexType: kSoupIndexTypeInteger, columnName: nil)] +
            [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].map { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "numkeyed2", withIndices: indices.compactMap { $0 })
        try seedServerRecord("numkeyed2", id: "A", type: "Thing", fields: ["MyKey": NSNumber(value: 42.5), "Name": "old"])
        try edit("numkeyed2", "A", "localA")
        let page: [[String: Any]] = [["Id": "A", "MyKey": NSNumber(value: 42.0), "Name": "server", "attributes": ["type": "Thing"]]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page], idFieldName: "MyKey"), soupName: "numkeyed2", mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record("numkeyed2", "A")), "localA")
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenDirtyChildWithoutCustomKey_whenParentChildrenSyncDownLeaveIfChanged_thenSyncDoesNotFail() throws {
        try registerRecordSoup("kids", idPath: "ExtId", extraPaths: ["AccountId", "Id"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        _ = try syncManager.createLocal(soupName: "kids", record: ["Name": "offline", "AccountId": "p1", "attributes": ["type": "Contact"]])
        let parentInfo = ParentInfo.new(withSObjectType: "Account", soupName: QueueSyncDownTests.accounts)
        let childrenInfo = ChildrenInfo.new(withSObjectType: "Contact", sobjectTypePlural: "Contacts", soupName: "kids", parentIdFieldName: "AccountId", idFieldName: "ExtId", modificationDateFieldName: "LastModifiedDate")
        let real = ParentChildrenSyncDownTarget.newSyncTarget(with: parentInfo, parentFieldlist: ["Name"], parentSoqlFilter: "", childrenInfo: childrenInfo, childrenFieldlist: ["Name"], relationshipType: RelationshipType.relationpshipLookup)
        var dict = try XCTUnwrap(real.asDict() as? [AnyHashable: Any])
        var tree = serverAccount("p2", "serverParent")
        tree["Contacts"] = [["ExtId": "k1", "Name": "serverChild", "attributes": ["type": "Contact"]]]
        dict["trees"] = [tree]

        let sync = try runSyncDown(StubParentChildrenSyncDownTarget(dict: dict), mergeMode: .leaveIfChanged)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p2")), "serverParent")
    }

    func test_givenSubclassOverridingIdsToSkip_whenBriefcaseSaveLeaveIfChanged_thenItsAnswerUsedAsIs() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "7", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "7", "localA")
        let target = EmptySkipBriefcaseSyncDownTarget(infos: [BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])], countIdsPerRetrieve: nil)
        let page: [[String: Any]] = [["Id": "7", "Name": "server", "attributes": ["type": "Account"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: page, syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "7")), "server", "the subclass chose to skip nothing: no check is added on top")
    }

    func test_givenLocalIdInTwoSoupsAndReferenced_whenSyncDownReplacesOneRow_thenReferencesNotRemapped() throws {
        let created = try syncManager.createLocal(soupName: QueueSyncDownTests.accounts, record: ["Name": "local", "attributes": ["type": "Account"]])
        let localId = try XCTUnwrap(created["Id"] as? String)
        let soupEntryId = try XCTUnwrap(try allRecords(QueueSyncDownTests.accounts).first { $0["Id"] as? String == localId }?[SmartStore.soupEntryId] as? NSNumber)
        // an older store: the same local id also names a row of another soup
        try seedServerRecord(QueueSyncDownTests.contacts, id: localId, type: "Contact", fields: ["Name": "same id"])
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncDownTests.custom, recordId: "local_c", sobjectType: "Thing", kind: .create, changes: ["Name": "c", "AccountId": localId])], forSoupNamed: SyncQueue.soupName)
        let page: [[String: Any]] = [["Id": "001S", "Name": "server", "attributes": ["type": "Account"], SmartStore.soupEntryId: soupEntryId]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page]), mergeMode: .overwrite)

        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "local_c" })
        XCTAssertEqual((entry["changes"] as? [String: Any])?["AccountId"] as? String, localId, "which record the reference meant cannot be told")
    }

    func test_givenTwoLocalRowsReplacedAndCreateReferencingBoth_whenSyncDownOverwrite_thenBothFieldsKeepLocalProvenance() throws {
        let one = try XCTUnwrap(try syncManager.createLocal(soupName: QueueSyncDownTests.accounts, record: ["Name": "one", "attributes": ["type": "Account"]])["Id"] as? String)
        let two = try XCTUnwrap(try syncManager.createLocal(soupName: QueueSyncDownTests.accounts, record: ["Name": "two", "attributes": ["type": "Account"]])["Id"] as? String)
        let rows = try allRecords(QueueSyncDownTests.accounts)
        let oneEntryId = try XCTUnwrap(rows.first { $0["Id"] as? String == one }?[SmartStore.soupEntryId] as? NSNumber)
        let twoEntryId = try XCTUnwrap(rows.first { $0["Id"] as? String == two }?[SmartStore.soupEntryId] as? NSNumber)
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncDownTests.custom, recordId: "local_c", sobjectType: "Thing", kind: .create, changes: ["Name": "c", "AccountId": one, "ExtId__c": two])], forSoupNamed: SyncQueue.soupName)
        let page: [[String: Any]] = [
            ["Id": "001A", "Name": "s1", "attributes": ["type": "Account"], SmartStore.soupEntryId: oneEntryId],
            ["Id": "001B", "Name": "s2", "attributes": ["type": "Account"], SmartStore.soupEntryId: twoEntryId]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page]), mergeMode: .overwrite)

        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "local_c" })
        let changes = try XCTUnwrap(entry["changes"] as? [String: Any])
        XCTAssertEqual(changes["AccountId"] as? String, "001A")
        XCTAssertEqual(changes["ExtId__c"] as? String, "001B")
        XCTAssertEqual(Set(entry["localIdFields"] as? [String] ?? []), ["AccountId", "ExtId__c"], "both fields held a local id: the create stays a plain create")
    }

    func test_givenSoupIndexingIdButNotLocalFlag_whenSyncDownLeaveIfChanged_thenDirtyRowAndEntryNotLost() throws {
        let indices = ["Id", "Name"].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "noflag", withIndices: indices)
        _ = try store.upsert(entries: [["Id": "A", "Name": "old", "attributes": ["type": "Thing"]]], forSoupNamed: "noflag")
        try edit("noflag", "A", "localA")
        XCTAssertEqual(try queueEntries().count, 1)
        let page: [[String: Any]] = [["Id": "A", "Name": "server", "attributes": ["type": "Thing"]]]

        let state = try? runSyncDown(StubSyncDownTarget(pages: [page]), soupName: "noflag", mergeMode: .leaveIfChanged)

        XCTAssertEqual(state?.status, .done)
        XCTAssertEqual(name(try record("noflag", "A")), "localA", "the dirty row is kept although the soup does not index the local flag")
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenParentChildrenSubclassOverridingIdsToSkip_whenLeaveIfChangedWithDirtyChild_thenItsAnswerUsedAsIs() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")
        let parentInfo = ParentInfo.new(withSObjectType: "Account", soupName: QueueSyncDownTests.accounts)
        let childrenInfo = ChildrenInfo.new(withSObjectType: "Contact", sobjectTypePlural: "Contacts", soupName: QueueSyncDownTests.contacts, parentIdFieldName: "AccountId")
        let real = ParentChildrenSyncDownTarget.newSyncTarget(with: parentInfo, parentFieldlist: ["Name"], parentSoqlFilter: "", childrenInfo: childrenInfo, childrenFieldlist: ["Name"], relationshipType: RelationshipType.relationpshipLookup)
        var dict = try XCTUnwrap(real.asDict() as? [AnyHashable: Any])
        dict["trees"] = [tree("p1", ["c1"])]

        _ = try runSyncDown(EmptySkipParentChildrenSyncDownTarget(dict: dict), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "serverParent", "the subclass chose to skip nothing: no child-dirty check on top")
    }

    func test_givenSubclassSkippingKeyAlsoDirtyInOtherSoup_whenBriefcaseSaveLeaveIfChanged_thenExplicitSkipHonored() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "42", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "42", type: "Contact", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "42", "localA")
        let target = SkippingKeyBriefcaseSyncDownTarget(infos: [BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"]),
                                                                BriefcaseObjectInfo(soupName: QueueSyncDownTests.contacts, sobjectType: "Contact", fieldlist: ["Name"])], countIdsPerRetrieve: nil)
        let page: [[String: Any]] = [["Id": "42", "Name": "serverC", "attributes": ["type": "Contact"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.contacts, records: page, syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "42")), "old", "the subclass asked to skip that key")
    }

    func test_givenRecordAddressedBySoupEntryIdWithOtherId_whenSyncDownOverwrite_thenEntriesOfReplacedRowDropped() throws {
        let row = try seedServerRecord(QueueSyncDownTests.accounts, id: "001A", type: "Account", fields: ["Name": "a"])
        let soupEntryId = try XCTUnwrap(row[SmartStore.soupEntryId] as? NSNumber)
        try edit(QueueSyncDownTests.accounts, "001A", "local")
        XCTAssertEqual(try queueEntries().count, 1)
        let page: [[String: Any]] = [["Id": "001B", "Name": "server", "attributes": ["type": "Account"], SmartStore.soupEntryId: soupEntryId]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page]), mergeMode: .overwrite)

        XCTAssertNil(try record(QueueSyncDownTests.accounts, "001A"))
        XCTAssertEqual(try queueEntries().count, 0, "the entries of the row that was replaced go with it")
    }

    func test_givenDirtyLocalCreateAddressedBySoupEntryIdWithServerId_whenSyncDownLeaveIfChanged_thenRowAndEntryKept() throws {
        let created = try syncManager.createLocal(soupName: QueueSyncDownTests.accounts, record: ["Name": "local", "attributes": ["type": "Account"]])
        let localId = try XCTUnwrap(created["Id"] as? String)
        let soupEntryId = try XCTUnwrap(try allRecords(QueueSyncDownTests.accounts).first { $0["Id"] as? String == localId }?[SmartStore.soupEntryId] as? NSNumber)
        let page: [[String: Any]] = [["Id": "001S", "Name": "server", "attributes": ["type": "Account"], SmartStore.soupEntryId: soupEntryId]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page]), mergeMode: .leaveIfChanged)

        XCTAssertNotNil(try record(QueueSyncDownTests.accounts, localId), "the dirty local row is left as it is")
        XCTAssertEqual(try queueEntries().count, 1, "its queued create stays")
    }

    func test_givenCreateWithLocalIdInExternalIdField_whenSyncDownReplacesThatLocalRow_thenCreateStaysPlain() throws {
        let indices = ["Id", "MyKey", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: "keyed", withIndices: indices)
        let created = try syncManager.createLocal(soupName: "keyed", record: ["Name": "a", "MyKey": "X", "attributes": ["type": "Thing"]])
        let localId = try XCTUnwrap(created["Id"] as? String)
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncDownTests.contacts, recordId: "local_c", sobjectType: "Contact", kind: .create, changes: ["Name": "c", "ExtId__c": localId])], forSoupNamed: SyncQueue.soupName)

        try runSyncDown(StubSyncDownTarget(pages: [[["Id": "001X", "MyKey": "X", "Name": "server", "attributes": ["type": "Thing"]]]], idFieldName: "MyKey"), soupName: "keyed", mergeMode: .overwrite)

        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual((entry["changes"] as? [String: Any])?["ExtId__c"] as? String, "001X")
        XCTAssertEqual(entry["localIdFields"] as? [String], ["ExtId__c"], "the field that held the replaced local id is recorded")
    }

    func test_givenBriefcaseSubclassSkippingExtraId_whenSaveLeaveIfChanged_thenExtraIdSkippedToo() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        let target = SkippingBriefcaseSyncDownTarget(infos: [BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])], countIdsPerRetrieve: nil)

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: [serverAccount("a1", "server1"), serverAccount("a2", "server2")], syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server1")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "old")
    }

    func test_givenFailureOnAChild_whenParentChildrenSyncDownOverwrite_thenParentRolledBackToo() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try edit(QueueSyncDownTests.accounts, "p1", "localP1")
        // a second row with the same Id makes the upsert of the child fail (ambiguous match)
        _ = try store.upsert(entries: [["Id": "c1", "Name": "dup"]], forSoupNamed: QueueSyncDownTests.contacts)
        let expectation = self.expectation(description: "sync down finished")
        var finished = false
        let started = try syncManager.syncDown(target: try parentChildrenTarget(trees: [tree("p1", ["c1"])]), options: SyncOptions.newSyncOptions(forSyncDown: .overwrite), soupName: QueueSyncDownTests.accounts, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)

        let sync = try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started).syncId)))
        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "localP1", "the parent is saved with its children or not at all")
        XCTAssertEqual(try entryLabels(), ["accounts/p1/UPDATE/PENDING"])
    }

    // MARK: save and drop are atomic

    func test_givenSaveFails_whenSyncDownOverwrite_thenSyncFailsAndEntriesAndRecordsUntouched() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "local1")
        try edit(QueueSyncDownTests.accounts, "a2", "local2")
        // a second row with the same Id makes the upsert of a1 fail (ambiguous match): the whole transaction rolls back
        _ = try store.upsert(entries: [["Id": "a1", "Name": "dup"]], forSoupNamed: QueueSyncDownTests.accounts)
        let expectation = self.expectation(description: "sync down finished")
        var finished = false
        let started = try syncManager.syncDown(target: StubSyncDownTarget(pages: [[serverAccount("a2", "server2"), serverAccount("a1", "server1")]]), options: SyncOptions.newSyncOptions(forSyncDown: .overwrite), soupName: QueueSyncDownTests.accounts, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)

        let sync = try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started).syncId)))
        XCTAssertEqual(sync.status, .failed, "a save that failed must not be reported as synced")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "local2", "nothing of the page was saved")
        XCTAssertEqual(try entryLabels(), ["accounts/a1/UPDATE/PENDING", "accounts/a2/UPDATE/PENDING"], "no entry dropped without its save")
    }
}
