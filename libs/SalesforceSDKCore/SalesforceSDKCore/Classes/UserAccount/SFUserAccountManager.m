/*
 Copyright (c) 2012-present, salesforce.com, inc. All rights reserved.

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
#import "SalesforceSDKManager+Internal.h"
#import "SFUserAccountManager+Internal.h"
#import "SFSDKWindowManager+Internal.h"
#import "SFUserAccount+Internal.h"
#import "SFIdentityData+Internal.h"
#import "SFDefaultUserAccountPersister.h"
#import "SFOAuthCredentials+Internal.h"
#import "SFSDKAuthPreferences.h"
#import "SFSDKURLHandlerManager.h"
#import "SFSDKIDPConstants.h"
#import "SFSDKAuthRequest.h"
#import "SFOAuthCoordinator+Internal.h"
#import "SFIdentityCoordinator+Internal.h"
#import <SalesforceSDKCommon/NSUserDefaults+SFAdditions.h>
#import <SalesforceSDKCommon/SFSDKDatasharingHelper.h>
#import "SFSDKAuthRootController.h"
#import "SFSDKWindowContainer.h"
#import "SFSDKIDPAuthHelper.h"
#import "SFSDKLoginFlowSelectionViewController.h"
#import "SFSDKUserSelectionNavViewController.h"
#import "SFRestAPI+Blocks.h"
#import "NSString+SFAdditions.h"
#import "SFSDKAppFeatureMarkers.h"
#import "SFSDKWindowManager.h"
#import "SFSDKAlertMessage.h"
#import "SFSDKAlertView.h"
#import "SFSDKAlertMessageBuilder.h"
#import "SFSDKLoginHostListViewController.h"
#import "SFSDKResourceUtils.h"
#import "SFSDKNavigationController.h"
#import "SFSDKLoginHost.h"
#import "SFSDKLoginHostStorage.h"
#import "SFSDKEventBuilderHelper.h"
#import "SFNetwork.h"
#import "SFSDKSalesforceAnalyticsManager.h"
#import "SFApplicationHelper.h"
#import "SFSDKTokenRefreshCoordinator.h"
#import <SalesforceSDKCore/SalesforceSDKCore-Swift.h>
#import <SalesforceSDKCommon/SalesforceSDKCommon-Swift.h>
#import "SFSDKSPLoginRequestCommand.h"
#import "SFSDKSPLoginResponseCommand.h"
#import "SFSDKCryptoUtils.h"
#import "NSData+SFSDKUtils_Internal.h"
#import "SFSDKIDPAuthHelper.h"
#import "SFSDKIDPLoginRequestCommand.h"
#import "SFSDKIDPAuthCodeLoginRequestCommand.h"
#import <SalesforceSDKCommon/SFJsonUtils.h>
#import "SFSDKOAuth2+Internal.h"
#import "SFSDKResourceUtils.h"
#import "SFSDKAuthConfigUtil.h"
#import <objc/runtime.h>

/*
 TEMPORARY REVIEW WALKTHROUGH: Order account changes before publishing new App
 Attestation checks
 The manager calls private Swift methods while holding _accountsLock during
 account changes. Final Keychain writes use a different
 AppAttestationRequestValidity NSLock and never look accounts up while holding
 it. Keeping that order avoids one thread waiting on the other in a cycle.
 END TEMPORARY REVIEW WALKTHROUGH
 */
/*
 Private Swift methods tracking exact accounts, credentials and native-login
 attempts while _accountsLock protects account-map changes. Final Keychain
 completion checks never look accounts up while holding
 AppAttestationRequestValidity's separate NSLock.
 */
@interface SFSDKAppAttestation (AppAttestationAccountAndLoginAttemptTracking)
/// Tracks a saved or loaded Mobile SDK account without establishing a new
/// authenticated session.
///
/// - Parameter account: Mobile SDK user account associated with the App
/// Attestation credentials.
+ (void)trackAppAttestationAccountCredentials:(SFUserAccount *)account;

/// Invalidates App Attestation checks for the supplied Mobile SDK account
/// without recording a logout.
///
/// - Parameter account: Mobile SDK account whose issued App Attestation
/// validity checks are invalidated.
+ (void)invalidateAppAttestationAccountObject:(SFUserAccount *)account;

/// Invalidates App Attestation checks and records the supplied Mobile SDK
/// account as logged out.
///
/// - Parameter account: Mobile SDK account being logged out; its credential
/// identifiers remain marked as logged out.
+ (void)invalidateAppAttestationAccountAndRememberLogout:(SFUserAccount *)account;

/// Tracks the exact OAuthCredentials object for an active Mobile SDK Native
/// Login attempt.
///
/// - Parameter attempt: UUID object identifying the native login attempt
/// associated with these credentials.
/// - Parameter credentials: Exact OAuthCredentials object for the Mobile SDK
/// account or authentication attempt.
+ (void)trackAppAttestationNativeLoginAttemptCredentials:(NSUUID *)attempt
                                             credentials:(SFOAuthCredentials *)credentials;

/// Invalidates App Attestation checks created for this authentication attempt
/// without declaring an unrelated account logged out.
///
/// - Parameter attempt: SDK authentication-attempt object or native-login
/// attempt UUID whose App Attestation checks are invalidated.
+ (void)invalidateAppAttestationLoginAttempt:(NSObject *)attempt;
@end

/*
 TEMPORARY REVIEW WALKTHROUGH: Use the completing OAuth coordinator to
 recognize a new login
 After successful authentication, the Mobile SDK user account manager asks the
 completing Salesforce OAuth coordinator to create the SDK account's new
 AppAttestationRequestValidity. The OAuth coordinator checks the exact
 OAuthCredentials and AuthAttempt objects, rejecting a late result from a
 replaced login.
 END TEMPORARY REVIEW WALKTHROUGH
 */
@interface SFOAuthCoordinator (AppAttestationAuthenticatedAccountTracking)
/// Tracks the authenticated Mobile SDK account when it still has the same
/// OAuthCredentials object and current AuthAttempt.
///
/// - Parameter account: Mobile SDK account established by the current
/// successful SDK authentication.
- (void)trackAppAttestationAccountAfterCurrentAuthentication:(SFUserAccount *)account;
@end

static char kSFNativeAuthenticationAttemptKey;

// Notifications
NSNotificationName SFUserAccountManagerDidChangeUserNotification       = @"SFUserAccountManagerDidChangeUserNotification";
NSNotificationName SFUserAccountManagerDidChangeUserDataNotification   = @"SFUserAccountManagerDidChangeUserDataNotification";
NSNotificationName SFUserAccountManagerDidFinishUserInitNotification   = @"SFUserAccountManagerDidFinishUserInitNotification";

//login & logout notifications
NSNotificationName kSFNotificationUserWillLogIn  = @"SFNotificationUserWillLogIn";
NSNotificationName kSFNotificationUserDidLogIn   = @"SFNotificationUserDidLogIn";
NSNotificationName kSFNotificationUserWillLogout = @"SFNotificationUserWillLogout";
NSNotificationName kSFNotificationUserDidLogout  = @"SFNotificationUserDidLogout";
NSNotificationName kSFNotificationOrgDidLogout   = @"SFNotificationOrgDidLogout";
NSNotificationName kSFNotificationUserDidRefreshToken   = @"SFNotificationOAuthUserDidRefreshToken";
NSNotificationName kSFNotificationUserDidMigrateRefreshToken   = @"SFNotificationUserDidMigrateRefreshToken";

NSNotificationName kSFNotificationUserWillSwitch  = @"SFNotificationUserWillSwitch";
NSNotificationName kSFNotificationUserDidSwitch   = @"SFNotificationUserDidSwitch";
NSNotificationName kSFNotificationDidChangeLoginHost = @"SFNotificationDidChangeLoginHost";

//Auth Display Notification
NSNotificationName kSFNotificationUserWillShowAuthView = @"SFNotificationUserWillShowAuthView";
NSNotificationName kSFNotificationUserCancelledAuth = @"SFNotificationUserCanceledAuthentication";
//IDP-SP flow Notifications
NSNotificationName kSFNotificationUserWillSendIDPRequest      = @"SFNotificationUserWillSendIDPRequest";
NSNotificationName kSFNotificationUserWillSendIDPResponse     = @"kSFNotificationUserWillSendIDPResponse";
NSNotificationName kSFNotificationUserDidReceiveIDPRequest    = @"SFNotificationUserDidReceiveIDPRequest";
NSNotificationName kSFNotificationUserDidReceiveIDPResponse   = @"SFNotificationUserDidReceiveIDPResponse";
NSNotificationName kSFNotificationUserIDPInitDidLogIn       = @"SFNotificationUserIDPInitDidLogIn";

//keys used in notifications
NSString * const kSFNotificationUserInfoAccountKey           = @"account";
NSString * const kSFNotificationUserInfoLogoutReasonKey      = @"logoutReason";
NSString * const kSFNotificationUserInfoCredentialsKey       = @"credentials";
NSString * const kSFNotificationUserInfoAuthTypeKey          = @"authType";
NSString * const kSFNotificationPreviousLoginHost            = @"prevLoginHost";
NSString * const kSFNotificationCurrentLoginHost             = @"currentLoginHost";
NSString * const kSFUserInfoAddlOptionsKey                   = @"options";
NSString * const kSFNotificationUserInfoKey                  = @"sfuserInfo";
NSString * const kSFNotificationFromUserKey                  = @"fromUser";
NSString * const kSFNotificationToUserKey                    = @"toUser";
NSString * const SFUserAccountManagerUserChangeKey           = @"change";
NSString * const SFUserAccountManagerUserChangeUserKey       = @"user";

// Persistence Keys
static NSString * const kUserDefaultsLastUserIdentityKey = @"LastUserIdentity";
static NSString * const kUserDefaultsLastUserCommunityIdKey = @"LastUserCommunityId";
static NSString * const kAlertErrorTitleKey = @"authAlertErrorTitle";
static NSString * const kAlertOkButtonKey = @"authAlertOkButton";
static NSString * const kAlertRetryButtonKey = @"authAlertRetryButton";
static NSString * const kAlertDismissButtonKey = @"authAlertDismissButton";
static NSString * const kAlertConnectionErrorFormatStringKey = @"authAlertConnectionErrorFormatString";
static NSString * const kAlertVersionMismatchErrorKey = @"authAlertVersionMismatchError";
static NSString * const kErroredClientKey = @"SFErroredOAuthClientKey";
static NSString * const kOptionsClientKey          = @"clientIdentifier";

NSString * const kSFSDKUserAccountManagerErrorDomain = @"com.salesforce.mobilesdk.SFUserAccountManager";
NSString * const kSFIDPSceneIdKey = @"sceneIdentifier";
NSString * const kBiometricAuthenticationPolicyKey = @"ENABLE_BIOMETRIC_AUTHENTICATION";
NSString * const kBiometricAuthenticationTimeoutKey = @"BIOMETRIC_AUTHENTICATION_TIMEOUT";

static NSString * const kSFInvalidCredentialsAuthErrorHandler = @"InvalidCredentialsErrorHandler";
static NSString * const kSFConnectedAppVersionAuthErrorHandler = @"ConnectedAppVersionErrorHandler";
static NSString * const kSFNetworkFailureAuthErrorHandler = @"NetworkFailureErrorHandler";
static NSString * const kSFGenericFailureAuthErrorHandler = @"GenericFailureErrorHandler";

@interface SFNotificationUserInfo()
- (instancetype) initWithUser:(SFUserAccount *)user;
@end

@implementation SFNotificationUserInfo : NSObject
- (instancetype) initWithUser:(SFUserAccount *)user {
    self = [super init];
    if (self) {
        _accountIdentity = user.accountIdentity;
        _communityId = user.credentials.communityId;
    }
    return self;
}
@end

@implementation SFUserAccountManager

@synthesize currentUser = _currentUser;
@synthesize userAccountMap = _userAccountMap;
@synthesize accountPersister = _accountPersister;
@synthesize loginViewControllerConfig = _loginViewControllerConfig;

+ (instancetype)sharedInstance {
    static dispatch_once_t pred;
    static SFUserAccountManager *userAccountManager = nil;
    __block BOOL isFirstRun = NO;
    dispatch_once(&pred, ^{
        userAccountManager = [[self alloc] init];
        isFirstRun = YES;
    });
    if (isFirstRun) {
        [[NSNotificationCenter defaultCenter] postNotificationName:SFUserAccountManagerDidFinishUserInitNotification object:nil];
    };
    return userAccountManager;
}

- (id)init {
	self = [super init];
	if (self) {
        self.delegates = [NSHashTable weakObjectsHashTable];
        _accountPersister = [SFDefaultUserAccountPersister new];
        [self migrateUserDefaults];
        _accountsLock = [NSRecursiveLock new];
        _authPreferences = [SFSDKAuthPreferences  new];
        _errorManager = [[SFSDKAuthErrorManager alloc] init];
        _shouldFallbackToWebAuthentication = NO;
        _showAuthWindowWhileLoading = YES;
        __weak typeof (self) weakSelf = self;
        self.alertDisplayBlock = ^(SFSDKAlertMessage * message, SFSDKWindowContainer *window) {
            __strong typeof (weakSelf) strongSelf = weakSelf;
            strongSelf.alertView = [[SFSDKAlertView alloc] initWithMessage:message window:window];
            [strongSelf.alertView presentViewController:NO completion:nil];
        };
        _authClient = ^(void){
            static  id<SFSDKOAuthProtocol> authClient = nil;
            static dispatch_once_t authClientPred;
            
            dispatch_once(&authClientPred, ^{
                authClient = [[SFSDKOAuth2 alloc] init];
            });
            return authClient;
        };
        
       _idpUserSelectionAction = ^UIViewController<SFSDKUserSelectionView> * _Nonnull{
            SFSDK_USE_DEPRECATED_BEGIN
            SFSDKUserSelectionNavViewController *controller = [[SFSDKUserSelectionNavViewController alloc] init];
            SFSDK_USE_DEPRECATED_END
            controller.userSelectionDelegate = [SFUserAccountManager sharedInstance];
            return controller;
        };
        
        _idpLoginFlowSelectionAction = ^UIViewController<SFSDKLoginFlowSelectionView> * _Nonnull{
            SFSDKLoginFlowSelectionViewController *controller = [[SFSDKLoginFlowSelectionViewController alloc] init];
            controller.selectionFlowDelegate = [SFUserAccountManager sharedInstance];
            return controller;
        };

        _authViewHandler = [[SFSDKAuthViewHandler alloc]
        initWithDisplayBlock:^(SFSDKAuthViewHolder *viewHandler) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [strongSelf presentLoginView:viewHandler];
        } dismissBlock:^() {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [strongSelf dismissAuthViewControllerIfPresent];
        }];
        
        _authSessions = [SFSDKSafeMutableDictionary new];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sceneDidDisconnect:) name:UISceneDidDisconnectNotification object:nil];
        [self populateErrorHandlers];
     }
	return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - persistent properties

- (void)setLoginHost:(NSString*)host {
    self.authPreferences.loginHost = host;
}

- (NSString *)loginHost {
    return self.authPreferences.loginHost;
}

- (NSSet *)scopes
{
    return self.authPreferences.scopes;
}

- (void)setScopes:(NSSet *)newScopes
{
    self.authPreferences.scopes = newScopes;
}

- (NSString *)oauthCompletionUrl
{
    return self.authPreferences.oauthCompletionUrl;
}

- (void)setOauthCompletionUrl:(NSString *)newRedirectUri
{
    self.authPreferences.oauthCompletionUrl = newRedirectUri;
}

- (NSString *)oauthClientId
{
    return self.authPreferences.oauthClientId;
}

- (void)setOauthClientId:(NSString *)newClientId
{
    self.authPreferences.oauthClientId = newClientId;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (BOOL)isIdentityProvider {
    return self.authPreferences.isIdentityProvider;
}

- (void)setIsIdentityProvider:(BOOL)isIdentityProvider {
    if (isIdentityProvider) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFIDPAppFeatureIDPLogin];
    }else {
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFIDPAppFeatureIDPLogin];
    }
    self.authPreferences.isIdentityProvider = isIdentityProvider;
}
#pragma clang diagnostic pop

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (BOOL)idpEnabled {
    return self.authPreferences.idpEnabled;
}
#pragma clang diagnostic pop

- (BOOL)sdk_idpEnabled {
    return self.authPreferences.idpEnabled;
}

- (NSString *)appDisplayName {
    return self.authPreferences.appDisplayName;
}

- (void)setAppDisplayName:(NSString *)appDisplayName {
    self.authPreferences.appDisplayName = appDisplayName;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (NSString *)idpAppURIScheme {
    return self.authPreferences.idpAppURIScheme;
}
#pragma clang diagnostic pop

- (NSString *)sdk_idpAppURIScheme {
    return self.authPreferences.idpAppURIScheme;
}

- (BOOL)useBrowserAuth {
     return self.authPreferences.requireBrowserAuthentication;
}

- (void)setUseBrowserAuth:(BOOL)useBrowserAuth {
     self.authPreferences.requireBrowserAuthentication = useBrowserAuth;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (void)setIdpAppURIScheme:(NSString *)idpAppURIScheme {
    if (idpAppURIScheme && [idpAppURIScheme sfsdk_trim].length > 0) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFSPAppFeatureIDPLogin];
    } else {
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFSPAppFeatureIDPLogin];
    }
    self.authPreferences.idpAppURIScheme = idpAppURIScheme;
}
#pragma clang diagnostic pop

- (SFSDKLoginViewControllerConfig *) loginViewControllerConfig {
    if (!_loginViewControllerConfig) {
        _loginViewControllerConfig = [[SFSDKLoginViewControllerConfig alloc] init];
    }
    return _loginViewControllerConfig;
}

- (void) setLoginViewControllerConfig:(SFSDKLoginViewControllerConfig *)config {
    if (_loginViewControllerConfig != config) {
        _loginViewControllerConfig = config;
    }
}

#pragma  mark - login & logout

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (BOOL)handleIDPAuthenticationResponse:(NSURL *)appUrlResponse options:(NSDictionary *)options {
    return [self handleIDPAuthenticationCommand:appUrlResponse options:options completion:nil failure:nil];
}

- (BOOL)handleIDPAuthenticationCommand:(NSURL *)url
                               options:(nonnull NSDictionary *)options
                            completion:(nullable SFUserAccountManagerSuccessCallbackBlock)completionBlock
                               failure:(nullable SFUserAccountManagerFailureCallbackBlock)failureBlock {
    [SFSDKCoreLogger d:[self class] format:@"handleIDPAuthenticationResponse %@", [url description]];
    BOOL result = [[SFSDKURLHandlerManager sharedInstance] canHandleRequest:url options:options];
    if (result) {
        result = [[SFSDKURLHandlerManager sharedInstance] processRequest:url options:options completion:completionBlock failure:failureBlock];
    }
    return result;
}

- (void)kickOffIDPInitiatedLoginFlowForSP:(SFSDKSPConfig *)config statusUpdate:(void(^)(SFSPLoginStatus))statusBlock failure:(void(^)(SFSPLoginError))failureBlock {
    NSString *scheme = [NSURL URLWithString:[config oauthCallbackURL]].scheme;
    if (!scheme) {
        failureBlock(SFSPLoginErrorNoScheme);
        return;
    }

    NSString *accountIdentifier = [self encodeUserIdentity:[self currentUser].accountIdentity];
    if (!accountIdentifier) {
        failureBlock(SFSPLoginErrorNoScheme);
        return;
    }
    NSString *keychainGroup = [config keychainGroup];

    NSString *keyIdentifier = [NSString stringWithFormat:@"com.salesforce.idp.codeverifier-%@", scheme];
    NSData *codeVerifier = [SFSDKCryptoUtils randomByteDataWithLength:kSFVerifierByteLength];
    SFSDKKeychainResult *result = [SFSDKKeychainHelper writeWithService:keyIdentifier data:codeVerifier account:nil accessGroup:keychainGroup cacheMode:CacheModeDisabled];
    if (result.success) {
        statusBlock(SFSPLoginStatusCodeVerifierStoredInKeychain);
    } else {
        failureBlock(SFSPLoginErrorKeychainWriteFailed);
        return;
    }

    NSString *challengeString = [[[codeVerifier sfsdk_base64UrlString] sfsdk_sha256] sfsdk_base64UrlString];
    NSDictionary *appContext = @{
        kSFOAuthClientIdParam: [config oauthClientId],
        kSFOAuthRedirectUrlParam: [config oauthCallbackURL],
        kSFChallengeParamName: challengeString,
        kSFLoginHostParam: self.currentUser.credentials.domain,
        kSFScopesParam: [SFSDKIDPAuthHelper encodeScopes:[config oauthScopes]],
    };

    SFSDKAuthRequest *request = [self defaultAuthRequest];
    request.keychainReference = keyIdentifier;
    request.keychainGroup = config.keychainGroup;
    SFOAuthCredentials *spAppCredentials = [self spAppCredentials:appContext];
    [self authenticateOnBehalfOfSPApp:[self currentUser] spAppCredentials:spAppCredentials authRequest:request success:^{
        statusBlock(SFSPLoginStatusGettingAuthCodeFromServer);
    } failure:^(NSError *error) {
        failureBlock(SFSPLoginErrorCredentialRefreshFailed);
    }];
}
#pragma clang diagnostic pop

