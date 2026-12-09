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

#import <SalesforceSDKCommon/SFJsonUtils.h>
#import <SalesforceSDKCommon/SFSDKSafeMutableDictionary.h>
#import "SFSDKOAuth2.h"
#import "SFSDKOAuth2+Internal.h"
#import "SFRestAPI+Internal.h"
#import "SFRestRequest+Internal.h"
#import "SFNetwork+Internal.h"
#import "SFSDKWebUtils.h"
#import "SalesforceSDKManager.h"
#import "SFSDKEventBuilderHelper.h"
#import "SFSDKTokenRefreshCoordinator.h"
#import "NSString+SFAdditions.h"
#import "SFSDKCompositeRequest.h"
#import "SFSDKBatchRequest.h"
#import "SFFormatUtils.h"
#import "SFLoginViewController.h"
#import <SalesforceSDKCore/SalesforceSDKCore-Swift.h>

NSString* const kSFRestDefaultAPIVersion = @"v66.0";
NSString* const kSFRestIfUnmodifiedSince = @"If-Unmodified-Since";
NSString* const kSFRestErrorDomain = @"com.salesforce.RestAPI.ErrorDomain";
NSString* const kSFDefaultContentType = @"application/json";
NSInteger const kSFRestErrorCode = 999;
NSInteger const kSFRestSOQLMinBatchSize = 200;
NSInteger const kSFRestSOQLMaxBatchSize = 2000;
NSInteger const kSFRestSOQLDefaultBatchSize = 2000;
NSString* const kSFRestQueryOptions = @"Sforce-Query-Options";
NSInteger const kSFRestCollectionRetrieveMaxSize = 2000;



static BOOL kIsTestRun;
static SFSDKSafeMutableDictionary *sfRestApiList = nil;

@interface SFRestAPI ()

@property (readwrite, assign) BOOL refreshCycleActive;
@property (nonatomic, strong, readwrite) SFUserAccount *user;

- (BOOL)performIfCurrentDataTask:(NSURLSessionDataTask *)dataTask
                      forRequest:(SFRestRequest *)request
                          action:(nullable dispatch_block_t)action;
- (void)startAuthenticationRefreshForRequest:(SFRestRequest *)request
                                    response:(NSURLResponse *)response;

@end

@implementation SFRestAPI

@synthesize apiVersion = _apiVersion;
@synthesize activeRequests = _activeRequests;

__strong static NSDateFormatter *httpDateFormatter = nil;

+ (void) initialize {
    if (self == [SFRestAPI class]) {
        httpDateFormatter = [NSDateFormatter new];
        httpDateFormatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        httpDateFormatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        httpDateFormatter.dateFormat = @"EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'";
    }
}

#pragma mark - init/setup

- (id)initWithUser:(SFUserAccount *)user {
    self = [super init];
    if (self) {
        self.user = user;
        _activeRequests = [SFSDKSafeMutableSet setWithCapacity:10];
        self.apiVersion = kSFRestDefaultAPIVersion;
        self.refreshCycleActive = NO;
        self.requiresAuthentication = (user != nil && user.credentials.accessToken != nil);
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleUserDidLogout:)  name:kSFNotificationUserDidLogout object:nil];
    }
    return self;
}

#pragma mark - Cleanup / cancel all

- (void)cleanup {
    NSMutableArray<NSURLSessionDataTask *> *tasksToCancel = [NSMutableArray new];
    NSMutableArray *failureBlocks = [NSMutableArray new];
    NSError *logoutError = [NSError errorWithDomain:kSFRestErrorDomain
                                                code:kSFRestErrorCode
                                            userInfo:@{NSLocalizedDescriptionKey: @"User logged out"}];

    @synchronized (self) {
        NSSet *pendingRequests = [self.activeRequests asSet];
        for (SFRestRequest *request in pendingRequests) {
            // Nil sessionDataTask BEFORE cancelling: the network callback
            // ignores responses where dataTask != request.sessionDataTask,
            // so clearing this ensures the cancellation callback won't
            // double-deliver failureBlock.
            NSURLSessionDataTask *oldTask = request.sessionDataTask;
            request.sessionDataTask = nil;
            if (oldTask) {
                [tasksToCancel addObject:oldTask];
            }
            if (request.failureBlock) {
                [failureBlocks addObject:[request.failureBlock copy]];
            }
        }
        [self.activeRequests removeAllObjects];
        self.refreshCycleActive = NO;
    }

    // Cancellation and client callbacks may synchronously call back into SFRestAPI.
    // Keep them outside the state lock after every request has been invalidated.
    for (NSURLSessionDataTask *task in tasksToCancel) {
        [task cancel];
    }
    for (SFRestRequestFailBlock failureBlock in failureBlocks) {
        failureBlock(nil, logoutError, nil);
    }
}

- (void)cancelAllRequests {
    [self.activeRequests enumerateObjectsUsingBlock:^(id obj, BOOL *stop) {
        SFRestRequest *request = obj;
        [request cancel];
    }];
    [self.activeRequests removeAllObjects];
}

#pragma mark - singleton
static dispatch_once_t pred;

// Test-only seam. Invoked immediately before +sharedInstanceWithUser: resolves the
// current user (and thus before it enters the SFRestAPI class monitor). Lets a test
// pause a thread exactly at the class-monitor/currentUser boundary to deterministically
// drive the multi-user logout/login lock-ordering regression. Always nil in production.
static void (^sfCurrentUserResolutionHookForTesting)(void) = nil;

+ (void (^)(void))currentUserResolutionHookForTesting {
    return sfCurrentUserResolutionHookForTesting;
}

+ (void)setCurrentUserResolutionHookForTesting:(void (^)(void))hook {
    sfCurrentUserResolutionHookForTesting = [hook copy];
}

