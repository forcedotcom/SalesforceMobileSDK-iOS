/*
 Copyright (c) 2015-present, salesforce.com, inc. All rights reserved.
 
 Redistribution and use of this software in source and binary forms, with or without modification,
 are permitted provided that the following conditions are met:
 * Redistributions of source code must retain the above copyright notice, this list of conditions
 and the following disclaimer.
 * Redistributions in binary form must reproduce the above copyright notice, this list of
 conditions and the following disclaimer in the documentation and/or other materials provided
 with the distribution.
 * Neither the name of salesforce.com, inc. nor the names of its contributors may be used to
 endorse or promote products derived from this software without specific prior written
 permission of salesforce.com, inc.
 
 THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
 IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
 FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
 CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
 WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY
 WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */


#import "SalesforceSDKConstants.h"

// TODO: Remove when the class is internal in Mobile SDK 15.0
SFSDK_USE_DEPRECATED_BEGIN

#import "SFOAuthSessionRefresher+Internal.h"
#import "SFUserAccountManager.h"
#import "SFOAuthCredentials+Internal.h"
#import "SFOAuthInfo.h"
#import "SFSDKOAuth2+Internal.h"
#import "SFNetwork+Internal.h"
#import "SFSDKAppFeatureMarkers.h"
#import "SalesforceSDKManager.h"
#import "SalesforceSDKManager+Internal.h"
#import <SalesforceSDKCore/SalesforceSDKCore-Swift.h>

@interface SFOAuthSessionRefresher()

@end
           
/*
 TEMPORARY REVIEW WALKTHROUGH: Declare private Swift methods used by OAuth
 refresh
 The existing refresher requests an optional Salesforce attestation parameter
 for its exact credentials and obtains compatible App Attestation error
 categories. These declarations do not ask the app to choose steps for
 registering the Apple key with Salesforce.
 END TEMPORARY REVIEW WALKTHROUGH
 */
@interface SFSDKAppAttestation (SalesforceAppAttestationOAuthRefreshClient)
/// Annotates recognized Salesforce App Attestation OAuth refresh failures with
/// the `failed` category.
///
/// - Parameter error: Salesforce OAuth error to annotate with its App
/// Attestation failure category.
///
/// - Returns: The original error unchanged when cancellation is recognized or
/// its Salesforce OAuth error string is not an App Attestation error;
/// otherwise, an error retaining the original domain, code and OAuth fields,
/// with category `failed` and no required action.
+ (NSError *)oauthErrorWithAppAttestationCategory:(NSError *)error;

/// Prepares an optional Salesforce attestation parameter for the supplied SDK
/// credentials. Completes with nil if preparation fails or the original SDK
/// request is no longer valid.
///
/// - Parameter credentials: Exact OAuthCredentials object for the Mobile SDK
/// account or authentication attempt.
/// - Parameter isOriginalRequestValid: Main-actor predicate indicating whether
/// the original App Attestation request may continue.
/// - Parameter completion: Callback receiving the optional Salesforce
/// attestation parameter, or nil when preparation is unavailable or fails.
+ (void)attestationIfEnabledForCredentials:(SFOAuthCredentials *)credentials
                    isOriginalRequestValid:(BOOL (^)(void))isOriginalRequestValid
                         completionHandler:(void (^)(NSString * _Nullable))completion;
@end

@implementation SFOAuthSessionRefresher

- (instancetype)initWithCredentials:(SFOAuthCredentials *)credentials {
    self = [super init];
    if (self) {
        self.credentials = credentials;
    }
    return self;
}

- (instancetype)init {
    return [self initWithCredentials:nil];
}

- (void)dealloc {
}