- (BOOL)loginWithCompletion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    // -[UIApplication connectedScenes] is a main-thread-only UIKit API. This entry point can be
    // reached on a background thread (e.g. a REST request that triggers login from a background
    // queue), so marshal to the main thread to avoid unsafe UIKit access and Main Thread Checker
    // warnings. dispatch_sync preserves the synchronous BOOL return that callers rely on.
    if (![NSThread isMainThread]) {
        __block BOOL result = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            result = [self loginWithCompletion:completionBlock failure:failureBlock];
        });
        return result;
    }
    BOOL result = NO;
    for (UIScene *scene in [SFApplicationHelper sharedApplication].connectedScenes) {
        result |= [self loginWithCompletion:completionBlock failure:failureBlock scene:scene];
    }
    return result;
}

- (BOOL)loginWithCompletion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                    failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock
                      scene:(UIScene *)scene
{
    return [self loginWithCompletion:completionBlock
                             failure:failureBlock
                               scene:scene
                           loginHint:nil
                           loginHost:nil
                  frontDoorBridgeUrl:nil
                        codeVerifier:nil];
}

- (BOOL)loginWithCompletion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                    failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock
                      scene:(UIScene *)scene
                  loginHint:(nullable NSString *)loginHint
                  loginHost:(nullable NSString *)loginHost
         frontDoorBridgeUrl:(nullable NSURL * )frontDoorBridgeUrl
               codeVerifier:(nullable NSString *)codeVerifier
{
    return [self authenticateWithCompletion:completionBlock
                                    failure:failureBlock
                                      scene:scene
                                  loginHint:loginHint
                                  loginHost:loginHost
                         frontDoorBridgeUrl:frontDoorBridgeUrl
                               codeVerifier:codeVerifier];
}

- (BOOL)refreshCredentials:(SFOAuthCredentials *)credentials completion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    NSAssert(credentials.refreshToken.length > 0, @"Refresh token required to refresh credentials.");

    __weak typeof(self) weakSelf = self;
    [[SFSDKTokenRefreshCoordinator sharedInstance] refreshSessionForCredentials:credentials completion:^(SFOAuthCredentials *updatedCredentials) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        SFOAuthInfo *authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeRefresh];
        SFUserAccount *userAccount = [strongSelf accountForCredentials:updatedCredentials];
        if (!userAccount) {
            userAccount = [strongSelf applyCredentials:updatedCredentials];
        }
        [strongSelf retrieveUserPhotoIfNeeded:userAccount];
        if (completionBlock) {
            completionBlock(authInfo, userAccount);
        }
    } error:^(NSError *error) {
        SFOAuthInfo *authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeRefresh];
        if (failureBlock) {
            failureBlock(authInfo, error);
        }
    }];
    return YES;
}

// Fires the held browser-launch callback of the attempt that willBeginBrowserAuthentication:
// suppressed for the biometric prompt, resuming Advanced Auth on the same session without tearing
// down the covering auth window. Falls back to a fresh login if the callback is gone.
- (void)resumeBrowserAuthentication:(UIScene *)scene {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self resumeBrowserAuthentication:scene];
        });
        return;
    }
    SFSDKAuthSession *authSession = self.authSessions[scene.session.persistentIdentifier];
    void (^browserBlock)(BOOL) = authSession.authCoordinatorBrowserBlock;
    if (browserBlock) {
        browserBlock(YES);
    } else {
        [self stopCurrentAuthentication:nil];
        [self loginWithCompletion:^(SFOAuthInfo *authInfo, SFUserAccount *user) { } failure:^(SFOAuthInfo *authInfo, NSError *error) { }];
    }
}

- (void)stopCurrentAuthentication:(void (^)(BOOL))completionBlock {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stopCurrentAuthentication:completionBlock];
        });
        return;
    }
    BOOL result = NO;
    for (NSString *sceneId in self.authSessions.allKeys) {
        SFSDKAuthSession *authSession = self.authSessions[sceneId];
        if (authSession.isAuthenticating) {
            result = YES;
            [self dismissAuthViewControllerIfPresentForScene:authSession.oauthRequest.scene completion:nil];
        }
    }
    
    [self resetAuthentication];
    
    if (!result) {
        [SFSDKCoreLogger e:[self class] format:@"Authentication has already been stopped."];
    }

    if (completionBlock) {
        completionBlock(result);
    }
}

- (BOOL)authenticateWithCompletion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                           failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock
                             scene:(UIScene *)scene
{
    return [self authenticateWithCompletion:completionBlock
                                    failure:failureBlock
                                      scene:scene
                                  loginHint:nil
                                  loginHost:nil
                         frontDoorBridgeUrl:nil
                               codeVerifier:nil];
}

- (BOOL)authenticateWithCompletion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                           failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock
                             scene:(UIScene *)scene
                         loginHint:(nullable NSString *)loginHint
                         loginHost:(nullable NSString *)loginHost
                frontDoorBridgeUrl:(NSURL * )frontDoorBridgeUrl
                      codeVerifier:(NSString *)codeVerifier
{
    // -[UIScene session] (below) is a main-thread-only UIKit API, and this is the common
    // chokepoint for the scene-based login paths (loginWithCompletion:...). Marshal to the main
    // thread when invoked from a background thread so scene access and the auth UI it drives run
    // on the main thread. (loginWithJwtToken: and SP-app authentication call authenticateWithRequest:
    // directly and do not pass through here.)
    // dispatch_sync preserves the synchronous BOOL return that callers (e.g. SFSDKAuthHelper) rely on.
    if (![NSThread isMainThread]) {
        __block BOOL result = NO;
        dispatch_sync(dispatch_get_main_queue(), ^{
            result = [self authenticateWithCompletion:completionBlock
                                              failure:failureBlock
                                                scene:scene
                                            loginHint:loginHint
                                            loginHost:loginHost
                                   frontDoorBridgeUrl:frontDoorBridgeUrl
                                         codeVerifier:codeVerifier];
        });
        return result;
    }
    SFSDKAuthSession *authSession = self.authSessions[scene.session.persistentIdentifier];
    if (authSession && authSession.isAuthenticating) {
        [SFSDKCoreLogger e:[self class] format:@"Login has already been called. Stop current authentication using SFUserAccountManager::stopCurrentAuthentication and then retry."];
        return NO;
    }
    
    [[SalesforceSDKManager sharedManager] applyDebugNativeLoginSettings];
    SFSDKAuthRequest *request;
    if (self.nativeLoginEnabled && !self.shouldFallbackToWebAuthentication) {
        request = [self nativeLoginAuthRequest];
    } else {
        request = [self defaultAuthRequestWithLoginHost:loginHost];
    }
    
    if (scene) {
        request.scene = scene;
    }

    if (request.idpEnabled) {
       return [self authenticateUsingIDP:request completion:completionBlock failure:failureBlock];
    }
    return [self authenticateWithRequest:request
                               loginHint:loginHint
                              completion:completionBlock
                                 failure:failureBlock
                      frontDoorBridgeUrl:frontDoorBridgeUrl
                            codeVerifier:codeVerifier];
}

-(SFSDKAuthRequest *)defaultAuthRequestWithLoginHost:(nullable NSString *)loginHost {
    SFSDKAuthRequest *request = [[SFSDKAuthRequest alloc] init];
    request.loginHost = loginHost != nil ? loginHost : self.loginHost;
    request.additionalOAuthParameterKeys = self.additionalOAuthParameterKeys;
    request.loginViewControllerConfig = self.loginViewControllerConfig;
    request.brandLoginPath = self.brandLoginPath;
    request.oauthClientId = self.oauthClientId;
    request.oauthCompletionUrl = self.oauthCompletionUrl;
    request.scopes = self.scopes;
    request.retryLoginAfterFailure = self.retryLoginAfterFailure;
    request.useBrowserAuth = self.useBrowserAuth;
    SFSDK_USE_DEPRECATED_BEGIN
    request.spAppLoginFlowSelectionAction = self.idpLoginFlowSelectionAction;
    SFSDK_USE_DEPRECATED_END
    request.idpAppURIScheme = self.sdk_idpAppURIScheme;
    request.scene = [[SFSDKWindowManager sharedManager] defaultScene];
    return request;
}

-(SFSDKAuthRequest *)defaultAuthRequest {
    return [self defaultAuthRequestWithLoginHost:nil];
}

-(SFSDKAuthRequest *)migrateRefreshAuthRequest:(SFSDKAppConfig *)newAppConfig {
    SFSDKAuthRequest *request = [[SFSDKAuthRequest alloc] init];
    request.loginHost = self.loginHost;
    request.additionalOAuthParameterKeys = self.additionalOAuthParameterKeys;
    request.oauthClientId = newAppConfig.remoteAccessConsumerKey;
    request.oauthCompletionUrl = newAppConfig.oauthRedirectURI;
    request.scopes = newAppConfig.oauthScopes;
    request.scene = [[SFSDKWindowManager sharedManager] defaultScene];
    return request;
}

-(SFSDKAuthRequest *)nativeLoginAuthRequest {
    SFNativeLoginManagerInternal *nativeLoginManager = (SFNativeLoginManagerInternal *)[[SalesforceSDKManager sharedManager] nativeLoginManager];
    SFSDKAuthRequest *request = [[SFSDKAuthRequest alloc] init];
    request.loginHost = nativeLoginManager.loginUrl;
    request.additionalOAuthParameterKeys = self.additionalOAuthParameterKeys;
    request.oauthClientId = nativeLoginManager.clientId;
    request.oauthCompletionUrl = nativeLoginManager.redirectUri;
    request.scene = [[SFSDKWindowManager sharedManager] defaultScene];
    if ([SalesforceSDKManager sharedManager].debugNativeLoginActive) {
        // The debug Native Login mode has its own DPoP choice, apart from the browser login's.
        request.useDPoP = @([SFSDKNativeLoginDebugSettings shared].nativeUseDPoP);
    }
    return request;
}

// Rebuilds a scene's request after a Login Options change, so changes to the authentication mode,
// consumer key, callback URL or scopes get picked up.
-(SFSDKAuthRequest *)authRequestAfterLoginOptionsChangeForSession:(SFSDKAuthSession *)session {
    BOOL wasNative = session.oauthCoordinator.useNativeAuth;
    [[SalesforceSDKManager sharedManager] applyDebugNativeLoginSettings];
    SFSDKAuthRequest *request;
    if (self.nativeLoginEnabled && !self.shouldFallbackToWebAuthentication) {
        request = [self nativeLoginAuthRequest];
    } else {
        // A native request's login host is the community URL; browser login uses the selected host.
        request = [self defaultAuthRequestWithLoginHost:wasNative ? nil : session.oauthRequest.loginHost];
    }
    if (session.oauthRequest.scene) {
        request.scene = session.oauthRequest.scene;
    }
    return request;
}

- (BOOL)authenticateWithRequest:(SFSDKAuthRequest *)request
                      loginHint:(nullable NSString *)loginHint
                     completion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                        failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock
             frontDoorBridgeUrl:(NSURL * )frontDoorBridgeUrl
                   codeVerifier:(NSString *)codeVerifier
{
    SFSDKAuthSession *authSession = [[SFSDKAuthSession alloc] initWith:request credentials:nil];
    authSession.isAuthenticating = YES;
    authSession.authFailureCallback = failureBlock;
    authSession.authSuccessCallback = completionBlock;
    authSession.oauthCoordinator.delegate = self;

    // Only allow use of front door bridge URLs with matching consumer keys.
    if (frontDoorBridgeUrl != nil) {
        authSession.oauthCoordinator.frontdoorBridgeLoginOverride = [[SFSDKAuthCoordinatorFrontdoorBridgeLoginOverride alloc]
                                                        initWithFrontdoorBridgeUrl:frontDoorBridgeUrl
                                                        codeVerifier:codeVerifier];
    }
    // Login for Admin: when the request carries a My Domain override (set by
    // loginViewControllerDidSelectLoginForAdmin: in phase-2 Welcome Discovery),
    // route the browser session to the resolved My Domain and forward the
    // captured login hint, while leaving request.loginHost — and therefore
    // every other restart path — pointed at the originally configured host.
    BOOL useLfaOverride = request.loginAsAdmin && request.loginAsAdminMyDomain.length > 0;
    if (useLfaOverride) {
        authSession.credentials.domain = request.loginAsAdminMyDomain;
        authSession.oauthCoordinator.loginHint = request.loginAsAdminLoginHint;
    } else {
        authSession.oauthCoordinator.loginHint = loginHint;
    }
    NSString *appConfigLoginHost = useLfaOverride ? request.loginAsAdminMyDomain : request.loginHost;
    NSString *sceneId = authSession.sceneId;
    self.authSessions[sceneId] = authSession;

    if (self.nativeLoginEnabled && !self.shouldFallbackToWebAuthentication) {
        authSession.oauthCoordinator.useNativeAuth = YES;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [SFSDKWebViewStateManager removeSessionForcefullyWithCompletionHandler:^{
            // Get app config for the login host. If appConfigRuntimeSelectorBlock is set,
            // it will be invoked to select the appropriate config. Otherwise, returns the default appConfig.
            [[SalesforceSDKManager sharedManager] appConfigForLoginHost:appConfigLoginHost callback:^(SFSDKAppConfig* appConfig) {
                // Native requests use the manager's captured config, not the boot app config.
                authSession.credentials.clientId = authSession.oauthCoordinator.useNativeAuth ? request.oauthClientId : appConfig.remoteAccessConsumerKey;
                authSession.credentials.redirectUri = authSession.oauthCoordinator.useNativeAuth ? request.oauthCompletionUrl : appConfig.oauthRedirectURI;
                authSession.credentials.scopes = [appConfig.oauthScopes allObjects];
                [authSession.oauthCoordinator authenticateWithCredentials:authSession.credentials];
            }];
        }];

    });
    return self.authSessions[sceneId].isAuthenticating;
}

- (BOOL)authenticateWithRequestOnBehalfOfSpApp:(SFSDKAuthRequest *)request spAppCredentials:(SFOAuthCredentials *)spAppCrendetials completion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    SFSDKAuthSession *authSession = [[SFSDKAuthSession alloc] initWith:request credentials:nil spAppCredentials:spAppCrendetials];
    authSession.isAuthenticating = YES;
    authSession.authFailureCallback = failureBlock;
    authSession.authSuccessCallback = completionBlock;
    authSession.oauthCoordinator.delegate = self;
    self.authSessions[authSession.sceneId] = authSession;
    dispatch_async(dispatch_get_main_queue(), ^{
        [SFSDKWebViewStateManager removeSessionForcefullyWithCompletionHandler:^{
            [authSession.oauthCoordinator authenticate];
        }];
        
    });
    return self.authSessions[authSession.sceneId].isAuthenticating;
}

- (BOOL)loginWithJwtToken:(NSString *)jwtToken completion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    NSAssert(jwtToken.length > 0, @"JWT token value required.");
    SFSDKAuthRequest *request = [self defaultAuthRequest];
    request.jwtToken = jwtToken;
    return [self authenticateWithRequest:request
                               loginHint:nil
                              completion:completionBlock
                                 failure:failureBlock
                      frontDoorBridgeUrl:nil
                            codeVerifier:nil];
}

- (void)logout {
    [self logoutUser:[SFUserAccountManager sharedInstance].currentUser];
}

- (void)logout:(SFLogoutReason)reason {
    [self logoutUser:[SFUserAccountManager sharedInstance].currentUser reason:reason];
}

- (void)logoutUser:(SFUserAccount *)user {
    [self logoutUser:user reason:SFLogoutReasonUnknown];
}

- (void)logoutUser:(SFUserAccount *)user reason:(SFLogoutReason)reason {
  
    // No-op, if the user is not valid.
    if (user == nil) {
        [SFSDKCoreLogger i:[self class] format:@"logoutUser: user is nil. No action taken."];
        return;
    }

    // End App Attestation checks before the account enters LoggingOut.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate this account's checks before
     asynchronous logout work
     While holding _accountsLock, we invalidate the account's
     AppAttestationRequestValidity before entering LoggingOut. If preparation
     of the Salesforce attestation parameter finishes while push-notification
     cleanup is still running, the old account check still fails. Saved App
     Attest key identifiers and unfinished attempts to register those keys with
     Salesforce are preserved.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    [_accountsLock lock];
    [SFSDKAppAttestation invalidateAppAttestationAccountAndRememberLogout:user];
    BOOL loggingOutTransitionSucceeded = [user transitionToLoginState:SFUserAccountLoginStateLoggingOut];
    [_accountsLock unlock];
    if (!loggingOutTransitionSucceeded) {

        // SFUserAccount already logs the transition failure.
        return;
    }
    
    // Before starting actual logout (which will tear down SFRestAPI), first unregister from push notifications if needed
    __weak typeof(self) weakSelf = self;
    [[SFPushNotificationManager sharedInstance] unregisterSalesforceNotificationsWithCompletionBlock:user
                                                                                     completionBlock:^void() {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf postPushUnregistration:user logoutReason:reason];
    }];
}

- (void)restartAuthentication:(SFSDKAuthSession *)session {
    [session.oauthCoordinator stopAuthentication];
    __weak typeof(self) weakSelf = self;
    UIScene *scene = session.oauthRequest.scene;
    [self dismissAuthViewControllerIfPresentForScene:scene completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        strongSelf.authSessions[scene.session.persistentIdentifier].isAuthenticating = NO;
        // LFA passes its hint via the request's loginAsAdminLoginHint override
        // (consulted in authenticateWithRequest:); other restart paths intentionally
        // pass nil so a hint set on a prior session does not bleed across server changes.
        [strongSelf authenticateWithRequest:session.oauthRequest
                                  loginHint:nil
                                 completion:session.authSuccessCallback
                                    failure:session.authFailureCallback
                         frontDoorBridgeUrl:nil
                               codeVerifier:nil];
    }];
}

- (void)postPushUnregistration:(SFUserAccount *)user logoutReason:(SFLogoutReason)reason {
    
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self postPushUnregistration:user logoutReason:reason];
        });
        return;
    }

    [SFSDKCoreLogger d:[self class] format:@"Logging out user '%@'.", user.idData.username];
    
    //save for use with didLogout notification
    NSString *userId = user.credentials.userId;
    NSString *orgId = user.credentials.organizationId;
    NSString *communityId = user.credentials.communityId;
    NSNumber *logoutReason = [NSNumber numberWithInteger:reason];
    
    NSDictionary *userInfo = @{ kSFNotificationUserInfoAccountKey : user,
                                kSFNotificationUserInfoLogoutReasonKey: logoutReason };
    [[NSNotificationCenter defaultCenter]  postNotificationName:kSFNotificationUserWillLogout
                                                         object:self
                                                       userInfo:userInfo];

    [self deleteAccountForUser:user error:nil];
    if (user.credentials.identifier.length > 0) {
        [SFSDKDPoPKeyStore.shared deleteForCredentials:user.credentials];
        [SFSDKDPoPNonceCache.shared clearForScope:user.credentials.identifier];
    }
    id<SFSDKOAuthProtocol> authClient = self.authClient();
    [authClient revokeRefreshToken:user.credentials reason:reason];
    BOOL isCurrentUser = [user isEqual:self.currentUser];
    if (isCurrentUser) {
        [self setCurrentUserInternal:nil];
    }

    [SFSDKWebViewStateManager resetSessionCookie];
    
    //restore these id's inorder to enable post logout cleanup of components
    // TODO: Revisit the userInfo data structure of kSFNotificationUserDidLogout in 7.0.
    // Technically, an SFUserAccount should not continue to exist after logout.  The
    // identifying data here would be better organized into a standalone data structure.
    user.credentials.userId = userId;
    user.credentials.organizationId = orgId;
    user.credentials.communityId = communityId;
    
    NSNotification *logoutNotification = [NSNotification notificationWithName:kSFNotificationUserDidLogout object:self userInfo:userInfo];
    [[NSNotificationCenter defaultCenter] postNotification:logoutNotification];

    //post a notification if all users of the given org have logged out.
    if (![self orgHasLoggedInUsers:orgId]) {
        SFNotificationUserInfo *sfUserInfo = [[SFNotificationUserInfo alloc] initWithUser:user];
        
        NSDictionary *notificationUserInfo = @{ kSFNotificationUserInfoKey : sfUserInfo };
        NSNotification *orgLogoutNotification = [NSNotification notificationWithName:kSFNotificationOrgDidLogout object:self userInfo:notificationUserInfo];
        [[NSNotificationCenter defaultCenter] postNotification:orgLogoutNotification];
    }
    
    // NB: There's no real action that can be taken if this login state transition fails.  At any rate,
    // it's an unlikely scenario.
    [user transitionToLoginState:SFUserAccountLoginStateNotLoggedIn];
    [self dismissAuthViewControllerIfPresent];
}

