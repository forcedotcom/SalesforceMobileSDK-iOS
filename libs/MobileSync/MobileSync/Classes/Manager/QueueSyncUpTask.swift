//
//  QueueSyncUpTask.swift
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

import Foundation
import SalesforceSDKCore
import SmartStore

private let idField = "Id"

/// Task that runs a sync up whose target is a `QueueSyncUpTarget`: replays the pending entries of the sync-up
/// queue strictly one at a time, in `sequence` order.
///
/// Outcomes per entry:
/// - success: the entry is removed and the record cleaned (a created record gets its server id, which is also
///   written in the pending entries that refer to it, see `rewritePendingEntries`);
/// - record-level (permanent) error (HTTP 4xx other than 401, 408 and 429, or a missing record / soup / object type):
///   with `onPermanentError = .park` (default) the entry is parked (`status = PARKED`, `lastError`, `attempts` + 1, and the
///   record's `__last_error__`) together with its dependants (the later entries of the same record, those that refer to
///   it, see `block`), and the sync goes on with the rest. With `.stop` the error is written in the entry (`lastError`,
///   `attempts` + 1), the entry stays `PENDING` at the head of the queue and the sync fails;
/// - `404` (`NOT_FOUND` / `ENTITY_IS_DELETED`) on an update: re-created from the record soup under `OVERWRITE`
///   (needs `fieldlist`), parked under `LEAVE_IF_CHANGED`; `404` on a delete is a success;
/// - transport error (no response, 401, 408, 429, 5xx, `REQUEST_LIMIT_EXCEEDED`): `attempts` + 1, the sync fails and
///   the entry stays at the head of the queue; the next sync retries it;
/// - with `maxAttempts` > 0, an entry whose `attempts` reaches it is parked with its dependants (the sync still fails
///   after a transport error).
///
/// Parked entries are not read by the replay. Entries added later for a parked record (or one that refers to it) are
/// parked when the replay reaches them, so a newer edit never reaches the server before the parked older one.
///
/// One queue replay runs at a time per store: a second one waits until the first is finished.
@objc(SFQueueSyncUpTask)
public class QueueSyncUpTask: SFSyncTask {
    /// Page size of the queue queries that page through their result. Tests lower it to cross a page boundary with few rows.
    static var queuePageSize: UInt = 1000
    /// Test hook: called right after the startup snapshot of the queue is taken
    static var afterStartupSnapshot: (() -> Void)?
    /// Test hook: called when the lookup of an unresolved create fails and the conservative answer is used (it must not happen inside a transaction)
    static var onUnresolvedCreateLookupFailed: ((Error) -> Void)?
    /// Test hook: called in `send` for a CREATE, before it is registered as in flight.
    static var beforeCreateRegistered: ((QueueEntry) -> Void)?
    /// Test hook: an error to throw from the read that follows the registration of a CREATE.
    static var createRereadFault: (() -> Error?)?
    /// Test seam: called when a batch is about to be dispatched (after its lookups)
    static var beforeBatchDispatch: (() -> Void)?
    /// Test seam: called with the entry whose lookup outcome (conflict park, gone DELETE, record-level error) is about to be saved,
    /// after it was found unchanged and before the transaction that saves the outcome.
    static var beforeLookupOutcomeSaved: ((QueueEntry) -> Void)?
    private let queueSync: SyncState
    /// While a lookup outcome is saved (see `saveLookupOutcome`): the entry that the outcome was decided for, and whether the saving
    /// transaction found the row rewritten (nothing was written then)
    private var lookupOutcomeExpected: QueueEntry?
    private var lookupOutcomeRewritten = false
    private var queueTarget: QueueSyncUpTarget?
    private var entryIds: [NSNumber] = []
    /// `(soupName, localId) -> serverId` of the records created during this run.
    private(set) var idMap: [RecordKey: String] = [:]
    /// What is blocked in this run: the records with a rejected or deferred entry, and what depends on them.
    private let blocks = QueueBlocks()
    /// Records behind parked entries that were retried after the start of the run: their later entries wait for the next run (left
    /// `PENDING`, not parked), so the retried entry is sent first then.
    private let retriedBlocks = QueueBlocks()
    /// Records whose conflict check is settled in this run: checked once (the first `UPDATE` / `DELETE` entry that the replay reaches),
    /// created or re-created by the run (the server record was just written), or sent after a retry (no check).
    private var conflictDecided = Set<ConflictKey>()
    /// Creates that the failure being written marks accepted-unresolved (the marker is not stored yet when the dependants are computed)
    private var acceptedAtThisFailure = Set<NSNumber>()
    /// Answers of the destination lookups of this run: a value is looked up once, until a write succeeds.
    private var destinations: [UpsertKey: Destination] = [:]
    /// Parked entries at the start of the run, in `sequence` order: each blocks the later entries from the moment the
    /// replay passes its sequence.
    private var parkedSeeds: [QueueEntry] = []
    private var seedIndex = 0
    /// The deferred upsert creates of this run, and those whose destination may have changed since it was resolved
    /// (a write succeeded): they are looked up again before an edit of a record of their type is sent.
    private var deferredUpserts: [QueueEntry] = []
    private var staleUpserts = Set<NSNumber>()
    /// Entry ids of `deferredUpserts` that were retried since the start of the run (their destination blocks `retriedBlocks`)
    private var retriedUpserts = Set<NSNumber>()
    /// The destinations blocked on behalf of an entry (`entryId`): the blocks depend on that entry staying parked
    private var destinationBlocks: [NSNumber: [(type: String, destination: Destination)]] = [:]
    /// Entry ids of `deferredUpserts` that are parked ones (a failed refresh lookup must not count an attempt on them)
    private var parkedUpserts = Set<NSNumber>()
    /// Entry ids of `deferredUpserts` that were rejected (their attempt is already counted) rather than deferred
    private var rejectedUpserts = Set<NSNumber>()

    /// While a batch persists its outcomes: the first failure that ends the sync is kept here, and published after the last outcome
    private var collectingStops = false
    private var pendingStop: (message: String, error: NSError)?

    struct UpsertKey: Hashable {
        let sobjectType: String
        let field: String
        let value: String
        /// The key an external id field may match case-insensitively (`Acme` and `ACME` are one key): on a
        /// case-sensitive field this only defers a little more, never reorders writes
        var caseFolded: UpsertKey { UpsertKey(sobjectType: sobjectType, field: field, value: value.lowercased()) }
    }

    /// Identity of a record for the conflict check: object type + normalized server id (15 and 18 characters are one record, and
    /// the copies of a record in several soups are one record). Local ids keep their soup, since they are only unique per soup.
    struct ConflictKey: Hashable {
        let type: String
        let id: String
    }

    struct RecordKey: Hashable {
        let soupName: String
        let id: String
    }

    private var store: SmartStore { return syncManager.store }

    @objc public override init(_ syncManager: SyncManager, sync: SyncState, update: SyncUpdateBlock?) {
        self.queueSync = sync
        super.init(syncManager, sync: sync, update: update)
    }

    // MARK: Loop

    public override func run() {
        if QueueReplayGate.acquire(for: ObjectIdentifier(store), task: self) {
            start()
        }
    }

    /// Terminal status (done, failed, stopped): the next queue replay of the store can start.
    public override func updateSync(_ sync: SyncState, countSynched: UInt) {
        // Before the terminal status is published and the gate released: the next replay may register the same CREATE at once, and the
        // registrations of this one must not outlive it (whatever path ended it: failure handler, early return, stop)
        switch sync.status {
        case .done, .failed, .stopped:
            unregisterAllCreates()
        default:
            break
        }
        super.updateSync(sync, countSynched: countSynched)
        switch sync.status {
        case .done, .failed, .stopped:
            if let next = QueueReplayGate.release(for: ObjectIdentifier(store), task: self) {
                DispatchQueue.global().async { next.start() }
            }
        default:
            break
        }
    }

    /// The CREATE entries that this task registered as in flight (see `QueueInFlightCreates`) and has not unregistered yet
    private let registeredLock = NSLock()
    private var registeredCreates = Set<NSNumber>()

    private func registerCreate(_ entryId: NSNumber) {
        registeredLock.lock()
        registeredCreates.insert(entryId)
        registeredLock.unlock()
        QueueInFlightCreates.register(entryId, store: ObjectIdentifier(store))
    }

    /// Only what this task registered: a late callback of a finished replay cannot clear the registration of the next one.
    private func unregisterCreate(_ entryId: NSNumber) {
        registeredLock.lock()
        let owned = registeredCreates.remove(entryId) != nil
        registeredLock.unlock()
        if owned { QueueInFlightCreates.unregister(entryId, store: ObjectIdentifier(store)) }
    }

    private func unregisterAllCreates() {
        registeredLock.lock()
        let ids = registeredCreates
        registeredCreates = []
        registeredLock.unlock()
        for id in ids { QueueInFlightCreates.unregister(id, store: ObjectIdentifier(store)) }
    }

    private let replayLock = NSLock()
    /// Whether a thread is inside the replay loop, and where the continuation that arrived meanwhile goes on
    private var replaying = false
    private var resumeFrom: Int?

    fileprivate func start() {
        if shouldStop() {
            return
        }
        guard let target = queueSync.target as? QueueSyncUpTarget else {
            return failSync(queueSync, failureMessage: "The target of a queue sync must be a QueueSyncUpTarget", error: QueueSyncUpTarget.recordError("Wrong target"))
        }
        queueTarget = target
        blocks.target = target
        retriedBlocks.target = target
        retriedBlocks.hasAcceptedUnresolvedCreate = { [weak self] in self?.hasAcceptedUnresolvedCreate($0) ?? false }
        blocks.hasAcceptedUnresolvedCreate = { [weak self] in self?.hasAcceptedUnresolvedCreate($0) ?? false }
        SyncQueue.setupQueueSoupIfNeeded(store)
        SFSDKAppFeatureMarkers.registerAppFeature(kSFAppFeatureSyncQueue, forUser: store.userAccount)
        do {
            // One read for both lists: a retry that unparks an entry between two reads would leave it in neither
            let snapshot = try SyncQueue.entries(in: store)
            entryIds = snapshot.filter { $0.status == SyncQueue.Status.pending.rawValue }.map { $0.entryId }
            parkedSeeds = snapshot.filter { $0.status == SyncQueue.Status.parked.rawValue }
            QueueSyncUpTask.afterStartupSnapshot?()
        } catch {
            return failSync(queueSync, failureMessage: "Could not read the sync-up queue", error: error as NSError)
        }
        queueSync.totalSize = entryIds.count
        replay(from: 0)
    }

    /// Replays the entries from `start`. Entries that complete without a server call are handled in the loop;
    /// after a request, the callback calls this method again for the next entry.
    private func replay(from start: Int) {
        // A target may complete synchronously: the continuation then runs inside the call that sent the request. It
        // only records where to go on, and the loop below picks it up, so the stack does not grow with the queue.
        replayLock.lock()
        if replaying {
            resumeFrom = start
            replayLock.unlock()
            return
        }
        replaying = true
        replayLock.unlock()
        var next = start
        while true {
            replayEntries(from: next)
            replayLock.lock()
            if let resume = resumeFrom {
                resumeFrom = nil
                next = resume
                replayLock.unlock()
                continue
            }
            replaying = false
            replayLock.unlock()
            return
        }
    }

    private func replayEntries(from start: Int) {
        guard let target = queueTarget else { return }
        var index = start
        while true {
            updateSync(queueSync, countSynched: UInt(index))
            if queueSync.isDone() || shouldStop() {
                return
            }

            let loaded: (entry: QueueEntry, recordExists: Bool)?
            do {
                loaded = try load(entryId: entryIds[index])
            } catch {
                return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
            }
            // Entry removed or parked since the start of the run
            guard let (entry, recordExists) = loaded else {
                index += 1
                continue
            }

            // An earlier entry of the record (or of a record it refers to) is parked: this one is parked too
            let upsertSeeds: [(entry: QueueEntry, retried: Bool)]
            do {
                upsertSeeds = try activateParkedSeeds(before: entry.sequence)
            } catch {
                return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
            }
            if !upsertSeeds.isEmpty {
                // A parked upsert may update a record that later entries address: block its destination too
                return blockDestinations(of: upsertSeeds[...]) { [self] in replay(from: index) }
            }
            // A write moved an external id since a deferred upsert was resolved: its destination may now be the record
            // that this entry addresses, and the entry would be sent before the older upsert
            if let stale = staleDeferredUpsert(matching: entry) {
                staleUpserts.remove(stale.entryId)
                // The snapshot taken when the upsert was deferred may predate a remap of its references: use the current row
                let current: QueueEntry?
                do {
                    current = try load(entryId: stale.entryId, anyStatus: true)?.entry
                } catch {
                    return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
                }
                guard let current else { continue }
                let resume = index
                return lookupDestination(current, bump: !parkedUpserts.contains(stale.entryId) && !rejectedUpserts.contains(stale.entryId)) { [self] destination in
                    if let type = current.sobjectType { blockDestination(destination, type: type, into: retriedUpserts.contains(current.entryId) ? retriedBlocks : nil, source: current) }
                    replay(from: resume)
                }
            }

            // Behind an entry that was retried since the start of the run (and is not sent in this run): wait for the next run
            if !isDeferred(entry), retriedBlocks.isDeferred(entry) {
                retryBlock(entry)
                // An upsert that waits has a destination that a newer update may address: resolve it, as for other deferred upserts
                if upsertKey(of: entry) != nil, let type = entry.sobjectType, index + 1 < entryIds.count {
                    deferredUpserts.append(entry)
                    retriedUpserts.insert(entry.entryId)
                    let resume = index + 1
                    return lookupDestination(entry, bump: true) { [self] destination in
                        blockDestination(destination, type: type, into: retriedBlocks, source: entry)
                        replay(from: resume)
                    }
                }
                index += 1
                continue
            }
            if isDeferred(entry) {
                if upsertKey(of: entry) != nil { return deferUpsert(entry, next: index + 1) }
                if !parkDependant(entry) { return }
                index += 1
                continue
            }

            // Entry that cannot be replayed: record-level error
            if let problem = problem(with: entry, recordExists: recordExists) {
                if !permanentFailure(entry, error: QueueSyncUpTarget.recordError(problem)) { return }
                // An upsert parked before its request (its row is gone) still owns a destination on the server: a newer edit of the record that
                // owns its key must not overtake it, so the destination is tracked like the one of a rejected upsert
                if upsertKey(of: entry) != nil { return resolveRejectedUpsert(entry, next: index + 1) }
                index += 1
                continue
            }

            // Delete of a record that never reached the server: nothing to send
            if entry.kind == .delete && SyncTarget.isLocalId(entry.recordId) {
                if !handle(complete(entry, response: nil), entry: entry) { return }
                index += 1
                continue
            }

            // Consecutive entries that do not depend on each other are sent in one Composite request
            if let batch = buildBatch(from: index, first: entry, recordExists: recordExists, target: target) {
                return runBatch(batch, target: target)
            }

            // LEAVE_IF_CHANGED: the server record must not have changed since the last sync down
            if needsConflictCheck(entry) {
                return checkConflict(entry, next: index + 1)
            }

            let next = index + 1
            // An upsert may update the record behind a blocked entry: resolve its destination first
            if !blocks.records.isEmpty, upsertKey(of: entry) != nil, let type = entry.sobjectType {
                resolveUpsertDestination(entry, type: type, next: next)
            } else {
                send(entry, next: next)
            }
            return
        }
    }

