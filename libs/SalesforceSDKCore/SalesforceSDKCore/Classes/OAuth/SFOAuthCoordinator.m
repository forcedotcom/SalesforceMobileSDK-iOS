/*
 Copyright (c) 2011-present, salesforce.com, inc. All rights reserved.
 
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

#import <Security/Security.h>
#import <WebKit/WebKit.h>
#import "SFOAuthCredentials+Internal.h"
#import "SFOAuthCoordinator+Internal.h"
#import "SFOAuthInfo.h"
#import "SFSDKAuthConfigUtil.h"
#import "SFSDKAuthErrorManager.h"
#import "SFSDKCryptoUtils.h"
#import "NSData+SFSDKUtils.h"
#import "NSString+SFAdditions.h"
#import "SFApplicationHelper.h"
#import "NSURL+SFStringUtils.h"
#import "SFUserAccountManager+Internal.h"
#import "SFSDKLoginHostStorage.h"
#import "SFSDKLoginHost.h"
#import "SFSDKEventBuilderHelper.h"
#import "SFSDKAppFeatureMarkers.h"
#import "SalesforceSDKManager.h"
#import "SalesforceSDKManager+Internal.h"
#import "SFNetwork.h"
#import "NSURL+SFAdditions.h"
#import "SFSDKURLHandlerManager.h"
#import "SFSDKTokenRefreshCoordinator.h"
#import <SalesforceSDKCommon/NSUserDefaults+SFAdditions.h>
#import <SalesforceSDKCommon/SFJsonUtils.h>
#import "SFSDKOAuth2+Internal.h"
#import "SFSDKOAuthConstants.h"
#import "SFSDKIDPConstants.h"
#import "SFSDKAuthSession.h"
#import "SFSDKAuthRequest.h"
#import <SalesforceSDKCore/SalesforceSDKCore-Swift.h>
#import <SalesforceSDKCommon/SalesforceSDKCommon-Swift.h>
#import <SalesforceSDKCommon/SFSDKDatasharingHelper.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import "SFSDKResourceUtils.h"
#import "SFSDKAuthErrorManager+Internal.h"

@interface SFOAuthCoordinator()

@property (nonatomic) NSString *networkIdentifier;
@property (nonatomic, strong) SFDomainDiscoveryCoordinator *domainDiscoveryCoordinator;
@property (atomic, strong) SFSDKAuthAttempt *authAttempt;

@end

/*
 TEMPORARY REVIEW WALKTHROUGH: Declare private Swift methods used by OAuth
 login
 These private declarations let the Salesforce OAuth coordinator identify its
 exact AuthAttempt and OAuthCredentials objects, renew App Attestation account
 checks after successful login, request an optional Salesforce attestation
 parameter and add App Attestation error categories.
 END TEMPORARY REVIEW WALKTHROUGH
 */
@interface SFSDKAppAttestation (SalesforceAppAttestationOAuthLoginClient)
/// Annotates recognized Salesforce App Attestation OAuth failures with the
/// `failed` category.
///
/// - Parameter error: Salesforce OAuth error to annotate with its App
/// Attestation failure category.
///
/// - Returns: The original error unchanged when cancellation is recognized or
/// its Salesforce OAuth error string is not an App Attestation error;
/// otherwise, an error retaining the original domain, code and OAuth fields,
/// with category `failed` and no required action.
+ (NSError *)oauthErrorWithAppAttestationCategory:(NSError *)error;

/// Tracks the exact OAuthCredentials object for an active Mobile SDK
/// authentication attempt.
///
/// - Parameter attempt: SDK authentication attempt associated with the
/// supplied credentials.
/// - Parameter credentials: Exact OAuthCredentials object for the Mobile SDK
/// account or authentication attempt.
+ (void)trackAppAttestationLoginAttemptCredentials:(SFSDKAuthAttempt *)attempt
                                       credentials:(SFOAuthCredentials *)credentials;

/// Tracks a Mobile SDK account after successful authentication, provided its
/// AuthAttempt remains valid.
///
/// - Parameter account: Mobile SDK user account associated with the App
/// Attestation credentials.
/// - Parameter attempt: SDK authentication attempt that established the
/// account credentials.
+ (void)trackAppAttestationAccountAfterAuthentication:(SFUserAccount *)account
                                              attempt:(SFSDKAuthAttempt *)attempt;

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

@implementation SFOAuthCoordinator

@synthesize credentials          = _credentials;
/*
 TEMPORARY REVIEW WALKTHROUGH: Use stored authAttempt with the synchronized
 accessors below
 The custom getter and setter use _authAttempt. This lets the setter invalidate
 the previous authentication attempt before another object replaces it, so
 unfinished App Attestation work cannot continue through that old attempt.
 END TEMPORARY REVIEW WALKTHROUGH
 */
@synthesize authAttempt          = _authAttempt;
@synthesize delegate             = _delegate;
@synthesize timeout              = _timeout;
@synthesize view                 = _view;
@synthesize asWebAuthenticationSession = _asWebAuthenticationSession;

// private

@synthesize authenticating              = _authenticating;
@synthesize session                     = _session;
@synthesize responseData                = _responseData;
@synthesize initialRequestLoaded        = _initialRequestLoaded;
@synthesize approvalCode                = _approvalCode;
@synthesize scopes                      = _scopes;
@synthesize codeVerifier                = _codeVerifier;
@synthesize authInfo                    = _authInfo;
@synthesize origWebUserAgent            = _origWebUserAgent;


- (id)init {
    return [self initWithCredentials:nil];
}

- (id)initWithCredentials:(SFOAuthCredentials *)credentials {
    self = [super init];
    if (self) {
        self.credentials = credentials;
        self.authenticating = NO;
        _timeout = kSFOAuthDefaultTimeout;
        _view = nil;
        _authClient = [[SFSDKOAuth2 alloc] init];
        _domainDiscoveryCoordinator = [[SFDomainDiscoveryCoordinator alloc] init];
        _authAttempt = [[SFSDKAuthAttempt alloc] init];
    }
    return self;
}

