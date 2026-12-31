//
//  AppAttestationCoordinator+SavedData.swift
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

import Foundation

extension AppAttestationCoordinator {

    // MARK: - Reading Saved App Attestation Data

    /// Returns compatible saved App Attest key details and unfinished
    /// registration progress for the supplied Salesforce App Attestation
    /// request. Throws if saved data is invalid, inaccessible or incompatible.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    ///
    /// - Returns: Saved details of the App Attest key Salesforce accepted and
    /// any unfinished attempt to register a key with Salesforce. Each field is
    /// `nil` when absent.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func savedAppAttestationData(
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers
    ) throws -> SavedAppAttestationData {
        guard let read = keychainServices.readSalesforceAcceptedAppAttestKey else {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                .savedSalesforceAppAttestationDataAccessUnavailable
            )
        }
        let registered: AppAttestation.AttestationKeychainItem?
        do {
            registered = try read()
        } catch is DecodingError {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                .savedAppAttestationDataInvalidOrUnsupported
            )
        } catch let error as InternalAppAttestationRecoveryError {
            throw error
        } catch {
            try AppAttestation.preserveCancellation(error)
            throw Self.keychainAccessFailure(for: error, during: .readAcceptedAppAttestKeyIdentifier)
        }
        let pending: AppAttestation.PendingAppleAppAttestKeyRegistration?
        do {
            pending = try keychainServices.readPendingSalesforceKeyRegistration()
        } catch is DecodingError {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                .savedAppAttestationDataInvalidOrUnsupported
            )
        } catch {
            try AppAttestation.preserveCancellation(error)
            throw Self.keychainAccessFailure(for: error, during: .readPendingAppAttestKeyRegistration)
        }
        if let registered {
            guard !registered.keyId.isEmpty,
                registered.attestationId == requestIdentifiers.attestationId
            else {
                throw InternalAppAttestationRecoveryError
                    .appleResultOrSavedAppAttestDataInvalidForRequest
            }
        }
        if let pending {
            guard pending.hasValidShape else {
                throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                    .savedAppAttestationDataInvalidOrUnsupported
                )
            }
            guard
                pending.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(
                    for: requestIdentifiers
                )
                    || (registered != nil
                        && pending.phase == .salesforceAppAttestKeyAcceptanceSaved)
            else {
                throw InternalAppAttestationRecoveryError
                    .appleResultOrSavedAppAttestDataInvalidForRequest
            }
            if let registered {
                let isRetiredKeyForReplacement = registered.unusable == true
                    && pending.retiredAppAttestKeyDetails == registered
                let isConfirmedAcceptedKey = pending.phase == .salesforceAppAttestKeyAcceptanceSaved
                    && acceptedAppAttestKeyMatchesSavedAttempt(registered, matches: pending)
                guard isRetiredKeyForReplacement || isConfirmedAcceptedKey else {
                    throw InternalAppAttestationRecoveryError
                        .appleResultOrSavedAppAttestDataInvalidForRequest
                }
            }
        }
        return SavedAppAttestationData(registered: registered, pending: pending)
    }


    // MARK: - Incompatible Pending Key Registration Cleanup

    /// Removes a stale-device Salesforce-accepted Apple App Attest key
    /// association and any pending registration with Salesforce whose device,
    /// Salesforce authentication host or OAuth client ID differs from this
    /// request. Preserves compatible attempts and this device's usable
    /// Salesforce- accepted key details. Retains in-memory request details
    /// until removal is confirmed. Throws if the original request or saved
    /// data changes, or Keychain removal cannot be verified.
    ///
    /// - Parameter requestIdentifiers: Current Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional Mobile SDK
    /// credential identifier.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the current App Attestation request may continue.
    /// - Parameter requestValidity: Validity check for the current SDK
    /// account, authentication attempt or independent App Attestation call.
    ///
    /// Intended for use by AppAttestationCoordinator only. Passing nil for
    /// requestValidity is intended for testing purposes only.
    func removeIncompatibleSavedAppAttestationData(
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        isOriginalRequestValid: @MainActor () -> Bool,
        requestValidity: AppAttestation.AppAttestationRequestValidity?
    ) async throws {
        // Check accepted-key identity even when no pending attempt exists.
        if let read = keychainServices.readSalesforceAcceptedAppAttestKey,
            let acceptedAppAttestKeyDetails = try read(),
            acceptedAppAttestKeyDetails.attestationId != requestIdentifiers.attestationId
        {
            try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
            try whileRequestIsValid(requestValidity) {
                guard sdkServices.sdkDeviceIdentifier() == requestIdentifiers.attestationId,
                    try read() == acceptedAppAttestKeyDetails
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .originalRequestInvalidatedOrSavedAppAttestDataChanged
                }
                try keychainServices.removeStaleSalesforceAcceptedAppAttestKeyAssociation(
                    acceptedAppAttestKeyDetails,
                    requestIdentifiers.attestationId
                )
                guard try read() == nil else {
                    throw InternalAppAttestationRecoveryError.keychainSavedDataVerificationFailed(
                        .readAcceptedAppAttestKeyIdentifier
                    )
                }
            }
        }

        let pending = try keychainServices.readPendingSalesforceKeyRegistration()
        guard let incompatibleKeyRegistration = pending ?? unverifiedStartedAppAttestationRequest,
            !incompatibleKeyRegistration.requestIdentifiers.matchesAppAttestKeyRegistrationWithSalesforce(
                for: requestIdentifiers
            )
        else {
            return
        }
        guard incompatibleKeyRegistration.hasValidShape else {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                .savedAppAttestationDataInvalidOrUnsupported
            )
        }

        // This call already excludes other App Attestation operations. Check
        // the SDK request again before removing the incompatible saved
        // attempt.
        try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
        try whileRequestIsValid(requestValidity) {
            guard sdkServices.sdkDeviceIdentifier() == requestIdentifiers.attestationId else {
                throw AppAttestation.InternalAppAttestationError
                    .savedAppAttestDataDoesNotMatchRequest
            }
            guard try keychainServices.readPendingSalesforceKeyRegistration() == pending else {
                throw AppAttestation.InternalAppAttestationError
                    .originalRequestInvalidatedOrSavedAppAttestDataChanged
            }
            if let unverifiedStartedAppAttestationRequest {
                guard unverifiedStartedAppAttestationRequest.attemptId
                        == incompatibleKeyRegistration.attemptId,
                    unverifiedStartedAppAttestationRequest.requestIdentifiers
                        == incompatibleKeyRegistration.requestIdentifiers
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .originalRequestInvalidatedOrSavedAppAttestDataChanged
                }
            }

            // Recheck after accepted-key storage access, then verify removal.
            // A new attempt must never reuse these incompatible request
            // values.
            guard try keychainServices.readPendingSalesforceKeyRegistration() == pending else {
                throw AppAttestation.InternalAppAttestationError
                    .originalRequestInvalidatedOrSavedAppAttestDataChanged
            }
            if pending != nil {
                try savePendingSalesforceKeyRegistration(nil)
            }

            // Removal may have succeeded before its verification read failed.
            // Confirming absence also permits forgetting that earlier request.
            if unverifiedStartedAppAttestationRequest?.attemptId
                == incompatibleKeyRegistration.attemptId
            {
                unverifiedStartedAppAttestationRequest = nil
            }
        }
    }


    // MARK: - Saving and Verifying Data

    /// Saves or removes an unfinished attempt to register an Apple App Attest
    /// key with Salesforce and verifies the resulting saved data. Passing nil
    /// removes the saved attempt. Throws if the saved result cannot be
    /// confirmed.
    ///
    /// - Parameter pending: Unfinished attempt to register an Apple App Attest
    /// key with Salesforce, or nil to remove the saved attempt.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func savePendingSalesforceKeyRegistration(
        _ pending: AppAttestation.PendingAppleAppAttestKeyRegistration?
    ) throws {
#if DEBUG
        // This comparison bookkeeping is intended for testing only.
        invalidateSavedDataComparisons()
#endif

        // Write the entire pending attempt and read it back before trusting
        // the result.
        do {
            try keychainServices.writePendingSalesforceKeyRegistration(pending)
            guard try keychainServices.readPendingSalesforceKeyRegistration() == pending else {
                throw InternalAppAttestationRecoveryError.keychainSavedDataVerificationFailed(
                    pending == nil
                        ? .removeAndVerifyPendingAppAttestKeyRegistration
                        : .writeAndVerifyPendingAppAttestKeyRegistration
                )
            }
        } catch let error as InternalAppAttestationRecoveryError {
            preserveStartedAppAttestationRequestAfterWriteFailure(pending)
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            preserveStartedAppAttestationRequestAfterWriteFailure(pending)
            try AppAttestation.preserveCancellation(error)
            throw Self.keychainAccessFailure(
                for: error,
                during: pending == nil
                    ? .removeAndVerifyPendingAppAttestKeyRegistration
                    : .writeAndVerifyPendingAppAttestKeyRegistration
            )
        }
    }

    /// Saves the Apple App Attest key identifier and Salesforce acceptance
    /// details.
    ///
    /// - Parameter item: Apple App Attest key identifier, associated Mobile
    /// SDK device identifier and details of Salesforce acceptance.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func saveAcceptedAppAttestKeyIdentifier(_ item: AppAttestation.AttestationKeychainItem) throws {
