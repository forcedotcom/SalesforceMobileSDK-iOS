//
//  InternalAppAttestationErrors.swift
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

// MARK: - Internal Preparation Failures

extension AppAttestation {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep detailed preparation failures inside
     Mobile SDK
     These internal errors distinguish failed Keychain access, changed account
     or request identifiers, overlapping calls and unknown Apple or Salesforce
     results. The explicit public methods translate them into retry,
     actionRequired or failed.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Internal failures while preparing Apple App Attest data for Salesforce
    /// App Attestation.
    enum InternalAppAttestationError: Error, Equatable {
        /// The Salesforce challenge text could not be converted to UTF-8 bytes
        /// for SHA-256 hashing.
        case salesforceChallengeUTF8EncodingFailed

        /// A required Keychain read, write or accepted-key readback could not
        /// be completed.
        case keychainAccessOrVerificationFailed

        /// Saved App Attest attempt data does not match this SDK device,
        /// Salesforce authentication host, OAuth client ID or Mobile SDK
        /// credential identifier.
        case savedAppAttestDataDoesNotMatchRequest

        /// An App Attestation call is already in progress.
        case anotherAppAttestationCallInProgress

        /// The saved attempt to register the App Attest key with Salesforce
        /// has an unsupported, uncertain or unusable result.
        case appAttestKeyRegistrationWithSalesforceCannotContinue

        /// The original request is no longer current, or its saved App Attest
        /// attempt changed before completion.
        case originalRequestInvalidatedOrSavedAppAttestDataChanged
    }

}

// MARK: - Internal Saved-Action Failures

/*
 TEMPORARY REVIEW WALKTHROUGH: Keep detailed Apple, Salesforce and Keychain
 failures internal
 The internal step tests use these specific reasons for failure while
 registering an App Attest key with Salesforce or creating an assertion. The
 public methods report their supported retry, actionRequired or failed category
 instead.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Internal failures during saved Apple App Attest actions and Salesforce
/// attestation-parameter preparation.
enum InternalAppAttestationRecoveryError: Error, Equatable {
    /// Required request identifiers are invalid or no exact live SDK
    /// account/attempt matches the credential object.
    case invalidRequestIdentifiersOrUnrecognizedSDKCredentials

    /// Mobile SDK's Salesforce App Attestation is disabled at the start of the
    /// call.
    case userAccountManagerAppAttestationDisabled

    /// Apple App Attest is not supported on this device.
    case appleAppAttestUnsupportedOnDevice

    /// The original account/attempt is invalid, or saved App Attest request
    /// data changed before completion.
    case originalRequestInvalidatedOrSavedAppAttestDataChanged

    /// An App Attestation call is already in progress.
    case anotherAppAttestationCallInProgress

    /// No unfinished attempt to register an App Attest key with Salesforce was
    /// found.
    case noSavedAttemptToRegisterAppAttestKeyWithSalesforce

    /// A fresh assertion was requested without an App Attest key already
    /// accepted by Salesforce.
    case noSavedAppAttestKeyIdentifierForAssertion

    /// An Apple result or saved App Attest data is invalid for this request.
    case appleResultOrSavedAppAttestDataInvalidForRequest

    /// The associated reason explains why this saved App Attest step has no
    /// supported completion.
    case unsupportedAppAttestationRecovery(UnsupportedSavedAppAttestationActionReason)

    /// The associated value identifies the failed Keychain read, write,
    /// verification or cleanup step.
    case keychainAccessOrVerificationFailed(AppAttestationKeychainOperation)

    /// Apple App Attest or underlying operation failure, identified by its
    /// numeric error code.
    case appleAppAttestOrUnderlyingOperationFailed(code: Int)

    /// Salesforce challenge retrieval, content validation or UTF-8 hashing
    /// preparation failed.
    case salesforceChallengeRequestOrValidationFailed

    /// The attempt to register the App Attest key with Salesforce failed.
    case appAttestKeyRegistrationWithSalesforceFailed

    /// A request to register the App Attest key with Salesforce started, but
    /// confirmed acceptance was not saved.
    case appAttestKeyRegistrationWithSalesforceOutcomeUnknown
}

// MARK: - Unsupported Saved Actions

/*
 TEMPORARY REVIEW WALKTHROUGH: Explain why the saved App Attest attempt cannot
 be completed
 Missing Salesforce confirmation, unknown Apple/Salesforce results, damaged
 saved data and an unusable Apple key are distinct internal reasons. Deleting
 their evidence cannot establish that registering the key with Salesforce
 succeeded or is safe to repeat.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Internal reason Mobile SDK cannot complete the requested saved step for an
/// App Attest key; none supplies a reset or replacement-key instruction.
enum UnsupportedSavedAppAttestationActionReason: Equatable, Sendable {
    /// Apple has reported the local App Attest key cannot be used.
    case appleAppAttestKeyIsUnusable

    /// There is no confirmed Salesforce acceptance available for this App
    /// Attest key.
    case salesforceAppAttestKeyAcceptanceNotConfirmed

    /// An Apple or Salesforce request started without a saved, confirmed
    /// result that permits continuation.
    case appleAttestationOrSalesforceKeyAcceptanceOutcomeUnknown

    /// The saved attempt lacks the confirmed Salesforce acceptance required
    /// for local completion.
    case savedSalesforceAppAttestKeyAcceptanceMissing

    /// Saved App Attest attempt/key data is malformed or uses an unsupported
    /// format.
    case savedAppAttestationDataInvalidOrUnsupported

    /// The internal implementation cannot inspect full accepted-key and
    /// pending-attempt data.
    case savedSalesforceAppAttestationDataAccessUnavailable
}

// MARK: - Keychain Failure Operations

/*
 TEMPORARY REVIEW WALKTHROUGH: Identify which Keychain read, write or removal
 failed
 These internal values distinguish saving progress for registering the App
 Attest key with Salesforce from saving the key Salesforce accepted. They also
 distinguish readback and unfinished-attempt removal. An error does not imply
 earlier writes were undone.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Identifies the Keychain read, write, verification or removal that failed
/// for saved Apple App Attest key identifiers or attempts to register those
/// keys with Salesforce. A failure does not imply earlier writes were undone.
enum AppAttestationKeychainOperation: Equatable, Sendable {
    /// Reading unfinished progress for registering the App Attest key with
    /// Salesforce failed.
    case readPendingAppAttestKeyRegistration

    /// Writing or verifying unfinished Salesforce App Attest key-attempt
    /// progress failed.
    case writeAndVerifyPendingAppAttestKeyRegistration

    /// Reading the saved App Attest key identifier and Salesforce acceptance
    /// details failed.
    case readAcceptedAppAttestKeyIdentifier

    /// Writing the App Attest key identifier and confirmed Salesforce
    /// acceptance details failed.
    case writeAcceptedAppAttestKeyIdentifier

    /// Reading back and verifying the saved accepted App Attest key identifier
    /// failed.
    case verifyAcceptedAppAttestKeyIdentifierWrite

    /// Removing or verifying removal of the completed Salesforce App Attest
    /// key-attempt data failed.
    case removeAndVerifyPendingAppAttestKeyRegistration
}