    /// What the id lookup of an upsert destination found.
    private enum Destination {
        case found(String)
        case notFound
        case inconclusive
    }

    /// Looks up the record that the upsert `entry` would update (once per object type, field and value in a run).
    /// A transport-class failure, or a 2xx answer without a usable id, fails the sync: `bump` says whether the entry gets
    /// its attempt (not when it already got one from the rejection that led here); `then` is not called.
    private func lookupDestination(_ entry: QueueEntry, bump: Bool, then: @escaping (Destination) -> Void) {
        guard let target = queueTarget, let key = upsertKey(of: entry) else { return then(.notFound) }
        // The entry may have been discarded (a parked upsert) since the replay read it. Every outcome (cached answer, success,
        // inconclusive, record-level error, transport error) goes through `deliver`, which reads the entry again: for an entry
        // that is gone nothing is cached, blocked or failed, and the replay goes on.
        let deliver: (Destination?, NSError?) -> Void = { [self] destination, error in
            if entryIsGone(entry) { forget(entry); return then(.notFound) }
            if let destination = destination {
                destinations[key] = destination
                return then(destination)
            }
            let failure = error ?? QueueSyncUpTarget.recordError("The id lookup of the upsert destination failed")
            if bump {
                transportFailure(entry, error: failure, message: "Id lookup failed for queue entry \(entry.sequence)")
            } else {
                failSync(queueSync, failureMessage: "Id lookup failed for queue entry \(entry.sequence)", error: failure)
            }
        }
        if let known = destinations[key] {
            if entryIsGone(entry) { forget(entry); return then(.notFound) }
            return then(known)
        }
        if entryIsGone(entry) { forget(entry); return then(.notFound) }
        // The record never reached the server and a delete of it is queued: that delete drops the upsert, which then needs no destination
        // (read now, not when the upsert was parked: the delete may have been queued since)
        if SyncTarget.isLocalId(entry.recordId), pendingLocalDelete(of: entry) { return then(.notFound) }
        target.lookupIdOnServer(key.sobjectType, externalIdField: key.field, externalId: key.value, onComplete: { response in
            if let id = response?[kCreatedId] as? String, QueueSyncUpTarget.isNonBlank(id) {
                deliver(.found(id), nil)
            } else {
                deliver(nil, QueueSyncUpTarget.recordError("The id lookup of the upsert destination returned no usable id"))
            }
        }, onFail: { error in
            if QueueSyncUpTarget.isTransportError(error) {
                deliver(nil, error)
            } else {
                deliver(QueueSyncUpTarget.isNotFound(error) ? .notFound : .inconclusive, nil)
            }
        })
    }

