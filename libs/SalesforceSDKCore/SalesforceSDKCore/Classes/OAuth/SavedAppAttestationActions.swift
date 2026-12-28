//
//  SavedAppAttestationActions.swift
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

// MARK: - Saved-Action Interface

/*
 TEMPORARY REVIEW WALKTHROUGH: Let internal step tests call the shared App
 Attestation Coordinator
 The production App Attestation Coordinator implements this protocol for
 inspecting and executing saved steps for Apple App Attest keys. Test
 substitutes check the original SDK account or authentication attempt and saved
 key-registration data without another production way to register keys with
 Salesforce. This is intended for testing purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Internal interface for inspecting saved App Attest data and performing
/// supported saved App Attestation actions. This is intended for testing
/// purposes only.
protocol SavedAppAttestationActionHandling: Sendable {
    /// Returns supported saved App Attestation actions and saved-data
    /// comparison values.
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
}

// MARK: - Supported Actions

/*
 TEMPORARY REVIEW WALKTHROUGH: Keep the old step-selection cases inside Mobile
 SDK
 These internal cases support tests of particular saved steps when registering
 an App Attest key with Salesforce or making an Apple assertion. Apps instead
 call registerAppAttestKeyWithSalesforce or
 generateSalesforceAttestationParameter and let Mobile SDK select the supported
 steps. This is intended for testing purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Supported internal actions for saved Apple App Attest key-registration data
/// and Salesforce attestation parameters. This is intended for testing
/// purposes only.
enum SavedAppAttestationAction: Hashable, Sendable {
    /// Repeats Apple attestKey with the saved key identifier and challenge
    /// hash after a confirmed serverUnavailable result, then registers the key
    /// with Salesforce. This is intended for testing purposes only.
    case retryAppleAttestationAndRegisterKeyWithSalesforce

    /// Obtains a new Salesforce challenge and Apple assertion using an App
    /// Attest key Salesforce already accepted. This is intended for testing
    /// purposes only.
    case generateSalesforceAttestationParameter

    /// Finishes local key-identifier storage and cleanup after confirmed
    /// Salesforce acceptance; it never repeats an unknown Salesforce key
    /// request. This is intended for testing purposes only.
    case finishSavingSalesforceAppAttestKeyAcceptance
}

// MARK: - Action Results

/*
 TEMPORARY REVIEW WALKTHROUGH: Separate Salesforce key acceptance from the
 returned attestation parameter
 The internal result can report that an App Attest key is registered with
 Salesforce, or carry an Apple assertion encoded in the Mobile SDK wrapper.
 assertion(String) is the encoded Salesforce parameter, not raw Apple assertion
 bytes, and must not be logged. This is intended for testing purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Result of a saved App Attestation action: completed Salesforce key
/// acceptance or a Salesforce attestation parameter. This is intended for
/// testing purposes only.
enum SavedAppAttestationActionResult: Equatable, Sendable {
    /// The App Attest key was accepted by Salesforce and its identifier was
    /// saved and verified locally. This is intended for testing purposes only.
    case appAttestKeyRegisteredWithSalesforce

    /// The saved completed-attempt details already establish that the App
    /// Attest key was accepted by Salesforce and local storage is complete.
    /// This is intended for testing purposes only.
    case salesforceAppAttestKeyAcceptanceAlreadySaved

    /// The String is Mobile SDK's base64 JSON wrapper containing an Apple
    /// assertion and SDK device identifier for Salesforce's attestation
    /// parameter, not raw Apple assertion bytes. This is intended for testing
    /// purposes only.
    case salesforceAttestationParameter(String)
}

// MARK: - Saved-Data Comparison Values

extension AppAttestation {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Identify the saved App Attest data that was
     inspected
     The comparison UUIDs identify the accepted App Attest key
     identifier/details and unfinished attempt to register that key with
     Salesforce as read by the App Attestation Coordinator. Internal execution
     rejects comparison values from before that saved data changed. This is
     intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Comparison values for saved App Attest key data and an unfinished
    /// attempt to register an App Attest key with Salesforce. These are local
    /// values, not Salesforce-issued versions. This is intended for testing
    /// purposes only.
    struct SavedAppAttestationDataVersion: Equatable, Sendable {
        /// Comparison identifier for the saved App Attest key identifier and
        /// Salesforce acceptance details. This is intended for testing
        /// purposes only.
        let acceptedKeyDataVersion: UUID

        /// Identifier of an unfinished attempt to register an Apple App Attest
        /// key with Salesforce, or nil when no attempt exists. This is
        /// intended for testing purposes only.
        let pendingKeyRegistrationAttemptIdentifier: UUID?

        /// Comparison identifier for a saved attempt to register an Apple App
        /// Attest key with Salesforce, or nil when none exists. This is
        /// distinct from the saved revision counter. This is intended for
        /// testing purposes only.
        let pendingKeyRegistrationDataVersion: UUID?
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Return supported internal steps with their
     comparison values
     AvailableSavedAppAttestationActions pairs the supported saved App Attest
     steps with the exact storage comparison used to select them. A later
     execution must check again because the accepted-key or unfinished
     Salesforce-attempt data may have changed. This is intended for testing
     purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Supported saved App Attestation actions and their saved-data comparison
    /// values. This is intended for testing purposes only.
    struct AvailableSavedAppAttestationActions: Sendable {
        /// Saved-data comparison values associated with these available App
        /// Attestation actions. This is intended for testing purposes only.
        let revision: SavedAppAttestationDataVersion

        /// Supported actions for the inspected App Attest key and saved
        /// Salesforce key-registration attempt. This is intended for testing
        /// purposes only.
        let availableActions: Set<SavedAppAttestationAction>
    }

}