- (void)logoutAllUsers {
    // Log out all other users, then the current user.
    NSArray *userAccounts = [self allUserAccounts];
    for (SFUserAccount *account in userAccounts) {
        if (account != self.currentUser) {
            [self logoutUser:account];
        }
    }
    [self logoutUser:[SFUserAccountManager sharedInstance].currentUser];
}

- (void)dismissAuthViewControllerIfPresent {
    NSArray *scenes = [SFApplicationHelper sharedApplication].connectedScenes.allObjects;
    for (UIScene *scene in scenes) {
        [self dismissAuthViewControllerIfPresentForScene:scene completion:nil];
    }
}

- (void)dismissAuthViewControllerIfPresentForScene:(UIScene *)scene completion:(void (^)(void))completionBlock {
    if (![NSThread isMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{
            [self dismissAuthViewControllerIfPresentForScene:scene completion:completionBlock];
        });
        return;
    }

    SFSDKWindowContainer *authWindow = [[SFSDKWindowManager sharedManager] authWindow:scene];
    if (![[SFSDKWindowManager sharedManager] authWindow:scene].isEnabled) {
        if (completionBlock) completionBlock();
        return;
    }

    UIViewController *presentedViewController = authWindow.viewController.presentedViewController;
    if (presentedViewController && presentedViewController.isBeingPresented) {
        [presentedViewController dismissViewControllerAnimated:NO completion:^{
            [[[SFSDKWindowManager sharedManager] authWindow:scene] dismissWindowAnimated:NO withCompletion:^{
                if (completionBlock) {
                    completionBlock();
                }
            }];
        }];
    } else {
        [[[SFSDKWindowManager sharedManager] authWindow:scene] dismissWindowAnimated:NO withCompletion:^{
            if (completionBlock) {
                completionBlock();
            }
        }];
    }
}

- (void)migrateRefreshToken:(SFUserAccount *)user
               newAppConfig:(SFSDKAppConfig *)newAppConfig
                    success:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                    failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    [self migrateRefreshToken:user newAppConfig:newAppConfig useDPoP:nil success:completionBlock failure:failureBlock];
}

- (void)migrateRefreshToken:(SFUserAccount *)user
               newAppConfig:(SFSDKAppConfig *)newAppConfig
                    useDPoP:(nullable NSNumber *)useDPoP
                    success:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
                    failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {

    // Store the migrated user's credentials to revoke them once migration completes. Snapshot the
    // passed-in `user`, not `self.currentUser`: the two differ when upgrading a background account,
    // and revoking currentUser's token here would sign out the wrong user.
    SFOAuthCredentials *preMigrationCredentials = user.credentials;

    // Creating a SFSDKAuthRequest and SFSDKAuthSession
    SFSDKAuthRequest *request = [self migrateRefreshAuthRequest:newAppConfig];
    request.useDPoP = useDPoP;
    SFSDKAuthSession *authSession = [[SFSDKAuthSession alloc] initWith:request credentials:nil];
    authSession.isAuthenticating = YES;
    // Snapshot DPoP-ness before the revoke block below can mutate `preMigrationCredentials`:
    // `revokeRefreshToken:` synchronously clears `tokenType` (and other fields) on the credentials
    // object it's handed, so reading `tokenType` after that call would always see it as non-DPoP.
    BOOL preMigrationWasDPoP = [SFSDKDPoPRequestDecorator isDPoPTokenType:preMigrationCredentials.tokenType];
    authSession.authSuccessCallback = ^(SFOAuthInfo *authInfo, SFUserAccount *newUserAccount) {
        if (preMigrationCredentials != nil && ![preMigrationCredentials.refreshToken isEqualToString:newUserAccount.credentials.refreshToken]) {

            id<SFSDKOAuthProtocol> authClient = self.authClient();
            [authClient revokeRefreshToken:preMigrationCredentials reason:SFLogoutReasonRefreshTokenRotated];
        }

        // Downgrade cleanup: if this migration moved the user off a DPoP-bound identifier onto a
        // non-DPoP one, the pre-migration DPoP key pair and nonce-cache entries are now obsolete
        // and would otherwise leak until logout. Only reclaim them once the migration has actually
        // succeeded with a non-DPoP result — a failed/cancelled migration (authFailureCallback)
        // leaves the original DPoP session untouched and fully functional.
        if (preMigrationWasDPoP
            && ![SFSDKDPoPRequestDecorator isDPoPTokenType:newUserAccount.credentials.tokenType]
            && preMigrationCredentials.identifier.length > 0) {
            [SFSDKDPoPKeyStore.shared deleteForCredentials:preMigrationCredentials];
            [SFSDKDPoPNonceCache.shared clearForScope:preMigrationCredentials.identifier];
        }

        if (completionBlock) {
            completionBlock(authInfo, newUserAccount);
        }
    };
    authSession.authFailureCallback = failureBlock;
    authSession.oauthCoordinator.delegate = self;
    authSession.identityCoordinator.delegate = self;
    self.authSessions[authSession.sceneId] = authSession;
    
    // Kicking off the actual migration (will load front-door approval URL in web view)
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        // Guard: if the session was removed before this block ran (e.g. the caller
        // manually invoked the success/failure callback in a test, or another code
        // path cancelled the session), skip the OAuth kick-off so no stale
        // coordinator attempts to fire a network request for a dead session.
        if (!strongSelf || !strongSelf.authSessions[authSession.sceneId]) { return; }
        [strongSelf dismissAuthViewControllerIfPresentForScene:authSession.oauthRequest.scene completion:^{
            if (!strongSelf.authSessions[authSession.sceneId]) { return; }
            [authSession.oauthCoordinator migrateRefreshToken:user];
        }];
    });
}

- (void)upgradeToDPoP:(SFUserAccount *)user
               success:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
               failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    // No-op if the session is already DPoP-bound: there's nothing to migrate, so return the
    // user unchanged rather than kicking off a needless re-authentication.
    if ([SFSDKDPoPRequestDecorator isDPoPTokenType:user.credentials.tokenType]) {
        if (completionBlock) {
            completionBlock(nil, user);
        }
        return;
    }
    SFOAuthCredentials *credentials = user.credentials;
    SFSDKAppConfig *sameAppConfig = [[SFSDKAppConfig alloc] initWithDict:@{
        @"remoteAccessConsumerKey": credentials.clientId ?: @"",
        @"oauthRedirectURI": credentials.redirectUri ?: @"",
        @"oauthScopes": credentials.scopes ?: @[]
    }];
    [self migrateRefreshToken:user newAppConfig:sameAppConfig useDPoP:@YES success:completionBlock failure:failureBlock];
}

- (void)downgradeFromDPoP:(SFUserAccount *)user
               success:(SFUserAccountManagerSuccessCallbackBlock)completionBlock
               failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    // No-op if the session is already unbound (Bearer): there's nothing to migrate, so return
    // the user unchanged rather than kicking off a needless re-authentication.
    if (![SFSDKDPoPRequestDecorator isDPoPTokenType:user.credentials.tokenType]) {
        if (completionBlock) {
            completionBlock(nil, user);
        }
        return;
    }
    SFOAuthCredentials *credentials = user.credentials;
    SFSDKAppConfig *sameAppConfig = [[SFSDKAppConfig alloc] initWithDict:@{
        @"remoteAccessConsumerKey": credentials.clientId ?: @"",
        @"oauthRedirectURI": credentials.redirectUri ?: @"",
        @"oauthScopes": credentials.scopes ?: @[]
    }];
    [self migrateRefreshToken:user newAppConfig:sameAppConfig useDPoP:@NO success:completionBlock failure:failureBlock];
}


#pragma mark - SFOAuthCoordinatorDelegate
- (void)oauthCoordinatorWillBeginAuthentication:(SFOAuthCoordinator *)coordinator authInfo:(SFOAuthInfo *)info {
    NSDictionary *userInfo = @{ kSFNotificationUserInfoCredentialsKey: coordinator.credentials,
                                kSFNotificationUserInfoAuthTypeKey: coordinator.authInfo };
    [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserWillLogIn
                                                        object:self
                                                      userInfo:userInfo];
}

- (void)oauthCoordinatorDidAuthenticate:(SFOAuthCoordinator *)coordinator authInfo:(SFOAuthInfo *)info {
     [self loggedIn:NO coordinator:coordinator notifyDelegatesOfFailure:YES];
}

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator didFailWithError:(NSError *)error authInfo:(nullable SFOAuthInfo *)info {
    coordinator.authSession.authError = error;

    // check if the request was initiated by spapp (idp scenario only)
    if (coordinator.authSession.oauthRequest.authenticateRequestFromSPApp) {
       [SFSDKIDPAuthHelper invokeSPAppWithError:coordinator.spAppCredentials error:error reason:@"User cancelled authentication"];
        return;
    }
    
    coordinator.authSession.notifiesDelegatesOfFailure = YES;
    [self handleFailure:error session:coordinator.authSession];
}

- (BOOL)oauthCoordinatorIsNetworkAvailable:(SFOAuthCoordinator*)coordinator {
     __block BOOL result = YES;
    [self enumerateDelegates:^(id <SFUserAccountManagerDelegate> delegate) {
        if ([delegate respondsToSelector:@selector(userAccountManagerIsNetworkAvailable:)]) {
            result &= [delegate userAccountManagerIsNetworkAvailable:self];
        }
    }];
    return result;
}

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator willBeginBrowserAuthentication:(SFOAuthBrowserFlowCallbackBlock)callbackBlock {
    coordinator.authSession.authCoordinatorBrowserBlock = callbackBlock;
    SFBiometricAuthenticationManagerInternal *bioAuthManager = [SFBiometricAuthenticationManagerInternal shared];
    // Per-scene one-shot suppression armed by -lock: for the browser attempt it triggers on this
    // scene. Consume only this scene's flag so being locked never suppresses a later attempt
    // (fallback picker, gear-menu retry) and one scene's consume can't drain another's — login()
    // fans out to every connected scene and each reaches this gate independently.
    BOOL suppress = [bioAuthManager consumeBrowserAuthenticationSuppressionForSceneId:coordinator.authSession.sceneId];
    if (suppress) {
        // Biometric is locked: suppress the browser and show the picker as the fallback landing
        // screen behind the biometric prompt -lock: already presented.
        callbackBlock(NO);
        [self presentLoginHostListViewControllerForBiometricFallback:coordinator.authSession];
    } else {
        callbackBlock(YES);
    }
}

// Presents the login-host picker as the fallback landing screen when Advanced Auth is suppressed
// for a biometric-locked user, mirroring oauthCoordinatorDidCancelBrowserAuthentication:'s picker
// presentation. Driven explicitly since callbackBlock(NO) triggers no cancel delegate.
- (void)presentLoginHostListViewControllerForBiometricFallback:(SFSDKAuthSession *)authSession {
    if (self.authCancelledByUserHandlerBlock) {
        self.authCancelledByUserHandlerBlock();
        return;
    }
    SFSDKLoginHostListViewController *hostListViewController = [[SFSDKLoginHostListViewController alloc] initWithStyle:UITableViewStylePlain];
    hostListViewController.delegate = self;
    SFSDKNavigationController *controller = [[SFSDKNavigationController alloc] initWithRootViewController:hostListViewController];
    hostListViewController.hidesCancelButton = YES;
    hostListViewController.presentedAsLoginScreen = YES;
    controller.modalPresentationStyle = UIModalPresentationFullScreen;
    UIScene *scene = authSession.oauthRequest.scene;
    [[[SFSDKWindowManager sharedManager] authWindow:scene] presentWindowAnimated:NO withCompletion:^{
        [[[SFSDKWindowManager sharedManager] authWindow:scene].viewController presentViewController:controller animated:NO completion:nil];
    }];
}

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator displayAlertMessage:(NSString*)message completion:(dispatch_block_t)completion {
  
    SFSDKAlertMessage *messageObject = [SFSDKAlertMessage messageWithBlock:^(SFSDKAlertMessageBuilder *builder) {
       builder.actionOneTitle = [SFSDKResourceUtils localizedString:@"authAlertOkButton"];
       builder.alertTitle = @"Authentication";
       builder.actionOneCompletion = completion;
   }];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.alertDisplayBlock(messageObject, [[SFSDKWindowManager sharedManager] authWindow:coordinator.authSession.oauthRequest.scene]);
   });
    
}

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator displayConfirmationMessage:(NSString*)message completion:(void (^)(BOOL result))completion {
   SFSDKAlertMessage *messageObject = [SFSDKAlertMessage messageWithBlock:^(SFSDKAlertMessageBuilder *builder) {
        builder.actionOneTitle = [SFSDKResourceUtils localizedString:@"authAlertOkButton"];
        builder.actionTwoTitle = [SFSDKResourceUtils localizedString:@"authAlertCancelButton"];
        builder.alertTitle = @"";
        builder.alertMessage = message;
        builder.actionOneCompletion = ^{
            if (completion) completion(YES);
        };
        builder.actionTwoCompletion = ^{
            if (completion) completion(NO);
        };
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        self.alertDisplayBlock(messageObject, [[SFSDKWindowManager sharedManager] authWindow:coordinator.authSession.oauthRequest.scene]);
    });
}
// IDP related code fetched as an identity provider app
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (void)oauthCoordinatorDidFetchAuthCode:(SFOAuthCoordinator *)coordinator authInfo:(SFOAuthInfo *)authInfo {
    SFSDKAuthCommand *authCommand;
    NSString *keychainReference = coordinator.authSession.oauthRequest.keychainReference;
    if (keychainReference) { // IDP request to SP
        SFSDKIDPAuthCodeLoginRequestCommand *command = [[SFSDKIDPAuthCodeLoginRequestCommand alloc] init];
        command.userHint = [self encodeUserIdentity:[self currentUserIdentity]];
        command.keychainReference = keychainReference;
        command.keychainGroup = coordinator.authSession.oauthRequest.keychainGroup;
        command.authCode = coordinator.authSession.spAppCredentials.authCode;
        authCommand = command;
    } else { // SP - IDP response
        SFSDKSPLoginResponseCommand *command = [[SFSDKSPLoginResponseCommand alloc] init];
        command.authCode = coordinator.authSession.spAppCredentials.authCode;
        authCommand = command;
    }
    
    NSString *spAppRedirectUri = coordinator.authSession.spAppCredentials.redirectUri;
    NSURL *spAppURL = [NSURL URLWithString:spAppRedirectUri];
    authCommand.scheme = spAppURL.scheme;
    
    // Fetched auth code as an idp app
    [SFSDKIDPAuthHelper invokeSPApp:[authCommand requestURL] completion:^(BOOL result) {
        [self dismissAuthViewControllerIfPresent];
    }];
}
#pragma clang diagnostic pop

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator didBeginAuthenticationWithView:(WKWebView *)view {
    SFLoginViewController *loginViewController = [self createLoginViewControllerInstance:coordinator];
    loginViewController.oauthView = view;
    SFSDKAuthViewHolder *viewHolder = [SFSDKAuthViewHolder new];
    viewHolder.loginController = loginViewController;
    viewHolder.scene = coordinator.authSession.oauthRequest.scene;
    
    void (^authViewDisplayBlock)(void) = ^{
        
        self.authViewHandler.authViewDisplayBlock(viewHolder);
        if (coordinator.frontdoorBridgeLoginOverride) {
            NSString *errorTitle = nil;
            NSString *errorMessage = nil;
            if (!coordinator.frontdoorBridgeLoginOverride.matchesConsumerKey) {
                errorTitle = [SFSDKResourceUtils localizedString:@"Error"];
                errorMessage = [SFSDKResourceUtils localizedString:@"authAlertFrontdoorLoginUrlConsumerKeyMismatch"];
            }
            if (errorTitle && errorMessage) {
                UIAlertController* alertController = [UIAlertController
                                                      alertControllerWithTitle:errorTitle
                                                      message:errorMessage
                                                      preferredStyle:UIAlertControllerStyleAlert];
                [alertController addAction:[UIAlertAction actionWithTitle:[SFSDKResourceUtils localizedString:@"OK"] style:UIAlertActionStyleDefault handler:nil]];
                [loginViewController
                 presentViewController:alertController
                 animated:true
                 completion:nil];
            }
        }
    };
    
    // Ensure this runs on the main thread.  Has to be sync, because the coordinator expects the auth view
    // to be added to a superview by the end of this method.
    if (![NSThread isMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), authViewDisplayBlock);
    } else {
        authViewDisplayBlock();
    }
}

- (void)oauthCoordinator:(SFOAuthCoordinator *)coordinator didBeginAuthenticationWithSession:(ASWebAuthenticationSession *)session {
    SFSDKAuthViewHolder *viewHolder = [SFSDKAuthViewHolder new];
    viewHolder.isAdvancedAuthFlow = YES;
    viewHolder.session = session;
    viewHolder.scene = coordinator.authSession.oauthRequest.scene;
    NSDictionary *userInfo = @{ kSFNotificationUserInfoCredentialsKey: coordinator.credentials,
                                kSFNotificationUserInfoAuthTypeKey: coordinator.authInfo };
    [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserWillShowAuthView object:self  userInfo:userInfo];
    self.authViewHandler.authViewDisplayBlock(viewHolder);
}

- (void)oauthCoordinatorDidBeginNativeAuthentication:(SFOAuthCoordinator *)coordinator {
    SFSDKAuthViewHolder *viewHolder = [SFSDKAuthViewHolder new];
    viewHolder.scene = coordinator.authSession.oauthRequest.scene;
    
    // Ensure this runs on the main thread.  Has to be sync, because the coordinator expects the auth view
    // to be added to a superview by the end of this method.
    if (![NSThread isMainThread]) {
       dispatch_sync(dispatch_get_main_queue(), ^{
           self.authViewHandler.authViewDisplayBlock(viewHolder);
       });
    } else {
       self.authViewHandler.authViewDisplayBlock(viewHolder);
    }
}

- (void)oauthCoordinatorDidCancelBrowserAuthentication:(SFOAuthCoordinator *)coordinator {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self oauthCoordinatorDidCancelBrowserAuthentication:coordinator];
        });
        return;
    }

    // When "Login for Admin" initiated the browser auth, clear the flag and
    // its My Domain / login hint overrides, then restart the WebView login
    // flow against the originally configured host instead of showing the
    // server picker. For Welcome Discovery, this means the user lands back
    // on the discovery page and re-picks an account.
    if (coordinator.authSession.oauthRequest.loginAsAdmin) {
        coordinator.authSession.oauthRequest.loginAsAdmin = NO;
        coordinator.authSession.oauthRequest.loginAsAdminMyDomain = nil;
        coordinator.authSession.oauthRequest.loginAsAdminLoginHint = nil;
        [self restartAuthentication:coordinator.authSession];
        return;
    }

    if (self.nativeLoginEnabled && self.shouldFallbackToWebAuthentication) {
        self.shouldFallbackToWebAuthentication = NO;
        [self stopCurrentAuthentication:nil];
        [self loginWithCompletion:^(SFOAuthInfo* authInfo, SFUserAccount* user) { } failure:^(SFOAuthInfo* authInfo, NSError* error) { }];
        return;
    }

    SFOAuthInfo *authInfo = [[SFOAuthInfo alloc] initWithAuthType:SFOAuthTypeAdvancedBrowser];
    NSDictionary *userInfo = @{ kSFNotificationUserInfoCredentialsKey: coordinator.credentials,
                               kSFNotificationUserInfoAuthTypeKey: authInfo };
    [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserCancelledAuth
                                                       object:self userInfo:userInfo];
    if (!self.authCancelledByUserHandlerBlock) {
           SFSDKLoginHostListViewController *hostListViewController = [[SFSDKLoginHostListViewController alloc] initWithStyle:UITableViewStylePlain];
           hostListViewController.delegate = self;
           SFSDKNavigationController *controller = [[SFSDKNavigationController alloc] initWithRootViewController:hostListViewController];
           hostListViewController.hidesCancelButton = YES;
           // This is the screen the user lands on in the forced-advanced-auth path (e.g. after
           // cancelling the browser), where SFLoginViewController is never created. Mark it as the
           // standalone login screen so it surfaces the back button and gear / "Login Options"
           // menu that would otherwise live on SFLoginViewController.
           hostListViewController.presentedAsLoginScreen = YES;
           controller.modalPresentationStyle = UIModalPresentationFullScreen;
        [[[SFSDKWindowManager sharedManager] authWindow:coordinator.authSession.oauthRequest.scene] presentWindowAnimated:NO withCompletion:^{
            [[[SFSDKWindowManager sharedManager] authWindow:coordinator.authSession.oauthRequest.scene].viewController presentViewController:controller animated:NO completion:nil];
           }];
    } else {
        self.authCancelledByUserHandlerBlock();
    }
}

