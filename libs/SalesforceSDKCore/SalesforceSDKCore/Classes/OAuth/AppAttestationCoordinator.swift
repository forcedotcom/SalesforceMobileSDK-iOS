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
import Security

/// Coordinates registering Apple App Attest keys with Salesforce and preparing
/// Salesforce attestation parameters.
actor AppAttestationCoordinator {

    // MARK: - Initialization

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
        guard currentCallState == nil else {
            throw AppAttestation.InternalAppAttestationError.anotherAppAttestationCallInProgress
        }
        currentCallState = .init()
        defer { currentCallState = nil }

        try await removeIncompatibleSavedAppAttestationData(
            for: requestIdentifiers,
            isOriginalRequestValid: isOriginalRequestValid,
            requestValidity: requestValidity
        )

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
        currentCallState = .init()
        defer { currentCallState = nil }
        let readSDKDeviceIdentifier = sdkServices.sdkDeviceIdentifier
        let isOriginalRequestValid: @MainActor () -> Bool = {
            credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid
                && readSDKDeviceIdentifier() == requestIdentifiers.attestationId
        }

        // Finish supported saved steps without generating an unnecessary
        // replacement key.
        do {
            try await removeIncompatibleSavedAppAttestationData(
                for: requestIdentifiers,
                isOriginalRequestValid: isOriginalRequestValid,
                requestValidity: credentialIdentifiersAndValidity.requestValidity
            )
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

            if Self.isKnownInvalidSavedAppAttestationData(error) {
                throw AppAttestationOperationError.failed
            }
            if Self.isKeychainOperationFailure(error),
                !Self.isRetryableKeychainOperationFailure(error)
            {
                throw AppAttestationOperationError.failed
            }
            if case .keychainAccessFailed(
                let operation, _
            ) = error as? InternalAppAttestationRecoveryError,
                [.removeAndVerifyStaleAcceptedAppAttestKeyAssociation,
                 .removeAndVerifyPendingAppAttestKeyRegistration].contains(operation),
                Self.isTemporaryKeychainAccessFailure(error)
            {
                throw AppAttestationOperationError.retry
            }

            // Classify only the saved outcome of this same key-registration
            // attempt.
            var savedKeyAndRegistrationData: SavedAppAttestationData
            do {
                savedKeyAndRegistrationData = try savedAppAttestationData(for: requestIdentifiers)
            } catch let readError {
                try AppAttestation.preserveCancellation(readError)
                if Self.isTemporaryKeychainAccessFailure(readError),
                    !Self.isDefinitiveSalesforceRequestFailure(error)
                {
                    throw AppAttestationOperationError.retry
                }
                throw AppAttestationOperationError.failed
            }
            try removeAppAttestKeyRegistrationAttemptBeforeRequestsIfNeeded(
                from: &savedKeyAndRegistrationData,
                after: error,
                for: requestIdentifiers,
                requestValidity: credentialIdentifiersAndValidity.requestValidity
            )
            if savedKeyAndRegistrationData.pending == nil,
                let registered = savedKeyAndRegistrationData.registered,
                registered.unusable != true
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
        currentCallState = .init()
        defer { currentCallState = nil }
        let readSDKDeviceIdentifier = sdkServices.sdkDeviceIdentifier
        let isOriginalRequestValid: @MainActor () -> Bool = {
            credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid
                && readSDKDeviceIdentifier() == requestIdentifiers.attestationId
        }

        // Require an App Attest key already accepted by Salesforce; do not
        // register one here.
        let initial: SavedAppAttestationData
        do {
            try await removeIncompatibleSavedAppAttestationData(
                for: requestIdentifiers,
                isOriginalRequestValid: isOriginalRequestValid,
                requestValidity: credentialIdentifiersAndValidity.requestValidity
            )
            initial = try savedAppAttestationData(for: requestIdentifiers)
        } catch {
            try AppAttestation.preserveCancellation(error)
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
            if Self.isTemporaryKeychainAccessFailure(error) {
                throw AppAttestationOperationError.retry
            }
            throw AppAttestationOperationError.failed
        }
        guard let registered = initial.registered, registered.unusable != true else {
            throw AppAttestationOperationError.failed
        }

        let key = registered.keyId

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
            // Writing accepted-key details during assertion generation only
            // marks Apple's invalidKey result; assertion-only retry cannot
            // replace that key.
            if case .keychainAccessFailed(.writeAcceptedAppAttestKeyIdentifier, _) =
                error as? InternalAppAttestationRecoveryError,
                currentCallState?.requestStep == .generatingAppleAssertion
            {
                throw AppAttestationOperationError.failed
            }
            if Self.isKnownInvalidSavedAppAttestationData(error) {
                throw AppAttestationOperationError.failed
            }
            if Self.isKeychainOperationFailure(error),
                !Self.isRetryableKeychainOperationFailure(error)
            {
                throw AppAttestationOperationError.failed
            }
            let current: SavedAppAttestationData
            do {
                current = try savedAppAttestationData(for: requestIdentifiers)
            } catch let readError {
                try AppAttestation.preserveCancellation(readError)
                if Self.isTemporaryKeychainAccessFailure(readError),
                    !Self.isDefinitiveSalesforceRequestFailure(error),
                    (error as? DCError)?.code != .invalidKey
                {
                    throw AppAttestationOperationError.retry
                }
                throw AppAttestationOperationError.failed
            }
            guard let accepted = current.registered, accepted.unusable != true else {
                throw AppAttestationOperationError.failed
            }
            if Self.isDefinitiveSalesforceRequestFailure(error)
                || (Self.isKeychainOperationFailure(error)
                    && !Self.isRetryableKeychainOperationFailure(error))
            {
                throw AppAttestationOperationError.failed
            }
            if current != initial {
                // Discard this call's result. A new call must obtain its own
                // Salesforce challenge and Apple assertion for the saved key.
                throw AppAttestationOperationError.retry
            }
            if Self.isRetryableKeychainOperationFailure(error) {
                throw AppAttestationOperationError.retry
            }
            if currentCallState?.requestStep == .requestingSalesforceChallenge
                && Self.isTemporarySalesforceChallengeFailure(error)
            {
                throw AppAttestationOperationError.retry
            }
            if currentCallState?.requestStep == .generatingAppleAssertion
                && (error as? DCError)?.code == .serverUnavailable
            {
                throw AppAttestationOperationError.retry
            }
            throw AppAttestationOperationError.failed
        }
    }


    // MARK: - Device Information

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
        guard currentCallState == nil else {
            throw AppAttestationOperationError.retry
        }
        let requestIdentifiers = try salesforceRequestIdentifiers(credentialIdentifiersAndValidity)
        guard requestIdentifiers.attestationId == expectedSDKDeviceIdentifier else {
            throw AppAttestationOperationError.failed
        }
        return requestIdentifiers
    }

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
        let credentialIdentifiers = credentialIdentifiersAndValidity.credentialIdentifiers
        return .init(
            attestationId: sdkDeviceIdentifier,
            domain: credentialIdentifiers.domain,
            consumerKey: credentialIdentifiers.consumerKey,
            credentialsIdentifier: credentialIdentifiers.credentialsIdentifier
        )
    }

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
        switch error as? InternalAppAttestationRecoveryError {
        case .keychainAccessFailed, .keychainSavedDataVerificationFailed: return true
        default: return false
        }
    }

    /// Indicates whether a Keychain access failure permits safe re-entry after
    /// access recovers. A nil status retains an access failure that did not
    /// supply an OSStatus.
    ///
    /// - Parameter error: Failure from accessing saved App Attestation data.
    ///
    /// - Returns: True for an access failure without a supplied status, or a
    /// recognized temporary Keychain availability/access status.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isTemporaryKeychainAccessFailure(_ error: Error) -> Bool {
        guard case .keychainAccessFailed(_, let status) =
            error as? InternalAppAttestationRecoveryError
        else { return false }
        return status == nil || status == errSecNotAvailable
            || status == errSecInteractionNotAllowed
    }

    /// Indicates whether a storage failure can be retried after the saved
    /// data and same-method continuation have been validated.
    ///
    /// - Parameter error: Keychain access or saved-data verification failure.
    ///
    /// - Returns: True for a temporary access failure or a verification
    /// failure whose saved-data continuation must be checked separately.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isRetryableKeychainOperationFailure(_ error: Error) -> Bool {
        if case .keychainSavedDataVerificationFailed =
            error as? InternalAppAttestationRecoveryError
        { return true }
        return isTemporaryKeychainAccessFailure(error)
    }

    /// Indicates whether the original failure establishes malformed or
    /// unsupported saved App Attestation data.
    ///
    /// - Parameter error: Original saved-data read or validation failure.
    ///
    /// - Returns: True when a later access error must not hide the known
    /// invalid format or unavailable saved-data inspection capability.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isKnownInvalidSavedAppAttestationData(_ error: Error) -> Bool {
        if error is DecodingError { return true }
        if case .unsupportedAppAttestationRecovery(let reason) =
            error as? InternalAppAttestationRecoveryError
        {
            return reason == .savedAppAttestationDataInvalidOrUnsupported
                || reason == .savedSalesforceAppAttestationDataAccessUnavailable
        }
        return false
    }

    /// Indicates whether Salesforce rejected this request definitively.
    ///
    /// - Parameter error: Local request validation or Salesforce HTTP failure.
    ///
    /// - Returns: True for a locally invalid request or an HTTP 4xx response
    /// other than 408, 425 or 429; otherwise false.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isDefinitiveSalesforceRequestFailure(_ error: Error) -> Bool {
        if case .invalidRequest = error as? RestClientError { return true }
        if case .apiFailed(_, _, let response) = error as? RestClientError,
            let status = (response as? HTTPURLResponse)?.statusCode
        { return (400...499).contains(status) && ![408, 425, 429].contains(status) }
        return false
    }

    /// Indicates whether a key-registration failure retires the pending key.
    ///
    /// - Parameter error: Failure from the Salesforce registration request.
    ///
    /// - Returns: True for HTTP 400, 409, 410 and 422, where a new key and
    ///   challenge can plausibly succeed. Other client errors, such as 401,
    ///   403 and 404, usually indicate access or configuration problems.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isKeyReplacementRejection(_ error: Error) -> Bool {
        guard case .apiFailed(_, _, let response) = error as? RestClientError,
            let status = (response as? HTTPURLResponse)?.statusCode
        else { return false }
        return [400, 409, 410, 422].contains(status)
    }

    /// Indicates whether saved App Attestation data changed during a call.
    /// The original SDK request must be validated separately.
    ///
    /// - Parameter error: Failure from comparing saved request/key details.
    ///
    /// - Returns: True for the internal changed-data/request-lifetime reasons.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func isSavedAppAttestationDataChange(_ error: Error) -> Bool {
        if case .originalRequestInvalidatedOrSavedAppAttestDataChanged =
            error as? AppAttestation.InternalAppAttestationError
        { return true }
        if case .originalRequestInvalidatedOrSavedAppAttestDataChanged =
            error as? InternalAppAttestationRecoveryError
        { return true }
        return false
    }

    /// Preserves a storage failure's internal reason and Keychain status.
    /// Cancellation must be preserved before using this classification.
    ///
    /// - Parameter error: Original storage failure.
    /// - Parameter operation: Keychain operation that supplied the error.
    ///
    /// - Returns: The original internal reason, a malformed-data reason, or a
    /// Keychain access failure retaining an available OSStatus.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    static func keychainAccessFailure(
        for error: Error,
        during operation: AppAttestationKeychainOperation
    ) -> InternalAppAttestationRecoveryError {
        if let failure = error as? InternalAppAttestationRecoveryError { return failure }
        if error is DecodingError {
            return .unsupportedAppAttestationRecovery(.savedAppAttestationDataInvalidOrUnsupported)
        }
        if let failure = error as? AppAttestation.InternalAppAttestationError,
            failure != .keychainAccessOrVerificationFailed
        {
            return .appleResultOrSavedAppAttestDataInvalidForRequest
        }
        let nsError = error as NSError
        let status = nsError.domain == NSOSStatusErrorDomain ? Int32(exactly: nsError.code) : nil
        return .keychainAccessFailed(operation, status: status)
    }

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
            if let status = (response as? HTTPURLResponse)?.statusCode {
                if [408, 425, 429].contains(status) || (500...599).contains(status) {
                    return true
                }
                if (400...499).contains(status) {
                    return false
                }
            }
            return isTemporarySalesforceChallengeFailure(underlying)
        }
        return false
    }


    // MARK: - Shared Helpers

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

    /// State of the current App Attestation call, or nil when no call is in
    /// progress. Intended for use by AppAttestationCoordinator only.
    var currentCallState: AppAttestationCallState?

    /// Saved progress for a started Apple attestation or Salesforce key-
    /// registration request whose Keychain result could not be verified.
    /// Retains the original request identifiers, key identifier and inputs for
    /// later comparison. Intended for use by AppAttestationCoordinator only.
    var unverifiedStartedAppAttestationRequest:
        AppAttestation.PendingAppleAppAttestKeyRegistration?


    // MARK: - Call State Types

    /// Apple or Salesforce request step attempted by an App Attestation call.
    /// Intended for use by AppAttestationCoordinator only.
    enum AppAttestationRequestStep: Sendable { case generatingAppleAppAttestKey, requestingSalesforceChallenge, requestingAppleAttestationObject, generatingAppleAssertion, requestingSalesforceAppAttestKeyAcceptance }

    /// Progress of one call to prepare Salesforce App Attestation data.
    /// Intended for use by AppAttestationCoordinator only.
    struct AppAttestationCallState: Sendable {
        /// Most recent Apple App Attest or Salesforce request step attempted
        /// by this call, or nil before any such request.
        var requestStep: AppAttestationRequestStep?

        /// Attempt to register an Apple App Attest key with Salesforce
        /// selected by this call, or nil before an attempt is selected.
        var keyRegistrationAttempt: AppAttestationKeyRegistrationAttempt?

        /// Indicates whether Apple attestKey returned serverUnavailable during
        /// this call.
        var appleAttestationServerUnavailableConfirmed = false

        /// Last verified saved step marking an Apple attestKey or Salesforce
        /// key-registration request as started, until its result is saved.
        var savedAppAttestationRequestStarted: AppAttestation.PendingAppleAppAttestKeyRegistration?
    }

    /// An attempt to register an Apple App Attest key with Salesforce and
    /// whether this call created it or continued saved work. Intended for use
    /// by AppAttestationCoordinator only.
    enum AppAttestationKeyRegistrationAttempt: Sendable {
        /// This call created the attempt before any Apple request.
        case createdByCurrentCall(UUID)

        /// An earlier call created the saved attempt.
        case continuedFromSavedData(UUID)

        /// Identifier of the selected attempt to register an Apple App Attest
        /// key with Salesforce; distinct from the Apple key identifier.
        var identifier: UUID {
            switch self {
            case .createdByCurrentCall(let identifier),
                .continuedFromSavedData(let identifier):
                return identifier
            }
        }
    }