- (instancetype)initWithAuthSession:(SFSDKAuthSession *)authSession {
    self = [super init];
    if (self) {
        self.authSession = authSession;
        self.credentials = authSession.credentials;
        self.authenticating = NO;
        _timeout = kSFOAuthDefaultTimeout;
        _view = nil;
        _authClient = [[SFSDKOAuth2 alloc] init];
        _domainDiscoveryCoordinator = [[SFDomainDiscoveryCoordinator alloc] init];
        _authAttempt = [[SFSDKAuthAttempt alloc] init];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [SFNetwork removeSharedInstanceForIdentifier:self.networkIdentifier];
    self.networkIdentifier = nil;
    _session = nil;
    _credentials = nil;
    _responseData = nil;
    _scopes = nil;
    _view = nil;
    _authSession = nil;
    _domainDiscoveryCoordinator = nil;
}

- (BOOL)shouldUseWebServerFlow {
    return [[SalesforceSDKManager sharedManager] sdk_useWebServerAuthentication] || [SFUserAccountManager sharedInstance].appAttestationEnabled;
}

- (void)authenticate {
    NSAssert(nil != self.credentials, @"credentials cannot be nil");
    NSAssert(self.credentials.clientId.length > 0, @"credentials.clientId cannot be nil or empty");
    NSAssert(self.credentials.identifier.length > 0, @"credentials.identifier cannot be nil or empty");
    NSAssert(self.credentials.domain.length > 0, @"credentials.domain cannot be nil or empty.");
    NSAssert(nil != self.delegate, @"cannot authenticate with nil delegate");

    if (self.authenticating) {
        [SFSDKCoreLogger d:[self class] format:@"%@ Error: authenticate called while already authenticating. Call stopAuthenticating first.", NSStringFromSelector(_cmd)];
        return;
    }
    [SFSDKCoreLogger d:[self class] format:@"%@ authenticating as %@ %@ refresh token on '%@://%@' ...",
         NSStringFromSelector(_cmd),
         self.credentials.clientId, (nil == self.credentials.refreshToken ? @"without" : @"with"),
         self.credentials.protocol, self.credentials.domain];
    self.authAttempt = [[SFSDKAuthAttempt alloc] init];
    self.authenticating = YES;
    if ([SFUserAccountManager sharedInstance].appAttestationEnabled) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureAppAttestation];
    }
    if (self.credentials.refreshToken) {
        self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeRefresh];
    } else if (self.useBrowserAuth) {
        self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeAdvancedBrowser];
    } else if (self.shouldUseWebServerFlow) {
        self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeWebServer];
    } else {
        self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeUserAgent];
    }

    SFSDKFrontdoorBridgeLoginSnapshot *bridgeSnapshot = nil;
    if (![self validateFrontdoorBridgeLoginOverride:&bridgeSnapshot]) {
        return;
    }

    SFSDKAuthAttempt *authAttempt = self.authAttempt;

    // Register A-marker globally (will be promoted per-user at auth completion).
    // useHybridAuthentication is captured now — it's a global that can change between logins.
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeWebServerNonHybrid];
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeWebServerHybrid];
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeUserAgentNonHybrid];
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeUserAgentHybrid];
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeNative];
    // BW and A-marker are orthogonal: BW captures that a browser was used; A-marker captures grant type × hybrid.
    BOOL hybrid = [SalesforceSDKManager sharedManager].useHybridAuthentication;
    SFOAuthType aType = self.authInfo.authType;
    if (aType == SFOAuthTypeWebServer) {
        [SFSDKAppFeatureMarkers registerAppFeature:hybrid ? kSFAppFeatureAuthTypeWebServerHybrid : kSFAppFeatureAuthTypeWebServerNonHybrid];
    } else if (aType == SFOAuthTypeUserAgent) {
        [SFSDKAppFeatureMarkers registerAppFeature:hybrid ? kSFAppFeatureAuthTypeUserAgentHybrid : kSFAppFeatureAuthTypeUserAgentNonHybrid];
    } else if (aType == SFOAuthTypeAdvancedBrowser) {
        // The native browser flow always uses the web-server (auth-code) grant — see beginNativeBrowserFlowWithSharedBrowserSessionEnabled.
        [SFSDKAppFeatureMarkers registerAppFeature:hybrid ? kSFAppFeatureAuthTypeWebServerHybrid : kSFAppFeatureAuthTypeWebServerNonHybrid];
    }
    // SFOAuthTypeRefresh, SFOAuthTypeRefreshTokenMigration, SFOAuthTypeJwtTokenExchange — no A-marker global

    // Don't try to authenticate if there is no network available
    BOOL networkAvailable = YES;
    if ([self.delegate respondsToSelector:@selector(oauthCoordinatorIsNetworkAvailable:)]) {
        networkAvailable = [self.delegate oauthCoordinatorIsNetworkAvailable:self];
    }
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    if (!networkAvailable) {
        [SFSDKCoreLogger d:[self class] format:@"Network is not available, so bypassing login"];
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil];
        [self notifyDelegateOfFailure:error authInfo:self.authInfo];
        return;
    }
    
    if (self.credentials.refreshToken) {
        // clear any access token we may have and begin refresh flow
        [self notifyDelegateOfBeginAuthentication];
        if (![self isCurrentAuthAttempt:authAttempt]) { return; }
        [self beginTokenEndpointFlow];
    } else if (self.credentials.jwt) {
        // JWT token existence means we're doing JWT token exchange.
        self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeJwtTokenExchange];
        [self notifyDelegateOfBeginAuthentication];
        if (![self isCurrentAuthAttempt:authAttempt]) { return; }
        [self beginJwtTokenExchangeFlow];
    } else {
        __weak typeof(self) weakSelf = self;
        if (self.useNativeAuth) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                SFSDKFrontdoorBridgeLoginSnapshot *currentBridgeSnapshot = nil;
                if (![strongSelf isCurrentAuthAttempt:authAttempt] ||
                    ![strongSelf validateFrontdoorBridgeLoginOverride:&currentBridgeSnapshot]) {
                    return;
                }
                strongSelf.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeNative];
                [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeWebServerNonHybrid];
                [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeWebServerHybrid];
                [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeUserAgentNonHybrid];
                [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAuthTypeUserAgentHybrid];
                [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureAuthTypeNative];
                [strongSelf notifyDelegateOfBeginAuthentication];
                if (![strongSelf isCurrentAuthAttempt:authAttempt]) { return; }
                [strongSelf beginHeadlessNativeLoginFlow];
            });
        } else if (!bridgeSnapshot && self.useBrowserAuth) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureSafariBrowserForLogin];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                SFSDKFrontdoorBridgeLoginSnapshot *currentBridgeSnapshot = nil;
                if (![strongSelf isCurrentAuthAttempt:authAttempt] ||
                    ![strongSelf validateFrontdoorBridgeLoginOverride:&currentBridgeSnapshot]) {
                    return;
                }
                strongSelf.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeAdvancedBrowser];
                [strongSelf notifyDelegateOfBeginAuthentication];
                if (![strongSelf isCurrentAuthAttempt:authAttempt]) { return; }
                [strongSelf beginNativeBrowserFlowWithSharedBrowserSessionEnabled:false];
            });
        } else {
            NSString *loginDomain = self.credentials.domain;
            if (bridgeSnapshot) {
                loginDomain = bridgeSnapshot.url.host;
            }
            [SFSDKAuthConfigUtil getMyDomainAuthConfig:^(SFOAuthOrgAuthConfiguration *authConfig, NSError *error) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                dispatch_async(dispatch_get_main_queue(), ^{
                    // Ignore a response from a stopped, replaced, or deallocated authentication attempt.
                    SFSDKFrontdoorBridgeLoginSnapshot *currentBridgeSnapshot = nil;
                    if (![strongSelf isCurrentAuthAttempt:authAttempt] ||
                        ![strongSelf validateFrontdoorBridgeLoginOverride:&currentBridgeSnapshot]) {
                        return;
                    }
                    // A prefetch error against an unreachable login host is the earliest
                    // authoritative signal that the host itself is bad. Falling through to
                    // beginWebViewFlow would dispatch a WKWebView load against the same host
                    // and hang silently, stranding the user on a blank screen and leaving the
                    // bad host set as the sticky loginHost across app restarts. Surface it to
                    // the failure delegate so the error manager's hostConnectionErrorHandler
                    // can present an alert and roll loginHost back to the previous good host.
                    // Non-host errors (parse failures, non-2xx responses, endpoint absent on
                    // standard orgs) continue to fall through — auth-config is optional.
                    if ([SFSDKAuthErrorManager errorIsHostConnectionFailure:error]) {
                        [strongSelf notifyDelegateOfFailure:error authInfo:strongSelf.authInfo];
                        return;
                    }
                    if (!currentBridgeSnapshot &&
                        (authConfig.useNativeBrowserForAuth ||
                         [SalesforceSDKManager sharedManager].sdk_forceAdvancedAuthentication)) {
                        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureSafariBrowserForLogin];
                        strongSelf.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeAdvancedBrowser];
                        [strongSelf notifyDelegateOfBeginAuthentication];
                        if (![strongSelf isCurrentAuthAttempt:authAttempt]) { return; }
                        // shareBrowserSession is honored for My Domain; nil-messaging yields false
                        // for standard servers, which is the correct default there.
                        [strongSelf beginNativeBrowserFlowWithSharedBrowserSessionEnabled:authConfig.shareBrowserSession];
                    } else {
                        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureSafariBrowserForLogin];
                        [strongSelf notifyDelegateOfBeginAuthentication];
                        if (![strongSelf isCurrentAuthAttempt:authAttempt]) { return; }
                        [strongSelf beginWebViewFlow];
                    }
                });
            } loginDomain:loginDomain];
        }
    }
}

- (void)authenticateWithCredentials:(SFOAuthCredentials *)credentials {
    self.credentials = credentials;
    if ([SFDomainDiscoveryCoordinator isDiscoveryDomain:self.credentials.domain]) {
        self.authAttempt = [[SFSDKAuthAttempt alloc] init];
        SFSDKFrontdoorBridgeLoginSnapshot *bridgeSnapshot = nil;
        if (![self validateFrontdoorBridgeLoginOverride:&bridgeSnapshot]) {
            return;
        }
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureWelcomeDiscovery];
        [self runMyDomainDiscoveryAndAuthenticate];
        return;
    } else {
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureWelcomeDiscovery];
    }
    [self authenticate];
}

- (void)runMyDomainDiscoveryAndAuthenticate {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    [self startWebviewAuthenticationIfNeeded];
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    [self.domainDiscoveryCoordinator runMyDomainsDiscoveryOn:self.view with:self.credentials];
}

- (BOOL)isAuthenticating {
    return self.authenticating;
}

- (void)stopAuthentication {
    [self.authAttempt invalidate];
    [_view stopLoading];
    [self.session invalidateAndCancel];
    _session = nil;
    self.networkIdentifier = nil;
    self.authenticating = NO;
    _authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeUnknown];
}

- (void)revokeAuthentication {
    [self stopAuthentication];
    [self.credentials revoke];
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (BOOL)handleIDPAuthenticationResponse:(NSURL *)appUrlResponse {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) { return NO; }
    self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeIDP];
   
    NSString *query = [appUrlResponse query];
    
    if ([query length] == 0) {
        [SFSDKCoreLogger i:[self class] format:@"%@ URL has no query string.", NSStringFromSelector(_cmd)];
        return NO;
    }

    NSString *codeVal = [appUrlResponse sfsdk_valueForParameterName:@"code"];
    if ([codeVal length] == 0) {
        [SFSDKCoreLogger i:[self class] format:@"%@ URL has no '%@' parameter value.", NSStringFromSelector(_cmd), kSFOAuthResponseTypeCode];
        return NO;
    }
    self.approvalCode = codeVal;
    
    NSString *keychainReference = [appUrlResponse sfsdk_valueForParameterName:kSFKeychainReferenceParam];
    if (keychainReference) { // IDP -> SP auth
        NSString *keychainGroup = [appUrlResponse sfsdk_valueForParameterName:kSFKeychainGroupParam];
        SFSDKKeychainResult *result = [SFSDKKeychainHelper readWithService:keychainReference account:nil accessGroup:keychainGroup cacheMode:CacheModeDisabled];
        NSString *codeVerifier = [result.data sfsdk_base64UrlString];
        if (!codeVerifier || result.error) {
            [SFSDKCoreLogger e:[self class] format:@"URL has keychain group parameter but unable to retrieve value from the keychain: %@", result.error];
            return NO;
        } else {
            self.codeVerifier = codeVerifier;
        }
    }

    [SFSDKCoreLogger i:[self class] format:@"%@ Received advanced authentication response.  Beginning token exchange.", NSStringFromSelector(_cmd)];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self isCurrentAuthAttempt:authAttempt]) { return; }
        [self beginTokenEndpointFlow];
    });
    return YES;
}
#pragma clang diagnostic pop

- (BOOL)handleAdvancedAuthenticationResponse:(NSURL *)appUrlResponse {
    self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeAdvancedBrowser];
    BOOL success = [self handleWebServerResponse:appUrlResponse];
    if (success) {
        self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeAdvancedBrowser];
    }
    return success;
}

