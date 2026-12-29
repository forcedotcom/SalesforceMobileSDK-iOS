//
//  QueueSyncUpTarget.swift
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

/// An entry of the sync-up queue (`mobilesync_queue`) as read by the replay.
struct QueueEntry {
    /// `_soupEntryId` of the entry in the queue soup.
    let entryId: NSNumber
    let raw: [String: Any]
    let sequence: Int
    let soupName: String
    let recordId: String
    let sobjectType: String?
    let kind: SyncQueue.Kind?
    let changes: [String: Any]
    let status: String
    let attempts: Int
    let parentRef: String?
    /// `changes` fields whose decimal value was not exact after persistence (see `SyncQueue.impreciseFieldsField`)
    let impreciseFields: [String]
    /// The external id value was a local id when written (see `SyncQueue.plainCreateField`)
    let plainCreate: Bool
    /// `changes` fields that held a local id replaced by a sync down (see `SyncQueue.localIdFieldsField`)
    let localIdFields: [String]
    /// Set by `retryParkedEntries`: the entry is sent without the conflict check (see `SyncQueue.skipConflictCheckField`)
    let skipConflictCheck: Bool

    init?(_ raw: [String: Any]) {
        guard let entryId = raw[SmartStore.soupEntryId] as? NSNumber,
              let soupName = raw[SyncQueue.soupNameField] as? String,
              let recordId = raw[SyncQueue.recordIdField] as? String else {
            return nil
        }
        self.entryId = entryId
        self.raw = raw
        self.soupName = soupName
        self.recordId = recordId
        self.sequence = (raw[SyncQueue.sequenceField] as? NSNumber)?.intValue ?? 0
        self.sobjectType = raw[SyncQueue.sobjectTypeField] as? String
        self.kind = (raw[SyncQueue.kindField] as? String).flatMap { SyncQueue.Kind(rawValue: $0) }
        self.changes = raw[SyncQueue.changesField] as? [String: Any] ?? [:]
        self.status = raw[SyncQueue.statusField] as? String ?? SyncQueue.Status.pending.rawValue
        self.attempts = (raw[SyncQueue.attemptsField] as? NSNumber)?.intValue ?? 0
        self.parentRef = raw[SyncQueue.parentRefField] as? String
        self.impreciseFields = raw[SyncQueue.impreciseFieldsField] as? [String] ?? []
        self.plainCreate = raw[SyncQueue.plainCreateField] as? Bool ?? false
        self.localIdFields = raw[SyncQueue.localIdFieldsField] as? [String] ?? []
        self.skipConflictCheck = raw[SyncQueue.skipConflictCheckField] as? Bool ?? false
    }
}

/// What the replay does with an entry that the server rejected for a record-level (permanent) reason.
public enum QueuePermanentErrorPolicy: String {
    /// The entry and its dependants are parked (`status = PARKED`) and the replay goes on with the rest.
    case park = "PARK"
    /// The replay stops at the entry: the sync fails and the entry stays `PENDING` at the head of the queue.
    case stop = "STOP"
}

/// A sync-up target that replays the entries of the sync-up queue (`mobilesync_queue`) in `sequence` order,
/// one at a time, building each request from the entry (not from the dirty flags of the record).
///
/// Use it with `SyncManager.syncUp` and `soupName` set to `SyncQueue.soupName`; the record soup of each entry
/// is the one named by the entry. `createFieldlist` and `updateFieldlist` are ignored (the changes recorded in the
/// entry decide what is sent); `fieldlist` and `mergeMode` of the sync are read only by the 404-on-update recovery
/// of an UPDATE; `externalIdFieldName` is honored for creates. Syncs are replayed by `QueueSyncUpTask`, which `SyncManager` picks for this target.
///
/// A record soup must use either the queue or flag-based sync up, never both.
@objc(SFQueueSyncUpTarget)
public class QueueSyncUpTarget: SyncUpTarget {

    /// JSON keys of the options.
    private static let onPermanentErrorKey = "onPermanentError"
    private static let maxAttemptsKey = "maxAttempts"
    private static let maxBatchSizeKey = "maxBatchSize"
    /// The Composite limit: the most sub-requests of one request
    static let compositeLimit = 25

    /// What to do with a permanently rejected entry (default `.park`). Persisted with the target.
    public var onPermanentError: QueuePermanentErrorPolicy = .park

