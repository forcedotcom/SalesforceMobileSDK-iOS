//
//  AppAttestationCoordinator+KeyRegistration.swift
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

extension AppAttestationCoordinator {

    // MARK: - Accepted App Attest Key Selection

    /*
     TEMPORARY REVIEW WALKTHROUGH: Use an accepted App Attest key or continue
     its Salesforce request
     The optional attestationIfEnabled path and
     registerAppAttestKeyWithSalesforce share this code for registering an
     Apple App Attest key with Salesforce. Damaged, conflicting or uncertain
     saved progress stops the call rather than permitting another key to be
     generated.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the identifier of an App Attest key accepted by Salesforce,
    /// registering a key or completing compatible saved registration progress
    /// when necessary.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    ///
    /// - Returns: The identifier of an Apple App Attest key accepted by
    /// Salesforce for this Mobile SDK device.
    ///
    /// Intended for use by AppAttestationCoordinator only. Passing nil for
    /// requestValidity is intended for testing purposes only.
    func keyId(
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        isOriginalRequestValid: @MainActor () -> Bool,
        requestValidity: AppAttestation.AppAttestationRequestValidity?
    ) async throws -> String {
        // Read the unfinished attempt before considering an accepted key.
        let retained = try keychainServices.readPendingSalesforceKeyRegistration()
        if let unverifiedKeyRegistrationAttemptIdentifier,
            (retained == nil
                || retained?.attemptId == unverifiedKeyRegistrationAttemptIdentifier),
            retained?.phase != .salesforceAppAttestKeyAcceptanceSaved
        {
            throw AppAttestation.InternalAppAttestationError
                .appAttestKeyRegistrationWithSalesforceCannotContinue
        }
        /*
         TEMPORARY REVIEW WALKTHROUGH: Check saved data for registering an App
         Attest key with Salesforce
         The saved attempt must have a supported format and the same SDK device
         identifier. Continuing also requires the same Salesforce
         authentication host, Salesforce OAuth app client ID and optional
         identifier for the Mobile SDK credential set.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if let retained {
            guard retained.hasValidShape else {
                throw AppAttestation.InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }
            guard retained.requestIdentifiers.attestationId == requestIdentifiers.attestationId
            else {
                throw AppAttestation.InternalAppAttestationError
                    .savedAppAttestDataDoesNotMatchRequest
            }
            if retained.requestIdentifiers == requestIdentifiers {
                activeKeyRegistrationAttemptIdentifier = retained.attemptId
            }
        }

        // Reuse an accepted key without removing another account's unfinished
        // attempt.
        /*
         TEMPORARY REVIEW WALKTHROUGH: Use the accepted Apple key without
         deleting another account's work
         The App Attest key accepted by Salesforce is shared by this app on
         this device. Another account may use that compatible key, but only the
         account/request named in the saved confirmed attempt may remove its
         unfinished local cleanup data.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if let key = try whileRequestIsValid(
            requestValidity,
            {
                if let item = try keychainServices.readSalesforceAcceptedAppAttestKey?(),
                    item.unusable == true
                {
                    throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                        .appleAppAttestKeyIsUnusable
                    )
                }
                return try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier(
                    requestIdentifiers.attestationId
                )
            }
        ) {
            if let pending = retained {
                guard pending.phase == .salesforceAppAttestKeyAcceptanceSaved,
                    pending.keyId == key
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
                try whileRequestIsValid(requestValidity) {
                    if let read = keychainServices.readSalesforceAcceptedAppAttestKey {
                        guard let item = try read(),
                            acceptedAppAttestKeyMatchesSavedAttempt(item, matches: pending)
                        else {
                            throw AppAttestation.InternalAppAttestationError
                                .savedAppAttestDataDoesNotMatchRequest
                        }
                    }
                    // The Apple key is shared by this app/device. Only the
                    // matching account may remove its saved Salesforce
                    // acceptance.
                    if pending.requestIdentifiers == requestIdentifiers {
                        try validateUnchangedSavedKeyRegistration(pending)
                        try savePendingSalesforceKeyRegistration(nil)
                    }
                }
            }
            return key
        }

        // Continue matching saved work, or save key-generation progress before
        // calling Apple.
        var pending: AppAttestation.PendingAppleAppAttestKeyRegistration
        /*
         TEMPORARY REVIEW WALKTHROUGH: Match this Salesforce host, OAuth app
         and SDK credential set before continuing
         Without an App Attest key already accepted by Salesforce, all saved
         identifiers must match: SDK device, Salesforce authentication host,
         Salesforce OAuth app client ID and optional Mobile SDK identifier for
         these credentials. Another account cannot take over this unfinished
         attempt.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if let restored = retained {
            guard restored.requestIdentifiers == requestIdentifiers else {
                throw AppAttestation.InternalAppAttestationError
                    .savedAppAttestDataDoesNotMatchRequest
            }
            pending = restored
        } else {
            /*
             TEMPORARY REVIEW WALKTHROUGH: Save that Apple key generation is
             about to start
             Before calling Apple generateKey, Mobile SDK saves generatingKey.
             If no confirmed result is saved, a later call cannot know which
             key Apple created and must not request another. No made-up key
             identifier or challenge hash is stored.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            pending = AppAttestation.PendingAppleAppAttestKeyRegistration(
                requestIdentifiers: requestIdentifiers,
                attemptId: UUID(),
                keyId: nil,
                clientDataHash: nil,
                phase: .generatingAppleAppAttestKey
            )
            activeKeyRegistrationAttemptIdentifier = pending.attemptId
            try whileRequestIsValid(requestValidity) {
                try savePendingSalesforceKeyRegistration(pending)
            }
            failedRequestStep = .generatingAppleAppAttestKey
            let key = try await appleAppAttestServices.generateAppleAppAttestKey()
            try validateUnchangedSavedKeyRegistration(pending)
            guard !key.isEmpty else {
                throw AppAttestation.InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }
            /*
             TEMPORARY REVIEW WALKTHROUGH: Save the returned App Attest key
             identifier before a Salesforce challenge
             Once Apple returns its key identifier, Mobile SDK saves it to the
             unchanged original attempt before checking cancellation or
             requesting the first Salesforce challenge. A later eligible call
             can use that same identifier if challenge retrieval fails.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            pending.keyId = key
            try pending.advance(to: .appleAppAttestKeyIdentifierSaved)
            // Save the returned Apple key identifier before request validation
            // or the Salesforce challenge can fail. Keep it with its original
            // attempt.
            try savePendingSalesforceKeyRegistration(pending)
        }

        // Save the Salesforce challenge hash before requesting the Apple
        // attestation object.
        /*
         TEMPORARY REVIEW WALKTHROUGH: Keep the Apple key when the first
         Salesforce challenge fails
         The returned App Attest key is already saved. A successful Salesforce
         challenge is hashed into clientDataHash for Apple attestKey; a failed
         challenge leaves the same key available without generating a
         replacement.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if pending.phase == .appleAppAttestKeyIdentifierSaved {
            try await validateOriginalAppAttestationRequest(
                pending,
                isOriginalRequestValid: isOriginalRequestValid
            )
            failedRequestStep = .requestingSalesforceChallenge
            let challenge = try await apiServices.requestSalesforceChallenge(requestIdentifiers)
            try await validateOriginalAppAttestationRequest(
                pending,
                isOriginalRequestValid: isOriginalRequestValid
            )
            guard !challenge.isEmpty else {
                throw InternalAppAttestationRecoveryError
                    .salesforceChallengeRequestOrValidationFailed
            }
            pending.clientDataHash = try Self.sha256(of: challenge)
            try pending.advance(to: .appleAppAttestKeyAndSalesforceChallengeHashSaved)
            try whileRequestIsValid(requestValidity) {
                try savePendingSalesforceKeyRegistration(pending)
            }
        }

        // Finish only the supported saved steps for this same App Attest key.
        return try await finishRegisteringAppAttestKeyWithSalesforce(
            pending,
            isOriginalRequestValid: isOriginalRequestValid,
            requestValidity: requestValidity
        )
    }


    // MARK: - Apple App Attest Key Registration with Salesforce

    /*
     TEMPORARY REVIEW WALKTHROUGH: Continue the saved steps for registering the
     App Attest key with Salesforce
     This method obtains Apple's attestation object for the retained key, sends
     it to Salesforce, or finishes saving Salesforce's confirmed acceptance
     locally. registerAppAttestKeyWithSalesforce chooses the supported next
     step; the app does not choose an internal step.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Completes a supported saved attempt to register an Apple App Attest key
    /// with Salesforce and returns its accepted key identifier.
    ///
    /// - Parameter original: Saved attempt to register an Apple App Attest key
    /// with Salesforce to continue without replacing its key or request
    /// identifiers.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    ///
    /// - Returns: The Apple App Attest key identifier after Salesforce
    /// acceptance is confirmed and its matching local saved data is complete.
    ///
    /// Intended for use by AppAttestationCoordinator only. Passing nil for
    /// requestValidity is intended for testing purposes only.
    func finishRegisteringAppAttestKeyWithSalesforce(
        _ original: AppAttestation.PendingAppleAppAttestKeyRegistration,
        isOriginalRequestValid: @MainActor () -> Bool,
        requestValidity: AppAttestation.AppAttestationRequestValidity?
    ) async throws -> String {
        var pending = original
        let requestIdentifiers = pending.requestIdentifiers
        guard let key = pending.keyId, let hash = pending.clientDataHash else {
            throw AppAttestation.InternalAppAttestationError
                .appAttestKeyRegistrationWithSalesforceCannotContinue
        }

        // Obtain the Apple attestation object only from a supported saved
        // step.
        switch pending.phase {
        /*
         TEMPORARY REVIEW WALKTHROUGH: Save that Apple attestKey is starting
         We save attesting before asking Apple to attest the saved App Attest
         key with the exact saved challenge hash. If the process stops without
         saving the result, a later call must keep that outcome unknown rather
         than repeat attestKey.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        case .appleAppAttestKeyAndSalesforceChallengeHashSaved,
            .appleAttestationServerUnavailable:
            try await validateOriginalAppAttestationRequest(
                pending,
                isOriginalRequestValid: isOriginalRequestValid
            )
            try pending.advance(to: .requestingAppleAttestationObject)
            try whileRequestIsValid(requestValidity) {
                try savePendingSalesforceKeyRegistration(pending)
            }
            let attestation: Data
            do {
                failedRequestStep = .requestingAppleAttestationObject
                savedAppAttestationRequestStarted = pending
                attestation = try await appleAppAttestServices.requestAppleAttestationObject(key, hash)
            } catch {
                try AppAttestation.preserveCancellation(error)
                // Only Apple's documented retryable outcome permits another
                // attestKey call with these exact inputs. Unknown outcomes
                // remain interrupted, including process termination.
                /*
                 TEMPORARY REVIEW WALKTHROUGH: Retain the exact inputs after
                 Apple serverUnavailable
                 Apple serverUnavailable permits a later attestKey call with
                 the same App Attest key identifier and clientDataHash. We save
                 and read back awaitingApple even if cancellation or account
                 changes prevent the original call from continuing.
                 END TEMPORARY REVIEW WALKTHROUGH
                 */
                if let dcError = error as? DCError, dcError.code == .serverUnavailable {
                    appleAttestationServerUnavailableConfirmed = true
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appleAttestationServerUnavailable)
                    try savePendingSalesforceKeyRegistration(pending)
                    savedAppAttestationRequestStarted = nil
                /*
                 TEMPORARY REVIEW WALKTHROUGH: Save Apple's rejection of this
                 pending App Attest key
                 Apple invalidKey changes this unchanged attempt to unusable.
                 Its saved key and request details remain, so neither this call
                 nor a later call treats the failure as permission to generate
                 another key.
                 END TEMPORARY REVIEW WALKTHROUGH
                 */
                } else if let dcError = error as? DCError, dcError.code == .invalidKey {
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appleAppAttestKeyRejected)
                    try savePendingSalesforceKeyRegistration(pending)
                    savedAppAttestationRequestStarted = nil
                }
                try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
                throw error
            }
            // Save the known Apple result with its original pending attempt,
            // even if cancellation stops further work. Never overwrite a
            // replacement.
            try validateUnchangedSavedKeyRegistration(pending)
            guard !attestation.isEmpty else {
                throw InternalAppAttestationRecoveryError
                    .appleResultOrSavedAppAttestDataInvalidForRequest
            }
            /*
             TEMPORARY REVIEW WALKTHROUGH: Save Apple's attestation object only
             to its original attempt
             The returned Apple attestation object is saved only if the
             original attempt to register the App Attest key with Salesforce
             has not changed. A cancelled or replaced call may preserve that
             result but cannot send a stale Salesforce request.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            pending.attestation = attestation
            try pending.advance(to: .appleAttestationObjectSaved)
            try savePendingSalesforceKeyRegistration(pending)
            savedAppAttestationRequestStarted = nil
        case .appleAttestationObjectSaved, .salesforceAppAttestKeyAcceptanceSaved:
            break
        /*
         TEMPORARY REVIEW WALKTHROUGH: Stop when an Apple or Salesforce outcome
         is not safe to repeat
         A request with no saved result, an Apple key known to be unusable, or
         a rejected attempt to register an App Attest key with Salesforce
         cannot be restarted here. These cases never fall through to generating
         a new App Attest key.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        case .requestingAppleAttestationObject, .registeringAppAttestKeyWithSalesforce,
            .generatingAppleAppAttestKey, .appleAppAttestKeyIdentifierSaved,
            .appleAppAttestKeyRejected, .appAttestKeyRequestToSalesforceInvalid:
            throw AppAttestation.InternalAppAttestationError
                .appAttestKeyRegistrationWithSalesforceCannotContinue
        }

        // Register the saved Apple App Attest key and attestation object with
        // Salesforce.
        /*
         TEMPORARY REVIEW WALKTHROUGH: Send Apple's attestation object to
         Salesforce for this key
         We require the saved Apple attestation object and a still-valid
         account/request, then save registering before calling Salesforce. This
         request registers the App Attest key with Salesforce; it does not
         exchange OAuth tokens.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if pending.phase == .appleAttestationObjectSaved {
            guard let attestation = pending.attestation else {
                throw AppAttestation.InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }
            try await validateOriginalAppAttestationRequest(
                pending,
                isOriginalRequestValid: isOriginalRequestValid
            )
            try pending.advance(to: .registeringAppAttestKeyWithSalesforce)
            try whileRequestIsValid(requestValidity) {
                try savePendingSalesforceKeyRegistration(pending)
            }
            failedRequestStep = .requestingSalesforceAppAttestKeyAcceptance
            savedAppAttestationRequestStarted = pending
            do {
                try await apiServices.registerAppAttestKeyWithSalesforce(
                    requestIdentifiers,
                    key,
                    attestation.base64EncodedString()
                )
            } catch {
                try AppAttestation.preserveCancellation(error)
                /*
                 TEMPORARY REVIEW WALKTHROUGH: Distinguish an invalid local
                 request from an unknown Salesforce result
                 A locally invalid request to register the App Attest key with
                 Salesforce is saved as rejected. Other failures leave the
                 Salesforce outcome unknown unless success was confirmed. An
                 HTTP error alone does not prove that Salesforce request or an
                 OAuth token request is safe to repeat.
                 END TEMPORARY REVIEW WALKTHROUGH
                 */
                if case .invalidRequest = error as? RestClientError {
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appAttestKeyRequestToSalesforceInvalid)
                    try savePendingSalesforceKeyRegistration(pending)
                    savedAppAttestationRequestStarted = nil
                }
                // An HTTP rejection does not establish that repeating this
                // request to register the App Attest key with Salesforce, or
                // an OAuth token request, is safe. Keep unknown outcomes.
                throw error
            }
            try validateUnchangedSavedKeyRegistration(pending)
            /*
             TEMPORARY REVIEW WALKTHROUGH: Save that Salesforce accepted the
             App Attest key
             After Salesforce confirms it accepted the App Attest key, Mobile
             SDK saves serverRegistered before saving the accepted key
             identifier locally. Apple's now-unused attestation object is
             removed from the pending data. A later call can finish local
             storage without sending the request again.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            try pending.advance(to: .salesforceAppAttestKeyAcceptanceSaved)
            // Salesforce accepted the App Attest key; its saved Apple
            // attestation object is no longer needed.
            pending.attestation = nil
            try savePendingSalesforceKeyRegistration(pending)
            savedAppAttestationRequestStarted = nil
        }

        try await validateOriginalAppAttestationRequest(
            pending,
            isOriginalRequestValid: isOriginalRequestValid
        )

        // Save and verify Salesforce acceptance locally, then remove matching
        // pending data.
        return try whileRequestIsValid(requestValidity) {
            try Task.checkCancellation()
            try validateUnchangedSavedKeyRegistration(pending)
            if let read = keychainServices.readSalesforceAcceptedAppAttestKey {
                if let existing = try read(),
                    !acceptedAppAttestKeyMatchesSavedAttempt(existing, matches: pending)
                {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
            } else if let existing = try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier(
                requestIdentifiers.attestationId
            ),
                existing != key
            {
                throw AppAttestation.InternalAppAttestationError
                    .savedAppAttestDataDoesNotMatchRequest
            }
            /*
             TEMPORARY REVIEW WALKTHROUGH: Read back the accepted App Attest
             key identifier before deleting attempt data
             We save the App Attest key identifier with the device identifier
             and details of the attempt Salesforce accepted, then read it back.
             Only matching unfinished attempt data is removed. A failed write,
             readback or removal cannot silently count as full local
             completion.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            let item = AppAttestation.AttestationKeychainItem(
                attestationId: requestIdentifiers.attestationId,
                keyId: key,
                registrationOperation: pending.attemptId,
                registrationRequestIdentifiers: requestIdentifiers
            )
            try saveAcceptedAppAttestKeyIdentifier(item)
            if let read = keychainServices.readSalesforceAcceptedAppAttestKey {
                guard try read() == item else {
                    throw AppAttestation.InternalAppAttestationError
                        .keychainAccessOrVerificationFailed
                }
            } else {
                guard
                    try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier(
                        requestIdentifiers.attestationId
                    ) == key
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .keychainAccessOrVerificationFailed
                }
            }
            try savePendingSalesforceKeyRegistration(nil)
            return key
        }
    }


    // MARK: - Registration Completion and Failure Helpers

    /*
     TEMPORARY REVIEW WALKTHROUGH: Try saving Salesforce's confirmed Apple-key
     acceptance once more
     Only saved, read-back confirmation that Salesforce accepted the App Attest
     key permits this extra local attempt. It may write the accepted-key data,
     read it back or remove unfinished-attempt data; it never calls Apple
     attestKey or Salesforce registerkey again.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Finishes local storage of confirmed Salesforce acceptance of an Apple
    /// App Attest key. Propagates cancellation.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    ///
    /// - Returns: `true` when confirmed Salesforce acceptance has been fully
    /// saved and matching unfinished-attempt data removed; `false` when no
    /// qualifying confirmed acceptance exists or local completion is
    /// unsuccessful.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func finishSavingSalesforceAppAttestKeyAcceptanceIfPossible(
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        requestValidity: AppAttestation.AppAttestationRequestValidity,
        isOriginalRequestValid: @MainActor () -> Bool
    ) async throws -> Bool {
        // After confirmed Salesforce acceptance, one additional local pass
        // may finish saving/verifying the accepted key and removing
        // pending data. It does not repeat Apple or Salesforce requests.
        if let savedKeyAndRegistrationData = try? savedAppAttestationData(
            for: requestIdentifiers
        ),
            let pending = savedKeyAndRegistrationData.pending,
            pending.requestIdentifiers == requestIdentifiers,
            pending.attemptId == activeKeyRegistrationAttemptIdentifier,
            pending.phase == .salesforceAppAttestKeyAcceptanceSaved
        {
            do {
                _ = try await keyId(
                    for: requestIdentifiers,
                    isOriginalRequestValid: isOriginalRequestValid,
                    requestValidity: requestValidity
                )
                try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
                return true
            } catch {
                try AppAttestation.preserveCancellation(error)
            }
        }

        return false
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Remove only this call's attempt that never
     reached Apple generateKey
     If the initial Keychain write failed before any Apple call started, this
     call may remove its own unissued generatingKey data and verify absence
     before offering retry. A restored attempt with an unknown Apple generation
     result cannot be removed this way.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// After a Keychain failure, removes this call's saved attempt to register
    /// an Apple App Attest key with Salesforce if no Apple or Salesforce
    /// request has started. Throws retry when no saved attempt or accepted key
    /// remains, failed if cleanup cannot be confirmed, or cancellation.
    ///
    /// - Parameter savedKeyAndRegistrationData: Previously read details of the
    /// Apple App Attest key Salesforce accepted, together with any unfinished
    /// attempt to register a key with Salesforce.
    /// - Parameter error: Original failure from registering the Apple App
    /// Attest key with Salesforce.
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func removeAppAttestKeyRegistrationAttemptBeforeRequestsIfNeeded(
        from savedKeyAndRegistrationData: inout SavedAppAttestationData,
        after error: Error,
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        requestValidity: AppAttestation.AppAttestationRequestValidity
    ) throws {
        if Self.isKeychainOperationFailure(error), failedRequestStep == nil {
            // This call has not started an Apple or Salesforce request.
            // Remove only its own verified initial data; never remove a
            // restored attempt whose Apple key-generation outcome is
            // unknown.
            if let pending = savedKeyAndRegistrationData.pending,
                pending.requestIdentifiers == requestIdentifiers,
                pending.attemptId == activeKeyRegistrationAttemptIdentifier,
                pending.phase == .generatingAppleAppAttestKey
            {
                do {
                    try validateUnchangedSavedKeyRegistration(pending)
                    try requestValidity.whileRequestIsValid {
                        try savePendingSalesforceKeyRegistration(nil)
                    }
                    savedKeyAndRegistrationData = try savedAppAttestationData(
                        for: requestIdentifiers
                    )
                } catch {
                    try AppAttestation.preserveCancellation(error)
                    throw AppAttestationOperationError.failed
                }
            }
            if savedKeyAndRegistrationData.pending == nil,
                savedKeyAndRegistrationData.registered == nil
            {
                throw AppAttestationOperationError.retry
            }
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Offer retry only from verified progress for
     this Salesforce key request
     The account/request identifiers and attempt UUID must still match. The
     saved step and failed call must prove registerAppAttestKeyWithSalesforce
     can run again safely. Unknown Apple key-generation, Apple attestation or
     Salesforce acceptance outcomes remain failed and are not erased.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Classifies a failure to register an Apple App Attest key with
    /// Salesforce as retry or failed, based on verified saved progress.
    ///
    /// - Parameter error: Original failure from registering the Apple App
    /// Attest key with Salesforce.
    /// - Parameter savedKeyAndRegistrationData: Previously read details of the
    /// Apple App Attest key Salesforce accepted, together with any unfinished
    /// attempt to register a key with Salesforce.
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    ///
    /// - Returns: `retry` when saved progress and the original failure
    /// establish safe repetition of registering the App Attest key with
    /// Salesforce; otherwise `failed`.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func appAttestKeyRegistrationWithSalesforceFailureCategory(
        for error: Error,
        savedKeyAndRegistrationData: SavedAppAttestationData,
        requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers
    ) -> AppAttestationOperationError {
        guard let pending = savedKeyAndRegistrationData.pending,
            pending.requestIdentifiers == requestIdentifiers,
            pending.attemptId == activeKeyRegistrationAttemptIdentifier
        else {
            return AppAttestationOperationError.failed
        }
        switch pending.phase {
        case .salesforceAppAttestKeyAcceptanceSaved:
            return AppAttestationOperationError.retry
        case .appleAppAttestKeyIdentifierSaved:
            if Self.isTemporarySalesforceChallengeFailure(error)
                || Self.isKeychainOperationFailure(error)
            {
                return AppAttestationOperationError.retry
            }
        case .appleAppAttestKeyAndSalesforceChallengeHashSaved:
            if Self.isKeychainOperationFailure(error),
                failedRequestStep != .requestingAppleAttestationObject,
                failedRequestStep != .requestingSalesforceAppAttestKeyAcceptance
            {
                return AppAttestationOperationError.retry
            }
        case .appleAttestationObjectSaved:
            if Self.isKeychainOperationFailure(error),
                failedRequestStep != .requestingSalesforceAppAttestKeyAcceptance
            {
                return AppAttestationOperationError.retry
            }
        case .appleAttestationServerUnavailable:
            if (Self.isKeychainOperationFailure(error)
                && failedRequestStep != .requestingAppleAttestationObject)
                || appleAttestationServerUnavailableConfirmed
            {
                return AppAttestationOperationError.retry
            }
        case .generatingAppleAppAttestKey, .requestingAppleAttestationObject,
            .registeringAppAttestKeyWithSalesforce, .appleAppAttestKeyRejected,
            .appAttestKeyRequestToSalesforceInvalid:
            break
        }
        return AppAttestationOperationError.failed
    }
}