#pragma mark - SFIdentityCoordinatorDelegate

- (void)identityCoordinatorRetrievedData:(SFIdentityCoordinator *)coordinator {
    [self retrievedIdentityData:coordinator.authSession];
}

- (void)identityCoordinator:(SFIdentityCoordinator *)coordinator didFailWithError:(NSError *)error {
    SFSDKAuthSession *session = coordinator.authSession;
    if (session.oauthCoordinator.useNativeAuth && (!session.isAuthenticating
            || self.authSessions[session.sceneId] != session || session.identityCoordinator != coordinator)) { return; }
   if (error.code == kSFIdentityErrorMissingParameters) {
        // No retry, as missing parameters are fatal
        [SFSDKCoreLogger e:[self class] format:@"Missing parameters attempting to retrieve identity data.  Error domain: %@, code: %ld, description: %@", [error domain], [error code], [error localizedDescription]];
        id<SFSDKOAuthProtocol> authClient = self.authClient();
        [authClient revokeRefreshToken:coordinator.credentials reason:SFLogoutReasonUnexpectedResponse];
       [self handleFailure:error session:coordinator.authSession];
    } else {
        [SFSDKCoreLogger e:[self class] format:@"Error retrieving idData:%@", error];
        NSDictionary *nativeContext = session.oauthCoordinator.useNativeAuth ? [self nativeAuthenticationContextForSession:session] : nil;
        SFSDKAlertMessage *message = [SFSDKAlertMessage messageWithBlock:^(SFSDKAlertMessageBuilder *builder) {
            builder.actionOneTitle = [SFSDKResourceUtils localizedString:@"authAlertRetryButton"];
            builder.actionTwoTitle = [SFSDKResourceUtils localizedString:@"authAlertDismissButton"];
            builder.alertTitle = [SFSDKResourceUtils localizedString:@"authAlertErrorTitle"];
            builder.alertMessage = [NSString stringWithFormat:[SFSDKResourceUtils localizedString:@"authAlertConnectionErrorFormatString"], [error localizedDescription]];
            builder.actionOneCompletion = ^{
                  [coordinator initiateIdentityDataRetrieval];
            };
            if (nativeContext) {
                builder.actionTwoCompletion = ^{
                    if ([[self isCurrentNativeAuthentication:nativeContext] boolValue]
                            && session.identityCoordinator == coordinator) {
                        [self resetAuthentication:session];
                        // An alert can retain the failed session after it leaves authSessions.
                        [session.credentials revoke];
                    }
                };
            }
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.alertDisplayBlock(message, [[SFSDKWindowManager sharedManager] authWindow:coordinator.authSession.oauthRequest.scene]);
        });
    }
}
#pragma mark - SFLoginViewControllerDelegate

- (void)loginViewController:(SFLoginViewController *)loginViewController didChangeLoginHost:(SFSDKLoginHost *)newLoginHost {
    NSDictionary *userInfo = @{kSFNotificationPreviousLoginHost: self.loginHost, kSFNotificationCurrentLoginHost: newLoginHost.host};
    self.loginHost = newLoginHost.host;
    NSNotification *loginHostChangedNotification = [NSNotification notificationWithName:kSFNotificationDidChangeLoginHost object:self userInfo:userInfo];
    [[NSNotificationCenter defaultCenter] postNotification:loginHostChangedNotification];
    NSString *sceneId = loginViewController.view.window.windowScene.session.persistentIdentifier;
    self.authSessions[sceneId].oauthRequest.loginHost = newLoginHost.host;
    [self restartAuthenticationForViewController:loginViewController];
}

- (void)loginViewControllerDidClearCache:(SFLoginViewController *)loginViewController {
    [SFSDKWebViewStateManager clearCacheWithCompletionHandler:^{
        [self restartAuthenticationForViewController:loginViewController];
    }];
}

- (void)loginViewControllerDidClearCookies:(SFLoginViewController *)loginViewController {
    [SFSDKWebViewStateManager removeSessionForcefullyWithCompletionHandler:^{
        [self restartAuthenticationForViewController:loginViewController];
    }];
}

- (void)loginViewControllerDidReload:(SFLoginViewController *)loginViewController {
    [self restartAuthenticationForViewController:loginViewController];
}

- (void)loginViewControllerDidSelectLoginForAdmin:(SFLoginViewController *)loginViewController {
    NSString *sceneId = loginViewController.view.window.windowScene.session.persistentIdentifier;
    SFSDKAuthSession *session = self.authSessions[sceneId];
    SFOAuthCoordinator *coordinator = session.oauthCoordinator;

    // Phase-1 Welcome Discovery: a discovery host is loaded but the user has not
    // yet picked an account, so credentials.domain is still the discovery host
    // and we have no My Domain to advance to. Switching to ASWebAuthenticationSession
    // here would launch the browser against welcome.salesforce.com — wrong UX.
    // No-op until phase 2 lands.
    if ([SFDomainDiscoveryCoordinator isDiscoveryDomain:session.oauthRequest.loginHost] && !coordinator.domainUpdated) {
        [SFSDKCoreLogger w:[self class] format:@"%@: Login for Admin is not available before a My Domain has been selected on the Welcome Discovery page; ignoring.", NSStringFromSelector(_cmd)];
        return;
    }

    // Phase-2 Welcome Discovery (or a non-discovery host): record the resolved
    // My Domain and login hint as LFA-scoped overrides on the request. The
    // request's loginHost is left untouched so that Reload / Clear Cache /
    // post-cancel restart continue to use the originally configured host.
    // These overrides are in-memory only and are cleared on LFA cancel.
    session.oauthRequest.loginAsAdminMyDomain = coordinator.credentials.domain.length > 0 ? coordinator.credentials.domain : nil;
    session.oauthRequest.loginAsAdminLoginHint = coordinator.loginHint.length > 0 ? coordinator.loginHint : nil;
    session.oauthRequest.loginAsAdmin = YES;
    [self restartAuthenticationForViewController:loginViewController];
}

- (void)loginViewControllerDidChangeLoginOptions:(SFLoginViewController *)loginViewController {
    [self restartAuthenticationForViewController:loginViewController recreateAuthRequest:YES];
}

- (void)restartAuthenticationForViewController:(SFLoginViewController *)loginViewController {
    [self restartAuthenticationForViewController:loginViewController recreateAuthRequest:NO];
}

- (void)restartAuthenticationForViewController:(SFLoginViewController *)loginViewController recreateAuthRequest:(BOOL)recreateAuthRequest {
    NSString *sceneId = loginViewController.view.window.windowScene.session.persistentIdentifier;

    SFSDKAuthSession* session = self.authSessions[sceneId];

    // Recreate the oauth request
    // Otherwise changes to consumer key / callback url or scopes will not get picked up
    if (recreateAuthRequest) {
        session.oauthRequest = [self authRequestAfterLoginOptionsChangeForSession:session];
    }
    
    [self restartAuthentication:session];
}

- (void)restartAuthenticationAfterLoginOptionsChangeForScene:(UIScene *)scene {
    UIScene *sceneToRestart = scene ?: [[SFSDKWindowManager sharedManager] defaultScene];
    SFSDKAuthSession *session = self.authSessions[sceneToRestart.session.persistentIdentifier];
    if (!session) {
        [SFSDKCoreLogger w:[self class] format:@"No auth session to restart after a Login Options change."];
        return;
    }
    session.oauthRequest = [self authRequestAfterLoginOptionsChangeForSession:session];
    [self restartAuthentication:session];
}

#pragma mark - SFSDKLoginHostDelegate
- (void)hostListViewControllerDidSelectLoginHost:(SFSDKLoginHostListViewController *)hostListViewController {
    [self loginHostSelected:hostListViewController];
}

- (void)hostListViewController:(SFSDKLoginHostListViewController *)hostListViewController didChangeLoginHost:(SFSDKLoginHost *)newLoginHost {
    [_accountsLock lock];
    NSDictionary *userInfo = @{kSFNotificationPreviousLoginHost: self.loginHost, kSFNotificationCurrentLoginHost: newLoginHost.host};
    self.previousLoginHost = self.loginHost;
    self.loginHost = newLoginHost.host;
    NSNotification *loginHostChangedNotification = [NSNotification notificationWithName:kSFNotificationDidChangeLoginHost object:self userInfo:userInfo];
    [[NSNotificationCenter defaultCenter] postNotification:loginHostChangedNotification];
    NSString *sceneId = hostListViewController.navigationController.visibleViewController.view.window.windowScene.session.persistentIdentifier;
    [self.authSessions objectForKey:sceneId].oauthRequest.loginHost = newLoginHost.host;
    [_accountsLock unlock];
}

- (void)hostListViewControllerDidAddLoginHost:(SFSDKLoginHostListViewController *)hostListViewController {
    [self loginHostSelected:hostListViewController];
}

- (void)hostListViewControllerDidChangeLoginOptions:(SFSDKLoginHostListViewController *)hostListViewController {
    // Reached from the host list's gear menu in the forced-advanced-auth path. Recreate the
    // auth request and restart so changed login options (e.g. forceAdvancedAuthentication) take
    // effect, mirroring loginViewControllerDidChangeLoginOptions: on the WebView screen.
    NSString *sceneId = hostListViewController.view.window.windowScene.session.persistentIdentifier;
    SFSDKAuthSession *session = self.authSessions[sceneId];
    if (!session) {
        // A stale picker cannot resume authentication after its session is gone.
        [hostListViewController dismissViewControllerAnimated:YES completion:nil];
        [SFSDKCoreLogger w:[self class] format:@"No auth session to restart after a host picker Login Options change."];
        return;
    }
    session.oauthRequest = [self authRequestAfterLoginOptionsChangeForSession:session];
    [self restartAuthentication:session];
}

- (void)loginHostSelected:(SFSDKLoginHostListViewController *)hostListViewController {
    NSString *sceneId = hostListViewController.navigationController.visibleViewController.view.window.windowScene.session.persistentIdentifier;
    SFSDKAuthSession *session = [self.authSessions objectForKey:sceneId];
    [hostListViewController dismissViewControllerAnimated:YES completion:nil];
    if (!session) {
        [SFSDKCoreLogger w:[self class] format:@"No auth session to restart after a login host selection."];
        return;
    }
    [self restartAuthentication:session];
}

#pragma mark - SFSDKLoginFlowSelectionViewDelegate (SP App flow Related Actions)

-(void)loginFlowSelectionIDPSelected:(UIViewController *)controller options:(NSDictionary *)appOptions {
    //User picked IDP flow from login Selection screen. start the idp flow.
    UIScene *scene = controller.view.window.windowScene;
    NSString *sceneId = scene.session.persistentIdentifier;
    NSString *loginHost = appOptions[kSFLoginHostParam];
    if (loginHost) {
        self.authSessions[sceneId].oauthCoordinator.credentials.domain = loginHost;
    }
    self.authSessions[sceneId].oauthRequest.appDisplayName = self.appDisplayName;
    [SFSDKIDPAuthHelper invokeIDPApp:self.authSessions[sceneId] completion:^(BOOL result) {
       [SFSDKCoreLogger d:[self class] format:@"Launched IDP App"];
    }];
}

-(void)loginFlowSelectionLocalLoginSelected:(UIViewController *)controller options:(NSDictionary *)appOptions  {
    __weak typeof (self) weakSelf = self;
    UIScene *scene = controller.view.window.windowScene;
    NSString *sceneId = scene.session.persistentIdentifier;
    [self dismissAuthViewControllerIfPresentForScene:scene completion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf authenticateWithRequest:strongSelf.authSessions[sceneId].oauthRequest
                                  loginHint:nil
                                 completion:strongSelf.authSessions[sceneId].authSuccessCallback
                                    failure:strongSelf.authSessions[sceneId].authFailureCallback
                         frontDoorBridgeUrl:nil
                               codeVerifier:nil];
    }];
}

#pragma mark - SFSDKUserSelectionViewDelegate (IDP App flow Related Actions)
- (void)createNewUser:(NSDictionary *)spAppOptions {
    //Create new user selected in IDP flow in the idp app mode.
    SFSDKAuthRequest *request = [self defaultAuthRequest];
    request.authenticateRequestFromSPApp = YES;
    SFOAuthCredentials *spAppCredentials = [self spAppCredentials:spAppOptions];
    __weak typeof(self) weakSelf = self;
    [self stopCurrentAuthentication:^(BOOL result) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf authenticateWithRequestOnBehalfOfSpApp:request spAppCredentials:spAppCredentials  completion:^(SFOAuthInfo *authInfo, SFUserAccount *user) {
            [strongSelf authenticateOnBehalfOfSPApp:user spAppCredentials:spAppCredentials authRequest:nil success:nil failure:^(NSError *error){
                [SFSDKIDPAuthHelper invokeSPAppWithError:spAppCredentials error:error reason:@"Failed refreshing credentials"];
            }];
        } failure:^(SFOAuthInfo *authInfo, NSError *error){
            [SFSDKIDPAuthHelper invokeSPAppWithError:spAppCredentials error:error reason:@"Failed refreshing credentials"];
        }];
    }];
    
}

- (void)selectedUser:(SFUserAccount *)user spAppContext:(NSDictionary *)spAppOptions {
     // User has been selected in the idp app mode.
    SFOAuthCredentials *spAppCredentials = [self spAppCredentials:spAppOptions];
    [self authenticateOnBehalfOfSPApp:[self currentUser] spAppCredentials:spAppCredentials authRequest:nil success:nil failure:^(NSError *error) {
        [SFSDKIDPAuthHelper invokeSPAppWithError:spAppCredentials error:error reason:@"Failed refreshing credentials"];
    }];
}

- (void)cancel:(NSDictionary *)spAppOptions {
   // User Cancelled auth in the idp app mode
    SFOAuthCredentials *spAppCredentials = [self spAppCredentials:spAppOptions];
    [SFSDKIDPAuthHelper invokeSPAppWithError:spAppCredentials error:nil reason:@"User cancelled Authentication"];
}

- (SFOAuthCredentials *)spAppCredentials:(NSDictionary *)callingAppOptions {
    
    NSString *clientId = callingAppOptions[kSFOAuthClientIdParam];
    SFOAuthCredentials *creds = [[SFOAuthCredentials alloc] initWithIdentifier:clientId clientId:clientId encrypted:NO];
    creds.redirectUri = callingAppOptions[kSFOAuthRedirectUrlParam];
    creds.challengeString = callingAppOptions[kSFChallengeParamName];
    creds.accessToken = nil;
    
    NSString *loginHost = callingAppOptions[kSFLoginHostParam];
    
    if (loginHost == nil || [loginHost sfsdk_isEmptyOrWhitespaceAndNewlines]){
        loginHost = self.loginHost;
    }
    creds.domain = loginHost;
    return creds;
}

#pragma mark - SFUserAccountDelegate management

- (void)addDelegate:(id<SFUserAccountManagerDelegate>)delegate {
    @synchronized(self) {
        if (delegate) {
            [self.delegates addObject:delegate];
        }
    }
}

- (void)removeDelegate:(id<SFUserAccountManagerDelegate>)delegate {
    @synchronized(self) {
        if (delegate) {
            [self.delegates removeObject:delegate];
        }
    }
}

- (void)enumerateDelegates:(void (^)(id<SFUserAccountManagerDelegate>))block {
    @synchronized(self) {
        for (id<SFUserAccountManagerDelegate> delegate in self.delegates) {
            if (block) block(delegate);
        }
    }
}

#pragma mark - Anonymous User
- (BOOL)isCurrentUserAnonymous {
    return self.currentUser == nil;
}

-(NSMutableDictionary *)userAccountMap {
    if(!_userAccountMap) {
        [self reload];
    }
    return _userAccountMap;
}

- (void)setAccountPersister:(id<SFUserAccountPersister>) persister {
    if(persister != _accountPersister) {
        [_accountsLock lock];
        _accountPersister = persister;
        [self reload];
        [_accountsLock unlock];
    }
}

- (BOOL)handleAdvancedAuthURL:(NSURL *)advancedAuthURL options:(NSDictionary *)options {
    BOOL result = NO;
    NSString *sceneId = options[kSFIDPSceneIdKey];
    if (!sceneId) {
        sceneId = [[SFSDKWindowManager sharedManager] defaultScene].session.persistentIdentifier;
    }
    if (self.authSessions[sceneId]) {
        result = [self.authSessions[sceneId].oauthCoordinator handleAdvancedAuthenticationResponse:advancedAuthURL];
    }
    return result;
}

#pragma mark Account management
- (NSArray *)allUserAccounts {
    return [self.userAccountMap allValues];
}

- (NSArray *)allUserIdentities {
    // Sort the identities
    NSArray *keys = nil;
    [_accountsLock lock];
     keys = [[self.userAccountMap allKeys] sortedArrayUsingSelector:@selector(compare:)];
    [_accountsLock unlock];
    return keys;
}

- (SFUserAccount *)accountForCredentials:(SFOAuthCredentials *) credentials {
    // Sort the identities
    SFUserAccount *account = nil;
    [_accountsLock lock];
    NSArray *keys = [self.userAccountMap allKeys];
    for (SFUserAccountIdentity *identity in keys) {
        if ([identity matchesCredentials:credentials]) {
            account = (self.userAccountMap)[identity];
            break;
        }
    }
    [_accountsLock unlock];
    return account;
}

/** Returns all existing account names in the keychain
 */
