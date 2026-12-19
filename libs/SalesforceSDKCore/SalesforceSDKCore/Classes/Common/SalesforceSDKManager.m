/*
 Copyright (c) 2014-present, salesforce.com, inc. All rights reserved.
 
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

#import <objc/runtime.h>
#import "SalesforceSDKManager+Internal.h"
#import "SFUserAccountManager+Internal.h"
#import "SFSDKWindowManager.h"
#import "SFManagedPreferences.h"
#import "SFApplicationHelper.h"
#import "SFSDKAppFeatureMarkers.h"
#import "SFDefaultUserManagementViewController.h"
#import "SFSDKAuthRootController.h"
#import "SFSDKLoginHostListViewController.h"
#import <SalesforceSDKCommon/SFSwiftDetectUtil.h>
#import "SFSDKEncryptedURLCache.h"
#import "SFSDKNullURLCache.h"
#import "UIColor+SFColors.h"
#import "SFDirectoryManager+Internal.h"
#import <SalesforceSDKCore/SalesforceSDKCore-Swift.h>
#import "SFSDKResourceUtils.h"
#import "SFSDKMacDetectUtil.h"
#import "SFSDKSalesforceSDKUpgradeManager.h"
#import <SalesforceSDKCommon/NSUserDefaults+SFAdditions.h>
#import "SFSDKWindowManager+Internal.h"
#import "SFSDKLoginHostStorage.h"

// Error constants
NSString * const kSalesforceSDKManagerErrorDomain     = @"com.salesforce.sdkmanager.error";
NSString * const kSalesforceSDKManagerErrorDetailsKey = @"SalesforceSDKManagerErrorDetails";

// Device id
static NSString* uid = nil;

// Instance class
static Class InstanceClass = nil;

// AILTN app name
static NSString* ailtnAppName = nil;

// App name
static NSString* appName = nil;

// Dev support
static NSString *const SFSDKShowDevDialogNotification = @"SFSDKShowDevDialogNotification";
static IMP motionEndedImplementation = nil;

// User agent constants
static NSString * const kSFMobileSDKNativeDesignator = @"Native";
static NSString * const kSFMobileSDKHybridDesignator = @"Hybrid";
static NSString * const kSFMobileSDKReactNativeDesignator = @"ReactNative";
static NSString * const kSFMobileSDKNativeSwiftDesignator = @"NativeSwift";
static NSString * const kWebViewUserAgentKey = @"web_view_user_agent";

// URL cache
static NSInteger const kDefaultCacheMemoryCapacity = 1024 * 1024 * 4; // 4MB
static NSInteger const kDefaultCacheDiskCapacity = 1024 * 1024 * 20;  // 20MB

NSString * const kSFScreenLockFlowWillBegin = @"SFScreenLockFlowWillBegin";
NSString * const kSFScreenLockFlowCompleted = @"SFScreenLockFlowCompleted";
NSString * const kSFBiometricAuthenticationFlowWillBegin = @"SFBiometricAuthenticationFlowWillBegin";
NSString * const kSFBiometricAuthenticationFlowCompleted = @"SFBiometricAuthenticationFlowCompleted";

// Native Login
SFNativeLoginManagerInternal *nativeLogin;

@implementation UIWindow (SalesforceSDKManager)

- (void)sfsdk_motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event {
    if (event.subtype == UIEventSubtypeMotionShake) {
        [[NSNotificationCenter defaultCenter] postNotificationName:SFSDKShowDevDialogNotification object:nil];
    }
    // Doing this instead of exchanging the implementations and calling sfsdk_motionEnded:withEvent: so that
    // it has the correct value for _cmd (motionEnded:withEvent:)
    ((void(*)(id, SEL, long, id))motionEndedImplementation)(self, _cmd, motion, event);
}

@end

@implementation SnapshotViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.frame = [UIScreen mainScreen].bounds;
    self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view.backgroundColor = [UIColor salesforceSystemBackgroundColor];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
   return UIInterfaceOrientationMaskAll;
}
@end

@implementation SFSDKDevAction
- (instancetype)initWith:(NSString *)name handler:(void (^)(void))handler {
    if (self = [super init]) {
        _name = name;
        _handler = handler;
    }
    return self;
}
@end

@interface SalesforceSDKManager ()

@property(nonatomic, strong) UIAlertController *actionSheet;
@property(nonatomic, strong) WKWebView *webView; // for calculating user agent
@property(nonatomic, strong) NSString *webViewUserAgent; // for calculating user agent

@end

@implementation SalesforceSDKManager

@synthesize webViewUserAgent = _webViewUserAgent;

- (void)setSimulatedDomainDiscoveryResult:(SFDomainDiscoveryResult *)simulatedDomainDiscoveryResult {
#ifdef DEBUG
    _simulatedDomainDiscoveryResult = simulatedDomainDiscoveryResult;
#endif
}

// Non-deprecated internal accessor over the same backing ivar as the deprecated public
// forceAdvancedAuthentication property (see SalesforceSDKManager+Internal.h). Lets internal SDK
// code read/write the flag without tripping -Wdeprecated-declarations. Remove with the public
// property in 15.0.
- (BOOL)sdk_forceAdvancedAuthentication {
    return _forceAdvancedAuthentication;
}

- (void)setSdk_forceAdvancedAuthentication:(BOOL)sdk_forceAdvancedAuthentication {
    _forceAdvancedAuthentication = sdk_forceAdvancedAuthentication;
}

// Non-deprecated internal accessor over the same backing ivar as the deprecated public
// useWebServerAuthentication property (see SalesforceSDKManager+Internal.h). Lets internal SDK
// code read/write the flag without tripping -Wdeprecated-declarations. Remove with the public
// property in 15.0.
- (BOOL)sdk_useWebServerAuthentication {
    return _useWebServerAuthentication;
}

- (void)setSdk_useWebServerAuthentication:(BOOL)sdk_useWebServerAuthentication {
    _useWebServerAuthentication = sdk_useWebServerAuthentication;
}

+ (void)setInstanceClass:(Class)className {
    InstanceClass = className;
}

+ (void)setAiltnAppName:(NSString *)appName {
    @synchronized (ailtnAppName) {
        if (appName) {
            ailtnAppName = appName;
        }
    }
}

+ (NSString *)ailtnAppName {
    return ailtnAppName;
}

+ (void)setAppName:(NSString *)newAppName {
    @synchronized (appName) {
        if (newAppName) {
            appName = newAppName;
        }
    }
}

+ (NSString *)appName {
    return appName;
}

+ (void)initialize {
    if (self == [SalesforceSDKManager class]) {

        /*
         * Checks if an analytics app name has already been set by the app.
         * If not, fetches the default app name to be used and sets it.
         */
        NSString *currentAiltnAppName = [SalesforceSDKManager ailtnAppName];
        if (!currentAiltnAppName) {
            NSString *ailtnAppName = [[NSBundle mainBundle] infoDictionary][(NSString *) kCFBundleNameKey];
            if (ailtnAppName) {
                [SalesforceSDKManager setAiltnAppName:ailtnAppName];
            }
        }

        /*
         * Checks if an app name has already been set by the app.
         * If not, fetches the default app name to be used and sets it.
         */
        NSString *currentAppName = [SalesforceSDKManager appName];
        if (!currentAppName) {
            NSString *appName = [[NSBundle mainBundle] infoDictionary][(NSString *) kCFBundleNameKey];
            if (appName) {
                [SalesforceSDKManager setAppName:appName];
            }
        }
    }
}

