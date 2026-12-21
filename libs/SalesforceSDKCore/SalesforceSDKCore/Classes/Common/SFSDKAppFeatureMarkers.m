/*
 Copyright (c) 2017-present, salesforce.com, inc. All rights reserved.
 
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

#import "SFSDKAppFeatureMarkers.h"
#import "SFUserAccount.h"
#import "SFUserAccountManager.h"

// App Feature Marker Constants
NSString * const kSFAppFeatureSwiftApp = @"SW";
NSString * const kSFAppFeatureMultiUser = @"MU";
NSString * const kSFAppFeatureMacApp = @"MC";
NSString * const kSFAppFeatureNativeLogin = @"NL";
NSString * const kSFAppFeatureWelcomeDiscovery = @"WD";
NSString * const kSFAppFeatureSafariBrowserForLogin = @"BW";
NSString * const kSFAppFeatureScreenLock = @"SL";
NSString * const kSFAppFeatureBioAuth = @"BA";
NSString * const kSFAppFeatureManagedByMDM = @"MM";
NSString * const kSFAppFeatureOAuth = @"UA";
NSString * const kSFAppFeatureAiltnEnabled = @"AI";
NSString * const kSFSPAppFeatureIDPLogin = @"SP";
NSString * const kSFIDPAppFeatureIDPLogin = @"IP";
NSString * const kSFAppFeatureQrCodeLogin = @"QR";
NSString * const kSFAppFeatureRTR = @"RT";
NSString * const kSFAppFeatureDPoP = @"DP";
NSString * const kSFAppFeatureAppAttestation = @"AA";
NSString * const kSFAppFeatureBrowserLoginServerAuthConfig = @"B1";
NSString * const kSFAppFeatureBrowserLoginMDM              = @"B2";
NSString * const kSFAppFeatureBrowserLoginForAdmin         = @"B3";
NSString * const kSFAppFeatureBrowserLoginForceFlag        = @"B4";
NSString * const kSFAppFeatureLoginServerProduction        = @"L1";
NSString * const kSFAppFeatureLoginServerSandbox           = @"L2";
NSString * const kSFAppFeatureLoginServerWelcomeDiscovery  = @"L3";
NSString * const kSFAppFeatureLoginServerMyDomain          = @"L4";
NSString * const kSFAppFeatureLoginServerOther             = @"L5";
NSString * const kSFAppFeatureAuthTypeWebServerNonHybrid   = @"A1";
NSString * const kSFAppFeatureAuthTypeWebServerHybrid      = @"A2";
NSString * const kSFAppFeatureAuthTypeUserAgentNonHybrid   = @"A3";
NSString * const kSFAppFeatureAuthTypeUserAgentHybrid      = @"A4";
NSString * const kSFAppFeatureAuthTypeNative               = @"A5";
NSString * const kSFAppFeatureTokenMigration               = @"TM";
NSString * const kSFAppFeatureTokenFormatJwt               = @"JT";
NSString * const kSFAppFeatureTokenFormatOpaque            = @"OT";
NSString * const kSFAppFeatureBeacon                       = @"BN";
// App-registered: the SDK never registers this itself. The app calls +registerAppFeature: at startup.
NSString * const kSFAppFeatureSkills                       = @"SK";
NSString * const kSFAppFeatureSyncQueue                    = @"SQ";

static NSMutableSet<NSString *> *SFSDKAppFeatureMarkersSet = nil;
static dispatch_queue_t SFSDKAppFeatureDispatchQueue = nil;
static NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *SFSDKPerUserFeatureMarkersMap = nil;

@implementation SFSDKAppFeatureMarkers

+ (void)initialize {
    if (self == [SFSDKAppFeatureMarkers class]) {
        if (SFSDKAppFeatureMarkersSet == nil) {
            SFSDKAppFeatureMarkersSet = [NSMutableSet set];
        }
        if (SFSDKAppFeatureDispatchQueue == nil) {
            SFSDKAppFeatureDispatchQueue = dispatch_queue_create("com.salesforce.mobilesdk.appFeaturesQueue", DISPATCH_QUEUE_SERIAL);
        }
        if (SFSDKPerUserFeatureMarkersMap == nil) {
            SFSDKPerUserFeatureMarkersMap = [NSMutableDictionary dictionary];
        }
    }
}

+ (void)registerAppFeature:(NSString *)appFeature {
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        [SFSDKAppFeatureMarkersSet addObject:appFeature];
    });
}

+ (void)unregisterAppFeature:(NSString *)appFeature {
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        [SFSDKAppFeatureMarkersSet removeObject:appFeature];
    });
}

+ (NSSet *)appFeatures {
    __block NSSet *markersSet;
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        markersSet = [SFSDKAppFeatureMarkersSet copy];
    });
    return markersSet;
}

// Saves the flags on the account. If the save fails, the previous flags are put back so that the
// next register/unregister does not take the "already saved" shortcut and tries again.
+ (void)persistFeatures:(NSSet *)features forUser:(SFUserAccount *)user {
    NSSet *previous = user.persistedFeatureFlags;
    user.persistedFeatureFlags = features;
    if (![[SFUserAccountManager sharedInstance] saveAccountForUser:user error:nil]) {
        user.persistedFeatureFlags = previous;
    }
}

+ (void)registerAppFeature:(NSString *)appFeature forUser:(SFUserAccount *)user {
    if (!user) {
        [self registerAppFeature:appFeature];
        return;
    }
    NSString *key = SFKeyForUserAndScope(user, SFUserAccountScopeUser);
    __block NSSet *snapshot = nil;
    __block BOOL added = NO;
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        NSMutableSet *set = SFSDKPerUserFeatureMarkersMap[key];
        if (!set) {
            set = [NSMutableSet set];
            SFSDKPerUserFeatureMarkersMap[key] = set;
        }
        added = ![set containsObject:appFeature];
        if (added) [set addObject:appFeature];
        snapshot = [set copy];
    });
    // Already registered in memory and saved on the account: do not persist it again
    if (!added && [user.persistedFeatureFlags containsObject:appFeature]) return;
    [self persistFeatures:snapshot forUser:user];
}

+ (void)unregisterAppFeature:(NSString *)appFeature forUser:(SFUserAccount *)user {
    if (!user) {
        [self unregisterAppFeature:appFeature];
        return;
    }
    NSString *key = SFKeyForUserAndScope(user, SFUserAccountScopeUser);
    __block NSSet *snapshot = nil;
    __block BOOL removed = NO;
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        NSMutableSet *set = SFSDKPerUserFeatureMarkersMap[key];
        removed = [set containsObject:appFeature];
        if (removed) [set removeObject:appFeature];
        snapshot = [set copy];
    });
    // Not registered in memory and not saved on the account: do not persist it again
    if (!removed && ![user.persistedFeatureFlags containsObject:appFeature]) return;
    [self persistFeatures:snapshot forUser:user];
}

+ (NSSet<NSString *> *)appFeaturesForUser:(SFUserAccount *)user {
    if (!user) return [self appFeatures];
    __block NSSet *combined;
    NSString *key = SFKeyForUserAndScope(user, SFUserAccountScopeUser);
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        NSMutableSet *all = [NSMutableSet setWithSet:SFSDKAppFeatureMarkersSet];
        NSSet *userSet = SFSDKPerUserFeatureMarkersMap[key];
        if (userSet) [all unionSet:userSet];
        combined = [all copy];
    });
    return combined;
}

+ (void)loadPersistedFeatures:(NSSet<NSString *> *)features forUser:(SFUserAccount *)user {
    if (!user || features.count == 0) return;
    NSString *key = SFKeyForUserAndScope(user, SFUserAccountScopeUser);
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        SFSDKPerUserFeatureMarkersMap[key] = [features mutableCopy];
    });
}

#if DEBUG
+ (void)resetPerUserFeaturesForUITesting {
    dispatch_sync(SFSDKAppFeatureDispatchQueue, ^{
        [SFSDKPerUserFeatureMarkersMap removeAllObjects];
    });
}
#endif

@end