- (NSSet*)allExistingAccountNames {
    NSMutableDictionary *tokenQuery = [[NSMutableDictionary alloc] init];
    tokenQuery[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    tokenQuery[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    tokenQuery[(__bridge id)kSecReturnAttributes] = (id)kCFBooleanTrue;

    CFArrayRef outArr = nil;
    OSStatus result = [SFSDKSecItemOperations copyMatching:[NSDictionary dictionaryWithDictionary:tokenQuery] result:(CFTypeRef *)&outArr];
    if (noErr == result) {
        NSMutableSet *accounts = [NSMutableSet set];
        for (NSDictionary *info in (__bridge_transfer NSArray *)outArr) {
            NSString *accountName = info[(__bridge NSString*)kSecAttrAccount];
            if (accountName) {
                [accounts addObject:accountName];
            }
        }

        return accounts;
    } else {
        [SFSDKCoreLogger d:[self class] format:@"Error querying for all existing accounts in the keychain: %ld", result];
        return nil;
    }
}

/** Returns a unique user account identifier
 */
- (NSString*)uniqueUserAccountIdentifier:(NSString *)clientId {
    NSSet *existingAccountNames = [self allExistingAccountNames];

    // Make sure to build a unique identifier
    NSString *identifier = nil;
    while (nil == identifier || [existingAccountNames containsObject:identifier]) {
        u_int32_t randomNumber = arc4random();
        identifier = [NSString stringWithFormat:@"%@-%u", clientId, randomNumber];
    }

    return identifier;
}

- (SFUserAccount*)createUserAccount:(SFOAuthCredentials *)credentials {
    SFUserAccount *newAcct = [[SFUserAccount alloc] initWithCredentials:credentials];
    [self saveAccountForUser:newAcct error:nil];
    return newAcct;
}

- (NSString *)normalizedNativeLoginSite:(NSString *)loginUrl {
    if (loginUrl.length == 0) { return nil; }
    NSString *url = [loginUrl containsString:@"://"] ? loginUrl : [@"https://" stringByAppendingString:loginUrl];
    NSURLComponents *components = [NSURLComponents componentsWithString:url];
    if (components.host.length == 0) { return nil; }
    components.scheme = components.scheme.lowercaseString;
    components.host = components.host.lowercaseString;
    if (([components.scheme isEqualToString:@"https"] && components.port.integerValue == 443)
            || ([components.scheme isEqualToString:@"http"] && components.port.integerValue == 80)) {
        components.port = nil;
    }
    NSString *path = components.percentEncodedPath;
    while ([path hasSuffix:@"/"]) { path = [path substringToIndex:path.length - 1]; }
    components.percentEncodedPath = path;
    components.fragment = nil;
    return components.string;
}

- (SFSDKAuthSession *)nativeAuthSessionForConfiguration:(NSDictionary *)configuration {
    __block SFSDKAuthSession *result = nil;
    void (^resolve)(void) = ^{
        UIScene *scene = configuration[@"scene"] ?: [[[SalesforceSDKManager sharedManager] nativeLoginViewControllers] objectForKey:kSFDefaultNativeLoginViewControllerKey].view.window.windowScene;
        NSString *clientId = configuration[@"clientId"];
        NSString *redirectUri = configuration[@"redirectUri"];
        NSString *loginSite = [self normalizedNativeLoginSite:configuration[@"loginUrl"]];
        NSMutableArray<SFSDKAuthSession *> *matches = [NSMutableArray new];
        for (SFSDKAuthSession *session in self.authSessions.allValues) {
            BOOL sameScene = session.oauthRequest.scene == scene;
            if (session.isAuthenticating && session.oauthCoordinator.useNativeAuth && sameScene
                    && [session.oauthRequest.oauthClientId isEqualToString:clientId]
                    && [session.oauthRequest.oauthCompletionUrl isEqualToString:redirectUri]
                    && [[self normalizedNativeLoginSite:session.oauthRequest.loginHost] isEqualToString:loginSite]) {
                [matches addObject:session];
            }
        }
        if (matches.count == 1) {
            result = matches.firstObject;
        } else if (matches.count == 0 && (!scene || !self.authSessions[scene.session.persistentIdentifier])) {
            SFSDKAuthRequest *request = [self defaultAuthRequest];
            request.oauthClientId = clientId;
            request.oauthCompletionUrl = redirectUri;
            request.loginHost = configuration[@"loginUrl"];
            request.scene = scene;
            result = [[SFSDKAuthSession alloc] initWith:request credentials:nil];
            result.isAuthenticating = YES;
            result.oauthCoordinator.useNativeAuth = YES;
            self.authSessions[result.sceneId] = result;
        }
    };
    if ([NSThread isMainThread]) {
        resolve();
    } else {
        dispatch_sync(dispatch_get_main_queue(), resolve);
    }
    return result;
}

- (void)cleanupAbandonedNativeSession:(SFSDKAuthSession *)session {
    if (!session.oauthCoordinator.useNativeAuth) { return; }
    for (SFUserAccount *account in [self allUserAccounts]) {
        if ([account.credentials.identifier isEqualToString:session.credentials.identifier]) { return; }
    }
    for (SFSDKAuthSession *other in self.authSessions.allValues) {
        if (other != session && [other.credentials.identifier isEqualToString:session.credentials.identifier]) { return; }
    }
    [SFSDKDPoPKeyStore.shared deleteForCredentials:session.credentials];
    [SFSDKDPoPNonceCache.shared clearForScope:session.credentials.identifier];
}

- (NSDictionary *)beginNativeAuthentication:(NSDictionary *)configuration {
    if (![NSThread isMainThread]) {
        __block NSDictionary *context;
        dispatch_sync(dispatch_get_main_queue(), ^{ context = [self beginNativeAuthentication:configuration]; });
        return context;
    }
    SFSDKAuthSession *session = [self nativeAuthSessionForConfiguration:configuration];
    // A token already handed to identity retrieval is no longer an abandoned native attempt.
    if (!session || session.credentials.accessToken.length > 0) { return nil; }
    session.credentials.clientId = session.oauthRequest.oauthClientId;
    session.credentials.redirectUri = session.oauthRequest.oauthCompletionUrl;

    // End the previous native login-attempt check before creating the next
    // one.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate the previous native-login attempt
     before replacing it
     The previous native attempt object loses its AppAttestationRequestValidity
     before abandoned-session cleanup. The new attempt object is then
     associated with this session and its exact credentials, so the two login
     attempts cannot share a valid check.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    NSObject *previousAppAttestationLoginAttempt =
        objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey);
    if (previousAppAttestationLoginAttempt) {
        [SFSDKAppAttestation invalidateAppAttestationLoginAttempt:previousAppAttestationLoginAttempt];
        [self cleanupAbandonedNativeSession:session];
    }
    NSUUID *attempt = [NSUUID UUID];
    objc_setAssociatedObject(session, &kSFNativeAuthenticationAttemptKey, attempt, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [SFSDKAppAttestation trackAppAttestationNativeLoginAttemptCredentials:attempt credentials:session.credentials];
    return @{@"session": session, @"attempt": attempt};
}

- (NSDictionary *)nativeAuthenticationContextForSession:(SFSDKAuthSession *)session {
    if (![NSThread isMainThread]) {
        __block NSDictionary *context;
        dispatch_sync(dispatch_get_main_queue(), ^{ context = [self nativeAuthenticationContextForSession:session]; });
        return context;
    }
    NSUUID *attempt = objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey);
    return attempt ? @{ @"session": session, @"attempt": attempt } : @{ @"session": session };
}

- (NSNumber *)isCurrentNativeAuthentication:(NSDictionary *)context {
    if (![NSThread isMainThread]) {
        __block NSNumber *current;
        dispatch_sync(dispatch_get_main_queue(), ^{ current = [self isCurrentNativeAuthentication:context]; });
        return current;
    }
    SFSDKAuthSession *session = context[@"session"];
    return @(session && session.isAuthenticating && self.authSessions[session.sceneId] == session
             && objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey) == context[@"attempt"]);
}

- (NSDictionary *)nativeIdentityAuthenticationContextForCredentials:(SFOAuthCredentials *)credentials {
    if (![NSThread isMainThread]) {
        __block NSDictionary *context;
        dispatch_sync(dispatch_get_main_queue(), ^{ context = [self nativeIdentityAuthenticationContextForCredentials:credentials]; });
        return context;
    }
    for (SFSDKAuthSession *session in self.authSessions.allValues) {
        NSUUID *attempt = objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey);
        if (session.nativeLogin && session.credentials == credentials && attempt && session.isAuthenticating) {
            return @{@"session": session, @"attempt": attempt};
        }
    }
    return nil;
}

- (void)abandonNativeAuthentication:(NSDictionary *)context {
    if (![NSThread isMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self abandonNativeAuthentication:context]; });
        return;
    }
    SFSDKAuthSession *session = context[@"session"];
    // A superseded attempt must not clean up its successor's key or nonce.
    if (session && objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey) == context[@"attempt"]) {
        [self cleanupAbandonedNativeSession:session];
        /*
         TEMPORARY REVIEW WALKTHROUGH: Invalidate only the native-login attempt
         being abandoned
         The surrounding identity check ensures this is still the abandoned
         attempt, not its successor. Its AppAttestationRequestValidity is
         invalidated before clearing the session's reference to it; unrelated
         authenticated accounts keep their own checks.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        NSObject *appAttestationLoginAttemptToInvalidate =
            objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey);
        if (appAttestationLoginAttemptToInvalidate) {
            [SFSDKAppAttestation invalidateAppAttestationLoginAttempt:appAttestationLoginAttemptToInvalidate];
        }
        objc_setAssociatedObject(session, &kSFNativeAuthenticationAttemptKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (session && !session.isAuthenticating
            && !objc_getAssociatedObject(session, &kSFNativeAuthenticationAttemptKey)) {
        // Off-main key generation may finish after cancellation has reclaimed the key.
        [self cleanupAbandonedNativeSession:session];
    }
}

- (void)cancelNativeAuthenticationsForConfiguration:(NSDictionary *)configuration {
    if (![NSThread isMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self cancelNativeAuthenticationsForConfiguration:configuration]; });
        return;
    }
    // Same ownership as nativeAuthSessionForConfiguration:, so another form's attempt is left alone.
    UIScene *scene = configuration[@"scene"] ?: [[[SalesforceSDKManager sharedManager] nativeLoginViewControllers] objectForKey:kSFDefaultNativeLoginViewControllerKey].view.window.windowScene;
    NSString *loginSite = [self normalizedNativeLoginSite:configuration[@"loginUrl"]];
    for (SFSDKAuthSession *session in self.authSessions.allValues) {
        if (session.isAuthenticating && session.oauthCoordinator.useNativeAuth
                && session.oauthRequest.scene == scene
                && [session.oauthRequest.oauthClientId isEqualToString:configuration[@"clientId"]]
                && [session.oauthRequest.oauthCompletionUrl isEqualToString:configuration[@"redirectUri"]]
                && [[self normalizedNativeLoginSite:session.oauthRequest.loginHost] isEqualToString:loginSite]) {
            [self resetAuthentication:session];
        }
    }
}

- (NSNumber *)completeNativeAuthentication:(NSData *)data context:(NSDictionary *)context {
    if (![NSThread isMainThread]) {
        __block NSNumber *completed;
        dispatch_sync(dispatch_get_main_queue(), ^{ completed = [self completeNativeAuthentication:data context:context]; });
        return completed;
    }
    if (![[self isCurrentNativeAuthentication:context] boolValue]) { return @NO; }
    SFSDKAuthSession *session = context[@"session"];
    [self createNativeUserAccount:data authSession:session];
    return @(session.credentials.accessToken.length > 0);
}

- (void)createNativeUserAccount:(NSData *)data scene:(nullable UIScene *)scene {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self createNativeUserAccount:data scene:scene];
        });
        return;
    }
    
    UIScene *nativeLoginScene = scene ? scene : [[[SalesforceSDKManager sharedManager] nativeLoginViewControllers] objectForKey:kSFDefaultNativeLoginViewControllerKey].view.window.windowScene;
    SFSDKAuthSession *authSession = self.authSessions[nativeLoginScene.session.persistentIdentifier];
    [self createNativeUserAccount:data authSession:authSession];
}

- (void)createNativeUserAccount:(NSData *)data authSession:(SFSDKAuthSession *)authSession {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self createNativeUserAccount:data authSession:authSession];
        });
        return;
    }
    if (!authSession || !authSession.isAuthenticating || self.authSessions[authSession.sceneId] != authSession) {
        return;
    }
    // The legacy native handoff entry point also needs an attempt owner.
    if (!objc_getAssociatedObject(authSession, &kSFNativeAuthenticationAttemptKey)) {
        objc_setAssociatedObject(authSession, &kSFNativeAuthenticationAttemptKey, [NSUUID UUID], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    /*
     TEMPORARY REVIEW WALKTHROUGH: Identify the native-login attempt creating
     this account
     The existing native attempt object and session credentials are tracked
     together for App Attestation checks. The pending Apple-key request
     therefore stays associated with this attempt rather than whichever account
     is selected later.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    [SFSDKAppAttestation trackAppAttestationNativeLoginAttemptCredentials:
        objc_getAssociatedObject(authSession, &kSFNativeAuthenticationAttemptKey)
                                                          credentials:authSession.credentials];
    // Dummy request is necessary for flow
    SFSDKOAuthTokenEndpointRequest *request = [[SFSDKOAuthTokenEndpointRequest alloc] init];
    request.additionalOAuthParameterKeys = [NSArray new];
    
    // Let SFSDKOAuth2 do error handling
    [(SFSDKOAuth2 *)self.authClient() handleTokenEndpointResponse:^(SFSDKOAuthTokenEndpointResponse *response) {
        if (response.hasError || !authSession.isAuthenticating || self.authSessions[authSession.sceneId] != authSession) {
            return;
        }
        [[authSession oauthCoordinator] updateCredentials:[response asDictionary]];
        authSession.credentials = authSession.oauthCoordinator.credentials;
        authSession.identityCoordinator = [[SFIdentityCoordinator alloc] initWithCredentials:authSession.credentials];
        
        authSession.oauthCoordinator.delegate = self;
        authSession.identityCoordinator.delegate = self;
        authSession.oauthCoordinator.authSession = authSession;
        authSession.identityCoordinator.authSession = authSession;
        authSession.nativeLogin = YES;
        
        [[authSession identityCoordinator] initiateIdentityDataRetrieval];
    } request:request data:data urlResponse:[[NSURLResponse alloc] init]];
}

- (void)migrateUserDefaults {
    //Migrate the defaults to the correct location
    NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:[SFSDKDatasharingHelper sharedInstance].appGroupName];
    NSUserDefaults *standardDefaults = [NSUserDefaults standardUserDefaults];

    BOOL isGroupAccessEnabled = [SFSDKDatasharingHelper sharedInstance].appGroupEnabled;
    BOOL userIdentityShared = [sharedDefaults boolForKey:@"userIdentityShared"];
    BOOL communityIdShared = [sharedDefaults boolForKey:@"communityIdShared"];

    if (isGroupAccessEnabled && !userIdentityShared) {
        //Migrate user identity to shared location
        NSData *userData = [standardDefaults objectForKey:kUserDefaultsLastUserIdentityKey];
        if (userData) {
            [sharedDefaults setObject:userData forKey:kUserDefaultsLastUserIdentityKey];
        }
        [sharedDefaults setBool:YES forKey:@"userIdentityShared"];
    }
    if (!isGroupAccessEnabled && userIdentityShared) {
        //Migrate base app identifier key to non-shared location
        NSData *userData = [sharedDefaults objectForKey:kUserDefaultsLastUserIdentityKey];
        if (userData) {
            [standardDefaults setObject:userData forKey:kUserDefaultsLastUserIdentityKey];
        }

        [sharedDefaults setBool:NO forKey:@"userIdentityShared"];
    } else if (isGroupAccessEnabled && !communityIdShared) {
        //Migrate communityId to shared location
        NSString *activeCommunityId = [standardDefaults stringForKey:kUserDefaultsLastUserCommunityIdKey];
        if (activeCommunityId) {
            [sharedDefaults setObject:activeCommunityId forKey:kUserDefaultsLastUserCommunityIdKey];
        }
        [sharedDefaults setBool:YES forKey:@"communityIdShared"];
    } else if (!isGroupAccessEnabled && communityIdShared) {
        //Migrate base app identifier key to non-shared location
        NSString *activeCommunityId = [sharedDefaults stringForKey:kUserDefaultsLastUserCommunityIdKey];
        if (activeCommunityId) {
            [standardDefaults setObject:activeCommunityId forKey:kUserDefaultsLastUserCommunityIdKey];
        }
        [sharedDefaults setBool:NO forKey:@"communityIdShared"];
    }

    [standardDefaults synchronize];
    [sharedDefaults synchronize];

}

- (BOOL)loadAccounts:(NSError **) error {
    BOOL success = YES;
    [_accountsLock lock];

    NSError *internalError = nil;
    NSDictionary<SFUserAccountIdentity *,SFUserAccount *> *accounts = [self.accountPersister fetchAllAccounts:&internalError];
    

    // Invalidate old account objects before replacing the loaded account map.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate checks issued for account objects
     about to be reloaded
     Before replacing the account map, we invalidate
     AppAttestationRequestValidity values tied to its previous account objects.
     Loading persisted accounts is not a new successful login and cannot clear
     remembered logout restrictions.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    for (SFUserAccount *account in _userAccountMap.allValues) {
        [SFSDKAppAttestation invalidateAppAttestationAccountObject:account];
    }
    if (_userAccountMap)
        [_userAccountMap removeAllObjects];

    _userAccountMap = [NSMutableDictionary dictionaryWithDictionary:accounts];

    // Track the loaded credential objects without treating a reload as a new
    // login.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Track the exact newly loaded account objects
     Eligible loaded accounts may receive new AppAttestationRequestValidity
     values. Checks held by previous account objects stay invalid, and
     identifiers remembered as logged out still cannot be revived by ordinary
     loading.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    for (SFUserAccount *account in _userAccountMap.allValues) {
        [SFSDKAppAttestation trackAppAttestationAccountCredentials:account];
    }

    if (internalError)
        success = NO;

    if (error && internalError)
        *error = internalError;

    [_accountsLock unlock];
    return success;
}

- (SFUserAccount *)userAccountForUserIdentity:(SFUserAccountIdentity *)userIdentity {

    SFUserAccount *result = nil;
    [_accountsLock lock];
    result = (self.userAccountMap)[userIdentity];

    [_accountsLock unlock];
    return result;
}

- (NSArray *)userAccountsForDomain:(NSString *)domain {
    NSMutableArray *responseArray = [NSMutableArray array];
    [_accountsLock lock];
    for (SFUserAccountIdentity *key in self.userAccountMap) {
        SFUserAccount *account = (self.userAccountMap)[key];
        NSString *accountDomain = account.credentials.domain;
        if ([[accountDomain lowercaseString] isEqualToString:[domain lowercaseString]]) {
            [responseArray addObject:account];
        }
    }
    [_accountsLock unlock];
    return responseArray;
}

- (BOOL)orgHasLoggedInUsers:(NSString *)orgId {
    NSArray *accounts = [self accountsForOrgId:orgId];
    return accounts && (accounts.count > 0);
}

- (NSArray *)accountsForOrgId:(NSString *)orgId {
     NSMutableArray *responseArray = [NSMutableArray array];
    [_accountsLock lock];
    for (SFUserAccountIdentity *key in self.userAccountMap) {
        SFUserAccount *account = (self.userAccountMap)[key];
        NSString *accountOrg = account.credentials.organizationId;
        if ([accountOrg sfsdk_isEqualToEntityId:orgId]) {
            [responseArray addObject:account];
        }
    }
    [_accountsLock unlock];
    return responseArray;
}

- (NSArray *)accountsForInstanceURL:(NSURL *)instanceURL {

    NSMutableArray *responseArray = [NSMutableArray array];
    [_accountsLock lock];
    for (SFUserAccountIdentity *key in self.userAccountMap) {
        SFUserAccount *account = (self.userAccountMap)[key];
        if ([account.credentials.instanceUrl.host isEqualToString:instanceURL.host]) {
            [responseArray addObject:account];
        }
    }
    [_accountsLock unlock];
    return responseArray;
}

- (void)clearAllAccountState {
    [_accountsLock lock];

    // Invalidate App Attestation checks for every cached SDK account before
    // removing the accounts from the account map.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate every cached account check before
     clearing the account map
     Each cached account's AppAttestationRequestValidity is invalidated before
     references are removed. Retaining an old account or
     AppAttestationCredentialIdentifiersAndValidity cannot then pass the final
     checks. Identifiers of App Attest keys Salesforce accepted and unfinished
     attempts to register those keys remain in Keychain.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    for (SFUserAccount *account in _userAccountMap.allValues) {
        [SFSDKAppAttestation invalidateAppAttestationAccountAndRememberLogout:account];
    }
    _currentUser = nil;
    [_userAccountMap removeAllObjects];
    _userAccountMap = nil;
    [_accountsLock unlock];
}

- (NSString *)encodeUserIdentity:(SFUserAccountIdentity *)userIdentity {
    NSString *encodedString = [NSString stringWithFormat:@"%@:%@",userIdentity.userId,userIdentity.orgId];
    return encodedString;
}

- (SFUserAccountIdentity *)decodeUserIdentity:(NSString *)userIdentity {
    NSArray *listItems = [userIdentity componentsSeparatedByString:@":"];
    SFUserAccountIdentity *identity = [[SFUserAccountIdentity alloc] initWithUserId:listItems[0] orgId:listItems[1]];
    return identity;
}
- (BOOL)saveAccountForUser:(SFUserAccount*)userAccount error:(NSError **) error{
    BOOL success = NO;
    [_accountsLock lock];
    NSUInteger oldCount = self.userAccountMap.count;

    // End checks for a different account object being replaced in the cache.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate a different cached object for the
     account being saved
     If the account map contains another object with the same identity, its
     previous AppAttestationRequestValidity is invalidated before replacement.
     Only a successful save below can track the proposed account object for new
     App Attestation calls.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    SFUserAccount *previousAccount = self.userAccountMap[userAccount.accountIdentity];
    if (previousAccount && previousAccount != userAccount) {
        [SFSDKAppAttestation invalidateAppAttestationAccountObject:previousAccount];
    }
    //remove from cache
    if ([self.userAccountMap objectForKey:userAccount.accountIdentity]!=nil)
        [self.userAccountMap removeObjectForKey:userAccount.accountIdentity];

    success = [self.accountPersister saveAccountForUser:userAccount error:error];
    if (success) {
        [self.userAccountMap setObject:userAccount forKey:userAccount.accountIdentity];
        /*
         TEMPORARY REVIEW WALKTHROUGH: Track the saved account only after
         persistence succeeds
         After saving and inserting the account, ordinary account tracking may
         provide its AppAttestationRequestValidity. This does not count as
         successful authentication and cannot remove a remembered logout
         restriction.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        [SFSDKAppAttestation trackAppAttestationAccountCredentials:userAccount];
        if (self.userAccountMap.count>1 && oldCount<self.userAccountMap.count ) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureMultiUser];
        }

    } else {
        /*
         TEMPORARY REVIEW WALKTHROUGH: Invalidate affected account checks if
         saving fails
         A failed save invalidates AppAttestationRequestValidity values for
         both the proposed account and any different cached account it
         replaced. Neither object may continue App Attestation work as though
         account persistence succeeded.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        [SFSDKAppAttestation invalidateAppAttestationAccountAndRememberLogout:userAccount];
        if (previousAccount && previousAccount != userAccount) {
            [SFSDKAppAttestation invalidateAppAttestationAccountAndRememberLogout:previousAccount];
        }
    }
    [_accountsLock unlock];
    return success;
}

- (BOOL)deleteAccountForUser:(SFUserAccount *)user error:(NSError **)error {
    BOOL success = NO;
    [_accountsLock lock];

    // End checks for both the requested account and a different cached
    // instance.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate both account objects before
     deleting persisted account data
     The deletion request may supply a different object from the cached account
     with the same identity. Both AppAttestationRequestValidity values are
     invalidated before deletion, so even a failed delete cannot let their old
     App Attestation calls finish.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    [SFSDKAppAttestation invalidateAppAttestationAccountAndRememberLogout:user];
    SFUserAccount *cachedAccount = self.userAccountMap[user.accountIdentity];
    if (cachedAccount && cachedAccount != user) {
        [SFSDKAppAttestation invalidateAppAttestationAccountAndRememberLogout:cachedAccount];
    }
    success = [self.accountPersister deleteAccountForUser:user error:error];

    if (success) {
        user.userDeleted = YES;
        [self.userAccountMap removeObjectForKey:user.accountIdentity];
        if ([self.userAccountMap count] < 2) {
            [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureMultiUser];
        }
        if ([user.accountIdentity isEqual:self->_currentUser.accountIdentity]) {
            _currentUser = nil;
            [self setCurrentUserIdentity:nil];
        }
    }

    [_accountsLock unlock];
    return success;
}

- (SFUserAccount *)applyCredentials:(SFOAuthCredentials*)credentials {
    return [self applyCredentials:credentials withIdData:nil];
}

- (SFUserAccount *)applyCredentials:(SFOAuthCredentials*)credentials withIdData:(SFIdentityData *) identityData {
    SFUserAccount *currentAccount = [self accountForCredentials:credentials];
    NSString *previousNativeIdentifier = nil;
    for (SFSDKAuthSession *session in self.authSessions.allValues) {
        if (session.nativeLogin && session.oauthCoordinator.useNativeAuth && session.credentials == credentials) {
            previousNativeIdentifier = [currentAccount.credentials.identifier copy];
            break;
        }
    }
    SFUserAccountDataChange accountDataChange = SFUserAccountDataChangeUnknown;
    SFUserAccountChange userAccountChange = SFUserAccountChangeUnknown;

    if (currentAccount) {

        if (identityData)
            accountDataChange |= SFUserAccountDataChangeIdData;

        if ([credentials hasPropertyValueChangedForKey:@"accessToken"])
            accountDataChange |= SFUserAccountDataChangeAccessToken;

        if ([credentials hasPropertyValueChangedForKey:@"instanceUrl"])
            accountDataChange |= SFUserAccountDataChangeInstanceURL;

        if ([credentials hasPropertyValueChangedForKey:@"communityId"])
            accountDataChange |= SFUserAccountDataChangeCommunityId;

        if (accountDataChange!=SFUserAccountDataChangeUnknown)
            accountDataChange &= ~SFUserAccountDataChangeUnknown;

        [_accountsLock lock];
        /*
         TEMPORARY REVIEW WALKTHROUGH: Invalidate checks before applying
         changed account credentials
         While holding _accountsLock, a replacement credential object or
         changed Salesforce authentication host/domain or Salesforce OAuth
         client ID/clientId invalidates the previous
         AppAttestationRequestValidity. The account setter also handles direct
         credential-object replacement outside this manager path.
         END TEMPORARY REVIEW WALKTHROUGH
         */
        if (currentAccount.credentials != credentials
                || [credentials hasPropertyValueChangedForKey:@"domain"]
                || [credentials hasPropertyValueChangedForKey:@"clientId"]) {
            [SFSDKAppAttestation invalidateAppAttestationAccountObject:currentAccount];
        }
        currentAccount.credentials = credentials;
        [_accountsLock unlock];
    }else {
        currentAccount = [[SFUserAccount alloc] initWithCredentials:credentials];

        //add the account to our list of possible accounts, but
        //don't set this as the current user account until somebody
        //asks us to login with this account.
        userAccountChange = SFUserAccountChangeNewUser;
    }
    [credentials resetCredentialsChangeSet];
    if (identityData) {
        currentAccount.idData = identityData;
    }
    BOOL saved = [self saveAccountForUser:currentAccount error:nil];
    // Reclaim only after the replacement is persisted, and never delete a shared scope.
    if (saved && previousNativeIdentifier.length > 0
            && ![previousNativeIdentifier isEqualToString:credentials.identifier]) {
        BOOL referenced = NO;
        for (SFUserAccount *account in [self allUserAccounts]) {
            if ([account.credentials.identifier isEqualToString:previousNativeIdentifier]) {
                referenced = YES;
                break;
            }
        }
        for (SFSDKAuthSession *session in self.authSessions.allValues) {
            if ([session.credentials.identifier isEqualToString:previousNativeIdentifier]) {
                referenced = YES;
                break;
            }
        }
        if (!referenced) {
            [SFSDKDPoPKeyStore.shared deleteForScope:previousNativeIdentifier];
            [SFSDKDPoPNonceCache.shared clearForScope:previousNativeIdentifier];
        }
    }
   
    if (accountDataChange != SFUserAccountDataChangeUnknown) {
        [self notifyUserDataChange:SFUserAccountManagerDidChangeUserDataNotification withUser:currentAccount andChange:accountDataChange];
    } else if (userAccountChange != SFUserAccountChangeUnknown) {
        [self notifyUserChange:SFUserAccountManagerDidChangeUserNotification withUser:currentAccount andChange:userAccountChange];
    }
    return currentAccount;
}

