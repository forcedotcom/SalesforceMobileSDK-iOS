//
//  AppAttestationKeychainServices.swift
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
import Security

/// Functions for saving and retrieving App Attest key identifiers and attempts
/// to register those keys with Salesforce in Keychain. Production
/// implementations are provided by default. Replacing these functions is
/// intended for testing purposes only.
struct AppAttestationKeychainServices {
    // MARK: - Accepted App Attest Key Storage

    /// Returns the usable Apple App Attest key identifier Salesforce accepted
    /// for the supplied Mobile SDK device identifier without changing storage.
    /// Throws if the saved details cannot be read or decoded.
    ///
    /// - Parameter sdkDeviceIdentifier: Current Mobile SDK device identifier.
    ///
    /// - Returns: The matching Apple App Attest key identifier, or nil when
    /// absent, associated with another device or marked unusable.
    var readSalesforceAcceptedAppAttestKeyIdentifier: (String) throws -> String? = {
        sdkDeviceIdentifier in
        guard let item = try Self.readSalesforceAcceptedAppAttestKey(),
            item.attestationId == sdkDeviceIdentifier, item.unusable != true
        else {
            return nil
        }
        return item.keyId
    }

    /// Removes the expected Salesforce-accepted Apple App Attest key
    /// association for a stale Mobile SDK device identifier and verifies its
    /// absence. Throws if the current device matches, saved details changed,
    /// or Keychain removal cannot be confirmed. Does not delete Apple's
    /// private key.
    ///
    /// - Parameter expected: Exact saved key identifier and Salesforce
    /// acceptance details whose stale-device association may be removed.
    /// - Parameter sdkDeviceIdentifier: Current Mobile SDK device identifier.
    var removeStaleSalesforceAcceptedAppAttestKeyAssociation:
        (AppAttestation.AttestationKeychainItem, String) throws -> Void = {
            expected, sdkDeviceIdentifier in
            try Self.removeStaleSalesforceAcceptedAppAttestKeyAssociation(
                expected,
                for: sdkDeviceIdentifier,
                removingAssociation: {
                    KeychainHelper.remove(
                        service: AppAttestation.appAttestKeyName,
                        account: nil,
                        cacheMode: .disabled
                    )
                }
            )
        }

