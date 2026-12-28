//
//  AppAttestationSDKServices.swift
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
 TEMPORARY REVIEW WALKTHROUGH: Group Mobile SDK identity and App Attestation
 settings
 Functions for the Mobile SDK device identifier and Salesforce App Attestation
 setting. The production defaults remain beside their declarations. Controlled
 tests supply replacements. Replacing these functions is intended for testing
 purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Functions for the Mobile SDK device identifier and Salesforce App
/// Attestation setting. Production implementations are provided by default.
/// Replacing these functions is intended for testing purposes only.
struct AppAttestationSDKServices {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Read the existing device identifier and App
     Attestation setting
     SalesforceManager.deviceId supplies the SDK device identifier, normally
     initialized from identifierForVendor.
     UserAccountManager.appAttestationEnabled controls whether Mobile SDK
     starts work; Apple isSupported reports device support. Turning the setting
     off does not delete saved Apple-key data.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns the Mobile SDK device identifier.
    ///
    /// - Returns: The Mobile SDK device identifier, which is distinct from an
    /// Apple App Attest key identifier.
    var sdkDeviceIdentifier: () -> String = { SalesforceManager.shared.deviceId() }

    /// Indicates if Mobile SDK's Salesforce App Attestation is enabled.
    ///
    /// - Returns: `true` when Mobile SDK's Salesforce App Attestation is
    /// enabled; otherwise `false`.
    var isAppAttestationEnabled: () -> Bool = {
        UserAccountManager.shared.appAttestationEnabled
    }
}
