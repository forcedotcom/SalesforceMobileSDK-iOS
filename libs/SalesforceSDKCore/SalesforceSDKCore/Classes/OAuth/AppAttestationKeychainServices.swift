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

/*
 TEMPORARY REVIEW WALKTHROUGH: Group App Attest Keychain storage
 Functions for saving and retrieving App Attest key identifiers and attempts to
 register those keys with Salesforce in Keychain. The production defaults
 remain beside their declarations. Controlled tests supply replacements.
 Replacing these functions is intended for testing purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Functions for saving and retrieving App Attest key identifiers and attempts
/// to register those keys with Salesforce in Keychain. Production
/// implementations are provided by default. Replacing these functions is
/// intended for testing purposes only.
struct AppAttestationKeychainServices {
    // MARK: - Accepted App Attest Key Storage

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read the accepted App Attest key identifier
     without hiding Keychain errors
     An uncached Keychain read distinguishes missing accepted-key data from
     failed access. The existing cleanup for a changed SDK device identifier
     remains, but failed removal stops the call instead of assuming the
     previous saved device/key pair was removed.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the saved App Attest key identifier Salesforce accepted for the
    /// supplied Mobile SDK device identifier, or nil if none matches.
    ///
    /// - Parameter sdkDeviceIdentifier: Current Mobile SDK device identifier
    /// to match against the saved App Attest key.
    ///
    /// - Returns: The Apple App Attest key identifier Salesforce accepted for
    /// the supplied Mobile SDK device identifier, or `nil` if no matching
    /// saved identifier exists.
    var readSalesforceAcceptedAppAttestKeyIdentifier: (String) throws -> String? = {
        sdkDeviceIdentifier in
        let result = KeychainHelper.read(
            service: AppAttestation.appAttestKeyName,
            account: nil,
            cacheMode: .disabled
        )
        if result.status == errSecItemNotFound {
            return nil
        }
        guard result.success, let data = result.data else {
            throw AppAttestation.InternalAppAttestationError.keychainAccessOrVerificationFailed
        }
        let item = try JSONDecoder().decode(
            AppAttestation.AttestationKeychainItem.self,
            from: data
        )
        if item.attestationId == sdkDeviceIdentifier {
            return item.keyId
        }
        // The saved Mobile SDK device identifier differs from the current one.
        // Remove its saved App Attest key identifier; stop if Keychain removal
        // fails.
        let removal = KeychainHelper.remove(
            service: AppAttestation.appAttestKeyName,
            account: nil,
            cacheMode: .disabled
        )
        guard removal.success || removal.status == errSecItemNotFound else {
            throw AppAttestation.InternalAppAttestationError.keychainAccessOrVerificationFailed
        }
        return nil
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Save the identifier of the App Attest key
     Salesforce accepted
     Keychain data keeps the Mobile SDK device identifier, App Attest key
     identifier and details of Salesforce acceptance. A failed uncached write
     is reported to the App Attestation Coordinator; it also verifies the saved
     value by reading Keychain again.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Saves the Apple App Attest key identifier accepted by Salesforce, its
    /// Mobile SDK device identifier and any Salesforce acceptance details.
    ///
    /// - Parameter item: Apple App Attest key identifier, associated Mobile
    /// SDK device identifier and details of Salesforce acceptance.
    var writeSalesforceAcceptedAppAttestKey:
        (AppAttestation.AttestationKeychainItem) throws -> Void = { item in
            let data = try JSONEncoder().encode(item)
            guard
                KeychainHelper.write(
                    service: AppAttestation.appAttestKeyName,
                    data: data,
                    account: nil,
                    cacheMode: .disabled
                ).success
            else {
                throw AppAttestation.InternalAppAttestationError
                    .keychainAccessOrVerificationFailed
            }
        }

    // MARK: - Unfinished Key Registration with Salesforce

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read Keychain data for registering an App
     Attest key with Salesforce
     Only Keychain not-found means there is no saved attempt to register an App
     Attest key with Salesforce. Failed access or undecodable bytes stop the
     call rather than allow a new attempt to overwrite uncertainty.
     END TEMPORARY REVIEW WALKTHROUGH
     */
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
                throw AppAttestation.InternalAppAttestationError
                    .keychainAccessOrVerificationFailed
            }
            return try JSONDecoder().decode(
                AppAttestation.PendingAppleAppAttestKeyRegistration.self,
                from: data
            )
        }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Write or remove progress for registering an
     App Attest key with Salesforce
     We encode the complete saved attempt to register an App Attest key with
     Salesforce, or remove it after local completion is verified. Already
     absent is acceptable when removing it; other Keychain failures are
     reported.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Saves an unfinished attempt to register an Apple App Attest key with
    /// Salesforce, or removes the saved attempt when passed nil.
    ///
    /// - Parameter pending: Unfinished attempt to register an Apple App Attest
    /// key with Salesforce, or nil to remove the saved attempt.
    var writePendingSalesforceKeyRegistration:
        (AppAttestation.PendingAppleAppAttestKeyRegistration?) throws -> Void = { pending in
            if let pending {
                let data = try JSONEncoder().encode(pending)
                guard
                    KeychainHelper.write(
                        service: AppAttestation.pendingKeyName,
                        data: data,
                        account: nil,
                        cacheMode: .disabled
                    ).success
                else {
                    throw AppAttestation.InternalAppAttestationError
                        .keychainAccessOrVerificationFailed
                }
            } else {
                let result = KeychainHelper.remove(
                    service: AppAttestation.pendingKeyName,
                    account: nil,
                    cacheMode: .disabled
                )
                guard result.success || result.status == errSecItemNotFound else {
                    throw AppAttestation.InternalAppAttestationError
                        .keychainAccessOrVerificationFailed
                }
            }
        }

    // MARK: - Complete Saved-Key Inspection

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read saved Salesforce acceptance details
     without making an assertion
     Explicit methods read the complete accepted App Attest key data from
     Keychain. The device, key and completed attempt can be checked without
     requesting an Apple assertion or contacting Salesforce.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns saved details for the Apple App Attest key Salesforce accepted.
    /// A nil function disables this lookup for controlled tests.
    ///
    /// - Returns: Saved details for the Apple App Attest key Salesforce
    /// accepted, or `nil` when its Keychain entry is absent.
    ///
    /// Setting this function to nil is intended for testing purposes only.
    var readSalesforceAcceptedAppAttestKey:
        (() throws -> AppAttestation.AttestationKeychainItem?)? = {
            let result = KeychainHelper.read(
                service: AppAttestation.appAttestKeyName,
                account: nil,
                cacheMode: .disabled
            )
            if result.status == errSecItemNotFound {
                return nil
            }
            guard result.success, let data = result.data else {
                throw InternalAppAttestationRecoveryError.keychainAccessOrVerificationFailed(
                    .readAcceptedAppAttestKeyIdentifier
                )
            }
            return try JSONDecoder().decode(
                AppAttestation.AttestationKeychainItem.self,
                from: data
            )
        }
}