- (void)refreshSessionWithCompletion:(void (^)(SFOAuthCredentials *))completionBlock error:(void (^)(NSError *))errorBlock {
    self.completionBlock = completionBlock;
    self.errorBlock = errorBlock;
    if (self.credentials.instanceUrl == nil) {
        NSError *error = [NSError errorWithDomain:kSFOAuthErrorDomain
                                             code:SFOAuthSessionRefreshErrorCodeInvalidCredentials
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Credentials do not contain an instanceUrl" }];
        [self completeWithError:error];
        return;
    }
    
    if (self.credentials.clientId.length == 0) {
        NSError *error = [NSError errorWithDomain:kSFOAuthErrorDomain
                                             code:SFOAuthSessionRefreshErrorCodeInvalidCredentials
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Credentials do not have an OAuth2 client_id set" }];
        [self completeWithError:error];
        return;
    }
    
    if (self.credentials.refreshToken.length == 0) {
        NSError *error = [NSError errorWithDomain:kSFOAuthErrorDomain
                                             code:SFOAuthSessionRefreshErrorCodeInvalidCredentials
                                         userInfo:@{ NSLocalizedDescriptionKey: @"Credentials do not have an OAuth2 refresh_token set" }];
        [self completeWithError:error];
        return;
    }
    
    __weak typeof(self) weakSelf = self;

    // Capture the exact credentials, Salesforce authentication host and OAuth
    // client ID.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep the Salesforce attestation parameter
     tied to this refresh request
     The credential object, Salesforce authentication host, configured
     Salesforce OAuth client ID and native-request check must still match when
     preparation of the Salesforce attestation parameter completes. If optional
     preparation returns nil, the existing refresh flow still determines the
     OAuth result.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    SFOAuthCredentials *appAttestationCredentials = self.credentials;
    NSString *salesforceAuthenticationHost = [appAttestationCredentials.domain copy];
    NSString *salesforceOAuthClientIdentifier = [appAttestationCredentials.clientId copy];

    // Prepare the Salesforce attestation parameter for this same request.
    [SFSDKAppAttestation attestationIfEnabledForCredentials:appAttestationCredentials
                                     isOriginalRequestValid:^BOOL {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        return strongSelf && strongSelf.credentials == appAttestationCredentials
            && [appAttestationCredentials.domain isEqualToString:salesforceAuthenticationHost]
            && [appAttestationCredentials.clientId isEqualToString:salesforceOAuthClientIdentifier]
            && (!strongSelf.nativeRequestIsCurrent || strongSelf.nativeRequestIsCurrent());
    } completionHandler:^(NSString * _Nullable attestation) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf executeRefreshWithAttestation:attestation];
    }];
}

- (void)executeRefreshWithAttestation:(NSString * _Nullable)attestation {
    if (self.nativeRequestIsCurrent && ![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self executeRefreshWithAttestation:attestation]; });
        return;
    }
    if (self.nativeRequestIsCurrent && !self.nativeRequestIsCurrent()) {
        [self completeWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
        return;
    }
    SFSDKOAuthTokenEndpointRequest *request = [[SFSDKOAuthTokenEndpointRequest alloc] init];
    request.nativeRequestIsCurrent = self.nativeRequestIsCurrent;
    request.additionalOAuthParameterKeys = [SFUserAccountManager sharedInstance].additionalOAuthParameterKeys;
    request.additionalTokenRefreshParams = [SFUserAccountManager sharedInstance].additionalTokenRefreshParams;
    request.clientID = [self.credentials getClientIdForRefresh];
    request.refreshToken = self.credentials.refreshToken;
    request.redirectURI = self.credentials.redirectUri;
    request.serverURL = [self.credentials overrideDomainIfNeeded];
    request.credentialsIdentifier = self.credentials.identifier;
    request.tokenType = self.credentials.tokenType;
    request.attestation = attestation;
    SFUserAccount *account = [self accountForCredentials];
    request.ownerKey = [SFNetwork ownerKeyForOrgId:account.credentials.organizationId userId:account.credentials.userId];
    // Always stamp the UA. Resolve the credential owner explicitly; if the account is transiently nil
    // fall back to a globals-only UA rather than the ambient current user, so this refresh never carries
    // another user's per-user markers.
    request.userAgent = [[SalesforceSDKManager sharedManager] userAgentString:@"" forUser:account resolveCurrentUser:NO];

    __weak typeof(self) weakSelf = self;
    id<SFSDKOAuthProtocol> authClient = [SFUserAccountManager sharedInstance].authClient();
    [authClient accessTokenForRefresh:request completion:^(SFSDKOAuthTokenEndpointResponse * response) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf handleRefreshResponse:response];
    }];
}