    /// An entry whose `attempts` reaches this value is parked (after a transport or a permanent error).
    /// `0` (default) means never. Persisted with the target.
    public var maxAttempts: Int = 0

    /// The most entries that the replay sends in one Composite request (default 25, the Composite limit). Consecutive entries that do
    /// not depend on each other are sent together, and the conflict checks of `LEAVE_IF_CHANGED` are fetched in one request as well.
    /// Values are clamped to `1...25`; `1` sends one request per entry. A subclass that overrides `createOnServer`, `updateOnServer` or
    /// `deleteOnServer` is not called for batched entries: it must set this to `1`. Persisted with the target.
    public var maxBatchSize: Int = QueueSyncUpTarget.compositeLimit {
        didSet { maxBatchSize = QueueSyncUpTarget.clampedBatchSize(maxBatchSize) }
    }

    static func clampedBatchSize(_ value: Int) -> Int {
        return min(max(value, 1), compositeLimit)
    }

    override public class func build(dict: [AnyHashable: Any]?) -> Self {
        return self.init(dict: dict ?? Dictionary())
    }

    override public init() {
        super.init(createFieldlist: nil, updateFieldlist: nil)
    }

    /// - Parameters:
    ///   - onPermanentError: what to do with a permanently rejected entry
    ///   - maxAttempts: attempts after which an entry is parked, `0` for never
    /// - Throws: if `maxAttempts` is negative
    public convenience init(onPermanentError: QueuePermanentErrorPolicy = .park, maxAttempts: Int = 0) throws {
        guard maxAttempts >= 0 else {
            throw QueueSyncUpTarget.recordError("maxAttempts must not be negative")
        }
        self.init()
        self.onPermanentError = onPermanentError
        self.maxAttempts = maxAttempts
    }

    /// Construct the target from json. Missing option keys mean the defaults; invalid values (unknown policy, negative
    /// or non-numeric `maxAttempts`) are replaced by the defaults, with a warning, so that a persisted sync always loads.
    override required public init(dict: [AnyHashable: Any]) {
        super.init(dict: dict)
        if let raw = dict[QueueSyncUpTarget.onPermanentErrorKey] {
            if let name = raw as? String, let policy = QueuePermanentErrorPolicy(rawValue: name) {
                onPermanentError = policy
            } else {
                MobileSyncLogger.default.w(QueueSyncUpTarget.self, message: "Invalid onPermanentError in the persisted target: using PARK")
            }
        }
        if let raw = dict[QueueSyncUpTarget.maxAttemptsKey] {
            if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.intValue >= 0, number.doubleValue == Double(number.intValue) {
                maxAttempts = number.intValue
            } else {
                MobileSyncLogger.default.w(QueueSyncUpTarget.self, message: "Invalid maxAttempts in the persisted target: using 0")
            }
        }
        if let raw = dict[QueueSyncUpTarget.maxBatchSizeKey] {
            if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue == Double(number.intValue) {
                maxBatchSize = QueueSyncUpTarget.clampedBatchSize(number.intValue)
            } else {
                MobileSyncLogger.default.w(QueueSyncUpTarget.self, message: "Invalid maxBatchSize in the persisted target: using \(QueueSyncUpTarget.compositeLimit)")
            }
        }
        // The inherited lists would replace the fieldlist of every request (and cut the changes of an entry): the queue
        // never keeps them, whatever the dict says. The properties are read-only, hence KVC.
        setValue(nil, forKey: "createFieldlist")
        setValue(nil, forKey: "updateFieldlist")
        // The queue write API stores and looks records up under `Id`: replay must use the same field
        idFieldName = kId
    }

    /// The queue target has no field lists (see `init(dict:)`): they are not persisted either.
    override public func asDict() -> NSMutableDictionary {
        let dict = super.asDict()
        dict.removeObject(forKey: "createFieldlist")
        dict.removeObject(forKey: "updateFieldlist")
        dict[QueueSyncUpTarget.onPermanentErrorKey] = onPermanentError.rawValue
        dict[QueueSyncUpTarget.maxAttemptsKey] = maxAttempts
        dict[QueueSyncUpTarget.maxBatchSizeKey] = maxBatchSize
        return dict
    }

    /// The queue replaces the dirty-flag selection: this target never touches flagged records without entries.
    override public func getIdsOfRecords(toSyncUp syncManager: SyncManager, soupName: String) -> [Any] {
        return []
    }

