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

#import "SFSyncTarget.h"
#import "SFSyncTarget+Internal.h"
#import "SFLayoutSyncDownTarget.h"
#import "SFMetadataSyncDownTarget.h"
#import "SFMobileSyncConstants.h"
#import "SFMobileSyncSyncManager.h"
#import <SmartStore/SFQuerySpec.h>
#import <SmartStore/SFSmartStore.h>
#import <MobileSync/MobileSync-Swift.h>

// Page size
NSUInteger const kSyncTargetPageSize = 2000;

// soups and soup fields
NSString * const kSyncTargetLocal = @"__local__";
NSString * const kSyncTargetLocallyCreated = @"__locally_created__";
NSString * const kSyncTargetLocallyUpdated = @"__locally_updated__";
NSString * const kSyncTargetLocallyDeleted = @"__locally_deleted__";
NSString * const kSyncTargetSyncId = @"__sync_id__";
NSString * const kSyncTargetLastError = @"__last_error__";

@implementation SFSyncTarget

- (instancetype)init {
    self = [super init];
    if (self) {
        self.idFieldName = kId;
        self.modificationDateFieldName = kLastModifiedDate;
    }
    return self;
}

#pragma mark - From/to dictionary

- (instancetype)initWithDict:(NSDictionary *)dict {
    if (dict == nil) dict = @{};
    
    self = [super init];
    if (self) {
        NSString *idFieldName = dict[kSFSyncTargetIdFieldNameKey];
        NSString *modificationDateFieldName = dict[kSFSyncTargetModificationDateFieldNameKey];
        self.idFieldName = (idFieldName.length > 0 ? idFieldName : kId);
        self.modificationDateFieldName = (modificationDateFieldName.length > 0 ? modificationDateFieldName : kLastModifiedDate);
    }
    return self;
}

- (NSMutableDictionary *)asDict {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[kSFSyncTargetiOSImplKey] = NSStringFromClass([self class]);
    dict[kSFSyncTargetIdFieldNameKey] = self.idFieldName;
    dict[kSFSyncTargetModificationDateFieldNameKey] = self.modificationDateFieldName;
    return dict;
}

#pragma mark - Public methods

- (void) cleanAndSaveInLocalStore:(SFMobileSyncSyncManager*)syncManager soupName:(NSString*)soupName record:(NSDictionary*)record {
    [SFSDKMobileSyncLogger d:[self class] format:@"cleanAndSaveInLocalStore:%@", record];
    [self saveInSmartStore:syncManager.store soupName:soupName records:@[record] idFieldName:self.idFieldName syncId:nil lastError:nil cleanFirst:YES /* method called from sync up - not setting syncId field then */];
}

- (void)cleanAndSaveRecordsToLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records syncId:(NSNumber *)syncId {
    // Layout and metadata targets do not save records of the app: no queue entry to drop
    BOOL drop = ![self isKindOfClass:[SFLayoutSyncDownTarget class]] && ![self isKindOfClass:[SFMetadataSyncDownTarget class]];
    [self saveInLocalStore:syncManager soupName:soupName records:records idFieldName:self.idFieldName syncId:syncId lastError:nil cleanFirst:YES dropQueueEntries:drop];
}

- (void) deleteRecordsFromLocalStore:(SFMobileSyncSyncManager*)syncManager soupName:(NSString*)soupName ids:(NSArray*)ids idField:(NSString*)idField {
    if (ids.count > 0) {
        NSMutableArray *escapedIds = [NSMutableArray arrayWithCapacity:ids.count];
        for (NSString *anId in ids) {
            [escapedIds addObject:[anId stringByReplacingOccurrencesOfString:@"'" withString:@"''"]];
        }
        NSString *smartSql = [NSString stringWithFormat:@"SELECT {%@:%@} FROM {%@} WHERE {%@:%@} IN ('%@')",
                                                        soupName, SOUP_ENTRY_ID, soupName, soupName, idField,
                                                        [escapedIds componentsJoinedByString:@"','"]];

        SFQuerySpec *querySpec = [SFQuerySpec newSmartQuerySpec:smartSql withPageSize:ids.count];
        [syncManager.store removeEntriesByQuery:querySpec fromSoup:soupName];
    }
}


