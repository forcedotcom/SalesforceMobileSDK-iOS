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

+ (BOOL)hasWellTypedValues:(NSDictionary *)dict {
    if (dict == nil) return YES;
    if (![dict isKindOfClass:[NSDictionary class]]) return NO;
    NSArray *stringKeys = @[kSFSyncTargetTypeKey, kSFSyncTargetiOSImplKey, kSFSyncTargetIdFieldNameKey, kSFSyncTargetModificationDateFieldNameKey,
                            @"externalIdFieldName", @"query", @"sobjectType", @"formFactor", @"layoutType", @"mode", @"recordTypeId", @"soupName"];
    NSArray *listKeys = @[@"createFieldlist", @"updateFieldlist", @"fieldlist"];
    for (NSString *key in stringKeys) {
        id value = dict[key];
        if (value != nil && ![value isKindOfClass:[NSString class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid target: '%@' must be a string", key];
            return NO;
        }
    }
    for (NSString *key in listKeys) {
        id value = dict[key];
        if (value != nil && ![value isKindOfClass:[NSArray class]]) {
            [SFSDKMobileSyncLogger e:[self class] format:@"Invalid target: '%@' must be a list", key];
            return NO;
        }
    }
    return YES;
}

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

// The 15 and 18 character forms of a Salesforce id are one record: the other form of `value`, nil if it has none
static NSString *otherFormOfId(NSString *value) {
    if (![value isKindOfClass:[NSString class]] || [SFSyncTarget isLocalId:value]) return nil;
    NSCharacterSet *alnum = [NSCharacterSet alphanumericCharacterSet];
    for (NSUInteger k = 0; k < value.length; k++) {
        unichar c = [value characterAtIndex:k];
        if (c > 127 || ![alnum characterIsMember:c]) return nil;
    }
    if (value.length == 18) return [value substringToIndex:15];
    if (value.length != 15) return nil;
    NSString *alphabet = @"ABCDEFGHIJKLMNOPQRSTUVWXYZ012345";
    NSMutableString *suffix = [NSMutableString string];
    for (NSUInteger chunk = 0; chunk < 3; chunk++) {
        NSUInteger bits = 0;
        for (NSUInteger k = 0; k < 5; k++) {
            unichar c = [value characterAtIndex:chunk * 5 + k];
            if (c >= 'A' && c <= 'Z') bits |= (1 << k);
        }
        [suffix appendFormat:@"%C", [alphabet characterAtIndex:bits]];
    }
    return [value stringByAppendingString:suffix];
}

// The row holding `Id` or its other form (15 / 18 characters)
static NSNumber *rowHoldingId(SFSmartStoreTransaction *transaction, NSString *soupName, NSString *recordId) {
    NSNumber *holder = [transaction lookupSoupEntryIdForSoupName:soupName forFieldPath:@"Id" fieldValue:recordId error:nil];
    if (holder) return holder;
    NSString *other = otherFormOfId(recordId);
    return other ? [transaction lookupSoupEntryIdForSoupName:soupName forFieldPath:@"Id" fieldValue:other error:nil] : nil;
}

// A row with a local change: one of the four flags is set (boolean, "true" or 1: whatever is indexed), or the queue holds an entry of the record
// (same soup, same record id; `checkQueue`: the queue soup exists). An error reading the queue counts as dirty (the row is left alone)
static BOOL rowIsDirty(NSDictionary *row, NSString *soupName, BOOL checkQueue, SFSmartStoreTransaction *transaction) {
    for (NSString *flag in @[kSyncTargetLocal, kSyncTargetLocallyCreated, kSyncTargetLocallyUpdated, kSyncTargetLocallyDeleted]) {
        id value = row[flag];
        if ([value isKindOfClass:[NSString class]] ? ([value caseInsensitiveCompare:@"true"] == NSOrderedSame || [value isEqualToString:@"1"]) : [value boolValue]) return YES;
    }
    id recordId = row[@"Id"];
    if (checkQueue && [recordId isKindOfClass:[NSString class]] && [recordId length] > 0) {
        NSString *otherForm = otherFormOfId(recordId);
        NSArray *ids = otherForm ? @[recordId, otherForm] : @[recordId];
        NSError *queueError = nil;
        NSNumber *has = [SFSDKSyncQueue hasEntriesInTransaction:transaction soupName:soupName recordIds:ids error:&queueError];
        if (!has || [has boolValue]) return YES;
    }
    return NO;
}

// `object` without the value at `path` (a dotted path goes through the nested dictionaries)
static NSMutableDictionary *dictionaryWithoutPath(NSDictionary *object, NSArray<NSString *> *path) {
    NSMutableDictionary *copy = [object mutableCopy];
    if (path.count == 1) {
        [copy removeObjectForKey:path[0]];
    } else if ([copy[path[0]] isKindOfClass:[NSDictionary class]]) {
        copy[path[0]] = dictionaryWithoutPath(copy[path[0]], [path subarrayWithRange:NSMakeRange(1, path.count - 1)]);
    }
    return copy;
}

// A save redirected to the row `holder` (it holds the incoming Id): another row may hold the incoming custom key (the server moved a unique key from
// that record to this one). Its key is stale, and left in place the lookup on the key would find two rows: it is cleared (a dotted key too), and that
// record comes back with its own key at its next sync down. A row with a local change is never touched: NO with no error then, and the record is not saved
// (its key is not settled until that change is sent)
- (BOOL)clearStaleKeyOfOtherRowForRecord:(NSDictionary *)record holder:(NSNumber *)holder batch:(SFSyncSaveBatch *)batch checkQueue:(BOOL)checkQueue transaction:(SFSmartStoreTransaction *)transaction error:(NSError **)error {
    NSString *keyField = batch.idFieldName;
    if (keyField.length == 0 || [keyField isEqualToString:@"Id"]) return YES;
    id key = [SFJsonUtils projectIntoJson:record path:keyField];
    if (![key isKindOfClass:[NSString class]]) return YES;
    NSNumber *other = [transaction lookupSoupEntryIdForSoupName:batch.soupName forFieldPath:keyField fieldValue:key error:nil];
    if (!other || [other isEqualToNumber:holder]) return YES;
    NSDictionary *row = [transaction retrieveEntries:@[other] fromSoup:batch.soupName error:error].firstObject;
    if (!row) return error ? *error == nil : YES;
    if (rowIsDirty(row, batch.soupName, checkQueue, transaction)) return NO;
    NSMutableDictionary *stale = dictionaryWithoutPath(row, [keyField componentsSeparatedByString:@"."]);
    return [transaction upsertEntries:@[stale] toSoup:batch.soupName withExternalIdPath:SOUP_ENTRY_ID error:error] != nil;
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

// With leave-if-changed, the dirty records are evaluated again in the transaction of the save (the snapshot taken when the sync down started is stale for a record edited since)
- (SFSyncSkipIdsBlock)skipIdsBlockForMergeMode:(SFSyncStateMergeMode)mergeMode syncManager:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName {
    if (mergeMode != SFSyncStateMergeModeLeaveIfChanged || ![self isKindOfClass:[SFSyncDownTarget class]]) return nil;
    SFSyncDownTarget *target = (SFSyncDownTarget *)self;
    if ([self overridesIdsToSkip]) {
        // The legacy hook may read the store, which a transaction rejects: evaluate it now, outside the transaction.
        // Its result is used as it is: the target decides which records to skip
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
    return [NSString stringWithFormat:@"SELECT {%@:%@} FROM {%@} WHERE {%@:%@} = 1 ORDER BY {%@:%@} ASC",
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
    return [self saveBatches:@[batch] inStore:smartStore syncId:syncId lastError:lastError cleanFirst:cleanFirst dropQueueEntries:dropQueueEntries skipIds:nil error:error];
}

// Same as above for several soups, in one transaction (a record tree is saved with all its children or not at all).
// A failure is kept in saveError (first one wins), which fails the sync down.
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager batches:(NSArray<SFSyncSaveBatch *> *)batches syncId:(NSNumber *)syncId cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(SFSyncSkipIdsBlock)skipIds {
    NSError *error = nil;
    if (![self saveBatches:batches inStore:syncManager.store syncId:syncId lastError:nil cleanFirst:cleanFirst dropQueueEntries:dropQueueEntries skipIds:skipIds error:&error]) {
        [SFSDKMobileSyncLogger e:[self class] format:@"Could not save the records: %@", error];
        if (!self.saveError) {
            self.saveError = error;
        }
    }
}

- (BOOL)saveBatches:(NSArray<SFSyncSaveBatch *> *)batches inStore:(SFSmartStore *)smartStore syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(SFSyncSkipIdsBlock)skipIds error:(NSError **)error {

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
            // Queue entries are keyed by the Id (the key of the target can be another field)
            if (dropQueueEntries && ![batch.idFieldName isEqualToString:@"Id"] && [record[@"Id"] isKindOfClass:[NSString class]]) {
                [allIds addObject:record[@"Id"]];
            }
        }
        [preparedBatches addObject:prepared];
    }

    // Checked outside of the transaction (the store cannot be called from inside one)
    // (a record addressed by its soup entry id replaces that row whatever its Id: the check by ids does not cover it)
    BOOL addressedBySoupEntryId = NO;
    for (SFSyncSaveBatch *batch in batches) for (NSDictionary *record in batch.records) if (record[SOUP_ENTRY_ID]) addressedBySoupEntryId = YES;
    BOOL drop = dropQueueEntries && (addressedBySoupEntryId || [SFSDKSyncQueue hasQueueEntriesToDropInStore:smartStore ids:allIds]);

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
    BOOL queueExists = [smartStore soupExists:SFSDKSyncQueue.soupName];
    // The earliest modification time of the records left unsaved because of a local change on the row holding their key (-1: none)
    __block long long unsavedMin = -1;
    NSString *modDateField = [self isKindOfClass:[SFSyncDownTarget class]] ? self.modificationDateFieldName : nil;
    void (^noteUnsaved)(NSDictionary *) = ^(NSDictionary *unsaved) {
        id stamp = modDateField ? unsaved[modDateField] : nil;
        if (![stamp isKindOfClass:[NSString class]]) return;
        long long millis = [SFMobileSyncObjectUtils getMillisFromIsoString:stamp];
        if (unsavedMin < 0 || millis < unsavedMin) unsavedMin = millis;
    };
    BOOL syncDownSave = [self isKindOfClass:[SFSyncDownTarget class]];
    BOOL committed = [smartStore performTransaction:^(SFSmartStoreTransaction *transaction) {
        // Leave-if-changed: dirty records are evaluated here, in the transaction that saves, so that nothing can edit a record between the check and the save
        NSSet *idsToSkip = nil;
        if (skipIds) {
            idsToSkip = skipIds(transaction, &blockError);
            if (!idsToSkip) {
                [transaction failWithError:blockError ?: [NSError errorWithDomain:@"SFSyncTarget" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Could not read the dirty records"}]];
                return;
            }
        }
        for (NSUInteger i = 0; i < batches.count; i++) {
            SFSyncSaveBatch *batch = batches[i];
            NSMutableArray *recordsFromSmartStore = [NSMutableArray new];
            NSMutableArray *recordsFromServer = [NSMutableArray new];
            NSMutableArray *idsToDrop = drop ? [NSMutableArray new] : nil;
            NSMutableDictionary<NSString *, NSString *> *remaps = drop ? [NSMutableDictionary new] : nil;
            for (__strong NSDictionary *record in preparedBatches[i]) {
                // A soup entry id naming a row whose Id differs from the incoming one, while another row holds the incoming Id, cannot be honored
                // (two rows would end up with the same Id and the queued edit could not replay): the save goes to the row that holds it (whatever the key of the target)
                if (record[SOUP_ENTRY_ID] && [record[@"Id"] isKindOfClass:[NSString class]] && [record[@"Id"] length] > 0) {
                    NSDictionary *carriedRow = [transaction retrieveEntries:@[record[SOUP_ENTRY_ID]] fromSoup:batch.soupName error:&blockError].firstObject;
                    if (blockError) {
                        [transaction failWithError:blockError];
                        return;
                    }
                    if (carriedRow && ![carriedRow[@"Id"] isEqual:record[@"Id"]]) {
                        NSNumber *holder = [transaction lookupSoupEntryIdForSoupName:batch.soupName forFieldPath:@"Id" fieldValue:record[@"Id"] error:nil];
                        if (holder && ![holder isEqualToNumber:record[SOUP_ENTRY_ID]]) {
                            if (![self clearStaleKeyOfOtherRowForRecord:record holder:holder batch:batch checkQueue:queueExists transaction:transaction error:&blockError]) {
                                if (blockError) {
                                    [transaction failWithError:blockError];
                                    return;
                                }
                                noteUnsaved(record);
                                continue;
                            }
                            NSMutableDictionary *byId = [record mutableCopy];
                            byId[SOUP_ENTRY_ID] = holder;
                            record = byId;
                        }
                    }
                }
                // A sync down save addressed to a row (its soup entry id) whose Id matches, by another key than the Id: another row can still hold the incoming
                // key (the server moved it). The check of the key holders is made for that row as well
                if (syncDownSave && record[SOUP_ENTRY_ID] && ![batch.idFieldName isEqualToString:@"Id"]) {
                    if (![self clearStaleKeyOfOtherRowForRecord:record holder:record[SOUP_ENTRY_ID] batch:batch checkQueue:queueExists transaction:transaction error:&blockError]) {
                        if (blockError) {
                            [transaction failWithError:blockError];
                            return;
                        }
                        noteUnsaved(record);
                        continue;
                    }
                }
                // No soup entry id, and the save goes by another key than the Id: the record can carry the Id of a row that has another value of that
                // key (the key changed on the server). The key would not find that row and the save would insert a second row with the same Id
                if (!record[SOUP_ENTRY_ID] && ![batch.idFieldName isEqualToString:@"Id"] && [record[@"Id"] isKindOfClass:[NSString class]] && [record[@"Id"] length] > 0) {
                    NSNumber *holder = rowHoldingId(transaction, batch.soupName, record[@"Id"]);
                    if (holder) {
                        NSDictionary *holderRow = [transaction retrieveEntries:@[holder] fromSoup:batch.soupName error:&blockError].firstObject;
                        if (blockError) {
                            [transaction failWithError:blockError];
                            return;
                        }
                        id incomingKey = [SFJsonUtils projectIntoJson:record path:batch.idFieldName];
                        id holderKey = [SFJsonUtils projectIntoJson:holderRow path:batch.idFieldName];
                        if (incomingKey && ![incomingKey isEqual:holderKey]) {
                            if (![self clearStaleKeyOfOtherRowForRecord:record holder:holder batch:batch checkQueue:queueExists transaction:transaction error:&blockError]) {
                                if (blockError) {
                                    [transaction failWithError:blockError];
                                    return;
                                }
                                noteUnsaved(record);
                                continue;
                            }
                            NSMutableDictionary *byHolder = [record mutableCopy];
                            byHolder[SOUP_ENTRY_ID] = holder;
                            record = byHolder;
                        }
                    }
                }
                // Keyed by Id, and the row holds the other form of it (15 / 18 characters): it is the same record, the save replaces that row (and its entries)
                if (!record[SOUP_ENTRY_ID] && [batch.idFieldName isEqualToString:@"Id"] && [record[@"Id"] isKindOfClass:[NSString class]]) {
                    NSString *otherForm = otherFormOfId(record[@"Id"]);
                    if (otherForm && ![transaction lookupSoupEntryIdForSoupName:batch.soupName forFieldPath:@"Id" fieldValue:record[@"Id"] error:nil]) {
                        NSNumber *otherRow = [transaction lookupSoupEntryIdForSoupName:batch.soupName forFieldPath:@"Id" fieldValue:otherForm error:nil];
                        if (otherRow) {
                            NSMutableDictionary *byOtherForm = [record mutableCopy];
                            byOtherForm[SOUP_ENTRY_ID] = otherRow;
                            record = byOtherForm;
                        }
                    }
                }
                // Leave-if-changed: the row that the save replaces is read here, with its flags (the indexes of the flags can miss it: a boolean in
                // an integer index) and the queue
                if (skipIds && ![self overridesIdsToSkip]) {
                    NSNumber *existingId = record[SOUP_ENTRY_ID];
                    id existingKey = [SFJsonUtils projectIntoJson:record path:batch.idFieldName];
                    if (!existingId && [existingKey isKindOfClass:[NSString class]]) {
                        existingId = [transaction lookupSoupEntryIdForSoupName:batch.soupName forFieldPath:batch.idFieldName fieldValue:existingKey error:nil];
                    }
                    NSDictionary *existingRow = existingId ? [transaction retrieveEntries:@[existingId] fromSoup:batch.soupName error:&blockError].firstObject : nil;
                    if (blockError) {
                        [transaction failWithError:blockError];
                        return;
                    }
                    if (existingRow && rowIsDirty(existingRow, batch.soupName, queueExists, transaction)) {
                        continue; // dirty: record and queue entries stay as they are
                    }
                }
                id skipValue = batch.skipFieldName ? [SFJsonUtils projectIntoJson:record path:batch.skipFieldName] : nil;
                NSString *skipOtherForm = [skipValue isKindOfClass:[NSString class]] ? otherFormOfId(skipValue) : nil;
                if (skipValue && ([idsToSkip containsObject:skipValue] || (skipOtherForm && [idsToSkip containsObject:skipOtherForm]))) {
                    continue; // dirty: record and queue entries stay as they are
                }
                // A target overriding getIdsToSkip answers with record ids: the incoming Id is compared too when the save goes by another key
                if (batch.skipFieldName && ![batch.skipFieldName isEqualToString:@"Id"] && [self overridesIdsToSkip] && [record[@"Id"] isKindOfClass:[NSString class]] && [idsToSkip containsObject:record[@"Id"]]) {
                    continue;
                }
                // A record addressed by its soup entry id replaces that row, whatever its incoming id: the row is the one to check
                // (not when the target overrides getIdsToSkip: its answer is used as it is)
                if (batch.skipFieldName && idsToSkip.count > 0 && record[SOUP_ENTRY_ID] && ![self overridesIdsToSkip]) {
                    NSDictionary *existing = [transaction retrieveEntries:@[record[SOUP_ENTRY_ID]] fromSoup:batch.soupName error:&blockError].firstObject;
                    id existingSkipValue = existing ? [SFJsonUtils projectIntoJson:existing path:batch.skipFieldName] : nil;
                    if (existingSkipValue && [idsToSkip containsObject:existingSkipValue]) {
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
                        // The entries of the record are those under any form of its Id
                        NSString *incomingId = record[@"Id"];
                        if ([incomingId isKindOfClass:[NSString class]] && ![incomingId isEqualToString:queueId] && [otherFormOfId(incomingId) isEqualToString:queueId]) {
                            [idsToDrop addObject:incomingId];
                        }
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
    if (committed && unsavedMin >= 0) {
        @synchronized (self) {
            if (!self.unsavedMinTimeStamp || self.unsavedMinTimeStamp.longLongValue > unsavedMin) self.unsavedMinTimeStamp = @(unsavedMin);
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