+ (SFRestAPI *)sharedGlobalInstance {
    dispatch_once(&pred, ^{
        sfRestApiList = [[SFSDKSafeMutableDictionary alloc] init];
    });
    @synchronized ([SFRestAPI class]) {
        NSString *key = SFKeyForGlobalScope();
        id sfRestApi = [sfRestApiList objectForKey:key];
        if (!sfRestApi) {
            sfRestApi = [[SFRestAPI alloc] initWithUser:nil];
            [sfRestApiList setObject:sfRestApi forKey:key];
        }
        return sfRestApi;
   }
}

+ (SFRestAPI *)sharedInstance {
    return [SFRestAPI sharedInstanceWithUser:[SFUserAccountManager sharedInstance].currentUser];
}

+ (SFRestAPI *)sharedInstanceWithUser:(SFUserAccount *)user {
    dispatch_once(&pred, ^{
        sfRestApiList = [[SFSDKSafeMutableDictionary alloc] init];
    });
    // Resolve the current user BEFORE acquiring the class monitor. The currentUser
    // getter takes SFUserAccountManager's _accountsLock when _currentUser is nil
    // (which is precisely the logout window, since setCurrentUserInternal:nil nils
    // it), and setCurrentUserInternal: fires the "currentUser" KVO under that same
    // _accountsLock. Resolving currentUser inside @synchronized([SFRestAPI class])
    // would establish a class-monitor -> _accountsLock ordering that deadlocks
    // (ABBA) against a currentUser KVO observer that re-enters +sharedInstance while
    // _accountsLock is held. Resolve first, lock second.
    if (!user) {
        // Test-only seam: parks a thread exactly at the class-monitor/currentUser
        // boundary. Must stay adjacent to the resolution below so that if the
        // resolution is ever moved back inside @synchronized([SFRestAPI class]) the
        // regression test deadlocks. Always nil in production.
        void (^currentUserResolutionHook)(void) = sfCurrentUserResolutionHookForTesting;
        if (currentUserResolutionHook) {
            currentUserResolutionHook();
        }
        user = [SFUserAccountManager sharedInstance].currentUser;
    }
    if (!user) {
        return nil;
    }
    @synchronized ([SFRestAPI class]) {
        NSString *key = SFKeyForUserAndScope(user, SFUserAccountScopeCommunity);
        if (!key) {
            return nil;
        }
        id sfRestApi = [sfRestApiList objectForKey:key];
        if (!sfRestApi) {
            if (user.loginState != SFUserAccountLoginStateLoggedIn) {
                [SFSDKCoreLogger w:[self class] format:@"%@ A user account must be in the SFUserAccountLoginStateLoggedIn state in order to create a SFRestAPI instance for a user.", NSStringFromSelector(_cmd)];
                return nil;
            }
            sfRestApi = [[SFRestAPI alloc] initWithUser:user];
            [sfRestApiList setObject:sfRestApi forKey:key];
        }
        return sfRestApi;
    }
}

+ (void)removeSharedInstanceWithUser:(SFUserAccount *)user {
    // Resolve currentUser before the class monitor for the same reason as
    // +sharedInstanceWithUser: (avoid class-monitor -> _accountsLock ordering).
    if (!user) {
        user = [SFUserAccountManager sharedInstance].currentUser;
    }
    if (!user) {
        return;
    }
    @synchronized ([SFRestAPI class]) {
        NSString *userKey = SFKeyForUserAndScope(user, SFUserAccountScopeUser);

        // Remove all sub-instances (community users) for this user as well.
        NSArray *keys = sfRestApiList.allKeys;
        if(userKey) {
            for( NSString *key in keys) {
                if([key hasPrefix:userKey]) {
                    [sfRestApiList removeObject:key];
                }
            }
        }
    }
}

+ (void) setIsTestRun:(BOOL)isTestRun {
    kIsTestRun = isTestRun;
}

+ (BOOL) getIsTestRun {
    return kIsTestRun;
}

#pragma mark - Internal

- (void)removeActiveRequestObject:(SFRestRequest *)request {
    if (request != nil) {
        [self.activeRequests removeObject:request];
    }
}

- (BOOL)forceTimeoutRequest:(SFRestRequest *)req {
    BOOL found = NO;
    SFRestRequest *toCancel = (nil != req ? req : [self.activeRequests anyObject]);
    if (nil != toCancel) {
        found = YES;
        // Cancel the request - this will trigger the failureBlock via the network error callback
        [toCancel cancel];
    }
    return found;
}

#pragma mark - Properties

/**
 Set a user agent string based on the mobile SDK version.
 We are building a user agent of the form:
 SalesforceMobileSDK/1.0 iPhone OS/3.2.0 (iPad) AppName/AppVersion Native uid_<device id> [Current User Agent]
 */
+ (NSString *)userAgentString {
    return [SFRestAPI userAgentString:@""];
}

+ (NSString *)userAgentString:(NSString*)qualifier {
    return [SalesforceSDKManager sharedManager].userAgentString(qualifier);
}

#pragma mark - send method

- (void)send:(SFRestRequest *)request requestDelegate:(nullable id<SFRestRequestDelegate>)requestDelegate {
    [self send:request requestDelegate:requestDelegate shouldRetry:self.requiresAuthentication && request.requiresAuthentication];
}

- (void)send:(SFRestRequest *)request requestDelegate:(nullable id<SFRestRequestDelegate>)requestDelegate shouldRetry:(BOOL)shouldRetry {
    if (requestDelegate != nil) {
        request.requestDelegate = requestDelegate;
    }

    [self send:request failureBlock:^(id  _Nullable response, NSError * _Nullable e, NSURLResponse * _Nullable rawResponse) {
        [self notifyDelegateOfFailure:requestDelegate
                              request:request
                                 data:response
                          rawResponse:rawResponse
                                error:e];
    } successBlock:^(id  _Nullable response, NSURLResponse * _Nullable rawResponse) {
        [self notifyDelegateOfSuccess:requestDelegate
                              request:request
                                 data:response
                          rawResponse:rawResponse];
    } shouldRetry: shouldRetry];
}

- (void)send:(SFRestRequest *)request
failureBlock:(SFRestRequestFailBlock)failureBlock
successBlock:(SFRestResponseBlock)successBlock {
    [self send:request
   failureBlock:failureBlock
   successBlock:successBlock
    shouldRetry:self.requiresAuthentication && request.requiresAuthentication];
}

