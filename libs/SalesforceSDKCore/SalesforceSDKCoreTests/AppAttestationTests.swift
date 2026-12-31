//
//  AppAttestationTests.swift
//  SalesforceSDKCore
//
//  Created by Brianna Birman on 4/17/26.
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
import DeviceCheck
import CryptoKit
import WebKit
import AuthenticationServices
@testable import SalesforceSDKCommon
@testable import SalesforceSDKCore

class AppAttestationTests: XCTestCase {

    private var originalAppAttestationEnabled = false

    override func setUp() {
        super.setUp()
        originalAppAttestationEnabled = UserAccountManager.shared.appAttestationEnabled
        _ = KeychainHelper.remove(service: AppAttestation.appAttestKeyName, account: nil)
    }

    override func tearDown() {
        UserAccountManager.shared.appAttestationEnabled = originalAppAttestationEnabled
        _ = KeychainHelper.remove(service: AppAttestation.appAttestKeyName, account: nil)
        super.tearDown()
    }

    // MARK: - AttestationObject Tests

    func test_givenValidAttestationData_whenEncodingAttestationObject_thenReturnsBase64EncodedJSON() throws {
        let attestationId = "testId"
        let attestationData = "testData".data(using: .utf8)!.base64EncodedString()

        let attestationObject = AppAttestation.AttestationObject(
            attestationId: attestationId,
            attestationData: attestationData
        )

        let jsonData = try JSONEncoder().encode(attestationObject)
        let base64String = jsonData.base64EncodedString()

        XCTAssertFalse(base64String.isEmpty, "Base64 encoded string should not be empty")

        // Verify we can decode it back
        let decodedData = try XCTUnwrap(Data(base64Encoded: base64String))
        let decodedObject = try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: decodedData)

        XCTAssertEqual(decodedObject.attestationId, attestationId)
        XCTAssertEqual(decodedObject.attestationData, attestationData)
    }

    // MARK: - Challenge Hash Tests

    func test_givenChallengeString_whenGeneratingHash_thenReturnsSHA256Hash() throws {
        let challenge = "testChallenge"
        let challengeData = try XCTUnwrap(challenge.data(using: .utf8))
        let hash = Data(SHA256.hash(data: challengeData))

        // SHA256 always produces 32 bytes
        XCTAssertEqual(hash.count, 32, "SHA256 hash should be 32 bytes")
    }


    // MARK: - Error Handling Tests

    func test_givenEmptyChallenge_whenGeneratingHash_thenReturnsValidHash() throws {
        let challenge = ""
        let challengeData = try XCTUnwrap(challenge.data(using: .utf8))
        let hash = Data(SHA256.hash(data: challengeData))

        XCTAssertEqual(hash.count, 32, "SHA256 hash should still be 32 bytes for empty input")
    }

    // MARK: - URL Encoding Tests

    func test_givenAttestationObjectWithSpecialCharacters_whenURLEncoding_thenProperlyEncoded() {
        let attestationObject = "test+string/with=special&chars"
        let encoded = attestationObject.sfsdk_stringByURLEncoding()

        XCTAssertNotEqual(attestationObject, encoded, "Encoded string should differ from original")
        XCTAssertTrue(encoded.contains("%"), "Encoded string should contain percent encoding")
    }

    func test_givenBase64EncodedData_whenURLEncoding_thenProperlyHandlesPaddingAndSpecialChars() {
        let testData = "test data".data(using: .utf8)!
        let base64String = testData.base64EncodedString()
        let encoded = base64String.sfsdk_stringByURLEncoding()

        // Base64 can contain +, /, = which should be encoded
        XCTAssertFalse(encoded.contains("+") || encoded.contains("/") || encoded.contains("="),
                       "Encoded string should not contain unencoded special characters")
    }

    // MARK: - JSON Encoding/Decoding Tests

    func test_givenAttestationObject_whenEncodingAndDecoding_thenPreservesData() throws {
        let original = AppAttestation.AttestationObject(
            attestationId: "testId123",
            attestationData: "dGVzdERhdGE="
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: encoded)

        XCTAssertEqual(original.attestationId, decoded.attestationId)
        XCTAssertEqual(original.attestationData, decoded.attestationData)
    }

    func test_givenMalformedJSON_whenDecodingAttestationObject_thenThrowsError() {
        let malformedJSON = "{\"attestationId\":\"test\"}".data(using: .utf8)!

        XCTAssertThrowsError(
            try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: malformedJSON),
            "Decoding incomplete JSON should throw error"
        ) { error in
            XCTAssertTrue(error is DecodingError, "Should be a DecodingError")
        }
    }

    // MARK: - Integration-Style Tests (Note: These require mocking DCAppAttestService)

    func test_givenValidInputs_whenCreatingAttestationObjectComponents_thenComponentsAreValid() throws {
        // This tests the data transformation logic without actual attestation
        let attestationId = "testId"
        let mockAttestationData = Data([0x01, 0x02, 0x03, 0x04])
        let base64Attestation = mockAttestationData.base64EncodedString()

        let attestationObject = AppAttestation.AttestationObject(
            attestationId: attestationId,
            attestationData: base64Attestation
        )

        let jsonData = try JSONEncoder().encode(attestationObject)
        let base64EncodedObject = jsonData.base64EncodedString()

        // Verify the structure
        XCTAssertFalse(base64EncodedObject.isEmpty)

        // Verify it can be decoded
        let decodedData = try XCTUnwrap(Data(base64Encoded: base64EncodedObject))
        let decodedObject = try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: decodedData)

        XCTAssertEqual(decodedObject.attestationId, attestationId)
        XCTAssertEqual(decodedObject.attestationData, base64Attestation)
    }

    // MARK: - Edge Cases

    func test_givenVeryLongAttestationId_whenEncodingAttestationObject_thenSucceeds() throws {
        let longId = String(repeating: "a", count: 1000)
        let attestationData = "testData".data(using: .utf8)!.base64EncodedString()

        let attestationObject = AppAttestation.AttestationObject(
            attestationId: longId,
            attestationData: attestationData
        )

        XCTAssertNoThrow(try JSONEncoder().encode(attestationObject))
    }

    func test_givenVeryLargeAttestationData_whenEncodingAttestationObject_thenSucceeds() throws {
        let largeData = Data(repeating: 0xFF, count: 10000)
        let attestationData = largeData.base64EncodedString()

        let attestationObject = AppAttestation.AttestationObject(
            attestationId: "testId",
            attestationData: attestationData
        )

        XCTAssertNoThrow(try JSONEncoder().encode(attestationObject))
    }

    func test_givenUnicodeCharacters_whenEncodingAttestationId_thenSucceeds() throws {
        let unicodeId = "测试🎉αβγ"
        let attestationData = "testData".data(using: .utf8)!.base64EncodedString()

        let attestationObject = AppAttestation.AttestationObject(
            attestationId: unicodeId,
            attestationData: attestationData
        )

        let jsonData = try JSONEncoder().encode(attestationObject)
        let decoded = try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: jsonData)

        XCTAssertEqual(decoded.attestationId, unicodeId)
    }


    // MARK: - Constants Tests

    func test_appAttestKeyName_hasExpectedValue() {
        XCTAssertEqual(AppAttestation.appAttestKeyName, "com.salesforce.mobilesdk.attestation",
                      "App attest key name constant should match expected value")
    }

    // MARK: - Gating Logic Tests (shouldAttemptAttestation)

    func test_givenAllConditionsMet_whenCheckingShouldAttempt_thenReturnsTrue() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "mydomain.my.salesforce.com", consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertTrue(result, "Should return true when all conditions are met")
    }

    func test_givenAttestationDisabled_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = false
        let result = AppAttestation.shouldAttemptAttestation(for: "mydomain.my.salesforce.com", consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false when attestation is disabled")
    }

    func test_givenDeviceNotSupported_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "mydomain.my.salesforce.com", consumerKey: "consumerKey123", isDeviceSupported: false)
        XCTAssertFalse(result, "Should return false when device does not support App Attest")
    }

    func test_givenLoginSalesforceDomain_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "login.salesforce.com", consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false for login.salesforce.com (login pool)")
    }

    func test_givenTestSalesforceDomain_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "test.salesforce.com", consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false for test.salesforce.com (login pool)")
    }

    func test_givenWelcomeDiscoveryDomain_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "welcome.salesforce.com/discovery", consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false for welcome.salesforce.com/discovery (login pool)")
    }

    func test_givenNilDomain_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: nil, consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false when domain is nil")
    }

    func test_givenEmptyDomain_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "", consumerKey: "consumerKey123", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false when domain is empty")
    }

    func test_givenEmptyConsumerKey_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "mydomain.my.salesforce.com", consumerKey: "", isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false when consumer key is empty")
    }

    func test_givenNilConsumerKey_whenCheckingShouldAttempt_thenReturnsFalse() {
        UserAccountManager.shared.appAttestationEnabled = true
        let result = AppAttestation.shouldAttemptAttestation(for: "mydomain.my.salesforce.com", consumerKey: nil, isDeviceSupported: true)
        XCTAssertFalse(result, "Should return false when consumer key is nil")
    }

    /// Checks a stale-device identifier lookup leaves the accepted-key
    /// association available for explicit cleanup.
    func test_givenStaleAcceptedKey_whenIdentifierIsRead_thenPreservesAssociation() throws {
        let keychainServices = AppAttestationKeychainServices()
        let acceptedAppAttestKeyDetails = AppAttestation.AttestationKeychainItem(
            attestationId: "old-device", keyId: "synthetic-accepted-key"
        )
        try keychainServices.writeSalesforceAcceptedAppAttestKey(acceptedAppAttestKeyDetails)
        XCTAssertNil(try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier("current-device"))
        XCTAssertEqual(try keychainServices.readSalesforceAcceptedAppAttestKey?(), acceptedAppAttestKeyDetails)
    }

    // MARK: - existingKeyId Tests

    func test_givenNoKeychainData_whenCallingExistingKeyId_thenReturnsNil() throws {
        let result = try AppAttestation.existingKeyId(for: "device123")
        XCTAssertNil(result, "Should return nil when no keychain entry exists")
    }

    func test_givenMatchingAttestationId_whenCallingExistingKeyId_thenReturnsKeyId() throws {
        let attestationId = "device123"
        let keyId = "storedKey456"
        let item = AppAttestation.AttestationKeychainItem(attestationId: attestationId, keyId: keyId)
        let data = try JSONEncoder().encode(item)
        _ = KeychainHelper.write(service: AppAttestation.appAttestKeyName, data: data, account: nil)

        let result = try AppAttestation.existingKeyId(for: attestationId)
        XCTAssertEqual(result, keyId)
    }

    func test_givenMismatchedAttestationId_whenCallingExistingKeyId_thenReturnsNilAndRemovesEntry() throws {
        let item = AppAttestation.AttestationKeychainItem(attestationId: "oldDevice", keyId: "oldKey")
        let data = try JSONEncoder().encode(item)
        _ = KeychainHelper.write(service: AppAttestation.appAttestKeyName, data: data, account: nil)

        let result = try AppAttestation.existingKeyId(for: "newDevice")
        XCTAssertNil(result, "Should return nil when attestationId doesn't match")

        // Verify the stale entry was removed
        let readResult = KeychainHelper.read(service: AppAttestation.appAttestKeyName, account: nil)
        XCTAssertNil(readResult.data, "Stale keychain entry should have been removed")
    }

    /// Checks that the production Keychain reader returns nil for a missing
    /// accepted App Attest key association.
    func test_givenNoAcceptedKey_whenProductionKeychainReaderRuns_thenReturnsNil() throws {
        let services = AppAttestationKeychainServices()
        XCTAssertNil(try services.readSalesforceAcceptedAppAttestKeyIdentifier("new-device"))
    }

    /// Checks that a matching saved App Attest key association is retained.
    func test_givenMatchingAcceptedKey_whenProductionKeychainReaderRuns_thenReturnsKeyWithoutRemoval() throws {
        let services = AppAttestationKeychainServices()
        let item = AppAttestation.AttestationKeychainItem(
            attestationId: "current-device",
            keyId: "synthetic-accepted-key"
        )
        try services.writeSalesforceAcceptedAppAttestKey(item)

        XCTAssertEqual(
            try services.readSalesforceAcceptedAppAttestKeyIdentifier("current-device"),
            item.keyId
        )
        XCTAssertEqual(try services.readSalesforceAcceptedAppAttestKey?(), item)
    }

    /// Checks retired accepted-key identifiers are not selected, while their
    /// complete registration data remains available for replacement checks.
    func test_givenRetiredAcceptedKey_whenProductionReaderRuns_thenSkipsIdentifierAndPreservesRecord() throws {
        let appAttestationKeychainServices = AppAttestationKeychainServices()
        let retiredAppAttestKeyDetails = AppAttestation.AttestationKeychainItem(
            attestationId: "current-device", keyId: "retired-synthetic-key", unusable: true
        )
        try appAttestationKeychainServices.writeSalesforceAcceptedAppAttestKey(retiredAppAttestKeyDetails)
        XCTAssertNil(try appAttestationKeychainServices.readSalesforceAcceptedAppAttestKeyIdentifier("current-device"))
        XCTAssertEqual(try appAttestationKeychainServices.readSalesforceAcceptedAppAttestKey?(), retiredAppAttestKeyDetails)
    }

    /// Checks explicit removal deletes a stale-device accepted-key association
    /// and succeeds when that same association is already absent.
    func test_givenStaleAcceptedKey_whenExplicitRemovalRuns_thenRemovesAssociation() throws {
        let services = AppAttestationKeychainServices()
        let item = AppAttestation.AttestationKeychainItem(
            attestationId: "previous-device", keyId: "synthetic-accepted-key"
        )
        try services.writeSalesforceAcceptedAppAttestKey(item)
        try services.removeStaleSalesforceAcceptedAppAttestKeyAssociation(item, "current-device")
        try services.removeStaleSalesforceAcceptedAppAttestKeyAssociation(item, "current-device")
        let result = KeychainHelper.read(
            service: AppAttestation.appAttestKeyName,
            account: nil,
            cacheMode: .disabled
        )
        XCTAssertEqual(result.status, errSecItemNotFound)
    }

    /// Checks that failed removal leaves the saved association intact and
    /// cannot appear to be a successful empty Keychain read.
    func test_givenStaleAcceptedKey_whenProductionKeychainRemovalFails_thenThrowsAndRetainsAssociation() throws {
        let services = AppAttestationKeychainServices()
        let item = AppAttestation.AttestationKeychainItem(
            attestationId: "previous-device",
            keyId: "synthetic-accepted-key"
        )
        try services.writeSalesforceAcceptedAppAttestKey(item)

        // Replace only stale-association removal; the shared production
        // reader still reads and decodes the actual simulator Keychain item.
        var removalAttempts = 0
        XCTAssertThrowsError(
            try AppAttestationKeychainServices.removeStaleSalesforceAcceptedAppAttestKeyAssociation(
                item,
                for: "current-device",
                removingAssociation: {
                    removalAttempts += 1
                    return KeychainResult(
                        error: NSError(
                            domain: NSOSStatusErrorDomain,
                            code: Int(errSecInteractionNotAllowed)
                        ),
                        status: errSecInteractionNotAllowed
                    )
                }
            )
        ) {
            XCTAssertEqual(
                $0 as? InternalAppAttestationRecoveryError,
                .keychainAccessFailed(.removeAndVerifyStaleAcceptedAppAttestKeyAssociation, status: errSecInteractionNotAllowed)
            )
        }
        XCTAssertEqual(removalAttempts, 1)
        XCTAssertEqual(try services.readSalesforceAcceptedAppAttestKey?(), item)
    }

    /// Checks explicit stale-association removal preserves a current-device
    /// association and any association changed since the expected details.
    func test_givenCurrentOrChangedAcceptedKey_whenExplicitRemovalRuns_thenPreservesAssociation() throws {
        let services = AppAttestationKeychainServices()
        let expected = AppAttestation.AttestationKeychainItem(
            attestationId: "old-device", keyId: "old-key"
        )
        for stored in [
            AppAttestation.AttestationKeychainItem(attestationId: "current-device", keyId: "new-key"),
            AppAttestation.AttestationKeychainItem(attestationId: "old-device", keyId: "changed-key")
        ] {
            try services.writeSalesforceAcceptedAppAttestKey(stored)
            XCTAssertThrowsError(try services.removeStaleSalesforceAcceptedAppAttestKeyAssociation(expected, "current-device"))
            XCTAssertEqual(try services.readSalesforceAcceptedAppAttestKey?(), stored)
        }
        try services.writeSalesforceAcceptedAppAttestKey(expected)
        XCTAssertThrowsError(try services.removeStaleSalesforceAcceptedAppAttestKeyAssociation(expected, "old-device"))
        XCTAssertEqual(try services.readSalesforceAcceptedAppAttestKey?(), expected)
    }

    /// Checks a reported removal that leaves data present cannot appear to
    /// have removed the stale accepted-key association.
    func test_givenStaleAcceptedKey_whenRemovalIsNotSaved_thenVerificationFailsWithoutFurtherDeletion() throws {
        let services = AppAttestationKeychainServices()
        let expected = AppAttestation.AttestationKeychainItem(
            attestationId: "old-device", keyId: "old-key"
        )
        try services.writeSalesforceAcceptedAppAttestKey(expected)
        XCTAssertThrowsError(try AppAttestationKeychainServices.removeStaleSalesforceAcceptedAppAttestKeyAssociation(
            expected,
            for: "current-device",
            removingAssociation: { KeychainHelper.read(service: AppAttestation.appAttestKeyName, account: nil, cacheMode: .disabled) }
        ))
        XCTAssertEqual(try services.readSalesforceAcceptedAppAttestKey?(), expected)
    }

    func test_givenCorruptedKeychainData_whenCallingExistingKeyId_thenReturnsNil() throws {
        let corruptData = "not json".data(using: .utf8)!
        _ = KeychainHelper.write(service: AppAttestation.appAttestKeyName, data: corruptData, account: nil)

        let result = try AppAttestation.existingKeyId(for: "device123")
        XCTAssertNil(result, "Should return nil when keychain data can't be decoded")
    }

    func test_givenPartialJSON_whenCallingExistingKeyId_thenReturnsNil() throws {
        // Valid JSON but missing required keyId field
        let partialData = "{\"attestationId\":\"device123\"}".data(using: .utf8)!
        _ = KeychainHelper.write(service: AppAttestation.appAttestKeyName, data: partialData, account: nil)

        let result = try AppAttestation.existingKeyId(for: "device123")
        XCTAssertNil(result, "Should return nil when keychain data is missing required fields")
    }

}

// Exercises the production orchestration with synthetic service/storage
// boundaries.
final class AppAttestationCoordinatorTests: XCTestCase {
    private typealias AppAttestationRequestIdentifiers = AppAttestation.AppAttestationRequestIdentifiers

    private typealias PendingAppleAppAttestKeyRegistration = AppAttestation.PendingAppleAppAttestKeyRegistration

    private final class SimulatedAppAttestationServices {
        var registered: AppAttestation.AttestationKeychainItem?

        var pending: PendingAppleAppAttestKeyRegistration?

        var generatedAppleAppAttestKeys = 0

        var challenges = 0

        var challengeFailures = 0

        var challengeError: Error?

        var keyOperation: (() async throws -> String)?

        var appleAssertionError: Error?

        var acceptedKeyIdentifierWriteFailuresRemaining = 0

        var droppedPendingPhase: PendingAppleAppAttestKeyRegistration.SavedStep?

        var pendingTransform: ((PendingAppleAppAttestKeyRegistration?) -> PendingAppleAppAttestKeyRegistration?)?

        var appleAttestationInputs: [(String, Data)] = []

        var appleAssertionInputs: [(String, Data)] = []

        var salesforceAppAttestKeyRequests = 0

        /// Captures the identifiers, Apple key identifier and base64 Apple
        /// attestation object sent to Salesforce. This is intended for testing
        /// purposes only.
        var salesforceAppAttestKeyInputs: [(
            requestIdentifiers: AppAttestationRequestIdentifiers,
            appAttestKeyIdentifier: String,
            base64AppleAttestationObject: String
        )] = []

        /// Replaces the Salesforce key-registration response. This is intended
        /// for testing purposes only.
        var salesforceAppAttestKeyOperation:
            ((AppAttestationRequestIdentifiers, String, String) async throws -> Void)?

        var pendingKeyRegistrationWrites = 0

        var acceptedKeyIdentifierWrites = 0

        /// Number of reads of saved Salesforce acceptance details for an Apple
        /// App Attest key. This is intended for testing purposes only.
        var acceptedAppAttestKeyReads = 0

        /// Read number that fails while retrieving saved Salesforce acceptance
        /// details for an Apple App Attest key, or nil for no injected
        /// failure. This is intended for testing purposes only.
        var acceptedAppAttestKeyReadFailureAt: Int?

        /// Error for the selected accepted-key read, or every read when no
        /// read number is selected. This is intended for testing purposes
        /// only.
        var acceptedAppAttestKeyReadError: Error?

        /// Callback after an Apple assertion request starts. This is intended
        /// for testing purposes only.
        var afterAppleAssertion: (() -> Void)?

        /// Replaces the asynchronous Apple assertion response. This is
        /// intended for testing purposes only.
        var appleAssertionOperation: (() async throws -> Data)?

        /// Injects one failure after saving the initial Apple key-generation
        /// step. This is intended for testing purposes only.
        var failInitialPendingWriteAfterSaving = false

        var enabled = true

        var enabledSource: (() -> Bool)?

        var supported = true

        var deviceId = "synthetic-device"

        var unavailableCount = 0

        var salesforceAppAttestKeyRequestFails = false

        var acceptedKeyIdentifierWriteFails = false

        var acceptedKeyIdentifierWriteDropsData = false

        var pendingKeyRegistrationWriteFails = false

        /// Number of pending-registration reads to fail before reading saved
        /// data normally. This is intended for testing purposes only.
        var pendingKeyRegistrationReadFailuresRemaining = 0

        /// Fails the next pending-registration read after a failed write. This
        /// is intended for testing purposes only.
        var failPendingRegistrationReadAfterWriteFailure = false

        /// Saved step whose next two reads fail after its successful write.
        /// This is intended for testing purposes only.
        var pendingRegistrationReadFailuresAfterSavingStep:
            PendingAppleAppAttestKeyRegistration.SavedStep?

        /// Callback before reading saved progress registering an Apple App
        /// Attest key with Salesforce. This is intended for testing purposes
        /// only.
        var beforePendingKeyRegistrationRead: (() -> Void)?

        /// Makes removal of a stale accepted-key association fail. This is
        /// intended for testing purposes only.
        var staleAcceptedKeyRemovalFails = false

        var pendingKeyRegistrationRemovalFails = false

        var appleError: Error?

        var afterApple: (() -> Void)?

        var afterRegister: (() -> Void)?

        var appleOperation: (() async throws -> Data)?

        var isOriginalRequestValid = true

        var serviceCallAndKeychainWriteCounts: [Int] {
            [generatedAppleAppAttestKeys, challenges, appleAttestationInputs.count, salesforceAppAttestKeyRequests,
             appleAssertionInputs.count, pendingKeyRegistrationWrites, acceptedKeyIdentifierWrites]
        }

