//
//  QueueSyncUpTests.swift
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

/// Replaces the REST calls of `QueueSyncUpTarget`: records them and answers through `responder`.
/// The four overridden selectors are the private request helpers of `SFSyncUpTarget`, so the field map, the
/// external id upsert decision and the id exclusions of the real request code are exercised.
final class RecordingQueueTarget: QueueSyncUpTarget {
    struct Call {
        let method: String   // POST, RECREATE, UPSERT, PATCH, DELETE, LOOKUP
        let objectType: String
        let objectId: String?
        let externalId: String?
        let fields: NSDictionary
        /// The reference id of a sub-request of a Composite request (the entry id)
        var refId: String? = nil
        var label: String { return "\(method) \(objectType)" + (objectId.map { "/\($0)" } ?? "") }
    }
    /// What the Composite request answers: the sub-responses, or a failure of the whole request.
    enum CompositeAnswer {
        case subs([String: CompositeSubResult])
        case whole(NSError)
    }
    /// The batch size of the targets built by the tests: one request per entry, so that the tests that stub single requests keep their
    /// meaning. The batching tests set it to 25.
    static var defaultBatchSize = 1

    override init() {
        super.init()
        maxBatchSize = Self.defaultBatchSize
    }

    required init(dict: [AnyHashable: Any]) {
        super.init(dict: dict)
    }
    typealias Response = Result<[AnyHashable: Any]?, NSError>

    private static let lock = NSLock()
    private static var recorded: [Call] = []
    private static var createdCount = 0
    /// Decides the answer to a call; defaults to success (with a new server id for creates).
    static var responder: (Call) -> Response = { _ in .success(nil) }
    /// Called before a call is answered (on the sync thread).
    static var onCall: (Call) -> Void = { _ in }
    /// Returns a semaphore to hold the answer to a call open: the call returns at once and is answered when it is signaled.
    static var holdAnswer: (Call) -> DispatchSemaphore? = { _ in nil }
    /// True: an upsert answers like a 201 (with the new id); false: like a 204 (no body).
    static var upsertCreates = true
    /// Answer of the id lookup that follows a 204 upsert (the external id value is in `externalId`).
    static var lookupResponder: (Call) -> Response = { _ in .success(["id": "existing_1"]) }
    /// Answer of the modification date retrieve of the conflict check (`RETRIEVE` calls): a record with the date fields.
    /// The default is a record much older than any local date.
    static var retrieveResponder: (Call) -> Response = { _ in .success(["LastModifiedDate": "2000-01-01T00:00:00.000+0000"]) }

    /// Changes the answer of the Composite request. The default answers each sub-request like the single request: through `responder`
    /// (and `retrieveResponder` for the `GET`s of the conflict checks).
    static var compositeOutcome: ([Call], [String: CompositeSubResult]) -> CompositeAnswer = { _, subs in .subs(subs) }
    /// Returns a semaphore to hold the answer to a Composite request open (see `holdAnswer`).
    static var holdComposite: ([Call]) -> DispatchSemaphore? = { _ in nil }
    /// Called before a Composite request is answered, with its sub-requests.
    static var onComposite: ([Call]) -> Void = { _ in }

    /// The Composite requests that were sent (their sub-requests, in order)
    static var composites: [[Call]] {
        lock.lock(); defer { lock.unlock() }
        return recordedComposites
    }
    private static var recordedComposites: [[Call]] = []

    static var calls: [Call] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        recorded = []
        recordedComposites = []
        createdCount = 0
        defaultBatchSize = 1
        compositeOutcome = { _, subs in .subs(subs) }
        holdComposite = { _ in nil }
        onComposite = { _ in }
        responder = { _ in .success(nil) }
        onCall = { _ in }
        holdAnswer = { _ in nil }
        upsertCreates = true
        lookupResponder = { _ in .success(["id": "existing_1"]) }
        retrieveResponder = { _ in .success(["LastModifiedDate": "2000-01-01T00:00:00.000+0000"]) }
    }

    private func handle(_ call: Call, _ complete: @escaping ([AnyHashable: Any]?) -> Void, _ fail: @escaping (NSError?) -> Void) {
        Self.lock.lock()
        Self.recorded.append(call)
        let responder = Self.responder
        let onCall = Self.onCall
        let hold = Self.holdAnswer(call)
        Self.lock.unlock()
        onCall(call)
        let answer: () -> Void = {
            switch responder(call) {
            case .failure(let error):
                fail(error)
            case .success(let response):
                if let response = response {
                    complete(response)
                } else if call.method == "POST" || call.method == "RECREATE" || (call.method == "UPSERT" && Self.upsertCreates) {
                    Self.lock.lock()
                    Self.createdCount += 1
                    let n = Self.createdCount
                    Self.lock.unlock()
                    complete(["id": "srv_\(n)", "success": true])
                } else {
                    complete([:])
                }
            }
        }
        if let hold = hold {
            DispatchQueue.global().async { hold.wait(); answer() }
        } else {
            answer()
        }
    }

    override func lookupIdOnServer(_ objectType: String, externalIdField: String, externalId: String, onComplete: @escaping ([AnyHashable: Any]?) -> Void, onFail: @escaping (NSError) -> Void) {
        let call = Call(method: "LOOKUP", objectType: objectType, objectId: nil, externalId: externalId, fields: [externalIdField: externalId])
        Self.lock.lock()
        Self.recorded.append(call)
        let responder = Self.lookupResponder
        Self.lock.unlock()
        switch responder(call) {
        case .failure(let error): onFail(error)
        case .success(let response): onComplete(response)
        }
    }

    override func retrieveModificationDate(_ objectType: String, objectId: String, onComplete: @escaping ([AnyHashable: Any]?) -> Void, onFail: @escaping (NSError) -> Void) {
        let call = Call(method: "RETRIEVE", objectType: objectType, objectId: objectId, externalId: nil, fields: [:])
        Self.lock.lock()
        Self.recorded.append(call)
        let responder = Self.retrieveResponder
        Self.lock.unlock()
        switch responder(call) {
        case .failure(let error): onFail(error)
        case .success(let response): onComplete(response)
        }
    }

    private static func call(of request: RestRequest, refId: String) -> Call {
        let parts = request.path.split(separator: "/").map(String.init)
        let sobjects = parts.firstIndex(of: "sobjects")
        let type = sobjects.flatMap { $0 + 1 < parts.count ? parts[$0 + 1] : nil } ?? ""
        let id = sobjects.flatMap { $0 + 2 < parts.count ? parts[$0 + 2] : nil }
        let body = (request.value(forKey: "requestBodyAsDictionary") as? [String: Any]) ?? [:]
        let method: String
        switch request.method {
        case .GET: method = "RETRIEVE"
        case .POST: method = "POST"
        case .PATCH: method = "PATCH"
        case .DELETE: method = "DELETE"
        default: method = "OTHER"
        }
        return Call(method: method, objectType: type, objectId: id, externalId: nil, fields: body as NSDictionary, refId: refId)
    }

    /// The sub-response of a sub-request, answered like the single request
    private func subResult(_ call: Call) -> CompositeSubResult {
        let refId = call.refId ?? ""
        let answer = call.method == "RETRIEVE" ? Self.retrieveResponder(call) : Self.responder(call)
        switch answer {
        case .failure(let error):
            return CompositeSubResult(referenceId: refId, httpStatusCode: error.code, body: error.userInfo.isEmpty ? nil : error.userInfo)
        case .success(let response):
            if let response = response { return CompositeSubResult(referenceId: refId, httpStatusCode: call.method == "POST" ? 201 : 200, body: response) }
            if call.method == "POST" {
                Self.lock.lock()
                Self.createdCount += 1
                let n = Self.createdCount
                Self.lock.unlock()
                return CompositeSubResult(referenceId: refId, httpStatusCode: 201, body: ["id": "srv_\(n)", "success": true])
            }
            return CompositeSubResult(referenceId: refId, httpStatusCode: call.method == "RETRIEVE" ? 200 : 204, body: nil)
        }
    }

    override func sendComposite(_ syncManager: SyncManager, requests: [RestRequest], refIds: [String],
                                onComplete: @escaping ([String: CompositeSubResult]) -> Void, onFail: @escaping (NSError) -> Void) {
        let calls = zip(requests, refIds).map { Self.call(of: $0, refId: $1) }
        Self.lock.lock()
        Self.recordedComposites.append(calls)
        Self.recorded.append(Call(method: "COMPOSITE", objectType: "", objectId: nil, externalId: nil, fields: ["count": calls.count]))
        Self.recorded.append(contentsOf: calls)
        let hold = Self.holdComposite(calls)
        let onComposite = Self.onComposite
        Self.lock.unlock()
        onComposite(calls)
        let answer: () -> Void = { [self] in
            var subs: [String: CompositeSubResult] = [:]
            for call in calls { subs[call.refId ?? ""] = subResult(call) }
            switch Self.compositeOutcome(calls, subs) {
            case .subs(let answered): onComplete(answered)
            case .whole(let error): onFail(error)
            }
        }
        if let hold = hold {
            DispatchQueue.global().async { hold.wait(); answer() }
        } else {
            answer()
        }
    }

    @objc(createOnServer:fields:completionBlock:failBlock:)
    func recordCreate(_ objectType: String, fields: NSDictionary, completionBlock: @escaping ([AnyHashable: Any]?) -> Void, failBlock: @escaping (NSError?) -> Void) {
        handle(Call(method: "POST", objectType: objectType, objectId: nil, externalId: nil, fields: fields), completionBlock, failBlock)
    }

    override func recreateOnServer(_ objectType: String, fields: NSDictionary, completionBlock: @escaping ([AnyHashable: Any]?) -> Void, failBlock: @escaping (NSError?) -> Void) {
        handle(Call(method: "RECREATE", objectType: objectType, objectId: nil, externalId: nil, fields: fields), completionBlock, failBlock)
    }

    override func upsertOnServer(_ objectType: String, fields: NSDictionary, externalId: String, completionBlock: @escaping ([AnyHashable: Any]?) -> Void, failBlock: @escaping (NSError?) -> Void) {
        handle(Call(method: "UPSERT", objectType: objectType, objectId: nil, externalId: externalId, fields: fields), completionBlock, failBlock)
    }

    @objc(updateOnServer:objectId:fields:completionBlock:failBlock:)
    func recordUpdate(_ objectType: String, objectId: String, fields: NSDictionary, completionBlock: @escaping ([AnyHashable: Any]?) -> Void, failBlock: @escaping (NSError?) -> Void) {
        handle(Call(method: "PATCH", objectType: objectType, objectId: objectId, externalId: nil, fields: fields), completionBlock, failBlock)
    }

    @objc(deleteOnServer:objectId:completionBlock:failBlock:)
    func recordDelete(_ objectType: String, objectId: String, completionBlock: @escaping ([AnyHashable: Any]?) -> Void, failBlock: @escaping (NSError?) -> Void) {
        handle(Call(method: "DELETE", objectType: objectType, objectId: objectId, externalId: nil, fields: [:]), completionBlock, failBlock)
    }
}

/// Network-free tests of the queue replay (`QueueSyncUpTarget`, `QueueSyncUpTask`) and of the temp-id remapping.
class QueueSyncUpTests: XCTestCase {
    private static let storeName = "QueueSyncUpTests"
    private static let accounts = "accounts"
    private static let contacts = "contacts"

    private var store: SmartStore!
    private var syncManager: SyncManager!