- (void)send:(SFRestRequest *)request
failureBlock:(SFRestRequestFailBlock)failureBlock
successBlock:(SFRestResponseBlock)successBlock
 shouldRetry:(BOOL)shouldRetry {
    // Assign Blocks to the request
    request.failureBlock = failureBlock;
    request.successBlock = successBlock;
    
    if (!self.requiresAuthentication) {
        NSAssert(!request.requiresAuthentication , @"Use SFRestAPI sharedInstance for authenticated requests");
    }

    // Adds this request to the list of active requests if it's not already on the list.
    [self.activeRequests addObject:request];
    __weak __typeof(self) weakSelf = self;
    if (self.user.credentials.accessToken == nil && self.user.credentials.refreshToken == nil && self.requiresAuthentication) {
        [SFSDKCoreLogger i:[self class] format:@"No auth credentials found. Authenticating before sending request: %@", request.description];
        [[SFUserAccountManager sharedInstance] loginWithCompletion:^(SFOAuthInfo *authInfo, SFUserAccount *userAccount) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            strongSelf.user = userAccount;
            [strongSelf enqueueRequest:request shouldRetry:shouldRetry];
        } failure:^(SFOAuthInfo *authInfo, NSError *error) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [SFSDKCoreLogger e:[strongSelf class] format:@"Authentication failed in SFRestAPI: %@. Logging out.", error];
            [[SFUserAccountManager sharedInstance] logout:SFLogoutReasonUnexpected];
        }];
    } else {
        [self enqueueRequest:request shouldRetry:shouldRetry];
    }
}


