/*
 TEMPORARY REVIEW WALKTHROUGH: Test the code that registers App Attest keys
 with Salesforce
 These tests run the production App Attestation Coordinator and its saved key-
 registration data types. Apple App Attest, Salesforce responses and Keychain
 access are replaced by synthetic test functions, allowing exact checks of
 which service calls and writes occur.
 END TEMPORARY REVIEW WALKTHROUGH
 */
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
/*
 TEMPORARY REVIEW WALKTHROUGH: Use the existing OAuth delegate types in
 controlled tests
 WebKit and AuthenticationServices supply the parameter types required by our
 OAuth callback collector. The test only records callbacks; importing these
 types does not open a browser or start native login.
 END TEMPORARY REVIEW WALKTHROUGH
 */
import WebKit
import AuthenticationServices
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Choose Apple, Salesforce and Keychain
     failures explicitly
     SimulatedAppAttestationServices stores unfinished attempts to register an
     App Attest key with Salesforce and the key Salesforce accepted. It can
     pause responses, fail writes or alter saved data. Separate counters track
     Apple generateKey, attestKey, Salesforce registerkey and fresh Apple
     assertions.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

        var pendingKeyRegistrationWrites = 0

        var acceptedKeyIdentifierWrites = 0

        var enabled = true

        var enabledSource: (() -> Bool)?

        var supported = true

        var deviceId = "synthetic-device"

        var unavailableCount = 0

        var salesforceAppAttestKeyRequestFails = false

        var acceptedKeyIdentifierWriteFails = false

        var acceptedKeyIdentifierWriteDropsData = false

        var pendingKeyRegistrationWriteFails = false

        var pendingKeyRegistrationRemovalFails = false

        var appleError: Error?

        var afterApple: (() -> Void)?

        var afterRegister: (() -> Void)?

        var appleOperation: (() async throws -> Data)?

        var isOriginalRequestValid = true

        /*
         TEMPORARY REVIEW WALKTHROUGH: Compare service requests and Keychain
         writes before and after a call
         The ordered counts cover Apple key generation, Salesforce challenges,
         Apple attestKey, Salesforce registerkey, Apple assertions and both
         types of saved data. Disabled or rejected calls must leave every
         relevant count unchanged.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        var serviceCallAndKeychainWriteCounts: [Int] {
            [generatedAppleAppAttestKeys, challenges, appleAttestationInputs.count, salesforceAppAttestKeyRequests,
             appleAssertionInputs.count, pendingKeyRegistrationWrites, acceptedKeyIdentifierWrites]
        }

        /*
         TEMPORARY REVIEW WALKTHROUGH: Create the production App Attestation
         Coordinator with this test's service functions
         Each new App Attestation Coordinator uses the same
         SimulatedAppAttestationServices data and chosen Apple/Salesforce
         responses. Recreating the App Attestation Coordinator tests continuing
         the saved attempt to register an App Attest key with Salesforce
         without retaining the previous coordinator's memory.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        func makeAppAttestationCoordinator() -> AppAttestationCoordinator {
            AppAttestationCoordinator(
                appleAppAttestServices: .init(
                    /*
                     TEMPORARY REVIEW WALKTHROUGH: Count each simulated Apple
                     generateKey call
                     The fixture returns a different App Attest key identifier
                     each time. A paused or failed generateKey call lets tests
                     verify that an unknown Apple result does not cause Mobile
                     SDK to request another key.
                     END TEMPORARY REVIEW WALKTHROUGH
                     */
                    generateAppleAppAttestKey: {
                        self.generatedAppleAppAttestKeys += 1
                        if let operation = self.keyOperation { return try await operation() }
                        return "synthetic-key-\(self.generatedAppleAppAttestKeys)"
                    },
                    /*
                     TEMPORARY REVIEW WALKTHROUGH: Save the exact inputs passed
                     to simulated Apple attestKey
                     The fixture records the App Attest key identifier and
                     clientDataHash before returning an Apple attestation
                     object or DeviceCheck error. A test can also pause
                     completion or invalidate the original request at this
                     point without contacting Apple.
                     END TEMPORARY REVIEW WALKTHROUGH
                     */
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
                        if let error = self.appleAssertionError { throw error }
                        return Data([4, 5, 6])
                    },
                    isAppleAppAttestSupported: { self.supported }
                ),
                apiServices: .init(
                    /*
                     TEMPORARY REVIEW WALKTHROUGH: Return a different
                     Salesforce challenge on each successful request
                     Each challenge request increments its own count and can
                     fail with a chosen network error. Distinct successful
                     challenge text produces distinct hashes for later Apple
                     assertions.
                     END TEMPORARY REVIEW WALKTHROUGH
                     */
                    requestSalesforceChallenge: { _ in
                        self.challenges += 1
                        if let error = self.challengeError { throw error }
                        if self.challengeFailures > 0 {
                            self.challengeFailures -= 1
                            throw URLError(.timedOut)
                        }
                        return "synthetic-challenge-\(self.challenges)"
                    },
                    /*
                     TEMPORARY REVIEW WALKTHROUGH: Count Salesforce key
                     acceptance separately from Apple assertions
                     The simulated request to register the App Attest key with
                     Salesforce can fail or change test state at completion.
                     The generateAppleAssertion service function separately
                     records the key/hash sent to Apple and can fail
                     independently.
                     END TEMPORARY REVIEW WALKTHROUGH
                     */
                    registerAppAttestKeyWithSalesforce: { _, _, _ in
                        self.salesforceAppAttestKeyRequests += 1
                        self.afterRegister?()
                        if self.salesforceAppAttestKeyRequestFails { throw Failure.transport }
                    }
                ),
                keychainServices: .init(
                    /*
                     TEMPORARY REVIEW WALKTHROUGH: Return the saved accepted
                     App Attest key only for its SDK device
                     The test storage returns the App Attest key Salesforce
                     accepted only when the SDK device identifier matches.
                     Writes below can fail or report success without keeping
                     the new data, testing whether production verifies its
                     Keychain write.
                     END TEMPORARY REVIEW WALKTHROUGH
                     */
                    readSalesforceAcceptedAppAttestKeyIdentifier: { sdkDeviceIdentifier in
                        self.registered.flatMap { $0.attestationId == sdkDeviceIdentifier ? $0.keyId : nil }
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
                    /*
                     TEMPORARY REVIEW WALKTHROUGH: Simulate damaged saves while
                     registering the App Attest key with Salesforce
                     Tests can reject removal of unfinished attempt data, drop
                     a saved step or change what the storage function keeps. A
                     reported write success must not by itself allow another
                     Apple or Salesforce request.
                     END TEMPORARY REVIEW WALKTHROUGH
                     */
                    readPendingSalesforceKeyRegistration: { self.pending },
                    writePendingSalesforceKeyRegistration: { item in
                        self.pendingKeyRegistrationWrites += 1
                        if self.pendingKeyRegistrationWriteFails || (item == nil && self.pendingKeyRegistrationRemovalFails) {
                            throw Failure.storage
                        }
                        if let phase = self.droppedPendingPhase, item?.phase == phase { return }
                        self.pending = self.pendingTransform?(item) ?? item
                    },
                    readSalesforceAcceptedAppAttestKey: { self.registered }
                ),
                sdkServices: .init(
                    sdkDeviceIdentifier: { self.deviceId },
                    isAppAttestationEnabled: { self.enabledSource?() ?? self.enabled }
                )
            )
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Use local errors for simulated network and
     Keychain failures
     Failure.transport and Failure.storage let tests choose these errors
     without real credentials, Salesforce network access or Apple App Attest
     service calls.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private enum Failure: Error { case transport, storage }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Choose the Salesforce host, OAuth app and
     Mobile SDK credential identifier
     Tests vary the SDK device identifier, Salesforce authentication host,
     configured Salesforce OAuth client ID and identifier for the Mobile SDK
     credential set independently. A nil credential identifier represents the
     account-less domain/client-only API, not the currently selected account.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private func requestIdentifiers(sdkDeviceIdentifier: String = "synthetic-device", domain: String = "example.invalid",
                         client: String = "synthetic-client", account: String? = "synthetic-account") -> AppAttestationRequestIdentifiers {
        AppAttestationRequestIdentifiers(attestationId: sdkDeviceIdentifier, domain: domain, consumerKey: client, credentialsIdentifier: account)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Fail if rejected preparation returns a
     Salesforce attestation parameter
     The supplied asynchronous call must throw rather than return a Salesforce
     attestation parameter. When an exact internal error is supplied, the
     helper also compares that error.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test production defaults reading the shared
     App Attestation setting
     Constructing AppAttestationSDKServices with no overrides must use the
     current UserAccountManager.appAttestationEnabled value on every check. The
     test toggles and restores only that local setting; it makes no Apple App
     Attest, Keychain or Salesforce request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test replacing one default service function
     AppAttestationKeychainServices accepts a single controlled replacement for
     reading the accepted App Attest key identifier while its other members
     retain their defaults. Calling that replacement must receive the requested
     SDK device identifier and return its synthetic key identifier without
     invoking production storage.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test exact Apple inputs after repeated
     serverUnavailable responses
     Simulated Apple attestKey returns serverUnavailable twice. Later calls
     must reuse the original App Attest key and hash, register that key once
     with Salesforce, then fetch a new challenge for an Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test saved Apple key and hash after
     recreating the App Attestation Coordinator
     We encode and decode the unfinished attempt to register an Apple App
     Attest key with Salesforce, then create a new App Attestation Coordinator.
     Its next Apple attestKey call must use the saved key identifier and the
     same Salesforce challenge hash bytes. The encoded attempt must still use
     context as its JSON field name.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test mismatched Salesforce and Mobile SDK
     identifiers one at a time
     We change the SDK device identifier, Salesforce authentication host,
     configured Salesforce OAuth client ID and Mobile SDK identifier for these
     credentials independently. Each mismatch must preserve the original
     attempt to register the App Attest key with Salesforce and avoid
     additional service requests.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenPendingOwner_whenIncompatibleContextInvokes_thenPreservesOriginalAttempt() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        let original = try XCTUnwrap(simulatedAppAttestationServices.pending)
        for other in [requestIdentifiers(sdkDeviceIdentifier: "other-device"), requestIdentifiers(domain: "other.invalid"),
                      requestIdentifiers(client: "other-client"), requestIdentifiers(account: "other-account"), requestIdentifiers(account: nil)] {
            await expectFailure(.savedAppAttestDataDoesNotMatchRequest) { try await appAttestationCoordinator.attestationObject(for: other) }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.attemptId, original.attemptId)
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a request becoming invalid when Apple
     returns its attestation object
     The current-request check becomes false as simulated Apple attestKey
     completes. That call must not register the App Attest key with Salesforce,
     save it as accepted or generate an Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an unknown result from registering the
     App Attest key with Salesforce
     The simulated Salesforce request is counted, then fails without confirmed
     acceptance. A later call must keep registering and avoid repeating that
     request, generating another Apple key or returning a Salesforce
     attestation parameter.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenUncertainRegistrationFailure_whenInvokedLater_thenDoesNotReplayOrPromote() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = true
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = false
        await expectFailure(.appAttestKeyRegistrationWithSalesforceCannotContinue) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .registeringAppAttestKeyWithSalesforce)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test saving the accepted Apple key after a
     Keychain write failure
     Salesforce confirms the App Attest key, but saving its accepted-key data
     fails. A later call must finish local storage without repeating Apple
     attestKey or Salesforce registerkey, then request a fresh Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test no service calls after the first
     attempt-data write fails
     The first write of progress for registering an App Attest key with
     Salesforce fails. No Apple attestKey or Salesforce registerkey request may
     start, and no key may be saved as accepted by Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenPendingStorageFailure_whenStarting_thenDoesNotCallAppleOrRegister() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = true
        await expectFailure { try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers()) }
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test one App Attest key accepted by
     Salesforce with new Apple assertions
     We register the App Attest key with Salesforce once, then request fresh
     Apple assertions again and from another account. The same app/device key
     is reused, while each assertion uses a new Salesforce challenge.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the original saved format for an App
     Attest key accepted by Salesforce
     We start with only the legacy Mobile SDK device identifier and App Attest
     key identifier. Another account can use that key; decoding Mobile SDK's
     returned Salesforce parameter must recover the expected Apple assertion
     without registering another key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test that Apple invalidKey does not create a
     replacement key
     Simulated Apple attestKey reports invalidKey, then we call again. The
     failed attempt to register that App Attest key with Salesforce remains
     saved, with no replacement key, Salesforce registerkey request or Apple
     assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenTerminalAppleFailure_whenInvokedLater_thenRetainsNonSuccessWithoutReplacementKey() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.appleError = DCError(.invalidKey)
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        await expectFailure(.appAttestKeyRegistrationWithSalesforceCannotContinue) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an old Apple result after another
     Salesforce key attempt replaces it
     We replace the saved attempt UUID as Apple attestKey completes. The old
     Apple attestation object must not change the replacement attempt or start
     a Salesforce request to register the key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test Salesforce accepting the key after the
     original request becomes invalid
     The current-request check becomes false as Salesforce accepts the App
     Attest key. Confirmation remains saved, but that call cannot finish saving
     the accepted-key data or generate an Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a saved Apple attestKey request with no
     saved result
     We start a new App Attestation Coordinator with the saved step indicating
     that an Apple attestKey call started but has no confirmed result. It must
     preserve that unknown outcome and fail without generating another App
     Attest key or repeating attestKey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenInterruptedAppleRequest_whenRestored_thenRequiresExplicitRecovery() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "synthetic-key",
                                  clientDataHash: Data(repeating: 8, count: 32), phase: .requestingAppleAttestationObject)
        await expectFailure(.appAttestKeyRegistrationWithSalesforceCannotContinue) {
            try await simulatedAppAttestationServices.makeAppAttestationCoordinator().attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
        XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        XCTAssertNil(simulatedAppAttestationServices.registered)
    }

    // A continuation barrier controls overlap without delays or a retry loop.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Pause the simulated Apple call until the
     test releases it
     ControlledAppleAppAttestResponse suspends the Apple response at a known
     point and resumes it only when the test calls release. Overlap,
     cancellation and enablement-toggle tests therefore need no timing sleeps.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test another call while Apple attestKey is
     still waiting
     We pause the first Apple attestKey response and call the same App
     Attestation Coordinator again. The second call must report
     anotherAppAttestationCallInProgress without changing the first saved
     attempt to register the key with Salesforce or generating another App
     Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test task cancellation before the Apple
     attestation object returns
     We cancel the paused task, then let simulated Apple attestKey return. The
     task must throw native cancellation and must not send Salesforce
     registerkey, save an accepted App Attest key or create an Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test removing attempt data after the
     accepted Apple key is saved
     Saving the App Attest key Salesforce accepted succeeds, but deleting the
     unfinished-attempt data fails. A later call removes only that leftover
     data and uses the same key without repeating Apple attestKey or Salesforce
     registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test resuming saved Salesforce acceptance in
     a new call
     We start from saved confirmation that Salesforce accepted an Apple App
     Attest key. The App Attestation Coordinator must save the accepted key
     identifier and Salesforce acceptance details in Keychain, remove the
     unfinished registration attempt and request only the challenge needed for
     a fresh Apple assertion. The accepted-key JSON must still encode
     registrationContext and restore the same request identifiers.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the exact saved key identifier and hash
     sent to Apple attestKey
     We supply awaitingApple with a chosen App Attest key identifier and
     distinctive 32-byte hash. The next attestKey must receive both unchanged.
     Only the subsequent Apple assertion uses a new Salesforce challenge.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test failure to save Apple's returned
     attestation object
     The pending-data write fails after Apple attestKey returns its attestation
     object. A later call must preserve the unknown attesting result and avoid
     repeating attestKey or claiming Salesforce accepted the App Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenAppleOutputPersistenceFailure_whenInvokedLater_thenDoesNotReattestOrPromote() async {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.afterApple = { [weak simulatedAppAttestationServices] in simulatedAppAttestationServices?.pendingKeyRegistrationWriteFails = true }
        let appAttestationCoordinator = simulatedAppAttestationServices.makeAppAttestationCoordinator()
        await expectFailure { try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers()) }
        simulatedAppAttestationServices.pendingKeyRegistrationWriteFails = false
        await expectFailure(.appAttestKeyRegistrationWithSalesforceCannotContinue) {
            try await appAttestationCoordinator.attestationObject(for: self.requestIdentifiers())
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .requestingAppleAttestationObject)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        XCTAssertNil(simulatedAppAttestationServices.registered)
        XCTAssertTrue(simulatedAppAttestationServices.appleAssertionInputs.isEmpty)
    }


    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an unsupported saved format for the
     Salesforce key attempt
     We load an unknown schema version in the saved attempt to register an App
     Attest key with Salesforce. It must remain intact and stop
     Apple/Salesforce calls instead of being treated as missing data.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a saved attempt revision changing while
     Apple returns
     The saved attempt to register the App Attest key with Salesforce gets a
     new revision as Apple attestKey completes. Even if its key and UUID still
     match, the old result cannot send Salesforce registerkey, save an accepted
     key or return a Salesforce attestation parameter.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test reading back the App Attest key after a
     reported successful save
     The storage function reports success but does not keep the App Attest key
     Salesforce accepted. Production must detect the mismatch on readback, keep
     Salesforce's confirmation and avoid generating an Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test another accepted App Attest key
     appearing during Salesforce completion
     As Salesforce confirms one App Attest key, SimulatedAppAttestationServices
     changes its saved identifier to a different App Attest key. The App
     Attestation Coordinator must preserve that other key identifier and
     withhold the Salesforce attestation parameter instead of overwriting the
     saved identifier.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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


    /*
     TEMPORARY REVIEW WALKTHROUGH: Test retaining Apple inputs after request
     invalidation and serverUnavailable
     Apple reports serverUnavailable as the current-request check becomes
     false. The exact App Attest key identifier and challenge hash must remain
     saved so a later call that passes its account/request checks can continue.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test finishing local storage after an
     earlier request became invalid
     The first request becomes invalid after Salesforce accepts the App Attest
     key. A later valid request may save that accepted key locally and create a
     fresh Apple assertion without repeating Apple attestKey or Salesforce
     registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
 TEMPORARY REVIEW WALKTHROUGH: Separate internal step tests from current
 public-method tests
 These cases exercise internal availableSavedAppAttestationActions and
 performSavedAppAttestationAction calls and account/attempt checks. They do not
 by themselves test the public registerAppAttestKeyWithSalesforce and
 generateSalesforceAttestationParameter methods.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/*
 These retained tests exercise the internal phase adapter and actual
 lifetime/identity guards. The phase adapter is no longer an app-facing
 contract; required-method tests below establish the new public three-category
 behavior. A controlled backend establishes delegation and result fencing only;
 it does not establish pending-state, provider, persistence, token, or API
 capability.
 */
