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
#import <objc/runtime.h>
#import <SalesforceSDKCommon/SFJsonUtils.h>
#import <SmartStore/SFQuerySpec.h>
#import <SmartStore/SFSmartStore.h>
#import <SmartStore/SFSoupIndex.h>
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

@implementation SFSyncSaveBatch

+ (instancetype)batchWithSoupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName skipFieldName:(NSString *)skipFieldName {
    SFSyncSaveBatch *batch = [SFSyncSaveBatch new];
    batch->_soupName = [soupName copy];
    batch->_records = [records copy];
    batch->_idFieldName = [idFieldName copy];
    batch->_skipFieldName = [skipFieldName copy];
    return batch;
}

@end

@interface SFSyncTarget () {
    /// Merge mode of the sync down save in progress (guarded by @synchronized(self))
    NSNumber *_saveMergeMode;
    /// Units skipped by the saves of the page in progress (guarded by @synchronized(self))
    NSMutableArray *_skippedUnits;
}
@end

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

// Entry point used by sync downs. Calls the overridable method without merge mode (so existing overrides keep working), making the merge mode available to it.
// The merge mode is kept on the target (not on the thread): an override may hand the save to another thread before calling super.
- (void)cleanAndSaveRecordsToLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records syncId:(NSNumber *)syncId mergeMode:(SFSyncStateMergeMode)mergeMode {
    NSNumber *previous;
    @synchronized (self) {
        previous = _saveMergeMode;
        _saveMergeMode = @(mergeMode);
    }
    @try {
        [self cleanAndSaveRecordsToLocalStore:syncManager soupName:soupName records:records syncId:syncId];
    } @finally {
        @synchronized (self) {
            _saveMergeMode = previous;
        }
    }
}

- (void)publishSkippedUnits:(NSArray *)units {
    if (units.count == 0) return;
    @synchronized (self) {
        if (!_skippedUnits) _skippedUnits = [NSMutableArray new];
        [_skippedUnits addObjectsFromArray:units];
    }
}

- (NSArray *)takeSkippedUnits {
    @synchronized (self) {
        NSArray *units = _skippedUnits ? [_skippedUnits copy] : @[];
        _skippedUnits = nil;
        return units;
    }
}

- (SFSyncStateMergeMode)currentSaveMergeMode {
    NSNumber *mode;
    @synchronized (self) {
        mode = _saveMergeMode;
    }
    return mode ? (SFSyncStateMergeMode)mode.integerValue : SFSyncStateMergeModeOverwrite;
}

- (void)cleanAndSaveRecordsToLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records syncId:(NSNumber *)syncId {
    [self doCleanAndSaveRecordsToLocalStore:syncManager soupName:soupName records:records syncId:syncId mergeMode:[self currentSaveMergeMode]];
}

- (void)doCleanAndSaveRecordsToLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records syncId:(NSNumber *)syncId mergeMode:(SFSyncStateMergeMode)mergeMode {
    // Layout and metadata targets do not save records of the app: no queue entry to drop
    BOOL drop = ![self isKindOfClass:[SFLayoutSyncDownTarget class]] && ![self isKindOfClass:[SFMetadataSyncDownTarget class]];
    SFSyncSkipIdsBlock skipIds = [self skipIdsBlockForMergeMode:mergeMode syncManager:syncManager soupName:soupName];
    SFSyncSaveBatch *batch = [SFSyncSaveBatch batchWithSoupName:soupName records:records idFieldName:self.idFieldName skipFieldName:skipIds ? self.idFieldName : nil];
    [self saveInLocalStore:syncManager batches:@[batch] syncId:syncId cleanFirst:YES dropQueueEntries:drop skipIds:skipIds];
}