    // MARK: Requests

    /// Sends the request of an entry: `POST` for a create (or an upsert on `externalIdFieldName`), `PATCH` for an
    /// update, `DELETE` for a delete. Nothing is sent for an invalid entry (no kind or no object type): `onFail`
    /// is called instead. The request code is the one of `SyncUpTarget`, so subclasses overriding
    /// `createOnServer`, `updateOnServer` or `deleteOnServer` see the calls.
    func sendRequest(_ syncManager: SyncManager,
                     entry: QueueEntry,
                     onComplete: @escaping ([AnyHashable: Any]?) -> Void,
                     onFail: @escaping (NSError) -> Void) {
        guard let kind = entry.kind else {
            return onFail(QueueSyncUpTarget.recordError("Unknown entry kind"))
        }
        guard let sobjectType = entry.sobjectType, !sobjectType.isEmpty else {
            return onFail(QueueSyncUpTarget.recordError("The entry has no object type"))
        }
        let fail: (Error) -> Void = { onFail($0 as NSError) }

        // One validated external id value decides the request, the body and the lookup
        let externalId = upsertExternalId(of: entry)
        let externalField = upsertField(of: entry)
        let (record, fieldlist) = requestInput(for: entry, sobjectType: sobjectType)
        switch kind {
        case .create:
            // An upsert on an existing record answers 204 without a body (a 201 has the id in its body): the id is looked up
            let complete: ([AnyHashable: Any]?) -> Void = { [self] response in
                // a blank id is not an id: the replay treats the answer as unexpected
                if response?[kCreatedId] is String { return onComplete(response) }
                guard let field = externalField, let value = externalId else {
                    return onComplete(response)
                }
                // The upsert was accepted: a failed lookup leaves its record unknown, which is not a rejection of the write.
                // The failure is a transport one, so the sync stops with the entry (and a queued DELETE) kept for a retry
                let unresolved: (NSError) -> Void = { error in
                    onFail(NSError(domain: QueueSyncUpTarget.unresolvedUpsertDomain, code: error.code, userInfo: [
                        NSLocalizedDescriptionKey: "Upsert accepted but the record could not be looked up: \(error.localizedDescription)",
                        NSUnderlyingErrorKey: error
                    ]))
                }
                lookupIdOnServer(sobjectType, externalIdField: field, externalId: value, onComplete: { answer in
                    // A 2xx answer without a usable id is as unresolved as a failed lookup
                    if let id = answer?[kCreatedId] as? String, QueueSyncUpTarget.isNonBlank(id) { return onComplete(answer) }
                    unresolved(QueueSyncUpTarget.recordError("The lookup answer has no usable id"))
                }, onFail: unresolved)
            }
            createOnServer(syncManager: syncManager, record: record, fieldlist: fieldlist, onComplete: complete, onFail: fail)
        case .update:
            updateOnServer(syncManager: syncManager, record: record, fieldlist: Array(entry.changes.keys), onComplete: onComplete, onFail: fail)
        case .delete:
            deleteOnServer(syncManager: syncManager, record: record, onComplete: onComplete, onFail: fail)
        }
    }

    /// The record-shaped map (the object type, the id and the changed fields) and the field list that the request helpers take for
    /// `entry`: the one source of the body of a single send and of a batched sub-request.
    func requestInput(for entry: QueueEntry, sobjectType: String) -> (record: [String: Any], fieldlist: [String]) {
        var record = entry.changes
        let externalId = upsertExternalId(of: entry)
        let externalField = upsertField(of: entry)
        var fieldlist = Array(entry.changes.keys)
        if let field = externalField {
            if let key = externalId {
                // The server refuses an upsert body that contains the external id field (it is in the path).
                // The request code takes the value of the field as the key, so a number reaches it as its canonical string
                fieldlist.removeAll { $0 == field }
                record[field] = key
            } else {
                // null, blank or local id: no upsert key. The field is left out of the plain POST, and the
                // request code must not see it (it takes any non-nil value for an external id)
                record.removeValue(forKey: field)
                fieldlist.removeAll { $0 == field }
            }
        }
        record["attributes"] = ["type": sobjectType]
        record[idFieldName] = entry.recordId
        return (record, entry.kind == .create ? fieldlist : Array(entry.changes.keys))
    }

