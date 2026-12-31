//
//  AppAttestationCoordinator+Testing.swift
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

import DeviceCheck
import Foundation

#if DEBUG

extension AppAttestationCoordinator: SavedAppAttestationActionHandling {

    // MARK: - Saved-Data Inspection

    /// Returns supported saved App Attestation actions and comparison values
    /// for the supplied SDK request without changing Keychain data or
    /// contacting Apple or Salesforce.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// - Returns: The supported saved App Attestation actions and an in-
    /// process comparison identifier for the inspected saved data. The action
    /// set is empty when no supported action is available.
    ///
    /// This is intended for testing purposes only.
    func inspectSavedAppAttestationData(
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    ) async throws
        -> AppAttestation.AvailableSavedAppAttestationActions
    {
        try AppAttestation.validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)
        guard currentCallState == nil else {
            throw InternalAppAttestationRecoveryError.anotherAppAttestationCallInProgress
        }
        try validateAppAttestationEnabledAndDeviceSupport()
        let requestIdentifiers = try salesforceRequestIdentifiers(credentialIdentifiersAndValidity)
        let savedKeyAndRegistrationData = try savedAppAttestationData(for: requestIdentifiers)
        return .init(
            revision: revision(for: savedKeyAndRegistrationData),
            availableActions: availableActions(savedKeyAndRegistrationData, for: requestIdentifiers)
        )
    }


    // MARK: - Controlled Saved-Data Actions

    /// Performs the specified saved App Attestation action if the original SDK
    /// request and saved-data comparison values remain valid.
    ///
    /// - Parameter operation: Supported saved App Attestation action to
    /// perform.
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    /// - Parameter expectedSavedDataVersion: Comparison identifier from the
    /// preceding inspection of the accepted App Attest key and unfinished
    /// attempt to register a key with Salesforce.
    ///
    /// - Returns: The requested action result: a Salesforce attestation
    /// parameter, confirmed Apple App Attest key registration with Salesforce,
    /// or confirmation that Salesforce acceptance was already saved.
    ///
    /// This is intended for testing purposes only.
    func performSavedAppAttestationAction(
        _ operation: SavedAppAttestationAction,
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
        expectedSavedDataVersion: UUID
    ) async throws
        -> SavedAppAttestationActionResult
    {
        try AppAttestation.validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)
        guard currentCallState == nil else {
            throw InternalAppAttestationRecoveryError.anotherAppAttestationCallInProgress
        }
        try validateAppAttestationEnabledAndDeviceSupport()
        let requestIdentifiers = try salesforceRequestIdentifiers(credentialIdentifiersAndValidity)
        let savedKeyAndRegistrationData = try savedAppAttestationData(for: requestIdentifiers)
        guard revision(for: savedKeyAndRegistrationData) == expectedSavedDataVersion else {
            throw InternalAppAttestationRecoveryError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }
        currentCallState = .init()
        defer { currentCallState = nil }
        let readSDKDeviceIdentifier = sdkServices.sdkDeviceIdentifier
        let isOriginalRequestValid: @MainActor () -> Bool = {
            credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid
                && readSDKDeviceIdentifier() == requestIdentifiers.attestationId
        }
        do {
            switch operation {
            case .generateSalesforceAttestationParameter:
                guard let registered = savedKeyAndRegistrationData.registered else {
                    throw InternalAppAttestationRecoveryError
                        .noSavedAppAttestKeyIdentifierForAssertion
                }
                guard registered.unusable != true else {
                    throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                        .appleAppAttestKeyIsUnusable
                    )
                }
                let salesforceAttestationParameter = try await freshSalesforceAttestationParameter(
                    for: requestIdentifiers,
                    key: registered.keyId,
                    isOriginalRequestValid: isOriginalRequestValid,
                    requestValidity: credentialIdentifiersAndValidity.requestValidity,
                    expectedSavedKeyAndRegistrationData: savedKeyAndRegistrationData
                )
                return .salesforceAttestationParameter(salesforceAttestationParameter)
            case .retryAppleAttestationAndRegisterKeyWithSalesforce:
                guard var pending = savedKeyAndRegistrationData.pending else {
                    throw InternalAppAttestationRecoveryError
                        .noSavedAttemptToRegisterAppAttestKeyWithSalesforce
                }
                guard pending.phase == .appleAttestationServerUnavailable,
                    (savedKeyAndRegistrationData.registered == nil
                    || savedKeyAndRegistrationData.registered == pending.retiredAppAttestKeyDetails)
                else {
                    throw unsupportedSavedKeyActionError(pending)
                }
                try versionSavedKeyAttemptForRequestValidity(
                    &pending,
                    credentialIdentifiersAndValidity: credentialIdentifiersAndValidity
                )
                _ = try await finishRegisteringAppAttestKeyWithSalesforce(
                    pending,
                    isOriginalRequestValid: isOriginalRequestValid,
                    requestValidity: credentialIdentifiersAndValidity.requestValidity
                )
                return .appAttestKeyRegisteredWithSalesforce
            case .finishSavingSalesforceAppAttestKeyAcceptance:
                guard var pending = savedKeyAndRegistrationData.pending else {
                    if let registered = savedKeyAndRegistrationData.registered,
                        registered.unusable != true,
                        registered.registrationOperation != nil,
                        registered.registrationRequestIdentifiers == requestIdentifiers
                    {
                        return .salesforceAppAttestKeyAcceptanceAlreadySaved
                    }
                    throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                        .savedSalesforceAppAttestKeyAcceptanceMissing
                    )
                }
                guard pending.requestIdentifiers == requestIdentifiers,
                    pending.phase == .salesforceAppAttestKeyAcceptanceSaved
                else {
                    throw unsupportedSavedKeyActionError(pending)
                }
                let already = savedKeyAndRegistrationData.registered.map {
                    acceptedAppAttestKeyMatchesSavedAttempt($0, matches: pending)
                } == true
                try versionSavedKeyAttemptForRequestValidity(
                    &pending,
                    credentialIdentifiersAndValidity: credentialIdentifiersAndValidity
                )
                _ = try await finishRegisteringAppAttestKeyWithSalesforce(
                    pending,
                    isOriginalRequestValid: isOriginalRequestValid,
                    requestValidity: credentialIdentifiersAndValidity.requestValidity
                )
                return already
                    ? .salesforceAppAttestKeyAcceptanceAlreadySaved
                    : .appAttestKeyRegisteredWithSalesforce
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error
            as InternalAppAttestationRecoveryError
        { throw error } catch let error as DCError {
            throw InternalAppAttestationRecoveryError.appleAppAttestOrUnderlyingOperationFailed(
                code: error.code.rawValue
            )
        } catch let error as AppAttestation.InternalAppAttestationError {
            switch error {
            case .originalRequestInvalidatedOrSavedAppAttestDataChanged,
                .savedAppAttestDataDoesNotMatchRequest:
                throw InternalAppAttestationRecoveryError
                    .originalRequestInvalidatedOrSavedAppAttestDataChanged
            case .anotherAppAttestationCallInProgress:
                throw InternalAppAttestationRecoveryError.anotherAppAttestationCallInProgress
            case .keychainAccessOrVerificationFailed:
                throw InternalAppAttestationRecoveryError.keychainSavedDataVerificationFailed(
                    .verifyAcceptedAppAttestKeyIdentifierWrite
                )
            case .appAttestKeyRegistrationWithSalesforceCannotContinue:
                throw InternalAppAttestationRecoveryError
                    .appAttestKeyRegistrationWithSalesforceOutcomeUnknown
            case .salesforceChallengeUTF8EncodingFailed:
                throw InternalAppAttestationRecoveryError
                    .salesforceChallengeRequestOrValidationFailed
            }
        } catch {
            if (error as? URLError)?.code == .cancelled {
                throw error
            }
            if let pending = try? keychainServices.readPendingSalesforceKeyRegistration(),
                pending.phase == .registeringAppAttestKeyWithSalesforce
            {
                throw InternalAppAttestationRecoveryError
                    .appAttestKeyRegistrationWithSalesforceOutcomeUnknown
            }
            throw InternalAppAttestationRecoveryError.appleAppAttestOrUnderlyingOperationFailed(
                code: (error as NSError).code
            )
        }
    }


    // MARK: - Comparison and Action Helpers

    /// Returns the comparison identifier for saved Apple App Attest key and
    /// unfinished Salesforce key-registration data.
    ///
    /// - Parameter savedKeyAndRegistrationData: Previously read details of the
    /// Apple App Attest key Salesforce accepted, together with any unfinished
    /// attempt to register a key with Salesforce.
    ///
    /// - Returns: The in-process comparison identifier for the inspected saved
    /// data. Repeated inspection returns the same identifier until the saved
    /// data changes or the comparison is invalidated.
    ///
    /// This is intended for testing purposes only.
    private func revision(
        for savedKeyAndRegistrationData: SavedAppAttestationData
    ) -> UUID {
        if let savedDataComparison,
            savedDataComparison.savedKeyAndRegistrationData == savedKeyAndRegistrationData
        {
            return savedDataComparison.identifier
        }

        let comparison = SavedAppAttestationDataComparison(
            savedKeyAndRegistrationData: savedKeyAndRegistrationData
        )
        savedDataComparison = comparison
        return comparison.identifier
    }

    /// Returns the saved App Attestation actions available for the supplied
    /// request and saved data.
    ///
    /// - Parameter savedKeyAndRegistrationData: Previously read details of the
    /// Apple App Attest key Salesforce accepted, together with any unfinished
    /// attempt to register a key with Salesforce.
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    ///
    /// - Returns: The supported saved App Attestation actions, or an empty set
    /// when the supplied saved data permits none.
    ///
    /// This is intended for testing purposes only.
    private func availableActions(
        _ savedKeyAndRegistrationData: SavedAppAttestationData,
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers
    )
        -> Set<SavedAppAttestationAction>
    {
        var operations: Set<SavedAppAttestationAction> = []
        if let registered = savedKeyAndRegistrationData.registered,
            registered.unusable != true
        {
            operations.insert(.generateSalesforceAttestationParameter)
        }
        if let pending = savedKeyAndRegistrationData.pending {
            if pending.phase == .appleAttestationServerUnavailable,
                (savedKeyAndRegistrationData.registered == nil
                    || savedKeyAndRegistrationData.registered == pending.retiredAppAttestKeyDetails)
            {
                operations.insert(.retryAppleAttestationAndRegisterKeyWithSalesforce)
            }
            if pending.requestIdentifiers == requestIdentifiers,
                pending.phase == .salesforceAppAttestKeyAcceptanceSaved
            {
                operations.insert(.finishSavingSalesforceAppAttestKeyAcceptance)
            }
        } else if let registered = savedKeyAndRegistrationData.registered,
            registered.unusable != true,
            registered.registrationOperation != nil,
            registered.registrationRequestIdentifiers == requestIdentifiers
        {
            operations.insert(.finishSavingSalesforceAppAttestKeyAcceptance)
        }
        return operations
    }

    /// Updates the revision of a saved attempt to register an Apple App Attest
    /// key with Salesforce for the original SDK request.
    ///
    /// - Parameter pending: Saved attempt to register an Apple App Attest key
    /// with Salesforce; its change number may be updated for this request-
    /// validity check.
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// This is intended for testing purposes only.
    private func versionSavedKeyAttemptForRequestValidity(
        _ pending: inout AppAttestation.PendingAppleAppAttestKeyRegistration,
        credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    ) throws {
        if lastSavedAttemptValidity?.operation != pending.attemptId
            || lastSavedAttemptValidity?.validityIdentifier
                != credentialIdentifiersAndValidity.requestValidity.validityIdentifier
        {
            try credentialIdentifiersAndValidity.requestValidity.whileRequestIsValid {
                try Task.checkCancellation()
                try validateUnchangedSavedKeyRegistration(pending)
                try pending.advance(to: pending.phase)
                try savePendingSalesforceKeyRegistration(pending)
                lastSavedAttemptValidity = (
                    pending.attemptId,
                    credentialIdentifiersAndValidity.requestValidity.validityIdentifier
                )
            }
        }
    }

    /// Returns the failure describing why a saved attempt to register an Apple
    /// App Attest key with Salesforce cannot be completed.
    ///
    /// - Parameter pending: Previously read attempt to register an Apple App
    /// Attest key with Salesforce; it must still match the saved Keychain
    /// data.
    ///
    /// - Returns: The internal failure describing an unknown Apple or
    /// Salesforce outcome, or missing Salesforce acceptance, that prevents the
    /// requested saved step.
    ///
    /// This is intended for testing purposes only.
    private func unsupportedSavedKeyActionError(
        _ pending: AppAttestation.PendingAppleAppAttestKeyRegistration
    )
        -> InternalAppAttestationRecoveryError
    {
        if pending.phase == .registeringAppAttestKeyWithSalesforce {
            return .appAttestKeyRegistrationWithSalesforceOutcomeUnknown
        }
        if pending.phase == .requestingAppleAttestationObject {
            return .unsupportedAppAttestationRecovery(
                .appleAttestationOrSalesforceKeyAcceptanceOutcomeUnknown
            )
        }
        return .unsupportedAppAttestationRecovery(.savedSalesforceAppAttestKeyAcceptanceMissing)
    }

    /// Invalidates the in-process comparison identifier for saved Apple App
    /// Attest key and unfinished Salesforce key-registration data. Intended
    /// for use by AppAttestationCoordinator only. This is intended for testing
    /// purposes only.
    func invalidateSavedDataComparisons() {
        savedDataComparison = nil
    }
}
#endif