- (void)enqueueRequest:(SFRestRequest *)request shouldRetry:(BOOL)shouldRetry {
    __weak __typeof(self) weakSelf = self;
    SFUserAccount *user = self.user;
    SFOAuthCredentials *credentials = user.credentials;
    NSString *ownerKey = [SFNetwork ownerKeyForOrgId:user.credentials.organizationId userId:user.credentials.userId];
    // prepareRequestForSend: returns the SFRestRequest's own mutable request; preserve that
    // object identity so headers applied during send (e.g. User-Agent) remain visible on
    // request.request. Only copy if a caller supplied an immutable request.
    NSURLRequest *preparedRequest = [request prepareRequestForSend:user];
    NSMutableURLRequest *finalRequest = [preparedRequest isKindOfClass:[NSMutableURLRequest class]]
        ? (NSMutableURLRequest *)preparedRequest
        : [preparedRequest mutableCopy];
    if (!finalRequest && request.preparationError) {
        __block SFRestRequestFailBlock failureBlock;
        NSError *preparationError = request.preparationError;
        SFSDKDPoPDecorationFailure dpopFailure = [SFSDKDPoPRequestDecorator classifyDecorationError:preparationError];
        BOOL requiresReauthentication = dpopFailure == SFSDKDPoPDecorationFailureBoundKeyMissing
            || dpopFailure == SFSDKDPoPDecorationFailureBoundKeyInvalid;
        @synchronized (self) {
            if ([self.activeRequests containsObject:request]) {
                request.sessionDataTask = nil;
                [self.activeRequests removeObject:request];
                failureBlock = [request.failureBlock copy];
            }
        }
        if (failureBlock) {
            failureBlock(nil, preparationError, nil);
        }
        if (requiresReauthentication) {
            [SFSDKCoreLogger i:[self class] format:@"Bound DPoP key is unusable; triggering token-expired logout."];
            dispatch_async(dispatch_get_main_queue(), ^{
                // A re-login may have replaced the account credentials while this block waited.
                // Never revoke the replacement session for a failure of the previous credentials.
                if (user.credentials == credentials) {
                    [[SFUserAccountManager sharedInstance] logoutUser:user reason:SFLogoutReasonTokenExpired];
                }
            });
        }
        return;
    }
    if (finalRequest) {
        SFNetwork *network;
        __block NSString *instanceIdentifier;
        if (request.serviceHostType == SFSDKRestServiceHostTypeCustom) {
            instanceIdentifier = [SFNetwork uniqueInstanceIdentifier];
            network = [self networkForRequest:request identifier:instanceIdentifier];
        } else {
            network = [self networkForRequest:request];
        }

        __block NSURLSessionDataTask *dataTask;
        dataTask = [network dataTaskForRequest:finalRequest ownerKey:ownerKey dataResponseBlock:^(NSData *data, NSURLResponse *response, NSError *error) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [SFNetwork removeSharedInstanceForIdentifier:instanceIdentifier];

            if (!strongSelf) {
                return;
            }

            // This early check avoids parsing responses from attempts already superseded by
            // retry. Terminal paths re-check while atomically claiming completion below;
            // the re-check is what closes the check-then-replay race.
            if (![strongSelf performIfCurrentDataTask:dataTask forRequest:request action:nil]) {
                return;
            }

            // Network error.
            if (error) {
                [SFSDKCoreLogger d:[strongSelf class] format:@"REST request failed with error: Error Code: %ld, Description: %@, URL: %@", (long) error.code, error.localizedDescription, finalRequest.URL];
                id dataForDelegate = [strongSelf prepareDataForDelegate:data request:request response:response];
                __block SFRestRequestFailBlock failureBlock;
                BOOL claimed = [strongSelf performIfCurrentDataTask:dataTask forRequest:request action:^{
                    request.sessionDataTask = nil;
                    [strongSelf.activeRequests removeObject:request];
                    failureBlock = [request.failureBlock copy];
                }];
                if (!claimed) {
                    return;
                }
                if (failureBlock) {
                    failureBlock(dataForDelegate, error, response);
                }
                return;
            }

            // Timeout.
            if (!response) {
                __block SFRestRequestFailBlock failureBlock;
                BOOL claimed = [strongSelf performIfCurrentDataTask:dataTask forRequest:request action:^{
                    request.sessionDataTask = nil;
                    [strongSelf.activeRequests removeObject:request];
                    failureBlock = [request.failureBlock copy];
                }];
                if (claimed && failureBlock) {
                    failureBlock(nil, nil, nil);
                }
                return;
            }

            NSInteger statusCode = [(NSHTTPURLResponse *)response statusCode];

            // 2xx indicates success.
            if ([SFRestAPI isStatusCodeSuccess:statusCode]) {
                id dataForDelegate = [strongSelf prepareDataForDelegate:data request:request response:response];
                __block SFRestResponseBlock successBlock;
                BOOL claimed = [strongSelf performIfCurrentDataTask:dataTask forRequest:request action:^{
                    // Claim terminal delivery and make the request non-replayable as one
                    // operation. Client code runs after the lock is released.
                    request.sessionDataTask = nil;
                    [strongSelf.activeRequests removeObject:request];
                    successBlock = [request.successBlock copy];
                }];
                if (claimed && successBlock) {
                    successBlock(dataForDelegate, response);
                }
            } else {
                // DPoP nonce challenge (HTTP 400 with use_dpop_nonce in body): harvest the
                // server-issued nonce and retry the request once with the updated proof.
                // This covers the post-restart case where the in-memory nonce cache is empty
                // and the first outbound DPoP call (e.g. revoke) triggers a nonce challenge.
                // RFC 9449 §8 — the server SHOULD return the desired nonce in DPoP-Nonce.
                NSString *bodyStr = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
                NSString *authorization = [finalRequest valueForHTTPHeaderField:@"Authorization"];
                BOOL requestUsedDPoP = authorization.length > 0
                    && [authorization rangeOfString:@"DPoP " options:(NSCaseInsensitiveSearch | NSAnchoredSearch)].location != NSNotFound
                    && [finalRequest valueForHTTPHeaderField:SFSDKDPoPRequestDecorator.dpopHeaderName].length > 0;
                if (statusCode == 400
                    && requestUsedDPoP
                    && !request.dpopNonceRetried
                    && [bodyStr containsString:SFSDKDPoPRequestDecorator.nonceErrorCode]) {
                    BOOL claimed = [strongSelf performIfCurrentDataTask:dataTask forRequest:request action:^{
                        // Reserve the successor by retiring this attempt under the state lock.
                        // Authentication replay skips requests whose replacement is being built.
                        request.sessionDataTask = nil;
                        request.dpopNonceRetried = YES;
                    }];
                    if (claimed) {
                        [SFSDKDPoPRequestDecorator harvestNonceFromResponse:response
                                                                requestURL:finalRequest.URL
                                                                     scope:strongSelf.user.credentials.identifier];
                        [strongSelf enqueueRequest:request shouldRetry:shouldRetry];
                    }
                    return;
                }
                if (shouldRetry && [strongSelf shouldRetryTask:dataTask withData:data]) {
                    __block BOOL shouldStartRefresh = NO;
                    BOOL claimed = [strongSelf performIfCurrentDataTask:dataTask forRequest:request action:^{
                        if (!strongSelf.refreshCycleActive) {
                            strongSelf.refreshCycleActive = YES;
                            shouldStartRefresh = YES;
                        }
                    }];
                    if (claimed && shouldStartRefresh) {
                        [strongSelf startAuthenticationRefreshForRequest:request response:response];
                    }
                } else {
                    // Other status codes indicate terminal failure.
                    NSError *errorForDelegate = [strongSelf prepareErrorForDelegate:data response:response];
                    id dataForDelegate = [strongSelf prepareDataForDelegate:data request:request response:response];
                    __block SFRestRequestFailBlock failureBlock;
                    BOOL claimed = [strongSelf performIfCurrentDataTask:dataTask forRequest:request action:^{
                        request.sessionDataTask = nil;
                        [strongSelf.activeRequests removeObject:request];
                        failureBlock = [request.failureBlock copy];
                    }];
                    if (claimed && failureBlock) {
                        failureBlock(dataForDelegate, errorForDelegate, response);
                    }
                }
            }
        }];

        BOOL shouldResume = NO;
        @synchronized (self) {
            // Request preparation and login can complete after cleanup or a refresh-failure
            // flush has already retired this admission and delivered its failure block. Do not
            // publish a task that could deliver the same terminal block a second time.
            if ([self.activeRequests containsObject:request]) {
                request.sessionDataTask = dataTask;
                shouldResume = YES;
            }
        }

        if (shouldResume) {
            // The task is created suspended, so no callback can race ownership publication.
            // Cleanup can still clear and cancel it before or after this call; either ordering
            // leaves the cancellation callback stale and unable to deliver a second result.
            [network resumeDataTask:dataTask];
        } else {
            [dataTask cancel];
            [SFNetwork removeSharedInstanceForIdentifier:instanceIdentifier];
            [SFSDKCoreLogger d:[self class] format:@"Ignoring enqueue for inactive request: %@", request.path];
        }
    }
}

- (BOOL)performIfCurrentDataTask:(NSURLSessionDataTask *)dataTask
                      forRequest:(SFRestRequest *)request
                          action:(dispatch_block_t)action {
    BOOL isCurrentTask;
    @synchronized (self) {
        isCurrentTask = (dataTask == request.sessionDataTask);
        if (isCurrentTask && action) {
            action();
        }
    }
    if (!isCurrentTask) {
        [SFSDKCoreLogger d:[self class] format:@"Ignoring callback from stale task for request: %@", request.path];
    }
    return isCurrentTask;
}

-(BOOL)shouldRetryTask:(NSURLSessionTask*)task
              withData:(NSData*)data {
    return [task shouldRetryWith:data
                biometricAuthManager:SFBiometricAuthenticationManagerInternal.shared];
}


- (SFNetwork *)networkForRequest:(SFRestRequest *)request {
    if (request.networkServiceType == SFNetworkServiceTypeBackground) {
        return [SFNetwork sharedBackgroundInstance];
    } else {
        return [SFNetwork sharedEphemeralInstance];
    }
}