+ (void)initializeSDK {
    [self initializeSDKWithClass:InstanceClass];
}

+ (void)initializeSDKWithClass:(Class)className {
    [self setInstanceClass:className];

#ifdef DEBUG
    // For debug app builds only, use test instant log in if applicable.
    NSArray<NSString *> *arguments = [[NSProcessInfo processInfo] arguments];
    if ([arguments containsObject:@"-creds"]) {
        NSString *creds = arguments[[arguments indexOfObject:@"-creds"] + 1];

        [TestSetupUtils populateAuthCredentialsFromString:creds initializeSdk:NO];
        [TestSetupUtils synchronousAuthRefreshWithUserDidLoginNotification:YES];
    }
#endif

    // Like an app calling `useNativeLogin` at launch, so a restored Native Login session keeps its
    // Native Login markers when the debug Login Options select Native mode.
    [[SalesforceSDKManager sharedManager] applyDebugNativeLoginSettings];
}

- (void)resetAuthFlags {
    self.useEphemeralSessionForAdvancedAuth = YES;
    self.sdk_useWebServerAuthentication = YES;
    self.useHybridAuthentication = YES;
    self.useDPoP = YES;
    self.sdk_forceAdvancedAuthentication = YES;
    self.blockSalesforceIntegrationUser = NO;
}

#if DEBUG
+ (void)resetForUITesting {
    // 1. Log out all users — clears on-disk account data, DPoP keychain keys, in-memory maps.
    //    Refresh-token revocation fires asynchronously in the background.
    [[SFUserAccountManager sharedInstance] logoutAllUsers];

    // 2. Clear per-user in-memory feature flags (RT, DP, etc.) so flags from the previous test
    //    do not bleed into the next one when the same user logs in again.
    [SFSDKAppFeatureMarkers resetPerUserFeaturesForUITesting];

    // 3. Reset selected login host to production default and persist it.
    [SFUserAccountManager sharedInstance].loginHost = @"login.salesforce.com";

    // 4. Remove custom login servers in-memory; save flushes the empty list to msdkUserDefaults
    //    (SalesforceLoginHostListPrefs) so custom hosts do not reappear on next cold start.
    //    Production (login.salesforce.com) and Sandbox (test.salesforce.com) are preserved.
    SFSDKLoginHostStorage *storage = [SFSDKLoginHostStorage sharedInstance];
    [storage removeAllLoginHosts];
    [storage save];

    // 5. Reset all auth flags to their -init defaults.
    SalesforceSDKManager *mgr = [SalesforceSDKManager sharedManager];
    [mgr resetAuthFlags];
    mgr.simulatedDomainDiscoveryResult = nil;

    // 6. Back to browser login: clear the debug Native Login mode and configuration.
    [[SFSDKNativeLoginDebugSettings shared] reset];
    [mgr deactivateDebugNativeLogin];
}
#endif

+ (instancetype)sharedManager {
    static dispatch_once_t pred;
    static SalesforceSDKManager *sdkManager = nil;
    dispatch_once(&pred , ^{
        uid = [[[UIDevice currentDevice] identifierForVendor] UUIDString];
        if (InstanceClass) {
            sdkManager = [[InstanceClass alloc] init];
        } else {
            sdkManager = [[self alloc] init];
        }
        if([SFSwiftDetectUtil isSwiftApp]) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureSwiftApp];
        }
        if ([SFSDKMacDetectUtil isOnMac]) {
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureMacApp];
        }
        if([[[SFUserAccountManager sharedInstance] allUserIdentities] count]>1){
            [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureMultiUser];
        }
        else{
            [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureMultiUser];
        }
        [sdkManager hydratePerUserFeatureFlags];
    });
    return sdkManager;
}

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        
        // For dev support
        Method sfsdkMotionEndedMethod = class_getInstanceMethod([UIWindow class], @selector(sfsdk_motionEnded:withEvent:));
        IMP sfsdkMotionEndedImplementation = method_getImplementation(sfsdkMotionEndedMethod);
        motionEndedImplementation = method_setImplementation(class_getInstanceMethod([UIWindow class], @selector(motionEnded:withEvent:)), sfsdkMotionEndedImplementation);

        // Pasteboard
        // Get implementation of general pasteboard and store it
        Method generalPasteboardMethod = class_getClassMethod([UIPasteboard class], @selector(generalPasteboard));
        IMP generalPasteboardImplementation = method_getImplementation(generalPasteboardMethod);
        method_setImplementation(class_getClassMethod([SalesforceSDKManager class], @selector(generalPasteboard)), generalPasteboardImplementation);
        
        // Set general pasteboard to sdkPasteboard that will either direct to a named pasteboard or the original [UIPasteboard generalPasteboard]
        Method sdkPasteboardMethod = class_getClassMethod([SalesforceSDKManager class], @selector(sdkPasteboard));
        IMP sdkPasteboardImplementation = method_getImplementation(sdkPasteboardMethod);
        method_setImplementation(class_getClassMethod([UIPasteboard class], @selector(generalPasteboard)), sdkPasteboardImplementation);
    });
}

+ (UIPasteboard *)generalPasteboard {
    // As a result of swizzling, will contain the implementation of [UIPasteboard generalPasteboard]
    return nil;
}

+ (UIPasteboard *)sdkNamedPasteboard {
     return [UIPasteboard pasteboardWithName:@"com.salesforce.mobilesdk.pasteboard" create:YES];
}

+ (UIPasteboard *)sdkPasteboard {
    if ([SFManagedPreferences sharedPreferences].shouldDisableExternalPasteDefinedByConnectedApp) {
        return [SalesforceSDKManager sdkNamedPasteboard];
    }
    return [SalesforceSDKManager generalPasteboard];
}

- (instancetype)init {
    self = [super init];
    if (self) {
#ifdef DEBUG
        self.isDevSupportEnabled = YES;
#endif
        self.sdkManagerFlow = self;
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleAppForeground:) name:UIApplicationWillEnterForegroundNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleAppBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleAppTerminate:) name:UIApplicationWillTerminateNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleSceneWillEnterForeground:) name:UISceneWillEnterForegroundNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleSceneDidActivate:) name:UISceneDidActivateNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleSceneDidEnterBackground:) name:UISceneDidEnterBackgroundNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleSceneWillConnect:) name:UISceneWillConnectNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleSceneDidDisconnect:) name:UISceneDidDisconnectNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow
                                                selector:@selector(handleAuthCompleted:)
                                                     name:kSFNotificationUserDidLogIn object:nil];
        
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleIDPInitiatedAuthCompleted:)
                                                     name:kSFNotificationUserIDPInitDidLogIn object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleIDPUserAddCompleted:)
                                                     name:kSFNotificationUserWillSendIDPResponse object:nil];
        
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleUserWillLogout:) name:kSFNotificationUserWillLogout object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self.sdkManagerFlow selector:@selector(handleUserDidLogout:) name:kSFNotificationUserDidLogout object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(screenLockFlowWillBegin:) name:kSFScreenLockFlowWillBegin object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(screenLockFlowDidComplete:) name:kSFScreenLockFlowCompleted object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(biometricAuthenticationFlowWillBegin:) name:kSFBiometricAuthenticationFlowWillBegin object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(biometricAuthenticationFlowDidComplete:) name:kSFBiometricAuthenticationFlowCompleted object:nil];
        
        _useSnapshotView = ![SFSDKMacDetectUtil isOnMac];
        [self computeWebViewUserAgent]; // web view user agent is computed asynchronously so very first call to self.userAgentString(...) will be missing it
        self.userAgentString = [self defaultUserAgentString];
        self.URLCacheType = kSFURLCacheTypeEncrypted;
        [self resetAuthFlags];
        [self setupServiceConfiguration];
        _snapshotViewControllers = [SFSDKSafeMutableDictionary new];
        _nativeLoginViewControllers = [SFSDKSafeMutableDictionary new];
        [SFSDKSalesforceSDKUpgradeManager upgrade];
        [[SFScreenLockManagerInternal shared] checkForScreenLockUsers]; // This is necessary because keychain values can outlive the app.
    }
    return self;
}

