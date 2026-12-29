//
//  CompositeRequestHelper.swift
//  MobileSync
//
//  Created by Wolfgang Mathurin on 5/23/22.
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

public typealias OnSendCompleteCallback =  ([String: RecordResponse]) -> ()
public typealias OnFailCallback = (Error) -> ()

/// A composite request whose body sets `collateSubrequests` to `false`. It has no stored property: an instance of the core class
/// is turned into one (see `CompositeRequestHelper.compositeRequest`).
final class NonCollatingCompositeRequest: CompositeRequest {
    override func prepare(forSend user: UserAccount) -> URLRequest? {
        guard let prepared = super.prepare(forSend: user) else { return nil }
        guard var body = value(forKey: "requestBodyAsDictionary") as? [String: Any],
              let urlRequest = value(forKey: "request") as? NSMutableURLRequest else { return prepared }
        body["collateSubrequests"] = false
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return prepared }
        setValue(body, forKey: "requestBodyAsDictionary")
        urlRequest.httpBodyStream = InputStream(data: data)
        urlRequest.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        return urlRequest as URLRequest
    }
}

/// A sub-response of a composite request as the server sent it: status and body are kept as they are.
struct CompositeSubResult {
    let referenceId: String
    let httpStatusCode: Int
    /// Parsed body: a dictionary, an array (errors), or nil (no content)
    let body: Any?

    var isSuccess: Bool { return (200..<300).contains(httpStatusCode) }

    /// The error of a failed sub-response, shaped like the error of a single failed request (same domain, HTTP status as
    /// code, parsed body as `userInfo`), so that it goes through the same classification.
    var asError: NSError {
        var info: [String: Any] = [:]
        if let dict = body as? [String: Any] {
            info = dict
        } else if let body = body, !(body is NSNull) {
            info = ["error": body]
        }
        return NSError(domain: SFRestErrorDomain, code: httpStatusCode, userInfo: info)
    }
}

@objc(SFCompositeRequestHelper)
public class CompositeRequestHelper:NSObject {
    /// Domain of the error of a composite answer that cannot be read (a transport-class failure)
    static let malformedAnswerDomain = "com.salesforce.mobilesync.composite.malformedAnswer"

    /// The composite request of the sub-requests, with `collateSubrequests` set to `false` in its body. The Composite API may run
    /// the sub-requests of a request that collates in any order or in parallel, and the order of a batch of queue entries
    /// relies on the order listed, so the body states it explicitly instead of relying on the default of the API version.
    static func compositeRequest(allOrNone: Bool, restRequests: [RestRequest], refIds: [String]) -> RestRequest {
        let request = RestClient.shared.compositeRequest(restRequests, refIds: refIds, allOrNone: allOrNone, apiVersion: nil)
        // The core request builds its body when it is prepared, and has no setting for this key: the same instance is given a
        // subclass without state that adds it, which is a layout-compatible change of class.
        object_setClass(request, NonCollatingCompositeRequest.self)
        return request
    }

    /// Sends REST requests (any method) as one composite request and keeps each sub-response as it came (status and body).
    /// Exactly one of the two callbacks is called, once: `onFail` for a failure of the request (transport error, non-2xx) and
    /// for an answer that is not the expected envelope.
    static func sendAsCompositeRequest(allOrNone: Bool, restRequests: [RestRequest], refIds: [String], onComplete: @escaping ([String: CompositeSubResult]) -> Void, onFail: @escaping (NSError) -> Void) {
        let request = compositeRequest(allOrNone: allOrNone, restRequests: restRequests, refIds: refIds)
        NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { _, error, _ in
            onFail((error ?? NSError(domain: malformedAnswerDomain, code: 0, userInfo: [NSLocalizedDescriptionKey: "The composite request failed"])) as NSError)
        } successBlock: { response, _ in
            guard let subResults = parseSubResults(response) else {
                return onFail(NSError(domain: malformedAnswerDomain, code: 0, userInfo: [NSLocalizedDescriptionKey: "The composite answer is not the expected JSON"]))
            }
            onComplete(subResults)
        }
    }

    /// The sub-responses by reference id, or nil if `response` is not a composite envelope.
    static func parseSubResults(_ response: Any?) -> [String: CompositeSubResult]? {
        guard let envelope = response as? [String: Any], let entries = envelope["compositeResponse"] as? [[String: Any]] else { return nil }
        var results = [String: CompositeSubResult]()
        for entry in entries {
            guard let refId = entry["referenceId"] as? String, let status = (entry["httpStatusCode"] as? NSNumber)?.intValue else { return nil }
            results[refId] = CompositeSubResult(referenceId: refId, httpStatusCode: status, body: entry["body"])
        }
        return results
    }