    /// Whether `entry` is still in the queue, read again before a CREATE is sent. Throws when the read fails: that is not "gone".
    private func entryIsPresent(_ entry: QueueEntry) throws -> Bool {
        if let fault = QueueSyncUpTask.createRereadFault?() { throw fault }
        var present = false
        try transact { transaction in
            present = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any] != nil
        }
        return present
    }

    /// Whether the queue no longer has `entry` (it was discarded or removed): its row is read again.
    private func entryIsGone(_ entry: QueueEntry) -> Bool {
        var gone = false
        do {
            try transact { transaction in
                gone = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any] == nil
            }
        } catch {
            return false
        }
        return gone
    }

    /// The destination of an upsert that is deferred or rejected: later entries addressing it wait.
    private func blockDestination(_ destination: Destination, type: String, into target: QueueBlocks? = nil, source: QueueEntry? = nil) {
        let blocks = target ?? self.blocks
        // The entry that this block depends on: it is read again before an entry is parked because of it
        if let source = source { destinationBlocks[source.entryId, default: []].append((type, destination)) }
        switch destination {
        case .found(let id):
            blocks.serverIds[type, default: []].insert(QueueSyncUpTask.orderKey(id))
            blocks.ids.insert(QueueSyncUpTask.orderKey(id))
        case .inconclusive: blocks.conservativeTypes.insert(type)
        case .notFound: break
        }
    }

    /// A deferred upsert whose destination must be looked up again before `entry` is considered: `entry` addresses a
    /// server record (or is an upsert itself) of the same object type.
    private func staleDeferredUpsert(matching entry: QueueEntry) -> QueueEntry? {
        if staleUpserts.isEmpty { return nil }
        let addressesServerRecord = !SyncTarget.isLocalId(entry.recordId) || upsertKey(of: entry) != nil
        // An entry of any type may refer to the record the upsert now resolves to (parentRef or a value in changes)
        let refersToServerRecord = QueueSyncUpTask.refersToServerId(entry)
        guard addressesServerRecord || refersToServerRecord else { return nil }
        return deferredUpserts.first {
            staleUpserts.contains($0.entryId) && (refersToServerRecord || $0.sobjectType == entry.sobjectType)
        }
    }

    /// Whether the parentRef or a string value of the changes of `entry` looks like a server id (15 or 18 alphanumerics, not a local id).
    private static func refersToServerId(_ entry: QueueEntry) -> Bool {
        func isServerId(_ value: String) -> Bool {
            return (value.count == 15 || value.count == 18) && !SyncTarget.isLocalId(value) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        if let parent = entry.parentRef, isServerId(parent) { return true }
        return entry.changes.values.contains { ($0 as? String).map(isServerId) ?? false }
    }

    /// Defers `entry` for the rest of the run. An upsert create has a destination that a later entry may address:
    /// it is blocked too, so that a newer edit cannot reach the server before the deferred upsert.
    private func deferUpsert(_ entry: QueueEntry, next: Int) {
        block(entry)
        deferredUpserts.append(entry)
        // Nothing follows: there is no later entry to protect
        guard next < entryIds.count, let type = entry.sobjectType else {
            if parkDependant(entry) { replay(from: next) }
            return
        }
        lookupDestination(entry, bump: true) { [self] destination in
            // The entry may be gone (removed with the dependants of a discarded entry): nothing to park or send
            if entryIsGone(entry) { forget(entry); return replay(from: next) }
            blockDestination(destination, type: type, source: entry)
            if parkDependant(entry) { replay(from: next) }
        }
    }

    /// Resolves the destination of the upsert `entry` before it is sent while a block is active. Defers the entry if
    /// the destination is a blocked record (or if the answer is inconclusive), sends it otherwise.
    private func resolveUpsertDestination(_ entry: QueueEntry, type: String, next: Int) {
        lookupDestination(entry, bump: true) { [self] destination in
            // The lookup answered after a stop or a cancellation: no new request
            if shouldStop() { return }
            // The entry may be gone (removed with the dependants of a discarded entry): it is not sent from this copy
            if entryIsGone(entry) { forget(entry); return replay(from: next) }
            switch destination {
            case .found(let id) where blocks.serverIds[type]?.contains(QueueSyncUpTask.orderKey(id)) == true:
                block(entry)
                deferredUpserts.append(entry)
                if parkDependant(entry) { replay(from: next) }
            case .inconclusive:
                blockDestination(destination, type: type, source: entry)
                block(entry)
                deferredUpserts.append(entry)
                if parkDependant(entry) { replay(from: next) }
            default:
                send(entry, next: next)
            }
        }
    }

    /// A rejected upsert create has no server id, but its destination may be a record that later entries address:
    /// look it up and block that record. Without an answer, the entries of the type for any server id wait.
    private func resolveRejectedUpsert(_ entry: QueueEntry, next: Int) {
        // Nothing follows: there is no later entry to protect
        guard next < entryIds.count, let type = entry.sobjectType, upsertKey(of: entry) != nil else { return replay(from: next) }
        // A sync down may have replaced the record and dropped the entry while the request was in flight: it blocks nothing then
        var exists = false
        do {
            try transact { transaction in
                exists = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first != nil
            }
        } catch {
            return failSync(queueSync, failureMessage: "Could not read queue entry \(entry.sequence)", error: error as NSError)
        }
        guard exists else { return replay(from: next) }
        // Tracked like a deferred upsert: a later write may move its external id to another record
        deferredUpserts.append(entry)
        rejectedUpserts.insert(entry.entryId)
        lookupDestination(entry, bump: false) { [self] destination in
            blockDestination(destination, type: type)
            replay(from: next)
        }
    }

    /// A write changed the server and may have moved an external id: the cached destinations are dropped and the deferred
    /// upserts are looked up again before an entry that could target them is considered.
    private func serverWritten() {
        destinations.removeAll()
        staleUpserts.formUnion(deferredUpserts.map { $0.entryId })
    }

    // MARK: Batched replay

    /// Consecutive entries that are sent in one Composite request: `index` is the position in `entryIds`, `end` the position after the
    /// last member or removed entry of the span (the entry that ended the batch is left to the loop).
    private struct Batch {
        var members: [(index: Int, entry: QueueEntry)]
        let start: Int
        let end: Int
    }

    /// The run holds upsert state (blocked, deferred, rejected, parked or retried upserts): no batch is built for the rest of the run
    private var holdsUpsertState: Bool {
        return !blocks.isEmpty || !retriedBlocks.isEmpty || !deferredUpserts.isEmpty || !parkedUpserts.isEmpty
            || !rejectedUpserts.isEmpty || !retriedUpserts.isEmpty || !staleUpserts.isEmpty
    }

    /// Whether `entry` (pending, read by the loop) can be sent in a batch, apart from its independence of the other members.
    private func isBatchable(_ entry: QueueEntry, recordExists: Bool, target: QueueSyncUpTarget) -> Bool {
        guard entry.status == SyncQueue.Status.pending.rawValue, let kind = entry.kind else { return false }
        if seedIndex < parkedSeeds.count && parkedSeeds[seedIndex].sequence < entry.sequence { return false }
        if isDeferred(entry) || retriedBlocks.isDeferred(entry) { return false }
        if problem(with: entry, recordExists: recordExists) != nil { return false }
        if upsertKey(of: entry) != nil { return false }
        if kind == .delete && SyncTarget.isLocalId(entry.recordId) { return false }
        if kind != .create && SyncTarget.isLocalId(entry.recordId) { return false }
        if kind == .update && queueSync.mergeMode == .overwrite { return false }
        return target.batchRestRequest(for: entry) != nil
    }

    /// Builds the batch that starts at `first` (read by the loop at `index`), or nil if the entry is sent alone.
    private func buildBatch(from index: Int, first: QueueEntry, recordExists: Bool, target: QueueSyncUpTarget) -> Batch? {
        guard target.maxBatchSize > 1, index + 1 < entryIds.count, !holdsUpsertState,
              isBatchable(first, recordExists: recordExists, target: target) else { return nil }
        var members: [(index: Int, entry: QueueEntry)] = [(index, first)]
        // The records of the members, and what the members refer to
        var records = Set<String>()
        var referenced = Set<String>()
        func add(_ entry: QueueEntry) {
            records.insert(QueueSyncUpTask.orderKey(entry.recordId))
            if let parent = entry.parentRef { referenced.insert(QueueSyncUpTask.orderKey(parent)) }
            for case let value as String in entry.changes.values { referenced.insert(QueueSyncUpTask.orderKey(value)) }
        }
        func depends(_ entry: QueueEntry) -> Bool {
            let own = QueueSyncUpTask.orderKey(entry.recordId)
            if records.contains(own) || referenced.contains(own) { return true }
            if let parent = entry.parentRef, records.contains(QueueSyncUpTask.orderKey(parent)) { return true }
            for case let value as String in entry.changes.values where records.contains(QueueSyncUpTask.orderKey(value)) { return true }
            return false
        }
        add(first)
        var position = index + 1
        var end = index + 1
        while position < entryIds.count && members.count < target.maxBatchSize {
            let loaded: (entry: QueueEntry, recordExists: Bool)?
            do {
                loaded = try load(entryId: entryIds[position], anyStatus: true)
            } catch {
                // The loop reads the entry again and fails the sync if that fails too
                break
            }
            // Removed since the start of the run: skipped, like the loop does
            guard let (candidate, exists) = loaded else {
                position += 1
                end = position
                continue
            }
            guard isBatchable(candidate, recordExists: exists, target: target), !depends(candidate) else { break }
            members.append((position, candidate))
            add(candidate)
            position += 1
            end = position
        }
        guard members.count >= 2 else { return nil }
        return Batch(members: members, start: index, end: end)
    }

    /// Composite reference ids start with a letter
    private func entryKey(_ entry: QueueEntry) -> String { return "e\(entry.entryId.stringValue)" }

    /// Conflict checks of the batch (one Composite request for all of them), then the send of what is left.
    private func runBatch(_ batch: Batch, target: QueueSyncUpTarget) {
        let decidedBefore = conflictDecided
        let field = target.modificationDateFieldName
        let needing = batch.members.filter { needsConflictCheck($0.entry) }
        // The record soup is read here, outside of the callbacks
        var timestamps: [NSNumber: String] = [:]
        if !needing.isEmpty {
            do {
                try transact { transaction in
                    for member in needing {
                        if let timestamp = try record(transaction, member.entry.soupName, member.entry.recordId)?[field] as? String, !timestamp.isEmpty {
                            timestamps[member.entry.entryId] = timestamp
                        }
                    }
                }
            } catch {
                return failSync(queueSync, failureMessage: "Could not read the record of queue entry \(needing[0].entry.sequence)", error: error as NSError)
            }
        }
        // No local date (the field was not synced down): nothing to compare, as in the flag-based sync up
        var lookups: [(index: Int, entry: QueueEntry)] = []
        for member in needing {
            if timestamps[member.entry.entryId] == nil {
                conflictDecided.insert(conflictKey(member.entry))
            } else {
                lookups.append(member)
            }
        }
        guard let firstLookup = lookups.first else {
            return dispatchBatch(batch, members: batch.members, decidedBefore: decidedBefore, target: target)
        }
        let requests = lookups.map { target.modificationDateRequest($0.entry.sobjectType ?? "", objectId: $0.entry.recordId) }
        target.sendComposite(syncManager, requests: requests, refIds: lookups.map { entryKey($0.entry) }, onComplete: { [self] results in
            // The answer came after a stop or a cancellation: no new request
            if shouldStop() { return }
            lookupsAnswered(batch, lookups: lookups, timestamps: timestamps, results: results, decidedBefore: decidedBefore, target: target)
        }, onFail: { [self] error in
            if shouldStop() { return }
            // The entry may have been rewritten or removed since the batch was built: the failure is then not its own, so no
            // attempt is charged to it and it is not parked. Nothing is sent: the replay restarts at the start of the batch (a leading CREATE has no lookup and must go first).
            do {
                guard let live = try load(entryId: firstLookup.entry.entryId)?.entry, sameEntry(live, firstLookup.entry) else {
                    conflictDecided = decidedBefore
                    return replay(from: batch.start)
                }
            } catch {
                return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
            }
            transportFailure(firstLookup.entry, error: error, message: "Conflict check failed for queue entry \(firstLookup.entry.sequence)")
        })
    }

    /// Compares the dates of the batch with the answer of the lookup request, one entry at a time, and sends what is left.
    private func lookupsAnswered(_ batch: Batch, lookups: [(index: Int, entry: QueueEntry)], timestamps: [NSNumber: String],
                                 results: [String: CompositeSubResult], decidedBefore: Set<ConflictKey>, target: QueueSyncUpTarget) {
        let field = target.modificationDateFieldName
        var dropped = Set<NSNumber>()
        // Returns the current entry, nil if it is gone (a sync down saved its record) or no longer pending; throws on a store error
        func current(_ entry: QueueEntry) throws -> QueueEntry? {
            return try load(entryId: entry.entryId)?.entry
        }
        for member in lookups {
            let entry = member.entry
            do {
                let result = results[entryKey(entry)]
                var remote: RecordModDate?
                var failure: NSError?
                if let result, result.isSuccess {
                    remote = RecordModDate(timestamp: (result.body as? [String: Any])?[field] as? String, isDeleted: false)
                } else {
                    let error = result?.asError ?? QueueSyncUpTarget.missingSubResponseError()
                    if QueueSyncUpTarget.isRecordGone(error) {
                        remote = RecordModDate(timestamp: nil, isDeleted: true)
                    } else {
                        failure = error
                    }
                }
                guard let live = try current(entry) else {
                    dropped.insert(entry.entryId)
                    continue
                }
                if !sameEntry(live, entry) {
                    // Rewritten since the batch was built: the batch is built and checked again
                    conflictDecided = decidedBefore
                    return replay(from: batch.start)
                }
                if let remote {
                    let local = RecordModDate(timestamp: timestamps[entry.entryId], isDeleted: live.kind == .delete)
                    if target.isNewerThanServer(local, remoteModDate: remote) {
                        conflictDecided.insert(conflictKey(live))
                        if live.kind == .delete && remote.isDeleted {
                            // Already deleted on the server: the delete is done, nothing to send
                            dropped.insert(entry.entryId)
                            guard let proceed = saveLookupOutcome(for: live, { handle(complete(live, response: nil), entry: live) }) else {
                                conflictDecided = decidedBefore
                                return replay(from: batch.start)
                            }
                            if !proceed { return }
                        }
                    } else {
                        dropped.insert(entry.entryId)
                        let message = remote.isDeleted ? "Server record was deleted" : "Server record changed since the last sync down"
                        guard let proceed = saveLookupOutcome(for: live, { permanentFailure(live, error: QueueSyncUpTarget.recordError(message), forcePark: true) }) else {
                            conflictDecided = decidedBefore
                            return replay(from: batch.start)
                        }
                        if !proceed { return }
                    }
                } else if let failure {
                    if QueueSyncUpTarget.isTransportError(failure) {
                        return transportFailure(live, error: failure, message: "Conflict check failed for queue entry \(live.sequence)")
                    }
                    dropped.insert(entry.entryId)
                    guard let proceed = saveLookupOutcome(for: live, { permanentFailure(live, error: failure) }) else {
                        conflictDecided = decidedBefore
                        return replay(from: batch.start)
                    }
                    if !proceed { return }
                }
            } catch {
                return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
            }
        }
        let survivors = batch.members.compactMap { member -> (index: Int, entry: QueueEntry)? in
            if dropped.contains(member.entry.entryId) { return nil }
            return (member.index, member.entry)
        }
        dispatchBatch(batch, members: survivors, decidedBefore: decidedBefore, target: target)
    }

    /// Saves the terminal outcome of the conflict check of `entry` (a conflict park, a DELETE completed locally, a record-level error).
    /// The saving transaction compares the row with `entry` (`sameEntry`) after it reads it: a row that was rewritten since the
    /// outcome was decided is left as it is, and nil is returned (the caller builds and checks the batch again). A row that was
    /// removed is not an error: nothing is written and `save`'s own answer is returned (the entry is dropped by the caller).
    private func saveLookupOutcome(for entry: QueueEntry, _ save: () -> Bool) -> Bool? {
        QueueSyncUpTask.beforeLookupOutcomeSaved?(entry)
        lookupOutcomeExpected = entry
        lookupOutcomeRewritten = false
        defer { lookupOutcomeExpected = nil; lookupOutcomeRewritten = false }
        let proceed = save()
        return lookupOutcomeRewritten ? nil : proceed
    }

    /// Whether the row read in a saving transaction is no longer the entry that a lookup outcome was decided for (see `saveLookupOutcome`)
    private func rewrittenSinceLookup(_ raw: [String: Any]) -> Bool {
        guard let expected = lookupOutcomeExpected else { return false }
        guard let current = QueueEntry(raw), sameEntry(mapped(current), expected) else {
            lookupOutcomeRewritten = true
            return true
        }
        return false
    }

    /// The entries as they are in the queue now, by entry id (an entry that was removed is absent)
    private func readMembers(_ members: [(index: Int, entry: QueueEntry)]) throws -> [NSNumber: QueueEntry] {
        if members.contains(where: { $0.entry.kind == .create }), let fault = QueueSyncUpTask.createRereadFault?() { throw fault }
        var found: [NSNumber: QueueEntry] = [:]
        try transact { transaction in
            let rows = try transaction.retrieve(usingSoupEntryIds: members.map { $0.entry.entryId }, fromSoupNamed: SyncQueue.soupName)
            for case let raw as [String: Any] in rows {
                if let entry = QueueEntry(raw) { found[entry.entryId] = entry }
            }
        }
        return found.mapValues { mapped($0) }
    }

    private func sameEntry(_ a: QueueEntry, _ b: QueueEntry) -> Bool {
        return a.status == SyncQueue.Status.pending.rawValue && a.kind == b.kind && a.recordId == b.recordId && a.parentRef == b.parentRef
            && NSDictionary(dictionary: a.changes).isEqual(to: b.changes)
    }

    /// Sends `members` in one Composite request. Nothing is sent when the queue changed since the batch was built.
    private func dispatchBatch(_ batch: Batch, members: [(index: Int, entry: QueueEntry)], decidedBefore: Set<ConflictKey>, target: QueueSyncUpTarget) {
        if shouldStop() { return }
        QueueSyncUpTask.beforeBatchDispatch?()
        if members.isEmpty { return replay(from: batch.end) }
        // One entry is left: the single path, with the conflict decision that was made, if the entry is still the one that was checked
        if members.count == 1 {
            let only = members[0]
            let fresh: [NSNumber: QueueEntry]
            do {
                fresh = try readMembers(members)
            } catch {
                return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
            }
            guard let current = fresh[only.entry.entryId] else { return replay(from: batch.end) }
            if !sameEntry(current, only.entry) {
                conflictDecided = decidedBefore
                return replay(from: batch.start)
            }
            return send(only.entry, next: batch.end)
        }
        // The CREATEs are registered as in flight, then every member is read again: a `deleteLocal` that committed before the registration
        // removed its entry (it is dropped), one that starts after it sees the registration
        let creates = members.filter { $0.entry.kind == .create }
        for member in creates {
            QueueSyncUpTask.beforeCreateRegistered?(member.entry)
            registerCreate(member.entry.entryId)
        }
        let unregisterCreates = { [self] in for member in creates { unregisterCreate(member.entry.entryId) } }
        let fresh: [NSNumber: QueueEntry]
        do {
            fresh = try readMembers(members)
        } catch {
            unregisterCreates()
            return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
        }
        var sendable: [(index: Int, entry: QueueEntry)] = []
        for member in members {
            guard let current = fresh[member.entry.entryId] else {
                // Removed meanwhile
                unregisterCreate(member.entry.entryId)
                continue
            }
            if !sameEntry(current, member.entry) {
                // Rewritten, parked or retried meanwhile: the decisions of this batch no longer hold. It is built and checked again.
                unregisterCreates()
                conflictDecided = decidedBefore
                return replay(from: batch.start)
            }
            sendable.append(member)
        }
        if sendable.count < 2 {
            unregisterCreates()
            if let only = sendable.first { return send(only.entry, next: batch.end) }
            return replay(from: batch.end)
        }
        let requests = sendable.compactMap { target.batchRestRequest(for: $0.entry) }
        guard requests.count == sendable.count else {
            unregisterCreates()
            return failSync(queueSync, failureMessage: "Could not build the request of queue entry \(sendable[0].entry.sequence)", error: QueueSyncUpTarget.recordError("No request for the entry"))
        }
        let ordered = sendable
        target.sendComposite(syncManager, requests: requests, refIds: ordered.map { entryKey($0.entry) }, onComplete: { [self] results in
            batchAnswered(batch, members: ordered, results: results)
        }, onFail: { [self] error in
            // The whole request failed: the sync stops, and only the first entry gets the attempt
            transportFailure(ordered[0].entry, error: error, message: "Server call failed for queue entry \(ordered[0].entry.sequence)")
        })
    }

    /// Persists the sub-responses in sequence order, each in its own transaction. A failure that stops the sync is remembered (the first
    /// one): the outcomes that follow are persisted, the failed ones are left untouched, and the failed status is published, and the
    /// replay gate released, after the last one.
    private func batchAnswered(_ batch: Batch, members: [(index: Int, entry: QueueEntry)], results: [String: CompositeSubResult]) {
        collectingStops = true
        pendingStop = nil
        for member in members {
            let entry = member.entry
            if let result = results[entryKey(entry)], result.isSuccess {
                serverWritten()
                _ = handle(complete(entry, response: result.body as? [String: Any]), entry: entry)
                unregisterCreate(entry.entryId)
                continue
            }
            let error = results[entryKey(entry)]?.asError ?? QueueSyncUpTarget.missingSubResponseError()
            let failure = QueueSyncUpTarget.classifyWriteFailure(error, kind: entry.kind)
            // After a failure that stops the sync: untouched (still pending, no attempt), except a DELETE the server says is already done
            if pendingStop != nil, failure != .alreadyDeleted {
                unregisterCreate(entry.entryId)
                continue
            }
            switch failure {
            case .transport:
                transportFailure(entry, error: error, message: "Server call failed for queue entry \(entry.sequence)")
            case .alreadyDeleted:
                _ = handle(complete(entry, response: nil), entry: entry)
            case .recordGone:
                _ = permanentFailure(entry, error: error, forcePark: true)
            case .permanent:
                _ = permanentFailure(entry, error: error)
            }
            unregisterCreate(entry.entryId)
        }
        collectingStops = false
        if let stop = pendingStop {
            pendingStop = nil
            return failSync(queueSync, failureMessage: stop.message, error: stop.error)
        }
        replay(from: batch.end)
    }

    // MARK: Conflict check

    /// Whether `entry` is compared with the server record before it is sent: an `UPDATE` or `DELETE` of a server record under
    /// `LEAVE_IF_CHANGED`, unless its record was already decided in this run or the entry was retried (`skipConflictCheck`).
    private func conflictKey(_ entry: QueueEntry, id: String? = nil) -> ConflictKey {
        return ConflictKey(type: entry.sobjectType ?? "", id: QueueSyncUpTask.orderKey(id ?? entry.recordId))
    }

    private func needsConflictCheck(_ entry: QueueEntry) -> Bool {
        guard queueSync.mergeMode == .leaveIfChanged,
              entry.kind == .update || entry.kind == .delete,
              !SyncTarget.isLocalId(entry.recordId) else { return false }
        let key = conflictKey(entry)
        if entry.skipConflictCheck {
            // The retried entry goes as it is, and so do the later entries of its record in this run
            conflictDecided.insert(key)
            return false
        }
        return !conflictDecided.contains(key)
    }

    /// Fetches the modification date of the server record (classified: a failure is never read as "not newer") and compares it
    /// with the one of the record soup, with the comparison of the flag-based sync up. A conflict parks the entry and its dependants,
    /// whatever the policy is (a conflict is a decision, not a failure).
    private func checkConflict(_ entry: QueueEntry, next: Int) {
        guard let target = queueTarget, let type = entry.sobjectType else { return }
        let key = conflictKey(entry)
        let field = target.modificationDateFieldName
        // The record soup is read here, outside of the callbacks: the store cannot be queried from inside a transaction
        var localTimestamp: String?
        do {
            try transact { transaction in
                localTimestamp = try record(transaction, entry.soupName, entry.recordId)?[field] as? String
            }
        } catch {
            return failSync(queueSync, failureMessage: "Could not read the record of queue entry \(entry.sequence)", error: error as NSError)
        }
        // No local date (the field was not synced down): nothing to compare, as in the flag-based sync up
        guard let timestamp = localTimestamp, !timestamp.isEmpty else {
            conflictDecided.insert(key)
            return send(entry, next: next)
        }
        let local = RecordModDate(timestamp: timestamp, isDeleted: entry.kind == .delete)
        // The entry may have been removed (an overwriting sync down) or parked while the request was in flight: nothing is sent or
        // written for it then. Returns the current entry, or nil after going on (or failing).
        let revalidate: () -> QueueEntry? = { [self] in
            if shouldStop() { return nil }
            do {
                if let current = try load(entryId: entry.entryId)?.entry { return current }
            } catch {
                failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
                return nil
            }
            replay(from: next)
            return nil
        }
        let decide: (RecordModDate) -> Void = { [self] remote in
            // The answer came after a stop or a cancellation: no new request
            guard let entry = revalidate() else { return }
            if target.isNewerThanServer(local, remoteModDate: remote) {
                conflictDecided.insert(key)
                if entry.kind == .delete && remote.isDeleted {
                    // Already deleted on the server: the delete is done, nothing to send (same outcome as a 404 on the DELETE)
                    if handle(complete(entry, response: nil), entry: entry) {
                        replay(from: next)
                    }
                } else {
                    send(entry, next: next)
                }
            } else {
                let message = remote.isDeleted ? "Server record was deleted" : "Server record changed since the last sync down"
                if permanentFailure(entry, error: QueueSyncUpTarget.recordError(message), forcePark: true) {
                    replay(from: next)
                }
            }
        }
        target.retrieveModificationDate(type, objectId: entry.recordId, onComplete: { response in
            decide(RecordModDate(timestamp: response?[field] as? String, isDeleted: false))
        }, onFail: { [self] error in
            if QueueSyncUpTarget.isRecordGone(error) {
                decide(RecordModDate(timestamp: nil, isDeleted: true))
                return
            }
            guard let entry = revalidate() else { return }
            if QueueSyncUpTarget.isTransportError(error) {
                transportFailure(entry, error: error, message: "Conflict check failed for queue entry \(entry.sequence)")
            } else if permanentFailure(entry, error: error) {
                replay(from: next)
            }
        })
    }

    private func send(_ entry: QueueEntry, next: Int) {
        guard let target = queueTarget else { return }
        // A CREATE is registered as in flight before it is dispatched, and read again after that: a `deleteLocal` that committed before the
        // registration removed the entry (nothing is sent), one that starts after it sees the registration (it queues a DELETE instead).
        // Register and re-read are atomic against the transaction of `deleteLocal`: that transaction reads the registry inside itself, and the
        // store runs its transactions one at a time on a serial queue. Either its read comes after the registration (it falls back to the
        // DELETE), or it ran entirely before the registration, and then it committed before the re-read below, which starts after the
        // registration (the entry is gone: nothing is sent). So the steps that precede `send` (conflict check, destination lookup) may
        // take as long as they like. The re-read checks that the entry exists; an entry parked meanwhile is handled by those steps.
        let isCreate = entry.kind == .create
        if isCreate {
            QueueSyncUpTask.beforeCreateRegistered?(entry)
            registerCreate(entry.entryId)
            // A store error fails the sync like the read of an entry does (nothing is sent, nothing is written on the entry, its dependants
            // wait); an entry that was read and is missing was removed by a `deleteLocal`: it is skipped
            let present: Bool
            do {
                present = try entryIsPresent(entry)
            } catch {
                unregisterCreate(entry.entryId)
                return failSync(queueSync, failureMessage: "Could not read a queue entry", error: error as NSError)
            }
            if !present {
                unregisterCreate(entry.entryId)
                return replay(from: next)
            }
        }
        let finished = { [self] in if isCreate { unregisterCreate(entry.entryId) } }
        target.sendRequest(syncManager, entry: entry, onComplete: { [self] response in
            serverWritten()
            let proceed = handle(complete(entry, response: response), entry: entry)
            finished()
            if proceed {
                replay(from: next)
            }
        }, onFail: { [self] error in
            switch QueueSyncUpTarget.classifyWriteFailure(error, kind: entry.kind) {
            case .transport:
                transportFailure(entry, error: error, message: "Server call failed for queue entry \(entry.sequence)",
                                 acceptedUnresolved: error.domain == QueueSyncUpTarget.unresolvedUpsertDomain)
                finished()
            case .alreadyDeleted:
                // Already deleted on the server
                if handle(complete(entry, response: nil), entry: entry) {
                    replay(from: next)
                }
            case .recordGone:
                recordGone(entry, error: error, next: next)
            case .permanent:
                let proceed = permanentFailure(entry, error: error)
                finished()
                if proceed { resolveRejectedUpsert(entry, next: next) }
            }
        })
    }

    // MARK: 404 on update

    /// The server says the record of an update no longer exists. `LEAVE_IF_CHANGED`: the entry is parked. `OVERWRITE`:
    /// the record is re-created from the record soup (plain POST of the `fieldlist` fields of the sync), and the old id
    /// is replaced by the new one like a local id. Without a `fieldlist` the entry is parked.
    private func recordGone(_ entry: QueueEntry, error: NSError, next: Int) {
        guard queueSync.mergeMode == .overwrite else {
            if permanentFailure(entry, error: error, forcePark: true) { replay(from: next) }
            return
        }
        let fieldlist = (queueSync.options.fieldlist as? [String]) ?? []
        guard !fieldlist.isEmpty else {
            let message = "404 on update: no fieldlist to re-create the record"
            if permanentFailure(entry, error: QueueSyncUpTarget.recordError(message), forcePark: true) { replay(from: next) }
            return
        }
        guard let target = queueTarget, let type = entry.sobjectType else {
            return failSync(queueSync, failureMessage: "Cannot re-create the record of queue entry \(entry.sequence)", error: QueueSyncUpTarget.recordError("No target or object type to re-create the record"))
        }
        // Everything is decided from fresh reads, in one transaction: a sync down may have dropped the entry or replaced the row while the update was in flight
        enum Verdict { case entryGone, rowMissing, park, recreate([String: Any]) }
        var verdict = Verdict.rowMissing
        refreshSoupExists(entry.soupName)
        do {
            try transact { transaction in
                guard let currentRaw = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any] else {
                    verdict = .entryGone
                    return
                }
                guard let stored = try record(transaction, entry.soupName, entry.recordId) else {
                    verdict = .rowMissing
                    return
                }
                let ownChanges = QueueEntry(currentRaw)?.changes ?? entry.changes
                let keyField = queueTarget?.externalIdFieldName() ?? ""
                // The re-create is sent only for a record that this entry alone edited, that has no external id, and whose body references nothing queued or unsent
                let ownEntries = try pendingEntries(transaction, entry.soupName, entry.recordId)
                var hasKey = false
                if !keyField.isEmpty, let value = stored[keyField], !(value is NSNull), (value as? String) != "" { hasKey = true }
                var body: [String: Any] = [:]
                let modificationDate = queueTarget?.modificationDateFieldName ?? ""
                let refs = refMap
                for name in fieldlist where stored[name] != nil && name != "Id" && name != idField && name != modificationDate && name != "attributes" && !name.hasPrefix("__") && !name.hasPrefix("_soup") {
                    let value = ownChanges[name] ?? stored[name]!
                    body[name] = (value as? String).flatMap { refs[$0] } ?? value
                }
                let queuedIds = try queuedRecordKeys(transaction)
                let unresolvedDestination = !blocks.conservativeTypes.isEmpty || deferredUpserts.contains { staleUpserts.contains($0.entryId) }
                let unsafe = body.values.contains { value in
                    guard let string = value as? String else { return false }
                    let key = QueueSyncUpTask.orderKey(string)
                    return SyncTarget.isLocalId(string) || queuedIds.contains(key) || blocks.ids.contains(key)
                        || (unresolvedDestination && QueueSyncUpTask.looksLikeServerId(string))
                }
                verdict = ownEntries.count == 1 && !hasKey && !unsafe ? .recreate(body) : .park
            }
        } catch {
            // The record soup was removed while the update was in flight: the row is gone with it
            refreshSoupExists(entry.soupName)
            if soupExists(entry.soupName) {
                return failSync(queueSync, failureMessage: "Could not read the record of queue entry \(entry.sequence)", error: error as NSError)
            }
            verdict = .rowMissing
        }
        switch verdict {
        case .entryGone:
            // The entry was dropped while the update was in flight (by a sync down): nothing is written
            replay(from: next)
        case .rowMissing:
            // The row disappeared while the update was in flight (deleted locally, or removed by a sync down): nothing to re-create from
            let missing = QueueSyncUpTarget.recordError("No record with \(idField) \(entry.recordId) in \(entry.soupName)")
            if permanentFailure(entry, error: missing) { replay(from: next) }
        case .park:
            let reason = QueueSyncUpTarget.recordError("404 on update: not re-created, the record has other queue entries, has an external id, or references a queued or unsent record")
            if permanentFailure(entry, error: reason, forcePark: true) { replay(from: next) }
        case .recreate(let fields):
            // A stop requested while the update was in flight: nothing new is sent
            if shouldStop() { return }
            sendRecreate(entry, target: target, type: type, fields: fields, next: next)
        }
    }

    private static func looksLikeServerId(_ value: String) -> Bool {
        return (value.count == 15 || value.count == 18) && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The record ids (`orderKey` form) that have an entry in the queue, any soup, any status.
    private func queuedRecordKeys(_ transaction: SmartStore.Transaction) throws -> Set<String> {
        let queue = SyncQueue.soupName
        let smartSql = "SELECT {\(queue):\(SyncQueue.recordIdField)} FROM {\(queue)}"
        let pageSize = QueueSyncUpTask.queuePageSize
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else {
            throw LocalWriteError.storeFailure.error("Could not build the queue query")
        }
        var keys = Set<String>()
        var page: UInt = 0
        while true {
            let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: []) as? [[Any]] ?? []
            for case let id as String in rows.compactMap({ $0.first }) { keys.insert(QueueSyncUpTask.orderKey(id)) }
            if rows.count < pageSize { return keys }
            page += 1
        }
    }

    private func sendRecreate(_ entry: QueueEntry, target: QueueSyncUpTarget, type: String, fields: [String: Any], next: Int) {
        target.recreateOnServer(type, fields: fields as NSDictionary, completionBlock: { [self] response in
            // A re-create under overwrite may give an external id to another record, like any write
            serverWritten()
            switch completeRecreate(entry, response: response) {
            case .done:
                replay(from: next)
            case .unexpected(let unexpected):
                transportFailure(entry, error: unexpected, message: "Unexpected answer for queue entry \(entry.sequence)")
            case .storeFailure(let storeError):
                failSync(queueSync, failureMessage: "Could not update the store after queue entry \(entry.sequence)", error: storeError)
            case .recordError(let rejected):
                if permanentFailure(entry, error: rejected) { replay(from: next) }
            }
        }, failBlock: { [self] failure in
            let failure = failure ?? QueueSyncUpTarget.recordError("The re-create failed")
            if QueueSyncUpTarget.isTransportError(failure) {
                transportFailure(entry, error: failure, message: "Server call failed for queue entry \(entry.sequence)")
            } else if permanentFailure(entry, error: failure) {
                replay(from: next)
            }
        })
    }

    /// The re-create succeeded: the record gets the new id in place (like the id of a created record), the replayed update
    /// is removed, and the entries that refer to the old id are rewritten.
    private func completeRecreate(_ entry: QueueEntry, response: [AnyHashable: Any]?) -> Outcome {
        guard let newId = response?[kCreatedId] as? String, QueueSyncUpTarget.isNonBlank(newId) else {
            return .unexpected(QueueSyncUpTarget.recordError("The server did not return the id of the re-created record"))
        }
        var dropped = false
        do {
            try transact { transaction in
                // A sync down may have saved the record, and dropped the entry, while the POST was in flight: the edits queued since target
                // the row as it is now, and must not follow the new id (the POSTed record is orphaned: a known limitation)
                dropped = try !completeCreate(transaction, entry, serverId: newId)
            }
        } catch {
            return .storeFailure(error as NSError)
        }
        if !dropped {
            idMap[RecordKey(soupName: entry.soupName, id: entry.recordId)] = newId
            conflictDecided.insert(conflictKey(entry, id: newId))
        }
        return .done
    }

    private static func orderKey(_ id: String) -> String {
        return QueueBlocks.orderKey(id)
    }

    private func isDeferred(_ entry: QueueEntry) -> Bool {
        return blocks.isDeferred(entry)
    }

    private func pendingLocalDelete(of entry: QueueEntry) -> Bool {
        var found = false
        try? transact { transaction in
            found = try pendingEntries(transaction, entry.soupName, entry.recordId).contains { $0.kind == .delete }
        }
        return found && !hasAcceptedUnresolvedCreate(entry)
    }

    private func hasAcceptedUnresolvedCreate(_ entry: QueueEntry) -> Bool {
        var found = false
        do {
            try transact { transaction in found = try hasAcceptedUnresolvedCreate(entry, in: transaction) }
        } catch {
            // Cannot tell: the safe answer is that the record may exist on the server
            QueueSyncUpTask.onUnresolvedCreateLookupFailed?(error)
            return true
        }
        return found
    }

    private func hasAcceptedUnresolvedCreate(_ entry: QueueEntry, in transaction: SmartStore.Transaction) throws -> Bool {
        return try pendingEntries(transaction, entry.soupName, entry.recordId).contains {
            $0.kind == .create && ($0.raw[SyncQueue.acceptedUnresolvedField] as? Bool == true || acceptedAtThisFailure.contains($0.entryId))
        }
    }

    /// The parked entries that block the later ones in this run (parked at the start, or parked during it).
    private var blockers: [QueueEntry] = []
    /// Entries left pending by this replay because a blocker was retried: the entries that depend on them wait too.
    private var waitingSources: [QueueEntry] = []

    private func block(_ entry: QueueEntry) {
        blocks.block(entry)
        blockedEntries.append(entry)
    }

    /// The entries blocked in `blocks` (to take one back: see `forget`).
    private var blockedEntries: [QueueEntry] = []
    /// The entries blocked in `retriedBlocks` (left pending because of a retry), for the same purpose.
    private var retriedEntries: [QueueEntry] = []

    private func retryBlock(_ entry: QueueEntry) {
        retriedBlocks.block(entry)
        retriedEntries.append(entry)
    }

    /// `entry` is gone (discarded while its destination was looked up): what it contributed to the blocks (its record and temp
    /// id, its external id key, the destination it resolved to) is taken back, so that it keeps no later entry waiting.
    private func forget(_ entry: QueueEntry) {
        // A discard removes several entries at once (a root and its dependants): every cached source is read again, in one
        // query, and each one that is gone is taken back, not only the one whose lookup noticed it
        var goneIds: Set<NSNumber> = [entry.entryId]
        var cached: [NSNumber: Bool] = [:]
        for source in blockedEntries + retriedEntries + blockers + waitingSources + deferredUpserts { cached[source.entryId] = true }
        let ids = Array(cached.keys)
        do {
            try transact { transaction in
                let rows = try transaction.retrieve(usingSoupEntryIds: ids, fromSoupNamed: SyncQueue.soupName)
                // (the rows come back without the ones that are gone: compare the ids that exist)
                var existing = Set<NSNumber>()
                for case let raw as [String: Any] in rows { if let id = raw[SmartStore.soupEntryId] as? NSNumber { existing.insert(id) } }
                for id in ids where !existing.contains(id) { goneIds.insert(id) }
            }
        } catch {
            // Only the entry that was noticed is taken back
        }
        blockedEntries.removeAll { goneIds.contains($0.entryId) }
        blockers.removeAll { goneIds.contains($0.entryId) }
        waitingSources.removeAll { goneIds.contains($0.entryId) }
        deferredUpserts.removeAll { goneIds.contains($0.entryId) }
        retriedEntries.removeAll { goneIds.contains($0.entryId) }
        for id in goneIds {
            staleUpserts.remove(id)
            parkedUpserts.remove(id)
            destinationBlocks[id] = nil
            retriedUpserts.remove(id)
        }
        // Both sets are rebuilt from their remaining sources (the destination of a retried upsert is in `retriedBlocks`)
        func apply(_ entries: [QueueEntry], to target: QueueBlocks, retried: Bool) {
            target.reset()
            for source in entries {
                target.block(source)
                if retriedUpserts.contains(source.entryId) != retried { continue }
                for (type, destination) in destinationBlocks[source.entryId] ?? [] {
                    switch destination {
                    case .found(let found):
                        target.serverIds[type, default: []].insert(QueueSyncUpTask.orderKey(found))
                        target.ids.insert(QueueSyncUpTask.orderKey(found))
                    case .inconclusive: target.conservativeTypes.insert(type)
                    case .notFound: break
                    }
                }
            }
        }
        apply(blockedEntries, to: blocks, retried: false)
        apply(retriedEntries, to: retriedBlocks, retried: true)
    }

    private func upsertKey(of entry: QueueEntry) -> UpsertKey? {
        return blocks.upsertKey(of: entry)
    }

    private func problem(with entry: QueueEntry, recordExists: Bool) -> String? {
        if entry.kind == nil { return "Unknown entry kind" }
        if entry.sobjectType?.isEmpty ?? true { return "The entry has no object type" }
        if !soupExists(entry.soupName) { return "Soup \(entry.soupName) does not exist" }
        if !recordExists { return "No record with \(idField) \(entry.recordId) in \(entry.soupName)" }
        if isAmbiguousReference(entry) {
            return "The local id \(entry.recordId) is used in several soups and other entries point to it: which record they mean cannot be told"
        }
        return queueTarget?.externalIdProblem(of: entry)
    }

    /// True for a create whose local id is shared by several soups (older versions only made ids unique per soup) and is
    /// the target of a `parentRef` or a `changes` value: the references cannot be attributed to one of the records.
    private func isAmbiguousReference(_ entry: QueueEntry) -> Bool {
        let id = entry.recordId
        guard entry.kind == .create, SyncTarget.isLocalId(id) else { return false }
        let soups = store.allSoupNames().filter { name in
            name != SyncQueue.soupName && store.indices(forSoupNamed: name).contains(where: { $0.path == idField })
        }
        let queue = SyncQueue.soupName
        let smartSql = "SELECT {\(queue):_soup} FROM {\(queue)} WHERE {\(queue):\(SyncQueue.recordIdField)} = ? OR {\(queue):\(SyncQueue.parentRefField)} = ? OR {\(queue):\(SyncQueue.changesField)} LIKE ?"
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: QueueSyncUpTask.queuePageSize) else { return false }
        var usedIn = Set<String>()
        var referenced = false
        try? transact { transaction in
            for soup in soups where ((try? transaction.lookupSoupEntryId(soupNamed: soup, fieldPath: idField, fieldValue: id)) ?? nil) != nil {
                usedIn.insert(soup)
            }
            var page: UInt = 0
            while true {
                let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: [id, id, "%\(QueueSyncUpTask.jsonString(id))%"]) as? [[Any]] ?? []
                for case let raw as [String: Any] in rows.compactMap({ $0.first }) {
                    if raw[SyncQueue.recordIdField] as? String == id, let soup = raw[SyncQueue.soupNameField] as? String { usedIn.insert(soup) }
                    if raw[SyncQueue.parentRefField] as? String == id { referenced = true }
                    if let changes = raw[SyncQueue.changesField] as? [String: Any], changes.values.contains(where: { $0 as? String == id }) { referenced = true }
                }
                if rows.count < QueueSyncUpTask.queuePageSize { break }
                page += 1
            }
        }
        return usedIn.count > 1 && referenced
    }

    /// Fails the sync if the outcome is a store failure. Returns true if the sync can go on.
    private func handle(_ outcome: Outcome, entry: QueueEntry) -> Bool {
        switch outcome {
        case .done:
            return true
        case .recordError(let error):
            return permanentFailure(entry, error: error)
        case .unexpected(let error):
            // The server accepted the create (2xx) but its answer has no usable id: the record may exist there
            if collectingStops, pendingStop != nil, entry.kind == .create {
                // The batch has stopped already: the acceptance is kept, without another attempt (and without parking at maxAttempts)
                do {
                    try writeFailure(entry, error: error, park: false, includeRecord: false, acceptedUnresolved: true, chargeAttempt: false, syncEnds: true)
                } catch {
                    MobileSyncLogger.default.e(QueueSyncUpTask.self, message: "Could not keep the acceptance of queue entry \(entry.sequence): \(error)")
                }
                return false
            }
            transportFailure(entry, error: error, message: "Unexpected answer for queue entry \(entry.sequence)", acceptedUnresolved: entry.kind == .create)
            return false
        case .storeFailure(let error):
            stopSync("Could not update the store after queue entry \(entry.sequence)", error)
            return false
        }
    }

    // MARK: Reads

    /// Reads an entry (it is re-read right before it is replayed, because the remapping rewrites later entries) and
    /// whether its record exists. Returns nil if the entry is gone or no longer pending.
    /// Reads the entry (a pending one, or any status with `anyStatus`: a parked upsert is looked up again too)
    private func load(entryId: NSNumber, anyStatus: Bool = false) throws -> (entry: QueueEntry, recordExists: Bool)? {
        var loaded: QueueEntry?
        try transact { transaction in
            guard let raw = try transaction.retrieve(usingSoupEntryIds: [entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any],
                  var entry = QueueEntry(raw),
                  anyStatus || entry.status == SyncQueue.Status.pending.rawValue else {
                return
            }
            entry = mapped(entry)
            loaded = entry
        }
        guard let entry = loaded else { return nil }
        // The store is not used inside a transaction block: check the soup before the lookup
        refreshSoupExists(entry.soupName)
        var exists = false
        if soupExists(entry.soupName) {
            try transact { transaction in
                exists = try recordEntryId(transaction, entry.soupName, entry.recordId) != nil
            }
        }
        return (entry, exists)
    }

    /// Safety net: maps the local ids that this run has already replaced
    private func mapped(_ entry: QueueEntry) -> QueueEntry {
        // The external id of a create that is not a local id (the old server id of a re-created record, a literal value) stays as it is
        var keepField: String?
        if entry.kind == .create, let field = queueTarget?.externalIdFieldName(), let value = entry.changes[field] as? String, !SyncTarget.isLocalId(value) {
            keepField = field
        }
        if let remapped = QueueSyncUpTarget.remapped(entry.raw, own: ownMap(inSoup: entry.soupName), refs: refMap, keepField: keepField), let remappedEntry = QueueEntry(remapped) {
            return remappedEntry
        }
        return entry
    }

    /// Local ids replaced in this run in `soupName` (for the `recordId` of an entry of that soup).
    private func ownMap(inSoup soupName: String) -> [String: String] {
        return Dictionary(uniqueKeysWithValues: idMap.filter { $0.key.soupName == soupName }.map { ($0.key.id, $0.value) })
    }

    /// Local ids replaced in this run, any soup (local ids used in references are unique store-wide).
    private var refMap: [String: String] {
        return Dictionary(idMap.map { ($0.key.id, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// Soups known to exist (`SmartStore.soupExists` must not be called from a transaction block).
    private var existingSoups = Set<String>()

    /// Test hook: called before the row of a lookup remap is written; a throw rolls the replay transaction back.
    static var beforeRowRemap: ((_ soupName: String, _ recordId: String) throws -> Void)?

    private func refreshSoupExists(_ soupName: String) {
        if store.soupExists(forName: soupName) {
            existingSoups.insert(soupName)
        } else {
            existingSoups.remove(soupName)
        }
    }

    private func soupExists(_ soupName: String) -> Bool {
        return existingSoups.contains(soupName)
    }

    /// The soup entry id of the row of `id` or of its other form (15 / 18 characters), other than `excluding`.
    private func equivalentRecordEntryId(_ transaction: SmartStore.Transaction, _ soupName: String, _ id: String, excluding: NSNumber) throws -> NSNumber? {
        for candidate in QueueSyncUpTask.equivalentIds(id) {
            if let found = try recordEntryId(transaction, soupName, candidate), found != excluding { return found }
        }
        return nil
    }

    /// `id` and its other form: the 15-character prefix of an 18-character id, or the 18-character form of a 15-character one.
    static func equivalentIds(_ id: String) -> [String] {
        if SyncTarget.isLocalId(id) { return [id] }
        if id.count == 18 { return [id, String(id.prefix(15))] }
        if id.count == 15, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ012345")
            let chars = Array(id)
            let suffix = (0..<3).map { chunk -> Character in
                var bits = 0
                for i in 0..<5 where chars[chunk * 5 + i].isUppercase { bits |= 1 << i }
                return alphabet[bits]
            }
            return [id, id + String(suffix)]
        }
        return [id]
    }

    private func recordEntryId(_ transaction: SmartStore.Transaction, _ soupName: String, _ id: String) throws -> NSNumber? {
        return try transaction.lookupSoupEntryId(soupNamed: soupName, fieldPath: idField, fieldValue: id)
    }

    private func record(_ transaction: SmartStore.Transaction, _ soupName: String, _ id: String) throws -> [String: Any]? {
        guard soupExists(soupName), let entryId = try recordEntryId(transaction, soupName, id) else {
            return nil
        }
        return try transaction.retrieve(usingSoupEntryIds: [entryId], fromSoupNamed: soupName).first as? [String: Any]
    }

    // MARK: Writes

    enum Outcome {
        case done
        case recordError(NSError)
        case unexpected(NSError)
        case storeFailure(NSError)
    }

    /// Runs `work` in one SmartStore transaction; an error thrown by `work` rolls it back and is thrown to the caller.
    private func transact(_ work: (SmartStore.Transaction) throws -> Void) throws {
        try store.performTransaction { transaction in
            do {
                try work(transaction)
            } catch {
                transaction.fail(with: error as NSError)
            }
        }
    }

    private func clean(_ record: inout [String: Any]) {
        record[kSyncTargetLocal] = false
        record[kSyncTargetLocallyCreated] = false
        record[kSyncTargetLocallyUpdated] = false
        record[kSyncTargetLocallyDeleted] = false
        record[kSyncTargetLastError] = nil
    }

    private func upsert(_ transaction: SmartStore.Transaction, _ record: [String: Any], into soupName: String) throws {
        let saved = try transaction.upsert(entries: [record], forSoupNamed: soupName, withExternalIdPath: SmartStore.soupEntryId)
        if saved.isEmpty {
            throw LocalWriteError.storeFailure.error("The entry was not saved in \(soupName)")
        }
    }

    /// The server accepted the entry: removes it and updates the record (and, for a create, the references to it).
    private func complete(_ entry: QueueEntry, response: [AnyHashable: Any]?) -> Outcome {
        var serverId: String?
        if entry.kind == .create {
            serverId = response?[kCreatedId] as? String
            if !(serverId.map { QueueSyncUpTarget.isNonBlank($0) } ?? false) {
                return .unexpected(QueueSyncUpTarget.recordError("The server did not return the id of the created record"))
            }
        }
        var createDropped = false
        let soups = entry.kind == .create && SyncTarget.isLocalId(entry.recordId) ? rowSoups() : []
        do {
            try transact { transaction in
                switch entry.kind {
                case .create:
                    guard let serverId = serverId else { return }
                    createDropped = try !completeCreate(transaction, entry, serverId: serverId, rowSoups: soups)
                case .update:
                    try completeUpdate(transaction, entry)
                case .delete:
                    try completeDelete(transaction, entry)
                case .none:
                    break
                }
            }
        } catch {
            return .storeFailure(error as NSError)
        }
        if entry.kind == .create, !createDropped, let serverId = serverId {
            if SyncTarget.isLocalId(entry.recordId) {
                idMap[RecordKey(soupName: entry.soupName, id: entry.recordId)] = serverId
            }
            // The server record was just written: its later entries are not compared with it
            conflictDecided.insert(conflictKey(entry, id: serverId))
        }
        return .done
    }

    /// Temp-id remapping, in one transaction with the removal of the replayed entry: the record gets the server id
    /// (in place, by soup entry id) and is cleaned, and the pending entries that refer to the local id are rewritten.
    /// Returns false, and changes nothing, if the entry is no longer queued (a sync down saved the record and dropped it while the request was in flight).
    @discardableResult
    private func completeCreate(_ transaction: SmartStore.Transaction, _ entry: QueueEntry, serverId: String, rowSoups: Set<String>? = nil) throws -> Bool {
        guard try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first is [String: Any] else { return false }
        let localId = entry.recordId
        try transaction.remove(entryIds: [entry.entryId], forSoupNamed: SyncQueue.soupName)
        let referencing = try rewritePendingEntries(transaction, from: localId, to: serverId, replayed: entry)
        // The rows are remapped only for a local id: after a re-create the replaced id is an old server id, a legitimate value of other records
        let remapsRows = SyncTarget.isLocalId(localId)
        if remapsRows, let soups = rowSoups {
            try remapRows(transaction, referencing, from: localId, to: serverId, soups: soups)
        }
        if var record = try record(transaction, entry.soupName, localId) {
            if remapsRows { _ = remapLookups(&record, from: localId, to: serverId) }
            var duplicate = false
            var existingId = serverId
            var cachedDate: Any?
            // A row with the server id can already exist (sync down, or an upsert that updated an existing record):
            // it is replaced by the rewritten local row, which keeps the fields that the upsert did not touch
            if let localEntryId = try recordEntryId(transaction, entry.soupName, localId),
               let existing = try equivalentRecordEntryId(transaction, entry.soupName, serverId, excluding: localEntryId) {
                // The row may hold the same record under its other (15 / 18 characters) form of the id
                let cached = try transaction.retrieve(usingSoupEntryIds: [existing], fromSoupNamed: entry.soupName).first as? [String: Any]
                existingId = cached?[idField] as? String ?? serverId
                for (name, value) in cached ?? [:] where record[name] == nil && !name.hasPrefix("_soup") && name != kSyncTargetLastError {
                    record[name] = value
                }
                cachedDate = queueTarget.flatMap { cached?[$0.modificationDateFieldName] }
                try transaction.remove(entryIds: [existing], forSoupNamed: entry.soupName)
                duplicate = true
            }
            record[idField] = serverId
            if duplicate {
                // The later edits queued for the server record were made on the removed row: apply them, in queue
                // order, over the surviving one
                // The edits of both rows (this one and the duplicate) go in the order they were queued
                var edits = try pendingEntries(transaction, entry.soupName, serverId)
                if existingId != serverId { edits += try pendingEntries(transaction, entry.soupName, existingId) }
                for later in edits.sorted(by: { $0.sequence < $1.sequence }) where later.kind == .update && later.sequence > entry.sequence {
                    record.merge(later.changes) { _, new in new }
                }
                // The edits queued under the other form of the id now belong to the surviving row
                if existingId != serverId {
                    var moved = try pendingEntries(transaction, entry.soupName, existingId).map { $0.raw }
                    for index in moved.indices { moved[index][SyncQueue.recordIdField] = serverId }
                    if !moved.isEmpty { try upsert(transaction, moved, into: SyncQueue.soupName) }
                }
            }
            // The last-synced time is the cached one (none for a new record), never a value that the caller put in the create or in
            // a queued edit: set after the edits are applied
            if let field = queueTarget?.modificationDateFieldName { record[field] = cachedDate }
            // The entries of the record now carry the server id: they decide whether the record stays dirty
            let remaining = try pendingKinds(transaction, entry.soupName, serverId)
            settle(&record, pending: remaining)
            if duplicate && remaining.contains(SyncQueue.Kind.delete.rawValue) { record[kSyncTargetLocallyDeleted] = true }
            try upsert(transaction, record, into: entry.soupName)
        } else {
            // The app removed the record meanwhile: the create succeeded on the server, only the entries are rewritten
            MobileSyncLogger.default.w(QueueSyncUpTask.self, message: "Record \(localId) is no longer in \(entry.soupName)")
        }
        return true
    }

    /// Replaces `localId` by `serverId` in the `recordId` of the entries of the soup of the replayed create, and in the
    /// `parentRef` and `changes` values of the entries of any soup (local ids are unique store-wide)
    /// and in their `changes` values that are exactly `localId` (top-level strings only).
    /// Returns the rows that the entries designate and whose `changes` hold `localId` as a top-level value (decoded, exact), other than
    /// the rows of the created record itself: the candidates of `remapRows`. They are collected from the entries as read, before they are rewritten.
    @discardableResult
    private func rewritePendingEntries(_ transaction: SmartStore.Transaction, from localId: String, to serverId: String, replayed: QueueEntry) throws -> [RecordKey] {
        let queue = SyncQueue.soupName
        // The LIKE only preselects; the exact match is checked in `remapped`
        let smartSql = "SELECT {\(queue):_soup} FROM {\(queue)} WHERE {\(queue):\(SyncQueue.recordIdField)} = ? OR {\(queue):\(SyncQueue.parentRefField)} = ? OR {\(queue):\(SyncQueue.changesField)} LIKE ?"
        let pageSize = QueueSyncUpTask.queuePageSize
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else {
            throw LocalWriteError.storeFailure.error("Could not build the queue query")
        }
        // The changes are stored as JSON: the id is searched as it is serialized (quotes, backslashes and slashes escaped)
        let args: [Any] = [localId, localId, "%\(QueueSyncUpTask.jsonString(localId))%"]
        var rewritten: [[String: Any]] = []
        var referencing: [RecordKey] = []
        var seen = Set<RecordKey>()
        let externalField = queueTarget?.externalIdFieldName()
        var page: UInt = 0
        while true {
            let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: args) as? [[Any]] ?? []
            for case let raw as [String: Any] in rows.compactMap({ $0.first }) {
                if let id = raw[SmartStore.soupEntryId] as? NSNumber, id == replayed.entryId { continue }
                if let soup = raw[SyncQueue.soupNameField] as? String, let recordId = raw[SyncQueue.recordIdField] as? String,
                   !(soup == replayed.soupName && recordId == localId),
                   (raw[SyncQueue.changesField] as? [String: Any])?.values.contains(where: { $0 as? String == localId }) == true {
                    let key = RecordKey(soupName: soup, id: recordId)
                    if seen.insert(key).inserted { referencing.append(key) }
                }
                // The record id of an entry is only replaced in the soup of the replayed create
                let own = (raw[SyncQueue.soupNameField] as? String) == replayed.soupName ? [localId: serverId] : [:]
                // After a re-create the replaced id is an old server id: the external id of a pending create keeps that value
                let isCreate = raw[SyncQueue.kindField] as? String == SyncQueue.Kind.create.rawValue
                let keepField = isCreate && !SyncTarget.isLocalId(localId) ? externalField : nil
                if var mapped = QueueSyncUpTarget.remapped(raw, own: own, refs: [localId: serverId], keepField: keepField) {
                    // A local id in the external id field means a plain create: the remapped value must not make it an upsert
                    // (the old server id of a re-created record is a valid external id: that create stays an upsert)
                    if SyncTarget.isLocalId(localId), raw[SyncQueue.kindField] as? String == SyncQueue.Kind.create.rawValue, let field = externalField,
                       (raw[SyncQueue.changesField] as? [String: Any])?[field] as? String == localId {
                        mapped[SyncQueue.plainCreateField] = true
                    }
                    rewritten.append(mapped)
                }
            }
            if rows.count < pageSize { break }
            page += 1
        }
        if !rewritten.isEmpty {
            try upsert(transaction, rewritten, into: queue)
        }
        return referencing
    }

    /// Soups whose rows the replay may rewrite (they exist and index the id field). `SmartStore.soupExists` / `indices` cannot be
    /// called inside a transaction: this is computed before it.
    private func rowSoups() -> Set<String> {
        return Set(store.allSoupNames().filter { name in
            name != SyncQueue.soupName && store.indices(forSoupNamed: name).contains(where: { $0.path == idField })
        })
    }

    /// Replaces the top-level string fields equal to `localId` by `serverId`. The id field and the internal fields are not touched.
    /// Returns whether a field changed.
    private func remapLookups(_ record: inout [String: Any], from localId: String, to serverId: String) -> Bool {
        let dateField = queueTarget?.modificationDateFieldName
        var changed = false
        for (name, value) in record where value as? String == localId {
            if name == idField || name == dateField || name == kSyncTargetLastError || name.hasPrefix("__") || name.hasPrefix("_soup") { continue }
            record[name] = serverId
            changed = true
        }
        return changed
    }

    /// The lookup fields of the rows that the pending entries designate hold `localId` too (the write API wrote the same values to
    /// the row and to the entry): they get the server id, in place and in the transaction of the entries. Rows that are gone, and
    /// soups that are gone or lack the id index, are skipped.
    private func remapRows(_ transaction: SmartStore.Transaction, _ rows: [RecordKey], from localId: String, to serverId: String, soups: Set<String>) throws {
        for key in rows where soups.contains(key.soupName) {
            var entryId: NSNumber?
            for candidate in QueueSyncUpTask.equivalentIds(key.id) {
                entryId = try recordEntryId(transaction, key.soupName, candidate)
                if entryId != nil { break }
            }
            guard let rowId = entryId,
                  var row = try transaction.retrieve(usingSoupEntryIds: [rowId], fromSoupNamed: key.soupName).first as? [String: Any],
                  remapLookups(&row, from: localId, to: serverId) else { continue }
            try QueueSyncUpTask.beforeRowRemap?(key.soupName, key.id)
            try upsert(transaction, row, into: key.soupName)
        }
    }

    /// `value` as a JSON string literal, with its quotes.
    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]), let array = String(data: data, encoding: .utf8) else {
            return "\"\(value)\""
        }
        return String(array.dropFirst().dropLast())
    }

    private func upsert(_ transaction: SmartStore.Transaction, _ records: [[String: Any]], into soupName: String) throws {
        let saved = try transaction.upsert(entries: records, forSoupNamed: soupName, withExternalIdPath: SmartStore.soupEntryId)
        if saved.count != records.count {
            throw LocalWriteError.storeFailure.error("The entries were not saved in \(soupName)")
        }
    }

    /// The record is cleaned only if no other entry for it remains: otherwise it stays dirty for the remaining entries.
    private func completeUpdate(_ transaction: SmartStore.Transaction, _ entry: QueueEntry) throws {
        // The entry may have been dropped while the update was in flight (a sync down saved the record): the saved row is left as it is
        guard try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first is [String: Any] else { return }
        try transaction.remove(entryIds: [entry.entryId], forSoupNamed: SyncQueue.soupName)
        guard var record = try record(transaction, entry.soupName, entry.recordId) else { return }
        settle(&record, pending: try pendingKinds(transaction, entry.soupName, entry.recordId))
        try upsert(transaction, record, into: entry.soupName)
    }

    /// Flags of a record whose entry was just replayed: clean if `pending` (the kinds of the entries that remain for the
    /// record) is empty, otherwise dirty as the remaining entries need (a pending delete stays flagged).
    private func settle(_ record: inout [String: Any], pending: Set<String>) {
        if pending.isEmpty {
            clean(&record)
        } else {
            // __last_error__ belongs to a failed entry that remains: it is kept
            record[kSyncTargetLocal] = true
            record[kSyncTargetLocallyCreated] = false
            record[kSyncTargetLocallyUpdated] = pending.contains(SyncQueue.Kind.update.rawValue)
        }
    }

    /// All the entries (pending or parked) of a record, paging through the result.
    private func entryIds(_ transaction: SmartStore.Transaction, _ soupName: String, _ recordId: String) throws -> [NSNumber] {
        let queue = SyncQueue.soupName
        let smartSql = "SELECT {\(queue):\(SmartStore.soupEntryId)} FROM {\(queue)} WHERE {\(queue):\(SyncQueue.soupNameField)} = ? AND {\(queue):\(SyncQueue.recordIdField)} = ? ORDER BY {\(queue):\(SmartStore.soupEntryId)} ASC"
        let pageSize = QueueSyncUpTask.queuePageSize
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else {
            throw LocalWriteError.storeFailure.error("Could not build the queue query")
        }
        var ids: [NSNumber] = []
        var page: UInt = 0
        while true {
            let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: [soupName, recordId])
            ids.append(contentsOf: rows.compactMap { ($0 as? [Any])?.first as? NSNumber })
            if rows.count < pageSize { return ids }
            page += 1
        }
    }

    /// The entries (pending or parked) of a record, in queue order.
    private func pendingEntries(_ transaction: SmartStore.Transaction, _ soupName: String, _ recordId: String) throws -> [QueueEntry] {
        let queue = SyncQueue.soupName
        let smartSql = "SELECT {\(queue):_soup} FROM {\(queue)} WHERE {\(queue):\(SyncQueue.soupNameField)} = ? AND {\(queue):\(SyncQueue.recordIdField)} = ? ORDER BY {\(queue):\(SyncQueue.sequenceField)} ASC"
        let pageSize = QueueSyncUpTask.queuePageSize
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else {
            throw LocalWriteError.storeFailure.error("Could not build the queue query")
        }
        var entries: [QueueEntry] = []
        var page: UInt = 0
        while true {
            let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: [soupName, recordId])
            entries.append(contentsOf: rows.compactMap { (($0 as? [Any])?.first as? [String: Any]).flatMap { QueueEntry($0) } })
            if rows.count < pageSize { return entries }
            page += 1
        }
    }

    /// Kinds of the entries (pending or parked) that remain in the queue for a record.
    private func pendingKinds(_ transaction: SmartStore.Transaction, _ soupName: String, _ recordId: String) throws -> Set<String> {
        let queue = SyncQueue.soupName
        let smartSql = "SELECT DISTINCT {\(queue):\(SyncQueue.kindField)} FROM {\(queue)} WHERE {\(queue):\(SyncQueue.soupNameField)} = ? AND {\(queue):\(SyncQueue.recordIdField)} = ?"
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: 1000) else {
            throw LocalWriteError.storeFailure.error("Could not build the queue query")
        }
        let rows = try transaction.query(using: querySpec, startingFromPageIndex: 0, whereArgs: [soupName, recordId])
        return Set(rows.compactMap { ($0 as? [Any])?.first as? String })
    }

    private func completeDelete(_ transaction: SmartStore.Transaction, _ entry: QueueEntry) throws {
        // The record is gone: every other entry for it goes too (earlier entries of a record that never reached the
        // server, or leftovers of one that did)
        // The entry may have been dropped while the delete was in flight (a sync down saved the record): what is queued now is newer than the delete
        guard let raw = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any] else { return }
        if rewrittenSinceLookup(raw) { return }
        var ids = try entryIds(transaction, entry.soupName, entry.recordId)
        if !ids.contains(entry.entryId) { ids.append(entry.entryId) }
        try transaction.remove(entryIds: ids, forSoupNamed: SyncQueue.soupName)
        if soupExists(entry.soupName), let recordId = try recordEntryId(transaction, entry.soupName, entry.recordId) {
            try transaction.remove(entryIds: [recordId], forSoupNamed: entry.soupName)
        }
    }

    // MARK: Parking

    /// Parked entries of earlier sequence block the entry that the replay reaches: same record, same server id, references,
    /// same upsert key.
    /// Returns the activated upserts (entries with an upsert key), whose destination is still to be blocked.
    private func activateParkedSeeds(before sequence: Int) throws -> [(entry: QueueEntry, retried: Bool)] {
        var upserts: [(entry: QueueEntry, retried: Bool)] = []
        while seedIndex < parkedSeeds.count && parkedSeeds[seedIndex].sequence < sequence {
            let snapshot = parkedSeeds[seedIndex]
            // The row is read again: a create replayed since the snapshot (or since this entry was parked) rewrote its record id
            // and references, and it is the current ones that block the later entries
            var currentRaw: [String: Any]?
            try transact { transaction in
                currentRaw = try transaction.retrieve(usingSoupEntryIds: [snapshot.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any]
            }
            guard let raw = currentRaw, let seed = QueueEntry(raw) else {
                seedIndex += 1
                continue
            }
            // The seed may have been retried since the snapshot: it is not sent in this run, so what depends on it waits
            if raw[SyncQueue.statusField] as? String != SyncQueue.Status.parked.rawValue {
                retryBlock(seed)
                // Its destination is blocked too (for this run only): a newer update addressed to that record must not overtake it
                if upsertKey(of: seed) != nil { upserts.append((seed, true)) }
                seedIndex += 1
                continue
            }
            block(seed)
            blockers.append(seed)
            if upsertKey(of: seed) != nil { upserts.append((seed, false)) }
            seedIndex += 1
        }
        return upserts
    }

    /// Blocks the destination of each parked upsert (the record that it would update): a later UPDATE or DELETE on that
    /// server id (or on another soup's copy) is parked too. If the lookup is inconclusive the object type is blocked
    /// (conservative); a transport failure fails the sync.
    private func blockDestinations(of upserts: ArraySlice<(entry: QueueEntry, retried: Bool)>, then: @escaping () -> Void) {
        // Looked up like a deferred upsert: a successful write may move its external id to another record, so the
        // destination is looked up again before a later entry that could address it is sent
        for (upsert, retried) in upserts {
            deferredUpserts.append(upsert)
            parkedUpserts.insert(upsert.entryId)
            // A retried upsert is not sent in this run: its destination (also after a refresh) only keeps later entries pending
            if retried { retriedUpserts.insert(upsert.entryId) }
        }
        // Iterative: an answer that is already known (cached key) calls back synchronously, and a recursion through
        // thousands of parked upserts sharing a key would overflow the stack
        let items = Array(upserts)
        var next = 0
        var driving = false
        func drive() {
            if driving { return }
            driving = true
            while next < items.count {
                let (upsert, retried) = items[next]
                next += 1
                guard let type = upsert.sobjectType else { continue }
                var answeredInline = true
                var answered = false
                lookupDestination(upsert, bump: false) { [self] destination in
                    if shouldStop() { return }
                    blockDestination(destination, type: type, into: retried ? retriedBlocks : nil, source: upsert)
                    answered = true
                    if !answeredInline { driving = false; drive() }
                }
                answeredInline = false
                if !answered { return }   // the answer comes later and resumes the loop
            }
            driving = false
            then()
        }
        drive()
    }

    private var policy: QueuePermanentErrorPolicy { return queueTarget?.onPermanentError ?? .park }

    private var maxAttempts: Int { return max(0, queueTarget?.maxAttempts ?? 0) }

    /// The entries after `root` that the closure of the blocked sets reaches (upserts, whose destination needs a lookup, and
    /// the entries that depend on them are left to the loop, except when the sync ends: `sameDestination`).
    /// Roots are blocked first, then every later entry that is deferred joins the closure (transitive).
    private func dependants(of root: QueueEntry, sameDestination: Bool = false) throws -> [QueueEntry] {
        block(root)
        blockers.append(root)
        // The dependants block each other (transitive) while the closure is computed, but the block of a dependant applies only
        // to the entries after it: the sets are restored, and each dependant joins the parked seeds that the replay activates
        // when it passes their sequence (an earlier independent entry of the same record must still be sent)
        let saved = (blocks.records, blocks.ids, blocks.serverIds, blocks.upserts, blocks.conservativeTypes, blockedEntries)
        var result: [QueueEntry] = []
        defer {
            (blocks.records, blocks.ids, blocks.serverIds, blocks.upserts, blocks.conservativeTypes, blockedEntries) = saved
            for child in result {
                let at = parkedSeeds[seedIndex...].firstIndex { $0.sequence > child.sequence } ?? parkedSeeds.endIndex
                parkedSeeds.insert(child, at: at)
            }
        }
        // The queue as it is now: an entry appended while the request was in flight depends on the root too
        for entryId in try SyncQueue.entries(in: store).filter({ $0.status == SyncQueue.Status.pending.rawValue }).map({ $0.entryId }) {
            guard let loaded = try load(entryId: entryId), loaded.entry.sequence > root.sequence else { continue }
            // An upsert create of another destination has a destination to look up before it is parked: the replay loop handles it,
            // unless the sync ends here (no replay follows): every dependant of the root, by reference or by destination, is parked
            // with it then. One of the same key needs no lookup: its destination is the root's, which is blocked
            guard upsertKey(of: loaded.entry).map({ sameDestination || blocks.upserts.contains($0.caseFolded) }) ?? true, isDeferred(loaded.entry) else { continue }
            block(loaded.entry)
            result.append(loaded.entry)
        }
        return result
    }

    /// Writes `lastError` and `attempts` + 1 in the entry (and optionally parks it with its dependants, and sets the
    /// `__last_error__` of its record), in one transaction.
    /// Returns false if the entry is gone (a sync down dropped it while the request was in flight): nothing is written then.
    @discardableResult
    private func writeFailure(_ entry: QueueEntry, error: NSError, park: Bool, includeRecord: Bool, acceptedUnresolved: Bool = false, chargeAttempt: Bool = true, syncEnds: Bool = false) throws -> Bool {
        do {
            return try writeFailureOnce(entry, error: error, park: park, includeRecord: includeRecord, acceptedUnresolved: acceptedUnresolved, chargeAttempt: chargeAttempt, syncEnds: syncEnds)
        } catch let writeError {
            // The record soup was removed while the request was in flight: the transaction (the queue write too) is rolled back. The failure is written
            // again without the record, which is gone with its soup
            guard includeRecord else { throw writeError }
            refreshSoupExists(entry.soupName)
            if soupExists(entry.soupName) { throw writeError }
            return try writeFailureOnce(entry, error: error, park: park, includeRecord: false, acceptedUnresolved: acceptedUnresolved, chargeAttempt: chargeAttempt, syncEnds: syncEnds)
        }
    }

    private func writeFailureOnce(_ entry: QueueEntry, error: NSError, park: Bool, includeRecord: Bool, acceptedUnresolved: Bool, chargeAttempt: Bool, syncEnds: Bool) throws -> Bool {
        let lastError = QueueSyncUpTarget.lastError(error)
        // The entry may be gone already (a sync down saved its record while the request was in flight): it blocks nothing then
        var children: [QueueEntry] = []
        if acceptedUnresolved { acceptedAtThisFailure.insert(entry.entryId) }
        defer { acceptedAtThisFailure.remove(entry.entryId) }
        // What the replay holds back is changed by the search for the dependants: put back if the row turns out to be rewritten (see `saveLookupOutcome`)
        let held = (blocks.records, blocks.ids, blocks.serverIds, blocks.upserts, blocks.conservativeTypes, blockedEntries, blockers, parkedSeeds)
        defer {
            if lookupOutcomeRewritten {
                (blocks.records, blocks.ids, blocks.serverIds, blocks.upserts, blocks.conservativeTypes, blockedEntries, blockers, parkedSeeds) = held
            }
        }
        if park {
            var exists = false
            try transact { transaction in
                if let row = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any] {
                    exists = !rewrittenSinceLookup(row)
                }
            }
            if exists { children = try dependants(of: entry, sameDestination: syncEnds) }
        }
        var written = false
        // (a child left pending because a blocker was retried blocks the later entries as a retried seed, when the replay passes it)
        var waiting: [QueueEntry] = []
        try transact { transaction in
            // Re-read in the transaction: the entry may be gone, or rewritten (its references remapped) since it was read for the replay.
            // Only the failure fields are updated, on the current row.
            guard var raw = try transaction.retrieve(usingSoupEntryIds: [entry.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any] else { return }
            if rewrittenSinceLookup(raw) { return }
            written = true
            raw[SyncQueue.lastErrorField] = lastError
            if chargeAttempt { raw[SyncQueue.attemptsField] = entry.attempts + 1 }
            if acceptedUnresolved { raw[SyncQueue.acceptedUnresolvedField] = true }
            if park { raw[SyncQueue.statusField] = SyncQueue.Status.parked.rawValue }
            try upsert(transaction, raw, into: SyncQueue.soupName)
            if park {
                // The blockers are read again here: a child that waits for an entry retried meanwhile is left pending
                var parkable: [QueueEntry] = []
                for child in children {
                    // In sequence order: a child left pending is a source for the later ones
                    if try blockerNoLongerParked(for: child, in: transaction) {
                        waiting.append(child)
                        waitingSources.append(child)
                    } else {
                        parkable.append(child)
                    }
                }
                try SyncQueue.park(entryIds: parkable.map { $0.entryId }, in: transaction)
            }
            if includeRecord,
               var record = try record(transaction, entry.soupName, entry.recordId),
               let data = try? JSONSerialization.data(withJSONObject: lastError),
               let json = String(data: data, encoding: .utf8) {
                record[kSyncTargetLastError] = json
                try upsert(transaction, record, into: entry.soupName)
            }
        }
        return written
    }

    /// Whether the entry reaches `maxAttempts` with the attempt that is being counted.
    private func reachesMaxAttempts(_ entry: QueueEntry) -> Bool {
        return maxAttempts > 0 && entry.attempts + 1 >= maxAttempts
    }

    /// Parks an entry that the replay reached while a parked root blocks it (status only: `lastError` and `attempts` stay).
    /// Returns false (and fails the sync) if the store cannot be written.
    private func parkDependant(_ entry: QueueEntry) -> Bool {
        // The blockers are read again in the transaction that parks: one that was retried (or removed) since the replay read it
        // leaves the entry pending, to wait for the next run
        var waits = false
        do {
            try transact { transaction in
                if try blockerNoLongerParked(for: entry, in: transaction) {
                    waits = true
                } else {
                    try SyncQueue.park(entryIds: [entry.entryId], in: transaction)
                }
            }
        } catch {
            failSync(queueSync, failureMessage: "Could not park queue entry \(entry.sequence)", error: error as NSError)
            return false
        }
        if waits {
            retryBlock(entry)
            waitingSources.append(entry)
        } else {
            block(entry)
            blockers.append(entry)
        }
        return true
    }

    /// Whether a blocker that defers `entry` (a parked entry, or the destination that a parked upsert resolved to) has been
    /// retried or removed since the replay read it: its status is read again, in the transaction of the caller.
    private func blockerNoLongerParked(for entry: QueueEntry, in transaction: SmartStore.Transaction) throws -> Bool {
        /// Whether `source` (with the destination it resolved to) defers `entry`. The caller's transaction is the one in use:
        /// the unresolved-create lookup cannot open another one.
        func defers(_ source: QueueEntry) throws -> Bool {
            let probe = QueueBlocks()
            probe.target = queueTarget
            var lookupError: Error?
            probe.hasAcceptedUnresolvedCreate = { [weak self] candidate in
                do { return try self?.hasAcceptedUnresolvedCreate(candidate, in: transaction) ?? false } catch { lookupError = error; return true }
            }
            probe.block(source)
            for (type, destination) in destinationBlocks[source.entryId] ?? [] {
                switch destination {
                case .found(let id):
                    probe.serverIds[type, default: []].insert(QueueSyncUpTask.orderKey(id))
                    probe.ids.insert(QueueSyncUpTask.orderKey(id))
                case .inconclusive: probe.conservativeTypes.insert(type)
                case .notFound: break
                }
            }
            let deferred = probe.isDeferred(entry)
            if let lookupError { throw lookupError }
            return deferred
        }
        // Entries left pending because of a retry: whatever depends on them (or on their destination) waits too
        for source in waitingSources where source.entryId != entry.entryId && source.sequence < entry.sequence {
            if try defers(source) { return true }
        }
        for blocker in blockers where blocker.entryId != entry.entryId && blocker.sequence < entry.sequence {
            guard try defers(blocker) else { continue }
            let raw = try transaction.retrieve(usingSoupEntryIds: [blocker.entryId], fromSoupNamed: SyncQueue.soupName).first as? [String: Any]
            if (raw?[SyncQueue.statusField] as? String) != SyncQueue.Status.parked.rawValue { return true }
        }
        return false
    }

    /// Record-level error. `.park`: the entry is parked with its dependants (`lastError`, `attempts` + 1, `__last_error__` of
    /// the record) and the sync goes on. `.stop`: `lastError` and `attempts` + 1 are written, the entry stays pending and the
    /// sync fails (the entry is parked too when it reaches `maxAttempts`). `forcePark` parks whatever the policy is.
    /// Returns false (the sync has failed) if the replay cannot go on.
    private func permanentFailure(_ entry: QueueEntry, error: NSError, forcePark: Bool = false) -> Bool {
        let stop = policy == .stop && !forcePark
        let park = !stop || reachesMaxAttempts(entry)
        var recorded = false
        do {
            recorded = try writeFailure(entry, error: error, park: park, includeRecord: park, syncEnds: stop)
        } catch {
            stopSync("Could not record the error of queue entry \(entry.sequence)", error as NSError)
            return false
        }
        // The entry was dropped meanwhile (a sync down saved its record): there is nothing to stop on, the replay goes on
        if stop && recorded {
            stopSync("Queue entry \(entry.sequence) was rejected", error)
            return false
        }
        return true
    }

    /// Transport error: `attempts` + 1, the entry stays pending at the head of the queue (parked with its dependants when it
    /// reaches `maxAttempts`) and the sync fails.
    private func transportFailure(_ entry: QueueEntry, error: NSError, message: String, acceptedUnresolved: Bool = false) {
        do {
            try writeFailure(entry, error: error, park: reachesMaxAttempts(entry), includeRecord: reachesMaxAttempts(entry), acceptedUnresolved: acceptedUnresolved, syncEnds: true)
        } catch {
            MobileSyncLogger.default.e(QueueSyncUpTask.self, message: "Could not update the attempts of queue entry \(entry.sequence): \(error)")
        }
        stopSync(message, error)
    }

    /// Ends the sync with a failure. While a batch persists its outcomes (`collectingStops`) the first failure is only remembered:
    /// the failed status is published, and the replay gate released, after the last outcome is persisted.
    private func stopSync(_ message: String, _ error: NSError) {
        if collectingStops {
            if pendingStop == nil { pendingStop = (message, error) }
            return
        }
        failSync(queueSync, failureMessage: message, error: error)
    }
}

