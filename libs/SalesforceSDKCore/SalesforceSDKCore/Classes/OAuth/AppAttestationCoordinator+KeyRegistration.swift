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
        var retained = try keychainServices.readPendingSalesforceKeyRegistration()
        if retained == nil, unverifiedStartedAppAttestationRequest != nil,
            let read = keychainServices.readSalesforceAcceptedAppAttestKey,
            let accepted = try read(),
            accepted.attestationId == requestIdentifiers.attestationId,
            !accepted.keyId.isEmpty, accepted.unusable != true
        {
            // Verified accepted-key storage supersedes the older in-memory
            // request. Do not recreate its pending attempt after completion.
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
            try whileRequestIsValid(requestValidity) {
                guard try read() == accepted,
                    try keychainServices.readPendingSalesforceKeyRegistration() == nil
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .originalRequestInvalidatedOrSavedAppAttestDataChanged
                }
                unverifiedStartedAppAttestationRequest = nil
            }
        }
        if retained == nil,
            let unverifiedStartedAppAttestationRequest,
            unverifiedStartedAppAttestationRequest.hasValidShape,
            unverifiedStartedAppAttestationRequest.requestIdentifiers
                .matchesAppAttestKeyRegistrationWithSalesforce(for: requestIdentifiers)
        {
            // Cleanup may have removed the pending entry before its
            // verification read failed. If this call returns to the original
            // Salesforce host and client, restore the exact started request
            // before continuing.
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
            try whileRequestIsValid(requestValidity) {
                guard try keychainServices.readPendingSalesforceKeyRegistration() == nil else {
                    throw AppAttestation.InternalAppAttestationError
                        .originalRequestInvalidatedOrSavedAppAttestDataChanged
                }
                try savePendingSalesforceKeyRegistration(unverifiedStartedAppAttestationRequest)
            }
            retained = unverifiedStartedAppAttestationRequest
        }
        if let pending = retained,
            let started = unverifiedStartedAppAttestationRequest,
            canRestoreStartedAppleRequest(pending, after: started)
        {
            // A failed result write may leave an older serverUnavailable step.
            // Preserve the newer request's unknown outcome before retiring its
            // key; never interpret the older step as a new Apple response.
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
            var unknown = started
            try unknown.advance(to: .requestingAppleAttestationObject)
            try whileRequestIsValid(requestValidity) {
                try validateUnchangedSavedKeyRegistration(pending)
                try savePendingSalesforceKeyRegistration(unknown)
            }
            retained = unknown
            unverifiedStartedAppAttestationRequest = unknown
        }
        if let unverifiedStartedAppAttestationRequest,
            (retained == nil
                || retained?.attemptId == unverifiedStartedAppAttestationRequest.attemptId)
        {
            // Storage may have recovered after failing to save a Salesforce
            // result. Revalidate the exact started request before resending;
            // changed saved data remains blocked. An unchanged unknown Apple
            // request may retire its key instead of repeating that Apple call.
            guard let retained, retained.hasValidShape else {
                throw AppAttestation.InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }
            guard canContinueAfterUnverifiedStartedRequest(retained, after: unverifiedStartedAppAttestationRequest) else {
                throw AppAttestation.InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }
            self.unverifiedStartedAppAttestationRequest = nil
        }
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
            // Keep the attempt's origin when local completion reads the same
            // saved attempt again.
            if retained.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(
                for: requestIdentifiers
            ),
                currentCallState?.keyRegistrationAttempt?.identifier != retained.attemptId
            {
                currentCallState?.keyRegistrationAttempt = .continuedFromSavedData(retained.attemptId)
            }
        }

        // Reuse an accepted key without clearing pending completion data
        // recorded for a different SDK request.
        var retiredAppAttestKeyDetails: AppAttestation.AttestationKeychainItem?
        let acceptedAppAttestKeyIdentifier: String? = try whileRequestIsValid(requestValidity) {
            if let item = try keychainServices.readSalesforceAcceptedAppAttestKey?(),
                item.unusable == true,
                item.attestationId == requestIdentifiers.attestationId
            {
                retiredAppAttestKeyDetails = item
                return nil
            }
            return try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier(
                requestIdentifiers.attestationId
            )
        }
        if let key = acceptedAppAttestKeyIdentifier {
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
                    // The Apple key is shared by this app/device. Preserve
                    // cleanup recorded for a different initiating request
                    // when the accepted key is already usable.
                    if pending.requestIdentifiers == requestIdentifiers {
                        try validateUnchangedSavedKeyRegistration(pending)
                        try savePendingSalesforceKeyRegistration(nil)
                    }
                }
            }
            return key
        }

        // Keep the saved Apple App Attest key identifier and Salesforce
        // acceptance details after Apple reports invalidKey. Compare those
        // Keychain values before saving the replacement key identifier;
        // preserve another key's Salesforce registration details.
        if let retiredAppAttestKeyDetails, let retained {
            let isCleanupForRetiredKey = retained.phase == .salesforceAppAttestKeyAcceptanceSaved
                && acceptedAppAttestKeyMatchesSavedAttempt(retiredAppAttestKeyDetails, matches: retained)
            guard retained.retiredAppAttestKeyDetails == retiredAppAttestKeyDetails || isCleanupForRetiredKey else {
                throw AppAttestation.InternalAppAttestationError
                    .savedAppAttestDataDoesNotMatchRequest
            }
        }

        // Retire unknown Apple outcomes and rejected pending keys before
        // continuing registration. Generate at most one fresh key per call.
        var pending: AppAttestation.PendingAppleAppAttestKeyRegistration
        if let restored = retained {
            let isRetiredKeyAwaitingCleanup = restored.phase == .salesforceAppAttestKeyAcceptanceSaved
                && retiredAppAttestKeyDetails.map {
                    acceptedAppAttestKeyMatchesSavedAttempt($0, matches: restored)
                } == true
            guard restored.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(
                for: requestIdentifiers
            ) || isRetiredKeyAwaitingCleanup else {
                throw AppAttestation.InternalAppAttestationError
                    .savedAppAttestDataDoesNotMatchRequest
            }
            if restored.phase == .generatingAppleAppAttestKey
                || restored.phase == .requestingAppleAttestationObject
                || restored.phase == .appleAppAttestKeyRejected
                || isRetiredKeyAwaitingCleanup
            {
                try await validateOriginalAppAttestationRequest(
                    restored,
                    isOriginalRequestValid: isOriginalRequestValid
                )
                pending = try beginAppAttestKeyRegistrationWithSalesforce(
                    replacing: restored,
                    retiring: retiredAppAttestKeyDetails ?? restored.retiredAppAttestKeyDetails,
                    for: requestIdentifiers,
                    requestValidity: requestValidity
                )
            } else {
                pending = restored
            }
        } else {
            pending = try beginAppAttestKeyRegistrationWithSalesforce(
                replacing: nil,
                retiring: retiredAppAttestKeyDetails,
                for: requestIdentifiers,
                requestValidity: requestValidity
            )
        }

        if pending.phase == .generatingAppleAppAttestKey {
            currentCallState?.requestStep = .generatingAppleAppAttestKey
            let key = try await appleAppAttestServices.generateAppleAppAttestKey()
            try validateUnchangedSavedKeyRegistration(pending)
            guard !key.isEmpty, key != pending.retiredAppAttestKeyDetails?.keyId else {
                throw AppAttestation.InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }
            pending.keyId = key
            try pending.advance(to: .appleAppAttestKeyIdentifierSaved)
            // Save the returned Apple key identifier before request validation
            // or the Salesforce challenge can fail.
            try savePendingSalesforceKeyRegistration(pending)
        }

        // Save the Salesforce challenge hash before requesting the Apple
        // attestation object.
        if pending.phase == .appleAppAttestKeyIdentifierSaved {
            try await validateOriginalAppAttestationRequest(
                pending,
                isOriginalRequestValid: isOriginalRequestValid
            )
            currentCallState?.requestStep = .requestingSalesforceChallenge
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


    /// Indicates whether saved progress preserves the exact inputs and a
    /// supported continuation for an earlier unverified Apple/Salesforce
    /// request.
    ///
    /// - Parameter retained: Current saved attempt to register an Apple App
    /// Attest key with Salesforce.
    ///
    /// - Parameter startedRequest: Earlier Apple/Salesforce request whose
    /// result has not been verified in saved data, or nil when none remains.
    ///
    /// - Returns: True when no matching unverified request remains, or the
    /// saved step permits the same resend, key retirement or confirmed
    /// outcome.
    private func canContinueAfterUnverifiedStartedRequest(
        _ retained: AppAttestation.PendingAppleAppAttestKeyRegistration,
        after startedRequest: AppAttestation.PendingAppleAppAttestKeyRegistration?
    ) -> Bool {
        guard let unverifiedStartedAppAttestationRequest = startedRequest,
            retained.attemptId == unverifiedStartedAppAttestationRequest.attemptId
        else { return true }
        let canResendUnchangedSalesforceRegistration =
            unverifiedStartedAppAttestationRequest.phase == .registeringAppAttestKeyWithSalesforce
            && [.appleAttestationObjectSaved, .registeringAppAttestKeyWithSalesforce].contains(retained.phase)
            && savedKeyRegistrationInputsMatch(retained, unverifiedStartedAppAttestationRequest)
            && retained.attestation == unverifiedStartedAppAttestationRequest.attestation

        let canRetireUnknownAppleAttestation =
            retained.phase == .requestingAppleAttestationObject
            && unverifiedStartedAppAttestationRequest.phase == .requestingAppleAttestationObject
            && savedKeyRegistrationInputsMatch(retained, unverifiedStartedAppAttestationRequest)
            && retained.attestation == nil
            && retained.revision >= unverifiedStartedAppAttestationRequest.revision

        // Match later saved outcomes to the original key and challenge.
        // Confirmed Apple unavailability preserves that key; Salesforce
        // acceptance permits completion of its local storage.
        let hasMatchingLaterSavedAppAttestationInputs =
            retained.requestIdentifiers == unverifiedStartedAppAttestationRequest.requestIdentifiers
            && retained.keyId == unverifiedStartedAppAttestationRequest.keyId
            && retained.clientDataHash == unverifiedStartedAppAttestationRequest.clientDataHash
            && retained.retiredAppAttestKeyDetails == unverifiedStartedAppAttestationRequest.retiredAppAttestKeyDetails
            && retained.revision > unverifiedStartedAppAttestationRequest.revision
        let hasMatchingSavedSalesforceAcceptance =
            retained.phase == .salesforceAppAttestKeyAcceptanceSaved
            && hasMatchingLaterSavedAppAttestationInputs
        let hasMatchingSavedAppleUnavailability =
            retained.phase == .appleAttestationServerUnavailable
            && unverifiedStartedAppAttestationRequest.phase == .requestingAppleAttestationObject
            && hasMatchingLaterSavedAppAttestationInputs
        let hasMatchingSavedAppleRejection =
            retained.phase == .appleAppAttestKeyRejected
            && unverifiedStartedAppAttestationRequest.phase == .requestingAppleAttestationObject
            && hasMatchingLaterSavedAppAttestationInputs
        let hasMatchingSavedAppleObject =
            retained.phase == .appleAttestationObjectSaved
            && unverifiedStartedAppAttestationRequest.phase == .requestingAppleAttestationObject
            && hasMatchingLaterSavedAppAttestationInputs
        return canResendUnchangedSalesforceRegistration
            || canRetireUnknownAppleAttestation
            || hasMatchingSavedAppleObject
            || canRestoreStartedAppleRequest(retained, after: unverifiedStartedAppAttestationRequest)
            || hasMatchingSavedSalesforceAcceptance
            || hasMatchingSavedAppleUnavailability
            || hasMatchingSavedAppleRejection
    }


    /// Indicates whether saved progress retains a started request's exact
    /// Apple key, Salesforce challenge hash and request/retired-key
    /// identifiers.
    ///
    /// - Parameter pending: Current saved registration attempt.
    /// - Parameter started: Previously started Apple/Salesforce request.
    ///
    /// - Returns: True when the attempt and all saved request values match.
    private func savedKeyRegistrationInputsMatch(
        _ pending: AppAttestation.PendingAppleAppAttestKeyRegistration,
        _ started: AppAttestation.PendingAppleAppAttestKeyRegistration
    ) -> Bool {
        pending.attemptId == started.attemptId
            && pending.requestIdentifiers == started.requestIdentifiers
            && pending.keyId == started.keyId
            && pending.clientDataHash == started.clientDataHash
            && pending.retiredAppAttestKeyDetails == started.retiredAppAttestKeyDetails
    }

    /// Indicates whether an older saved step can retain the known start of an
    /// Apple attestation request before the uncertain key is retired.
    ///
    /// - Parameter pending: Current saved registration attempt.
    /// - Parameter started: Previously started Apple attestation request.
    ///
    /// - Returns: True for unchanged request inputs and an earlier key/hash or
    /// serverUnavailable step whose revision can preserve the started request.
    private func canRestoreStartedAppleRequest(
        _ pending: AppAttestation.PendingAppleAppAttestKeyRegistration,
        after started: AppAttestation.PendingAppleAppAttestKeyRegistration
    ) -> Bool {
        started.phase == .requestingAppleAttestationObject
            && started.revision < Int.max
            && savedKeyRegistrationInputsMatch(pending, started)
            && pending.revision <= started.revision
            && pending.attestation == nil
            && [.appleAppAttestKeyAndSalesforceChallengeHashSaved,
                .appleAttestationServerUnavailable].contains(pending.phase)
    }


    /// Saves a fresh attempt to generate an Apple App Attest key and register
    /// it with Salesforce before calling Apple. Replaces only the expected
    /// saved attempt and retains the prior key's Salesforce acceptance
    /// details.
    ///
    /// - Parameter pendingKeyRegistrationToReplace: Saved attempt to register
    /// an Apple App Attest key with Salesforce to replace, or nil if none
    /// should exist.
    /// - Parameter retiredAppAttestKeyDetails: Saved Apple App Attest key
    /// identifier and Salesforce acceptance details marked unusable after
    /// Apple invalidKey, or nil when no Salesforce-accepted key should exist.
    /// - Parameter requestIdentifiers: Current Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and Mobile SDK
    /// credential identifier.
    /// - Parameter requestValidity: Validity check for the current SDK account
    /// or authentication attempt.
    ///
    /// - Returns: The verified fresh attempt with a new UUID and no Apple key.
    ///
    /// Passing nil for requestValidity is intended for testing purposes only.
    private func beginAppAttestKeyRegistrationWithSalesforce(
        replacing pendingKeyRegistrationToReplace: AppAttestation.PendingAppleAppAttestKeyRegistration?,
        retiring retiredAppAttestKeyDetails: AppAttestation.AttestationKeychainItem? = nil,
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        requestValidity: AppAttestation.AppAttestationRequestValidity?
    ) throws -> AppAttestation.PendingAppleAppAttestKeyRegistration {
        try whileRequestIsValid(requestValidity) {
            try Task.checkCancellation()

            // Compare the saved Apple App Attest key identifier and Salesforce
            // acceptance details before starting a replacement. Preserve
            // another key's saved Salesforce acceptance details.
            if let retiredAppAttestKeyDetails {
                guard retiredAppAttestKeyDetails.unusable == true,
                    !retiredAppAttestKeyDetails.keyId.isEmpty,
                    retiredAppAttestKeyDetails.attestationId == requestIdentifiers.attestationId
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
            }
            if let read = keychainServices.readSalesforceAcceptedAppAttestKey {
                let existing = try read()
                guard existing == nil || existing == retiredAppAttestKeyDetails else {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
            } else {
                guard retiredAppAttestKeyDetails == nil,
                    try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier(
                        requestIdentifiers.attestationId
                    ) == nil
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
            }
            if let pendingKeyRegistrationToReplace {
                try validateUnchangedSavedKeyRegistration(pendingKeyRegistrationToReplace)
            } else {
                guard try keychainServices.readPendingSalesforceKeyRegistration() == nil else {
                    throw AppAttestation.InternalAppAttestationError
                        .originalRequestInvalidatedOrSavedAppAttestDataChanged
                }
            }

            let pending = AppAttestation.PendingAppleAppAttestKeyRegistration(
                requestIdentifiers: requestIdentifiers,
                attemptId: UUID(),
                keyId: nil,
                clientDataHash: nil,
                phase: .generatingAppleAppAttestKey,
                retiredAppAttestKeyDetails: retiredAppAttestKeyDetails
            )
            currentCallState?.keyRegistrationAttempt = .createdByCurrentCall(pending.attemptId)
            try savePendingSalesforceKeyRegistration(pending)
            return pending
        }
    }


    // MARK: - Apple App Attest Key Registration with Salesforce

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
                currentCallState?.requestStep = .requestingAppleAttestationObject
                currentCallState?.savedAppAttestationRequestStarted = pending
                attestation = try await appleAppAttestServices.requestAppleAttestationObject(key, hash)
            } catch {
                try AppAttestation.preserveCancellation(error)
                // Only Apple's documented retryable outcome permits another
                // attestKey call with these exact inputs. Unknown outcomes
                // remain interrupted, including process termination.
                if let dcError = error as? DCError, dcError.code == .serverUnavailable {
                    currentCallState?.appleAttestationServerUnavailableConfirmed = true
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appleAttestationServerUnavailable)
                    try savePendingSalesforceKeyRegistration(pending)
                    currentCallState?.savedAppAttestationRequestStarted = nil
                } else if let dcError = error as? DCError, dcError.code == .invalidKey {
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appleAppAttestKeyRejected)
                    try savePendingSalesforceKeyRegistration(pending)
                    currentCallState?.savedAppAttestationRequestStarted = nil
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
            pending.attestation = attestation
            try pending.advance(to: .appleAttestationObjectSaved)
            try savePendingSalesforceKeyRegistration(pending)
            currentCallState?.savedAppAttestationRequestStarted = nil
        case .appleAttestationObjectSaved, .registeringAppAttestKeyWithSalesforce,
            .salesforceAppAttestKeyAcceptanceSaved:
            break
        case .requestingAppleAttestationObject, .generatingAppleAppAttestKey,
            .appleAppAttestKeyIdentifierSaved,
            .appleAppAttestKeyRejected, .appAttestKeyRequestToSalesforceInvalid:
            throw AppAttestation.InternalAppAttestationError
                .appAttestKeyRegistrationWithSalesforceCannotContinue
        }

        // Send the saved request identifiers, Apple App Attest key identifier
        // and base64 Apple attestation object, including after a lost
        // Salesforce response. Optimistically assume Salesforce accepts these
        // same values again; do not obtain another Apple attestation object.
        if pending.phase == .appleAttestationObjectSaved
            || pending.phase == .registeringAppAttestKeyWithSalesforce
        {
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
            currentCallState?.requestStep = .requestingSalesforceAppAttestKeyAcceptance
            currentCallState?.savedAppAttestationRequestStarted = pending
            do {
                try await apiServices.registerAppAttestKeyWithSalesforce(
                    requestIdentifiers,
                    key,
                    attestation.base64EncodedString()
                )
            } catch {
                try AppAttestation.preserveCancellation(error)
                if case .invalidRequest = error as? RestClientError {
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appAttestKeyRequestToSalesforceInvalid)
                    try savePendingSalesforceKeyRegistration(pending)
                    currentCallState?.savedAppAttestationRequestStarted = nil
                } else if Self.isKeyReplacementRejection(error) {
                    // Salesforce rejected these values with a status that a
                    // new key and challenge can plausibly fix. Resending
                    // them cannot succeed, so mark the key rejected. A
                    // later eligible call replaces it with a new key and
                    // Salesforce challenge. Other client errors, such as
                    // access or configuration failures, keep the saved key.
                    try validateUnchangedSavedKeyRegistration(pending)
                    try pending.advance(to: .appleAppAttestKeyRejected)
                    try savePendingSalesforceKeyRegistration(pending)
                    currentCallState?.savedAppAttestationRequestStarted = nil
                }
                // Keep these Salesforce key-registration request values for a
                // later eligible call. A failed send does not confirm
                // Salesforce acceptance or immediately repeat this or an OAuth
                // request.
                throw error
            }
            try validateUnchangedSavedKeyRegistration(pending)
            try pending.advance(to: .salesforceAppAttestKeyAcceptanceSaved)
            // Salesforce accepted the App Attest key; its saved Apple
            // attestation object is no longer needed.
            pending.attestation = nil
            try savePendingSalesforceKeyRegistration(pending)
            currentCallState?.savedAppAttestationRequestStarted = nil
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
                    !acceptedAppAttestKeyMatchesSavedAttempt(existing, matches: pending),
                    existing != pending.retiredAppAttestKeyDetails
                {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
            } else {
                guard pending.retiredAppAttestKeyDetails == nil else {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
                if let existing = try keychainServices.readSalesforceAcceptedAppAttestKeyIdentifier(
                    requestIdentifiers.attestationId
                ), existing != key {
                    throw AppAttestation.InternalAppAttestationError
                        .savedAppAttestDataDoesNotMatchRequest
                }
            }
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
        let savedKeyAndRegistrationData: SavedAppAttestationData
        do { savedKeyAndRegistrationData = try savedAppAttestationData(for: requestIdentifiers) }
        catch {
            try AppAttestation.preserveCancellation(error)
            return false
        }
        if
            let pending = savedKeyAndRegistrationData.pending,
            pending.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(
                for: requestIdentifiers
            ),
            pending.attemptId == currentCallState?.keyRegistrationAttempt?.identifier,
            pending.phase == .salesforceAppAttestKeyAcceptanceSaved
        {
            // This pass completes storage only. If this accepted key itself
            // was retired, leave fresh registration to the next eligible
            // call rather than generate another replacement within this one.
            if let registered = savedKeyAndRegistrationData.registered,
                registered.unusable == true,
                acceptedAppAttestKeyMatchesSavedAttempt(registered, matches: pending)
            {
                return false
            }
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

    /// After a Keychain failure, removes an attempt to register an Apple App
    /// Attest key with Salesforce only if this call created it and has started
    /// no Apple or Salesforce request. Preserves attempts restored from
    /// earlier calls. Throws retry when no saved attempt or accepted key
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
        if Self.isKeychainOperationFailure(error), currentCallState?.requestStep == nil {
            // This call has not started an Apple or Salesforce request.
            // Remove only its own verified initial data; never remove a
            // restored attempt whose Apple key-generation outcome is
            // unknown.
            if let pending = savedKeyAndRegistrationData.pending,
                pending.requestIdentifiers == requestIdentifiers,
                case .createdByCurrentCall(let createdAttemptIdentifier)? =
                    currentCallState?.keyRegistrationAttempt,
                pending.attemptId == createdAttemptIdentifier,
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
                    if Self.isRetryableKeychainOperationFailure(error) {
                        throw AppAttestationOperationError.retry
                    }
                    throw AppAttestationOperationError.failed
                }
            }
            if savedKeyAndRegistrationData.pending == nil,
                (savedKeyAndRegistrationData.registered == nil
                    || savedKeyAndRegistrationData.registered?.unusable == true)
            {
                throw AppAttestationOperationError.retry
            }
        }
    }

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
    /// - Returns: `retry` when saved progress permits another call, including
    /// an optimistic resend of the saved request to register the key with
    /// Salesforce; otherwise `failed`. A retry does not guarantee Salesforce
    /// acceptance.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func appAttestKeyRegistrationWithSalesforceFailureCategory(
        for error: Error,
        savedKeyAndRegistrationData: SavedAppAttestationData,
        requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers
    ) -> AppAttestationOperationError {
        if Self.isDefinitiveSalesforceRequestFailure(error) {
            return AppAttestationOperationError.failed
        }
        if Self.isKeychainOperationFailure(error),
            !Self.isRetryableKeychainOperationFailure(error)
        { return AppAttestationOperationError.failed }
        guard let pending = savedKeyAndRegistrationData.pending else {
            return Self.isRetryableKeychainOperationFailure(error)
                || Self.isSavedAppAttestationDataChange(error)
                ? .retry : .failed
        }
        guard pending.hasValidShape,
            pending.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(for: requestIdentifiers),
            pending.revision < Int.max,
            pending.phase != .appAttestKeyRequestToSalesforceInvalid
        else { return AppAttestationOperationError.failed }
        if unverifiedStartedAppAttestationRequest == nil,
            let started = currentCallState?.savedAppAttestationRequestStarted,
            savedKeyRegistrationInputsMatch(pending, started)
        {
            unverifiedStartedAppAttestationRequest = started
        }
        guard canContinueAfterUnverifiedStartedRequest(
            pending,
            after: unverifiedStartedAppAttestationRequest
        ) else { return AppAttestationOperationError.failed }
        if Self.isSavedAppAttestationDataChange(error) {
            return AppAttestationOperationError.retry
        }
        if pending.attemptId != currentCallState?.keyRegistrationAttempt?.identifier {
            return Self.isRetryableKeychainOperationFailure(error)
                || Self.isSavedAppAttestationDataChange(error)
                ? .retry : .failed
        }
        switch pending.phase {
        case .salesforceAppAttestKeyAcceptanceSaved:
            return AppAttestationOperationError.retry
        case .registeringAppAttestKeyWithSalesforce:
            // A resend must first save a newer revision of this attempt.
            guard pending.revision < Int.max else {
                return AppAttestationOperationError.failed
            }

            // A confirmed Salesforce client-error response rejects this
            // request to register the Apple App Attest key. Keep timeout, too-
            // early and throttling responses retryable; preserve the saved
            // request values even when reporting a definitive rejection.
            if case .apiFailed(_, _, let response) = error as? RestClientError,
                let status = (response as? HTTPURLResponse)?.statusCode,
                (400...499).contains(status),
                ![408, 425, 429].contains(status)
            {
                return AppAttestationOperationError.failed
            }
            return AppAttestationOperationError.retry
        case .appleAppAttestKeyIdentifierSaved:
            if Self.isTemporarySalesforceChallengeFailure(error)
                || Self.isRetryableKeychainOperationFailure(error)
            {
                return AppAttestationOperationError.retry
            }
        case .appleAppAttestKeyAndSalesforceChallengeHashSaved:
            if Self.isRetryableKeychainOperationFailure(error) {
                return AppAttestationOperationError.retry
            }
        case .appleAttestationObjectSaved:
            if Self.isRetryableKeychainOperationFailure(error) {
                return AppAttestationOperationError.retry
            }
        case .appleAttestationServerUnavailable:
            if Self.isRetryableKeychainOperationFailure(error)
                || currentCallState?.appleAttestationServerUnavailableConfirmed == true
            {
                return AppAttestationOperationError.retry
            }
        case .generatingAppleAppAttestKey, .requestingAppleAttestationObject,
            .appleAppAttestKeyRejected:
            return AppAttestationOperationError.retry
        case .appAttestKeyRequestToSalesforceInvalid:
            break
        }
        return AppAttestationOperationError.failed
    }
}
