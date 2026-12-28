//
//  AppAttestation.swift
//  SalesforceSDKCore
//
//  Created by Brianna Birman on 1/5/26.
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

import CryptoKit
/*
 TEMPORARY REVIEW WALKTHROUGH: Encode progress for registering an App Attest
 key with Salesforce
 We use Foundation's JSONEncoder and JSONDecoder to convert saved progress for
 registering an Apple App Attest key with Salesforce to and from the bytes
 stored in Keychain.
 END TEMPORARY REVIEW WALKTHROUGH
 */
import Foundation
/*
 TEMPORARY REVIEW WALKTHROUGH: Read the Salesforce host, OAuth client ID and
 SDK credential identifier together
 objc_sync_enter prevents a setter changing the credential object halfway
 through reading it. domain is the Salesforce authentication host, clientId
 identifies the configured Salesforce OAuth app, and identifier identifies this
 Mobile SDK credential set and its Keychain entries when stored.
 END TEMPORARY REVIEW WALKTHROUGH
 */
import ObjectiveC
import DeviceCheck

/*
 TEMPORARY REVIEW WALKTHROUGH: Follow the Apple App Attest data sent to
 Salesforce
 Apple creates an App Attest key, then attestKey produces Apple's attestation
 object for registering that key with Salesforce. Later generateAssertion
 produces a fresh Apple assertion. Mobile SDK wraps it with its device
 identifier for Salesforce's attestation parameter. DPoP uses a separate key
 and header.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Prepares Apple App Attest data for Salesforce App Attestation.
///
/// `registerAppAttestKeyWithSalesforce(for:)` registers an Apple App Attest
/// key with Salesforce. `generateSalesforceAttestationParameter(for:)`
/// prepares the Salesforce attestation parameter using a fresh Apple assertion
/// from a key Salesforce has accepted.
///
/// `attestationIfEnabled(for:consumerKey:)` registers the key with Salesforce
/// when needed and prepares that parameter. It returns nil when disabled,
/// ineligible or unable to complete.
@objc(SFSDKAppAttestation)
public class AppAttestation: NSObject {

    // MARK: - Error Metadata

    /*
     TEMPORARY REVIEW WALKTHROUGH: Expose the App Attestation failure category
     through NSError
     operationErrorCategoryKey is the NSError.userInfo key whose String value
     is retry, actionRequired or failed. Its own documentation below describes
     how explicit-method and existing Salesforce OAuth errors use that value.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Key in NSError.userInfo for the App Attestation failure category
    /// String. Values are "retry", "actionRequired" or "failed" for the
    /// explicit methods. Salesforce App Attestation OAuth errors may also add
    /// "failed" under this key while preserving their original OAuth domain,
    /// code and error string.
    @objc public static let operationErrorCategoryKey = "SFSDKAppAttestationOperationCategory"

    /*
     TEMPORARY REVIEW WALKTHROUGH: Expose the concrete prerequisite through its
     own NSError key
     requiredActionKey names the action String only when the value stored under
     operationErrorCategoryKey is actionRequired. Its separate documentation
     describes AppAttestationRequiredAction.rawValue, including correctDomain
     for the Salesforce authentication host and correctConsumerKey for the
     configured Salesforce OAuth client ID.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Key in NSError.userInfo for the required App Attestation action String.
    /// Present only when the value under operationErrorCategoryKey is
    /// "actionRequired". The action is an
    /// AppAttestationRequiredAction.rawValue, such as "correctDomain" or
    /// "useCurrentAccountCredentials".
    @objc public static let requiredActionKey = "SFSDKAppAttestationRequiredAction"

    // MARK: - Optional Salesforce App Attestation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Prepare the Salesforce attestation parameter
     before login
     This account-less API matches the SDK device identifier, Salesforce
     authentication host and Salesforce OAuth app client ID. Its unfinished App
     Attest attempt has no Mobile SDK credential identifier and cannot be
     continued as another account's saved work.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns an optional Salesforce attestation parameter containing a fresh
    /// Apple assertion and the Mobile SDK device identifier in a base64 JSON
    /// wrapper.
    ///
    /// Registers an Apple App Attest key with Salesforce when necessary.
    /// Returns nil if Mobile SDK's Salesforce App Attestation is disabled,
    /// Apple App Attest is unavailable, the Salesforce authentication host is
    /// ineligible, the Salesforce OAuth client ID is empty, or preparation
    /// fails.
    ///
    /// Does not resume saved attempts associated with a Mobile SDK credential
    /// identifier.
    ///
    /// - Parameter domain: Salesforce authentication host outside shared login
    /// pools, normally from OAuthCredentials.domain. Supply a host such as
    /// example.my.salesforce.com without a URL scheme or path.
    /// - Parameter consumerKey: Salesforce OAuth client ID from
    /// OAuthCredentials.clientId for the configured External Client App or
    /// legacy Connected App.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge. Returns `nil` when App Attestation is ineligible or
    /// preparation cannot complete for the original request.
    @objc
    public static func attestationIfEnabled(
        for domain: String?,
        consumerKey: String?
    ) async -> String? {
        // Select the App Attestation Coordinator for this call.
        let appAttestationCoordinator = selectedAppAttestationCoordinator

        /*
         TEMPORARY REVIEW WALKTHROUGH: Check enablement before preparing the
         optional Salesforce attestation parameter
         Mobile SDK checks appAttestationEnabled and Apple App Attest device
         support before requesting a Salesforce challenge or calling Apple.
         Failure still returns nil. Turning the setting off preserves saved App
         Attest key identifiers and unfinished attempts to register those keys
         with Salesforce.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        // Check UserAccountManager.appAttestationEnabled, Apple App Attest
        // support, the Salesforce authentication host and the Salesforce OAuth
        // client ID.
        let supported = await appAttestationCoordinator.isAppleAppAttestSupported()
        guard
            let domain,
            let consumerKey,
            shouldAttemptAttestation(
                for: domain,
                consumerKey: consumerKey,
                isDeviceSupported: supported
            )
        else {
            return nil
        }

        // Capture the Mobile SDK device ID, Salesforce authentication host
        // and OAuth client ID for this request without SDK credentials.
        let sdkDeviceIdentifier =
            await appAttestationCoordinator.sdkDeviceIdentifier()
        let readCurrentSDKDeviceIdentifier =
            await appAttestationCoordinator.sdkDeviceIdentifierReader()
        let requestIdentifiers = AppAttestationRequestIdentifiers(
            attestationId: sdkDeviceIdentifier,
            domain: domain,
            consumerKey: consumerKey,
            credentialsIdentifier: nil
        )

        // Prepare the Salesforce attestation parameter. Before returning it,
        // recheck the Mobile SDK device ID and this call's validity.
        do {
            let requestValidity = AppAttestationRequestValidity()
            return try await prepareSalesforceAttestationParameter(
                for: requestIdentifiers,
                using: appAttestationCoordinator,
                requestValidity: requestValidity,
                readCurrentSDKDeviceIdentifier: readCurrentSDKDeviceIdentifier,
                isOriginalRequestValid: { true },
                isOriginalRequestValidDuringPreparation: { true }
            )
        } catch {
            // Optional failure leaves the Salesforce attestation parameter
            // absent. Log no Apple assertion or Salesforce response data.
            /*
             TEMPORARY REVIEW WALKTHROUGH: Keep Apple attestation objects,
             assertions and Salesforce responses out of this log
             Optional preparation logs a fixed message and returns nil. It does
             not log an error description that might contain an Apple
             assertion, Apple attestation object or Salesforce response body.
             END TEMPORARY REVIEW WALKTHROUGH
             */
            SFSDKCoreLogger.log(
                AppAttestation.self,
                level: .error,
                message: "Unable to prepare app attestation"
            )
            return nil
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep the Salesforce attestation parameter
     tied to the original account or login attempt
     OAuth callers supply the exact credentials object and a function that
     checks whether the original request is still current. Those checks
     continue across Apple and Salesforce calls. Selecting another account
     cannot redirect the unfinished request.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns an optional Salesforce attestation parameter containing a fresh
    /// Apple assertion and the Mobile SDK device identifier in a base64 JSON
    /// wrapper.
    ///
    /// Registers an Apple App Attest key with Salesforce when necessary.
    /// Returns nil if Mobile SDK's Salesforce App Attestation is disabled,
    /// Apple App Attest is unavailable, the Salesforce authentication host is
    /// ineligible, the Salesforce OAuth client ID is empty, or preparation
    /// fails.
    ///
    /// Returns nil if the original SDK account or authentication attempt is no
    /// longer valid or the request has been replaced.
    ///
    /// - Parameter credentials: Exact SDK credential object for the intended
    /// account or authentication attempt. Its domain is the Salesforce
    /// authentication host, clientId is the Salesforce OAuth client ID and
    /// identifier is the Mobile SDK credential-set identifier.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original login or refresh request remains valid. Returning
    /// false prevents delivery.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge. Returns `nil` when App Attestation is ineligible or
    /// preparation cannot complete for the original request.
    @objc(attestationIfEnabledForCredentials:isOriginalRequestValid:completionHandler:)
    static func attestationIfEnabled(
        for credentials: OAuthCredentials,
        isOriginalRequestValid: @MainActor @escaping () -> Bool
    ) async -> String? {
        // Select the App Attestation Coordinator, then check
        // UserAccountManager.appAttestationEnabled and Apple App Attest
        // support.
        let appAttestationCoordinator = selectedAppAttestationCoordinator
        let supported = await appAttestationCoordinator.isAppleAppAttestSupported()
        let enabled = await MainActor.run {
            objc_sync_enter(credentials)
            defer { objc_sync_exit(credentials) }
            return shouldAttemptAttestation(
                for: credentials.domain?.lowercased(),
                consumerKey: credentials.clientId,
                isDeviceSupported: supported
            )
        }
        guard enabled else {
            return nil
        }

        // Recognize the exact SDK credentials and their original account or
        // login attempt.
        let credentialIdentifiersAndValidity = await MainActor.run {
            () -> AppAttestationCredentialIdentifiersAndValidity? in
            try? credentialIdentifiersAndValidity(for: credentials)
        }
        guard let credentialIdentifiersAndValidity else {
            return nil
        }

        // Capture the Mobile SDK device ID before preparing the Salesforce
        // parameter.
        let sdkDeviceIdentifier = await appAttestationCoordinator.sdkDeviceIdentifier()
        let readCurrentSDKDeviceIdentifier =
            await appAttestationCoordinator.sdkDeviceIdentifierReader()
        let requestIdentifiers = AppAttestationRequestIdentifiers(
            attestationId: sdkDeviceIdentifier,
            domain: credentialIdentifiersAndValidity.domain,
            consumerKey: credentialIdentifiersAndValidity.consumerKey,
            credentialsIdentifier: credentialIdentifiersAndValidity.credentialsIdentifier
        )

        // Prepare the parameter, then recheck the original request before
        // returning it.
        do {
            return try await prepareSalesforceAttestationParameter(
                for: requestIdentifiers,
                using: appAttestationCoordinator,
                requestValidity: credentialIdentifiersAndValidity.requestValidity,
                readCurrentSDKDeviceIdentifier: readCurrentSDKDeviceIdentifier,
                isOriginalRequestValid: isOriginalRequestValid,
                isOriginalRequestValidDuringPreparation: {
                    isOriginalRequestValid()
                        && credentialIdentifiersAndValidity.requestValidity
                            .isOriginalRequestValid
                }
            )
        } catch {
            return nil
        }
    }

    // MARK: - Parameter Preparation and Delivery

    /*
     TEMPORARY REVIEW WALKTHROUGH: Share optional preparation while preserving
     request checks
     The domain/client-ID and exact-credentials overloads share Salesforce
     attestation-parameter preparation. Each supplies its original preparation
     and delivery checks. Exact-credentials preparation also checks the saved
     account or authentication-attempt validity. The overloads retain their own
     eligibility checks and failure logging.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Prepares a Salesforce attestation parameter for the supplied request
    /// identifiers and returns it only while the original request remains
    /// valid. Propagates preparation errors and cancellation.
    ///
    /// - Parameter requestIdentifiers: Mobile SDK device identifier,
    /// Salesforce authentication host, OAuth client ID and optional SDK
    /// credential-set identifier for this request.
    /// - Parameter appAttestationCoordinator: App Attestation Coordinator used
    /// to register Apple App Attest keys with Salesforce and generate fresh
    /// Apple assertions.
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    /// - Parameter readCurrentSDKDeviceIdentifier: Main-actor function
    /// returning the current Mobile SDK device identifier.
    /// - Parameter isOriginalRequestValid: Main-actor check required for final
    /// result delivery.
    /// - Parameter isOriginalRequestValidDuringPreparation: Main-actor check
    /// required while obtaining an Apple App Attest key accepted by Salesforce
    /// and generating a fresh Apple assertion.
    ///
    /// - Returns: A base64-encoded JSON value containing the Mobile SDK device
    /// identifier and a base64-encoded Apple assertion for a fresh Salesforce
    /// challenge.
    private static func prepareSalesforceAttestationParameter(
        for requestIdentifiers: AppAttestationRequestIdentifiers,
        using appAttestationCoordinator: AppAttestationCoordinator,
        requestValidity: AppAttestationRequestValidity,
        readCurrentSDKDeviceIdentifier: @MainActor () -> String,
        isOriginalRequestValid: @MainActor () -> Bool,
        isOriginalRequestValidDuringPreparation: @MainActor () -> Bool
    ) async throws -> String {
        return try await attestationIfCurrent(
            requestValidity: requestValidity,
            isOriginalRequestValid: {
                isOriginalRequestValid()
                    && readCurrentSDKDeviceIdentifier() == requestIdentifiers.attestationId
            }
        ) {
            try await appAttestationCoordinator.attestationObject(
                for: requestIdentifiers,
                isOriginalRequestValid: {
                    isOriginalRequestValidDuringPreparation()
                        && readCurrentSDKDeviceIdentifier() == requestIdentifiers.attestationId
                },
                requestValidity: requestValidity
            )
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check again before returning the Salesforce
     attestation parameter
     After the App Attestation Coordinator prepares the Salesforce attestation
     parameter, Mobile SDK checks task cancellation, the original SDK request
     and whether its SDK account or authentication attempt remains valid. If
     any check fails, the prepared parameter is not returned.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns a prepared Salesforce attestation parameter only while the
    /// original SDK request and associated account or authentication attempt
    /// remain valid. Propagates operation errors and cancellation.
    ///
    /// - Parameter requestValidity: Validity check for the original SDK
    /// account, authentication attempt or independent App Attestation call.
    /// - Parameter isOriginalRequestValid: Main-actor predicate indicating
    /// whether the original App Attestation request may continue.
    /// - Parameter operation: Asynchronous preparation that returns the
    /// Salesforce attestation parameter to validate before delivery.
    ///
    /// - Returns: The Salesforce attestation parameter returned by
    /// `operation`, unchanged, provided the original request and any required
    /// SDK account or authentication attempt remain valid.
    @MainActor
    static func attestationIfCurrent(
        requestValidity: AppAttestationRequestValidity,
        isOriginalRequestValid: @MainActor () -> Bool,
        operation: @MainActor () async throws -> String
    ) async throws -> String {
        let result = try await operation()

        // Recheck the original request after the asynchronous work completes.
        try Task.checkCancellation()
        guard isOriginalRequestValid() else {
            throw InternalAppAttestationError.originalRequestInvalidatedOrSavedAppAttestDataChanged
        }

        // Keep the final result check ordered with account or login-attempt
        // invalidation.
        return try requestValidity.whileRequestIsValid {
            try Task.checkCancellation()
            return result
        }
    }

    // MARK: - Eligibility

    /*
     TEMPORARY REVIEW WALKTHROUGH: Check the Salesforce authentication host and
     configured OAuth app before starting
     Optional preparation requires appAttestationEnabled, Apple support, a
     nonempty Salesforce OAuth client ID and an authentication host outside the
     shared Salesforce login pools. Host comparison ignores letter case. A
     rejected call preserves saved App Attest key identifiers and unfinished
     attempts.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Indicates whether the Salesforce authentication host, Salesforce OAuth
    /// client ID, device support and shared enablement setting permit App
    /// Attestation.
    ///
    /// - Parameter domain: Salesforce authentication host without a URL scheme
    /// or path.
    /// - Parameter consumerKey: Salesforce OAuth client ID for the configured
    /// External Client App or legacy Connected App.
    /// - Parameter isDeviceSupported: Whether Apple App Attest is supported on
    /// this device.
    ///
    /// - Returns: `true` when Salesforce App Attestation is enabled, Apple App
    /// Attest is supported, the host is nonempty and outside shared Salesforce
    /// login pools, and the OAuth client ID is nonempty; otherwise `false`.
    static func shouldAttemptAttestation(for domain: String?, consumerKey: String?, isDeviceSupported: Bool) -> Bool {
        guard let domain, !domain.isEmpty else {
            return false
        }

        let canonicalDomain = domain.lowercased()
        let isLoginPool = canonicalDomain == kSFOAuthProductionLoginURL
            || canonicalDomain == kSFOAuthSandboxLoginURL
            || canonicalDomain == kSFOAuthWelcomeLoginURL

        guard UserAccountManager.shared.appAttestationEnabled,
              isDeviceSupported,
              !isLoginPool,
              let consumerKey, !consumerKey.isEmpty else {
            return false
        }

        return true
    }

    // MARK: - Attestation Parameter Data

    /*
     TEMPORARY REVIEW WALKTHROUGH: Distinguish the Mobile SDK JSON wrapper from
     Apple's output
     AttestationObject is Mobile SDK's JSON wrapper for Salesforce's
     attestation parameter. attestationData contains the base64 Apple assertion
     made using an App Attest key already registered with Salesforce. It is not
     the attestation object returned by Apple attestKey.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Mobile SDK JSON wrapper encoded for Salesforce's attestation token-
    /// request parameter. This is distinct from Apple's attestation object
    /// used to register the key with Salesforce.
    struct AttestationObject: Codable {
        /// Mobile SDK device identifier associated with the Apple assertion.
        let attestationId: String

        /// Base64-encoded Apple assertion for a fresh Salesforce challenge.
        let attestationData: String // Base-64 encoded
    }

    // MARK: - Shared Coordinator

    /*
     TEMPORARY REVIEW WALKTHROUGH: Choose the App Attestation Coordinator for
     the current call
     This computed property checks the current task's App Attestation
     Coordinator replacement whenever it is read and otherwise returns the
     shared production App Attestation Coordinator. Each App Attestation call
     retains its selected coordinator until it finishes. Supplying a
     replacement is intended for testing purposes only.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// App Attestation Coordinator for the current task, defaulting to the
    /// production App Attestation Coordinator.
    ///
    /// Intended for use by AppAttestation only. Supplying a replacement is
    /// intended for testing purposes only.
    static var selectedAppAttestationCoordinator: AppAttestationCoordinator {
        // Task-local replacements are intended for testing purposes only.
        return appAttestationCoordinatorOverride ?? appAttestationCoordinator
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Use one App Attestation Coordinator for
     Salesforce App Attestation
     The shared App Attestation Coordinator uses the production defaults
     declared on the Apple App Attest, Salesforce API, Keychain and Mobile SDK
     service types. It registers Apple App Attest keys with Salesforce and
     generates fresh Apple assertions for the Salesforce attestation parameter.
     The optional attestationIfEnabled path and both explicit public methods
     use that same App Attestation Coordinator.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Shared coordinator for registering Apple App Attest keys with
    /// Salesforce and preparing Salesforce attestation parameters.
    ///
    /// Intended for use by AppAttestation only.
    static let appAttestationCoordinator = AppAttestationCoordinator()

    // MARK: - Keychain Service Names

    /// Keychain service storing the identifier of the App Attest key
    /// Salesforce accepted and its optional completion details.
    static let appAttestKeyName = "com.salesforce.mobilesdk.attestation"

    /*
     TEMPORARY REVIEW WALKTHROUGH: Store unfinished attempts to register App
     Attest keys with Salesforce separately
     Keychain uses one service for unfinished attempts to register an App
     Attest key with Salesforce and another for the accepted key's identifier.
     Completing or rejecting an unfinished attempt does not by itself delete
     the identifier of the key Salesforce accepted.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Separate Keychain service storing unfinished attempts to register an
    /// App Attest key with Salesforce, including confirmed Salesforce
    /// acceptance awaiting local completion.
    static let pendingKeyName = appAttestKeyName + ".pending"
}