- (void)handleRefreshResponse:(SFSDKOAuthTokenEndpointResponse *)response {
    if (self.nativeRequestIsCurrent && ![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self handleRefreshResponse:response]; });
        return;
    }
    if (self.nativeRequestIsCurrent && !self.nativeRequestIsCurrent()) {
        [self completeWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
        return;
    }
    if (response.hasError) {
        [self completeWithError:response.error.error];
    } else {
        NSString *oldRefreshToken = self.credentials.refreshToken;
        [self.credentials updateCredentials:[response asDictionary]];
        if (response.additionalOAuthFields)
            self.credentials.additionalOAuthFields = response.additionalOAuthFields;

        // Resolve the account again after the asynchronous request. It may have been removed
        // while the refresh was in flight, so the request-time account must not be reused.
        BOOL refreshTokenRotated = self.credentials.refreshToken.length > 0
            && ![self.credentials.refreshToken isEqualToString:oldRefreshToken];
        SFUserAccount *account = nil;
        if (refreshTokenRotated || self.completionBlock) {
            account = [self accountForCredentials];
        }

        // Detect Refresh Token Rotation: server sent a new, different refresh token.
        // During login (identity fetch) there is no account yet: still record the rotation on the
        // credentials; finalizeAuthCompletion registers RT once the account exists.
        if (refreshTokenRotated) {
            self.credentials.lastTokenRotationDate = [NSDate date];
            if (account) {
                [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureRTR forUser:account];
            }
        }

        [self completeWithSuccessForAccount:account];
    }
}

#pragma mark - Private methods
- (SFUserAccount *)accountForCredentials {
    return [[SFUserAccountManager sharedInstance] accountForCredentials:self.credentials];
}

- (void)completeWithSuccessForAccount:(SFUserAccount *)account {
    [SFSDKCoreLogger i:[self class] format:@"%@ Session was successfully refreshed.", NSStringFromSelector(_cmd)];
    if (self.completionBlock) {
        NSMutableDictionary *userInfo = [NSMutableDictionary new];
        if (account) {
            [userInfo setValue:account forKey:kSFNotificationUserInfoAccountKey];
        } else {
            [SFSDKCoreLogger e:[self class] format:@"%@ No account for credentials", NSStringFromSelector(_cmd)];
        }
        SFOAuthInfo *authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeRefresh];
        [userInfo setValue:authInfo forKey:kSFNotificationUserInfoAuthTypeKey];
        [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserDidRefreshToken
                                                            object:[SFUserAccountManager sharedInstance]
                                                          userInfo:userInfo];
        self.completionBlock(self.credentials);
    }
}

- (void)completeWithError:(NSError *)error {
    /*
     TEMPORARY REVIEW WALKTHROUGH: Keep the refresh failure callback without
     promising another token request
     Before delivering the existing NSError, we add the same conservative App
     Attestation category used by code exchange. Original OAuth error fields
     and local token values remain available; no refresh request is
     automatically repeated.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    error = [SFSDKAppAttestation oauthErrorWithAppAttestationCategory:error];
    [SFSDKCoreLogger e:[self class] format:@"%@ Refresh failed with error: %@", NSStringFromSelector(_cmd), error];

    if (self.errorBlock) {
        self.errorBlock(error);
    }
}
- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator didBeginAuthenticationWithSession:(ASWebAuthenticationSession *)session {

    // Do nothing - doesn't apply to the refresh flow.
}

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator didBeginAuthenticationWithView:(WKWebView *)view {

    // Do nothing - doesn't apply to the refresh flow.
}

- (void)oauthCoordinatorDidCancelBrowserAuthentication:(SFOAuthCoordinator *)coordinator {

    // Do nothing - doesn't apply to the refresh flow.
}

- (void)oauthCoordinatorDidBeginNativeAuthentication:(nonnull SFOAuthCoordinator *)coordinator {
    
    // Do nothing - doesn't apply to the refresh flow.
}

@end

SFSDK_USE_DEPRECATED_END
