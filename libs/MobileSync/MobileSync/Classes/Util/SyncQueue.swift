//
//  SyncQueue.swift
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

import Foundation
import SmartStore

/// The sync-up queue: a soup (`mobilesync_queue`, one per store) holding the ordered list of local changes
/// written through the local write API of `SyncManager` (`createLocal`, `updateLocal`, `deleteLocal`).
///
/// The queue soup is registered when the sync manager of a store is created. Apps that never call the
/// write API only get an empty soup.
@objc(SFSDKSyncQueue)
public final class SyncQueue: NSObject {

    /// Name of the queue soup.
    @objc public static let soupName = "mobilesync_queue"

    // MARK: Entry fields

    static let sequenceField = "sequence"
    static let soupNameField = "soupName"
    static let recordIdField = "recordId"
    static let sobjectTypeField = "sobjectType"
    static let kindField = "kind"
    static let changesField = "changes"
    /// Reserved for conflict detection, never written yet.
    static let baseField = "base"
    static let statusField = "status"
    static let lastErrorField = "lastError"
    static let attemptsField = "attempts"
    /// Reserved for parent / child records, never written yet.
    static let parentRefField = "parentRef"
    /// Names of the `changes` fields whose `NSDecimalNumber` value is not what the soup holds (persistence goes through
    /// JSON and doubles). Written at write time, when the exact value is still known; the replay consults it only for the
    /// external id field. The values in `changes` are left untouched.
    static let impreciseFieldsField = "impreciseFields"
    /// Set on a create whose external id value was a local id when it was written: the create stays a plain POST after
    /// the local id is remapped to a server id.
    static let plainCreateField = "plainCreate"
    /// `changes` fields of a CREATE whose local id value was replaced by the server id of a record that a sync down saved in place of the local one
    static let localIdFieldsField = "localIdFields"
    /// Set on a create whose upsert the server accepted (204) without the record being identified: a delete of the record
    /// must not discard it as "never sent".
    static let acceptedUnresolvedField = "acceptedUnresolved"

    /// Kind of change recorded by an entry.
    enum Kind: String {
        case create = "CREATE"
        case update = "UPDATE"
        case delete = "DELETE"
    }

    /// Status of an entry.
    enum Status: String {
        case pending = "PENDING"
        case parked = "PARKED"
    }

    /// Index specs of the queue soup.
    static var indexSpecs: [SoupIndex] {
        let specs: [(String, String)] = [
            (sequenceField, kSoupIndexTypeInteger),
            (soupNameField, kSoupIndexTypeString),
            (recordIdField, kSoupIndexTypeString),
            (sobjectTypeField, kSoupIndexTypeString),
            (kindField, kSoupIndexTypeString),
            (changesField, kSoupIndexTypeJSON1),
            (baseField, kSoupIndexTypeJSON1),
            (statusField, kSoupIndexTypeString),
            (lastErrorField, kSoupIndexTypeJSON1),
            (attemptsField, kSoupIndexTypeInteger),
            (parentRefField, kSoupIndexTypeString)
        ]
        return specs.compactMap { SoupIndex(path: $0.0, indexType: $0.1, columnName: nil) }
    }

    // MARK: Registration

    /// Registers the queue soup in the given store if it is missing. If it exists with index paths or index
    /// types that differ from the expected specs (in any order), it is altered (with re-indexing) to match them.
    /// - Parameter store: the store that holds the queue soup.
    @objc(setupQueueSoupIfNeeded:)
    public static func setupQueueSoupIfNeeded(_ store: SmartStore) {
        let specs = indexSpecs
        let exists = store.soupExists(forName: soupName)
        if exists && hasExpectedIndexes(store.indices(forSoupNamed: soupName), expected: specs) {
            return
        }
        if exists {
            store.alterSoup(named: soupName, indexSpecs: specs, reIndexData: true)
        } else {
            try? store.registerSoup(withName: soupName, withIndices: specs)
        }
    }

    private static func hasExpectedIndexes(_ actual: [SoupIndex], expected: [SoupIndex]) -> Bool {
        let actualTypes = Dictionary(actual.map { ($0.path, $0.indexType) }, uniquingKeysWith: { first, _ in first })
        return actual.count == expected.count && expected.allSatisfy { actualTypes[$0.path] == $0.indexType }
    }