        func makeAppAttestationCoordinator() -> AppAttestationCoordinator {
            AppAttestationCoordinator(
                appleAppAttestServices: .init(
                    generateAppleAppAttestKey: {
                        self.generatedAppleAppAttestKeys += 1
                        if let operation = self.keyOperation { return try await operation() }
                        return "synthetic-key-\(self.generatedAppleAppAttestKeys)"
                    },
                    requestAppleAttestationObject: { key, hash in
                        self.appleAttestationInputs.append((key, hash))
                        self.afterApple?()
                        if let operation = self.appleOperation { return try await operation() }
                        if self.unavailableCount > 0 {
                            self.unavailableCount -= 1
                            throw DCError(.serverUnavailable)
                        }
                        if let error = self.appleError { throw error }
                        return Data([1, 2, 3])
                    },
                    generateAppleAssertion: { key, hash in
                        self.appleAssertionInputs.append((key, hash))
                        self.afterAppleAssertion?()
                        // This response override is intended for testing only.
                        if let operation = self.appleAssertionOperation {
                            return try await operation()
                        }
                        if let error = self.appleAssertionError { throw error }
                        return Data([4, 5, 6])
                    },
                    isAppleAppAttestSupported: { self.supported }
                ),
                apiServices: .init(
                    requestSalesforceChallenge: { _ in
                        self.challenges += 1
                        if let error = self.challengeError { throw error }
                        if self.challengeFailures > 0 {
                            self.challengeFailures -= 1
                            throw URLError(.timedOut)
                        }
                        return "synthetic-challenge-\(self.challenges)"
                    },
                    registerAppAttestKeyWithSalesforce: {
                        requestIdentifiers, appAttestKeyIdentifier, base64AppleAttestationObject in
                        self.salesforceAppAttestKeyRequests += 1
                        self.salesforceAppAttestKeyInputs.append((
                            requestIdentifiers,
                            appAttestKeyIdentifier,
                            base64AppleAttestationObject
                        ))
                        self.afterRegister?()
                        // This response override is intended for testing only.
                        if let operation = self.salesforceAppAttestKeyOperation {
                            return try await operation(
                                requestIdentifiers,
                                appAttestKeyIdentifier,
                                base64AppleAttestationObject
                            )
                        }
                        if self.salesforceAppAttestKeyRequestFails { throw Failure.transport }
                    }
                ),
                keychainServices: .init(
                    readSalesforceAcceptedAppAttestKeyIdentifier: { sdkDeviceIdentifier in
                        self.registered.flatMap {
                            $0.attestationId == sdkDeviceIdentifier && $0.unusable != true ? $0.keyId : nil
                        }
                    },
                    removeStaleSalesforceAcceptedAppAttestKeyAssociation: { expected, sdkDeviceIdentifier in
                        guard expected.attestationId != sdkDeviceIdentifier,
                            self.registered == expected
                        else {
                            throw AppAttestation.InternalAppAttestationError
                                .originalRequestInvalidatedOrSavedAppAttestDataChanged
                        }
                        if self.staleAcceptedKeyRemovalFails {
                            throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                                .removeAndVerifyStaleAcceptedAppAttestKeyAssociation,
                                status: errSecInteractionNotAllowed
                            )
                        }
                        self.registered = nil
                    },
                    writeSalesforceAcceptedAppAttestKey: { item in
                        self.acceptedKeyIdentifierWrites += 1
                        if self.acceptedKeyIdentifierWriteFailuresRemaining > 0 {
                            self.acceptedKeyIdentifierWriteFailuresRemaining -= 1
                            throw Failure.storage
                        }
                        if self.acceptedKeyIdentifierWriteFails { throw Failure.storage }
                        if !self.acceptedKeyIdentifierWriteDropsData { self.registered = item }
                    },
                    readPendingSalesforceKeyRegistration: {
                        // This read callback is intended for testing only.
                        self.beforePendingKeyRegistrationRead?()
                        if self.pendingKeyRegistrationReadFailuresRemaining > 0 {
                            self.pendingKeyRegistrationReadFailuresRemaining -= 1
                            throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                                .readPendingAppAttestKeyRegistration, status: errSecInteractionNotAllowed
                            )
                        }
                        return self.pending
                    },
                    writePendingSalesforceKeyRegistration: { item in
                        self.pendingKeyRegistrationWrites += 1
                        if self.pendingKeyRegistrationWriteFails || (item == nil && self.pendingKeyRegistrationRemovalFails) {
                            // This recovery-read failure is intended for
                            // testing purposes only.
                            if self.failPendingRegistrationReadAfterWriteFailure {
                                self.pendingKeyRegistrationReadFailuresRemaining += 1
                            }
                            throw Failure.storage
                        }
                        if let phase = self.droppedPendingPhase, item?.phase == phase { return }
                        self.pending = self.pendingTransform?(item) ?? item
                        // These verification failures are intended for
                        // testing purposes only.
                        if let phase = self.pendingRegistrationReadFailuresAfterSavingStep,
                            item?.phase == phase
                        {
                            self.pendingRegistrationReadFailuresAfterSavingStep = nil
                            self.pendingKeyRegistrationReadFailuresRemaining += 2
                        }
                        // This write failure is intended for testing only.
                        if self.failInitialPendingWriteAfterSaving,
                            item?.phase == .generatingAppleAppAttestKey
                        {
                            self.failInitialPendingWriteAfterSaving = false
                            throw Failure.storage
                        }
                    },
                    readSalesforceAcceptedAppAttestKey: {
                        self.acceptedAppAttestKeyReads += 1
                        // This read failure is intended for testing only.
                        if self.acceptedAppAttestKeyReadFailureAt == nil,
                            let error = self.acceptedAppAttestKeyReadError
                        { throw error }
                        if self.acceptedAppAttestKeyReads == self.acceptedAppAttestKeyReadFailureAt {
                            if let error = self.acceptedAppAttestKeyReadError { throw error }
                            throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                                .readAcceptedAppAttestKeyIdentifier, status: errSecInteractionNotAllowed
                            )
                        }
                        return self.registered
                    }
                ),
                sdkServices: .init(
                    sdkDeviceIdentifier: { self.deviceId },
                    isAppAttestationEnabled: { self.enabledSource?() ?? self.enabled }
                )
            )
        }
    }

    private enum Failure: Error { case transport, storage }

    private func requestIdentifiers(sdkDeviceIdentifier: String = "synthetic-device", domain: String = "example.invalid",
                         client: String = "synthetic-client", account: String? = "synthetic-account") -> AppAttestationRequestIdentifiers {
        AppAttestationRequestIdentifiers(attestationId: sdkDeviceIdentifier, domain: domain, consumerKey: client, credentialsIdentifier: account)
    }

    private func expectFailure(_ expected: AppAttestation.InternalAppAttestationError? = nil,
                               _ operation: () async throws -> String,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await operation()
            XCTFail("Expected failure", file: file, line: line)
        } catch {
            if let expected {
                XCTAssertEqual(error as? AppAttestation.InternalAppAttestationError, expected, file: file, line: line)
            }
        }
    }

    @MainActor
    func test_givenDefaultServices_whenEnablementChanges_thenReadsSharedSetting() async {
        let manager = UserAccountManager.shared
        let originalEnabled = manager.appAttestationEnabled
        defer { manager.appAttestationEnabled = originalEnabled }
        let sdkServices = AppAttestationSDKServices()

        manager.appAttestationEnabled = false
        XCTAssertFalse(sdkServices.isAppAttestationEnabled())
        manager.appAttestationEnabled = true
        XCTAssertTrue(sdkServices.isAppAttestationEnabled())
        manager.appAttestationEnabled = false
        XCTAssertFalse(sdkServices.isAppAttestationEnabled())
    }

    /// Checks that preparing Salesforce App Attestation data and saving its
    /// progress do not create test-only comparison identifiers.
    func test_givenNoSavedDataInspection_whenRegistrationCompletes_thenComparisonCacheStaysEmpty() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let comparisonBefore = await appAttestationCoordinator.savedDataComparison
        XCTAssertNil(comparisonBefore)

        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())

        let comparisonAfter = await appAttestationCoordinator.savedDataComparison
        let callAfter = await appAttestationCoordinator.currentCallState
        XCTAssertNil(comparisonAfter)
        XCTAssertNil(callAfter)
        XCTAssertGreaterThan(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 1)
    }

    /// Checks that writing even unchanged saved Apple App Attest data rejects
    /// an earlier saved-action comparison identifier before provider calls.
    func test_givenInspectedAcceptedKey_whenSameDataWritten_thenRejectsOldComparisonBeforeProviderCalls() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let accepted = AppAttestation.AttestationKeychainItem(
            attestationId: "synthetic-device",
            keyId: "registered-synthetic-key"
        )
        simulatedAppAttestationServices.registered = accepted
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        let first = try await appAttestationCoordinator.inspectSavedAppAttestationData(
            for: credentialIdentifiersAndValidity
        )
        let repeated = try await appAttestationCoordinator.inspectSavedAppAttestationData(
            for: credentialIdentifiersAndValidity
        )
        XCTAssertEqual(first.revision, repeated.revision)

        try await appAttestationCoordinator.saveAcceptedAppAttestKeyIdentifier(accepted)
        let invalidatedComparison = await appAttestationCoordinator.savedDataComparison
        XCTAssertNil(invalidatedComparison)
        let latest = try await appAttestationCoordinator.inspectSavedAppAttestationData(
            for: credentialIdentifiersAndValidity
        )
        XCTAssertNotEqual(first.revision, latest.revision)
        let callsBefore = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts

        do {
            _ = try await appAttestationCoordinator.performSavedAppAttestationAction(
                .generateSalesforceAttestationParameter,
                for: credentialIdentifiersAndValidity,
                expectedSavedDataVersion: first.revision
            )
            XCTFail("An earlier comparison cannot authorize the saved action")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
        }
        XCTAssertEqual(
            simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts,
            callsBefore
        )
        let callAfter = await appAttestationCoordinator.currentCallState
        XCTAssertNil(callAfter)
    }

    /// Checks that invalidating saved-data comparisons preserves the
    /// remembered original-request validity check for a controlled saved
    /// action.
    func test_givenSavedActionCompleted_whenComparisonInvalidated_thenPreservesRememberedRequestValidity() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let original = pending(.appleAttestationServerUnavailable)
        simulatedAppAttestationServices.pending = original
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        let inspected = try await appAttestationCoordinator.inspectSavedAppAttestationData(
            for: credentialIdentifiersAndValidity
        )

        _ = try await appAttestationCoordinator.performSavedAppAttestationAction(
            .retryAppleAttestationAndRegisterKeyWithSalesforce,
            for: credentialIdentifiersAndValidity,
            expectedSavedDataVersion: inspected.revision
        )
        let rememberedBefore = await appAttestationCoordinator.lastSavedAttemptValidity
        XCTAssertEqual(rememberedBefore?.operation, original.attemptId)
        XCTAssertEqual(
            rememberedBefore?.validityIdentifier,
            credentialIdentifiersAndValidity.requestValidity.validityIdentifier
        )

        let accepted = try XCTUnwrap(simulatedAppAttestationServices.registered)
        try await appAttestationCoordinator.saveAcceptedAppAttestKeyIdentifier(accepted)
        let rememberedAfter = await appAttestationCoordinator.lastSavedAttemptValidity
        let comparisonAfter = await appAttestationCoordinator.savedDataComparison
        let callAfter = await appAttestationCoordinator.currentCallState
        XCTAssertEqual(rememberedAfter?.operation, rememberedBefore?.operation)
        XCTAssertEqual(rememberedAfter?.validityIdentifier, rememberedBefore?.validityIdentifier)
        XCTAssertNil(comparisonAfter)
        XCTAssertNil(callAfter)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    func test_givenServicesWithOneOverride_whenAcceptedKeyRead_thenUsesOverride() throws {
        var requestedDeviceIdentifiers: [String] = []
        let keychainServices = AppAttestationKeychainServices(
            readSalesforceAcceptedAppAttestKeyIdentifier: { sdkDeviceIdentifier in
                requestedDeviceIdentifiers.append(sdkDeviceIdentifier)
                return "synthetic-accepted-key"
            }
        )

        XCTAssertEqual(
            try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier("synthetic-device"),
            "synthetic-accepted-key"
        )
        XCTAssertEqual(requestedDeviceIdentifiers, ["synthetic-device"])
    }

    func test_givenUnavailableApple_whenInvokedLater_thenReusesExactInputsAndCompletesRegistration() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 2
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        for _ in 0..<2 {
            await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
            XCTAssertNil(simulatedAppAttestationServices.registered)
            XCTAssertNotNil(simulatedAppAttestationServices.pending)
            XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        }
        let object = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        XCTAssertFalse(object.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 2) // Original registration + fresh assertion.
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 3)
        for input in simulatedAppAttestationServices.appleAttestationInputs {
            XCTAssertEqual(input.0, simulatedAppAttestationServices.appleAttestationInputs.first?.0)
            XCTAssertEqual(input.1, simulatedAppAttestationServices.appleAttestationInputs.first?.1)
        }
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, simulatedAppAttestationServices.appleAttestationInputs.first?.0)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertNotEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.1, simulatedAppAttestationServices.appleAttestationInputs.first?.1)
    }

    func test_givenPersistedPending_whenOrchestratorRestored_thenReusesOriginalInputs() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        await expectFailure { try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers()) }
        let saved = try JSONEncoder().encode(try XCTUnwrap(simulatedAppAttestationServices.pending))
        // Swift property renaming must preserve the saved JSON field name.
        let savedRegistrationFields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: saved) as? [String: Any]
        )
        XCTAssertNotNil(savedRegistrationFields["context"])
        XCTAssertNil(savedRegistrationFields["requestIdentifiers"])
        simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: saved)
        _ = try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
        let original = try XCTUnwrap(simulatedAppAttestationServices.appleAttestationInputs.first)
        let restored = try XCTUnwrap(simulatedAppAttestationServices.appleAttestationInputs.last)
        XCTAssertEqual(original.0, restored.0)
        XCTAssertEqual(original.1, restored.1)
    }

    /// Checks registration replaces pending Apple App Attest inputs for a
    /// different Mobile SDK device, Salesforce host or OAuth client ID.
    func test_givenPendingRegistration_whenDeviceHostOrClientDiffers_thenRegistersFreshKey() async throws {
        for currentRequestIdentifiers in [
            requestIdentifiers(sdkDeviceIdentifier: "other-device"),
            requestIdentifiers(domain: "other.invalid"),
            requestIdentifiers(client: "other-client")
        ] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
            let savedAttemptIdentifier = simulatedAppAttestationServices.pending?.attemptId
            simulatedAppAttestationServices.deviceId = currentRequestIdentifiers.attestationId
            let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()

            _ = try await appAttestationCoordinator.attestationObject(for: currentRequestIdentifiers)

            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, savedAttemptIdentifier)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers, currentRequestIdentifiers)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        }
    }

    func test_givenStaleCompletion_whenAppleCompletes_thenDoesNotRegisterOrPromote() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.isOriginalRequestValid = false }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(), isOriginalRequestValid: { simulatedAppAttestationServices.isOriginalRequestValid })
        }
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    func test_givenUncertainSalesforceRegistration_whenInvokedLater_thenResendsWithoutRepeatingAppleAttestation() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = true
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = false
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        XCTAssertNotNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
    }

    func test_givenAssociationStorageFailure_whenRegistrationCompletes_thenDoesNotAssert() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = true
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertNotNil(simulatedAppAttestationServices.pending)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = false
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1) // Completed server registration is retained.
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    func test_givenPendingStorageFailure_whenStarting_thenDoesNotCallAppleOrRegister() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
        await expectFailure { try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers()) }
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
    }

    func test_givenFreshState_whenSuccessful_thenLaterAssertionsUseSameRegisteredKeyAndFreshChallenges() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 3)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 2)
        let first = try XCTUnwrap(simulatedAppAttestationServices.appleAssertionInputs.first)
        let last = try XCTUnwrap(simulatedAppAttestationServices.appleAssertionInputs.last)
        XCTAssertEqual(first.0, last.0)
        XCTAssertNotEqual(first.1, last.1)
        let restored = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        _ = try await restored.attestationObject(for: requestIdentifiers(account: "another-account"))
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1) // Registered key remains app/device scoped.
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    func test_givenRegisteredLegacyKey_whenAnotherAccountInvokes_thenPreservesGlobalKeyAndUsesFreshAssertion() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = AppAttestation.AttestationKeychainItem(
            attestationId: "synthetic-device", keyId: "existing-synthetic-key")
        let object = try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: requestIdentifiers(account: "other-account"))
        let data = try XCTUnwrap(Data(base64Encoded: object))
        let decoded = try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: data)
        XCTAssertEqual(decoded.attestationId, "synthetic-device")
        XCTAssertEqual(decoded.attestationData, Data([4, 5, 6]).base64EncodedString())
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.0, "existing-synthetic-key")
    }

    func test_givenRejectedPendingAppleKey_whenInvokedLater_thenUsesOneReplacementPerCall() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.appleError = DCError(.invalidKey)
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
        XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 2)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    func test_givenReplacedPendingAttempt_whenOldAppleCompletes_thenDoesNotMutateReplacement() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let replacement = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "replacement-key",
                                  clientDataHash: Data(repeating: 7, count: 32))
        simulatedAppAttestationServices.afterApple = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.pending = replacement }
        await expectFailure(.originalRequestInvalidatedOrSavedAppAttestDataChanged) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.attemptId, replacement.attemptId)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
    }

    func test_givenStaleCompletion_whenSalesforceReturns_thenDoesNotStoreAssociationOrAssert() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.isOriginalRequestValid = false }
        await expectFailure(.originalRequestInvalidatedOrSavedAppAttestDataChanged) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers(),
                                                                 isOriginalRequestValid: { simulatedAppAttestationServices.isOriginalRequestValid })
        }
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
        XCTAssertNil(simulatedAppAttestationServices.pending?.attestation)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    /// Checks a restored, interrupted Apple attestation retires its key and
    /// completes normal preparation with one fresh key.
    func test_givenInterruptedAppleRequest_whenRestored_thenRegistersFreshKeyAndGeneratesParameter() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(
            requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "synthetic-key",
            clientDataHash: Data(repeating: 8, count: 32), phase: .requestingAppleAttestationObject
        )
        let parameter = try await simulatedAppAttestationServices.makeAppAttestationCoordinator()
            .attestationObject(for: requestIdentifiers())
        XCTAssertFalse(parameter.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 2)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, "synthetic-key-1")
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    // A continuation barrier controls overlap without delays or a retry loop.
    private actor ControlledAppleAppAttestResponse {
        private var continuation: CheckedContinuation<Void, Never>?

        private var released = false

        func wait() async {
            if released { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    func test_givenRegistrationInFlight_whenAnotherCallArrives_thenDoesNotGenerateSecondKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let enteredApple = expectation(description: "Apple request started")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            enteredApple.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let first = Task { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        await fulfillment(of: [enteredApple], timeout: 2)
        await expectFailure(.anotherAppAttestationCallInProgress) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(account: "second-account"))
        }
        await controlledAppleAppAttestResponse.release()
        _ = try await first.value
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    func test_givenCancelledCaller_whenAppleCompletes_thenDoesNotPromoteOrAssert() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let enteredApple = expectation(description: "Apple request started")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            enteredApple.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let task = Task { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        await fulfillment(of: [enteredApple], timeout: 2)
        task.cancel()
        await controlledAppleAppAttestResponse.release()
        do {
            _ = try await task.value
            XCTFail("Cancelled attempt returned proof")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    func test_givenPendingCleanupFailure_whenCalledLater_thenRetiresPendingWithoutReplacingRegisteredKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = true
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        XCTAssertNotNil(simulatedAppAttestationServices.registered)
        XCTAssertNotNil(simulatedAppAttestationServices.pending)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = false
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
    }

    func test_givenAcknowledgedRegistrationRestored_whenStorageRecovers_thenOnlyCommitsAssociationAndAsserts() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "acknowledged-synthetic-key",
                                  clientDataHash: Data(repeating: 8, count: 32), phase: .salesforceAppAttestKeyAcceptanceSaved)
        _ = try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "acknowledged-synthetic-key")
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 1)

        // Accepted-key JSON also retains its pre-rename field name.
        let savedAcceptedKey = try JSONEncoder().encode(
            XCTUnwrap(simulatedAppAttestationServices.registered)
        )
        let savedAcceptedKeyFields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: savedAcceptedKey) as? [String: Any]
        )
        XCTAssertNotNil(savedAcceptedKeyFields["registrationContext"])
        XCTAssertNil(savedAcceptedKeyFields["registrationRequestIdentifiers"])
        let restoredAcceptedKey = try JSONDecoder().decode(
            AppAttestation.AttestationKeychainItem.self,
            from: savedAcceptedKey
        )
        XCTAssertEqual(
            restoredAcceptedKey.registrationRequestIdentifiers,
            simulatedAppAttestationServices.registered?.registrationRequestIdentifiers
        )
    }

    func test_givenRetainedAppleInputs_whenDirectlyInvoked_thenUsesSuppliedKeyAndExactHash() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let hash = Data((0..<32).map(UInt8.init))
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "retained-synthetic-key",
                                  clientDataHash: hash, phase: .appleAttestationServerUnavailable)
        _ = try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 1) // Only the post-registration assertion.
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, "retained-synthetic-key")
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, hash)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks failed Apple-result storage can recover with a fresh key once
    /// storage works, without repeating the uncertain key's attestation.
    func test_givenAppleOutputPersistenceFailure_whenInvokedLater_thenRegistersFreshKeyAfterStorageRecovers() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = { [weak simulatedAppAttestationServices] in
            simulatedAppAttestationServices?.pendingKeyRegistrationWriteFails = true
        }
        let coordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await coordinator.attestationObject(for: self.requestIdentifiers()) }
        simulatedAppAttestationServices.afterApple = nil
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
        let parameter = try await coordinator.attestationObject(for: requestIdentifiers())
        XCTAssertFalse(parameter.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
        XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 2)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNotNil(simulatedAppAttestationServices.registered)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
    }


    func test_givenUnknownPendingSchema_whenInvoked_thenPreservesJournalWithoutProviderWork() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        var pending = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "synthetic-key",
                              clientDataHash: Data(repeating: 3, count: 32), phase: .appleAttestationServerUnavailable)
        pending.schemaVersion = 99
        simulatedAppAttestationServices.pending = pending
        await expectFailure(.appAttestKeyRegistrationWithSalesforceCannotContinue) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.schemaVersion, 99)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
    }

    func test_givenChangedJournalRevision_whenAppleCompletes_thenRejectsStaleCompletion() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.pending?.revision += 1 }
        await expectFailure(.originalRequestInvalidatedOrSavedAppAttestDataChanged) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    func test_givenAssociationNotDurable_whenWriteReportsSuccess_thenRetainsAcknowledgementWithoutAsserting() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteDropsData = true
        await expectFailure(.keychainAccessOrVerificationFailed) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    func test_givenConflictingAssociation_whenRegistrationReturns_thenPreservesOtherKey() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = { [weak simulatedAppAttestationServices] in
            simulatedAppAttestationServices?.registered = AppAttestation.AttestationKeychainItem(
                attestationId: "synthetic-device", keyId: "other-synthetic-key")
        }
        await expectFailure(.savedAppAttestDataDoesNotMatchRequest) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "other-synthetic-key")
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }


    func test_givenStaleCaller_whenAppleReportsUnavailable_thenRetainsKnownInputsForEligibleLaterCall() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        simulatedAppAttestationServices.afterApple = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.isOriginalRequestValid = false }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure(.originalRequestInvalidatedOrSavedAppAttestDataChanged) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(), isOriginalRequestValid: { simulatedAppAttestationServices.isOriginalRequestValid })
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .appleAttestationServerUnavailable)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        simulatedAppAttestationServices.afterApple = nil
        simulatedAppAttestationServices.isOriginalRequestValid = true
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers(), isOriginalRequestValid: { simulatedAppAttestationServices.isOriginalRequestValid })
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, simulatedAppAttestationServices.appleAttestationInputs.last?.0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, simulatedAppAttestationServices.appleAttestationInputs.last?.1)
    }

    func test_givenStaleCaller_whenRegistrationAcknowledged_thenLaterEligibleCallCommitsOnlyLocally() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.isOriginalRequestValid = false }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure(.originalRequestInvalidatedOrSavedAppAttestDataChanged) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(), isOriginalRequestValid: { simulatedAppAttestationServices.isOriginalRequestValid })
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        simulatedAppAttestationServices.afterRegister = nil
        simulatedAppAttestationServices.isOriginalRequestValid = true
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers(), isOriginalRequestValid: { simulatedAppAttestationServices.isOriginalRequestValid })
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

}


/*
 These retained tests exercise the internal phase adapter and actual
 lifetime/identity guards. The phase adapter is no longer an app-facing
 contract; required-method tests below establish the new public three-category
 behavior. A controlled backend establishes delegation and result fencing only;
 it does not establish pending-state, provider, persistence, token, or API
 capability.
 */
final class SavedAppAttestationActionsAndRequestValidityTests: XCTestCase {
    private static func credentialIdentifiersAndValidity(_ requestValidity: AppAttestation.AppAttestationRequestValidity = .init())
        -> AppAttestationCredentialIdentifiersAndValidity {
        .init(
            credentialIdentifiers: .init(
                domain: "recovery.example.com",
                consumerKey: "synthetic-client",
                credentialsIdentifier: "synthetic-owner"
            ),
            requestValidity: requestValidity
        )
    }

    private actor SimulatedSavedAppAttestationActions: SavedAppAttestationActionHandling {
        var revision = UUID()

        var savedDataInspections = 0

        var actionExecutionAttempts = 0

        var completedActions = 0

        var changeSavedDataAfterInspection = false

        var invalidateRequestAfterInspection = false

        var invalidateRequestAfterAction = false

        var failure: InternalAppAttestationRecoveryError?

        var cancel = false

        func configure(changeSavedDataAfterInspection: Bool = false, invalidateRequestAfterInspection: Bool = false,
                       invalidateRequestAfterAction: Bool = false,
                       failure: InternalAppAttestationRecoveryError? = nil, cancel: Bool = false) {
            self.changeSavedDataAfterInspection = changeSavedDataAfterInspection
            self.invalidateRequestAfterInspection = invalidateRequestAfterInspection
            self.invalidateRequestAfterAction = invalidateRequestAfterAction
            self.failure = failure
            self.cancel = cancel
        }

        func inspectSavedAppAttestationData(for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity) async throws
            -> AppAttestation.AvailableSavedAppAttestationActions {
            savedDataInspections += 1
            let availableSavedActions = AppAttestation.AvailableSavedAppAttestationActions(
                revision: revision, availableActions: [.generateSalesforceAttestationParameter])
            if changeSavedDataAfterInspection {
                revision = UUID()
            }
            if invalidateRequestAfterInspection { credentialIdentifiersAndValidity.requestValidity.invalidate() }
            if cancel { throw CancellationError() }
            return availableSavedActions
        }

        func performSavedAppAttestationAction(_ operation: SavedAppAttestationAction,
                     for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
                     expectedSavedDataVersion: UUID) async throws
            -> SavedAppAttestationActionResult {
            actionExecutionAttempts += 1
            guard expectedSavedDataVersion == revision else {
                throw InternalAppAttestationRecoveryError.originalRequestInvalidatedOrSavedAppAttestDataChanged
            }
            if let failure { throw failure }
            completedActions += 1
            if invalidateRequestAfterAction { credentialIdentifiersAndValidity.requestValidity.invalidate() }
            return .salesforceAttestationParameter("synthetic-result")
        }

        func counts() -> [Int] { [savedDataInspections, actionExecutionAttempts, completedActions] }
    }

    func test_givenBackendSnapshot_whenSavedActionsInspected_thenDelegatesWithoutRecovery() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        let result = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
            try await AppAttestation.availableSavedAppAttestationActions(for: Self.credentialIdentifiersAndValidity())
        }
        XCTAssertEqual(result, [.generateSalesforceAttestationParameter])
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 0, 0])
    }

    func test_givenFreshSnapshot_whenSavedActionPerformed_thenPassesItsRevisionOnce() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        let result = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
            try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: Self.credentialIdentifiersAndValidity())
        }
        XCTAssertEqual(result, .salesforceAttestationParameter("synthetic-result"))
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 1, 1])
    }

    func test_givenRevisionChangesBetweenSnapshotAndAdmission_whenRecover_thenNoHiddenRetry() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        await simulatedSavedAppAttestationActions.configure(changeSavedDataAfterInspection: true)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected stale revision rejection")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 1, 0])
    }

    func test_givenOwnerInvalidatesDuringSnapshot_whenRecover_thenNeverAdmitsWork() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        await simulatedSavedAppAttestationActions.configure(invalidateRequestAfterInspection: true)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected owner invalidation")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 0, 0])
    }

    func test_givenOwnerInvalidatesAfterBackendCompletion_whenRecover_thenNoLateResult() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        await simulatedSavedAppAttestationActions.configure(invalidateRequestAfterAction: true)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected guarded result rejection")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 1, 1])
    }

    func test_givenInvalidatedContext_whenCapabilities_thenNoBackendCall() async throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        requestValidity.invalidate()
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.availableSavedAppAttestationActions(for: Self.credentialIdentifiersAndValidity(requestValidity))
            }
            XCTFail("Expected invalidated context")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [0, 0, 0])
    }

    func test_givenBackendCancellation_whenRecover_thenPreservesCancellationWithoutAdmission() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        await simulatedSavedAppAttestationActions.configure(cancel: true)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 0, 0])
    }

    func test_givenBackendFailure_whenRecover_thenPreservesActionableError() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        await simulatedSavedAppAttestationActions.configure(failure: .appAttestKeyRegistrationWithSalesforceOutcomeUnknown)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected backend failure")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .appAttestKeyRegistrationWithSalesforceOutcomeUnknown)
        }
    }

    private struct UnavailableBackend: SavedAppAttestationActionHandling {
        func inspectSavedAppAttestationData(for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity) async throws -> AppAttestation.AvailableSavedAppAttestationActions {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(.savedSalesforceAppAttestationDataAccessUnavailable)
        }

        func performSavedAppAttestationAction(_ operation: SavedAppAttestationAction, for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
                     expectedSavedDataVersion: UUID) async throws -> SavedAppAttestationActionResult {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(.savedSalesforceAppAttestationDataAccessUnavailable)
        }
    }

    func test_givenUnavailableIntegration_whenCapabilities_thenDoesNotReportAnInspectedEmptyState() async throws {
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(
                UnavailableBackend()) {
                try await AppAttestation.availableSavedAppAttestationActions(for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Missing integration is not an empty capability snapshot")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .unsupportedAppAttestationRecovery(.savedSalesforceAppAttestationDataAccessUnavailable))
        }
    }

    func test_givenInvalidHost_whenRecover_thenRejectsBeforeBackend() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        for domain in ["", "login.salesforce.com", "recovery.example.com/path",
                       "user@recovery.example.com", "recovery..example.com"] {
            let credentialIdentifiersAndValidity = AppAttestationCredentialIdentifiersAndValidity(
                credentialIdentifiers: .init(
                    domain: domain,
                    consumerKey: "synthetic-client",
                    credentialsIdentifier: "synthetic-owner"
                ),
                requestValidity: .init()
            )
            do {
                _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                    try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: credentialIdentifiersAndValidity)
                }
                XCTFail("Expected invalid context")
            } catch let error as InternalAppAttestationRecoveryError {
                XCTAssertEqual(error, .invalidRequestIdentifiersOrUnrecognizedSDKCredentials)
            }
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [0, 0, 0])
    }

    func test_givenInvalidationBeforeGuardedCommit_whenCommit_thenNoPromotion() throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        var persisted = false
        requestValidity.invalidate()
        XCTAssertThrowsError(try requestValidity.whileRequestIsValid { persisted = true })
        XCTAssertFalse(persisted)
    }

    func test_givenCommitBeforeInvalidation_whenDelivery_thenRetainsCommitButRejectsDelivery() throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        var persisted = false
        try requestValidity.whileRequestIsValid { persisted = true }
        requestValidity.invalidate()
        XCTAssertTrue(persisted)
        XCTAssertThrowsError(try requestValidity.whileRequestIsValid { "synthetic-result" })
    }

    func test_givenOtherOwnerInvalidated_whenGuardedCommit_thenUnrelatedOwnerSurvives() throws {
        let first = AppAttestation.AppAttestationRequestValidity()
        let second = AppAttestation.AppAttestationRequestValidity()
        first.invalidate()
        XCTAssertEqual(try second.whileRequestIsValid { "synthetic-result" }, "synthetic-result")
        XCTAssertThrowsError(try first.whileRequestIsValid { "synthetic-result" })
    }

    func test_givenGuardedFailure_whenRetried_thenGuardWasReleased() throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        XCTAssertThrowsError(try requestValidity.whileRequestIsValid {
            throw InternalAppAttestationRecoveryError.keychainAccessFailed(.writeAcceptedAppAttestKeyIdentifier, status: nil)
        })
        XCTAssertTrue(try requestValidity.whileRequestIsValid { true })
    }

    func test_givenRegisteredBinding_whenDetachedCredentialsReuseText_thenCannotCaptureOwner() {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let credentials = NSObject()
        let detached = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        XCTAssertNotNil(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: detached, credentialIdentifiers: credentialIdentifiers))
    }

    func test_givenInvalidatedBinding_whenFactoryCapturesAgain_thenCannotResurrectOwner() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let credentials = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers))
        registry.invalidate(account: account)
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertFalse(old.isOriginalRequestValid)
    }

    func test_givenNewBindingWithReusedIdentity_whenCaptured_thenOldIncarnationRemainsInvalid() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let oldAccount = NSObject()
        let oldCredentials = NSObject()
        let newAccount = NSObject()
        let newCredentials = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: oldAccount, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: oldAccount, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers))
        registry.invalidate(account: oldAccount)
        registry.trackCredentials(account: newAccount, credentials: newCredentials, credentialIdentifiers: credentialIdentifiers,
                      eligible: true)
        let fresh = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: newAccount, credentials: newCredentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertNotEqual(old.validityIdentifier, fresh.validityIdentifier)
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertTrue(fresh.isOriginalRequestValid)
    }

    func test_givenIneligibleLifecycleBinding_whenCaptured_thenHasNoRecoveryAuthority() {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let credentials = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers, eligible: false)
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers))
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    func test_givenOwnerInvalidatesDuringSnapshot_whenCapabilities_thenNoLateCapabilities() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        await simulatedSavedAppAttestationActions.configure(invalidateRequestAfterInspection: true)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
                try await AppAttestation.availableSavedAppAttestationActions(for: Self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected invalidated snapshot delivery")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
        }
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 0, 0])
    }

    func test_givenSameLiveBindingSavedAgain_whenCaptured_thenKeepsOwnerIncarnation() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let credentials = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let first = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers))
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let second = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertEqual(first.validityIdentifier, second.validityIdentifier)
        XCTAssertTrue(first.isOriginalRequestValid)
    }

    func test_givenCredentialInstanceReplaced_whenCaptured_thenPreviousContextRemainsInvalid() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let oldCredentials = NSObject()
        let replacement = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: account, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: account, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers))
        registry.trackCredentials(account: account, credentials: replacement, credentialIdentifiers: credentialIdentifiers, eligible: true)
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertNotNil(registry.requestValidityForAccountCredentials(account: account, credentials: replacement, credentialIdentifiers: credentialIdentifiers))
    }

    func test_givenScopeChangesOnSameObjects_whenRebound_thenOldScopeCannotCaptureLifetime() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let credentials = NSObject()
        let oldScope = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        let newScope = AppAttestation.AppAttestationCredentialIdentifiers(domain: "other.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: oldScope, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: oldScope))
        registry.trackCredentials(account: account, credentials: credentials, credentialIdentifiers: newScope, eligible: true)
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: oldScope))
        XCTAssertNotNil(registry.requestValidityForAccountCredentials(account: account, credentials: credentials, credentialIdentifiers: newScope))
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    /// Checks that restored eligible SDK objects receive a distinct check
    /// without reviving the original invalidated operation.
    func test_givenInvalidatedAccount_whenEligibleObjectsReload_thenOriginalCheckStaysInvalid() throws {
        let tracker = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let originalAccount = NSObject()
        let originalCredentials = NSObject()
        let restoredAccount = NSObject()
        let restoredCredentials = NSObject()
        let identifiers = AppAttestation.AppAttestationCredentialIdentifiers(
            domain: "recovery.example.com",
            consumerKey: "synthetic-client",
            credentialsIdentifier: "synthetic-session"
        )
        tracker.trackCredentials(
            account: originalAccount,
            credentials: originalCredentials,
            credentialIdentifiers: identifiers,
            eligible: true
        )
        let original = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: originalAccount,
            credentials: originalCredentials,
            credentialIdentifiers: identifiers
        ))
        tracker.invalidate(account: originalAccount)
        tracker.trackCredentials(
            account: restoredAccount,
            credentials: restoredCredentials,
            credentialIdentifiers: identifiers,
            eligible: true
        )
        let restored = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: restoredAccount,
            credentials: restoredCredentials,
            credentialIdentifiers: identifiers
        ))
        XCTAssertFalse(original.isOriginalRequestValid)
        XCTAssertTrue(restored.isOriginalRequestValid)
        XCTAssertNotEqual(original.validityIdentifier, restored.validityIdentifier)
        XCTAssertNil(tracker.requestValidityForAccountCredentials(
            account: restoredAccount,
            credentials: originalCredentials,
            credentialIdentifiers: identifiers
        ))
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    func test_givenActiveBindingRetiredForReload_whenFreshObjectsBind_thenOldTokenStaysInvalid() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let oldAccount = NSObject()
        let oldCredentials = NSObject()
        let freshAccount = NSObject()
        let freshCredentials = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: oldAccount, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: oldAccount, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers))
        registry.invalidate(account: oldAccount)
        registry.trackCredentials(account: freshAccount, credentials: freshCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let fresh = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: freshAccount, credentials: freshCredentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertTrue(fresh.isOriginalRequestValid)
        XCTAssertNotEqual(old.validityIdentifier, fresh.validityIdentifier)
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    /// Checks that an eligible replacement invalidates the previous account
    /// check without inheriting another invalidated operation's check.
    func test_givenPreviouslyInvalidatedCredentials_whenEligibleAccountChangesToThem_thenOldChecksStayInvalid() throws {
        let tracker = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let originalCredentials = NSObject()
        let replacementCredentials = NSObject()
        let otherAccount = NSObject()
        let otherCredentials = NSObject()
        let originalIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(
            domain: "recovery.example.com",
            consumerKey: "synthetic-client",
            credentialsIdentifier: "synthetic-original-session"
        )
        let otherIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(
            domain: "other.example.com",
            consumerKey: "synthetic-client",
            credentialsIdentifier: "synthetic-other-session"
        )
        tracker.trackCredentials(
            account: account,
            credentials: originalCredentials,
            credentialIdentifiers: originalIdentifiers,
            eligible: true
        )
        let original = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: account,
            credentials: originalCredentials,
            credentialIdentifiers: originalIdentifiers
        ))
        tracker.trackCredentials(
            account: otherAccount,
            credentials: otherCredentials,
            credentialIdentifiers: otherIdentifiers,
            eligible: true
        )
        let other = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: otherAccount,
            credentials: otherCredentials,
            credentialIdentifiers: otherIdentifiers
        ))
        tracker.invalidate(account: otherAccount)
        tracker.trackCredentials(
            account: account,
            credentials: replacementCredentials,
            credentialIdentifiers: otherIdentifiers,
            eligible: true
        )
        let replacement = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: account,
            credentials: replacementCredentials,
            credentialIdentifiers: otherIdentifiers
        ))
        XCTAssertFalse(original.isOriginalRequestValid)
        XCTAssertFalse(other.isOriginalRequestValid)
        XCTAssertTrue(replacement.isOriginalRequestValid)
        XCTAssertNotEqual(original.validityIdentifier, replacement.validityIdentifier)
        XCTAssertNotEqual(other.validityIdentifier, replacement.validityIdentifier)
        XCTAssertNil(tracker.requestValidityForAccountCredentials(
            account: account,
            credentials: originalCredentials,
            credentialIdentifiers: originalIdentifiers
        ))
    }
}