- (BOOL)handleWebServerResponse:(NSURL *)appUrlResponse {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) { return NO; }
    NSString *appUrlResponseString = [appUrlResponse absoluteString];
    if (![[appUrlResponseString lowercaseString] hasPrefix:[self.credentials.redirectUri lowercaseString]]) {
        [SFSDKCoreLogger i:[self class] format:@"%@ URL does not match redirect URI.", NSStringFromSelector(_cmd)];
        
        if ([self isBiometricPromptURL:appUrlResponseString]) {
            [SFSDKCoreLogger i:[self class] format:@"Caught biometric request scheme.  Showing native biometric promp."];
            
            SFBiometricAuthenticationManagerInternal *bioAuthManager = [SFBiometricAuthenticationManagerInternal shared];
            if (bioAuthManager.locked && bioAuthManager.hasBiometricOptedIn) {
                [bioAuthManager presentBiometricWithScene:self.view.window.windowScene];
            }
        }
        
        return NO;
    }
    NSString *query = [appUrlResponse query];
    if ([query length] == 0) {
        [SFSDKCoreLogger i:[self class] format:@"%@ URL has no query string.", NSStringFromSelector(_cmd)];
        return NO;
    }
    NSDictionary *queryDict = [SFSDKOAuth2 parseQueryString:query decodeParams:NO];
    NSString *codeVal = queryDict[kSFOAuthResponseTypeCode];
    if ([codeVal length] == 0) {
        [SFSDKCoreLogger i:[self class] format:@"%@ URL has no '%@' parameter value.", NSStringFromSelector(_cmd), kSFOAuthResponseTypeCode];
        return NO;
    }
    self.approvalCode = codeVal;
    [SFSDKCoreLogger i:[self class] format:@"%@ Received web server response.  Beginning token exchange.", NSStringFromSelector(_cmd)];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self isCurrentAuthAttempt:authAttempt]) { return; }
        [self beginTokenEndpointFlow];
    });
    return YES;
}

#pragma mark - Properties