/// The blocked sets of a replay: what an entry that is rejected, deferred or parked holds back. An entry is deferred when an
/// earlier blocked entry addresses the same record or server id, or is referred to by it (`parentRef`, a value of `changes`),
/// or has the same upsert key. Shared by the replay and by the inspection API (retry and discard of the dependants of a root).
final class QueueBlocks {
    /// Records that have a rejected or deferred entry: their later entries are deferred.
    var records = Set<QueueSyncUpTask.RecordKey>()
    var ids = Set<String>()
    /// Server ids of the blocked records, by object type: an upsert create that resolves to one of them waits.
    var serverIds: [String: Set<String>] = [:]
    /// Object types whose rejected upsert create could not be resolved to a destination: until the end of the run, their
    /// entries for any server id wait.
    var conservativeTypes = Set<String>()
    /// Upserts (object type, external id field, value) of the blocked creates: they have no server id to compare.
    var upserts = Set<QueueSyncUpTask.UpsertKey>()
    /// The target of the replay: the upsert keys need its external id field. Nil for the inspection API (no upsert keys).
    var target: QueueSyncUpTarget?
    /// Whether a delete of a local id is of a record that the server may have (an accepted upsert that was not resolved).
    var hasAcceptedUnresolvedCreate: (QueueEntry) -> Bool = { _ in false }