#if DEBUG
        // This comparison bookkeeping is intended for testing only.
        invalidateSavedDataComparisons()
#endif
        do {
            try keychainServices.writeSalesforceAcceptedAppAttestKey(item)
        } catch is CancellationError { throw CancellationError() } catch {
            try AppAttestation.preserveCancellation(error)
            throw Self.keychainAccessFailure(for: error, during: .writeAcceptedAppAttestKeyIdentifier)
        }
    }


    // MARK: - Preserving Started Requests

    /// Preserves evidence that an Apple or Salesforce request may have started
    /// when its result cannot be saved reliably.
    ///
    /// - Parameter attempted: Attempted update of the saved Apple App Attest
    /// key registration with Salesforce; nil represents removing that attempt.
    private func preserveStartedAppAttestationRequestAfterWriteFailure(
        _ attempted: AppAttestation.PendingAppleAppAttestKeyRegistration?
    ) {
        // Match the failed write to this call's attempt to register an App
        // Attest key with Salesforce.
        guard let intent = currentCallState?.savedAppAttestationRequestStarted,
            attempted?.attemptId == intent.attemptId
        else {
            return
        }

        do {
            // Confirm that Keychain still has this attempt's request
            // identifiers, Apple App Attest key identifier and Salesforce
            // challenge hash.
            guard let stored = try keychainServices.readPendingSalesforceKeyRegistration(),
                stored.attemptId == intent.attemptId,
                stored.requestIdentifiers == intent.requestIdentifiers,
                stored.keyId == intent.keyId,
                stored.clientDataHash == intent.clientDataHash,
                stored.retiredAppAttestKeyDetails == intent.retiredAppAttestKeyDetails
            else {
                unverifiedStartedAppAttestationRequest = intent
                return
            }

            // Keep the attempted update if it is present, or the original
            // indication that an Apple or Salesforce request may have started.
            // Also preserve Salesforce acceptance, Apple's invalidKey result,
            // or a locally invalid request to register the key with
            // Salesforce.
            if stored == attempted || stored == intent
                || [
                    .salesforceAppAttestKeyAcceptanceSaved, .appleAppAttestKeyRejected,
                    .appAttestKeyRequestToSalesforceInvalid
                ].contains(stored.phase)
            {
                return
            }

            // Restore the indication that an Apple or Salesforce request may
            // have started, preserving the inputs and unknown result. A later
            // call may retire an uncertain Apple key or resend the saved
            // request to register the key with Salesforce. Use a newer
            // observed revision.
            var unknown = intent
            unknown.revision = max(stored.revision, intent.revision)
            try unknown.advance(to: intent.phase)

            // Recheck the saved attempt before writing the restored data, then
            // confirm that Keychain contains that data.
            try validateUnchangedSavedKeyRegistration(stored)
            try keychainServices.writePendingSalesforceKeyRegistration(unknown)
            guard try keychainServices.readPendingSalesforceKeyRegistration() == unknown else {
                unverifiedStartedAppAttestationRequest = intent
                return
            }
        } catch {
            // Retain the exact started request when restoration cannot be
            // verified. Revalidate unchanged data before retiring an uncertain
            // Apple key or resending the saved request to register the key
            // with Salesforce.
            unverifiedStartedAppAttestationRequest = intent
        }
    }


    // MARK: - Saved-Data Validation

    /// Throws if the saved attempt to register an Apple App Attest key with
    /// Salesforce differs from the supplied attempt.
    ///
    /// - Parameter pending: Previously read attempt to register an Apple App
    /// Attest key with Salesforce; it must still match the saved Keychain
    /// data.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func validateUnchangedSavedKeyRegistration(
        _ pending: AppAttestation.PendingAppleAppAttestKeyRegistration
    ) throws {
        guard let stored = try keychainServices.readPendingSalesforceKeyRegistration(),
            stored.schemaVersion == pending.schemaVersion,
            stored.revision == pending.revision,
            stored.attemptId == pending.attemptId,
            stored.requestIdentifiers == pending.requestIdentifiers,
            stored.keyId == pending.keyId,
            stored.clientDataHash == pending.clientDataHash,
            stored.phase == pending.phase,
            stored.attestation == pending.attestation,
            stored.retiredAppAttestKeyDetails == pending.retiredAppAttestKeyDetails
        else {
            throw AppAttestation.InternalAppAttestationError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }
    }

    /// Throws if saved App Attest key details or the attempt to register that
    /// key with Salesforce have changed.
    ///
    /// - Parameter savedKeyAndRegistrationData: Previously read details of the
    /// Apple App Attest key Salesforce accepted, together with any unfinished
    /// attempt to register a key with Salesforce.
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func requireUnchangedSavedAppAttestationData(
        _ savedKeyAndRegistrationData: SavedAppAttestationData,
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers
    ) throws {
        guard try savedAppAttestationData(for: requestIdentifiers) == savedKeyAndRegistrationData
        else {
            throw InternalAppAttestationRecoveryError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }
    }

    /// Indicates whether saved App Attest key details match the specified
    /// attempt to register that key with Salesforce.
    ///
    /// - Parameter item: Apple App Attest key identifier, associated Mobile
    /// SDK device identifier and details of Salesforce acceptance.
    /// - Parameter pending: Previously read attempt to register an Apple App
    /// Attest key with Salesforce; it must still match the saved Keychain
    /// data.
    ///
    /// - Returns: `true` when the Mobile SDK device and Apple App Attest key
    /// identifiers match and any saved acceptance-attempt and request
    /// identifiers also match; otherwise `false`. Missing legacy acceptance
    /// details are permitted.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func acceptedAppAttestKeyMatchesSavedAttempt(
        _ item: AppAttestation.AttestationKeychainItem,
        matches pending: AppAttestation.PendingAppleAppAttestKeyRegistration
    ) -> Bool {
        item.attestationId == pending.requestIdentifiers.attestationId
            && item.keyId == pending.keyId
            && (item.registrationOperation == nil
                || item.registrationOperation == pending.attemptId)
            && (item.registrationRequestIdentifiers == nil
                || item.registrationRequestIdentifiers == pending.requestIdentifiers)
    }


    // MARK: - Saved App Attestation Data

    /// Saved App Attest key identifiers and Salesforce acceptance details,
    /// together with any unfinished attempt to register an Apple App Attest
    /// key with Salesforce. Intended for use by AppAttestationCoordinator
    /// only.
    struct SavedAppAttestationData: Equatable, Sendable {
        /// Saved App Attest key identifier and optional details of Salesforce
        /// acceptance.
        var registered: AppAttestation.AttestationKeychainItem?

        /// Saved unfinished attempt to register an App Attest key with
        /// Salesforce, possibly awaiting only local completion.
        var pending: AppAttestation.PendingAppleAppAttestKeyRegistration?
    }
}