/*
 TEMPORARY REVIEW WALKTHROUGH: Invalidate the previous login attempt before
 replacing it
 Both accessors use @synchronized(self). If the setter receives a different
 AuthAttempt, it invalidates the old object before assigning the new one.
 Checks created for the old attempt therefore fail rather than continuing under
 the new login.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/// Returns the current Mobile SDK authentication attempt, or nil if none is
/// assigned.
///
/// - Returns: The stored SDK authentication-attempt object, or `nil` if none
/// is assigned.
- (SFSDKAuthAttempt *)authAttempt {
    @synchronized(self) {
        return _authAttempt;
    }
}

/// Sets the current Mobile SDK authentication attempt and invalidates a
/// different previous attempt.
///
/// - Parameter attempt: New SDK authentication attempt, or nil when
/// authentication has ended.
- (void)setAuthAttempt:(SFSDKAuthAttempt *)attempt {
    @synchronized(self) {
        if (_authAttempt != attempt) {
            // End the previous login-attempt check before storing its
            // replacement.
            [_authAttempt invalidate];
            _authAttempt = attempt;
        }
    }
}

- (WKWebView *)view {
    if (_view == nil) {
        WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
        UIWindowScene *scene = (UIWindowScene *)self.authSession.oauthRequest.scene;
        CGRect bounds = scene.coordinateSpace.bounds;
        #if !TARGET_OS_VISION
            if (!scene) {
                bounds = [UIScreen mainScreen].bounds;
            }
        #endif
        
        _view = [[WKWebView alloc] initWithFrame:bounds configuration:config];
        _view.navigationDelegate = self;
        _view.autoresizesSubviews = YES;
        _view.autoresizingMask = UIViewAutoresizingFlexibleHeight | UIViewAutoresizingFlexibleWidth;
        _view.clipsToBounds = YES;
        _view.translatesAutoresizingMaskIntoConstraints = NO;
        _view.customUserAgent = [SalesforceSDKManager sharedManager].userAgentString(@"");
        _view.inspectable = [SalesforceSDKManager sharedManager].isLoginWebviewInspectable;
        _view.UIDelegate = self;
    }
    return _view;
}

- (SFOAuthInfo *)authInfo {
    if (_authInfo == nil) {
        _authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeUnknown];
    }
    return _authInfo;
}

#pragma mark - Private Methods

- (void)notifyDelegateOfFailure:(NSError*)error authInfo:(SFOAuthInfo *)info
{
    /*
     TEMPORARY REVIEW WALKTHROUGH: Add an App Attestation category before the
     existing OAuth failure callback
     A Salesforce App Attestation token error keeps its original OAuth fields
     and delegate delivery. The extra failed category does not promise that the
     authorization code or token request can be sent again safely.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    error = [SFSDKAppAttestation oauthErrorWithAppAttestationCategory:error];
    self.authenticating = NO;
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:didFailWithError:authInfo:)]) {
        // Preflight can fail before a native attempt exists. Retain that ownership
        // snapshot too, so starting an attempt before delivery makes this failure stale.
        NSDictionary *nativeContext = self.useNativeAuth && self.authSession
            ? [[SFUserAccountManager sharedInstance] nativeAuthenticationContextForSession:self.authSession] : nil;
        SFSDKAuthAttempt *authAttempt = self.authAttempt;
        dispatch_async(dispatch_get_main_queue(), ^{
           if (authAttempt.isInvalidated && authAttempt != self.authAttempt) { return; }
           if (nativeContext && ![[[SFUserAccountManager sharedInstance] isCurrentNativeAuthentication:nativeContext] boolValue]) { return; }
           [self.delegate oauthCoordinator:self didFailWithError:error authInfo:info];
        });
    }
    [self clearFrontDoorBridgeLoginOverride];
}

- (void)notifyDelegateOfSuccess:(SFOAuthInfo *)authInfo
{
    self.authenticating = NO;
    if ([self.delegate respondsToSelector:@selector(oauthCoordinatorDidAuthenticate:authInfo:)]) {
        [self.delegate oauthCoordinatorDidAuthenticate:self authInfo:authInfo];
    }
    [self clearFrontDoorBridgeLoginOverride];
}

- (void)notifyDelegateOfBeginAuthentication
{
    if ([self.delegate respondsToSelector:@selector(oauthCoordinatorWillBeginAuthentication:authInfo:)]) {
        [self.delegate oauthCoordinatorWillBeginAuthentication:self authInfo:self.authInfo];
    }
}

- (void)beginNativeBrowserFlowWithSharedBrowserSessionEnabled:(BOOL)shareBrowserSession {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:willBeginBrowserAuthentication:)]) {
        __weak typeof(self) weakSelf = self;
        [self.delegate oauthCoordinator:self willBeginBrowserAuthentication:^(BOOL proceed) {
            if (proceed && [weakSelf isCurrentAuthAttempt:authAttempt]) {
                [weakSelf continueNativeBrowserFlowWithSharedBrowserSessionEnabled:shareBrowserSession];
            }
        }];
    } else {
        // If delegate does not implement the method, simply continue with the browser flow.
        [self continueNativeBrowserFlowWithSharedBrowserSessionEnabled:shareBrowserSession];
    }
}

// Returns the single auth_trigger value that best describes why native browser login is being
// used. Mirrors the priority logic (and underlying signals) of computeBMarkerForAuthSession:
// completedAuthType: in SFUserAccountManager.m — login_for_admin > mdm > force_advanced_auth >
// org_config. Computed lazily from state that is fixed for the duration of a single
// authentication attempt, so no threading through the modality-decision call sites is needed.
- (NSString *)computeAuthTrigger {
    if (self.authSession.oauthRequest.loginAsAdmin) {
        return kSFOAuthAuthTriggerLoginForAdmin;     // B3 — highest priority
    }
    if (self.useBrowserAuth) {
        return kSFOAuthAuthTriggerMDM;               // B2
    }
    if ([SalesforceSDKManager sharedManager].sdk_forceAdvancedAuthentication) {
        return kSFOAuthAuthTriggerForceAdvancedAuth; // B4
    }
    return kSFOAuthAuthTriggerOrgConfig;             // B1 — fallback
}

// Builds the authorize URL for the native browser (advanced auth) path, including the
// `state`/`prompt` params already appended for that path plus the additive `auth_trigger` and
// `sdkInfo` params. Broken out from continueNativeBrowserFlowWithSharedBrowserSessionEnabled: so
// it can be exercised directly in tests — ASWebAuthenticationSession itself cannot be driven in
// the unit test target and does not expose the URL it was created with.
- (NSString *)nativeBrowserApprovalUrlWithSharedBrowserSessionEnabled:(BOOL)shareBrowserSession {
    NSString *approvalUrl = [self approvalURLForEndpoint:[self brandedAuthorizeURL]
                                             credentials:self.credentials
                                           webServerFlow:YES
                                                protocol:nil
                                                  domain:nil
                                           codeChallenge:nil];
    approvalUrl = [NSString stringWithFormat:@"%@&state=%@", approvalUrl, self.credentials.identifier];

    if (!shareBrowserSession) {
        approvalUrl = [NSString stringWithFormat:@"%@&prompt=login", approvalUrl];
    }

    NSString *sdkInfoValue = [[SalesforceSDKManager sharedManager] sdkUserAgentString:@"" forUser:nil];
    approvalUrl = [NSString stringWithFormat:@"%@&%@=%@&%@=%@",
                   approvalUrl,
                   kSFOAuthSdkInfoParamName, [sdkInfoValue sfsdk_stringByURLEncoding],
                   kSFOAuthAuthTriggerParamName, [self computeAuthTrigger]];

    return approvalUrl;
}

- (void)continueNativeBrowserFlowWithSharedBrowserSessionEnabled:(BOOL)shareBrowserSession {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self isCurrentAuthAttempt:authAttempt]) { return; }
            [self continueNativeBrowserFlowWithSharedBrowserSessionEnabled:shareBrowserSession];
        });
        return;
    }
    NSString *approvalUrl = [self nativeBrowserApprovalUrlWithSharedBrowserSessionEnabled:shareBrowserSession];
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }

    // Launch the native browser.
    [SFSDKCoreLogger d:[self class] format:@"%@: Initiating native browser flow with URL %@", NSStringFromSelector(_cmd), approvalUrl];
    NSURL *nativeBrowserUrl = [NSURL URLWithString:approvalUrl];
    [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureSafariBrowserForLogin];
    __weak typeof(self) weakSelf = self;
    _asWebAuthenticationSession = [[ASWebAuthenticationSession alloc] initWithURL:nativeBrowserUrl callbackURLScheme:[NSURL URLWithString:self.credentials.redirectUri].scheme completionHandler:^(NSURL *callbackURL, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!error && [[SFSDKURLHandlerManager sharedInstance] canHandleRequest:callbackURL options:nil]) {
            NSDictionary *options = [self browserCallbackOptionsForSceneId:self.authSession.sceneId];
            [[SFSDKURLHandlerManager sharedInstance] processRequest:callbackURL options:options completion:nil failure:nil];
        } else {
            [strongSelf.delegate oauthCoordinatorDidCancelBrowserAuthentication:strongSelf];
        }
    }];
    _asWebAuthenticationSession.prefersEphemeralWebBrowserSession = [SalesforceSDKManager sharedManager].useEphemeralSessionForAdvancedAuth;
    [self.delegate oauthCoordinator:self didBeginAuthenticationWithSession:_asWebAuthenticationSession];
}

- (NSDictionary *)browserCallbackOptionsForSceneId:(nullable NSString *)sceneId {
    // Guard against a nil sceneId so we never insert nil into the options dictionary; omit the
    // key and let the URL handler fall back to the default scene. sceneId can be nil if the weak
    // authSession has deallocated by the time the browser callback fires.
    return sceneId ? @{kSFIDPSceneIdKey : sceneId} : @{};
}

- (void)beginWebViewFlow {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self isCurrentAuthAttempt:authAttempt]) {
                return;
            }
            [self beginWebViewFlow];
        });
        return;
    }
    self.initialRequestLoaded = NO;
    
    // notify delegate will be begin authentication in our (web) vew
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:willBeginAuthenticationWithView:)]) {
        [self.delegate oauthCoordinator:self willBeginAuthenticationWithView:self.view];
    }
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    NSString *approvalUrlString = [self generateApprovalUrlString];
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    [self loadWebViewWithUrlString:approvalUrlString cookie:YES];
}

- (void)beginJwtTokenExchangeFlow {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self beginJwtTokenExchangeFlow];
        });
        return;
    }
    NSAssert(self.credentials.jwt.length > 0, @"JWT token should be present at this point.");
    [self swapJWTWithCompletionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (error != nil) {
            [SFSDKCoreLogger e:[self class] format:@"Fail to swap JWT for access token: %@", error.localizedDescription];
            [self notifyDelegateOfFailure:error authInfo:self.authInfo];
            return;
        }
        self.credentials.jwt = nil;
        id json = nil;
        json = [SFJsonUtils objectFromJSONData:data];
        if (json == nil) {
            NSError *error = [SFSDKOAuth2 errorWithType:@"jwt_launch_failed"
                                                 description:@"Error parsing JWT token exchange response."
                                             underlyingError:[SFJsonUtils lastError]];
                [self notifyDelegateOfFailure:error authInfo:self.authInfo];
            return;
        }
        if (![json isKindOfClass:[NSDictionary class]]) {
            NSString *errorDesc = [NSString stringWithFormat:@"Expected NSDictionary for JWT token response, received %@ instance.", NSStringFromClass([json class])];
                NSError *error = [SFSDKOAuth2 errorWithType:@"jwt_launch_failed"
                                                 description:errorDesc];
            [self notifyDelegateOfFailure:error authInfo:self.authInfo];
            return;
        }
        NSDictionary *dict = (NSDictionary *)json;
        if (nil != dict[kSFOAuthError]) {
            NSError *error = [SFSDKOAuth2 errorWithType:dict[kSFOAuthError] description:dict[kSFOAuthErrorDescription]];
            [self notifyDelegateOfFailure:error authInfo:self.authInfo];
            return;
        }
        [self.credentials updateCredentials:dict];
        if (self.credentials.accessToken && self.credentials.apiUrl) {
            NSString *baseUrlString = [self.credentials.apiUrl absoluteString];
            NSString *approvalUrlString = [self generateApprovalUrlString];
            NSString *escapedApprovalUrlString = [approvalUrlString sfsdk_stringByURLEncoding];
            NSString *frontDoorUrlString = [NSString stringWithFormat:@"%@/secur/frontdoor.jsp?sid=%@&retURL=%@", baseUrlString, self.credentials.accessToken, escapedApprovalUrlString];
            [self loadWebViewWithUrlString:frontDoorUrlString cookie:YES];
        }
    }];
}

- (void)swapJWTWithCompletionHandler:(void (^)(NSData *data, NSURLResponse *response, NSError *error))completionHandler  {
    NSString *url = [[NSString alloc] initWithFormat:@"%@://%@%@", self.credentials.protocol,
                     self.credentials.domain,
                     kSFOAuthEndPointToken];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringCacheData timeoutInterval:self.timeout];
    NSString *grantType = @"urn:ietf:params:oauth:grant-type:jwt-bearer";
    NSString *bodyStr = [[@"grant_type=" stringByAppendingString:[grantType sfsdk_stringByURLEncoding]] stringByAppendingString:[NSString stringWithFormat:@"&assertion=%@", self.credentials.jwt]];
    NSData *body = [bodyStr dataUsingEncoding:NSUTF8StringEncoding];
    [request setHTTPBody:body];
    [request setHTTPMethod:kHttpMethodPost];
    [request setValue:kHttpPostContentType forHTTPHeaderField:kHttpHeaderContentType];
    [self attachDPoPHeaderIfNeeded:request];

    __weak typeof(self) weakSelf = self;
    [[self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (error == nil && strongSelf.credentials.identifier.length > 0) {
            [SFSDKDPoPRequestDecorator harvestNonceFromResponse:response
                                                     requestURL:request.URL
                                                          scope:strongSelf.credentials.identifier];
            NSInteger statusCode = 0;
            if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
                statusCode = ((NSHTTPURLResponse *)response).statusCode;
            }
            if ([SFSDKDPoPRequestDecorator isNonceChallengeWithStatusCode:statusCode body:data response:response]) {
                [SFSDKCoreLogger i:[strongSelf class] format:@"DPoP nonce challenge received on JWT swap; retrying once."];
                [request setValue:nil forHTTPHeaderField:kHttpHeaderDPoP];
                [strongSelf attachDPoPHeaderIfNeeded:request];
                [[strongSelf.session dataTaskWithRequest:request completionHandler:completionHandler] resume];
                return;
            }
        }
        completionHandler(data, response, error);
    }] resume];
}

- (void)attachDPoPHeaderIfNeeded:(NSMutableURLRequest *)request {
    NSString *scope = self.credentials.identifier;
    if (scope.length == 0) return;
    NSError *err = nil;
    [SFSDKDPoPRequestDecorator decorateRequest:request
                                         scope:scope
                                     tokenType:self.credentials.tokenType
                                   accessToken:nil
                                         error:&err];
    if (err) {
        [SFSDKCoreLogger e:[self class] format:@"DPoP attach failed on JWT swap (code=%ld); proceeding without DPoP header.", (long)err.code];
    }
}

// Refresh token migration
- (void)migrateRefreshToken:(SFUserAccount *)user {    
    self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeRefreshTokenMigration];
    self.initialRequestLoaded = NO;
    
    // Use the single access bridge API to get a front door URL for the new app
    NSURL *approvalUrl = [NSURL URLWithString:[self generateApprovalUrlString]];
    NSString *approvalPath = [[approvalUrl path] stringByAppendingString:approvalUrl.query ? [@"?" stringByAppendingString:approvalUrl.query] : @""];

    SFRestRequest* singleAccessRequest = [[SFRestAPI sharedInstanceWithUser:user] requestForSingleAccess:approvalPath];
    __weak typeof (self) weakSelf = self;
    [[SFRestAPI sharedInstanceWithUser:user] sendRequest:singleAccessRequest failureBlock:^(id response, NSError *error, NSURLResponse *rawResponse) {
        if (self.authSession.authFailureCallback) {
            self.authSession.authFailureCallback(self.authInfo, error);
        }
    } successBlock:^(id response, NSURLResponse *rawResponse) {
        __strong typeof (self) strongSelf = weakSelf;
        NSString *frontDoorUrlString = ((NSDictionary*) response)[@"frontdoor_uri"];
        [strongSelf loadWebViewWithUrlString:frontDoorUrlString cookie:YES];
    }];
}

// IDP related
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (void)beginIDPFlow:(SFUserAccount *)user success:(void(^)(void))successBlock failure:(void(^)(NSError *))failureBlock {
    self.authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeIDP];
    self.initialRequestLoaded = NO;
    // notify delegate will be begin authentication in our (web) vew
    if (self.credentials.accessToken && self.credentials.apiUrl) {
        NSString* approvalPathForSP = [self computeAuthorizationPathForSP];
        SFRestRequest* singleAccessRequest = [[SFRestAPI sharedInstanceWithUser:user] requestForSingleAccess:approvalPathForSP];
        __weak typeof (self) weakSelf = self;
        [[SFRestAPI sharedInstanceWithUser:user] sendRequest:singleAccessRequest failureBlock:^(id response, NSError *error, NSURLResponse *rawResponse) {
            failureBlock(error);
        } successBlock:^(id response, NSURLResponse *rawResponse) {
            __strong typeof (self) strongSelf = weakSelf;
            if (successBlock) {
                successBlock();
            }
            NSString *frontDoorUrlString = ((NSDictionary*) response)[@"frontdoor_uri"];
            [strongSelf loadWebViewWithUrlString:frontDoorUrlString cookie:YES];
        }];
    }
}
#pragma clang diagnostic pop

- (NSString*)computeAuthorizationPathForSP {
    NSString *approvalUrlString = [self approvalURLForEndpoint:kSFOAuthEndPointAuthorize
                                                   credentials:self.spAppCredentials
                                                 webServerFlow:YES
                                                      protocol:@"https"
                                                        domain:self.credentials.domain
                                                 codeChallenge:self.spAppCredentials.challengeString];
    // Create an NSURL from the string
    NSURL *approvalUrl = [NSURL URLWithString:approvalUrlString];

    // Extract everything but the protocol and domain
    NSString *approvalPath = [[approvalUrl path] stringByAppendingString:approvalUrl.query ? [@"?" stringByAppendingString:approvalUrl.query] : @""];
    
    return approvalPath;
}

- (BOOL)isCurrentAuthAttempt:(SFSDKAuthAttempt *)attempt {
    return attempt && attempt == self.authAttempt && !attempt.isInvalidated;
}

- (BOOL)validateFrontdoorBridgeLoginOverride:(SFSDKFrontdoorBridgeLoginSnapshot **)snapshot {
    *snapshot = nil;
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) {
        return NO;
    }
    SFSDKAuthCoordinatorFrontdoorBridgeLoginOverride *bridge = self.frontdoorBridgeLoginOverride;
    *snapshot = bridge.validatedSnapshot;
    if (![self isCurrentAuthAttempt:authAttempt]) {
        *snapshot = nil;
        return NO;
    }
    if (!bridge || *snapshot) {
        return YES;
    }
    [authAttempt invalidate];
    NSError *error = [NSError errorWithDomain:kSFOAuthErrorDomain
                                       code:kSFOAuthErrorInvalidRequest
                                   userInfo:nil];
    [self notifyDelegateOfFailure:error authInfo:self.authInfo];
    return NO;
}

- (void)loadWebViewWithUrlString:(NSString *)urlString cookie:(BOOL)enableCookie {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) {
        return;
    }
    NSURL *urlToLoad = [NSURL URLWithString:urlString];
    if (!urlToLoad) {
        [SFSDKCoreLogger d:[self class] format:@"%@ Invalid URL, unable to load web view for '%@' auth flow", NSStringFromSelector(_cmd), self.authInfo.authTypeDescription];
        NSError *error = [[NSError alloc] initWithDomain:kSFOAuthErrorDomain
                                                    code:kSFOAuthErrorInvalidURL
                                                userInfo:nil];
        [self notifyDelegateOfFailure:error authInfo:self.authInfo];
        return;
    }
    
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:urlToLoad];
    [request setHTTPShouldHandleCookies:enableCookie];
    [request setCachePolicy:NSURLRequestReloadIgnoringLocalCacheData]; // don't use cache
    [SFSDKCoreLogger d:[self class] format:@"%@ Loading web view for '%@' auth flow, with URL: %@", NSStringFromSelector(_cmd), self.authInfo.authTypeDescription, [urlToLoad sfsdk_redactedAbsoluteString:@[ @"sid" ]]];
    dispatch_async(dispatch_get_main_queue(), ^{
        SFSDKFrontdoorBridgeLoginSnapshot *bridgeSnapshot = nil;
        if (![self isCurrentAuthAttempt:authAttempt] ||
            ![self validateFrontdoorBridgeLoginOverride:&bridgeSnapshot]) {
            return;
        }
        // If a valid overriding Salesforce Identity API UI Bridge front door bridge is present, load it.
        if (bridgeSnapshot) {
            [self.view loadRequest:[NSURLRequest requestWithURL:bridgeSnapshot.url]];

        } else {
            [self.view loadRequest:request];
        }
    });
}
- (void)updateCredentials:(NSDictionary *) params {
    [self.credentials updateCredentials:params];
}

- (void)beginTokenEndpointFlow {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;
    if (![self isCurrentAuthAttempt:authAttempt]) { return; }
    if (self.approvalCode) {
        // Authorization-code login: acquire app attestation (if enabled), then exchange the code.
        __weak typeof(self) weakSelf = self;

        // Capture the exact credentials, Salesforce authentication host and
        // OAuth client ID.
        /*
         TEMPORARY REVIEW WALKTHROUGH: Keep the Salesforce attestation
         parameter tied to this host and OAuth app
         We retain the exact credentials, Salesforce authentication host
         (domain), configured Salesforce OAuth app client ID (clientId) and
         AuthAttempt. All must still match after Apple/Salesforce work before
         exchanging the code. A replaced request cannot receive a Salesforce
         attestation parameter prepared for an older request.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        SFOAuthCredentials *appAttestationCredentials = self.credentials;
        NSString *salesforceAuthenticationHost = [appAttestationCredentials.domain copy];
        NSString *salesforceOAuthClientIdentifier = [appAttestationCredentials.clientId copy];
        [SFSDKAppAttestation trackAppAttestationLoginAttemptCredentials:authAttempt
                                                         credentials:appAttestationCredentials];

        // Prepare the Salesforce attestation parameter for this same request.
        [SFSDKAppAttestation attestationIfEnabledForCredentials:appAttestationCredentials
                                         isOriginalRequestValid:^BOOL {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            return [strongSelf isCurrentAuthAttempt:authAttempt]
                && strongSelf.credentials == appAttestationCredentials
                && [appAttestationCredentials.domain isEqualToString:salesforceAuthenticationHost]
                && [appAttestationCredentials.clientId isEqualToString:salesforceOAuthClientIdentifier];
        } completionHandler:^(NSString * _Nullable attestation) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (![strongSelf isCurrentAuthAttempt:authAttempt]) { return; }
            [strongSelf exchangeApprovalCodeWithAttestation:attestation];
        }];
    } else {
        // Token refresh: delegate to the shared single-flight token-refresh coordinator. It coalesces
        // with any concurrent refresh for the same credential (one token request per credential
        // identifier) and inherits attestation, owner User-Agent stamping, refresh-token-rotation
        // feature-marker registration, and background-task protection from the shared refresh path.
        [self refreshSessionViaSharedCoordinator];
    }
}

- (void)exchangeApprovalCodeWithAttestation:(NSString * _Nullable)attestation {
    SFSDKFrontdoorBridgeLoginSnapshot *bridgeSnapshot = nil;
    if (![self validateFrontdoorBridgeLoginOverride:&bridgeSnapshot]) {
        return;
    }
    self.responseData = [NSMutableData dataWithLength:512];
    SFSDKOAuthTokenEndpointRequest *request = [[SFSDKOAuthTokenEndpointRequest alloc] init];
    request.additionalOAuthParameterKeys = self.additionalOAuthParameterKeys;
    request.additionalTokenRefreshParams = self.additionalTokenRefreshParams;
    request.clientID = self.credentials.clientId;
    request.refreshToken = self.credentials.refreshToken;
    request.redirectURI = self.credentials.redirectUri;
    request.serverURL = [self.credentials overrideDomainIfNeeded];
    request.credentialsIdentifier = self.credentials.identifier;
    request.tokenType = self.credentials.tokenType;
    request.attestation = attestation;

    // Stamp the SDK User-Agent so the token request carries the ftr_ feature-marker segment.
    // Resolve the credential owner explicitly; a nil account (e.g. a brand-new user's first login)
    // yields a globals-only UA. resolveCurrentUser:NO prevents falling back to the ambient current
    // user, which during a multi-user add-user flow would stamp the other user's per-user markers.
    SFUserAccount *account = [[SFUserAccountManager sharedInstance] accountForCredentials:self.credentials];
    request.userAgent = [[SalesforceSDKManager sharedManager] userAgentString:@"" forUser:account resolveCurrentUser:NO];

    [SFSDKCoreLogger i:[self class] format:@"%@: Initiating authorization code flow.", NSStringFromSelector(_cmd)];
    request.approvalCode = self.approvalCode;
    // Choose either the default generated code verifier or the code verifier matching the overriding Salesforce Identity API UI Bridge front door bridge.
    request.codeVerifier = bridgeSnapshot.codeVerifier ?: self.codeVerifier;
    __weak typeof (self) weakSelf = self;
    [self.authClient accessTokenForApprovalCode:request completion:^(SFSDKOAuthTokenEndpointResponse * response) {
         __strong typeof (weakSelf) strongSelf = weakSelf;
        [strongSelf handleResponse:response];
    }];
}

- (void)refreshSessionViaSharedCoordinator {
    [SFSDKCoreLogger i:[self class] format:@"%@: Initiating refresh token flow via the shared token-refresh coordinator.", NSStringFromSelector(_cmd)];
    __weak typeof(self) weakSelf = self;
    [[SFSDKTokenRefreshCoordinator sharedInstance] refreshSessionForCredentials:self.credentials
                                                                    completion:^(SFOAuthCredentials *updatedCredentials) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        // The shared coordinator may hand back the credentials object owned by a coalesced in-flight
        // refresh (keyed by credentials.identifier), which can be a different instance than ours. Merge
        // the refreshed fields into our own instance rather than swapping the pointer: an app that
        // drives this coordinator still holds the object it passed to initWithCredentials:, and if we
        // swapped, that object would keep the rotated-out refresh token and its next refresh would fail
        // with invalid_grant — the very race this path now closes. In the common (non-coalesced) case
        // the refresher updated our instance in place, so updatedCredentials == self.credentials and the
        // merge is a no-op.
        if (updatedCredentials && updatedCredentials != strongSelf.credentials) {
            [strongSelf.credentials mergeCredentialsFromCredentials:updatedCredentials];
        }
        [strongSelf notifyDelegateOfSuccess:strongSelf.authInfo];
    }
                                                                         error:^(NSError *refreshError) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf notifyDelegateOfRefreshFailure:refreshError];
    }];
}

- (void)notifyDelegateOfRefreshFailure:(NSError *)refreshError {
    // Capture the authInfo before any stopAuthentication below: stopAuthentication resets _authInfo to
    // SFOAuthTypeUnknown, which would otherwise hide the refresh origin (SFOAuthTypeRefresh) from the
    // delegate's didFailWithError: callback.
    SFOAuthInfo *authInfoToReport = self.authInfo;
    // The shared refresh path returns the raw NSError; the server error wire string lives in
    // userInfo[kSFOAuthError], and timeouts arrive as kSFOAuthErrorDomain/kSFOAuthErrorTimeout.
    // Reconstruct the SFOAuthErrorCode so app-attestation handling matches the code-exchange path.
    NSError *errorToReport = refreshError;
    NSInteger errorCode = [SFOAuthErrorCodeHelper from:refreshError.userInfo[kSFOAuthError]];
    BOOL isAppAttestationFailed = (errorCode == SFOAuthErrorCodeAppAttestationFailed ||
                                   errorCode == SFOAuthErrorCodeAppAttestationFailedRetry);
    if (isAppAttestationFailed) {
        NSString *localizedMessage = [SFSDKResourceUtils localizedString:@"appAttestationFailedError"];
        NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithDictionary:refreshError.userInfo ?: @{}];
        userInfo[NSLocalizedDescriptionKey] = localizedMessage;
        errorToReport = [NSError errorWithDomain:refreshError.domain code:refreshError.code userInfo:userInfo];
    } else if ([refreshError.domain isEqualToString:kSFOAuthErrorDomain] && refreshError.code == kSFOAuthErrorTimeout) {
        [SFSDKCoreLogger d:[self class] format:@"Refresh attempt timed out after %f seconds.", self.timeout];
        [self stopAuthentication];
    }
    [self notifyDelegateOfFailure:errorToReport authInfo:authInfoToReport];
}

- (void)beginHeadlessNativeLoginFlow {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self beginHeadlessNativeLoginFlow];
        });
        return;
    }
    
    [self.delegate oauthCoordinatorDidBeginNativeAuthentication:self];
}
         
- (void)handleResponse:(SFSDKOAuthTokenEndpointResponse *)response {
     if (!response.hasError) {
          // Check if refresh token scope is present in the response
          SFScopeParser *scopeParser = [[SFScopeParser alloc] initWithScopes:response.scopes];
          if (![scopeParser hasRefreshTokenScope]) {
              [SFSDKCoreLogger w:[self class] format:@"Missing refresh token scope."];
          }
          [self.credentials updateCredentials:[response asDictionary]];
          if (response.additionalOAuthFields)
            self.credentials.additionalOAuthFields = response.additionalOAuthFields;
          [self notifyDelegateOfSuccess:self.authInfo];
     } else {
         if (response.error.error) {
             // Capture the authInfo before stopAuthentication below resets _authInfo to
             // SFOAuthTypeUnknown, so the delegate still sees the originating auth type on failure.
             SFOAuthInfo *authInfoToReport = self.authInfo;
             if ([response.error.error.domain isEqualToString:kSFOAuthErrorDomain] && response.error.error.code == kSFOAuthErrorTimeout) {
                 [SFSDKCoreLogger d:[self class] format:@"Code exchange timed out after %f seconds.", self.timeout];
                 [self stopAuthentication];
             }
             BOOL isAppAttestationFailed = (response.error.errorCode == SFOAuthErrorCodeAppAttestationFailed ||
                                            response.error.errorCode == SFOAuthErrorCodeAppAttestationFailedRetry);
             BOOL isUnsupportedGrantType = (response.error.errorCode == SFOAuthErrorCodeUnsupportedGrantType);
             BOOL isLightningURL = [self.credentials.domain containsString:@".lightning."];
             if (isAppAttestationFailed) {
                 NSString *localizedMessage = [SFSDKResourceUtils localizedString:@"appAttestationFailedError"];
                 NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithDictionary:response.error.error.userInfo ?: @{}];
                 userInfo[NSLocalizedDescriptionKey] = localizedMessage;
                 NSError *diagnosticError = [NSError errorWithDomain:response.error.error.domain
                                                                code:response.error.error.code
                                                            userInfo:userInfo];
                 [self notifyDelegateOfFailure:diagnosticError authInfo:authInfoToReport];
             } else if (isUnsupportedGrantType && isLightningURL) {
                 [SFSDKCoreLogger e:[self class] format:@"Code exchange failed with unsupported_grant_type against Lightning URL: %@. Lightning URLs do not support authorization_code grant type. Use a My Domain login server URL instead.", self.credentials.domain];
                 NSString *localizedMessage = [SFSDKResourceUtils localizedString:@"lightningUrlCodeExchangeError"];
                 NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithDictionary:response.error.error.userInfo ?: @{}];
                 userInfo[NSLocalizedDescriptionKey] = localizedMessage;
                 NSError *diagnosticError = [NSError errorWithDomain:response.error.error.domain
                                                                code:response.error.error.code
                                                            userInfo:userInfo];
                 [self notifyDelegateOfFailure:diagnosticError authInfo:authInfoToReport];
             } else {
                 [self notifyDelegateOfFailure:response.error.error authInfo:authInfoToReport];
             }
             self.responseData = [NSMutableData dataWithCapacity:kSFOAuthReponseBufferLength];
         }
     }
 }

- (NSError *)checkFrontdoorResponseForErrors:(NSURL *)requestUrl {
    NSError *error = nil;
    NSString *ecValue = [requestUrl sfsdk_valueForParameterName:kSFECParameter];
    BOOL foundValidEcValue = ([ecValue isEqualToString:@"301"] || [ecValue isEqualToString:@"302"]);
    NSString *errorCode = [requestUrl sfsdk_valueForParameterName:kSFOAuthError];
    NSString *errorDescription = [requestUrl sfsdk_valueForParameterName:kSFOAuthErrorDescription];
    if (foundValidEcValue) {
        [SFSDKCoreLogger d:[self class] format:@"%@ IDP Authcode redirect response encountered an ec=301 or 302 redirect: %@", NSStringFromSelector(_cmd), requestUrl];
        error = [SFSDKOAuth2 errorWithType:@"malformed_response" description:@"IDP Authcode redirect response encountered an ec=301 or 302 redirect"];
    } else if (errorCode) {
        error = [SFSDKOAuth2 errorWithType:errorCode description:errorDescription];
    } else if (![requestUrl fragment] && ![requestUrl query]){
        [SFSDKCoreLogger d:[self class] format:@"%@ Error: IDP Authcode response has no payload: %@", NSStringFromSelector(_cmd), requestUrl];
        error = [SFSDKOAuth2 errorWithType:@"malformed_response" description:@"IDP Authcode redirect response has no payload"];
    }
    return error;
}

- (void)handleIDPAuthCodeResponse:(NSURL *)requestUrl {
    NSString *response = nil;
    NSError *error = [self checkFrontdoorResponseForErrors:requestUrl];
    // all error cases should be handled by the above call
    if (error) {
        NSError *finalError;
        // add any additional relevant info to the userInfo dictionary
        if (kSFOAuthErrorInvalidClientId == error.code) {
            NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithDictionary:error.userInfo];
            dict[kSFOAuthClientId] = self.credentials.clientId;
            finalError = [NSError errorWithDomain:error.domain code:error.code userInfo:dict];
        } else {
            finalError = error;
        }
        [self notifyDelegateOfFailure:finalError authInfo:self.authInfo];
    } else {
        // Should have a valid reponse here.Must be a fragment or query. No Errors in response,no ec=*
        response = [requestUrl fragment]?:[requestUrl query];
        NSDictionary *params = [SFSDKOAuth2 parseQueryString:response decodeParams:NO];
        self.spAppCredentials.authCode = params[kSFOAuthApprovalCode];
        if ([self.delegate respondsToSelector:@selector(oauthCoordinatorDidFetchAuthCode:authInfo:)]) {
            SFSDK_USE_DEPRECATED_BEGIN
            [self.delegate oauthCoordinatorDidFetchAuthCode:self authInfo:self.authInfo];
            SFSDK_USE_DEPRECATED_END
        }
    }
}

- (void)handleUserAgentResponse:(NSURL *)requestUrl {
    NSString *response = nil;
    
    // Check for a response in the URL fragment first, then fall back to the query string.
    if ([requestUrl fragment]) {
        response = [requestUrl fragment];
    } else if ([requestUrl query]) {
        response = [requestUrl query];
    } else {
        [SFSDKCoreLogger d:[self class] format:@"%@ Error: response has no payload: %@", NSStringFromSelector(_cmd), requestUrl];
        NSError *error = [SFSDKOAuth2 errorWithType:@"malformed_response" description:@"redirect response has no payload"];
        [self notifyDelegateOfFailure:error authInfo:self.authInfo];
        response = nil;
    }
    if (response) {
        NSDictionary *params = [SFSDKOAuth2 parseQueryString:response];
        NSString *error = params[kSFOAuthError];
        if (nil == error) {
            [self.credentials updateCredentials:params];
            self.credentials.refreshToken   = params[kSFOAuthRefreshToken];
            // Parse additional flags
            if(self.additionalOAuthParameterKeys.count > 0) {
                NSMutableDictionary * parsedValues = [NSMutableDictionary dictionaryWithCapacity:self.additionalOAuthParameterKeys.count];
                for(NSString * key in self.additionalOAuthParameterKeys) {
                    id obj = params[key];
                    if(obj) {
                        parsedValues[key] = obj;
                    }
                }
                self.credentials.additionalOAuthFields = parsedValues;
            }
            [self notifyDelegateOfSuccess:self.authInfo];
        } else {
            NSError *finalError;
            NSError *error = [SFSDKOAuth2 errorWithType:params[kSFOAuthError]
                                             description:params[kSFOAuthErrorDescription]];
            
            // add any additional relevant info to the userInfo dictionary
            if (kSFOAuthErrorInvalidClientId == error.code) {
                NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithDictionary:error.userInfo];
                dict[kSFOAuthClientId] = self.credentials.clientId;
                finalError = [NSError errorWithDomain:error.domain code:error.code userInfo:dict];
            } else {
                finalError = error;
            }
            [self notifyDelegateOfFailure:finalError authInfo:self.authInfo];
        }
    }
}

- (NSString *)generateApprovalUrlString {
    return [self approvalURLForEndpoint:[self brandedAuthorizeURL]
                            credentials:self.credentials
                          webServerFlow:(self.useBrowserAuth || self.shouldUseWebServerFlow)
                               protocol:nil
                                 domain:nil
                          codeChallenge:nil];
}

- (NSString *)approvalURLForEndpoint:(NSString *)authorizeEndpoint
                         credentials:(SFOAuthCredentials *)credentials
                       webServerFlow:(BOOL)webServerFlow
                            protocol:(nullable NSString *)protocol
                              domain:(nullable NSString *)domain
                       codeChallenge:(nullable NSString *)codeChallenge {
    if (!protocol) {
        protocol = credentials.protocol;
    }
    if (!domain) {
        domain = credentials.domain;
    }
    
    NSAssert(nil != domain, @"domain is required");
    NSAssert(nil != credentials.clientId, @"credentials.clientId is required");
    NSAssert(nil != credentials.redirectUri, @"credentials.redirectUri is required");

    // E.g. https://login.salesforce.com/services/oauth2/authorize
    //      ?client_id=<Connected App ID>&redirect_uri=<Connected App Redirect URI>&display=touch
    //      &response_type=code
    NSMutableString *approvalUrlString = [[NSMutableString alloc] initWithFormat:@"%@://%@%@?%@=%@&%@=%@&%@=%@&%@=%@",
                                          protocol,
                                          domain,
                                          authorizeEndpoint,
                                          kSFOAuthClientId, credentials.clientId,
                                          kSFOAuthRedirectUri, credentials.redirectUri,
                                          kSFOAuthDisplay, kSFOAuthDisplayTouch,
                                          kSFOAuthDeviceId, [[[UIDevice currentDevice] identifierForVendor] UUIDString]];
    if (webServerFlow) {
        [approvalUrlString appendFormat:@"&%@=%@", kSFOAuthResponseType, kSFOAuthResponseTypeCode];

        if (!codeChallenge) {
            // Code verifier challenge:
            //   - self.codeVerifier is a Base64 URL-Safe encoded (Note, not URL encoded) random data string
            //   - The code challenge sent here is an SHA-256 hash of self.codeVerifier, also Base64 URL-Safe encoded
            //   - Later, self.codeVerifier will be sent to the service, to be used to compare against the initial code challenge sent here.
            self.codeVerifier = [[SFSDKCryptoUtils randomByteDataWithLength:kSFOAuthCodeVerifierByteLength] sfsdk_base64UrlString];
            codeChallenge = [[[self.codeVerifier dataUsingEncoding:NSUTF8StringEncoding] sfsdk_sha256Data] sfsdk_base64UrlString];
        }
        [approvalUrlString appendFormat:@"&%@=%@", kSFOAuthCodeChallengeParamName, codeChallenge];
    } else { // User-Agent
        NSString *responseType = [[SalesforceSDKManager sharedManager] useHybridAuthentication] ? kSFOAuthResponseTypeHybridToken : kSFOAuthResponseTypeToken;
        [approvalUrlString appendFormat:@"&%@=%@", kSFOAuthResponseType, responseType];
    }
    
    // OAuth scopes
    NSString *scopeString = [self scopeQueryParamString:credentials.scopes];
    if (scopeString.length > 0) {
        [approvalUrlString appendString:scopeString];
    }
    
    
    if (self.loginHint) {
      [approvalUrlString appendFormat:@"&%@=%@", @"login_hint", self.loginHint];
    }

    [self appendDPoPJktIfNeededTo:approvalUrlString domain:domain credentials:credentials];

    return approvalUrlString;
}

// Appends `&dpop_jkt=<base64url-sha256>` to the approval URL when DPoP is enabled
// (RFC 9449 §10 authorization code binding). Soft-fails on key-material / crypto errors.
//
// DPoP intent is resolved per call, in precedence order:
//   1. `self.dpopOverride`, when set, wins (e.g. a refresh-token migration explicitly
//      requesting or declining DPoP binding regardless of the app's default posture).
//   2. Otherwise, if the credential already carries a token type (an interactive
//      re-authentication of an existing account), honor the per-user
//      `credentials.tokenType`: a Bearer session (e.g. one that was downgraded from
//      DPoP) must not silently re-bind to DPoP on re-login, and a DPoP session stays
//      DPoP — both independent of the process-wide flag. This mirrors the proof-attach
//      gate in `SFSDKDPoPRequestDecorator`, so the /authorize binding decision and the
//      outbound-request decoration agree on the same per-credential source of truth.
//   3. Otherwise (a brand-new login with no per-user binding yet), the process-wide
//      `SalesforceSDKManager.useDPoP` default governs.
- (void)appendDPoPJktIfNeededTo:(NSMutableString *)approvalUrlString
                         domain:(NSString *)domain
                    credentials:(SFOAuthCredentials *)credentials {
    BOOL dpopEnabled;
    if (self.dpopOverride) {
        dpopEnabled = self.dpopOverride.boolValue;
    } else if (credentials.tokenType.length > 0) {
        dpopEnabled = [SFSDKDPoPRequestDecorator isDPoPTokenType:credentials.tokenType];
    } else {
        dpopEnabled = [[SalesforceSDKManager sharedManager] useDPoP];
    }
    if (!dpopEnabled) {
        return;
    }
    if (domain == nil) {
        return;
    }
    // welcome.salesforce.com/discovery is a discovery endpoint, never a direct /authorize target.
    if ([domain isEqualToString:kSFSDKWelcomeLoginURL]) {
        return;
    }
    if (credentials.identifier.length == 0) {
        [SFSDKCoreLogger w:[self class] format:@"DPoP dpop_jkt skipped: missing credentials.identifier"];
        return;
    }

    NSError *err = nil;
    SFSDKDPoPKeyPair *pair = [SFSDKDPoPKeyStore.shared keyPairForCredentials:credentials error:&err];
    if (!pair || err) {
        [SFSDKCoreLogger w:[self class] format:@"DPoP dpop_jkt skipped: key pair load failed (%@)", err.localizedDescription];
        return;
    }

    NSString *thumbprint = [SFSDKDPoPProofBuilder jwkThumbprintWithPublicKey:pair.publicKey error:&err];
    if (thumbprint.length == 0 || err) {
        [SFSDKCoreLogger w:[self class] format:@"DPoP dpop_jkt skipped: thumbprint failed (%@)", err.localizedDescription];
        return;
    }

    [approvalUrlString appendFormat:@"&%@=%@", kSFOAuthDPoPJktParamName, thumbprint];
}

/**
 * Resets all state related to Salesforce Identity API UI Bridge front door bridge URL log in to its default
 * inactive state.
 */