    /// The request of `entry` as a sub-request of a Composite request: `POST` for a plain create, `PATCH` for an update, `DELETE`.
    /// Built from the same input as a single send. Nil for an entry that cannot be sent in a batch (no kind or object type, an upsert).
    func batchRestRequest(for entry: QueueEntry) -> RestRequest? {
        guard let kind = entry.kind, let sobjectType = entry.sobjectType, !sobjectType.isEmpty, upsertExternalId(of: entry) == nil else { return nil }
        let (record, fieldlist) = requestInput(for: entry, sobjectType: sobjectType)
        // The fields that the request helpers of `SyncUpTarget` take from the record: the id and the modification date are not sent
        var fields: [String: Any] = [:]
        for name in fieldlist where name != idFieldName && name != modificationDateFieldName {
            let value: Any? = SFJsonUtils.project(intoJson: record, path: name)
            if let value { fields[name] = value }
        }
        switch kind {
        case .create:
            return RecordRequest.requestForCreate(objectType: sobjectType, fields: fields).asRestRequest()
        case .update:
            return RecordRequest.requestForUpdate(objectType: sobjectType, objectId: entry.recordId, fields: fields).asRestRequest()
        case .delete:
            return RecordRequest.requestForDelete(objectType: sobjectType, objectId: entry.recordId).asRestRequest()
        }
    }

    /// Sends sub-requests as one Composite request (`allOrNone` false). Exactly one callback is called.
    func sendComposite(_ syncManager: SyncManager,
                       requests: [RestRequest],
                       refIds: [String],
                       onComplete: @escaping ([String: CompositeSubResult]) -> Void,
                       onFail: @escaping (NSError) -> Void) {
        CompositeRequestHelper.sendAsCompositeRequest(allOrNone: false, restRequests: requests, refIds: refIds, onComplete: onComplete, onFail: onFail)
    }

    /// Plain `POST /sobjects/<type>` with the given fields (no upsert whatever the external id field is): used to re-create
    /// a record that a `404` on an update says is gone.
    @objc(recreateOnServer:fields:completionBlock:failBlock:)
    func recreateOnServer(_ objectType: String,
                          fields: NSDictionary,
                          completionBlock: @escaping ([AnyHashable: Any]?) -> Void,
                          failBlock: @escaping (NSError?) -> Void) {
        let request = RestClient.shared.requestForCreate(withObjectType: objectType, fields: fields as? [String: Any] ?? [:], apiVersion: nil)
        NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { _, error, _ in
            failBlock(error as NSError?)
        } successBlock: { response, _ in
            completionBlock(response as? [AnyHashable: Any])
        }
    }

    /// Same request as the one of `SyncUpTarget` for an upsert, with the external id value encoded in the path.
    @objc(upsertOnServer:fields:externalId:completionBlock:failBlock:)
    func upsertOnServer(_ objectType: String,
                        fields: NSDictionary,
                        externalId: String,
                        completionBlock: @escaping ([AnyHashable: Any]?) -> Void,
                        failBlock: @escaping (NSError?) -> Void) {
        let request = RestClient.shared.requestForUpsert(withObjectType: objectType,
                                                         externalIdField: externalIdFieldName,
                                                         externalId: QueueSyncUpTarget.pathEncoded(externalId),
                                                         fields: fields as? [String: Any] ?? [:],
                                                         apiVersion: nil)
        NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { _, error, _ in
            failBlock(error as NSError?)
        } successBlock: { response, _ in
            completionBlock(response as? [AnyHashable: Any])
        }
    }

    private static func pathEncoded(_ value: String) -> String {
        return value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
    }

    /// `GET /sobjects/<type>/<externalIdField>/<value>?fields=Id`: gets the server id of the record that an upsert updated.
    /// Calls `onComplete` with `["id": <Id>]`, or with the response as it is when it has no `Id`.
    @objc func lookupIdOnServer(_ objectType: String,
                                externalIdField: String,
                                externalId: String,
                                onComplete: @escaping ([AnyHashable: Any]?) -> Void,
                                onFail: @escaping (NSError) -> Void) {
        let encoded = QueueSyncUpTarget.pathEncoded(externalId)
        let request = RestClient.shared.requestForRetrieve(withObjectType: objectType, objectId: "\(externalIdField)/\(encoded)", fieldList: idFieldName, apiVersion: nil)
        NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { response, error, _ in
            onFail((error ?? QueueSyncUpTarget.recordError("The id lookup failed")) as NSError)
        } successBlock: { response, _ in
            if let id = (response as? [AnyHashable: Any])?[self.idFieldName] as? String, QueueSyncUpTarget.isNonBlank(id) {
                onComplete([kCreatedId: id])
            } else {
                onComplete(response as? [AnyHashable: Any])
            }
        }
    }

