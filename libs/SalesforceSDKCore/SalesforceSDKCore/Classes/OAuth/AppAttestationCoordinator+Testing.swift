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

extension AppAttestationCoordinator: SavedAppAttestationActionHandling {

    // MARK: - Saved-Data Inspection

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read supported saved App Attest steps
     without calling either service
     After checking the original account/attempt, enablement and Apple device
     support, we read the accepted App Attest key and unfinished attempt to
     register it with Salesforce. The result lists supported internal steps
     with comparison values; no Apple or Salesforce request is sent. This is
     intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns supported saved App Attestation actions and comparison values
    /// for the supplied SDK request without changing Keychain data or
    /// contacting Apple or Salesforce.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// - Returns: The supported saved App Attestation actions and their in-
    /// process saved-data comparison identifiers. The action set is empty when
    /// no supported action is available.
    ///
    /// This is intended for testing purposes only.
    func inspectSavedAppAttestationData(
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    ) async throws
        -> AppAttestation.AvailableSavedAppAttestationActions
    {
        try AppAttestation.validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)
        guard !appAttestationCallInProgress else {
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Run one internal saved step only if the
     inspected data still matches
     The saved App Attest key identifier and unfinished Salesforce registration
     attempt must still match the earlier comparison before this call marks the
     App Attestation Coordinator busy. It uses the normal functions to make
     Apple assertions or register App Attest keys with Salesforce. Apps do not
     select these internal steps. This is intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Performs the specified saved App Attestation action if the original SDK
    /// request and saved-data comparison values remain valid.
    ///
    /// - Parameter operation: Supported saved App Attestation action to
    /// perform.
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    /// - Parameter expectedSavedDataVersion: Comparison identifiers from the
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
        expectedSavedDataVersion: AppAttestation.SavedAppAttestationDataVersion
    ) async throws
        -> SavedAppAttestationActionResult
    {
        try AppAttestation.validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)
        guard !appAttestationCallInProgress else {
            throw InternalAppAttestationRecoveryError.anotherAppAttestationCallInProgress
        }
        try validateAppAttestationEnabledAndDeviceSupport()
        let requestIdentifiers = try salesforceRequestIdentifiers(credentialIdentifiersAndValidity)
        let savedKeyAndRegistrationData = try savedAppAttestationData(for: requestIdentifiers)
        guard revision(for: savedKeyAndRegistrationData) == expectedSavedDataVersion else {
            throw InternalAppAttestationRecoveryError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }
        appAttestationCallInProgress = true
        defer { appAttestationCallInProgress = false }
        let readSDKDeviceIdentifier = sdkServices.sdkDeviceIdentifier
        let isOriginalRequestValid: @MainActor () -> Bool = {
            credentialIdentifiersAndValidity.requestValidity.isOriginalRequestValid
                && readSDKDeviceIdentifier() == requestIdentifiers.attestationId
        }
        do {
            /*
             TEMPORARY REVIEW WALKTHROUGH: Keep Apple assertions, repeated
             attestKey calls and local saving distinct
             A fresh Apple assertion requires an App Attest key accepted by
             Salesforce. Repeating attestKey requires saved awaitingApple.
             Local completion requires confirmed Salesforce acceptance of that
             key. None of these paths repeats a Salesforce request whose result
             is unknown.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            switch operation {
            case .generateSalesforceAttestationParameter:
                guard let registered = savedKeyAndRegistrationData.registered else {
                    throw InternalAppAttestationRecoveryError
                        .noSavedAppAttestKeyIdentifierForAssertion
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
                    savedKeyAndRegistrationData.registered == nil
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
                let already = savedKeyAndRegistrationData.registered != nil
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
        /*
         TEMPORARY REVIEW WALKTHROUGH: Keep the specific reason an internal App
         Attest step failed
         The internal helper preserves native cancellation and distinguishes
         changed requests, Keychain failures and Apple errors. An unknown
         result from registering the App Attest key with Salesforce stays
         unknown; these details are not extra public error categories.
         END TEMPORARY REVIEW WALKTHROUGH
         */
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
                throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Change comparison values after the saved
     Apple-key data changes
     Changing the saved identifier of an App Attest key Salesforce accepted or
     its unfinished Salesforce registration attempt generates new comparison
     UUIDs in the App Attestation Coordinator. An internal call cannot execute
     using comparison values from before that change. This is intended for
     testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns comparison values for saved App Attest key and Salesforce key-
    /// registration data.
    ///
    /// - Parameter savedKeyAndRegistrationData: Previously read details of the
    /// Apple App Attest key Salesforce accepted, together with any unfinished
    /// attempt to register a key with Salesforce.
    ///
    /// - Returns: In-process comparison identifiers for the inspected App
    /// Attest key and saved attempt to register a key with Salesforce.
    /// Pending-attempt values are `nil` when no attempt exists.
    ///
    /// This is intended for testing purposes only.
    private func revision(
        for savedKeyAndRegistrationData: SavedAppAttestationData
    ) -> AppAttestation.SavedAppAttestationDataVersion {
        if previouslyInspectedAppAttestationData != savedKeyAndRegistrationData {
            acceptedKeyDataVersion = UUID()
            pendingKeyRegistrationDataVersion = UUID()
            previouslyInspectedAppAttestationData = savedKeyAndRegistrationData
        }
        return .init(
            acceptedKeyDataVersion: acceptedKeyDataVersion,
            pendingKeyRegistrationAttemptIdentifier: savedKeyAndRegistrationData.pending?.attemptId,
            pendingKeyRegistrationDataVersion: savedKeyAndRegistrationData.pending == nil
                ? nil : pendingKeyRegistrationDataVersion
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Choose internal steps from confirmed Apple
     and Salesforce results
     A key accepted by Salesforce permits a fresh Apple assertion.
     awaitingApple permits another attestKey with the saved inputs. Confirmed
     Salesforce acceptance permits matching local completion. Missing or
     unknown results do not allow a repair step. This is intended for testing
     purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
        if savedKeyAndRegistrationData.registered != nil {
            operations.insert(.generateSalesforceAttestationParameter)
        }
        if let pending = savedKeyAndRegistrationData.pending {
            if pending.phase == .appleAttestationServerUnavailable,
                savedKeyAndRegistrationData.registered == nil
            {
                operations.insert(.retryAppleAttestationAndRegisterKeyWithSalesforce)
            }
            if pending.requestIdentifiers == requestIdentifiers,
                pending.phase == .salesforceAppAttestKeyAcceptanceSaved
            {
                operations.insert(.finishSavingSalesforceAppAttestKeyAcceptance)
            }
        } else if let registered = savedKeyAndRegistrationData.registered,
            registered.registrationOperation != nil,
            registered.registrationRequestIdentifiers == requestIdentifiers
        {
            operations.insert(.finishSavingSalesforceAppAttestKeyAcceptance)
        }
        return operations
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Version the saved Salesforce key attempt for
     this valid account/request
     The internal helper checks the unchanged pending attempt and the original
     account/attempt's AppAttestationRequestValidity before increasing its
     revision. A new AppAttestationRequestValidity gets a fresh revision check;
     it cannot take over another account's unfinished Salesforce request. This
     is intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Stop when Apple or Salesforce has no
     confirmed saved result
     A started Apple attestKey call or Salesforce request to register the App
     Attest key cannot safely be repeated when its outcome was not saved. Other
     unsupported steps fail too; Mobile SDK does not invent Salesforce
     confirmation.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Discard earlier comparisons after a Keychain
     write
     Writing saved App Attest key identifiers or progress for registering those
     keys with Salesforce changes the App Attestation Coordinator's comparison
     UUIDs. The next inspection must read fresh saved data. These UUIDs detect
     changes within that coordinator; they do not make Keychain writes atomic
     across processes. This is intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Invalidates comparison values for saved App Attest key and Salesforce
    /// key-registration data. Intended for use by AppAttestationCoordinator
    /// only. This is intended for testing purposes only.
    func invalidateSavedDataComparisons() {
        acceptedKeyDataVersion = UUID()
        pendingKeyRegistrationDataVersion = UUID()
        previouslyInspectedAppAttestationData = nil
    }
}
