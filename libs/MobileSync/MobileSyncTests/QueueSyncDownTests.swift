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
    /// The time stamp that the last fetch started from
    static var lastStartTimeStamp: Int64?
    /// A server that sends records at or before the time stamp too (e.g. a window or a boundary that includes them)
    var ignoresCutoff = false

    override init() {
        super.init()
        queryType = .custom
    }

    // The sync rebuilds its target from the dictionary: the pages travel in it.
    override init(dict: [AnyHashable: Any]) {
        super.init(dict: dict)
        queryType = .custom
        pages = (dict["pages"] as? [[[String: Any]]]) ?? []
        ignoresCutoff = (dict["ignoresCutoff"] as? Bool) ?? false
    }

    override func asDict() -> NSMutableDictionary {
        let dict: NSMutableDictionary = super.asDict()
        dict["pages"] = pages
        dict["ignoresCutoff"] = ignoresCutoff
        return dict
    }

    convenience init(pages: [[[String: Any]]], idFieldName: String? = nil) {
        self.init()
        self.pages = pages
        if let idFieldName = idFieldName { self.idFieldName = idFieldName }
    }

    /// The pages of the current fetch: the server only sends the records newer than the time stamp of a re-sync (records without a date are always sent).
    private var servedPages: [[[String: Any]]] = []

    override func startFetch(syncManager: SyncManager, maxTimeStamp: Int64, onFail: @escaping SyncDownErrorBlock, onComplete: @escaping SyncDownCompletionBlock) {
        position = 0
        StubSyncDownTarget.lastStartTimeStamp = maxTimeStamp
        servedPages = pages.map { page in page.filter { record in
            guard !ignoresCutoff, maxTimeStamp > 0, let date = record["LastModifiedDate"] as? String else { return true }
            return ObjectUtils.getMillisFromIsoString(date) > maxTimeStamp
        } }.filter { !$0.isEmpty }
        totalSize = UInt(servedPages.reduce(0) { $0 + $1.count })
        serveNextPage(onComplete)
    }

    override func continueFetch(syncManager: SyncManager, onFail: @escaping SyncDownErrorBlock, onComplete: SyncDownCompletionBlock? = nil) {
        serveNextPage(onComplete)
    }

    private func serveNextPage(_ onComplete: SyncDownCompletionBlock?) {
        guard position < servedPages.count else { onComplete?(nil); return }
        StubSyncDownTarget.beforePage?(position)
        let page = servedPages[position]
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

/// A target that overrides getIdsToSkip and counts its calls (and the soup names it is called with)
final class CountingSkipSyncDownTarget: StubSyncDownTarget {
    static var calls: [String] = []
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        CountingSkipSyncDownTarget.calls.append(soupName)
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

final class KeySkipBriefcaseSyncDownTarget: BriefcaseSyncDownTarget {
    override init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) { super.init(infos: infos, countIdsPerRetrieve: countIdsPerRetrieve) }
    required convenience init(dict: [AnyHashable: Any]) { self.init(infos: [], countIdsPerRetrieve: nil) }
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet { return NSOrderedSet(array: ["K"]) }
}

final class EmptySkipBriefcaseSyncDownTarget: BriefcaseSyncDownTarget {
    override init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) { super.init(infos: infos, countIdsPerRetrieve: countIdsPerRetrieve) }
    required convenience init(dict: [AnyHashable: Any]) { self.init(infos: [], countIdsPerRetrieve: nil) }
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet { return NSOrderedSet() }
}

/// The hook answers "ABC" and the app's save normalizes the incoming Id to "ABC" before calling super.
final class NormalizingSkipSyncDownTarget: StubSyncDownTarget {
    override func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        return NSOrderedSet(object: "ABC")
    }
    override func cleanAndSaveRecordsToLocalStore(syncManager: SyncManager, soupName: String, records: [Any], syncId: NSNumber) {
        let normalized = (records as? [[String: Any]] ?? []).map { record -> [String: Any] in
            var copy = record
            if let id = record["Id"] as? String { copy["Id"] = id.uppercased() }
            return copy
        }
        super.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: soupName, records: normalized, syncId: syncId)
    }
}

/// A legacy saver: overrides the 4-argument save and writes the records to the store itself (no call to super).
final class DirectSaveSyncDownTarget: StubSyncDownTarget {
    override func cleanAndSaveRecordsToLocalStore(syncManager: SyncManager, soupName: String, records: [Any], syncId: NSNumber) {
        let rows = (records as? [[String: Any]] ?? []).map { record -> [String: Any] in
            var row = record
            row[kSyncTargetLocal] = false
            return row
        }
        _ = try? syncManager.store.upsert(entries: rows, forSoupNamed: soupName, withExternalIdPath: "Id")
    }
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

/// A refresh target that serves canned records (no network).
final class StubRefreshSyncDownTarget: RefreshSyncDownTarget {
    var records: [[String: Any]] = []
    private var served = false