    override func setUpWithError() throws {
        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: nil)
        RecordingQueueTarget.reset()
        // a previous run that crashed leaves its store behind
        SmartStore.removeSharedGlobal(withName: QueueSyncUpTests.storeName)
        store = try XCTUnwrap(SmartStore.sharedGlobal(withName: QueueSyncUpTests.storeName))
        try registerRecordSoup(QueueSyncUpTests.accounts)
        try registerRecordSoup(QueueSyncUpTests.contacts)
        syncManager = try XCTUnwrap(SyncManager.sharedInstance(store: store))
    }

    override func tearDown() {
        SFSDKAppFeatureMarkers.unregisterAppFeature(kSFAppFeatureSyncQueue, forUser: nil)
        QueueSyncUpTask.queuePageSize = 1000
        SyncManager.removeSharedInstance(store: store)
        SmartStore.removeSharedGlobal(withName: QueueSyncUpTests.storeName)
        RecordingQueueTarget.reset()
        super.tearDown()
    }

    // MARK: helpers

    private func registerRecordSoup(_ soupName: String) throws {
        let paths = ["Id", "Name", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]
        let indices = paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) }
        try store.registerSoup(withName: soupName, withIndices: indices)
    }

    private func allRecords(_ soupName: String) throws -> [[String: Any]] {
        let querySpec = try XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 1000))
        return try XCTUnwrap(store.query(using: querySpec, startingFromPageIndex: 0) as? [[String: Any]])
    }

    private func record(_ soupName: String, _ id: String) throws -> [String: Any]? {
        return try allRecords(soupName).first { $0["Id"] as? String == id }
    }

    private func queueEntries() throws -> [[String: Any]] {
        return try allRecords(SyncQueue.soupName).sorted { ($0["sequence"] as? Int ?? 0) < ($1["sequence"] as? Int ?? 0) }
    }

    private func flag(_ record: [String: Any]?, _ name: String) -> Bool? {
        return (record?[name] as? NSNumber)?.boolValue
    }

    private func assertClean(_ record: [String: Any]?, file: StaticString = #filePath, line: UInt = #line) {
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            XCTAssertEqual(flag(record, name), false, name, file: file, line: line)
        }
        XCTAssertNil(record?[kSyncTargetLastError], file: file, line: line)
    }

    /// A record as sync down leaves it: server id, no dirty flags.
    @discardableResult
    private func seedServerRecord(_ soupName: String, id: String, type: String, fields: [String: Any] = [:]) throws -> [String: Any] {
        var record = fields
        record["Id"] = id
        record["attributes"] = ["type": type]
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] {
            record[name] = false
        }
        return try XCTUnwrap(store.upsert(entries: [record], forSoupNamed: soupName).first as? [String: Any])
    }

    /// Writes what `deleteLocal` wrote before an unsent record was removed at write time: the row flagged deleted
    /// and a DELETE entry. Such entries still exist after an upgrade and the replay-time local-id DELETE rule
    /// still has to handle them.
    private func queueLegacyDelete(_ soupName: String, id: String) throws {
        var row = try XCTUnwrap(try record(soupName, id))
        row[kSyncTargetLocallyDeleted] = true
        _ = store.upsert(entries: [row], forSoupNamed: soupName)
        let next = (try queueEntries().compactMap { $0["sequence"] as? Int }.max() ?? 0) + 1
        let type = (row["attributes"] as? [String: Any])?["type"] as? String
        _ = store.upsert(entries: [SyncQueue.buildEntry(sequence: next, soupName: soupName, recordId: id, sobjectType: type, kind: .delete, changes: nil)], forSoupNamed: SyncQueue.soupName)
    }

    private func newAccount(_ name: String, extra: [String: Any] = [:]) -> [String: Any] {
        var record: [String: Any] = ["attributes": ["type": "Account"], "Name": name]
        record.merge(extra) { _, new in new }
        return record
    }

    private func newContact(_ name: String, extra: [String: Any] = [:]) -> [String: Any] {
        var record: [String: Any] = ["attributes": ["type": "Contact"], "LastName": name]
        record.merge(extra) { _, new in new }
        return record
    }

    private func createAccount(_ name: String, extra: [String: Any] = [:]) throws -> String {
        let saved = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount(name, extra: extra))
        return try XCTUnwrap(saved["Id"] as? String)
    }

    private func restError(_ code: Int, _ body: [String: Any] = ["error": "rejected"]) -> NSError {
        return NSError(domain: SFRestErrorDomain, code: code, userInfo: body)
    }

    private func labels() -> [String] {
        return RecordingQueueTarget.calls.map { $0.label }
    }

    /// Runs a queue sync and waits for its final state.
    @discardableResult
    private func runQueueSync(target: QueueSyncUpTarget? = nil, name: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> SyncState {
        let expectation = self.expectation(description: "queue sync finished")
        let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite)
        var finished = false
        var started: SyncState?
        started = try syncManager.syncUp(target: target ?? RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: name) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        XCTAssertNotNil(started, file: file, line: line)
        wait(for: [expectation], timeout: 30)
        return try finalState(of: started)
    }

    private func reSync(id: Int? = nil, name: String? = nil) throws -> SyncState {
        let expectation = self.expectation(description: "resync finished")
        var finished = false
        let onUpdate: SyncUpdateBlock = { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        let started: SyncState?
        if let name = name {
            started = try syncManager.reSync(named: name, onUpdate: onUpdate)
        } else {
            started = try syncManager.reSync(id: NSNumber(value: try XCTUnwrap(id)), onUpdate: onUpdate)
        }
        wait(for: [expectation], timeout: 30)
        return try finalState(of: started)
    }

    private func finalState(of sync: SyncState?) throws -> SyncState {
        let sync = try XCTUnwrap(sync)
        return try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: sync.syncId)))
    }

    // MARK: target

    func test_givenQueueTarget_whenSerializedAndRebuilt_thenSameClassAndExternalIdKept() throws {
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let dict = target.asDict()
        let rebuilt = try XCTUnwrap(SyncUpTarget.build(dict: dict as? [AnyHashable: Any]))

        XCTAssertEqual(dict[kSFSyncTargetiOSImplKey] as? String, "SFQueueSyncUpTarget")
        XCTAssertTrue(rebuilt is QueueSyncUpTarget)
        XCTAssertEqual(rebuilt.externalIdFieldName, "ExtId__c")
        XCTAssertTrue(rebuilt.createFieldlist.isEmpty)
        XCTAssertTrue(rebuilt.updateFieldlist.isEmpty)
        XCTAssertTrue(QueueSyncUpTarget.build(dict: nil) is QueueSyncUpTarget)
    }

    func test_givenQueueTargetAndFlaggedRecord_whenGetIdsOfRecordsToSyncUp_thenEmpty() throws {
        var flagged = newAccount("flagged")
        flagged["Id"] = "local_1"
        flagged[kSyncTargetLocal] = true
        flagged[kSyncTargetLocallyCreated] = true
        _ = store.upsert(entries: [flagged], forSoupNamed: QueueSyncUpTests.accounts)

        XCTAssertTrue(QueueSyncUpTarget().getIdsOfRecords(toSyncUp: syncManager, soupName: QueueSyncUpTests.accounts).isEmpty)
    }

    func test_givenTransportAndRecordErrors_whenClassified_thenOnlyTargetAndClientHttpErrorsAreRecordLevel() {
        // transport: no response, authentication, cancelled, unparseable, 408, 429, 5xx, request limit
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(NSError(domain: "com.salesforce.OAuth.ErrorDomain", code: 1)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(NSError(domain: NSCocoaErrorDomain, code: 3840)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(restError(408)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(restError(429)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(restError(500)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(restError(503)))
        XCTAssertTrue(QueueSyncUpTarget.isTransportError(restError(403, ["error": [["errorCode": "REQUEST_LIMIT_EXCEEDED", "message": "limit"]]])))
        // record level: HTTP errors below 500, and the errors of the target itself
        XCTAssertFalse(QueueSyncUpTarget.isTransportError(restError(300)))
        XCTAssertFalse(QueueSyncUpTarget.isTransportError(restError(400)))
        XCTAssertFalse(QueueSyncUpTarget.isTransportError(restError(403, ["error": "INSUFFICIENT_ACCESS"])))
        XCTAssertFalse(QueueSyncUpTarget.isTransportError(restError(404)))
        XCTAssertFalse(QueueSyncUpTarget.isTransportError(NSError(domain: kSFMobileSyncErrorDomain, code: 907)))
    }

    // MARK: remapping (unit)

    func test_givenIdMap_whenRemapped_thenOnlyExactTopLevelValuesAndIdsAreReplaced() throws {
        let raw: [String: Any] = [
            "recordId": "local_1",
            "parentRef": "local_1",
            "changes": [
                "AccountId": "local_1",
                "Name": "local_1 and more",
                "Other": "local_2",
                "Count": 3,
                "Nested": ["AccountId": "local_1"]
            ]
        ]

        let mapped = try XCTUnwrap(QueueSyncUpTarget.remapped(raw, using: ["local_1": "srv_1"]))

        XCTAssertEqual(mapped["recordId"] as? String, "srv_1")
        XCTAssertEqual(mapped["parentRef"] as? String, "srv_1")
        let changes = try XCTUnwrap(mapped["changes"] as? [String: Any])
        XCTAssertEqual(changes["AccountId"] as? String, "srv_1")
        XCTAssertEqual(changes["Name"] as? String, "local_1 and more")
        XCTAssertEqual(changes["Other"] as? String, "local_2", "unknown local ids are left as they are")
        XCTAssertEqual(changes["Count"] as? Int, 3)
        XCTAssertEqual((changes["Nested"] as? [String: Any])?["AccountId"] as? String, "local_1", "nested values are not touched")
        XCTAssertNil(QueueSyncUpTarget.remapped(raw, using: ["local_9": "srv_9"]))
        XCTAssertNil(QueueSyncUpTarget.remapped(raw, using: [:]))
    }

    // MARK: replay order and requests

    func test_givenEditsOnTwoSoups_whenSynced_thenReplayedInSequenceOrderAsABA() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "con1", type: "Contact", fields: ["LastName": "c"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "con1", changes: ["LastName": "c1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(sync.totalSize, 3)
        XCTAssertEqual(sync.progress, 100)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Contact/con1", "PATCH Account/acc1"])
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.fields }, [["Name": "a1"], ["LastName": "c1"], ["Name": "a2"]] as [NSDictionary])
        XCTAssertEqual(try queueEntries().count, 0)
        let account = try record(QueueSyncUpTests.accounts, "acc1")
        XCTAssertEqual(account?["Name"] as? String, "a2")
        assertClean(account)
    }

    func test_givenCreateUpdateAndDelete_whenSynced_thenPostPatchAndDeleteWithChangesOnly() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "Phone": "1"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        _ = try createAccount("new", extra: ["Industry": "Tech"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "changed"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc2")

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "PATCH Account/acc1", "DELETE Account/acc2"])
        XCTAssertEqual(RecordingQueueTarget.calls[0].fields, ["Name": "new", "Industry": "Tech"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields, ["Name": "changed"], "only the changed field is sent")
        XCTAssertNil(try record(QueueSyncUpTests.accounts, "acc2"), "deleted record is removed from its soup")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenExternalIdFieldName_whenCreateReplayed_thenUpsertOnExternalId() throws {
        _ = try createAccount("new", extra: ["ExtId__c": "ext-1"])
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account"])
        XCTAssertEqual(RecordingQueueTarget.calls[0].externalId, "ext-1")
        XCTAssertEqual(RecordingQueueTarget.calls[0].fields, ["Name": "new"], "the external id is in the path, not in the body (the server refuses it there)")
    }

    func test_givenCreateWithoutIdInResponse_whenSynced_thenSyncFailsWithAttemptAndErrorOnEntry() throws {
        let localId = try createAccount("new")
        RecordingQueueTarget.responder = { _ in .success([:]) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual(entry["attempts"] as? Int, 1)
        XCTAssertNotNil(entry["lastError"])
        XCTAssertEqual(flag(try record(QueueSyncUpTests.accounts, localId), kSyncTargetLocallyCreated), true)
    }

    // MARK: upsert answers

    private func upsertTarget() -> RecordingQueueTarget {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        return target
    }

    func test_givenUpsertAnswers201WithId_whenSynced_thenIdFromBodyAndNoLookup() throws {
        let localId = try createAccount("new", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.responder = { _ in .success(["id": "created_1", "success": true]) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account"])
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
        let account = try record(QueueSyncUpTests.accounts, "created_1")
        XCTAssertEqual(account?["Name"] as? String, "new")
        assertClean(account)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenUpsertAnswers204_whenSynced_thenIdLookedUpByExternalIdAndRecordRemapped() throws {
        let localAccount = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        RecordingQueueTarget.upsertCreates = false

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account", "POST Contact"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].externalId, "ext-1")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["AccountId"] as? String, "existing_1")
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.map { $0["Id"] as? String }, ["existing_1"])
        assertClean(accounts.first)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenUpsertAnswers204AndLookupFailsWith404_whenSynced_thenSyncFailsAndEntryKept() throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync(target: upsertTarget())

        // The upsert was accepted but its record is unknown: not a rejection of the write
        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().first?["recordId"] as? String, localId)
    }

    func test_givenUpsertAnswers204AndUnresolvedIdWithQueuedDelete_whenSynced_thenDeleteIntentSurvives() throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().count, 2, "the DELETE must not be dropped as 'never sent'")
        XCTAssertFalse(labels().contains { $0.hasPrefix("DELETE") })
    }

    func test_givenAcceptedUnresolvedUpsertThenRejectedOnNextRun_whenSynced_thenDeleteIntentStillSurvives() throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        XCTAssertEqual(try runQueueSync(target: upsertTarget()).status, .failed)

        // Second run: the upsert is now rejected at the record level
        RecordingQueueTarget.upsertCreates = true
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400, ["error": "bad"])) }
        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().count, 2, "the server accepted an upsert on the first run: the DELETE is kept")
        XCTAssertFalse(labels().contains { $0.hasPrefix("DELETE") })
    }

    private func assertAcceptedSurvivesNextRejection(lookup: [String: Any]) throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(lookup) }
        XCTAssertEqual(try runQueueSync(target: upsertTarget()).status, .failed)
        XCTAssertEqual(try queueEntries().first?[SyncQueue.acceptedUnresolvedField] as? Bool, true)

        RecordingQueueTarget.upsertCreates = true
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400, ["error": "bad"])) }
        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().count, 2, "the DELETE is kept")
        XCTAssertFalse(labels().contains { $0.hasPrefix("DELETE") })
    }

    func test_givenAcceptedUnresolvedCreateRetriedDuringUnrelatedRequest_whenLocalDeleteReached_thenDeleteLeftPendingNotParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "n"])
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success([:]) }
        XCTAssertEqual(try runQueueSync(target: upsertTarget()).status, .failed)
        RecordingQueueTarget.upsertCreates = true
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400, ["error": "bad"])) }
        XCTAssertEqual(try runQueueSync(target: upsertTarget()).status, .done)
        let createSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        XCTAssertEqual(try queueEntries().first?[SyncQueue.acceptedUnresolvedField] as? Bool, true)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "u"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = true
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.objectId == "acc2" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: createSequence)]) } catch { XCTFail("retry failed: \(error)") }
            }
            return .success(nil)
        }

        _ = try runQueueSync(target: upsertTarget())

        let statuses = try queueEntries().map { $0[SyncQueue.statusField] as? String }
        XCTAssertEqual(statuses, ["PENDING", "PENDING"], "the delete waits for the retried create")
        XCTAssertFalse(labels().contains { $0.hasPrefix("DELETE") })
    }

    func test_givenAcceptedUnresolvedUpsertLeftPendingBehindRetriedEntry_whenLocalDeleteOfItReached_thenDeleteWaitsWithoutNestedTransaction() throws {
        let target = upsertTarget()
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "n"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc3", type: "Account", fields: ["Name": "n"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        XCTAssertEqual(try runQueueSync(target: target).status, .done)
        let aSequence = try XCTUnwrap(try queueEntries().first?["sequence"] as? Int)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc3", changes: ["Name": "u"])
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1", "ParentId": "acc1"])
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        var create = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == localId && $0["kind"] as? String == "CREATE" })
        create[SyncQueue.acceptedUnresolvedField] = true
        _ = try store.upsert(entries: [create], forSoupNamed: SyncQueue.soupName)
        RecordingQueueTarget.reset()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.objectId == "acc3" {
                do { try self.syncManager.retryParkedEntries([NSNumber(value: aSequence)]) } catch { XCTFail("retry failed: \(error)") }
            }
            return .success(nil)
        }

        var nestedRejections = 0
        QueueSyncUpTask.onUnresolvedCreateLookupFailed = { _ in nestedRejections += 1 }
        defer { QueueSyncUpTask.onUnresolvedCreateLookupFailed = nil }

        _ = try runQueueSync(target: target)

        XCTAssertEqual(nestedRejections, 0, "the blocker probes must use the transaction of the caller (SmartStore rejects a nested one)")
        let statuses = try queueEntries().map { $0[SyncQueue.statusField] as? String }
        XCTAssertEqual(statuses, ["PENDING", "PENDING", "PENDING"], "A, the upsert and the delete all wait for the next run")
        XCTAssertFalse(labels().contains { $0.hasPrefix("DELETE") })
    }

    func test_givenAcceptedUpsertAndLookupHasNoId_whenRejectedNextRun_thenDeleteIntentSurvives() throws {
        try assertAcceptedSurvivesNextRejection(lookup: [:])
    }

    func test_givenAcceptedUpsertAndLookupHasBlankId_whenRejectedNextRun_thenDeleteIntentSurvives() throws {
        try assertAcceptedSurvivesNextRejection(lookup: ["id": " "])
    }

    func test_givenRejectedUpsertWithMissingDestination_whenLaterUpsertDiffersByCase_thenItWaits() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("first", extra: ["ExtId__c": "Acme"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("second", extra: ["ExtId__c": "ACME"]))
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in call.fields["Name"] as? String == "first" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(RecordingQueueTarget.calls.contains { $0.fields["Name"] as? String == "second" }, "a newer write must not create what the older one would overwrite")
        XCTAssertEqual(try queueEntries().count, 2)
    }

    func test_givenRejectedUpsertWithMissingDestination_whenCombinedUpdateAssignsItsKeyAndChangesOtherFields_thenUpdateWaits() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "accB", type: "Account", fields: ["Name": "b"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "accB", changes: ["ExtId__c": "X", "Name": "newer"])
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(RecordingQueueTarget.calls.contains { $0.method == "PATCH" }, "sent now, the retried upsert would overwrite its newer name")
        XCTAssertEqual(try queueEntries().count, 2)
    }

    func test_givenPlainCreateAnswered2xxWithoutId_whenSynced_thenAcceptedMarkerPersisted() throws {
        _ = try createAccount("acme")
        RecordingQueueTarget.responder = { _ in .success([:]) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().first?[SyncQueue.acceptedUnresolvedField] as? Bool, true)
    }

    func test_givenEditsOnBothRowsOfAMergedRecord_whenSynced_thenSurvivingRowHasLatestEdit() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001ABCDEFGHIJKL", type: "Account", fields: ["Name": "orig"])
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001ABCDEFGHIJKL", changes: ["Name": "middle"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: localId, changes: ["Name": "latest"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "001ABCDEFGHIJKLMNO"]) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.map { $0["Id"] as? String }, ["001ABCDEFGHIJKLMNO"])
        XCTAssertEqual(accounts.first?["Name"] as? String, "latest")
    }

    func test_givenUnrelatedCreateWhoseExternalKeyEqualsShortIdAlias_whenSynced_thenStillUpsert() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001ABCDEFGHIJKL", type: "Account", fields: ["Phone": "old"])
        _ = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001ABCDEFGHIJKL", changes: ["Phone": "new"])
        _ = try createAccount("other", extra: ["ExtId__c": "001ABCDEFGHIJKL"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "001ABCDEFGHIJKLMNO"]) }

        _ = try runQueueSync(target: upsertTarget())

        XCTAssertTrue(RecordingQueueTarget.calls.contains { $0.label == "UPSERT Account" && $0.externalId == "001ABCDEFGHIJKL" })
        XCTAssertFalse(labels().contains("POST Account"))
    }

    func test_givenCreateWhoseExternalIdIsEarlierCreatesLocalId_whenSynced_thenStaysPlainPost() throws {
        let first = try createAccount("first")
        _ = try createAccount("second", extra: ["ExtId__c": first])

        let sync = try runQueueSync(target: upsertTarget())

        // A local id as external id value is a plain create: remapping it to a server id must not make it an upsert
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Account"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenUpsertHittingRowStoredUnderShortIdWithNewerEdit_whenSynced_thenRowsReconciledAndEditSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001ABCDEFGHIJKL", type: "Account", fields: ["Phone": "old"])
        _ = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001ABCDEFGHIJKL", changes: ["Phone": "new"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "001ABCDEFGHIJKLMNO"]) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.map { $0["Id"] as? String }, ["001ABCDEFGHIJKLMNO"])
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account", "PATCH Account/001ABCDEFGHIJKLMNO"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenUpsertAnswers204AndLookupFailsWith503_whenSynced_thenSyncFailsEntryStaysAtHead() throws {
        _ = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().first?["attempts"] as? Int, 1)
    }

    func test_givenUpsertAnswers300_whenSynced_thenRecordLevelError() throws {
        _ = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(300, ["error": "several records match"])) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account"], "nothing follows the rejected upsert: no lookup")
        XCTAssertEqual(try queueEntries().first?["attempts"] as? Int, 1)
    }

    // MARK: flags while later entries remain

    /// Flags (`__local__`, created, updated, deleted) of the account as they are when each request is sent.
    private func recordFlagsAtEachCall() -> () -> [[Bool?]] {
        var snapshots: [[Bool?]] = []
        RecordingQueueTarget.onCall = { [self] _ in
            let accounts = (try? allRecords(QueueSyncUpTests.accounts)) ?? []
            let account = accounts.first
            snapshots.append([kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted].map { flag(account, $0) })
        }
        return { snapshots }
    }

    func test_givenCreateThenUpdate_whenSynced_thenDirtyAfterCreateAndCleanAfterUpdate() throws {
        let localId = try createAccount("acme")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: localId, changes: ["Phone": "555"])
        let snapshots = recordFlagsAtEachCall()

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "PATCH Account/srv_1"])
        // at the second request the create is done: id rewritten, still dirty for the update
        XCTAssertEqual(snapshots()[1], [true, false, true, false])
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0]["Id"] as? String, "srv_1")
        assertClean(accounts[0])
    }

    func test_givenCreateThenDelete_whenSynced_thenStaysDeletedFlaggedUntilDeleteReplays() throws {
        let localId = try createAccount("acme")
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        let snapshots = recordFlagsAtEachCall()

        _ = try runQueueSync()

        XCTAssertEqual(labels(), ["POST Account", "DELETE Account/srv_1"])
        XCTAssertEqual(snapshots()[1], [true, false, false, true])
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
    }

    func test_givenCreateAndTwoUpdates_whenSynced_thenCleanOnlyAfterTheLastUpdate() throws {
        let localId = try createAccount("acme")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: localId, changes: ["Phone": "1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: localId, changes: ["Phone": "2"])
        let snapshots = recordFlagsAtEachCall()

        _ = try runQueueSync()

        XCTAssertEqual(labels(), ["POST Account", "PATCH Account/srv_1", "PATCH Account/srv_1"])
        XCTAssertEqual(snapshots()[1], [true, false, true, false])
        XCTAssertEqual(snapshots()[2], [true, false, true, false])
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.count, 1)
        assertClean(accounts[0])
    }

    func test_givenCreateWithNoOtherEntry_whenSynced_thenCleanAfterCreate() throws {
        _ = try createAccount("acme")

        _ = try runQueueSync()

        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.count, 1)
        assertClean(accounts[0])
    }

    func test_givenFailedCreateAndUpdateThenDelete_whenSynced_thenAllEntriesOfTheRecordDropped() throws {
        let localId = try createAccount("acme")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: localId, changes: ["Phone": "1"])
        let other = try createAccount("other")
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.responder = { call in
            call.fields["Name"] as? String == "acme" ? .failure(self.restError(400)) : .success(nil)
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
        XCTAssertNil(try record(QueueSyncUpTests.accounts, other), "the other record was created and got its server id")
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 1)
    }

    func test_givenCreateSucceedsAndRowWithServerIdExists_whenSynced_thenNoSecondRow() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srv_1", type: "Account", fields: ["Name": "from sync down"])
        _ = try createAccount("acme")

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0]["Id"] as? String, "srv_1")
        XCTAssertEqual(accounts[0]["Name"] as? String, "acme")
        assertClean(accounts[0])
    }

    func test_givenTransportError_whenSynced_thenEntryHasLastErrorAndAttempt() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(503, ["error": "unavailable"])) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual(entry["attempts"] as? Int, 1)
        XCTAssertEqual((entry["lastError"] as? [String: Any])?["error"] as? String, "unavailable")
        XCTAssertEqual(entry["status"] as? String, "PENDING")
    }

    func test_givenStopRequestedDuringReplay_whenRestarted_thenStoppedThenRemainingEntriesReplayed() throws {
        for id in ["acc1", "acc2", "acc3"] {
            try seedServerRecord(QueueSyncUpTests.accounts, id: id, type: "Account", fields: ["Name": "a"])
            try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: id, changes: ["Name": "x"])
        }
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectId == "acc1" { syncManager.stop() }
        }

        let stopped = try runQueueSync()

        XCTAssertEqual(stopped.status, .stopped)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["acc2", "acc3"])

        RecordingQueueTarget.onCall = { _ in }
        let expectation = self.expectation(description: "restarted sync done")
        var fulfilled = false
        XCTAssertNoThrow(try syncManager.restart(restartStoppedSyncs: true) { sync in
            if sync.status == .done && !fulfilled {
                fulfilled = true
                expectation.fulfill()
            }
        })
        wait(for: [expectation], timeout: 30)

        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc3"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenLocalIdThatIsPrefixOfAnother_whenCreateReplayed_thenOnlyExactIdRemapped() throws {
        let short = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("short", extra: ["Id": "local_1"]))
        let long = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("long", extra: ["Id": "local_10"]))
        XCTAssertEqual(short["Id"] as? String, "local_1")
        XCTAssertEqual(long["Id"] as? String, "local_10")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c1", extra: ["AccountId": "local_1", "Other": "local_10"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "local_10", changes: ["Phone": "10"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        // creates: short -> srv_1, long -> srv_2, then the contact (srv_3), then the update of the long one
        XCTAssertEqual(labels(), ["POST Account", "POST Account", "POST Contact", "PATCH Account/srv_2"])
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["Other"] as? String, "srv_2")
    }

    // MARK: lookup remap in record rows

    private func parkEntries(where predicate: ([String: Any]) -> Bool) throws {
        let ids = try queueEntries().filter(predicate).compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: ids, in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
    }

    private func contactRow(_ name: String) throws -> [String: Any]? {
        return try allRecords(QueueSyncUpTests.contacts).first { $0["LastName"] as? String == name }
    }

    private static let rowDate = "2020-01-01T00:00:00.000+0000"

    /// Gives a contact row a modification date (the remap must leave it alone)
    private func stampContactRow(_ name: String) throws {
        var row = try XCTUnwrap(try contactRow(name))
        row["LastModifiedDate"] = QueueSyncUpTests.rowDate
        _ = try store.upsert(entries: [row], forSoupNamed: QueueSyncUpTests.contacts)
    }

    /// The row as the database holds it: a smart query reads the stored JSON, not an object kept by the store handle.
    /// (A real reopen of the store is not feasible here: the shared store of the sync manager stays open for the test.)
    private func persistedContactRow(_ name: String) throws -> [String: Any]? {
        let querySpec = try XCTUnwrap(QuerySpec.buildSmartQuerySpec(smartSql: "SELECT {\(QueueSyncUpTests.contacts):_soup} FROM {\(QueueSyncUpTests.contacts)}", pageSize: 100))
        let rows = try XCTUnwrap(store.query(using: querySpec, startingFromPageIndex: 0) as? [[Any]])
        return rows.compactMap { $0.first as? [String: Any] }.first { $0["LastName"] as? String == name }
    }

    func test_givenContactReferencingLocalAccount_whenAccountCreateAccepted_thenContactRowHasServerIdBeforeContactReplayedAndFlagsUntouched() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        try stampContactRow("smith")
        let before = try XCTUnwrap(try contactRow("smith"))
        var rowAtContactCreate: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" { rowAtContactCreate = try? contactRow("smith") }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        let row = try XCTUnwrap(rowAtContactCreate)
        XCTAssertEqual(row["AccountId"] as? String, "srv_1", "the row is remapped when the account is accepted, before the contact is replayed")
        for name in [kSyncTargetLocal, kSyncTargetLocallyCreated] { XCTAssertEqual(flag(row, name), true, name) }
        XCTAssertEqual(row["Id"] as? String, before["Id"] as? String, "the id of the other row is not touched")
        XCTAssertEqual(row[kSyncTargetLocallyUpdated] as? Bool, before[kSyncTargetLocallyUpdated] as? Bool)
        XCTAssertEqual(row["LastModifiedDate"] as? String, QueueSyncUpTests.rowDate, "the modification date is not touched")
        XCTAssertEqual(flag(row, kSyncTargetLocallyDeleted), flag(before, kSyncTargetLocallyDeleted))
        XCTAssertEqual(row["_soupEntryId"] as? NSNumber, before["_soupEntryId"] as? NSNumber, "updated in place")
        let after = try XCTUnwrap(try contactRow("smith"))
        XCTAssertEqual(after["AccountId"] as? String, "srv_1")
        assertClean(after)
    }

    func test_givenContactReferencingLocalAccount_whenRunStoppedBetweenTheTwoCreates_thenPersistedContactRowHoldsServerId() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        try stampContactRow("smith")
        RecordingQueueTarget.responder = { call in call.objectType == "Contact" ? .failure(self.restError(503)) : .success(nil) }

        let sync = try runQueueSync(name: "q")

        XCTAssertEqual(sync.status, .failed)
        let row = try XCTUnwrap(try persistedContactRow("smith"))
        XCTAssertEqual(row["AccountId"] as? String, "srv_1")
        XCTAssertEqual(row["LastModifiedDate"] as? String, QueueSyncUpTests.rowDate)
        XCTAssertEqual(flag(row, kSyncTargetLocallyCreated), true)
        XCTAssertEqual(flag(row, kSyncTargetLocal), true)
        XCTAssertEqual(flag(row, kSyncTargetLocallyDeleted), false)
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenStopRequestedWhileAccountCreateInFlight_whenAccountAnswered_thenStoppedBeforeContactAndContactRowHoldsServerId() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        try stampContactRow("smith")
        // the stop is requested while the Account POST is in flight (before its answer); the answer then completes normally
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Account" { syncManager.stop() }
        }

        let sync = try runQueueSync(name: "q")

        XCTAssertEqual(sync.status, .stopped)
        XCTAssertEqual(labels(), ["POST Account"], "the Contact was not sent")
        let row = try XCTUnwrap(try persistedContactRow("smith"))
        XCTAssertEqual(row["AccountId"] as? String, "srv_1")
        XCTAssertEqual(row["LastModifiedDate"] as? String, QueueSyncUpTests.rowDate)
        XCTAssertEqual(flag(row, kSyncTargetLocallyCreated), true)
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, [try XCTUnwrap(row["Id"] as? String)], "only the Contact entry remains")
    }

    func test_givenLaterLocalEditOfTheLookup_whenAccountCreateAccepted_thenLaterValueKept() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        let contactId = try XCTUnwrap(try contactRow("smith")?["Id"] as? String)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: contactId, changes: ["AccountId": "001other"])
        var rowAtContactCreate: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" && rowAtContactCreate == nil { rowAtContactCreate = try? contactRow("smith") }
        }

        _ = try runQueueSync()

        XCTAssertEqual(rowAtContactCreate?["AccountId"] as? String, "001other")
    }

    func test_givenOtherFieldsAndNestedValues_whenAccountCreateAccepted_thenOnlyExactTopLevelMatchesRewritten() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: [
            "AccountId": localAccount, "ReportsToId": localAccount, "Other": "003other", "Note": "see \(localAccount) there", "Nested": ["inner": localAccount]]))
        var rowAtContactCreate: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" { rowAtContactCreate = try? contactRow("smith") }
        }

        _ = try runQueueSync()

        let row = try XCTUnwrap(rowAtContactCreate)
        XCTAssertEqual(row["AccountId"] as? String, "srv_1")
        XCTAssertEqual(row["ReportsToId"] as? String, "srv_1", "every exact top-level match is rewritten")
        XCTAssertEqual(row["Other"] as? String, "003other")
        XCTAssertEqual(row["Note"] as? String, "see \(localAccount) there")
        XCTAssertEqual((row["Nested"] as? [String: Any])?["inner"] as? String, localAccount)
    }

    func test_givenParkedEntryReferencingLocalAccount_whenAccountCreateAccepted_thenParkedRowRemapped() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        try parkEntries { $0["soupName"] as? String == QueueSyncUpTests.contacts }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"])
        XCTAssertEqual(try contactRow("smith")?["AccountId"] as? String, "srv_1")
        XCTAssertEqual(try queueEntries().first?["status"] as? String, "PARKED")
    }

    func test_givenLocalIdsThatArePrefixesOfEachOther_whenCreatesReplayed_thenOnlyExactRowFieldsRewritten() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("short", extra: ["Id": "local_1"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("long", extra: ["Id": "local_10"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c1", extra: ["AccountId": "local_1", "Other": "local_10"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c2", extra: ["AccountId": "local_10"]))
        var rows: [String: [String: Any]] = [:]
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" && rows.isEmpty {
                for name in ["c1", "c2"] { rows[name] = try? contactRow(name) }
            }
        }

        _ = try runQueueSync()

        XCTAssertEqual(rows["c1"]?["AccountId"] as? String, "srv_1")
        XCTAssertEqual(rows["c1"]?["Other"] as? String, "srv_2")
        XCTAssertEqual(rows["c2"]?["AccountId"] as? String, "srv_2")
    }

    func test_givenRecordReferencingItself_whenCreateAccepted_thenOwnRowFieldRemapped() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("acme", extra: ["Id": "local_self", "ParentId": "local_self"]))

        _ = try runQueueSync()

        let row = try XCTUnwrap(try record(QueueSyncUpTests.accounts, "srv_1"))
        XCTAssertEqual(row["ParentId"] as? String, "srv_1")
        assertClean(row)
    }

    func test_givenReferencingRowRemoved_whenAccountCreateAccepted_thenSkippedWithoutError() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("gone", extra: ["AccountId": localAccount]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("kept", extra: ["AccountId": localAccount]))
        let goneEntryId = try XCTUnwrap(try contactRow("gone")?[SmartStore.soupEntryId] as? NSNumber)
        try store.remove(entryIds: [goneEntryId], forSoupNamed: QueueSyncUpTests.contacts)
        var kept: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" && kept == nil { kept = try? contactRow("kept") }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.first?.label, "POST Account")
        XCTAssertEqual(kept?["AccountId"] as? String, "srv_1")
    }

    func test_givenTwoDependentRows_whenSecondRowWriteFails_thenFirstRowWriteRolledBackWithTheQueue() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("jones", extra: ["AccountId": localAccount]))
        try stampContactRow("smith")
        try stampContactRow("jones")
        let entriesBefore = try queueEntries()
        let accountsBefore = try allRecords(QueueSyncUpTests.accounts)
        let contactsBefore = try allRecords(QueueSyncUpTests.contacts)
        var remapCalls = 0
        QueueSyncUpTask.beforeRowRemap = { _, _ in
            remapCalls += 1
            // the first row is written (its write follows the hook), the second one fails
            if remapCalls == 2 { throw LocalWriteError.storeFailure.error("injected") }
        }
        defer { QueueSyncUpTask.beforeRowRemap = nil }

        let first = try runQueueSync(name: "q")

        XCTAssertEqual(first.status, .failed)
        XCTAssertEqual(remapCalls, 2, "the first row was written before the second failed")
        XCTAssertEqual(labels(), ["POST Account"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, entriesBefore.count, "the accepted create stays queued")
        XCTAssertEqual(entries.map { $0["status"] as? String }, entriesBefore.map { $0["status"] as? String })
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, entriesBefore.map { $0["recordId"] as? String })
        for (entry, original) in zip(entries, entriesBefore) {
            XCTAssertEqual(entry["changes"] as? [String: String], original["changes"] as? [String: String])
        }
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).map { $0["Id"] as? String }, accountsBefore.map { $0["Id"] as? String })
        let contacts = try allRecords(QueueSyncUpTests.contacts)
        XCTAssertEqual(contacts.map { $0["AccountId"] as? String }, contactsBefore.map { $0["AccountId"] as? String }, "both rows keep the local id")
        XCTAssertEqual(contacts.map { $0["LastModifiedDate"] as? String }, contactsBefore.map { $0["LastModifiedDate"] as? String })
        XCTAssertEqual(try persistedContactRow("smith")?["AccountId"] as? String, localAccount)
        XCTAssertEqual(try persistedContactRow("jones")?["AccountId"] as? String, localAccount)

        QueueSyncUpTask.beforeRowRemap = nil
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        // the server accepted the first POST: the retry sends a second one (documented limitation of creates without an external id)
        XCTAssertEqual(labels().prefix(2), ["POST Account", "POST Account"])
        XCTAssertEqual(try contactRow("smith")?["AccountId"] as? String, "srv_2")
        XCTAssertEqual(try contactRow("jones")?["AccountId"] as? String, "srv_2")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenEntryMentioningOtherIdOrOnlyNestedLocalId_whenCreateAccepted_thenRowOfOtherRecordNotNominated() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("short", extra: ["Id": "local_1"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("long", extra: ["Id": "local_10"]))
        // the entry holds local_1 only in a nested value (it passes the prefilter, it is not a reference)
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("nested", extra: ["Nested": ["x": "local_1"], "AccountId": "local_10"]))
        // the row of that record is changed behind the entry: it holds local_1 at the top level
        var row = try XCTUnwrap(try contactRow("nested"))
        row["Other"] = "local_1"
        _ = try store.upsert(entries: [row], forSoupNamed: QueueSyncUpTests.contacts, withExternalIdPath: SmartStore.soupEntryId)
        var rowAtContactCreate: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" { rowAtContactCreate = try? contactRow("nested") }
        }

        _ = try runQueueSync()

        XCTAssertEqual(rowAtContactCreate?["Other"] as? String, "local_1", "no entry references local_1 at the top level: the row is not a candidate")
        XCTAssertEqual(rowAtContactCreate?["AccountId"] as? String, "srv_2")
    }

    func test_givenRecreateAfter404_whenOtherRowHoldsTheOldServerId_thenThatRowIsNotRewritten() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "Phone": "p", "ExtId__c": "x", "Other": "o"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "con1", type: "Contact", fields: ["LastName": "c", "AccountId": "acc1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "con1", changes: ["AccountId": "acc1", "Title": "t"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        var rowAtContactPatch: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.label.hasPrefix("PATCH Contact") { rowAtContactPatch = try? record(QueueSyncUpTests.contacts, "con1") }
        }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "RECREATE Account", "PATCH Contact/con1"])
        XCTAssertEqual(rowAtContactPatch?["AccountId"] as? String, "acc1", "a server id value of another row is legitimate: not rewritten")
    }

    func test_givenReferencingEntriesInSoupWithoutIdIndexOrRemovedSoup_whenAccountCreateAccepted_thenSkippedWithoutError() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("ok", extra: ["AccountId": localAccount]))
        // a soup without the id index
        try store.registerSoup(withName: "noindex", withIndices: [try XCTUnwrap(SoupIndex(path: "Name", indexType: kSoupIndexTypeString, columnName: nil))])
        _ = try store.upsert(entries: [["Id": "n1", "Name": "n", "AccountId": localAccount]], forSoupNamed: "noindex")
        // a soup that is removed after the write
        try registerRecordSoup("gone")
        _ = try syncManager.createLocal(soupName: "gone", record: newContact("g", extra: ["AccountId": localAccount]))
        store.removeSoup("gone")
        try store.performTransaction { transaction in
            do {
                try SyncQueue.append(SyncQueue.buildEntry(sequence: 0, soupName: "noindex", recordId: "n1", sobjectType: "Contact", kind: .update, changes: ["AccountId": localAccount]), in: transaction)
            } catch { transaction.fail(with: error as NSError) }
        }
        var ok: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" && ok == nil { ok = try? contactRow("ok") }
        }

        // the entries of the removed soup and of the soup without the id index cannot be replayed: the run may end failed, after the remap
        _ = try runQueueSync()

        XCTAssertEqual(RecordingQueueTarget.calls.first?.label, "POST Account")
        XCTAssertEqual(ok?["AccountId"] as? String, "srv_1", "the other candidate is still remapped")
        let untouched = try allRecords("noindex").first
        XCTAssertEqual(untouched?["AccountId"] as? String, localAccount)
    }

    // MARK: success handling

    func test_givenCreateSucceeds_whenSynced_thenServerIdSetRecordCleanAndNoSecondRow() throws {
        let localId = try createAccount("new")

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        let rows = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["Id"] as? String, "srv_1")
        XCTAssertEqual(rows[0]["Name"] as? String, "new")
        assertClean(rows[0])
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenUpdateWithLaterEntryForSameRecord_whenLaterFails_thenRecordStaysDirty() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        var recordAfterFirst: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            if RecordingQueueTarget.calls.count == 2 {
                // the first update was acknowledged: the record must still be dirty for the second one
                recordAfterFirst = try? record(QueueSyncUpTests.accounts, "acc1")
            }
        }
        RecordingQueueTarget.responder = { call in
            return RecordingQueueTarget.calls.count == 2 ? .failure(self.restError(400)) : .success(nil)
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(flag(recordAfterFirst, kSyncTargetLocallyUpdated), true)
        let account = try record(QueueSyncUpTests.accounts, "acc1")
        XCTAssertEqual(flag(account, kSyncTargetLocallyUpdated), true)
        XCTAssertNotNil(account?[kSyncTargetLastError])
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenEarlierEntryFailed_whenSynced_thenLaterEntryDeferredAndRecordDirtyWithErrorUntilEarlierEntrySucceeds() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        RecordingQueueTarget.responder = { call in
            call.fields["Name"] as? String == "a1" ? .failure(self.restError(400, ["error": "bad a1"])) : .success(nil)
        }

        let first = try runQueueSync()

        XCTAssertEqual(first.status, .done)
        var account = try record(QueueSyncUpTests.accounts, "acc1")
        XCTAssertEqual(flag(account, kSyncTargetLocal), true)
        XCTAssertEqual(flag(account, kSyncTargetLocallyUpdated), true)
        XCTAssertTrue((account?[kSyncTargetLastError] as? String)?.contains("bad a1") ?? false, "the error of the remaining entry is kept")
        var entries = try queueEntries()
        XCTAssertEqual(entries.count, 2, "a2 is parked as a dependant, not sent")
        XCTAssertNotNil(entries[0]["lastError"])
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertEqual(entries[0]["status"] as? String, "PARKED")
        XCTAssertEqual(entries[1]["attempts"] as? Int, 0)
        XCTAssertEqual(entries[1]["status"] as? String, "PARKED")
        XCTAssertNil(entries[1]["lastError"])
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.fields["Name"] as? String }, ["a1"])

        RecordingQueueTarget.responder = { _ in .success(nil) }
        try SyncQueue.unpark(store: store)
        let second = try runQueueSync()

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.fields["Name"] as? String }, ["a1", "a1", "a2"])
        account = try record(QueueSyncUpTests.accounts, "acc1")
        assertClean(account)
        entries = try queueEntries()
        XCTAssertEqual(entries.count, 0)
    }

    func test_givenParkedEntryOfSameRecord_whenOtherRecordEntrySucceeds_thenRecordStaysDirtyAndLaterEntryParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        var parked = try XCTUnwrap(try queueEntries().first)
        parked["status"] = "PARKED"
        _ = store.upsert(entries: [parked], forSoupNamed: SyncQueue.soupName)

        _ = try runQueueSync()

        XCTAssertEqual(labels(), ["PATCH Account/acc2"], "the later entry of a record with a parked predecessor is not sent")
        XCTAssertEqual(flag(try record(QueueSyncUpTests.accounts, "acc1"), kSyncTargetLocallyUpdated), true)
        assertClean(try record(QueueSyncUpTests.accounts, "acc2"))
        XCTAssertEqual(try queueEntries().filter { $0["status"] as? String == "PARKED" }.count, 2)
    }

    func test_givenDeleteReturns404_whenSynced_thenTreatedAsSuccess() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account")
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, "acc1"))
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenUpdateReturns404_whenSynced_thenRecordLevelError() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().first?["attempts"] as? Int, 1)
    }

    // MARK: errors

    func test_givenRecordLevelErrorOnSecondEntry_whenSynced_thenSyncDoneErrorRecordedAndNextEntryRuns() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc3", type: "Account", fields: ["Name": "c"])
        for id in ["acc1", "acc2", "acc3"] {
            try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: id, changes: ["Name": "x"])
        }
        RecordingQueueTarget.responder = { call in
            call.objectId == "acc2" ? .failure(self.restError(400, ["error": "validation failed"])) : .success(nil)
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc3"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0]["recordId"] as? String, "acc2")
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertEqual(entries[0]["status"] as? String, "PARKED")
        XCTAssertEqual((entries[0]["lastError"] as? [String: Any])?["error"] as? String, "validation failed")
        let failed = try record(QueueSyncUpTests.accounts, "acc2")
        XCTAssertTrue((failed?[kSyncTargetLastError] as? String)?.contains("validation failed") ?? false)
        XCTAssertEqual(flag(failed, kSyncTargetLocallyUpdated), true)
        assertClean(try record(QueueSyncUpTests.accounts, "acc3"))
    }

    func test_givenTransportErrorOnSecondEntry_whenSynced_thenSyncFailsEntryStaysAtHeadAndReSyncResumes() throws {
        for id in ["acc1", "acc2", "acc3"] {
            try seedServerRecord(QueueSyncUpTests.accounts, id: id, type: "Account", fields: ["Name": "a"])
            try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: id, changes: ["Name": "x"])
        }
        RecordingQueueTarget.responder = { call in
            call.objectId == "acc2" ? .failure(self.restError(503)) : .success(nil)
        }

        let failed = try runQueueSync(name: "queueSync")

        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2"], "later entries are not sent")
        var entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2", "acc3"])
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertEqual(entries[1]["attempts"] as? Int, 0)

        RecordingQueueTarget.responder = { _ in .success(nil) }
        let resumed = try reSync(name: "queueSync")

        XCTAssertEqual(resumed.status, .done)
        XCTAssertEqual(resumed.totalSize, 2)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2", "PATCH Account/acc2", "PATCH Account/acc3"])
        entries = try queueEntries()
        XCTAssertEqual(entries.count, 0)
    }

    func test_givenNetworkErrorOrRequestLimit_whenSynced_thenSyncFails() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        let errors = [
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost),
            restError(403, ["error": [["errorCode": "REQUEST_LIMIT_EXCEEDED"]]])
        ]
        for (i, error) in errors.enumerated() {
            RecordingQueueTarget.responder = { _ in .failure(error) }

            let sync = try runQueueSync()

            XCTAssertEqual(sync.status, .failed)
            XCTAssertEqual(try queueEntries().first?["attempts"] as? Int, i + 1)
        }
    }

    func test_givenEntryWithMissingRecordOrObjectType_whenSynced_thenRecordLevelErrorAndNextEntryRuns() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        // entry of a record that is not in its soup, and entries without object type or of an unknown soup
        let orphans: [[String: Any]] = [
            SyncQueue.buildEntry(sequence: 0, soupName: QueueSyncUpTests.accounts, recordId: "gone", sobjectType: "Account", kind: .update, changes: ["Name": "n"]),
            SyncQueue.buildEntry(sequence: 0, soupName: QueueSyncUpTests.accounts, recordId: "acc1", sobjectType: nil, kind: .update, changes: ["Name": "n"]),
            SyncQueue.buildEntry(sequence: 0, soupName: "no_such_soup", recordId: "x", sobjectType: "Account", kind: .update, changes: ["Name": "n"])
        ]
        var sequence = 100
        for var orphan in orphans {
            orphan["sequence"] = sequence
            sequence += 1
            _ = store.upsert(entries: [orphan], forSoupNamed: SyncQueue.soupName)
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 1, 1])
    }

    func test_givenParkedAndPendingEntries_whenSynced_thenParkedSkippedAndTotalSizeCountsPending() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "x"])
        var parked = try XCTUnwrap(try queueEntries().first)
        parked["status"] = "PARKED"
        _ = store.upsert(entries: [parked], forSoupNamed: SyncQueue.soupName)

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(sync.totalSize, 1)
        XCTAssertEqual(labels(), ["PATCH Account/acc2"])
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenEmptyQueue_whenSynced_thenDoneWithNothingSent() throws {
        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(sync.totalSize, 0)
        XCTAssertTrue(RecordingQueueTarget.calls.isEmpty)
    }

    // MARK: opt-in

    func test_givenFlaggedRecordWithoutEntry_whenQueueSynced_thenItIsNeverSent() throws {
        var flagged = newAccount("flagged")
        flagged["Id"] = "local_flagged"
        flagged[kSyncTargetLocal] = true
        flagged[kSyncTargetLocallyCreated] = true
        flagged[kSyncTargetLocallyUpdated] = false
        flagged[kSyncTargetLocallyDeleted] = false
        _ = store.upsert(entries: [flagged], forSoupNamed: QueueSyncUpTests.accounts)
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        XCTAssertEqual(flag(try record(QueueSyncUpTests.accounts, "local_flagged"), kSyncTargetLocallyCreated), true)
    }

    func test_givenQueueEntriesAndFlagBasedTarget_whenSynced_thenQueueIsUntouched() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        let expectation = self.expectation(description: "flag-based sync finished")
        let options = SyncOptions.newSyncOptions(forSyncUp: ["Name"], mergeMode: .overwrite)
        var finished = false
        // the record is flagged as updated by the write API, but a flag-based sync of another soup has nothing to do
        let started = syncManager.syncUp(target: CollectionSyncUpTarget(), options: options, soupName: QueueSyncUpTests.contacts) { sync in
            if sync.isDone() && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)

        XCTAssertNotNil(started)
        XCTAssertEqual(try queueEntries().count, 1)
        XCTAssertTrue(RecordingQueueTarget.calls.isEmpty)
    }

    // MARK: SQ feature flag

    func test_givenQueueSyncUpTarget_whenSyncRuns_thenSyncQueueFeatureRegistered() throws {
        XCTAssertFalse(SFSDKAppFeatureMarkers.appFeatures(forUser: nil).contains(kSFAppFeatureSyncQueue))
        try runQueueSync()
        XCTAssertEqual(kSFAppFeatureSyncQueue, "SQ")
        XCTAssertTrue(SFSDKAppFeatureMarkers.appFeatures(forUser: nil).contains(kSFAppFeatureSyncQueue))
    }

    func test_givenFlagBasedSyncUp_whenSyncRuns_thenSyncQueueFeatureNotRegistered() throws {
        let expectation = self.expectation(description: "flag-based sync finished")
        let options = SyncOptions.newSyncOptions(forSyncUp: ["Name"], mergeMode: .overwrite)
        var finished = false
        let started = syncManager.syncUp(target: CollectionSyncUpTarget(), options: options, soupName: QueueSyncUpTests.contacts) { sync in
            if sync.isDone() && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)
        XCTAssertNotNil(started)
        XCTAssertFalse(SFSDKAppFeatureMarkers.appFeatures(forUser: nil).contains(kSFAppFeatureSyncQueue))
    }

    // MARK: names and reSync

    func test_givenNamedQueueSync_whenReSyncedByIdAndByName_thenTargetRebuiltAndQueueReplayed() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        let first = try runQueueSync(name: "myQueueSync")
        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(first.name, "myQueueSync")
        XCTAssertEqual(first.soupName, SyncQueue.soupName)

        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "y"])
        let byId = try reSync(id: first.syncId)
        XCTAssertEqual(byId.status, .done)
        XCTAssertTrue(byId.target is QueueSyncUpTarget)

        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "z"])
        let byName = try reSync(name: "myQueueSync")
        XCTAssertEqual(byName.status, .done)

        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.fields }, [["Name": "x"], ["Name": "y"], ["Name": "z"]] as [NSDictionary])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    // MARK: temp-id remapping

    func test_givenCreateOfAThenCreateReferencingA_whenSynced_thenReferenceSentWithServerId() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount, "Note": "\(localAccount) is the account"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: localAccount, changes: ["Phone": "555"])
        var queueAtContactCreate: [[String: Any]] = []
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectType == "Contact" {
                queueAtContactCreate = (try? queueEntries()) ?? []
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact", "PATCH Account/srv_1"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields["Note"] as? String, "\(localAccount) is the account", "only exact values are remapped")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields, ["Phone": "555"])
        // while the contact was sent, the pending entries were already rewritten in the queue
        XCTAssertEqual(queueAtContactCreate.map { $0["recordId"] as? String }.last, "srv_1")
        // soup: the account was rewritten in place
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0]["Id"] as? String, "srv_1")
        assertClean(accounts[0])
        XCTAssertEqual(accounts[0]["Phone"] as? String, "555")
        let contacts = try allRecords(QueueSyncUpTests.contacts)
        XCTAssertEqual(contacts.count, 1)
        XCTAssertEqual(contacts[0]["Id"] as? String, "srv_2")
        assertClean(contacts[0])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenCreateThenDeleteOfSameRecord_whenSynced_thenDeleteUsesServerIdAndRecordRemoved() throws {
        let localAccount = try createAccount("acme")
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localAccount)

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "DELETE Account/srv_1"])
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenCreateFails_whenSynced_thenEntriesReferringToItAreDeferredNotSent() throws {
        let localAccount = try createAccount("acme")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": localAccount]))
        RecordingQueueTarget.responder = { call in
            call.objectType == "Account" ? .failure(self.restError(400, ["error": "bad account"])) : .failure(self.restError(400, ["error": "bad lookup"]))
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "the contact refers to the account that was rejected")
        XCTAssertEqual(try queueEntries().map { $0["attempts"] as? Int }, [1, 0])
        XCTAssertNil(try queueEntries()[1]["lastError"])
        XCTAssertNil(try record(QueueSyncUpTests.contacts, try XCTUnwrap(try allRecords(QueueSyncUpTests.contacts).first?["Id"] as? String))?[kSyncTargetLastError])
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, localAccount), "the record keeps its local id")
    }

    func test_givenDeleteOfRecordWhoseCreateFailed_whenSynced_thenNoServerCallAndRecordRemoved() throws {
        let localAccount = try createAccount("acme")
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localAccount)
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "a record that never reached the server is not deleted on the server")
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
        XCTAssertEqual(try queueEntries().count, 0, "the failed create is dropped with the delete")
    }

    // MARK: write order across retries

    func test_givenOlderEditRejectedOnce_whenReSynced_thenNewerNeverSentBeforeOlderSucceeds() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "older"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "newer"])
        var rejectOlder = true
        var serverName = "a"
        var applied: [String] = []
        RecordingQueueTarget.responder = { call in
            let name = call.fields["Name"] as? String ?? ""
            if name == "older" && rejectOlder {
                rejectOlder = false
                return .failure(self.restError(400, ["error": "rejected once"]))
            }
            serverName = name
            applied.append(name)
            return .success(nil)
        }

        let first = try runQueueSync(name: "q")

        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.fields["Name"] as? String }, ["older"], "newer is not sent while older is rejected")
        XCTAssertEqual(serverName, "a")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 0])
        XCTAssertEqual(entries.map { $0["status"] as? String }, ["PARKED", "PARKED"], "the rejected entry and its dependant are parked")
        XCTAssertNotNil(entries[0]["lastError"])
        XCTAssertNil(entries[1]["lastError"], "the dependant entry is untouched")
        var account = try record(QueueSyncUpTests.accounts, "acc1")
        XCTAssertEqual(flag(account, kSyncTargetLocal), true)
        XCTAssertEqual(flag(account, kSyncTargetLocallyUpdated), true)
        XCTAssertNotNil(account?[kSyncTargetLastError])
        XCTAssertEqual(account?["Name"] as? String, "newer")

        try SyncQueue.unpark(store: store)
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(applied, ["older", "newer"])
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.fields["Name"] as? String }, ["older", "older", "newer"], "older is not re-sent after newer")
        XCTAssertEqual(serverName, "newer")
        account = try record(QueueSyncUpTests.accounts, "acc1")
        assertClean(account)
        XCTAssertEqual(account?["Name"] as? String, "newer")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenRejectedEntry_whenSynced_thenOtherRecordsStillReplayed() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        RecordingQueueTarget.responder = { call in call.objectId == "acc1" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2"])
        XCTAssertEqual(try queueEntries().map { $0["attempts"] as? Int }, [1, 0])
        assertClean(try record(QueueSyncUpTests.accounts, "acc2"))
    }

    func test_givenRejectedEditOfA_whenLaterEditOfBReferencesA_thenEarlierIndependentEditOfBStillSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["ParentId": "acc1"])
        RecordingQueueTarget.responder = { call in call.objectId == "acc1" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2"], "the name change of B comes before the reference to A: only the later entry waits")
        XCTAssertEqual(RecordingQueueTarget.calls.dropFirst().first?.fields["Name"] as? String, "b1")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["acc1", "acc2"])
    }

    func test_givenDependantParkedUpfrontAndItsRecordRemappedByEarlierUpsert_whenEditOfServerRecordInOtherSoup_thenEditWaits() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001A", type: "Account", fields: ["Name": "a"])
        // The server record that the upsert will land on, with a row of its own in another soup
        try seedServerRecord(QueueSyncUpTests.accounts, id: "003C", type: "Contact", fields: ["Name": "c"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001A", changes: ["Name": "a1"])   // rejected
        let saved = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("l", extra: ["ExtId__c": "x1"]))   // independent upsert, lands on 003C
        let localId = try XCTUnwrap(saved["Id"] as? String)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: localId, changes: ["AccountId": "001A"])   // older edit: parked upfront
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "003C", changes: ["Name": "newer"])   // newer edit of 003C, other soup
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "003C"]) }
        RecordingQueueTarget.responder = { call in
            if call.objectId == "001A" { return .failure(self.restError(400)) }
            return call.method == "UPSERT" ? .success(["id": "003C", "success": true]) : .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(labels().contains("PATCH Contact/003C"), "the newer edit must not go before the older one that waits for the rejected edit: \(labels())")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    func test_givenServerDeleteSucceeds_whenSynced_thenAllOtherEntriesOfTheRecordAreRemoved() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "DELETE Account/acc1"])
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
    }

    func test_givenParkedUpdateThenServerDelete_whenSynced_thenDeleteParkedAsDependantAndNothingSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")
        var parked = try XCTUnwrap(try queueEntries().first)
        parked[SyncQueue.statusField] = SyncQueue.Status.parked.rawValue
        _ = try XCTUnwrap(store.upsert(entries: [parked], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId))

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), [])
        XCTAssertEqual(try queueEntries().map { $0["status"] as? String }, ["PARKED", "PARKED"])
    }

    // MARK: cross-soup local ids

    func test_givenLocalIdUsedInAnotherSoup_whenCreateLocal_thenRejected() throws {
        let saved = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("acme", extra: ["Id": "local_shared"]))
        XCTAssertEqual(saved["Id"] as? String, "local_shared")

        XCTAssertThrowsError(try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["Id": "local_shared"]))) { error in
            XCTAssertEqual((error as NSError).domain, kSFMobileSyncErrorDomain)
            XCTAssertEqual((error as NSError).code, LocalWriteError.recordAlreadyExists.rawValue)
        }
        XCTAssertEqual(try allRecords(QueueSyncUpTests.contacts).count, 0)
        XCTAssertEqual(try queueEntries().count, 1, "nothing written by the rejected call")
    }

    func test_givenLocalIdUsedByQueueEntryOfAnotherSoup_whenCreateLocal_thenRejected() throws {
        try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("acme", extra: ["Id": "local_shared"]))
        // the record is gone but its entry is still queued
        let account = try XCTUnwrap(try record(QueueSyncUpTests.accounts, "local_shared"))
        try store.remove(entryIds: [try XCTUnwrap(account[SmartStore.soupEntryId] as? NSNumber)], forSoupNamed: QueueSyncUpTests.accounts)

        XCTAssertThrowsError(try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["Id": "local_shared"]))) { error in
            XCTAssertEqual((error as NSError).code, LocalWriteError.recordAlreadyExists.rawValue)
        }
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenSameLocalIdInTwoSoups_whenCreateReplayed_thenOnlyOwnSoupEntriesRemapped() throws {
        // two soups cannot get the same local id through createLocal: the entry of the other soup is written directly
        let localAccount = try createAccount("acme")
        let foreign = SyncQueue.buildEntry(sequence: 1000, soupName: QueueSyncUpTests.contacts, recordId: localAccount, sobjectType: "Contact", kind: .update, changes: ["LastName": "x"])
        _ = try XCTUnwrap(store.upsert(entries: [foreign], forSoupNamed: SyncQueue.soupName))

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "the entry of the contacts soup has no record: rejected, not sent")
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0][SyncQueue.soupNameField] as? String, QueueSyncUpTests.contacts)
        XCTAssertEqual(entries[0][SyncQueue.recordIdField] as? String, localAccount, "not remapped")
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).first?["Id"] as? String, "srv_1")
    }

    func test_givenRowRemovedButCreateStillQueued_whenCreateLocalWithSameId_thenRejected() throws {
        try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("acme", extra: ["Id": "local_x"]))
        let account = try XCTUnwrap(try record(QueueSyncUpTests.accounts, "local_x"))
        try store.remove(entryIds: [try XCTUnwrap(account[SmartStore.soupEntryId] as? NSNumber)], forSoupNamed: QueueSyncUpTests.accounts)

        XCTAssertThrowsError(try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("again", extra: ["Id": "local_x"]))) { error in
            XCTAssertEqual((error as NSError).code, LocalWriteError.recordAlreadyExists.rawValue)
        }
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_givenLegacyTempIdInTwoSoupsAndReferenceFromThirdSoup_whenSyncUp_thenCreatesFailSafelyAndReferenceIsKept() throws {
        try registerRecordSoup("tasks")
        try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("acme", extra: ["Id": "local_x"]))
        try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["Id": "local_y"]))
        try syncManager.createLocal(soupName: "tasks", record: ["attributes": ["type": "Task"], "Id": "local_t", "WhoId": "local_x"])
        // Data written by an older version, where ids were only unique per soup
        var contactEntry = try XCTUnwrap(try queueEntries().first { $0[SyncQueue.recordIdField] as? String == "local_y" })
        contactEntry[SyncQueue.recordIdField] = "local_x"
        _ = try XCTUnwrap(store.upsert(entries: [contactEntry], forSoupNamed: SyncQueue.soupName))
        var contactRow = try XCTUnwrap(try record(QueueSyncUpTests.contacts, "local_y"))
        contactRow["Id"] = "local_x"
        _ = try XCTUnwrap(store.upsert(entries: [contactRow], forSoupNamed: QueueSyncUpTests.contacts))

        let sync = try runQueueSync()

        // Which record the Task points to cannot be told: nothing is sent, nothing is rewritten
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), [])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual((entries[2][SyncQueue.changesField] as? [String: Any])?["WhoId"] as? String, "local_x")
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertEqual(entries[1]["attempts"] as? Int, 1)
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, "local_x"))
    }

    // MARK: one replay at a time

    func test_givenFirstRequestHeldOpen_whenSecondQueueSyncStarted_thenEachEntrySentOnce() throws {
        _ = try createAccount("acme")
        let accountId = try XCTUnwrap(try allRecords(QueueSyncUpTests.accounts).first?["Id"] as? String)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: accountId, changes: ["Phone": "555"])
        let release = DispatchSemaphore(value: 0)
        var firstHeld = false
        RecordingQueueTarget.holdAnswer = { call in
            if call.method == "POST" && !firstHeld {
                firstHeld = true
                return release
            }
            return nil
        }
        let firstDone = expectation(description: "first finished")
        let secondDone = expectation(description: "second finished")
        let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite)
        var firstFinished = false, secondFinished = false
        _ = try syncManager.syncUp(target: RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: nil) { sync in
            if sync.status == .done && !firstFinished { firstFinished = true; firstDone.fulfill() }
        }
        while RecordingQueueTarget.calls.isEmpty { Thread.sleep(forTimeInterval: 0.01) }
        _ = try syncManager.syncUp(target: RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: nil) { sync in
            if sync.status == .done && !secondFinished { secondFinished = true; secondDone.fulfill() }
        }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(labels(), ["POST Account"], "the second sync waits: no second POST while the first request is open")

        release.signal()
        wait(for: [firstDone, secondDone], timeout: 30)

        XCTAssertEqual(labels(), ["POST Account", "PATCH Account/srv_1"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    // MARK: authentication failure

    func test_given401_whenSynced_thenSyncFailsAndSecondEntryUntouched() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(401, ["error": "expired"])) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 0])
        XCTAssertNotNil(entries[0]["lastError"])
        XCTAssertNil(entries[1]["lastError"])
    }

    // MARK: more than one page of entries

    func test_givenMoreThanOnePageOfParkedEdits_whenLocalIdRecordDeleted_thenNoEntryLeftBehind() throws {
        QueueSyncUpTask.queuePageSize = 3
        let localAccount = try createAccount("acme")
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localAccount)
        let extra = (0..<10).map { i -> [String: Any] in
            var entry = SyncQueue.buildEntry(sequence: 1000 + i, soupName: QueueSyncUpTests.accounts, recordId: localAccount, sobjectType: "Account", kind: .update, changes: ["Name": "n\(i)"])
            entry[SyncQueue.statusField] = SyncQueue.Status.parked.rawValue
            return entry
        }
        _ = try XCTUnwrap(store.upsert(entries: extra, forSoupNamed: SyncQueue.soupName))
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"])
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
    }

    func test_givenMoreThanOnePageOfRemainingEntries_whenOneReplayed_thenFlagsCoverEveryRemainingKind() throws {
        QueueSyncUpTask.queuePageSize = 3
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        var extra = (0..<10).map { i -> [String: Any] in
            var entry = SyncQueue.buildEntry(sequence: 1000 + i, soupName: QueueSyncUpTests.accounts, recordId: "acc1", sobjectType: "Account", kind: .delete, changes: nil)
            entry[SyncQueue.statusField] = SyncQueue.Status.parked.rawValue
            return entry
        }
        var lastOne = SyncQueue.buildEntry(sequence: 5000, soupName: QueueSyncUpTests.accounts, recordId: "acc1", sobjectType: "Account", kind: .update, changes: ["Name": "later"])
        lastOne[SyncQueue.statusField] = SyncQueue.Status.parked.rawValue
        extra.append(lastOne)
        _ = try XCTUnwrap(store.upsert(entries: extra, forSoupNamed: SyncQueue.soupName))

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(flag(try record(QueueSyncUpTests.accounts, "acc1"), kSyncTargetLocallyUpdated), true, "a parked UPDATE remains, past the first page")
        XCTAssertEqual(flag(try record(QueueSyncUpTests.accounts, "acc1"), kSyncTargetLocal), true)
    }

    // MARK: upsert creates and quoted ids

    func test_givenOlderUpdateRejectedAndNewerUpsertCreateOfSameRecord_whenSyncedAndRetried_thenNewerWins() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "older"])
        // the upsert updates the existing acc1 on the server (204: no body, then the id lookup)
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("newer", extra: ["ExtId__c": "e1"]))
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "acc1"]) }
        var rejectOlder = true
        var serverName = "a"
        RecordingQueueTarget.responder = { call in
            let name = call.fields["Name"] as? String ?? ""
            if name == "older" && rejectOlder {
                rejectOlder = false
                return .failure(self.restError(400))
            }
            serverName = name
            return .success(nil)
        }

        let first = try runQueueSync(target: target, name: "q")

        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account"], "the lookup finds acc1, which is blocked: the upsert create waits")
        XCTAssertEqual(serverName, "a")

        try SyncQueue.unpark(store: store)
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account", "PATCH Account/acc1", "UPSERT Account", "LOOKUP Account"])
        XCTAssertEqual(serverName, "newer")
        let accounts = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0]["Id"] as? String, "acc1")
        XCTAssertEqual(accounts[0]["Name"] as? String, "newer")
        assertClean(accounts[0])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenRejectedEntryOfAType_whenSynced_thenPlainCreateOfSameTypeStillSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "older"])
        _ = try createAccount("plain")
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "POST Account"], "a create without external id has no destination to resolve")
    }

    /// acc1 has a queued UPDATE that the server rejects; then an upsert create with `extId` is queued.
    private func upsertBehindRejectedUpdate(extId: String, lookup: @escaping (RecordingQueueTarget.Call) -> RecordingQueueTarget.Response) throws -> RecordingQueueTarget {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "older"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("newer", extra: ["ExtId__c": extId]))
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.lookupResponder = lookup
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(400)) : .success(nil) }
        return target
    }

    func test_givenUpsertCreateOfOtherExternalIdAndLookupFindsUnblockedId_whenSynced_thenUpsertSent() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e2") { _ in .success(["id": "acc2"]) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account", "UPSERT Account"])
    }

    func test_givenUpsertCreateAndLookupAnswers404_whenSynced_thenUpsertSent() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e2") { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.upsertCreates = true

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account", "UPSERT Account"])
    }

    func test_givenNoBlockedEntry_whenUpsertCreateSynced_thenNoLookupBeforeIt() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": "e1"]))
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account"])
    }

    func test_givenLookupTransportFailure_whenSynced_thenSyncFailsAndUpsertNotSent() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e1") { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account"])
        let entries = try queueEntries()
        let create = try XCTUnwrap(entries.first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(create["attempts"] as? Int, 1)
        XCTAssertNotNil(create["lastError"])
    }

    func test_givenLookupInconclusive4xx_whenSynced_thenCreateDeferred() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e1") { _ in .failure(self.restError(400)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account"])
        let create = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(create["attempts"] as? Int, 0)
        XCTAssertEqual(create["status"] as? String, "PARKED", "the deferred create is parked as a dependant of the blocked destination")
    }

    func test_givenLookupWithoutId_whenSynced_thenSyncFailsAndUpsertNotSent() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e1") { _ in .success([:]) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account"])
        let create = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(create["attempts"] as? Int, 1)
        XCTAssertNotNil(create["lastError"])
    }

    func test_givenRejectedUpsertCreate_whenLaterUpsertCreates_thenOnlySameExternalIdDeferred() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("first", extra: ["ExtId__c": "e1"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("second", extra: ["ExtId__c": "e1"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("third", extra: ["ExtId__c": "e2"]))
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in call.fields["Name"] as? String == "first" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.label + ":" + ($0.fields["Name"] as? String ?? $0.externalId ?? "") },
                       ["UPSERT Account:first", "LOOKUP Account:e1", "LOOKUP Account:e2", "UPSERT Account:third"])
        XCTAssertEqual(try queueEntries().count, 2, "first (rejected) and second (deferred) remain")
    }

    func test_givenTempIdWithQuoteAndSlash_whenRunStoppedAfterCreateAndResumed_thenReferenceSentWithServerId() throws {
        let tempId = "local_q\"1/x\\y"
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("acme", extra: ["Id": tempId]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("smith", extra: ["AccountId": tempId]))
        var contactAttempts = 0
        RecordingQueueTarget.responder = { call in
            if call.objectType == "Contact" {
                contactAttempts += 1
                if contactAttempts == 1 { return .failure(self.restError(503)) }
            }
            return .success(nil)
        }

        let first = try runQueueSync(name: "q")

        XCTAssertEqual(first.status, .failed)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact"])
        XCTAssertEqual(try queueEntries().count, 1)
        XCTAssertEqual(try queueEntries()[0]["changes"] as? [String: String], ["AccountId": "srv_1", "LastName": "smith"], "the queue was rewritten before the run stopped")

        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact", "POST Contact"])
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    // MARK: round 4: deferral by server record identity

    private func accountsUpsertTarget() -> RecordingQueueTarget {
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"
        return target
    }

    private func names(_ calls: [RecordingQueueTarget.Call]) -> [String] {
        return calls.map { $0.label + ":" + ($0.fields["Name"] as? String ?? "") }
    }

    func test_givenOlderUpsertCreateRejected_whenNewerUpdateOfItsDestinationQueued_thenNewerDeferredAndRetryEndsNewer() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "e1"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "newer"])
        let target = accountsUpsertTarget()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        var rejections = 0
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" && rejections == 0 { rejections += 1; return .failure(self.restError(400)) }
            return .success(nil)
        }

        let first = try runQueueSync(target: target, name: "q")

        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account"], "the newer update of the destination must wait")
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first { $0["kind"] as? String == "UPDATE" }?["attempts"] as? Int, 0)

        try SyncQueue.unpark(store: store)
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        let patches = RecordingQueueTarget.calls.filter { $0.method == "PATCH" }
        XCTAssertEqual(patches.last?.fields["Name"] as? String, "newer", "the server must end with the newer value")
        XCTAssertEqual(try queueEntries().count, 0)
        let rows = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["Name"] as? String, "newer")
        assertClean(rows.first)
    }

    func test_givenTwoSoupsUpdateSameServerId_whenOlderRejected_thenNewerDeferredAndRetryEndsNewer() throws {
        try registerRecordSoup("accounts2")
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a"])
        try seedServerRecord("accounts2", id: "srvS", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc9", type: "Account", fields: ["Name": "z"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "older"])
        try syncManager.updateLocal(soupName: "accounts2", id: "srvS", changes: ["Name": "newer"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc9", changes: ["Name": "other"])
        var rejections = 0
        RecordingQueueTarget.responder = { call in
            if call.label == "PATCH Account/srvS" && call.fields["Name"] as? String == "older" && rejections == 0 { rejections += 1; return .failure(self.restError(400)) }
            return .success(nil)
        }

        let first = try runQueueSync(name: "q")

        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(names(RecordingQueueTarget.calls), ["PATCH Account/srvS:older", "PATCH Account/acc9:other"], "the newer update of the same server record waits, the unrelated one continues")
        let newer = try XCTUnwrap(try queueEntries().first { $0["soupName"] as? String == "accounts2" })
        XCTAssertEqual(newer["attempts"] as? Int, 0)
        XCTAssertNil(newer["lastError"] as? String)

        try SyncQueue.unpark(store: store)
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(names(RecordingQueueTarget.calls).suffix(2), ["PATCH Account/srvS:older", "PATCH Account/srvS:newer"])
        XCTAssertEqual(try queueEntries().count, 0)
        assertClean(try record("accounts2", "srvS"))
    }

    private func rejectedUpsertThenUpdates(lookup: @escaping (RecordingQueueTarget.Call) -> RecordingQueueTarget.Response) throws -> RecordingQueueTarget {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "con1", type: "Contact", fields: ["LastName": "c"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "e1"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "newer"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "con1", changes: ["LastName": "d"])
        RecordingQueueTarget.lookupResponder = lookup
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        return accountsUpsertTarget()
    }

    func test_givenRejectedUpsertAndDestinationLookup404_whenSynced_thenLaterUpdateOfSameTypeSent() throws {
        let target = try rejectedUpsertThenUpdates { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account", "PATCH Account/srvS", "PATCH Contact/con1"])
    }

    func test_givenRejectedUpsertAndDestinationLookupTransportFailure_whenSynced_thenSyncFailsAndAttemptsBumped() throws {
        let target = try rejectedUpsertThenUpdates { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account"])
        let create = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(create["attempts"] as? Int, 1)
        XCTAssertNotNil(create["lastError"])
    }

    func test_givenRejectedUpsertAndDestinationLookupInconclusive_whenSynced_thenLaterSameTypeServerIdsDeferredOtherTypesContinue() throws {
        let target = try rejectedUpsertThenUpdates { _ in .failure(self.restError(400)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account", "PATCH Contact/con1"])
        XCTAssertEqual(try queueEntries().count, 2)
    }

    private func assertRejectedUpsertLookupFails(answer: [AnyHashable: Any], file: StaticString = #filePath, line: UInt = #line) throws {
        let target = try rejectedUpsertThenUpdates { _ in .success(answer) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed, file: file, line: line)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account"], file: file, line: line)
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 3, file: file, line: line)
        let create = try XCTUnwrap(entries.first { $0["kind"] as? String == "CREATE" }, file: file, line: line)
        XCTAssertEqual(create["attempts"] as? Int, 1, "the rejection counts once", file: file, line: line)
        XCTAssertNotNil(create["lastError"], file: file, line: line)
    }

    func test_givenRejectedUpsertAndDestinationLookupBlankId_whenSynced_thenSyncFailsAndNoLaterEntryProcessed() throws {
        try assertRejectedUpsertLookupFails(answer: ["id": "   "])
    }

    func test_givenRejectedUpsertAndDestinationLookupWithoutId_whenSynced_thenSyncFailsAndNoLaterEntryProcessed() throws {
        try assertRejectedUpsertLookupFails(answer: [:])
    }

    // MARK: round 4: a successful upsert must not discard a newer edit of its destination

    func test_givenUpsertOntoRowWithPendingNewerUpdate_whenSynced_thenRowKeepsNewerAndIsCleanAfterLastEntry() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "e1"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "newer"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        var rowAfterUpsert: [String: Any]?
        RecordingQueueTarget.onCall = { call in
            if call.method == "PATCH" { rowAfterUpsert = try? self.record(QueueSyncUpTests.accounts, "srvS") }
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account", "PATCH Account/srvS"])
        XCTAssertEqual(rowAfterUpsert?["Name"] as? String, "newer", "the pending newer edit must survive the remap")
        XCTAssertEqual(flag(rowAfterUpsert, kSyncTargetLocallyUpdated), true, "still dirty while an entry remains")
        XCTAssertEqual(flag(rowAfterUpsert, kSyncTargetLocallyCreated), false)
        let rows = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["Name"] as? String, "newer")
        assertClean(rows.first)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    // MARK: round 4: blank server ids

    func test_givenCreateAnswersBlankId_whenSynced_thenSyncFailsEntryStaysAndRecordKeepsLocalId() throws {
        let localId = try createAccount("n")
        RecordingQueueTarget.responder = { _ in .success(["id": " ", "success": true]) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual(entry["attempts"] as? Int, 1)
        XCTAssertNotNil(entry["lastError"])
        XCTAssertEqual(entry["recordId"] as? String, localId)
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, localId))
    }

    func test_givenUpsertLookupAnswersBlankId_whenSynced_thenSyncFailsEntryStays() throws {
        let localId = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": "e1"]))["Id"] as? String
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "  "]) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account"])
        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual(entry["attempts"] as? Int, 1)
        XCTAssertNotNil(entry["lastError"])
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, try XCTUnwrap(localId)))
    }

    func test_givenBlockActiveAndDestinationLookupBlankId_whenUpsertCreateReached_thenSyncFailsAndAttemptBumpedOnce() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e1") { _ in .success(["id": " \n"]) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "LOOKUP Account"])
        let create = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(create["attempts"] as? Int, 1)
        XCTAssertNotNil(create["lastError"])
    }

    // MARK: round 5: deferred upserts, partial upserts, older entries

    /// Account A (local) is rejected, so the upsert of contact e1 (refers to A) is deferred, and a newer update of the
    /// destination contact srvS is queued behind it.
    private func deferredUpsertBehindRejectedParent(lookup: @escaping (RecordingQueueTarget.Call) -> RecordingQueueTarget.Response, extraUpsert: Bool = false) throws -> RecordingQueueTarget {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvS", type: "Contact", fields: ["LastName": "x", "ExtId__c": "e1"])
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("older", extra: ["AccountId": accountId, "ExtId__c": "e1"]))
        if extraUpsert {
            _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("older2", extra: ["AccountId": accountId, "ExtId__c": "e1"]))
        }
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvS", changes: ["LastName": "newer"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = lookup
        RecordingQueueTarget.responder = { call in call.method == "POST" ? .failure(self.restError(400)) : .success(nil) }
        return accountsUpsertTarget()
    }

    func test_givenUpsertDeferredByBlockedParent_whenNewerUpdateOfItsDestinationQueued_thenNewerDeferredAndRetryEndsNewer() throws {
        let target = try deferredUpsertBehindRejectedParent { _ in .success(["id": "srvS"]) }

        let first = try runQueueSync(target: target, name: "q")

        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"], "the update of the destination must wait behind the deferred upsert")
        XCTAssertEqual(try queueEntries().count, 3)

        RecordingQueueTarget.responder = { _ in .success(nil) }
        try SyncQueue.unpark(store: store)
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        let patches = RecordingQueueTarget.calls.filter { $0.method == "PATCH" }
        XCTAssertEqual(patches.last?.fields["LastName"] as? String, "newer")
        XCTAssertEqual(try queueEntries().count, 0)
        let rows = try allRecords(QueueSyncUpTests.contacts)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["LastName"] as? String, "newer")
        assertClean(rows.first)
    }

    func test_givenUpsertDeferredAndDestinationLookup404_whenSynced_thenLaterUpdateSent() throws {
        let target = try deferredUpsertBehindRejectedParent { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact", "PATCH Contact/srvS"])
    }

    func test_givenUpsertDeferredAndDestinationLookupTransportFailure_whenSynced_thenSyncFailsAndAttemptBumpedOnce() throws {
        let target = try deferredUpsertBehindRejectedParent { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"])
        let upsert = try XCTUnwrap(try queueEntries().first { $0["sobjectType"] as? String == "Contact" && $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(upsert["attempts"] as? Int, 1)
        XCTAssertNotNil(upsert["lastError"])
    }

    func test_givenUpsertDeferredAndDestinationLookupBlankId_whenSynced_thenSyncFailsAndAttemptBumpedOnce() throws {
        let target = try deferredUpsertBehindRejectedParent { _ in .success(["id": " "]) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"])
        let upsert = try XCTUnwrap(try queueEntries().first { $0["sobjectType"] as? String == "Contact" && $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(upsert["attempts"] as? Int, 1)
    }

    func test_givenUpsertDeferredAndDestinationLookupInconclusive_whenSynced_thenLaterServerIdsOfTypeDeferred() throws {
        let target = try deferredUpsertBehindRejectedParent { _ in .failure(self.restError(403)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"])
        XCTAssertEqual(try queueEntries().count, 3)
    }

    func test_givenTwoUpsertsOfSameValueDeferred_whenSynced_thenDestinationLookedUpOnce() throws {
        let target = try deferredUpsertBehindRejectedParent(lookup: { _ in .success(["id": "srvS"]) }, extraUpsert: true)

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"])
        XCTAssertEqual(try queueEntries().count, 4)
    }

    func test_givenPartialUpsertOntoCachedRow_whenSynced_thenUntouchedFieldsSurviveAndNewestWins() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "Phone": "555", "ExtId__c": "e1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("upserted", extra: ["ExtId__c": "e1"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "newest"])
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        var rowAfterUpsert: [String: Any]?
        RecordingQueueTarget.onCall = { call in
            if call.method == "PATCH" { rowAfterUpsert = try? self.record(QueueSyncUpTests.accounts, "srvS") }
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(rowAfterUpsert?["Phone"] as? String, "555")
        XCTAssertEqual(rowAfterUpsert?["Name"] as? String, "newest")
        let rows = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["Phone"] as? String, "555")
        XCTAssertEqual(rows.first?["Name"] as? String, "newest")
        assertClean(rows.first)
    }

    func test_givenOlderParkedUpdateOfDestination_whenUpsertSynced_thenUpsertParkedSoOlderEditCannotOverwriteIt() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "older"])
        var parked = try XCTUnwrap(try queueEntries().first)
        parked["status"] = "PARKED"
        _ = store.upsert(entries: [parked], forSoupNamed: SyncQueue.soupName)
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("upserted", extra: ["ExtId__c": "e1"]))
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["LOOKUP Account"], "the destination has a parked older edit: the upsert is not sent")
        let upsert = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(upsert["status"] as? String, "PARKED")
        let rows = try allRecords(QueueSyncUpTests.accounts)
        XCTAssertEqual(flag(rows.first { $0["Id"] as? String == "srvS" }, kSyncTargetLocallyUpdated), true, "the parked entry still keeps the row dirty")
    }

    // MARK: round 6: destination cache invalidation, no lookup after the last entry

    func test_givenCachedDestinationAndSuccessfulWriteMovesExternalId_whenLaterUpsertDeferred_thenLookedUpAgainAndNewDestinationBlocked() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvA", type: "Contact", fields: ["LastName": "a", "ExtId__c": "X"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvB", type: "Contact", fields: ["LastName": "b"])
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u1", extra: ["AccountId": accountId, "ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["ExtId__c": "X"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u2", extra: ["AccountId": accountId, "ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["LastName": "newer"])
        var moved = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": moved ? "srvB" : "srvA"]) }
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" { return .failure(self.restError(400)) }
            if call.method == "PATCH" { moved = true }
            return .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"],
                       "the update that gives X to srvB waits behind the blocked upsert of X, so X never moves in this run")
        XCTAssertEqual(try queueEntries().count, 5)
    }

    func test_givenSingleUpsertRejected_whenSynced_thenNoLookupAndRecordLevelError() throws {
        _ = try createAccount("only", extra: ["ExtId__c": "e1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account"], "nothing follows the rejected entry: no destination to protect")
        XCTAssertEqual(try queueEntries().first?["attempts"] as? Int, 1)
    }

    // MARK: round 7: null external id, deferred upsert as last entry, unique external id order

    func test_givenNullOrBlankOrNonStringExternalId_whenCreateReplayed_thenPlainPostWithoutTheField() throws {
        for value in [NSNull(), "", "  "] as [Any] {
            RecordingQueueTarget.reset()
            try store.clearSoup(SyncQueue.soupName)
            try store.clearSoup(QueueSyncUpTests.accounts)
            _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": value]))

            let sync = try runQueueSync(target: accountsUpsertTarget())

            XCTAssertEqual(sync.status, .done, "\(value)")
            XCTAssertEqual(labels(), ["POST Account"], "\(value)")
            XCTAssertNil(RecordingQueueTarget.calls.first?.fields["ExtId__c"], "\(value)")
            XCTAssertEqual(try queueEntries().count, 0)
        }
    }

    func test_givenDeferredUpsertIsLastEntry_whenLookupWouldFail_thenNoLookupAndEntryParkedWithSameAttempts() throws {
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["AccountId": accountId, "ExtId__c": "e1"]))
        RecordingQueueTarget.responder = { call in call.method == "POST" ? .failure(self.restError(400)) : .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"])
        let upsert = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" && $0["sobjectType"] as? String == "Contact" })
        XCTAssertEqual(upsert["status"] as? String, "PARKED")
        XCTAssertEqual(upsert["attempts"] as? Int, 0)
        XCTAssertNil(upsert["lastError"] as? String)
    }

    /// Unique external id: nobody owns X when the first deferred upsert looks it up (404, cached); B then takes X; the
    /// second deferred upsert must look X up again and find B.
    func test_givenUniqueExternalId_whenOwnerAcquiredBetweenTwoDeferredUpserts_thenSecondLookupFindsNewOwnerAndBlocksIt() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvB", type: "Contact", fields: ["LastName": "b"])
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u1", extra: ["AccountId": accountId, "ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["ExtId__c": "X"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u2", extra: ["AccountId": accountId, "ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["LastName": "newer"])
        var acquired = false
        RecordingQueueTarget.lookupResponder = { _ in acquired ? .success(["id": "srvB"]) : .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" { return .failure(self.restError(400)) }
            if call.method == "PATCH" { acquired = true }
            return .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"], "the update that gives X to srvB waits behind the blocked upsert of X")
        XCTAssertEqual(try queueEntries().count, 5)
    }

    /// Nobody owns X when the deferred upsert looks it up (404, cached); a later write gives X to B: the next edit of B
    /// must wait, the destination is looked up again.
    func test_givenDeferredUpsertLookedUpAs404_whenLaterWriteGivesItsExternalIdToRecord_thenNextEditOfThatRecordWaits() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvB", type: "Contact", fields: ["LastName": "b"])
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["AccountId": accountId, "ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["ExtId__c": "X"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["LastName": "newer"])
        var acquired = false
        RecordingQueueTarget.lookupResponder = { _ in acquired ? .success(["id": "srvB"]) : .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" { return .failure(self.restError(400)) }
            if call.method == "PATCH" { acquired = true }
            return .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"], "the update that gives X to srvB waits behind the blocked upsert of X, and with it the next edit of srvB")
        XCTAssertEqual(try queueEntries().count, 4)
    }

    /// The upsert is deferred because its destination (looked up while a block is active) is the blocked record A;
    /// a later write gives its external id to D: the next edit of D must wait behind the upsert.
    func test_givenUpsertDeferredBecauseItsDestinationIsBlocked_whenLaterWriteGivesItsExternalIdToRecord_thenNextEditOfThatRecordWaits() throws {
        for id in ["srvA", "srvC", "srvD"] { try seedServerRecord(QueueSyncUpTests.contacts, id: id, type: "Contact", fields: ["LastName": id]) }
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvA", changes: ["LastName": "a2"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvC", changes: ["ExtId__c": "X"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvD", changes: ["LastName": "newer"])
        var acquired = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": acquired ? "srvD" : "srvA"]) }
        RecordingQueueTarget.responder = { call in
            if call.objectId == "srvA" { return .failure(self.restError(400)) }
            if call.objectId == "srvC" { acquired = true }
            return .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Contact/srvA", "LOOKUP Contact", "PATCH Contact/srvD"], "the key update of srvC waits behind the deferred upsert; srvD is a record the upsert does not target")
        XCTAssertEqual(try queueEntries().count, 3)
    }

    /// A stale deferred upsert may now resolve to record B: a create of another object type that refers to B must wait too.
    func test_givenStaleDeferredUpsert_whenCreateOfOtherTypeReferencesItsNewDestination_thenCreateWaits() throws {
        let contactB = "003A00000000002AAA"
        try registerRecordSoup("tasks")
        try seedServerRecord(QueueSyncUpTests.contacts, id: contactB, type: "Contact", fields: ["LastName": "b"])
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["AccountId": accountId, "ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: contactB, changes: ["ExtId__c": "X"])
        _ = try syncManager.createLocal(soupName: "tasks", record: ["attributes": ["type": "Task"], "WhoId": contactB])
        var acquired = false
        RecordingQueueTarget.lookupResponder = { _ in acquired ? .success(["id": contactB]) : .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" { return .failure(self.restError(400)) }
            if call.method == "PATCH" { acquired = true }
            return .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"], "the update that gives X to the contact waits behind the blocked upsert, and the create that refers to it")
        XCTAssertEqual(try queueEntries().count, 4)
    }

    /// The upsert is rejected (not deferred); its destination looks like "not found", then a write gives its external id to
    /// D: the next edit of D must wait, and on the retry the upsert goes before it.
    func test_givenRejectedUpsertLookedUpAs404_whenLaterWriteGivesItsExternalIdToRecord_thenNextEditWaitsAndRetryKeepsOrder() throws {
        for id in ["srvC", "srvD"] { try seedServerRecord(QueueSyncUpTests.contacts, id: id, type: "Contact", fields: ["LastName": id]) }
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvC", changes: ["ExtId__c": "X"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvC", changes: ["LastName": "newer"])
        var acquired = false
        RecordingQueueTarget.lookupResponder = { _ in acquired ? .success(["id": "srvC"]) : .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.objectId?.hasPrefix("srv") != true { return .failure(self.restError(400)) }
            if call.objectId == "srvC" { acquired = true }
            return .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().filter { !$0.hasPrefix("LOOKUP") }, ["UPSERT Contact"], "the key update and the newer edit wait behind the rejected upsert: \(labels())")
        XCTAssertEqual(try queueEntries().count, 3)

        // Retry once the app un-parks the rejected upsert: it (now landing on srvC) goes first, then the newer edit
        try SyncQueue.unpark(store: store)
        let firstRun = labels().count
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvC"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try runQueueSync(target: accountsUpsertTarget())
        let writes = labels().dropFirst(firstRun).filter { !$0.hasPrefix("LOOKUP") }
        XCTAssertEqual(writes.count, 3, "\(labels())")
        XCTAssertEqual(writes.first, "UPSERT Contact", "the upsert goes first: \(labels())")
        XCTAssertEqual(writes.last, "PATCH Contact/srvC", "\(labels())")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    /// A deferred upsert refreshed after another CREATE remapped one of its references: a failing lookup must keep the
    /// remapped reference in the queue row.
    func test_givenStaleDeferredUpsertRefreshFailsAfterRemap_whenSyncUp_thenQueueKeepsRemappedReference() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvB", type: "Contact", fields: ["LastName": "b"])
        let rId = "local_r"
        let qId = "local_q"
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("r", extra: ["Id": rId]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["ExtId__c": "X", "ReportsToId": rId, "Other__c": qId]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("q", extra: ["Id": qId]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["LastName": "edit"])
        var lookups = 0
        var sends = 0
        // The first write (create of r) is rejected; the lookup made when the upsert is deferred finds nothing,
        // the one made again after a write fails
        RecordingQueueTarget.lookupResponder = { _ in
            lookups += 1
            return lookups == 1 ? .failure(self.restError(404)) : .failure(self.restError(500))
        }
        RecordingQueueTarget.responder = { _ in
            sends += 1
            return sends == 1 ? .failure(self.restError(400)) : .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .failed, "\(labels())")
        let upsert = try XCTUnwrap(try queueEntries().first { ($0["changes"] as? [String: Any])?["ExtId__c"] as? String == "X" })
        let other = try XCTUnwrap((upsert["changes"] as? [String: Any])?["Other__c"] as? String)
        XCTAssertFalse(SyncTarget.isLocalId(other), "the remapped reference must stay: \(other)")
    }

    func test_givenIdFieldOtherThanId_whenBuildTargetFromDict_thenIdIsUsed() {
        let target = QueueSyncUpTarget(dict: ["idFieldName": "Other__c"])
        XCTAssertEqual(target.idFieldName, "Id")
        XCTAssertEqual(target.asDict()["idFieldName"] as? String, "Id")
    }

    func test_givenRejectedUpdateUnderFifteenCharId_whenNewerUpdateUnderEighteenCharIdInOtherSoup_thenItWaits() throws {
        let id15 = "001A00000000001"
        let id18 = "001A00000000001AAA"
        try seedServerRecord(QueueSyncUpTests.accounts, id: id15, type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: id18, type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: id15, changes: ["Name": "older"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: id18, changes: ["Name": "newer"])
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/\(id15)"])
        XCTAssertEqual(try queueEntries().count, 2)
    }

    // MARK: round 8: external id value rules

    func test_givenNumericExternalId_whenCreateReplayed_thenUpsertWithCanonicalKeyAndFieldOmittedFromBody() throws {
        let cases: [(value: Any, key: String)] = [(12345, "12345"), (12345.5, "12345.5"), (1e3, "1000"), (12345.0, "12345"),
                                                  (1.2345e4, "12345"), (0.00001, "0.00001"), (-7, "-7"), (1e20, "100000000000000000000")]
        for (value, key) in cases {
            RecordingQueueTarget.reset()
            try store.clearSoup(SyncQueue.soupName)
            try store.clearSoup(QueueSyncUpTests.accounts)
            _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": value]))
            RecordingQueueTarget.responder = { _ in .success(["id": "001N", "success": true]) }

            let sync = try runQueueSync(target: accountsUpsertTarget())

            XCTAssertEqual(sync.status, .done, "\(value)")
            XCTAssertEqual(labels(), ["UPSERT Account"], "\(value)")
            XCTAssertEqual(RecordingQueueTarget.calls.first?.externalId, key, "\(value)")
            XCTAssertNil(RecordingQueueTarget.calls.first?.fields["ExtId__c"], "\(value)")
        }
    }

    func test_givenNumericExternalIdAnswering204_whenCreateReplayed_thenLookupUsesTheSameCanonicalKey() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": 12345.0]))
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.responder = { _ in .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "001F"]) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["UPSERT Account", "LOOKUP Account"])
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.externalId }, ["12345", "12345"])
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).first?["Id"] as? String, "001F")
    }

    func test_givenNumberAndStringOfTheSameValue_whenOneUpsertRejected_thenOtherSameKeyUpsertDeferred() throws {
        let accountId = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u1", extra: ["AccountId": accountId, "ExtId__c": 12345]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u2", extra: ["AccountId": accountId, "ExtId__c": "12345"]))
        RecordingQueueTarget.responder = { call in call.method == "POST" ? .failure(self.restError(400)) : .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"], "one lookup for both: 12345 and \"12345\" are the same key")
        XCTAssertEqual(RecordingQueueTarget.calls.last?.externalId, "12345")
        XCTAssertEqual(try queueEntries().count, 3)
    }

    func test_givenUnsupportedExternalIdType_whenCreateReplayed_thenRejectedWithoutRequestAndSyncDone() throws {
        let unsupported: [Any] = [true, ["a": 1], [1, 2]]
        for value in unsupported {
            RecordingQueueTarget.reset()
            try store.clearSoup(SyncQueue.soupName)
            try store.clearSoup(QueueSyncUpTests.accounts)
            _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": value]))

            let sync = try runQueueSync(target: accountsUpsertTarget())

            XCTAssertEqual(sync.status, .done, "\(value)")
            XCTAssertEqual(labels(), [], "\(value): no request")
            let entries = try queueEntries()
            XCTAssertEqual(entries.count, 1, "\(value)")
            XCTAssertEqual(entries.first?["attempts"] as? Int, 1, "\(value)")
            XCTAssertTrue(String(describing: entries.first?["lastError"] ?? "").contains("external id"), "\(value)")
            XCTAssertNotNil(try allRecords(QueueSyncUpTests.accounts).first?["__last_error__"], "\(value)")
        }
    }

    func test_givenUnsupportedExternalIdOnParent_whenSynced_thenDependantWaitsAndUnrelatedRecordSynced() throws {
        let parent = try createAccount("parent", extra: ["ExtId__c": true])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("child", extra: ["AccountId": parent]))
        _ = try createAccount("other")

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "only the unrelated account is sent")
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 2)
        let child = try XCTUnwrap(entries.first { $0["sobjectType"] as? String == "Contact" })
        XCTAssertEqual(child["attempts"] as? Int, 0)
        XCTAssertNil(child["lastError"] as? [String: Any])
    }

    func test_givenLocalIdStringExternalId_whenCreateReplayed_thenPlainPostWithoutTheField() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("n", extra: ["ExtId__c": "local_key"]))

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"])
        XCTAssertNil(RecordingQueueTarget.calls.first?.fields["ExtId__c"])
        XCTAssertEqual(RecordingQueueTarget.calls.first?.fields["Name"] as? String, "n")
    }

    func test_givenUpdateOfJustCreatedRecordChangesExternalIdToRoundedDecimal_whenSynced_thenCreateSentAndRemappedUpdateRejected() throws {
        let local = try createAccount("a")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: local, changes: ["ExtId__c": NSDecimalNumber(string: "1.0000000000000001")])

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "the remapped update is not sent")
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?["kind"] as? String, "UPDATE")
        XCTAssertEqual(entries.first?["attempts"] as? Int, 1)
        XCTAssertTrue(String(describing: entries.first?["lastError"] ?? "").contains("precision cannot be preserved"))
    }

    // MARK: round 12: inherited field lists are never used

    private func targetWithFieldlists(externalId: String? = nil) -> QueueSyncUpTarget {
        var dict: [AnyHashable: Any] = ["createFieldlist": ["Name"], "updateFieldlist": ["Name"]]
        if let externalId = externalId { dict["externalIdFieldName"] = externalId }
        return RecordingQueueTarget(dict: dict)
    }

    func test_givenTargetRestoredWithFieldlists_whenReplayed_thenAllChangedFieldsSentAndEntryRemovedOnlyAfter() throws {
        let created = try createAccount("a", extra: ["Phone": "1", "AnnualRevenue": 5])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["Phone": "2", "ExtId__c": "e1"]))
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001A", type: "Account", fields: ["Name": "n"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001A", changes: ["Phone": "3", "AnnualRevenue": 7])
        XCTAssertFalse(created.isEmpty)
        let target = targetWithFieldlists(externalId: "ExtId__c")

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        let sent = RecordingQueueTarget.calls
        XCTAssertEqual(sent.map { $0.label }, ["POST Account", "UPSERT Contact", "PATCH Account/001A"])
        XCTAssertEqual(Set(sent[0].fields.allKeys.compactMap { $0 as? String }).intersection(["Name", "Phone", "AnnualRevenue"]), ["Name", "Phone", "AnnualRevenue"])
        XCTAssertNotNil(sent[1].fields["Phone"])
        XCTAssertEqual(Set(sent[2].fields.allKeys.compactMap { $0 as? String }).intersection(["Phone", "AnnualRevenue"]), ["Phone", "AnnualRevenue"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenTargetWithFieldlists_whenSerialized_thenListsAreNotKeptNorResurrected() throws {
        let target = targetWithFieldlists(externalId: "ExtId__c")
        let dict = target.asDict()
        XCTAssertNil(dict["createFieldlist"])
        XCTAssertNil(dict["updateFieldlist"])
        XCTAssertNil(target.value(forKey: "createFieldlist"))
        XCTAssertNil(target.value(forKey: "updateFieldlist"))
        XCTAssertEqual(dict["externalIdFieldName"] as? String, "ExtId__c")
        let restored = QueueSyncUpTarget(dict: dict as? [AnyHashable: Any] ?? [:])
        XCTAssertNil(restored.value(forKey: "createFieldlist"))
        XCTAssertNil(restored.value(forKey: "updateFieldlist"))
    }

    // MARK: round 13: stop during a lookup, deep synchronous queues, many references to one local id, key spellings

    func test_givenStopRequestedWhileDestinationLookupInFlight_whenLookupAnswers_thenNoWriteIsSent() throws {
        _ = try createAccount("rejected")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("u", extra: ["ExtId__c": "e1"]))
        RecordingQueueTarget.responder = { call in call.objectType == "Account" ? .failure(self.restError(400)) : .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in
            self.syncManager.stop()
            return .failure(self.restError(404))
        }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .stopped)
        XCTAssertEqual(labels(), ["POST Account", "LOOKUP Contact"], "the upsert is not sent after the stop")
        XCTAssertEqual(try queueEntries().count, 2)
    }

    func test_givenHundredsOfEntriesAndSynchronousTarget_whenReplayed_thenAllSentInOrderWithoutGrowingTheStack() throws {
        // A synchronous target calls back inside the request: without the trampoline in replay(from:) each entry nests
        // in the previous one. With the trampoline disabled this overflows the stack between 25 and 50 entries
        // here, so 100 keeps a margin of two to four times and takes a fraction of a second.
        let count = 100
        var records: [[String: Any]] = []
        var entries: [[String: Any]] = []
        for i in 0..<count {
            records.append(["Id": "acc\(i)", "attributes": ["type": "Account"], "Name": "a",
                            kSyncTargetLocal: false, kSyncTargetLocallyCreated: false, kSyncTargetLocallyUpdated: true, kSyncTargetLocallyDeleted: false])
            entries.append(SyncQueue.buildEntry(sequence: i + 1, soupName: QueueSyncUpTests.accounts, recordId: "acc\(i)", sobjectType: "Account", kind: .update, changes: ["Name": "x"]))
        }
        _ = store.upsert(entries: records, forSoupNamed: QueueSyncUpTests.accounts)
        SyncQueue.setupQueueSoupIfNeeded(store)
        _ = store.upsert(entries: entries, forSoupNamed: SyncQueue.soupName)

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.objectId }, (0..<count).map { "acc\($0)" })
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenMoreThanOnePageOfEntriesReferencingOneLocalId_whenCreateReplayed_thenAllReferencesRemapped() throws {
        QueueSyncUpTask.queuePageSize = 3
        let localId = try createAccount("parent")
        let count = 10 // more than three pages of three
        var records: [[String: Any]] = []
        var entries: [[String: Any]] = []
        for i in 0..<count {
            let id = "local_c\(i)"
            records.append(["Id": id, "attributes": ["type": "Contact"], "LastName": "c", "AccountId": localId,
                            kSyncTargetLocal: true, kSyncTargetLocallyCreated: true, kSyncTargetLocallyUpdated: false, kSyncTargetLocallyDeleted: false])
            entries.append(SyncQueue.buildEntry(sequence: 100 + i, soupName: QueueSyncUpTests.contacts, recordId: id, sobjectType: "Contact", kind: .create, changes: ["LastName": "c", "AccountId": localId]))
        }
        _ = store.upsert(entries: records, forSoupNamed: QueueSyncUpTests.contacts)
        _ = store.upsert(entries: entries, forSoupNamed: SyncQueue.soupName)

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        let contactCalls = RecordingQueueTarget.calls.filter { $0.objectType == "Contact" }
        XCTAssertEqual(contactCalls.count, count)
        XCTAssertEqual(Set(contactCalls.compactMap { $0.fields["AccountId"] as? String }), ["srv_1"], "every reference was remapped")
    }

    func test_givenMoreThanOnePageOfEntriesReferencingOneLocalId_whenCreateReplayed_thenStoredEntriesRewrittenOnEveryPage() throws {
        QueueSyncUpTask.queuePageSize = 3
        let localId = try createAccount("parent")
        let count = 10
        var records: [[String: Any]] = []
        var entries: [[String: Any]] = []
        for i in 0..<count {
            let id = "local_c\(i)"
            records.append(["Id": id, "attributes": ["type": "Contact"], "LastName": "c", "AccountId": localId,
                            kSyncTargetLocal: true, kSyncTargetLocallyCreated: true, kSyncTargetLocallyUpdated: false, kSyncTargetLocallyDeleted: false])
            entries.append(SyncQueue.buildEntry(sequence: 100 + i, soupName: QueueSyncUpTests.contacts, recordId: id, sobjectType: "Contact", kind: .create, changes: ["LastName": "c", "AccountId": localId]))
        }
        _ = store.upsert(entries: records, forSoupNamed: QueueSyncUpTests.contacts)
        _ = store.upsert(entries: entries, forSoupNamed: SyncQueue.soupName)
        // the contacts are rejected, so their entries stay in the queue with the changes the rewrite stored
        RecordingQueueTarget.responder = { call in call.objectType == "Contact" ? .failure(self.restError(400)) : .success(nil) }

        _ = try runQueueSync()

        let contactEntries = try queueEntries().filter { $0["soupName"] as? String == QueueSyncUpTests.contacts }
        XCTAssertEqual(contactEntries.count, count)
        XCTAssertEqual(Set(contactEntries.compactMap { ($0["changes"] as? [String: Any])?["AccountId"] as? String }), ["srv_1"], "every stored entry was rewritten")
    }

    func test_givenRejectedUpsertWithNumberKey_whenLaterUpsertsUseSameAndOtherSpellings_thenOnlyTheSameKeyDeferred() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("u1", extra: ["ExtId__c": 1000]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("u2", extra: ["ExtId__c": "1e3"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("u3", extra: ["ExtId__c": "1000"]))
        RecordingQueueTarget.responder = { call in call.externalId == "1000" ? .failure(self.restError(400)) : .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { "\($0.method) \($0.externalId ?? "-")" },
                       ["UPSERT 1000", "LOOKUP 1000", "LOOKUP 1e3", "UPSERT 1e3"],
                       "1e3 is a distinct key: sent; \"1000\" is the same key as 1000: parked with it, as a dependant (its destination is the rejected one, no further lookup)")
        XCTAssertEqual(try queueEntries().count, 2)
    }

    // MARK: error policy (W-24981688): park, STOP, maxAttempts, 404 on update

    private func status(_ entry: [String: Any]) -> String? { return entry["status"] as? String }

    private func notFound(_ code: String = "NOT_FOUND") -> NSError {
        return restError(404, ["error": [["errorCode": code, "message": "no such record"]]])
    }

    private func runQueueSync(target: QueueSyncUpTarget? = nil, name: String? = nil, options: SyncOptions) throws -> SyncState {
        let expectation = self.expectation(description: "queue sync finished")
        var finished = false
        let started = try syncManager.syncUp(target: target ?? RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: name) { sync in
            if (sync.status == .done || sync.status == .failed || sync.status == .stopped) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)
        return try finalState(of: started)
    }

    func test_givenParkPolicy_whenEntryRejected_thenEntryAndDependantsParkedAndOtherRecordsSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        RecordingQueueTarget.responder = { call in call.fields["Name"] as? String == "a1" ? .failure(self.restError(400, ["error": "bad a1"])) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(sync.totalSize, 3)
        XCTAssertEqual(sync.progress, 100)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 0])
        XCTAssertNotNil(entries[0]["lastError"])
        XCTAssertNil(entries[1]["lastError"], "a dependant has no error of its own")
        let account = try record(QueueSyncUpTests.accounts, "acc1")
        XCTAssertEqual(flag(account, kSyncTargetLocallyUpdated), true)
        XCTAssertTrue((account?[kSyncTargetLastError] as? String)?.contains("bad a1") ?? false)
        assertClean(try record(QueueSyncUpTests.accounts, "acc2"))
    }

    func test_givenParkedEntries_whenSyncedAgain_thenNothingSentTotalSizeZeroAndDone() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync()
        let before = RecordingQueueTarget.calls.count
        RecordingQueueTarget.responder = { _ in .success(nil) }

        let second = try runQueueSync()

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(second.totalSize, 0)
        XCTAssertEqual(RecordingQueueTarget.calls.count, before)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    func test_givenRejectedParentCreate_whenSynced_thenAllDependantsParkedAndUnrelatedSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc9", type: "Account", fields: ["Name": "z"])
        let parent = try createAccount("parent")
        let child = try XCTUnwrap(try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("child", extra: ["AccountId": parent]))["Id"] as? String)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: parent, changes: ["Phone": "1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: child, changes: ["Title": "t"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("grandchild", extra: ["ReportsToId": child]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc9", changes: ["Name": "z1"])
        RecordingQueueTarget.responder = { call in call.method == "POST" && call.objectType == "Account" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "PATCH Account/acc9"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 5)
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PARKED", "PARKED", "PARKED"])
        XCTAssertEqual(entries.compactMap { $0["recordId"] as? String }.contains("acc9"), false)
        assertClean(try record(QueueSyncUpTests.accounts, "acc9"))
    }

    func test_givenRejectedUpsertCreate_whenLaterUpsertOfSameExternalId_thenBothParked() throws {
        _ = try createAccount("first", extra: ["ExtId__c": "e1"])
        _ = try createAccount("second", extra: ["ExtId__c": "e1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels().filter { $0 == "UPSERT Account" }.count, 1, "the second upsert of the same key is never sent")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenStopPolicy_whenEntryRejected_thenSyncFailsEntryPendingAndReSyncRetriesItFirst() throws {
        for id in ["acc1", "acc2", "acc3"] {
            try seedServerRecord(QueueSyncUpTests.accounts, id: id, type: "Account", fields: ["Name": "a"])
            try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: id, changes: ["Name": "x"])
        }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop
        RecordingQueueTarget.responder = { call in call.objectId == "acc2" ? .failure(self.restError(400, ["error": "no"])) : .success(nil) }

        let first = try runQueueSync(target: target, name: "q")

        XCTAssertEqual(first.status, .failed)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc2"])
        var entries = try queueEntries()
        XCTAssertEqual(entries.map { $0["recordId"] as? String }, ["acc2", "acc3"])
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 0])
        XCTAssertNotNil(entries[0]["lastError"])
        XCTAssertNil(entries[1]["lastError"])

        RecordingQueueTarget.responder = { _ in .success(nil) }
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(labels().suffix(2), ["PATCH Account/acc2", "PATCH Account/acc3"])
        entries = try queueEntries()
        XCTAssertEqual(entries.count, 0)
    }

    func test_givenStopPolicyAndEntryOfMissingRecord_whenSynced_thenSyncFailsAtIt() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        var orphan = SyncQueue.buildEntry(sequence: 1, soupName: QueueSyncUpTests.accounts, recordId: "gone", sobjectType: "Account", kind: .update, changes: ["Name": "n"])
        orphan["sequence"] = 1
        _ = store.upsert(entries: [orphan], forSoupNamed: SyncQueue.soupName)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), [])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [1, 0])
    }

    func test_givenStopPolicyAndMaxAttempts_whenEntryRejectedAtLimit_thenParkedAndSyncStillFails() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "y"])
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop
        target.maxAttempts = 2
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }

        let first = try runQueueSync(target: target, name: "q")
        XCTAssertEqual(first.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING"])
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .failed)
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [2, 0])
    }

    func test_givenTransientErrors_whenSynced_thenSyncFailsEntryPendingAttemptsBumpedNothingParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        let errors: [NSError] = [restError(500), restError(401), restError(408), restError(429),
                                 restError(403, ["error": [["errorCode": "REQUEST_LIMIT_EXCEEDED", "message": "limit"]]]),
                                 NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)]
        for (index, error) in errors.enumerated() {
            RecordingQueueTarget.responder = { _ in .failure(error) }

            let sync = try runQueueSync()

            XCTAssertEqual(sync.status, .failed, "\(error)")
            let entry = try XCTUnwrap(try queueEntries().first)
            XCTAssertEqual(status(entry), "PENDING")
            XCTAssertEqual(entry["attempts"] as? Int, index + 1, "maxAttempts 0 never parks")
        }
    }

    func test_givenMaxAttemptsTwo_whenTransientErrorTwice_thenEntryAndDependantsParkedSyncFailsAndNextRunContinues() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "y"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "z"])
        let target = RecordingQueueTarget()
        target.maxAttempts = 2
        RecordingQueueTarget.responder = { call in call.objectId == "acc1" ? .failure(self.restError(503)) : .success(nil) }

        let first = try runQueueSync(target: target, name: "q")
        XCTAssertEqual(first.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING", "PENDING", "PENDING"])

        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .failed, "the network is the problem: this run still fails")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED", "PENDING"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [2, 0, 0])

        let third = try reSync(name: "q")

        XCTAssertEqual(third.status, .done)
        XCTAssertEqual(labels().last, "PATCH Account/acc2")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenMaxAttemptsOneAndDestinationLookupFailure_whenSynced_thenUpsertParkedAndSyncFails() throws {
        let target = try upsertBehindRejectedUpdate(extId: "e1") { _ in .failure(self.restError(503)) }
        target.maxAttempts = 1

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        let create = try XCTUnwrap(try queueEntries().first { $0["kind"] as? String == "CREATE" })
        XCTAssertEqual(status(create), "PARKED")
        XCTAssertEqual(create["attempts"] as? Int, 1)
    }

    func test_givenRejectedUpsertWhoseEntryWasDroppedMeanwhile_whenLaterUpdateOfItsDestination_thenUpdateStillSent() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvC", type: "Contact", fields: ["LastName": "c"])
        let created = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("a", extra: ["ExtId__c": "e1"]))
        let localId = try XCTUnwrap(created["Id"] as? String)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvC", changes: ["LastName": "c2"])
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvC"]) }
        RecordingQueueTarget.onCall = { [self] call in
            if call.method == "UPSERT" {
                // a sync down replaced the local record while the request was in flight: its entries are gone
                try? store.performTransaction { transaction in
                    do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: [localId]) } catch { transaction.fail(with: error as NSError) }
                }
            }
        }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertTrue(labels().contains("PATCH Contact/srvC"), "the dropped upsert blocks nothing: \(labels())")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenTwoUpsertCreatesOfSameKeyAndMaxAttemptsOne_whenFirstFailsWith503_thenBothParkedAndSyncFails() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("first", extra: ["ExtId__c": "e1"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("second", extra: ["ExtId__c": "e1"]))
        let target = accountsUpsertTarget()
        target.maxAttempts = 1
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(503)) : .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"], "the same destination is parked with its root")
    }

    func test_givenTwoUpsertCreatesOfSameKeyUnderPark_whenFirstRejectedAndItsLookupFails_thenBothParked() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("first", extra: ["ExtId__c": "e1"]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("second", extra: ["ExtId__c": "e1"]))
        let target = accountsUpsertTarget()
        target.maxAttempts = 1
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"], "the second create of the key is parked with the first")
    }

    func test_givenEntryAppendedWhileRequestInFlight_whenRootReachesMaxAttempts_thenAppendedDependantParkedToo() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        let target = accountsUpsertTarget()
        target.maxAttempts = 1
        RecordingQueueTarget.onCall = { [self] call in
            if call.method == "PATCH" {
                _ = try? syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c", extra: ["AccountId": "acc1"]))
            }
        }
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(503)) : .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"], "the entry appended while the request was in flight is read from the queue")
    }

    func test_givenUpdateRejectedAtMaxAttemptsOne_whenLaterUpsertCreateReferencesItsRecord_thenBothParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c", extra: ["ExtId__c": "cx", "AccountId": "acc1"]))
        let target = accountsUpsertTarget()
        target.maxAttempts = 1
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.restError(503)) : .success(nil) }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"], "the dependant by reference is parked with its root, upsert or not")
    }

    func test_givenUpsertAcceptedWithUnresolvedIdAtMaxAttemptsOne_whenDeleteOfItsLocalIdQueued_thenDeleteParkedWithCreate() throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try queueLegacyDelete(QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        let target = upsertTarget()
        target.maxAttempts = 1

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenUpdateSucceedingAfterSyncDownDroppedItsEntry_whenCompleted_thenSavedRowLeftUntouched() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        var saved: [String: Any] = [:]
        RecordingQueueTarget.onCall = { [self] call in
            // a sync down saved the server version and dropped the entry while the request was in flight
            try? store.performTransaction { transaction in
                do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
            }
            saved = (try? allRecords(QueueSyncUpTests.accounts).first) ?? [:]
        }

        _ = try runQueueSync(target: RecordingQueueTarget())

        let row = try XCTUnwrap(try allRecords(QueueSyncUpTests.accounts).first)
        XCTAssertEqual(row["_soupLastModifiedDate"] as? NSNumber, saved["_soupLastModifiedDate"] as? NSNumber, "the completion does not rewrite the saved row")
    }

    func test_givenParkedRecord_whenUpdateLocalAgain_thenNewEntryPendingAndParkedAsDependantWithoutSending() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync()
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PENDING"])
        let before = RecordingQueueTarget.calls.count
        RecordingQueueTarget.responder = { _ in .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, before)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenParkedCreate_whenDeleteLocalOfNeverSyncedRecordAndSynced_thenRecordAndAllEntriesRemovedNothingSent() throws {
        let localId = try createAccount("never")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync()
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
        let before = RecordingQueueTarget.calls.count
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        XCTAssertEqual(try queueEntries().count, 0, "the parked create goes with the record at write time")
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, before)
    }

    func test_givenUnsentRecord_whenDeleteLocalAndSynced_thenRowAndEntriesGoAndNothingSent() throws {
        let localId = try createAccount("never")

        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), [])
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
    }

    func test_givenLocalIdDeleteEntryWithParkedCreate_whenSynced_thenNeverParkedRemovesRecordAndEntries() throws {
        let localId = try createAccount("never")
        // a DELETE entry of the never-synced record, queued behind the CREATE (and so before the CREATE is parked)
        var delete = SyncQueue.buildEntry(sequence: 100, soupName: QueueSyncUpTests.accounts, recordId: localId, sobjectType: "Account", kind: .delete, changes: nil)
        delete["sequence"] = 100
        _ = store.upsert(entries: [delete], forSoupNamed: SyncQueue.soupName)
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "the DELETE of a never-synced record sends nothing")
        XCTAssertEqual(try queueEntries().count, 0, "the parked CREATE goes with the record")
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
    }

    func test_givenParkedCreateThenNewLocalIdDelete_whenSynced_thenNeverParkedRemovesRecordAndEntries() throws {
        let localId = try createAccount("never")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync()
        var delete = SyncQueue.buildEntry(sequence: 100, soupName: QueueSyncUpTests.accounts, recordId: localId, sobjectType: "Account", kind: .delete, changes: nil)
        delete["sequence"] = 100
        _ = store.upsert(entries: [delete], forSoupNamed: SyncQueue.soupName)
        let before = RecordingQueueTarget.calls.count

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, before)
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
    }

    func test_givenUnpark_whenSynced_thenParkedEntriesSentInSequenceOrder() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync()
        RecordingQueueTarget.responder = { _ in .success(nil) }

        try SyncQueue.unpark(store: store)
        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.suffix(2).map { $0.fields["Name"] as? String }, ["a1", "a2"])
        XCTAssertEqual(try queueEntries().count, 0)
        assertClean(try record(QueueSyncUpTests.accounts, "acc1"))
    }

    func test_givenSameServerIdInTwoSoups_whenOlderRejected_thenOtherSoupEntryParked() throws {
        try registerRecordSoup("accounts2")
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a"])
        try seedServerRecord("accounts2", id: "srvS", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "older"])
        try syncManager.updateLocal(soupName: "accounts2", id: "srvS", changes: ["Name": "newer"])
        RecordingQueueTarget.responder = { call in call.fields["Name"] as? String == "older" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/srvS"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertEqual(entries[1]["soupName"] as? String, "accounts2")
        XCTAssertEqual(entries[1]["attempts"] as? Int, 0)
    }

    func test_givenParkedCreate_whenNewEntriesReferenceItOrShareItsExternalId_thenParkedWhenReached() throws {
        let parent = try createAccount("parent", extra: ["ExtId__c": "e1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync(target: accountsUpsertTarget())
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("child", extra: ["AccountId": parent]))
        _ = try createAccount("again", extra: ["ExtId__c": "e1"])
        let before = RecordingQueueTarget.calls.count
        RecordingQueueTarget.responder = { _ in .success(nil) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.dropFirst(before).map { $0.label }, ["LOOKUP Account"], "nothing behind a parked root is written; only the destination of the parked upsert is looked up (once)")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    func test_givenParkedParentCreateAndDependants_whenOnlyRootUnparked_thenParkedDependantsRemapped() throws {
        let parent = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("child", extra: ["AccountId": parent]))
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        _ = try runQueueSync()
        let root = try XCTUnwrap(try queueEntries().first)
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try SyncQueue.unpark(store: store, entryIds: [try XCTUnwrap(root[SmartStore.soupEntryId] as? NSNumber)])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        let remaining = try queueEntries()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(status(remaining[0]), "PARKED")
        XCTAssertEqual((remaining[0]["changes"] as? [String: Any])?["AccountId"] as? String, "srv_1", "the parked dependant refers to the server id")
        XCTAssertEqual(remaining[0]["parentRef"] as? String ?? "srv_1", "srv_1")
    }

    func test_givenRejectedChild_whenSynced_thenOnlyChildParkedAndRerunSendsItWithServerParentId() throws {
        let parent = try createAccount("parent")
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c1", extra: ["AccountId": parent]))
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("c2", extra: ["AccountId": parent]))
        RecordingQueueTarget.responder = { call in call.fields["LastName"] as? String == "c1" ? .failure(self.restError(400)) : .success(nil) }

        let first = try runQueueSync()

        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact", "POST Contact"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
        RecordingQueueTarget.responder = { _ in .success(nil) }
        try SyncQueue.unpark(store: store)

        let second = try runQueueSync()

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.last?.fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenStoreFailureWhileParking_whenSynced_thenSyncFailsAndEntriesUnchanged() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        RecordingQueueTarget.responder = { _ in
            // a second record with the same Id appears while the request is out: the parking transaction cannot
            // find the record of the entry (ambiguous) and fails
            _ = self.store.upsert(entries: [["Id": "acc1", "Name": "dup"]], forSoupNamed: QueueSyncUpTests.accounts)
            return .failure(self.restError(400))
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"], "the transaction rolled back")
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [0, 0])
        XCTAssertNil(entries[0]["lastError"])
    }

    func test_givenParkedUpsertCreate_whenNextRunReachesLaterUpdateOfItsDestination_thenUpdateParkedNotSent() throws {
        let target = accountsUpsertTarget()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvS"]) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "e1"]))
        let first = try runQueueSync(target: target, name: "q")
        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
        // the destination of the parked upsert is edited later
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "newer"])
        RecordingQueueTarget.responder = { _ in .success(nil) }
        let before = RecordingQueueTarget.calls.count

        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.dropFirst(before).map { $0.label }, ["LOOKUP Account"], "the update of the destination of a parked upsert must not be sent")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenParkedUpsertWhoseKeyIsAcquiredByWriteOfThisRun_whenNewerEditOfTheNewOwner_thenParkedUpsertLookedUpAgainAndEditParked() throws {
        let owner = "001A00000000002AAA"
        let target = accountsUpsertTarget()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        XCTAssertEqual(try runQueueSync(target: target, name: "q").status, .done)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
        // next run: a write gives X to another record, then a newer value is sent to that record
        try seedServerRecord(QueueSyncUpTests.accounts, id: owner, type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: owner, changes: ["ExtId__c": "X"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: owner, changes: ["Name": "newer"])
        var acquired = false
        RecordingQueueTarget.lookupResponder = { _ in acquired ? .success(["id": owner]) : .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "PATCH" { acquired = true }
            return .success(nil)
        }
        let before = RecordingQueueTarget.calls.count

        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.dropFirst(before).filter { $0.method == "PATCH" }.count, 0,
                       "neither the update that gives X to the record nor the newer edit is sent before the parked older upsert")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    func test_givenThousandsOfParkedUpsertsSharingAKey_whenNextRunReplays_thenNoStackOverflow() throws {
        let target = accountsUpsertTarget()
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        SyncQueue.setupQueueSoupIfNeeded(store)
        var entries: [[String: Any]] = []
        for i in 0..<5000 {
            var entry = SyncQueue.buildEntry(sequence: i + 1, soupName: QueueSyncUpTests.accounts, recordId: "local_\(i)", sobjectType: "Account", kind: .create,
                                             changes: ["Name": "n\(i)", "ExtId__c": "X"])
            entry[SyncQueue.statusField] = SyncQueue.Status.parked.rawValue
            entries.append(entry)
        }
        entries.append(SyncQueue.buildEntry(sequence: 5001, soupName: QueueSyncUpTests.accounts, recordId: "local_last", sobjectType: "Account", kind: .create, changes: ["Name": "last"]))
        _ = store.upsert(entries: entries, forSoupNamed: SyncQueue.soupName)

        let sync = try runQueueSync(target: target, name: "q")

        XCTAssertEqual(sync.status, .done)
    }

    func test_givenParkedUpsertCreateAndInconclusiveLookup_whenNextRunReachesLaterUpdateOfSameType_thenUpdateParked() throws {
        let target = accountsUpsertTarget()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(400)) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "e1"]))
        _ = try runQueueSync(target: target, name: "q")
        try seedServerRecord(QueueSyncUpTests.accounts, id: "srvS", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "srvS", changes: ["Name": "newer"])
        RecordingQueueTarget.responder = { _ in .success(nil) }
        let before = RecordingQueueTarget.calls.count

        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .done)
        XCTAssertFalse(RecordingQueueTarget.calls.dropFirst(before).contains { $0.method == "PATCH" }, "conservative: no update of the object type")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_givenStoreFailureWhileParkingAtMaxAttempts_whenTransportError_thenSyncFailsAndEntryUnchanged() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        let target = RecordingQueueTarget()
        target.maxAttempts = 1
        RecordingQueueTarget.responder = { _ in
            // the record of the entry becomes ambiguous while the request is out: parking at maxAttempts fails
            _ = self.store.upsert(entries: [["Id": "acc1", "Name": "dup"]], forSoupNamed: QueueSyncUpTests.accounts)
            return .failure(self.restError(503))
        }

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"], "the parking transaction rolled back")
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [0, 0], "the attempt is not counted without the park")
    }

    // MARK: 404 on update

    private func recreateOptions(_ mergeMode: SyncMergeMode = .overwrite, fieldlist: [String] = ["Name", "Phone", "ExtId__c", "Id", "attributes", "Missing__c"]) -> SyncOptions {
        return SyncOptions.newSyncOptions(forSyncUp: fieldlist, mergeMode: mergeMode)
    }

    func test_given404OnDelete_whenSynced_thenStillSuccessUnderPolicy() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account")
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")
        RecordingQueueTarget.responder = { _ in .failure(self.notFound()) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_given404OnUpdateWithLeaveIfChanged_whenSynced_thenParkedWithServerErrorAndDependantsParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        RecordingQueueTarget.responder = { _ in .failure(self.notFound()) }

        let sync = try runQueueSync(options: recreateOptions(.leaveIfChanged))

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertTrue("\(entries[0]["lastError"] ?? "")".contains("NOT_FOUND"))
    }

    func test_given404OnUpdateWithOverwriteAndFieldlist_whenSynced_thenRecreatedWithListedFieldsAndEntriesRemapped() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "Phone": "p", "ExtId__c": "x", "Other": "o"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "con1", type: "Contact", fields: ["LastName": "c"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "con1", changes: ["AccountId": "acc1"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "RECREATE Account", "PATCH Contact/con1"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields, ["Name": "a1", "Phone": "p", "ExtId__c": "x"] as NSDictionary, "only listed fields present in the record, no Id, attributes or flags")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["AccountId"] as? String, "srv_1")
        XCTAssertNil(try record(QueueSyncUpTests.accounts, "acc1"))
        let created = try record(QueueSyncUpTests.accounts, "srv_1")
        XCTAssertEqual(created?["Name"] as? String, "a1")
        assertClean(created)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_given404OnRename_whenLaterReparentToParkedAccount_thenUpdateParkedAndNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        // parked by an earlier run
        let parked = try queueEntries().compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: parked, in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": "acc2"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "a reference to a record with a parked entry is neither sent nor left out: \(labels())")
        XCTAssertTrue(try queueEntries().contains { $0["recordId"] as? String == "acc1" && status($0) == "PARKED" })
    }

    func test_givenParkedUpsertOfLocalRecord_whenRecordDeletedLocally_thenNextRunSendsNoLookupAndDropsBoth() throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400, ["error": "bad"])) }
        XCTAssertEqual(try runQueueSync(target: upsertTarget()).status, .done)
        XCTAssertEqual(try queueEntries().first?["status"] as? String, "PARKED")
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.reset()
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done, "\(labels())")
        XCTAssertEqual(labels(), [], "a record that never reached the server is dropped without any request")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_given404OnUpdate_whenRowReferencesCreateSentEarlierInTheRun_thenRecreateCarriesTheServerId() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        let parent = try createAccount("parent")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": parent])
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" && call.label != "RECREATE Account" { return .success(["id": "001000000000099AAA"]) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        let recreate = try XCTUnwrap(RecordingQueueTarget.calls.first { $0.label == "RECREATE Account" }, "\(labels())")
        XCTAssertEqual(recreate.fields["ParentId__c"] as? String, "001000000000099AAA", "\(labels())")
    }

    func test_given404OnRename_whenReparentedToServerRecordThatParkedUpsertResolvesTo_thenUpdateParkedAndNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001000000000001AAA", type: "Account", fields: ["Name": "target"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": "001000000000001AAA"])
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "001000000000001"]) }
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "replay would park the reparent: \(labels())")
        XCTAssertTrue(try queueEntries().contains { $0["recordId"] as? String == "acc1" && status($0) == "PARKED" })
    }

    func test_givenUpsertCreateAndLocalDelete_whenUpsertRejected_thenDeleteRunsWithoutLookup() throws {
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400, ["error": "bad"])) }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done, "\(labels())")
        XCTAssertEqual(try queueEntries().count, 0, "\(labels())")
    }

    func test_given404OnRename_whenLinkedAccountHasParkedEntry_thenUpdateParkedNotRecreatedUnlinked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ParentId__c": "acc2"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        let parked = try queueEntries().compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: parked, in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "acc1" })
        XCTAssertEqual(status(entry), "PARKED")
        XCTAssertTrue("\(entry["lastError"] ?? "")".contains("not re-created"), "\(entry)")
    }

    func test_given404OnFirstEdit_whenLaterPendingEditReferencesParkedRecordOutsideFieldlist_thenNothingRecreatedAndUpdateParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        let parked = try queueEntries().compactMap { $0[SmartStore.soupEntryId] as? NSNumber }
        try store.performTransaction { transaction in
            do { try SyncQueue.park(entryIds: parked, in: transaction) } catch { transaction.fail(with: error as NSError) }
        }
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Phone": "p1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1", "ParentId__c": "acc2"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Phone", "Name"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "part of the later edit (Name) must not reach the server before it is parked: \(labels())")
        let first = try XCTUnwrap(try queueEntries().filter { $0["recordId"] as? String == "acc1" }.min { ($0["sequence"] as? Int ?? 0) < ($1["sequence"] as? Int ?? 0) })
        XCTAssertEqual(status(first), "PARKED")
    }

    func test_given404OnUpdate_whenFieldlistHoldsModificationDate_thenRecreateBodyOmitsIt() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "LastModifiedDate": "2020-01-01T00:00:00.000+0000"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "LastModifiedDate"]))

        let recreate = try XCTUnwrap(RecordingQueueTarget.calls.first { $0.label == "RECREATE Account" }, "\(labels())")
        XCTAssertEqual(recreate.fields["Name"] as? String, "a1")
        XCTAssertNil(recreate.fields["LastModifiedDate"], "the read-only modification date is not sent, as in a normal update")
    }

    func test_given404OnUpdate_whenRowEvictedWhileRequestInFlight_thenRecordErrorNotSilentlyPending() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        RecordingQueueTarget.onCall = { [self] call in
            if call.label == "PATCH Account/acc1", let row = try? record(QueueSyncUpTests.accounts, "acc1"), let soupEntryId = row[SmartStore.soupEntryId] as? NSNumber {
                try? store.remove(entryIds: [soupEntryId], forSoupNamed: QueueSyncUpTests.accounts)
            }
        }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "acc1" }, "the entry is not dropped")
        XCTAssertTrue("\(entry["lastError"] ?? "")".contains("No record with"), "\(entry)")
    }

    func test_givenUpsertParkedBeforeRequestBecauseRowEvicted_whenNewerUpdateOfRecordOwningItsKey_thenUpdateWaits() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvB", type: "Contact", fields: ["LastName": "b"])
        let created = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("old", extra: ["ExtId__c": "K"]))
        let localId = try XCTUnwrap(created["Id"] as? String)
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["LastName": "new"])
        try store.remove(entryIds: [try XCTUnwrap(try record(QueueSyncUpTests.contacts, localId)?[SmartStore.soupEntryId] as? NSNumber)], forSoupNamed: QueueSyncUpTests.contacts)
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "srvB"]) }
        RecordingQueueTarget.responder = { _ in .success(nil) }

        _ = try runQueueSync(target: upsertTarget())

        XCTAssertFalse(labels().contains("PATCH Contact/srvB"), "the edit must not overtake the parked upsert that would land on srvB: \(labels())")
        XCTAssertTrue(try queueEntries().contains { $0["recordId"] as? String == "srvB" })
    }

    func test_givenParkedUpsertWithOlderName_whenNewerNameSentThenKeyOnlyUpdateQueued_thenKeyUpdateWaitsSoRetryCannotRestoreOldName() throws {
        try seedServerRecord(QueueSyncUpTests.contacts, id: "srvB", type: "Contact", fields: ["LastName": "b"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact("old", extra: ["ExtId__c": "K"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["LastName": "new"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "srvB", changes: ["ExtId__c": "K"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: accountsUpsertTarget())

        XCTAssertEqual(sync.status, .done, "\(labels())")
        XCTAssertFalse(RecordingQueueTarget.calls.contains { $0.method == "PATCH" && $0.fields["ExtId__c"] != nil }, "the key must not move to srvB while the older upsert is parked: \(labels())")
        XCTAssertTrue(try queueEntries().contains { $0["recordId"] as? String == "srvB" && $0["changes"] as? [String: Any] != nil && ($0["changes"] as? [String: Any])?["ExtId__c"] != nil })
    }

    func test_given404OnUpdate_whenRecordSoupRemovedWhileRequestInFlight_thenRecordErrorNotSyncFailure() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        RecordingQueueTarget.onCall = { [self] call in
            if call.label == "PATCH Account/acc1" { store.removeSoup(QueueSyncUpTests.accounts) }
        }

        let sync = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name"]))

        XCTAssertEqual(sync.status, .done, "a removed soup is a missing row, not a failed sync: \(sync.error ?? "")")
        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "acc1" })
        XCTAssertTrue("\(entry["lastError"] ?? "")".contains("No record with"), "\(entry)")
    }

    func test_given404OnUpdate_whenRecordSoupRemovedWhileRequestInFlightAndLeaveIfChanged_thenEntryParkedNotSyncFailure() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        RecordingQueueTarget.onCall = { [self] call in
            if call.label == "PATCH Account/acc1" { store.removeSoup(QueueSyncUpTests.accounts) }
        }

        let sync = try runQueueSync(options: recreateOptions(.leaveIfChanged, fieldlist: ["Name"]))

        XCTAssertEqual(sync.status, .done, "a removed soup is not a failed sync: \(sync.error ?? "")")
        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        let entry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == "acc1" })
        XCTAssertEqual(entry["status"] as? String, "PARKED", "\(entry)")
    }

    func test_givenSoupRecreatedWithOtherRowWhileDeleteInFlight_whenDeleteSucceeds_thenOtherRowKept() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")
        RecordingQueueTarget.responder = { _ in .success(nil) }
        RecordingQueueTarget.onCall = { [self] call in
            guard call.label == "DELETE Account/acc1" else { return }
            store.removeSoup(QueueSyncUpTests.accounts)
            try? registerRecordSoup(QueueSyncUpTests.accounts)
            _ = try? seedServerRecord(QueueSyncUpTests.accounts, id: "other", type: "Account", fields: ["Name": "b"])
        }

        let sync = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name"]))

        XCTAssertEqual(sync.status, .done, "\(sync.error ?? "")")
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, "other"), "the row of the replacement soup must survive")
    }

    func test_given404OnRename_whenKeyUpdateMovesParkedUpsertDestinationToReparentTarget_thenUpdateParkedAndNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Contact", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001000000000002AAA", type: "Account", fields: ["Name": "b", "ExtId__c": "old"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001000000000002AAA", changes: ["ExtId__c": "X"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": "001000000000002AAA"])
        var keyMoved = false
        RecordingQueueTarget.lookupResponder = { _ in keyMoved ? .success(["id": "001000000000002"]) : .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" { return .failure(self.restError(400)) }
            if call.label == "PATCH Account/001000000000002AAA" { keyMoved = true }
            return call.label == "PATCH Contact/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        XCTAssertTrue(labels().contains("PATCH Contact/acc1"), "the rename was sent and got its 404: \(labels())")
        XCTAssertFalse(labels().contains("RECREATE Contact"), "\(labels())")
    }

    func test_given404OnUpdate_whenRowReferencesLocalIdStillUnresolved_thenUpdateParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        let parent = try createAccount("parent")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": parent])
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
    }

    func test_givenParkedUpsertOfLocalRecord_whenDeleteQueuedWhileFirstUpdateInFlight_thenRefreshBeforeSecondUpdateNeedsNoLookup() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        let localId = try createAccount("acme", extra: ["ExtId__c": "ext-1"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400, ["error": "bad"])) }
        XCTAssertEqual(try runQueueSync(target: upsertTarget()).status, .done)
        RecordingQueueTarget.reset()
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        RecordingQueueTarget.lookupResponder = { _ in .success(["id": "001000000000009"]) }
        RecordingQueueTarget.onCall = { [self] call in
            if call.label == "PATCH Account/acc1" {
                try? syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
                RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }
            }
        }

        let sync = try runQueueSync(target: upsertTarget())

        XCTAssertEqual(sync.status, .done, "\(labels())")
        XCTAssertTrue(labels().contains("PATCH Account/acc2"), "\(labels())")
    }

    func test_given404OnUpdate_whenQueuedChangeWasRemappedBySyncDownButRowStillHoldsLocalId_thenRecreateUsesTheEntrysCurrentValue() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        let parent = try createAccount("parent")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": parent])
        // what a sync down that replaced the local parent does: the create entry and the row go, the queued change follows the saved record
        let entries = try queueEntries()
        let create = try XCTUnwrap(entries.first { $0["recordId"] as? String == parent })
        try store.remove(entryIds: [try XCTUnwrap(create[SmartStore.soupEntryId] as? NSNumber)], forSoupNamed: SyncQueue.soupName)
        try store.remove(entryIds: [try XCTUnwrap(try record(QueueSyncUpTests.accounts, parent)?[SmartStore.soupEntryId] as? NSNumber)], forSoupNamed: QueueSyncUpTests.accounts)
        var update = try XCTUnwrap(entries.first { $0["recordId"] as? String == "acc1" })
        update["changes"] = ["ParentId__c": "001000000000077AAA"]
        _ = try store.upsert(entries: [update], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        let recreate = try XCTUnwrap(RecordingQueueTarget.calls.first { $0.label == "RECREATE Account" }, "\(labels())")
        XCTAssertEqual(recreate.fields["ParentId__c"] as? String, "001000000000077AAA")
    }

    func test_given404OnUpdateAndLaterEntryReferencesUnsentCreate_whenOverwrite_thenUpdateParkedAndNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        let parent = try createAccount("parent")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId__c": parent])
        RecordingQueueTarget.responder = { call in
            if call.method == "POST" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "a reference to a create that is not sent yet: the record is not re-created unlinked: \(labels())")
        XCTAssertTrue(try queueEntries().contains { $0["recordId"] as? String == "acc1" && status($0) == "PARKED" })
    }

    func test_given404OnUpdateWhoseRowHoldsKeyOfParkedUpsert_whenOverwrite_thenNotRecreatedAndParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": "X"])
        // older upsert for X, rejected and parked
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "newer"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(labels().contains("RECREATE Account"), "re-creating the record would let the repaired older upsert overwrite the newer edit: \(labels())")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_given404OnUpdateWhoseRowHoldsKeyOfParkedUpsert_whenLaterEditOfOtherField_thenStillNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": "X", "Phone": "1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "newer"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Phone": "2"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        let sync = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c", "Phone"]))

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])
    }

    func test_given404OnUpdateAndLaterEntryAssigningPreciseExternalId_whenOverwrite_thenNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ExtId__c": "Y"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
    }

    func test_givenCreateWithLocalIdFields_whenExternalIdValueRead_thenOnlyExternalIdFieldMakesItPlain() throws {
        let target = accountsUpsertTarget()
        func entry(_ localIdFields: [String]) throws -> QueueEntry {
            var raw = SyncQueue.buildEntry(sequence: 1, soupName: QueueSyncUpTests.accounts, recordId: "local_1", sobjectType: "Account", kind: .create, changes: ["Name": "n", "ExtId__c": "001X", "ParentId": "001X"])
            raw[SmartStore.soupEntryId] = NSNumber(value: 1)
            raw[SyncQueue.localIdFieldsField] = localIdFields
            return try XCTUnwrap(QueueEntry(raw))
        }

        if case .none = target.externalIdValue(of: try entry(["ExtId__c"])) {} else { XCTFail("the external id held a local id: plain create") }
        if case .key(let key) = target.externalIdValue(of: try entry(["ParentId"])) { XCTAssertEqual(key, "001X") } else { XCTFail("a lookup-only reference stays an upsert") }
    }

    func test_given404OnUpdateAndRecordHasParkedEntry_whenOverwrite_thenNotRecreatedFromItsFields() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "accA", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "accB", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "accA", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "accB", changes: ["Name": "First"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "accB", changes: ["Name": "Second", "ParentId": "accA"])
        RecordingQueueTarget.responder = { call in
            if call.label == "PATCH Account/accA" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/accB" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(options: recreateOptions(.overwrite, fieldlist: ["Name", "ParentId"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "the row holds fields of a parked edit: \(labels())")
    }

    func test_given404OnUpdateWhoseRowHoldsNumericKeyOfParkedUpsert_whenOverwrite_thenNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": 0.00001])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": NSDecimalNumber(string: "0.00001")]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "newer"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" { return .failure(self.restError(400)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
    }

    func test_givenDeleteDroppedBySyncDownWhileInFlightAndRecordEditedAgain_whenDeleteSucceeds_thenRecordAndNewEditKept() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")
        RecordingQueueTarget.onCall = { [self] call in
            guard call.method == "DELETE" else { return }
            // An OVERWRITE sync down saved the record (dropping the entry), then the app edited it again
            try? store.performTransaction { transaction in
                do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
            }
            _ = try? store.upsert(entries: [["Id": "acc1", "Name": "fromServer", "attributes": ["type": "Account"], kSyncTargetLocal: false, kSyncTargetLocallyCreated: false, kSyncTargetLocallyUpdated: false, kSyncTargetLocallyDeleted: false]], forSoupNamed: QueueSyncUpTests.accounts, withExternalIdPath: "Id")
            try? syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "edited"])
        }

        _ = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        XCTAssertEqual(try queueEntries().count, 1, "the new edit stays queued")
        let rows = try store.query(using: QuerySpec.buildAllQuerySpec(soupName: QueueSyncUpTests.accounts, orderPath: "Id", order: .ascending, pageSize: 10), startingFromPageIndex: 0)
        XCTAssertEqual(rows.count, 1, "the record is not removed")
    }

    func test_givenMaxAttemptsOneAndUpsertFailing_whenLaterUpdateAssignsItsKeyToOtherRecord_thenDependantParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "K"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ExtId__c": "K", "Name": "n"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(503)) }
        RecordingQueueTarget.responder = { _ in .failure(self.restError(503)) }
        let target = accountsUpsertTarget()
        target.maxAttempts = 1

        let sync = try runQueueSync(target: target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED"])
    }

    func test_given404OnUpdateAndRowHoldsNumericExternalIdWithoutCanonicalKey_whenOverwrite_thenNotRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": 0.1234567890123456789])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "newer"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
    }

    func test_given404OnTheOnlyEntryAssigningExternalId_whenOverwrite_thenNotRecreatedWithThatKey() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ExtId__c": "X"])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
    }

    func test_givenRecreateInFlightAndEntryDroppedBySyncDown_whenRecreateSucceeds_thenNewEditNotRetargeted() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        RecordingQueueTarget.onCall = { [self] call in
            guard call.method == "RECREATE" else { return }
            // An OVERWRITE sync down saved the old row while the POST was in flight (dropping the update), then the app edited it again
            try? store.performTransaction { transaction in
                do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
            }
            try? syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "edited"])
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name"]))

        let entries = try queueEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?["recordId"] as? String, "acc1", "the new edit still targets the row it was queued for")
    }

    func test_givenUpdateDroppedWhileInFlight_whenItsPatchIsRejected_thenReplayGoesOnWithOtherEntries() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "y"])
        RecordingQueueTarget.onCall = { [self] call in
            guard call.label == "PATCH Account/acc1" else { return }
            try? store.performTransaction { transaction in
                do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
            }
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertTrue(labels().contains("PATCH Account/acc2"), "\(labels())")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenEntryRewrittenWhileInFlight_whenPatchRejected_thenParkedEntryKeepsRewrite() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        RecordingQueueTarget.onCall = { [self] call in
            guard call.label == "PATCH Account/acc1" else { return }
            // a sync down remapped a reference of the queued entry while its request was in flight
            guard var raw = try? queueEntries().first else { return }
            var changes = raw["changes"] as? [String: Any] ?? [:]
            changes["Name"] = "remapped"
            raw["changes"] = changes
            _ = try? store.upsert(entries: [raw], forSoupNamed: SyncQueue.soupName, withExternalIdPath: SmartStore.soupEntryId)
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.restError(400)) : .success(nil) }

        _ = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual((entry["changes"] as? [String: Any])?["Name"] as? String, "remapped", "the failure write keeps what a sync down wrote meanwhile")
        XCTAssertEqual(entry["status"] as? String, SyncQueue.Status.parked.rawValue)
    }

    func test_givenStopPolicyAndEntryDroppedWhileInFlight_whenItsPatchIsRejected_thenReplayGoesOnWithOtherEntries() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "y"])
        RecordingQueueTarget.onCall = { [self] call in
            guard call.label == "PATCH Account/acc1" else { return }
            try? store.performTransaction { transaction in
                do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
            }
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.restError(400)) : .success(nil) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertTrue(labels().contains("PATCH Account/acc2"), "\(labels())")
    }

    func test_givenCreateInFlightReplacedBySyncDown_whenPostReturnsOtherId_thenSavedRowNotRekeyed() throws {
        let localId = try createAccount("fresh")
        RecordingQueueTarget.onCall = { [self] call in
            guard call.method == "POST" else { return }
            // An OVERWRITE sync down matched the record by its custom key: the local row became 001S in place, the CREATE was dropped
            try? store.performTransaction { transaction in
                do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: [localId]) } catch { transaction.fail(with: error as NSError) }
            }
            if var row = try? allRecords(QueueSyncUpTests.accounts).first(where: { $0["Id"] as? String == localId }) {
                row["Id"] = "001S"
                for name in [kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted] { row[name] = false }
                _ = try? store.upsert(entries: [row], forSoupNamed: QueueSyncUpTests.accounts, withExternalIdPath: SmartStore.soupEntryId)
            }
            try? syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001S", changes: ["Name": "edited"])
        }

        _ = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        let ids = try allRecords(QueueSyncUpTests.accounts).compactMap { $0["Id"] as? String }
        XCTAssertEqual(ids, ["001S"], "the row the sync down saved keeps its id")
        XCTAssertEqual(try queueEntries().map { $0["recordId"] as? String }, ["001S"])
    }

    func test_given404OnUpdateWhoseEntryWasDroppedMeanwhile_whenRecoveryStarts_thenNothingRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        RecordingQueueTarget.onCall = { [self] call in
            // a sync down overwrote the record while the update was in flight: its entries are gone
            if call.objectId == "acc1" {
                try? store.performTransaction { transaction in
                    do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
                }
            }
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        let sync = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"], "no re-create from the replacement row")
    }

    func test_given404OnUpdateAndLaterEntryAssigningImpreciseExternalId_whenOverwrite_thenNotRecreatedWithRoundedValue() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ExtId__c": NSDecimalNumber(string: "1234567890123456789.5")])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "the rounded external id must not be posted: \(labels())")
    }

    func test_givenStopRequestedWhileUpdateInFlight_when404_thenNoRecreate() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectId == "acc1" { syncManager.stop() }
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        let sync = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        XCTAssertEqual(sync.status, .stopped)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        XCTAssertEqual(try queueEntries().count, 1)
    }

    func test_given404OnUpdateOfFieldCleared_whenRecreated_thenNullSentExplicitly() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "Phone": "123"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Phone": NSNull()])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        let sync = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        let recreate = try XCTUnwrap(RecordingQueueTarget.calls.first { $0.method == "RECREATE" })
        XCTAssertTrue(recreate.fields["Phone"] is NSNull, "a cleared field is sent as an explicit null: \(recreate.fields)")
    }

    func test_givenRejectedUpdateWhoseEntriesWereDroppedMeanwhile_whenDependantPending_thenDependantStillSent() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "c1", type: "Contact", fields: ["LastName": "c"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "x"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "c1", changes: ["AccountId": "acc1"])
        RecordingQueueTarget.onCall = { [self] call in
            if call.objectId == "acc1" {
                try? store.performTransaction { transaction in
                    do { try SyncQueue.dropEntries(in: transaction, soupName: QueueSyncUpTests.accounts, ids: ["acc1"]) } catch { transaction.fail(with: error as NSError) }
                }
            }
        }
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.restError(400)) : .success(nil) }

        let sync = try runQueueSync(target: RecordingQueueTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "LastName", "AccountId"]))

        XCTAssertEqual(sync.status, .done)
        XCTAssertTrue(labels().contains("PATCH Contact/c1"), "the entry that blocked it is gone: the dependant is sent, not parked: \(labels())")
    }

    func test_givenInconclusiveUpsertDestination_when404OnUpdateWithServerIdInBody_thenParkedNotRecreated() throws {
        let target = accountsUpsertTarget()
        RecordingQueueTarget.upsertCreates = false
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(300)) }
        RecordingQueueTarget.responder = { call in
            if call.method == "UPSERT" { return .failure(self.restError(300)) }
            return call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil)
        }
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "e1"]))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ParentId": "001000000000001AAA"])

        _ = try runQueueSync(target: target, options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c", "ParentId"]))

        XCTAssertFalse(labels().contains("RECREATE Account"), "an unresolved destination may hold the referenced id: \(labels())")
    }

    func test_given404OnUpdateOfExternalIdCleared_whenRecreated_thenNullSentExplicitly() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["ExtId__c": NSNull()])
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        _ = try runQueueSync(target: accountsUpsertTarget(), options: recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"]))

        let recreate = try XCTUnwrap(RecordingQueueTarget.calls.first { $0.method == "RECREATE" }, "\(labels())")
        XCTAssertTrue(recreate.fields["ExtId__c"] is NSNull, "\(recreate.fields)")
    }

    func test_given404OnUpdateRecreated_whenLaterCreateUsesOldServerIdAsExternalId_thenStillSentAsUpsert() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("other", extra: ["ExtId__c": "acc1"]))
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }
        let target = RecordingQueueTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try runQueueSync(target: target, options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.map { $0.method }, ["PATCH", "RECREATE", "UPSERT"], "an old server id is a valid external id: the create stays an upsert")
        XCTAssertEqual(RecordingQueueTarget.calls[2].externalId, "acc1", "the upsert key stays the original value: the re-created record's id does not replace it")
    }

    func test_givenRejectedUpsertAndRecordGone_whenEditAssignsItsExternalId_thenNoRecreateAndLaterEditWinsAfterRetry() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001B", type: "Account", fields: ["Name": "b"])
        // U: a local upsert that will be rejected; its destination lookup answers 404 (nothing there yet)
        _ = try syncManager.createLocal(soupName: QueueSyncUpTests.accounts, record: newAccount("older", extra: ["ExtId__c": "X"]))
        // Only assigns the external id of U to B: sent, B is gone (404): not re-created, parked behind U
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001B", changes: ["ExtId__c": "X"])
        // Newer edit of B
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001B", changes: ["Name": "newer"])
        RecordingQueueTarget.lookupResponder = { _ in .failure(self.restError(404)) }
        RecordingQueueTarget.responder = { call in
            if call.label == "PATCH Account/001B" { return .failure(self.notFound()) }
            return call.method == "UPSERT" ? .failure(self.restError(400)) : .success(nil)
        }
        let options = recreateOptions(.overwrite, fieldlist: ["Name", "ExtId__c"])

        let first = try runQueueSync(target: accountsUpsertTarget(), options: options)

        XCTAssertEqual(first.status, .done)
        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED", "PARKED", "PARKED"])

        // U repaired and unparked: sent first, the edits of B follow in order, the newer one last
        RecordingQueueTarget.reset()
        try SyncQueue.unpark(store: store)
        let second = try runQueueSync(target: accountsUpsertTarget(), options: options)

        XCTAssertEqual(second.status, .done)
        let sent = RecordingQueueTarget.calls.filter { $0.method != "LOOKUP" }
        XCTAssertEqual(sent.first?.label, "UPSERT Account")
        XCTAssertEqual(sent.last?.fields["Name"] as? String, "newer")
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_given404OnUpdateOfDependantWhoseParentWasRecreated_whenSynced_thenRecreateCarriesNewParentId() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try seedServerRecord(QueueSyncUpTests.contacts, id: "con1", type: "Contact", fields: ["Name": "c", "ExtId__c": "acc1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "con1", changes: ["Name": "c1"])
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.notFound("ENTITY_IS_DELETED")) : .success(nil) }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "RECREATE Account", "PATCH Contact/con1", "RECREATE Contact"])
        XCTAssertEqual(RecordingQueueTarget.calls[3].fields["ExtId__c"] as? String, "srv_1", "a reference to a record re-created in this run carries its new id")
    }

    func test_given404OnUpdateAndRowRemovedWhileInFlight_whenSynced_thenNoRecreateSentAndEntryParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in
            guard call.method == "PATCH" else { return .success(nil) }
            // the row disappears while the request is in flight
            if let row = try? self.allRecords(QueueSyncUpTests.accounts).first, let entryId = row[SmartStore.soupEntryId] as? NSNumber {
                try? self.store.remove(entryIds: [entryId], forSoupNamed: QueueSyncUpTests.accounts)
            }
            return .failure(self.notFound())
        }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"], "no re-create of a record that is not in the store (no empty POST)")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    func test_given404OnUpdateWithOverwriteAndNoFieldlist_whenSynced_thenParkedWithExplicitError() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a2"])
        RecordingQueueTarget.responder = { _ in .failure(self.notFound()) }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertTrue("\(entries[0]["lastError"] ?? "")".contains("no fieldlist"))
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
    }

    func test_given404OnUpdateAndRejectedRecreate_whenSynced_thenParkedLikeAnyRejection() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.notFound()) : .failure(self.restError(400, ["error": "create rejected"])) }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "RECREATE Account"])
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED"])
        XCTAssertEqual(entries[0]["attempts"] as? Int, 1)
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, "acc1"), "the record keeps its id")
    }

    func test_given404OnUpdateAndAnotherPendingEntryOfRecord_whenOverwrite_thenNotRecreatedAndParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: "acc1")
        RecordingQueueTarget.responder = { call in call.label == "PATCH Account/acc1" ? .failure(self.notFound()) : .success(nil) }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertFalse(labels().contains("RECREATE Account"), "\(labels())")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PARKED", "PARKED"])
        XCTAssertTrue("\(entries[0]["lastError"] ?? "")".contains("other queue entries"), "\(entries[0])")
    }

    func test_given404OnUpdateWithStopPolicy_whenLeaveIfChanged_thenParkedAndSyncDone() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.notFound()) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, options: recreateOptions(.leaveIfChanged))

        XCTAssertEqual(sync.status, .done, "a vanished record is parked even under STOP")
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    func test_given404OnUpdateWithStopPolicy_whenOverwriteWithoutFieldlist_thenParkedAndSyncDone() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.notFound()) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, options: recreateOptions(.overwrite, fieldlist: []))

        XCTAssertEqual(sync.status, .done, "a vanished record is parked even under STOP")
        XCTAssertEqual(labels(), ["PATCH Account/acc1"])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    func test_givenErrorBody_whenIsRecordGone_thenMatchesOnErrorCodeFieldOnly() {
        XCTAssertTrue(QueueSyncUpTarget.isRecordGone(notFound("NOT_FOUND")))
        XCTAssertTrue(QueueSyncUpTarget.isRecordGone(notFound("ENTITY_IS_DELETED")))
        XCTAssertFalse(QueueSyncUpTarget.isRecordGone(notFound("INVALID_TYPE")))
        let textOnly = restError(404, ["error": [["errorCode": "INVALID_TYPE", "message": "\"NOT_FOUND\" and \"ENTITY_IS_DELETED\" in the text"]]])
        XCTAssertFalse(QueueSyncUpTarget.isRecordGone(textOnly), "the words in a message are not an error code")
        XCTAssertFalse(QueueSyncUpTarget.isRecordGone(restError(404, ["error": "NOT_FOUND"])))
        XCTAssertFalse(QueueSyncUpTarget.isRecordGone(restError(400, ["error": [["errorCode": "NOT_FOUND"]]])), "only a 404")
    }

    func test_given404WithOtherErrorCode_whenSynced_thenPlainPermanentErrorParked() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.notFound("INVALID_TYPE")) }

        let sync = try runQueueSync(options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1"], "no re-create: the record may still exist")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
        XCTAssertNotNil(try record(QueueSyncUpTests.accounts, "acc1"))
    }

    func test_given404OnUpdateWithStopPolicy_whenSyncedWithOverwrite_thenRecreatedLikeUnderPark() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.notFound()) : .success(nil) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let sync = try runQueueSync(target: target, options: recreateOptions())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "RECREATE Account"])
    }

    func test_given404AndLeaveIfChangedAndFieldlist_whenReSyncedByNameAndId_thenModeKeptAndNeverRecreated() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.notFound()) }
        let first = try runQueueSync(name: "q", options: recreateOptions(.leaveIfChanged))
        try SyncQueue.unpark(store: store)

        let byName = try reSync(name: "q")
        try SyncQueue.unpark(store: store)
        let byId = try reSync(id: Int(first.syncId))

        XCTAssertEqual(byName.status, .done)
        XCTAssertEqual(byId.status, .done)
        XCTAssertEqual(byName.mergeMode, .leaveIfChanged)
        XCTAssertEqual(byId.mergeMode, .leaveIfChanged)
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "PATCH Account/acc1", "PATCH Account/acc1"], "never re-created")
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    func test_given404AndOverwriteAndFieldlist_whenReSyncedByNameAndId_thenFieldlistAndModeKept() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.notFound()) : .failure(self.restError(400)) }
        let first = try runQueueSync(name: "q", options: recreateOptions(fieldlist: ["Name"]))
        XCTAssertEqual(labels(), ["PATCH Account/acc1", "RECREATE Account"])
        try SyncQueue.unpark(store: store)
        RecordingQueueTarget.responder = { call in call.method == "PATCH" ? .failure(self.notFound()) : .success(nil) }

        let byName = try reSync(name: "q")

        XCTAssertEqual(byName.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.last?.label, "RECREATE Account")
        XCTAssertEqual(RecordingQueueTarget.calls.last?.fields, ["Name": "a1"] as NSDictionary, "the fieldlist of the first run is kept")
        XCTAssertEqual(try queueEntries().count, 0)

        // by id: same persisted state
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc2", type: "Account", fields: ["Name": "b", "Phone": "p"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc2", changes: ["Name": "b1"])
        let byId = try reSync(id: Int(first.syncId))
        XCTAssertEqual(byId.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.last?.fields, ["Name": "b1"] as NSDictionary)
    }

    // MARK: options of the target

    func test_givenOptions_whenSerializedAndRebuilt_thenKeptAndMissingKeysMeanDefaults() throws {
        let target = try QueueSyncUpTarget(onPermanentError: .stop, maxAttempts: 3)

        let dict = target.asDict()
        let rebuilt = try XCTUnwrap(SyncUpTarget.build(dict: dict as? [AnyHashable: Any]) as? QueueSyncUpTarget)

        XCTAssertEqual(dict["onPermanentError"] as? String, "STOP")
        XCTAssertEqual(dict["maxAttempts"] as? Int, 3)
        XCTAssertEqual(rebuilt.onPermanentError, .stop)
        XCTAssertEqual(rebuilt.maxAttempts, 3)
        let defaults = QueueSyncUpTarget(dict: [:])
        XCTAssertEqual(defaults.onPermanentError, .park)
        XCTAssertEqual(defaults.maxAttempts, 0)
        XCTAssertThrowsError(try QueueSyncUpTarget(maxAttempts: -1))
    }

    func test_givenInvalidPersistedOptions_whenLoaded_thenDefaultsAndTargetLoads() {
        for dict: [AnyHashable: Any] in [["onPermanentError": "BOGUS", "maxAttempts": -2], ["onPermanentError": 3, "maxAttempts": "x"], ["maxAttempts": 2.5], ["maxAttempts": true]] {
            let target = QueueSyncUpTarget(dict: dict)
            XCTAssertEqual(target.onPermanentError, .park, "\(dict)")
            XCTAssertEqual(target.maxAttempts, 0, "\(dict)")
        }
    }

    func test_givenMaxAttemptsAsIntLongAndNSNumber_whenLoaded_thenAccepted() {
        XCTAssertEqual(QueueSyncUpTarget(dict: ["maxAttempts": 3]).maxAttempts, 3)
        XCTAssertEqual(QueueSyncUpTarget(dict: ["maxAttempts": Int64(4)]).maxAttempts, 4)
        XCTAssertEqual(QueueSyncUpTarget(dict: ["maxAttempts": NSNumber(value: 5)]).maxAttempts, 5)
        XCTAssertEqual(QueueSyncUpTarget(dict: ["maxAttempts": NSNumber(value: 6.0)]).maxAttempts, 6)
        XCTAssertEqual(QueueSyncUpTarget(dict: ["onPermanentError": "STOP"]).onPermanentError, .stop)
    }

    func test_givenStopPolicy_whenReSyncedByNameAndId_thenPolicyKept() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        let target = RecordingQueueTarget()
        target.onPermanentError = .stop

        let first = try runQueueSync(target: target, name: "q")
        let byName = try reSync(name: "q")
        let byId = try reSync(id: Int(first.syncId))

        XCTAssertEqual([first.status, byName.status, byId.status], [.failed, .failed, .failed])
        let entry = try XCTUnwrap(try queueEntries().first)
        XCTAssertEqual(status(entry), "PENDING")
        XCTAssertEqual(entry["attempts"] as? Int, 3)
    }

    func test_givenMaxAttempts_whenReSyncedByName_thenKept() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "acc1", type: "Account", fields: ["Name": "a"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "acc1", changes: ["Name": "a1"])
        RecordingQueueTarget.responder = { _ in .failure(self.restError(503)) }
        let target = RecordingQueueTarget()
        target.maxAttempts = 2

        _ = try runQueueSync(target: target, name: "q")
        let second = try reSync(name: "q")

        XCTAssertEqual(second.status, .failed)
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
    }

    // MARK: parent links: replay of parentRef trees

    private func createContact(_ name: String, parent: LocalParent) throws -> String {
        let saved = try syncManager.createLocal(soupName: QueueSyncUpTests.contacts, record: newContact(name), parent: parent)
        return try XCTUnwrap(saved["Id"] as? String)
    }

    private func accountParent(_ id: String) -> LocalParent {
        return LocalParent(soupName: QueueSyncUpTests.accounts, id: id, referenceField: "AccountId")
    }

    private func contactParent(_ id: String) -> LocalParent {
        return LocalParent(soupName: QueueSyncUpTests.contacts, id: id, referenceField: "ReportsToId")
    }

    func test_givenParentChildAndGrandchildWrittenInSeparateCalls_whenSynced_thenReplayedInOrderWithEachReferenceRemappedBeforeTheDependantIsSent() throws {
        let account = try createAccount("acme")
        let child = try createContact("child", parent: accountParent(account))
        let grandchild = try createContact("grandchild", parent: contactParent(child))
        var seen: [(parentRef: String?, reference: Any?, row: Any?)] = []
        RecordingQueueTarget.onCall = { [self] call in
            guard call.objectType == "Contact" else { return }
            let name = call.fields["LastName"] as? String
            let entry = try? queueEntries().first { ($0["changes"] as? [String: Any])?["LastName"] as? String == name }
            let row = try? contactRow(name ?? "")
            seen.append((entry?["parentRef"] as? String, (entry?["changes"] as? [String: Any])?["AccountId"] ?? (entry?["changes"] as? [String: Any])?["ReportsToId"],
                         row?["AccountId"] ?? row?["ReportsToId"]))
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact", "POST Contact"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["ReportsToId"] as? String, "srv_2")
        XCTAssertEqual(seen.map { $0.parentRef }, ["srv_1", "srv_2"], "the entry of the dependant holds the server id when it is sent")
        XCTAssertEqual(seen.map { $0.reference as? String }, ["srv_1", "srv_2"])
        XCTAssertEqual(seen.map { $0.row as? String }, ["srv_1", "srv_2"], "and so does its row")
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, account))
        _ = grandchild
    }

    func test_givenServerIdsOf15And18Characters_whenTreeSynced_thenReferencesAreRemappedToTheReturnedIds() throws {
        let account = try createAccount("acme")
        let child = try createContact("child", parent: accountParent(account))
        _ = try createContact("grandchild", parent: contactParent(child))
        RecordingQueueTarget.responder = { call in
            switch call.fields["LastName"] as? String {
            case nil: return .success(["id": "001000000000001", "success": true])
            case "child": return .success(["id": "003000000000002AAA", "success": true])
            default: return .success(["id": "003000000000003AAA", "success": true])
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields["AccountId"] as? String, "001000000000001")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["ReportsToId"] as? String, "003000000000002AAA")
        XCTAssertTrue(try queueEntries().isEmpty)
        XCTAssertEqual(try allRecords(QueueSyncUpTests.contacts).compactMap { $0["Id"] as? String }.sorted(), ["003000000000002AAA", "003000000000003AAA"])
    }

    func test_givenUpdatedServerParentWithNewChildAndGrandchildAndAChildUpdate_whenSynced_thenReplayedInSequenceOrder() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001000000000001AAA", type: "Account", fields: ["Name": "server"])
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001000000000001AAA", changes: ["Name": "edited"])
        let child = try createContact("child", parent: accountParent("001000000000001AAA"))
        _ = try createContact("grandchild", parent: contactParent(child))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: child, changes: ["Phone": "1"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["PATCH Account/001000000000001AAA", "POST Contact", "POST Contact", "PATCH Contact/srv_1"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields["AccountId"] as? String, "001000000000001AAA")
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["ReportsToId"] as? String, "srv_1")
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenServerParentWithChildThenLaterUpdateOfParent_whenSynced_thenUpdateSentAfterChildCreate() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001000000000001AAA", type: "Account", fields: ["Name": "server"])
        _ = try createContact("child", parent: accountParent("001000000000001AAA"))
        try syncManager.updateLocal(soupName: QueueSyncUpTests.accounts, id: "001000000000001AAA", changes: ["Name": "later"])

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Contact", "PATCH Account/001000000000001AAA"])
        XCTAssertTrue(try queueEntries().isEmpty)
    }

    func test_givenRejectedCreateWithoutDescendants_whenDeleteLocalAndSynced_thenRemovedAtOnceAndNoRequest() throws {
        let rejected = try createAccount("rejected")
        _ = try createAccount("fine")
        RecordingQueueTarget.responder = { call in call.fields["Name"] as? String == "rejected" ? .failure(self.restError(400)) : .success(nil) }
        _ = try runQueueSync()
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PARKED"])
        let before = RecordingQueueTarget.calls.count

        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: rejected)

        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, rejected))
        let sync = try runQueueSync()
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(RecordingQueueTarget.calls.count, before, "no request")
    }

    // MARK: deleteLocal while the CREATE request is in flight

    private var inFlightIds: Set<NSNumber> { return QueueInFlightCreates.entryIds(store: ObjectIdentifier(syncManager.store)) }

    func test_givenCreateInFlight_whenDeleteLocalThenCreateSucceeds_thenDeleteQueuedRemappedAndReplayed() throws {
        let localId = try createAccount("acme")
        var returned: [String: Any]?
        RecordingQueueTarget.onCall = { [self] call in
            guard call.method == "POST" else { return }
            XCTAssertEqual(inFlightIds.count, 1)
            returned = try? syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        }

        let sync = try runQueueSync()

        XCTAssertEqual(returned?[kSyncTargetLocallyDeleted] as? Bool, true, "the record is flagged, as before the cascade")
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "the DELETE was appended after the run took its snapshot of the queue: the next run sends it")
        let pending = try queueEntries()
        XCTAssertEqual(pending.map { $0["kind"] as? String }, ["DELETE"])
        XCTAssertEqual(pending.first?["recordId"] as? String, "srv_1", "the DELETE is remapped to the server id")
        let row = try XCTUnwrap(try record(QueueSyncUpTests.accounts, "srv_1"))
        XCTAssertEqual(flag(row, kSyncTargetLocallyDeleted), true)
        XCTAssertTrue(inFlightIds.isEmpty)

        XCTAssertEqual(try runQueueSync().status, .done)

        XCTAssertEqual(labels(), ["POST Account", "DELETE Account/srv_1"])
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 0)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenRootCreateInFlightWithChild_whenDeleteLocalOfRoot_thenFallbackAndChildUntouched() throws {
        let account = try createAccount("acme")
        let child = try createContact("child", parent: accountParent(account))
        var childEntriesDuringCall = 0
        var childRowDuringCall = false
        RecordingQueueTarget.onCall = { [self] call in
            guard call.method == "POST", call.objectType == "Account" else { return }
            _ = try? syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: account)
            childEntriesDuringCall = ((try? queueEntries()) ?? []).filter { $0["recordId"] as? String == child }.count
            childRowDuringCall = ((try? contactRow("child")) ?? nil) != nil
        }

        let sync = try runQueueSync()

        XCTAssertEqual(childEntriesDuringCall, 1)
        XCTAssertTrue(childRowDuringCall)
        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact"])
        XCTAssertEqual(RecordingQueueTarget.calls[1].fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(try queueEntries().map { $0["kind"] as? String }, ["DELETE"], "the DELETE queued meanwhile waits for the next run")
        XCTAssertEqual(try queueEntries().first?["recordId"] as? String, "srv_1")
        XCTAssertNotNil(try record(QueueSyncUpTests.contacts, "srv_2"), "the child was sent and kept")

        XCTAssertEqual(try runQueueSync().status, .done)
        XCTAssertEqual(labels(), ["POST Account", "POST Contact", "DELETE Account/srv_1"])
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenDescendantCreateInFlight_whenDeleteLocalOfItsUnsentRoot_thenWholeCallFallsBackWithoutPartialCascade() throws {
        let account = try createAccount("acme")
        let child = try createContact("child", parent: accountParent(account))
        let grandchild = try createContact("grandchild", parent: contactParent(child))
        let childEntry = try XCTUnwrap(try queueEntries().first { $0["recordId"] as? String == child }?["sequence"] as? Int)
        // the registry as the replay leaves it while the request of the child is in flight
        QueueInFlightCreates.register(NSNumber(value: childEntry), store: ObjectIdentifier(syncManager.store))
        defer { QueueInFlightCreates.unregister(NSNumber(value: childEntry), store: ObjectIdentifier(syncManager.store)) }

        let returned = try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: account)

        XCTAssertEqual(returned[kSyncTargetLocallyDeleted] as? Bool, true)
        XCTAssertEqual(try queueEntries().compactMap { $0["recordId"] as? String }, [account, child, grandchild, account])
        XCTAssertEqual(try queueEntries().last?["kind"] as? String, "DELETE")
        XCTAssertNotNil(try contactRow("child"))
        XCTAssertNotNil(try contactRow("grandchild"))
    }

    func test_givenDeleteLocalCommittingJustBeforeTheCreateIsRegistered_whenSynced_thenCreateNotSent() throws {
        let localId = try createAccount("acme")
        QueueSyncUpTask.beforeCreateRegistered = { [self] _ in
            _ = try? syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: localId)
        }
        defer { QueueSyncUpTask.beforeCreateRegistered = nil }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), [], "the entry was removed before the registration: nothing is sent")
        XCTAssertEqual(try queueEntries().count, 0)
        XCTAssertNil(try record(QueueSyncUpTests.accounts, localId))
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenFailingReplay_whenTerminalStatusPublished_thenCreateAlreadyUnregistered() throws {
        _ = try createAccount("acme")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(503)) }
        let expectation = self.expectation(description: "failed")
        var seenAtTerminal: Set<NSNumber>?
        let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite)
        _ = try syncManager.syncUp(target: RecordingQueueTarget(), options: options, soupName: SyncQueue.soupName, syncName: nil) { [self] sync in
            if sync.status == .failed && seenAtTerminal == nil {
                seenAtTerminal = inFlightIds
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)

        XCTAssertEqual(seenAtTerminal, [], "the registration is gone before the status is published and the next replay can start")
    }

    func test_givenRereadBeforeCreateFails_whenSynced_thenSyncFailsNothingSentEntriesPendingRegistryEmpty() throws {
        let account = try createAccount("acme")
        _ = try createContact("child", parent: accountParent(account))
        QueueSyncUpTask.createRereadFault = { NSError(domain: "test", code: 1) }
        defer { QueueSyncUpTask.createRereadFault = nil }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), [], "no request, the child is not sent with the local parent id either")
        let entries = try queueEntries()
        XCTAssertEqual(entries.map { status($0) }, ["PENDING", "PENDING"])
        XCTAssertEqual(entries.map { $0["attempts"] as? Int }, [0, 0])
        XCTAssertNil(entries[0]["lastError"])
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenRereadBeforeSingleCreateFails_whenSynced_thenNotReportedDone() throws {
        _ = try createAccount("acme")
        QueueSyncUpTask.createRereadFault = { NSError(domain: "test", code: 1) }
        defer { QueueSyncUpTask.createRereadFault = nil }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(labels(), [])
        XCTAssertEqual(try queueEntries().map { status($0) }, ["PENDING"])
        XCTAssertTrue(inFlightIds.isEmpty)
    }

    func test_givenCreateInFlight_whenDeleteLocalOfAnotherUnsentRecord_thenItStillCascades() throws {
        _ = try createAccount("first")
        let other = try createAccount("second")
        RecordingQueueTarget.onCall = { [self] call in
            if call.fields["Name"] as? String == "first" {
                _ = try? syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: other)
            }
        }

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account"], "the CREATE that never started was removed at write time")
        XCTAssertEqual(try allRecords(QueueSyncUpTests.accounts).count, 1)
        XCTAssertEqual(try queueEntries().count, 0)
    }

    func test_givenCreateRejectedOrFailing_whenSynced_thenInFlightRegistryClearedAfterEach() throws {
        _ = try createAccount("rejected")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(400)) }
        XCTAssertEqual(try runQueueSync().status, .done)
        XCTAssertTrue(inFlightIds.isEmpty, "after a rejection")

        _ = try createAccount("transport")
        RecordingQueueTarget.responder = { _ in .failure(self.restError(503)) }
        XCTAssertEqual(try runQueueSync().status, .failed)
        XCTAssertTrue(inFlightIds.isEmpty, "after a transport error")

        RecordingQueueTarget.responder = { _ in .success(nil) }
        XCTAssertEqual(try runQueueSync().status, .done)
        XCTAssertTrue(inFlightIds.isEmpty, "after a success")
    }

    func test_givenNewParentAndUpdateOfAnExistingChildAndNewGrandchild_whenSynced_thenReplayedInSequenceOrder() throws {
        try seedServerRecord(QueueSyncUpTests.accounts, id: "001000000000009AAA", type: "Account")
        try seedServerRecord(QueueSyncUpTests.contacts, id: "003000000000009AAA", type: "Contact", fields: ["AccountId": "001000000000009AAA", "LastName": "old"])
        let account = try createAccount("acme")
        try syncManager.updateLocal(soupName: QueueSyncUpTests.contacts, id: "003000000000009AAA", changes: ["Phone": "2"])
        let child = try createContact("child", parent: accountParent(account))
        _ = try createContact("grandchild", parent: contactParent(child))

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(labels(), ["POST Account", "PATCH Contact/003000000000009AAA", "POST Contact", "POST Contact"])
        XCTAssertEqual(RecordingQueueTarget.calls[2].fields["AccountId"] as? String, "srv_1")
        XCTAssertEqual(RecordingQueueTarget.calls[3].fields["ReportsToId"] as? String, "srv_2")
    }

    func test_givenParentAcceptedWithoutIdInARealReplay_whenParentDeleted_thenDeleteQueuedAndChildrenKept() throws {
        let account = try createAccount("acme")
        let child = try createContact("child", parent: accountParent(account))
        RecordingQueueTarget.responder = { call in call.objectType == "Account" ? .success([:]) : .success(nil) }
        let sync = try runQueueSync()
        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(try queueEntries().first?[SyncQueue.acceptedUnresolvedField] as? Bool, true)

        let returned = try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: account)

        XCTAssertEqual(flag(returned, kSyncTargetLocallyDeleted), true)
        XCTAssertEqual(try queueEntries().compactMap { $0["recordId"] as? String }, [account, child, account])
        XCTAssertEqual(try queueEntries().last?["kind"] as? String, "DELETE")
        XCTAssertNotNil(try record(QueueSyncUpTests.contacts, child))
    }

    func test_givenCascadedTree_whenSynced_thenNothingIsSent() throws {
        let account = try createAccount("acme")
        let child = try createContact("child", parent: accountParent(account))
        _ = try createContact("grandchild", parent: contactParent(child))
        try syncManager.deleteLocal(soupName: QueueSyncUpTests.accounts, id: account)

        let sync = try runQueueSync()

        XCTAssertEqual(sync.status, .done)
        XCTAssertTrue(RecordingQueueTarget.calls.isEmpty)
        XCTAssertTrue(try allRecords(QueueSyncUpTests.accounts).isEmpty)
        XCTAssertTrue(try allRecords(QueueSyncUpTests.contacts).isEmpty)
    }
}