- (SFUserAccount*) currentUser {
    if (!_currentUser) {
        [_accountsLock lock];
        NSData *resultData = nil;
        NSUserDefaults *userDefaults = [NSUserDefaults msdkUserDefaults];
        resultData = [userDefaults objectForKey:kUserDefaultsLastUserIdentityKey];
        if (resultData) {
            SFUserAccountIdentity *result = nil;
            NSError* error = nil;
            NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:resultData error:&error];
            unarchiver.requiresSecureCoding = YES;
            if (error) {
                [SFSDKCoreLogger e:[self class] format:@"Failed to init unarchiver for current user identity from user defaults: %@.", error];
            } else {
                result = [unarchiver decodeObjectOfClass:[SFUserAccountIdentity class] forKey:kUserDefaultsLastUserIdentityKey];
                [unarchiver finishDecoding];
                if (result) {
                    _currentUser = [self userAccountForUserIdentity:result];
                } else {
                    [SFSDKCoreLogger e:[self class] format:@"Located current user Identity in NSUserDefaults but was not found in list of accounts managed by SFUserAccountManager."];
                }
            }
        }
        [_accountsLock unlock];
    }
    return _currentUser;
}

- (void)setCurrentUserInternal:(SFUserAccount*)user {
    BOOL userChanged = NO;
    if (user != _currentUser) {
        [_accountsLock lock];
        if (!user) {
            //clear current user if  nil
            [self willChangeValueForKey:@"currentUser"];
            _currentUser = nil;
            [self setCurrentUserIdentity:nil];
            [self didChangeValueForKey:@"currentUser"];
            userChanged = YES;
        } else {
            //check if this is valid managed user
            SFUserAccount *userAccount = [self userAccountForUserIdentity:user.accountIdentity];
            if (userAccount) {
                [self willChangeValueForKey:@"currentUser"];
                _currentUser = user;
                [self setCurrentUserIdentity:user.accountIdentity];
                
                BOOL isNativeLogin = self.nativeLoginEnabled && !self.shouldFallbackToWebAuthentication;
                // Native Login uses a secondary Connected App tied to a specifc community url.  If the
                // next login is web based it should not try to use that url.
                // Also skip if the app uses a Welcome/Discovery domain — persisting the My Domain
                // would pollute the server picker and prevent returning to the discovery page on logout.
                BOOL isDiscoveryLogin = [SFDomainDiscoveryCoordinator isDiscoveryDomain:self.loginHost];
                if (user.credentials.domain && !isNativeLogin && !isDiscoveryLogin)
                    self.loginHost = user.credentials.domain;
                [self didChangeValueForKey:@"currentUser"];
                userChanged = YES;
            } else {
                [SFSDKCoreLogger e:[self class] message:@"Cannot set the currentUser. Add the account to the SFAccountManager before making this call."];
            }
        }
        [_accountsLock unlock];
    }
    
    if (userChanged) {
        [self notifyUserChange:SFUserAccountManagerDidChangeUserNotification withUser:_currentUser andChange:SFUserAccountChangeCurrentUser];
        
        SFBiometricAuthenticationManagerInternal *bioAuthManager = SFBiometricAuthenticationManagerInternal.shared;
        if ([bioAuthManager enabled]) {
            NSArray *keys = [self.userAccountMap allKeys];
            for (SFUserAccountIdentity *identity in keys) {
                // Logout any other user with Biometric Authentication
                // This is an unexpected logout(s) because we only support one Bio Auth user.
                if ([bioAuthManager checkForPolicyWithUserId:identity.userId] && ![identity isEqual:[self currentUserIdentity]]) {
                    [self logoutUser:[self userAccountForUserIdentity:identity] reason:SFLogoutReasonUnexpected];
                }
            }
        }
    }
}

- (SFUserAccountIdentity *)currentUserIdentity {
    SFUserAccountIdentity *accountIdentity = nil;
    [_accountsLock lock];
    if (!_currentUser) {
        NSUserDefaults *userDefaults = [NSUserDefaults msdkUserDefaults];
        accountIdentity = [userDefaults objectForKey:kUserDefaultsLastUserIdentityKey];
    } else {
        accountIdentity = _currentUser.accountIdentity;
    }
    [_accountsLock unlock];
    return accountIdentity;
}

- (void)setCurrentUserIdentity:(SFUserAccountIdentity*)userAccountIdentity {
    NSUserDefaults *standardDefaults = [NSUserDefaults msdkUserDefaults];
    [_accountsLock lock];
    if (userAccountIdentity) {
        NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
        [archiver encodeObject:userAccountIdentity forKey:kUserDefaultsLastUserIdentityKey];
        [archiver finishEncoding];
        [standardDefaults setObject:archiver.encodedData forKey:kUserDefaultsLastUserIdentityKey];
    } else {  //clear current user if userAccountIdentity is nil
        [standardDefaults removeObjectForKey:kUserDefaultsLastUserIdentityKey];
    }
    [_accountsLock unlock];
    [standardDefaults synchronize];
}

- (void)setObjectForUserCustomData:(NSObject <NSCoding> *)object forKey:(NSString *)key andUser:(SFUserAccount *)user {
    if (user) {
        [_accountsLock lock];
        [user setCustomDataObject:object forKey:key];
        [self saveAccountForUser:user error:nil];
        [_accountsLock unlock];
    }
}

- (NSString *)currentCommunityId {
    NSUserDefaults *userDefaults = [NSUserDefaults msdkUserDefaults];
    return [userDefaults stringForKey:kUserDefaultsLastUserCommunityIdKey];
}

#pragma mark - private methods
//called by SP app to kick off idp authentication
- (BOOL)authenticateUsingIDP:(SFSDKAuthRequest *)request completion:(SFUserAccountManagerSuccessCallbackBlock)completionBlock failure:(SFUserAccountManagerFailureCallbackBlock)failureBlock {
    
    SFSDKAuthSession *authSession = [[SFSDKAuthSession alloc] initWith:request credentials:nil];
    authSession.isAuthenticating = YES;
    authSession.authFailureCallback = failureBlock;
    authSession.authSuccessCallback = completionBlock;
    authSession.oauthCoordinator.delegate = self;
    NSString *sceneId = request.scene.session.persistentIdentifier;
    self.authSessions[sceneId] = authSession;
    if (request.idpInitiatedAuth && request.userHint) {
        //no need to show login selection view
        self.authSessions[sceneId].oauthRequest.appDisplayName = self.appDisplayName;
        [SFSDKIDPAuthHelper invokeIDPApp:self.authSessions[sceneId] completion:^(BOOL result) {
           [SFSDKCoreLogger d:[self class] format:@"Launched IDP App"];
        }];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            
            UIViewController<SFSDKLoginFlowSelectionView> *controller  = request.spAppLoginFlowSelectionAction();
            controller.selectionFlowDelegate = self;
            NSMutableDictionary *options = [[NSMutableDictionary alloc] init];
            if (request.userHint) {
                options[kSFUserHintParam] = request.userHint;
            }
            controller.appOptions = options;
            controller.selectionFlowDelegate = [SFUserAccountManager sharedInstance];
            SFSDKWindowContainer *authWindow = [[SFSDKWindowManager sharedManager] authWindow:request.scene];
           
            SFSDKNavigationController *navcontroller = [[SFSDKNavigationController alloc] initWithRootViewController:controller];
            navcontroller.modalPresentationStyle = UIModalPresentationFullScreen;
            [authWindow presentWindowAnimated:NO withCompletion:^{
                authWindow.viewController.modalPresentationStyle = UIModalPresentationFullScreen;
                [authWindow.viewController presentViewController:navcontroller animated:YES completion:nil];
            }];
        });
    }
    return self.authSessions[sceneId].isAuthenticating;
}

- (void)authenticateOnBehalfOfSPApp:(SFUserAccount *)user spAppCredentials:(SFOAuthCredentials *)spAppCredentials authRequest:(SFSDKAuthRequest *)request success:(void(^)(void))successBlock failure:(void(^)(NSError *))failureBlock {
    if (!request) {
        request = [self defaultAuthRequest];
    }
    
    SFSDKAuthSession *authSession = [[SFSDKAuthSession alloc] initWith:request credentials:user.credentials spAppCredentials:spAppCredentials];
    authSession.oauthCoordinator.delegate = self;
    authSession.identityCoordinator.delegate = self;
    self.authSessions[authSession.sceneId] = authSession;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf dismissAuthViewControllerIfPresentForScene:authSession.oauthRequest.scene completion:^{
            SFSDK_USE_DEPRECATED_BEGIN
            [strongSelf.authSessions[authSession.sceneId].oauthCoordinator beginIDPFlow:user success:successBlock failure:failureBlock];
            SFSDK_USE_DEPRECATED_END
        }];
    });
}

- (void)populateErrorHandlers {
    __weak typeof (self) weakSelf = self;
    
    self.errorManager.invalidAuthCredentialsErrorHandlerBlock = ^(NSError *error, SFSDKAuthSession  *session,NSDictionary *options) {
        __strong typeof (weakSelf) strongSelf = weakSelf;
        [SFSDKCoreLogger w:[strongSelf class] format:@"OAuth refresh failed due to invalid grant.  Error code: %ld", (long)error.code];
        session.notifiesDelegatesOfFailure = NO;
        [strongSelf handleFailure:error session:session];
    };
    
    self.errorManager.networkErrorHandlerBlock = ^(NSError *error, SFSDKAuthSession *session,NSDictionary *options) {
        __strong typeof (weakSelf) strongSelf = weakSelf;
        session.notifiesDelegatesOfFailure = NO;
        [strongSelf loggedIn:YES coordinator:session.oauthCoordinator notifyDelegatesOfFailure:NO];
    };
    
    self.errorManager.hostConnectionErrorHandlerBlock = ^(NSError *error, SFSDKAuthSession *session, NSDictionary *options) {
        __strong typeof (weakSelf) strongSelf = weakSelf;
        NSString *alertMessage = [NSString stringWithFormat:[SFSDKResourceUtils localizedString:kAlertConnectionErrorFormatStringKey], [error localizedDescription]];
        NSString *okButton = [SFSDKResourceUtils localizedString:kAlertOkButtonKey];
        [strongSelf showErrorAlertWithMessage:alertMessage buttonTitle:okButton scene:session.oauthRequest.scene andCompletion:^() {
            [session.oauthCoordinator stopAuthentication];
            [strongSelf notifyUserCancelledOrDismissedAuth:session.oauthCoordinator.credentials andAuthInfo:session.oauthCoordinator.authInfo];
            NSString *failingHost = session.oauthRequest.loginHost;
            SFSDKLoginHostStorage *storage = [SFSDKLoginHostStorage sharedInstance];
            SFSDKLoginHost *failing = [storage loginHostForHostAddress:failingHost];
            // Only auto-remove the host when the error is a strong signal that the host itself
            // is unusable: a URL-syntax problem, an ATS rejection, or an OAuth invalid-URL.
            // These are reliably under our control and not produced by network conditions.
            //
            // Codes that look host-specific but are actually ambiguous on real networks are
            // intentionally NOT treated as strong signals:
            //   - NSURLErrorCannotFindHost / NSURLErrorDNSLookupFailed — captive portals
            //     (hotel / airport / coffee-shop Wi-Fi) routinely hijack DNS and return these
            //     for perfectly valid enterprise hosts. Auto-removing on DNS errors would
            //     silently and permanently delete a user's custom org host the first time
            //     they open the app behind a captive portal.
            //   - NSURLErrorTimedOut / NSURLErrorCannotConnectToHost / NSURLErrorNotConnectedToInternet
            //     / NSURLErrorNetworkConnectionLost / roaming-off / data-not-allowed —
            //     transient connectivity failures against a host that is otherwise fine.
            //
            // Both buckets fall through to the "leave the host in storage" branch.
            BOOL strongBadHostSignal = NO;
            if ([error.domain isEqualToString:kSFOAuthErrorDomain] && error.code == kSFOAuthErrorInvalidURL) {
                strongBadHostSignal = YES;
            } else if ([error.domain isEqualToString:NSURLErrorDomain]) {
                switch (error.code) {
                    case NSURLErrorBadURL:
                    case NSURLErrorUnsupportedURL:
                    case NSURLErrorAppTransportSecurityRequiresSecureConnection:
                        strongBadHostSignal = YES;
                        break;
                    default:
                        break;
                }
            }
            if (failing && failing.isDeletable && strongBadHostSignal) {
                NSUInteger index = [storage indexOfLoginHost:failing];
                if (index != NSNotFound) {
                    [storage removeLoginHostAtIndex:index];
                }
            } else if (!failing) {
                [SFSDKCoreLogger w:[strongSelf class] format:@"Failing host not found in storage; skipping removal."];
            } else if (failing && failing.isDeletable && !strongBadHostSignal) {
                [SFSDKCoreLogger d:[strongSelf class] format:@"Failing host left in storage; error %@/%ld is ambiguous (likely transient).", error.domain, (long)error.code];
            }
            // Choose a recovery host. Prefer the snapshot of the host the user was working on before
            // the bad host change; fall back to the first entry in storage. The fallback can be unsafe
            // in one edge case: if the failing host was just removed above AND it was the only entry,
            // or if MDM `onlyShowAuthorizedHosts` is enabled with an empty MDM host list, storage may
            // be empty here — `loginHostAtIndex:0` would raise NSRangeException. Guard the index call.
            NSString *prev = strongSelf.previousLoginHost;
            NSString *recoveryHost = nil;
            if (prev && [storage loginHostForHostAddress:prev]) {
                recoveryHost = prev;
            } else if ([storage numberOfLoginHosts] > 0) {
                recoveryHost = [storage loginHostAtIndex:0].host;
            }
            if (recoveryHost) {
                session.oauthRequest.loginHost = recoveryHost;
                strongSelf.loginHost = recoveryHost;
                [strongSelf restartAuthentication:session];
            } else {
                [SFSDKCoreLogger e:[strongSelf class] format:@"No recovery host available; skipping restart."];
            }
        }];
    };
    
    self.errorManager.genericErrorHandlerBlock = ^(NSError *error, SFSDKAuthSession *session,NSDictionary *options) {
        __strong typeof (weakSelf) strongSelf = weakSelf;

        NSString *message =[NSString stringWithFormat:[SFSDKResourceUtils localizedString:kAlertConnectionErrorFormatStringKey], [error localizedDescription]];
        NSString *retryButton = [SFSDKResourceUtils localizedString:kAlertOkButtonKey];
        [strongSelf showErrorAlertWithMessage:message buttonTitle:retryButton scene:session.oauthRequest.scene andCompletion:^() {
            [strongSelf restartAuthentication:session];
        }];
    };
    
    self.errorManager.connectedAppVersionMismatchErrorHandlerBlock = ^(NSError *  error, SFSDKAuthSession *session,NSDictionary *options) {
         __strong typeof (weakSelf) strongSelf = weakSelf;
        [SFSDKCoreLogger w:[strongSelf class] format:@"OAuth refresh failed due to Connected App version mismatch.  Error code: %ld", (long)error.code];
        [strongSelf showAlertForConnectedAppVersionMismatchError:error session:session];
    };
}