- (SFNetwork *)networkForRequest:(SFRestRequest *)request identifier:(NSString *)identifier {
    if (request.networkServiceType == SFNetworkServiceTypeBackground) {
        return [SFNetwork sharedBackgroundInstanceWithIdentifier:identifier];
    } else {
        return [SFNetwork sharedEphemeralInstanceWithIdentifier:identifier];
    }
}

- (id) prepareDataForDelegate:(NSData *)data request:(SFRestRequest *)request response:(NSURLResponse *)response {

    // No parsing.
    if (!request.parseResponse) {
        return data;
    }

    if (!data) {
        return nil;
    }

    // Parsing.
    else {
        NSDictionary *jsonDict = [SFJsonUtils objectFromJSONData:data];

        // Parsing succeeded.
        if (jsonDict) {
            return jsonDict;
        }

        // Parsing failed.
        else {
            return data.length == 0 ? nil : data;
        }
    }
}

- (NSError*) prepareErrorForDelegate:(NSData *)data response:(NSURLResponse *)response {
    NSDictionary *errorDict = nil;
    NSInteger statusCode = [(NSHTTPURLResponse *)response statusCode];

    // Parse error from data if any.
    if (data) {
        NSObject* errorObj = [SFJsonUtils objectFromJSONData:data];

        // Parsing succeeded.
        if (errorObj) {
            if ([errorObj isKindOfClass:[NSDictionary class]]) {
                errorDict = (NSDictionary*) errorObj;
            } else {
                errorDict = [NSDictionary dictionaryWithObject:errorObj forKey:@"error"];
            }
        }

        // Parsing failed.
        else {
            errorDict = [NSDictionary dictionaryWithObject:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] forKey:@"error"];
        }
    }
    return [[NSError alloc] initWithDomain:kSFRestErrorDomain code:statusCode userInfo:errorDict];
}

- (void)startAuthenticationRefreshForRequest:(SFRestRequest *)request response:(NSURLResponse *)response {
    NSString *refreshSelectorName = NSStringFromSelector(_cmd);
    [SFSDKCoreLogger i:[self class] format:@"%@: REST request failed due to expired credentials. Attempting to refresh credentials.", refreshSelectorName];

    __weak __typeof(self) weakSelf = self;
    [[SFSDKTokenRefreshCoordinator sharedInstance]
     refreshSessionForCredentials:self.user.credentials
     completion:^(SFOAuthCredentials *updatedCredentials) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [SFSDKCoreLogger i:[strongSelf class] format:@"%@: Credentials refresh successful. Replaying original REST request.", refreshSelectorName];
        [strongSelf resendActiveRequestsRequiringAuthentication];
    }
     error:^(NSError *refreshError) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [SFSDKCoreLogger e:[strongSelf class] format:@"Failed to refresh expired session. Error: %@", refreshError];
        [strongSelf flushPendingRequestQueue:refreshError rawResponse:response];
        if ([refreshError.domain isEqualToString:kSFOAuthErrorDomain]) {
            SFUserAccount *user = strongSelf.user;
            void (^triggerLogout)(SFLogoutReason, NSString *) = ^(SFLogoutReason reason, NSString *logMessage) {
                [SFSDKCoreLogger i:[strongSelf class] format:@"%@ %@", refreshSelectorName, logMessage];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[SFUserAccountManager sharedInstance] logoutUser:user reason:reason];
                });
            };
            NSInteger errorCode = [SFOAuthErrorCodeHelper from:refreshError.userInfo[kSFOAuthError]];
            if (errorCode == SFOAuthErrorCodeInvalidGrant || [SFSDKOAuth2 isDPoPBoundKeyMismatchError:refreshError]) {
                triggerLogout(SFLogoutReasonTokenExpired, @"Refresh credentials are no longer valid, triggering logout.");
            } else if (errorCode == SFOAuthErrorCodeAppAttestationFailed) {
                triggerLogout(SFLogoutReasonAppAttestationFailed, @"App attestation failed, triggering logout.");
            } else if (errorCode == SFOAuthErrorCodeAppAttestationFailedRetry) {
                [SFSDKCoreLogger i:[strongSelf class] format:@"%@ App attestation retry needed, no automatic logout.", refreshSelectorName];
            }
        }
    }];
}

- (void)flushPendingRequestQueue:(NSError *)error rawResponse:(NSURLResponse *)rawResponse {
    NSMutableArray<NSURLSessionDataTask *> *tasksToCancel = [NSMutableArray new];
    NSMutableArray *failureBlocks = [NSMutableArray new];

    @synchronized (self) {
        NSSet *pendingRequests = [self.activeRequests asSet];
        for (SFRestRequest *request in pendingRequests) {
            NSURLSessionDataTask *oldTask = request.sessionDataTask;
            request.sessionDataTask = nil;
            if (oldTask) {
                [tasksToCancel addObject:oldTask];
            }
            if (request.failureBlock) {
                [failureBlocks addObject:[request.failureBlock copy]];
            }
        }
        [self.activeRequests removeAllObjects];
        self.refreshCycleActive = NO;
    }

    // Requests are no longer current before cancellation can enqueue its callback.
    // Invoke client blocks outside the lock to permit safe re-entry into SFRestAPI.
    for (NSURLSessionDataTask *task in tasksToCancel) {
        [task cancel];
    }
    for (SFRestRequestFailBlock failureBlock in failureBlocks) {
        failureBlock(nil, error, rawResponse);
    }
}

