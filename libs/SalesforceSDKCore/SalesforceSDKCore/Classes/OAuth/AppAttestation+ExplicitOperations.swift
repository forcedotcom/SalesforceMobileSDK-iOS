//
//  AppAttestation+ExplicitOperations.swift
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
import ObjectiveC

extension AppAttestation {

    // MARK: - Apple App Attest Key Registration with Salesforce

    /// Registers an Apple App Attest key with Salesforce or completes local
    /// storage of Salesforce's confirmed key acceptance. Can retire a pending
    /// key after an unknown key-generation or Apple attestation result, or an
    /// Apple invalidKey rejection. Can retire an accepted key after Apple
    /// invalidKey during assertion generation. Repeating a successful call
    /// makes no further request to register that usable key.
    ///
    /// - Parameter credentials: Exact SDK credential object for the intended
    /// account or active authentication attempt. domain is its Salesforce
    /// authentication host, clientId is the Salesforce OAuth client ID, and
    /// identifier distinguishes this Mobile SDK credential set and its stored
    /// entries.
    /// - Throws: AppAttestationOperationError or native cancellation. retry
    /// applies only to this method, not an enclosing authorization-code
    /// exchange or refresh request. Success returns no Apple assertion or
    /// OAuth token.
    @MainActor
    @objc(registerAppAttestKeyWithSalesforceForCredentials:completionHandler:)
    public static func registerAppAttestKeyWithSalesforce(
        for credentials: OAuthCredentials
    ) async throws {
        // Capture the exact SDK account or login attempt and its credential
        // identifiers.
        let credentialIdentifiersAndValidity = try requiredCredentialIdentifiersAndValidity(
            for: credentials
        )

        let appAttestationCoordinator = selectedAppAttestationCoordinator
        let sdkDeviceIdentifier = await appAttestationCoordinator.sdkDeviceIdentifier()
        let readCurrentSDKDeviceIdentifier =
            await appAttestationCoordinator.sdkDeviceIdentifierReader()

        // Run the requested App Attestation operation for the captured Mobile
        // SDK device ID.
        do {
            try await appAttestationCoordinator.registerAppAttestKeyWithSalesforce(
                for: credentialIdentifiersAndValidity,
                expectedSDKDeviceIdentifier: sdkDeviceIdentifier
            )
            try credentialIdentifiersAndValidity.requestValidity.whileRequestIsValid {
                try Task.checkCancellation()
                guard readCurrentSDKDeviceIdentifier() == sdkDeviceIdentifier else {
                    throw AppAttestationOperationError.failed
                }
            }
        } catch {
            try throwExplicitAppAttestationError(
                error,
                credentialIdentifiersAndValidity: credentialIdentifiersAndValidity,
                sdkDeviceIdentifier: sdkDeviceIdentifier,
                readCurrentSDKDeviceIdentifier: readCurrentSDKDeviceIdentifier
            )
        }
    }

    // MARK: - Salesforce Attestation Parameter Generation

    /// Returns a Salesforce attestation parameter containing a fresh Apple
    /// assertion in Mobile SDK's base64 JSON wrapper. Requires a usable Apple
    /// App Attest key already accepted by Salesforce. Does not register or
    /// replace a key.
    ///
    /// - Parameter credentials: Exact SDK credentials for the intended account
    /// or active authentication attempt, including its Salesforce
    /// authentication host, Salesforce OAuth client ID and Mobile SDK
    /// credential identifier.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge.
    ///
    /// - Throws: AppAttestationOperationError or native cancellation. A
    /// supported retry returns a new Apple assertion for a fresh Salesforce
    /// challenge; it does not establish that an OAuth request can be repeated.
    /// The returned parameter contains an Apple assertion and must not be
    /// logged.
    @MainActor
    @objc(generateSalesforceAttestationParameterForCredentials:completionHandler:)
    public static func generateSalesforceAttestationParameter(
        for credentials: OAuthCredentials
    ) async throws -> String {
        // Capture the exact SDK account or login attempt and its credential
        // identifiers.
        let credentialIdentifiersAndValidity = try requiredCredentialIdentifiersAndValidity(
            for: credentials
        )

        let appAttestationCoordinator = selectedAppAttestationCoordinator
        let sdkDeviceIdentifier = await appAttestationCoordinator.sdkDeviceIdentifier()
        let readCurrentSDKDeviceIdentifier =
            await appAttestationCoordinator.sdkDeviceIdentifierReader()

        // Run the requested App Attestation operation for the captured Mobile
        // SDK device ID.
        do {
            return try await attestationIfCurrent(
                requestValidity: credentialIdentifiersAndValidity.requestValidity,
                isOriginalRequestValid: { readCurrentSDKDeviceIdentifier() == sdkDeviceIdentifier }
            ) {
                try await appAttestationCoordinator.requiredSalesforceAttestationParameter(
                    for: credentialIdentifiersAndValidity,
                    expectedSDKDeviceIdentifier: sdkDeviceIdentifier
                )
            }
        } catch {
            try throwExplicitAppAttestationError(
                error,
                credentialIdentifiersAndValidity: credentialIdentifiersAndValidity,
                sdkDeviceIdentifier: sdkDeviceIdentifier,
                readCurrentSDKDeviceIdentifier: readCurrentSDKDeviceIdentifier
            )
        }
    }

