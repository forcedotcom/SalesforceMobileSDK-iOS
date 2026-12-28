//
//  AppAttestation+Testing.swift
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

extension AppAttestation {

    // MARK: - Saved-Data Inspection

    /*
     TEMPORARY REVIEW WALKTHROUGH: Inspect supported internal steps without
     contacting Apple or Salesforce
     This internal method reads which saved App Attest steps can run and
     rechecks the original account or authentication attempt before returning.
     An empty result describes supported steps only; it does not permit
     deleting data or replacing the Apple key. This is intended for testing
     purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the supported saved App Attestation actions for the supplied
    /// SDK request without changing Keychain data or contacting Apple or
    /// Salesforce. Throws userAccountManagerAppAttestationDisabled when
    /// disabled, or fails if the original account or authentication attempt is
    /// no longer valid. An empty set does not authorize deleting saved data or
    /// replacing an Apple App Attest key.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// - Returns: The supported saved App Attestation actions, or an empty set
    /// when the inspected saved data permits none.
    ///
    /// This is intended for testing purposes only.
    static func availableSavedAppAttestationActions(
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    )
        async throws -> Set<SavedAppAttestationAction>
    {
        try validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)

        // Both task-local overrides are intended for testing purposes only.
        let savedActionHandler =
            savedAppAttestationActionsOverride ?? appAttestationCoordinatorOverride
            ?? AppAttestation.appAttestationCoordinator

        // Inspect the saved key data before selecting or executing a test
        // step. This step-selection interface is intended for testing purposes
        // only.
        do {
            let availableSavedActions = try await savedActionHandler.inspectSavedAppAttestationData(
                for: credentialIdentifiersAndValidity
            )
            return try credentialIdentifiersAndValidity.requestValidity.whileRequestIsValid {
                try Task.checkCancellation()
                return availableSavedActions.availableActions
            }
        } catch {
            try validateRequestBeforeReturningError(
                error,
                credentialIdentifiersAndValidity: credentialIdentifiersAndValidity
            )
            throw error
        }
    }

    // MARK: - Controlled Saved-Data Actions

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check saved App Attest data before executing
     an internal step
     The internal method reads the saved accepted App Attest key identifier and
     unfinished Salesforce registration attempt, then passes their comparison
     values to the App Attestation Coordinator. It checks the original SDK
     account or authentication attempt again before returning. Changed data
     causes failure without an automatic retry. This is intended for testing
     purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Performs a supported saved App Attestation action if the original SDK
    /// request and saved-data comparison values remain valid. Changed data or
    /// an invalid request prevents completion; no automatic retry is
    /// performed.
    ///
    /// - Parameter operation: Supported saved App Attestation action to
    /// perform.
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// - Returns: The requested action result: a Salesforce attestation
    /// parameter, confirmed Apple App Attest key registration with Salesforce,
    /// or confirmation that Salesforce acceptance was already saved.
    ///
    /// This is intended for testing purposes only.
    static func performSavedAppAttestationAction(
        _ operation: SavedAppAttestationAction,
        for credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    )
        async throws -> SavedAppAttestationActionResult
    {
        try validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)

        // Both task-local overrides are intended for testing purposes only.
        let savedActionHandler =
            savedAppAttestationActionsOverride ?? appAttestationCoordinatorOverride
            ?? AppAttestation.appAttestationCoordinator

        // Inspect the saved key data before selecting or executing a test
        // step. This step-selection interface is intended for testing purposes
        // only.
        do {
            let availableSavedActions = try await savedActionHandler.inspectSavedAppAttestationData(
                for: credentialIdentifiersAndValidity
            )
            try validateCredentialIdentifiersAndRequest(credentialIdentifiersAndValidity)
            let result = try await savedActionHandler.performSavedAppAttestationAction(
                operation,
                for: credentialIdentifiersAndValidity,
                expectedSavedDataVersion: availableSavedActions.revision
            )
            return try credentialIdentifiersAndValidity.requestValidity.whileRequestIsValid {
                try Task.checkCancellation()
                return result
            }
        } catch {
            try validateRequestBeforeReturningError(
                error,
                credentialIdentifiersAndValidity: credentialIdentifiersAndValidity
            )
            throw error
        }
    }

    // MARK: - Test Validation Helpers

    /*
     TEMPORARY REVIEW WALKTHROUGH: Reject a late failure after logout or
     attempt cancellation
     Cancellation keeps its original error. For other failures, we check
     whether the original SDK account/credentials relationship or
     authentication attempt remains valid before returning information about
     another possible App Attestation call.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Throws if the supplied error or current task indicates cancellation, or
    /// the original SDK request is no longer valid.
    ///
    /// - Parameter error: Failure awaiting delivery after checking the
    /// original Mobile SDK account or authentication attempt.
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    ///
    /// This is intended for testing purposes only.
    private static func validateRequestBeforeReturningError(
        _ error: Error,
        credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    ) throws {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw error
        }
        try Task.checkCancellation()
        try credentialIdentifiersAndValidity.requestValidity.whileRequestIsValid {}
    }

    // MARK: - Saved Key Lookup for Tests

    /// Returns a saved App Attest key identifier matching the supplied Mobile
    /// SDK device identifier, or nil if none matches. Removes the saved entry
    /// on a device-identifier mismatch.
    ///
    /// - Parameter attestationId: Mobile SDK device identifier associated with
    /// this App Attestation request; this is distinct from an Apple App Attest
    /// key identifier.
    ///
    /// - Returns: The saved App Attest key identifier for the supplied Mobile
    /// SDK device identifier, or `nil` if no saved data decodes to a matching
    /// device identifier.
    ///
    /// This is intended for testing purposes only.
    static func existingKeyId(for attestationId: String) throws -> String? {
        let attestKeyQuery = KeychainHelper.read(service: appAttestKeyName, account: nil)
        if let attestKeyData = attestKeyQuery.data,
           let keychainItem = try? JSONDecoder().decode(AttestationKeychainItem.self, from: attestKeyData) {
            if keychainItem.attestationId == attestationId {
                return keychainItem.keyId
            } else {
                // The ID can change if app is deleted / reinstalled but an old key can remain, delete the old one
                // and then generate a new key like normal
                let removeResult = KeychainHelper.remove(service: appAttestKeyName, account: nil)
                if !removeResult.success {
                    SFSDKCoreLogger.log(AppAttestation.self, level: .error, message: "Unable to delete old attestation keyId from keychain: \(removeResult.error?.localizedDescription ?? "")")
                }
            }
        }
        return nil
    }

    // MARK: - Test Accounts and Overrides

    /// Mobile SDK account objects available to a controlled test. This is
    /// intended for testing purposes only.
    @MainActor
    final class AppAttestationTestAccounts {
        /// SDK account objects available to this controlled test. This is
        /// intended for testing purposes only.
        let accounts: [UserAccount]

        /// Creates a list of Mobile SDK accounts for a controlled test.
        ///
        /// - Parameter accounts: Mobile SDK account objects to search when
        /// matching credentials by object identity.
        ///
        /// This is intended for testing purposes only.
        init(_ accounts: [UserAccount]) {
            self.accounts = accounts
        }
    }

    /// Account list for controlled tests, or nil to use the shared Mobile SDK
    /// account manager. This is intended for testing purposes only.
    @TaskLocal static var appAttestationTestAccountsOverride: AppAttestationTestAccounts? = nil

    /// App Attestation Coordinator replacement for controlled tests, or nil to
    /// use the production App Attestation Coordinator. This is intended for
    /// testing purposes only.
    @TaskLocal static var appAttestationCoordinatorOverride: AppAttestationCoordinator? = nil

    /// Replacement for inspecting and performing saved App Attestation actions
    /// in controlled tests. This is intended for testing purposes only.
    @TaskLocal static var savedAppAttestationActionsOverride: (any SavedAppAttestationActionHandling)? = nil
}