- (NSString *) deviceId {
    return uid;
}

#pragma mark - Public methods / properties

- (SFAppType) appType {
    // The following if blocks are only there for hybrid or react native apps upgraded from SDK 5.x or older
    // that are not doing: [SalesforceSDKManager setInstanceClass:[{Correct-Sub-Class}SDKManager class]]
    // in their app delegate class.
    if (NSClassFromString(@"SFHybridViewController") != nil) {
        return kSFAppTypeHybrid;
    }
    if (NSClassFromString(@"SFNetReactBridge") != nil) {
        return kSFAppTypeReactNative;
    }

    return kSFAppTypeNative;
}

- (SFSDKAppConfig *)appConfig {
    if (_appConfig == nil) {
        SFSDKAppConfig *config = [SFSDKAppConfig fromDefaultConfigFile];
        _appConfig = config?:[[SFSDKAppConfig alloc] init];
    }
    return _appConfig;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (SFIDPLoginFlowSelectionBlock)idpLoginFlowSelectionBlock {
    return [SFUserAccountManager sharedInstance].idpLoginFlowSelectionAction;
}

- (void)setIdpLoginFlowSelectionBlock:(SFIDPLoginFlowSelectionBlock)idpLoginFlowSelectionBlock {
    [SFUserAccountManager sharedInstance].idpLoginFlowSelectionAction = idpLoginFlowSelectionBlock;
}

- (SFIDPUserSelectionBlock)idpUserSelectionBlock {
    return [SFUserAccountManager sharedInstance].idpUserSelectionAction;
}

- (void)setIdpUserSelectionBlock:(SFIDPUserSelectionBlock)idpUserSelectionBlock {
    [SFUserAccountManager sharedInstance].idpUserSelectionAction = idpUserSelectionBlock;
}

- (BOOL)isIdentityProvider {
    return [SFUserAccountManager sharedInstance].isIdentityProvider;
}

- (void)setIsIdentityProvider:(BOOL)isIdentityProvider {
   [SFUserAccountManager sharedInstance].isIdentityProvider = isIdentityProvider;
}
#pragma clang diagnostic pop

- (BOOL)idpEnabled {
    return [SFUserAccountManager sharedInstance].sdk_idpAppURIScheme!=nil;
}

- (NSString *)appDisplayName {
    return [SFUserAccountManager sharedInstance].appDisplayName;
}

- (void)setAppDisplayName:(NSString *)appDisplayName {
    [SFUserAccountManager sharedInstance].appDisplayName = appDisplayName;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-implementations"
- (NSString *)idpAppURIScheme{
    return [SFUserAccountManager sharedInstance].idpAppURIScheme;
}

- (void)setIdpAppURIScheme:(NSString *)idpAppURIScheme {
    [SFUserAccountManager sharedInstance].idpAppURIScheme = idpAppURIScheme;
}
#pragma clang diagnostic pop

- (NSString *)brandLoginPath
{
    return [SFUserAccountManager sharedInstance].brandLoginPath;
}

- (void)setBrandLoginPath:(NSString *)brandLoginPath
{
    [SFUserAccountManager sharedInstance].brandLoginPath = brandLoginPath;
}

#pragma mark - Dev support methods

- (void)setIsLoginWebviewInspectable:(BOOL)isLoginWebviewInspectable {
    _isLoginWebviewInspectable = isLoginWebviewInspectable;
}

- (void)setIsDevSupportEnabled:(BOOL)isDevSupportEnabled {
    _isDevSupportEnabled = isDevSupportEnabled;
    if (self.isDevSupportEnabled) {
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(showDevSupportDialog)
                                                     name:SFSDKShowDevDialogNotification
                                                   object:nil];
    }
    else {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:SFSDKShowDevDialogNotification object:nil];
    }
}

- (void)showDevSupportDialog
{
    SFSDKWindowContainer *activeWindow = [[SFSDKWindowManager sharedManager] activeWindow:nil];
    if ([self isDevSupportEnabled] && activeWindow.isEnabled) {
        UIViewController * topViewController = activeWindow.topViewController;
        if (topViewController) {
            [self showDevSupportDialog:topViewController];
        }
    }
}

