//
//  BriefcaseSyncDownTarget.swift
//  MobileSync
//
//  Created by Brianna Birman on 4/6/22.
//  Copyright (c) 2022-present, salesforce.com, inc. All rights reserved.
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
import Combine

struct TypedId: Hashable {
    let id: String
    let objectInfo: BriefcaseObjectInfo
}

struct TypedIds {
    var ids: [TypedId]
    var objectTypeToIds: [BriefcaseObjectInfo: [String]] {
        return Dictionary(grouping: ids) { $0.objectInfo }
            .mapValues { $0.map { $0.id } }
        
    }
    func sliceCount(sliceSize: Int) -> Int {
        return Int((Double(ids.count) / Double(sliceSize)).rounded(.up))
    }
    
    func slice(sliceIndex: Int, sliceSize: Int) -> TypedIds {
        let minimumIndex = sliceIndex*sliceSize
        let maxIndex = min(minimumIndex + sliceSize, ids.count)
        return TypedIds(Array(ids[minimumIndex..<maxIndex]))
    }

    init(_ ids: [TypedId]) {
        self.ids = ids
    }
}

enum BriefcaseSyncDownError: Error {
    case unknownResponse
}

@objc(SFBriefcaseSyncDownTarget)
public class BriefcaseSyncDownTarget: SyncDownTarget {
    private static let briefcaseFeatureMarker = "BC"
    private static let countIdsPerRetrieve = "countIdsPerRetrieve"
    private static let infos = "infos"
    private static let maxCountIdsPerRetrieve = SalesforceSDKCore.SFRestCollectionRetrieveMaxSize
    
    @objc let countIdsPerRetrieve: Int
    @objc private(set) var infosMap: [String: BriefcaseObjectInfo] = [:]
    private var relayToken: String? = nil
    private var maxTimeStamp: Int64 = 0
    private var countDiscoveredIds = 0
    private var fetchedTypedIds: TypedIds?
    private var sliceIndex = 0
    private var cancellableSet: Set<AnyCancellable> = []
    // Internal seams so tests can provide canned responses
    // (the sync manager re-creates targets from their dict, hence the static default)
    static var defaultRestClientProvider: () -> RestClient = { RestClient.shared }
    var restClientProvider: () -> RestClient = BriefcaseSyncDownTarget.defaultRestClientProvider

    override required public convenience init(dict: [AnyHashable : Any]) {
        var infos: [BriefcaseObjectInfo] = []
        if let encodedInfos = dict[BriefcaseSyncDownTarget.infos] {
            do {
                let json = try JSONSerialization.data(withJSONObject: encodedInfos)
                infos.append(contentsOf: try JSONDecoder().decode([BriefcaseObjectInfo].self, from: json))
            } catch {
                SalesforceLogger.log(BriefcaseSyncDownTarget.self, level: .error, message: "Error decoding briefcase info: \(error)")
            }
        }
        self.init(infos: infos, countIdsPerRetrieve: dict[BriefcaseSyncDownTarget.countIdsPerRetrieve] as? Int)
    }
    
    @objc public convenience init(infos: [BriefcaseObjectInfo]) {
        self.init(infos: infos, countIdsPerRetrieve: nil)
    }
    
    init(infos: [BriefcaseObjectInfo], countIdsPerRetrieve: Int?) {
        for info in infos {
            infosMap[info.sobjectType] = info
        }
        if let countIdsPerRetrieve = countIdsPerRetrieve, countIdsPerRetrieve < BriefcaseSyncDownTarget.maxCountIdsPerRetrieve {
            self.countIdsPerRetrieve = countIdsPerRetrieve
        } else {
            self.countIdsPerRetrieve = BriefcaseSyncDownTarget.maxCountIdsPerRetrieve
        }
        super.init()
        self.queryType = QueryType.briefcase
        SFSDKAppFeatureMarkers.registerAppFeature(BriefcaseSyncDownTarget.briefcaseFeatureMarker)
    }
    
    override public class func new(fromDict dict: [AnyHashable : Any]) -> Self? {
        return self.init(dict: dict)
    }
    