// Saves the records of a briefcase page in one transaction: `args` holds the syncManager, the syncId and the groups of records
// ({soupName, records, idFieldName}, one per soup and key). The key of a group finds the row that a record replaces. The hook getIdsToSkip
// (target-wide key, read once) or, by default, the dirty rows of each soup by its own key decide what is skipped.
// Not part of the interface: called by selector from the briefcase target (Swift cannot see this header)
- (void)briefcaseCleanAndSaveGroups:(NSDictionary *)args {
    SFMobileSyncSyncManager *syncManager = args[@"syncManager"];
    NSNumber *syncId = args[@"syncId"];
    NSArray<NSDictionary *> *groups = args[@"groups"];
    if (groups.count == 0) return;
    BOOL leaveIfChanged = [self currentSaveMergeMode] == SFSyncStateMergeModeLeaveIfChanged;
    BOOL override = leaveIfChanged && [self overridesIdsToSkip];
    SFSyncSkipIdsBlock skipIds = leaveIfChanged ? [self skipIdsBlockForMergeMode:SFSyncStateMergeModeLeaveIfChanged syncManager:syncManager soupName:groups.firstObject[@"soupName"]] : nil;
    NSMutableArray<SFSyncSaveBatch *> *batches = [NSMutableArray new];
    for (NSDictionary *group in groups) {
        NSString *soupName = group[@"soupName"];
        NSString *idField = group[@"idFieldName"];
        SFSyncSaveBatch *batch = [SFSyncSaveBatch batchWithSoupName:soupName records:group[@"records"] idFieldName:idField
                                                     skipFieldName:!leaveIfChanged ? nil : (override ? self.idFieldName : idField)];
        if (leaveIfChanged && !override) {
            batch.skipIds = ^NSSet *(SFSmartStoreTransaction *transaction, NSError **error) {
                return [[self getDirtyRecordIdsInTransaction:transaction soupName:soupName idField:idField error:error] set];
            };
        }
        [batches addObject:batch];
    }
    [self saveInLocalStore:syncManager batches:batches syncId:syncId cleanFirst:YES dropQueueEntries:YES skipIds:override ? skipIds : nil];
}

// The class of the hierarchy of `cls` that implements `selector` (the most derived one that does not just inherit it)
- (Class)classDefiningSelector:(SEL)selector of:(Class)cls {
    while (class_getSuperclass(cls) && class_getMethodImplementation(cls, selector) == class_getMethodImplementation(class_getSuperclass(cls), selector)) {
        cls = class_getSuperclass(cls);
    }
    return cls;
}

// The ids of the getIdsToSkip hook. A target that overrides the hook (below the briefcase default) gets its full result: it may skip a key explicitly that is also
// dirty in another soup. Otherwise only the dirty records of the soup being saved are skipped, read in the transaction of the save, so that they are precise
- (NSSet *)legacyIdsToSkipOfTarget:(SFSyncDownTarget *)target syncManager:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName {
    SEL defaults = NSSelectorFromString(@"briefcaseDefaultIdsToSkip:");
    if ([target respondsToSelector:defaults]) {
        Class legacyClass = [self classDefiningSelector:@selector(getIdsToSkip:soupName:) of:[target class]];
        Class defaultsClass = [self classDefiningSelector:defaults of:[target class]];
        if (legacyClass == defaultsClass) return [NSSet set];
    }
    return [[target getIdsToSkip:syncManager soupName:soupName] set] ?: [NSSet set];
}

// Whether the target overrides getIdsToSkip (the established hook) below the class that defines the in-transaction variant
// (SFSyncDownTarget, or a target such as the briefcase one that overrides both): it then keeps its own policy
- (BOOL)overridesIdsToSkip {
    if (![self isKindOfClass:[SFSyncDownTarget class]]) return NO;
    Class legacyClass = [self classDefiningSelector:@selector(getIdsToSkip:soupName:) of:[self class]];
    Class transactionClass = [self classDefiningSelector:@selector(getIdsToSkipInTransaction:soupName:error:) of:[self class]];
    if (legacyClass == transactionClass || ![legacyClass isSubclassOfClass:transactionClass]) return NO;
    // The briefcase default (its own implementation of the hook) is not an override: its dirty ids are read in the transaction
    SEL defaults = NSSelectorFromString(@"briefcaseDefaultIdsToSkip:");
    if ([self respondsToSelector:defaults] && legacyClass == [self classDefiningSelector:defaults of:[self class]]) return NO;
    return YES;
}

// Whether an app overrides the 4-argument save (a legacy saver): it may write to the store directly, bypassing the in-transaction
// dirty check, so the sync down keeps filtering its pages with the default dirty ids (what it did before the queue).
// The overrides of the library (parent-children, briefcase) go through the transaction and need no such filter
- (BOOL)overridesLegacySave {
    Class definingClass = [self classDefiningSelector:@selector(cleanAndSaveRecordsToLocalStore:soupName:records:syncId:) of:[self class]];
    return definingClass != [SFSyncTarget class] && [NSBundle bundleForClass:definingClass] != [NSBundle bundleForClass:[SFSyncTarget class]];
}

