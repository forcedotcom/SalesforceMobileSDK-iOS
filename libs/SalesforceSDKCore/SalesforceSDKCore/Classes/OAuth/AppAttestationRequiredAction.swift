//
//  AppAttestationRequiredAction.swift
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
 TEMPORARY REVIEW WALKTHROUGH: Name only a supported setting, same-account
 credential or Salesforce-input correction
 The method may ask the app to enable the existing setting, use SDK credentials
 for the same intended account, correct the Salesforce authentication host or
 correct the configured Salesforce OAuth app's client ID. None resets or
 replaces an Apple key.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Supported prerequisite named by actionRequired before the app invokes the
/// same explicit App Attestation method again. Raw String values also appear
/// under requiredActionKey in NSError.userInfo.
public enum AppAttestationRequiredAction: String, Equatable, Sendable {
    /// Enable Salesforce App Attestation through
    /// UserAccountManager.appAttestationEnabled.
    case enableAppAttestation

    /// Use the exact SDK credential object available for the same intended
    /// account. A detached copy with equal identifiers cannot replace that
    /// object.
    case useCurrentAccountCredentials

    /// Correct the Salesforce authentication host in OAuthCredentials.domain.
    /// Supply the intended host without a URL scheme or path, outside shared
    /// login pools.
    case correctDomain

    /// Correct OAuthCredentials.clientId to the Salesforce OAuth client ID for
    /// the configured External Client App or legacy Connected App.
    case correctConsumerKey
}