final class SavedAppAttestationActionsAndRequestValidityTests: XCTestCase {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Create credential identifiers and a request-
     validity check
     The test supplies a synthetic Salesforce authentication host, Salesforce
     OAuth client ID, Mobile SDK identifier for the credential set and
     AppAttestationRequestValidity. These values exercise the internal test
     implementation without obtaining real account credentials or tokens.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private static func credentialIdentifiersAndValidity(_ requestValidity: AppAttestation.AppAttestationRequestValidity = .init())
        -> AppAttestationCredentialIdentifiersAndValidity {
        .init(domain: "recovery.example.com", consumerKey: "synthetic-client",
              credentialsIdentifier: "synthetic-owner", requestValidity: requestValidity)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Control the internal inspection and
     execution calls
     SimulatedSavedAppAttestationActions is a test substitute that can change
     comparison values, invalidate the synthetic account/attempt
     AppAttestationRequestValidity or throw. Counters check the order of
     internal calls, not real Apple attestation or Salesforce key acceptance.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private actor SimulatedSavedAppAttestationActions: SavedAppAttestationActionHandling {
        var revision = AppAttestation.SavedAppAttestationDataVersion(
            acceptedKeyDataVersion: UUID(), pendingKeyRegistrationAttemptIdentifier: nil, pendingKeyRegistrationDataVersion: nil)

        var savedDataInspections = 0

        var actionExecutionAttempts = 0

        var completedActions = 0

        var changeSavedDataAfterInspection = false

        var invalidateRequestAfterInspection = false

        var invalidateRequestAfterAction = false

        var failure: InternalAppAttestationRecoveryError?

        var cancel = false

        /*
         TEMPORARY REVIEW WALKTHROUGH: Choose when the internal test
         implementation changes or fails
         Each case selects an event at inspection or execution completion, such
         as changing a comparison value or invalidating
         AppAttestationRequestValidity. The test counts which calls occurred
         rather than depending on thread timing.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        func configure(changeSavedDataAfterInspection: Bool = false, invalidateRequestAfterInspection: Bool = false,
                       invalidateRequestAfterAction: Bool = false,
                       failure: InternalAppAttestationRecoveryError? = nil, cancel: Bool = false) {
            self.changeSavedDataAfterInspection = changeSavedDataAfterInspection
            self.invalidateRequestAfterInspection = invalidateRequestAfterInspection
            self.invalidateRequestAfterAction = invalidateRequestAfterAction
            self.failure = failure
            self.cancel = cancel
        }

        /*
         TEMPORARY REVIEW WALKTHROUGH: Return chosen saved-data comparisons
         from the test implementation
         The test implementation counts calls to
         availableSavedAppAttestationActions. It can invalidate the test
         AppAttestationRequestValidity or alter the comparison UUIDs before
         returning the saved App Attest data comparison. It performs no
         Keychain write, Apple App Attest call or Salesforce request.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        func inspectSavedAppAttestationData(for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity) async throws
            -> AppAttestation.AvailableSavedAppAttestationActions {
            savedDataInspections += 1
            let availableSavedActions = AppAttestation.AvailableSavedAppAttestationActions(
                revision: revision, availableActions: [.generateSalesforceAttestationParameter])
            if changeSavedDataAfterInspection {
                revision = .init(acceptedKeyDataVersion: UUID(), pendingKeyRegistrationAttemptIdentifier: nil,
                                 pendingKeyRegistrationDataVersion: nil)
            }
            if invalidateRequestAfterInspection { credentialIdentifiersAndValidity.requestValidity.invalidate() }
            if cancel { throw CancellationError() }
            return availableSavedActions
        }

        /*
         TEMPORARY REVIEW WALKTHROUGH: Reject an old comparison before
         simulated internal execution
         The test implementation compares expectedSavedDataVersion before
         counting a successful operation. It can then throw or invalidate the
         synthetic account/attempt AppAttestationRequestValidity to check
         whether the caller rejects a late result.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        func performSavedAppAttestationAction(_ operation: SavedAppAttestationAction,
                     for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
                     expectedSavedDataVersion: AppAttestation.SavedAppAttestationDataVersion) async throws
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test internal inspection without executing
     an App Attest step
     The internal availableSavedAppAttestationActions helper must inspect once
     and never call performSavedAppAttestationAction. The test uses a
     substitute implementation and is not evidence that the public methods
     registered an App Attest key with Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenBackendSnapshot_whenSavedActionsInspected_thenDelegatesWithoutRecovery() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        let result = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
            try await AppAttestation.availableSavedAppAttestationActions(for: Self.credentialIdentifiersAndValidity())
        }
        XCTAssertEqual(result, [.generateSalesforceAttestationParameter])
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 0, 0])
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test passing one internal inspection value
     to one execution
     The internal performSavedAppAttestationAction helper must inspect once,
     then pass that same comparison value to one execution. It must not inspect
     again and retry automatically.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenFreshSnapshot_whenSavedActionPerformed_thenPassesItsRevisionOnce() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        let result = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedSavedAppAttestationActions) {
            try await AppAttestation.performSavedAppAttestationAction(.generateSalesforceAttestationParameter, for: Self.credentialIdentifiersAndValidity())
        }
        XCTAssertEqual(result, .salesforceAttestationParameter("synthetic-result"))
        let counts = await simulatedSavedAppAttestationActions.counts()
        XCTAssertEqual(counts, [1, 1, 1])
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a comparison value changing before
     internal execution starts
     After inspection, the substitute implementation changes its comparison
     value. The internal helper must return
     originalRequestInvalidatedOrSavedAppAttestDataChanged after one execution
     attempt, without inspecting again or retrying.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the original account/attempt becoming
     invalid during inspection
     The test implementation invalidates the synthetic
     AppAttestationRequestValidity while returning an inspection result. The
     internal performSavedAppAttestationAction helper must stop before
     executing the chosen App Attest step.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the account/attempt becoming invalid
     before returning an internal result
     The substitute execution succeeds, then invalidates the original
     AppAttestationRequestValidity. The internal helper must reject its late
     result rather than return the synthetic Salesforce attestation parameter.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test rejecting an already invalid
     account/attempt before inspection
     AppAttestationRequestValidity is invalidated before
     availableSavedAppAttestationActions is called. The internal helper must
     reject the call without inspection or execution; matching identifier
     strings cannot make that old check valid again.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test native cancellation from the internal
     inspection call
     The inspection substitute throws CancellationError. The same native
     cancellation must reach the caller, with no execution attempt or simulated
     successful App Attest operation.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test retaining an unknown Salesforce key-
     acceptance error
     The substitute execution throws
     appAttestKeyRegistrationWithSalesforceOutcomeUnknown for the attempt to
     register an App Attest key with Salesforce. The internal helper must
     preserve that error rather than report success or an empty list of
     supported steps.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep the unavailable implementation limited
     to this test
     UnavailableBackend simulates an absent internal pending-attempt
     implementation. It performs no Apple or Salesforce work and cannot be
     installed as a separate production way to register App Attest keys with
     Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private struct UnavailableBackend: SavedAppAttestationActionHandling {
        func inspectSavedAppAttestationData(for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity) async throws -> AppAttestation.AvailableSavedAppAttestationActions {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(.savedSalesforceAppAttestationDataAccessUnavailable)
        }

        func performSavedAppAttestationAction(_ operation: SavedAppAttestationAction, for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
                     expectedSavedDataVersion: AppAttestation.SavedAppAttestationDataVersion) async throws -> SavedAppAttestationActionResult {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(.savedSalesforceAppAttestationDataAccessUnavailable)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test failure when the internal
     implementation is unavailable
     The unavailable test implementation must return
     pendingCoordinatorUnavailable. An empty supported-step list would
     incorrectly imply that accepted-key and unfinished Salesforce-attempt data
     had been inspected.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test rejecting invalid Salesforce host input
     before inspection
     We try shared Salesforce login pools, host strings containing paths or
     user-info syntax, and malformed DNS labels. Every invalid input must fail
     before the internal test implementation receives a call.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenInvalidHost_whenRecover_thenRejectsBeforeBackend() async throws {
        let simulatedSavedAppAttestationActions = SimulatedSavedAppAttestationActions()
        for domain in ["", "login.salesforce.com", "recovery.example.com/path",
                       "user@recovery.example.com", "recovery..example.com"] {
            let credentialIdentifiersAndValidity = AppAttestationCredentialIdentifiersAndValidity(
                domain: domain, consumerKey: "synthetic-client",
                credentialsIdentifier: "synthetic-owner", requestValidity: .init())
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test invalidating
     AppAttestationRequestValidity before a local write begins
     We invalidate the synthetic original account/attempt check before calling
     whileRequestIsValid. Its closure must not change storage, and the helper
     must throw originalRequestInvalidatedOrSavedAppAttestDataChanged.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenInvalidationBeforeGuardedCommit_whenCommit_thenNoPromotion() throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        var persisted = false
        requestValidity.invalidate()
        XCTAssertThrowsError(try requestValidity.whileRequestIsValid { persisted = true })
        XCTAssertFalse(persisted)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a completed write followed by
     account/attempt invalidation
     A local write runs while the synthetic AppAttestationRequestValidity is
     valid. Invalidation afterwards leaves the completed write intact but
     prevents a later result from being returned through the same old check.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenCommitBeforeInvalidation_whenDelivery_thenRetainsCommitButRejectsDelivery() throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        var persisted = false
        try requestValidity.whileRequestIsValid { persisted = true }
        requestValidity.invalidate()
        XCTAssertTrue(persisted)
        XCTAssertThrowsError(try requestValidity.whileRequestIsValid { "synthetic-result" })
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test that ending one account check does not
     end another
     We invalidate one synthetic account/attempt AppAttestationRequestValidity.
     The other must still allow its local closure to run, demonstrating that
     invalidation is not a process-wide switch.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenOtherOwnerInvalidated_whenGuardedCommit_thenUnrelatedOwnerSurvives() throws {
        let first = AppAttestation.AppAttestationRequestValidity()
        let second = AppAttestation.AppAttestationRequestValidity()
        first.invalidate()
        XCTAssertEqual(try second.whileRequestIsValid { "synthetic-result" }, "synthetic-result")
        XCTAssertThrowsError(try first.whileRequestIsValid { "synthetic-result" })
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test releasing
     AppAttestationRequestValidity's NSLock when the local closure throws
     The first whileRequestIsValid closure throws; a second then runs
     successfully. This proves defer released that particular NSLock instead of
     leaving future local work blocked after failure.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenGuardedFailure_whenRetried_thenGuardWasReleased() throws {
        let requestValidity = AppAttestation.AppAttestationRequestValidity()
        XCTAssertThrowsError(try requestValidity.whileRequestIsValid {
            throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(.writeAcceptedAppAttestKeyIdentifier)
        })
        XCTAssertTrue(try requestValidity.whileRequestIsValid { true })
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test rejecting a copied credential object
     with matching identifiers
     The tracker recognizes one exact account and credential object. A
     different credential object with equal identifying text cannot obtain that
     account's AppAttestationRequestValidity.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test that an invalidated account check
     cannot be issued again
     After invalidating the tracked account, another lookup must not return its
     AppAttestationRequestValidity or make its current flag true again.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a new account check after successful
     authentication
     We simulate successful authentication using new account/credential objects
     with the same identifying text. They receive a different
     AppAttestationRequestValidity; the old account check stays invalid.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
                      eligible: true, afterSuccessfulAuthentication: true)
        let fresh = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: newAccount, credentials: newCredentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertNotEqual(old.validityIdentifier, fresh.validityIdentifier)
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertTrue(fresh.isOriginalRequestValid)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test rejecting account data marked
     ineligible for App Attestation work
     An ineligible account/credentials relationship is supplied to the tracker.
     Matching identifiers alone must not produce a valid
     AppAttestationRequestValidity for it.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
    /*
     TEMPORARY REVIEW WALKTHROUGH: Test rejecting supported-step information
     after account invalidation
     The inspection substitute invalidates the synthetic account/attempt
     AppAttestationRequestValidity before returning its result. The internal
     capabilities helper must reject that information before delivery.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test keeping the same check when unchanged
     account data is saved
     Saving the same account and credential objects with unchanged identifying
     fields twice must retain their valid AppAttestationRequestValidity. An
     ordinary unchanged save should not interrupt their App Attestation work.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test replacing an account's exact credential
     object
     The tracker receives a different credential object for the account. The
     old AppAttestationRequestValidity stays invalid, and only the replacement
     object can obtain the new account check.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test changed identifying fields on the same
     credential objects
     We reuse the account/credential objects with another Salesforce
     authentication host, configured Salesforce OAuth client ID or Mobile SDK
     credential identifier. Lookup with old values must fail; the changed
     relationship receives a different AppAttestationRequestValidity.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
    /*
     TEMPORARY REVIEW WALKTHROUGH: Test that reloading the same Salesforce and
     SDK identifiers cannot undo logout
     New objects repeat the logged-out account's Salesforce authentication
     host, configured Salesforce OAuth client ID and Mobile SDK credential
     identifier. Ordinary tracking must not issue a valid
     AppAttestationRequestValidity; loading saved data is not a new successful
     login.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenRevokedScopeReloadedAsNewObjects_whenBound_thenCannotReviveLogout() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let oldAccount = NSObject()
        let oldCredentials = NSObject()
        let restoredAccount = NSObject()
        let restoredCredentials = NSObject()
        let credentialIdentifiers = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        registry.trackCredentials(account: oldAccount, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: oldAccount, credentials: oldCredentials, credentialIdentifiers: credentialIdentifiers))
        registry.invalidate(account: oldAccount)
        registry.trackCredentials(account: restoredAccount, credentials: restoredCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: restoredAccount, credentials: restoredCredentials, credentialIdentifiers: credentialIdentifiers))
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Test new loaded objects without reactivating
     old account checks
     The old account object is invalidated without declaring logout. Newly
     loaded objects can receive a different valid
     AppAttestationRequestValidity, while contexts retaining the previous one
     continue to fail.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
        registry.invalidate(account: oldAccount, rememberingLogout: false)
        registry.trackCredentials(account: freshAccount, credentials: freshCredentials, credentialIdentifiers: credentialIdentifiers, eligible: true)
        let fresh = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: freshAccount, credentials: freshCredentials, credentialIdentifiers: credentialIdentifiers))
        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertTrue(fresh.isOriginalRequestValid)
        XCTAssertNotEqual(old.validityIdentifier, fresh.validityIdentifier)
    }
}


extension SavedAppAttestationActionsAndRequestValidityTests {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Test invalidating the previous relationship
     when replacement is rejected
     A proposed replacement uses account identifiers remembered as logged out.
     Rejecting that replacement must still invalidate the previous
     account/credentials AppAttestationRequestValidity.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenReplacementTargetsRevokedScope_whenBindingRejected_thenOldAuthorityIsRetired() throws {
        let registry = AppAttestation.AppAttestationAccountAndLoginAttemptTracker()
        let account = NSObject()
        let oldCredentials = NSObject()
        let replacement = NSObject()
        let revokedAccount = NSObject()
        let revokedCredentials = NSObject()
        let oldScope = AppAttestation.AppAttestationCredentialIdentifiers(domain: "recovery.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "synthetic-owner")
        let revokedScope = AppAttestation.AppAttestationCredentialIdentifiers(domain: "other.example.com",
            consumerKey: "synthetic-client", credentialsIdentifier: "revoked-synthetic-owner")
        registry.trackCredentials(account: account, credentials: oldCredentials, credentialIdentifiers: oldScope, eligible: true)
        let old = try XCTUnwrap(registry.requestValidityForAccountCredentials(account: account, credentials: oldCredentials, credentialIdentifiers: oldScope))
        registry.trackCredentials(account: revokedAccount, credentials: revokedCredentials,
                      credentialIdentifiers: revokedScope, eligible: true)
        registry.invalidate(account: revokedAccount)

        registry.trackCredentials(account: account, credentials: replacement, credentialIdentifiers: revokedScope, eligible: true)

        XCTAssertFalse(old.isOriginalRequestValid)
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: oldCredentials, credentialIdentifiers: oldScope))
        XCTAssertNil(registry.requestValidityForAccountCredentials(account: account, credentials: replacement, credentialIdentifiers: revokedScope))
    }
}


/*
 Retained transition cases use the internal adapter on production
 AppAttestationCoordinator. Required-method cases below drive the current app-
 facing API directly.
 */
extension AppAttestationCoordinatorTests {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Supply explicit Salesforce and Mobile SDK
     identifiers to internal step tests
     These internal-step tests supply a synthetic Salesforce authentication
     host, Salesforce OAuth client ID, Mobile SDK credential identifier and
     AppAttestationRequestValidity. The public-method tests below obtain
     account/login-attempt validity checks through the actual Mobile SDK
     callbacks.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private func credentialIdentifiersAndValidity(_ requestValidity: AppAttestation.AppAttestationRequestValidity = .init())
        -> AppAttestationCredentialIdentifiersAndValidity {
        .init(domain: "example.invalid", consumerKey: "synthetic-client",
              credentialsIdentifier: "synthetic-account", requestValidity: requestValidity)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Build saved App Attest attempt data for a
     chosen Salesforce step
     The fixture supplies an App Attest key identifier and a 32-byte challenge
     hash. It includes Apple's attestation object only where the saved step
     requires it. Individual tests then change one field or step deliberately.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private func pending(_ phase: PendingAppleAppAttestKeyRegistration.SavedStep) -> PendingAppleAppAttestKeyRegistration {
        var record = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(), attemptId: UUID(), keyId: "retained-synthetic-key",
                             clientDataHash: Data(repeating: 7, count: 32))
        record.phase = phase
        if phase == .appleAttestationObjectSaved || phase == .registeringAppAttestKeyWithSalesforce { record.attestation = Data([1, 2, 3]) }
        return record
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an internal fresh-assertion call using
     an accepted App Attest key
     Through performSavedAppAttestationAction, the isolated App Attest key
     accepted by Salesforce drives production challenge hashing and Mobile SDK
     wrapper encoding. The returned wrapper must contain the simulated Apple
     assertion. This case exercises the internal helper, not the public
     generation method.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test continuing saved Apple inputs through
     Salesforce key acceptance
     The internal helper passes the saved App Attest key and hash to Apple
     attestKey, registers that key with Salesforce and permits a later fresh
     Apple assertion. Separate request counters check that each service was
     called at the correct step.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test repeated local completion after
     Salesforce accepted the Apple key
     Saved Salesforce confirmation permits writing the accepted App Attest key
     locally and then requesting an Apple assertion. Repeating internal local
     completion must not repeat Apple attestKey or Salesforce registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test another Apple serverUnavailable result
     with the same key and hash
     The internal retry calls Apple attestKey with saved inputs and receives
     serverUnavailable again. The exact App Attest key identifier and hash
     remain saved; no replacement key or Salesforce registerkey request
     follows.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test refusing local completion without
     confirmed Salesforce key acceptance
     The saved registering step means the request to register the App Attest
     key with Salesforce was sent but its outcome is unknown. The internal
     completion helper must not repeat Salesforce registerkey or Apple
     attestKey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test repeated failure to remove completed
     Salesforce-attempt data
     After Salesforce accepts the App Attest key, removal of the unfinished-
     attempt data repeatedly fails. The internal helper must retain
     Salesforce's saved confirmation and avoid repeating Apple attestKey or
     Salesforce registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
                XCTAssertEqual(error, .keychainAccessOrVerificationFailed(.removeAndVerifyPendingAppAttestKeyRegistration))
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test inspecting another account's unfinished
     Salesforce key request
     The supplied account/request identifiers do not match the saved attempt to
     register the App Attest key with Salesforce. Asking for supported internal
     steps must not write Keychain data or contact Apple or Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    func test_givenUnrelatedPendingOwner_whenCapabilities_thenNoMutationOrProviderAccess() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let original = simulatedAppAttestationServices.pending
        let other = AppAttestationCredentialIdentifiersAndValidity(domain: "example.invalid", consumerKey: "synthetic-client",
            credentialsIdentifier: "other-synthetic-account", requestValidity: .init())
        do {
            _ = try await AppAttestation.$savedAppAttestationActionsOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                try await AppAttestation.availableSavedAppAttestationActions(for: other)
            }
            XCTFail("Expected context rejection")
        } catch let error as InternalAppAttestationRecoveryError {
            XCTAssertEqual(error, .appleResultOrSavedAppAttestDataInvalidForRequest)
        }
        XCTAssertEqual(simulatedAppAttestationServices.pending, original)
        XCTAssertEqual(simulatedAppAttestationServices.pendingKeyRegistrationWrites, 0)
        XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test disabled App Attestation and
     unsupported Apple devices
     With the existing Mobile SDK setting disabled or Apple App Attest
     unsupported, the internal helper must stop before any Apple or Salesforce
     call or change to accepted-key and unfinished-attempt data.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test retaining Salesforce confirmation after
     the original call becomes invalid
     The internal call loses its original AppAttestationRequestValidity after
     Salesforce accepts the App Attest key. Confirmation remains saved, but
     only a later call with a valid account/attempt check may finish saving the
     accepted key locally.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a new App Attestation Coordinator
     completing saved Salesforce key acceptance
     A new App Attestation Coordinator and AppAttestationRequestValidity start
     from saved confirmation that Salesforce accepted the App Attest key. They
     may finish Keychain writes and cleanup without repeating Apple attestKey
     or Salesforce registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
    /*
     TEMPORARY REVIEW WALKTHROUGH: Create synthetic credentials without
     persistent token storage
     These in-memory credentials exercise actual Mobile SDK setters and
     account/attempt tracking. They do not load a real account or store
     authentication tokens.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    private func inMemoryTestCredentials() throws -> OAuthCredentials {
        let credentials = try XCTUnwrap(OAuthCredentials(
            identifier: "synthetic-recovery-\(UUID().uuidString)", clientId: "synthetic-client",
            encrypted: false, storageType: .none))
        credentials.domain = "example.invalid"
        return credentials
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test actual AuthAttempt cancellation
     invalidating its credential check
     Mobile SDK tracks synthetic credentials for a real AuthAttempt, and the
     factory issues their AppAttestationRequestValidity. Stopping that attempt
     must make the issued account/request check invalid.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test changed credentials without cancelling
     the whole login attempt
     The same AuthAttempt receives changed identifying credential fields. Its
     previous credential-specific AppAttestationRequestValidity must become
     invalid, while the authentication attempt itself remains valid for the new
     fields.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test setters for the Salesforce host, OAuth
     app client ID and SDK identifier
     Changing domain (authentication host), clientId (configured Salesforce
     OAuth app ID) or identifier (Mobile SDK identifier for these credentials)
     must invalidate the old AppAttestationRequestValidity. Tracking the new
     values afterwards must not reactivate any previous check.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test invalidation before the account
     credential setter returns
     Replacing credentials through UserAccount's actual setter must invalidate
     the previous account/credentials AppAttestationRequestValidity before the
     setter completes. Work retaining that old check cannot finish under the
     replacement credentials.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenSDKAccountCredentialsReplaced_whenSetterFinishes_thenOldContextIsInvalid() async throws {
        let credentials = try inMemoryTestCredentials()
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let account = UserAccount(credentials: credentials)
        AppAttestation.trackAppAttestationAccountCredentials(account)
        defer { AppAttestation.invalidateAppAttestationAccountAndRememberLogout(account) }
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            let replacement = try self.inMemoryTestCredentials()
            account.setValue(replacement, forKey: "credentials")
            XCTAssertTrue(account.credentials === replacement)
            XCTAssertFalse(old.requestValidity.isOriginalRequestValid)
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test logout followed by a different check
     from successful authentication
     Ordinary account tracking cannot make a logged-out
     AppAttestationRequestValidity valid again. A still-valid successful
     AuthAttempt may create a new account check while all contexts holding the
     old one stay invalid.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenSDKLogoutThenAuthenticatedRenewal_whenFactoryInvoked_thenOldContextCannotRevive() async throws {
        let credentials = try inMemoryTestCredentials()
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let account = UserAccount(credentials: credentials)
        AppAttestation.trackAppAttestationAccountCredentials(account)
        defer { AppAttestation.invalidateAppAttestationAccountAndRememberLogout(account) }
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            let old = try AppAttestation.credentialIdentifiersAndValidity(for: credentials)
            AppAttestation.invalidateAppAttestationAccountAndRememberLogout(account)
            AppAttestation.trackAppAttestationAccountCredentials(account)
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a cancelled login trying to create a
     new account check
     We invalidate the real AuthAttempt before the successful-login callback
     tries to track its account. That cancelled attempt must not issue a valid
     new AppAttestationRequestValidity.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenCancelledSDKAttempt_whenAccountRenewalArrives_thenCannotIssueAuthority() async throws {
        let credentials = try inMemoryTestCredentials()
        credentials.refreshToken = "synthetic-in-memory-refresh"
        let account = UserAccount(credentials: credentials)
        AppAttestation.trackAppAttestationAccountCredentials(account)
        AppAttestation.invalidateAppAttestationAccountAndRememberLogout(account)
        let attempt = AuthAttempt()
        attempt.invalidate()
        AppAttestation.trackAppAttestationAccountAfterAuthentication(account, attempt: attempt)
        try AppAttestation.$appAttestationTestAccountsOverride.withValue(.init([account])) {
            XCTAssertThrowsError(try AppAttestation.credentialIdentifiersAndValidity(for: credentials))
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the Salesforce OAuth coordinator
     replacing an AuthAttempt
     The Salesforce OAuth coordinator, SFOAuthCoordinator, replaces its current
     AuthAttempt. AppAttestationRequestValidity checks created for the previous
     AuthAttempt must fail, while the new AuthAttempt remains independent.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
    /*
     TEMPORARY REVIEW WALKTHROUGH: Test conflicting Salesforce attempt UUIDs
     for the same Apple key
     The App Attest key identifier matches but the saved completed Salesforce-
     attempt UUID differs. Internal completion must preserve both accepted-key
     and unfinished-attempt data without overwriting either or performing
     cleanup writes.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

/*
 TEMPORARY REVIEW WALKTHROUGH: Replace only Salesforce token-response transport
 in the test
 This SFSDKOAuth2 subclass retains production OAuth request construction and
 response parsing, records each request and returns synthetic response bytes or
 an error. Tests can simulate a consumed authorization code or rotated refresh
 token without contacting Salesforce.
 END TEMPORARY REVIEW WALKTHROUGH
 */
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

/*
 TEMPORARY REVIEW WALKTHROUGH: Count actual OAuth success and failure callbacks
 The delegate collects NSError values and counts success separately from
 failure. Tests can verify the delivered App Attestation category and original
 Salesforce OAuth fields. Required browser callbacks are empty and open no
 login UI.
 END TEMPORARY REVIEW WALKTHROUGH
 */
private final class OAuthTokenResultCollector: NSObject, SFOAuthCoordinatorDelegate {
    var successes = 0

    var failures = 0

    var errors: [NSError] = []

    var onFailure: (() -> Void)?

    func oauthCoordinator(_ coordinator: SFOAuthCoordinator, didBeginAuthenticationWith view: WKWebView) {}

    func oauthCoordinator(_ coordinator: SFOAuthCoordinator, didBeginAuthenticationWith session: ASWebAuthenticationSession) {}

    func oauthCoordinatorDidBeginNativeAuthentication(_ coordinator: SFOAuthCoordinator) {}

    func oauthCoordinatorDidCancelBrowserAuthentication(_ coordinator: SFOAuthCoordinator) {}

    func oauthCoordinatorDidAuthenticate(_ coordinator: SFOAuthCoordinator, authInfo: AuthInfo) {
        successes += 1
    }

    func oauthCoordinator(_ coordinator: SFOAuthCoordinator, didFailWithError error: Error,
                          authInfo: AuthInfo?) {
        failures += 1
        errors.append(error as NSError)
        onFailure?()
    }
}

/*
 TEMPORARY REVIEW WALKTHROUGH: Answer every fixture Resources request without
 reaching Salesforce
 The local URLProtocol accepts only the expected synthetic GET and Bearer
 token, returning Resources JSON or a synthetic rejection. It intercepts every
 request on this session, so even a rejected request cannot fall through to a
 Salesforce host.
 END TEMPORARY REVIEW WALKTHROUGH
 */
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

/*
 TEMPORARY REVIEW WALKTHROUGH: Use the normal REST request path with a test-
 only response session
 An ephemeral session uses the local URLProtocol to answer Resources requests.
 The fixture remembers the created network identifiers so
 removeTestNetworkSessions removes only its own shared Network instances.
 END TEMPORARY REVIEW WALKTHROUGH
 */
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
    /*
     TEMPORARY REVIEW WALKTHROUGH: Test app_attest_failed_retry after the
     authorization code was consumed
     The simulated token endpoint consumes the code and returns
     app_attest_failed_retry. Actual Mobile SDK delegate delivery must preserve
     that OAuth error, add failed and make only one request. The wire label
     cannot establish safe code reuse.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the public Swift refresh error without
     changing tokens
     A synthetic Salesforce token rejection passes through actual SDK request
     construction and parsing. UserAccountManagerError and the original OAuth
     fields must remain, local tokens must be unchanged and the added category
     must be failed. Only one token request is sent.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a lost token response after simulated
     refresh-token rotation
     The synthetic server changes its refresh token before transport reports a
     timeout. Mobile SDK must retain the original error wrapper and local
     token, send one request and make no App Attestation claim that another
     OAuth refresh is safe.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a fresh Apple assertion after an
     eligible public-method retry
     Simulated Apple generateAssertion first returns serverUnavailable. Calling
     the same public generateSalesforceAttestationParameter method again must
     use a new Salesforce challenge hash, without generating another App Attest
     key or registering one with Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a missing Mobile SDK device identifier
     without invented setup advice
     An empty SDK device identifier must yield failed before Keychain writes,
     Apple calls or Salesforce requests. The method must not invent a supported
     app configuration correction for that missing SDK value.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a credential copy with no usable same-
     account replacement
     A copied credential object has equal identifying text but no recognized
     SDK account replacement. The explicit method must return failed rather
     than suggest unspecified account credentials, and must not generate an
     Apple key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the existing setting across both
     explicit App Attestation methods
     We toggle UserAccountManager.appAttestationEnabled while calling
     registerAppAttestKeyWithSalesforce and generateAssertion. Disabled calls
     must preserve the accepted App Attest key and unfinished Salesforce-
     attempt data. Re-enabled calls continue the same account/request without
     replacing the Apple key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Supply SDK-recognized credentials to each
     public-method test
     Synthetic OAuthCredentials objects are tracked for a real AuthAttempt, and
     task-local overrides select this test's App Attestation Coordinator. The
     test runs the actual public App Attestation methods. Afterwards the
     AuthAttempt is invalidated; the shared production App Attestation
     Coordinator is unchanged.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the same saved App Attest key after the
     first Salesforce challenge fails
     The first Salesforce challenge times out after Apple generateKey. We
     encode/decode the saved registration attempt and create a new App
     Attestation Coordinator. Calling registerAppAttestKeyWithSalesforce again
     must register the original App Attest key with Salesforce rather than
     generate another key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test repeating
     registerAppAttestKeyWithSalesforce across Apple and Keychain failures
     Apple attestKey first reports serverUnavailable; saving Salesforce's later
     key acceptance locally then fails. Every app call remains
     registerAppAttestKeyWithSalesforce. Mobile SDK selects the supported next
     step without asking the app to choose repair or sending a duplicate
     Salesforce registerkey request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test public retry while another App Attest
     request keeps the actor busy
     We pause one Apple attestKey call and reject an overlapping
     registerAppAttestKeyWithSalesforce with retry. After releasing the first
     call, another invocation can succeed without replacing its saved attempt
     or generating another App Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a concrete replacement credential
     object for the same intended account
     The detached copy matches a real SDK-tracked account in the fixture. Only
     because that same account has usable SDK credentials may the method return
     actionRequired(useCurrentAccountCredentials). It must not redirect to
     another account.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenDetachedCopyWithSupportedSameAccountBinding_whenRequiredMethodRuns_thenNamesUsableSDKCredentials() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            credentials.refreshToken = "synthetic-in-memory-refresh"
            let account = UserAccount(credentials: credentials)
            AppAttestation.trackAppAttestationAccountCredentials(account)
            defer { AppAttestation.invalidateAppAttestationAccountAndRememberLogout(account) }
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test supported corrections for the
     Salesforce host and OAuth app client ID
     An invalid Salesforce authentication host must produce correctDomain; an
     invalid configured Salesforce OAuth client ID must produce
     correctConsumerKey before any Apple call. The method cannot invent
     corrected values or unrelated setup instructions.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test damaged saved steps after Apple or
     Salesforce requests were sent
     We corrupt a write after Apple attestKey or Salesforce registerkey has
     run. Both the original and recreated actors must retain the unknown
     outcome, avoid retry and never repeat that external request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenProviderOutcomeWriteCorruptsPhase_whenPublicSalesforceKeyRegistrationMethodFails_thenNeverAdvertisesUnsafeRetry() async throws {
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
                    XCTFail("Lost provider outcome cannot authorize another attestKey call")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .requestingAppleAttestationObject)
            let saved = try JSONEncoder().encode(XCTUnwrap(simulatedAppAttestationServices.pending))
            simulatedAppAttestationServices.pending = try JSONDecoder().decode(PendingAppleAppAttestKeyRegistration.self, from: saved)
            do {
                try await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                }
                XCTFail("Restoring the journal must not forget the unknown provider outcome")
            } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test safe retry when saving the attempt
     failed before Apple generateKey
     The initial Keychain write fails before any Apple call. Once absence of
     the unfinished Salesforce key attempt is verified, repeating
     registerAppAttestKeyWithSalesforce may start it and generate exactly one
     App Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test invalid account/attempt checks before a
     busy failure reaches the app
     Another call keeps the App Attestation Coordinator busy, but the rejected
     call's original AppAttestationRequestValidity becomes invalid before
     delivery. The public method must return failed rather than retry for that
     now-invalid SDK account or authentication attempt.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an Apple generateKey call whose result
     was never saved
     The simulated Apple key-generation outcome is lost. Repeating
     registerAppAttestKeyWithSalesforce must preserve generatingKey, return
     failed and avoid requesting another App Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenUnknownKeyGeneration_whenSamePublicSalesforceKeyRegistrationMethodRepeats_thenFailsWithoutGeneratingAgain() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.keyOperation = { throw URLError(.networkConnectionLost) }
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Unknown key generation cannot authorize retry")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .generatingAppleAppAttestKey)
            XCTAssertNil(simulatedAppAttestationServices.pending?.keyId)
            XCTAssertNil(simulatedAppAttestationServices.pending?.clientDataHash)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a returned App Attest key identifier
     that Keychain did not retain
     Apple generateKey returns, but the storage function drops the write
     containing its key identifier. The next registerAppAttestKeyWithSalesforce
     must preserve uncertainty and never promise retry or request a replacement
     App Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenKeyHandleWriteNotDurable_whenSamePublicSalesforceKeyRegistrationMethodRepeats_thenNeverClaimsRetry() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.droppedPendingPhase = .appleAppAttestKeyIdentifierSaved
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Undurable handle cannot authorize retry")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 1)
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .generatingAppleAppAttestKey)
            XCTAssertEqual(simulatedAppAttestationServices.challenges, 0)
            XCTAssertTrue(simulatedAppAttestationServices.appleAttestationInputs.isEmpty)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test a returned Apple attestation object
     that Keychain did not retain
     The storage function drops the write after Apple attestKey returns. Later
     calls must keep the outcome unknown and neither repeat attestKey nor send
     Salesforce registerkey for that App Attest key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenAppleOutcomeWriteNotDurable_whenPublicSalesforceKeyRegistrationMethodRepeats_thenPreservesUnknownOutcome() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.unavailableCount = 1
        simulatedAppAttestationServices.droppedPendingPhase = .appleAttestationServerUnavailable
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("A transient provider label is insufficient without durable restoration")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .requestingAppleAttestationObject)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test one extra local save after Salesforce
     accepted the App Attest key
     Saving the accepted App Attest key fails once. Because Salesforce's
     acceptance is already saved and verified,
     registerAppAttestKeyWithSalesforce can make one extra local completion
     attempt and succeed without another Apple attestKey or Salesforce
     registerkey call.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test no more assertions or replacement keys
     after Apple invalidKey
     Apple generateAssertion reports invalidKey, so the accepted App Attest key
     is saved as unusable. A later public assertion call must fail without
     another Apple assertion, new key generation or request to register a key
     with Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenKnownUnusableRegisteredKey_whenPublicSalesforceAttestationParameterMethodRepeats_thenFailsWithoutRekeyOrAnotherAppleAssertion() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.registered = .init(attestationId: "synthetic-device", keyId: "registered-synthetic-key")
        simulatedAppAttestationServices.appleAssertionError = DCError(.invalidKey)
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    _ = try await AppAttestation.generateSalesforceAttestationParameter(for: credentials)
                    XCTFail("An unusable key has no supported retry/reset")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.registered?.unusable, true)
            XCTAssertEqual(simulatedAppAttestationServices.registered?.keyId, "registered-synthetic-key")
            XCTAssertEqual(simulatedAppAttestationServices.appleAssertionInputs.count, 1)
            XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 0)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test native cancellation inside a RestClient
     challenge error
     The simulated Salesforce challenge failure wraps URL cancellation in a
     RestClient error. The explicit method must preserve the native
     cancellation rather than return retry, actionRequired or failed.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an earlier-format saved attempt to
     register the Apple key with Salesforce
     We restore schema 1 data at awaitingApple. Public
     registerAppAttestKeyWithSalesforce must reuse the saved App Attest key
     identifier and exact challenge hash, complete Salesforce key acceptance
     and avoid generating another key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test an Apple assertion without taking over
     another account's cleanup
     Another account's confirmed Salesforce key attempt still needs local
     cleanup. Public generateAssertion may use the compatible App Attest key
     Salesforce accepted, but must leave that other account's unfinished-
     attempt data unchanged.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the authentication-host/client-ID API
     without a selected account
     The optional public method matches the saved SDK device identifier,
     Salesforce authentication host and configured Salesforce OAuth client ID.
     The saved Mobile SDK credential identifier is nil. It reuses those Apple
     inputs without borrowing an account's credential object.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenCallOwnedPending_whenLegacyOptionalPublicMethodRuns_thenKeepsPreloginOwnership() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = PendingAppleAppAttestKeyRegistration(requestIdentifiers: requestIdentifiers(account: nil), attemptId: UUID(),
            keyId: "retained-synthetic-key", clientDataHash: Data(repeating: 7, count: 32), phase: .appleAttestationServerUnavailable)
        let original = simulatedAppAttestationServices.pending
        let enabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = enabled }
        let salesforceAttestationParameter = await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
            await AppAttestation.attestationIfEnabled(for: "EXAMPLE.INVALID", consumerKey: "synthetic-client")
        }
        XCTAssertNotNil(salesforceAttestationParameter)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.0, original?.keyId)
        XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.first?.1, original?.clientDataHash)
        XCTAssertNil(simulatedAppAttestationServices.registered?.registrationRequestIdentifiers?.credentialsIdentifier)
        XCTAssertEqual(simulatedAppAttestationServices.generatedAppleAppAttestKeys, 0)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test that a pre-login call cannot take over
     saved account credentials
     The unfinished attempt to register an App Attest key with Salesforce
     includes an account's Mobile SDK credential identifier. The host/client-
     ID-only public call must return nil and preserve that data without Apple
     or Salesforce requests.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenAccountOwnedPending_whenLegacyOptionalPublicMethodRuns_thenCannotAdoptAccountWork() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.pending = pending(.appleAttestationServerUnavailable)
        let original = simulatedAppAttestationServices.pending
        let enabled = UserAccountManager.shared.appAttestationEnabled
        UserAccountManager.shared.appAttestationEnabled = true
        defer { UserAccountManager.shared.appAttestationEnabled = enabled }
        let salesforceAttestationParameter = await AppAttestation.$appAttestationCoordinatorOverride.withValue(simulatedAppAttestationServices.makeAppAttestationCoordinator()) {
            await AppAttestation.attestationIfEnabled(for: "example.invalid", consumerKey: "synthetic-client")
        }
        XCTAssertNil(salesforceAttestationParameter)
        XCTAssertEqual(simulatedAppAttestationServices.pending, original)
        XCTAssertEqual(simulatedAppAttestationServices.serviceCallAndKeychainWriteCounts, [0, 0, 0, 0, 0, 0, 0])
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test account invalidation after the App
     Attestation Coordinator prepares the Salesforce attestation parameter
     The App Attestation Coordinator prepares an Apple assertion inside the
     Salesforce attestation parameter, then the original SDK account's
     AppAttestationRequestValidity becomes invalid before delivery. Mobile
     SDK's final check must reject the prepared parameter.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test request replacement after the App
     Attestation Coordinator prepares the Salesforce attestation parameter
     After the App Attestation Coordinator prepares the Salesforce attestation
     parameter, the function checking the original SDK request returns false.
     The final delivery check must prevent that parameter from being returned
     to the replaced request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test registerAppAttestKeyWithSalesforce with
     the exact saved Apple inputs
     Apple attestKey returns serverUnavailable before another
     registerAppAttestKeyWithSalesforce call. Both attestKey calls must use the
     identical App Attest key and challenge hash, and Salesforce must receive
     only one request to register that key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test registerAppAttestKeyWithSalesforce
     after Salesforce accepted the key but saving fails
     We repeatedly fail the local accepted-key write after Salesforce's
     confirmation is saved and verified. A later
     registerAppAttestKeyWithSalesforce must finish only local writes/cleanup
     without repeating Apple attestKey or Salesforce registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test repeating
     registerAppAttestKeyWithSalesforce with an unknown Salesforce outcome
     The request to register the App Attest key with Salesforce is sent but its
     result is lost. Another registerAppAttestKeyWithSalesforce must remain
     failed, preserve registering and never repeat the request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    @MainActor
    func test_givenUnknownRegisterOutcome_whenSamePublicMethodRepeats_thenNeverReplaysOrPromisesRetry() async throws {
        let simulatedAppAttestationServices = SimulatedAppAttestationServices()
        simulatedAppAttestationServices.salesforceAppAttestKeyRequestFails = true
        try await withSDKTrackedAppAttestationCredentials(simulatedAppAttestationServices) { credentials in
            for _ in 0..<2 {
                do {
                    try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
                    XCTFail("Expected unsupported unknown outcome")
                } catch let error as AppAttestationOperationError { XCTAssertEqual(error, .failed) }
            }
            XCTAssertEqual(simulatedAppAttestationServices.pending?.phase, .registeringAppAttestKeyWithSalesforce)
            XCTAssertEqual(simulatedAppAttestationServices.salesforceAppAttestKeyRequests, 1)
            XCTAssertEqual(simulatedAppAttestationServices.appleAttestationInputs.count, 1)
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test another Salesforce challenge after a
     public assertion timeout
     A challenge timeout leaves the App Attest key Salesforce accepted
     unchanged. Calling generateAssertion again obtains a new challenge and
     returns an Apple assertion in Mobile SDK's wrapper, without requesting
     Salesforce acceptance of the key again.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test generateAssertion when no App Attest
     key was accepted by Salesforce
     With no compatible accepted App Attest key, generateAssertion must fail
     before Apple key generation, Apple attestKey or Salesforce registerkey.
     The assertion method must not silently register a key with Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test disabled
     registerAppAttestKeyWithSalesforce before Apple or Salesforce calls
     While appAttestationEnabled is false, registerAppAttestKeyWithSalesforce
     must return actionRequired(enableAppAttestation). Saved progress for
     registering the App Attest key with Salesforce remains unchanged, and no
     service request follows.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test early key retention before preparing
     the Salesforce attestation parameter
     The first Salesforce challenge fails after Apple generateKey. The next App
     Attestation Coordinator call must reuse the saved App Attest key
     identifier, register that key with Salesforce and request a fresh Apple
     assertion for the Salesforce attestation parameter.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test another account's Salesforce
     attestation parameter without deleting the first account's data
     Another account uses the compatible App Attest key already accepted by
     Salesforce while the first account still needs local cleanup. Preparing
     the second account's Salesforce attestation parameter must leave the first
     account's saved attempt data intact.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test toggling the shared setting through the
     internal step helper
     These calls use internal performSavedAppAttestationAction. Disabled calls
     must preserve saved App Attest key/attempt data and all service/write
     counts. Re-enabled calls continue the matching Salesforce key request
     without replacing the Apple key.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test completing an existing Apple request
     after the setting is disabled
     We disable App Attestation while an internal attestKey call is paused. The
     already-started call may finish if its account/attempt check remains
     valid; the next call is disabled and preserves the App Attest key
     Salesforce accepted.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test the same busy flag for internal steps
     and the Salesforce attestation parameter
     An internal Apple attestKey retry keeps the App Attestation Coordinator
     busy. Another internal saved-step call and preparation of the Salesforce
     attestation parameter must both reject overlap without generating a second
     App Attest key or repeating Salesforce registerkey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test cancelling an internal Apple attestKey
     retry before its response
     After task cancellation, Apple's known returned attestation object may
     still be saved to its unchanged attempt. That cancelled call must not send
     Salesforce registerkey, save the key as locally accepted or return
     success.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Test registerAppAttestKeyWithSalesforce
     followed by controlled OAuth and Resources calls
     Public registerAppAttestKeyWithSalesforce finishes saving the identifier
     of an App Attest key Salesforce accepted. The optional path then supplies
     the Salesforce attestation parameter for the SDK token request. The
     resulting OAuth access token authorizes the Resources request. Apple,
     storage and network responses are synthetic.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
