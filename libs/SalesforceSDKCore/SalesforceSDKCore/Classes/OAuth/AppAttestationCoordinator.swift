//
//  AppAttestationCoordinator.swift
//  SalesforceSDKCore
//
//  Created by Eric C. Johnson (Johnson.Eric@Salesforce.com) on 12/27/26.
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

import CryptoKit
import DeviceCheck
import Foundation

/*
 TEMPORARY REVIEW WALKTHROUGH: Use one App Attestation Coordinator for App
 Attest keys and fresh Apple assertions
 The top-level internal App Attestation Coordinator handles registering Apple
 App Attest keys with Salesforce and requesting fresh Apple assertions.
 AppAttestation keeps the shared instance. Its busy flag remains set across
 waits for Apple or Salesforce, preventing competing key operations.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Coordinates registering Apple App Attest keys with Salesforce and preparing
/// Salesforce attestation parameters.
actor AppAttestationCoordinator {

    // MARK: - Initialization

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep the chosen Keychain, Apple and
     Salesforce functions
     Omitting the four service parameters selects their production defaults.
     The App Attestation Coordinator retains the selected Apple App Attest,
     Salesforce API, Keychain and Mobile SDK service functions for its
     lifetime. Supplying replacements is intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Creates an App Attestation Coordinator with the supplied service
    /// functions or their production defaults.
    ///
    /// - Parameter appleAppAttestServices: Apple App Attest support, key-
    /// generation, attestation-object and assertion functions.
    /// - Parameter apiServices: Salesforce App Attestation challenge and key-
    /// registration request functions.
    /// - Parameter keychainServices: Keychain functions for accepted App
    /// Attest key identifiers and unfinished attempts to register keys with
    /// Salesforce.
    /// - Parameter sdkServices: Mobile SDK device-identifier and shared App
    /// Attestation enablement functions.
    ///
    /// Supplying replacements is intended for testing purposes only.
    init(
        appleAppAttestServices: AppleAppAttestServices = .init(),
        apiServices: AppAttestationAPIServices = .init(),
        keychainServices: AppAttestationKeychainServices = .init(),
        sdkServices: AppAttestationSDKServices = .init()
    ) {
        self.appleAppAttestServices = appleAppAttestServices
        self.apiServices = apiServices
        self.keychainServices = keychainServices
        self.sdkServices = sdkServices
    }


    // MARK: - App Attestation Operations

    /*
     TEMPORARY REVIEW WALKTHROUGH: Prepare an optional Salesforce attestation
     parameter
     This call marks the App Attestation Coordinator busy, obtains an App
     Attest key registered with Salesforce or completes the saved registration
     attempt, then requests a fresh Apple assertion. It clears the busy flag on
     success or failure and never retries itself.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns a Salesforce attestation parameter containing a fresh Apple
    /// assertion. Registers an Apple App Attest key with Salesforce when
    /// necessary.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original request remains valid.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent call.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge.
    ///
    /// The always-true predicate and nil validity defaults are intended for
    /// testing purposes only.
    func attestationObject(
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        // The default is intended for testing only.
        isOriginalRequestValid: @MainActor () -> Bool = { true },
        // The nil default is intended for testing only.
        requestValidity: AppAttestation.AppAttestationRequestValidity? = nil
    ) async throws -> String {
        try await validateOriginalAppAttestationRequest(isOriginalRequestValid)

        // Keep the App Attestation Coordinator busy until Salesforce
        // attestation-parameter preparation finishes, including
        // Apple/Salesforce waits.
        guard !appAttestationCallInProgress else {
            throw AppAttestation.InternalAppAttestationError.anotherAppAttestationCallInProgress
        }
        appAttestationCallInProgress = true
        defer { appAttestationCallInProgress = false }
        beginAppAttestationRequestTracking()

        // Use an accepted key or complete supported saved steps to register it
        // with Salesforce.
        let key = try await keyId(
            for: requestIdentifiers,
            isOriginalRequestValid: isOriginalRequestValid,
            requestValidity: requestValidity
        )
        let savedKeyAndRegistrationData =
            keychainServices.readSalesforceAcceptedAppAttestKey == nil
            ? nil : try savedAppAttestationData(for: requestIdentifiers)

        // Request a fresh Apple assertion for the Salesforce attestation
        // parameter.
        return try await freshSalesforceAttestationParameter(
            for: requestIdentifiers,
            key: key,
            isOriginalRequestValid: isOriginalRequestValid,
            requestValidity: requestValidity,
            expectedSavedKeyAndRegistrationData: savedKeyAndRegistrationData
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Choose the saved step for registering the
     App Attest key with Salesforce
     The call keeps the App Attestation Coordinator busy and uses the same code
     as optional attestationIfEnabled preparation to finish supported Apple App
     Attest/Salesforce steps or save Salesforce's confirmed key acceptance. The
     app calls registerAppAttestKeyWithSalesforce rather than choosing a saved
     step.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Registers an Apple App Attest key with Salesforce or completes local
    /// storage of Salesforce's confirmed acceptance for the supplied SDK
    /// request.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    /// - Parameter expectedSDKDeviceIdentifier: Mobile SDK device identifier
    /// captured when this App Attestation call began.
    func registerAppAttestKeyWithSalesforce(
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
        expectedSDKDeviceIdentifier: String
    ) async throws {
        let requestIdentifiers = try validateExplicitAppAttestationRequest(
            credentialIdentifiersAndValidity,
            expectedSDKDeviceIdentifier: expectedSDKDeviceIdentifier
        )

        // Keep the shared App Attestation Coordinator busy while registering
        // this Apple App Attest key with Salesforce.
        appAttestationCallInProgress = true
        defer { appAttestationCallInProgress = false }
        beginAppAttestationRequestTracking()
        let readSDKDeviceIdentifier = sdkServices.sdkDeviceIdentifier
        let isOriginalRequestValid: @MainActor () -> Bool = {
            credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid
                && readSDKDeviceIdentifier() == requestIdentifiers.attestationId
        }

        // Finish supported saved steps without generating an unnecessary
        // replacement key.
        do {
            _ = try savedAppAttestationData(for: requestIdentifiers)
            _ = try await keyId(
                for: requestIdentifiers,
                isOriginalRequestValid: isOriginalRequestValid,
                requestValidity: credentialIdentifiersAndValidity.requestValidity
            )
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
        } catch {
            try AppAttestation.preserveCancellation(error)
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)

            // Finish local storage only when Salesforce acceptance is already
            // confirmed.
            if try await finishSavingSalesforceAppAttestKeyAcceptanceIfPossible(
                for: requestIdentifiers,
                requestValidity: credentialIdentifiersAndValidity.requestValidity,
                isOriginalRequestValid: isOriginalRequestValid
            ) {
                return
            }
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)

            // Classify only the saved outcome of this same key-registration
            // attempt.
            guard
                var savedKeyAndRegistrationData = try? savedAppAttestationData(
                    for: requestIdentifiers
                )
            else {
                throw AppAttestationOperationError.failed
            }
            try removeAppAttestKeyRegistrationAttemptBeforeRequestsIfNeeded(
                from: &savedKeyAndRegistrationData,
                after: error,
                for: requestIdentifiers,
                requestValidity: credentialIdentifiersAndValidity.requestValidity
            )
            if savedKeyAndRegistrationData.pending == nil,
                savedKeyAndRegistrationData.registered != nil
            {
                return
            }
            throw appAttestKeyRegistrationWithSalesforceFailureCategory(
                for: error,
                savedKeyAndRegistrationData: savedKeyAndRegistrationData,
                requestIdentifiers: requestIdentifiers
            )
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Create an assertion only with the App Attest
     key Salesforce accepted
     This method cannot register an App Attest key with Salesforce. It may
     offer retry after a supported temporary challenge failure or Apple
     serverUnavailable only while the original account/attempt and saved
     accepted-key data remain unchanged.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns a fresh Salesforce attestation parameter for an App Attest key
    /// already accepted by Salesforce. Does not register a key.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    /// - Parameter expectedSDKDeviceIdentifier: Mobile SDK device identifier
    /// captured when this App Attestation call began.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge.
    func requiredSalesforceAttestationParameter(
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
        expectedSDKDeviceIdentifier: String
    )
        async throws -> String
    {
        let requestIdentifiers = try validateExplicitAppAttestationRequest(
            credentialIdentifiersAndValidity,
            expectedSDKDeviceIdentifier: expectedSDKDeviceIdentifier
        )

        // Keep the App Attestation Coordinator busy while generating the Apple
        // assertion for this Salesforce attestation parameter.
        appAttestationCallInProgress = true
        defer { appAttestationCallInProgress = false }
        beginAppAttestationRequestTracking()
        let readSDKDeviceIdentifier = sdkServices.sdkDeviceIdentifier
        let isOriginalRequestValid: @MainActor () -> Bool = {
            credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid
                && readSDKDeviceIdentifier() == requestIdentifiers.attestationId
        }

        // Require an App Attest key already accepted by Salesforce; do not
        // register one here.
        let initial: SavedAppAttestationData
        do {
            initial = try savedAppAttestationData(for: requestIdentifiers)
        } catch {
            try AppAttestation.preserveCancellation(error)
            throw AppAttestationOperationError.failed
        }
        guard let key = initial.registered?.keyId else {
            throw AppAttestationOperationError.failed
        }

        // Generate the parameter and classify failure only after rechecking
        // the original request.
        do {
            let salesforceAttestationParameter = try await freshSalesforceAttestationParameter(
                for: requestIdentifiers,
                key: key,
                isOriginalRequestValid: isOriginalRequestValid,
                requestValidity: credentialIdentifiersAndValidity.requestValidity,
                expectedSavedKeyAndRegistrationData: initial
            )
            try requireUnchangedSavedAppAttestationData(initial, for: requestIdentifiers)
            return salesforceAttestationParameter
        } catch {
            try AppAttestation.preserveCancellation(error)
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
            guard let current = try? savedAppAttestationData(for: requestIdentifiers),
                current == initial
            else {
                throw AppAttestationOperationError.failed
            }
            if failedRequestStep == .requestingSalesforceChallenge
                && Self.isTemporarySalesforceChallengeFailure(error)
            {
                throw AppAttestationOperationError.retry
            }
            if failedRequestStep == .generatingAppleAssertion
                && (error as? DCError)?.code == .serverUnavailable
            {
                throw AppAttestationOperationError.retry
            }
            throw AppAttestationOperationError.failed
        }
    }


    // MARK: - Device Information

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read Apple support and the Mobile SDK device
     identifier
     These App Attestation Coordinator helpers read Apple App Attest support
     and SalesforceManager.deviceId without obtaining Apple attestation objects
     or assertions. The returned reader lets code on Swift's main actor compare
     the Mobile SDK device identifier again before returning the Salesforce
     attestation parameter.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Indicates if Apple App Attest is supported on this device.
    ///
    /// - Returns: `true` when Apple App Attest is supported on this device;
    /// otherwise `false`.
    func isAppleAppAttestSupported() -> Bool {
        appleAppAttestServices.isAppleAppAttestSupported()
    }

    /// Returns the Mobile SDK device identifier.
    ///
    /// - Returns: The Mobile SDK device identifier, which is distinct from an
    /// Apple App Attest key identifier.
    func sdkDeviceIdentifier() -> String {
        sdkServices.sdkDeviceIdentifier()
    }

    /// Returns a main-actor function that supplies the current Mobile SDK
    /// device identifier.
    ///
    /// - Returns: A main-actor function that returns the Mobile SDK device
    /// identifier current at invocation time.
    func sdkDeviceIdentifierReader() -> @MainActor () -> String {
        let read = sdkServices.sdkDeviceIdentifier
        return { read() }
    }


    // MARK: - Request Validation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check whether an explicit App Attestation
     call may start
     We require valid identifiers for the SDK account or authentication
     attempt, UserAccountManager.appAttestationEnabled, Apple App Attest device
     support and the expected Mobile SDK device identifier. If another call is
     using the App Attestation Coordinator, retry is returned without changing
     that call's busy flag or saved registration data.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Validates an explicit App Attestation request and returns its device
    /// and Salesforce request identifiers. Throws an App Attestation failure
    /// category if the request cannot start.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    /// - Parameter expectedSDKDeviceIdentifier: Mobile SDK device identifier
    /// captured when this App Attestation call began.
    ///
    /// - Returns: The Mobile SDK device identifier paired with the captured
    /// Salesforce authentication host, OAuth client ID and SDK credential-set
    /// identifier.
    private func validateExplicitAppAttestationRequest(
        _ credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
        expectedSDKDeviceIdentifier: String
    )
        throws -> AppAttestation.AppAttestationRequestIdentifiers
    {
        try AppAttestation.validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)
        do {
            try validateAppAttestationEnabledAndDeviceSupport()
        } catch InternalAppAttestationRecoveryError.userAccountManagerAppAttestationDisabled {
            throw AppAttestationOperationError.actionRequired(.enableAppAttestation)
        } catch {
            try AppAttestation.preserveCancellation(error)
            throw AppAttestationOperationError.failed
        }

        // Check coordinator availability and the original Mobile SDK device
        // ID.
        guard !appAttestationCallInProgress else {
            throw AppAttestationOperationError.retry
        }
        let requestIdentifiers = try salesforceRequestIdentifiers(credentialIdentifiersAndValidity)
        guard requestIdentifiers.attestationId == expectedSDKDeviceIdentifier else {
            throw AppAttestationOperationError.failed
        }
        return requestIdentifiers
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check enablement when each App Attestation
     call begins
     A new call checks UserAccountManager.appAttestationEnabled and Apple App
     Attest support. A call already started may finish if its original account
     or authentication attempt remains valid; a later call sees the changed
     setting. Neither toggle deletes saved Apple-key data.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Throws if Mobile SDK's Salesforce App Attestation is disabled or Apple
    /// App Attest is unsupported on this device. Intended for use by
    /// AppAttestationCoordinator only.
    func validateAppAttestationEnabledAndDeviceSupport() throws {
        try Task.checkCancellation()
        guard sdkServices.isAppAttestationEnabled() else {
            throw InternalAppAttestationRecoveryError.userAccountManagerAppAttestationDisabled
        }
        guard appleAppAttestServices.isAppleAppAttestSupported() else {
            throw InternalAppAttestationRecoveryError.appleAppAttestUnsupportedOnDevice
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Combine the Mobile SDK device identifier
     with the original request identifiers
     We use the existing SDK device identifier with the Salesforce
     authentication host, configured Salesforce OAuth client ID and Mobile SDK
     identifier for these credentials. Empty SDK device identity fails; no per-
     install UUID or guessed app configuration action is created.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns App Attestation request identifiers for the supplied SDK
    /// credentials and current Mobile SDK device identifier. Throws if the
    /// device identifier is empty.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// - Returns: The Mobile SDK device identifier paired with the captured
    /// Salesforce authentication host, OAuth client ID and SDK credential-set
    /// identifier.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func salesforceRequestIdentifiers(
        _ credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    ) throws
        -> AppAttestation.AppAttestationRequestIdentifiers
    {
        let sdkDeviceIdentifier = sdkServices.sdkDeviceIdentifier()
        guard !sdkDeviceIdentifier.isEmpty else {
            throw InternalAppAttestationRecoveryError
                .invalidRequestIdentifiersOrUnrecognizedSDKCredentials
        }
        return .init(
            attestationId: sdkDeviceIdentifier,
            domain: credentialIdentifiersAndValidity.domain,
            consumerKey: credentialIdentifiersAndValidity.consumerKey,
            credentialsIdentifier: credentialIdentifiersAndValidity.credentialsIdentifier
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check task cancellation and whether the
     original request still applies
     The App Attestation Coordinator checks task cancellation before and after
     calling the supplied original-request validity function on Swift's main
     actor. In SDK login and refresh flows, that function rejects a request
     that was replaced while an Apple or Salesforce call was pending.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Throws if the task is cancelled or the original App Attestation request
    /// is no longer valid.
    ///
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func validateOriginalAppAttestationRequest(
        _ isOriginalRequestValid: @MainActor () -> Bool
    ) async throws {
        try Task.checkCancellation()
        guard await isOriginalRequestValid() else {
            throw AppAttestation.InternalAppAttestationError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }
        try Task.checkCancellation()
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check both the original request and its
     saved Apple-key attempt
     Continuing requires the request to remain current and the entire saved
     attempt to register the App Attest key with Salesforce to remain
     unchanged. Checking only one would allow old work to affect a newer
     request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Throws if the task is cancelled or the original App Attestation request
    /// is no longer valid.
    ///
    /// - Parameter pending: Previously read attempt to register an Apple App
    /// Attest key with Salesforce; it must still match the saved Keychain
    /// data.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func validateOriginalAppAttestationRequest(
        _ pending: AppAttestation.PendingAppleAppAttestKeyRegistration,
        isOriginalRequestValid: @MainActor () -> Bool
    ) async throws {
        try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
        try validateUnchangedSavedKeyRegistration(pending)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Order final App Attest key-identifier writes
     against logout or cancellation
     whileRequestIsValid uses the original account or authentication attempt's
     AppAttestationRequestValidity. Its NSLock protects the accepted App Attest
     key-identifier write, pending-attempt cleanup or final result check. If
     invalidation runs first, these actions fail; if they run first, they
     finish before invalidation proceeds. No Apple or Salesforce call is
     awaited while it is held.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Performs a synchronous action while the original App Attestation
    /// request remains valid.
    ///
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    /// - Parameter operation: Synchronous action permitted only while the
    /// supplied original-request validity check remains valid.
    ///
    /// - Returns: The value returned by `operation`.
    ///
    /// Intended for use by AppAttestationCoordinator only. Passing nil for
    /// requestValidity is intended for testing purposes only.
    func whileRequestIsValid<T>(
        _ requestValidity: AppAttestation.AppAttestationRequestValidity?,
        _ operation: () throws -> T
    ) throws -> T {
        if let requestValidity {
            return try requestValidity.whileRequestIsValid(operation)
        }
        return try operation()
    }


    // MARK: - Failure Classification

    /*
     TEMPORARY REVIEW WALKTHROUGH: Recognize a failed Keychain step when
     deciding whether retry is safe
     This helper identifies a storage error; it does not establish that
     repeating registerAppAttestKeyWithSalesforce is safe. The calling code
     must also check the exact saved Apple-key attempt and whether any Apple or
     Salesforce request was already sent.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Indicates whether an error represents a Keychain access or saved-data
    /// verification failure.
    ///
    /// - Parameter error: App Attestation failure to check for Keychain access
    /// or verification failure.
    ///
    /// - Returns: `true` for a recognized Keychain access or saved-data
    /// verification failure; otherwise `false`.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isKeychainOperationFailure(_ error: Error) -> Bool {
        if case .keychainAccessOrVerificationFailed = error as? InternalAppAttestationRecoveryError
        {
            return true
        }
        return false
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Allow another challenge request only for
     supported temporary failures
     Known connection failures, Salesforce throttling and server errors can
     permit another challenge request. This decision concerns retrieving
     challenge text; it does not permit repeating a request to register an App
     Attest key with Salesforce or an OAuth token request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Indicates whether Salesforce challenge retrieval failed with a
    /// supported temporary network or HTTP condition.
    ///
    /// - Parameter error: Failure from retrieving or validating a Salesforce
    /// App Attestation challenge.
    ///
    /// - Returns: `true` for supported temporary connection failures,
    /// Salesforce throttling or Salesforce server errors; otherwise `false`.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isTemporarySalesforceChallengeFailure(_ error: Error) -> Bool {
        if let network = error as? URLError {
            return [
                .timedOut, .networkConnectionLost, .notConnectedToInternet,
                .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed
            ].contains(network.code)
        }
        if case .apiFailed(_, let underlying, let response) = error as? RestClientError {
            if let status = (response as? HTTPURLResponse)?.statusCode,
                status == 429 || (500...599).contains(status)
            {
                return true
            }
            return isTemporarySalesforceChallengeFailure(underlying)
        }
        return false
    }


    // MARK: - Shared Helpers

    /*
     TEMPORARY REVIEW WALKTHROUGH: Clear failure details from the previous key
     operation
     A newly started call clears the previous call's failure-step and request
     details. unverifiedKeyRegistrationAttemptIdentifier is retained: if a
     prior Apple or Salesforce result could not be safely saved, a later call
     must not repeat that request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Initializes request-step tracking for a new Salesforce App Attestation
    /// call.
    private func beginAppAttestationRequestTracking() {
        failedRequestStep = nil
        activeKeyRegistrationAttemptIdentifier = nil
        appleAttestationServerUnavailableConfirmed = false
        savedAppAttestationRequestStarted = nil
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Hash the Salesforce challenge before passing
     it to Apple
     The App Attestation Coordinator's sha256 helper applies SHA-256 to the
     UTF-8 Salesforce challenge text. Repeating Apple attestKey after
     serverUnavailable uses the same saved hash; making a fresh Apple assertion
     requires a new Salesforce challenge and hash.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the SHA-256 hash of the UTF-8 Salesforce challenge.
    ///
    /// - Parameter challenge: Salesforce challenge text whose UTF-8
    /// representation is hashed with SHA-256.
    ///
    /// - Returns: The 32-byte SHA-256 digest of the Salesforce challenge's
    /// UTF-8 representation.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func sha256(of challenge: String) throws -> Data {
        guard let challengeData = challenge.data(using: .utf8) else {
            throw AppAttestation.InternalAppAttestationError.salesforceChallengeUTF8EncodingFailed
        }
        return Data(SHA256.hash(data: challengeData))
    }


    // MARK: - Coordinator State

    /// Apple App Attest support, key-generation, attestation-object and
    /// assertion functions. Intended for use by AppAttestationCoordinator
    /// only.
    let appleAppAttestServices: AppleAppAttestServices

    /// Salesforce challenge and App Attest key-registration request functions.
    /// Intended for use by AppAttestationCoordinator only.
    let apiServices: AppAttestationAPIServices

    /// Keychain functions for App Attest key identifiers and attempts to
    /// register those keys with Salesforce. Intended for use by
    /// AppAttestationCoordinator only.
    let keychainServices: AppAttestationKeychainServices

    /// Mobile SDK device-identifier and Salesforce App Attestation setting
    /// functions. Intended for use by AppAttestationCoordinator only.
    let sdkServices: AppAttestationSDKServices

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep other calls out until the active key
     operation finishes
     appAttestationCallInProgress stays true across asynchronous Apple and
     Salesforce calls. Only the call that set it clears it. Nearby fields
     remember the failed step and any Apple or Salesforce request whose outcome
     is not confirmed.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Indicates whether an App Attestation call is in progress. Intended for
    /// use by AppAttestationCoordinator only.
    var appAttestationCallInProgress = false

    /// Apple or Salesforce request step attempted by an App Attestation call.
    /// Intended for use by AppAttestationCoordinator only.
    enum AppAttestationRequestStep { case generatingAppleAppAttestKey, requestingSalesforceChallenge, requestingAppleAttestationObject, generatingAppleAssertion, requestingSalesforceAppAttestKeyAcceptance }

    /// Most recently attempted key-generation, challenge, Apple
    /// attestation/assertion or Salesforce acceptance step; nil before any
    /// such request. Intended for use by AppAttestationCoordinator only.
    var failedRequestStep: AppAttestationRequestStep?

    /// Identifier of the unfinished attempt to register an Apple App Attest
    /// key with Salesforce associated with this call. Intended for use by
    /// AppAttestationCoordinator only.
    var activeKeyRegistrationAttemptIdentifier: UUID?

    /// Indicates whether Apple attestKey returned serverUnavailable for this
    /// call. Intended for use by AppAttestationCoordinator only.
    var appleAttestationServerUnavailableConfirmed = false

    /// Last verified saved step marking an Apple attestKey or Salesforce
    /// registerkey request as started, retained until its confirmed result is
    /// saved. Intended for use by AppAttestationCoordinator only.
    var savedAppAttestationRequestStarted: AppAttestation.PendingAppleAppAttestKeyRegistration?

    /// Identifier of an attempt to register an Apple App Attest key with
    /// Salesforce whose result could not be saved or restored reliably.
    /// Intended for use by AppAttestationCoordinator only.
    var unverifiedKeyRegistrationAttemptIdentifier: UUID?


    // MARK: - Testing State

    /// Comparison identifier for the observed saved App Attest key accepted by
    /// Salesforce. Intended for use by AppAttestationCoordinator only. This is
    /// intended for testing purposes only.
    var acceptedKeyDataVersion = UUID()

    /// Comparison identifier for the observed saved attempt to register an
    /// Apple App Attest key with Salesforce. Intended for use by
    /// AppAttestationCoordinator only. This is intended for testing purposes
    /// only.
    var pendingKeyRegistrationDataVersion = UUID()

    /// Previously inspected saved App Attest key and unfinished Salesforce
    /// key-registration attempt. Intended for use by AppAttestationCoordinator
    /// only. This is intended for testing purposes only.
    var previouslyInspectedAppAttestationData: SavedAppAttestationData?

    /// Identifiers for the saved attempt to register an Apple App Attest key
    /// with Salesforce and the original-request validity check associated with
    /// a controlled test. Intended for use by AppAttestationCoordinator only.
    /// This is intended for testing purposes only.
    var lastSavedAttemptValidity: (operation: UUID, validityIdentifier: UUID)?
}