    /// The id used to compare records for ordering: the 15- and 18-character forms of a server id are the same record
    /// (the 18 characters are the 15 plus a case checksum). Local ids and row lookups are not affected.
    static func orderKey(_ id: String) -> String {
        return id.count == 18 && !SyncTarget.isLocalId(id) ? String(id.prefix(15)) : id
    }

    func isDeferred(_ entry: QueueEntry) -> Bool {
        if records.isEmpty { return false }
        // A delete of a record that never reached the server sends nothing and drops all its entries: never deferred
        // (unless the server accepted an upsert of it that could not be resolved: the record may exist there)
        if entry.kind == .delete && SyncTarget.isLocalId(entry.recordId) {
            return records.contains(QueueSyncUpTask.RecordKey(soupName: entry.soupName, id: entry.recordId)) && hasAcceptedUnresolvedCreate(entry)
        }
        if records.contains(QueueSyncUpTask.RecordKey(soupName: entry.soupName, id: entry.recordId)) { return true }
        // A server record is one record, whichever soup holds the row: a rejected entry on it blocks the later ones
        if !SyncTarget.isLocalId(entry.recordId), let type = entry.sobjectType {
            if serverIds[type]?.contains(QueueBlocks.orderKey(entry.recordId)) == true { return true }
            if conservativeTypes.contains(type) { return true }
        }
        if let key = upsertKey(of: entry), upserts.contains(key.caseFolded) { return true }
        if let parent = entry.parentRef, ids.contains(QueueBlocks.orderKey(parent)) { return true }
        if entry.changes.values.contains(where: { ($0 as? String).map { ids.contains(QueueBlocks.orderKey($0)) } ?? false }) { return true }
        return assignsBlockedUpsertKey(entry)
    }

