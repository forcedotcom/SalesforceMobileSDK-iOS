//
//  Use this file to import your target's public headers that you would like to expose to Swift.
//
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <SalesforceSDKCommon/SFLogger.h>
#import "SFSDKLogoutBlocker.h"
#import "SFSDKAuthRequest.h"
#import "SFSDKAuthSession.h"
#import "SFOAuthCoordinator+Internal.h"
#import "SFUserAccountManager+Internal.h"
#import "SalesforceSDKManager+Internal.h"
#import "SFSDKAppFeatureMarkers.h"
#import "SFOAuthCredentials+Internal.h"
#import "SFSDKOAuth2.h"
#import "SFLoginViewController.h"
#import "SFNetwork+Internal.h"

// Exposes the private `+clearAllComponents` selector so SFSDKDPoPTests can flush
// cached per-component loggers and force them to re-bind to a freshly installed
// SFLogReceiverFactory. See SFLogger.m.
@interface SFLogger (DPoPTestSupport)
+ (void)clearAllComponents;
@end

@interface SFOAuthCoordinator (LightningURLTesting)
- (void)handleResponse:(SFSDKOAuthTokenEndpointResponse *)response;
@end

@interface SFOAuthCoordinator (FrontdoorBridgeTesting)
- (void)loadWebViewWithUrlString:(NSString *)urlString cookie:(BOOL)enableCookie;
- (void)exchangeApprovalCodeWithAttestation:(nullable NSString *)attestation;
@end

@interface SFLoginViewController (LoginForAdminTesting)
/// Predicate that controls visibility of the "Login for Admin" entry in the
/// settings menu. Returns NO during phase 1 of Welcome Discovery (a discovery
/// host whose coordinator has not yet observed a custom domain update).
+ (BOOL)shouldShowLoginForAdminForSession:(nullable SFSDKAuthSession *)session;
@end

@interface SFSDKOAuthTokenEndpointResponse (Testing)
- (instancetype)initWithDictionary:(NSDictionary *)nvPairs parseAdditionalFields:(NSArray<NSString *> *)additionalOAuthParameterKeys;
@end

/// Exposes private browser-login telemetry helpers for unit testing.
@interface SFUserAccountManager (BrowserLoginTelemetryTesting)
- (nullable NSString *)computeBMarkerForAuthSession:(nonnull SFSDKAuthSession *)authSession completedAuthType:(SFOAuthType)completedAuthType;
- (nullable NSString *)computeLMarkerForDomain:(nullable NSString *)domain usedWelcomeDiscovery:(BOOL)usedWelcomeDiscovery;
@end

/// Exposes the private auth request builders used by the debug Native Login routing.
@interface SFUserAccountManager (DebugNativeLoginTesting)
- (nonnull SFSDKAuthRequest *)nativeLoginAuthRequest;
- (nonnull SFSDKAuthRequest *)authRequestAfterLoginOptionsChangeForSession:(nonnull SFSDKAuthSession *)session;
@end

// Tests supply Salesforce token responses while retaining SDK request/parsing
// code.
/*
 TEMPORARY REVIEW WALKTHROUGH: Let Swift tests replace only the Salesforce
 token-response transport
 These declarations expose the existing send method so controlled tests can
 supply response bytes while retaining SDK OAuth request construction and
 parsing. No genuine Salesforce token request is sent. This is intended for
 testing purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
@interface SFSDKOAuth2 (SalesforceAppAttestationTransportTesting)
/// Sends a Salesforce OAuth token request through the transport exposed to
/// Swift tests.
///
/// - Parameter request: Mutable HTTP request for the Salesforce OAuth token
/// endpoint.
/// - Parameter endpoint: SDK token-endpoint request containing the
/// corresponding OAuth operation details.
/// - Parameter retry: Whether the token-request transport may retry an
/// applicable DPoP nonce challenge.
/// - Parameter completion: Callback receiving the token-response data, URL
/// response and any transport error.
///
/// This is intended for testing purposes only.
- (void)sendTokenEndpointRequest:(NSMutableURLRequest * _Nonnull)request
              forEndpointRequest:(SFSDKOAuthTokenEndpointRequest * _Nonnull)endpoint
           retryOnNonceChallenge:(BOOL)retry
               dataResponseBlock:(void (^ _Nonnull)(NSData * _Nonnull, NSURLResponse * _Nonnull, NSError * _Nullable))completion
    NS_SWIFT_NAME(sendAppAttestationTestTokenRequest(_:endpoint:retry:completion:));
@end

/*
 TEMPORARY REVIEW WALKTHROUGH: Let Swift tests supply local Resources responses
 and clean up their sessions
 The existing REST methods let tests use a session handled entirely by a local
 URLProtocol while retaining production code that builds Resources requests and
 adds their Authorization header. Network identifiers let each test remove its
 own sessions afterwards. This is intended for testing purposes only.
 END TEMPORARY REVIEW WALKTHROUGH
 */
@interface SFRestAPI (SalesforceAppAttestationTransportTesting)
/// Creates a REST client for the supplied Mobile SDK user account.
///
/// - Parameter user: Mobile SDK user account associated with the REST client.
///
/// This is intended for testing purposes only.
- (nonnull instancetype)initWithUser:(nonnull SFUserAccount *)user NS_SWIFT_NAME(init(appAttestationTestUser:));

/// Returns the SFNetwork instance for the supplied REST request.
///
/// - Parameter request: Salesforce REST request whose network transport is
/// being selected.
///
/// - Returns: The SFNetwork transport for the supplied Salesforce REST
/// request.
///
/// This is intended for testing purposes only.
- (nonnull SFNetwork *)networkForRequest:(nonnull SFRestRequest *)request
    NS_SWIFT_NAME(appAttestationTestNetwork(for:));

/// Returns the SFNetwork instance for the supplied REST request and network-
/// session identifier.
///
/// - Parameter request: Salesforce REST request whose network transport is
/// being selected.
/// - Parameter identifier: Network-session identifier used to select the REST
/// request transport; this is distinct from a Mobile SDK credential-set
/// identifier.
///
/// - Returns: The SFNetwork transport for the supplied Salesforce REST request
/// and network-session identifier.
///
/// This is intended for testing purposes only.
- (nonnull SFNetwork *)networkForRequest:(nonnull SFRestRequest *)request identifier:(nonnull NSString *)identifier
    NS_SWIFT_NAME(appAttestationTestNetwork(for:identifier:));
@end