    override public func asDict() -> NSMutableDictionary {
        let dict = super.asDict()
        do {
            let data = try JSONEncoder().encode(Array(infosMap.values))
            let json = try JSONSerialization.jsonObject(with: data, options: [])
            dict[BriefcaseSyncDownTarget.infos] = json
        } catch {
            SalesforceLogger.log(BriefcaseSyncDownTarget.self, level: .error, message: "Error encoding briefcase info: \(error)")
        }
        dict[BriefcaseSyncDownTarget.countIdsPerRetrieve] = countIdsPerRetrieve
        return dict
    }

    override public func startFetch(syncManager: SyncManager, maxTimeStamp: Int64, onFail errorBlock: @escaping SyncDownErrorBlock, onComplete completeBlock: @escaping SyncDownCompletionBlock) {
        self.maxTimeStamp = maxTimeStamp
        relayToken = nil
        fetchedTypedIds = nil
        sliceIndex = 0
        countDiscoveredIds = 0
        totalSize = 0
        getIdsFromBriefcasesAndFetchFromServer(syncManager: syncManager, relayToken: relayToken, onFail: errorBlock, onComplete: completeBlock)
    }
    
    override public func continueFetch(syncManager: SyncManager, onFail errorBlock: @escaping SyncDownErrorBlock, onComplete completeBlock: SyncDownCompletionBlock? = nil) {
        if fetchedTypedIds != nil {
            fetchRecordsFromServer(errorBlock: errorBlock, completeBlock: completeBlock)
        } else if let relayToken = relayToken {
            getIdsFromBriefcasesAndFetchFromServer(syncManager: syncManager, relayToken: relayToken, onFail: errorBlock, onComplete: completeBlock)
        } else {
            completeBlock?(nil)
        }
    }
    
    // The in-transaction variant is not overridden: it reads the dirty records of the soup being saved only, so that a clean
    // record of a soup is not skipped because a dirty record of another soup has the same key.

    /// The ids that `getIdsToSkip` returns when it is not overridden further (the union across the soups). A subclass that
    /// overrides `getIdsToSkip` replaces this default (it can relax it): its answer is the whole policy and is used as it is.
    @objc(briefcaseDefaultIdsToSkip:)
    func briefcaseDefaultIdsToSkip(_ syncManager: SyncManager) -> NSOrderedSet {
        let ids = infosMap.values.flatMap { info in
            return super.getIdsToSkip(syncManager, soupName: info.soupName)
        }
        return NSOrderedSet(array: ids)
    }

    override public func getIdsToSkip(_ syncManager: SyncManager, soupName: String) -> NSOrderedSet {
        let ids = infosMap.values.flatMap { info in
            return super.getIdsToSkip(syncManager, soupName: info.soupName)
        }
        return NSOrderedSet(array: ids)
    }
    
    private func getIdsFromBriefcasesAndFetchFromServer(syncManager: SyncManager, relayToken: String?, onFail errorBlock: @escaping SyncDownErrorBlock, onComplete completeBlock: SyncDownCompletionBlock?) {
        idsFromBriefcases(syncManager: syncManager, maxTimeStamp: maxTimeStamp as NSNumber, relayToken: relayToken)
            .sink { result in
                if case .failure(let error) = result {
                   errorBlock(error)
                }
            } receiveValue: { [weak self] (typedIds, relayToken) in
                guard let self = self else { return }
                // Saving the relay token (nil on the last page) so that continueFetch gets the next page
                self.relayToken = relayToken
                self.fetchedTypedIds = typedIds
                // The server doesn't tell us the total number of records (stats are always returning 1000) so
                // totalSize is the number of ids discovered so far. While there is a next page (relay token),
                // we add one so that the sync task doesn't consider the sync done (count fetched == totalSize)
                // before we have returned nil from continueFetch. SFSyncDownTask picks up the updated totalSize
                // after each fetch.
                self.countDiscoveredIds += typedIds.ids.count
                self.totalSize = UInt(self.countDiscoveredIds + (relayToken != nil ? 1 : 0))
                self.fetchRecordsFromServer(errorBlock: errorBlock, completeBlock: completeBlock)
            }
            .store(in: &cancellableSet)
    }
    