#if DEBUG
    // MARK: - Testing State

    /// Most recently inspected saved Apple App Attest key and unfinished
    /// Salesforce key-registration attempt, with their comparison identifier.
    /// Nil until inspected or after invalidation. Intended for use by
    /// AppAttestationCoordinator only. This is intended for testing purposes
    /// only.
    var savedDataComparison: SavedAppAttestationDataComparison?

    /// Identifiers for the saved attempt to register an Apple App Attest key
    /// with Salesforce and the original-request validity check associated with
    /// a controlled test. Intended for use by AppAttestationCoordinator only.
    /// This is intended for testing purposes only.
    var lastSavedAttemptValidity: (operation: UUID, validityIdentifier: UUID)?

    /// Saved Apple App Attest key and unfinished Salesforce key-registration
    /// data associated with one comparison identifier. Intended for use by
    /// AppAttestationCoordinator only. This is intended for testing purposes
    /// only.
    struct SavedAppAttestationDataComparison: Sendable {
        /// Apple App Attest key Salesforce accepted and any unfinished attempt
        /// to register a key with Salesforce. This is intended for testing
        /// purposes only.
        let savedKeyAndRegistrationData: SavedAppAttestationData

        /// Comparison identifier for this inspected saved data; not a
        /// Salesforce-issued version. This is intended for testing purposes
        /// only.
        let identifier = UUID()
    }
#endif
}