    // MARK: - Request Validation

    /// Returns request identifiers and an original-request validity check for
    /// SDK-recognized credentials, or throws an App Attestation failure
    /// category.
    ///
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    ///
    /// - Returns: The captured Salesforce authentication host, OAuth client ID
    /// and Mobile SDK credential-set identifier, together with the validity
    /// check for their original account or authentication attempt.
    @MainActor
    private static func requiredCredentialIdentifiersAndValidity(
        for credentials: OAuthCredentials
    ) throws
        -> AppAttestationCredentialIdentifiersAndValidity
    {
        try Task.checkCancellation()

        // Read the Salesforce authentication host, OAuth client ID and SDK
        // credential ID together.
        let credentialIdentifiers: AppAttestationCredentialIdentifiers
        objc_sync_enter(credentials)
        credentialIdentifiers = appAttestationCredentialIdentifiers(credentials)
        objc_sync_exit(credentials)

        // Report known configuration corrections before looking up the SDK
        // account.
        guard !credentialIdentifiers.consumerKey.isEmpty else {
            throw AppAttestationOperationError.actionRequired(.correctConsumerKey)
        }
        guard
            validSalesforceAppAttestationCredentialIdentifiers(
                .init(
                    domain: credentialIdentifiers.domain,
                    consumerKey: credentialIdentifiers.consumerKey,
                    credentialsIdentifier: "scope-validation"
                )
            )
        else {
            throw AppAttestationOperationError.actionRequired(.correctDomain)
        }

        // Capture the original SDK relationship; a copied credential object is
        // not sufficient.
        do {
            return try credentialIdentifiersAndValidity(for: credentials)
        } catch {
            try preserveCancellation(error)

            // Only name an existing supported credential object for the same
            // account.
            let candidate: UserAccount?
#if DEBUG
            if let source = appAttestationTestAccountsOverride {
                // This replacement account list is intended for testing only.
                candidate = source.accounts.first {
                    appAttestationCredentialIdentifiers($0.credentials) == credentialIdentifiers
                }
            } else {
                candidate = UserAccountManager.shared.userAccount(for: credentials)
            }
#else
            candidate = UserAccountManager.shared.userAccount(for: credentials)
#endif
            if let candidate, candidate.credentials !== credentials,
                appAttestationCredentialIdentifiers(candidate.credentials) == credentialIdentifiers,
                appAttestationAccountAndLoginAttemptTracker.requestValidityForAccountCredentials(
                    account: candidate,
                    credentials: candidate.credentials,
                    credentialIdentifiers: credentialIdentifiers
                ) != nil
            {
                throw AppAttestationOperationError.actionRequired(.useCurrentAccountCredentials)
            }
            throw AppAttestationOperationError.failed
        }
    }

    // MARK: - Failure Delivery

    /// Throws the App Attestation failure category for an explicit request,
    /// preserving cancellation and rejecting invalidated requests.
    ///
    /// - Parameter error: Failure from explicit Apple App Attest key
    /// registration with Salesforce or Salesforce attestation-parameter
    /// preparation.
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    /// - Parameter sdkDeviceIdentifier: Mobile SDK device identifier captured
    /// for this App Attestation request.
    /// - Parameter readCurrentSDKDeviceIdentifier: Main-actor function
    /// returning the current Mobile SDK device identifier.
    @MainActor
    private static func throwExplicitAppAttestationError(
        _ error: Error,
        credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity,
        sdkDeviceIdentifier: String,
        readCurrentSDKDeviceIdentifier: @MainActor () -> String
    ) throws -> Never {
        try preserveCancellation(error)

        // Validate the original account/request before returning its App
        // Attestation category.
        let classification: AppAttestationOperationError
        do {
            classification = try credentialIdentifiersAndValidity.requestValidity
                .whileRequestIsValid {
                    try Task.checkCancellation()
                    guard readCurrentSDKDeviceIdentifier() == sdkDeviceIdentifier else {
                        throw AppAttestationOperationError.failed
                    }
                    // Do not return retry after the original account or login
                    // attempt ends.
                    return error as? AppAttestationOperationError ?? .failed
                }
        } catch {
            try preserveCancellation(error)
            throw (error as? AppAttestationOperationError ?? .failed)
        }
        throw classification
    }
}