- (void) showDevSupportDialog:(UIViewController *)presentedViewController
{

    // Do nothing if dev support is not enabled or dialog is already being shown
    if (!self.isDevSupportEnabled || self.actionSheet) {
        return;
    }

    // On larger devices we don't have an anchor point for the action sheet
    UIAlertControllerStyle style = [[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPhone ? UIAlertControllerStyleActionSheet : UIAlertControllerStyleAlert;
    self.actionSheet = [UIAlertController alertControllerWithTitle:[self devInfoTitleString] message:@"" preferredStyle:style];
    NSArray<SFSDKDevAction *>* devActions = [self getDevActions:presentedViewController];
    for (int i = 0; i < devActions.count; i++) {
        [self.actionSheet addAction:[UIAlertAction actionWithTitle:devActions[i].name
                                                             style:UIAlertActionStyleDefault
                                                           handler:^(__unused UIAlertAction *action) {
                                                               devActions[i].handler();
                                                               self.actionSheet = nil;
                                                           }]];
    }
    [self.actionSheet addAction:[UIAlertAction actionWithTitle:[SFSDKResourceUtils localizedString:@"devInfoCancelKey"] style:UIAlertActionStyleCancel
                                                       handler:^(__unused UIAlertAction *action) {
                                                           self.actionSheet = nil;
                                                       }]];
    [presentedViewController presentViewController:self.actionSheet animated:YES completion:nil];
}

- (NSString *)devInfoTitleString
{
    return [SFSDKResourceUtils localizedString:@"devInfoTitle"];
}

- (NSArray<SFSDKDevAction *>*) getDevActions:(UIViewController *)presentedViewController
{
    NSMutableArray<SFSDKDevAction *> *actions = [NSMutableArray array];
    SFUserAccountManager *userAccountManager = [SFUserAccountManager sharedInstance];
    SFUserAccount *currentUser = userAccountManager.currentUser;
    
    // Check if we're showing a login screen. This is the in-app WebView screen (SFLoginViewController)
    // or, in the forced-advanced-auth path where SFLoginViewController is never created, the host
    // list (SFSDKLoginHostListViewController) the user lands on.
    BOOL isShowingWebViewLogin = [presentedViewController isKindOfClass:[SFLoginViewController class]];
    BOOL isShowingHostList = [presentedViewController isKindOfClass:[SFSDKLoginHostListViewController class]]
        && ((SFSDKLoginHostListViewController *)presentedViewController).presentedAsLoginScreen;
    BOOL isShowingDebugNativeLogin = [presentedViewController isKindOfClass:[SFSDKDebugNativeLoginViewController class]];
    BOOL isShowingLogin = isShowingWebViewLogin || isShowingHostList || isShowingDebugNativeLogin;

    // Show dev info - always available
    [actions addObject:[[SFSDKDevAction alloc]initWith:@"Show dev info" handler:^{
        UIViewController *devInfo = [SFSDKDevInfoViewController makeViewController];
        [presentedViewController presentViewController:devInfo animated:YES completion:nil];
    }]];

    // Login Options - only show on login screen
    if (isShowingLogin) {
        [actions addObject:[[SFSDKDevAction alloc]initWith:@"Login Options" handler:^{
            UIViewController *configPicker = [LoginOptionsViewController makeViewControllerOnConfigurationCompleted:^{
                [presentedViewController dismissViewControllerAnimated:YES completion:^{
                    // Restart authentication with the updated configuration
                    if ([presentedViewController isKindOfClass:[SFLoginViewController class]]) {
                        [[SFUserAccountManager sharedInstance] restartAuthenticationForViewController:(SFLoginViewController *)presentedViewController recreateAuthRequest:YES];
                    } else if ([presentedViewController isKindOfClass:[SFSDKLoginHostListViewController class]]) {
                        [[SFUserAccountManager sharedInstance] hostListViewControllerDidChangeLoginOptions:(SFSDKLoginHostListViewController *)presentedViewController];
                    } else if (isShowingDebugNativeLogin) {
                        [[SFUserAccountManager sharedInstance] restartAuthenticationAfterLoginOptionsChangeForScene:presentedViewController.view.window.windowScene];
                    }
                }];
            }];
            [presentedViewController presentViewController:configPicker animated:YES completion:nil];
        }]];
    }
    
    // Logout - only show if there's a current user and not on login screen
    if (currentUser && !isShowingLogin) {
        [actions addObject:[[SFSDKDevAction alloc]initWith:@"Logout" handler:^{
            [[SFUserAccountManager sharedInstance] logout:SFLogoutReasonUserInitiated];
        }]];
    }
    
    // Switch user - only show if there's a current user and not on login screen
    if (currentUser && !isShowingLogin) {
        [actions addObject:[[SFSDKDevAction alloc]initWith:@"Switch user" handler:^{
            SFDefaultUserManagementViewController *umvc = [[SFDefaultUserManagementViewController alloc] initWithCompletionBlock:^(SFUserManagementAction action) {
                [presentedViewController dismissViewControllerAnimated:YES completion:nil];
            }];
            [presentedViewController presentViewController:umvc animated:YES completion:nil];
        }]];
    }
    
    // Inspect Key-Value Store - only show if there are stores
    BOOL hasGlobalStores = [SFSDKKeyValueEncryptedFileStore allGlobalStoreNames].count > 0;
    BOOL hasUserStores = currentUser && [SFSDKKeyValueEncryptedFileStore allStoreNames].count > 0;
    
    if (hasGlobalStores || hasUserStores) {
        [actions addObject:[[SFSDKDevAction alloc]initWith:@"Inspect Key-Value Store" handler:^{
            UIViewController *keyValueStoreInspector = [[SFSDKKeyValueEncryptedFileStoreViewController new] createUI];
            [presentedViewController presentViewController:keyValueStoreInspector animated:YES completion:nil];
        }]];
    }
    
    return [actions copy];
}

static NSString *SFSDKISO8601StringFromDate(NSDate *date) {
    if (!date) return nil;
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.timeZone = [NSTimeZone timeZoneWithName:@"UTC"];
        formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
    });
    return [formatter stringFromDate:date];
}

- (NSArray<NSString *>*) getDevSupportInfos
{
    SFUserAccountManager* userAccountManager = [SFUserAccountManager sharedInstance];
    NSMutableArray * devInfos = [NSMutableArray arrayWithArray:@[
            @"SDK Version", SALESFORCE_SDK_VERSION,
            @"App Type", [self getAppTypeAsString],
            @"User Agent", self.userAgentString(@"")
    ]];
    NSArray* allUsers = userAccountManager.allUserAccounts;
    if ([allUsers count] > 0) {
        [devInfos addObjectsFromArray:@[
            @"Authenticated Users", [self usersToString:allUsers]
        ]];
    }
    
    // Auth configuration
    [devInfos addObject:@"section:Auth Config"];
    SFSDK_USE_DEPRECATED_BEGIN
    [devInfos addObjectsFromArray:@[
            @"Use Web Server Authentication", [self sdk_useWebServerAuthentication]  ? @"YES" : @"NO",
            @"Use Hybrid Authentication", [self useHybridAuthentication]  ? @"YES" : @"NO",
            @"Use DPoP", [self useDPoP] ? @"YES" : @"NO",
            @"Force Advanced Authentication", [self sdk_forceAdvancedAuthentication]  ? @"YES" : @"NO",
            @"Browser Login Enabled", [SFUserAccountManager sharedInstance].useBrowserAuth? @"YES" : @"NO",
            @"IDP Enabled", [self idpEnabled] ? @"YES" : @"NO",
            @"Identity Provider", [self isIdentityProvider] ? @"YES" : @"NO"
    ]];
    SFSDK_USE_DEPRECATED_END

    // Static bootconfig
    [devInfos addObject:@"section:Bootconfig"];
    [devInfos addObjectsFromArray:[self dictToDevInfos:self.appConfig.configDict]];
    
    // Current user info
    SFUserAccount* currentUser = userAccountManager.currentUser;
    if (currentUser) {
        SFOAuthCredentials* creds = currentUser.credentials;
        [devInfos addObject:@"section:Current User"];
        [devInfos addObjectsFromArray:@[
            @"Username", [self userToString:currentUser],
            @"Consumer Key", creds.clientId ?: @"(nil)",
            @"Redirect URI", creds.redirectUri ?: @"(nil)",
            @"Scopes", [self scopesToString:currentUser],
            @"Instance URL", [creds.instanceUrl absoluteString] ?: @"(nil)",
            @"Token format", [creds.tokenFormat isEqualToString:@"jwt"] ? @"jwt" : @"opaque",
            @"OAuth Token Type", creds.tokenType ?: @"Bearer",
            @"Access Token Expiration", [self accessTokenExpiration],
            @"Beacon Child Consumer Key", creds.beaconChildConsumerKey ?: @"(empty)"
        ]];

        if ([creds.tokenType isEqualToString:kSFOAuthDPoPTokenType]) {
            [devInfos addObjectsFromArray:@[
                @"DPoP Nonce", [SFSDKDPoPNonceCache.shared latestForScope:creds.identifier] ?: @"None"
            ]];

            // Load-only lookup: displaying the dev-info thumbprint must NEVER mint a DPoP key as a
            // side effect. Use the non-creating lookup rather than the binding `keyPairForScope:`,
            // which generates a key on a miss. Returns nil when the key is absent or the Keychain
            // read is indeterminate (e.g. device locked); show "Unavailable" in both cases.
            SFSDKDPoPKeyPair *keyPair = [SFSDKDPoPKeyStore.shared existingKeyPairForScope:creds.identifier];
            NSString *thumbprint = @"Unavailable";
            if (keyPair) {
                NSError *tpErr = nil;
                NSString *computed = [SFSDKDPoPProofBuilder jwkThumbprintWithPublicKey:keyPair.publicKey error:&tpErr];
                if (computed && !tpErr) {
                    thumbprint = computed;
                }
            }
            [devInfos addObjectsFromArray:@[
                @"DPoP Key Thumbprint", thumbprint
            ]];
        }
    }
    
    // Key Value Stores
    NSArray<NSString*>* globalKeyValueStores = [SFSDKKeyValueEncryptedFileStore allGlobalStoreNames];
    NSArray<NSString*>* userKeyValueStores = [SFSDKKeyValueEncryptedFileStore allStoreNames];
    if ([userKeyValueStores count] > 0 || [globalKeyValueStores count] > 0) {
        [devInfos addObject:@"section:Key Value Stores"];
        [devInfos addObjectsFromArray:@[@"Global stores", [self safeJoin:globalKeyValueStores separator:@", "]]];
        [devInfos addObjectsFromArray:@[@"User stores", [self safeJoin:globalKeyValueStores separator:@", "]]];
    }

    // Managed prefs
    SFManagedPreferences *managedPreferences = [SFManagedPreferences sharedPreferences];
    if ([managedPreferences hasManagedPreferences]) {
        [devInfos addObject:@"section:Managed Pref"];
        [devInfos addObjectsFromArray:@[@"Managed", [managedPreferences hasManagedPreferences] ? @"YES" : @"NO"]];
        [devInfos addObjectsFromArray:[self dictToDevInfos:managedPreferences.rawPreferences]];
    }

    // section:RTR — refresh-token-rotation observability
    [devInfos addObject:@"section:RTR"];
    {
        SFUserAccount *rtrUser = [SFUserAccountManager sharedInstance].currentUser;
        NSString *rtrActive;
        if (!rtrUser) {
            rtrActive = @"N/A";
        } else {
            NSSet<NSString *> *features = [SFSDKAppFeatureMarkers appFeaturesForUser:rtrUser];
            rtrActive = [features containsObject:kSFAppFeatureRTR] ? @"YES" : @"NO";
        }
        NSString *lastRotation = @"Never";
        if (rtrUser.credentials.lastTokenRotationDate) {
            NSString *iso = SFSDKISO8601StringFromDate(rtrUser.credentials.lastTokenRotationDate);
            if (iso.length > 0) {
                lastRotation = iso;
            }
        }
        [devInfos addObjectsFromArray:@[
            @"RTR Active", rtrActive,
            @"Last Rotation", lastRotation
        ]];
    }

    // section:App Attestation — app attestation observability
    [devInfos addObject:@"section:App Attestation"];
    {
        SFUserAccount *aaUser = [SFUserAccountManager sharedInstance].currentUser;
        BOOL attestationEnabled = [SFUserAccountManager sharedInstance].appAttestationEnabled;
        NSString *aaFeatureFlag;
        if (!aaUser) {
            aaFeatureFlag = @"N/A";
        } else {
            NSSet<NSString *> *features = [SFSDKAppFeatureMarkers appFeaturesForUser:aaUser];
            aaFeatureFlag = [features containsObject:kSFAppFeatureAppAttestation] ? @"YES" : @"NO";
        }
        [devInfos addObjectsFromArray:@[
            @"Attestation Enabled", attestationEnabled ? @"YES" : @"NO",
            @"Used in Last Auth", aaFeatureFlag
        ]];
    }

    return devInfos;
}

