//
//  AppAttestationCoordinator+AttestationParameter.swift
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

import DeviceCheck
import Foundation

extension AppAttestationCoordinator {

    // MARK: - Salesforce Attestation Parameter Generation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Make an Apple assertion from a new
     Salesforce challenge
     Mobile SDK fetches a Salesforce challenge, hashes it and passes the hash
     to Apple generateAssertion using the App Attest key Salesforce accepted.
     It then encodes the Apple assertion in the Mobile SDK wrapper. Changed
     account/request or saved-key data blocks the result.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns a fresh Salesforce attestation parameter for the supplied
    /// accepted App Attest key. Throws if the original request or expected
    /// saved data no longer matches.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    /// - Parameter key: Identifier of the Apple App Attest key Salesforce has
    /// accepted for assertion generation.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    /// - Parameter expectedSavedKeyAndRegistrationData: Expected details of
    /// the App Attest key Salesforce accepted and any unfinished attempt to
    /// register an App Attest key with Salesforce.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge.
    ///
    /// Intended for use by AppAttestationCoordinator only. Passing nil for
    /// requestValidity or expectedSavedKeyAndRegistrationData is intended for
    /// testing purposes only.
    func freshSalesforceAttestationParameter(
        for requestIdentifiers: AppAttestation.AppAttestationRequestIdentifiers,
        key: String,
        isOriginalRequestValid: @MainActor () -> Bool,
        requestValidity: AppAttestation.AppAttestationRequestValidity?,
        expectedSavedKeyAndRegistrationData: SavedAppAttestationData? = nil
    ) async throws -> String {
        try await validateOriginalAppAttestationRequest(isOriginalRequestValid)

        // Get a fresh Salesforce challenge for this assertion.
        failedRequestStep = .requestingSalesforceChallenge
        let challenge = try await apiServices.requestSalesforceChallenge(requestIdentifiers)
        try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
        if let expectedSavedKeyAndRegistrationData {
            try requireUnchangedSavedAppAttestationData(
                expectedSavedKeyAndRegistrationData,
                for: requestIdentifiers
            )
        }
        guard !challenge.isEmpty else {
            throw InternalAppAttestationRecoveryError
                .salesforceChallengeRequestOrValidationFailed
        }
        let hash = try Self.sha256(of: challenge)

        // Ask Apple for an assertion using the accepted App Attest key and
        // challenge hash.
        failedRequestStep = .generatingAppleAssertion
        let assertion: Data
        do {
            assertion = try await appleAppAttestServices.generateAppleAssertion(key, hash)
        } catch {
            try AppAttestation.preserveCancellation(error)
            /*
             TEMPORARY REVIEW WALKTHROUGH: Remember that Apple rejected a
             previously accepted App Attest key
             When Apple returns invalidKey, only the matching saved App Attest
             key is marked unusable, and only while the original account or
             attempt remains valid. A later call cannot silently generate
             another key.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            if let dcError = error as? DCError, dcError.code == .invalidKey {
                try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
                try whileRequestIsValid(requestValidity) {
                    if var item = try keychainServices.readSalesforceAcceptedAppAttestKey?(),
                        item.attestationId == requestIdentifiers.attestationId, item.keyId == key
                    {
                        item.unusable = true
                        try saveAcceptedAppAttestKeyIdentifier(item)
                    }
                }
            }
            throw error
        }
        try await validateOriginalAppAttestationRequest(isOriginalRequestValid)
        if let expectedSavedKeyAndRegistrationData {
            try requireUnchangedSavedAppAttestationData(
                expectedSavedKeyAndRegistrationData,
                for: requestIdentifiers
            )
        }
        guard !assertion.isEmpty else {
            throw InternalAppAttestationRecoveryError
                .appleResultOrSavedAppAttestDataInvalidForRequest
        }

        // Wrap the Apple assertion with the Mobile SDK device ID for
        // Salesforce.
        let object = AppAttestation.AttestationObject(
            attestationId: requestIdentifiers.attestationId,
            attestationData: assertion.base64EncodedString()
        )
        return try whileRequestIsValid(requestValidity) {
            try Task.checkCancellation()
            return try JSONEncoder().encode(object).base64EncodedString()
        }
    }
}