    override init(dict: [AnyHashable: Any]) {
        super.init(dict: dict)
        records = (dict["records"] as? [[String: Any]]) ?? []
    }

    override func asDict() -> NSMutableDictionary {
        let dict: NSMutableDictionary = super.asDict()
        dict["records"] = records
        return dict
    }

    override func startFetch(syncManager: SyncManager, maxTimeStamp: Int64, onFail: @escaping SyncDownErrorBlock, onComplete: @escaping SyncDownCompletionBlock) {
        served = false
        totalSize = UInt(records.count)
        served = true
        onComplete(records)
    }

    override func continueFetch(syncManager: SyncManager, onFail: @escaping SyncDownErrorBlock, onComplete: SyncDownCompletionBlock? = nil) {
        onComplete?(nil)
    }
}

/// A briefcase target that serves canned records (no network); its modification date field is its own.
final class StubBriefcaseSyncDownTarget: BriefcaseSyncDownTarget {
    var records: [[String: Any]] = []

    override init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) { super.init(infos: infos, countIdsPerRetrieve: countIdsPerRetrieve) }

    required convenience init(dict: [AnyHashable: Any]) {
        var infos: [BriefcaseObjectInfo] = []
        if let encoded = dict["infos"], let json = try? JSONSerialization.data(withJSONObject: encoded) {
            infos = (try? JSONDecoder().decode([BriefcaseObjectInfo].self, from: json)) ?? []
        }
        self.init(infos: infos, countIdsPerRetrieve: nil)
        records = (dict["records"] as? [[String: Any]]) ?? []
        modificationDateFieldName = "SystemModstamp"
    }

    override func asDict() -> NSMutableDictionary {
        let dict = super.asDict()
        dict["records"] = records
        return dict
    }

    override func startFetch(syncManager: SyncManager, maxTimeStamp: Int64, onFail: @escaping SyncDownErrorBlock, onComplete: @escaping SyncDownCompletionBlock) {
        totalSize = UInt(records.count)
        onComplete(records)
    }

    override func continueFetch(syncManager: SyncManager, onFail: @escaping SyncDownErrorBlock, onComplete: SyncDownCompletionBlock? = nil) {
        onComplete?(nil)
    }
}