    /// Saves the Apple App Attest key identifier accepted by Salesforce, its
    /// Mobile SDK device identifier and any Salesforce acceptance details.
    ///
    /// - Parameter item: Apple App Attest key identifier, associated Mobile
    /// SDK device identifier and details of Salesforce acceptance.
    var writeSalesforceAcceptedAppAttestKey:
        (AppAttestation.AttestationKeychainItem) throws -> Void = { item in
            let data = try JSONEncoder().encode(item)
            let result = KeychainHelper.write(
                service: AppAttestation.appAttestKeyName,
                data: data,
                account: nil,
                cacheMode: .disabled
            )
            guard result.success else {
                throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                    .writeAcceptedAppAttestKeyIdentifier, status: result.status
                )
            }
        }

    // MARK: - Unfinished Key Registration with Salesforce

    /// Returns the saved attempt to register an Apple App Attest key with
    /// Salesforce, or nil if none exists.
    ///
    /// - Returns: The saved unfinished attempt to register an Apple App Attest
    /// key with Salesforce, or `nil` when its Keychain entry is absent.
    var readPendingSalesforceKeyRegistration:
        () throws -> AppAttestation.PendingAppleAppAttestKeyRegistration? = {
            let result = KeychainHelper.read(
                service: AppAttestation.pendingKeyName,
                account: nil,
                cacheMode: .disabled
            )
            if result.status == errSecItemNotFound {
                return nil
            }
            guard result.success, let data = result.data else {
                throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                    .readPendingAppAttestKeyRegistration, status: result.status
                )
            }
            return try JSONDecoder().decode(
                AppAttestation.PendingAppleAppAttestKeyRegistration.self,
                from: data
            )
        }

    /// Saves an unfinished attempt to register an Apple App Attest key with
    /// Salesforce, or removes the saved attempt when passed nil.
    ///
    /// - Parameter pending: Unfinished attempt to register an Apple App Attest
    /// key with Salesforce, or nil to remove the saved attempt.
    var writePendingSalesforceKeyRegistration:
        (AppAttestation.PendingAppleAppAttestKeyRegistration?) throws -> Void = { pending in
            if let pending {
                let data = try JSONEncoder().encode(pending)
                let result = KeychainHelper.write(
                    service: AppAttestation.pendingKeyName,
                    data: data,
                    account: nil,
                    cacheMode: .disabled
                )
                guard result.success else {
                    throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                        .writeAndVerifyPendingAppAttestKeyRegistration, status: result.status
                    )
                }
            } else {
                let result = KeychainHelper.remove(
                    service: AppAttestation.pendingKeyName,
                    account: nil,
                    cacheMode: .disabled
                )
                guard result.success || result.status == errSecItemNotFound else {
                    throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                        .removeAndVerifyPendingAppAttestKeyRegistration, status: result.status
                    )
                }
            }
        }

    // MARK: - Complete Saved-Key Inspection

    /// Returns saved details for the Apple App Attest key Salesforce accepted.
    /// A nil function disables this lookup for controlled tests.
    ///
    /// - Returns: Saved details for the Apple App Attest key Salesforce
    /// accepted, or `nil` when its Keychain entry is absent.
    ///
    /// Setting this function to nil is intended for testing purposes only.
    var readSalesforceAcceptedAppAttestKey:
        (() throws -> AppAttestation.AttestationKeychainItem?)? = {
            try Self.readSalesforceAcceptedAppAttestKey()
        }

    // MARK: - Accepted App Attest Key Storage Helpers

    /// Returns the saved Apple App Attest key identifier and Salesforce
    /// acceptance details without changing storage.
    ///
    /// - Returns: Saved details, or nil when the Keychain entry is absent.
    private static func readSalesforceAcceptedAppAttestKey() throws
        -> AppAttestation.AttestationKeychainItem?
    {
        let result = KeychainHelper.read(
            service: AppAttestation.appAttestKeyName,
            account: nil,
            cacheMode: .disabled
        )
        if result.status == errSecItemNotFound { return nil }
        guard result.success, let data = result.data else {
            throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                .readAcceptedAppAttestKeyIdentifier, status: result.status
            )
        }
        return try JSONDecoder().decode(AppAttestation.AttestationKeychainItem.self, from: data)
    }

    /// Removes an unchanged stale-device association and verifies removal.
    ///
    /// - Parameter expected: Exact saved Apple App Attest key identifier and
    /// Salesforce acceptance details expected before removal.
    /// - Parameter sdkDeviceIdentifier: Current Mobile SDK device identifier.
    /// - Parameter removingAssociation: Keychain removal operation.
    ///
    /// Intended for use by AppAttestationKeychainServices only. Supplying a
    /// replacement removal function is intended for testing purposes only.
    static func removeStaleSalesforceAcceptedAppAttestKeyAssociation(
        _ expected: AppAttestation.AttestationKeychainItem,
        for sdkDeviceIdentifier: String,
        removingAssociation: () -> KeychainResult
    ) throws {
        guard expected.attestationId != sdkDeviceIdentifier else {
            throw AppAttestation.InternalAppAttestationError.savedAppAttestDataDoesNotMatchRequest
        }
        guard let stored = try readSalesforceAcceptedAppAttestKey() else { return }
        guard stored == expected else {
            throw AppAttestation.InternalAppAttestationError
                .originalRequestInvalidatedOrSavedAppAttestDataChanged
        }

        let removal = removingAssociation()
        guard removal.success || removal.status == errSecItemNotFound else {
            throw InternalAppAttestationRecoveryError.keychainAccessFailed(
                .removeAndVerifyStaleAcceptedAppAttestKeyAssociation, status: removal.status
            )
        }
        guard try readSalesforceAcceptedAppAttestKey() == nil else {
            throw InternalAppAttestationRecoveryError.keychainSavedDataVerificationFailed(
                .removeAndVerifyStaleAcceptedAppAttestKeyAssociation
            )
        }
    }
}