    private func requestForRecordIds(_ ids: [String], objectInfo: BriefcaseObjectInfo) -> RestRequest {
        var fieldList = Set(objectInfo.fieldlist)
        fieldList.insert(objectInfo.idFieldName)
        fieldList.insert(objectInfo.modificationDateFieldName)
        
        return restClientProvider().request(forCollectionRetrieve: objectInfo.sobjectType, objectIds: ids, fieldList: Array(fieldList), apiVersion: nil)
    }

    private func fetchRecordsFromServer(errorBlock: @escaping SyncDownErrorBlock, completeBlock: SyncDownCompletionBlock?) {
        guard let typedIdBatch = fetchedTypedIds?.slice(sliceIndex: sliceIndex, sliceSize: countIdsPerRetrieve) else {
            SalesforceLogger.log(BriefcaseSyncDownTarget.self, level: .error, message: "Fetch records called but there are no record IDs to fetch")
            completeBlock?(nil)
            return
        }
        
        let group = DispatchGroup()
        let lock = NSLock()
        var allRecords: [Any] = []
        var firstError: Error?
        let recordFailure = { (error: Error) in
            lock.lock()
            defer { lock.unlock() }
            if firstError == nil {
                firstError = error
            }
        }
        typedIdBatch.objectTypeToIds.forEach { (objectType, recordIds) in
            let request = requestForRecordIds(recordIds, objectInfo: objectType)
            group.enter()
            request.setHeaderValue(RestClient.userAgentString("MobileSync"), forHeaderName: "User-Agent")
            restClientProvider().send(request) { response, error, urlResponse in
                recordFailure(error ?? BriefcaseSyncDownError.unknownResponse)
                group.leave()
            } successBlock: { response, urlResponse in
                if let records = response as? [[String: Any]] {
                    lock.lock()
                    allRecords.append(contentsOf: records)
                    lock.unlock()
                } else {
                    recordFailure(BriefcaseSyncDownError.unknownResponse)
                }
                group.leave()
            }
        }
        
        group.notify(queue: DispatchQueue.global()) { [weak self] in
            guard let self = self else { return }
            if let error = firstError {
                errorBlock(error)
                return
            }
            self.sliceIndex += 1
            if let fetchedTypedIds = self.fetchedTypedIds, self.sliceIndex >= fetchedTypedIds.sliceCount(sliceSize: self.countIdsPerRetrieve) {
                self.fetchedTypedIds = nil
                self.sliceIndex = 0
            }
            completeBlock?(allRecords)
        }
    }

    func allIdsFromBriefcases(syncManager: SyncManager, completion: @escaping (Result<(TypedIds), Error>) -> Void) {
        let briefcasePagePublisher = CurrentValueSubject<(NSNumber?, String?), Error>((NSNumber(value: maxTimeStamp), nil))
        briefcasePagePublisher
            .flatMap {
                return self.idsFromBriefcases(syncManager: syncManager, maxTimeStamp: nil, relayToken: $0.1)
                    .handleEvents(receiveOutput: { (ids: TypedIds?, relayToken: String?) in
                        if let relayToken = relayToken {
                            briefcasePagePublisher.send((nil, relayToken))
                        } else {
                            briefcasePagePublisher.send(completion: .finished)
                        }
                    })
            }.reduce(TypedIds([]), { allTypedIds, response in
                return (TypedIds(response.0.ids + allTypedIds.ids))
            })
            .sink(receiveCompletion: { result in
                if case .failure(let error) = result {
                    completion(.failure(error))
                }
            }, receiveValue: { typedIds in
                completion(.success(typedIds))
            })
            .store(in: &cancellableSet)
    }
    