- (void)resendActiveRequestsRequiringAuthentication {
    NSMutableArray<SFRestRequest *> *requestsToReplay = [NSMutableArray new];
    NSMutableArray<NSURLSessionDataTask *> *tasksToCancel = [NSMutableArray new];

    @synchronized (self) {
        NSSet *pendingRequests = [self.activeRequests asSet];
        for (SFRestRequest *request in pendingRequests) {
            NSURLSessionDataTask *oldTask = request.sessionDataTask;
            if (!oldTask) {
                // activeRequests admission precedes initial task publication. If a new request
                // reaches this snapshot in that interval, its original sender still owns
                // publication; replay must replace an existing attempt, not create the first one.
                continue;
            }
            // Reserve the replacement atomically. A concurrent replay will skip this request,
            // and callbacks from the old task become stale before it is cancelled.
            request.sessionDataTask = nil;
            [requestsToReplay addObject:request];
            [tasksToCancel addObject:oldTask];
        }
        // End the completed cycle atomically with the replay snapshot. A request admitted
        // after this point was not reserved above and must be able to start a new refresh
        // if it receives an authentication failure while replacements are being built.
        self.refreshCycleActive = NO;
    }

    for (NSUInteger index = 0; index < requestsToReplay.count; index++) {
        [tasksToCancel[index] cancel];
        // Do not call send: here: cleanup may retire the request after the snapshot, and send:
        // would re-admit it. enqueueRequest publishes only if active membership still exists.
        [self enqueueRequest:requestsToReplay[index] shouldRetry:NO];
    }
}

- (void)notifyDelegateOfSuccess:(id<SFRestRequestDelegate>)delegate request:(SFRestRequest *)request data:(id)data rawResponse:(NSURLResponse *)rawResponse {
    if ([delegate respondsToSelector:@selector(request:didSucceed:rawResponse:)]) {
        [delegate request:request didSucceed:data rawResponse:rawResponse];
    }
}

- (void)notifyDelegateOfFailure:(id<SFRestRequestDelegate>)delegate request:(SFRestRequest *)request data:(id)data rawResponse:(NSURLResponse *)rawResponse error:(NSError *)error {
    if ([delegate respondsToSelector:@selector(request:didFail:rawResponse:error:)]) {
        [delegate request:request didFail:data rawResponse:rawResponse error:error];
    }
}

#pragma mark - SFRestRequest factory methods

- (SFRestRequest *)requestForUserInfo {
    NSString *path = @"/services/oauth2/userinfo";
    SFRestRequest *request = [SFRestRequest requestWithMethod:SFRestMethodGET serviceHostType:SFSDKRestServiceHostTypeLogin path:path queryParams:nil];
    request.endpoint = @"";
    return request;
}

- (SFRestRequest *)requestForSingleAccess:(NSString*) redirectUri {
    NSString *path = @"/services/oauth2/singleaccess";
    NSString *bodyStr = [@"redirect_uri=" stringByAppendingString:[redirectUri sfsdk_stringByURLEncoding]];
    SFRestRequest *request = [SFRestRequest requestWithMethod:SFRestMethodPOST serviceHostType:SFSDKRestServiceHostTypeInstance path:path queryParams:nil];
    [request setCustomRequestBodyString:bodyStr contentType:kHttpPostContentType];
    request.endpoint = @"";
    return request;
}


- (SFRestRequest *)requestForVersions {
    NSString *path = @"/";
    SFRestRequest* request = [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
    request.requiresAuthentication = NO;
    return request;
}

- (SFRestRequest *)requestForLimits:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/limits", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
}

- (SFRestRequest *)cheapRequest:(NSString *)apiVersion {
    return [self requestForResources:apiVersion];
}

- (SFRestRequest *)requestForResources:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
}

- (SFRestRequest *)requestForDescribeGlobal:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
}

- (SFRestRequest *)requestForMetadataWithObjectType:(NSString *)objectType apiVersion:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@", [self computeAPIVersion:apiVersion], objectType];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
}

- (SFRestRequest *)requestForDescribeWithObjectType:(NSString *)objectType apiVersion:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@/describe", [self computeAPIVersion:apiVersion], objectType];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
}

- (SFRestRequest *)requestForLayoutWithObjectType:(NSString *)objectType layoutType:(NSString *)layoutType apiVersion:(NSString *)apiVersion {
    return [self requestForLayoutWithObjectAPIName:objectType formFactor:nil layoutType:layoutType mode:nil recordTypeId:nil apiVersion:apiVersion];
}

- (SFRestRequest *)requestForLayoutWithObjectAPIName:(NSString *)objectAPIName formFactor:(NSString *)formFactor layoutType:(NSString *)layoutType mode:(NSString *)mode recordTypeId:(NSString *)recordTypeId apiVersion:(NSString *)apiVersion {
    NSMutableDictionary *queryParams = [[NSMutableDictionary alloc] init];
    if (formFactor) {
        queryParams[@"formFactor"] = formFactor;
    }
    if (layoutType) {
        queryParams[@"layoutType"] = layoutType;
    }
    if (mode) {
        queryParams[@"mode"] = mode;
    }
    if (recordTypeId) {
        queryParams[@"recordTypeId"] = recordTypeId;
    }
    NSString *path = [NSString stringWithFormat:@"/%@/ui-api/layout/%@", [self computeAPIVersion:apiVersion], objectAPIName];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams];
}

- (SFRestRequest *)requestForRetrieveWithObjectType:(NSString *)objectType
                                           objectId:(NSString *)objectId
                                          fieldList:(NSString *)fieldList
                                         apiVersion:(NSString *)apiVersion {
    NSDictionary *queryParams = (fieldList ?
                                 @{@"fields": fieldList}
                                 : nil);
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@/%@", [self computeAPIVersion:apiVersion], objectType, objectId];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams];
}

- (SFRestRequest *)requestForCreateWithObjectType:(NSString *)objectType
                                           fields:(NSDictionary *)fields
                                       apiVersion:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@", [self computeAPIVersion:apiVersion], objectType];
    SFRestRequest *request = [SFRestRequest requestWithMethod:SFRestMethodPOST path:path queryParams:nil];
    return [self addBodyForPostRequest:fields request:request];
}

- (SFRestRequest *)requestForUpdateWithObjectType:(NSString *)objectType
                                         objectId:(NSString *)objectId
                                           fields:(NSDictionary *)fields
                                       apiVersion:(NSString *)apiVersion {
    return [self requestForUpdateWithObjectType:objectType objectId:objectId fields:fields ifUnmodifiedSinceDate:nil apiVersion:[self computeAPIVersion:apiVersion]];
}