    // Send record requests using a composite batch request
    @objc
    public static func sendAsCompositeBatchRequest(_ syncManager: SyncManager, allOrNone: Bool, recordRequests: [RecordRequest], onComplete: @escaping OnSendCompleteCallback, onFail: @escaping OnFailCallback) {
        
        let request = RestClient.shared.compositeRequest(recordRequests.map { $0.asRestRequest()! },
                                                         refIds: recordRequests.map { $0.referenceId! },
                                                         allOrNone: allOrNone,
                                                         apiVersion: nil)
  
        NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { response, error, urlResponse in
            onFail(error ?? NSError(domain: malformedAnswerDomain, code: 0, userInfo: [NSLocalizedDescriptionKey: "The composite request failed"]))
        } successBlock: { response, urlResponse in
            if let response  = response as? [String:Any], response["compositeResponse"] is [Any] {
                var refIdToRecordResponse = [String:RecordResponse]()
                let compositeResponse = CompositeResponse(response)
                compositeResponse.subResponses.forEach {
                    refIdToRecordResponse[$0.referenceId] = RecordResponse.fromCompositeSubResponse(compositeSubResponse:$0)
                }
                onComplete(refIdToRecordResponse)
            } else {
                onFail(NSError(domain: malformedAnswerDomain, code: 0, userInfo: [NSLocalizedDescriptionKey: "The composite answer is not the expected JSON"]))
            }
        }
    }
        
    // Send record requests using sobject collection requests
    @objc
    public static func sendAsCollectionRequests(_ syncManager: SyncManager, allOrNone: Bool, recordRequests: [RecordRequest], onComplete: @escaping OnSendCompleteCallback, onFail: @escaping OnFailCallback)  {
        

        let group = DispatchGroup()
        var refIdToRecordResponse = Dictionary<String, RecordResponse>()
        for requestType in RequestType.allCases {
            let refIds = RecordRequest.getRefIds(recordRequests: recordRequests, requestType: requestType)
            if (!refIds.isEmpty) {
                let request = RecordRequest.getCollectionRequest(recordRequests: recordRequests, requestType: requestType, allOrNone: allOrNone)!
                group.enter()
                NetworkUtils.sendRequest(withMobileSyncUserAgent: request) { response, error, urlResponse in
                    onFail(error!)
                } successBlock: { response, urlResponse in
                    if let response  = response as? [[String:Any]] {
                        let collectionResponse = CollectionResponse(response)
                        for (i, subResponse) in collectionResponse.subResponses.enumerated() {
                            let refId = refIds[i]
                            refIdToRecordResponse[refId] = RecordResponse.fromCollectionSubResponse(collectionSubResponse:subResponse)
                        }
                        group.leave()
                    }
                }
            }
        }
        
        group.notify(queue: DispatchQueue.global()) {
            onComplete(refIdToRecordResponse)
        }
    }
    
    // Return ref id to server id map if successful
    @objc
    public static func parseIdsFromResponses(_ refIdToRecordResponse:Dictionary<String, RecordResponse>) -> [String: String] {
        return refIdToRecordResponse
            .filter { _, response in response.objectId != nil }
            .mapValues { $0.objectId! }
    }
    
    // Update id field with server id
    @objc
    public static func updateReferences(_ record: [String:Any], fieldWithRefId:String, refIdToServerId:[String: String]) -> [String:Any] {
        var updatedRecord = record // copy
        
        if let refId = record[fieldWithRefId] as? String, let serverId = refIdToServerId[refId] {
            updatedRecord[fieldWithRefId] = serverId
        }

        return updatedRecord
    }
}

//
// Response object abstracting away differences between /composite/batch and /commposite/sobject sub-responses
//
@objc(SFSDKRecordResponse)
public class RecordResponse: NSObject {
    @objc public let success: Bool
    @objc let objectId: String?
    @objc public let recordDoesNotExist: Bool
    @objc public let relatedRecordDoesNotExist: Bool
    @objc public let errorJson: [String:Any]?
    @objc let json: Any
    
    private init(success:Bool, objectId:String?, recordDoesNotExist:Bool, relatedRecordDoesNotExist:Bool, errorJson: [String:Any]?, json:Any) {
        self.success = success
        self.objectId = objectId
        self.recordDoesNotExist = recordDoesNotExist
        self.relatedRecordDoesNotExist = relatedRecordDoesNotExist
        self.errorJson = errorJson
        self.json = json
    }
    