    /// An update that gives a blocked upsert's external id to its record cannot be sent, alone or with other fields: the older
    /// upsert would land on that record at the next run and overwrite the newer values it already received (or receives with
    /// this update). The update waits behind the upsert, and with it the later entries of that record.
    private func assignsBlockedUpsertKey(_ entry: QueueEntry) -> Bool {
        guard entry.kind == .update, let type = entry.sobjectType,
              let field = target?.externalIdFieldName(), !field.isEmpty, let raw = entry.changes[field] else { return false }
        return isBlockedUpsertKey(type: type, field: field, raw: raw)
    }

    /// Whether `raw` (a value of the external id field) is the key of a blocked upsert.
    func isBlockedUpsertKey(type: String, field: String, raw: Any) -> Bool {
        let value: String
        if let string = raw as? String, QueueSyncUpTarget.isNonBlank(string), !SyncTarget.isLocalId(string) {
            value = string
        } else if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let canonical = QueueSyncUpTarget.canonicalString(of: number) {
            value = canonical
        } else {
            return false
        }
        return upserts.contains(QueueSyncUpTask.UpsertKey(sobjectType: type, field: field, value: value).caseFolded)
    }

    var isEmpty: Bool {
        return records.isEmpty && ids.isEmpty && serverIds.isEmpty && conservativeTypes.isEmpty && upserts.isEmpty
    }

