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
import Foundation
import ObjectiveC
import DeviceCheck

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

    /// Key in NSError.userInfo for the App Attestation failure category
    /// String. Values are "retry", "actionRequired" or "failed" for the
    /// explicit methods. Salesforce App Attestation OAuth errors may also add
    /// "failed" under this key while preserving their original OAuth domain,
    /// code and error string.
    @objc public static let operationErrorCategoryKey = "SFSDKAppAttestationOperationCategory"

    /// Key in NSError.userInfo for the required App Attestation action String.
    /// Present only when the value under operationErrorCategoryKey is
    /// "actionRequired". The action is an
    /// AppAttestationRequiredAction.rawValue, such as "correctDomain" or
    /// "useCurrentAccountCredentials".
    @objc public static let requiredActionKey = "SFSDKAppAttestationRequiredAction"

    // MARK: - Optional Salesforce App Attestation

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
    /// Continues supported saved key-registration steps for the same Mobile
    /// SDK device, Salesforce authentication host and OAuth client ID. This
    /// account-less method does not restore a previous account or login
    /// request.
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
            SFSDKCoreLogger.log(
                AppAttestation.self,
                level: .error,
                message: "Unable to prepare app attestation"
            )
            return nil
        }
    }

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
            try? Self.credentialIdentifiersAndValidity(for: credentials)
        }
        guard let credentialIdentifiersAndValidity else {
            return nil
        }

        // Capture the Mobile SDK device ID before preparing the Salesforce
        // parameter.
        let sdkDeviceIdentifier = await appAttestationCoordinator.sdkDeviceIdentifier()
        let readCurrentSDKDeviceIdentifier =
            await appAttestationCoordinator.sdkDeviceIdentifierReader()
        let credentialIdentifiers = credentialIdentifiersAndValidity.credentialIdentifiers
        let requestIdentifiers = AppAttestationRequestIdentifiers(
            attestationId: sdkDeviceIdentifier,
            domain: credentialIdentifiers.domain,
            consumerKey: credentialIdentifiers.consumerKey,
            credentialsIdentifier: credentialIdentifiers.credentialsIdentifier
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

    /// App Attestation Coordinator for the current task, defaulting to the
    /// production App Attestation Coordinator.
    ///
    /// Intended for use by AppAttestation only. Supplying a replacement is
    /// intended for testing purposes only.
    static var selectedAppAttestationCoordinator: AppAttestationCoordinator {
#if DEBUG
        // Debug task-local replacements are intended for testing only.
        return appAttestationCoordinatorOverride ?? appAttestationCoordinator
#else
        return appAttestationCoordinator
#endif
    }

    /// Shared coordinator for registering Apple App Attest keys with
    /// Salesforce and preparing Salesforce attestation parameters.
    ///
    /// Intended for use by AppAttestation only.
    static let appAttestationCoordinator = AppAttestationCoordinator()

    // MARK: - Keychain Service Names

    /// Keychain service storing the identifier of the App Attest key
    /// Salesforce accepted and its optional completion details.
    static let appAttestKeyName = "com.salesforce.mobilesdk.attestation"

    /// Separate Keychain service storing unfinished attempts to register an
    /// App Attest key with Salesforce, including confirmed Salesforce
    /// acceptance awaiting local completion.
    static let pendingKeyName = appAttestKeyName + ".pending"
}
