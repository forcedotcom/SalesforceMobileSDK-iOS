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


#import <SalesforceSDKCore/SalesforceSDKCore.h>
#import <SmartStore/SmartStore.h>
#import "SFSDKSyncsConfig.h"
#import "SFMobileSyncSyncManager.h"

static NSString *const kSyncsConfigSyncs = @"syncs";
static NSString *const kSyncsConfigSyncName = @"syncName";
static NSString *const kSyncsConfigSyncType = @"syncType";
static NSString *const kSyncsConfigOptions = @"options";
static NSString *const kSyncsConfigSoupName = @"soupName";
static NSString *const kSyncsConfigTarget = @"target";
static NSString *const kSyncsConfigTargetType = @"type";
static NSString *const kSyncsConfigQueueTargetType = @"queue";
static NSString *const kSyncsConfigQueueSoupName = @"mobilesync_queue";

@interface SFSDKSyncsConfig ()

@property (nonatomic, nullable) NSArray* syncConfigs;

@end

@implementation SFSDKSyncsConfig

- (nullable id)initWithResourceAtPath:(NSString *)path {
    self = [super init];
    if (self) {
        NSDictionary *config = [SFSDKResourceUtils loadConfigFromFile:path error:nil];
        self.syncConfigs = config == nil ? nil : config[kSyncsConfigSyncs];
    }
    return self;
}

- (void)createSyncs:(SFSmartStore *)store {
    if (self.syncConfigs == nil) {
        [SFSDKMobileSyncLogger d:[self class] format:@"No store config available"];
        return;
    }

    SFMobileSyncSyncManager * syncManager = [SFMobileSyncSyncManager sharedInstanceForStore:store];

    for (NSDictionary * syncConfig in self.syncConfigs) {
        // Invalid entries are logged and skipped (never raise): the others still load
        if (![syncConfig isKindOfClass:[NSDictionary class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid sync config (not a dictionary) - skipping"];
            continue;
        }
        // The sync name is optional (an unnamed sync is created as before); when present it must be a string
        id syncNameValue = [syncConfig sfsdk_nonNullObjectForKey:kSyncsConfigSyncName];
        if (syncNameValue != nil && ![syncNameValue isKindOfClass:[NSString class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid sync name in sync config - skipping"];
            continue;
        }
        NSString *syncName = syncNameValue;

        // Leaving sync alone if it already exists
        if (syncName != nil && [syncManager hasSyncWithName:syncName]) {
            [SFSDKMobileSyncLogger d:[self class] format:@"Sync already exists:%@ - skipping", syncName];
            continue;
        }

        id syncTypeValue = syncConfig[kSyncsConfigSyncType];
        if (![syncTypeValue isKindOfClass:[NSString class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid sync type in sync config %@ - skipping", syncName];
            continue;
        }
        SFSyncStateSyncType syncType = [SFSyncState syncTypeFromString:syncTypeValue];
        // The options are a dictionary (or absent): anything else is invalid
        id optionsValue = syncConfig[kSyncsConfigOptions];
        if (optionsValue != nil && ![optionsValue isKindOfClass:[NSDictionary class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid options in sync config %@ - skipping", syncName];
            continue;
        }
        SFSyncOptions * syncOptions = [SFSyncOptions newFromDict:optionsValue];
        id targetConfig = syncConfig[kSyncsConfigTarget];
        if (targetConfig != nil && ![targetConfig isKindOfClass:[NSDictionary class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid target in sync config %@ - skipping", syncName];
            continue;
        }
        // The target is resolved first: an invalid target type (unknown, not a string, null) is rejected, not crashed on
        id soupNameValue = syncConfig[kSyncsConfigSoupName];
        if (soupNameValue != nil && ![soupNameValue isKindOfClass:[NSString class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid soupName in sync config %@ - skipping", syncName];
            continue;
        }
        NSString* soupName = soupNameValue;
        SFSyncTarget *target = syncType == SFSyncStateSyncTypeUp ? [SFSyncUpTarget newFromDict:targetConfig] : [SFSyncDownTarget newFromDict:targetConfig];
        if (target == nil) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid target in sync config %@ - skipping", syncName];
            continue;
        }
        // A queue sync up replays the queue soup: no soupName needed in the config (type "queue" or an iOSImpl queue target)
        if (soupName == nil && syncType == SFSyncStateSyncTypeUp && [target isKindOfClass:NSClassFromString(@"SFQueueSyncUpTarget")]) {
            soupName = kSyncsConfigQueueSoupName;
        }
        if (soupName.length == 0) {
            [SFSDKMobileSyncLogger e:[self class] format:@"No soupName in sync config %@ - skipping", syncName];
            continue;
        }
        [SFSDKMobileSyncLogger d:[self class] format:@"Creating sync: %@", syncName];

        switch (syncType) {
            case SFSyncStateSyncTypeDown:
                [syncManager createSyncDown:(SFSyncDownTarget *)target options:syncOptions soupName:soupName syncName:syncName];
                break;
            case SFSyncStateSyncTypeUp:
                [syncManager createSyncUp:(SFSyncUpTarget *)target options:syncOptions soupName:soupName syncName:syncName];
                break;
        }
    }
}

- (BOOL)hasSyncs {
    return self.syncConfigs != nil && self.syncConfigs.count > 0;
}

@end
