//
//  SyncManager+LocalWrite.swift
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
import SalesforceSDKCore
import SmartStore

/// Codes of the errors raised by the local write API, in the `kSFMobileSyncErrorDomain` domain
/// (900 to 904 are used by the sync manager).
enum LocalWriteError: Int {
    case soupNotFound = 905
    case idIndexMissing = 906
    case invalidRecord = 907
    case invalidId = 908
    case recordAlreadyExists = 909
    case recordNotFound = 910
    case multipleRecordsFound = 911
    case recordAlreadyDeleted = 912
    case invalidChanges = 913
    case storeFailure = 914
    case entryNotParked = 915
    case invalidReferenceField = 916
    case parentNotFound = 917
    case parentDeleted = 918
    case selfParent = 919
    case referenceFieldConflict = 920

    func error(_ message: String) -> NSError {
        return NSError(domain: kSFMobileSyncErrorDomain, code: rawValue, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// The parent of a record written by `createLocal(soupName:record:parent:)`.
@objc(SFLocalParent)
public class LocalParent: NSObject {
    /// The soup that holds the parent row (it may differ from the soup of the child).
    @objc public let soupName: String
    /// The `Id` of the parent row: a local id or a server id.
    @objc public let id: String
    /// The field of the child record that points to the parent (for example `AccountId`).
    @objc public let referenceField: String

    @objc public init(soupName: String, id: String, referenceField: String) {
        self.soupName = soupName
        self.id = id
        self.referenceField = referenceField
        super.init()
    }
}

private let idField = "Id"

/// Source of the generated local ids (replaceable by tests, to force collisions).
enum LocalIdGenerator {
    static var generate: () -> String = { SyncTarget.createLocalId() }
}
private let attributesField = "attributes"
private let typeField = "type"
private let displayField = "__display__"
private let soupFieldPrefix = "_soup"

/// Fields owned by the SDK: never part of the `changes` of a queue entry, and rejected in the `changes` of `updateLocal`.
private let internalFields: Set<String> = [
    idField, attributesField, displayField,
    kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted,
    kSyncTargetLastError, kSyncTargetSyncId
]

/// The default modification date field is owned by sync down: the conflict check of the replay reads it from the record soup as the
/// last-synced timestamp, so an offline edit must not move it. Only `updateLocal` merges changes into an existing record.
/// A custom `modificationDateFieldName` of a target cannot be known here: the app must not write it.
private let modificationDateField = kLastModifiedDate

private func isInternalField(_ field: String) -> Bool {
    return internalFields.contains(field) || field.hasPrefix(soupFieldPrefix)
}

/// Same interpretation as `-[SFSyncTarget isLocallyDeleted:]` and the other flag checks (`boolValue` in Objective-C):
/// `true`, 1 and strings such as "1" or "true" are set; null, absent and other types are not.
private func isFlagSet(_ record: [String: Any], _ flag: String) -> Bool {
    switch record[flag] {
    case let number as NSNumber: return number.boolValue
    case let string as String: return (string as NSString).boolValue
    default: return false
    }
}

extension SyncManager {

    /// Creates a record locally: inserts it in the soup, flagged as locally created, and appends a `CREATE`
    /// entry to the sync-up queue (`mobilesync_queue`). Both writes happen in one SmartStore transaction:
    /// both succeed or neither does.
    ///
    /// The soup must exist and index `Id`. The record must carry its object type in `attributes.type`.
    /// Its `Id` is either absent (a new local id is generated) or a local id that is not used yet: not by a record of any soup
    /// with an `Id` index and not by a queue entry of another soup (local ids are unique in the whole store, because
    /// replaying a create rewrites the references to its local id store-wide).
    /// The entry's `changes` hold all the fields of the record except the internal ones (`Id`, `attributes`,
    /// `_soup*` keys, dirty flags, `__last_error__`, `__sync_id__`, `__display__`).
    ///
    /// A record soup must use either this queue or flag-based sync up, never both: these calls set the dirty
    /// flags that flag-based sync-up targets read; `QueueSyncUpTarget` replays the queue.
    ///
    /// This call is blocking: do not call it from the main thread for large volumes. The dictionary passed in
    /// is not modified.
    ///
    /// - Parameters:
    ///   - soupName: name of the soup that holds the record.
    ///   - record: the record to create.
    /// - Returns: the saved record (with its `Id`, flags and `_soupEntryId`).
    /// - Throws: an `NSError` in `kSFMobileSyncErrorDomain` (codes 905 and up) if the call is invalid, or the
    ///   SmartStore error that made the transaction fail. Nothing is written in that case.
    @objc(createLocalInSoup:record:error:)
    @discardableResult
    public func createLocal(soupName: String, record: [String: Any]) throws -> [String: Any] {
        return try createLocal(soupName: soupName, record: record, parent: nil)
    }

    /// Same as `createLocal(soupName:record:)`, for a record that is a child of another record of a soup (written locally or not): the
    /// `CREATE` entry gets `parentRef` = the `Id` of the parent row, so the replay sends it after its parent, remaps the reference, and parks
    /// it with its parent. The reference field of the record is set to the parent id (see `LocalParent`).
    ///
    /// Fails (nothing written) if the parent soup does not exist or has no `Id` index (905, 906), if `referenceField` is empty, internal,
    /// `_soup*`, nested or `LastModifiedDate` (916), if the parent row does not exist, or is a local row without a queued `CREATE` (917), if it
    /// is flagged deleted (918), if the record is its own parent (919) or if its `referenceField` already holds another value (920).
    /// `parent` nil is the same as `createLocal(soupName:record:)`.
    ///
    /// - Parameters:
    ///   - soupName: name of the soup that holds the record.
    ///   - record: the record to create.
    ///   - parent: the parent of the record, if any.
    @objc(createLocalInSoup:record:parent:error:)
    @discardableResult
    public func createLocal(soupName: String, record: [String: Any], parent: LocalParent?) throws -> [String: Any] {
        // The soups that have an Id index: a caller-supplied local id must be unused in all of them.
        // Read here, the store cannot be called from the transaction block.
        let otherSoups = store.allSoupNames().filter { name in
            name != soupName && name != SyncQueue.soupName && store.indices(forSoupNamed: name).contains(where: { $0.path == idField })
        }
        // The parent soup is checked like the record soup (read here: the store cannot be called from the transaction block)
        let parentSoupExists = parent.map { store.soupExists(forName: $0.soupName) } ?? true
        let parentSoupHasIdIndex = parent.map { store.indices(forSoupNamed: $0.soupName).contains(where: { $0.path == idField }) } ?? true
        return try performLocalWrite(soupName: soupName) { transaction in
            guard let sobjectType = Self.sobjectType(of: record), !sobjectType.isEmpty else {
                throw LocalWriteError.invalidRecord.error("The record must have its object type in \(attributesField).\(typeField)")
            }
            if record.keys.contains(where: { $0.hasPrefix(soupFieldPrefix) }) {
                throw LocalWriteError.invalidRecord.error("The record must not contain \(soupFieldPrefix)* fields")
            }
            guard JSONSerialization.isValidJSONObject(record) else {
                throw LocalWriteError.invalidRecord.error("The record cannot be serialized to JSON")
            }

            // Id: absent (new local id) or a local id not in the soup yet
            var recordId: String
            let givenId = record[idField]
            if givenId == nil || givenId is NSNull {
                // Generated ids get the same store-wide check as the given ones; a collision generates another id
                var generated: String?
                for _ in 0..<100 {
                    let candidate = LocalIdGenerator.generate()
                    if try Self.lookupEntryId(transaction, soupName, candidate) == nil,
                       !(try Self.isUsedInOtherSoups(transaction, candidate, soupName: soupName, otherSoups: otherSoups)) {
                        generated = candidate
                        break
                    }
                }
                guard let unused = generated else {
                    throw LocalWriteError.storeFailure.error("Could not generate an unused local id")
                }
                recordId = unused
            } else {
                guard let id = givenId as? String, SyncTarget.isLocalId(id) else {
                    throw LocalWriteError.invalidId.error("\(idField) must be absent or a local id")
                }
                // Checked here: a record cannot be its own parent, and the parent must exist, so the checks of the ids below would fail first
                if let parent = parent, parent.id == id {
                    throw LocalWriteError.selfParent.error("The record cannot be its own parent: \(idField) \(id)")
                }
                if try Self.lookupEntryId(transaction, soupName, id) != nil {
                    throw LocalWriteError.recordAlreadyExists.error("A record with \(idField) \(id) already exists in \(soupName)")
                }
                try Self.checkUnusedInOtherSoups(transaction, id, soupName: soupName, otherSoups: otherSoups)
                recordId = id
            }

            var withParent = record
            var parentRef: String?
            if let parent = parent {
                guard parentSoupExists else {
                    throw LocalWriteError.soupNotFound.error("Soup \(parent.soupName) does not exist")
                }
                guard parentSoupHasIdIndex else {
                    throw LocalWriteError.idIndexMissing.error("Soup \(parent.soupName) must have an index on \(idField)")
                }
                parentRef = try Self.validatedParentRef(transaction, parent: parent, record: &withParent)
            }

            var toSave = withParent
            toSave[idField] = recordId
            toSave[kSyncTargetLocal] = true
            toSave[kSyncTargetLocallyCreated] = true
            toSave[kSyncTargetLocallyUpdated] = false
            toSave[kSyncTargetLocallyDeleted] = false
            toSave[kSyncTargetLastError] = nil

            let saved = try Self.save(transaction, soupName, toSave)
            let changes = withParent.filter { !isInternalField($0.key) }
            try Self.appendEntry(transaction, soupName: soupName, recordId: recordId, sobjectType: sobjectType, kind: .create, changes: changes, parentRef: parentRef)
            return saved
        }
    }

    /// Updates a record locally: merges `changes` into the stored record, flags it as locally updated
    /// (`__locally_created__` is preserved), and appends an `UPDATE` entry holding only the given fields to the
    /// sync-up queue (`mobilesync_queue`). Both writes happen in one SmartStore transaction.
    ///
    /// To clear a field, pass `NSNull()` as its value. `changes` must not be empty and must not contain internal
    /// fields (`Id`, `attributes`, `_soup*` keys, dirty flags, `__last_error__`, `__sync_id__`, `__display__`) nor `LastModifiedDate`
    /// (owned by sync down: the conflict check reads it as the last-synced time; a custom modification date field must not be written either).
    /// The record can be a locally created record or one that came from sync down (its server id is accepted).
    ///
    /// A record soup must use either this queue or flag-based sync up, never both: these calls set the dirty
    /// flags that flag-based sync-up targets read; `QueueSyncUpTarget` replays the queue.
    ///
    /// This call is blocking: do not call it from the main thread for large volumes.
    ///
    /// - Parameters:
    ///   - soupName: name of the soup that holds the record.
    ///   - id: the `Id` of the record to update.
    ///   - changes: the fields to change and their new values.
    /// - Returns: the saved (merged) record.
    /// - Throws: an `NSError` in `kSFMobileSyncErrorDomain` (codes 905 and up) if the call is invalid (e.g. the
    ///   record does not exist, is already flagged deleted, or has no `attributes.type`), or the SmartStore error that made the transaction
    ///   fail. Nothing is written in that case.
    @objc(updateLocalInSoup:id:changes:error:)
    @discardableResult
    public func updateLocal(soupName: String, id: String, changes: [String: Any]) throws -> [String: Any] {
        // Validated before anything is touched (the queue soup is registered by the first write call)
        guard !changes.isEmpty else {
            throw LocalWriteError.invalidChanges.error("changes must not be empty")
        }
        if let field = changes.keys.sorted().first(where: isInternalField) {
            throw LocalWriteError.invalidChanges.error("changes must not contain the internal field \(field)")
        }
        if changes[modificationDateField] != nil {
            throw LocalWriteError.invalidChanges.error("changes must not contain \(modificationDateField): the modification date is set by sync down")
        }
        guard JSONSerialization.isValidJSONObject(changes) else {
            throw LocalWriteError.invalidChanges.error("changes cannot be serialized to JSON")
        }
        return try performLocalWrite(soupName: soupName) { transaction in
            var record = try Self.existingRecord(transaction, soupName, id)
            if isFlagSet(record, kSyncTargetLocallyDeleted) {
                throw LocalWriteError.recordAlreadyDeleted.error("The record \(id) in \(soupName) is already deleted")
            }
            let sobjectType = try Self.requiredSobjectType(of: record, id: id, soupName: soupName)
            for (field, value) in changes {
                record[field] = value
            }
            record[kSyncTargetLocal] = true
            record[kSyncTargetLocallyUpdated] = true
            let saved = try Self.save(transaction, soupName, record)
            try Self.appendEntry(transaction, soupName: soupName, recordId: id, sobjectType: sobjectType, kind: .update, changes: changes)
            return saved
        }
    }

    /// Deletes a record locally: keeps the record in its soup, flagged as locally deleted, and appends a
    /// `DELETE` entry to the sync-up queue (`mobilesync_queue`). Both writes happen in one SmartStore
    /// transaction.
    ///
    /// Exception: an *unsent* record, with or without descendants (records written with it as `parent`, directly or through other
    /// descendants), is removed with them, locally, and nothing is queued: all the queue entries and all the rows of the record
    /// and of its descendants are deleted, in the same transaction, and no request is ever sent for them. A record is unsent when its
    /// id is a local id, it has a `CREATE` entry (pending or parked), and neither that entry nor the `CREATE` of a descendant was
    /// accepted by the server without the record being identified (`acceptedUnresolved`), and no `CREATE` of them is in flight (its request
    /// is being sent by a running replay: the record is then flagged and a `DELETE` is queued as for any other record, the descendants stay
    /// untouched, and the replay remaps that `DELETE` to the server id; the registration is in memory, so a process that dies between the
    /// send and the answer loses it). Only `parentRef` links count: an entry that
    /// merely holds the id in a field is not removed. The record returned is the one stored before the removal.
    ///
    /// A record soup must use either this queue or flag-based sync up, never both: these calls set the dirty
    /// flags that flag-based sync-up targets read; `QueueSyncUpTarget` replays the queue.
    ///
    /// This call is blocking: do not call it from the main thread for large volumes.
    ///
    /// - Parameters:
    ///   - soupName: name of the soup that holds the record.
    ///   - id: the `Id` of the record to delete.
    /// - Returns: the saved (flagged) record.
    /// - Throws: an `NSError` in `kSFMobileSyncErrorDomain` (codes 905 and up) if the call is invalid (e.g. the
    ///   record does not exist, is already flagged deleted, or has no `attributes.type`), or the SmartStore error that made the transaction
    ///   fail. Nothing is written in that case.
    @objc(deleteLocalInSoup:id:error:)
    @discardableResult
    public func deleteLocal(soupName: String, id: String) throws -> [String: Any] {
        // All the soups that exist and index Id: the soups of the descendants of an unsent record are only known from the queue entries
        // read in the transaction, and the store cannot be called from there.
        let idSoups = !SyncTarget.isLocalId(id) ? [] : store.allSoupNames().filter { name in
            name != SyncQueue.soupName && store.indices(forSoupNamed: name).contains(where: { $0.path == idField })
        }
        return try performLocalWrite(soupName: soupName) { transaction in
            var record = try Self.existingRecord(transaction, soupName, id)
            if isFlagSet(record, kSyncTargetLocallyDeleted) {
                throw LocalWriteError.recordAlreadyDeleted.error("The record \(id) in \(soupName) is already deleted")
            }
            let sobjectType = try Self.requiredSobjectType(of: record, id: id, soupName: soupName)
            if try Self.cascadeDelete(transaction, soupName: soupName, id: id, idSoups: idSoups, inFlight: QueueInFlightCreates.entryIds(store: ObjectIdentifier(store))) {
                return record
            }
            record[kSyncTargetLocal] = true
            record[kSyncTargetLocallyDeleted] = true
            let saved = try Self.save(transaction, soupName, record)
            try Self.appendEntry(transaction, soupName: soupName, recordId: id, sobjectType: sobjectType, kind: .delete, changes: nil)
            return saved
        }
    }

    // MARK: - Queue inspection

    /// Lists the parked entries of the sync-up queue, in `sequence` order. An entry is parked when the replay could not send it (the server
    /// rejected it, or the server record changed under `LEAVE_IF_CHANGED`) or it depends on one that was. Each entry is the JSON object as
    /// stored in the queue: `sequence`, `soupName`, `recordId`, `sobjectType`, `kind`, `changes`, `status`, `lastError`, `attempts`, ...
    ///
    /// - Returns: the parked entries; empty if there are none or the store has no queue.
    /// - Throws: the SmartStore error if the queue cannot be read.
    @objc(listParkedEntriesWithError:)
    public func listParkedEntries() throws -> [[String: Any]] {
        guard store.soupExists(forName: SyncQueue.soupName) else { return [] }
        return try SyncQueue.entries(in: store, status: .parked).map { $0.raw }
    }

    /// Puts parked entries back in the queue: each given entry and the parked entries that depend on it become `PENDING` with `attempts` 0
    /// (`lastError` is kept until the next failure). The given entries are sent by the next sync up without the conflict check.
    /// Does not run a sync: call `syncUp` or `reSync` afterwards. Not blocked by a running replay (the next run picks the entries up).
    ///
    /// - Parameter sequences: the `sequence` of the parked entries to retry. Empty does nothing.
    /// - Throws: an `NSError` in `kSFMobileSyncErrorDomain` if a sequence is not a parked entry (missing or pending), or the SmartStore
    ///   error. Nothing is changed in that case: it is all or nothing, in one transaction.
    @objc(retryParkedEntries:error:)
    public func retryParkedEntries(_ sequences: [NSNumber]) throws {
        try SyncQueue.retry(store: store, sequences: sequences)
    }

    /// Removes parked entries and all the entries that depend on them (any status), and reverts their records: a created record is deleted
    /// from its soup; for an update or a delete the dirty flags and `__last_error__` are cleared when no other entry for the record remains
    /// (the edited values stay until the next sync down). Records that still have other entries stay dirty.
    /// Not blocked by a running replay: a replay that already read its list skips the removed entries.
    ///
    /// - Parameter sequences: the `sequence` of the parked entries to discard. Empty does nothing.
    /// - Throws: an `NSError` in `kSFMobileSyncErrorDomain` if a sequence is not a parked entry (missing or pending), or the SmartStore
    ///   error. Nothing is changed in that case: it is all or nothing, in one transaction.
    @objc(discardParkedEntries:error:)
    public func discardParkedEntries(_ sequences: [NSNumber]) throws {
        try SyncQueue.discard(store: store, sequences: sequences)
    }


    // MARK: - Parent links

    /// Validates the parent of a record being created and sets its reference field to the parent id when it is absent or null.
    /// Returns the `Id` of the parent row, as stored (it becomes the `parentRef` of the entry, never normalized).
    private static func validatedParentRef(_ transaction: SmartStore.Transaction, parent: LocalParent, record: inout [String: Any]) throws -> String {
        let field = parent.referenceField
        if field.isEmpty || isInternalField(field) || field.contains(".") || field == modificationDateField {
            throw LocalWriteError.invalidReferenceField.error("\"\(field)\" cannot be the reference field of a parent: it must be a top-level field that is not an internal field nor \(modificationDateField)")
        }
        guard let parentEntryId = try lookupEntryId(transaction, parent.soupName, parent.id),
              let parentRow = try transaction.retrieve(usingSoupEntryIds: [parentEntryId], fromSoupNamed: parent.soupName).first as? [String: Any] else {
            throw LocalWriteError.parentNotFound.error("No parent with \(idField) \(parent.id) in \(parent.soupName)")
        }
        // A local-only row without a CREATE would never be remapped: the child would be sent with an unresolved id
        if SyncTarget.isLocalId(parent.id) {
            let creates = try queueRows(transaction, column: SyncQueue.recordIdField, values: [parent.id], extra: " AND {\(SyncQueue.soupName):\(SyncQueue.kindField)} = '\(SyncQueue.Kind.create.rawValue)'")
            guard creates.contains(where: { $0[SyncQueue.soupNameField] as? String == parent.soupName }) else {
                throw LocalWriteError.parentNotFound.error("The parent \(parent.id) in \(parent.soupName) has no CREATE entry in the queue")
            }
        }
        if isFlagSet(parentRow, kSyncTargetLocallyDeleted) {
            throw LocalWriteError.parentDeleted.error("The parent \(parent.id) in \(parent.soupName) is deleted")
        }
        let current = record[field]
        if current == nil || current is NSNull {
            record[field] = parent.id
        } else if (current as? String) != parent.id {
            throw LocalWriteError.referenceFieldConflict.error("The field \(field) already holds a value other than the parent id")
        }
        return parentRow[idField] as? String ?? parent.id
    }

    /// The raw queue entries whose `column` is one of `values` (plus the `extra` condition, a smart SQL fragment starting with ` AND`).
    private static func queueRows(_ transaction: SmartStore.Transaction, column: String, values: [String], extra: String = "") throws -> [[String: Any]] {
        let queue = SyncQueue.soupName
        let pageSize: UInt = 1000
        var result: [[String: Any]] = []
        var start = 0
        while start < values.count {
            let chunk = Array(values[start..<min(start + SyncQueue.dropChunkSize, values.count)])
            start += SyncQueue.dropChunkSize
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let smartSql = "SELECT {\(queue):_soup} FROM {\(queue)} WHERE {\(queue):\(column)} IN (\(placeholders))\(extra)"
            guard let querySpec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: pageSize) else {
                throw LocalWriteError.storeFailure.error("Could not build the queue query")
            }
            var page: UInt = 0
            while true {
                let rows = try transaction.query(using: querySpec, startingFromPageIndex: page, whereArgs: chunk)
                result.append(contentsOf: rows.compactMap { ($0 as? [Any])?.first as? [String: Any] })
                if rows.count < Int(pageSize) { break }
                page += 1
            }
        }
        return result
    }

    /// Removes an unsent record and its descendants (see `deleteLocal`): returns false, having written nothing, when the record is not
    /// unsent, so that the caller flags it and queues its `DELETE`.
    private static func cascadeDelete(_ transaction: SmartStore.Transaction, soupName: String, id: String, idSoups: [String], inFlight: Set<NSNumber>) throws -> Bool {
        guard SyncTarget.isLocalId(id) else { return false }
        let create = SyncQueue.Kind.create.rawValue
        let own = try queueRows(transaction, column: SyncQueue.recordIdField, values: [id])
        guard own.contains(where: { $0[SyncQueue.kindField] as? String == create && $0[SyncQueue.soupNameField] as? String == soupName }) else { return false }

        // The descendants, level by level: the records whose CREATE has the id of a member as parentRef (the soup comes from the entry)
        var members: [String: String] = [id: soupName]
        var frontier = [id]
        while !frontier.isEmpty {
            var next: [String] = []
            let children = try queueRows(transaction, column: SyncQueue.parentRefField, values: frontier, extra: " AND {\(SyncQueue.soupName):\(SyncQueue.kindField)} = '\(create)'")
            for entry in children {
                guard let childId = entry[SyncQueue.recordIdField] as? String, let childSoup = entry[SyncQueue.soupNameField] as? String else { continue }
                if let known = members[childId] {
                    // the same local id in two soups: the replay rejects it, and the references cannot be attributed to one record
                    if known != childSoup { return false }
                    continue
                }
                members[childId] = childSoup
                next.append(childId)
            }
            frontier = next
        }

        // All the entries of the members; an accepted CREATE may have a record on the server: the cascade does not apply
        var entryIds = Set<NSNumber>()
        for entry in try queueRows(transaction, column: SyncQueue.recordIdField, values: Array(members.keys)) {
            guard let recordId = entry[SyncQueue.recordIdField] as? String, entry[SyncQueue.soupNameField] as? String == members[recordId] else { return false }
            if entry[SyncQueue.kindField] as? String == create && isFlagSet(entry, SyncQueue.acceptedUnresolvedField) { return false }
            if let entryId = entry[SmartStore.soupEntryId] as? NSNumber {
                // The CREATE of the record or of a descendant is being sent: the completion needs its entry, the usual DELETE is queued
                if entry[SyncQueue.kindField] as? String == create && inFlight.contains(entryId) { return false }
                entryIds.insert(entryId)
            }
        }

        // The rows: soups that no longer exist or no longer index Id are skipped; an id held by two soups is ambiguous
        var rows: [String: [NSNumber]] = [:]
        for (memberId, memberSoup) in members.sorted(by: { $0.key < $1.key }) where idSoups.contains(memberSoup) {
            for other in idSoups where other != memberSoup {
                do {
                    if try transaction.lookupSoupEntryId(soupNamed: other, fieldPath: idField, fieldValue: memberId) != nil { return false }
                } catch {
                    return false
                }
            }
            let found: NSNumber?
            do {
                found = try transaction.lookupSoupEntryId(soupNamed: memberSoup, fieldPath: idField, fieldValue: memberId)
            } catch {
                return false
            }
            if let entryId = found { rows[memberSoup, default: []].append(entryId) }
        }

        try transaction.remove(entryIds: Array(entryIds), forSoupNamed: SyncQueue.soupName)
        for (rowSoup, rowIds) in rows {
            try transaction.remove(entryIds: rowIds, forSoupNamed: rowSoup)
        }
        return true
    }

    // MARK: - Helpers

    /// Checks the soups, then runs `work` in one SmartStore transaction. An error thrown by `work` rolls the
    /// transaction back and is thrown to the caller.
    private func performLocalWrite(soupName: String, work: (SmartStore.Transaction) throws -> [String: Any]) throws -> [String: Any] {
        guard store.soupExists(forName: soupName) else {
            throw LocalWriteError.soupNotFound.error("Soup \(soupName) does not exist")
        }
        guard store.indices(forSoupNamed: soupName).contains(where: { $0.path == idField }) else {
            throw LocalWriteError.idIndexMissing.error("Soup \(soupName) must have an index on \(idField)")
        }
        // The cached sync manager does not register the queue again if an app dropped all soups.
        // Cannot be done inside the transaction.
        SyncQueue.setupQueueSoupIfNeeded(store)
        SFSDKAppFeatureMarkers.registerAppFeature(kSFAppFeatureSyncQueue, forUser: store.userAccount)

        var result: [String: Any]?
        try store.performTransaction { transaction in
            do {
                result = try work(transaction)
            } catch {
                transaction.fail(with: error as NSError)
            }
        }
        guard let saved = result else {
            throw LocalWriteError.storeFailure.error("The local write did not produce a record")
        }
        return saved
    }

    private static func lookupEntryId(_ transaction: SmartStore.Transaction, _ soupName: String, _ id: String) throws -> NSNumber? {
        do {
            return try transaction.lookupSoupEntryId(soupNamed: soupName, fieldPath: idField, fieldValue: id)
        } catch let error as NSError where error.domain == SmartStore.errorDomain && error.code == 1 {
            throw LocalWriteError.multipleRecordsFound.error("More than one record with \(idField) \(id) in \(soupName)")
        }
    }

    /// Local ids used as references between records (a `parentRef`, a lookup in `changes`) are replaced store-wide when the
    /// create is replayed, so a local id must be unique in the whole store, not only in its soup.
    private static func checkUnusedInOtherSoups(_ transaction: SmartStore.Transaction, _ id: String, soupName: String, otherSoups: [String]) throws {
        if let other = try usedInOtherSoups(transaction, id, soupName: soupName, otherSoups: otherSoups) {
            throw LocalWriteError.recordAlreadyExists.error("The local id \(id) is already used \(other): local ids must be unique in the store")
        }
    }

    private static func isUsedInOtherSoups(_ transaction: SmartStore.Transaction, _ id: String, soupName: String, otherSoups: [String]) throws -> Bool {
        return try usedInOtherSoups(transaction, id, soupName: soupName, otherSoups: otherSoups) != nil
    }

    /// Where the id is used, if it is: by a record of another soup, or by a queue entry of any soup, this one included (its
    /// row may be gone while the create is still queued: a replacement would be remapped with the old create).
    /// The row of the soup itself is checked by the callers.
    private static func usedInOtherSoups(_ transaction: SmartStore.Transaction, _ id: String, soupName: String, otherSoups: [String]) throws -> String? {
        for other in otherSoups {
            if (try? transaction.lookupSoupEntryId(soupNamed: other, fieldPath: idField, fieldValue: id)) != nil {
                return "in \(other)"
            }
        }
        let queue = SyncQueue.soupName
        let smartSql = "SELECT COUNT(*) FROM {\(queue)} WHERE {\(queue):\(SyncQueue.recordIdField)} = ?"
        if let spec = QuerySpec.buildSmartQuerySpec(smartSql: smartSql, pageSize: 1),
           let rows = try? transaction.query(using: spec, startingFromPageIndex: 0, whereArgs: [id]) as? [[Any]],
           let count = (rows.first?.first as? NSNumber)?.intValue, count > 0 {
            return "by a queue entry"
        }
        return nil
    }

    private static func existingRecord(_ transaction: SmartStore.Transaction, _ soupName: String, _ id: String) throws -> [String: Any] {
        guard let entryId = try lookupEntryId(transaction, soupName, id) else {
            throw LocalWriteError.recordNotFound.error("No record with \(idField) \(id) in \(soupName)")
        }
        guard let record = try transaction.retrieve(usingSoupEntryIds: [entryId], fromSoupNamed: soupName).first as? [String: Any] else {
            throw LocalWriteError.recordNotFound.error("No record with \(idField) \(id) in \(soupName)")
        }
        return record
    }

    /// The object type of a stored record, required to write its queue entry: the replay rejects an entry without one.
    private static func requiredSobjectType(of record: [String: Any], id: String, soupName: String) throws -> String {
        guard let type = sobjectType(of: record), !type.isEmpty else {
            throw LocalWriteError.invalidRecord.error("The record \(id) in \(soupName) has no object type in \(attributesField).\(typeField): it cannot be written to the queue")
        }
        return type
    }

    private static func sobjectType(of record: [String: Any]) -> String? {
        return (record[attributesField] as? [String: Any])?[typeField] as? String
    }

    /// Inserts the record if it has no `_soupEntryId` (never overwrites another entry), updates it otherwise.
    private static func save(_ transaction: SmartStore.Transaction, _ soupName: String, _ record: [String: Any]) throws -> [String: Any] {
        let saved = try transaction.upsert(entries: [record], forSoupNamed: soupName, withExternalIdPath: SmartStore.soupEntryId)
        guard let result = saved.first as? [String: Any] else {
            throw LocalWriteError.storeFailure.error("The record was not saved in \(soupName)")
        }
        return result
    }

    private static func appendEntry(_ transaction: SmartStore.Transaction, soupName: String, recordId: String, sobjectType: String?, kind: SyncQueue.Kind, changes: [String: Any]?, parentRef: String? = nil) throws {
        // The sequence is set by `append` (the soup entry id of the new row)
        let entry = SyncQueue.buildEntry(sequence: 0, soupName: soupName, recordId: recordId, sobjectType: sobjectType, kind: kind, changes: changes, parentRef: parentRef)
        try SyncQueue.append(entry, in: transaction)
    }
}