- (SFRestRequest *)requestForUpdateWithObjectType:(NSString *)objectType
                                         objectId:(NSString *)objectId
                                           fields:(NSDictionary *)fields
                            ifUnmodifiedSinceDate:(NSDate *)ifUnmodifiedSinceDate
                                       apiVersion:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@/%@", [self computeAPIVersion:apiVersion], objectType, objectId];
    SFRestRequest *request = [SFRestRequest requestWithMethod:SFRestMethodPATCH path:path queryParams:nil];
    request = [self addBodyForPostRequest:fields request:request];
    if (ifUnmodifiedSinceDate) {
        [request setHeaderValue:[SFRestAPI getHttpStringFomFromDate:ifUnmodifiedSinceDate] forHeaderName:kSFRestIfUnmodifiedSince];
    }
    return request;
}

- (SFRestRequest *)requestForUpsertWithObjectType:(NSString *)objectType
                                  externalIdField:(NSString *)externalIdField
                                       externalId:(NSString *)externalId
                                           fields:(NSDictionary *)fields
                                       apiVersion:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@/%@/%@",
                      [self computeAPIVersion:apiVersion],
                      objectType,
                      externalIdField,
                      externalId == nil ? @"" : externalId];
    SFRestMethod method = externalId == nil ? SFRestMethodPOST : SFRestMethodPATCH;
    SFRestRequest *request = [SFRestRequest requestWithMethod:method path:path queryParams:nil];
    return [self addBodyForPostRequest:fields request:request];
}

- (SFRestRequest *)requestForDeleteWithObjectType:(NSString *)objectType
                                         objectId:(NSString *)objectId
                                       apiVersion:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/sobjects/%@/%@", [self computeAPIVersion:apiVersion], objectType, objectId];
    return [SFRestRequest requestWithMethod:SFRestMethodDELETE path:path queryParams:nil];
}

- (SFRestRequest *)requestForQuery:(NSString *)soql apiVersion:(NSString *)apiVersion {
    NSDictionary *queryParams = nil;
    if (soql) {
        queryParams = @{@"q": soql};
    }
    NSString *path = [NSString stringWithFormat:@"/%@/query", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams];
}

- (SFRestRequest *)requestForQuery:(NSString *)soql apiVersion:(NSString *)apiVersion batchSize:(NSInteger)batchSize {
    SFRestRequest* request = [self requestForQuery:soql apiVersion:apiVersion];
    NSUInteger validatedBatchSize = MAX(MIN(batchSize, kSFRestSOQLMaxBatchSize), kSFRestSOQLMinBatchSize);
    if (batchSize != kSFRestSOQLDefaultBatchSize) {
        [request setHeaderValue:[NSString stringWithFormat:@"batchSize=%lu", validatedBatchSize] forHeaderName:kSFRestQueryOptions];
    }
    return request;
}

- (SFRestRequest *)requestForQueryAll:(NSString *)soql apiVersion:(NSString *)apiVersion {
    NSDictionary *queryParams = nil;
    if (soql) {
        queryParams = @{@"q": soql};
    }
    NSString *path = [NSString stringWithFormat:@"/%@/queryAll", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams];
}

- (SFRestRequest *)requestForSearch:(NSString *)sosl apiVersion:(NSString *)apiVersion {
    NSDictionary *queryParams = nil;
    if (sosl) {
        queryParams = @{@"q": sosl};
    }
    NSString *path = [NSString stringWithFormat:@"/%@/search", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams];
}

- (SFRestRequest *)requestForSearchScopeAndOrder:(NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/search/scopeOrder", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:nil];
}

- (SFRestRequest *)requestForSearchResultLayout:(NSString *)objectList apiVersion:(NSString *)apiVersion {
    NSDictionary *queryParams = @{@"q": objectList};
    NSString *path = [NSString stringWithFormat:@"/%@/search/layout", [self computeAPIVersion:apiVersion]];
    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams];
}

- (SFRestRequest *)batchRequest:(NSArray<SFRestRequest *> *)requests haltOnError:(BOOL)haltOnError apiVersion:(NSString *)apiVersion {
    SFSDKBatchRequestBuilder *builder = [[SFSDKBatchRequestBuilder alloc] init];
    for (int i = 0; i < requests.count; i++) {
        [builder addRequest:requests[i]];
    }
    [builder setHaltOnError:haltOnError];
    return [builder buildBatchRequest:[self computeAPIVersion:apiVersion]];
}

- (SFRestRequest *)compositeRequest:(NSArray<SFRestRequest*>*)requests refIds:(NSArray<NSString*>*)refIds allOrNone:(BOOL)allOrNone apiVersion:(NSString *)apiVersion {
    SFSDKCompositeRequestBuilder *builder = [[SFSDKCompositeRequestBuilder alloc] init];
    for (int i = 0; i < requests.count; i++) {
        [builder addRequest:requests[i] referenceId:refIds[i]];
    }
    [builder setAllOrNone:allOrNone];
    return [builder buildCompositeRequest:[self computeAPIVersion:apiVersion]];
}

- (SFRestRequest *)requestForSObjectTree:(NSString *)objectType objectTrees:(NSArray<SFSObjectTree *> *)objectTrees apiVersion:(NSString *)apiVersion {
    NSMutableArray<NSDictionary<NSString *, id> *>* jsonTrees = [NSMutableArray new];
    for (SFSObjectTree * objectTree in objectTrees) {
        [jsonTrees addObject:[objectTree asJSON]];
    }
    NSDictionary<NSString *, id> * requestJson = @{@"records": jsonTrees};
    NSString *path = [NSString stringWithFormat:@"/%@/composite/tree/%@", [self computeAPIVersion:apiVersion], objectType];
    SFRestRequest *request = [SFRestRequest requestWithMethod:SFRestMethodPOST path:path queryParams:nil];
    return [self addBodyForPostRequest:requestJson request:request];
}