    func description() ->  String {
        return SFJsonUtils.jsonRepresentation(json)
    }
    
    static func fromCompositeSubResponse(compositeSubResponse: CompositeSubResponse) -> RecordResponse {
        let success = RestClient.isStatusCodeSuccess(UInt(compositeSubResponse.httpStatusCode))
        var objectId:String? = nil
        var recordDoesNotExist = false
        var relatedRecordDoesNotExist = false
        var errorJson:[String:Any]? = nil
        
        if (success) {
            if let body = compositeSubResponse.body as? [String:Any] {
                objectId = body["id"] as? String
            }
        } else {
            recordDoesNotExist = RestClient.isStatusCodeNotFound(UInt(compositeSubResponse.httpStatusCode))
            if let bodyArray = compositeSubResponse.body as? [[String:Any]] {
                errorJson = bodyArray[0]
                let firstError = errorJson?["errorCode"] as? String
                relatedRecordDoesNotExist = firstError == "ENTITY_IS_DELETED"
            }
        }
        
        return RecordResponse(success:success, objectId: objectId, recordDoesNotExist: recordDoesNotExist, relatedRecordDoesNotExist: relatedRecordDoesNotExist, errorJson: errorJson, json: compositeSubResponse.dict)
        
    }
    
    static func fromCollectionSubResponse(collectionSubResponse: CollectionSubResponse) -> RecordResponse {
        let success = collectionSubResponse.success
        let objectId = collectionSubResponse.objectId
        var recordDoesNotExist = false
        var relatedRecordDoesNotExist = false
        var errorJson:[String:Any]? = nil

        if (!success && !collectionSubResponse.errors.isEmpty) {
            errorJson = collectionSubResponse.errors[0].json
            let error = collectionSubResponse.errors[0].statusCode
            recordDoesNotExist = error == "INVALID_CROSS_REFERENCE_KEY" || error == "ENTITY_IS_DELETED"
            relatedRecordDoesNotExist = error == "ENTITY_IS_DELETED" // XXX ambiguous
        }
        
        return RecordResponse(success:success, objectId: objectId, recordDoesNotExist: recordDoesNotExist, relatedRecordDoesNotExist: relatedRecordDoesNotExist, errorJson: errorJson, json: collectionSubResponse.json)
    }
}

//
// Types of request
//
@objc
enum RequestType: Int, CaseIterable {
   case CREATE, UPDATE, UPSERT, DELETE
}

//
// Request object abstracting away differences between /composite/batch and /commposite/sobject sub-requests
//
@objc(SFSDKRecordRequest)
public class RecordRequest: NSObject {
    @objc public var referenceId: String?
    @objc let requestType: RequestType
    @objc let objectType: String
    @objc let fields: [String:Any]?
    @objc let objectId: String?
    @objc let externalId: String?
    @objc let externalIdFieldName: String?
    
    private init(requestType:RequestType, objectType:String, fields:[String:Any]?, objectId: String?, externalId: String?, externalIdFieldName: String?) {
        self.requestType = requestType
        self.objectType = objectType
        self.fields = fields
        self.objectId = objectId
        self.externalId = externalId
        self.externalIdFieldName = externalIdFieldName
    }
    
    func asRestRequest() -> RestRequest? {
        // If object type is missing, we don't want to send request to parent path otherwise error will be
        // hard to understand
        let objectType = self.objectType == "" ? "null" : self.objectType
        
        switch (requestType) {
        case .CREATE:
            return RestClient.shared.requestForCreate(withObjectType: objectType, fields: fields, apiVersion: nil)
        case .UPDATE:
            return RestClient.shared.requestForUpdate(withObjectType: objectType, objectId: objectId!, fields: fields, apiVersion: nil)
        case .UPSERT:
            return RestClient.shared.requestForUpsert(withObjectType: objectType, externalIdField: externalIdFieldName!, externalId: externalId, fields: fields!, apiVersion: nil)
        case .DELETE:
            return RestClient.shared.requestForDelete(withObjectType: objectType, objectId: objectId!, apiVersion: nil)
        }
    }
    
    func  asDictForCollectionRequest() -> [String:Any] {
        var record:[String:Any] = [:]
        record["attributes"] = ["type": objectType == "" ? "null" : objectType]
        if let fields = fields {
            for (fieldName, fieldValue) in fields {
                record[fieldName] = fieldValue
            }
        }
        
        if (requestType == .UPDATE) {
            record["Id"] = objectId
        }
        
        if (requestType == .UPSERT) {
            if let externalIdFieldName = externalIdFieldName {
                record[externalIdFieldName] = externalId
            }
        }
        
        return record
    }
    
