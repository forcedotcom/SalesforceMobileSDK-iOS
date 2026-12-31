//
//  AppleAppAttestServices.swift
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

/// Functions for Apple App Attest support, key generation, attestation objects
/// and assertions. Production implementations are provided by default.
/// Replacing these functions is intended for testing purposes only.
struct AppleAppAttestServices {
    // MARK: - Functions

    /// Generates an Apple App Attest key and returns its identifier, not
    /// private-key data.
    ///
    /// - Returns: The identifier of the newly generated Apple App Attest key.
    var generateAppleAppAttestKey: () async throws -> String = {
        try await AppleAppAttestServices.performAppAttestOperation {
            try await DCAppAttestService.shared.generateKey()
        }
    }

    /// Returns the raw Apple attestation object for the supplied App Attest
    /// key identifier and Salesforce challenge hash.
    ///
    /// - Parameter appAttestKeyIdentifier: Apple App Attest key identifier
    /// returned by generateKey for the key being registered with Salesforce.
    /// - Parameter salesforceChallengeHash: SHA-256 hash of the Salesforce
    /// challenge supplied to Apple App Attest.
    ///
    /// - Returns: Raw Apple attestation-object bytes for the supplied App
    /// Attest key and Salesforce challenge hash.
    var requestAppleAttestationObject: (String, Data) async throws -> Data = {
        appAttestKeyIdentifier,
        salesforceChallengeHash in
        try await AppleAppAttestServices.performAppAttestOperation {
            try await DCAppAttestService.shared.attestKey(
                appAttestKeyIdentifier,
                clientDataHash: salesforceChallengeHash
            )
        }
    }

    /// Returns raw Apple assertion data for the supplied App Attest key
    /// identifier and Salesforce challenge hash.
    ///
    /// - Parameter appAttestKeyIdentifier: Identifier of the Apple App Attest
    /// key Salesforce has accepted for assertion generation.
    /// - Parameter salesforceChallengeHash: SHA-256 hash of the Salesforce
    /// challenge supplied to Apple App Attest.
    ///
    /// - Returns: Raw Apple assertion bytes for the supplied App Attest key
    /// and Salesforce challenge hash.
    var generateAppleAssertion: (String, Data) async throws -> Data = {
        appAttestKeyIdentifier,
        salesforceChallengeHash in
        try await AppleAppAttestServices.performAppAttestOperation {
            try await DCAppAttestService.shared.generateAssertion(
                appAttestKeyIdentifier,
                clientDataHash: salesforceChallengeHash
            )
        }
    }

    /// Indicates if Apple App Attest is supported on this device.
    ///
    /// - Returns: `true` when Apple App Attest is supported on this device;
    /// otherwise `false`.
    var isAppleAppAttestSupported: () -> Bool = { DCAppAttestService.shared.isSupported }

    // MARK: - Failure Logging

    /// Performs an Apple App Attest operation, logging failures and rethrowing
    /// them unchanged.
    ///
    /// - Parameter operation: Asynchronous Apple App Attest operation whose
    /// errors are logged and rethrown.
    ///
    /// - Returns: The value returned by `operation`.
    private static func performAppAttestOperation<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as DCError {
            SFSDKCoreLogger.log(AppAttestation.self, level: .error, message: "App Attest Device Check error: \(error.code.rawValue)")
            throw error
        } catch {
            SFSDKCoreLogger.log(AppAttestation.self, level: .error, message: "App Attest operation failed")
            throw error
        }
    }
}