    func reset() {
        records = []
        ids = []
        serverIds = [:]
        conservativeTypes = []
        upserts = []
    }

    func block(_ entry: QueueEntry) {
        records.insert(QueueSyncUpTask.RecordKey(soupName: entry.soupName, id: entry.recordId))
        ids.insert(QueueBlocks.orderKey(entry.recordId))
        if let type = entry.sobjectType {
            if !SyncTarget.isLocalId(entry.recordId) { serverIds[type, default: []].insert(QueueBlocks.orderKey(entry.recordId)) }
            if let key = upsertKey(of: entry) { upserts.insert(key.caseFolded) }
        }
    }

    func upsertKey(of entry: QueueEntry) -> QueueSyncUpTask.UpsertKey? {
        guard let type = entry.sobjectType, let field = target?.upsertField(of: entry), let value = target?.upsertExternalId(of: entry) else { return nil }
        return QueueSyncUpTask.UpsertKey(sobjectType: type, field: field, value: value)
    }
}

/// One queue replay at a time per store. The holder keeps it from its first read of the queue until it is done,
/// failed or stopped (so through the last request and the local commit); the others wait and then read the queue
/// as the holder left it.
private enum QueueReplayGate {
    private static let lock = NSLock()
    private static var holders: [ObjectIdentifier: QueueSyncUpTask] = [:]
    private static var waiting: [ObjectIdentifier: [QueueSyncUpTask]] = [:]

    /// Returns true if `task` now holds the gate; otherwise `task` is queued and started by `release`.
    static func acquire(for store: ObjectIdentifier, task: QueueSyncUpTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if holders[store] == nil {
            holders[store] = task
            return true
        }
        waiting[store, default: []].append(task)
        return false
    }

    /// Releases the gate if `task` holds it. Returns the task that holds it now, if any: the caller starts it.
    static func release(for store: ObjectIdentifier, task: QueueSyncUpTask) -> QueueSyncUpTask? {
        lock.lock()
        defer { lock.unlock() }
        guard holders[store] === task else { return nil }
        if var queue = waiting[store], !queue.isEmpty {
            let next = queue.removeFirst()
            waiting[store] = queue.isEmpty ? nil : queue
            holders[store] = next
            return next
        }
        holders[store] = nil
        return nil
    }
}
