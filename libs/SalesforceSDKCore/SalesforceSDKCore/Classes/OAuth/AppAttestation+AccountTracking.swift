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

    /// Tracks a saved or loaded Mobile SDK account without establishing a new
    /// authenticated session.
    ///
    /// - Parameter account: Mobile SDK user account associated with the App
    /// Attestation credentials.
    @objc(trackAppAttestationAccountCredentials:)
    static func trackAppAttestationAccountCredentials(_ account: UserAccount) {
        trackAppAttestationAccountCredentials(account, afterSuccessfulAuthentication: false)
    }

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

    /// Invalidates App Attestation checks for the supplied OAuthCredentials
    /// object.
    ///
    /// - Parameter credentials: Exact OAuthCredentials object for the Mobile
    /// SDK account or authentication attempt.
    @objc(invalidateAppAttestationCredentialChecks:)
    static func invalidateAppAttestationCredentialChecks(_ credentials: OAuthCredentials) {
        appAttestationAccountAndLoginAttemptTracker.invalidate(credentials: credentials)
    }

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

    /// Shared App Attestation account and authentication-attempt tracker.
    ///
    /// Intended for use by AppAttestation only.
    static let appAttestationAccountAndLoginAttemptTracker = AppAttestationAccountAndLoginAttemptTracker()
}