/*
 Retained transition cases use the internal adapter on production
 AppAttestationCoordinator. Required-method cases below drive the current app-
 facing API directly.
 */
extension AppAttestationCoordinatorTests {
    private func credentialIdentifiersAndValidity(_ requestValidity: AppAttestation.AppAttestationRequestValidity = .init())
        -> AppAttestationCredentialIdentifiersAndValidity {
        .init(
            credentialIdentifiers: .init(
                domain: "example.invalid",
                consumerKey: "synthetic-client",
                credentialsIdentifier: "synthetic-account"
            ),
            requestValidity: requestValidity
        )
    }

    private func pending(_ phase: PendingAppleAppAttestKeyRegistration.SavedStep) -> PendingAppleAppAttestKeyRegistration {
        var record = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "retained-synthetic-key",
                             clientDataHash: Data(repeating: 7, count: 32))
        record.phase = phase
        if phase == .appleAttestationObjectSaved || phase == .registeringAppAttestKeyWithSalesforce { record.attestation = Data([1, 2, 3]) }
        return record
    }

    func test_givenIndependentRegisteredState_whenSavedAssertionActionRuns_thenUsesProductionHashAndEnvelope() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        let result = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: credentialIdentifiersAndValidity)
        }
        guard case .salesforceAttestationParameter(let salesforceAttestationParameter) = result else { return XCTFail("Expected proof") }
        let envelope = try JSONDecoder().decode(AppAttestation.AttestationObject.self,
                                               from: XCTUnwrap(Data(base64Encoded: salesforceAttestationParameter)))
        XCTAssertEqual(envelope.attestationId, "synthetic-device")
        XCTAssertEqual(envelope.attestationData, Data([4, 5, 6]).base64EncodedString())
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.0, "registered-synthetic-key")
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.1,
                       Data(SHA256.hash(data: Data("synthetic-challenge-1".utf8))))
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 0)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
    }

    func test_givenIndependentPendingState_whenSavedAppleAttestationRetryRuns_thenReusesInputsAndPermitsFreshProof() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let original = pending(.appleAttestationServerUnavailable)
        simulatedAppAttestationServices.pending = original
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            let availableActions = try await AppAttestation.availableSavedAppAttestationActions(for: credentialIdentifiersAndValidity)
            XCTAssertEqual(availableActions, [.retryAppleAttestationAndRegisterKeyWithSalesforce])
            let result = try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: credentialIdentifiersAndValidity)
            XCTAssertEqual(result, .appAttestKeyRegisteredWithSalesforce)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 0)
            _ = try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: credentialIdentifiersAndValidity)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, original.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, original.clientDataHash)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationOperation, original.attemptId)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 1)
    }

    func test_givenIndependentAcknowledgement_whenSavedSalesforceAcceptanceCompleted_thenLocalCommitIsIdempotentAndEnablesProof() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let acknowledgement = pending(.salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.pending = acknowledgement
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            let first = try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: credentialIdentifiersAndValidity)
            XCTAssertEqual(first, .appAttestKeyRegisteredWithSalesforce)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
            let second = try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: credentialIdentifiersAndValidity)
            XCTAssertEqual(second, .salesforceAppAttestKeyAcceptanceAlreadySaved)
            _ = try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: credentialIdentifiersAndValidity)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 1)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, acknowledgement.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationOperation, acknowledgement.attemptId)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
    }

    func test_givenUnavailableAgain_whenSavedAppleAttestationRetryRuns_thenRetainsExactPendingWithoutRotation() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let original = pending(.appleAttestationServerUnavailable)
        simulatedAppAttestationServices.pending = original
        simulatedAppAttestationServices.unavailableCount = 1
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected provider failure")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .appleAppAttestOrUnderlyingOperationFailed(code: DCError.Code.serverUnavailable.rawValue))
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.keyId, original.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.clientDataHash, original.clientDataHash)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .appleAttestationServerUnavailable)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertNil(simulatedAppAttestationServices.registered)
    }

    func test_givenUnknownRegistration_whenSavedSalesforceAcceptanceCompleted_thenDoesNotReplayRegisterOrAttest() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.registeringAppAttestKeyWithSalesforce)
        let original = simulatedAppAttestationServices.pending
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: self.credentialIdentifiersAndValidity())
            }
            XCTFail("Expected unknown outcome")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .appAttestKeyRegistrationWithSalesforceOutcomeUnknown)
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, original)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
    }

    func test_givenCleanupFailure_whenSavedSalesforceAcceptanceCompletedRepeated_thenRetainsAcknowledgementAndAvoidsRemoteReplay() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = true
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            do {
                _ = try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: credentialIdentifiersAndValidity)
                XCTFail("Expected cleanup failure")
            } catch let error as InternalAppAttestationRecoveryError {
                XCTAssertEqual(error, .keychainAccessFailed(.removeAndVerifyPendingAppAttestKeyRegistration, status: nil))
            }
            XCTAssertNotNil(simulatedAppAttestationServices.registered)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
            simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = false
            let repaired = try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: credentialIdentifiersAndValidity)
            XCTAssertEqual(repaired, .salesforceAppAttestKeyAcceptanceAlreadySaved)
        }
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
    }

    func test_givenDifferentSalesforceHost_whenCapabilitiesRun_thenNoMutationOrProviderAccess() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        let other = AppAttestationCredentialIdentifiersAndValidity(
            credentialIdentifiers: .init(
                domain: "other.invalid",
                consumerKey: "synthetic-client",
                credentialsIdentifier: "other-synthetic-account"
            ),
            requestValidity: .init()
        )
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.availableSavedAppAttestationActions(for: other)
            }
            XCTFail("Expected context rejection")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .appleResultOrSavedAppAttestDataInvalidForRequest)
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
    }

    func test_givenGateOrDeviceUnsupported_whenSavedActionPerformedy_thenNoProviderOrStorageMutation() async throws {
        let errors: [InternalAppAttestationRecoveryError] = [.userAccountManagerAppAttestationDisabled, .appleAppAttestUnsupportedOnDevice]
        for expected in errors {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
            simulatedAppAttestationServices.enabled = expected != .userAccountManagerAppAttestationDisabled
            simulatedAppAttestationServices.supported = expected != .appleAppAttestUnsupportedOnDevice
            do {
                _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                    try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: self.credentialIdentifiersAndValidity())
                }
                XCTFail("Expected gate failure")
            } catch let error as InternalAppAttestationRecoveryError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        }
    }

    func test_givenOwnerInvalidatedAfterAcknowledgement_whenSavedAppleAttestationRetryRuns_thenOnlyLaterOwnerMayCommit() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let old = credentialIdentifiersAndValidity()
        simulatedAppAttestationServices.afterRegister = { old.requestValidity.invalidate() }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            do {
                _ = try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: old)
                XCTFail("Invalidated caller must not succeed")
            } catch let error as InternalAppAttestationRecoveryError {
                XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
            }
            XCTAssertNil(simulatedAppAttestationServices.registered)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
            simulatedAppAttestationServices.afterRegister = nil
            let fresh = self.credentialIdentifiersAndValidity()
            let repaired = try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: fresh)
            XCTAssertEqual(repaired, .appAttestKeyRegisteredWithSalesforce)
        }
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    func test_givenActorRestoredWithAcknowledgement_whenSavedSalesforceAcceptanceCompleted_thenAdoptsDurableStateUnderFreshLifetime() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.salesforceAppAttestKeyAcceptanceSaved)
        let encoded = try JSONEncoder().encode(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: encoded)
        let revision = try XCTUnwrap(simulatedAppAttestationServices.pending?.revision)
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let result = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: self.credentialIdentifiersAndValidity())
        }
        XCTAssertEqual(result, .appAttestKeyRegisteredWithSalesforce)
        XCTAssertGreaterThan(simulatedAppAttestationServices.pendingKeyRegistrationWrites, revision)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    @MainActor
    private func inMemoryTestCredentials() throws -> OAuthCredentials {
        let credentials = try XCTUnwrap(OAuthCredentials(
            identifier: "synthetic-recovery-\(UUID().uuidString)", clientId: "synthetic-client",
            encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        return credentials
    }

    @MainActor
    func test_givenSDKTransientAttempt_whenFactoryInvoked_thenStopInvalidatesIssuedContext() async throws {
        let credentials = try inMemoryTestCredentials()
        let attempt = AuthAttempt()
        AppAttestation.trackAppAttestationLoginAttemptCredentials(attempt, credentials: credentials)
        defer { attempt.invalidate() }
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
            let credentialIdentifiersAndValidity = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            XCTAssertTrue(credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid)
            attempt.invalidate()
            XCTAssertFalse(credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid)
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
        }
    }

    @MainActor
    func test_givenSDKTransientScopeChanges_whenRebound_thenOldChildDiesWithoutCancellingAttempt() async throws {
        let credentials = try inMemoryTestCredentials()
        let attempt = AuthAttempt()
        defer { attempt.invalidate() }
        AppAttestation.trackAppAttestationLoginAttemptCredentials(attempt, credentials: credentials)
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
            let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            credentials.domain = "other.invalid"
            XCTAssertFalse(old.requestValidity.isOriginalRequestValid)
            XCTAssertTrue(attempt.appAttestationRequestValidity.isOriginalRequestValid)
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
            AppAttestation.trackAppAttestationLoginAttemptCredentials(attempt, credentials: credentials)
            let current = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            XCTAssertTrue(current.requestValidity.isOriginalRequestValid)
            XCTAssertNotEqual(old.requestValidity.validityIdentifier, current.requestValidity.validityIdentifier)
        }
    }

    @MainActor
    func test_givenSDKCredentialsScopeSetters_whenChanged_thenEveryOldContextIsInvalidated() async throws {
        for field in ["domain", "clientId", "identifier"] {
            let credentials = try inMemoryTestCredentials()
            let attempt = AuthAttempt()
            defer { attempt.invalidate() }
            AppAttestation.trackAppAttestationLoginAttemptCredentials(attempt, credentials: credentials)
            try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
                let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
                credentials.setValue("replacement-synthetic-value", forKey: field)
                XCTAssertFalse(old.requestValidity.isOriginalRequestValid)
                XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
            }
        }
    }

    @MainActor
    func test_givenSDKAccountCredentialsReplaced_whenSetterFinishes_thenOldContextIsInvalid() async throws {
        let credentials = try inMemoryTestCredentials()
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let account = UserAccount(credentials: credentials)
        AppAttestation.trackAppAttestationAccountCredentials(account)
        defer { AppAttestation.invalidateAppAttestationAccountObject(account) }
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            let replacement = try self.inMemoryTestCredentials()
            account.setValue(replacement, forKey: "credentials")
            XCTAssertTrue(account.credentials === replacement)
            XCTAssertFalse(old.requestValidity.isOriginalRequestValid)
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
        }
    }

    @MainActor
    func test_givenSDKLogoutThenAuthenticatedRenewal_whenFactoryInvoked_thenOldContextCannotRevive() async throws {
        let credentials = try inMemoryTestCredentials()
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let account = UserAccount(credentials: credentials)
        AppAttestation.trackAppAttestationAccountCredentials(account)
        defer { AppAttestation.invalidateAppAttestationAccountObject(account) }
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            AppAttestation.invalidateAppAttestationAccountObject(account)
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
            let attempt = AuthAttempt()
            defer { attempt.invalidate() }
            AppAttestation.trackAppAttestationAccountAfterAuthentication(account, attempt: attempt)
            let current = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            XCTAssertTrue(current.requestValidity.isOriginalRequestValid)
            XCTAssertFalse(old.requestValidity.isOriginalRequestValid)
            attempt.invalidate()
            XCTAssertTrue(current.requestValidity.isOriginalRequestValid)
        }
    }

    @MainActor
    func test_givenCancelledSDKAttempt_whenAccountRenewalArrives_thenCannotIssueAuthority() async throws {
        let credentials = try inMemoryTestCredentials()
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let account = UserAccount(credentials: credentials)
        AppAttestation.trackAppAttestationAccountCredentials(account)
        AppAttestation.invalidateAppAttestationAccountObject(account)
        let attempt = AuthAttempt()
        attempt.invalidate()
        AppAttestation.trackAppAttestationAccountAfterAuthentication(account, attempt: attempt)
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
        }
    }

    @MainActor
    func test_givenCoordinatorAttemptReplaced_whenOldContextRetained_thenParentGuardIsInvalid() async throws {
        let credentials = try inMemoryTestCredentials()
        let coordinator = SFOAuthCoordinator(credentials: credentials)
        let oldAttempt = try XCTUnwrap(coordinator.value(forKey: "authAttempt") as? AuthAttempt)
        AppAttestation.trackAppAttestationLoginAttemptCredentials(oldAttempt, credentials: credentials)
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
            let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            coordinator.setValue(AuthAttempt(), forKey: "authAttempt")
            XCTAssertFalse(old.requestValidity.isOriginalRequestValid)
            XCTAssertTrue(oldAttempt.isInvalidated)
        }
    }
}


extension AppAttestationCoordinatorTests {
    func test_givenSameKeyWithConflictingOperation_whenRepair_thenRejectsWithoutOverwritingEvidence() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let acknowledgement = pending(.salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.pending = acknowledgement
        simulatedAppAttestationServices.registered = .init(attestationId: acknowledgement.requestIdentifiers.attestationId,
            keyId: try XCTUnwrap(acknowledgement.keyId), registrationOperation: UUID(),
            registrationRequestIdentifiers: acknowledgement.requestIdentifiers)
        let original = simulatedAppAttestationServices.registered
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.performSavedAppAttestationAction(.finishSavingSalesforceAppAttestKeyAcceptance, for: self.credentialIdentifiersAndValidity())
            }
            XCTFail("A key match cannot replace another operation's evidence")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .appleResultOrSavedAppAttestDataInvalidForRequest)
        }
        XCTAssertEqual(simulatedAppAttestationServices.registered, original)
        XCTAssertEqual(simulatedAppAttestationServices.pending, acknowledgement)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
    }
}

private final class SimulatedOAuthTokenTransport: SFSDKOAuth2 {
    var requests: [URLRequest] = []

    var responseProvider: ((URLRequest) -> Data)?

    var transportError: Error?

    var statusCode = 200

    override func sendAppAttestationTestTokenRequest(_ request: NSMutableURLRequest,
                                    endpoint: SFSDKOAuthTokenEndpointRequest, retry: Bool,
                                    completion: @escaping (Data, URLResponse, Error?) -> Void) {
        requests.append(request as URLRequest)
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
            XCTFail("Invalid synthetic token request")
            return
        }
        let data = Data("""
        {"access_token":"repaired-synthetic-access","refresh_token":"synthetic-in-memory-refresh",
        "token_type":"Bearer","instance_url":"https://example.invalid",
        "id":"https://example.invalid/id/00D000000000001/005000000000001","issued_at":"1"}
        """.utf8)
        completion(responseProvider?(request as URLRequest) ?? data, response, transportError)
    }
}

private final class OAuthTokenResultCollector: NSObject, SFOAuthCoordinatorDelegate {
    var successes = 0

    var failures = 0

    var errors: [NSError] = []

    var onFailure: (() -> Void)?

    var onSuccess: (() -> Void)?

    func oauthCoordinator(_ coordinator: SFOAuthCoordinator, didBeginAuthenticationWith view: WKWebView) {}

    func oauthCoordinator(_ coordinator: SFOAuthCoordinator, didBeginAuthenticationWith session: ASWebAuthenticationSession) {}

    func oauthCoordinatorDidBeginNativeAuthentication(_ coordinator: SFOAuthCoordinator) {}

    func oauthCoordinatorDidCancelBrowserAuthentication(_ coordinator: SFOAuthCoordinator) {}

    func oauthCoordinatorDidAuthenticate(_ coordinator: SFOAuthCoordinator, authInfo: AuthInfo) {
        successes += 1
        onSuccess?()
    }

    func oauthCoordinator(_ coordinator: SFOAuthCoordinator, didFailWithError error: Error,
                          authInfo: AuthInfo?) {
        failures += 1
        errors.append(error as NSError)
        onFailure?()
    }
}

/* Intercepts every request on this fixture session; no fallback reaches a host. */
private final class SimulatedResourcesResponses: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let accepted = request.httpMethod == "GET" && url.host == "example.invalid"
            && url.path.hasPrefix("/services/data/v")
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer repaired-synthetic-access"
        guard let response = HTTPURLResponse(url: url, statusCode: accepted ? 200 : 403,
                                            httpVersion: nil, headerFields: nil) else { return }
        let data = Data((accepted ? "{\"sobjects\":\"/synthetic/sobjects\"}"
                         : "[{\"errorCode\":\"INSUFFICIENT_ACCESS\"}]").utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class ResourcesTestClient: RestClient {
    var testNetworkSessionIdentifiers: [String] = []

    override func appAttestationTestNetwork(for request: RestRequest) -> Network {
        appAttestationTestNetwork(for: request, identifier: "synthetic-recovery-\(UUID().uuidString)")
    }

    override func appAttestationTestNetwork(for request: RestRequest, identifier: String) -> Network {
        testNetworkSessionIdentifiers.append(identifier)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SimulatedResourcesResponses.self]
        return Network.sharedInstance(withIdentifier: identifier, sessionConfiguration: configuration)
    }

    func removeTestNetworkSessions() {
        for identifier in testNetworkSessionIdentifiers {
            Network.removeSharedInstance(forIdentifier: identifier)
        }
    }
}

extension AppAttestationCoordinatorTests {
    @MainActor
    func test_givenAppAttestRetryWireAfterCodeConsumption_whenSDKDeliversFailure_thenNoReplayPromise() async throws {
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "synthetic-code-boundary",
            clientId: "synthetic-client", encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        credentials.redirectUri = "synthetic://callback"
        let sdk = SalesforceManager.shared
        let originalDPoP = sdk.usesDPoP
        sdk.usesDPoP = false
        defer { sdk.usesDPoP = originalDPoP }
        let coordinator = SFOAuthCoordinator(credentials: credentials)
        coordinator.setValue("synthetic-single-use-code", forKey: "approvalCode")
        coordinator.setValue("synthetic-verifier", forKey: "codeVerifier")
        let transport = SimulatedOAuthTokenTransport()
        transport.statusCode = 400
        var consumed = false
        transport.responseProvider = { _ in
            let wire = consumed ? "invalid_grant" : "app_attest_failed_retry"
            consumed = true
            return Data("{\"error\":\"\(wire)\",\"error_description\":\"synthetic rejection\"}".utf8)
        }
        let delegate = OAuthTokenResultCollector()
        coordinator.delegate = delegate
        coordinator.authClient = transport
        let delivered = expectation(description: "Code boundary failure")
        delegate.onFailure = { delivered.fulfill() }
        coordinator.exchangeApprovalCode(withAttestation: nil)
        await fulfillment(of: [delivered], timeout: 2)
        let error = try XCTUnwrap(delegate.errors.first)
        XCTAssertEqual(error.domain, kSFOAuthErrorDomain)
        XCTAssertEqual(error.userInfo[kSFOAuthError] as? String, "app_attest_failed_retry")
        XCTAssertEqual(AppAttestationOperationError(classifying: error), .failed)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertTrue(consumed)
        XCTAssertNil(credentials.accessToken)
        XCTAssertEqual(delegate.successes, 0)
        XCTAssertEqual(delegate.failures, 1)
    }

    @MainActor
    func test_givenAppAttestRetryWire_whenPublicSwiftRefreshRuns_thenPreservesWrapperTokensAndClassification() async throws {
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "synthetic-refresh-boundary",
            clientId: "synthetic-client", encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        credentials.instanceUrl = URL(string: "https://example.invalid")
        credentials.redirectUri = "synthetic://callback"
        credentials.accessToken = "synthetic-original-access"
        credentials.refreshToken = "synthetic-original-refresh"
        let manager = UserAccountManager.shared
        let originalFactory = manager.authClient
        let enabled = manager.appAttestationEnabled
        let sdk = SalesforceManager.shared
        let originalDPoP = sdk.usesDPoP
        let transport = SimulatedOAuthTokenTransport()
        transport.statusCode = 400
        transport.responseProvider = { _ in
            Data("{\"error\":\"app_attest_failed_retry\",\"error_description\":\"synthetic rejection\"}".utf8)
        }
        manager.authClient = { transport }
        manager.appAttestationEnabled = false
        sdk.usesDPoP = false
        defer {
            manager.authClient = originalFactory
            manager.appAttestationEnabled = enabled
            sdk.usesDPoP = originalDPoP
        }
        do {
            _ = try await manager.refresh(credentials: credentials)
            XCTFail("Expected original SDK refresh failure")
        } catch {
            XCTAssertEqual(AppAttestationOperationError(classifying: error), .failed)
            guard case .refreshFailed(let underlying, let info) = error as? UserAccountManagerError else {
                return XCTFail("Expected preserved UserAccountManagerError wrapper")
            }
            XCTAssertEqual(info.authType, .refresh)
            let delivered = underlying as NSError
            XCTAssertEqual(delivered.domain, kSFOAuthErrorDomain)
            XCTAssertEqual(delivered.userInfo[kSFOAuthError] as? String, "app_attest_failed_retry")
            XCTAssertEqual(delivered.userInfo[AppAttestation.operationErrorCategoryKey] as? String, "failed")
        }
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(credentials.accessToken, "synthetic-original-access")
        XCTAssertEqual(credentials.refreshToken, "synthetic-original-refresh")
        let request = try XCTUnwrap(transport.requests.first)
        let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(body.contains("attestation="))
    }

    @MainActor
    func test_givenRefreshTokenRotatedBeforeLostResponse_whenPublicRefreshFails_thenNoAttestationRetryPromise() async throws {
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "synthetic-rotation-boundary",
            clientId: "synthetic-client", encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        credentials.instanceUrl = URL(string: "https://example.invalid")
        credentials.redirectUri = "synthetic://callback"
        credentials.refreshToken = "synthetic-initial-refresh"
        let manager = UserAccountManager.shared
        let factory = manager.authClient
        let enabled = manager.appAttestationEnabled
        let dpop = SalesforceManager.shared.usesDPoP
        let transport = SimulatedOAuthTokenTransport()
        var remoteRotated = false
        transport.responseProvider = { _ in
            remoteRotated = true
            return Data("{\"refresh_token\":\"synthetic-rotated-refresh\"}".utf8)
        }
        transport.transportError = URLError(.timedOut)
        manager.authClient = { transport }
        manager.appAttestationEnabled = false
        SalesforceManager.shared.usesDPoP = false
        defer {
            manager.authClient = factory
            manager.appAttestationEnabled = enabled
            SalesforceManager.shared.usesDPoP = dpop
        }
        do {
            _ = try await manager.refresh(credentials: credentials)
            XCTFail("Expected lost OAuth response")
        } catch {
            XCTAssertNil(AppAttestationOperationError(classifying: error))
            guard case .refreshFailed = error as? UserAccountManagerError else {
                return XCTFail("Original OAuth error wrapper must survive")
            }
        }
        XCTAssertTrue(remoteRotated)
        XCTAssertEqual(credentials.refreshToken, "synthetic-initial-refresh")
        XCTAssertEqual(transport.requests.count, 1)
    }