-(void) clearFrontDoorBridgeLoginOverride {
    self.frontdoorBridgeLoginOverride = nil;
}

- (NSString *)scopeQueryParamString:(NSArray<NSString*>*)scopes {
    if (scopes.count > 0) {
        NSString *scopeStr = [SFScopeParser computeScopeParameterWithURLEncodingWithScopes:[NSSet setWithArray:scopes]];
        return [NSString stringWithFormat:@"&%@=%@", kSFOAuthScope, scopeStr];
    } else {
        return @"";
    }
}

- (NSURLSession*)session {
    if (_session == nil) {
        self.networkIdentifier = [SFNetwork uniqueInstanceIdentifier];
        SFNetwork *network = [SFNetwork sharedEphemeralInstanceWithIdentifier:self.networkIdentifier];
        _session = network.activeSession;
    }
    return _session;
}

- (void)handleCustomDomainUpdateWithLoginHint:(NSString *)loginHint myDomain:(NSString *)myDomain {
    /*
     Bridge login supplies its destination. Neither inferred navigation nor
     discovery callbacks may replace its credential-derived token origin.
     */
    if (self.frontdoorBridgeLoginOverride) { return; }
    self.domainUpdated = YES;
    [self stopAuthentication];
    self.loginHint = loginHint;
    self.credentials.domain = myDomain;
    // Don't call setLoginHost: here — doing so would persist the My Domain into
    // SFSDKLoginHostStorage and NSUserDefaults, polluting the server picker list
    // and causing the login screen to show the My Domain after logout instead of
    // the Welcome/Discovery page.  credentials.domain is all the auth flow needs.
    [self authenticate];
}