    // MARK: Sequence and entries

    /// Allocates the next sequence number: the maximum existing one plus one, or 1 when the queue is empty.
    /// Must be called inside the transaction that inserts the entry (it sees the transaction's own writes).
    static func nextSequence(in transaction: SmartStore.Transaction) throws -> Int {
        let smartSql = "SELECT MAX({\(soupName):\(sequenceField)}) FROM {\(soupName)}"
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: 1) else {
            throw LocalWriteError.storeFailure.error("Could not build the sequence query")
        }
        let rows = try transaction.query(using: querySpec, startingFromPageIndex: 0, whereArgs: nil)
        // MAX of no rows still returns one row holding NULL
        let max = ((rows.first as? [Any])?.first as? NSNumber)?.intValue ?? 0
        return max + 1
    }

    // MARK: Parking and dropping

    /// Sets the status of entries of the queue, in the given transaction. Entries that no longer exist are skipped.
    static func setStatus(_ status: Status, forEntryIds entryIds: [NSNumber], in transaction: SmartStore.Transaction) throws {
        guard !entryIds.isEmpty else { return }
        let rows = try transaction.retrieve(usingSoupEntryIds: entryIds, fromSoupNamed: soupName)
        var updated: [[String: Any]] = []
        for case var raw as [String: Any] in rows {
            raw[statusField] = status.rawValue
            updated.append(raw)
        }
        guard !updated.isEmpty else { return }
        let saved = try transaction.upsert(entries: updated, forSoupNamed: soupName, withExternalIdPath: SmartStore.soupEntryId)
        if saved.count != updated.count {
            throw LocalWriteError.storeFailure.error("The queue entries were not saved")
        }
    }

    /// Parks entries: they are no longer replayed until they are unparked.
    static func park(entryIds: [NSNumber], in transaction: SmartStore.Transaction) throws {
        try setStatus(.parked, forEntryIds: entryIds, in: transaction)
    }

    /// Puts parked entries back to `PENDING` (all the parked entries if `entryIds` is nil). The next replay sends them
    /// in `sequence` order. `lastError` and `attempts` are kept.
    static func unpark(store: SmartStore, entryIds: [NSNumber]? = nil) throws {
        var ids = entryIds
        if ids == nil {
            let smartSql = "SELECT {\(soupName):\(SmartStore.soupEntryId)} FROM {\(soupName)} WHERE {\(soupName):\(statusField)} = '\(Status.parked.rawValue)'"
            guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: 100000) else {
                throw LocalWriteError.storeFailure.error("Could not build the queue query")
            }
            let rows = try store.query(using: querySpec, startingFromPageIndex: 0) as? [[Any]] ?? []
            ids = rows.compactMap { $0.first as? NSNumber }
        }
        let toUnpark = ids ?? []
        try store.performTransaction { transaction in
            do {
                try setStatus(.pending, forEntryIds: toUnpark, in: transaction)
            } catch {
                transaction.fail(with: error as NSError)
            }
        }
    }

    /// Number of record ids per query of `dropEntries`.
    static let dropChunkSize = 500

    /// Removes all the entries (any status) of the given records of a soup, in its own transaction. Used when the
    /// removal does not need to be atomic with a save (see `dropEntries(in transaction:...)` for the sync down paths).
    /// Does nothing if the store has no queue soup.
    /// - Throws: the store error; nothing is removed then.
    static func dropEntries(in store: SmartStore, soupName recordSoupName: String, ids: [Any]) throws {
        guard hasQueue(in: store, ids: ids) else { return }
        var failure: Error?
        try store.performTransaction { transaction in
            do {
                try dropEntries(in: transaction, soupName: recordSoupName, ids: ids)
            } catch {
                failure = error
                transaction.fail(with: error as NSError)
            }
        }
        if let failure = failure { throw failure }
    }

    /// Whether `dropEntries` has anything to do: the store has a queue soup and there are string ids.
    /// Checked outside of a transaction (the store cannot be called from inside one).
    @objc(hasQueueEntriesToDropInStore:ids:)
    static func hasQueue(in store: SmartStore, ids: [Any]) -> Bool {
        return ids.contains { $0 is String } && store.soupExists(forName: soupName)
    }

    /// Whether the queue holds an entry (any status) of one of the given records of a soup: the soup name and the record id match exactly
    /// (no search in the references of the entries). Used inside the transaction of the sync down save. The caller checks that the queue soup exists.
    @objc(hasEntriesInTransaction:soupName:recordIds:error:)
    static func hasEntries(in transaction: SmartStore.Transaction, soupName recordSoupName: String, recordIds: [String]) throws -> NSNumber {
        guard !recordIds.isEmpty else { return NSNumber(value: false) }
        let placeholders = Array(repeating: "?", count: recordIds.count).joined(separator: ",")
        let smartSql = "SELECT {\(soupName):\(SmartStore.soupEntryId)} FROM {\(soupName)} WHERE {\(soupName):\(soupNameField)} = ? AND {\(soupName):\(recordIdField)} IN (\(placeholders))"
        guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: 1) else { return NSNumber(value: false) }
        let rows = try transaction.query(using: querySpec, startingFromPageIndex: 0, whereArgs: [recordSoupName] + recordIds)
        return NSNumber(value: !rows.isEmpty)
    }

    /// Removes all the entries (any status) of the given records of a soup, inside the transaction of the caller.
    /// Called by the sync down save paths in the same transaction as the save of the records, so that the queue and the
    /// soup stay consistent (the sync down overwrote the local edits): either both are committed or none is.
    /// Entries are matched on the soup name and the record id, whatever their kind: a CREATE entry (whose record id is a local id) is
    /// matched when the ids include that local id, as the sync down save does for the row it replaces by custom key (the unsent create
    /// goes with its row). The caller checks `hasQueue(in:ids:)` first.
    /// - Parameters:
    ///   - transaction: the transaction of the save
    ///   - soupName: the soup the records were saved in
    ///   - ids: the ids of the saved records (non-strings are ignored)
    @objc(dropEntriesInTransaction:soupName:ids:error:)
    static func dropEntries(in transaction: SmartStore.Transaction, soupName recordSoupName: String, ids: [Any]) throws {
        let recordIds = ids.compactMap { $0 as? String }
        let pageSize: UInt = 1000
        var start = 0
        while start < recordIds.count {
            let chunk = Array(recordIds[start..<min(start + dropChunkSize, recordIds.count)])
            start += dropChunkSize
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let smartSql = "SELECT {\(soupName):\(SmartStore.soupEntryId)} FROM {\(soupName)} WHERE {\(soupName):\(soupNameField)} = ? AND {\(soupName):\(recordIdField)} IN (\(placeholders))"
            guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else { continue }
            let args: [Any] = [recordSoupName] + chunk
            var entryIds: [NSNumber] = []
            var page: UInt = 0
            while true {
                let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: args)
                entryIds.append(contentsOf: rows.compactMap { ($0 as? [Any])?.first as? NSNumber })
                if rows.count < pageSize { break }
                page += 1
            }
            if !entryIds.isEmpty {
                try transaction.remove(entryIds: entryIds, forSoupNamed: soupName)
            }
        }
    }

    /// Replaces local ids by the given ids in the `parentRef` and the top-level string values of `changes` of the entries (the entries of
    /// the records that carried those local ids are removed by `dropEntries` first). Called by the sync down save when a row of an unsent
    /// create is replaced by the record of the server.
    /// `idSoups`: the soups that have an index on `Id` (read before the transaction: a store cannot be called from inside one).
    @objc(remapReferencesInTransaction:idMap:idSoups:replacedIn:error:)
    static func remapReferences(in transaction: SmartStore.Transaction, idMap: [String: String], idSoups: [String], replacedIn: String) throws {
        let pageSize: UInt = 1000
        for (localId, _) in idMap {
            // Older stores made local ids unique per soup only: when several soups hold that id, the references cannot be attributed to one record
            if try soupsUsing(localId: localId, idSoups: idSoups, replacedIn: replacedIn, in: transaction).count > 1 { continue }
            let data = try JSONSerialization.data(withJSONObject: [localId])
            let literal = String(data: data, encoding: .utf8).map { String($0.dropFirst().dropLast()) } ?? "\"\(localId)\""
            let smartSql = "SELECT {\(soupName):_soup} FROM {\(soupName)} WHERE {\(soupName):\(parentRefField)} = ? OR {\(soupName):\(changesField)} LIKE ?"
            guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else { continue }
            var rewritten: [[String: Any]] = []
            var page: UInt = 0
            while true {
                let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: [localId, "%\(literal)%"]) as? [[Any]] ?? []
                for case let raw as [String: Any] in rows.compactMap({ $0.first }) {
                    if var mapped = QueueSyncUpTarget.remapped(raw, own: [:], refs: idMap) {
                        // The fields of a create that held the local id: when one is the external id field the create stays a plain create (it must not become an upsert on the server id)
                        if raw[kindField] as? String == Kind.create.rawValue, let changes = raw[changesField] as? [String: Any] {
                            // every id of the map: the rewrite replaces them all in this pass, the next iteration would no longer find them
                            let replaced = changes.filter { ($0.value as? String).map { idMap[$0] != nil } ?? false }.keys
                            if !replaced.isEmpty {
                                mapped[localIdFieldsField] = Array(Set((raw[localIdFieldsField] as? [String] ?? []) + replaced)).sorted()
                            }
                        }
                        rewritten.append(mapped)
                    }
                }
                if rows.count < Int(pageSize) { break }
                page += 1
            }
            if !rewritten.isEmpty {
                _ = try transaction.upsert(entries: rewritten, forSoupNamed: soupName, withExternalIdPath: SmartStore.soupEntryId)
            }
        }
    }

    /// The soups that hold (or held: `replacedIn`) a record with this Id, or a queue entry of such a record.
    private static func soupsUsing(localId: String, idSoups: [String], replacedIn: String, in transaction: SmartStore.Transaction) throws -> Set<String> {
        // the row that was replaced held the id too
        var soups: Set<String> = [replacedIn]
        for name in idSoups where name != soupName {
            if (try? transaction.lookupSoupEntryId(soupNamed: name, fieldPath: "Id", fieldValue: localId)) ?? nil != nil { soups.insert(name) }
        }
        let smartSql = "SELECT {\(soupName):_soup} FROM {\(soupName)} WHERE {\(soupName):\(recordIdField)} = ?"
        if let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: 1000) {
            let rows = try transaction.query(using: querySpec, startingFromPageIndex: 0, whereArgs: [localId]) as? [[Any]] ?? []
            for case let raw as [String: Any] in rows.compactMap({ $0.first }) { if let soup = raw[soupNameField] as? String { soups.insert(soup) } }
        }
        return soups
    }

    /// Builds a pending queue entry.
    static func buildEntry(sequence: Int, soupName: String, recordId: String, sobjectType: String?, kind: Kind, changes: [String: Any]?) -> [String: Any] {
        var entry: [String: Any] = [
            sequenceField: sequence,
            soupNameField: soupName,
            recordIdField: recordId,
            kindField: kind.rawValue,
            statusField: Status.pending.rawValue,
            attemptsField: 0
        ]
        if let sobjectType = sobjectType {
            entry[sobjectTypeField] = sobjectType
        }
        if let changes = changes {
            entry[changesField] = changes
            let imprecise = changes.filter { ($0.value as? NSDecimalNumber).map { !isExactAfterPersistence($0) } ?? false }.keys.sorted()
            if !imprecise.isEmpty {
                entry[impreciseFieldsField] = imprecise
            }
        }
        return entry
    }

    /// Whether the soup keeps this decimal exactly: an integral value that fits a long long, or a decimal that is the
    /// shortest decimal form of its double.
    static func isExactAfterPersistence(_ number: NSDecimalNumber) -> Bool {
        let integer = number.int64Value
        if NSDecimalNumber(value: integer).compare(number) == .orderedSame { return true }
        let double = number.doubleValue
        guard double.isFinite, let decimal = Decimal(string: "\(double)", locale: Locale(identifier: "en_US_POSIX")) else { return false }
        return NSDecimalNumber(decimal: decimal).compare(number) == .orderedSame
    }
}