    @objc
    public static func requestForCreate(objectType:String, fields:[String:Any]) -> RecordRequest {
        return RecordRequest(requestType:.CREATE, objectType: objectType, fields: fields, objectId: nil, externalId: nil, externalIdFieldName: nil)
    }

    @objc
    public static func requestForUpdate(objectType:String, objectId:String, fields:[String:Any]) -> RecordRequest {
        return RecordRequest(requestType:.UPDATE, objectType: objectType, fields: fields, objectId: objectId, externalId: nil, externalIdFieldName: nil)
    }

    @objc
    public static func requestForUpsert(objectType:String, externalIdFieldName:String, externalId:String, fields:[String:Any]) -> RecordRequest {
        return RecordRequest(requestType:.UPSERT, objectType: objectType, fields: fields, objectId: nil, externalId: externalId, externalIdFieldName: externalIdFieldName)
    }

    @objc
    public static func requestForDelete(objectType:String, objectId: String) -> RecordRequest {
        return RecordRequest(requestType:.DELETE, objectType: objectType, fields: nil, objectId: objectId, externalId: nil, externalIdFieldName: nil)
    }
    
    static func getRefIds(recordRequests:[RecordRequest], requestType:RequestType) -> [String] {
        return recordRequests
            .filter { $0.requestType == requestType }
            .map { $0.referenceId! }
    }

    static func getIds(recordRequests:[RecordRequest], requestType:RequestType) -> [String] {
        return recordRequests
            .filter { $0.requestType == requestType && $0.objectId != nil }
            .map { $0.objectId! }
    }

    static func getObjectTypes(recordRequests:[RecordRequest], requestType:RequestType) -> [String] {
        return recordRequests
            .filter { $0.requestType == requestType }
            .map { $0.objectType }
    }
    
    static func getExternalIdFieldName(recordRequests:[RecordRequest], requestType:RequestType) -> [String] {
        return recordRequests
            .filter { $0.requestType == requestType && $0.externalIdFieldName != nil }
            .map { $0.externalIdFieldName! }
    }
    
    static func getArrayForCollectionRequest(recordRequests:[RecordRequest], requestType:RequestType) -> [[String:Any]] {
        return recordRequests
            .filter { $0.requestType == requestType }
            .map { $0.asDictForCollectionRequest() }
    }
    
    static func getCollectionRequest(recordRequests:[RecordRequest], requestType:RequestType, allOrNone: Bool) -> RestRequest? {
        switch (requestType) {
        case .CREATE:
            return RestClient.shared.request(forCollectionCreate: allOrNone,
                                             records: getArrayForCollectionRequest(recordRequests: recordRequests, requestType: .CREATE),
                                             apiVersion: nil)
        case .UPDATE:
            return RestClient.shared.request(forCollectionUpdate: allOrNone,
                                             records: getArrayForCollectionRequest(recordRequests: recordRequests, requestType: .UPDATE),
                                             apiVersion: nil)
        case .UPSERT:
            let records = getArrayForCollectionRequest(recordRequests: recordRequests, requestType: .UPSERT)
            if (!records.isEmpty) {
                let objectTypes = getObjectTypes(recordRequests: recordRequests, requestType: .UPSERT)
                let externalIdFieldNames = getExternalIdFieldName(recordRequests: recordRequests, requestType: .UPSERT)
                
                if (objectTypes.isEmpty || externalIdFieldNames.isEmpty) {
                    MobileSyncLogger.default.e(CompositeRequestHelper.self, message:"Missing sobjectType or externalIdFieldName")
                    return nil
                }
                
                if (Set(objectTypes).count > 1) {
                    MobileSyncLogger.default.e(CompositeRequestHelper.self, message:"All records must have same sobjectType")
                    return nil
                }
                
                let objectType = objectTypes.first!
                let externalIdFieldName = externalIdFieldNames.first!
                
                return RestClient.shared.request(forCollectionUpsert: allOrNone, objectType: objectType, externalIdField: externalIdFieldName, records: records, apiVersion: nil)
            }
        case .DELETE:
            return RestClient.shared.request(forCollectionDelete: false,
                                             objectIds: getIds(recordRequests: recordRequests, requestType: .DELETE),
                                             apiVersion: nil)
        }
        
        return nil
    }
}