- (NSString *) accessTokenExpiration {
    SFOAuthCredentials* creds = [SFUserAccountManager sharedInstance].currentUser.credentials;
    NSString* expiration = @"Unknown";
    
    if ([creds.tokenFormat isEqualToString:@"jwt"]) {
        SFSDKJwtAccessToken* jwtAccessToken = [[SFSDKJwtAccessToken alloc] initWithJwt:creds.accessToken error:nil];
        if (jwtAccessToken) {
            NSDate* expirationDate = jwtAccessToken.expirationDate;
            if (expirationDate) {
                NSDateFormatter *dateFormatter = [[NSDateFormatter alloc] init];
                [dateFormatter setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
                expiration = [dateFormatter stringFromDate:expirationDate];
            }
        }
    }
    
    return expiration;
}

- (NSString*) userToString:(SFUserAccount*)user {
    return user.idData.username != nil ? user.idData.username : @"";
}

- (NSString*) scopesToString:(SFUserAccount*)user {
    return user.credentials.scopes != nil ? [user.credentials.scopes componentsJoinedByString:@" "] : @"";
}

- (NSString*) usersToString:(NSArray<SFUserAccount*>*)userAccounts {
    if (userAccounts == nil) {
        return @"";
    }
    NSMutableArray* usernames = [NSMutableArray new];
    for (SFUserAccount *userAccount in userAccounts) {
        [usernames addObject:[self userToString:userAccount]];
    }
    return [usernames componentsJoinedByString:@", "];
}

- (NSArray*) dictToDevInfos:(NSDictionary*)dict {
    if (dict == nil) {
        return @[];
    }
    NSMutableArray * devInfos = [NSMutableArray new];
    [dict enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        [devInfos addObject:key];
        [devInfos addObject:[[NSString stringWithFormat:@"%@", obj] stringByReplacingOccurrencesOfString:@"\n" withString:@""]];
    }];
    return devInfos;
}

#pragma mark - Private methods

- (void)configureManagedSettings
{
    if ([SFManagedPreferences sharedPreferences].requireCertificateAuthentication) {
        [SFUserAccountManager sharedInstance].useBrowserAuth = YES;
    }
    
    if ([SFManagedPreferences sharedPreferences].connectedAppId.length > 0) {
        self.appConfig.remoteAccessConsumerKey = [SFManagedPreferences sharedPreferences].connectedAppId;
    }
    
    if ([SFManagedPreferences sharedPreferences].connectedAppCallbackUri.length > 0) {
        self.appConfig.oauthRedirectURI = [SFManagedPreferences sharedPreferences].connectedAppCallbackUri;
    }
    
    SFSDK_USE_DEPRECATED_BEGIN
    if ([SFManagedPreferences sharedPreferences].idpAppURLScheme) {
        self.idpAppURIScheme = [SFManagedPreferences sharedPreferences].idpAppURLScheme;
    }
    SFSDK_USE_DEPRECATED_END
}

- (void)setupServiceConfiguration
{
    [SFUserAccountManager sharedInstance].oauthClientId = self.appConfig.remoteAccessConsumerKey;
    [SFUserAccountManager sharedInstance].oauthCompletionUrl = self.appConfig.oauthRedirectURI;
    [SFUserAccountManager sharedInstance].scopes = self.appConfig.oauthScopes;
}

- (void)handleAppForeground:(NSNotification *)notification
{
    [SFSDKSalesforceSDKUpgradeManager upgrade];
    [[SFScreenLockManagerInternal shared] handleAppForeground];
    [[SFBiometricAuthenticationManagerInternal shared] handleAppForeground];
}

- (void)handleAppBackground:(NSNotification *)notification
{
    [SFSDKCoreLogger d:[self class] format:@"App is entering the background."];
    [self clearClipboard];
}

- (void)handleAppTerminate:(NSNotification *)notification { }

- (void)handleSceneWillEnterForeground:(NSNotification *)notification {
    UIScene *scene = [self sceneFromNotification:notification];
    NSString *sceneId = scene.session.persistentIdentifier;
    [SFSDKCoreLogger d:[self class] format:@"Scene %@ is entering foreground.", sceneId];

    // Using this to dismiss snapshot for screen mirroring
    if (scene.session.role == UIWindowSceneSessionRoleExternalDisplayNonInteractive) {
        @try {
            [self dismissSnapshot:scene completion:nil];
        }
        
        @catch (NSException *exception) {
            [SFSDKCoreLogger w:[self class] format:@"Exception thrown while removing security snapshot view for scene %@: '%@'. Will continue to resume scene.", sceneId, [exception reason]];
        }
    }
}

