//
//  AppAttestationOperationError.swift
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

// MARK: - App Attestation Failure Categories

/*
 TEMPORARY REVIEW WALKTHROUGH: Tell the app whether the same method can be
 called again
 retry means Mobile SDK established that repeating this same method with the
 same account/request inputs is safe. actionRequired names a supported
 prerequisite; failed gives no supported recovery. Native cancellation keeps
 its original error. Mobile SDK does not schedule another call.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Failure classification indicating whether the same App Attestation method
/// can be retried, a supported prerequisite is required, or no supported
/// recovery is available. Task and URL cancellation retain their native
/// errors.
public enum AppAttestationOperationError: Error, Equatable, Sendable, CustomNSError {
    /// Mobile SDK established safe repetition of this same method with the
    /// original account/request inputs. The app chooses timing and attempt
    /// limits; Mobile SDK schedules no retry.
    case retry

    /// Perform the associated AppAttestationRequiredAction for the same
    /// intended account or configuration before calling the method again.
    case actionRequired(AppAttestationRequiredAction)

    /// No supported safe retry or concrete prerequisite is known for this
    /// call. This result does not authorize deleting saved Apple-key data or
    /// generating a replacement key.
    case failed

    /*
     TEMPORARY REVIEW WALKTHROUGH: Expose the explicit-method error category
     through NSError
     These NSError codes and category/action fields describe failures from
     registerAppAttestKeyWithSalesforce and
     generateSalesforceAttestationParameter. Salesforce OAuth errors retain
     their original domain and code; any added App Attestation category
     supplements those fields.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// NSError.domain for failures thrown directly by the explicit methods.
    /// This error namespace is separate from the Salesforce authentication
    /// hostname; existing OAuth errors retain their own domain.
    public static var errorDomain: String { "com.salesforce.mobilesdk.appattestation.operation" }

    /// NSError.code for the explicit-method category: retry is 1,
    /// actionRequired is 2 and failed is 3. These do not replace existing
    /// Salesforce OAuth error codes.
    public var errorCode: Int {
        switch self {
        case .retry: return 1;

        case .actionRequired: return 2;

        case .failed: return 3
        }
    }

    /// NSError.userInfo values containing the category String under
    /// operationErrorCategoryKey and, only for actionRequired, the action raw
    /// value under requiredActionKey.
    public var errorUserInfo: [String: Any] {
        switch self {
        case .retry: return [AppAttestation.operationErrorCategoryKey: "retry"]
        case .failed: return [AppAttestation.operationErrorCategoryKey: "failed"]
        case .actionRequired(let action):
            return [
                AppAttestation.operationErrorCategoryKey: "actionRequired",
                AppAttestation.requiredActionKey: action.rawValue
            ]
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Read the App Attestation category through
     existing Swift error wrappers
     The initializer reads our Swift error or its NSError category/action
     fields, including errors carried inside UserAccountManagerError. Unrelated
     failures and native cancellation return no App Attestation classification.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Creates an App Attestation classification for a Swift error, an
    /// underlying UserAccountManagerError error or recognized NSError
    /// metadata. Returns nil for unrelated errors, cancellation or
    /// unrecognized category/action values.
    ///
    /// - Parameter error: Failure to classify; cancellation and unrelated
    /// errors do not produce an App Attestation classification.
    public init?(classifying error: Error) {
        guard AppAttestation.cancellation(in: error) == nil else {
            return nil
        }
        if let value = error as? Self {
            self = value;
            return
        }
        if let managerError = error as? UserAccountManagerError {
            let underlying: Error
            switch managerError {
            case .loginFailed(let error, _), .loginJWTFailed(let error, _),
                .refreshFailed(let error, _),
                .userSwitchFailed(let error):
                underlying = error
            case .userSwitchFailedUnknown: return nil
            }
            guard let value = Self(classifying: underlying) else {
                return nil
            }
            self = value
            return
        }
        let info = (error as NSError).userInfo
        switch info[AppAttestation.operationErrorCategoryKey] as? String {
        case "retry": self = .retry
        case "failed": self = .failed
        case "actionRequired":
            guard let raw = info[AppAttestation.requiredActionKey] as? String,
                let action = AppAttestationRequiredAction(rawValue: raw)
            else {
                return nil
            }
            self = .actionRequired(action)
        default: return nil
        }
    }
}

extension AppAttestation {

    // MARK: - Salesforce OAuth Error Annotation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep a Salesforce OAuth error without
     promising another token request
     app_attest_failed and app_attest_failed_retry do not prove that an
     authorization code remains unused or that refresh-token rotation can be
     recovered. We preserve the OAuth error and add failed. No authorization-
     code exchange or token refresh is automatically repeated.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /*
     After token dispatch, an App Attestation wire label cannot prove that the
     authorization code is unconsumed or refresh-token rotation is recoverable.
     Preserve exact OAuth errors while withholding a stronger replay promise.
     */
    /// Annotates recognized Salesforce App Attestation OAuth failures with the
    /// `failed` category.
    ///
    /// - Parameter error: Salesforce OAuth error to annotate with its App
    /// Attestation failure category.
    ///
    /// - Returns: The original error unchanged when cancellation is recognized
    /// or its Salesforce OAuth error string is not an App Attestation error;
    /// otherwise, an error retaining the original domain, code and OAuth
    /// fields, with category `failed` and no required action.
    @objc(oauthErrorWithAppAttestationCategory:)
    static func oauthErrorWithAppAttestationCategory(_ error: NSError) -> NSError {
        guard cancellation(in: error) == nil,
            let wire = error.userInfo[kSFOAuthError] as? String,
            ["app_attest_failed", "app_attest_failed_retry"].contains(wire)
        else {
            return error
        }
        var info = error.userInfo
        info[operationErrorCategoryKey] = "failed"
        info.removeValue(forKey: requiredActionKey)
        return NSError(domain: error.domain, code: error.code, userInfo: info)
    }

    // MARK: - Cancellation

    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep cancellation as cancellation
     Task cancellation and URL cancellation remain their original errors even
     when another SDK error contains them. They must not become retry or
     actionRequired for either explicit App Attestation method.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Throws task cancellation or a cancellation error contained in the
    /// supplied error. Returns normally for unrelated errors.
    ///
    /// - Parameter error: Failure to inspect for task or URL-session
    /// cancellation.
    static func preserveCancellation(_ error: Error) throws {
        try Task.checkCancellation()
        if let cancellation = cancellation(in: error) {
            throw cancellation
        }
    }

    /*
     TEMPORARY REVIEW WALKTHROUGH: Find cancellation inside a limited number of
     error wrappers
     We look for task or URL cancellation directly, inside RestClient errors or
     inside NSError's underlying error. The depth limit stops an incorrectly
     nested error from causing an endless search.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    /// Returns a cancellation error found in the supplied error or its
    /// recognized underlying errors, or nil if none is found.
    ///
    /// - Parameter error: Error whose underlying failures are searched for
    /// cancellation.
    /// - Parameter depth: Number of nested underlying errors already
    /// inspected; the initial search starts at zero.
    ///
    /// - Returns: A recognized task or URL-session cancellation error, or
    /// `nil` when none is found within the bounded underlying-error search.
    fileprivate static func cancellation(in error: Error, depth: Int = 0) -> Error? {
        guard depth < 8 else {
            return nil
        }
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return error
        }
        if case .apiFailed(_, let underlying, _) = error as? RestClientError {
            return cancellation(in: underlying, depth: depth + 1)
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error {
            return cancellation(in: underlying, depth: depth + 1)
        }
        return nil
    }
}
