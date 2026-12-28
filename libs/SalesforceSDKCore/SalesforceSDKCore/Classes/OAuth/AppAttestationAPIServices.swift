//
//  AppAttestationAPIServices.swift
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

/*
 TEMPORARY REVIEW WALKTHROUGH: Group Salesforce App Attestation requests
 Functions for Salesforce App Attestation challenge and key-registration
 requests. The production defaults remain beside their declarations. Controlled
 tests supply replacements. Replacing these functions is intended for testing
 purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Functions for Salesforce App Attestation challenge and key-registration
/// requests. Production implementations are provided by default. Replacing
/// these functions is intended for testing purposes only.
struct AppAttestationAPIServices {
    // MARK: - Service Functions

    /*
     TEMPORARY REVIEW WALKTHROUGH: Request a challenge from the intended
     Salesforce authentication host
     The request uses the saved authentication host, the configured Salesforce
     OAuth app's client ID and the Mobile SDK device identifier. The Salesforce
     response is challenge text later hashed for Apple attestKey or
     generateSalesforceAttestationParameter, not an Apple assertion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns Salesforce challenge text for the supplied authentication host,
    /// Salesforce OAuth client ID and Mobile SDK device identifier.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host and OAuth client ID for the Salesforce
    /// challenge request.
    ///
    /// - Returns: The Salesforce response text used as the App Attestation
    /// challenge. An empty response produces an empty string.
    var requestSalesforceChallenge:
        (AppAttestation.AppAttestationRequestIdentifiers) async throws -> String = {
            requestIdentifiers in
            try await AppAttestationAPIServices.requestChallengeFromSalesforce(
                domain: requestIdentifiers.domain,
                consumerKey: requestIdentifiers.consumerKey,
                attestationId: requestIdentifiers.attestationId
            )
        }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Register the App Attest key with the
     intended Salesforce host and OAuth app
     Mobile SDK sends the Apple key identifier and attestation object to the
     saved Salesforce authentication host. The request includes the Salesforce
     OAuth app client ID as consumerKey and the SDK device identifier as
     attestationId. Confirmed acceptance must be saved before local completion.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Registers the supplied Apple App Attest key with Salesforce using its
    /// request identifiers and base64-encoded Apple attestation object.
    /// Successful completion confirms Salesforce acceptance.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host and OAuth client ID for registering the
    /// key with Salesforce.
    /// - Parameter appAttestKeyIdentifier: Identifier of the Apple App Attest
    /// key used for this operation.
    /// - Parameter base64AppleAttestationObject: Base64-encoded Apple
    /// attestation object for registering the App Attest key with Salesforce.
    var registerAppAttestKeyWithSalesforce:
        (AppAttestation.AppAttestationRequestIdentifiers, String, String) async throws -> Void =
            { requestIdentifiers, appAttestKeyIdentifier, base64AppleAttestationObject in
                try await AppAttestationAPIServices.registerKeyWithSalesforce(
                    keyId: appAttestKeyIdentifier,
                    consumerKey: requestIdentifiers.consumerKey,
                    attestationId: requestIdentifiers.attestationId,
                    attestationObject: base64AppleAttestationObject,
                    domain: requestIdentifiers.domain
                )
            }

    // MARK: - Salesforce Request Helpers

    // Requests a challenge from https://<domain>/mobile/attest/challenge
    /*
     TEMPORARY REVIEW WALKTHROUGH: Ask Salesforce for challenge text for this
     configured OAuth app
     Mobile SDK sends the configured Salesforce OAuth app's client ID as
     consumerKey and its device identifier as attestationId to
     /mobile/attest/challenge on the authentication host. No OAuth access token
     is required; the returned text is later hashed for Apple App Attest.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private static func requestChallengeFromSalesforce(domain: String, consumerKey: String, attestationId: String) async throws -> String {
        let params = ["consumerKey": consumerKey, "attestationId": attestationId]
        let request = RestRequest(method: .GET, baseURL: "https://\(domain)", path: "/mobile/attest/challenge", queryParams: params)
        request.endpoint = ""
        request.requiresAuthentication = false
        let response = try await RestClient.sharedGlobal.send(request: request)
        return response.asString()
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Send the App Attest key identifier and Apple
     attestation object to Salesforce
     Mobile SDK form-encodes the Apple key identifier and Apple attestation
     object for /mobile/attest/registerkey. This registers the App Attest key
     with Salesforce. A later OAuth token request instead uses an Apple
     assertion inside the Mobile SDK attestation wrapper.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    private static func registerKeyWithSalesforce(keyId: String, consumerKey: String, attestationId: String, attestationObject: String, domain: String) async throws {
        let requestBody = "consumerKey=\(consumerKey.sfsdk_stringByURLEncoding())&attestationId=\(attestationId.sfsdk_stringByURLEncoding())&keyIdentifier=\(keyId.sfsdk_stringByURLEncoding())&attestationObject=\(attestationObject.sfsdk_stringByURLEncoding())"
        let request = RestRequest(method: .POST, baseURL: "https://\(domain)", path: "/mobile/attest/registerkey", queryParams: nil)
        request.endpoint = ""
        request.requiresAuthentication = false
        request.setCustomRequestBodyString(requestBody, contentType: kHttpPostContentType)

        _ = try await RestClient.sharedGlobal.send(request: request)
    }
}