- (void)handleSceneDidActivate:(NSNotification *)notification {
    UIScene *scene = [self sceneFromNotification:notification];
    NSString *sceneId = scene.session.persistentIdentifier;
    [SFSDKCoreLogger d:[self class] format:@"Scene %@ is resuming active state.", sceneId];

    @try {
        [self dismissSnapshot:scene completion:nil];
    }
    @catch (NSException *exception) {
        [SFSDKCoreLogger w:[self class] format:@"Exception thrown while removing security snapshot view for scene %@: '%@'. Will continue to resume scene.", sceneId, [exception reason]];
    }
}

- (void)handleSceneWillConnect:(NSNotification *)notification {
    UIScene *scene = [self sceneFromNotification:notification];
    if (scene.activationState == UISceneActivationStateBackground) {
        SFSDKWindowContainer *activeWindow = [[SFSDKWindowManager sharedManager] activeWindow:scene];
        if ([activeWindow isAuthWindow] || [activeWindow isScreenLockWindow]) {
            return;
        }
        [self presentSnapshot:scene];
    }
}

- (void)handleSceneDidEnterBackground:(NSNotification *)notification {
    UIScene *scene = [self sceneFromNotification:notification];
    NSString *sceneId = scene.session.persistentIdentifier;

    [SFSDKCoreLogger d:[self class] format:@"Scene %@ is entering background.", sceneId];

    // Don't present snapshot during advanced authentication or Screen Lock Presentation
    // ==============================================================================
    // During advanced authentication, application is briefly backgrounded then foregrounded
    // The ASWebAuthenticationSession's view controller is pushed into the key window
    // If we make the snapshot window the active window now, that's where the ASWebAuthenticationSession's view controller will end up
    // Then when the application is foregrounded and the snapshot window is dismissed, we will lose the ASWebAuthenticationSession
    SFSDKWindowContainer *activeWindow = [[SFSDKWindowManager sharedManager] activeWindow:scene];
    if ([activeWindow isAuthWindow] || [activeWindow isScreenLockWindow]) {
        return;
    }

    // Set up snapshot security view, if it's configured.
    @try {
        #if !TARGET_OS_VISION
        [self presentSnapshot:scene];
        #endif
    }
    @catch (NSException *exception) {
        [SFSDKCoreLogger w:[self class] format:@"Exception thrown while setting up security snapshot view for scene %@: '%@'. Continuing background.", sceneId, [exception reason]];
    }
}

- (void)handleSceneDidDisconnect:(NSNotification *)notification {
    UIScene *scene = [self sceneFromNotification:notification];
    [self.snapshotViewControllers removeObject:scene.session.persistentIdentifier];
}

- (UIScene *)sceneFromNotification:(NSNotification *)notification {
    id object = notification.object;
    if ([object isKindOfClass:[UIScene class]]) {
        return object;
    } else {
        [SFSDKCoreLogger w:[self class] message:@"Unable to derive scene from notification, using default"];
        return [[SFSDKWindowManager sharedManager] defaultScene];
    }
}

- (void)handleAuthCompleted:(NSNotification *)notification { }

- (void)handleIDPInitiatedAuthCompleted:(NSNotification *)notification
{
    NSDictionary *userInfo = notification.userInfo;
    SFUserAccount *userAccount = userInfo[kSFNotificationUserInfoAccountKey];
    [[SFUserAccountManager sharedInstance] switchToUser:userAccount];
}

- (void)handleIDPUserAddCompleted:(NSNotification *)notification
{
    NSDictionary *userInfo = notification.userInfo;
    SFUserAccount *userAccount = userInfo[kSFNotificationUserInfoAccountKey];
    // this is the only user context in the idp app.
    if ([userAccount isEqual:[SFUserAccountManager sharedInstance].currentUser]) {
        [[SFUserAccountManager sharedInstance] switchToUser:userAccount];
    }
}
- (void)handleUserWillLogout:(NSNotification *)notification {
    SFUserAccount *user = notification.userInfo[kSFNotificationUserInfoAccountKey];
    [SFSDKKeyValueEncryptedFileStore removeAllStoresForUser:user];
    [[SFBiometricAuthenticationManagerInternal shared] cleanupWithUser:user];
}

- (void)handlePostLogout
{
    [[SFScreenLockManagerInternal shared] checkForScreenLockUsers];
}
    
- (BOOL)isSnapshotPresented:(UIScene *)scene {
    return [[[SFSDKWindowManager sharedManager] snapshotWindow:scene] isEnabled];
}

- (void)presentSnapshot:(UIScene *)scene {
    if (!_useSnapshotView) {
        return;
    }
    NSString *sceneId = scene.session.persistentIdentifier;
    [SFSDKCoreLogger d:[self class] format:@"Scene %@ is trying to present snapshot.", sceneId];
    // Try to retrieve a custom snapshot view controller
    UIViewController* customSnapshotViewController = nil;
    if (self.snapshotViewControllerCreationAction) {
        customSnapshotViewController = self.snapshotViewControllerCreationAction();
    }
    
    // Custom snapshot view controller provided
    if (customSnapshotViewController) {
        _snapshotViewControllers[sceneId] = customSnapshotViewController;
    }
    // No custom snapshot view controller provided
    else {
        _snapshotViewControllers[sceneId] = [[SnapshotViewController alloc] initWithNibName:nil bundle:nil];
    }
    _snapshotViewControllers[sceneId].modalPresentationStyle = UIModalPresentationFullScreen;
    // Presentation
    SFSDKWindowContainer *snapshotWindow = [[SFSDKWindowManager sharedManager] snapshotWindow:scene];
    __weak typeof (self) weakSelf = self;
    [snapshotWindow presentWindowAnimated:NO withCompletion:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf.snapshotPresentationAction && strongSelf.snapshotDismissalAction) {
            strongSelf.snapshotPresentationAction(strongSelf.snapshotViewControllers[sceneId]);
        } else {
            [snapshotWindow.viewController presentViewController:strongSelf.snapshotViewControllers[sceneId] animated:NO completion:nil];
        }
    }];
}

- (void)dismissSnapshot:(UIScene *)scene completion:(void (^ __nullable)(void))completion {
    if ([self isSnapshotPresented:scene]) {
        if (self.snapshotPresentationAction && self.snapshotDismissalAction) {
            self.snapshotDismissalAction(self.snapshotViewControllers[scene.session.persistentIdentifier]);
        } else {
            SFSDKWindowContainer *snapshotWindow = [[SFSDKWindowManager sharedManager] snapshotWindow:scene];
            [snapshotWindow.viewController dismissViewControllerAnimated:NO completion:^{
                [snapshotWindow dismissWindowAnimated:NO withCompletion:^{
                    if (completion) {
                        completion();
                    }
                }];
            }];
        }
    }
}