    /// The request of `retrieveModificationDate`.
    func modificationDateRequest(_ objectType: String, objectId: String) -> RestRequest {
        return RestClient.shared.requestForRetrieve(withObjectType: objectType, objectId: objectId, fieldList: modificationDateFieldName, apiVersion: nil)
    }

    /// `GET /sobjects/<type>/<id>?fields=<modificationDateFieldName>`: the modification date of a server record, for the conflict
    /// check. Calls `onComplete` with the response, `onFail` with the error (a `404` is an error: the record is gone).
    func retrieveModificationDate(_ objectType: String,
                                  objectId: String,
                                  onComplete: @escaping ([AnyHashable: Any]?) -> Void,
                                  onFail: @escaping (NSError) -> Void) {
        let request = modificationDateRequest(objectType, objectId: objectId)
        NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { _, error, _ in
            onFail((error ?? QueueSyncUpTarget.recordError("The modification date lookup failed")) as NSError)
        } successBlock: { response, _ in
            onComplete(response as? [AnyHashable: Any])
        }
    }

    /// What the external id field of a create holds.
    enum ExternalIdValue {
        /// The upsert key (a number is in its canonical string form)
        case key(String)
        /// No key: absent, null, blank or a local id. The create is a plain POST without the field.
        case none
        /// A boolean, object or array: the create is rejected
        case unsupported
        /// A number that persistence cannot hold exactly: the create is rejected
        case imprecise
    }