    private func idsFromBriefcases(syncManager: SyncManager, maxTimeStamp: NSNumber?, relayToken: String?) -> AnyPublisher<(TypedIds, String?), Error> {
        let restClient = restClientProvider()
        let request = restClient.request(forPrimingRecords: relayToken, changedAfterTimestamp: maxTimeStamp, apiVersion: nil)
        // Setting the MobileSync user agent because this publisher isn't using SFMobileSyncNetworkUtils
        request.setHeaderValue(RestClient.userAgentString("MobileSync"), forHeaderName: "User-Agent")
        return restClient.publisher(for: request).tryMap { response -> (TypedIds, String?) in
            guard let response = try response.asJson() as? [AnyHashable: Any] else {
                throw BriefcaseSyncDownError.unknownResponse
            }
            let primingResponse = PrimingRecordsResponse(response)
            let typedIdArray = self.infosMap.values.flatMap { (objectInfo: BriefcaseObjectInfo) -> [TypedId] in
                guard let recordLists = primingResponse.primingRecords[objectInfo.sobjectType]?.values else { return [] }
                return recordLists.flatMap { records in
                    return records.map { TypedId(id: $0.objectId, objectInfo: objectInfo) }
                }
            }

            let typedIds = TypedIds(typedIdArray)
            return (typedIds, primingResponse.relayToken)
        }
        .eraseToAnyPublisher()
     }

    override public func cleanGhosts(syncManager: SyncManager, soupName: String, syncId: NSNumber, onFail errorBlock: @escaping SyncDownErrorBlock, onComplete completeBlock: @escaping SyncDownCompletionBlock) {
        
        allIdsFromBriefcases(syncManager: syncManager) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let typedIds):
                do {
                    let ghosts = try self.cleanGhosts(typedIds: typedIds, syncManager: syncManager, syncId: syncId)
                    completeBlock(ghosts)
                } catch {
                    errorBlock(error)
                }
            case .failure(let error):
                errorBlock(error)
            }
        }
    }
    
    private func cleanGhosts(typedIds: TypedIds, syncManager: SyncManager, syncId: NSNumber) throws -> [Any]  {
        // Cleaning up ghosts one object type at a time
        return try typedIds.objectTypeToIds.flatMap { (objectInfo, records) -> [String] in
            let predicate = buildSyncIdPredicateIfIndexed(syncManager: syncManager, soupName: objectInfo.soupName, syncId: syncId)
            let localIds = try nonDirtyRecordsIds(syncManager: syncManager, soupName: objectInfo.soupName, idField: objectInfo.idFieldName, additionalPredicate: predicate).mutableCopy() as? NSMutableOrderedSet
            localIds?.removeObjects(in: records)
            if let ghosts = localIds?.array as? [String], !ghosts.isEmpty {
                try deleteRecordsFromLocalStore(syncManager: syncManager, soupName: objectInfo.soupName, ids: ghosts, idField: objectInfo.idFieldName)
                return ghosts
            }
            return []
        }
    }

    // Overriding because records could be in different soups (the merge mode of the sync down is applied by the super implementation)
    override public func cleanAndSaveRecordsToLocalStore(syncManager: SyncManager, soupName: String, records: [Any], syncId: NSNumber) {
        guard let records = records as? [[String: Any]] else { return }
        
        // One group per soup and key (the object types of a soup can have different keys), all saved in one transaction
        struct GroupKey: Hashable { let soupName: String; let idFieldName: String }
        let grouped = Dictionary(grouping: records) { record -> GroupKey? in
            return briefcaseInfo(for: record).map { GroupKey(soupName: $0.soupName, idFieldName: $0.idFieldName) }
        }
        let groups: [[String: Any]] = grouped.compactMap { (key, groupRecords) in
            guard let key = key else { return nil }
            return ["soupName": key.soupName, "idFieldName": key.idFieldName, "records": groupRecords]
        }
        let args: [String: Any] = ["syncManager": syncManager, "syncId": syncId, "groups": groups]
        perform(NSSelectorFromString("briefcaseCleanAndSaveGroups:"), with: args)
    }
    
    func briefcaseInfo(for record: [String: Any]) -> BriefcaseObjectInfo? {
        if let attributes = record["attributes"] as? [String: Any],
           let objectType = attributes["type"] as? String {
            return infosMap[objectType]
        }
        return nil
    }
}