#pragma mark - App Attestation Account Tracking

/*
 TEMPORARY REVIEW WALKTHROUGH: Allow a new account check only from this current
 successful login
 The SDK account must still use this Salesforce OAuth coordinator's exact
 OAuthCredentials object and current AuthAttempt. A late callback from a
 cancelled or replaced login cannot create a new valid
 AppAttestationRequestValidity for that account.
 END TEMPORARY REVIEW WALKTHROUGH
 */
- (void)trackAppAttestationAccountAfterCurrentAuthentication:(SFUserAccount *)account {
    SFSDKAuthAttempt *attempt = self.authAttempt;
    if ([self isCurrentAuthAttempt:attempt]
            && account.credentials == self.credentials) {
        [SFSDKAppAttestation trackAppAttestationAccountAfterAuthentication:account attempt:attempt];
    }
}

#pragma mark - WKNavigationDelegate (User-Agent Token Flow)
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    SFSDKAuthAttempt *authAttempt = self.authAttempt;

    SFSDKFrontdoorBridgeLoginSnapshot *bridgeSnapshot = nil;
    if (![self validateFrontdoorBridgeLoginOverride:&bridgeSnapshot]) {
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    NSURL *url = navigationAction.request.URL;
    NSString *requestUrl = [url absoluteString];

    // Determine if presence of discovery domain, then handle if present.
    SFDomainDiscoveryResult *discoveryResult = [self.domainDiscoveryCoordinator handleWithWebAction:navigationAction];
    if (discoveryResult) {
        [self handleCustomDomainUpdateWithLoginHint:discoveryResult.loginHint
                                           myDomain:discoveryResult.myDomain];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if ([self isRedirectURL:requestUrl]) {
        /*
         A bridge with a verifier selects web server authentication; a bridge
         without one selects user agent authentication. Without a bridge, use
         browser auth or the default SDK web server setting.
         */
        BOOL useWebServerFlow = bridgeSnapshot
            ? bridgeSnapshot.codeVerifier != nil
            : (self.useBrowserAuth || self.shouldUseWebServerFlow);
        if (useWebServerFlow) {
            [self handleWebServerResponse:url]; // Web server flow/URLs with query string parameters.
        } else {
            [self handleUserAgentResponse:url]; // User agent flow/URLs with the fragment component.
        }
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if ([self isSPAppRedirectURL:requestUrl]){
        [self handleIDPAuthCodeResponse:url];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if ([self isBiometricPromptURL:requestUrl]) {
        [SFSDKCoreLogger i:[self class] format:@"Caught biometric request scheme.  Showing native biometric promp."];
        
        SFBiometricAuthenticationManagerInternal *bioAuthManager = [SFBiometricAuthenticationManagerInternal shared];
        if (bioAuthManager.locked && bioAuthManager.hasBiometricOptedIn) {
            [bioAuthManager presentBiometricWithScene:self.view.window.windowScene];
        }
    } else if ([self shouldUpdateDomain:url]) {
        // To support case where my domain is entered through "Use Custom Domain"
        [self handleCustomDomainUpdateWithLoginHint:self.loginHint
                                           myDomain:url.host];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if ([SFUserAccountManager sharedInstance].navigationPolicyForAction) {
        WKNavigationActionPolicy policy = [SFUserAccountManager sharedInstance].navigationPolicyForAction(webView, navigationAction);
        decisionHandler([self isCurrentAuthAttempt:authAttempt]
                        ? policy : WKNavigationActionPolicyCancel);
    } else {
        decisionHandler(WKNavigationActionPolicyAllow);
    }
}

- (BOOL)shouldUpdateDomain:(NSURL *)webviewURL {
    NSRegularExpression *regex = [SalesforceSDKManager sharedManager].customDomainInferencePattern;
    if (self.frontdoorBridgeLoginOverride || !regex || self.domainUpdated ||
        [self.credentials.domain isEqualToString:webviewURL.host]) {
        return NO;
    }
    NSString *urlString = webviewURL.absoluteString;
    return ([regex firstMatchInString:urlString options:0 range:NSMakeRange(0, urlString.length)] != nil);
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigationResponse decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(WKNavigation *)navigation {
    NSURL *url = [webView URL];
    [SFSDKCoreLogger i:[self class] format:@"%@ host=%@ : path=%@", NSStringFromSelector(_cmd), url.host, url.path];
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:didStartLoad:)]) {
        [self.delegate oauthCoordinator:self didStartLoad:webView];
    }
    
    SFSDK_USE_DEPRECATED_BEGIN
    // When `showAuthWindowWhileLoading` is removed, call `[self startWebviewAuthenticationIfNeeded];`
    // without conditional check
    if ([SFUserAccountManager sharedInstance].showAuthWindowWhileLoading) {
        [self startWebviewAuthenticationIfNeeded];
    }
    SFSDK_USE_DEPRECATED_END
}

- (void)startWebviewAuthenticationIfNeeded {
    if (!self.initialRequestLoaded) {
        self.initialRequestLoaded = YES;
        [self startAuthenticationWithView:self.view];
    }
}

- (void)startAuthenticationWithView:(WKWebView *)view {
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:didBeginAuthenticationWithView:)]) {
        [self.delegate oauthCoordinator:self
         didBeginAuthenticationWithView:view];
    }
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self sfwebView:webView didFailLoadWithError:error];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:didFinishLoad:error:)]) {
        [self.delegate oauthCoordinator:self didFinishLoad:webView error:nil];
    }
    
    SFSDK_USE_DEPRECATED_BEGIN
    // Remove this block when `showAuthWindowWhileLoading` is removed
    if (![SFUserAccountManager sharedInstance].showAuthWindowWhileLoading) {
        [self startWebviewAuthenticationIfNeeded];
    }
    SFSDK_USE_DEPRECATED_END
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self sfwebView:webView didFailLoadWithError:error];
}