- (SFRestRequest*) requestForPrimingRecords:(nullable NSString *)relayToken changedAfterTimestamp:(nullable NSNumber *)timestamp apiVersion:(nullable NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/connect/briefcase/priming-records", [self computeAPIVersion:apiVersion]];
    
    NSMutableDictionary *queryParams = [NSMutableDictionary new];
    if (relayToken != nil) {
        queryParams[@"relayToken"] = relayToken;
    }
    // A timestamp of 0 means "no previous sync" and is not sent
    if (timestamp != nil && timestamp.longLongValue > 0) {
        NSString *isoTimestamp = [SFFormatUtils getIsoStringFromMillis:timestamp.longLongValue];
        if (isoTimestamp) {
            queryParams[@"changedAfterTimestamp"] = isoTimestamp;
        }
    }

    return [SFRestRequest requestWithMethod:SFRestMethodGET path:path queryParams:queryParams.count > 0 ? queryParams : nil];
}

- (SFRestRequest*) requestForCollectionCreate:(BOOL)allOrNone records:(NSArray<NSDictionary*>*)records apiVersion:(nullable NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/composite/sobjects", [self computeAPIVersion:apiVersion]];
    NSDictionary* requestJson = @{@"allOrNone": [NSNumber numberWithBool:allOrNone], @"records": records};
    SFRestRequest* request = [SFRestRequest requestWithMethod:SFRestMethodPOST path:path queryParams:nil];
    return [self addBodyForPostRequest:requestJson request:request];
}

- (SFRestRequest*) requestForCollectionRetrieve:(NSString*)objectType objectIds:(NSArray<NSString*>*)objectIds fieldList:(NSArray<NSString*>*)fieldList apiVersion:(nullable NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/composite/sobjects/%@", [self computeAPIVersion:apiVersion], objectType];
    NSDictionary* requestJson = @{@"ids": objectIds, @"fields": fieldList};
    SFRestRequest* request = [SFRestRequest requestWithMethod:SFRestMethodPOST path:path queryParams:nil];
    return [self addBodyForPostRequest:requestJson request:request];

}

- (SFRestRequest*) requestForCollectionUpdate:(BOOL)allOrNone records:(NSArray<NSDictionary*>*)records apiVersion:(nullable NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/composite/sobjects", [self computeAPIVersion:apiVersion]];
    NSDictionary* requestJson = @{@"allOrNone": [NSNumber numberWithBool:allOrNone], @"records": records};
    SFRestRequest* request = [SFRestRequest requestWithMethod:SFRestMethodPATCH path:path queryParams:nil];
    return [self addBodyForPostRequest:requestJson request:request];

}

- (SFRestRequest*) requestForCollectionUpsert:(BOOL)allOrNone objectType:(NSString*)objectType externalIdField:(NSString*)externalIdField records:(NSArray<NSDictionary*>*)records apiVersion:(nullable NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/composite/sobjects/%@/%@", [self computeAPIVersion:apiVersion], objectType, externalIdField];
    NSDictionary* requestJson = @{@"allOrNone": [NSNumber numberWithBool:allOrNone], @"records": records};
    SFRestRequest* request = [SFRestRequest requestWithMethod:SFRestMethodPATCH path:path queryParams:nil];
    return [self addBodyForPostRequest:requestJson request:request];
}

- (SFRestRequest*) requestForCollectionDelete:(BOOL)allOrNone objectIds:(NSArray<NSString*>*)objectIds apiVersion:(nullable NSString *)apiVersion {
    NSString *path = [NSString stringWithFormat:@"/%@/composite/sobjects", [self computeAPIVersion:apiVersion]];
    NSDictionary* queryParams = @{@"allOrNone": allOrNone ? @"true" : @"false",
                                  @"ids": [objectIds componentsJoinedByString:@","]};
    return [SFRestRequest requestWithMethod:SFRestMethodDELETE path:path queryParams:queryParams];
}


# pragma mark - Helper methods

- (NSString *)toQueryString:(NSDictionary *)components {
    NSMutableString *params = [NSMutableString new];
    if (components) {
        NSMutableArray *parts = [NSMutableArray array];
        [params appendString:@"?"];
        for (NSString *paramName in [components allKeys]) {
          NSString* paramValue = components[paramName];
          NSString *part = [NSString stringWithFormat:@"%@=%@", [paramName sfsdk_stringByURLEncoding], [paramValue sfsdk_stringByURLEncoding]];
          [parts addObject:part];
        }
        [params appendString:[parts componentsJoinedByString:@"&"]];
    }
    return params;
}

- (SFRestRequest *)addBodyForPostRequest:(NSDictionary *)params request:(SFRestRequest *)request {
    [request setCustomRequestBodyDictionary:params contentType:kSFDefaultContentType];
    return request;
}

+ (BOOL) isStatusCodeSuccess:(NSUInteger) statusCode {
    return statusCode >= 200 && statusCode < 300;
}

+ (BOOL) isStatusCodeNotFound:(NSUInteger) statusCode {
    return statusCode  == 404;
}

+ (NSString *)getHttpStringFomFromDate:(NSDate *)date {
    if (date == nil) return nil;
    /* HTTP dates have second precision. Do not round up past the supplied
     * cutoff, which could allow an intervening update to be overwritten.
     */
    return [httpDateFormatter stringFromDate:date];
}

#pragma mark - SFUserAccountManagerDelegate
- (void)handleUserDidLogout:(NSNotification *)notification {
    SFUserAccount *user = notification.userInfo[kSFNotificationUserInfoAccountKey];
    [self handleLogoutForUser:user];
}

- (void)handleLogoutForUser:(SFUserAccount *)user {
    NSString *key = SFKeyForUserAndScope(user, SFUserAccountScopeCommunity);
    id sfRestApi = [sfRestApiList objectForKey:key];
    if (sfRestApi) {
        [sfRestApi cleanup];
    }
    [[self class] removeSharedInstanceWithUser:user];
}

- (NSString *)computeAPIVersion:(NSString *)apiVersion {
    return (apiVersion != nil ? apiVersion : self.apiVersion);
}

@end