- (void)clearClipboard
{
    if ([SFManagedPreferences sharedPreferences].clearClipboardOnBackground) {
        [SFSDKCoreLogger i:[self class] format:@"%@: Clearing clipboard on app background.", NSStringFromSelector(_cmd)];
        [SalesforceSDKManager generalPasteboard].strings = @[ ];
        [SalesforceSDKManager generalPasteboard].URLs = @[ ];
        [SalesforceSDKManager generalPasteboard].images = @[ ];
        [SalesforceSDKManager generalPasteboard].colors = @[ ];
        [SalesforceSDKManager sdkNamedPasteboard].strings = @[ ];
        [SalesforceSDKManager sdkNamedPasteboard].URLs = @[ ];
        [SalesforceSDKManager sdkNamedPasteboard].images = @[ ];
        [SalesforceSDKManager sdkNamedPasteboard].colors = @[ ];
    }
}

- (NSString *)userAgentString:(NSString *)qualifier forUser:(SFUserAccount *)user {
    return [self userAgentString:qualifier forUser:user resolveCurrentUser:YES];
}

- (NSString *)userAgentString:(NSString *)qualifier forUser:(SFUserAccount *)user resolveCurrentUser:(BOOL)resolveCurrentUser {
    NSString *sdkUserAgent = [self sdkUserAgentString:qualifier forUser:user resolveCurrentUser:resolveCurrentUser];
    NSString *webViewUserAgent = [self.webViewUserAgent stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Only append the WebView user agent when there is one, so the header never ends with a trailing space
    // (some identity providers, e.g. PingFederate 13, reject it).
    return webViewUserAgent.length > 0
        ? [NSString stringWithFormat:@"%@ %@", sdkUserAgent, webViewUserAgent]
        : sdkUserAgent;
}

// The SDK's own user agent string — SDK version, device/app info, app type, and ftr_ markers —
// without the WebView user agent that -userAgentString:forUser: appends as a trailing component.
// Used where the WebView UA is not wanted, e.g. the `sdkInfo` OAuth authorize param, which is only
// meant to identify the SDK itself (the native browser's own UA is captured separately server-side).
- (NSString *)sdkUserAgentString:(NSString *)qualifier forUser:(SFUserAccount *)user {
    return [self sdkUserAgentString:qualifier forUser:user resolveCurrentUser:YES];
}

- (NSString *)sdkUserAgentString:(NSString *)qualifier forUser:(SFUserAccount *)user resolveCurrentUser:(BOOL)resolveCurrentUser {
    SFUserAccount *resolvedUser = user;
    if (!resolvedUser && resolveCurrentUser) {
        resolvedUser = [SFUserAccountManager sharedInstance].currentUser;
    }
    UIDevice *curDevice = [UIDevice currentDevice];
    NSString *appName = [SalesforceSDKManager appName];
    NSString *prodAppVersion = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"];
    NSString *buildNumber = [[NSBundle mainBundle] infoDictionary][(NSString*)kCFBundleVersionKey];
    NSString *appVersion = [NSString stringWithFormat:@"%@(%@)", prodAppVersion, buildNumber];
    NSString *appTypeStr = [self getAppTypeAsString];
    NSString *ftr = [[[SFSDKAppFeatureMarkers appFeaturesForUser:resolvedUser].allObjects
                      sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]
                     componentsJoinedByString:@"."];
    return [NSString stringWithFormat:
            @"SalesforceMobileSDK/%@ %@/%@ (%@) %@/%@ %@%@ uid_%@ ftr_%@",
            SALESFORCE_SDK_VERSION,
            [curDevice systemName],
            [curDevice systemVersion],
            [curDevice model],
            appName,
            appVersion,
            appTypeStr,
            (qualifier != nil ? qualifier : @""),
            uid,
            ftr];
}

- (SFSDKUserAgentCreationBlock)defaultUserAgentString {
    __weak typeof(self) weakSelf = self;
    return ^NSString *(NSString *qualifier) {
        return [weakSelf userAgentString:qualifier forUser:nil];
    };
}

- (void)hydratePerUserFeatureFlags {
    NSArray *allUsers = [[SFUserAccountManager sharedInstance] allUserAccounts];
    for (SFUserAccount *account in allUsers) {
        if (account.persistedFeatureFlags.count > 0) {
            [SFSDKAppFeatureMarkers loadPersistedFeatures:account.persistedFeatureFlags forUser:account];
        }
    }
}

- (void)computeWebViewUserAgent {
    static dispatch_once_t onceToken;
    __weak typeof(self) weakSelf = self;
    dispatch_once_on_main_thread(&onceToken, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        strongSelf.webView = [[WKWebView alloc] initWithFrame:CGRectZero];
        [strongSelf.webView loadHTMLString:@"<html></html>" baseURL:nil];
        [strongSelf.webView evaluateJavaScript:@"navigator.userAgent" completionHandler:^(id __nullable userAgent, NSError * __nullable error) {
            strongSelf.webViewUserAgent = userAgent;
            strongSelf.webView = nil;
        }];
    });
}

- (void)setWebViewUserAgent:(NSString *)webViewUserAgent {
    _webViewUserAgent = webViewUserAgent;
    
    NSUserDefaults *standardUserDefaults = [NSUserDefaults msdkUserDefaults];
    [standardUserDefaults setObject:webViewUserAgent forKey:kWebViewUserAgentKey];
    [standardUserDefaults synchronize];
}

- (NSString *)webViewUserAgent {
    if (_webViewUserAgent) {
        return _webViewUserAgent;
    } else {
        return [[NSUserDefaults msdkUserDefaults] stringForKey:kWebViewUserAgentKey];
    }
}

void dispatch_once_on_main_thread(dispatch_once_t *predicate, dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        dispatch_once(predicate, block);
    } else {
        if (DISPATCH_EXPECT(*predicate == 0L, NO)) {
            dispatch_sync(dispatch_get_main_queue(), ^{
                dispatch_once(predicate, block);
            });
        }
    }
}

- (NSString *)getAppTypeAsString {
    return SFAppTypeGetDescription(self.appType);
}

- (void)setURLCacheType:(SFURLCacheType)URLCacheType {
    if (_URLCacheType != URLCacheType) {
        _URLCacheType = URLCacheType;
        [NSURLCache.sharedURLCache removeAllCachedResponses];
        NSURLCache *cache;
        switch (URLCacheType) {
            case kSFURLCacheTypeEncrypted:
                cache = [[SFSDKEncryptedURLCache alloc] initWithMemoryCapacity:kDefaultCacheMemoryCapacity diskCapacity:kDefaultCacheDiskCapacity directoryURL:nil];
                break;
            case kSFURLCacheTypeNull:
                cache = [[SFSDKNullURLCache alloc] initWithMemoryCapacity:kDefaultCacheMemoryCapacity diskCapacity:kDefaultCacheDiskCapacity directoryURL:nil];
                break;
            case kSFURLCacheTypeStandard:
                cache = [[NSURLCache alloc] initWithMemoryCapacity:kDefaultCacheMemoryCapacity diskCapacity:kDefaultCacheDiskCapacity directoryURL:nil];
                break;
        }
        [NSURLCache setSharedURLCache:cache];
    }
}

- (NSString*) safeJoin:(NSArray*)array separator:(NSString*)separator {
    return array ? [array componentsJoinedByString:separator] : @"";
}


#pragma mark - SFUserAccountManagerDelegate
- (void)handleUserDidLogout:(NSNotification *)notification {
    [self.sdkManagerFlow handlePostLogout];
}

- (void)userAccountManager:(SFUserAccountManager *)userAccountManager
         didSwitchFromUser:(SFUserAccount *)fromUser
                    toUser:(SFUserAccount *)toUser
{ }