- (BOOL) isRedirectURL:(NSString *) requestUrlString
{
    return (self.credentials.redirectUri && [[requestUrlString lowercaseString] hasPrefix:[self.credentials.redirectUri lowercaseString]]);
}

- (BOOL) isSPAppRedirectURL:(NSString *)requestUrlString
{
    return (self.spAppCredentials.redirectUri && [[requestUrlString lowercaseString] hasPrefix:[self.spAppCredentials.redirectUri lowercaseString]]);
}

- (BOOL) isBiometricPromptURL:(NSString *)requestedUrlString
{
    return [requestedUrlString isEqualToString:@"mobilesdk://biometric/authentication/prompt"];
}

- (void)sfwebView:(WKWebView *)webView didFailLoadWithError:(NSError *)error
{
    
    // Report all errors other than -999 (operation couldn't be completed), which is not catastrophic.
    // Typical errors encountered (many others are possible):
    // WebKitErrorDomain:
    //      -999 The operation couldn't be completed.
    // NSURLErrorDomain:
    //      -999 The operation couldn't be completed.
    //     -1001 The request timed out.
    
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:didFinishLoad:error:)]) {
        [self.delegate oauthCoordinator:self didFinishLoad:webView error:error];
    }
    
    NSURL *requestUrl = [webView URL];
    NSString *errorUrlString = [NSString stringWithFormat:@"%@://%@%@", [requestUrl scheme], [requestUrl host], [requestUrl relativePath]];
    if (-999 == error.code) {
        // -999 errors (operation couldn't be completed) occur during normal execution, therefore only log for debugging
        [SFSDKCoreLogger d:[self class] format:@"SFOAuthCoordinator:didFailLoadWithError: error code: %ld, description: %@, URL: %@", (long)error.code, [error localizedDescription], errorUrlString];
    } else {
        [SFSDKCoreLogger d:[self class] format:@"SFOAuthCoordinator:didFailLoadWithError: error code: %ld, description: %@, URL: %@", (long)error.code, [error localizedDescription], errorUrlString];
        [self notifyDelegateOfFailure:error authInfo:self.authInfo];
    }
}