/// Exercises the real request building of `QueueSyncUpTarget` (no override of the request helpers): the REST client
/// is replaced by a stub that records the requests and answers them.
class QueueSyncUpRequestTests: XCTestCase {
    private typealias FailBlock = @convention(block) (Any?, NSError?, URLResponse?) -> Void
    private typealias SuccessBlock = @convention(block) (Any?, URLResponse?) -> Void
    private typealias SendBlock = @convention(block) (AnyObject, AnyObject?, @escaping FailBlock, @escaping SuccessBlock) -> Void

    private static let storeName = "QueueSyncUpRequestTests"
    private static let accounts = "accounts"
    private let selector = NSSelectorFromString("send:failureBlock:successBlock:")

    private var store: SmartStore!
    private var syncManager: SyncManager!
    private var originalImp: IMP?
    private var originalUser: UserAccount?
    private var requests: [(method: RestRequest.Method, path: String, query: [String: Any], body: [String: Any]?)] = []
    private var answer: (RestRequest) -> (Any?, NSError?) = { _ in (nil, nil) }

    override func setUpWithError() throws {
        SmartStore.removeSharedGlobal(withName: QueueSyncUpRequestTests.storeName)
        // the REST client only exists for a logged in user; the requests are never sent over the network
        originalUser = UserAccountManager.shared.currentUserAccount
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "queue-sync-up-request-tests", clientId: "fakeClientId", encrypted: true))
        credentials.setValue("queueSyncUpRequestTestsUser", forKey: "userId")
        credentials.setValue("queueSyncUpRequestTestsOrg", forKey: "organizationId")
        let user = UserAccount(credentials: credentials)
        user.setValue(UserAccount.LoginState.loggedIn.rawValue, forKey: "loginState")
        UserAccountManager.shared.currentUserAccount = user
        store = try XCTUnwrap(SmartStore.sharedGlobal(withName: QueueSyncUpRequestTests.storeName))
        let paths = ["Id", kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]
        try store.registerSoup(withName: QueueSyncUpRequestTests.accounts, withIndices: paths.compactMap { SoupIndex(path: $0, indexType: kSoupIndexTypeString, columnName: nil) })
        syncManager = try XCTUnwrap(SyncManager.sharedInstance(store: store))
        let method = try XCTUnwrap(class_getInstanceMethod(RestClient.self, selector))
        originalImp = method_getImplementation(method)
        let block: SendBlock = { [unowned self] _, requestObject, failure, success in
            guard let request = requestObject as? RestRequest else { return failure(nil, NSError(domain: "test", code: 1), nil) }
            let body = request.value(forKey: "requestBodyAsDictionary") as? [String: Any]
            requests.append((request.method, request.path, request.queryParams as? [String: Any] ?? [:], body))
            let (response, error) = answer(request)
            if let error = error { failure(response, error, nil) } else { success(response, nil) }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    override func tearDown() {
        if let imp = originalImp, let method = class_getInstanceMethod(RestClient.self, selector) {
            method_setImplementation(method, imp)
        }
        SyncManager.removeSharedInstance(store: store)
        SmartStore.removeSharedGlobal(withName: QueueSyncUpRequestTests.storeName)
        UserAccountManager.shared.currentUserAccount = originalUser
        super.tearDown()
    }

    private func run(_ target: QueueSyncUpTarget) throws -> SyncState {
        let expectation = self.expectation(description: "sync finished")
        var finished = false
        let started = try syncManager.syncUp(target: target, options: SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite), soupName: SyncQueue.soupName, syncName: nil) { sync in
            if (sync.status == .done || sync.status == .failed) && !finished {
                finished = true
                expectation.fulfill()
            }
        }
        wait(for: [expectation], timeout: 30)
        return try XCTUnwrap(syncManager.syncStatus(forId: NSNumber(value: try XCTUnwrap(started).syncId)))
    }

    private func seedServerRecord(_ id: String) throws {
        let record: [String: Any] = ["Id": id, "attributes": ["type": "Account"], "Name": "a",
                                     kSyncTargetLocal: false, kSyncTargetLocallyCreated: false, kSyncTargetLocallyUpdated: false, kSyncTargetLocallyDeleted: false]
        _ = store.upsert(entries: [record], forSoupNamed: QueueSyncUpRequestTests.accounts)
    }

    func test_givenCreateUpdateDelete_whenSynced_thenPostPatchDeleteRequestsWithChangesOnly() throws {
        try seedServerRecord("001A")
        try seedServerRecord("001B")
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new"])
        try syncManager.updateLocal(soupName: QueueSyncUpRequestTests.accounts, id: "001A", changes: ["Name": "changed"])
        try syncManager.deleteLocal(soupName: QueueSyncUpRequestTests.accounts, id: "001B")
        answer = { request in request.method == .POST ? (["id": "001N", "success": true], nil) : (nil, nil) }

        let sync = try run(QueueSyncUpTarget())

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.POST, .PATCH, .DELETE])
        XCTAssertTrue(requests[0].path.hasSuffix("/sobjects/Account"), requests[0].path)
        XCTAssertEqual(requests[0].body as? [String: String], ["Name": "new"])
        XCTAssertTrue(requests[1].path.hasSuffix("/sobjects/Account/001A"), requests[1].path)
        XCTAssertEqual(requests[1].body as? [String: String], ["Name": "changed"])
        XCTAssertTrue(requests[2].path.hasSuffix("/sobjects/Account/001B"), requests[2].path)
    }

    func test_givenUpsertAnswers204_whenSynced_thenPathsHaveEncodedExternalIdAndLookupGetsId() throws {
        let externalId = "a/b?c#d e%f"
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": externalId])
        answer = { request in
            request.method == .GET ? (["attributes": ["type": "Account"], "Id": "001X"], nil) : (nil, nil)
        }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.PATCH, .GET])
        let encoded = "a%2Fb%3Fc%23d%20e%25f"
        XCTAssertTrue(requests[0].path.hasSuffix("/sobjects/Account/ExtId__c/\(encoded)"), requests[0].path)
        XCTAssertEqual(requests[0].body as? [String: String], ["Name": "new"], "the server refuses the external id field in the upsert body")
        XCTAssertTrue(requests[1].path.hasSuffix("/sobjects/Account/ExtId__c/\(encoded)"), requests[1].path)
        XCTAssertEqual(requests[1].query as? [String: String], ["fields": "Id"])
        let accounts = try XCTUnwrap(store.query(using: XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: QueueSyncUpRequestTests.accounts, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 10)), startingFromPageIndex: 0) as? [[String: Any]])
        XCTAssertEqual(accounts.map { $0["Id"] as? String }, ["001X"])
    }

    func test_givenUpsertAnswers201_whenSynced_thenIdFromBodyAndNoLookup() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": "e1"])
        answer = { _ in (["id": "001Y", "success": true], nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.PATCH])
    }

    func test_givenUpsertAnswers204AndLookupReturnsBlankId_whenSynced_thenSyncFailsAndRecordKeepsLocalId() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": "e1"])
        answer = { request in request.method == .GET ? (["attributes": ["type": "Account"], "Id": " "], nil) : (nil, nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .failed)
        XCTAssertEqual(requests.map { $0.method }, [.PATCH, .GET])
        let accounts = try XCTUnwrap(store.query(using: XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: QueueSyncUpRequestTests.accounts, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 10)), startingFromPageIndex: 0) as? [[String: Any]])
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?[kSyncTargetLocallyCreated] as? Bool, true)
    }

    func test_givenNumericExternalId_whenSynced_thenPatchPathHasCanonicalKeyAndBodyHasNoField() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": 12345])
        answer = { request in request.method == .GET ? (["attributes": ["type": "Account"], "Id": "001X"], nil) : (nil, nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.PATCH, .GET])
        XCTAssertTrue(requests[0].path.hasSuffix("/sobjects/Account/ExtId__c/12345"), requests[0].path)
        XCTAssertEqual(requests[0].body as? [String: String], ["Name": "new"])
        XCTAssertTrue(requests[1].path.hasSuffix("/sobjects/Account/ExtId__c/12345"), requests[1].path)
    }

    func test_givenLocalIdStringExternalId_whenSynced_thenPlainPostWithoutTheFieldInBody() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": "local_key"])
        answer = { _ in (["id": "001N", "success": true], nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.POST])
        XCTAssertEqual(requests[0].body as? [String: String], ["Name": "new"])
    }

    func test_givenBooleanExternalId_whenSynced_thenNoRequestIsSent() throws {
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": true])
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertTrue(requests.isEmpty)
    }

    // MARK: round 9: numbers that persistence cannot hold exactly

    /// Queues a create through the real write path (soup persistence), replays it and returns the first request path (nil if none was sent).
    private func replayedUpsertPath(_ value: Any) throws -> (path: String?, sync: SyncState) {
        requests = []
        try store.clearSoup(SyncQueue.soupName)
        try store.clearSoup(QueueSyncUpRequestTests.accounts)
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": value])
        answer = { request in request.method == .GET ? (["attributes": ["type": "Account"], "Id": "001X"], nil) : (nil, nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"
        let sync = try run(target)
        return (requests.first?.path, sync)
    }

    func test_givenLongDecimalAsStringOrNumber_whenQueuedAndReplayed_thenStringIsExactAndNumberRejected() throws {
        let exact = try replayedUpsertPath("123456789012345.678")
        XCTAssertEqual(exact.sync.status, .done)
        XCTAssertTrue(exact.path?.hasSuffix("/sobjects/Account/ExtId__c/123456789012345.678") ?? false, exact.path ?? "no request")

        let decimal = try XCTUnwrap(NSDecimalNumber(string: "123456789012345.678") as NSNumber?)
        for value in [decimal, NSNumber(value: 123456789012345.678)] {
            let rejected = try replayedUpsertPath(value)
            XCTAssertEqual(rejected.sync.status, .done)
            XCTAssertTrue(requests.isEmpty, "\(value): no request")
            XCTAssertNil(rejected.path)
        }
        let entry = try XCTUnwrap(store.query(using: XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: SyncQueue.soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 10)), startingFromPageIndex: 0).first as? [String: Any])
        XCTAssertEqual(entry["attempts"] as? Int, 1)
        XCTAssertTrue(String(describing: entry["lastError"] ?? "").contains("precision cannot be preserved"))
    }

    func test_givenNumberWithAtMost15SignificantDigits_whenQueuedAndReplayed_thenSameKeyAsTheEquivalentString() throws {
        let pairs: [(Any, String)] = [(12345.5, "12345.5"), (0.1, "0.1"), (12345678.1234567, "12345678.1234567"),
                                      (NSDecimalNumber(string: "0.1"), "0.1"), (123456789012345678, "123456789012345678")]
        for (number, string) in pairs {
            let fromNumber = try replayedUpsertPath(number)
            let fromString = try replayedUpsertPath(string)
            XCTAssertEqual(fromNumber.sync.status, .done, "\(number)")
            XCTAssertTrue(fromString.path?.hasSuffix("/sobjects/Account/ExtId__c/\(string)") ?? false, fromString.path ?? "no request")
            XCTAssertEqual(fromNumber.path, fromString.path, "\(number)")
        }
    }

    func test_givenIntegralDecimalNumber_whenQueuedAndReplayed_thenPlainDigits() throws {
        let result = try replayedUpsertPath(NSDecimalNumber(string: "123456789012345678"))
        XCTAssertTrue(result.path?.hasSuffix("/sobjects/Account/ExtId__c/123456789012345678") ?? false, result.path ?? "no request")
    }

    // MARK: round 10: decimals that the persistence round trip changes silently

    func test_givenDecimalNumberChangedByPersistence_whenWrittenAndReplayed_thenRejectedWithPrecisionMessage() throws {
        for text in ["123456789012345.001", "123456789012345.678", "1.00000000000000000001", "0.10000000000000000001", "12345678901234.001", "100000000000000.0000001", "1.0000000000000001", "0.1000000000000000055511151231257827", "123456789012345.00000000001"] {
            let rejected = try replayedUpsertPath(NSDecimalNumber(string: text))
            XCTAssertEqual(rejected.sync.status, .done, text)
            XCTAssertNil(rejected.path, "\(text): no request")
            XCTAssertTrue(requests.isEmpty, text)
            let entry = try XCTUnwrap(store.query(using: XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: SyncQueue.soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 10)), startingFromPageIndex: 0).first as? [String: Any])
            XCTAssertEqual(entry["attempts"] as? Int, 1, text)
            XCTAssertTrue(String(describing: entry["lastError"] ?? "").contains("precision cannot be preserved"), text)
        }
    }

    func test_givenExactDecimalNumbers_whenWrittenAndReplayed_thenStillKeys() throws {
        for (value, key) in [(NSDecimalNumber(string: "12345.5"), "12345.5"), (NSDecimalNumber(string: "0.1"), "0.1")] {
            let result = try replayedUpsertPath(value)
            XCTAssertTrue(result.path?.hasSuffix("/sobjects/Account/ExtId__c/\(key)") ?? false, result.path ?? "no request")
        }
    }

    func test_givenInexactDecimalInAnotherField_whenWrittenAndReplayed_thenCreateStillSentWithTheKey() throws {
        requests = []
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "ExtId__c": "e1", "AnnualRevenue": NSDecimalNumber(string: "123456789012345.001")])
        answer = { _ in (["id": "001N", "success": true], nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.PATCH])
        XCTAssertNotNil(requests.first?.body?["AnnualRevenue"])
    }

    // MARK: round 11: UPDATE changing the external id field

    /// Queues an UPDATE of a server record through `updateLocal` (the real write path) and replays it.
    private func replayedUpdate(_ changes: [String: Any]) throws -> (requests: [(method: RestRequest.Method, path: String, query: [String: Any], body: [String: Any]?)], sync: SyncState) {
        requests = []
        try store.clearSoup(SyncQueue.soupName)
        try store.clearSoup(QueueSyncUpRequestTests.accounts)
        try seedServerRecord("001A")
        try syncManager.updateLocal(soupName: QueueSyncUpRequestTests.accounts, id: "001A", changes: changes)
        answer = { _ in (nil, nil) }
        let target = QueueSyncUpTarget()
        target.externalIdFieldName = "ExtId__c"
        let sync = try run(target)
        return (requests, sync)
    }

    func test_givenUpdateChangesExternalIdToDecimalThatPersistenceRounds_whenReplayed_thenRejectedWithoutRequest() throws {
        for text in ["1.0000000000000001", "123456789012345.001", "123456789012345.678"] {
            let result = try replayedUpdate(["ExtId__c": NSDecimalNumber(string: text)])

            XCTAssertEqual(result.sync.status, .done, text)
            XCTAssertTrue(result.requests.isEmpty, "\(text): no request")
            let entry = try XCTUnwrap(store.query(using: XCTUnwrap(QuerySpec.buildAllQuerySpec(soupName: SyncQueue.soupName, orderPath: SmartStore.soupEntryId, order: .ascending, pageSize: 10)), startingFromPageIndex: 0).first as? [String: Any])
            XCTAssertEqual(entry["attempts"] as? Int, 1, text)
            XCTAssertTrue(String(describing: entry["lastError"] ?? "").contains("precision cannot be preserved"), text)
        }
    }

    func test_givenUpdateWithExactOrUnrelatedValues_whenReplayed_thenStillSent() throws {
        let cases: [[String: Any]] = [["ExtId__c": NSDecimalNumber(string: "12345.5")], ["ExtId__c": "text"],
                                      ["AnnualRevenue": NSDecimalNumber(string: "1.0000000000000001")], ["Name": "changed"]]
        for changes in cases {
            let result = try replayedUpdate(changes)

            XCTAssertEqual(result.sync.status, .done, "\(changes)")
            XCTAssertEqual(result.requests.map { $0.method }, [.PATCH], "\(changes)")
            XCTAssertEqual(result.requests.first?.body?.keys.sorted(), changes.keys.sorted(), "\(changes)")
        }
    }

    func test_givenTargetRestoredWithFieldlists_whenSynced_thenRequestBodiesHaveAllChangedFields() throws {
        try seedServerRecord("001A")
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "new", "Phone": "1", "AnnualRevenue": 5])
        _ = try syncManager.createLocal(soupName: QueueSyncUpRequestTests.accounts, record: ["attributes": ["type": "Account"], "Name": "up", "Phone": "2", "ExtId__c": "e1"])
        try syncManager.updateLocal(soupName: QueueSyncUpRequestTests.accounts, id: "001A", changes: ["Phone": "3", "AnnualRevenue": 7])
        answer = { _ in (["id": "001N", "success": true], nil) }
        let target = QueueSyncUpTarget(dict: ["createFieldlist": ["Name"], "updateFieldlist": ["Name"], "externalIdFieldName": "ExtId__c"])

        let sync = try run(target)

        XCTAssertEqual(sync.status, .done)
        XCTAssertEqual(requests.map { $0.method }, [.POST, .PATCH, .PATCH])
        XCTAssertEqual(requests[0].body?.keys.sorted(), ["AnnualRevenue", "Name", "Phone"])
        XCTAssertEqual(requests[1].body?.keys.sorted(), ["Name", "Phone"], "upsert: the external id is in the path")
        XCTAssertEqual(requests[2].body?.keys.sorted(), ["AnnualRevenue", "Phone"])
    }
}