    /// The one validation of the external id value of a create. It decides the request, the body, the id lookup,
    /// the destination lookup, the cache key and the deferral.
    func externalIdValue(of entry: QueueEntry) -> ExternalIdValue {
        guard !isPlainCreate(entry), let field = upsertField(of: entry), let value = entry.changes[field], !(value is NSNull) else { return .none }
        if let string = value as? String {
            return QueueSyncUpTarget.isNonBlank(string) && !SyncTarget.isLocalId(string) ? .key(string) : .none
        }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            if entry.impreciseFields.contains(field) { return .imprecise }
            return QueueSyncUpTarget.canonicalString(of: number).map { .key($0) } ?? .imprecise
        }
        return .unsupported
    }

    /// The external id value if `entry` is a create that this target sends as an upsert (an upsert can update any
    /// existing record of the object type).
    func upsertExternalId(of entry: QueueEntry) -> String? {
        if case .key(let key) = externalIdValue(of: entry) { return key }
        return nil
    }

    /// The reason why the external id value of `entry` cannot be sent, if it cannot.
    func externalIdProblem(of entry: QueueEntry) -> String? {
        // An UPDATE sends its changes as they are: a rounded decimal in the external id field must not reach the body
        if entry.kind == .update, let field = externalIdFieldName(), entry.impreciseFields.contains(field), entry.changes[field] != nil {
            return QueueSyncUpTarget.imprecisionMessage(field)
        }
        let field = upsertField(of: entry) ?? "the external id field"
        switch externalIdValue(of: entry) {
        case .unsupported:
            return "Unsupported external id value type for \(field): it must be a string or a number"
        case .imprecise:
            return QueueSyncUpTarget.imprecisionMessage(field)
        default:
            return nil
        }
    }

    /// Integer-typed numbers as plain digits (an integral `NSDecimalNumber` only if it fits a long long exactly). Floating-point
    /// numbers as the shortest decimal that reads back the same, without an exponent, only if it has at most 15 significant
    /// digits (what a double carries exactly): persistence goes through JSON and doubles, so more digits cannot be preserved.
    /// Nil for what cannot be preserved (more digits, NaN, infinity, a decimal that is not exactly its double).
    static func canonicalString(of number: NSNumber) -> String? {
        let isDecimal = number is NSDecimalNumber
        if isDecimal {
            let integer = number.int64Value
            if NSDecimalNumber(value: integer).compare(number) == .orderedSame { return String(integer) }
        } else if !CFNumberIsFloatType(number) {
            return number.stringValue
        }
        let double = number.doubleValue
        guard double.isFinite else { return nil }
        let shortest = "\(double)"
        guard significantDigits(of: shortest) <= 15,
              let decimal = Decimal(string: shortest, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let plain = NSDecimalNumber(decimal: decimal)
        // a decimal that its double does not hold exactly is not preserved
        if isDecimal && plain.compare(number) != .orderedSame { return nil }
        return plain.description(withLocale: Locale(identifier: "en_US_POSIX"))
    }

    /// The number of significant digits in the mantissa of a double description (`1.2345e+20`, `0.00001`, `1000.0`).
    private static func significantDigits(of description: String) -> Int {
        let mantissa = description.split(whereSeparator: { $0 == "e" || $0 == "E" }).first.map(String.init) ?? description
        let digits = mantissa.filter { $0.isNumber }
        return String(digits.drop { $0 == "0" }.reversed().drop { $0 == "0" }).count
    }

    private static func imprecisionMessage(_ field: String) -> String {
        return "External id \(field) is a number whose precision cannot be preserved; store it as a string"
    }

    /// The external id field name of the target, if it has one.
    func externalIdFieldName() -> String? {
        guard let field = value(forKey: "externalIdFieldName") as? String, !field.isEmpty else { return nil }
        return field
    }

    /// Whether the create must be a plain POST: its external id held a local id that was replaced (by the id of a record created or saved by a sync down).
    func isPlainCreate(_ entry: QueueEntry) -> Bool {
        if entry.plainCreate { return true }
        guard let field = value(forKey: "externalIdFieldName") as? String, !field.isEmpty else { return false }
        return entry.localIdFields.contains(field)
    }

    /// The external id field if `entry` is a create sent as an upsert.
    func upsertField(of entry: QueueEntry) -> String? {
        guard entry.kind == .create,
              let field = value(forKey: "externalIdFieldName") as? String, !field.isEmpty else { return nil }
        return field
    }

    /// Whether a server id has content (a whitespace-only string is not an id).
    static func isNonBlank(_ id: String) -> Bool {
        return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Errors

    /// Domain of the HTTP errors of the REST client; `code` is the HTTP status.
    private static var restErrorDomain: String { return SFRestErrorDomain }

    /// Domain of the error of an accepted upsert whose record could not be identified (a transport error: see `isTransportError`)
    static let unresolvedUpsertDomain = "com.salesforce.mobilesync.queue.unresolvedUpsert"

    static func recordError(_ message: String) -> NSError {
        return NSError(domain: kSFMobileSyncErrorDomain, code: LocalWriteError.invalidRecord.rawValue, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Whether a failed request is a transport error, which fails the sync (the entry stays at the head of the queue
    /// and the next sync retries it). Record-level errors, which only fail their entry, are the errors of this target
    /// and the HTTP errors below 500 that are not 401, 408, 429 or `REQUEST_LIMIT_EXCEEDED`. Everything else is transport:
    /// no response, authentication failure, cancelled request, unparseable response, HTTP 401, 408, 429 and 500 and above.
    static func isTransportError(_ error: NSError) -> Bool {
        if error.domain == kSFMobileSyncErrorDomain {
            return false
        }
        guard error.domain == restErrorDomain, !RestRequest.isNetworkError(error) else {
            return true
        }
        return error.code >= 500 || error.code == 401 || error.code == 408 || error.code == 429 || describeJson(error.userInfo).contains("REQUEST_LIMIT_EXCEEDED")
    }

    /// What the replay does with a failed write (a failed request, or a failed sub-response of a batch): the one classification of both.
    enum WriteFailure {
        /// Stops the sync: the entry's attempt is counted
        case transport
        /// A DELETE of a record that is gone: the delete is done
        case alreadyDeleted
        /// An UPDATE whose record is gone (`404` with `NOT_FOUND` / `ENTITY_IS_DELETED`)
        case recordGone
        /// A record-level rejection: the error policy decides
        case permanent
    }

    static func classifyWriteFailure(_ error: NSError, kind: SyncQueue.Kind?) -> WriteFailure {
        if isTransportError(error) { return .transport }
        if kind == .delete && isNotFound(error) { return .alreadyDeleted }
        if kind == .update && isRecordGone(error) { return .recordGone }
        return .permanent
    }

    /// Domain of the error of a Composite answer that has no sub-response for a request (a transport-class failure: see `isTransportError`)
    static let missingSubResponseDomain = "com.salesforce.mobilesync.queue.missingSubResponse"

    static func missingSubResponseError() -> NSError {
        return NSError(domain: missingSubResponseDomain, code: 0, userInfo: [NSLocalizedDescriptionKey: "The Composite answer has no sub-response for the request"])
    }

    /// Whether the server answered that the record does not exist.
    static func isNotFound(_ error: NSError) -> Bool {
        return error.domain == restErrorDomain && error.code == 404
    }

    /// Whether the server answered `404` with the error code `NOT_FOUND` or `ENTITY_IS_DELETED`: the record no longer exists
    /// (a bare 404 can also be an unknown or inaccessible object type).
    static func isRecordGone(_ error: NSError) -> Bool {
        guard isNotFound(error) else { return false }
        return errorCodes(in: error.userInfo).contains { $0 == "NOT_FOUND" || $0 == "ENTITY_IS_DELETED" }
    }

    /// The values of the `errorCode` fields of an error body (the REST error body is an array of `{errorCode, message}`).
    private static func errorCodes(in value: Any) -> [String] {
        if let dictionary = value as? [AnyHashable: Any] {
            var codes: [String] = []
            for (key, nested) in dictionary {
                if key as? String == "errorCode", let code = nested as? String {
                    codes.append(code)
                } else {
                    codes.append(contentsOf: errorCodes(in: nested))
                }
            }
            return codes
        }
        if let array = value as? [Any] {
            return array.flatMap { errorCodes(in: $0) }
        }
        return []
    }

    /// The error of a failed request as JSON-compatible data: the parsed error body (`userInfo`) or the message.
    static func lastError(_ error: NSError) -> [String: Any] {
        var result = jsonSafe(error.userInfo) as? [String: Any] ?? [:]
        if result.isEmpty {
            result["message"] = error.localizedDescription
        }
        return result
    }

    private static func describeJson(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: jsonSafe(value), options: [.fragmentsAllowed]) else {
            return String(describing: value)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Converts a value to JSON-compatible data (anything that is not JSON becomes its description).
    static func jsonSafe(_ value: Any) -> Any {
        switch value {
        case let dict as [AnyHashable: Any]:
            return Dictionary(uniqueKeysWithValues: dict.map { (String(describing: $0.key), jsonSafe($0.value)) })
        case let array as [Any]:
            return array.map { jsonSafe($0) }
        case is NSNull, is NSNumber, is String:
            return value
        default:
            return String(describing: value)
        }
    }

    // MARK: Temp-id remapping

    /// Applies the `oldId -> newId` map (local ids of replayed creates, or the old server id of a re-created record) to an entry: `recordId`, `parentRef` and the top-level string values of
    /// `changes` that are exactly a known local id. Unknown local ids are left as they are.
    /// - Returns: the new raw entry, or nil if nothing changes.
    static func remapped(_ raw: [String: Any], using idMap: [String: String]) -> [String: Any]? {
        return remapped(raw, own: idMap, refs: idMap)
    }

    /// Same as `remapped(_:using:)` with two maps: `own` applies to the entry's own `recordId` (the replayed create lives
    /// in the soup of the entry only), `refs` to `parentRef` and `changes` values (local ids are unique store-wide).
    /// `keepField` names a `changes` field that is left as it is (the external id field of a create: see `QueueSyncUpTask`).
    static func remapped(_ raw: [String: Any], own: [String: String], refs: [String: String], keepField: String? = nil) -> [String: Any]? {
        guard !own.isEmpty || !refs.isEmpty else { return nil }
        var result = raw
        var changed = false
        if let value = raw[SyncQueue.recordIdField] as? String, let serverId = own[value] {
            result[SyncQueue.recordIdField] = serverId
            changed = true
        }
        if let value = raw[SyncQueue.parentRefField] as? String, let serverId = refs[value] {
            result[SyncQueue.parentRefField] = serverId
            changed = true
        }
        if var changes = raw[SyncQueue.changesField] as? [String: Any] {
            for (field, value) in changes where field != keepField {
                if let string = value as? String, let serverId = refs[string] {
                    changes[field] = serverId
                    changed = true
                }
            }
            result[SyncQueue.changesField] = changes
        }
        return changed ? result : nil
    }
}