#pragma mark - ScreenLock

- (void)screenLockFlowWillBegin:(NSNotification *)notification { }

- (void)screenLockFlowDidComplete:(NSNotification *)notification { }

- (void)biometricAuthenticationFlowWillBegin:(NSNotification *)notification { }

- (void)biometricAuthenticationFlowDidComplete:(NSNotification *)notification { }

- (id <SFBiometricAuthenticationManager>)biometricAuthenticationManager {
    return [SFBiometricAuthenticationManagerInternal shared];
}

- (id <SFScreenLockManager>)screenLockManager {
    return [SFScreenLockManagerInternal shared];
}

#pragma mark - Runtime App Config (aka Bootconfig) Override

- (void) appConfigForLoginHost:(nullable NSString *)loginHost callback:(nonnull void (^)(SFSDKAppConfig * _Nullable))callback {
    if (self.appConfigRuntimeSelectorBlock) {
        self.appConfigRuntimeSelectorBlock(loginHost, ^(SFSDKAppConfig *config) {
            // Fall back to default appConfig if the selector block returns nil
            callback(config ?: self.appConfig);
        });
    } else {
        callback(self.appConfig);
    }
}

#pragma mark - Request Authentication Override

- (BOOL)shouldUseUiSidBearerForPath:(NSString *)path {
    SFSDKShouldUseUiSidBearerForPathBlock policy = self.shouldUseUiSidBearerForPathBlock;
    if (policy) {
        return policy(path);
    }
    return NO;
}

#pragma mark - Native Login

- (id <SFNativeLoginManager>)useNativeLoginWithConsumerKey:(nonnull NSString *)consumerKey
                                               callbackUrl:(nonnull NSString *)callbackUrl
                                              communityUrl:(nonnull NSString *)communityUrl
                                 nativeLoginViewController:(nonnull UIViewController *)nativeLoginViewController
                                                     scene:(nullable UIScene *)scene {
    return [self useNativeLoginWithConsumerKey:consumerKey
                                   callbackUrl:callbackUrl
                                  communityUrl:communityUrl
                            reCaptchaSiteKeyId:nil
                          googleCloudProjectId:nil
                         isReCaptchaEnterprise:NO
                     nativeLoginViewController:nativeLoginViewController
                                         scene:scene];
}

- (id <SFNativeLoginManager>)useNativeLoginWithConsumerKey:(nonnull NSString *)consumerKey
                                               callbackUrl:(nonnull NSString *)callbackUrl
                                              communityUrl:(nonnull NSString *)communityUrl
                                        reCaptchaSiteKeyId:(nullable NSString *)reCaptchaSiteKeyId
                                      googleCloudProjectId:(nullable NSString *)googleCloudProjectId
                                     isReCaptchaEnterprise:(BOOL)isReCaptchaEnterprise
                                 nativeLoginViewController:(nonnull UIViewController *)nativeLoginViewController
                                                     scene:(nullable UIScene *)scene {
    // The app's own native login always wins over the debug Native Login mode.
    [self deactivateDebugNativeLogin];
    self.appRegisteredNativeLogin = YES;
    return [self registerNativeLoginWithConsumerKey:consumerKey
                                        callbackUrl:callbackUrl
                                       communityUrl:communityUrl
                                 reCaptchaSiteKeyId:reCaptchaSiteKeyId
                               googleCloudProjectId:googleCloudProjectId
                              isReCaptchaEnterprise:isReCaptchaEnterprise
                          nativeLoginViewController:nativeLoginViewController
                                              scene:scene];
}

- (SFNativeLoginManagerInternal *)registerNativeLoginWithConsumerKey:(nonnull NSString *)consumerKey
                                                         callbackUrl:(nonnull NSString *)callbackUrl
                                                        communityUrl:(nonnull NSString *)communityUrl
                                                  reCaptchaSiteKeyId:(nullable NSString *)reCaptchaSiteKeyId
                                                googleCloudProjectId:(nullable NSString *)googleCloudProjectId
                                               isReCaptchaEnterprise:(BOOL)isReCaptchaEnterprise
                                           nativeLoginViewController:(nonnull UIViewController *)nativeLoginViewController
                                                               scene:(nullable UIScene *)scene {
    [SFSDKAppFeatureMarkers registerAppFeature:kSFAppFeatureNativeLogin];
    NSString *key = scene ? scene.session.persistentIdentifier : kSFDefaultNativeLoginViewControllerKey;
    [_nativeLoginViewControllers setObject:nativeLoginViewController forKey:key];
    
    nativeLogin = [[SFNativeLoginManagerInternal alloc]
                   initWithClientId:consumerKey
                   redirectUri:callbackUrl
                   loginUrl:communityUrl
                   reCaptchaSiteKeyId:reCaptchaSiteKeyId
                   googleCloudProjectId:googleCloudProjectId
                   isReCaptchaEnterprise:isReCaptchaEnterprise
                   scene:scene];
    [SFUserAccountManager sharedInstance].nativeLoginEnabled = true;
    
    return nativeLogin;
}

- (void)applyDebugNativeLoginSettings {
    if (self.appRegisteredNativeLogin) {
        return;
    }
    SFSDKNativeLoginDebugSettings *settings = [SFSDKNativeLoginDebugSettings shared];
    if (settings.isAvailable && settings.isNativeLoginActive) {
        // A fresh form per authentication, so no state carries over from a previous attempt.
        SFNativeLoginManagerInternal *manager = [self registerNativeLoginWithConsumerKey:settings.nativeConsumerKey
                                                                             callbackUrl:settings.nativeRedirectUri
                                                                            communityUrl:settings.nativeCommunityUrl
                                                                      reCaptchaSiteKeyId:nil
                                                                    googleCloudProjectId:nil
                                                                   isReCaptchaEnterprise:NO
                                                               nativeLoginViewController:[SFSDKDebugNativeLoginViewController new]
                                                                                   scene:nil];
        manager.useHybridAuthenticationOverride = @(settings.nativeUseHybridFlow);
        _debugNativeLoginActive = YES;
    } else {
        [self deactivateDebugNativeLogin];
    }
}

- (void)deactivateDebugNativeLogin {
    if (!_debugNativeLoginActive) {
        return;
    }
    _debugNativeLoginActive = NO;
    [_nativeLoginViewControllers removeAllObjects];
    nativeLogin = nil;
    [SFUserAccountManager sharedInstance].nativeLoginEnabled = NO;
    [SFSDKAppFeatureMarkers unregisterAppFeature:kSFAppFeatureNativeLogin];
}

- (id <SFNativeLoginManager>)nativeLoginManager {
    if (nativeLogin == nil) {
        [[SFSDKCoreLogger defaultLogger] e:[self class] message:@"You must call 'useNativeLogin' to create the Native Login Manager instance before retrieving it."];
    }
    
    return nativeLogin;
}
    
@end

NSString *SFAppTypeGetDescription(SFAppType appType){
    NSString* appTypeStr;
    switch (appType) {
            case kSFAppTypeNative: appTypeStr = kSFMobileSDKNativeDesignator; break;
            case kSFAppTypeHybrid: appTypeStr = kSFMobileSDKHybridDesignator; break;
            case kSFAppTypeReactNative: appTypeStr = kSFMobileSDKReactNativeDesignator; break;
            case kSFAppTypeNativeSwift: appTypeStr = kSFMobileSDKNativeSwiftDesignator; break;
    }
    return appTypeStr;
}