    @MainActor
    func test_givenTransientAssertionProviderFailure_whenSamePublicMethodRepeats_thenUsesNewAppleAssertionInputs() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        simulatedAppAttestationServices.appleAssertionError = DCError(.serverUnavailable)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTFail("Expected supported assertion retry")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            simulatedAppAttestationServices.appleAssertionError = nil
            _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 2)
            XCTAssertNotEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.1, simulatedAppAttestationServices.appleAssertionInputs.last?.1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    @MainActor
    func test_givenMissingSDKIdentity_whenRequiredMethodRuns_thenFailsWithoutInventedAction() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.deviceId = ""
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Missing SDK identity has no app configuration correction")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
        }
    }

    @MainActor
    func test_givenDetachedCredentialsWithoutReplacement_whenRequiredMethodRuns_thenCannotInventCurrentAccountAction() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            let detached = try XCTUnwrap(OAuthCredentials(identifier: credentials.identifier,
                clientId: credentials.clientId, encrypted: false, storageType: .none))
            detached.domain = credentials.domain
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: detached)
                XCTFail("A matching string cannot manufacture a supported replacement binding")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        }
    }

    @MainActor
    func test_givenSharedGateToggles_whenRequiredPublicMethodsRun_thenPreservesPendingAndRegisteredState() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        simulatedAppAttestationServices.enabledSource = { UserAccountManager.shared.appAttestationEnabled }
        let enabled = UserAccountManager.shared.appAttestationEnabled
        defer { UserAccountManager.shared.appAttestationEnabled = enabled }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for (index, value) in [false, true, false, true].enumerated() {
                UserAccountManager.shared.appAttestationEnabled = value
                if value {
                    if index == 1 { try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials) }
                    else { _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials) }
                } else {
                    let retained = simulatedAppAttestationServices.pending
                    let registered = simulatedAppAttestationServices.registered
                    let completedActions = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts
                    do {
                        try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                        XCTFail("Expected required enablement action")
                    } catch let error as AppAttestationOperationError {
                        XCTAssertEqual(error, .actionRequired(.enableAppAttestation))
                    }
                    XCTAssertEqual(simulatedAppAttestationServices.pending, retained)
                    XCTAssertEqual(simulatedAppAttestationServices.registered, registered)
                    XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, completedActions)
                }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        }
    }

    @MainActor
    private func withSDKTrackedAppAttestationCredentials(_ simulatedAppAttestationServices: SimulatedAppAttestationServices,
                                operation: @MainActor (OAuthCredentials) async throws -> Void) async throws {
        let credentials = try XCTUnwrap(OAuthCredentials(identifier: "synthetic-account",
            clientId: "synthetic-client", encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        let attempt = AuthAttempt()
        AppAttestation.trackAppAttestationLoginAttemptCredentials(attempt, credentials: credentials)
        defer { attempt.invalidate() }
        try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await operation(credentials)
            }
        }
    }

    /// Checks that a fresh login can continue compatible app registration
    /// after the preceding login's credential identifier has changed.
    @MainActor
    func test_givenPendingAppleAttestation_whenNewLoginPreparesOptionalParameter_thenReusesKeyAndHash() async throws {
        try await assertOptionalPreparationResumesPendingKeyRegistration(
            fromCredentialIdentifier: "synthetic-previous-login",
            useAccountlessAPI: false
        )
    }

    /// Checks compatible continuation from an account-less App Attestation
    /// call into normal SDK credential-bound preparation.
    @MainActor
    func test_givenAccountlessPendingAppleAttestation_whenSDKCredentialsPrepareParameter_thenReusesKeyAndHash() async throws {
        try await assertOptionalPreparationResumesPendingKeyRegistration(
            fromCredentialIdentifier: nil,
            useAccountlessAPI: false
        )
    }

    /// Checks compatible continuation from a credential-bound call into the
    /// public account-less App Attestation method.
    @MainActor
    func test_givenCredentialBoundPendingAppleAttestation_whenAccountlessMethodPreparesParameter_thenReusesKeyAndHash() async throws {
        try await assertOptionalPreparationResumesPendingKeyRegistration(
            fromCredentialIdentifier: "synthetic-previous-login",
            useAccountlessAPI: true
        )
    }

    /// Checks optional preparation against restored app registration data
    /// whose original SDK credential identifier differs from the new call.
    ///
    /// - Parameter fromCredentialIdentifier: Original Mobile SDK credential
    /// identifier, or nil for a saved account-less call.
    /// - Parameter useAccountlessAPI: Whether the new call uses the public
    /// host/client-ID method instead of normal SDK credential preparation.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertOptionalPreparationResumesPendingKeyRegistration(
        fromCredentialIdentifier: String?,
        useAccountlessAPI: Bool
    ) async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let original = PendingAppleAppAttestKeyRegistration(
            requestIdentifiers: requestIdentifiers(account: fromCredentialIdentifier),
            attemptId: UUID(),
            keyId: "retained-synthetic-key",
            clientDataHash: Data(repeating: 7, count: 32),
            phase: .appleAttestationServerUnavailable
        )
        simulatedAppAttestationServices.pending = try JSONDecoder().decode(
            PendingAppleAppAttestKeyRegistration.self,
            from: JSONEncoder().encode(original)
        )
        let wasEnabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = wasEnabled }

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            let parameter: String?
            if useAccountlessAPI {
                parameter = await AppAttestation.attestationIfEnabled(
                    for: credentials.domain,
                    consumerKey: credentials.clientId
                )
            } else {
                parameter = await AppAttestation.attestationIfEnabled(
                    for: credentials,
                    isOriginalRequestValid: { true }
                )
            }
            XCTAssertNotNil(parameter)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        if let input = simulatedAppAttestationServices.appleAttestationInputs.first {
            XCTAssertEqual(input.0, original.keyId)
            XCTAssertEqual(input.1, original.clientDataHash)
        }
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, original.keyId)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks that normal OAuth code exchange includes the parameter obtained
    /// by continuing a preceding login's compatible registration.
    @MainActor
    func test_givenPreviousLoginPendingAppleAttestation_whenCodeExchangeBegins_thenIncludesRecoveredParameterAndUsableCredentials() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(at: .appleAttestationServerUnavailable)
    }

    /// Checks normal login resends a saved Salesforce registration whose
    /// response was lost, then uses the resulting attestation parameter.
    @MainActor
    func test_givenLostSalesforceRegistrationResponse_whenNewLoginExchangesCode_thenIncludesParameterAndUsableCredentials() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(at: .registeringAppAttestKeyWithSalesforce)
    }

    /// Checks a fresh login retires unknown Apple key generation and obtains
    /// usable credentials through normal Salesforce OAuth preparation.
    @MainActor
    func test_givenUnknownAppleKeyGeneration_whenNewLoginExchangesCode_thenRegistersFreshKeyAndIncludesParameter() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .generatingAppleAppAttestKey,
            generatingFreshKey: true
        )
    }

    /// Checks normal login retires an unknown Apple attestation result and
    /// sends a parameter generated with a newly registered key.
    @MainActor
    func test_givenUnknownAppleAttestation_whenNewLoginExchangesCode_thenRegistersFreshKeyAndIncludesParameter() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .requestingAppleAttestationObject,
            generatingFreshKey: true
        )
    }

    /// Checks normal login retires a pending Apple-rejected key and receives
    /// usable credentials after registering a fresh key with Salesforce.
    @MainActor
    func test_givenRejectedPendingAppleKey_whenNewLoginExchangesCode_thenRegistersFreshKeyAndIncludesParameter() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAppAttestKeyRejected,
            generatingFreshKey: true
        )
    }

    /// Checks normal login retires an unusable Salesforce-accepted key and
    /// includes a parameter from a newly registered key in its token request.
    @MainActor
    func test_givenUnusableAcceptedAppleKey_whenNewLoginExchangesCode_thenRegistersReplacementAndIncludesParameter() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: nil,
            generatingFreshKey: true
        )
    }

    /// Checks normal code exchange completes a saved registration step and
    /// yields credentials usable for an authenticated SDK request.
    ///
    /// - Parameter phase: Saved pending step for login, or nil for an unusable
    /// Salesforce-accepted key without a pending replacement.
    /// - Parameter generatingFreshKey: Whether preparation must generate
    /// exactly one fresh Apple App Attest key.
    /// - Parameter incompatibleRequestIdentifiers: Saved identifiers that must
    /// be replaced, or nil to continue compatible saved progress.
    /// - Parameter appleUnavailable: Whether the fresh Apple attestation
    /// request returns serverUnavailable and OAuth continues without
    /// attestation.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertCodeExchangeRecoversSavedRegistration(
        at phase: PendingAppleAppAttestKeyRegistration.SavedStep?,
        generatingFreshKey: Bool = false,
        incompatibleRequestIdentifiers: AppAttestationRequestIdentifiers? = nil,
        appleUnavailable: Bool = false
    ) async throws {
        let simulatedAppAttestationServices: SimulatedAppAttestationServices
        if let phase {
            simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                at: phase,
                savedRequestIdentifiers: incompatibleRequestIdentifiers
            )
        } else {
            simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        }
        simulatedAppAttestationServices.unavailableCount = appleUnavailable ? 1 : 0
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        let retiredAppAttestKeyDetails = simulatedAppAttestationServices.registered
        let originalRequestIdentifiers = try XCTUnwrap(
            savedPendingKeyRegistration?.requestIdentifiers ?? retiredAppAttestKeyDetails?.registrationRequestIdentifiers
        )
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        let sdk = SalesforceManager.shared
        let usedDPoP = sdk.usesDPoP
        manager.appAttestationEnabled = true
        sdk.usesDPoP = false
        defer {
            manager.appAttestationEnabled = wasEnabled
            sdk.usesDPoP = usedDPoP
        }

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            credentials.redirectUri = "synthetic://callback"
            let coordinator = SFOAuthCoordinator(credentials: credentials)
            coordinator.setValue(AuthAttempt(), forKey: "authAttempt")
            coordinator.setValue("synthetic-single-use-code", forKey: "approvalCode")
            coordinator.setValue("synthetic-verifier", forKey: "codeVerifier")
            defer { coordinator.setValue(nil, forKey: "authAttempt") }
            let transport = SimulatedOAuthTokenTransport()
            let delegate = OAuthTokenResultCollector()
            let delivered = expectation(description: "Normal code-exchange result")
            delegate.onSuccess = { delivered.fulfill() }
            delegate.onFailure = {
                XCTFail("Expected the controlled successful token response")
                delivered.fulfill()
            }
            coordinator.delegate = delegate
            coordinator.authClient = transport

            coordinator.beginTokenEndpointFlow()
            await fulfillment(of: [delivered], timeout: 3)

            XCTAssertEqual(transport.requests.count, 1)
            if appleUnavailable {
                try assertNoAttestationParameter(in: XCTUnwrap(transport.requests.first))
            } else {
                try assertRecoveredParameter(in: XCTUnwrap(transport.requests.first))
            }
            XCTAssertEqual(delegate.successes, 1)
            XCTAssertEqual(delegate.failures, 0)
            XCTAssertEqual(credentials.accessToken, "repaired-synthetic-access")

            // Use the resulting credentials through the actual authenticated
            // REST request path; its transport is fully intercepted.
            let account = UserAccount(credentials: credentials)
            let client = ResourcesTestClient(appAttestationTestUser: account)
            defer { client.removeTestNetworkSessions() }
            let resources = client.request(forResources: nil)
            XCTAssertTrue(resources.requiresAuthentication)
            let response = try await client.send(request: resources)
            XCTAssertEqual((response.urlResponse as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertNotNil(try response.asJson() as? [String: String])
            if incompatibleRequestIdentifiers != nil {
                try assertIncompatibleRegistrationWasReplaced(
                    simulatedAppAttestationServices,
                    savedPendingKeyRegistration: XCTUnwrap(savedPendingKeyRegistration),
                    appleUnavailable: appleUnavailable
                )
                return
            }
            if phase == .appleAttestationServerUnavailable {
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, savedPendingKeyRegistration?.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, savedPendingKeyRegistration?.clientDataHash)
            } else if generatingFreshKey {
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, "synthetic-key-1")
            } else {
                XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
            }
            let registration = try XCTUnwrap(simulatedAppAttestationServices.salesforceAppAttestKeyInputs.first)
            if generatingFreshKey {
                XCTAssertTrue(registration.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(for: originalRequestIdentifiers))
                XCTAssertEqual(registration.appAttestKeyIdentifier, "synthetic-key-1")
                XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, savedPendingKeyRegistration?.attemptId ?? retiredAppAttestKeyDetails?.registrationOperation)
            } else {
                XCTAssertEqual(registration.requestIdentifiers, originalRequestIdentifiers)
                XCTAssertEqual(registration.appAttestKeyIdentifier, savedPendingKeyRegistration?.keyId)
            }
            XCTAssertEqual(registration.base64AppleAttestationObject, Data([1, 2, 3]).base64EncodedString())
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, generatingFreshKey ? 1 : 0)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, generatingFreshKey ? 2 : 1)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks the shared production refresh implementation prepares and sends
    /// a parameter from a preceding login's compatible registration.
    @available(*, deprecated, message: "Exercises the shared SFOAuthSessionRefresher implementation used by the central refresh coordinator.")
    @MainActor
    func test_givenPreviousLoginPendingAppleAttestation_whenRefreshBegins_thenIncludesRecoveredParameter() async throws {
        try await assertRefreshIncludesRecoveredParameter(at: .appleAttestationServerUnavailable)
    }

    /// Checks shared refresh resends saved Salesforce registration before
    /// preparing the token request's attestation parameter.
    @available(*, deprecated, message: "Exercises the shared production SFOAuthSessionRefresher implementation.")
    @MainActor
    func test_givenLostSalesforceRegistrationResponse_whenRefreshBegins_thenIncludesRecoveredParameter() async throws {
        try await assertRefreshIncludesRecoveredParameter(at: .registeringAppAttestKeyWithSalesforce)
    }

    /// Checks shared refresh includes a parameter after a saved registration
    /// step, preserving its controlled OAuth rejection and credentials.
    ///
    /// - Parameter phase: Saved registration step restored for refresh.
    /// - Parameter incompatibleRequestIdentifiers: Saved identifiers that must
    /// be replaced, or nil to continue compatible saved progress.
    /// - Parameter appleUnavailable: Whether the fresh Apple attestation
    /// request returns serverUnavailable and OAuth continues without
    /// attestation.
    ///
    /// This is intended for testing purposes only.
    @available(*, deprecated, message: "Exercises the shared production SFOAuthSessionRefresher implementation.")
    @MainActor
    private func assertRefreshIncludesRecoveredParameter(
        at phase: PendingAppleAppAttestKeyRegistration.SavedStep,
        incompatibleRequestIdentifiers: AppAttestationRequestIdentifiers? = nil,
        appleUnavailable: Bool = false
    ) async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            at: phase,
            savedRequestIdentifiers: incompatibleRequestIdentifiers
        )
        simulatedAppAttestationServices.unavailableCount = appleUnavailable ? 1 : 0
        let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        let manager = UserAccountManager.shared
        let originalFactory = manager.authClient
        let wasEnabled = manager.appAttestationEnabled
        let sdk = SalesforceManager.shared
        let usedDPoP = sdk.usesDPoP
        let transport = SimulatedOAuthTokenTransport()
        transport.statusCode = 400
        transport.responseProvider = { _ in
            Data("{\"error\":\"invalid_grant\",\"error_description\":\"synthetic rejection\"}".utf8)
        }
        manager.authClient = { transport }
        manager.appAttestationEnabled = true
        sdk.usesDPoP = false
        defer {
            manager.authClient = originalFactory
            manager.appAttestationEnabled = wasEnabled
            sdk.usesDPoP = usedDPoP
        }

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            credentials.refreshToken = "synthetic-original-refresh"
            credentials.redirectUri = "synthetic://callback"
            credentials.instanceUrl = URL(string: "https://example.invalid")
            let account = UserAccount(credentials: credentials)
            let authentication = AuthAttempt()
            AppAttestation.trackAppAttestationAccountAfterAuthentication(account, attempt: authentication)
            defer {
                authentication.invalidate()
                AppAttestation.invalidateAppAttestationAccountObject(account)
            }
            let refresher = SFOAuthSessionRefresher(credentials: credentials)
            // Keep SFOAuthSessionRefresher alive through its test callbacks.
            // This lifetime control is intended for testing purposes only.
            defer { withExtendedLifetime(refresher) {} }
            let delivered = expectation(description: "Normal refresh result")
            await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
                refresher.refreshSession(completion: { _ in
                    XCTFail("Expected the controlled OAuth rejection")
                    delivered.fulfill()
                }, error: { error in
                    XCTAssertEqual((error as NSError).domain, kSFOAuthErrorDomain)
                    XCTAssertEqual((error as NSError).code, Int(kSFOAuthErrorInvalidGrant))
                    XCTAssertNil(AppAttestationOperationError(classifying: error))
                    delivered.fulfill()
                })
                await fulfillment(of: [delivered], timeout: 3)
            }

            XCTAssertEqual(transport.requests.count, 1)
            if appleUnavailable {
                try assertNoAttestationParameter(in: XCTUnwrap(transport.requests.first))
            } else {
                try assertRecoveredParameter(in: XCTUnwrap(transport.requests.first))
            }
            XCTAssertEqual(credentials.refreshToken, "synthetic-original-refresh")
            if incompatibleRequestIdentifiers != nil {
                try assertIncompatibleRegistrationWasReplaced(
                    simulatedAppAttestationServices,
                    savedPendingKeyRegistration: savedPendingKeyRegistration,
                    appleUnavailable: appleUnavailable
                )
                return
            }
            if phase == .appleAttestationServerUnavailable {
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, savedPendingKeyRegistration.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, savedPendingKeyRegistration.clientDataHash)
            } else {
                XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
            }
            let registration = try XCTUnwrap(simulatedAppAttestationServices.salesforceAppAttestKeyInputs.first)
            XCTAssertEqual(registration.requestIdentifiers, savedPendingKeyRegistration.requestIdentifiers)
            XCTAssertEqual(registration.appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
            XCTAssertEqual(registration.base64AppleAttestationObject, Data([1, 2, 3]).base64EncodedString())
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks login replaces incompatible saved Apple App Attest key
    /// registration data and sends a fresh Salesforce attestation parameter.
    @MainActor
    func test_givenPendingStaleDeviceIdentifier_whenLoginBegins_thenIncludesFreshParameterAndRemovesOldAttempt() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAttestationServerUnavailable,
            generatingFreshKey: true,
            incompatibleRequestIdentifiers: requestIdentifiers(sdkDeviceIdentifier: "old-device"),
            appleUnavailable: false
        )
    }

    /// Checks login replaces incompatible saved Apple App Attest key
    /// registration data and continues without attestation when Apple is
    /// unavailable.
    @MainActor
    func test_givenPendingStaleDeviceIdentifier_whenLoginBegins_thenContinuesWithoutParameterWhenAppleUnavailable() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAttestationServerUnavailable,
            generatingFreshKey: true,
            incompatibleRequestIdentifiers: requestIdentifiers(sdkDeviceIdentifier: "old-device"),
            appleUnavailable: true
        )
    }

    /// Checks refresh replaces incompatible saved Apple App Attest key
    /// registration data and sends a fresh Salesforce attestation parameter.
    @available(*, deprecated, message: "Exercises shared production SFOAuthSessionRefresher.")
    @MainActor
    func test_givenPendingStaleDeviceIdentifier_whenRefreshBegins_thenIncludesFreshParameterAndRemovesOldAttempt() async throws {
        try await assertRefreshIncludesRecoveredParameter(
            at: .appleAttestationServerUnavailable,
            incompatibleRequestIdentifiers: requestIdentifiers(sdkDeviceIdentifier: "old-device"),
            appleUnavailable: false
        )
    }

    /// Checks refresh replaces incompatible saved Apple App Attest key
    /// registration data and continues without attestation when Apple is
    /// unavailable.
    @available(*, deprecated, message: "Exercises shared production SFOAuthSessionRefresher.")
    @MainActor
    func test_givenPendingStaleDeviceIdentifier_whenRefreshBegins_thenContinuesWithoutParameterWhenAppleUnavailable() async throws {
        try await assertRefreshIncludesRecoveredParameter(
            at: .appleAttestationServerUnavailable,
            incompatibleRequestIdentifiers: requestIdentifiers(sdkDeviceIdentifier: "old-device"),
            appleUnavailable: true
        )
    }

    /// Checks login replaces incompatible saved Apple App Attest key
    /// registration data and sends a fresh Salesforce attestation parameter.
    @MainActor
    func test_givenPendingDifferentSalesforceHost_whenLoginBegins_thenIncludesFreshParameterAndRemovesOldAttempt() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAttestationServerUnavailable,
            generatingFreshKey: true,
            incompatibleRequestIdentifiers: requestIdentifiers(domain: "old.invalid"),
            appleUnavailable: false
        )
    }

    /// Checks login replaces incompatible saved Apple App Attest key
    /// registration data and continues without attestation when Apple is
    /// unavailable.
    @MainActor
    func test_givenPendingDifferentSalesforceHost_whenLoginBegins_thenContinuesWithoutParameterWhenAppleUnavailable() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAttestationServerUnavailable,
            generatingFreshKey: true,
            incompatibleRequestIdentifiers: requestIdentifiers(domain: "old.invalid"),
            appleUnavailable: true
        )
    }

    /// Checks refresh replaces incompatible saved Apple App Attest key
    /// registration data and sends a fresh Salesforce attestation parameter.
    @available(*, deprecated, message: "Exercises shared production SFOAuthSessionRefresher.")
    @MainActor
    func test_givenPendingDifferentSalesforceHost_whenRefreshBegins_thenIncludesFreshParameterAndRemovesOldAttempt() async throws {
        try await assertRefreshIncludesRecoveredParameter(
            at: .appleAttestationServerUnavailable,
            incompatibleRequestIdentifiers: requestIdentifiers(domain: "old.invalid"),
            appleUnavailable: false
        )
    }

    /// Checks refresh replaces incompatible saved Apple App Attest key
    /// registration data and continues without attestation when Apple is
    /// unavailable.
    @available(*, deprecated, message: "Exercises shared production SFOAuthSessionRefresher.")
    @MainActor
    func test_givenPendingDifferentSalesforceHost_whenRefreshBegins_thenContinuesWithoutParameterWhenAppleUnavailable() async throws {
        try await assertRefreshIncludesRecoveredParameter(
            at: .appleAttestationServerUnavailable,
            incompatibleRequestIdentifiers: requestIdentifiers(domain: "old.invalid"),
            appleUnavailable: true
        )
    }

    /// Checks login replaces incompatible saved Apple App Attest key
    /// registration data and sends a fresh Salesforce attestation parameter.
    @MainActor
    func test_givenPendingDifferentSalesforceOAuthClientID_whenLoginBegins_thenIncludesFreshParameterAndRemovesOldAttempt() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAttestationServerUnavailable,
            generatingFreshKey: true,
            incompatibleRequestIdentifiers: requestIdentifiers(client: "old-client"),
            appleUnavailable: false
        )
    }

    /// Checks login replaces incompatible saved Apple App Attest key
    /// registration data and continues without attestation when Apple is
    /// unavailable.
    @MainActor
    func test_givenPendingDifferentSalesforceOAuthClientID_whenLoginBegins_thenContinuesWithoutParameterWhenAppleUnavailable() async throws {
        try await assertCodeExchangeRecoversSavedRegistration(
            at: .appleAttestationServerUnavailable,
            generatingFreshKey: true,
            incompatibleRequestIdentifiers: requestIdentifiers(client: "old-client"),
            appleUnavailable: true
        )
    }

    /// Checks refresh replaces incompatible saved Apple App Attest key
    /// registration data and sends a fresh Salesforce attestation parameter.
    @available(*, deprecated, message: "Exercises shared production SFOAuthSessionRefresher.")
    @MainActor
    func test_givenPendingDifferentSalesforceOAuthClientID_whenRefreshBegins_thenIncludesFreshParameterAndRemovesOldAttempt() async throws {
        try await assertRefreshIncludesRecoveredParameter(
            at: .appleAttestationServerUnavailable,
            incompatibleRequestIdentifiers: requestIdentifiers(client: "old-client"),
            appleUnavailable: false
        )
    }

    /// Checks refresh replaces incompatible saved Apple App Attest key
    /// registration data and continues without attestation when Apple is
    /// unavailable.
    @available(*, deprecated, message: "Exercises shared production SFOAuthSessionRefresher.")
    @MainActor
    func test_givenPendingDifferentSalesforceOAuthClientID_whenRefreshBegins_thenContinuesWithoutParameterWhenAppleUnavailable() async throws {
        try await assertRefreshIncludesRecoveredParameter(
            at: .appleAttestationServerUnavailable,
            incompatibleRequestIdentifiers: requestIdentifiers(client: "old-client"),
            appleUnavailable: true
        )
    }

    /// Checks a token request omits the Salesforce attestation parameter.
    ///
    /// - Parameter request: Token request built by the production OAuth path.
    ///
    /// This is intended for testing purposes only.
    private func assertNoAttestationParameter(in request: URLRequest) throws {
        let body = try XCTUnwrap(String(data: request.httpBody ?? Data(), encoding: .utf8))
        var form = URLComponents()
        form.percentEncodedQuery = body
        XCTAssertNil(form.queryItems?.first { $0.name == "attestation" })
    }

    /// Checks replacement uses only current request identifiers and removes
    /// the incompatible pending attempt before requesting Apple attestation.
    ///
    /// - Parameter simulatedAppAttestationServices: Controlled Apple,
    /// Salesforce and Keychain functions used by this test.
    /// - Parameter savedPendingKeyRegistration: Incompatible saved attempt
    /// that must not be continued or sent to Salesforce.
    /// - Parameter appleUnavailable: Whether the new attempt stops after Apple
    /// returns serverUnavailable instead of completing registration.
    ///
    /// This is intended for testing purposes only.
    private func assertIncompatibleRegistrationWasReplaced(
        _ simulatedAppAttestationServices: SimulatedAppAttestationServices,
        savedPendingKeyRegistration: PendingAppleAppAttestKeyRegistration,
        appleUnavailable: Bool
    ) throws {
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, "synthetic-key-1")
        XCTAssertNotEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, savedPendingKeyRegistration.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, appleUnavailable ? 0 : 1)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, appleUnavailable ? 1 : 2)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, appleUnavailable ? 0 : 1)
        if appleUnavailable {
            let replacement = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertNotEqual(replacement.attemptId, savedPendingKeyRegistration.attemptId)
            XCTAssertTrue(replacement.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(for: requestIdentifiers()))
            XCTAssertEqual(replacement.phase, .appleAttestationServerUnavailable)
            XCTAssertNil(simulatedAppAttestationServices.registered)
        } else {
            XCTAssertNil(simulatedAppAttestationServices.pending)
            let accepted = try XCTUnwrap(simulatedAppAttestationServices.registered)
            XCTAssertEqual(accepted.keyId, "synthetic-key-1")
            XCTAssertNotEqual(accepted.registrationOperation, savedPendingKeyRegistration.attemptId)
            XCTAssertTrue(try XCTUnwrap(accepted.registrationRequestIdentifiers)
                .matchesAppAttestKeyRegistrationWithSalesforce(for: requestIdentifiers()))
        }
    }

    /// Checks explicit registration removes a stale-device accepted-key
    /// association even when no unfinished registration exists.
    @MainActor
    func test_givenStaleAcceptedKeyWithoutPendingAttempt_whenRegistrationRuns_thenRegistersForCurrentDevice() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(
            attestationId: "old-device", keyId: "old-accepted-key"
        )
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
        }
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.attestationId, "synthetic-device")
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
    }

    /// Checks optional preparation removes only a stale accepted-device
    /// association and continues compatible saved Apple serverUnavailable
    /// inputs.
    @MainActor
    func test_givenStaleAcceptedKeyAndCompatiblePending_whenOptionalPreparationRuns_thenKeepsPendingKeyAndHash() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
        let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.registered = .init(attestationId: "old-device", keyId: "old-key")
        let coordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        _ = try await coordinator.attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, savedPendingKeyRegistration.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, savedPendingKeyRegistration.clientDataHash)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks optional preparation removes stale accepted-device details with
    /// no pending attempt and registers a key for the current SDK device.
    @MainActor
    func test_givenStaleAcceptedKeyWithoutPending_whenOptionalPreparationRuns_thenRegistersCurrentDevice() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "old-device", keyId: "old-key")
        let coordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        _ = try await coordinator.attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.registered?.attestationId, "synthetic-device")
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks an invalid SDK request cannot remove a stale-device association.
    @MainActor
    func test_givenStaleAcceptedKey_whenOriginalRequestInvalid_thenPreservesAssociation() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let expected = AppAttestation.AttestationKeychainItem(attestationId: "old-device", keyId: "old-key")
        simulatedAppAttestationServices.registered = expected
        let coordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure {
            try await coordinator.attestationObject(for: self.requestIdentifiers(), isOriginalRequestValid: { false })
        }
        XCTAssertEqual(simulatedAppAttestationServices.registered, expected)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
    }

    /// Checks temporary failures reading pending data return retry even when
    /// the first failure-classification reads also fail, then registration
    /// succeeds.
    @MainActor
    func test_givenTemporaryPendingReads_whenRegistrationRepeats_thenReturnsRetryAndRecovers() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 4
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled first-call failure")
                }
            catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 0
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
        }
    }

    /// Checks a temporary accepted-key read failure can be retried through
    /// assertion-only preparation without registering or replacing a key.
    @MainActor
    func test_givenTemporaryAcceptedKeyRead_whenAssertionMethodRepeats_thenReturnsRetryAndGeneratesParameter() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "accepted-key")
        simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = 1
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTFail("Expected the controlled read failure")
            }
            catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = nil
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
    }

    /// Checks failure to remove a newly saved key-generation step permits
    /// another registration call once Keychain removal is available.
    @MainActor
    func test_givenInitialAttemptRemovalFailure_whenRegistrationRepeats_thenReturnsRetryAndRecovers() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.failInitialPendingWriteAfterSaving = true
        simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled first-call failure")
                }
            catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks temporary Salesforce challenge failures permit another
    /// explicit registration call using the saved Apple key identifier.
    @MainActor
    func test_givenTemporarySalesforceChallengeHTTPResponse_whenRegistrationRepeats_thenReturnsRetryAndReusesKey() async throws {
        for status in [200, 408, 425] {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: status, httpVersion: nil, headerFields: nil))
            simulatedAppAttestationServices.challengeError = RestClientError.apiFailed(
                response: nil, underlyingError: URLError(status == 200 ? .networkConnectionLost : .badServerResponse), urlResponse: response
            )
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled first-call failure")
                }
                catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
                let savedKey = simulatedAppAttestationServices.pending?.keyId
                simulatedAppAttestationServices.challengeError = nil
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, savedKey)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            }
        }
    }

    /// Checks an authoritative Salesforce challenge rejection remains failed
    /// even when its wrapped transport error is a timeout.
    @MainActor
    func test_givenDefinitiveChallengeHTTPRejectionWrappingTimeout_whenRegistrationRuns_thenReturnsFailed() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: 400, httpVersion: nil, headerFields: nil))
        simulatedAppAttestationServices.challengeError = RestClientError.apiFailed(
            response: nil, underlyingError: URLError(.timedOut), urlResponse: response
        )
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled first-call failure")
                }
            catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
        }
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
    }

    /// Checks both pre-Apple saved steps remain retryable after a failed
    /// write that prevented Apple attestation from starting.
    @MainActor
    func test_givenAppleStartWriteFails_whenRegistrationRepeats_thenReusesExactSavedKeyAndHash() async throws {
        for phase in [PendingAppleAppAttestKeyRegistration.SavedStep.appleAttestationServerUnavailable,
                      .appleAppAttestKeyAndSalesforceChallengeHashSaved] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(at: phase)
            let saved = try XCTUnwrap(simulatedAppAttestationServices.pending)
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled start-write failure")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
                XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
                simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, saved.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, saved.clientDataHash)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            }
        }
    }

    /// Checks an older saved serverUnavailable step cannot conceal a newer
    /// unknown Apple outcome or cause the same Apple attestKey call to repeat.
    @MainActor
    func test_givenAppleResultWriteRestoresOlderUnavailableStep_whenStorageRecovers_thenRetiresUncertainKey() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
        let saved = try XCTUnwrap(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.afterApple = {
            simulatedAppAttestationServices.pendingTransform = { _ in saved }
        }
        defer { simulatedAppAttestationServices.afterApple = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled Apple result verification failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            simulatedAppAttestationServices.afterApple = nil
            simulatedAppAttestationServices.pendingTransform = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, saved.keyId)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.last?.0, "synthetic-key-1")
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        }
    }

    /// Checks an older saved Apple attestation object permits the identical
    /// Salesforce registration request after its response could not be saved.
    @MainActor
    func test_givenSalesforceResultWriteRestoresOlderObjectStep_whenStorageRecovers_thenResendsExactRequest() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(at: .appleAttestationObjectSaved)
        let saved = try XCTUnwrap(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.afterRegister = {
            simulatedAppAttestationServices.pendingTransform = { _ in saved }
        }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled Salesforce result verification failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            simulatedAppAttestationServices.afterRegister = nil
            simulatedAppAttestationServices.pendingTransform = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
            for values in simulatedAppAttestationServices.salesforceAppAttestKeyInputs {
                XCTAssertEqual(values.requestIdentifiers, saved.requestIdentifiers)
                XCTAssertEqual(values.appAttestKeyIdentifier, saved.keyId)
                XCTAssertEqual(values.base64AppleAttestationObject, saved.attestation?.base64EncodedString())
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        }
    }

    /// Checks verified saved progress can be reread on a new registration
    /// call without delivering a result prepared for the earlier saved values.
    @MainActor
    func test_givenSavedRegistrationProgressChanges_whenMethodRepeats_thenContinuesVerifiedSavedObject() async throws {
        for changesAttempt in [false, true] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
            simulatedAppAttestationServices.afterApple = {
                guard var pending = simulatedAppAttestationServices.pending else { return XCTFail("Missing saved attempt") }
                if changesAttempt {
                    pending = PendingAppleAppAttestKeyRegistration(
                        requestIdentifiers: pending.requestIdentifiers, attemptId: UUID(),
                        keyId: "advanced-key", clientDataHash: pending.clientDataHash,
                        phase: .appleAttestationObjectSaved, attestation: Data([1, 2, 3])
                    )
                } else {
                    pending.revision += 1
                    pending.phase = .appleAttestationObjectSaved
                    pending.attestation = Data([1, 2, 3])
                }
                simulatedAppAttestationServices.pending = pending
            }
            defer { simulatedAppAttestationServices.afterApple = nil }
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Changed saved data must end this call")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
                let saved = try XCTUnwrap(simulatedAppAttestationServices.pending)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
                simulatedAppAttestationServices.afterApple = nil
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, saved.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            }
        }
    }

    /// Checks assertion-only retry uses newly saved accepted-key details and a
    /// fresh challenge/assertion rather than returning the earlier result.
    @MainActor
    func test_givenAcceptedKeyChangesDuringAssertion_whenMethodRepeats_thenUsesNewKeyAndFreshChallenge() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "original-key")
        simulatedAppAttestationServices.afterAppleAssertion = {
            simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "new-key")
        }
        defer { simulatedAppAttestationServices.afterAppleAssertion = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTFail("Changed accepted-key details must discard this assertion")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            simulatedAppAttestationServices.afterAppleAssertion = nil
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.0, "original-key")
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.last?.0, "new-key")
            XCTAssertNotEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.1, simulatedAppAttestationServices.appleAssertionInputs.last?.1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        }
    }

    /// Checks a known permanent Keychain status remains failed for both
    /// explicit methods and does not start Apple key generation.
    @MainActor
    func test_givenPermanentKeychainStatus_whenExplicitMethodRuns_thenReturnsFailed() async throws {
        for assertionOnly in [false, true] {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "accepted-key")
            simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = nil
            simulatedAppAttestationServices.acceptedAppAttestKeyReadError = InternalAppAttestationRecoveryError.keychainAccessFailed(
                .readAcceptedAppAttestKeyIdentifier, status: errSecMissingEntitlement
            )
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    if assertionOnly { _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials) }
                    else { try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials) }
                    XCTFail("Permanent Keychain failure must not claim success")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        }
    }

    /// Checks cancellation from storage reads retains its native error rather
    /// than becoming a retry classification.
    @MainActor
    func test_givenStorageReadCancellation_whenExplicitMethodRuns_thenPreservesNativeCancellation() async throws {
        for originalError: Error in [CancellationError(), URLError(.cancelled)] {
            for read in [1, 2] {
                let simulatedAppAttestationServices = SimulatedAppAttestationServices()
                simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "accepted-key")
                simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = read
                simulatedAppAttestationServices.acceptedAppAttestKeyReadError = originalError
                try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                    do {
                        _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                        XCTFail("Expected cancellation")
                    } catch {
                        XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
                        XCTAssertNil(AppAttestationOperationError(classifying: error))
                    }
                }
            }
        }
    }

    /// Checks a known Apple invalidKey cannot become assertion-only retry
    /// merely because later Keychain reads or marking the key fail.
    @MainActor
    func test_givenAppleInvalidKeyAndStorageFailure_whenAssertionMethodRuns_thenRemainsFailed() async throws {
        for writeFails in [false, true] {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "invalid-key")
            simulatedAppAttestationServices.appleAssertionError = DCError(.invalidKey)
            simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = writeFails
            simulatedAppAttestationServices.afterAppleAssertion = {
                if !writeFails {
                    simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = simulatedAppAttestationServices.acceptedAppAttestKeyReads + 2
                }
            }
            defer { simulatedAppAttestationServices.afterAppleAssertion = nil }
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    XCTFail("Assertion-only retry cannot replace an invalid key")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        }
    }

    /// Checks temporary challenge retrieval failures recover through
    /// assertion-only preparation without registering a key or reusing a prior
    /// challenge.
    @MainActor
    func test_givenTemporaryChallengeHTTPResponse_whenAssertionMethodRepeats_thenObtainsFreshChallenge() async throws {
        for status in [200, 408, 425] {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "accepted-key")
            let response = try XCTUnwrap(HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: status, httpVersion: nil, headerFields: nil))
            simulatedAppAttestationServices.challengeError = RestClientError.apiFailed(
                response: nil, underlyingError: URLError(status == 200 ? .networkConnectionLost : .badServerResponse), urlResponse: response
            )
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    XCTFail("Expected the controlled challenge failure")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
                simulatedAppAttestationServices.challengeError = nil
                let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTAssertFalse(parameter.isEmpty)
                XCTAssertEqual(simulatedAppAttestationServices.challenges, 2)
                XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            }
        }
    }

    /// Checks later access failures cannot hide a known malformed pending
    /// attempt and turn that malformed-data failure into retry.
    @MainActor
    func test_givenMalformedPendingDataAndLaterReadFailures_whenRegistrationRuns_thenRemainsFailed() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
        simulatedAppAttestationServices.pending?.clientDataHash = Data()
        var reads = 0
        simulatedAppAttestationServices.beforePendingKeyRegistrationRead = {
            reads += 1
            if reads > 2 { simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 1 }
        }
        defer { simulatedAppAttestationServices.beforePendingKeyRegistrationRead = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Known malformed saved data must remain failed")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
    }

    /// Checks a completed newer accepted-key association prevents an earlier
    /// in-memory request from restoring an obsolete pending attempt.
    @MainActor
    func test_givenUnverifiedOldRequestAndCompletedNewRegistration_whenMethodRepeats_thenUsesAcceptedKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = {
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
        }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled first registration storage failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            simulatedAppAttestationServices.afterRegister = nil
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
            simulatedAppAttestationServices.pending = nil
            simulatedAppAttestationServices.registered = .init(
                attestationId: "synthetic-device", keyId: "completed-new-key"
            )
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.last?.0, "completed-new-key")
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        }
    }

    /// Checks completed cleanup for a different Salesforce host discards prior
    /// Apple inputs and applies normal accepted-key selection on return.
    @MainActor
    func test_givenRetainedAppleUnavailableAttempt_whenDifferentHostReturns_thenReusesCurrentAcceptedKey() async throws {
        try await assertRetainedAppleUnavailableAttemptAfterSalesforceRequestChanges(
            changesOAuthClientID: false,
            replacementSucceeds: true
        )
    }

    /// Checks completed cleanup for a different Salesforce host discards prior
    /// Apple inputs and applies normal accepted-key selection on return.
    @MainActor
    func test_givenRetainedAppleUnavailableAttempt_whenDifferentHostReturns_thenStartsFreshKeyAfterOtherRequestRemainsUnavailable() async throws {
        try await assertRetainedAppleUnavailableAttemptAfterSalesforceRequestChanges(
            changesOAuthClientID: false,
            replacementSucceeds: false
        )
    }

    /// Checks completed cleanup for a different Salesforce OAuth client ID
    /// discards prior Apple inputs and applies normal accepted-key selection
    /// on return.
    @MainActor
    func test_givenRetainedAppleUnavailableAttempt_whenDifferentOAuthClientIDReturns_thenReusesCurrentAcceptedKey() async throws {
        try await assertRetainedAppleUnavailableAttemptAfterSalesforceRequestChanges(
            changesOAuthClientID: true,
            replacementSucceeds: true
        )
    }

    /// Checks completed cleanup for a different Salesforce OAuth client ID
    /// discards prior Apple inputs and applies normal accepted-key selection
    /// on return.
    @MainActor
    func test_givenRetainedAppleUnavailableAttempt_whenDifferentOAuthClientIDReturns_thenStartsFreshKeyAfterOtherRequestRemainsUnavailable() async throws {
        try await assertRetainedAppleUnavailableAttemptAfterSalesforceRequestChanges(
            changesOAuthClientID: true,
            replacementSucceeds: false
        )
    }

    /// Checks completed pending cleanup across Salesforce host/client changes
    /// and a return through a new App Attestation Coordinator using saved
    /// data.
    ///
    /// - Parameter changesOAuthClientID: Whether the second request changes
    /// the Salesforce OAuth client ID instead of its authentication host.
    /// - Parameter replacementSucceeds: Whether the second request registers
    /// an accepted key or retains its own Apple serverUnavailable result.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertRetainedAppleUnavailableAttemptAfterSalesforceRequestChanges(
        changesOAuthClientID: Bool,
        replacementSucceeds: Bool
    ) async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
        let originalPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        manager.appAttestationEnabled = true
        defer { manager.appAttestationEnabled = wasEnabled }
        simulatedAppAttestationServices.unavailableCount = replacementSucceeds ? 0 : 1
        let secondHost = changesOAuthClientID ? "example.invalid" : "other.invalid"
        let secondClientID = changesOAuthClientID ? "other-client" : "synthetic-client"

        let secondParameter = await AppAttestation.$appAttestationCoordinatorOverride.withValue(
            simulatedAppAttestationServices.makeAppAttestationCoordinator()
        ) {
            await AppAttestation.attestationIfEnabled(for: secondHost, consumerKey: secondClientID)
        }
        XCTAssertEqual(secondParameter != nil, replacementSucceeds)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, "synthetic-key-1")
        if replacementSucceeds {
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.domain, secondHost)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.consumerKey, secondClientID)
        } else {
            let secondPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertNotEqual(secondPendingKeyRegistration.attemptId, originalPendingKeyRegistration.attemptId)
            XCTAssertEqual(secondPendingKeyRegistration.requestIdentifiers.domain, secondHost)
            XCTAssertEqual(secondPendingKeyRegistration.requestIdentifiers.consumerKey, secondClientID)
            XCTAssertEqual(secondPendingKeyRegistration.phase, .appleAttestationServerUnavailable)
        }

        // Only saved Keychain values, not the first actor's in-memory request
        // details, are supplied to the returning request. This restoration is
        // intended for testing purposes only.
        let pendingData = try JSONEncoder().encode(simulatedAppAttestationServices.pending)
        let acceptedData = try JSONEncoder().encode(simulatedAppAttestationServices.registered)
        simulatedAppAttestationServices.pending = try JSONDecoder().decode(
            PendingAppleAppAttestKeyRegistration?.self, from: pendingData
        )
        simulatedAppAttestationServices.registered = try JSONDecoder().decode(
            AppAttestation.AttestationKeychainItem?.self, from: acceptedData
        )
        let returningParameter = await AppAttestation.$appAttestationCoordinatorOverride.withValue(
            simulatedAppAttestationServices.makeAppAttestationCoordinator()
        ) {
            await AppAttestation.attestationIfEnabled(for: "example.invalid", consumerKey: "synthetic-client")
        }
        XCTAssertNotNil(returningParameter)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, replacementSucceeds ? 1 : 2)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.last?.0,
            replacementSucceeds ? "synthetic-key-1" : "synthetic-key-2")
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.allSatisfy {
            $0.0 != originalPendingKeyRegistration.keyId && $0.1 != originalPendingKeyRegistration.clientDataHash
        })
        XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, originalPendingKeyRegistration.attemptId)
        if !replacementSucceeds {
            XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.domain, "example.invalid")
            XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.consumerKey, "synthetic-client")
        }
    }

    /// Checks explicit registration also replaces each incompatible saved
    /// request without requiring a preceding optional-preparation call.
    @MainActor
    func test_givenIncompatiblePendingRequest_whenExplicitRegistrationRuns_thenRegistersCurrentRequest() async throws {
        for savedRequestIdentifiers in [
            requestIdentifiers(sdkDeviceIdentifier: "old-device"),
            requestIdentifiers(domain: "old.invalid"),
            requestIdentifiers(client: "old-client")
        ] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                savedRequestIdentifiers: savedRequestIdentifiers
            )
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            }
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
            XCTAssertTrue(try XCTUnwrap(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers)
                .matchesAppAttestKeyRegistrationWithSalesforce(for: requestIdentifiers()))
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        }
    }

    /// Checks failed or unverified Keychain removal preserves the incompatible
    /// pending attempt and never starts fresh Apple or Salesforce requests.
    @MainActor
    func test_givenIncompatiblePendingRequest_whenRemovalFailsOrCannotBeVerified_thenDoesNotStartFresh() async throws {
        for dropsRemoval in [false, true] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
            )
            let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
            simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = !dropsRemoval
            if dropsRemoval {
                simulatedAppAttestationServices.pendingTransform = { $0 ?? savedPendingKeyRegistration }
            }
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Unverified removal must not start fresh registration")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, dropsRemoval ? .failed : .retry)
                }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            simulatedAppAttestationServices.pendingTransform = nil
            simulatedAppAttestationServices.pendingKeyRegistrationRemovalFails = false
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            }
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks a changed saved attempt cannot be removed using values read
    /// before the change.
    @MainActor
    func test_givenIncompatiblePendingRequest_whenSavedAttemptChangesBeforeRemoval_thenPreservesChangedAttempt() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
        )
        var changedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        changedPendingKeyRegistration.revision += 1
        var reads = 0
        simulatedAppAttestationServices.beforePendingKeyRegistrationRead = {
            reads += 1
            if reads == 2 { simulatedAppAttestationServices.pending = changedPendingKeyRegistration }
        }
        defer { simulatedAppAttestationServices.beforePendingKeyRegistrationRead = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Changed saved data must be preserved")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, changedPendingKeyRegistration)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
    }

    /// Checks disabled or invalid SDK requests preserve incompatible pending
    /// registration data without starting cleanup or Apple key generation.
    @MainActor
    func test_givenIncompatiblePendingRequest_whenDisabledOrInvalid_thenPreservesSavedAttempt() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
        )
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        simulatedAppAttestationServices.enabled = false
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Disabled registration must preserve saved data")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .actionRequired(.enableAppAttestation))
            }
        }
        simulatedAppAttestationServices.enabled = true
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(
                for: self.requestIdentifiers(),
                isOriginalRequestValid: { false }
            )
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
    }

    /// Checks a request for a different Salesforce host cannot remove pending
    /// data while the original Apple App Attest operation is still running.
    @MainActor
    func test_givenRunningAppleAttestation_whenDifferentHostRequestsParameter_thenPreservesRunningAttempt() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
        let response = ControlledAppleAppAttestResponse()
        let entered = expectation(description: "Apple attestation request is running")
        simulatedAppAttestationServices.appleOperation = {
            entered.fulfill()
            await response.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let currentRequestIdentifiers = requestIdentifiers()
        let active = Task { try await appAttestationCoordinator.attestationObject(for: currentRequestIdentifiers) }
        await fulfillment(of: [entered], timeout: 3)
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        let pendingKeyRegistrationWrites = simulatedAppAttestationServices.pendingKeyRegistrationWrites
        await expectFailure(.anotherAppAttestationCallInProgress) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(domain: "other.invalid"))
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, pendingKeyRegistrationWrites)
        await response.release()
        _ = try await active.value
    }

    /// Checks cleanup preserves this device's usable Salesforce-accepted key,
    /// even when incompatible pending progress refers to another key.
    @MainActor
    func test_givenIncompatiblePendingAndUsableAcceptedKey_whenRegistrationRuns_thenPreservesAcceptedKey() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
        )
        let acceptedAppAttestKeyDetails = AppAttestation.AttestationKeychainItem(
            attestationId: "synthetic-device", keyId: "accepted-synthetic-key"
        )
        simulatedAppAttestationServices.registered = acceptedAppAttestKeyDetails
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
        }
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.registered, acceptedAppAttestKeyDetails)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.first?.0, acceptedAppAttestKeyDetails.keyId)
    }

    /// Checks a stale device's accepted-key association is removed before new
    /// registration, while a removal failure preserves the pending attempt.
    @MainActor
    func test_givenStaleDevicePendingAndAcceptedKey_whenRegistrationRuns_thenRequiresVerifiedStaleAssociationRemoval() async throws {
        for removalFails in [false, true] {
            let savedRequestIdentifiers = requestIdentifiers(sdkDeviceIdentifier: "old-device")
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                savedRequestIdentifiers: savedRequestIdentifiers
            )
            let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
            let oldAcceptedAppAttestKeyDetails = AppAttestation.AttestationKeychainItem(
                attestationId: "old-device", keyId: "old-accepted-key"
            )
            simulatedAppAttestationServices.registered = oldAcceptedAppAttestKeyDetails
            simulatedAppAttestationServices.staleAcceptedKeyRemovalFails = removalFails
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTAssertFalse(removalFails)
                } catch let error as AppAttestationOperationError {
                    XCTAssertTrue(removalFails)
                    XCTAssertEqual(error, .retry)
                }
            }
            if removalFails {
                XCTAssertEqual(simulatedAppAttestationServices.registered, oldAcceptedAppAttestKeyDetails)
                XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
                simulatedAppAttestationServices.staleAcceptedKeyRemovalFails = false
                try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                }
                XCTAssertEqual(simulatedAppAttestationServices.registered?.attestationId, "synthetic-device")
            } else {
                XCTAssertEqual(simulatedAppAttestationServices.registered?.attestationId, "synthetic-device")
                XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
                XCTAssertNil(simulatedAppAttestationServices.pending)
            }
        }
    }

    /// Checks incompatible replacement progress can be discarded without
    /// losing the retired key's Salesforce acceptance details before success.
    @MainActor
    func test_givenIncompatibleReplacementPending_whenNewRegistrationRuns_thenRetainsRetiredKeyUntilSalesforceAccepts() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let retiredAppAttestKeyDetails = try XCTUnwrap(simulatedAppAttestationServices.registered)
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(
            requestIdentifiers: requestIdentifiers(domain: "old.invalid"),
            attemptId: UUID(),
            keyId: "abandoned-replacement-key",
            clientDataHash: Data(repeating: 7, count: 32),
            phase: .registeringAppAttestKeyWithSalesforce,
            attestation: Data([1, 2, 3]),
            retiredAppAttestKeyDetails: retiredAppAttestKeyDetails
        )
        simulatedAppAttestationServices.afterRegister = {
            XCTAssertEqual(simulatedAppAttestationServices.registered, retiredAppAttestKeyDetails)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.retiredAppAttestKeyDetails, retiredAppAttestKeyDetails)
        }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
        }
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
    }

    /// Checks a failed Salesforce-result save does not leave its in-memory
    /// verification marker blocking a later incompatible request after
    /// cleanup.
    @MainActor
    func test_givenUnverifiedSalesforceResult_whenDifferentHostRegisters_thenRemovesOldAttemptAndVerificationMarker() async throws {
        for removalVerificationFails in [false, true] {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            simulatedAppAttestationServices.afterRegister = {
                simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
                simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
            }
            let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
            await expectFailure {
                try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
            }
            let marker = await appAttestationCoordinator.unverifiedStartedAppAttestationRequest
            XCTAssertNotNil(marker)
            simulatedAppAttestationServices.afterRegister = nil
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
            if removalVerificationFails {
                simulatedAppAttestationServices.pendingTransform = { item in
                    if item == nil {
                        simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 1
                    }
                    return item
                }
                await expectFailure {
                    try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(domain: "other.invalid"))
                }
                XCTAssertNil(simulatedAppAttestationServices.pending)
                simulatedAppAttestationServices.pendingTransform = nil
            }
            _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers(domain: "other.invalid"))
            let markerAfter = await appAttestationCoordinator.unverifiedStartedAppAttestationRequest
            XCTAssertNil(markerAfter)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-2")
        }
    }

    /// Checks every decoded pending step can be replaced for a different
    /// Salesforce host without continuing its old Apple or Salesforce request.
    @MainActor
    func test_givenDifferentHostAtEverySavedStep_whenRegistrationRuns_thenStartsFreshAttempt() async throws {
        let phases: [PendingAppleAppAttestKeyRegistration.SavedStep] = [
            .generatingAppleAppAttestKey, .appleAppAttestKeyIdentifierSaved,
            .appleAppAttestKeyAndSalesforceChallengeHashSaved,
            .requestingAppleAttestationObject, .appleAttestationServerUnavailable,
            .appleAttestationObjectSaved, .registeringAppAttestKeyWithSalesforce,
            .salesforceAppAttestKeyAcceptanceSaved, .appleAppAttestKeyRejected,
            .appAttestKeyRequestToSalesforceInvalid
        ]
        for phase in phases {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                at: phase,
                savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
            )
            let savedAttemptIdentifier = simulatedAppAttestationServices.pending?.attemptId
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            }
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, savedAttemptIdentifier)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        }
    }

    /// Checks assertion-only preparation removes incompatible pending progress
    /// but never registers a key, whether or not an accepted key is available.
    @MainActor
    func test_givenIncompatiblePending_whenAssertionOnlyMethodRuns_thenCleansPendingWithoutRegisteringKey() async throws {
        for hasAcceptedKey in [false, true] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
            )
            let acceptedAppAttestKeyDetails = hasAcceptedKey
                ? AppAttestation.AttestationKeychainItem(attestationId: "synthetic-device", keyId: "accepted-key")
                : nil
            simulatedAppAttestationServices.registered = acceptedAppAttestKeyDetails
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    XCTAssertTrue(hasAcceptedKey)
                    XCTAssertFalse(parameter.isEmpty)
                } catch let error as AppAttestationOperationError {
                    XCTAssertFalse(hasAcceptedKey)
                    XCTAssertEqual(error, .failed)
                }
            }
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.registered, acceptedAppAttestKeyDetails)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
        }
    }

    /// Checks malformed or unreadable saved data is preserved rather than
    /// authorizing deletion or fresh registration.
    @MainActor
    func test_givenIncompatiblePending_whenMalformedOrUnreadable_thenPreservesItWithoutGeneratingKey() async throws {
        for malformed in [false, true] {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                savedRequestIdentifiers: requestIdentifiers(domain: "old.invalid")
            )
            if malformed { simulatedAppAttestationServices.pending?.clientDataHash = Data() }
            else { simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 1 }
            let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Unverified saved data must be preserved")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
            XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        }
    }

    /// Checks returning to the original Salesforce host after interrupted
    /// cleanup restores the exact started Salesforce request instead of
    /// permanently blocking on its in-memory verification details.
    @MainActor
    func test_givenInterruptedPendingCleanup_whenOriginalHostRetries_thenRestoresStartedSalesforceRequest() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = {
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.afterRegister = nil
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
        simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
        simulatedAppAttestationServices.pendingTransform = { item in
            if item == nil {
                simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 1
            }
            return item
        }
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(domain: "other.invalid"))
        }
        XCTAssertNil(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.pendingTransform = nil

        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())

        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, savedPendingKeyRegistration.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
        for requestValues in simulatedAppAttestationServices.salesforceAppAttestKeyInputs {
            XCTAssertEqual(requestValues.requestIdentifiers, savedPendingKeyRegistration.requestIdentifiers)
            XCTAssertEqual(requestValues.appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
            XCTAssertEqual(requestValues.base64AppleAttestationObject, savedPendingKeyRegistration.attestation?.base64EncodedString())
        }
    }

    /// Checks returning to the original Salesforce host after interrupted
    /// cleanup retires the uncertain Apple key instead of repeating attestKey.
    @MainActor
    func test_givenInterruptedPendingCleanupAfterAppleRequest_whenOriginalHostRetries_thenNeverRepeatsUncertainAppleCall() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = {
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.afterApple = nil
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
        simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
        simulatedAppAttestationServices.pendingTransform = { item in
            if item == nil {
                simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining = 1
            }
            return item
        }
        await expectFailure {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(domain: "other.invalid"))
        }
        XCTAssertNil(simulatedAppAttestationServices.pending)
        simulatedAppAttestationServices.pendingTransform = nil

        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())

        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-2")
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, savedPendingKeyRegistration.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.last?.0, "synthetic-key-2")
    }

    /// Checks each supported saved step can finish registration under fresh
    /// SDK credentials without replacing the saved Apple App Attest key.
    @MainActor
    func test_givenCompatibleSavedRegistrationSteps_whenNewCredentialsRegister_thenContinuesOnlyRequiredWork() async throws {
        let phases: [PendingAppleAppAttestKeyRegistration.SavedStep] = [
            .appleAppAttestKeyIdentifierSaved,
            .appleAppAttestKeyAndSalesforceChallengeHashSaved,
            .appleAttestationServerUnavailable,
            .appleAttestationObjectSaved,
            .registeringAppAttestKeyWithSalesforce,
            .salesforceAppAttestKeyAcceptanceSaved
        ]
        for phase in phases {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(at: phase)
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertTrue(savedPendingKeyRegistration.hasValidShape)
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
                let parameter = try await AppAttestation.generateSalesforceAttestationParameter(
                    for: credentials
                )
                XCTAssertFalse(parameter.isEmpty)
            }

            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, savedPendingKeyRegistration.keyId)
            XCTAssertEqual(
                simulatedAppAttestationServices.registered?.registrationRequestIdentifiers,
                savedPendingKeyRegistration.requestIdentifiers
            )
            XCTAssertNil(simulatedAppAttestationServices.pending)
            let asksApple = phase == .appleAppAttestKeyIdentifierSaved
                || phase == .appleAppAttestKeyAndSalesforceChallengeHashSaved
                || phase == .appleAttestationServerUnavailable
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, asksApple ? 1 : 0)
            if let input = simulatedAppAttestationServices.appleAttestationInputs.first {
                XCTAssertEqual(input.0, savedPendingKeyRegistration.keyId)
                if let hash = savedPendingKeyRegistration.clientDataHash {
                    XCTAssertEqual(input.1, hash)
                } else {
                    XCTAssertEqual(input.1, Data(SHA256.hash(data: Data("synthetic-challenge-1".utf8))))
                }
            }
            XCTAssertEqual(
                simulatedAppAttestationServices.salesforceAppAttestKeyRequests,
                phase == .salesforceAppAttestKeyAcceptanceSaved ? 0 : 1
            )
            XCTAssertEqual(
                simulatedAppAttestationServices.challenges,
                phase == .appleAppAttestKeyIdentifierSaved ? 2 : 1
            )
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        }
    }

    /// Checks a locally invalid Salesforce registration remains preserved
    /// instead of being treated as an Apple-key retirement case.
    @MainActor
    func test_givenLocallyInvalidSalesforceRegistration_whenNewCredentialsRepeat_thenPreservesFailureWithoutDispatch() async throws {
        let phases: [PendingAppleAppAttestKeyRegistration.SavedStep] = [
            .appAttestKeyRequestToSalesforceInvalid
        ]
        let wasEnabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = wasEnabled }
        for phase in phases {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(at: phase)
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertTrue(savedPendingKeyRegistration.hasValidShape)
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                for _ in 0..<2 {
                    do {
                        try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                        XCTFail("New credentials cannot establish an unknown remote result")
                    } catch let error as AppAttestationOperationError {
                        XCTAssertEqual(error, .failed)
                    }
                    let parameter = await AppAttestation.attestationIfEnabled(
                        for: credentials,
                        isOriginalRequestValid: { true }
                    )
                    XCTAssertNil(parameter)
                }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
            XCTAssertNil(simulatedAppAttestationServices.registered)
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
        }
    }

    /// Checks a new request cannot change another call's in-flight Apple App
    /// Attest operation, even when their durable registration inputs match.
    @MainActor
    func test_givenLiveAppleAttestationCall_whenNewCredentialsRequestRegistration_thenLeavesLiveWorkUntouched() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration()
        let controlledResponse = ControlledAppleAppAttestResponse()
        let entered = expectation(description: "Original Apple App Attest call is in flight")
        simulatedAppAttestationServices.appleOperation = {
            entered.fulfill()
            await controlledResponse.wait()
            return Data([1, 2, 3])
        }
        let coordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let originalRequest = requestIdentifiers(account: "synthetic-previous-login")
        let active = Task { try await coordinator.attestationObject(for: originalRequest) }
        await fulfillment(of: [entered], timeout: 3)
        let savedDuringCall = simulatedAppAttestationServices.pending
        let countsDuringCall = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            await AppAttestation.$appAttestationCoordinatorOverride.withValue(coordinator) {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("A second request cannot take over an in-flight operation")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                } catch {
                    XCTFail("Unexpected concurrent-call error: \(type(of: error))")
                }
            }
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedDuringCall)
        XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, countsDuringCall)
        await controlledResponse.release()
        _ = try await active.value
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks the shared enablement flag bypasses saved registration without
    /// mutation, then permits compatible continuation after enabling.
    @MainActor
    func test_givenCompatiblePendingRegistration_whenDisabledEnabledDisabled_thenPreservesInputsAndResumesOnce() async throws {
        try await assertEnablementPreservesSavedRegistration(at: .appleAttestationServerUnavailable)
        try await assertEnablementPreservesSavedRegistration(at: .registeringAppAttestKeyWithSalesforce)
    }

    /// Checks disabled calls preserve saved registration data and enabling
    /// permits continuation only once.
    ///
    /// - Parameter phase: Saved registration step present before disabling.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertEnablementPreservesSavedRegistration(
        at phase: PendingAppleAppAttestKeyRegistration.SavedStep
    ) async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(at: phase)
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        simulatedAppAttestationServices.enabledSource = {
            UserAccountManager.shared.appAttestationEnabled
        }
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        defer { manager.appAttestationEnabled = wasEnabled }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            manager.appAttestationEnabled = false
            let disabled = await AppAttestation.attestationIfEnabled(
                for: credentials,
                isOriginalRequestValid: { true }
            )
            XCTAssertNil(disabled)
            XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])

            manager.appAttestationEnabled = true
            let enabled = await AppAttestation.attestationIfEnabled(
                for: credentials,
                isOriginalRequestValid: { true }
            )
            XCTAssertNotNil(enabled)
            let registered = simulatedAppAttestationServices.registered
            let countsAfterSuccess = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts

            manager.appAttestationEnabled = false
            let disabledAgain = await AppAttestation.attestationIfEnabled(
                for: credentials,
                isOriginalRequestValid: { true }
            )
            XCTAssertNil(disabledAgain)
            XCTAssertEqual(simulatedAppAttestationServices.registered, registered)
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, countsAfterSuccess)
        }
    }

    /// Checks another App Attestation operation cannot start while a request
    /// to register an Apple App Attest key with Salesforce is being resent.
    @MainActor
    func test_givenLiveSalesforceRegistrationResend_whenNewCredentialsRegister_thenLeavesLiveRequestUntouched() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            at: .registeringAppAttestKeyWithSalesforce
        )
        let response = AsyncStream<Void>.makeStream()
        defer { response.continuation.finish() }
        let entered = expectation(description: "Salesforce registration resend is in flight")
        simulatedAppAttestationServices.salesforceAppAttestKeyOperation = { _, _, _ in
            entered.fulfill()
            for await _ in response.stream { break }
        }
        let coordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let originalRequest = requestIdentifiers(account: "synthetic-previous-login")
        let active = Task { try await coordinator.attestationObject(for: originalRequest) }
        await fulfillment(of: [entered], timeout: 3)
        let savedDuringCall = simulatedAppAttestationServices.pending
        let countsDuringCall = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            await AppAttestation.$appAttestationCoordinatorOverride.withValue(coordinator) {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Another request cannot take over a live Salesforce resend")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                } catch {
                    XCTFail("Unexpected concurrent-call error: \(type(of: error))")
                }
            }
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedDuringCall)
        XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, countsDuringCall)
        response.continuation.yield(())
        _ = try await active.value
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks an invalidated login cannot resend saved Salesforce registration
    /// or receive an attestation parameter.
    @MainActor
    func test_givenLostSalesforceRegistrationResponse_whenOriginalLoginIsInvalid_thenPreservesSavedRequestWithoutResend() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            at: .registeringAppAttestKeyWithSalesforce
        )
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        manager.appAttestationEnabled = true
        defer { manager.appAttestationEnabled = wasEnabled }

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            let parameter = await AppAttestation.attestationIfEnabled(
                for: credentials,
                isOriginalRequestValid: { false }
            )
            XCTAssertNil(parameter)
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
    }

    /// Checks the real token-request form body contains the recovered
    /// Salesforce attestation parameter and the fresh controlled assertion.
    ///
    /// - Parameter request: Token request built by the production OAuth path.
    ///
    /// This is intended for testing purposes only.
    private func assertRecoveredParameter(in request: URLRequest) throws {
        let body = try XCTUnwrap(String(data: request.httpBody ?? Data(), encoding: .utf8))
        var form = URLComponents()
        form.percentEncodedQuery = body
        let parameter = try XCTUnwrap(form.queryItems?.first { $0.name == "attestation" }?.value)
        let data = try XCTUnwrap(Data(base64Encoded: parameter))
        let wrapper = try JSONDecoder().decode(AppAttestation.AttestationObject.self, from: data)
        XCTAssertEqual(wrapper.attestationId, "synthetic-device")
        XCTAssertEqual(wrapper.attestationData, Data([4, 5, 6]).base64EncodedString())
    }

    /// Creates controlled services with one unusable Salesforce-accepted key
    /// and no pending replacement.
    ///
    /// - Returns: Simulated services retaining the original accepted-key data.
    ///
    /// This is intended for testing purposes only.
    private func servicesWithRetiredAcceptedKey() -> SimulatedAppAttestationServices {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = AppAttestation.AttestationKeychainItem(
            attestationId: "synthetic-device",
            keyId: "retired-synthetic-key",
            registrationOperation: UUID(),
            registrationRequestIdentifiers: requestIdentifiers(account: "synthetic-previous-login"),
            unusable: true
        )
        return simulatedAppAttestationServices
    }

    /// Creates independently restored registration data for a preceding login
    /// with controlled Apple, Salesforce and storage functions.
    ///
    /// - Parameter phase: Saved step at which the new request begins.
    /// - Parameter savedRequestIdentifiers: Identifiers saved with the pending
    /// attempt, or nil for a preceding login with compatible identifiers.
    ///
    /// - Returns: Simulated services containing the decoded saved attempt.
    ///
    /// This is intended for testing purposes only.
    private func servicesWithRestoredPendingKeyRegistration(
        at phase: PendingAppleAppAttestKeyRegistration.SavedStep = .appleAttestationServerUnavailable,
        savedRequestIdentifiers: AppAttestationRequestIdentifiers? = nil
    ) throws -> SimulatedAppAttestationServices {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let keyIsKnown = phase != .generatingAppleAppAttestKey
        let hashIsKnown = keyIsKnown && phase != .appleAppAttestKeyIdentifierSaved
        let objectIsSaved = phase == .appleAttestationObjectSaved
            || phase == .registeringAppAttestKeyWithSalesforce
        let original = PendingAppleAppAttestKeyRegistration(
            requestIdentifiers: savedRequestIdentifiers ?? requestIdentifiers(account: "synthetic-previous-login"),
            attemptId: UUID(),
            keyId: keyIsKnown ? "retained-synthetic-key" : nil,
            clientDataHash: hashIsKnown ? Data(repeating: 7, count: 32) : nil,
            phase: phase,
            attestation: objectIsSaved ? Data([1, 2, 3]) : nil
        )
        simulatedAppAttestationServices.pending = try JSONDecoder().decode(
            PendingAppleAppAttestKeyRegistration.self,
            from: JSONEncoder().encode(original)
        )
        return simulatedAppAttestationServices
    }

    /// Checks that a new login continues compatible Apple App Attest inputs
    /// without reviving the SDK account request invalidated by logout.
    @MainActor
    func test_givenPendingAppleAttestation_whenAccountLogsOutAndNewLoginStarts_thenContinuesWithoutRevivingOriginalRequest() async throws {
        try await assertNewLoginContinuesPendingAppleAttestation(afterLogout: true)
    }

    /// Checks that a new login continues compatible Apple App Attest inputs
    /// without reviving the cancelled SDK login request.
    @MainActor
    func test_givenPendingAppleAttestation_whenLoginCancelledAndNewLoginStarts_thenContinuesWithoutRevivingOriginalRequest() async throws {
        try await assertNewLoginContinuesPendingAppleAttestation(afterLogout: false)
    }

    /// Checks saved Apple App Attest inputs across SDK request invalidation
    /// and a new login with the same Salesforce host and OAuth client ID.
    ///
    /// - Parameter afterLogout: Whether the original SDK request belongs to an
    /// account that logs out or a login attempt that is cancelled.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertNewLoginContinuesPendingAppleAttestation(
        afterLogout: Bool
    ) async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        let originalCredentials = try XCTUnwrap(OAuthCredentials(
            identifier: "synthetic-original-\(UUID().uuidString)",
            clientId: "synthetic-client",
            encrypted: false,
            storageType: .none
        ))
        originalCredentials.domain = "example.invalid"
        originalCredentials.refreshToken = "synthetic-in-memory-refresh"
        let originalAccount = UserAccount(credentials: originalCredentials)
        let originalAttempt = AuthAttempt()
        defer {
            originalAttempt.invalidate()
            AppAttestation.invalidateAppAttestationAccountObject(originalAccount)
        }
        if afterLogout {
            AppAttestation.trackAppAttestationAccountAfterAuthentication(
                originalAccount,
                attempt: originalAttempt
            )
        } else {
            AppAttestation.trackAppAttestationLoginAttemptCredentials(
                originalAttempt,
                credentials: originalCredentials
            )
        }

        try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([originalAccount])) {
            let originalValidity = try AppAttestation.credentialIdentifiersAndValidity(
                for: originalCredentials
            ).requestValidity
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(
                simulatedAppAttestationServices.makeAppAttestationCoordinator()
            ) {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(
                        for: originalCredentials
                    )
                    XCTFail("Expected Apple's confirmed serverUnavailable result")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                }
            }
            let originalPending = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(originalPending.phase, .appleAttestationServerUnavailable)
            XCTAssertEqual(
                originalPending.requestIdentifiers.credentialsIdentifier,
                originalCredentials.identifier
            )
            XCTAssertNotNil(originalPending.keyId)
            XCTAssertNotNil(originalPending.clientDataHash)

            // End the original SDK account or login request without removing
            // its saved Apple App Attest inputs.
            if afterLogout {
                AppAttestation.invalidateAppAttestationAccountObject(originalAccount)
            } else {
                originalAttempt.invalidate()
            }
            XCTAssertFalse(originalValidity.isOriginalRequestValid)

            // Restore the saved attempt and begin a different login for the
            // same Salesforce host and OAuth client ID.
            let saved = try JSONEncoder().encode(originalPending)
            simulatedAppAttestationServices.pending = try JSONDecoder().decode(
                PendingAppleAppAttestKeyRegistration.self,
                from: saved
            )
            let newCredentials = try XCTUnwrap(OAuthCredentials(
                identifier: "synthetic-new-login-\(UUID().uuidString)",
                clientId: originalCredentials.clientId,
                encrypted: false,
                storageType: .none
            ))
            newCredentials.domain = originalCredentials.domain
            XCTAssertNotEqual(newCredentials.identifier, originalCredentials.identifier)
            let newAttempt = AuthAttempt()
            defer { newAttempt.invalidate() }
            AppAttestation.trackAppAttestationLoginAttemptCredentials(
                newAttempt,
                credentials: newCredentials
            )
            XCTAssertTrue(try AppAttestation.credentialIdentifiersAndValidity(
                for: newCredentials
            ).requestValidity.isOriginalRequestValid)

            // Continue this app's saved registration under the new request's
            // validity checks; do not revive the previous SDK request.
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(
                simulatedAppAttestationServices.makeAppAttestationCoordinator()
            ) {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: newCredentials)
                let parameter = try await AppAttestation.generateSalesforceAttestationParameter(
                    for: newCredentials
                )
                XCTAssertFalse(parameter.isEmpty)
            }
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, originalPending.keyId)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.last?.0, originalPending.keyId)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.last?.1, originalPending.clientDataHash)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
            XCTAssertFalse(originalValidity.isOriginalRequestValid)
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: originalCredentials))
        }
    }

    @MainActor
    func test_givenInitialChallengeTimeout_whenSamePublicSalesforceKeyRegistrationMethodCalledTwice_thenRetainsGeneratedKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.challengeFailures = 1
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected safe retry")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .appleAppAttestKeyIdentifierSaved)
            let saved = try JSONEncoder().encode(XCTUnwrap(simulatedAppAttestationServices.pending))
            simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: saved)
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "synthetic-key-1")
        }
    }

    @MainActor
    func test_givenRetryCrossesAppleAndLocalCommitPhases_whenSamePublicMethodRepeats_thenNeverSelectsRepair() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected safely resumable stage")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
            simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, simulatedAppAttestationServices.appleAttestationInputs.last?.1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    @MainActor
    func test_givenBusyReservation_whenSamePublicMethodRetriesAfterCompletion_thenOtherOperationWasPreserved() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let entered = expectation(description: "Other owner admitted")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            entered.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let active = Task { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(account: "other-owner")) }
        await fulfillment(of: [entered], timeout: 2)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(appAttestationCoordinator) {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected safe busy refusal")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
                await controlledAppleAppAttestResponse.release()
                _ = try await active.value
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            }
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    @MainActor
    func test_givenDetachedCopyWithSupportedSameAccountBinding_whenRequiredMethodRuns_thenNamesUsableSDKCredentials() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            credentials.refreshToken = "synthetic-in-memory-refresh"
            let account = UserAccount(credentials: credentials)
            AppAttestation.trackAppAttestationAccountCredentials(account)
            defer { AppAttestation.invalidateAppAttestationAccountObject(account) }
            let copy = try XCTUnwrap(OAuthCredentials(identifier: credentials.identifier,
                clientId: credentials.clientId, encrypted: false, storageType: .none))
            copy.domain = credentials.domain
            try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: copy)
                    XCTFail("Detached object must use the known SDK-owned binding")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .actionRequired(.useCurrentAccountCredentials))
                }
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: account.credentials)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            }
        }
    }

    @MainActor
    func test_givenKnownBadConfig_whenRequiredMethodRuns_thenNamesOnlyConcreteCorrections() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            credentials.clientId = ""
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected known client correction")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .actionRequired(.correctConsumerKey))
            }
            credentials.clientId = "synthetic-client"
            credentials.domain = "https://example.invalid/path"
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected known domain correction")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .actionRequired(.correctDomain))
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        }
    }

    @MainActor
    func test_givenProviderOutcomeWriteCorruptsPhase_whenPublicSalesforceKeyRegistrationMethodFails_thenNeverRepeatsTheUncertainAppleKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pendingTransform = { item in
            guard var item, item.phase == .appleAttestationObjectSaved else { return item }
            item.phase = .appleAppAttestKeyAndSalesforceChallengeHashSaved
            item.attestation = nil
            return item
        }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled Apple outcome storage failure")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .requestingAppleAttestationObject)
            let saved = try JSONEncoder().encode(XCTUnwrap(simulatedAppAttestationServices.pending))
            simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: saved)
            do {
                try await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                }
                XCTFail("Expected another controlled outcome storage failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 3)
            XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 3)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 3)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    @MainActor
    func test_givenInitialIntentWriteFailsBeforeDispatch_whenSamePublicMethodRepeats_thenSafelyStartsOnce() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected safe retry before dispatch")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        }
    }

    @MainActor
    func test_givenBusyAdmissionInvalidatesOwner_whenPublicFailureDelivered_thenCannotReturnStaleRetry() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let entered = expectation(description: "Other operation holds Apple reservation")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            entered.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let active = Task { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(account: "active-other")) }
        await fulfillment(of: [entered], timeout: 2)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            let credentialIdentifiersAndValidity = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            simulatedAppAttestationServices.enabledSource = { credentialIdentifiersAndValidity.requestValidity.invalidate(); return true }
            do {
                try await AppAttestation.$appAttestationCoordinatorOverride.withValue(appAttestationCoordinator) {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                }
                XCTFail("Expected rejected stale admission")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            simulatedAppAttestationServices.enabledSource = nil
        }
        await controlledAppleAppAttestResponse.release()
        _ = try await active.value
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    /// Checks each eligible call creates at most one fresh key-generation
    /// attempt after the preceding result was lost.
    @MainActor
    func test_givenUnknownKeyGeneration_whenLaterCallsRun_thenCreatesOneFreshAttemptPerCall() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.keyOperation = { throw URLError(.networkConnectionLost) }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            var attempts = Set<UUID>()
            for expectedCalls in 1...2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled key-generation failure")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                }
                let pending = try XCTUnwrap(simulatedAppAttestationServices.pending)
                XCTAssertTrue(attempts.insert(pending.attemptId).inserted)
                XCTAssertEqual(pending.phase, .generatingAppleAppAttestKey)
                XCTAssertNil(pending.keyId)
                XCTAssertNil(pending.clientDataHash)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
            }
            simulatedAppAttestationServices.keyOperation = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 3)
            XCTAssertFalse(attempts.contains(try XCTUnwrap(simulatedAppAttestationServices.registered?.registrationOperation)))
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks that a later read failure cannot erase an unknown Apple key-
    /// generation outcome in the same App Attestation Coordinator.
    @MainActor
    func test_givenUnknownAppleKeyGenerationAndAcceptedKeyReadFailure_whenSamePublicMethodRepeats_thenPreservesSavedAttempt() async throws {
        try await assertUnknownAppleKeyGenerationSurvivesAcceptedKeyReadFailure(
            restoreSavedAttemptInNewCoordinator: false
        )
    }

    /// Checks that restoring a saved attempt in another App Attestation
    /// Coordinator preserves an unknown Apple key-generation outcome when a
    /// later accepted-key read fails.
    @MainActor
    func test_givenRestoredUnknownAppleKeyGenerationAndAcceptedKeyReadFailure_whenPublicMethodRepeats_thenPreservesSavedAttempt() async throws {
        try await assertUnknownAppleKeyGenerationSurvivesAcceptedKeyReadFailure(
            restoreSavedAttemptInNewCoordinator: true
        )
    }

    /// Checks public-method re-entry after an unknown Apple key-generation
    /// outcome and a later failure to read saved Salesforce key acceptance.
    ///
    /// - Parameter restoreSavedAttemptInNewCoordinator: Whether to serialize
    /// and restore the saved attempt in a fresh App Attestation Coordinator
    /// before injecting the read failure.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertUnknownAppleKeyGenerationSurvivesAcceptedKeyReadFailure(
        restoreSavedAttemptInNewCoordinator: Bool
    ) async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.keyOperation = {
            throw URLError(.networkConnectionLost)
        }

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            // Leave a saved attempt whose Apple key-generation outcome is
            // unknown.
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("An unknown Apple key-generation outcome cannot succeed")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(savedPendingKeyRegistration.phase, .generatingAppleAppAttestKey)
            XCTAssertNil(savedPendingKeyRegistration.keyId)
            let writesBeforeReadFailure =
                simulatedAppAttestationServices.pendingKeyRegistrationWrites

            // Fail the keyId lookup after cleanup and saved-data inspection.
            // These service controls are intended for testing purposes only.
            simulatedAppAttestationServices.acceptedAppAttestKeyReads = 0
            simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = 3
            simulatedAppAttestationServices.keyOperation = nil

            let verifyLaterCalls: @MainActor () async throws -> Void = {
                for _ in 0..<2 {
                    simulatedAppAttestationServices.acceptedAppAttestKeyReads = 0
                    do {
                        try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                        XCTFail("A later storage failure cannot authorize another Apple key")
                    } catch let error as AppAttestationOperationError {
                        XCTAssertEqual(error, .retry)
                    }
                    XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
                }
            }

            if restoreSavedAttemptInNewCoordinator {
                let saved = try JSONEncoder().encode(savedPendingKeyRegistration)
                simulatedAppAttestationServices.pending = try JSONDecoder().decode(
                    PendingAppleAppAttestKeyRegistration.self,
                    from: saved
                )
                try await AppAttestation.$appAttestationCoordinatorOverride.withValue(
                    simulatedAppAttestationServices.makeAppAttestationCoordinator()
                ) {
                    try await verifyLaterCalls()
                }
            } else {
                try await verifyLaterCalls()
            }

            XCTAssertGreaterThanOrEqual(
                simulatedAppAttestationServices.acceptedAppAttestKeyReads,
                2
            )
            XCTAssertEqual(
                simulatedAppAttestationServices.pendingKeyRegistrationWrites,
                writesBeforeReadFailure
            )
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
            XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            XCTAssertNil(simulatedAppAttestationServices.registered)
            simulatedAppAttestationServices.acceptedAppAttestKeyReadFailureAt = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, savedPendingKeyRegistration.attemptId)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks that a partial initial save before any Apple request can still
    /// be removed safely by the call that created it.
    @MainActor
    func test_givenInitialKeyGenerationIntentSavedBeforeWriteFails_whenPublicMethodRepeats_thenRemovesOnlyItsNewAttemptAndStartsOnce() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.failInitialPendingWriteAfterSaving = true

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected safe retry after verified cleanup before dispatch")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 2)

            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertNotNil(simulatedAppAttestationServices.registered)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    @MainActor
    func test_givenKeyHandleWriteNotDurable_whenSamePublicSalesforceKeyRegistrationMethodRepeats_thenCreatesOneFreshAttemptPerCall() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.droppedPendingPhase = .appleAppAttestKeyIdentifierSaved
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled key-identifier storage failure")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .generatingAppleAppAttestKey)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        }
    }

    @MainActor
    func test_givenAppleOutcomeWriteNotDurable_whenLaterCallRegisters_thenRetiresTheUncertainKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        simulatedAppAttestationServices.droppedPendingPhase = .appleAttestationServerUnavailable
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled Apple outcome storage failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .requestingAppleAttestationObject)
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
            XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    @MainActor
    func test_givenAcknowledgedLocalWriteTransientlyFails_whenPublicSalesforceKeyRegistrationMethodRuns_thenNormalizesToSuccess() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteFailuresRemaining = 1
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertNotNil(simulatedAppAttestationServices.registered)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 2)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        }
    }

    @MainActor
    func test_givenAppleInvalidKeyForAcceptedKey_whenRegistrationRuns_thenReplacesRetiredKeyAndGeneratesParameter() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        simulatedAppAttestationServices.appleAssertionError = DCError(.invalidKey)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    XCTFail("The assertion-only method must not register a replacement")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.registered?.unusable, true)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "registered-synthetic-key")
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            simulatedAppAttestationServices.appleAssertionError = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, "registered-synthetic-key")
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.unusable, true)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 2)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    @MainActor
    func test_givenWrappedChallengeCancellation_whenRequiredMethodRuns_thenPreservesNativeCancellation() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.challengeError = RestClientError.apiFailed(response: nil,
            underlyingError: URLError(.cancelled), urlResponse: nil)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected native cancellation")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .cancelled)
                XCTAssertNil(AppAttestationOperationError(classifying: error))
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .appleAppAttestKeyIdentifierSaved)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        }
    }

    @MainActor
    func test_givenLegacySchemaOnePending_whenPublicSalesforceKeyRegistrationMethodRuns_thenReusesOriginalInputs() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        var legacy = pending(.appleAttestationServerUnavailable)
        legacy.schemaVersion = 1
        simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: JSONEncoder().encode(legacy))
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, legacy.keyId)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, legacy.clientDataHash)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
        }
    }

    @MainActor
    func test_givenForeignAcknowledgedPending_whenPublicSalesforceAttestationParameterMethodRuns_thenNeverAdoptsOrCleansIt() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        var foreign = pending(.salesforceAppAttestKeyAcceptanceSaved)
        foreign = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(account: "other-account"), attemptId: foreign.attemptId,
            keyId: foreign.keyId, clientDataHash: foreign.clientDataHash, phase: .salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.pending = foreign
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: try XCTUnwrap(foreign.keyId))
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.pending, foreign)
            XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
            XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    @MainActor
    func test_givenCallOwnedPending_whenLegacyOptionalPublicMethodRuns_thenKeepsPreloginOwnership() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(account: nil), attemptId: UUID(),
            keyId: "retained-synthetic-key", clientDataHash: Data(repeating: 7, count: 32), phase: .appleAttestationServerUnavailable)
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        let enabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = enabled }
        let salesforceAttestationParameter = await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
            await AppAttestation.attestationIfEnabled(for: "EXAMPLE.INVALID", consumerKey: "synthetic-client")
        }
        XCTAssertNotNil(salesforceAttestationParameter)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, savedPendingKeyRegistration?.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, savedPendingKeyRegistration?.clientDataHash)
        XCTAssertNil(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.credentialsIdentifier)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
    }

    @MainActor
    func test_givenPendingForAnotherSalesforceHost_whenLegacyOptionalMethodRuns_thenReplacesRegistration() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        let enabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = enabled }
        let salesforceAttestationParameter = await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
            await AppAttestation.attestationIfEnabled(for: "other.invalid", consumerKey: "synthetic-client")
        }
        XCTAssertNotNil(salesforceAttestationParameter)
        XCTAssertNil(simulatedAppAttestationServices.pending)
        XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, savedPendingKeyRegistration?.attemptId)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.domain, "other.invalid")
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
    }

    @MainActor
    func test_givenAccountValidityChangesAfterCoordinatorReturn_whenNormalDeliverySelectsResult_thenNoSalesforceAttestationParameterEscapes() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        do {
            _ = try await AppAttestation.attestationIfCurrent(requestValidity: requestValidity, isOriginalRequestValid: { true }) {
                let salesforceAttestationParameter = try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers(), requestValidity: requestValidity)
                requestValidity.invalidate()
                return salesforceAttestationParameter
            }
            XCTFail("Invalidated result escaped after actor return")
        } catch let error as InternalAppAttestationRecoveryError { XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged) }
    }

    @MainActor
    func test_givenRequestChangesAfterCoordinatorReturn_whenNormalDeliverySelectsResult_thenNoSalesforceAttestationParameterEscapes() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        var current = true
        do {
            _ = try await AppAttestation.attestationIfCurrent(requestValidity: .init(), isOriginalRequestValid: { current }) {
                let salesforceAttestationParameter = try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
                current = false
                return salesforceAttestationParameter
            }
            XCTFail("Changed request escaped after actor return")
        } catch let error as AppAttestation.InternalAppAttestationError { XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged) }
    }

    @MainActor
    func test_givenAppleUnavailable_whenSamePublicSalesforceKeyRegistrationMethodCalledTwice_thenUsesExactRetainedInputs() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected safe retry")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            let retained = try XCTUnwrap(simulatedAppAttestationServices.pending)
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.map(\.0), ["synthetic-key-1", "synthetic-key-1"])
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.last?.1, retained.clientDataHash)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        }
    }

    @MainActor
    func test_givenDurableAckAndLocalCommitFailure_whenSamePublicMethodRepeats_thenOnlyCommitsLocally() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected safely resumable local commit")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
            simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks a temporary acceptance-storage write/read failure does not
    /// prevent the same coordinator from resending unchanged Salesforce data.
    @MainActor
    func test_givenTemporarySalesforceAcceptanceStorageFailure_whenSameCoordinatorPreparesParameter_thenRevalidatesAndResends() async throws {
        try await assertSalesforceRegistrationAfterTemporaryStorageFailure()
    }

    /// Checks a saved Salesforce acceptance with temporarily unreadable
    /// verification does not block later use after local completion succeeds.
    @MainActor
    func test_givenSavedSalesforceAcceptanceWithTemporaryReadFailure_whenLocalCompletionSucceeds_thenNextParameterCallRemainsUsable() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = {
            simulatedAppAttestationServices.pendingRegistrationReadFailuresAfterSavingStep =
                .salesforceAppAttestKeyAcceptanceSaved
        }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        manager.appAttestationEnabled = true
        defer { manager.appAttestationEnabled = wasEnabled }

        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertNotNil(simulatedAppAttestationServices.registered)
            let parameter = await AppAttestation.attestationIfEnabled(
                for: credentials,
                isOriginalRequestValid: { true }
            )
            XCTAssertNotNil(parameter)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        }
    }

    /// Checks revalidation does not authorize a changed saved Apple key,
    /// challenge hash, attestation object or registration revision.
    @MainActor
    func test_givenChangedSavedSalesforceRegistrationAfterStorageFailure_whenSameCoordinatorRetries_thenPreservesIt() async throws {
        let changes: [(inout PendingAppleAppAttestKeyRegistration) -> Void] = [
            { $0.keyId = "different-synthetic-key" },
            { $0.clientDataHash = Data(repeating: 8, count: 32) },
            { $0.attestation = Data([9, 9, 9]) }
        ]
        for change in changes {
            try await assertSalesforceRegistrationAfterTemporaryStorageFailure(
                changingSavedRegistration: change,
                expectSuccessfulResend: false
            )
        }
    }

    /// Checks an increased revision with unchanged Salesforce request values
    /// permits an identical resend after the storage failure is removed.
    @MainActor
    func test_givenSameSalesforceRequestWithNewRevision_whenStorageRecovers_thenResendsIdenticalRequest() async throws {
        try await assertSalesforceRegistrationAfterTemporaryStorageFailure(
            changingSavedRegistration: { $0.revision += 1 }
        )
    }

    /// Checks a same-coordinator Salesforce resend after a temporary Keychain
    /// write/read failure, or preservation when its saved data changes.
    ///
    /// - Parameter changingSavedRegistration: Optional saved-data change after
    /// storage recovers; nil requires resending the saved Salesforce key-
    /// registration request.
    /// - Parameter expectSuccessfulResend: Whether the changed saved values
    /// still identify the exact Salesforce request that may be resent.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertSalesforceRegistrationAfterTemporaryStorageFailure(
        changingSavedRegistration: ((inout PendingAppleAppAttestKeyRegistration) -> Void)? = nil,
        expectSuccessfulResend: Bool = true
    ) async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterRegister = {
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
        }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        manager.appAttestationEnabled = true
        defer { manager.appAttestationEnabled = wasEnabled }

        // Keep both calls inside the same task-local coordinator override.
        // This controlled coordinator selection is intended for testing only.
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the temporary acceptance-storage failure")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(savedPendingKeyRegistration.phase, .registeringAppAttestKeyWithSalesforce)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationReadFailuresRemaining, 0)
            XCTAssertNil(simulatedAppAttestationServices.registered)

            simulatedAppAttestationServices.afterRegister = nil
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
            var restored = savedPendingKeyRegistration
            changingSavedRegistration?(&restored)
            simulatedAppAttestationServices.pending = restored

            let parameter = await AppAttestation.attestationIfEnabled(
                for: credentials,
                isOriginalRequestValid: { true }
            )
            if !expectSuccessfulResend {
                XCTAssertNil(parameter)
                XCTAssertEqual(simulatedAppAttestationServices.pending, restored)
                XCTAssertNil(simulatedAppAttestationServices.registered)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
                XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
            } else {
                XCTAssertNotNil(parameter)
                XCTAssertNil(simulatedAppAttestationServices.pending)
                XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, savedPendingKeyRegistration.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
                XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
                for input in simulatedAppAttestationServices.salesforceAppAttestKeyInputs {
                    XCTAssertEqual(input.requestIdentifiers, savedPendingKeyRegistration.requestIdentifiers)
                    XCTAssertEqual(input.appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
                    XCTAssertEqual(input.base64AppleAttestationObject, savedPendingKeyRegistration.attestation?.base64EncodedString())
                }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        }
    }

    /// Checks temporary storage recovery retires the uncertain Apple key
    /// before registering a fresh key in the same coordinator.
    @MainActor
    func test_givenUnverifiedAppleAttestationAfterStorageFailure_whenSameCoordinatorRetries_thenRetiresTheKeyAndRegistersFreshKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = {
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
        }
        defer { simulatedAppAttestationServices.afterApple = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the Apple result storage failure")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(savedPendingKeyRegistration.phase, .requestingAppleAttestationObject)
            simulatedAppAttestationServices.afterApple = nil
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, savedPendingKeyRegistration.keyId)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
            XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        }
    }

    /// Checks repeated unknown Apple attestation errors never repeat the old
    /// key and create at most one fresh key per eligible call.
    @MainActor
    func test_givenRepeatedUnknownAppleAttestationErrors_whenLaterCallsRegister_thenUsesOneFreshKeyPerCall() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.appleError = DCError(.unknownSystemFailure)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for expectedCalls in 1...2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled unknown Apple attestation error")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                }
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .requestingAppleAttestationObject)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            }
            simulatedAppAttestationServices.appleError = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 3)
        XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 3)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks an unverified Apple request cannot retire changed saved data
    /// even after its storage access recovers.
    @MainActor
    func test_givenUnverifiedAppleAttestationAndChangedSavedData_whenStorageRecovers_thenPreservesItWithoutReplacement() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = {
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = true
        }
        defer { simulatedAppAttestationServices.afterApple = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled Apple result storage failure")
            } catch {}
            simulatedAppAttestationServices.afterApple = nil
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
            simulatedAppAttestationServices.failPendingRegistrationReadAfterWriteFailure = false
            simulatedAppAttestationServices.pending?.keyId = "changed-synthetic-key"
            let changed = simulatedAppAttestationServices.pending
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Changed saved data cannot authorize key replacement")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .failed)
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending, changed)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    /// Checks verified Apple serverUnavailable inputs survive temporary
    /// verification-read failures without replacement or a different hash.
    @MainActor
    func test_givenSavedAppleServerUnavailableWithTemporaryReadFailure_whenSameCoordinatorRetries_thenReusesExactKeyAndHash() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        simulatedAppAttestationServices.pendingRegistrationReadFailuresAfterSavingStep =
            .appleAttestationServerUnavailable
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected temporary verification failure after Apple unavailability")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(savedPendingKeyRegistration.phase, .appleAttestationServerUnavailable)
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 2)
            for input in simulatedAppAttestationServices.appleAttestationInputs {
                XCTAssertEqual(input.0, savedPendingKeyRegistration.keyId)
                XCTAssertEqual(input.1, savedPendingKeyRegistration.clientDataHash)
            }
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks repeated Apple invalidKey responses retire only the preceding
    /// pending key, with one fresh key per later eligible call.
    @MainActor
    func test_givenRepeatedPendingAppleInvalidKey_whenLaterCallsRegister_thenBoundsReplacementAndEventuallyCompletes() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.appleError = DCError(.invalidKey)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for expectedCalls in 1...2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled Apple invalidKey result")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                }
                XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .appleAppAttestKeyRejected)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            }
            simulatedAppAttestationServices.appleError = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 3)
        XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 3)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks saved Apple invalidKey survives temporary verification failures
    /// and permits a fresh attempt after the same coordinator reads it again.
    @MainActor
    func test_givenSavedAppleRejectionWithTemporaryReadFailure_whenSameCoordinatorRetries_thenRegistersFreshKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.appleError = DCError(.invalidKey)
        simulatedAppAttestationServices.pendingRegistrationReadFailuresAfterSavingStep =
            .appleAppAttestKeyRejected
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled Apple rejection verification failure")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            let rejected = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(rejected.phase, .appleAppAttestKeyRejected)
            simulatedAppAttestationServices.appleError = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, rejected.keyId)
            XCTAssertEqual(Set(simulatedAppAttestationServices.appleAttestationInputs.map { $0.0 }).count, 2)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks a failed Salesforce request preserves the retired key's details
    /// and the replacement key's request identifiers and Apple attestation
    /// object, including after encoding, decoding and App Attestation
    /// Coordinator recreation.
    @MainActor
    func test_givenRetiredAppAttestKeyAndLostSalesforceResponse_whenRestored_thenResendsSavedRegistrationAndSavesAcceptedReplacement() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let retiredAppAttestKeyDetails = try XCTUnwrap(simulatedAppAttestationServices.registered)
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = true
        simulatedAppAttestationServices.afterRegister = { XCTAssertEqual(simulatedAppAttestationServices.registered, retiredAppAttestKeyDetails) }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled replacement response loss")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            let pending = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(pending.phase, .registeringAppAttestKeyWithSalesforce)
            XCTAssertEqual(pending.retiredAppAttestKeyDetails, retiredAppAttestKeyDetails)
            XCTAssertNotEqual(pending.keyId, retiredAppAttestKeyDetails.keyId)
            XCTAssertEqual(simulatedAppAttestationServices.registered, retiredAppAttestKeyDetails)
            XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
            let data = try JSONEncoder().encode(pending)
            simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: data)
            XCTAssertEqual(simulatedAppAttestationServices.pending, pending)

            // Old format data lacks replacement authority. This decode check
            // is intended for testing purposes only.
            var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNotNil(legacy["retiredAcceptedKey"])
            XCTAssertNil(legacy["retiredAppAttestKeyDetails"])
            legacy.removeValue(forKey: "retiredAcceptedKey")
            let legacyData = try JSONSerialization.data(withJSONObject: legacy)
            let legacyPending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: legacyData)
            XCTAssertNil(legacyPending.retiredAppAttestKeyDetails)

            simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = false
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTAssertFalse(parameter.isEmpty)
            }
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, pending.keyId)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.unusable, true)
            for input in simulatedAppAttestationServices.salesforceAppAttestKeyInputs {
                XCTAssertEqual(input.requestIdentifiers, pending.requestIdentifiers)
                XCTAssertEqual(input.appAttestKeyIdentifier, pending.keyId)
                XCTAssertEqual(input.base64AppleAttestationObject, pending.attestation?.base64EncodedString())
            }
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks accepted replacement storage can finish locally after failure,
    /// without generating another key or repeating Salesforce registration.
    @MainActor
    func test_givenSalesforceAcceptedReplacementAndKeychainWriteFailure_whenRegistrationRepeats_thenSavesKeyIdentifierWithoutRepeatingRequest() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let retiredAppAttestKeyDetails = simulatedAppAttestationServices.registered
        simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected replacement identifier storage failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.registered, retiredAppAttestKeyDetails)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.retiredAppAttestKeyDetails, retiredAppAttestKeyDetails)
            simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
        }
        XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, retiredAppAttestKeyDetails?.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks saving a replacement key's identifier never overwrites another
    /// Salesforce-accepted key that is not marked unusable after Apple
    /// invalidKey.
    @MainActor
    func test_givenAcceptedKeyChangesDuringReplacement_whenSalesforceReturns_thenPreservesUnrelatedKey() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let unrelated = AppAttestation.AttestationKeychainItem(
            attestationId: "synthetic-device", keyId: "unrelated-accepted-key"
        )
        simulatedAppAttestationServices.afterRegister = { simulatedAppAttestationServices.registered = unrelated }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("A replacement must not overwrite another accepted key")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
        }
        XCTAssertEqual(simulatedAppAttestationServices.registered, unrelated)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    /// Checks resending a request to register a replacement Apple App Attest
    /// key with Salesforce preserves changed saved details of the retired key.
    @MainActor
    func test_givenReplacementTargetChangesBeforeResend_whenMethodRepeats_thenPreservesBothRecordsWithoutSending() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do { try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials) }
            catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            let differentRetiredAppAttestKeyDetails = AppAttestation.AttestationKeychainItem(
                attestationId: "synthetic-device", keyId: "other-retired-key", unusable: true
            )
            simulatedAppAttestationServices.registered = differentRetiredAppAttestKeyDetails
            simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = false
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("A changed replacement target cannot authorize a resend")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            XCTAssertEqual(simulatedAppAttestationServices.registered, differentRetiredAppAttestKeyDetails)
            XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    /// Checks changed saved details of the retired Apple App Attest key
    /// prevent overwriting the saved attempt when Salesforce accepts the
    /// replacement.
    @MainActor
    func test_givenSavedRetiredAppAttestKeyDetailsChangeDuringRegistration_whenSalesforceResponds_thenPreservesChangedDetails() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let savedAcceptedAppAttestKeyDetails = simulatedAppAttestationServices.registered
        let differentRetiredAppAttestKeyDetails = AppAttestation.AttestationKeychainItem(
            attestationId: "synthetic-device", keyId: "changed-retired-key", unusable: true
        )
        simulatedAppAttestationServices.afterRegister = { simulatedAppAttestationServices.pending?.retiredAppAttestKeyDetails = differentRetiredAppAttestKeyDetails }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Changed saved details of the retired App Attest key must be preserved")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
        }
        XCTAssertEqual(simulatedAppAttestationServices.registered, savedAcceptedAppAttestKeyDetails)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.retiredAppAttestKeyDetails, differentRetiredAppAttestKeyDetails)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .registeringAppAttestKeyWithSalesforce)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
    }

    /// Checks disabled and invalidated requests preserve a retired key without
    /// starting replacement; a later eligible request can replace it once.
    @MainActor
    func test_givenRetiredAcceptedKey_whenDisabledOrOriginalRequestInvalid_thenPreservesItUntilEligiblePreparation() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let retiredAppAttestKeyDetails = simulatedAppAttestationServices.registered
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        defer { manager.appAttestationEnabled = wasEnabled }
        simulatedAppAttestationServices.enabledSource = { manager.appAttestationEnabled }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            manager.appAttestationEnabled = false
            let disabled = await AppAttestation.attestationIfEnabled(for: credentials, isOriginalRequestValid: { true })
            XCTAssertNil(disabled)
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Disabled registration must not retire its saved key")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .actionRequired(.enableAppAttestation))
            }
            manager.appAttestationEnabled = true
            let invalid = await AppAttestation.attestationIfEnabled(for: credentials, isOriginalRequestValid: { false })
            XCTAssertNil(invalid)
            XCTAssertEqual(simulatedAppAttestationServices.registered, retiredAppAttestKeyDetails)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
            let eligible = await AppAttestation.attestationIfEnabled(for: credentials, isOriginalRequestValid: { true })
            XCTAssertNotNil(eligible)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, retiredAppAttestKeyDetails?.keyId)
    }

    /// Checks newly registered keys also rejected during assertion generation
    /// do not trigger an unbounded replacement loop within one SDK call.
    @MainActor
    func test_givenRepeatedInvalidKeyForReplacementAssertions_whenEligibleCallsRepeat_thenCreatesAtMostOneKeyPerCall() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        simulatedAppAttestationServices.appleAssertionError = DCError(.invalidKey)
        let manager = UserAccountManager.shared
        let wasEnabled = manager.appAttestationEnabled
        manager.appAttestationEnabled = true
        defer { manager.appAttestationEnabled = wasEnabled }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for expectedCalls in 1...2 {
                let parameter = await AppAttestation.attestationIfEnabled(for: credentials, isOriginalRequestValid: { true })
                XCTAssertNil(parameter)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, expectedCalls)
                XCTAssertEqual(simulatedAppAttestationServices.registered?.unusable, true)
                XCTAssertNil(simulatedAppAttestationServices.pending)
            }
            simulatedAppAttestationServices.appleAssertionError = nil
            let recovered = await AppAttestation.attestationIfEnabled(for: credentials, isOriginalRequestValid: { true })
            XCTAssertNotNil(recovered)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 3)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 3)
        XCTAssertFalse(simulatedAppAttestationServices.appleAssertionInputs.contains { $0.0 == "retired-synthetic-key" })
    }

    /// Checks confirmed cleanup for an unusable accepted key can be retired
    /// before a fresh registration, including from another eligible host.
    @MainActor
    func test_givenRetiredAcceptedKeyAwaitingOldCleanup_whenAnotherHostRegisters_thenStartsFreshAttempt() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        let oldIdentifiers = requestIdentifiers(domain: "previous.invalid", account: "previous-login")
        simulatedAppAttestationServices.registered?.registrationRequestIdentifiers = oldIdentifiers
        let retiredAppAttestKeyDetails = try XCTUnwrap(simulatedAppAttestationServices.registered)
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(
            requestIdentifiers: oldIdentifiers,
            attemptId: try XCTUnwrap(retiredAppAttestKeyDetails.registrationOperation),
            keyId: retiredAppAttestKeyDetails.keyId,
            clientDataHash: Data(repeating: 7, count: 32),
            phase: .salesforceAppAttestKeyAcceptanceSaved
        )
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(parameter.isEmpty)
        }
        XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, retiredAppAttestKeyDetails.keyId)
        XCTAssertNotEqual(simulatedAppAttestationServices.registered?.registrationOperation, retiredAppAttestKeyDetails.registrationOperation)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks retained Salesforce acceptance details of a retired key cannot
    /// make a failed save of the replacement's initial key-generation step
    /// succeed.
    @MainActor
    func test_givenRetiredAppAttestKeyAndInitialKeyGenerationSaveFailure_whenRegistrationRuns_thenReturnsRetryWithoutChangingSavedKeyDetails() async throws {
        for partialSave in [false, true] {
            let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
            let retiredAppAttestKeyDetails = simulatedAppAttestationServices.registered
            simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = !partialSave
            simulatedAppAttestationServices.failInitialPendingWriteAfterSaving = partialSave
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("A retired key cannot establish successful replacement")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .retry)
                }
                XCTAssertEqual(simulatedAppAttestationServices.registered, retiredAppAttestKeyDetails)
                XCTAssertNil(simulatedAppAttestationServices.pending)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
                simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTAssertNotEqual(simulatedAppAttestationServices.registered?.keyId, retiredAppAttestKeyDetails?.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            }
        }
    }

    /// Checks local acceptance-storage recovery cannot start another key
    /// replacement if that accepted key was concurrently marked unusable.
    @MainActor
    func test_givenNewAcceptedKeyRetiredDuringLocalStorageFailure_whenMethodRetriesLocally_thenDefersFreshKeyUntilNextCall() async throws {
        let simulatedAppAttestationServices = servicesWithRetiredAcceptedKey()
        simulatedAppAttestationServices.afterRegister = {
            guard let pending = simulatedAppAttestationServices.pending, let key = pending.keyId else {
                return XCTFail("Expected a pending replacement during the controlled response")
            }
            simulatedAppAttestationServices.registered = AppAttestation.AttestationKeychainItem(
                attestationId: pending.requestIdentifiers.attestationId,
                keyId: key,
                registrationOperation: pending.attemptId,
                registrationRequestIdentifiers: pending.requestIdentifiers,
                unusable: true
            )
            simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = true
        }
        defer { simulatedAppAttestationServices.afterRegister = nil }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled local storage failure")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .salesforceAppAttestKeyAcceptanceSaved)
            simulatedAppAttestationServices.afterRegister = nil
            simulatedAppAttestationServices.acceptedKeyIdentifierWriteFails = false
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 2)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
            XCTAssertNotEqual(simulatedAppAttestationServices.registered?.unusable, true)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks a lost Salesforce response permits an exact duplicate request
    /// without another Apple attestation or premature local acceptance.
    @MainActor
    func test_givenLostSalesforceRegistrationResponse_whenSamePublicMethodRepeats_thenResendsSavedRequestAndCompletes() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        var acceptedSalesforceKeyRegistration: (
            requestIdentifiers: AppAttestationRequestIdentifiers,
            appAttestKeyIdentifier: String,
            base64AppleAttestationObject: String
        )?
        simulatedAppAttestationServices.salesforceAppAttestKeyOperation = {
            requestIdentifiers, appAttestKeyIdentifier, base64AppleAttestationObject in
            if let acceptedSalesforceKeyRegistration {
                XCTAssertEqual(requestIdentifiers, acceptedSalesforceKeyRegistration.requestIdentifiers)
                XCTAssertEqual(appAttestKeyIdentifier, acceptedSalesforceKeyRegistration.appAttestKeyIdentifier)
                XCTAssertEqual(base64AppleAttestationObject, acceptedSalesforceKeyRegistration.base64AppleAttestationObject)
                return
            }
            // Salesforce accepts the first key-registration request; its
            // response is lost. This controlled response is intended for
            // testing purposes only.
            acceptedSalesforceKeyRegistration = (
                requestIdentifiers,
                appAttestKeyIdentifier,
                base64AppleAttestationObject
            )
            throw URLError(.networkConnectionLost)
        }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the lost Salesforce registration response")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .retry)
            }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(savedPendingKeyRegistration.phase, .registeringAppAttestKeyWithSalesforce)
            XCTAssertNotNil(acceptedSalesforceKeyRegistration)
            XCTAssertNil(simulatedAppAttestationServices.registered)
            XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)

            // Restore saved data and replace the actor before the later call.
            // This restoration is intended for testing purposes only.
            simulatedAppAttestationServices.pending = try JSONDecoder().decode(
                PendingAppleAppAttestKeyRegistration.self,
                from: JSONEncoder().encode(savedPendingKeyRegistration)
            )
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(
                simulatedAppAttestationServices.makeAppAttestationCoordinator()
            ) {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                let parameter = try await AppAttestation.generateSalesforceAttestationParameter(
                    for: credentials
                )
                XCTAssertFalse(parameter.isEmpty)
            }
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
            for input in simulatedAppAttestationServices.salesforceAppAttestKeyInputs {
                XCTAssertEqual(input.requestIdentifiers, savedPendingKeyRegistration.requestIdentifiers)
                XCTAssertEqual(input.appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
                XCTAssertEqual(input.base64AppleAttestationObject, savedPendingKeyRegistration.attestation?.base64EncodedString())
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, savedPendingKeyRegistration.keyId)
            XCTAssertNil(simulatedAppAttestationServices.pending)
        }
    }

    /// Checks Salesforce client-error responses report failed, and only the
    /// statuses a new key can fix retire the saved key, while waiting
    /// responses and server errors keep registration retryable.
    @MainActor
    func test_givenSalesforceRegistrationHTTPFailures_whenPublicMethodRuns_thenDistinguishesRejectionFromTemporaryOutcomes() async throws {
        let cases: [(Int, AppAttestationOperationError, Bool)] = [
            (400, .failed, true), (409, .failed, true), (410, .failed, true),
            (422, .failed, true), (401, .failed, false), (403, .failed, false),
            (404, .failed, false), (408, .retry, false), (425, .retry, false),
            (429, .retry, false), (500, .retry, false), (503, .retry, false)
        ]
        for (status, expected, replaced) in cases {
            let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
                at: .registeringAppAttestKeyWithSalesforce
            )
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: URL(string: "https://example.invalid/mobile/attest/registerkey")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: nil
            ))
            simulatedAppAttestationServices.salesforceAppAttestKeyOperation = { _, _, _ in
                throw RestClientError.apiFailed(
                    response: ["error": "synthetic_registration_failure"],
                    underlyingError: NSError(domain: "synthetic.salesforce.registration", code: status),
                    urlResponse: response
                )
            }
            try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
                for _ in 0..<2 {
                    do {
                        try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                        XCTFail("Expected the controlled HTTP registration failure")
                    } catch let error as AppAttestationOperationError {
                        XCTAssertEqual(error, expected, "HTTP \(status)")
                    }
                }
            }
            let retained = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertNil(simulatedAppAttestationServices.registered)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
            if replaced {
                // A rejection a new key can fix retires the saved key; the second
                // call registered a replacement key with its own challenge,
                // which the same response rejected in turn.
                XCTAssertNotEqual(retained.attemptId, savedPendingKeyRegistration.attemptId, "HTTP \(status)")
                XCTAssertNotEqual(retained.keyId, savedPendingKeyRegistration.keyId, "HTTP \(status)")
                XCTAssertEqual(retained.phase, .appleAppAttestKeyRejected)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            } else {
                XCTAssertEqual(retained.requestIdentifiers, savedPendingKeyRegistration.requestIdentifiers)
                XCTAssertEqual(retained.phase, .registeringAppAttestKeyWithSalesforce)
                XCTAssertEqual(retained.attemptId, savedPendingKeyRegistration.attemptId)
                XCTAssertEqual(retained.keyId, savedPendingKeyRegistration.keyId)
                XCTAssertEqual(retained.clientDataHash, savedPendingKeyRegistration.clientDataHash)
                XCTAssertEqual(retained.attestation, savedPendingKeyRegistration.attestation)
                XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
                XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
            }
            XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        }
    }

    /// Checks reporting a definitive rejection does not permanently prevent a
    /// later eligible call from registering a replacement key with Salesforce.
    @MainActor
    func test_givenDefinitiveSalesforceRegistrationRejection_whenLaterCallSucceeds_thenRegistersReplacementKeyAndGeneratesParameter() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            at: .registeringAppAttestKeyWithSalesforce
        )
        let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://example.invalid/mobile/attest/registerkey")!,
            statusCode: 400,
            httpVersion: nil,
            headerFields: nil
        ))
        simulatedAppAttestationServices.salesforceAppAttestKeyOperation = { _, _, _ in
            throw RestClientError.apiFailed(
                response: ["error": "invalid_attestation"],
                underlyingError: URLError(.networkConnectionLost),
                urlResponse: response
            )
        }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected the controlled definitive Salesforce rejection")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .failed)
                XCTAssertNil((error as NSError).userInfo[AppAttestation.requiredActionKey])
            }
            XCTAssertNil(simulatedAppAttestationServices.registered)
            XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
            simulatedAppAttestationServices.salesforceAppAttestKeyOperation = nil
            try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            let parameter = try await AppAttestation.generateSalesforceAttestationParameter(
                for: credentials
            )
            XCTAssertFalse(parameter.isEmpty)
        }
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
        let inputs = simulatedAppAttestationServices.salesforceAppAttestKeyInputs
        XCTAssertEqual(inputs.count, 2)
        XCTAssertEqual(inputs[0].appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
        XCTAssertNotEqual(inputs[1].appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, inputs[1].appAttestKeyIdentifier)
        XCTAssertNil(simulatedAppAttestationServices.pending)
    }

    /// Checks an exhausted saved revision reports failure instead of promising
    /// a retry that cannot save or send the request to register the key with
    /// Salesforce.
    @MainActor
    func test_givenSalesforceRegistrationRevisionLimit_whenPublicMethodRuns_thenFailsWithoutSending() async throws {
        let simulatedAppAttestationServices = try servicesWithRestoredPendingKeyRegistration(
            at: .registeringAppAttestKeyWithSalesforce
        )
        simulatedAppAttestationServices.pending?.revision = Int.max
        let savedPendingKeyRegistration = simulatedAppAttestationServices.pending
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("The saved revision cannot advance")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .failed)
            }
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, savedPendingKeyRegistration)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
    }

    @MainActor
    func test_givenRepeatedSalesforceRegistrationFailures_whenSamePublicMethodRepeats_thenRetainsSavedRequestWithoutFalseSuccess() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected the controlled Salesforce registration failure")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
                XCTAssertNil(simulatedAppAttestationServices.registered)
                XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
            }
            let savedPendingKeyRegistration = try XCTUnwrap(simulatedAppAttestationServices.pending)
            XCTAssertEqual(savedPendingKeyRegistration.phase, .registeringAppAttestKeyWithSalesforce)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            for input in simulatedAppAttestationServices.salesforceAppAttestKeyInputs {
                XCTAssertEqual(input.requestIdentifiers, savedPendingKeyRegistration.requestIdentifiers)
                XCTAssertEqual(input.appAttestKeyIdentifier, savedPendingKeyRegistration.keyId)
                XCTAssertEqual(input.base64AppleAttestationObject, savedPendingKeyRegistration.attestation?.base64EncodedString())
            }
        }
    }

    @MainActor
    func test_givenRegisteredKeyAndChallengeTimeout_whenSamePublicSalesforceAttestationParameterMethodRepeats_thenUsesFreshChallenge() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        simulatedAppAttestationServices.challengeFailures = 1
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTFail("Expected safe proof retry")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .retry) }
            let salesforceAttestationParameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
            XCTAssertFalse(salesforceAttestationParameter.isEmpty)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 2)
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        }
    }

    @MainActor
    func test_givenNoRegistration_whenPublicSalesforceAttestationParameterMethodCalled_thenFailsWithoutRegistering() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                XCTFail("Pure assertion must not register")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
        }
    }

    @MainActor
    func test_givenDisabledRequiredWork_whenPublicSalesforceKeyRegistrationMethodCalled_thenNamesExistingFlagWithoutMutation() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.enabled = false
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let retained = simulatedAppAttestationServices.pending
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            do {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                XCTFail("Expected supported prerequisite")
            } catch let error as AppAttestationOperationError {
                XCTAssertEqual(error, .actionRequired(.enableAppAttestation))
                XCTAssertEqual(AppAttestationOperationError(classifying: error as NSError), error)
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending, retained)
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
        }
    }

    func test_givenGeneratedKey_whenFirstChallengeFails_thenNextNormalCallRetainsThatKey() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.challengeFailures = 1
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.keyId, "synthetic-key-1")
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase.rawValue, "keyCreated")
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        _ = try await appAttestationCoordinator.attestationObject(for: requestIdentifiers())
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, "synthetic-key-1")
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    func test_givenForeignAcknowledgedCleanup_whenOtherAccountRequestsSalesforceAttestationParameter_thenPreservesForeignJournal() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        let foreign = pending(.salesforceAppAttestKeyAcceptanceSaved)
        simulatedAppAttestationServices.pending = foreign
        simulatedAppAttestationServices.registered = .init(attestationId: foreign.requestIdentifiers.attestationId,
                                   keyId: try XCTUnwrap(foreign.keyId))
        _ = try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: requestIdentifiers(account: "other-synthetic-account"))
        XCTAssertEqual(simulatedAppAttestationServices.pending, foreign)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.acceptedKeyIdentifierWrites, 0)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
    }

    @MainActor
    func test_givenSharedGateOffOnOffOn_whenEachSavedActionRuns_thenPreservesStateWhileDisabled() async throws {
        let originalEnabled = UserAccountManager.shared.appAttestationEnabled
        defer { UserAccountManager.shared.appAttestationEnabled = originalEnabled }
        let operations: [SavedAppAttestationAction] = [
            .retryAppleAttestationAndRegisterKeyWithSalesforce, .generateSalesforceAttestationParameter, .finishSavingSalesforceAppAttestKeyAcceptance
        ]
        for operation in operations {
            let simulatedAppAttestationServices = SimulatedAppAttestationServices()
            simulatedAppAttestationServices.enabledSource = { UserAccountManager.shared.appAttestationEnabled }
            switch operation {
            case .retryAppleAttestationAndRegisterKeyWithSalesforce: simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
            case .finishSavingSalesforceAppAttestKeyAcceptance: simulatedAppAttestationServices.pending = pending(.salesforceAppAttestKeyAcceptanceSaved)
            case .generateSalesforceAttestationParameter:
                simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device",
                                           keyId: "registered-synthetic-key")
            }
            let retained = simulatedAppAttestationServices.pending
            let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
            let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
            try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
                for (index, enabled) in [false, true, false, true].enumerated() {
                    UserAccountManager.shared.appAttestationEnabled = enabled
                    let beforePending = simulatedAppAttestationServices.pending
                    let beforeRegistered = simulatedAppAttestationServices.registered
                    let beforeEffects = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts
                    if !enabled {
                        do {
                            _ = try await AppAttestation.availableSavedAppAttestationActions(for: credentialIdentifiersAndValidity)
                            XCTFail("Disabled capabilities must report disabled")
                        } catch let error as InternalAppAttestationRecoveryError {
                            XCTAssertEqual(error, .userAccountManagerAppAttestationDisabled)
                        }
                        for disabledOperation in operations {
                            do {
                                _ = try await AppAttestation.performSavedAppAttestationAction(disabledOperation, for: credentialIdentifiersAndValidity)
                                XCTFail("Disabled recovery was admitted")
                            } catch let error as InternalAppAttestationRecoveryError {
                                XCTAssertEqual(error, .userAccountManagerAppAttestationDisabled)
                            }
                        }
                        XCTAssertEqual(simulatedAppAttestationServices.pending, beforePending)
                        XCTAssertEqual(simulatedAppAttestationServices.registered, beforeRegistered)
                        XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, beforeEffects)
                    } else {
                        let selected = index == 1 ? operation : .generateSalesforceAttestationParameter
                        let availableActions = try await AppAttestation.availableSavedAppAttestationActions(for: credentialIdentifiersAndValidity)
                        XCTAssertTrue(availableActions.contains(selected))
                        let result = try await AppAttestation.performSavedAppAttestationAction(selected, for: credentialIdentifiersAndValidity)
                        if selected == .generateSalesforceAttestationParameter {
                            guard case .salesforceAttestationParameter(let salesforceAttestationParameter) = result else {
                                return XCTFail("Expected an enabled assertion")
                            }
                            XCTAssertFalse(salesforceAttestationParameter.isEmpty)
                        } else {
                            XCTAssertEqual(result, .appAttestKeyRegisteredWithSalesforce)
                        }
                    }
                }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            if operation == .retryAppleAttestationAndRegisterKeyWithSalesforce {
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, retained?.keyId)
                XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, retained?.clientDataHash)
            } else {
                XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
                XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
            }
        }
    }

    @MainActor
    func test_givenStartedSavedAppleAttestationRetry_whenSharedGateTurnsOff_thenCompletesAndDisablesNextOperation() async throws {
        let originalEnabled = UserAccountManager.shared.appAttestationEnabled
        defer { UserAccountManager.shared.appAttestationEnabled = originalEnabled }
        UserAccountManager.shared.appAttestationEnabled = true
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.enabledSource = { UserAccountManager.shared.appAttestationEnabled }
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let enteredApple = expectation(description: "Recovery admitted before toggle")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            enteredApple.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        let admitted = Task {
            try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
                try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: credentialIdentifiersAndValidity)
            }
        }
        await fulfillment(of: [enteredApple], timeout: 2)
        UserAccountManager.shared.appAttestationEnabled = false
        await controlledAppleAppAttestResponse.release()
        let completed = try await admitted.value
        XCTAssertEqual(completed, .appAttestKeyRegisteredWithSalesforce)
        let completedAssociation = try XCTUnwrap(simulatedAppAttestationServices.registered)
        let beforeEffects = simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts
        try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
            do {
                _ = try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: credentialIdentifiersAndValidity)
                XCTFail("The next operation must observe disabled")
            } catch let error as InternalAppAttestationRecoveryError {
                XCTAssertEqual(error, .userAccountManagerAppAttestationDisabled)
            }
            XCTAssertEqual(simulatedAppAttestationServices.registered, completedAssociation)
            XCTAssertNil(simulatedAppAttestationServices.pending)
            XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, beforeEffects)
            UserAccountManager.shared.appAttestationEnabled = true
            let result = try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: credentialIdentifiersAndValidity)
            guard case .salesforceAttestationParameter = result else { return XCTFail("Expected fresh proof after enabling") }
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
    }

    func test_givenSavedAppleAttestationRetryInFlight_whenSavedActionAndSalesforceParameterCallsOverlap_thenSharedActorRejectsBoth() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let enteredApple = expectation(description: "Retained Apple retry started")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            enteredApple.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let credentialIdentifiersAndValidity = credentialIdentifiersAndValidity()
        let first = Task {
            try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
                try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: credentialIdentifiersAndValidity)
            }
        }
        await fulfillment(of: [enteredApple], timeout: 2)
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
                try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: credentialIdentifiersAndValidity)
            }
            XCTFail("Overlapping recovery was admitted")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .anotherAppAttestationCallInProgress)
        }
        await expectFailure(.anotherAppAttestationCallInProgress) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        await controlledAppleAppAttestResponse.release()
        let result = try await first.value
        XCTAssertEqual(result, .appAttestKeyRegisteredWithSalesforce)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    func test_givenSavedAppleAttestationRetryCancelled_whenAppleCompletes_thenRetainsOutcomeWithoutRegistrationOrSuccess() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let enteredApple = expectation(description: "Cancellable retained Apple retry started")
        let controlledAppleAppAttestResponse = ControlledAppleAppAttestResponse()
        simulatedAppAttestationServices.appleOperation = {
            enteredApple.fulfill()
            await controlledAppleAppAttestResponse.wait()
            return Data([1, 2, 3])
        }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let task = Task {
            try await AppAttestation.$savedAppAttestationActionsOverride.withValue(appAttestationCoordinator) {
                try await AppAttestation.performSavedAppAttestationAction(.retryAppleAttestationAndRegisterKeyWithSalesforce, for: self.credentialIdentifiersAndValidity())
            }
        }
        await fulfillment(of: [enteredApple], timeout: 2)
        task.cancel()
        await controlledAppleAppAttestResponse.release()
        do {
            _ = try await task.value
            XCTFail("Cancelled recovery returned success")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .appleAttestationObjectSaved)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.attestation, Data([1, 2, 3]))
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
    }

    @MainActor
    func test_givenAcknowledgedRepair_whenSalesforceParameterFeedsTokenThenAccessTokenAuthorizesResources_thenNewCredentialsAreUsable() async throws {
        let credentials = try XCTUnwrap(OAuthCredentials(
            identifier: "synthetic-capability-\(UUID().uuidString)", clientId: "synthetic-client",
            encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        credentials.redirectUri = "synthetic://callback"
        credentials.accessToken = "stale-synthetic-access"
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let coordinator = SFOAuthCoordinator(credentials: credentials)
        let attempt = try XCTUnwrap(coordinator.value(forKey: "authAttempt") as? AuthAttempt)
        AppAttestation.trackAppAttestationLoginAttemptCredentials(attempt, credentials: credentials)
        defer { attempt.invalidate() }
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        var acknowledgement = PendingAppleAppAttestKeyRegistration(requestIdentifiers: .init(attestationId: "synthetic-device",
            domain: "example.invalid", consumerKey: "synthetic-client",
            credentialsIdentifier: credentials.identifier), attemptId: UUID(),
            keyId: "retained-synthetic-key", clientDataHash: Data(repeating: 7, count: 32))
        acknowledgement.phase = .salesforceAppAttestKeyAcceptanceSaved
        simulatedAppAttestationServices.pending = acknowledgement
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        let originalEnabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = originalEnabled }
        try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(appAttestationCoordinator) {
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
            }
        }
        let collected = await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([])) {
            await AppAttestation.$appAttestationCoordinatorOverride.withValue(appAttestationCoordinator) {
                await AppAttestation.attestationIfEnabled(for: credentials) {
                    !attempt.isInvalidated
                }
            }
        }
        let salesforceAttestationParameter = try XCTUnwrap(collected)
        let sdk = SalesforceManager.shared
        let originalDPoP = sdk.usesDPoP
        sdk.usesDPoP = false
        defer { sdk.usesDPoP = originalDPoP }
        coordinator.setValue("synthetic-code", forKey: "approvalCode")
        coordinator.setValue("synthetic-verifier", forKey: "codeVerifier")
        let transport = SimulatedOAuthTokenTransport()
        let delegate = OAuthTokenResultCollector()
        coordinator.authClient = transport
        coordinator.delegate = delegate
        coordinator.exchangeApprovalCode(withAttestation: salesforceAttestationParameter)
        XCTAssertEqual(delegate.successes, 1)
        XCTAssertEqual(delegate.failures, 0)
        XCTAssertEqual(credentials.accessToken, "repaired-synthetic-access")
        let tokenRequest = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(tokenRequest.url?.path, "/services/oauth2/token")
        let body = try XCTUnwrap(tokenRequest.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertTrue(body.contains("attestation=\(salesforceAttestationParameter.sfsdk_stringByURLEncoding())"))
        XCTAssertEqual(transport.requests.count, 1)
        let account = UserAccount(credentials: credentials)
        let client = ResourcesTestClient(appAttestationTestUser: account)
        defer { client.removeTestNetworkSessions() }
        let request = client.request(forResources: nil)
        XCTAssertTrue(request.requiresAuthentication)
        let response = try await client.send(request: request)
        XCTAssertEqual((response.urlResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNotNil(try response.asJson() as? [String: String])
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
    }
}

// MARK: - App Attestation Account Lifecycle

/// Creates a logged-in SDK account with synthetic credentials held only in
/// memory.
///
/// - Parameter credentialsIdentifier: Mobile SDK identifier for this test's
/// credential set.
/// - Returns: An account eligible for SDK App Attestation tracking.
///
/// This is intended for testing purposes only.
@MainActor
private func makeAppAttestationTestAccount(
    credentialsIdentifier: String = "synthetic-session-\(UUID().uuidString)"
) throws -> UserAccount {
    let credentials = try XCTUnwrap(OAuthCredentials(
        identifier: credentialsIdentifier,
        clientId: "synthetic-client",
        encrypted: false,
        storageType: .none
    ))
    credentials.domain = "example.invalid"
    credentials.userId = "005000000000001AAA"
    credentials.organizationId = "00D000000000001AAA"
    credentials.refreshToken = "synthetic-in-memory-refresh"
    return UserAccount(credentials: credentials)
}

/// Stores synthetic SDK accounts in memory and injects save/delete failures.
/// This is intended for testing purposes only.
private final class SimulatedAppAttestationAccountPersister: NSObject, SFUserAccountPersister {
    /// Accounts returned on the next SDK load. This is intended for testing
    /// purposes only.
    var accounts: [UserAccountIdentity: UserAccount] = [:]

    /// Whether account saving fails. This is intended for testing purposes
    /// only.
    var rejectsSave = false

    /// Whether account deletion fails. This is intended for testing purposes
    /// only.
    var rejectsDeletion = false

    /// Saves an account or reports the injected failure.
    ///
    /// - Parameter userAccount: Synthetic account to save.
    ///
    /// This is intended for testing purposes only.
    func saveAccount(forUser userAccount: UserAccount) throws {
        if rejectsSave { throw NSError(domain: "SyntheticAccountSave", code: 1) }
        accounts[userAccount.accountIdentity] = userAccount
    }

    /// Returns the synthetic saved accounts.
    ///
    /// - Parameter error: SDK error output, left unchanged because this
    /// in-memory account read does not fail.
    /// - Returns: Accounts supplied for this test's next SDK load.
    ///
    /// This is intended for testing purposes only.
    func fetchAllAccounts(
        _ error: AutoreleasingUnsafeMutablePointer<NSError>
    ) -> [UserAccountIdentity: UserAccount] {
        accounts
    }

    /// Deletes an account or reports the injected failure.
    ///
    /// - Parameter user: Synthetic account to delete.
    ///
    /// This is intended for testing purposes only.
    func deleteAccount(forUser user: UserAccount) throws {
        if rejectsDeletion { throw NSError(domain: "SyntheticAccountDeletion", code: 1) }
        accounts.removeValue(forKey: user.accountIdentity)
    }
}

extension SavedAppAttestationActionsAndRequestValidityTests {
    /// Checks that tracking eligible credentials again creates a distinct
    /// check while the invalidated request stays unable to write or complete.
    func test_givenInvalidatedCredentials_whenEligibleTrackingResumes_thenOldCheckRemainsInvalid() throws {
        let tracker = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let credentials = NSObject()
        let identifiers = AppAttestation.AppAttestationCredentialIdentifiers(
            domain: "example.invalid",
            consumerKey: "synthetic-client",
            credentialsIdentifier: "synthetic-session"
        )
        tracker.trackCredentials(
            account: account,
            credentials: credentials,
            credentialIdentifiers: identifiers,
            eligible: true
        )
        let original = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: account,
            credentials: credentials,
            credentialIdentifiers: identifiers
        ))
        tracker.invalidate(account: account)
        tracker.trackCredentials(
            account: account,
            credentials: credentials,
            credentialIdentifiers: identifiers,
            eligible: true
        )
        let current = try XCTUnwrap(tracker.requestValidityForAccountCredentials(
            account: account,
            credentials: credentials,
            credentialIdentifiers: identifiers
        ))
        XCTAssertNotEqual(original.validityIdentifier, current.validityIdentifier)
        XCTAssertTrue(current.isOriginalRequestValid)
        XCTAssertFalse(original.isOriginalRequestValid)
        var originalWriteRan = false
        XCTAssertThrowsError(try original.whileRequestIsValid { originalWriteRan = true })
        XCTAssertFalse(originalWriteRan)
    }

    /// Checks that logging-out, logged-out and deleted SDK accounts cannot
    /// publish a new App Attestation check through ordinary account tracking.
    @MainActor
    func test_givenIneligibleSDKAccount_whenTrackingRepeats_thenCannotIssueNewCheck() throws {
        for state in ["loggingOut", "notLoggedIn", "deleted"] {
            let account = try makeAppAttestationTestAccount()
            AppAttestation.trackAppAttestationAccountCredentials(account)
            defer { AppAttestation.invalidateAppAttestationAccountObject(account) }
            try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
                let original = try AppAttestation.credentialIdentifiersAndValidity(for: account.credentials)
                AppAttestation.invalidateAppAttestationAccountObject(account)
                if state == "deleted" {
                    account.setValue(true, forKey: "userDeleted")
                } else {
                    let loginState: UserAccount.LoginState = state == "loggingOut" ? .loggingOut : .notLoggedIn
                    account.setValue(loginState.rawValue, forKey: "loginState")
                }
                AppAttestation.trackAppAttestationAccountCredentials(account)
                XCTAssertFalse(original.requestValidity.isOriginalRequestValid)
                XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: account.credentials))
            }
        }
    }
}