#pragma mark - WKUIDelegate
- (void)webView:(WKWebView *)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(void))completionHandler {
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:displayAlertMessage:completion:)]) {
        [self.delegate oauthCoordinator:self displayAlertMessage:message completion:completionHandler];
    } else {
        [SFSDKCoreLogger w:[self class] format:@"WKWebView did want to display an alert but no delegate responded to it"];
    }
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL result))completionHandler {
    if ([self.delegate respondsToSelector:@selector(oauthCoordinator:displayAlertMessage:completion:)]) {
        [self.delegate oauthCoordinator:self displayConfirmationMessage:message completion:completionHandler];
    } else {
        [SFSDKCoreLogger w:[self class] format:@"WKWebView did want to display a confirmation alert but no delegate responded to it"];
    }
}

- (nullable WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration forNavigationAction:(WKNavigationAction *)navigationAction windowFeatures:(WKWindowFeatures *)windowFeatures {
    if ([SFUserAccountManager sharedInstance].createWebview) {
        return [SFUserAccountManager sharedInstance].createWebview(webView, configuration, navigationAction, windowFeatures);
    }
    return nil;
}

- (NSString *)brandedAuthorizeURL{
    NSMutableString *brandedAuthorizeURL = [NSMutableString stringWithFormat:@"%@",kSFOAuthEndPointAuthorize];
    if (self.brandLoginPath && ![self.brandLoginPath sfsdk_isEmptyOrWhitespaceAndNewlines]) {
        NSMutableString *urlString = [NSMutableString stringWithString:self.brandLoginPath];
        // get rid of leading and trailing slash
        if ([urlString hasPrefix:@"/"])
            [urlString deleteCharactersInRange:NSMakeRange(0, 1)];

        if ([urlString hasSuffix:@"/"])
            [urlString deleteCharactersInRange:NSMakeRange(urlString.length - 1, 1)];

        [brandedAuthorizeURL appendFormat:@"/%@",urlString];
    }
    return brandedAuthorizeURL;
}
@end
