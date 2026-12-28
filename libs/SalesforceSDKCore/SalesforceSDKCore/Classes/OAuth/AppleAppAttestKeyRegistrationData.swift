//
//  AppleAppAttestKeyRegistrationData.swift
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
    // MARK: - Accepted App Attest Key Data

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep existing saved App Attest key data
     readable
     The saved Mobile SDK device identifier and Apple App Attest key identifier
     keep their original format. Optional fields identify the attempt that
     registered this key with Salesforce, its account/request identifiers, and
     whether Apple has rejected the key. The Apple key remains shared by this
     app on this device. The Swift registrationRequestIdentifiers property
     keeps the saved JSON field name registrationContext.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Keychain data identifying an App Attest key Salesforce accepted. It
    /// stores identifiers and acceptance details, never the Apple private key.
    struct AttestationKeychainItem: Codable, Equatable, Sendable {
        /// Mobile SDK device identifier paired with this accepted App Attest
        /// key identifier.
        let attestationId: String

        /// Apple App Attest key identifier accepted by Salesforce.
        let keyId: String

        /// Identifier of the attempt that registered this Apple App Attest key
        /// with Salesforce, or nil when not recorded.
        var registrationOperation: UUID? = nil

        /// Request identifiers for the completed attempt to register this
        /// Apple App Attest key with Salesforce, or nil when not recorded.
        var registrationRequestIdentifiers: AppAttestationRequestIdentifiers? = nil

        /// Indicates whether Apple reported invalidKey for this App Attest
        /// key; nil when no rejection status is recorded.
        var unusable: Bool? = nil

        // Keep the JSON field names used by saved Salesforce key-acceptance
        // data.
        /// JSON keys for saved Salesforce acceptance details of an Apple App
        /// Attest key.
        private enum CodingKeys: String, CodingKey {
            case attestationId, keyId, registrationOperation, unusable
            case registrationRequestIdentifiers = "registrationContext"
        }
    }

    // MARK: - Salesforce App Attestation Request Identifiers

    /*
     TEMPORARY REVIEW WALKTHROUGH: Identify the Salesforce host, OAuth app and
     Mobile SDK credentials for this attempt
     AppAttestationRequestIdentifiers saves the SDK device identifier,
     authentication host (OAuthCredentials.domain), configured Salesforce OAuth
     app client ID (clientId) and optional Mobile SDK identifier for these
     credentials (identifier). The host is lowercased; the client ID and
     credential identifier are compared as exact text.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Mobile SDK device and credential identifiers, Salesforce authentication
    /// host and Salesforce OAuth client ID for an App Attestation request.
    struct AppAttestationRequestIdentifiers: Codable, Equatable, Sendable {
        /// Mobile SDK device identifier for this request; distinct from the
        /// Apple App Attest key identifier and registration-attempt UUID.
        let attestationId: String

        /// Salesforce authentication host corresponding to
        /// OAuthCredentials.domain, lowercased and without a URL scheme or
        /// path.
        let domain: String

        /// Salesforce OAuth client ID corresponding to
        /// OAuthCredentials.clientId for the configured External Client App or
        /// legacy Connected App.
        let consumerKey: String

        /// Case-sensitive Mobile SDK credential-set identifier corresponding
        /// to OAuthCredentials.identifier, or nil for an account-less request.
        let credentialsIdentifier: String?

        // MARK: - Initialization

        /// Creates Salesforce App Attestation request identifiers with a
        /// lowercased Salesforce authentication host.
        ///
        /// - Parameter attestationId: Mobile SDK device identifier associated
        /// with this App Attestation request; this is distinct from an Apple
        /// App Attest key identifier.
        /// - Parameter domain: Salesforce authentication host without a URL
        /// scheme or path.
        /// - Parameter consumerKey: Salesforce OAuth client ID for the
        /// configured External Client App or legacy Connected App.
        /// - Parameter credentialsIdentifier: Mobile SDK credential-set
        /// identifier from OAuthCredentials.identifier, or nil for a request
        /// without SDK credentials.
        init(
            attestationId: String,
            domain: String,
            consumerKey: String,
            credentialsIdentifier: String?
        ) {
            self.attestationId = attestationId
            self.domain = domain.lowercased()
            self.consumerKey = consumerKey
            self.credentialsIdentifier = credentialsIdentifier
        }

        /// JSON keys for Salesforce App Attestation request identifiers.
        private enum CodingKeys: String, CodingKey {
            case attestationId, domain, consumerKey, credentialsIdentifier
        }

        // MARK: - Decoding

        /*
         TEMPORARY REVIEW WALKTHROUGH: Compare restored Salesforce
         authentication hosts consistently
         JSON decoding uses AppAttestationRequestIdentifiers's normal
         initializer, lowercasing the Salesforce authentication host. The
         configured Salesforce OAuth client ID and Mobile SDK identifier for
         these credentials retain their original text.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Decodes Salesforce App Attestation request identifiers with a
        /// lowercased Salesforce authentication host.
        ///
        /// - Parameter decoder: Decoder containing saved Salesforce App
        /// Attestation request identifiers.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                attestationId: try values.decode(String.self, forKey: .attestationId),
                domain: try values.decode(String.self, forKey: .domain),
                consumerKey: try values.decode(String.self, forKey: .consumerKey),
                credentialsIdentifier: try values.decodeIfPresent(
                    String.self,
                    forKey: .credentialsIdentifier
                )
            )
        }
    }

    // MARK: - Pending App Attest Key Registration with Salesforce

    /*
     TEMPORARY REVIEW WALKTHROUGH: Save progress while registering an App
     Attest key with Salesforce
     PendingAppleAppAttestKeyRegistration saves the account/request
     identifiers, attempt UUID, Apple App Attest key identifier and exact
     Salesforce challenge hash when available. The saved step describes
     confirmed progress. A missing result never means an Apple or Salesforce
     request can safely be repeated. The Swift requestIdentifiers property
     keeps the saved JSON field name context.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Saved progress for registering an App Attest key with Salesforce,
    /// including request identifiers and any Apple key/challenge data already
    /// obtained. Unknown results remain saved rather than implying another
    /// request is safe.
    struct PendingAppleAppAttestKeyRegistration: Codable, Equatable, Sendable {
        /// Saved step in generating the App Attest key, obtaining Apple's
        /// attestation object, registering that key with Salesforce, or
        /// completing local storage. Steps marking a started request do not
        /// imply its result is known.
        enum SavedStep: String, Codable, Sendable {
            /// The Apple App Attest key-generation step has no saved,
            /// confirmed result.
            case generatingAppleAppAttestKey = "generatingKey"

            /// The Apple App Attest key identifier is saved, but no Salesforce
            /// challenge hash is saved.
            case appleAppAttestKeyIdentifierSaved = "keyCreated"

            /// The Apple App Attest key identifier and exact Salesforce
            /// challenge hash are saved.
            case appleAppAttestKeyAndSalesforceChallengeHashSaved = "prepared"

            /// The Apple attestKey step has no saved, confirmed result for the
            /// saved key and challenge hash.
            case requestingAppleAttestationObject = "attesting"

            /// Apple attestKey returned serverUnavailable for the saved key
            /// and challenge hash.
            case appleAttestationServerUnavailable = "awaitingApple"

            /// The Apple attestation object is saved, but Salesforce
            /// acceptance of the key is not confirmed.
            case appleAttestationObjectSaved = "attested"

            /// The request to register the Apple App Attest key with
            /// Salesforce has no saved, confirmed result.
            case registeringAppAttestKeyWithSalesforce = "registering"

            /// Salesforce acceptance of the App Attest key is saved; local
            /// completion may remain.
            case salesforceAppAttestKeyAcceptanceSaved = "serverRegistered"

            /// Apple reported invalidKey for the saved App Attest key.
            case appleAppAttestKeyRejected = "unusable"

            /// The request to register the Apple App Attest key with
            /// Salesforce is locally invalid.
            case appAttestKeyRequestToSalesforceInvalid = "registrationRejected"
        }

        // MARK: - Saved Fields

        /// Saved-data format version. Versions 1 and 2 are supported; new
        /// saves use version 2.
        var schemaVersion = 2

        /// Revision number identifying a change to this saved attempt to
        /// register an Apple App Attest key with Salesforce.
        var revision = 0

        /// SDK device, Salesforce authentication host, Salesforce OAuth client
        /// ID and optional Mobile SDK credential identifier belonging to this
        /// attempt.
        let requestIdentifiers: AppAttestationRequestIdentifiers

        /// UUID identifying this attempt to generate and attest an App Attest
        /// key and register it with Salesforce; not an Apple key identifier or
        /// Salesforce user ID.
        let attemptId: UUID

        /// Apple App Attest key identifier, or nil while the result of key
        /// generation is unknown.
        var keyId: String?

        /// SHA-256 hash of the UTF-8 Salesforce challenge for Apple attestKey,
        /// or nil before a challenge is available.
        var clientDataHash: Data?

        /// Last saved step or started request in this attempt to register an
        /// Apple App Attest key with Salesforce.
        var phase: SavedStep = .appleAppAttestKeyAndSalesforceChallengeHashSaved

        /// Raw Apple attestation object from attestKey, retained until
        /// Salesforce confirms key acceptance. This is not an Apple assertion
        /// or Mobile SDK JSON wrapper.
        var attestation: Data?

        // Keep the JSON field names used by saved attempts to register a key.
        /// JSON keys for a saved attempt to register an Apple App Attest key
        /// with Salesforce.
        private enum CodingKeys: String, CodingKey {
            case schemaVersion, revision, attemptId, keyId, clientDataHash, phase, attestation
            case requestIdentifiers = "context"
        }

        // MARK: - Progress Changes

        /*
         TEMPORARY REVIEW WALKTHROUGH: Increase the saved attempt revision
         after each step
         Each change writes schema 2 and increments the revision number for
         this attempt to register an App Attest key with Salesforce. A late
         result cannot overwrite data with a different revision. Reaching the
         integer limit fails rather than reusing an old number.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Updates the step, saved-data format version and revision of this
        /// attempt to register an Apple App Attest key with Salesforce. Throws
        /// if the revision cannot be increased.
        ///
        /// - Parameter phase: Next saved step in registering an Apple App
        /// Attest key with Salesforce.
        mutating func advance(to phase: SavedStep) throws {
            guard revision < Int.max else {
                throw InternalAppAttestationError
                    .appAttestKeyRegistrationWithSalesforceCannotContinue
            }

            // Update the saved format, step and revision for the next write.
            schemaVersion = 2
            self.phase = phase
            revision += 1
        }

        // MARK: - Saved-Data Validation

        /*
         TEMPORARY REVIEW WALKTHROUGH: Check that saved App Attest attempt data
         fits its step
         The pending-attempt decoder accepts schema versions 1 and 2. Version 2
         can record an Apple key-generation request before it returns, and a
         returned key before Salesforce supplies a challenge. Later steps
         require the actual challenge hash and Apple attestation object where
         applicable.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        /// Indicates whether the saved format version and required fields are
        /// valid for the saved step.
        var hasValidShape: Bool {
            guard [1, 2].contains(schemaVersion), revision >= 0 else {
                return false
            }

            // Key generation may be saved before Apple returns a key
            // identifier.
            if phase == .generatingAppleAppAttestKey {
                return schemaVersion == 2 && keyId == nil && clientDataHash == nil
                    && attestation == nil
            }

            // Later steps require the saved Apple App Attest key identifier.
            guard let keyId, !keyId.isEmpty else {
                return false
            }
            if phase == .appleAppAttestKeyIdentifierSaved {
                return schemaVersion == 2 && clientDataHash == nil && attestation == nil
            }

            // After the key-only step, require the exact Salesforce challenge
            // hash.
            guard let clientDataHash, clientDataHash.count == 32 else {
                return false
            }

            // Check whether this saved step requires an Apple attestation
            // object.
            switch phase {
            case .appleAttestationObjectSaved, .registeringAppAttestKeyWithSalesforce:
                return attestation?.isEmpty == false
            case .appleAppAttestKeyAndSalesforceChallengeHashSaved,
                .requestingAppleAttestationObject, .appleAttestationServerUnavailable,
                .salesforceAppAttestKeyAcceptanceSaved:
                return attestation == nil
            case .appleAppAttestKeyRejected, .appAttestKeyRequestToSalesforceInvalid:
                return schemaVersion == 2
            case .generatingAppleAppAttestKey, .appleAppAttestKeyIdentifierSaved: return false
            }
        }
    }

}