extension AppAttestationCoordinatorTests {
    /// Account changes that invalidate issued checks without completing a new
    /// authentication. This is intended for testing purposes only.
    private enum AccountPersistenceChange {
        case failedSave
        case failedDeletion
        case clearedCache
    }

    /// Checks fresh App Attestation preparation after an SDK account save
    /// fails and the still-saved account is loaded again.
    @MainActor
    func test_givenFailedAccountSave_whenAccountReloads_thenFreshAttestationSucceeds() async throws {
        try await assertFreshAttestationAfterAccountPersistenceChange(.failedSave)
    }

    /// Checks fresh App Attestation preparation after an SDK account delete
    /// fails and the still-saved account is loaded again.
    @MainActor
    func test_givenFailedAccountDeletion_whenAccountReloads_thenFreshAttestationSucceeds() async throws {
        try await assertFreshAttestationAfterAccountPersistenceChange(.failedDeletion)
    }

    /// Checks that clearing and reloading the SDK account cache does not
    /// require reauthentication merely to prepare App Attestation.
    @MainActor
    func test_givenClearedAccountCache_whenAccountReloads_thenFreshAttestationSucceeds() async throws {
        try await assertFreshAttestationAfterAccountPersistenceChange(.clearedCache)
    }

    /// Exercises real SDK account persistence methods with in-memory storage,
    /// then checks rejection of the old result and fresh public App
    /// Attestation calls.
    ///
    /// - Parameter change: Account save, deletion or cache change to exercise.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertFreshAttestationAfterAccountPersistenceChange(
        _ change: AccountPersistenceChange
    ) async throws {
        let manager = UserAccountManager()
        let persister = SimulatedAppAttestationAccountPersister()
        manager.accountPersister = persister
        let account = try makeAppAttestationTestAccount()
        try manager.upsert(account)
        XCTAssertTrue(manager.userAccount(for: account.credentials) === account)
        let original = try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            try AppAttestation.credentialIdentifiersAndValidity(for: account.credentials)
        }
        defer { AppAttestation.invalidateAppAttestationAccountObject(account) }

        switch change {
        case .failedSave:
            persister.rejectsSave = true
            XCTAssertThrowsError(try manager.upsert(account))
            persister.rejectsSave = false
        case .failedDeletion:
            persister.rejectsDeletion = true
            XCTAssertThrowsError(try manager.delete(account))
            persister.rejectsDeletion = false
        case .clearedCache:
            manager.clearAllAccountState()
        }
        XCTAssertFalse(original.requestValidity.isOriginalRequestValid)

        // A real load may construct different objects with the same saved SDK
        // credential identifier. This replacement is intended for testing
        // purposes only.
        let restored = try makeAppAttestationTestAccount(
            credentialsIdentifier: account.credentials.identifier
        )
        persister.accounts = [restored.accountIdentity: restored]
        try manager.loadAllUserAccounts()
        XCTAssertTrue(manager.userAccount(for: restored.credentials) === restored)
        defer { AppAttestation.invalidateAppAttestationAccountObject(restored) }

        let services = SimulatedAppAttestationServices()
        try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([restored])) {
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(services.makeAppAttestationCoordinator()) {
                let current = try AppAttestation.credentialIdentifiersAndValidity(for: restored.credentials)
                XCTAssertNotEqual(original.requestValidity.validityIdentifier, current.requestValidity.validityIdentifier)
                XCTAssertTrue(current.requestValidity.isOriginalRequestValid)
                do {
                    _ = try await AppAttestation.attestationIfCurrent(
                        requestValidity: original.requestValidity,
                        isOriginalRequestValid: { true }
                    ) { "synthetic-old-parameter" }
                    XCTFail("The original request must not deliver after account restoration")
                } catch let error as InternalAppAttestationRecoveryError {
                    XCTAssertEqual(error, .originalRequestInvalidatedOrSavedAppAttestDataChanged)
                }
                try await AppAttestation.registerAppAttestKeyWithSalesforce(for: restored.credentials)
                let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: restored.credentials)
                XCTAssertFalse(parameter.isEmpty)
            }
        }
        XCTAssertFalse(original.requestValidity.isOriginalRequestValid)
        XCTAssertEqual(services.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(services.salesforceAppAttestKeyRequests, 1)
        XCTAssertEqual(services.appleAssertionInputs.count, 1)
    }
}

