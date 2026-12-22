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

#import "SFSyncTarget.h"

@class SFSyncDownTarget;

@class SFSmartStore;
@class SFSmartStoreTransaction;
@class SFMobileSyncSyncManager;

NS_ASSUME_NONNULL_BEGIN

/// Ids of the records not to save, computed inside the transaction of the save (nil with an error if it fails).
typedef NSSet * _Nullable (^SFSyncSkipIdsBlock)(SFSmartStoreTransaction *transaction, NSError * _Nullable * _Nullable error);

/// Records to save in one soup, as part of a save done in one transaction (a page of a sync down can span several soups).
@interface SFSyncSaveBatch : NSObject
@property (nonatomic, copy, readonly) NSString *soupName;
@property (nonatomic, copy, readonly) NSArray *records;
/// Field holding the id of the records (external id of the upsert, and id used to drop the queue entries)
@property (nonatomic, copy, readonly) NSString *idFieldName;
/// Field of the records compared to the ids to skip (nil: the records are never skipped). Its value is the record's own id, or the id of its parent for the children of a record tree.
@property (nonatomic, copy, readonly, nullable) NSString *skipFieldName;
/// Ids to skip for this batch only (the ones of the save apply when nil)
@property (nonatomic, copy, nullable) SFSyncSkipIdsBlock skipIds;
+ (instancetype)batchWithSoupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName skipFieldName:(nullable NSString *)skipFieldName;
@end

@interface SFSyncTarget ()

- (NSOrderedSet *)getIdsWithQuery:idsSql syncManager:(SFMobileSyncSyncManager *)syncManager;
- (void) cleanRecord:(NSMutableDictionary*)record;
- (NSString*) getDirtyRecordIdsSql:(NSString*)soupName idField:(NSString*)idField;
- (void) deleteRecordsFromLocalStore:(SFMobileSyncSyncManager*)syncManager soupName:(NSString*)soupName ids:(NSArray*)ids idField:(NSString*)idField;
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst;
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records idFieldName:(NSString *)idFieldName syncId:(NSNumber *)syncId lastError:(NSString *)lastError cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries;

/// Saves the batches in one transaction (see `saveInLocalStore:...dropQueueEntries:`). With `skipIds` (merge mode leave-if-changed), the ids to skip are
/// computed after the transaction started: the records whose `skipFieldName` value is in the set are neither saved nor have their queue entries dropped.
/// The ids come from the skip policy of the caller: no further dirty check is made here, so the guarantee is the one of that policy.
/// A failure is kept in saveError.
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager batches:(NSArray<SFSyncSaveBatch *> *)batches syncId:(nullable NSNumber *)syncId cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(nullable SFSyncSkipIdsBlock)skipIds;

/// Same, and reports the skipped records. With `skippedRecords`, the records that the save skipped (the objects of the batches, in order) are added to it after the
/// transaction committed (nothing is added if it rolled back) and nothing is published; without it, they are published to the target (`publishSkippedUnits:`).
- (void)saveInLocalStore:(SFMobileSyncSyncManager *)syncManager batches:(NSArray<SFSyncSaveBatch *> *)batches syncId:(nullable NSNumber *)syncId cleanFirst:(BOOL)cleanFirst dropQueueEntries:(BOOL)dropQueueEntries skipIds:(nullable SFSyncSkipIdsBlock)skipIds skippedRecords:(nullable NSMutableArray *)skippedRecords;

/// Skipped units (a record, or a record tree) of the sync down page being saved: leave-if-changed saves that did not save a record. Published after the save committed
/// (accumulates over the saves of a page), taken and cleared by the sync down task before and after each page (to keep the time stamp of a sync down behind them).
- (void)publishSkippedUnits:(NSArray *)units;
- (NSArray *)takeSkippedUnits;

/// Same as getIdsWithQuery:syncManager: but reads through the transaction (the store cannot be called from inside a transaction).
- (nullable NSOrderedSet *)getIdsWithQuery:(NSString *)idsSql transaction:(SFSmartStoreTransaction *)transaction error:(NSError * _Nullable * _Nullable)error;

/// Same as getDirtyRecordIds:soupName:idField: but reads through the transaction.
- (nullable NSOrderedSet *)getDirtyRecordIdsInTransaction:(SFSmartStoreTransaction *)transaction soupName:(NSString *)soupName idField:(NSString *)idField error:(NSError * _Nullable * _Nullable)error;

/// Whether an app overrides the 4-argument save (it may bypass the in-transaction dirty check)
- (BOOL)overridesLegacySave;

/// The merge mode of the sync down save in progress on this target, whatever the thread (overwrite outside of one). Lets overrides of cleanAndSaveRecordsToLocalStore:...syncId: honor the merge mode.
- (SFSyncStateMergeMode)currentSaveMergeMode;

/// Default save of a sync down page with the given merge mode (what the base cleanAndSaveRecordsToLocalStore:...syncId: does)
- (void)doCleanAndSaveRecordsToLocalStore:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName records:(NSArray *)records syncId:(NSNumber *)syncId mergeMode:(SFSyncStateMergeMode)mergeMode;

/// Whether the target overrides getIdsToSkip (a real override, not the briefcase default): its answer is then used as it is.
- (BOOL)overridesIdsToSkip;

/// The ids to skip for the merge mode, computed in the transaction of the save (nil for overwrite)
/// The ids of the `getIdsToSkip` hook of the target, minus the default ones of every soup (briefcase): the ones to filter out before the save.
- (NSSet *)legacyIdsToSkipOfTarget:(SFSyncDownTarget *)target syncManager:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName;
- (nullable SFSyncSkipIdsBlock)skipIdsBlockForMergeMode:(SFSyncStateMergeMode)mergeMode syncManager:(SFMobileSyncSyncManager *)syncManager soupName:(NSString *)soupName;

/// The answer of getIdsToSkip that the sync down task read once when the sync started (leave-if-changed, target that overrides the hook), and used to filter the pages. The save does not apply it again.
@property (nonatomic, strong, nullable) NSSet *legacyIdsToSkipOfSync;

/// First failure of a save done by a sync down (the save and the removal of the queue entries are rolled back). Checked by the sync down task, which fails the sync.
@property (nonatomic, strong, nullable) NSError *saveError;

@end

NS_ASSUME_NONNULL_END
