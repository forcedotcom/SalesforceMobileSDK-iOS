/*
 Copyright (c) 2019-present, salesforce.com, inc. All rights reserved.
 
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

#import "SFSyncDownTask.h"
#import "SFSyncTarget+Internal.h"
#import "SFSyncDownTarget+Internal.h"
#import "SFRefreshSyncDownTarget.h"

@implementation SFSyncDownTask

-(instancetype) init:(SFMobileSyncSyncManager*)syncManager sync:(SFSyncState*)sync updateBlock:(SFSyncSyncManagerUpdateBlock)updateBlock {
    return [super init:syncManager sync:sync updateBlock:updateBlock];
}

- (void) runSync:(SFSyncState*)sync {
    __weak typeof (self) weakSelf = self;
    NSString* soupName = sync.soupName;
    SFSyncStateMergeMode mergeMode = sync.mergeMode;
    SFSyncDownTarget* target = (SFSyncDownTarget*) sync.target;
    NSNumber* syncId = @(sync.syncId);
    
    __block NSUInteger countFetched = 0;
    __block long long newMaxTimeStamp = sync.maxTimeStamp;
    __block NSOrderedSet* idsToSkip = nil;
    // Time stamp hold-back (leave-if-changed): the run starts at `runStart`; `holdBack` is the highest time stamp that keeps the records skipped by this run
    // (dirty ones) in the result of the next re-sync. Run-local: nothing is kept on the sync state. Not for a refresh target, which computes its own cutoff.
    long long runStart = sync.maxTimeStamp;
    __block long long holdBack = LLONG_MAX;
    BOOL holdsBack = ![target isKindOfClass:[SFRefreshSyncDownTarget class]];
    long long (^cappedTimeStamp)(long long) = ^long long(long long timeStamp) {
        return holdBack == LLONG_MAX ? timeStamp : MIN(timeStamp, MAX(holdBack, runStart));
    };
    void (^holdBackForSkipped)(NSArray *) = ^(NSArray *skippedUnits) {
        if (!holdsBack) return;
        for (NSDictionary *unit in skippedUnits) {
            long long timeStamp = [target getEarliestModificationTimeStampOfSkipped:unit];
            // A unit without a usable date cannot be placed: the time stamp stays where the run started
            holdBack = MIN(holdBack, timeStamp >= 0 ? timeStamp - 1 : runStart);
        }
    };
    __block SFSyncDownTargetFetchCompleteBlock continueFetchBlockRecurse = ^(NSArray *records) {};
    
    target.legacyIdsToSkipOfSync = nil;
    [target takeSkippedUnits];
    if (mergeMode == SFSyncStateMergeModeLeaveIfChanged && [target overridesIdsToSkip]) {
        // A target that overrides the hook gets what dev141 did: the hook is read once, its answer filters the pages (by the target key) and nothing else is checked.
        // Without an override, nothing is filtered before the save: the dirty rows are read in the transaction of the save, when a record cleaned since the fetch must not be skipped
        NSSet *legacyIds = [target legacyIdsToSkipOfTarget:target syncManager:self.syncManager soupName:soupName];
        idsToSkip = [NSOrderedSet orderedSetWithSet:legacyIds];
        target.legacyIdsToSkipOfSync = legacyIds;
    } else if (mergeMode == SFSyncStateMergeModeLeaveIfChanged && [target overridesLegacySave]) {
        // A legacy saver writes to the store itself, so the check of the save transaction does not reach it: its pages are filtered
        // with the default dirty ids read when the sync starts, as before the queue (a save that calls super is checked again in the transaction)
        idsToSkip = [NSOrderedSet orderedSetWithSet:[target legacyIdsToSkipOfTarget:target syncManager:self.syncManager soupName:soupName]];
    }
    
    SFSyncDownTargetFetchErrorBlock failBlock = ^(NSError *error) {
        [weakSelf failSync:sync failureMessage:@"Server call for sync down failed" error:error];
        continueFetchBlockRecurse = nil;
    };
    
    SFSyncDownTargetFetchCompleteBlock startFetchBlock = ^(NSArray* records) {
        __strong typeof (weakSelf) strongSelf = weakSelf;
        sync.totalSize = target.totalSize;
        [strongSelf updateSync:sync countSynched:0];
        if ([sync isRunning]) {
            continueFetchBlockRecurse(records);
        } else {
            continueFetchBlockRecurse = nil;
        }
    };
    
    SFSyncDownTargetFetchCompleteBlock continueFetchBlock = ^(NSArray* records) {
        __strong typeof (weakSelf) strongSelf = weakSelf;
        
        if (records != nil) {
            if ([self shouldStop]) {
                continueFetchBlockRecurse = nil;
                return;
            }
            
            // Some targets (e.g. briefcase) discover the total size as they fetch pages
            sync.totalSize = target.totalSize;
            
            // Figure out records to save
            NSMutableArray* removed = [NSMutableArray new];
            NSArray* recordsToSave = idsToSkip && idsToSkip.count > 0 ? [strongSelf  removeWithIds:records idsToSkip:idsToSkip idField:target.idFieldName removed:removed] : records;
            [target takeSkippedUnits];
            
            // Save to smartstore.
            // The merge mode reaches the target's (possibly overridden) cleanAndSaveRecordsToLocalStore:...syncId: through the entry point below.
            // With leave-if-changed, the dirty records are evaluated again in the transaction of the save: the snapshot above does not see a record edited since
            [target cleanAndSaveRecordsToLocalStore:self.syncManager soupName:soupName records:recordsToSave syncId:syncId mergeMode:mergeMode];
            if (target.saveError) {
                // The save (and the removal of the queue entries) was rolled back: fail rather than report records as synced
                [strongSelf failSync:sync failureMessage:@"Saving the records in the local store failed" error:target.saveError];
                continueFetchBlockRecurse = nil;
                return;
            }
            // The records that the save or the filter above left out stay behind the time stamp
            holdBackForSkipped([removed arrayByAddingObjectsFromArray:[target takeSkippedUnits]]);
            long long maxTimeStampRecords = [target getLatestModificationTimeStamp:records];
            if (maxTimeStampRecords >= 0) newMaxTimeStamp = maxTimeStampRecords > newMaxTimeStamp ? maxTimeStampRecords : newMaxTimeStamp;
            countFetched += records.count;
            
            // Updating maxTimeStamp if records are ordered by latest modification or if we have seen them all
            if ([target isSyncDownSortedByLatestModification] || countFetched == sync.totalSize) {
                sync.maxTimeStamp = cappedTimeStamp(newMaxTimeStamp);
            }
            
            // Update sync status
            [strongSelf updateSync:sync countSynched:countFetched];
            
            if ([sync isRunning]) {
                [target continueFetch:self.syncManager errorBlock:failBlock completeBlock:continueFetchBlockRecurse];
            } else {
                continueFetchBlockRecurse = nil;
            }
        }
        else {
            // In some cases (e.g. resync for refresh sync down), the totalSize is just an (over)estimation
            // As a result countFetched might never match totalSize
            sync.maxTimeStamp = cappedTimeStamp(newMaxTimeStamp);
            [target takeSkippedUnits];
            [strongSelf updateSync:sync countSynched:sync.totalSize];
            continueFetchBlockRecurse = nil;
        }
    };
    
    // initialize the alias
    continueFetchBlockRecurse = continueFetchBlock;
    
    // Start fetch
    [target startFetch:self.syncManager maxTimeStamp:sync.maxTimeStamp errorBlock:failBlock completeBlock:startFetchBlock];
}

- (NSArray*) removeWithIds:(NSArray*)records idsToSkip:(NSOrderedSet*)idsToSkip idField:(NSString*)idField removed:(NSMutableArray*)removed {
    NSMutableArray * arr = [NSMutableArray new];
    for (NSDictionary* record in records) {
        // Keep ?
        NSString* id = record[idField];
        if (!id || ![idsToSkip containsObject:id]) {
            [arr addObject:record];
        } else {
            [removed addObject:record];
        }
    }
    return arr;
}

@end