extension AppAttestationCoordinatorTests {
    /// Explicit App Attestation methods whose responses can arrive after an
    /// account check is invalidated. This is intended for testing purposes
    /// only.
    private enum ExplicitAppAttestationMethod {
        case registerKey
        case generateParameter
    }

    /// Checks that a late Apple attestation response cannot complete an old
    /// registration call using a newly created account check.
    @MainActor
    func test_givenRegistrationInFlight_whenSDKAccountIsTrackedAgain_thenOldCallFailsAndNewCallSucceeds() async throws {
        try await assertReplacementCheckCannotCompleteOldExplicitCall(.registerKey)
    }

    /// Checks that a late Apple assertion cannot complete an old explicit
    /// parameter call using a newly created account check.
    @MainActor
    func test_givenAssertionInFlight_whenSDKAccountIsTrackedAgain_thenOldCallFailsAndNewCallSucceeds() async throws {
        try await assertReplacementCheckCannotCompleteOldExplicitCall(.generateParameter)
    }

    /// Holds an Apple response while the original account check is invalidated
    /// and ordinary SDK tracking creates a replacement for the same objects.
    ///
    /// - Parameter method: Explicit public App Attestation method to exercise.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func assertReplacementCheckCannotCompleteOldExplicitCall(
        _ method: ExplicitAppAttestationMethod
    ) async throws {
        let services = SimulatedAppAttestationServices()
        let response = ControlledAppleAppAttestResponse()
        let entered = expectation(description: "Apple App Attest response held")
        if method == .registerKey {
            services.appleOperation = {
                entered.fulfill()
                await response.wait()
                return Data([1, 2, 3])
            }
        } else {
            services.registered = .init(attestationId: "synthetic-device", keyId: "synthetic-accepted-key")
            services.appleAssertionOperation = {
                entered.fulfill()
                await response.wait()
                return Data([4, 5, 6])
            }
        }
        let account = try makeAppAttestationTestAccount()
        let credentials = account.credentials
        AppAttestation.trackAppAttestationAccountCredentials(account)
        defer { AppAttestation.invalidateAppAttestationAccountObject(account) }

        try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(services.makeAppAttestationCoordinator()) {
                let original = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
                let operation: Task<Void, Error> = Task { @MainActor in
                    switch method {
                    case .registerKey:
                        try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    case .generateParameter:
                        _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    }
                }
                await fulfillment(of: [entered], timeout: 3)
                let countsBeforeInvalidation = services.serviceCallAndKeychainWriteCounts
                let pendingBeforeInvalidation = services.pending
                AppAttestation.invalidateAppAttestationAccountObject(account)
                AppAttestation.trackAppAttestationAccountCredentials(account)
                let current = try? AppAttestation.credentialIdentifiersAndValidity(for: credentials)
                await response.release()

                do {
                    try await operation.value
                    XCTFail("The old App Attestation call must fail after invalidation")
                } catch let error as AppAttestationOperationError {
                    XCTAssertEqual(error, .failed)
                }
                XCTAssertFalse(original.requestValidity.isOriginalRequestValid)
                if method == .registerKey {
                    // Keep the confirmed Apple result for this exact pending
                    // attempt, but do not register it with Salesforce or save
                    // an accepted key for the invalidated call.
                    var expected = try XCTUnwrap(pendingBeforeInvalidation)
                    expected.attestation = Data([1, 2, 3])
                    try expected.advance(to: .appleAttestationObjectSaved)
                    XCTAssertEqual(services.pending, expected)
                    XCTAssertEqual(services.pendingKeyRegistrationWrites, countsBeforeInvalidation[5] + 1)
                    XCTAssertEqual(
                        Array(services.serviceCallAndKeychainWriteCounts.prefix(5)),
                        Array(countsBeforeInvalidation.prefix(5))
                    )
                    XCTAssertNil(services.registered)
                    XCTAssertEqual(services.acceptedKeyIdentifierWrites, 0)
                } else {
                    XCTAssertEqual(services.serviceCallAndKeychainWriteCounts, countsBeforeInvalidation)
                }
                let replacement = try XCTUnwrap(current)
                XCTAssertTrue(replacement.requestValidity.isOriginalRequestValid)
                XCTAssertNotEqual(original.requestValidity.validityIdentifier, replacement.requestValidity.validityIdentifier)

                // Release response controls before exercising a fresh call.
                // These overrides are intended for testing purposes only.
                services.appleOperation = nil
                services.appleAssertionOperation = nil
                switch method {
                case .registerKey:
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTAssertNotNil(services.registered)
                    XCTAssertNil(services.pending)
                case .generateParameter:
                    let parameter = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    XCTAssertFalse(parameter.isEmpty)
                }
                XCTAssertFalse(original.requestValidity.isOriginalRequestValid)
            }
        }
    }

    /// Checks the production refresh path omits an Apple assertion prepared
    /// for an invalidated account check even after a replacement is published.
    /// A fresh optional call can then prepare a new parameter.
    @available(*, deprecated, message: "Exercises the production SFOAuthSessionRefresher implementation.")
    @MainActor
    func test_givenRefreshAssertionInFlight_whenSDKAccountIsTrackedAgain_thenTokenRequestOmitsOldParameter() async throws {
        let services = SimulatedAppAttestationServices()
        services.registered = .init(attestationId: "synthetic-device", keyId: "synthetic-accepted-key")
        let response = ControlledAppleAppAttestResponse()
        let entered = expectation(description: "Refresh Apple assertion held")
        services.appleAssertionOperation = {
            entered.fulfill()
            await response.wait()
            return Data([4, 5, 6])
        }
        let transport = SimulatedOAuthTokenTransport()
        transport.statusCode = 400
        transport.responseProvider = { _ in
            Data("{\"error\":\"invalid_grant\",\"error_description\":\"synthetic rejection\"}".utf8)
        }
        let manager = UserAccountManager.shared
        let originalFactory = manager.authClient
        let wasEnabled = manager.appAttestationEnabled
        let sdk = SalesforceManager.shared
        let usedDPoP = sdk.usesDPoP
        manager.authClient = { transport }
        manager.appAttestationEnabled = true
        sdk.usesDPoP = false
        defer {
            manager.authClient = originalFactory
            manager.appAttestationEnabled = wasEnabled
            sdk.usesDPoP = usedDPoP
        }
        let account = try makeAppAttestationTestAccount()
        let credentials = account.credentials
        credentials.redirectUri = "synthetic://callback"
        credentials.instanceUrl = URL(string: "https://example.invalid")
        AppAttestation.trackAppAttestationAccountCredentials(account)
        defer { AppAttestation.invalidateAppAttestationAccountObject(account) }

        try await AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            try await AppAttestation.$appAttestationCoordinatorOverride.withValue(services.makeAppAttestationCoordinator()) {
                let original = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
                let refresher = SFOAuthSessionRefresher(credentials: credentials)
                // Keep SFOAuthSessionRefresher alive through its test callbacks.
                // This lifetime control is intended for testing purposes only.
                defer { withExtendedLifetime(refresher) {} }
                let finished = expectation(description: "Controlled refresh response delivered")
                refresher.refreshSession(completion: { _ in
                    XCTFail("Expected the synthetic OAuth rejection")
                    finished.fulfill()
                }, error: { error in
                    XCTAssertEqual((error as NSError).domain, kSFOAuthErrorDomain)
                    XCTAssertEqual((error as NSError).code, Int(kSFOAuthErrorInvalidGrant))
                    finished.fulfill()
                })
                await fulfillment(of: [entered], timeout: 3)
                AppAttestation.invalidateAppAttestationAccountObject(account)
                AppAttestation.trackAppAttestationAccountCredentials(account)
                let current = try? AppAttestation.credentialIdentifiersAndValidity(for: credentials)
                await response.release()
                await fulfillment(of: [finished], timeout: 3)

                XCTAssertFalse(original.requestValidity.isOriginalRequestValid)
                let replacement = try XCTUnwrap(current)
                XCTAssertTrue(replacement.requestValidity.isOriginalRequestValid)
                XCTAssertNotEqual(original.requestValidity.validityIdentifier, replacement.requestValidity.validityIdentifier)
                XCTAssertEqual(transport.requests.count, 1)
                try assertNoAttestationParameter(in: XCTUnwrap(transport.requests.first))
                XCTAssertEqual(services.acceptedKeyIdentifierWrites, 0)
                XCTAssertEqual(services.pendingKeyRegistrationWrites, 0)
                services.appleAssertionOperation = nil
                let fresh = await AppAttestation.attestationIfEnabled(
                    for: credentials,
                    isOriginalRequestValid: { true }
                )
                XCTAssertNotNil(fresh)
                XCTAssertEqual(services.appleAssertionInputs.count, 2)
                XCTAssertFalse(original.requestValidity.isOriginalRequestValid)
            }
        }
    }
}

