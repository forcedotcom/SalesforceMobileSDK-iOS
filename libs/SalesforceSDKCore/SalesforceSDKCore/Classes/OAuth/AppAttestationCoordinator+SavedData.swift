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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Reject incompatible saved Apple-key and
     Salesforce-attempt data
     Failed Keychain access differs from damaged saved data. An App Attest key
     accepted by Salesforce may coexist with another account's confirmed but
     unfinished cleanup. Without a compatible accepted key, the unfinished
     Salesforce key request must match this account/request exactly.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
            throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
                .readAcceptedAppAttestKeyIdentifier
            )
        }
        let pending: AppAttestation.PendingAppleAppAttestKeyRegistration?
        do {
            pending = try keychainServices.readPendingSalesforceKeyRegistration()
        } catch is DecodingError {
            throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                .savedAppAttestationDataInvalidOrUnsupported
            )
        } catch {
            throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
                .readPendingAppAttestKeyRegistration
            )
        }
        if let registered {
            guard !registered.keyId.isEmpty,
                registered.attestationId == requestIdentifiers.attestationId
            else {
                throw InternalAppAttestationRecoveryError
                    .appleResultOrSavedAppAttestDataInvalidForRequest
            }
            guard registered.unusable != true else {
                throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                    .appleAppAttestKeyIsUnusable
                )
            }
        }
        if let pending {
            guard pending.hasValidShape else {
                throw InternalAppAttestationRecoveryError.unsupportedAppAttestationRecovery(
                    .savedAppAttestationDataInvalidOrUnsupported
                )
            }
            guard
                pending.requestIdentifiers == requestIdentifiers
                    || (registered != nil
                        && pending.phase == .salesforceAppAttestKeyAcceptanceSaved)
            else {
                throw InternalAppAttestationRecoveryError
                    .appleResultOrSavedAppAttestDataInvalidForRequest
            }
            if let registered {
                guard pending.phase == .salesforceAppAttestKeyAcceptanceSaved,
                    acceptedAppAttestKeyMatchesSavedAttempt(registered, matches: pending)
                else {
                    throw InternalAppAttestationRecoveryError
                        .appleResultOrSavedAppAttestDataInvalidForRequest
                }
            }
        }
        return SavedAppAttestationData(registered: registered, pending: pending)
    }


    // MARK: - Saving and Verifying Data

    /*
     TEMPORARY REVIEW WALKTHROUGH: Verify saved progress for registering the
     App Attest key with Salesforce
     After writing unfinished data for registering an App Attest key with
     Salesforce, we read it back and require exact agreement; after removal, it
     must be absent. A successful write result alone is insufficient to allow
     retry or report cleanup complete.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
        // This comparison bookkeeping is intended for testing only.
        invalidateSavedDataComparisons()

        // Write the entire pending attempt and read it back before trusting
        // the result.
        do {
            try keychainServices.writePendingSalesforceKeyRegistration(pending)
            guard try keychainServices.readPendingSalesforceKeyRegistration() == pending else {
                throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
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
            throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
                pending == nil
                    ? .removeAndVerifyPendingAppAttestKeyRegistration
                    : .writeAndVerifyPendingAppAttestKeyRegistration
            )
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Report failure to save the identifier of the
     App Attest key Salesforce accepted
     A failed write of the Apple key identifier and Salesforce acceptance
     details is reported separately from saving unfinished attempt data. The
     calling code must also read back the accepted-key data before treating
     local completion as successful.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Saves the Apple App Attest key identifier and Salesforce acceptance
    /// details.
    ///
    /// - Parameter item: Apple App Attest key identifier, associated Mobile
    /// SDK device identifier and details of Salesforce acceptance.
    ///
    /// Intended for use by AppAttestationCoordinator only.
    func saveAcceptedAppAttestKeyIdentifier(_ item: AppAttestation.AttestationKeychainItem) throws {
        // This comparison bookkeeping is intended for testing only.
        invalidateSavedDataComparisons()
        do {
            try keychainServices.writeSalesforceAcceptedAppAttestKey(item)
        } catch is CancellationError { throw CancellationError() } catch {
            throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
                .writeAcceptedAppAttestKeyIdentifier
            )
        }
    }


    // MARK: - Preserving Started Requests

    /*
     TEMPORARY REVIEW WALKTHROUGH: Preserve the fact that an Apple or
     Salesforce request already started
     If saving a returned result damages the saved step, we try to restore the
     last verified request-started data for the same attempt, key and hash. If
     that cannot be verified, later calls remain blocked from repeating the
     request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
        guard let intent = savedAppAttestationRequestStarted,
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
                stored.clientDataHash == intent.clientDataHash
            else {
                unverifiedKeyRegistrationAttemptIdentifier = intent.attemptId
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
            // have started, so an unknown result cannot appear safe to repeat.
            // Use a revision newer than either observed revision.
            var unknown = intent
            unknown.revision = max(stored.revision, intent.revision)
            try unknown.advance(to: intent.phase)

            // Recheck the saved attempt before writing the restored data, then
            // confirm that Keychain contains that data.
            try validateUnchangedSavedKeyRegistration(stored)
            try keychainServices.writePendingSalesforceKeyRegistration(unknown)
            guard try keychainServices.readPendingSalesforceKeyRegistration() == unknown else {
                unverifiedKeyRegistrationAttemptIdentifier = intent.attemptId
                return
            }
        } catch {
            // Remember this attempt as unverified in this coordinator if
            // restoration fails; an unknown result does not permit repeating
            // an Apple or Salesforce request.
            unverifiedKeyRegistrationAttemptIdentifier = intent.attemptId
        }
    }


    // MARK: - Saved-Data Validation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Reject a result if its attempt to register
     the App Attest key changed
     We compare format version, change number, attempt UUID, account/request
     identifiers, Apple key identifier, challenge hash, saved step and Apple
     attestation object. A key identifier match alone cannot let an old result
     overwrite newer progress.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
            stored.attestation == pending.attestation
        else {
            throw AppAttestation.InternalAppAttestationError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Reject an Apple assertion if the saved key
     data changed
     We reread the App Attest key Salesforce accepted and any unfinished
     Salesforce-attempt data, requiring exact agreement with the initial
     values. A newly generated Apple assertion cannot be returned for data
     another call replaced.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Match the Apple key and the attempt
     Salesforce accepted
     The saved Mobile SDK device identifier and App Attest key identifier must
     match. If the saved data also identifies the attempt to register that key
     with Salesforce and its account/request identifiers, those must match too.
     A matching key alone cannot replace a different attempt's details.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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

    /*
     TEMPORARY REVIEW WALKTHROUGH: Inspect the accepted Apple key and
     unfinished Salesforce attempt together
     SavedAppAttestationData holds both the saved App Attest key accepted by
     Salesforce and any unfinished attempt to register that key. Later checks
     compare both values so a change during an Apple or Salesforce request
     cannot go unnoticed.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Saved App Attest key identifiers and Salesforce acceptance details,
    /// together with any unfinished attempt to register an Apple App Attest
    /// key with Salesforce. Intended for use by AppAttestationCoordinator
    /// only.
    struct SavedAppAttestationData: Equatable {
        /// Saved App Attest key identifier and optional details of Salesforce
        /// acceptance.
        var registered: AppAttestation.AttestationKeychainItem?

        /// Saved unfinished attempt to register an App Attest key with
        /// Salesforce, possibly awaiting only local completion.
        var pending: AppAttestation.PendingAppleAppAttestKeyRegistration?
    }
}