- (void)showErrorAlertWithMessage:(NSString *)alertMessage buttonTitle:(NSString *)buttonTitle scene:(UIScene *)scene andCompletion:(void(^)(void))completionBlock {
    __weak typeof (self) weakSelf = self;
    SFSDKAlertMessage *message = [SFSDKAlertMessage messageWithBlock:^(SFSDKAlertMessageBuilder *builder) {
        builder.alertTitle = [SFSDKResourceUtils localizedString:kAlertErrorTitleKey];
        builder.alertMessage = alertMessage;
        builder.actionOneTitle = buttonTitle;
        builder.actionOneCompletion = ^{
            completionBlock();
        };
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        weakSelf.alertDisplayBlock(message, [SFSDKWindowManager.sharedManager authWindow:scene]);
    });
}

- (void)showAlertForConnectedAppVersionMismatchError:(NSError *)error session:(SFSDKAuthSession *)session {
     __weak typeof (self) weakSelf = self;
    SFSDKAlertMessage *message = [SFSDKAlertMessage messageWithBlock:^(SFSDKAlertMessageBuilder *builder) {
        __strong typeof (weakSelf) strongSelf = weakSelf;
        builder.alertTitle = [SFSDKResourceUtils localizedString:kAlertErrorTitleKey];
        builder.alertMessage = [SFSDKResourceUtils localizedString:kAlertVersionMismatchErrorKey];
        builder.actionOneTitle = [SFSDKResourceUtils localizedString:kAlertErrorTitleKey];
        builder.actionTwoTitle = [SFSDKResourceUtils localizedString:kAlertDismissButtonKey];
        builder.actionOneCompletion = ^{
            session.notifiesDelegatesOfFailure = NO;
            [strongSelf handleFailure:error session:session];
        };
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        weakSelf.alertDisplayBlock(message, [SFSDKWindowManager.sharedManager authWindow:session.oauthRequest.scene]);
    });
}

- (void)loggedIn:(BOOL)fromOffline coordinator:(SFOAuthCoordinator *)coordinator notifyDelegatesOfFailure:(BOOL)shouldNotify {
    if (!fromOffline) {
        self.authSessions[coordinator.authSession.sceneId].notifiesDelegatesOfFailure = shouldNotify;
        [self shouldBlockUser:coordinator.credentials completion:^(BOOL blockUser) {
            if (blockUser) {
                [SFSDKCoreLogger e:[self class] message:@"Salesforce integration users are prohibited from successfully authenticating"];
                NSError *error = [NSError errorWithDomain:kSFOAuthErrorDomain code:kSFOAuthErrorAccessDenied userInfo:nil];
                [self handleFailure:error session:coordinator.authSession];
            } else {
                SFIdentityCoordinator *identityCoordinator = [[SFIdentityCoordinator alloc] initWithAuthSession:coordinator.authSession];
                self.authSessions[coordinator.authSession.sceneId].identityCoordinator = identityCoordinator;
                identityCoordinator.delegate = self;
                [identityCoordinator initiateIdentityDataRetrieval];
            }
        } errorBlock:^(NSError *error) {
            [self handleFailure:error session:coordinator.authSession];
        }];
    } else {
        [self retrievedIdentityData:coordinator.authSession];
    }
}

- (void)retrievedIdentityData:(SFSDKAuthSession *)authSession {
    if (authSession.oauthCoordinator.useNativeAuth && (!authSession.isAuthenticating
            || self.authSessions[authSession.sceneId] != authSession)) { return; }
    // NB: This method is assumed to run after identity data has been refreshed from the service, or otherwise
    // already exists.
    NSAssert(authSession.identityCoordinator.idData != nil, @"Identity data should not be nil/empty at this point.");
    SFIdentityCoordinator *identityCoordinator = authSession.identityCoordinator;
    BOOL hasMobilePolicy = identityCoordinator.idData.mobilePoliciesConfigured;
    int lockTimeout = identityCoordinator.idData.mobileAppScreenLockTimeout;
    NSDictionary *customAttributes = identityCoordinator.idData.customAttributes;
    BOOL hasBioAuthPolicy = (customAttributes != nil) && customAttributes[kBiometricAuthenticationPolicyKey];
    int sessionTimeout = (customAttributes != nil) && customAttributes[kBiometricAuthenticationTimeoutKey];
    SFBiometricAuthenticationManagerInternal *bioAuthManager = [SFBiometricAuthenticationManagerInternal shared];
    // Store current user credentials in case they need to be revoked for Biometric Authentication
    SFOAuthCredentials *preLoginCredentials = self.currentUser.credentials;
    
    // Set session timeout to the lowest value (15 minutes) of not specified.
    if (hasBioAuthPolicy && (sessionTimeout < 1)) {
        sessionTimeout = 15;
    }
    
    __weak typeof(self) weakSelf = self;
    [self dismissAuthViewControllerIfPresentForScene:authSession.oauthRequest.scene completion:^{
          __strong typeof(weakSelf) strongSelf = weakSelf;
        // Reset may occur while dismissal is pending, after identity success was accepted.
        if (authSession.oauthCoordinator.useNativeAuth && (!authSession.isAuthenticating
                || strongSelf.authSessions[authSession.sceneId] != authSession)) { return; }
        [strongSelf finalizeAuthCompletion:authSession];

        if (authSession.oauthCoordinator.authInfo.authType != SFOAuthTypeRefresh) {
            if (hasBioAuthPolicy) {
                if ([bioAuthManager locked]) {
                    [bioAuthManager unlockPostProcessing];
                }
                
                [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureBioAuth forUser:strongSelf.currentUser];
                [bioAuthManager storePolicyWithUserAccount:strongSelf.currentUser hasMobilePolicy:hasBioAuthPolicy sessionTimeout:sessionTimeout];
                if (![bioAuthManager hasBiometricOptedIn] && bioAuthManager.automaticPresentation) {
                    [bioAuthManager presentOptInDialogWithViewController:[[SFSDKWindowManager sharedManager] mainWindow:authSession.oauthRequest.scene].topViewController];
                }

                if (preLoginCredentials != nil && ![preLoginCredentials.refreshToken isEqualToString:self.currentUser.credentials.refreshToken]) {
                    
                    id<SFSDKOAuthProtocol> authClient = self.authClient();
                    [authClient revokeRefreshToken:preLoginCredentials reason:SFLogoutReasonRefreshTokenRotated];
                }
            } else if (hasMobilePolicy) {
                [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureScreenLock forUser:strongSelf.currentUser];
                [[SFScreenLockManagerInternal shared] storeMobilePolicyWithUserAccount:strongSelf.currentUser hasMobilePolicy:hasMobilePolicy lockTimeout:lockTimeout];
            }
        }
    }];
    [self dismissAuthViewControllerIfPresent];
}

- (void)handleFailure:(NSError *)error session:(SFSDKAuthSession *)authSession {
    if (authSession.authFailureCallback) {
        authSession.authFailureCallback(authSession.oauthCoordinator.authInfo, error);
    }
  
    if (authSession.notifiesDelegatesOfFailure) {
        __block BOOL errorWasHandledByDelegate = NO;
        __weak typeof(self) weakSelf = self;
        [self enumerateDelegates:^(id <SFUserAccountManagerDelegate> delegate) {
            if ([delegate respondsToSelector:@selector(userAccountManager:error:info:)]) {
                BOOL returnVal = [delegate userAccountManager:weakSelf error:error info:authSession.oauthCoordinator.authInfo];
                errorWasHandledByDelegate |= returnVal;
            }
        }];

        if (!errorWasHandledByDelegate) {
           BOOL errorWasHandledBySDK = [self.errorManager processAuthError:error authContext:authSession options:nil];
            if (!errorWasHandledBySDK) {
                [SFSDKCoreLogger e:[self class] format:@"Unhandled Error during authentication. Handle the error using   [SFUserAccountManagerDelegate userAccountManager:error:info:] and return true. %@", error.localizedDescription];
            }
        }
    }
    [self resetAuthentication:authSession];
}

- (void)invalidateNativeIdentityRetrieval:(SFSDKAuthSession *)authSession {
    if (!authSession.oauthCoordinator.useNativeAuth) { return; }
    // Invalidate callbacks before reclaiming the transaction's bound key.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Invalidate native-login App Attestation
     checks before identity cleanup
     The existing native attempt object loses its AppAttestationRequestValidity
     before identity callbacks are removed or cancelled. A later callback
     cannot continue an App Attestation operation through that old attempt.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    NSObject *appAttestationLoginAttempt =
        objc_getAssociatedObject(authSession, &kSFNativeAuthenticationAttemptKey);
    if (appAttestationLoginAttempt) {
        [SFSDKAppAttestation invalidateAppAttestationLoginAttempt:appAttestationLoginAttempt];
    }
    authSession.isAuthenticating = NO;
    authSession.identityCoordinator.delegate = nil;
    [authSession.identityCoordinator cancelRetrieval];
}

- (void)resetAuthentication {
    [_accountsLock lock];
    for (NSString *key in self.authSessions.allKeys) {
        SFSDKAuthSession *authSession = self.authSessions[key];
        if (authSession.oauthCoordinator.authInfo.authType == SFOAuthTypeUserAgent) {
            [authSession.oauthCoordinator.view removeFromSuperview];
        }
        NSString *sceneId = authSession.sceneId;
        [self invalidateNativeIdentityRetrieval:authSession];
        [self cleanupAbandonedNativeSession:authSession];
        objc_setAssociatedObject(authSession, &kSFNativeAuthenticationAttemptKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self.authSessions[sceneId].oauthCoordinator stopAuthentication];
        self.authSessions[sceneId].identityCoordinator.idData = nil;
        self.authSessions[sceneId].isAuthenticating = NO;
        [self.authSessions removeObject:sceneId];
    }
    [_accountsLock unlock];
}

- (void)resetAuthentication:(SFSDKAuthSession *)authSession {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self resetAuthentication:authSession];
        });
        return;
    }
    
    [_accountsLock lock];
    if (self.authSessions[authSession.sceneId] != authSession) {
        [_accountsLock unlock];
        return;
    }
    [self invalidateNativeIdentityRetrieval:authSession];
    [self cleanupAbandonedNativeSession:authSession];
    objc_setAssociatedObject(authSession, &kSFNativeAuthenticationAttemptKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (authSession.oauthCoordinator.authInfo.authType == SFOAuthTypeUserAgent) {
        [authSession.oauthCoordinator.view removeFromSuperview];
    }
    NSString *sceneId = authSession.sceneId;
    [self.authSessions[sceneId].oauthCoordinator stopAuthentication];
    self.authSessions[sceneId].identityCoordinator.idData = nil;
    self.authSessions[sceneId].isAuthenticating = NO;
    [self.authSessions removeObject:sceneId];
    [_accountsLock unlock];
}

/// Returns the single B-marker that best describes why browser login was used,
/// or nil if browser login was not used (e.g. refresh flows or non-browser initial auth).
/// Priority: B3 > B2 > B4 > B1.
- (NSString *)computeBMarkerForAuthSession:(SFSDKAuthSession *)authSession completedAuthType:(SFOAuthType)completedAuthType {
    if (completedAuthType != SFOAuthTypeAdvancedBrowser) {
        return nil;
    }
    if (authSession.oauthRequest.loginAsAdmin) {
        return kSFAppFeatureBrowserLoginForAdmin;        // B3 — Login for Admin path
    }
    if (authSession.oauthRequest.useBrowserAuth) {
        return kSFAppFeatureBrowserLoginMDM;             // B2 — MDM-required browser auth
    }
    if ([SalesforceSDKManager sharedManager].sdk_forceAdvancedAuthentication) {
        return kSFAppFeatureBrowserLoginForceFlag;       // B4 — forceAdvancedAuthentication SDK flag
    }
    return kSFAppFeatureBrowserLoginServerAuthConfig;   // B1 — server auth-config required browser login
}

/// Returns the single L-marker for the login server type used in this session.
/// L3 must be evaluated before the WD global flag is cleared.
- (NSString *)computeLMarkerForDomain:(NSString *)domain usedWelcomeDiscovery:(BOOL)usedWelcomeDiscovery {
    if (usedWelcomeDiscovery) {
        return kSFAppFeatureLoginServerWelcomeDiscovery;              // L3
    }
    if ([SFSDKAuthConfigUtil isProductionLoginHost:domain]) {
        return kSFAppFeatureLoginServerProduction;                    // L1 — login.salesforce.com or login.*.salesforce.com
    }
    if ([domain isEqualToString:kSFSDKSandboxLoginURL]) {
        return kSFAppFeatureLoginServerSandbox;                       // L2 — test.salesforce.com
    }
    if ([SFSDKAuthConfigUtil isMyDomainHost:domain]) {
        return kSFAppFeatureLoginServerMyDomain;                      // L4 — *.my.salesforce.com or *.my.*.salesforce.com
    }
    return kSFAppFeatureLoginServerOther;                             // L5
}

- (void)finalizeAuthCompletion:(SFSDKAuthSession *)authSession {
    // Apply the credentials that will ensure there is a user and that this
    // current user as the proper credentials.
    SFUserAccount *userAccount = [self applyCredentials:authSession.oauthCoordinator.credentials withIdData:authSession.identityCoordinator.idData];
    BOOL loginStateTransitionSucceeded = [userAccount transitionToLoginState:SFUserAccountLoginStateLoggedIn];
    if (!loginStateTransitionSucceeded) {

        // We're in an unlikely, but nevertheless bad state. Fail this authentication.
        [SFSDKCoreLogger e:[self class] format:@"%@: Unable to transition user to a logged in state.  Login failed.", NSStringFromSelector(_cmd)];
        NSString *reason = [NSString stringWithFormat:@"Unable to transition user to a logged in state.  Login failed "];
        [SFSDKCoreLogger w:[self class] format:reason];
        NSError *error = [NSError errorWithDomain:@"SFUserAccountManager"
                                             code:1005
                                         userInfo:@{ NSLocalizedDescriptionKey : reason } ];
        authSession.notifiesDelegatesOfFailure = YES;
        [self handleFailure:error session:authSession];
        return;
    }

    // Create a new account check only after successful authentication of this
    // same session.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Allow a new account check only after the
     current login succeeds
     Refresh and refresh-token migration are excluded. The exact SDK
     authentication session must still be authenticating and the account map
     must still contain this SDK account before the Salesforce OAuth
     coordinator creates a new AppAttestationRequestValidity. Ordinary save or
     reload cannot substitute for successful login.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    SFOAuthType completedAuthType = authSession.oauthCoordinator.authInfo.authType;
    if (completedAuthType != SFOAuthTypeRefresh
            && completedAuthType != SFOAuthTypeRefreshTokenMigration) {
        [_accountsLock lock];
        if (self.authSessions[authSession.sceneId] == authSession && authSession.isAuthenticating
                && self.userAccountMap[userAccount.accountIdentity] == userAccount) {
            [authSession.oauthCoordinator trackAppAttestationAccountAfterCurrentAuthentication:userAccount];
        }
        [_accountsLock unlock];
    }

    // Notify the session is ready.
    [self initAnalyticsManager];
    [self handleAnalyticsAddUserEvent:authSession account:userAccount];

    // Promote auth-method feature flags to the now-known user account.
    // Write the per-user flag and clear the transient global flag so it does not
    // bleed into other users' User-Agent strings.
    /*
     TEMPORARY REVIEW WALKTHROUGH: Reuse the completed OAuth type for the
     existing feature flags
     completedAuthType moved above so the new successful-login check can use it
     too. The browser-login and token-migration feature-flag decisions below
     keep using the same OAuth type.
     END TEMPORARY REVIEW WALKTHROUGH
     */
    if (completedAuthType == SFOAuthTypeAdvancedBrowser) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureSafariBrowserForLogin forUser:userAccount];
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureTokenMigration forUser:userAccount];
    } else if (completedAuthType == SFOAuthTypeRefreshTokenMigration) {
        // Migration exchanges the token but does not change how the user originally
        // authenticated. Preserve the existing per-user BW flag rather than clearing it.
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureTokenMigration forUser:userAccount];
    } else if (completedAuthType != SFOAuthTypeRefresh) {
        // Full re-login: clear both BW and TM (migration flag does not apply to fresh logins).
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureSafariBrowserForLogin forUser:userAccount];
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureTokenMigration forUser:userAccount];
    } else {
        // Token refresh: clear BW only. TM must persist across refreshes per spec.
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureSafariBrowserForLogin forUser:userAccount];
    }
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureSafariBrowserForLogin];
    // TM is a per-user-only flag; clear any global residue so it does not bleed into other users.
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureTokenMigration];

    // B-markers: register exactly one "why browser was used" marker per-user alongside BW.
    // Migration does not change how the user originally authenticated, so preserve existing
    // B-markers unchanged (same rationale as preserving BW above).
    if (completedAuthType != SFOAuthTypeRefreshTokenMigration) {
        NSArray<NSString *> *allBMarkers = @[kSFAppFeatureBrowserLoginServerAuthConfig,
                                             kSFAppFeatureBrowserLoginMDM,
                                             kSFAppFeatureBrowserLoginForAdmin,
                                             kSFAppFeatureBrowserLoginForceFlag];
        NSString *bMarker = [self computeBMarkerForAuthSession:authSession completedAuthType:completedAuthType];
        for (NSString *marker in allBMarkers) {
            if (bMarker && [marker isEqualToString:bMarker]) {
                [SFSDKAppFeatureMarkers registerAppFeature:marker forUser:userAccount];
            } else {
                [SFSDKAppFeatureMarkers unregisterAppFeature:marker forUser:userAccount];
            }
        }
    }

    if (completedAuthType != SFOAuthTypeRefresh) {
        // Check the transient global flag rather than re-deriving from credentials.domain, which by
        // this point has been replaced with the resolved org domain (no longer contains "/discovery").
        BOOL usedWelcomeDiscovery = [[SFSDKAppFeatureMarkers appFeatures] containsObject:kSFAppFeatureWelcomeDiscovery];
        if (usedWelcomeDiscovery) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureWelcomeDiscovery forUser:userAccount];
        } else {
            [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureWelcomeDiscovery forUser:userAccount];
        }

        // L-markers: register exactly one "which login server" marker per-user.
        // Must be evaluated before the WD global is cleared below so that L3 is detectable.
        NSArray<NSString *> *allLMarkers = @[kSFAppFeatureLoginServerProduction,
                                              kSFAppFeatureLoginServerSandbox,
                                              kSFAppFeatureLoginServerMyDomain,
                                              kSFAppFeatureLoginServerWelcomeDiscovery,
                                              kSFAppFeatureLoginServerOther];
        NSString *lMarker = [self computeLMarkerForDomain:authSession.oauthCoordinator.credentials.domain
                                  usedWelcomeDiscovery:usedWelcomeDiscovery];
        for (NSString *marker in allLMarkers) {
            if ([marker isEqualToString:lMarker]) {
                [SFSDKAppFeatureMarkers registerAppFeature:marker forUser:userAccount];
            } else {
                [SFSDKAppFeatureMarkers unregisterAppFeature:marker forUser:userAccount];
            }
        }

        // WD: clear the transient global flag after promoting to per-user
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureWelcomeDiscovery];

        // QR: write per-user and clear the transient global flag
        BOOL usedQrLogin = [[SFSDKAppFeatureMarkers appFeatures] containsObject:kSFAppFeatureQrCodeLogin];
        if (usedQrLogin) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureQrCodeLogin forUser:userAccount];
            [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureQrCodeLogin];
        } else {
            [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureQrCodeLogin forUser:userAccount];
        }

        // A-markers: promote exactly one per-user and clear all A-marker globals.
        // Migration preserves the existing per-user A-marker (auth method unchanged).
        NSArray<NSString *> *allAMarkers = @[kSFAppFeatureAuthTypeWebServerNonHybrid,
                                              kSFAppFeatureAuthTypeWebServerHybrid,
                                              kSFAppFeatureAuthTypeUserAgentNonHybrid,
                                              kSFAppFeatureAuthTypeUserAgentHybrid,
                                              kSFAppFeatureAuthTypeNative];
        if (completedAuthType != SFOAuthTypeRefreshTokenMigration) {
            NSString *aMarker = nil;
            for (NSString *marker in allAMarkers) {
                if ([[SFSDKAppFeatureMarkers appFeatures] containsObject:marker]) {
                    aMarker = marker;
                    break;
                }
            }
            for (NSString *marker in allAMarkers) {
                if ([marker isEqualToString:aMarker]) {
                    [SFSDKAppFeatureMarkers registerAppFeature:marker forUser:userAccount];
                } else {
                    [SFSDKAppFeatureMarkers unregisterAppFeature:marker forUser:userAccount];
                }
            }
        }
        for (NSString *marker in allAMarkers) {
            [SFSDKAppFeatureMarkers unregisterAppFeature:marker];
        }

        // AA: write per-user on non-refresh logins only
        BOOL usedAppAttestation = [[SFSDKAppFeatureMarkers appFeatures] containsObject:kSFAppFeatureAppAttestation];
        if (usedAppAttestation) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureAppAttestation forUser:userAccount];
        } else {
            [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAppAttestation forUser:userAccount];
        }
    }
    // Always clear the AA transient global regardless of auth type
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureAppAttestation];

    // DPoP: register unconditionally on every completed session where the server issued
    // a DPoP-bound token (initial login OR refresh) — token_type is a per-session property.
    // The else branch is a deliberate broadening beyond the original register-only logic: any
    // completed session that comes back non-DPoP (e.g. a downgradeFromDPoP migration) must clear
    // the marker too, or a session that has rolled back to Bearer would keep reporting DP. This is
    // idempotent and applies to any non-DPoP completion, not just downgrade.
    if ([SFSDKDPoPRequestDecorator isDPoPTokenType:userAccount.credentials.tokenType]) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureDPoP forUser:userAccount];
    } else {
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureDPoP forUser:userAccount];
    }

    // JT/OT: token format — written on every completed session (credentials may change on migration)
    if ([authSession.oauthCoordinator.credentials.tokenFormat isEqualToString:@"jwt"]) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureTokenFormatJwt forUser:userAccount];
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureTokenFormatOpaque forUser:userAccount];
    } else {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureTokenFormatOpaque forUser:userAccount];
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureTokenFormatJwt forUser:userAccount];
    }

    // BN: beacon child app — written on every completed session
    if (authSession.oauthCoordinator.credentials.beaconChildConsumerKey != nil) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureBeacon forUser:userAccount];
    } else {
        [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureBeacon forUser:userAccount];
    }

    // RT: a refresh token rotation observed before the account existed (identity fetch refresh during login)
    // was recorded on the credentials only; register the per-user marker now. Sticky, never cleared here.
    if (authSession.oauthCoordinator.credentials.lastTokenRotationDate) {
        [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureRTR forUser:userAccount];
    }


    // Async call, ignore if theres a failure. If success save the user photo locally.
    [self retrieveUserPhotoIfNeeded:userAccount];
    BOOL shouldNotify = YES;
    
    if (self.currentUser == nil || !authSession.oauthRequest.authenticateRequestFromSPApp) {
        [self setCurrentUserInternal:userAccount];
    }

    shouldNotify = authSession.oauthRequest.authenticateRequestFromSPApp?(authSession.oauthRequest.authenticateRequestFromSPApp && self.currentUser == nil):YES;
    SFOAuthInfo *authInfo = authSession.oauthCoordinator.authInfo;
    
    if (authSession.authSuccessCallback) {
        authSession.authSuccessCallback(authInfo, userAccount);
    }
    //notify for all login flows except during an SP apps login request.
    if (shouldNotify) {
        [self notifyLoginCompletion:userAccount authInfo:authInfo];
    }
    
    if (!authSession.oauthRequest.authenticateRequestFromSPApp) {
        [self resetAuthentication];
    }
}

