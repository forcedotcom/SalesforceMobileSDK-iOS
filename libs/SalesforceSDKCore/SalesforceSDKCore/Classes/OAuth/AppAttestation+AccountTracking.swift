//
//  AppAttestation+AccountTracking.swift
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

    // MARK: - Credential Identification and Validation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Find the original SDK account or login
     attempt for these exact credentials
     We match the credential object itself, then read its Salesforce
     authentication host (domain), Salesforce OAuth app client ID (clientId)
     and Mobile SDK identifier for these credentials (identifier) together.
     Equal strings on a copied object cannot acquire the original
     AppAttestationRequestValidity.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the Salesforce authentication host, Salesforce OAuth client ID,
    /// Mobile SDK credential identifier and original-request validity check
    /// for the supplied SDK credentials. Requires the exact OAuthCredentials
    /// object recognized for the Mobile SDK account or active authentication
    /// attempt.
    ///
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    ///
    /// - Returns: The captured Salesforce authentication host, OAuth client ID
    /// and Mobile SDK credential-set identifier, together with the validity
    /// check for their original account or authentication attempt.
    @MainActor
    static func credentialIdentifiersAndValidity(
        for credentials: OAuthCredentials
    ) throws
        -> AppAttestationCredentialIdentifiersAndValidity
    {
        let candidate: UserAccount?
        if let source = appAttestationTestAccountsOverride {
            // This replacement account list is intended for testing only.
            candidate = source.accounts.first { $0.credentials === credentials }
        } else {
            candidate = UserAccountManager.shared.userAccount(for: credentials)
        }

        // Require the same SDK account object and OAuthCredentials object.
        let account = candidate?.credentials === credentials ? candidate : nil
        objc_sync_enter(credentials)
        defer { objc_sync_exit(credentials) }
        guard let domain = credentials.domain, let consumerKey = credentials.clientId else {
            throw InternalAppAttestationRecoveryError
                .invalidRequestIdentifiersOrUnrecognizedSDKCredentials
        }

        // Capture the identifying values while credential setters are
        // excluded.
        let credentialIdentifiers = AppAttestationCredentialIdentifiers(
            domain: domain.lowercased(),
            consumerKey: consumerKey,
            credentialsIdentifier: credentials.identifier
        )
        guard validSalesforceAppAttestationCredentialIdentifiers(credentialIdentifiers) else {
            throw InternalAppAttestationRecoveryError
                .invalidRequestIdentifiersOrUnrecognizedSDKCredentials
        }

        // Use an existing account check or the exact active login-attempt
        // check.
        let registered = account.flatMap {
            appAttestationAccountAndLoginAttemptTracker.requestValidityForAccountCredentials(
                account: $0,
                credentials: credentials,
                credentialIdentifiers: credentialIdentifiers
            )
        }
        guard
            let requestValidity = registered
                ?? appAttestationAccountAndLoginAttemptTracker
                .requestValidityForLoginAttemptCredentials(
                    credentials: credentials,
                    credentialIdentifiers: credentialIdentifiers
                )
        else {
            throw InternalAppAttestationRecoveryError
                .invalidRequestIdentifiersOrUnrecognizedSDKCredentials
        }
        return AppAttestationCredentialIdentifiersAndValidity(
            domain: credentialIdentifiers.domain,
            consumerKey: credentialIdentifiers.consumerKey,
            credentialsIdentifier: credentialIdentifiers.credentialsIdentifier,
            requestValidity: requestValidity
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check the original account/attempt before
     internal work
     Malformed identifiers, task cancellation or an invalid
     AppAttestationRequestValidity stop the call before it reaches the internal
     implementation. AppAttestationRequestValidity refers to the original SDK
     account/credentials or authentication attempt, not iOS permission or OAuth
     scopes.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Throws if Salesforce App Attestation identifiers are invalid or the
    /// original SDK request is no longer valid. Propagates task cancellation.
    ///
    /// - Parameter credentialIdentifiersAndValidity: Captured Salesforce
    /// authentication host, OAuth client ID and SDK credential-set identifier,
    /// with their original account or authentication-attempt validity check.
    static func validateCredentialIdentifiersAndRequest(
        _ credentialIdentifiersAndValidity: AppAttestationCredentialIdentifiersAndValidity
    ) throws {
        try Task.checkCancellation()
        guard
            validSalesforceAppAttestationCredentialIdentifiers(
                .init(
                    domain: credentialIdentifiersAndValidity.domain,
                    consumerKey: credentialIdentifiersAndValidity.consumerKey,
                    credentialsIdentifier: credentialIdentifiersAndValidity.credentialsIdentifier
                )
            )
        else {
            throw InternalAppAttestationRecoveryError
                .invalidRequestIdentifiersOrUnrecognizedSDKCredentials
        }

        // Require the original SDK account or login attempt to remain valid.
        try credentialIdentifiersAndValidity.requestValidity.whileRequestIsValid {}
    }

    // MARK: - Mobile SDK Account Tracking

    /*
     TEMPORARY REVIEW WALKTHROUGH: Track an account after ordinary loading or
     saving
     Private Mobile SDK callbacks use this method for an existing account. It
     preserves remembered logout restrictions: loading or saving an account
     does not establish a new successful authentication.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Tracks a saved or loaded Mobile SDK account without establishing a new
    /// authenticated session.
    ///
    /// - Parameter account: Mobile SDK user account associated with the App
    /// Attestation credentials.
    @objc(trackAppAttestationAccountCredentials:)
    static func trackAppAttestationAccountCredentials(_ account: UserAccount) {
        trackAppAttestationAccountCredentials(account, afterSuccessfulAuthentication: false)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Allow a new account check only after a
     still-valid login completes
     Successful authentication may create a new AppAttestationRequestValidity
     for previously logged-out account identifiers. The completing AuthAttempt
     must still be valid when this happens, so a cancelled login cannot make
     the account usable again.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Tracks a Mobile SDK account after successful authentication, provided
    /// its AuthAttempt remains valid.
    ///
    /// - Parameter account: Mobile SDK user account associated with the App
    /// Attestation credentials.
    /// - Parameter attempt: SDK authentication attempt that established the
    /// account credentials.
    @objc(trackAppAttestationAccountAfterAuthentication:attempt:)
    static func trackAppAttestationAccountAfterAuthentication(
        _ account: UserAccount,
        attempt: AuthAttempt
    ) {
        trackAppAttestationAccountCredentials(
            account,
            afterSuccessfulAuthentication: true,
            authenticationValidity: attempt.appAttestationRequestValidity
        )
    }

    // MARK: - Authentication Attempt Tracking

    /*
     TEMPORARY REVIEW WALKTHROUGH: Tie a credential check to its AuthAttempt
     The exact credential object and identifying strings receive a
     AppAttestationRequestValidity that also checks
     AuthAttempt.appAttestationRequestValidity. Changing those strings
     invalidates the old credential check; cancelling the attempt invalidates
     all checks created for that attempt.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Tracks the exact OAuthCredentials object for an active Mobile SDK
    /// authentication attempt.
    ///
    /// - Parameter attempt: SDK authentication attempt associated with the
    /// supplied credentials.
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    @objc(trackAppAttestationLoginAttemptCredentials:credentials:)
    static func trackAppAttestationLoginAttemptCredentials(
        _ attempt: AuthAttempt,
        credentials: OAuthCredentials
    ) {
        objc_sync_enter(credentials)
        defer { objc_sync_exit(credentials) }

        // Track the exact credential object and values for this login attempt.
        let credentialIdentifiers = appAttestationCredentialIdentifiers(credentials)
        appAttestationAccountAndLoginAttemptTracker.trackCredentials(
            account: attempt,
            credentials: credentials,
            credentialIdentifiers: credentialIdentifiers,
            eligible: validSalesforceAppAttestationCredentialIdentifiers(credentialIdentifiers),
            isLoginAttempt: true,
            parent: attempt.appAttestationRequestValidity
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Track the existing native-login attempt and
     its credentials
     The native authentication attempt object identifies which exact
     credentials may request App Attestation work. Native-login callbacks
     invalidate that object's AppAttestationRequestValidity when the attempt is
     abandoned or replaced.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Tracks the exact OAuthCredentials object for an active Mobile SDK
    /// Native Login attempt.
    ///
    /// - Parameter attempt: UUID object identifying the native login attempt
    /// associated with these credentials.
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    @objc(trackAppAttestationNativeLoginAttemptCredentials:credentials:)
    static func trackAppAttestationNativeLoginAttemptCredentials(
        _ attempt: NSUUID,
        credentials: OAuthCredentials
    ) {
        objc_sync_enter(credentials)
        defer { objc_sync_exit(credentials) }

        // Track the exact credential object and values for this login attempt.
        let credentialIdentifiers = appAttestationCredentialIdentifiers(credentials)
        appAttestationAccountAndLoginAttemptTracker.trackCredentials(
            account: attempt,
            credentials: credentials,
            credentialIdentifiers: credentialIdentifiers,
            eligible: validSalesforceAppAttestationCredentialIdentifiers(credentialIdentifiers),
            isLoginAttempt: true
        )
    }

    // MARK: - Invalidation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Cancel this attempt's check without logging
     an account out
     An abandoned or replaced authentication attempt loses its
     AppAttestationRequestValidity. This does not add unrelated authenticated
     account identifiers to the remembered logout set.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Invalidates App Attestation checks for this authentication attempt
    /// without marking an unrelated authenticated account as logged out.
    ///
    /// - Parameter attempt: SDK authentication-attempt object or native-login
    /// attempt UUID whose App Attestation checks are invalidated.
    @objc(invalidateAppAttestationLoginAttempt:)
    static func invalidateAppAttestationLoginAttempt(_ attempt: NSObject) {
        appAttestationAccountAndLoginAttemptTracker.invalidate(
            account: attempt,
            rememberingLogout: false
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate the previous check before a
     Salesforce or SDK identifier changes
     Setters notify this method before changing the Salesforce authentication
     host, configured Salesforce OAuth client ID or Mobile SDK identifier for
     these credentials. Saved App Attest key identifiers and unfinished
     Salesforce requests remain intact; only the old credential check becomes
     invalid.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Invalidates App Attestation checks for the supplied OAuthCredentials
    /// object.
    ///
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    @objc(invalidateAppAttestationCredentialChecks:)
    static func invalidateAppAttestationCredentialChecks(_ credentials: OAuthCredentials) {
        appAttestationAccountAndLoginAttemptTracker.invalidate(credentials: credentials)
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate checks issued for an account
     object being replaced
     Replacing or reloading an account ends its previous
     AppAttestationRequestValidity without declaring logout. The replacement
     may get a different valid check, but anything retaining the old one
     continues to fail.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Invalidates App Attestation checks for the supplied Mobile SDK account
    /// without recording a logout.
    ///
    /// - Parameter account: Mobile SDK user account associated with the App
    /// Attestation credentials.
    @objc(invalidateAppAttestationAccountObject:)
    static func invalidateAppAttestationAccountObject(_ account: UserAccount) {
        appAttestationAccountAndLoginAttemptTracker.invalidate(
            account: account,
            rememberingLogout: false
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Remember this account's Salesforce and SDK
     identifiers after logout
     We invalidate its AppAttestationRequestValidity and remember the
     Salesforce authentication host, configured OAuth app client ID and Mobile
     SDK identifier for these credentials. Ordinary save/reload cannot clear
     the restriction; a valid successful authentication can establish a new
     account relationship.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Invalidates App Attestation checks and records the supplied Mobile SDK
    /// account as logged out.
    ///
    /// - Parameter account: Mobile SDK user account associated with the App
    /// Attestation credentials.
    @objc(invalidateAppAttestationAccountAndRememberLogout:)
    static func invalidateAppAttestationAccountAndRememberLogout(_ account: UserAccount) {
        appAttestationAccountAndLoginAttemptTracker.invalidate(account: account)
    }

    // MARK: - Credential Helpers

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read the account's Salesforce and Mobile SDK
     identifiers together
     While credential-object synchronization is held, we read the Salesforce
     authentication host, Salesforce OAuth app client ID and Mobile SDK
     identifier for these credentials. Only a logged-in, nondeleted account
     with valid input can be tracked. Final-write AppAttestationRequestValidity
     closures never look accounts up.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Updates App Attestation tracking for a Mobile SDK account,
    /// distinguishing ordinary account persistence from successful
    /// authentication.
    ///
    /// - Parameter account: Mobile SDK user account associated with the App
    /// Attestation credentials.
    /// - Parameter afterSuccessfulAuthentication: Whether these credentials
    /// have just completed successful Mobile SDK authentication.
    /// - Parameter authenticationValidity: Validity check required while
    /// recording the successfully authenticated Mobile SDK account, or nil
    /// when none is supplied.
    private static func trackAppAttestationAccountCredentials(
        _ account: UserAccount,
        afterSuccessfulAuthentication: Bool,
        authenticationValidity: AppAttestationRequestValidity? = nil
    ) {
        let credentials = account.credentials
        objc_sync_enter(credentials)
        defer { objc_sync_exit(credentials) }

        // Compare one synchronized snapshot of the SDK credential identifiers.
        let credentialIdentifiers = appAttestationCredentialIdentifiers(credentials)
        appAttestationAccountAndLoginAttemptTracker.trackCredentials(
            account: account,
            credentials: credentials,
            credentialIdentifiers: credentialIdentifiers,
            eligible: account.loginState == .loggedIn && !account.isUserDeleted
                && validSalesforceAppAttestationCredentialIdentifiers(credentialIdentifiers),
            afterSuccessfulAuthentication: afterSuccessfulAuthentication,
            authenticationValidity: authenticationValidity
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read identifying Salesforce and SDK values
     without OAuth tokens
     The Salesforce authentication host is lowercased. The Salesforce OAuth app
     client ID and Mobile SDK identifier for this credential set keep exact
     text. These values match the original account or login attempt; access and
     refresh tokens are not read.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the Salesforce authentication host, Salesforce OAuth client ID
    /// and Mobile SDK credential identifier for the supplied credentials.
    ///
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    ///
    /// - Returns: The lowercased Salesforce authentication host, Salesforce
    /// OAuth client ID and case-sensitive Mobile SDK credential-set
    /// identifier. Missing host or client ID values become empty strings.
    ///
    /// Intended for use by AppAttestation only.
    static func appAttestationCredentialIdentifiers(
        _ credentials: OAuthCredentials
    ) -> AppAttestationCredentialIdentifiers {
        .init(
            domain: credentials.domain?.lowercased() ?? "",
            consumerKey: credentials.clientId ?? "",
            credentialsIdentifier: credentials.identifier
        )
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Validate the Salesforce authentication host
     and both kinds of credential identifiers
     The Salesforce authentication host must be a lowercased DNS host outside
     shared login pools, without a URL path or user-info syntax. The configured
     Salesforce OAuth app client ID and the Mobile SDK identifier for its
     credential set must both be nonempty.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Indicates whether the Salesforce authentication host, Salesforce OAuth
    /// client ID and Mobile SDK credential identifier satisfy App
    /// Attestation's requirements.
    ///
    /// - Parameter credentialIdentifiers: Salesforce authentication host,
    /// OAuth client ID and Mobile SDK credential-set identifier captured from
    /// the credentials.
    ///
    /// - Returns: `true` for a lowercase host with valid ASCII labels outside
    /// shared Salesforce login pools and nonempty Salesforce OAuth client and
    /// Mobile SDK credential-set identifiers; otherwise `false`.
    ///
    /// Intended for use by AppAttestation only.
    static func validSalesforceAppAttestationCredentialIdentifiers(
        _ credentialIdentifiers: AppAttestationCredentialIdentifiers
    ) -> Bool {
        let domain = credentialIdentifiers.domain
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)

        // Accept a hostname outside Salesforce login pools and nonempty
        // credential identifiers.
        return !domain.isEmpty && domain == domain.lowercased()
            && domain.utf8.allSatisfy {
                (97...122).contains($0) || (48...57).contains($0)
                    || $0 == 45 || $0 == 46
            }
            && labels.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-") }
            && ![
                kSFOAuthProductionLoginURL, kSFOAuthSandboxLoginURL,
                kSFOAuthWelcomeLoginURL
            ].contains(domain)
            && !credentialIdentifiers.consumerKey.isEmpty
            && !credentialIdentifiers.credentialsIdentifier.isEmpty
    }

    // MARK: - Shared Tracker

    /*
     TEMPORARY REVIEW WALKTHROUGH: Share account tracking while isolating test
     substitutes
     AppAttestationAccountAndLoginAttemptTracker tracks the exact SDK
     account/credentials and authentication-attempt relationships used for App
     Attestation. Task-local overrides let each test supply its own account
     list or App Attestation Coordinator without replacing the shared
     production implementation. These task-local substitutes are intended for
     testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Shared App Attestation account and authentication-attempt tracker.
    ///
    /// Intended for use by AppAttestation only.
    static let appAttestationAccountAndLoginAttemptTracker = AppAttestationAccountAndLoginAttemptTracker()
}