// MARK: - App Attestation NSError Classification Coverage

extension AppAttestationTests {
    /// Checks that Objective-C metadata preserves each supported prerequisite
    /// when the error is reconstructed outside Swift's enum bridge.
    func test_givenRequiredActionMetadata_whenNSErrorIsReconstructed_thenRetainsSpecificAction() {
        let actions: [AppAttestationRequiredAction] = [
            .enableAppAttestation, .useCurrentAccountCredentials,
            .correctDomain, .correctConsumerKey
        ]

        for action in actions {
            let category = AppAttestationOperationError.actionRequired(action)
            let error = NSError(
                domain: AppAttestationOperationError.errorDomain,
                code: category.errorCode,
                userInfo: category.errorUserInfo
            )
            XCTAssertEqual(AppAttestationOperationError(classifying: error), category)
        }
    }

    /// Checks that absent, unknown and incorrectly typed prerequisites cannot
    /// become an actionable App Attestation error.
    func test_givenMalformedRequiredActionMetadata_whenClassified_thenReturnsNoCategory() {
        let invalidActions: [Any?] = [nil, 42, "unknownAction"]

        for action in invalidActions {
            var metadata: [String: Any] = [
                AppAttestation.operationErrorCategoryKey: "actionRequired"
            ]
            metadata[AppAttestation.requiredActionKey] = action
            let error = NSError(domain: "synthetic.error", code: 2, userInfo: metadata)
            XCTAssertNil(AppAttestationOperationError(classifying: error))
        }
    }