// With leave-if-changed, the dirty records are evaluated again in the transaction of the save (the snapshot taken when the sync down started is stale for a record edited since)
- (SFSyncSkipIdsBlock)skipIdsBlockForMergeMode:(SFSyncStateMergeMode)mergeMode syncManager:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName {
    if (mergeMode != SFSyncStateMergeModeLeaveIfChanged || ![self isKindOfClass:[SFSyncDownTarget class]]) return nil;
    SFSyncDownTarget *target = (SFSyncDownTarget *)self;
    if ([self overridesIdsToSkip]) {
        // The legacy hook may read the store, which a transaction rejects: evaluate it now, outside the transaction.
        // Its result is used as it is: the target decides which records to skip
        // (read by the sync down task already: it filtered the pages with the answer, which is applied once)
        if (self.legacyIdsToSkipOfSync) return nil;
        NSSet *legacyIds = [self legacyIdsToSkipOfTarget:target syncManager:syncManager soupName:soupName];
        return ^NSSet *(SFSmartStoreTransaction *transaction, NSError **error) {
            return legacyIds;
        };
    }
    return ^NSSet *(SFSmartStoreTransaction *transaction, NSError **error) {
        return [[target getIdsToSkipInTransaction:transaction soupName:soupName error:error] set];
    };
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

- (NSOrderedSet*) getDirtyRecordIdsInTransaction:(SFSmartStoreTransaction*)transaction soupName:(NSString*)soupName idField:(NSString*)idField error:(NSError**)error {
    return [self getIdsWithQuery:[self getDirtyRecordIdsSql:soupName idField:idField] transaction:transaction error:error];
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
    return [NSString stringWithFormat:@"SELECT {%@:%@} FROM {%@} WHERE {%@:%@} IN ('true', 1) ORDER BY {%@:%@} ASC",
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

- (NSOrderedSet *)getIdsWithQuery:(NSString *)idsSql transaction:(SFSmartStoreTransaction *)transaction error:(NSError **)error {
    NSMutableOrderedSet* ids = [NSMutableOrderedSet new];
    SFQuerySpec* querySpec = [SFQuerySpec newSmartQuerySpec:idsSql withPageSize:kSyncTargetPageSize];
    BOOL hasMore = YES;
    for (NSUInteger pageIndex=0; hasMore; pageIndex++) {
        NSArray* results = [transaction queryWithQuerySpec:querySpec pageIndex:pageIndex whereArgs:nil error:error];
        if (!results) return nil;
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
    SFSyncSaveBatch *batch = [SFSyncSaveBatch batchWithSoupName:soupName records:records idFieldName:idFieldName skipFieldName:nil];
    return [self saveBatches:@[batch] inStore:smartStore syncId:syncId lastError:lastError cleanFirst:cleanFirst dropQueueEntries:dropQueueEntries skipIds:nil skippedRecords:nil error:error];
}

// Same as above for several soups, in one transaction (a record tree is saved with all its children or not at all).
// A failure is kept in saveError (first one wins), which fails the sync down.
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager batches:(NSArray<SFSyncSaveBatch *> *)batches syncId:(NSNumber *)syncId cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(SFSyncSkipIdsBlock)skipIds {
    [self saveInLocalStore:syncManager batches:batches syncId:syncId cleanFirst:cleanFirst dropQueueEntries:dropQueueEntries skipIds:skipIds skippedRecords:nil];
}

- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager batches:(NSArray<SFSyncSaveBatch *> *)batches syncId:(NSNumber *)syncId cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(SFSyncSkipIdsBlock)skipIds skippedRecords:(NSMutableArray *)skippedRecords {
    NSError *error = nil;
    if (![self saveBatches:batches inStore:syncManager.store syncId:syncId lastError:nil cleanFirst:cleanFirst dropQueueEntries:dropQueueEntries skipIds:skipIds skippedRecords:skippedRecords error:&error]) {
        [SFSDKMobileSyncLogger e:[self class] format:@"Could not save the records: %@", error];
        if (!self.saveError) {
            self.saveError = error;
        }
    }
}

- (BOOL)saveBatches:(NSArray<SFSyncSaveBatch *> *)batches inStore:(SFSmartStore *)smartStore syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(SFSyncSkipIdsBlock)skipIds skippedRecords:(NSMutableArray *)skippedRecords error:(NSError **)error {

    // Cleaned copies of the records of each batch
    NSMutableArray<NSArray *> *preparedBatches = [NSMutableArray arrayWithCapacity:batches.count];
    NSMutableArray *allIds = [NSMutableArray new];
    for (SFSyncSaveBatch *batch in batches) {
        NSMutableArray *prepared = [NSMutableArray arrayWithCapacity:batch.records.count];
        for (NSDictionary *record in batch.records) {
            NSMutableDictionary *mutableRecord = [record mutableCopy];
            if (cleanFirst) {
                [self cleanRecord:mutableRecord];
            }
            [self addSyncId:mutableRecord syncId:syncId];
            [self addLastError:mutableRecord lastError:lastError];
            [prepared addObject:mutableRecord];
            id idValue = [SFJsonUtils projectIntoJson:record path:batch.idFieldName];
            if (dropQueueEntries && [idValue isKindOfClass:[NSString class]]) {
                [allIds addObject:idValue];
            }
        }
        [preparedBatches addObject:prepared];
    }

    // Checked outside of the transaction (the store cannot be called from inside one)
    // (a record addressed by its soup entry id replaces that row whatever its Id: the check by ids does not cover it)
    BOOL addressedBySoupEntryId = NO;
    for (SFSyncSaveBatch *batch in batches) for (NSDictionary *record in batch.records) if (record[SOUP_ENTRY_ID]) addressedBySoupEntryId = YES;
    // (no queue soup, no queue entry to drop or to read)
    BOOL queueExists = [smartStore soupExists:SFSDKSyncQueue.soupName];
    BOOL drop = dropQueueEntries && queueExists && (addressedBySoupEntryId || [SFSDKSyncQueue hasQueueEntriesToDropInStore:smartStore ids:allIds]);

    // Saving in bulk (and dropping the queue entries), in one transaction
    __block NSError *blockError = nil;
    NSError *transactionError = nil;
    // The soups that can hold a record by its Id (for the references to a local id: read before the transaction)
    NSMutableArray<NSString *> *idSoups = [NSMutableArray new];
    if (drop) {
        for (NSString *name in smartStore.allSoupNames) {
            for (SFSoupIndex *index in [smartStore indicesForSoup:name]) if ([index.path isEqualToString:@"Id"]) { [idSoups addObject:name]; break; }
        }
    }
    // The records not saved because they are dirty: reported once the transaction committed
    NSMutableArray *skipped = [NSMutableArray new];
    BOOL committed = [smartStore performTransaction:^(SFSmartStoreTransaction *transaction) {
        // Leave-if-changed: dirty records are evaluated here, in the transaction that saves, so that nothing can edit a record between the check and the save
        NSSet *allIdsToSkip = nil;
        if (skipIds) {
            allIdsToSkip = skipIds(transaction, &blockError);
            if (!allIdsToSkip) {
                [transaction failWithError:blockError ?: [NSError errorWithDomain:@"SFSyncTarget" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Could not read the dirty records"}]];
                return;
            }
        }
        for (NSUInteger i = 0; i < batches.count; i++) {
            SFSyncSaveBatch *batch = batches[i];
            NSSet *idsToSkip = allIdsToSkip;
            if (batch.skipIds) {
                idsToSkip = batch.skipIds(transaction, &blockError);
                if (!idsToSkip) {
                    [transaction failWithError:blockError ?: [NSError errorWithDomain:@"SFSyncTarget" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Could not read the dirty records"}]];
                    return;
                }
            }
            NSMutableArray *recordsFromSmartStore = [NSMutableArray new];
            NSMutableArray *recordsFromServer = [NSMutableArray new];
            NSMutableArray *idsToDrop = drop ? [NSMutableArray new] : nil;
            NSMutableDictionary<NSString *, NSString *> *remaps = drop ? [NSMutableDictionary new] : nil;
            for (NSUInteger j = 0; j < preparedBatches[i].count; j++) {
                NSDictionary *record = preparedBatches[i][j];
                id skipValue = batch.skipFieldName ? [SFJsonUtils projectIntoJson:record path:batch.skipFieldName] : nil;
                if (skipValue && [idsToSkip containsObject:skipValue]) {
                    [skipped addObject:batch.records[j]];
                    continue; // dirty: record and queue entries stay as they are
                }
                // A record addressed by its soup entry id replaces that row, whatever its incoming id: the row is the one to check
                // (not when the target overrides getIdsToSkip: its answer is used as it is)
                if (batch.skipFieldName && idsToSkip.count > 0 && record[SOUP_ENTRY_ID] && ![self overridesIdsToSkip]) {
                    NSDictionary *existing = [transaction retrieveEntries:@[record[SOUP_ENTRY_ID]] fromSoup:batch.soupName error:&blockError].firstObject;
                    id existingSkipValue = existing ? [SFJsonUtils projectIntoJson:existing path:batch.skipFieldName] : nil;
                    if (existingSkipValue && [idsToSkip containsObject:existingSkipValue]) {
                        [skipped addObject:batch.records[j]];
                        continue;
                    }
                }
                // Read before the save: the row that the save replaces
                if (drop) {
                    NSString *queueId = [self queueIdOfReplacedRowForRecord:record batch:batch transaction:transaction error:&blockError];
                    if (blockError) {
                        [transaction failWithError:blockError];
                        return;
                    }
                    if (queueId) {
                        [idsToDrop addObject:queueId];
                        // The replaced row is a local one (a create that was not sent): its entries go, and what the other entries
                        // reference by its local id follows the saved record
                        id savedId = record[@"Id"];
                        if ([SFSyncTarget isLocalId:queueId] && [savedId isKindOfClass:[NSString class]] && ![savedId isEqualToString:queueId] && ![SFSyncTarget isLocalId:savedId]) {
                            remaps[queueId] = savedId;
                        }
                    }
                }
                if (record[SOUP_ENTRY_ID]) {
                    // Record came from smartstore
                    [recordsFromSmartStore addObject:record];
                } else {
                    // Record came from server
                    [recordsFromServer addObject:record];
                }
            }
            if (recordsFromSmartStore.count > 0 && ![transaction upsertEntries:recordsFromSmartStore toSoup:batch.soupName withExternalIdPath:SOUP_ENTRY_ID error:&blockError]) {
                [transaction failWithError:blockError];
                return;
            }
            if (recordsFromServer.count > 0 && ![transaction upsertEntries:recordsFromServer toSoup:batch.soupName withExternalIdPath:batch.idFieldName error:&blockError]) {
                [transaction failWithError:blockError];
                return;
            }
            if (idsToDrop.count > 0 && ![SFSDKSyncQueue dropEntriesInTransaction:transaction soupName:batch.soupName ids:idsToDrop error:&blockError]) {
                [transaction failWithError:blockError];
                return;
            }
            if (remaps.count > 0 && ![SFSDKSyncQueue remapReferencesInTransaction:transaction idMap:remaps idSoups:idSoups replacedIn:batch.soupName error:&blockError]) {
                [transaction failWithError:blockError];
                return;
            }
        }
    } error:&transactionError];
    if (!committed && error) {
        *error = transactionError ?: blockError;
    }
    if (committed && skipped.count > 0) {
        if (skippedRecords) {
            [skippedRecords addObjectsFromArray:skipped];
        } else {
            [self publishSkippedUnits:skipped];
        }
    }
    return committed;
}

// Queue entries are keyed by the record's Id, whatever the id field of the target. With another id field, the entries to
// drop are those of the Id of the row that the save replaces (read before the save; nil for a new row), not the entries of
// the value of the id field, which can be the Id of an unrelated row.
- (nullable NSString *)queueIdOfReplacedRowForRecord:(NSDictionary *)record batch:(SFSyncSaveBatch *)batch transaction:(SFSmartStoreTransaction *)transaction error:(NSError **)error {
    NSString *queueId = nil;
    NSNumber *soupEntryId = record[SOUP_ENTRY_ID];
    if (!soupEntryId && [batch.idFieldName isEqualToString:@"Id"]) {
        queueId = record[@"Id"];
    } else {
        // The id field is a path that SmartStore follows when it upserts (`Parent.Id`): resolved the same way
        id idValue = [SFJsonUtils projectIntoJson:record path:batch.idFieldName];
        if (!soupEntryId && [idValue isKindOfClass:[NSString class]]) {
            soupEntryId = [transaction lookupSoupEntryIdForSoupName:batch.soupName forFieldPath:batch.idFieldName fieldValue:idValue error:error];
        }
        if (!soupEntryId) return nil;
        // A record addressed by its soup entry id replaces that row, whatever the incoming Id: the entries are those of the row
        NSDictionary *existing = [transaction retrieveEntries:@[soupEntryId] fromSoup:batch.soupName error:error].firstObject;
        // (no fallback to the incoming Id: another row can have it, and its entries are not the ones of the row that is replaced)
        queueId = existing[@"Id"];
    }
    return [queueId isKindOfClass:[NSString class]] && queueId.length > 0 ? queueId : nil;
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