- (void)notifyLoginCompletion:(SFUserAccount *)userAccount authInfo:(SFOAuthInfo *)authInfo {
     
     NSDictionary *userInfo = @{kSFNotificationUserInfoAccountKey: userAccount,
                                kSFNotificationUserInfoAuthTypeKey: authInfo};
     if (authInfo.authType == SFOAuthTypeRefresh) {
         [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserDidRefreshToken
                                                             object:self
                                                           userInfo:userInfo];
     } else if (authInfo.authType == SFOAuthTypeRefreshTokenMigration) {
         [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserDidMigrateRefreshToken
                                                             object:self
                                                           userInfo:userInfo];
     } else {
         [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserDidLogIn
                                                             object:self
                                                           userInfo:userInfo];
     }
}

- (void)retrieveUserPhotoIfNeeded:(SFUserAccount *)account {
    if (account.idData.thumbnailUrl) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:account.idData.thumbnailUrl];
        [request setHTTPMethod:@"GET"];
        NSError *authError = nil;
        BOOL ok = [SFSDKDPoPRequestDecorator applyAuthHeaders:request
                                                        scope:account.credentials.identifier
                                                  accessToken:account.credentials.accessToken
                                                    tokenType:account.credentials.tokenType
                                                        error:&authError];
        if (!ok) {
            [SFSDKCoreLogger e:[self class] format:@"User photo: failed to stamp authorization headers: %@", authError.localizedDescription];
            return;
        }
        SFNetwork *network = [SFNetwork sharedEphemeralInstance];
        [network sendRequest:request  dataResponseBlock:^(NSData *data, NSURLResponse *response, NSError *error){
            // Gate harvest on DPoP credentials only — Bearer logins must not write to the
            // DPoP nonce cache even if the photo origin returns a stray DPoP-Nonce header.
            if ([SFSDKDPoPRequestDecorator isDPoPTokenType:account.credentials.tokenType]
                && [[SalesforceSDKManager sharedManager] useDPoP]) {
                [SFSDKDPoPRequestDecorator harvestNonceFromResponse:response
                                                         requestURL:request.URL
                                                              scope:account.credentials.identifier];
            }
            if (error) {
                [SFSDKCoreLogger w:[self class] format:@"Error while trying to retrieve user photo: %ld %@", (long) error.code, error.localizedDescription];
                return;
            } else {
                UIImage *photo = [UIImage imageWithData:data];
                [account setPhoto:photo completion:nil];
            }
        }];
    }
}

- (void)handleAnalyticsAddUserEvent:(SFSDKAuthSession *)authSession account:(SFUserAccount *) userAccount {
    if (authSession.oauthCoordinator.authInfo.authType == SFOAuthTypeRefresh) {
        [SFSDKEventBuilderHelper createAndStoreEvent:@"tokenRefresh" userAccount:userAccount className:NSStringFromClass([self class]) attributes:nil];
    } else {

        // Logging events for add user and number of servers.
        NSArray *accounts = self.allUserAccounts;
        NSMutableDictionary *userAttributes = [[NSMutableDictionary alloc] init];
        userAttributes[@"numUsers"] = [NSNumber numberWithInteger:(accounts ? accounts.count : 0)];
        [SFSDKEventBuilderHelper createAndStoreEvent:@"addUser" userAccount:userAccount  className:NSStringFromClass([self class]) attributes:userAttributes];
        NSInteger numHosts = [SFSDKLoginHostStorage sharedInstance].numberOfLoginHosts;
        NSMutableArray<NSString *> *hosts = [[NSMutableArray alloc] init];
        for (int i = 0; i < numHosts; i++) {
            SFSDKLoginHost *host = [[SFSDKLoginHostStorage sharedInstance] loginHostAtIndex:i];
            if (host.host) {
                [hosts addObject:host.host];
            }
        }
        NSMutableDictionary *serverAttributes = [[NSMutableDictionary alloc] init];
        serverAttributes[@"numLoginServers"] = [NSNumber numberWithInteger:numHosts];
        serverAttributes[@"loginServers"] = hosts;
        [SFSDKEventBuilderHelper createAndStoreEvent:@"addUser" userAccount:nil className:NSStringFromClass([self class]) attributes:serverAttributes];
    }
}

- (void)initAnalyticsManager {
    SFSDKSalesforceAnalyticsManager *analyticsManager = [SFSDKSalesforceAnalyticsManager sharedInstanceWithUser:self.currentUser];
    [analyticsManager updateLoggingPrefs];
}

- (void)sceneDidDisconnect:(NSNotification *)notification {
    UIScene *scene = (UIScene *)notification.object;
    SFSDKAuthSession *session = self.authSessions[scene.session.persistentIdentifier];
    if (session.oauthCoordinator.useNativeAuth) {
        [self resetAuthentication:session];
    } else {
        [self.authSessions removeObject:scene.session.persistentIdentifier];
    }
}

#pragma mark Switching Users
- (void)switchToNewUserWithCompletion:(void (^)(NSError *error, SFUserAccount * currentAccount))completion {
    SFUserAccount *prevUser = self.currentUser;
    BOOL nativeLoginFallback = self.nativeLoginEnabled && self.shouldFallbackToWebAuthentication;
    if (!self.currentUser && !nativeLoginFallback) {
        NSError *error = [[NSError alloc] initWithDomain:kSFSDKUserAccountManagerErrorDomain
                                                    code:SFSDKUserAccountManagerError
                                                userInfo:@{
                                                           NSLocalizedDescriptionKey : @"Cannot switch to new user. No currentUser has been set."
                                                           }];
        completion(error,nil);
    } else {
        [self stopCurrentAuthentication:^(BOOL result) {
            [self loginWithCompletion:^(SFOAuthInfo *authInfo, SFUserAccount *userAccount) {
                [self fireNotificationForSwitchUserFrom:prevUser to:userAccount];
                if (completion) {
                    completion(nil, userAccount);
                }
            } failure:^(SFOAuthInfo * authInfo, NSError * error) {
                if (completion) {
                    completion(error,nil);
                }
            }];
        }];
    }
}

- (void)switchToUser:(SFUserAccount *)newCurrentUser {
    SFBiometricAuthenticationManagerInternal *bioAuthManager = [SFBiometricAuthenticationManagerInternal shared];
    SFScreenLockManagerInternal *screenLockManager = [SFScreenLockManagerInternal shared];
    if ([bioAuthManager checkForPolicyWithUserId:newCurrentUser.credentials.userId]) {
        [bioAuthManager lock];
    } else if ([screenLockManager checkForPolicyWithUserId:newCurrentUser.credentials.userId]) {
        [screenLockManager lock];
    }
    
    if ([self.currentUser.accountIdentity isEqual:newCurrentUser.accountIdentity]) {
        [SFSDKCoreLogger w:[self class] format:@"%@ new user identity is the same as the current user.  No action taken.", NSStringFromSelector(_cmd)];
    } else {
        [self fireNotificationForSwitchUserFrom:self.currentUser to:newCurrentUser];
    }
}

- (void)fireNotificationForSwitchUserFrom:(SFUserAccount *)fromUser to:(SFUserAccount *)toUser {
    
    [self enumerateDelegates:^(id<SFUserAccountManagerDelegate> delegate) {
        if ([delegate respondsToSelector:@selector(userAccountManager:willSwitchFromUser:toUser:)]) {
            [delegate userAccountManager:self willSwitchFromUser:fromUser toUser:toUser];
        }
    }];
    [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserWillSwitch
                                                        object:self
                                                      userInfo:@{
                                                          kSFNotificationFromUserKey: fromUser ?: [NSNull null],
                                                                 kSFNotificationToUserKey: toUser?: [NSNull null]
                                                                 }];
    
    [self setCurrentUserInternal:toUser];
    [self enumerateDelegates:^(id<SFUserAccountManagerDelegate> delegate) {
        if ([delegate respondsToSelector:@selector(userAccountManager:didSwitchFromUser:toUser:)]) {
            [delegate userAccountManager:self didSwitchFromUser:fromUser toUser:toUser];
        }
    }];
    [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserDidSwitch
                                                        object:self
                                                      userInfo:@{
                                                                 kSFNotificationFromUserKey: fromUser ?: [NSNull null],
                                                                 kSFNotificationToUserKey: toUser?: [NSNull null]
                                                                 }];
}

#pragma mark - User Change Notifications

- (void)notifyUserDataChange:(NSString *)notificationName withUser:(SFUserAccount *)user andChange:(SFUserAccountDataChange)change {
    if (user) {
        [[NSNotificationCenter defaultCenter] postNotificationName:notificationName
                                                            object:user
                                                          userInfo:@{
                                                                SFUserAccountManagerUserChangeKey: @(change)
                                                          }];
    }

}

- (void)notifyUserChange:(NSString *)notificationName withUser:(SFUserAccount *)user andChange:(SFUserAccountChange)change {
    if (user) {
        [[NSNotificationCenter defaultCenter] postNotificationName:notificationName
                                                            object:self
                                                          userInfo:@{
                                                                  SFUserAccountManagerUserChangeKey: @(change),                                                                  SFUserAccountManagerUserChangeUserKey: user
                                                          }];
    }else {
        [[NSNotificationCenter defaultCenter] postNotificationName:notificationName
                                                            object:self
                                                          userInfo:@{
                                                                  SFUserAccountManagerUserChangeKey: @(change)
                                                          }];

    }
}

- (void)notifyUserCancelledOrDismissedAuth:(SFOAuthCredentials *)credentials andAuthInfo:(SFOAuthInfo *)info {
    NSMutableDictionary *userInfo = [NSMutableDictionary new];
    userInfo[kSFNotificationUserInfoCredentialsKey] = credentials;
    if (info) {
        userInfo[kSFNotificationUserInfoAuthTypeKey] = info;
    }

    [[NSNotificationCenter defaultCenter] postNotificationName:kSFNotificationUserCancelledAuth
                                                        object:self
                                                      userInfo:[userInfo copy]];
}

- (void)reload {
    [_accountsLock lock];
    if(!_accountPersister)
        _accountPersister = [SFDefaultUserAccountPersister new];
    [self loadAccounts:nil];
    [_accountsLock unlock];
}

- (void)presentLoginView:(SFSDKAuthViewHolder *)viewHandler {
    void (^presentViewBlock)(void) = ^void() {
        if (self.nativeLoginEnabled && !self.shouldFallbackToWebAuthentication) {
            UIViewController *multiWindowNativeLoginVC = [[SalesforceSDKManager sharedManager].nativeLoginViewControllers objectForKey:viewHandler.scene.session.persistentIdentifier];
            UIViewController *nativeLogin = multiWindowNativeLoginVC ? multiWindowNativeLoginVC : [[[SalesforceSDKManager sharedManager] nativeLoginViewControllers] objectForKey:kSFDefaultNativeLoginViewControllerKey];
            UIViewController *controllerToPresent = [[SFSDKNavigationController alloc] initWithRootViewController:nativeLogin];
            // Hide the nav bar for custom native login views. SFLoginViewController hides it
            // internally, but custom VCs don't — without this, a Salesforce-blue nav bar appears
            // on top of the native login view on re-presentation (e.g. after fallback to web auth).
            [(UINavigationController *)controllerToPresent setNavigationBarHidden:YES animated:NO];
            controllerToPresent.modalPresentationStyle = UIModalPresentationFullScreen;
            [[[SFSDKWindowManager sharedManager] authWindow:viewHandler.scene].viewController presentViewController:controllerToPresent animated:NO completion:^{ }];
        }
        else if (!viewHandler.isAdvancedAuthFlow) {
            UIViewController *controllerToPresent = [[SFSDKNavigationController alloc] initWithRootViewController:viewHandler.loginController];
            if(!(self.nativeLoginEnabled && self.shouldFallbackToWebAuthentication)) {
                controllerToPresent.modalPresentationStyle = UIModalPresentationFullScreen;
            }
            [[[SFSDKWindowManager sharedManager] authWindow:viewHandler.scene].viewController presentViewController:controllerToPresent animated:NO completion:^{
                NSAssert((nil != [viewHandler.loginController.oauthView superview]), @"No superview for oauth web view invoke [super viewDidLayoutSubviews] in the SFLoginViewController subclass");
            }];
        }
        else {
            SFSDKAuthRootController* authRootController = [[SFSDKAuthRootController alloc] init];
            [[SFSDKWindowManager sharedManager] authWindow:viewHandler.scene].viewController = authRootController;
            authRootController.modalPresentationStyle = UIModalPresentationFullScreen;
            viewHandler.session.presentationContextProvider = (id<ASWebAuthenticationPresentationContextProviding>) [[SFSDKWindowManager sharedManager] authWindow:viewHandler.scene].viewController;
            [viewHandler.session start];
        }
    };
  
    void (^presentWindowBlock)(void) = ^void() {
        [[[SFSDKWindowManager sharedManager] authWindow:viewHandler.scene] presentWindow];
        //dismiss if already presented and then present
        UIViewController* presentedViewController = [[SFSDKWindowManager sharedManager] authWindow:viewHandler.scene].viewController.presentedViewController;
        if ([self isAlreadyPresentingLoginController:presentedViewController]) {
            [presentedViewController dismissViewControllerAnimated:NO completion:^{
                presentViewBlock();
            }];
        } else {
            presentViewBlock();
        }
    };

    #if TARGET_OS_VISION
        presentWindowBlock();
    #else
        if ([[SalesforceSDKManager sharedManager] isSnapshotPresented:viewHandler.scene]) {
            [[SalesforceSDKManager sharedManager] dismissSnapshot:viewHandler.scene completion:^{
                presentWindowBlock();
            }];
        } else {
            presentWindowBlock();
        }
    #endif
 }

- (BOOL)isAlreadyPresentingLoginController:(UIViewController*)presentedViewController {
    if (!presentedViewController
        || presentedViewController.beingDismissed
        || ![presentedViewController isKindOfClass:[SFSDKNavigationController class]]) {
        return NO;
    }
    UIViewController *topViewController = ((SFSDKNavigationController*) presentedViewController).topViewController;
    // Also match the login-host picker shown as the biometric fallback: when the user declines
    // Face ID, the Advanced Auth retry must dismiss it before presenting the browser, else the
    // browser never becomes visible and the user is stranded on the picker.
    return ([topViewController isKindOfClass:[SFLoginViewController class]]
            || [topViewController isKindOfClass:[SFSDKLoginHostListViewController class]]);
}

- (SFLoginViewController *)createLoginViewControllerInstance:(SFOAuthCoordinator *)coordinator {
    SFLoginViewController *controller = nil;
    if (coordinator.authSession.oauthRequest.loginViewControllerConfig.loginViewControllerCreationBlock) {
        controller = coordinator.authSession.oauthRequest.loginViewControllerConfig.loginViewControllerCreationBlock();
    } else {
        controller = [[SFLoginViewController alloc] initWithNibName:nil bundle:nil];
    }
    [controller setConfig:coordinator.authSession.oauthRequest.loginViewControllerConfig];
    [controller setDelegate:self];
    return controller;
}

- (void)shouldBlockUser:(SFOAuthCredentials *)credentials completion:(void(^)(BOOL))completion errorBlock:(void (^)(NSError *))errorBlock  {
    if (![[SalesforceSDKManager sharedManager] blockSalesforceIntegrationUser]) {
        completion(NO);
        return;
    }
    
    NSURL *url = [credentials.instanceUrl URLByAppendingPathComponent:@"/services/oauth2/userinfo"];
    NSMutableURLRequest *request = [[NSMutableURLRequest alloc] initWithURL:url];
    request.cachePolicy = NSURLRequestReloadIgnoringCacheData;
    request.HTTPMethod = @"GET";
    request.HTTPShouldHandleCookies = NO;
    NSError *authError = nil;
    BOOL ok = [SFSDKDPoPRequestDecorator applyAuthHeaders:request
                                                    scope:credentials.identifier
                                              accessToken:credentials.accessToken
                                                tokenType:credentials.tokenType
                                                    error:&authError];
    if (!ok) {
        [SFSDKCoreLogger e:[self class] format:@"shouldBlockUser: failed to stamp authorization headers: %@", authError.localizedDescription];
        errorBlock(authError);
        return;
    }

    __block NSString *networkIdentifier = [SFNetwork uniqueInstanceIdentifier];
    SFNetwork *network = [SFNetwork sharedEphemeralInstanceWithIdentifier:networkIdentifier];
    [network sendRequest:request dataResponseBlock:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error) {
            errorBlock(error);
        } else {
            NSDictionary *userInfo = [SFJsonUtils objectFromJSONData:data];
            completion([userInfo[@"is_salesforce_integration_user"] boolValue]);
        }
        [SFNetwork removeSharedInstanceForIdentifier:networkIdentifier];
    }];
}

@end