    /// Checks that valid retry/failed metadata is recognized independently of
    /// Swift bridging and unrelated metadata is left unclassified.
    func test_givenCategoryMetadata_whenClassified_thenRecognizesOnlySupportedValues() {
        for category in [AppAttestationOperationError.retry, .failed] {
            let error = NSError(
                domain: "synthetic.oauth", code: 19, userInfo: category.errorUserInfo
            )
            XCTAssertEqual(AppAttestationOperationError(classifying: error), category)
        }

        for category: Any in ["unknownCategory", 1] {
            let error = NSError(domain: "synthetic.error", code: 1, userInfo: [
                AppAttestation.operationErrorCategoryKey: category
            ])
            XCTAssertNil(AppAttestationOperationError(classifying: error))
        }
    }

    /// Checks that nested task/URL cancellation takes precedence over retry
    /// metadata and is rethrown without an App Attestation classification.
    func test_givenUnderlyingCancellationAndRetryMetadata_whenClassified_thenPreservesCancellation() {
        for cancellation: Error in [CancellationError(), URLError(.cancelled)] {
            let wrapper = NSError(domain: "synthetic.wrapper", code: 1, userInfo: [
                NSUnderlyingErrorKey: cancellation,
                AppAttestation.operationErrorCategoryKey: "retry"
            ])
            XCTAssertNil(AppAttestationOperationError(classifying: wrapper))
            XCTAssertThrowsError(try AppAttestation.preserveCancellation(wrapper)) { error in
                XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
            }
        }
    }

    /// Checks that Salesforce REST error wrapping retains URL cancellation
    /// rather than converting it into a recovery category.
    func test_givenRESTWrappedCancellation_whenPreserved_thenRetainsURLCancellation() {
        let error = RestClientError.apiFailed(
            response: nil, underlyingError: URLError(.cancelled), urlResponse: nil
        )
        XCTAssertNil(AppAttestationOperationError(classifying: error))
        XCTAssertThrowsError(try AppAttestation.preserveCancellation(error)) { underlying in
            XCTAssertEqual((underlying as? URLError)?.code, .cancelled)
        }
    }

    /// Checks the bounded cancellation search handles supported nesting and
    /// stops at its limit without treating unrelated errors as cancellation.
    func test_givenDeepUnderlyingErrors_whenPreserved_thenBoundsCancellationSearch() {
        var error: Error = URLError(.cancelled)
        for _ in 0..<7 {
            error = NSError(domain: "synthetic.wrapper", code: 1, userInfo: [
                NSUnderlyingErrorKey: error
            ])
        }
        XCTAssertThrowsError(try AppAttestation.preserveCancellation(error)) { underlying in
            XCTAssertEqual((underlying as? URLError)?.code, .cancelled)
        }

        let beyondLimit = NSError(domain: "synthetic.wrapper", code: 1, userInfo: [
            NSUnderlyingErrorKey: error
        ])
        XCTAssertNoThrow(try AppAttestation.preserveCancellation(beyondLimit))
        XCTAssertNoThrow(try AppAttestation.preserveCancellation(URLError(.timedOut)))
    }

    /// Checks Salesforce OAuth annotation preserves the wire error while
    /// replacing stale actionable metadata with the supported failed category.
    func test_givenOAuthAttestationFailureWithRequiredAction_whenAnnotated_thenRemovesStaleAction() {
        for wire in ["app_attest_failed", "app_attest_failed_retry"] {
            let original = NSError(domain: kSFOAuthErrorDomain, code: 17, userInfo: [
                kSFOAuthError: wire,
                "syntheticAdditionalField": "preserved",
                AppAttestation.operationErrorCategoryKey: "actionRequired",
                AppAttestation.requiredActionKey: "correctDomain"
            ])
            let annotated = AppAttestation.oauthErrorWithAppAttestationCategory(original)
            XCTAssertEqual(annotated.domain, original.domain)
            XCTAssertEqual(annotated.code, original.code)
            XCTAssertEqual(annotated.userInfo[kSFOAuthError] as? String, wire)
            XCTAssertEqual(annotated.userInfo["syntheticAdditionalField"] as? String, "preserved")
            XCTAssertEqual(AppAttestationOperationError(classifying: annotated), .failed)
            XCTAssertNil(annotated.userInfo[AppAttestation.requiredActionKey])
        }
    }
}

// MARK: - Production Pending Keychain Adapter Coverage

extension AppAttestationTests {
    /// Checks the production adapter preserves every saved pending field,
    /// removes only pending data, and tolerates repeated removal.
    func test_givenPendingKeyRegistration_whenProductionAdapterSavesAndRemoves_thenPreservesAcceptedKey() throws {
        try withPreservedPendingAppAttestKeychainData {
            let services = AppAttestationKeychainServices()
            let accepted = AppAttestation.AttestationKeychainItem(
                attestationId: "synthetic-device", keyId: "synthetic-accepted-key"
            )
            try services.writeSalesforceAcceptedAppAttestKey(accepted)
            let pending = AppAttestation.PendingAppleAppAttestKeyRegistration(
                requestIdentifiers: .init(
                    attestationId: "synthetic-device", domain: "example.invalid",
                    consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-session"
                ),
                attemptId: UUID(), keyId: "synthetic-pending-key",
                clientDataHash: Data(repeating: 7, count: 32)
            )

            try services.writePendingSalesforceKeyRegistration(pending)
            XCTAssertEqual(try services.readPendingSalesforceKeyRegistration(), pending)
            try services.writePendingSalesforceKeyRegistration(nil)
            XCTAssertNil(try services.readPendingSalesforceKeyRegistration())
            try services.writePendingSalesforceKeyRegistration(nil)
            XCTAssertEqual(try services.readSalesforceAcceptedAppAttestKey?(), accepted)
        }
    }

    /// Checks malformed saved pending bytes fail decoding without being
    /// silently removed or replaced by the production reader.
    func test_givenMalformedPendingKeychainData_whenProductionReaderRuns_thenPreservesBytesAndThrows() throws {
        try withPreservedPendingAppAttestKeychainData {
            let malformed = Data("not pending-registration JSON".utf8)
            let write = KeychainHelper.write(
                service: AppAttestation.pendingKeyName, data: malformed,
                account: nil, cacheMode: .disabled
            )
            XCTAssertTrue(write.success)
            XCTAssertThrowsError(
                try AppAttestationKeychainServices().readPendingSalesforceKeyRegistration()
            ) { XCTAssertTrue($0 is DecodingError) }
            XCTAssertEqual(KeychainHelper.read(
                service: AppAttestation.pendingKeyName, account: nil, cacheMode: .disabled
            ).data, malformed)
        }
    }

    /// Preserves this simulator fixture's pending Keychain bytes around a
    /// synchronous test operation and verifies restoration afterward.
    ///
    /// - Parameter operation: Test action using the pending App Attest entry.
    ///
    /// This is intended for testing purposes only.
    private func withPreservedPendingAppAttestKeychainData(
        _ operation: () throws -> Void
    ) throws {
        let original = KeychainHelper.read(
            service: AppAttestation.pendingKeyName, account: nil, cacheMode: .disabled
        )
        guard original.success || original.status == errSecItemNotFound else {
            return XCTFail("Cannot preserve the simulator's pending Keychain data")
        }
        defer {
            if let data = original.data {
                XCTAssertTrue(KeychainHelper.write(
                    service: AppAttestation.pendingKeyName, data: data,
                    account: nil, cacheMode: .disabled
                ).success)
            } else {
                let removal = KeychainHelper.remove(
                    service: AppAttestation.pendingKeyName, account: nil, cacheMode: .disabled
                )
                XCTAssertTrue(removal.success || removal.status == errSecItemNotFound)
            }
            XCTAssertEqual(KeychainHelper.read(
                service: AppAttestation.pendingKeyName, account: nil, cacheMode: .disabled
            ).data, original.data)
        }
        try operation()
    }
}

// MARK: - Saved App Attestation Read Failure Coverage

extension AppAttestationCoordinatorTests {
    /// Checks unavailable or malformed accepted-key data ends inspection
    /// before another storage read or any provider/request work can begin.
    func test_givenUnavailableOrMalformedAcceptedKeyData_whenInspected_thenStopsBeforePendingRead() async {
        for unavailable in [true, false] {
            var pendingReads = 0
            var services = AppAttestationKeychainServices()
            services.readSalesforceAcceptedAppAttestKey = unavailable ? nil : {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: [], debugDescription: "synthetic malformed accepted key"
                ))
            }
            services.readPendingSalesforceKeyRegistration = {
                pendingReads += 1
                return nil
            }
            let coordinator = AppAttestationCoordinator(keychainServices: services)
            do {
                _ = try await coordinator.savedAppAttestationData(for: requestIdentifiers())
                XCTFail("Expected unavailable or malformed saved-key failure")
            } catch {
                let reason: UnsupportedSavedAppAttestationActionReason = unavailable
                    ? .savedSalesforceAppAttestationDataAccessUnavailable
                    : .savedAppAttestationDataInvalidOrUnsupported
                XCTAssertEqual(error as? InternalAppAttestationRecoveryError,
                               .unsupportedAppAttestationRecovery(reason))
            }
            XCTAssertEqual(pendingReads, 0)
        }
    }

    /// Checks accepted/pending storage failures retain the failed Keychain
    /// operation and an available OSStatus without becoming absent data.
    func test_givenSavedDataReadFailure_whenInspected_thenRetainsOperationAndStatus() async {
        for pendingRead in [false, true] {
            for originalError: Error in [
                NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)),
                NSError(domain: "synthetic.storage", code: 7)
            ] {
                var services = AppAttestationKeychainServices()
                services.readSalesforceAcceptedAppAttestKey = {
                    if !pendingRead { throw originalError }
                    return nil
                }
                services.readPendingSalesforceKeyRegistration = { throw originalError }
                let coordinator = AppAttestationCoordinator(keychainServices: services)
                do {
                    _ = try await coordinator.savedAppAttestationData(for: requestIdentifiers())
                    XCTFail("Storage failure must not become absent data")
                } catch {
                    let operation: AppAttestationKeychainOperation = pendingRead
                        ? .readPendingAppAttestKeyRegistration : .readAcceptedAppAttestKeyIdentifier
                    let status: Int32? = (originalError as NSError).domain == NSOSStatusErrorDomain
                        ? errSecInteractionNotAllowed : nil
                    XCTAssertEqual(error as? InternalAppAttestationRecoveryError,
                                   .keychainAccessFailed(operation, status: status))
                }
            }
        }
    }

    /// Checks malformed pending data remains a saved-data failure instead of
    /// being interpreted as a missing attempt that could start a new key.
    func test_givenMalformedPendingData_whenInspected_thenReportsUnsupportedSavedData() async {
        var services = AppAttestationKeychainServices()
        services.readSalesforceAcceptedAppAttestKey = { nil }
        services.readPendingSalesforceKeyRegistration = {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [], debugDescription: "synthetic malformed pending attempt"
            ))
        }
        let coordinator = AppAttestationCoordinator(keychainServices: services)
        do {
            _ = try await coordinator.savedAppAttestationData(for: requestIdentifiers())
            XCTFail("Expected malformed pending-data failure")
        } catch {
            XCTAssertEqual(error as? InternalAppAttestationRecoveryError,
                           .unsupportedAppAttestationRecovery(.savedAppAttestationDataInvalidOrUnsupported))
        }
    }
}

// MARK: - Production Salesforce App Attestation Request Coverage

extension AppAttestationTests {
    /// Checks production challenge requests use the Salesforce authentication
    /// host and query identifiers without requiring OAuth authentication.
    @MainActor
    func test_givenChallengeRequest_whenProductionAPIAdapterRuns_thenUsesUnauthenticatedSalesforceEndpoint() async throws {
        let client = MockRestClient()
        client.jsonResponse = Data("synthetic challenge + / =".utf8)
        try await withAppAttestationRESTClient(client) {
            let identifiers = AppAttestation.AppAttestationRequestIdentifiers(
                attestationId: "synthetic-device", domain: "example.invalid",
                consumerKey: "synthetic client+/=", credentialsIdentifier: nil
            )
            let challenge = try await AppAttestationAPIServices().requestSalesforceChallenge(identifiers)
            XCTAssertEqual(challenge, "synthetic challenge + / =")
            let request = try XCTUnwrap(client.lastRequest)
            XCTAssertEqual(request.method, .GET)
            XCTAssertEqual(request.baseURL, "https://example.invalid")
            XCTAssertEqual(request.path, "/mobile/attest/challenge")
            XCTAssertEqual(request.endpoint, "")
            XCTAssertFalse(request.requiresAuthentication)
            XCTAssertEqual(request.queryParams?["consumerKey"] as? String, identifiers.consumerKey)
            XCTAssertEqual(request.queryParams?["attestationId"] as? String, identifiers.attestationId)
            XCTAssertEqual(client.sendCallCount, 1)
        }
    }

    /// Checks production registration encodes form values exactly once and
    /// sends the Apple attestation object to Salesforce without OAuth tokens.
    @MainActor
    func test_givenRegistrationFormValues_whenProductionAPIAdapterRuns_thenPreservesEncodedInputs() async throws {
        let client = MockRestClient()
        try await withAppAttestationRESTClient(client) {
            let identifiers = AppAttestation.AppAttestationRequestIdentifiers(
                attestationId: "synthetic device&=", domain: "example.invalid",
                consumerKey: "synthetic client+/=", credentialsIdentifier: nil
            )
            let keyIdentifier = "synthetic key+/=&"
            let attestationObject = "synthetic object+/=&"
            try await AppAttestationAPIServices().registerAppAttestKeyWithSalesforce(
                identifiers, keyIdentifier, attestationObject
            )
            let request = try XCTUnwrap(client.lastRequest)
            XCTAssertEqual(request.method, .POST)
            XCTAssertEqual(request.baseURL, "https://example.invalid")
            XCTAssertEqual(request.path, "/mobile/attest/registerkey")
            XCTAssertEqual(request.endpoint, "")
            XCTAssertFalse(request.requiresAuthentication)
            XCTAssertEqual(client.sendCallCount, 1)

            // Preparing the captured request is local; no transport is invoked.
            // This selector access is intended for testing purposes only.
            let prepared = try XCTUnwrap(request.perform(
                NSSelectorFromString("prepareRequestForSend:"), with: nil
            )?.takeUnretainedValue() as? URLRequest)
            XCTAssertEqual(prepared.value(forHTTPHeaderField: "Content-Type"), kHttpPostContentType)
            let stream = try XCTUnwrap(prepared.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 2048)
            let count = stream.read(&bytes, maxLength: bytes.count)
            XCTAssertGreaterThan(count, 0)
            let form = String(decoding: bytes.prefix(max(count, 0)), as: UTF8.self)
            var decoded: [String: String] = [:]
            for field in form.split(separator: "&") {
                let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2,
                    let value = String(pair[1]).replacingOccurrences(of: "+", with: " ")
                        .removingPercentEncoding
                else {
                    XCTFail("Expected one well-formed form value per field")
                    continue
                }
                XCTAssertNil(decoded.updateValue(value, forKey: String(pair[0])))
            }
            XCTAssertEqual(decoded, [
                "consumerKey": identifiers.consumerKey,
                "attestationId": identifiers.attestationId,
                "keyIdentifier": keyIdentifier,
                "attestationObject": attestationObject
            ])
        }
    }

    /// Checks production challenge and registration requests deliver REST
    /// failures once, without turning a transport failure into acceptance.
    @MainActor
    func test_givenRESTFailure_whenProductionAPIAdaptersRun_thenPropagatesFailureWithoutRetry() async throws {
        let client = MockRestClient()
        client.mockError = URLError(.timedOut)
        try await withAppAttestationRESTClient(client) {
            let identifiers = AppAttestation.AppAttestationRequestIdentifiers(
                attestationId: "synthetic-device", domain: "example.invalid",
                consumerKey: "synthetic-client", credentialsIdentifier: nil
            )
            for registering in [false, true] {
                do {
                    if registering {
                        try await AppAttestationAPIServices().registerAppAttestKeyWithSalesforce(
                            identifiers, "synthetic-key", "synthetic-object"
                        )
                    } else {
                        _ = try await AppAttestationAPIServices().requestSalesforceChallenge(identifiers)
                    }
                    XCTFail("Expected the simulated transport failure")
                } catch let RestClientError.apiFailed(_, underlying, _) {
                    XCTAssertEqual((underlying as? URLError)?.code, .timedOut)
                }
            }
            XCTAssertEqual(client.sendCallCount, 2)
        }
    }

    /// Replaces the global REST-client accessor for one serial asynchronous
    /// test, intercepting every send before any network transport is used.
    /// Restores the exact implementation and releases the block afterward.
    ///
    /// - Parameter client: REST client returning synthetic responses only.
    /// - Parameter operation: Test action using production API adapters.
    ///
    /// This is intended for testing purposes only.
    @MainActor
    private func withAppAttestationRESTClient(
        _ client: MockRestClient,
        operation: () async throws -> Void
    ) async throws {
        let accessor = try XCTUnwrap(class_getClassMethod(
            RestClient.self, NSSelectorFromString("sharedGlobalInstance")
        ))
        let replacement: @convention(block) (AnyObject) -> RestClient = { _ in client }
        let implementation = imp_implementationWithBlock(replacement)
        let original = method_setImplementation(accessor, implementation)
        defer {
            method_setImplementation(accessor, original)
            imp_removeBlock(implementation)
        }
        try await operation()
    }
}
