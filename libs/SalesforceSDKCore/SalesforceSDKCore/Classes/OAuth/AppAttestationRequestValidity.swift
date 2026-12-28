//
//  AppAttestationRequestValidity.swift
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
    // MARK: - Credential Identifiers

    /*
     TEMPORARY REVIEW WALKTHROUGH: Group three identifying fields without
     confusing them with OAuth scopes
     AppAttestationCredentialIdentifiers contains the Salesforce authentication
     host, the configured Salesforce OAuth app's client ID and Mobile SDK's
     identifier for the credential set. Changing any field invalidates checks
     for the previous account/request. These are not OAuth access scopes or
     token values.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Salesforce authentication host, Salesforce OAuth client ID and Mobile
    /// SDK credential identifier for one credential set. These identifiers are
    /// distinct from OAuth access scopes.
    struct AppAttestationCredentialIdentifiers: Hashable, Sendable {
        /// Salesforce authentication host corresponding to
        /// OAuthCredentials.domain, lowercased and without a URL scheme or
        /// path.
        let domain: String

        /// Salesforce OAuth client ID corresponding to
        /// OAuthCredentials.clientId for the configured External Client App or
        /// legacy Connected App.
        let consumerKey: String

        /// Case-sensitive Mobile SDK credential-set identifier corresponding
        /// to OAuthCredentials.identifier.
        let credentialsIdentifier: String
    }

    // MARK: - Original Request Validity

    /*
     TEMPORARY REVIEW WALKTHROUGH: Order account invalidation against saving
     the accepted App Attest key identifier
     AppAttestationRequestValidity.isOriginalRequestValid says whether the
     original SDK account/credentials relationship or login attempt remains
     valid. Its NSLock prevents invalidation halfway through saving the
     accepted App Attest key identifier, removing pending-attempt data or
     checking a result. If invalidation runs first, those actions fail. Checks
     created for an AuthAttempt also require that attempt to remain valid.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Tracks whether the original Mobile SDK account and credentials or
    /// authentication attempt remain valid. Invalidation is permanent. Checks
    /// associated with an AuthAttempt also require that attempt to remain
    /// valid.
    final class AppAttestationRequestValidity: @unchecked Sendable {

        // MARK: - Initialization

        /// Creates an original-request validity check, optionally dependent on
        /// an authentication-attempt validity check.
        ///
        /// - Parameter parent: Validity check for the authentication attempt
        /// on which this request depends, or nil for an independent check.
        init(parent: AppAttestationRequestValidity? = nil) {
            self.parent = parent
        }

        // MARK: - Validity and Invalidation

        /// Identifier of the required parent authentication-attempt validity
        /// check, or nil if independent.
        var parentValidityIdentifier: UUID? { parent?.validityIdentifier }

        /// True only while this AppAttestationRequestValidity and its required
        /// AuthAttempt parent remain valid.
        var isOriginalRequestValid: Bool { (try? whileRequestIsValid { true }) == true }

        /*
         TEMPORARY REVIEW WALKTHROUGH: Permanently reject later work through
         this AppAttestationRequestValidity
         invalidate sets current to false while holding this
         AppAttestationRequestValidity's NSLock. A later successful login may
         create a new AppAttestationRequestValidity, but cannot make this old
         account or authentication-attempt check valid again.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Permanently invalidates this original SDK request.
        func invalidate() {
            requestValidityLock.lock()
            originalRequestRemainsValid = false
            requestValidityLock.unlock()
        }

        // MARK: - Guarded Actions

        /*
         TEMPORARY REVIEW WALKTHROUGH: Finish the final local check before
         invalidation can proceed
         whileRequestIsValid checks the authentication attempt first when one
         exists, then the account/credentials check. While their NSLocks are
         held, the closure may verify Keychain data or select a result. It
         cannot await Apple/Salesforce or look up accounts during that section.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Performs a synchronous action only while this original SDK request
        /// and any required authentication attempt remain valid.
        ///
        /// - Parameter operation: Synchronous action permitted only while this
        /// request and any required authentication attempt remain valid.
        ///
        /// - Returns: The value returned by `operation`.
        func whileRequestIsValid<T>(_ operation: () throws -> T) throws -> T {
            if let parent {
                return try parent.whileRequestIsValid { try whileThisRequestIsValid(operation) }
            }
            return try whileThisRequestIsValid(operation)
        }

        // MARK: - Private Action Helper

        /*
         TEMPORARY REVIEW WALKTHROUGH: Release this
         AppAttestationRequestValidity's NSLock even after failure
         If current is false, the original account or attempt can no longer run
         the closure. Otherwise the local work runs while invalidation waits.
         defer always releases this NSLock, including when a Keychain check
         throws.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Performs a synchronous action only while this original SDK request
        /// remains valid.
        ///
        /// - Parameter operation: Synchronous action permitted only while this
        /// request remains valid.
        ///
        /// - Returns: The value returned by `operation`.
        private func whileThisRequestIsValid<T>(_ operation: () throws -> T) throws -> T {
            requestValidityLock.lock()
            defer { requestValidityLock.unlock() }
            guard originalRequestRemainsValid else {
                throw InternalAppAttestationRecoveryError
                    .originalRequestInvalidatedOrSavedAppAttestDataChanged
            }

            // Run the synchronous work before another thread can invalidate
            // this check.
            return try operation()
        }

        // MARK: - Stored State

        // Keep account lookup, network calls and suspension outside
        // requestValidityLock and any parent request-validity locks.

        /// Unique identifier for this original-request validity check.
        let validityIdentifier = UUID()

        /// Protects original-request validity and synchronous actions against
        /// concurrent invalidation.
        private let requestValidityLock = NSLock()

        /// Indicates whether this original Mobile SDK account or
        /// authentication-attempt check remains valid. Once false, it cannot
        /// become true again.
        private var originalRequestRemainsValid = true

        /// Required parent authentication-attempt validity check, or nil for
        /// an independent check.
        private let parent: AppAttestationRequestValidity?
    }

    // MARK: - Account and Authentication Attempt Tracking

    /*
     TEMPORARY REVIEW WALKTHROUGH: Track which exact SDK accounts and
     credentials are still valid
     AppAttestationAccountAndLoginAttemptTracker remembers exact
     account/attempt and credential objects without keeping them alive. It
     separately remembers the identifying fields of logged-out accounts, so
     loading or saving equal text cannot act as a new login. Successful
     authentication can establish a new relationship.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Tracks Mobile SDK accounts and authentication attempts with their exact
    /// OAuthCredentials objects and App Attestation validity checks. Logged-
    /// out credential sets remain unavailable until successful authentication.
    final class AppAttestationAccountAndLoginAttemptTracker: @unchecked Sendable {

        // MARK: - Credential Tracking

        /*
         TEMPORARY REVIEW WALKTHROUGH: Replace tracked account/credentials only
         while they are valid
         An unchanged valid relationship is reused. A replacement first
         invalidates the previous AppAttestationRequestValidity. Remembered
         logout requires successful authentication before an ordinary account
         can be used again; an in-progress login also depends on its own
         attempt remaining valid.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Updates App Attestation tracking for the supplied Mobile SDK
        /// account and credentials or authentication attempt. Logged-out
        /// credential sets require successful authentication before tracking
        /// can be renewed.
        ///
        /// - Parameter account: Mobile SDK user account or authentication-
        /// attempt object associated with these credentials.
        /// - Parameter credentials: Exact OAuthCredentials object for the
        /// Mobile SDK account or authentication attempt.
        /// - Parameter credentialIdentifiers: Salesforce authentication host,
        /// OAuth client ID and Mobile SDK credential-set identifier captured
        /// from the credentials.
        /// - Parameter eligible: Whether this Mobile SDK account or
        /// authentication attempt is eligible for Salesforce App Attestation.
        /// - Parameter afterSuccessfulAuthentication: Whether these
        /// credentials have just completed successful Mobile SDK
        /// authentication.
        /// - Parameter isLoginAttempt: Whether these credentials belong to an
        /// active Mobile SDK authentication attempt.
        /// - Parameter parent: Validity check for the authentication attempt
        /// on which this request depends, or nil for an independent check.
        /// - Parameter authenticationValidity: Validity check required while
        /// recording the successfully authenticated Mobile SDK account, or nil
        /// when none is supplied.
        func trackCredentials(
            account: AnyObject,
            credentials: AnyObject,
            credentialIdentifiers: AppAttestationCredentialIdentifiers,
            eligible: Bool,
            afterSuccessfulAuthentication: Bool = false,
            isLoginAttempt: Bool = false,
            parent: AppAttestationRequestValidity? = nil,
            authenticationValidity: AppAttestationRequestValidity? = nil
        ) {
            accountTrackingLock.lock()
            defer { accountTrackingLock.unlock() }
            let previous = accounts.object(forKey: account)

            // End the previous account check if this account is no longer
            // eligible.
            guard eligible else {
                if let previous {
                    loggedOutCredentialIdentifiers.insert(previous.credentialIdentifiers)
                    previous.requestValidity.invalidate()
                }
                return
            }

            // Keep the current check when the same objects, identifiers and
            // parent still match.
            if let previous, previous.credentials === credentials,
                previous.credentialIdentifiers == credentialIdentifiers,
                previous.isLoginAttempt == isLoginAttempt,
                previous.requestValidity.parentValidityIdentifier == parent?.validityIdentifier,
                previous.requestValidity.isOriginalRequestValid
            {
                return
            }

            // Replace the tracked relationship without reviving logged-out
            // credentials.
            let publish = {
                // End the previous account/request check before considering
                // its replacement.
                previous?.requestValidity.invalidate()
                guard
                    afterSuccessfulAuthentication || isLoginAttempt
                        || !self.loggedOutCredentialIdentifiers.contains(credentialIdentifiers)
                else {
                    return
                }
                if afterSuccessfulAuthentication {
                    self.loggedOutCredentialIdentifiers.remove(credentialIdentifiers)
                }
                self.credentials.object(forKey: credentials)?.requestValidity.invalidate()
                let binding = TrackedCredentials(
                    account: account,
                    credentials: credentials,
                    credentialIdentifiers: credentialIdentifiers,
                    isLoginAttempt: isLoginAttempt,
                    parent: parent
                )
                self.accounts.setObject(binding, forKey: account)
                self.credentials.setObject(binding, forKey: credentials)
            }

            // Recheck the required login attempt before recording the
            // replacement.
            if let guardLifetime = authenticationValidity ?? parent {
                _ = try? guardLifetime.whileRequestIsValid(publish)
            } else {
                publish()
            }
        }

        // MARK: - Validity Lookup

        /*
         TEMPORARY REVIEW WALKTHROUGH: Accept only the tracked account and its
         exact credentials
         Both object-identity lookups, the identifying strings and
         AppAttestationRequestValidity must match. Equal text on a copied
         credential object or previous account instance cannot authorize App
         Attestation work for the tracked account.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Returns the valid App Attestation check for the exact Mobile SDK
        /// account and credentials, or nil if no matching valid relationship
        /// is tracked.
        ///
        /// - Parameter account: Mobile SDK user account associated with the
        /// App Attestation credentials.
        /// - Parameter credentials: Exact OAuthCredentials object for the
        /// Mobile SDK account or authentication attempt.
        /// - Parameter credentialIdentifiers: Salesforce authentication host,
        /// OAuth client ID and Mobile SDK credential-set identifier captured
        /// from the credentials.
        ///
        /// - Returns: The validity check for the exact tracked SDK account,
        /// credentials and captured identifiers, or `nil` if no matching valid
        /// relationship remains.
        func requestValidityForAccountCredentials(
            account: AnyObject,
            credentials: AnyObject,
            credentialIdentifiers: AppAttestationCredentialIdentifiers
        )
            -> AppAttestationRequestValidity?
        {
            accountTrackingLock.lock()
            defer { accountTrackingLock.unlock() }

            // Compare the SDK account, its OAuthCredentials object and their
            // captured identifiers under the App Attestation account-tracking
            // lock.
            guard let binding = accounts.object(forKey: account),
                binding.account === account, binding.credentials === credentials,
                self.credentials.object(forKey: credentials) === binding,
                binding.credentialIdentifiers == credentialIdentifiers,
                binding.requestValidity.isOriginalRequestValid
            else {
                return nil
            }
            return binding.requestValidity
        }

        /*
         TEMPORARY REVIEW WALKTHROUGH: Find credentials belonging to an active
         authentication attempt
         The tracked authentication-attempt object must still exist, its exact
         credential object and identifying fields must match, and its
         AppAttestationRequestValidity must remain valid. The currently
         selected account cannot substitute for that attempt.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Returns the valid App Attestation check for the exact credentials
        /// of an active Mobile SDK authentication attempt, or nil if none
        /// matches.
        ///
        /// - Parameter credentials: Exact OAuthCredentials object for the
        /// Mobile SDK account or authentication attempt.
        /// - Parameter credentialIdentifiers: Salesforce authentication host,
        /// OAuth client ID and Mobile SDK credential-set identifier captured
        /// from the credentials.
        ///
        /// - Returns: The validity check for the exact credentials of a
        /// tracked authentication attempt, or `nil` if that attempt or its
        /// credential association is no longer valid.
        func requestValidityForLoginAttemptCredentials(
            credentials: AnyObject,
            credentialIdentifiers: AppAttestationCredentialIdentifiers
        ) -> AppAttestationRequestValidity? {
            accountTrackingLock.lock()
            defer { accountTrackingLock.unlock() }

            // Match the login attempt's OAuthCredentials object and captured
            // identifiers under the App Attestation account-tracking lock.
            guard let binding = self.credentials.object(forKey: credentials),
                binding.isLoginAttempt, binding.account != nil,
                binding.credentials === credentials,
                binding.credentialIdentifiers == credentialIdentifiers,
                binding.requestValidity.isOriginalRequestValid
            else {
                return nil
            }
            return binding.requestValidity
        }

        // MARK: - Invalidation

        /*
         TEMPORARY REVIEW WALKTHROUGH: Invalidate the old credentials check
         before identifying fields change
         Only the exact credential object's AppAttestationRequestValidity is
         invalidated here. Saved progress for registering its App Attest key
         with Salesforce and the Apple key Salesforce already accepted remain
         in Keychain.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Invalidates App Attestation checks for the specified
        /// OAuthCredentials object.
        ///
        /// - Parameter credentials: Credentials object whose issued App
        /// Attestation validity checks are invalidated.
        func invalidate(credentials: AnyObject) {
            accountTrackingLock.lock()
            defer { accountTrackingLock.unlock() }
            self.credentials.object(forKey: credentials)?.requestValidity.invalidate()
        }

        /*
         TEMPORARY REVIEW WALKTHROUGH: Distinguish replacing an account object
         from logging out
         Both invalidate the old AppAttestationRequestValidity. Logout also
         remembers the Salesforce authentication host, configured OAuth app
         client ID and Mobile SDK credential identifier so ordinary reload
         cannot revive that account. Simple object replacement allows a new
         account check without making the old one valid again.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Invalidates App Attestation checks for the supplied Mobile SDK
        /// account or authentication attempt. When rememberingLogout is true,
        /// records its credential identifiers as logged out.
        ///
        /// - Parameter account: Mobile SDK user account associated with the
        /// App Attestation credentials.
        /// - Parameter rememberingLogout: Whether to remember this credential
        /// set as logged out until successful Mobile SDK authentication.
        func invalidate(account: AnyObject, rememberingLogout: Bool = true) {
            accountTrackingLock.lock()
            defer { accountTrackingLock.unlock() }
            if let binding = accounts.object(forKey: account) {
                if rememberingLogout {
                    loggedOutCredentialIdentifiers.insert(binding.credentialIdentifiers)
                }
                binding.requestValidity.invalidate()
            }
        }

        // MARK: - Tracked Credentials

        /*
         TEMPORARY REVIEW WALKTHROUGH: Remember one exact account/attempt and
         credential relationship
         TrackedCredentials keeps weak references to the SDK account or
         authentication attempt and its credential object, plus their
         identifying strings and AppAttestationRequestValidity. A binding for
         an AuthAttempt also depends on that attempt remaining valid.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// A tracked Mobile SDK account or authentication attempt, its exact
        /// OAuthCredentials object, identifying fields and App Attestation
        /// validity check.
        private final class TrackedCredentials {
            /// Mobile SDK account or authentication-attempt object associated
            /// with these credentials.
            weak var account: AnyObject?

            /// Exact OAuthCredentials object for the tracked Mobile SDK
            /// account or authentication attempt.
            weak var credentials: AnyObject?

            /// Salesforce authentication host, Salesforce OAuth client ID and
            /// Mobile SDK credential identifier for the tracked account or
            /// authentication attempt.
            let credentialIdentifiers: AppAttestationCredentialIdentifiers

            /// Original-request validity check for the tracked Mobile SDK
            /// account and credentials or authentication attempt.
            let requestValidity: AppAttestationRequestValidity

            /// Indicates whether these credentials belong to an active
            /// authentication attempt.
            let isLoginAttempt: Bool

            /// Creates a tracked Mobile SDK account or authentication-attempt
            /// credential relationship.
            ///
            /// - Parameter account: Mobile SDK user account or authentication-
            /// attempt object associated with these credentials.
            /// - Parameter credentials: Exact OAuthCredentials object for the
            /// Mobile SDK account or authentication attempt.
            /// - Parameter credentialIdentifiers: Salesforce authentication
            /// host, OAuth client ID and Mobile SDK credential-set identifier
            /// captured from the credentials.
            /// - Parameter isLoginAttempt: Whether these credentials belong to
            /// an active Mobile SDK authentication attempt.
            /// - Parameter parent: Validity check for the authentication
            /// attempt on which this request depends, or nil for an
            /// independent check.
            init(
                account: AnyObject,
                credentials: AnyObject,
                credentialIdentifiers: AppAttestationCredentialIdentifiers,
                isLoginAttempt: Bool,
                parent: AppAttestationRequestValidity?
            ) {
                self.account = account
                self.credentials = credentials
                self.credentialIdentifiers = credentialIdentifiers
                self.isLoginAttempt = isLoginAttempt
                requestValidity = AppAttestationRequestValidity(parent: parent)
            }
        }

        // MARK: - Stored State

        // Read account and credential fields before taking
        // accountTrackingLock. When more than one lock is needed, keep this
        // order: Mobile SDK user account manager, OAuthCredentials object,
        // accountTrackingLock, then parent and child request-validity locks.
        // Keychain-write closures must preserve this order.

        /// Protects tracked App Attestation accounts, authentication attempts,
        /// credentials and logged-out credential identifiers against
        /// concurrent changes.
        private let accountTrackingLock = NSLock()

        /// Mobile SDK credential sets remembered as logged out.
        private var loggedOutCredentialIdentifiers: Set<AppAttestationCredentialIdentifiers> = []

        /// Tracked credentials indexed by their exact Mobile SDK account or
        /// authentication-attempt object.
        private let accounts = NSMapTable<AnyObject, TrackedCredentials>(
            keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

        /// Tracked accounts or authentication attempts indexed by their exact
        /// OAuthCredentials object.
        private let credentials = NSMapTable<AnyObject, TrackedCredentials>(
            keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    }

}

// MARK: - Captured Identifiers and Validity

/*
 TEMPORARY REVIEW WALKTHROUGH: Keep the original account/request identifiers
 without tokens
 This struct carries the captured Salesforce authentication host, OAuth client
 ID, Mobile SDK credential identifier and original-request validity check.
 Swift supplies the initializer that copies those four values. It carries no
 OAuth access token and does not switch to a later selected account.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Identifiers and original-request validity check for a Mobile SDK account
/// and its credentials or an active authentication attempt. Contains no OAuth
/// token and remains associated with the original account or attempt.
struct AppAttestationCredentialIdentifiersAndValidity: Sendable {
    /// Salesforce authentication host corresponding to
    /// OAuthCredentials.domain, lowercased and without a URL scheme or path.
    let domain: String

    /// Salesforce OAuth client ID corresponding to OAuthCredentials.clientId
    /// for the configured External Client App or legacy Connected App.
    let consumerKey: String

    /// Case-sensitive Mobile SDK credential-set identifier corresponding to
    /// OAuthCredentials.identifier.
    let credentialsIdentifier: String

    /// Validity check for the original Mobile SDK account and credentials or
    /// authentication attempt.
    let requestValidity: AppAttestation.AppAttestationRequestValidity
}