- (BOOL) isLocallyCreated:(NSDictionary*)record {
    return [record[kSyncTargetLocallyCreated] boolValue];
}

- (BOOL) isLocallyUpdated:(NSDictionary*)record {
    return [record[kSyncTargetLocallyUpdated] boolValue];
}

- (BOOL) isLocallyDeleted:(NSDictionary*)record {
    return [record[kSyncTargetLocallyDeleted] boolValue];
}

- (BOOL) isDirty:(NSDictionary*)record {
    return [record[kSyncTargetLocal] boolValue];
}

- (NSOrderedSet*) getDirtyRecordIds:(SFMobileSyncSyncManager*)syncManager soupName:(NSString*)soupName idField:(NSString*)idField {
    NSString* dirtyRecordSql = [self getDirtyRecordIdsSql:soupName idField:idField];
    return [self getIdsWithQuery:dirtyRecordSql syncManager:syncManager];

}

- (NSDictionary*) getFromLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString*)soupName storeId:(NSNumber*)storeId {
    return [syncManager.store retrieveEntries:@[storeId] fromSoup:soupName][0];
}

- (NSArray<NSDictionary*>*) getFromLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString*)soupName storeIds:(NSArray<NSNumber*>*)storeIds {
    return [syncManager.store retrieveEntries:storeIds fromSoup:soupName];
}

- (void) deleteFromLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString*)soupName record:(NSDictionary*)record {
    [SFSDKMobileSyncLogger d:[self class] format:@"deleteFromLocalStore:%@", record];
    [syncManager.store removeEntries:@[record[SOUP_ENTRY_ID]] fromSoup:soupName];
}

#pragma mark - Helper methods

- (NSString*) getDirtyRecordIdsSql:(NSString*)soupName idField:(NSString*)idField {
    return [NSString stringWithFormat:@"SELECT {%@:%@} FROM {%@} WHERE {%@:%@} = '1' ORDER BY {%@:%@} ASC",
                                      soupName, idField, soupName, soupName, kSyncTargetLocal, soupName, idField];
}

- (NSOrderedSet *)getIdsWithQuery:idsSql syncManager:(SFMobileSyncSyncManager *)syncManager {
    NSMutableOrderedSet* ids = [NSMutableOrderedSet new];
    SFQuerySpec* querySpec = [SFQuerySpec newSmartQuerySpec:idsSql withPageSize:kSyncTargetPageSize];

    BOOL hasMore = YES;
    for (NSUInteger pageIndex=0; hasMore; pageIndex++) {
        NSArray* results = [syncManager.store queryWithQuerySpec:querySpec pageIndex:pageIndex error:nil];
        hasMore = (results.count == kSyncTargetPageSize);
        [ids addObjectsFromArray:[self flatten:results]];
    }
    return ids;
}

- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst {
    [self saveInLocalStore:syncManager soupName:soupName records:records idFieldName:idFieldName syncId:syncId lastError:lastError cleanFirst:cleanFirst dropQueueEntries:NO];
}

// With dropQueueEntries (sync down): the sync down overwrote these records, so the queue entries of the saved records
// (any status) are removed in the same SmartStore transaction as the save: either both are committed or none is, and no
// stale entry (e.g. a DELETE) can survive on a record that sync down restored.
// A failure is kept in saveError (first one wins), which fails the sync down.
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries {
    NSError *error = nil;
    if (![self saveInSmartStore:syncManager.store soupName:soupName records:records idFieldName:idFieldName syncId:syncId lastError:lastError cleanFirst:cleanFirst dropQueueEntries:dropQueueEntries error:&error]) {
        [SFSDKMobileSyncLogger e:[self class] format:@"Could not save the records in %@: %@", soupName, error];
        if (!self.saveError) {
            self.saveError = error;
        }
    }
}