/// Parent-children sync down target that serves canned record trees (no network).
class StubParentChildrenSyncDownTarget: ParentChildrenSyncDownTarget {
    var trees: [[String: Any]] = []
    private var served = false
    private var servedTrees: [[String: Any]] = []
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
        // as the server does: a tree is sent if its parent and its children are newer than the time stamp of a re-sync (undated ones always are)
        let childrenField = "Contacts"
        servedTrees = trees.filter { tree in
            guard maxTimeStamp > 0 else { return true }
            let children = (tree[childrenField] as? [[String: Any]]) ?? []
            return ([(tree, "LastModifiedDate")] + children.map { ($0, "LastModifiedDate") }).allSatisfy { record, field in
                guard let date = record[field] as? String else { return true }
                return ObjectUtils.getMillisFromIsoString(date) > maxTimeStamp
            }
        }
        totalSize = UInt(servedTrees.count)
        serve(onComplete)
    }

    override func continueFetch(syncManager: SyncManager, onFail: @escaping SyncDownErrorBlock, onComplete: SyncDownCompletionBlock? = nil) {
        serve(onComplete)
    }

    private func serve(_ onComplete: SyncDownCompletionBlock?) {
        if served { onComplete?(nil); return }
        served = true
        StubParentChildrenSyncDownTarget.beforeServe?()
        onComplete?(servedTrees)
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
    private func runSyncDown(_ target: SyncDownTarget, soupName: String = QueueSyncDownTests.accounts, mergeMode: SyncMergeMode, expectedStatus: SyncStatus = .done, file: StaticString = #filePath, line: UInt = #line) throws -> SyncState {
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
        XCTAssertEqual(sync.status, expectedStatus, file: file, line: line)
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

    private func seedKeyedClash() throws -> [String: Any] {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "A", type: "Custom__c", fields: ["Name": "a", "ExtId": "eA"])
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "old", "ExtId": "eB"])
        try edit(c, "B", "localB")
        let carried = try XCTUnwrap(try record(c, "A", idField: "Id"))
        return ["Id": "B", "ExtId": "eNew", "Name": "server", "attributes": ["type": "Custom__c"], SmartStore.soupEntryId: carried[SmartStore.soupEntryId] as Any]
    }

    private func seedKeyedHolder() throws -> [String: Any] {
        let c = QueueSyncDownTests.custom2
        _ = try seedServerRecord(c, id: "B", type: "Custom__c", fields: ["Name": "old", "ExtId": "eOld"])
        try edit(c, "B", "localB")
        return ["Id": "B", "ExtId": "eNew", "Name": "server", "attributes": ["type": "Custom__c"]]
    }

    // MARK: round 21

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

    func test_givenStoreBackedGetIdsToSkipOverride_whenRecordEditedBeforeItsPageSaved_thenOwnPolicyAppliedAndLateEditOverwritten() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a2", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a3", type: "Account", fields: ["Name": "old"])
        StubSyncDownTarget.beforePage = { [self] index in
            if index == 1 { try? edit(QueueSyncDownTests.accounts, "a2", "local2") }
        }

        try runSyncDown(StoreBackedSkipSyncDownTarget(pages: [[serverAccount("a1", "server1")], [serverAccount("a2", "server2")], [serverAccount("a3", "server3")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "old", "the override's own policy applies")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2", "the hook is read once: an edit made after it is not protected, as before")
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

    func test_givenOneLocalIdUnambiguousAndOneInTwoSoups_whenSyncDownReplacesBothRows_thenOnlyUnambiguousReferenceRewritten() throws {
        let one = try XCTUnwrap(try syncManager.createLocal(soupName: QueueSyncDownTests.accounts, record: ["Name": "one", "attributes": ["type": "Account"]])["Id"] as? String)
        let two = try XCTUnwrap(try syncManager.createLocal(soupName: QueueSyncDownTests.accounts, record: ["Name": "two", "attributes": ["type": "Account"]])["Id"] as? String)
        let rows = try allRecords(QueueSyncDownTests.accounts)
        let oneEntryId = try XCTUnwrap(rows.first { $0["Id"] as? String == one }?[SmartStore.soupEntryId] as? NSNumber)
        let twoEntryId = try XCTUnwrap(rows.first { $0["Id"] as? String == two }?[SmartStore.soupEntryId] as? NSNumber)
        // an older store: the second local id also names a row of another soup
        try seedServerRecord(QueueSyncDownTests.contacts, id: two, type: "Contact", fields: ["Name": "same id"])
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncDownTests.custom, recordId: "local_c", sobjectType: "Thing", kind: .create, changes: ["Name": "c", "AccountId": one, "ExtId__c": two])], forSoupNamed: SyncQueue.soupName)
        let page: [[String: Any]] = [
            ["Id": "001A", "Name": "s1", "attributes": ["type": "Account"], SmartStore.soupEntryId: oneEntryId],
            ["Id": "001B", "Name": "s2", "attributes": ["type": "Account"], SmartStore.soupEntryId: twoEntryId]]

        _ = try runSyncDown(StubSyncDownTarget(pages: [page]), mergeMode: .overwrite)

        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "local_c" })
        let changes = try XCTUnwrap(entry["changes"] as? [String: Any])
        XCTAssertEqual(changes["AccountId"] as? String, "001A")
        XCTAssertEqual(changes["ExtId__c"] as? String, two, "which record the reference meant cannot be told")
        XCTAssertEqual(Set(entry["localIdFields"] as? [String] ?? []), ["AccountId"], "only the rewritten field has local provenance")
    }

    func test_givenLocalCreateWithObjectKey_whenBriefcaseSavesServerRecordWithSameKey_thenCreateDroppedAndReferencesRemapped() throws {
        try registerRecordSoup("briefM", idPath: "Match__c", extraPaths: ["Id"])
        let created = try syncManager.createLocal(soupName: "briefM", record: ["Name": "offline", "Match__c": "K", "attributes": ["type": "Account"]])
        let localId = try XCTUnwrap(created["Id"] as? String)
        _ = try store.upsert(entries: [SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncDownTests.custom, recordId: "local_c", sobjectType: "Thing", kind: .create, changes: ["Name": "c", "AccountId": localId])], forSoupNamed: SyncQueue.soupName)
        let info = BriefcaseObjectInfo(soupName: "briefM", sobjectType: "Account", fieldlist: ["Name"], idFieldName: "Match__c", modificationDateFieldName: nil)
        let target = BriefcaseSyncDownTarget(infos: [info])
        let records: [[String: Any]] = [["Id": "001S", "Match__c": "K", "Name": "server", "attributes": ["type": "Account"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: "briefM", records: records, syncId: NSNumber(value: 1), mergeMode: .overwrite)

        let rows = try allRecords("briefM")
        XCTAssertEqual(rows.compactMap { $0["Id"] as? String }, ["001S"], "the server record replaced the local row")
        XCTAssertEqual(try entryLabels(), ["customs/local_c/CREATE/PENDING"], "the create of the local row is dropped")
        XCTAssertEqual((try queueEntries().first?["changes"] as? [String: Any])?["AccountId"] as? String, "001S")
        XCTAssertEqual(target.idFieldName, "Id", "the target-wide key is restored")
    }

    func test_givenBriefcaseOverrideSkippingObjectKey_whenLeaveIfChangedSavesRecordWithOtherId_thenOverrideAppliedOnTargetKeyOnly() throws {
        try registerRecordSoup("briefM", idPath: "Match__c", extraPaths: ["Id"])
        let info = BriefcaseObjectInfo(soupName: "briefM", sobjectType: "Account", fieldlist: ["Name"], idFieldName: "Match__c", modificationDateFieldName: nil)
        let target = KeySkipBriefcaseSyncDownTarget(infos: [info], countIdsPerRetrieve: nil)
        let records: [[String: Any]] = [["Id": "001S", "Match__c": "K", "Name": "server", "attributes": ["type": "Account"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: "briefM", records: records, syncId: NSNumber(value: 1), mergeMode: .leaveIfChanged)

        XCTAssertEqual(try allRecords("briefM").compactMap { $0["Id"] as? String }, ["001S"], "the hook is applied on the target-wide key, as before: Id 001S is not skipped")
    }

    func test_givenSoupSharedByObjectsOfDifferentKeys_whenBriefcaseSavesMixedPage_thenEachRecordSavedByItsOwnKey() throws {
        try registerRecordSoup("briefM", idPath: "Match__c", extraPaths: ["Id"])
        let created = try syncManager.createLocal(soupName: "briefM", record: ["Name": "offline", "Match__c": "K2", "attributes": ["type": "Contact"]])
        let localId = try XCTUnwrap(created["Id"] as? String)
        let accountInfo = BriefcaseObjectInfo(soupName: "briefM", sobjectType: "Account", fieldlist: ["Name"])
        let contactInfo = BriefcaseObjectInfo(soupName: "briefM", sobjectType: "Contact", fieldlist: ["Name"], idFieldName: "Match__c", modificationDateFieldName: nil)
        let target = BriefcaseSyncDownTarget(infos: [accountInfo, contactInfo])
        let records: [[String: Any]] = [["Id": "001A", "Name": "acc", "attributes": ["type": "Account"]],
                                        ["Id": "003C", "Match__c": "K2", "Name": "con", "attributes": ["type": "Contact"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: "briefM", records: records, syncId: NSNumber(value: 1), mergeMode: .overwrite)

        XCTAssertEqual(try allRecords("briefM").compactMap { $0["Id"] as? String }.sorted(), ["001A", "003C"], "the contact replaced the local row \(localId)")
        XCTAssertEqual(try queueEntries().count, 0, "the create of the local row is dropped")
    }

    func test_givenBriefcasePageWithSecondSoupFailing_whenOverwriteSaves_thenFirstSoupAndItsEntryDropRolledBack() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "localA1")
        let accountInfo = BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])
        let contactInfo = BriefcaseObjectInfo(soupName: "noSuchSoup", sobjectType: "Contact", fieldlist: ["Name"])
        let target = BriefcaseSyncDownTarget(infos: [accountInfo, contactInfo])
        let records: [[String: Any]] = [serverAccount("a1", "serverA1"), ["Id": "c1", "Name": "serverC1", "attributes": ["type": "Contact"]]]

        target.cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: records, syncId: NSNumber(value: 1), mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "localA1", "the page is saved in one transaction")
        XCTAssertEqual(try entryLabels(), ["accounts/a1/UPDATE/PENDING"])
    }

    func test_givenOverrideAndSaveNormalizingTheKey_whenSyncDownLeaveIfChanged_thenAnswerAppliedOnceOnIncomingKey() throws {
        _ = try runSyncDown(NormalizingSkipSyncDownTarget(pages: [[serverAccount("abc", "s1")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "ABC")), "s1", "the filter compared \"abc\" once: the normalized row is saved")
    }

    func test_givenRowDirtyWhenSyncStartedButCleanWhenPageDelivered_whenSyncDownLeaveIfChanged_thenServerVersionSaved() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "local1")
        StubSyncDownTarget.beforePage = { [self] _ in
            // the queue replay finished meanwhile: the row is clean
            guard var row = try? record(QueueSyncDownTests.accounts, "a1") else { return }
            for flag in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] { row[flag] = false }
            _ = try? store.upsert(entries: [row], forSoupNamed: QueueSyncDownTests.accounts, withExternalIdPath: SmartStore.soupEntryId)
        }

        _ = try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server1")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server1")
    }

    func test_givenLegacySaverWritingDirectly_whenSyncDownLeaveIfChangedOfDirtyRow_thenRowRemovedFromPageBeforeSaver() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "a1", "local1")

        _ = try runSyncDown(DirectSaveSyncDownTarget(pages: [[serverAccount("a1", "server1"), serverAccount("a2", "server2")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "local1", "the dirty row never reaches the saver, which would overwrite it")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server2")
    }

    func test_givenTargetOverridingIdsToSkip_whenSyncDownLeaveIfChangedOfTwoPages_thenHookCalledOnceWithSyncSoup() throws {
        CountingSkipSyncDownTarget.calls = []
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        let pages = [[serverAccount("a1", "s1")], [serverAccount("a2", "s2")]]

        _ = try runSyncDown(CountingSkipSyncDownTarget(pages: pages), mergeMode: .leaveIfChanged)

        XCTAssertEqual(CountingSkipSyncDownTarget.calls, [QueueSyncDownTests.accounts])
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "old")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "s2")
    }

    func test_givenNoQueueSoup_whenSyncDownOverwriteAddressesRowWithIdByEntryId_thenRowSaved() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "old"])
        let entryId = try XCTUnwrap(try allRecords(QueueSyncDownTests.accounts).first?[SmartStore.soupEntryId] as? NSNumber)
        store.removeSoup(SyncQueue.soupName)
        let page: [[String: Any]] = [["Id": "a1", "Name": "server", "attributes": ["type": "Account"], SmartStore.soupEntryId: entryId]]

        StubSyncDownTarget(pages: [page]).cleanAndSaveRecordsToLocalStore(syncManager: syncManager, soupName: QueueSyncDownTests.accounts, records: page, syncId: NSNumber(value: 1), mergeMode: .overwrite)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server")
    }

    func test_givenDirtyFlagStoredAsStringTrue_whenSyncDownLeaveIfChanged_thenRowSkipped() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "a1", type: "Account", fields: ["Name": "local"])
        let entryId = try XCTUnwrap(try allRecords(QueueSyncDownTests.accounts).first?[SmartStore.soupEntryId] as? NSNumber)
        _ = try store.upsert(entries: [["Id": "a1", "Name": "local", "attributes": ["type": "Account"], kSyncTargetLocal: "true", SmartStore.soupEntryId: entryId]], forSoupNamed: QueueSyncDownTests.accounts, withExternalIdPath: SmartStore.soupEntryId)

        _ = try runSyncDown(StubSyncDownTarget(pages: [[serverAccount("a1", "server")]]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "local", "a flag written as the string true is dirty")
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

    // MARK: sync down time stamp hold-back

    private static let base: Int64 = 1_700_000_000_000

    private func iso(_ offset: Int64) -> String {
        return ObjectUtils.getIsoString(fromMillis: QueueSyncDownTests.base + offset) ?? ""
    }

    /// An account as the server sends it, `offset` ms after the base time.
    private func dated(_ id: String, _ offset: Int64, _ name: String = "server", field: String = "LastModifiedDate") -> [String: Any] {
        return ["Id": id, "Name": name, field: iso(offset), "attributes": ["type": "Account"]]
    }

    private func seedAccounts(_ ids: [String], dirty: [String] = []) throws {
        for id in ids { try seedServerRecord(QueueSyncDownTests.accounts, id: id, type: "Account", fields: ["Name": "old"]) }
        for id in dirty { try edit(QueueSyncDownTests.accounts, id, "local") }
    }

    /// What the queue does once an entry is pushed: the row is clean again.
    private func makeClean(_ soupName: String, _ id: String) throws {
        var row = try XCTUnwrap(try record(soupName, id))
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] { row[name] = false }
        _ = try store.upsert(entries: [row], forSoupNamed: soupName)
    }

    /// The offset of the time stamp stored in the sync state
    private func stamp(_ sync: SyncState) -> Int64 {
        return sync.maxTimeStamp < 0 ? sync.maxTimeStamp : sync.maxTimeStamp - QueueSyncDownTests.base
    }

    private func persistedStamp() throws -> Int64? {
        let row = try allRecords(kSFSyncStateSyncsSoupName).first
        return (row?[kSFSyncStateMaxTimeStamp] as? NSNumber).map { stampValue($0.int64Value) }
    }

    private func stampValue(_ raw: Int64) -> Int64 { return raw < 0 ? raw : raw - QueueSyncDownTests.base }

    @discardableResult
    private func reSyncDown(_ sync: SyncState) throws -> SyncState {
        let expectation = self.expectation(description: "resync finished")
        var finished = false
        let started = try syncManager.reSync(id: NSNumber(value: sync.syncId)) { state in
            if (state.status == .done || state.status == .failed || state.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)
        let state = try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started).syncId)))
        XCTAssertEqual(state.status, .done)
        return state
    }

    func test_givenOneDirtyRecordOfThePage_whenLeaveIfChangedSyncDown_thenTimeStampHeldBelowItAndNextRunAfterCleaningFetchesIt() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000), dated("a3", 3000)]])

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(stamp(sync), 1999)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "server")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "local")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a3")), "server")

        try makeClean(QueueSyncDownTests.accounts, "a2")
        let second = try reSyncDown(sync)

        XCTAssertEqual(StubSyncDownTarget.lastStartTimeStamp, QueueSyncDownTests.base + 1999, "the re-sync starts from the held time stamp")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server")
        XCTAssertEqual(stamp(second), 3000)
    }

    func test_givenNothingSkipped_whenSyncDown_thenTimeStampIsTheMaxOfTheRecords() throws {
        try seedAccounts(["a1", "a2", "a3"])
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000), dated("a3", 3000)]])
        XCTAssertEqual(stamp(try runSyncDown(target, mergeMode: .leaveIfChanged)), 3000)
    }

    func test_givenDirtyRecord_whenOverwriteSyncDown_thenTimeStampIsTheMaxOfTheRecords() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000), dated("a3", 3000)]])

        let sync = try runSyncDown(target, mergeMode: .overwrite)

        XCTAssertEqual(stamp(sync), 3000)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "server")
    }

    func test_givenSkipOnFirstPageOfSortedSync_whenLaterPagesAreSaved_thenHeldTimeStampPersistsOnEachPage() throws {
        try seedAccounts(["a1", "a2", "a3", "a4"], dirty: ["a2"])
        var seen: [Int64?] = []
        StubSyncDownTarget.beforePage = { [unowned self] page in if page > 0 { seen.append(try? self.persistedStamp()) } }
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000)], [dated("a3", 3000), dated("a4", 4000)]])

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(seen, [1999], "held right after the page that skipped")
        XCTAssertEqual(stamp(sync), 1999)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a4")), "server")
    }

    func test_givenSortedSyncAdvancedToTBySecondPage_whenSecondPageSkipsRecordStampedT_thenTimeStampLowersToTMinusOne() throws {
        try seedAccounts(["a1", "a2", "a3", "a4"], dirty: ["a3"])
        var seen: [Int64?] = []
        StubSyncDownTarget.beforePage = { [unowned self] page in if page > 0 { seen.append(try? self.persistedStamp()) } }
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000)], [dated("a3", 2000), dated("a4", 3000)]])

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(seen, [2000], "page 1 advanced the time stamp to T")
        XCTAssertEqual(stamp(sync), 1999, "page 2 skipped a record stamped T")
    }

    func test_givenUnsortedSyncWithSkip_whenRunEnds_thenTimeStampCappedAtTheEnd() throws {
        try seedAccounts(["a1", "a2", "a3", "a4"], dirty: ["a3"])
        var seen: [Int64?] = []
        StubSyncDownTarget.beforePage = { [unowned self] page in if page > 0 { seen.append(try? self.persistedStamp()) } }
        let target = StubSyncDownTarget(pages: [[dated("a4", 4000), dated("a1", 1000)], [dated("a3", 3000), dated("a2", 2000)]])

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(seen, [-1], "an unsorted sync keeps no time stamp before the end")
        XCTAssertEqual(stamp(sync), 2999)
    }

    func test_givenRecordRemovedByTheEarlyFilterOfAnOverriddenSkipHook_whenSyncDown_thenItHoldsTheTimeStamp() throws {
        try seedAccounts(["a1", "a2", "a3"])
        // PolicySkipSyncDownTarget never overwrites "a1"
        let target = PolicySkipSyncDownTarget(pages: [[dated("a2", 1000), dated("a1", 2000), dated("a3", 3000)]])

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(stamp(sync), 1999)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "old")
    }

    func test_givenSkippedRecordWithoutDate_whenSyncDown_thenTimeStampStaysWhereTheRunStarted() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let undated: [String: Any] = ["Id": "a2", "Name": "server", "attributes": ["type": "Account"]]
        let target = StubSyncDownTarget(pages: [[dated("a1", 1000), undated, dated("a3", 3000)]])

        let first = try runSyncDown(target, mergeMode: .leaveIfChanged)
        XCTAssertEqual(first.maxTimeStamp, -1, "first run: stays at its start")

        let second = try reSyncDown(first)
        XCTAssertEqual(second.maxTimeStamp, -1)
    }

    func test_givenHeldRunFollowedByRunSkippingRecordAtOrBeforeRunStart_thenTimeStampNeverGoesBelowRunStart() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000), dated("a3", 3000)]])
        target.ignoresCutoff = true
        let first = try runSyncDown(target, mergeMode: .leaveIfChanged)
        XCTAssertEqual(stamp(first), 1999)
        // the re-sync also receives a1 (stamped before the run start), which is now dirty: it is skipped
        try edit(QueueSyncDownTests.accounts, "a1", "local1")

        let second = try reSyncDown(first)

        XCTAssertEqual(StubSyncDownTarget.lastStartTimeStamp, QueueSyncDownTests.base + 1999)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a1")), "local1")
        XCTAssertEqual(stamp(second), 1999, "a1 would hold the time stamp at 999: the run start is the floor, and nothing is carried between runs")

        try makeClean(QueueSyncDownTests.accounts, "a1")
        try makeClean(QueueSyncDownTests.accounts, "a2")
        XCTAssertEqual(stamp(try reSyncDown(second)), 3000)
    }

    func test_givenSortedRunStoppedAfterHeldPage_whenReSync_thenItStartsFromTheHeldTimeStampMinusOneMs() throws {
        try seedAccounts(["a1", "a2", "a3", "a4"], dirty: ["a2"])
        StubSyncDownTarget.beforePage = { [unowned self] page in if page == 1 { self.syncManager.stop() } }
        let target = TimedStubSyncDownTarget(pages: [[dated("a1", 1000), dated("a2", 2000)], [dated("a3", 3000), dated("a4", 4000)]])

        let stopped = try runSyncDown(target, mergeMode: .leaveIfChanged, expectedStatus: .stopped)

        XCTAssertEqual(stamp(stopped), 1999, "page 1 was saved and held")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a3")), "old", "page 2 was not saved")
        StubSyncDownTarget.beforePage = nil
        try syncManager.restart(restartStoppedSyncs: false) { _ in }

        let second = try reSyncDown(stopped)

        XCTAssertEqual(StubSyncDownTarget.lastStartTimeStamp, QueueSyncDownTests.base + 1998)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a4")), "server")
        XCTAssertEqual(stamp(second), 1999, "a2 is still dirty")
    }

    func test_givenParentWithRecentChildrenDirty_whenParentChildrenSyncDown_thenTimeStampHeldByTheEarliestOfTheTree() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "p1", "localP1")
        var treeValue = tree("p1", ["c1", "c2"])
        treeValue["LastModifiedDate"] = iso(100)
        var children = try XCTUnwrap(treeValue["Contacts"] as? [[String: Any]])
        children[0]["LastModifiedDate"] = iso(120)
        children[1]["LastModifiedDate"] = iso(200)
        treeValue["Contacts"] = children

        let sync = try runSyncDown(try parentChildrenTarget(trees: [treeValue]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(stamp(sync), 99)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "localP1")

        try makeClean(QueueSyncDownTests.accounts, "p1")
        let second = try reSyncDown(sync)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "serverParent", "the whole tree is fetched once the parent is clean")
        XCTAssertNotNil(try record(QueueSyncDownTests.contacts, "c2"))
        XCTAssertEqual(stamp(second), 200)
    }

    func test_givenDirtyChildOfCleanParentAndSecondCleanTree_whenParentChildrenSyncDown_thenFirstTreeHoldsTimeStampAndSecondIsSaved() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try seedServerRecord(QueueSyncDownTests.contacts, id: "c1", type: "Contact", fields: ["Name": "old", "AccountId": "p1"])
        try edit(QueueSyncDownTests.contacts, "c1", "localC1")
        func datedTree(_ id: String, _ parentOffset: Int64, _ children: [(String, Int64)]) -> [String: Any] {
            var value = tree(id, children.map { $0.0 })
            value["LastModifiedDate"] = iso(parentOffset)
            value["Contacts"] = children.map { ["Id": $0.0, "Name": "serverChild", "LastModifiedDate": iso($0.1), "attributes": ["type": "Contact"]] as [String: Any] }
            return value
        }
        let trees = [datedTree("p1", 100, [("c1", 150)]), datedTree("p2", 300, [("c2", 310)])]

        let sync = try runSyncDown(try parentChildrenTarget(trees: trees), mergeMode: .leaveIfChanged)

        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "localC1", "the dirty child is kept")
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p2")), "serverParent", "the second tree is saved normally")
        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c2")), "serverChild")
        XCTAssertEqual(stamp(sync), 99, "held by the earliest member of the skipped tree")

        try makeClean(QueueSyncDownTests.contacts, "c1")
        let second = try reSyncDown(sync)

        XCTAssertEqual(name(try record(QueueSyncDownTests.contacts, "c1")), "serverChild")
        XCTAssertEqual(stamp(second), 310)
    }

    func test_givenDirtyParentWithChildOlderThanParent_whenParentChildrenSyncDown_thenCheckpointUsesTheChildDateAndNextRunSavesTheTree() throws {
        try seedServerRecord(QueueSyncDownTests.accounts, id: "p1", type: "Account", fields: ["Name": "old"])
        try edit(QueueSyncDownTests.accounts, "p1", "localP1")
        var treeValue = tree("p1", ["c1", "c2"])
        treeValue["LastModifiedDate"] = iso(500)
        treeValue["Contacts"] = [["Id": "c1", "Name": "serverChild", "LastModifiedDate": iso(300), "attributes": ["type": "Contact"]] as [String: Any],
                                 ["Id": "c2", "Name": "serverChild", "LastModifiedDate": iso(600), "attributes": ["type": "Contact"]] as [String: Any]]

        let sync = try runSyncDown(try parentChildrenTarget(trees: [treeValue]), mergeMode: .leaveIfChanged)

        XCTAssertEqual(stamp(sync), 299, "the oldest child, not the parent (499), holds the checkpoint")
        try makeClean(QueueSyncDownTests.accounts, "p1")

        let second = try reSyncDown(sync)

        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "p1")), "serverParent", "the tree is fetched again (all its members are newer than 299) and saved")
        XCTAssertNotNil(try record(QueueSyncDownTests.contacts, "c1"))
        XCTAssertEqual(stamp(second), 600)
    }

    func test_givenDirtyBriefcaseRecord_whenSyncDown_thenTimeStampHeldUsingTheTargetModificationDateField() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let info = BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])
        let target = StubBriefcaseSyncDownTarget(infos: [info], countIdsPerRetrieve: nil)
        target.records = [dated("a1", 1000, field: "SystemModstamp"), dated("a2", 2000, field: "SystemModstamp"), dated("a3", 3000, field: "SystemModstamp")]
        target.modificationDateFieldName = "SystemModstamp"

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(stamp(sync), 1999)
    }

    func test_givenDirtyBriefcaseRecordWithoutModificationDate_whenSyncDown_thenTimeStampStaysAtRunStart() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let info = BriefcaseObjectInfo(soupName: QueueSyncDownTests.accounts, sobjectType: "Account", fieldlist: ["Name"])
        let target = StubBriefcaseSyncDownTarget(infos: [info], countIdsPerRetrieve: nil)
        target.records = [dated("a1", 1000, field: "SystemModstamp"), ["Id": "a2", "Name": "server", "attributes": ["type": "Account"]], dated("a3", 3000, field: "SystemModstamp")]
        target.modificationDateFieldName = "SystemModstamp"

        XCTAssertEqual(try runSyncDown(target, mergeMode: .leaveIfChanged).maxTimeStamp, -1)
    }

    func test_givenRefreshTarget_whenRecordSkipped_thenTimeStampNotHeld() throws {
        try seedAccounts(["a1", "a2", "a3"], dirty: ["a2"])
        let real = RefreshSyncDownTarget.newSyncTarget(QueueSyncDownTests.accounts, objectType: "Account", fieldlist: ["Id", "Name"])
        var dict = try XCTUnwrap(real.asDict() as? [AnyHashable: Any])
        dict["records"] = [dated("a1", 1000), dated("a2", 2000), dated("a3", 3000)]
        let target = StubRefreshSyncDownTarget(dict: dict)

        let sync = try runSyncDown(target, mergeMode: .leaveIfChanged)

        XCTAssertEqual(stamp(sync), 3000)
        XCTAssertEqual(name(try record(QueueSyncDownTests.accounts, "a2")), "local")
    }
}