- (void)saveInSmartStore:(SFSmartStore *)smartStore soupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst  {
    NSError *error = nil;
    if (![self saveInSmartStore:smartStore soupName:soupName records:records idFieldName:idFieldName syncId:syncId lastError:lastError cleanFirst:cleanFirst dropQueueEntries:NO error:&error]) {
        [SFSDKMobileSyncLogger e:[self class] format:@"Could not save the records in %@: %@", soupName, error];
    }
}

- (BOOL)saveInSmartStore:(SFSmartStore *)smartStore soupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries error:(NSError **)error {

    NSMutableArray* recordsFromSmartStore = [NSMutableArray new];
    NSMutableArray* recordsFromServer = [NSMutableArray new];

    for (NSDictionary * record in records) {
        NSMutableDictionary *mutableRecord = [record mutableCopy];
        if (cleanFirst) {
            [self cleanRecord:mutableRecord];
        }
        [self addSyncId:mutableRecord syncId:syncId];
        [self addLastError:mutableRecord lastError:lastError];
        if (mutableRecord[SOUP_ENTRY_ID]) {
            // Record came from smartstore
            [recordsFromSmartStore addObject:mutableRecord];
        } else {
            // Record came from server
            [recordsFromServer addObject:mutableRecord];
        }
    }

    NSMutableArray *idsToDrop = nil;
    if (dropQueueEntries) {
        idsToDrop = [NSMutableArray arrayWithCapacity:records.count];
        for (NSDictionary *record in records) {
            id recordId = record[idFieldName];
            if ([recordId isKindOfClass:[NSString class]]) {
                [idsToDrop addObject:recordId];
            }
        }
        // Checked outside of the transaction (the store cannot be called from inside one)
        if (![SFSDKSyncQueue hasQueueEntriesToDropInStore:smartStore ids:idsToDrop]) {
            idsToDrop = nil;
        }
    }

    // Saving in bulk (and dropping the queue entries), in one transaction
    __block NSError *blockError = nil;
    NSError *transactionError = nil;
    BOOL committed = [smartStore performTransaction:^(SFSmartStoreTransaction *transaction) {
        if (recordsFromSmartStore.count > 0 && ![transaction upsertEntries:recordsFromSmartStore toSoup:soupName withExternalIdPath:SOUP_ENTRY_ID error:&blockError]) {
            [transaction failWithError:blockError];
            return;
        }
        if (recordsFromServer.count > 0 && ![transaction upsertEntries:recordsFromServer toSoup:soupName withExternalIdPath:idFieldName error:&blockError]) {
            [transaction failWithError:blockError];
            return;
        }
        if (idsToDrop && ![SFSDKSyncQueue dropEntriesInTransaction:transaction soupName:soupName ids:idsToDrop error:&blockError]) {
            [transaction failWithError:blockError];
        }
    } error:&transactionError];
    if (!committed && error) {
        *error = transactionError ?: blockError;
    }
    return committed;
}

- (void) addSyncId:(NSMutableDictionary*)record syncId:(NSNumber*)syncId {
    if (syncId) {
        record[kSyncTargetSyncId] = syncId;
    }
}

- (void) addLastError:(NSMutableDictionary*)record lastError:(NSString*)lastError {
    if (lastError) {
        record[kSyncTargetLastError] = lastError;
    }
}

- (void) cleanRecord:(NSMutableDictionary*)record {
    record[kSyncTargetLocal] = @NO;
    record[kSyncTargetLocallyCreated] = @NO;
    record[kSyncTargetLocallyUpdated] = @NO;
    record[kSyncTargetLocallyDeleted] = @NO;
    record[kSyncTargetLastError] = nil;
}

- (NSArray*) flatten:(NSArray*)results {
    NSMutableArray* flatArray = [NSMutableArray new];
    for (NSArray* row in results) {
        [flatArray addObjectsFromArray:row];
    }
    return flatArray;
}

+ (NSString*) createLocalId {
    return [NSString stringWithFormat:@"local_%09d", arc4random_uniform(1000000000)];
}

+ (BOOL) isLocalId:(NSString*)recordId {
    return [recordId hasPrefix:@"local_"];
}

@end
