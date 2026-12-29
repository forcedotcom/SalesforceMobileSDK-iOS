# MobileSync — Salesforce Mobile SDK for iOS

This document covers the MobileSync library in `libs/MobileSync`. Classes are prefixed with `SF` (Obj-C) or live in the `MobileSync` Swift module.

For cross-platform concepts (architecture, data flows, conflict resolution) see the [workspace-level MobileSync doc](../../../SalesforceMobileSDK-Workspace/docs/mobilesync/README.md).

---

## Table of Contents

1. [File Structure](#file-structure)
2. [SFMobileSyncSyncManager](#sfmobilesyncsyncmanager)
3. [SFSyncState](#sfsyncstate)
4. [SFSyncOptions](#sfsyncoptions)
5. [Sync-Down Targets](#sync-down-targets)
6. [Sync-Up Targets](#sync-up-targets)
7. [Sync-Up Queue and Local Write API](#sync-up-queue-and-local-write-api)
8. [Layout and Metadata Sync](#layout-and-metadata-sync)
9. [Swift Extensions and Combine Support](#swift-extensions-and-combine-support)
10. [JSON-Driven Configuration](#json-driven-configuration)
11. [Testing](#testing)

---

## File Structure

```
libs/MobileSync/Classes/
├── Manager/           SFMobileSyncSyncManager, task classes, LayoutSyncManager, MetadataSyncManager
├── Target/            All sync target classes
├── Model/             SFLayout, SFMetadata, SFObject, SFMobileSyncPersistableObject
├── Config/            SFSDKSyncsConfig
├── Util/              SFSyncState, SFSyncOptions, SFParentInfo, SFChildrenInfo,
│                      BriefcaseObjectInfo, SFSDKSoqlMutator, SFMobileSyncConstants,
│                      SyncQueue (Swift)
├── BatchSyncUpTarget.swift
├── CollectionSyncUpTarget.swift
├── Target/QueueSyncUpTarget.swift   (replays the sync-up queue)
├── Manager/QueueSyncUpTask.swift    (task run for QueueSyncUpTarget)
└── SyncTarget.swift   (Swift helpers on SyncDownTarget)
Extensions/
├── MobileSync.swift   (Swift/Combine extensions on SFMobileSyncSyncManager)
└── SyncManager+LocalWrite.swift   (createLocal / updateLocal / deleteLocal)
```

---

## SFMobileSyncSyncManager

`Manager/SFMobileSyncSyncManager.h`

Central coordinator. One instance per user + SmartStore. Work is dispatched on a serial queue (`com.salesforce.mobilesync.manager.syncmanager.QUEUE`).

### Singleton Access

```objc
+ (instancetype)sharedInstance:(SFUserAccount *)user;

+ (instancetype)sharedInstanceForStore:(nullable NSString *)storeName
                           userAccount:(SFUserAccount *)userAccount;

+ (nullable instancetype)sharedInstanceForStore:(SFSmartStore *)store;
```

### Manager State Machine

```objc
typedef NS_ENUM(NSInteger, SFSyncManagerState) {
    SFSyncManagerStateAcceptingSyncs,  // normal
    SFSyncManagerStateStopRequested,   // stop called, active syncs finishing
    SFSyncManagerStateStopped          // all active syncs done
};
```

`stop:` → `StopRequested`. Each active task checks `shouldStop` and moves its sync to `STOPPED`. When the last active sync finishes, the manager moves to `Stopped`.

`restart:restartStoppedSyncs:updateBlock:error:` → back to `AcceptingSyncs`. Pass `restartStoppedSyncs=YES` to automatically re-run all `STOPPED` syncs.

### Key Sync Methods

```objc
// Create without running
- (SFSyncState *)createSyncDown:(SFSyncDownTarget *)target
                        options:(SFSyncOptions *)options
                       soupName:(NSString *)soupName
                       syncName:(nullable NSString *)syncName;

// Create and run
- (nullable SFSyncState *)syncDownWithTarget:(SFSyncDownTarget *)target
                                     options:(SFSyncOptions *)options
                                    soupName:(NSString *)soupName
                                    syncName:(nullable NSString *)syncName
                                 updateBlock:(SFSyncSyncManagerUpdateBlock)updateBlock
                                       error:(NSError **)error;

- (nullable SFSyncState *)syncUpWithTarget:(SFSyncUpTarget *)target
                                   options:(SFSyncOptions *)options
                                  soupName:(NSString *)soupName
                                  syncName:(nullable NSString *)syncName
                               updateBlock:(SFSyncSyncManagerUpdateBlock)updateBlock
                                     error:(NSError **)error;

// Re-run (incremental)
- (nullable SFSyncState *)reSync:(NSNumber *)syncId
                     updateBlock:(SFSyncSyncManagerUpdateBlock)updateBlock
                           error:(NSError **)error;

- (nullable SFSyncState *)reSyncByName:(NSString *)syncName
                           updateBlock:(SFSyncSyncManagerUpdateBlock)updateBlock
                                 error:(NSError **)error;

// Ghost cleanup
- (BOOL)cleanResyncGhosts:(NSNumber *)syncId
     completionStatusBlock:(SFSyncSyncManagerCompletionStatusBlock)completionStatusBlock
                     error:(NSError **)error;
```

Block type:
```objc
typedef void (^SFSyncSyncManagerUpdateBlock)(SFSyncState *sync);
typedef void (^SFSyncSyncManagerCompletionStatusBlock)(SFSyncStateStatus syncStatus, NSInteger numRecords);
```

### Query / Management

```objc
- (nullable SFSyncState *)getSyncStatus:(NSNumber *)syncId;
- (nullable SFSyncState *)getSyncStatusByName:(NSString *)name;
- (BOOL)hasSyncWithName:(NSString *)name;
- (void)deleteSync:(NSNumber *)syncId;
- (void)deleteSyncByName:(NSString *)name;
```

### Error Constants

| Constant | Meaning |
|---|---|
| `kSFSyncManagerStoppedError` | Manager not accepting syncs |
| `kSFSyncManagerCannotRestartError` | Restart failed |
| `kSFSyncAlreadyRunningError` | Sync already in progress |
| `kSFSyncNotExistError` | No sync with given id/name |
| `kSFSyncManagerCanOnlyRunCleanGhostsForSyncDown` | Ghost cleanup attempted on a sync-up |

---

## SFSyncState

`Util/SFSyncState.h`

Persisted as entries in `syncs_soup` (JSON1 indexes on `type`, `name`, `status`).

### Key Properties

```objc
@property (nonatomic, readonly) NSInteger syncId;
@property (nonatomic, strong, readonly) NSString *name;          // nil for anonymous syncs
@property (nonatomic, readonly) SFSyncStateSyncType type;        // syncDown | syncUp
@property (nonatomic, strong, readonly) NSString *soupName;
@property (nonatomic, strong, readonly) SFSyncTarget *target;
@property (nonatomic, strong, readonly) SFSyncOptions *options;
@property (nonatomic) SFSyncStateStatus status;
@property (nonatomic) NSInteger progress;                        // 0–100
@property (nonatomic) NSInteger totalSize;                       // −1 until known
@property (nonatomic) long long maxTimeStamp;                    // epoch ms; incremental sync watermark
@property (nonatomic, readonly) NSInteger startTime;
@property (nonatomic, readonly) NSInteger endTime;
@property (nonatomic) NSString *error;                           // JSON string
```

`mergeMode` is a computed property delegating to `self.options.mergeMode`.

### Status Enum

```objc
typedef NS_ENUM(NSInteger, SFSyncStateStatus) {
    SFSyncStateStatusNew,
    SFSyncStateStatusRunning,
    SFSyncStateStatusDone,
    SFSyncStateStatusFailed,
    SFSyncStateStatusStopped
};
```

`NEW` → `RUNNING` → `DONE` / `FAILED` / `STOPPED`  
`STOPPED` → `RUNNING` (via `reSync`)

### Merge Mode Enum

```objc
typedef NS_ENUM(NSInteger, SFSyncStateMergeMode) {
    SFSyncStateMergeModeOverwrite,
    SFSyncStateMergeModeLeaveIfChanged
};
```

### Factory and Lookup

```objc
+ (SFSyncState *)newSyncDownWithOptions:(SFSyncOptions *)options
                                 target:(SFSyncDownTarget *)target
                               soupName:(NSString *)soupName
                                   name:(nullable NSString *)name
                                  store:(SFSmartStore *)store;

+ (SFSyncState *)newSyncUpWithOptions:(SFSyncOptions *)options
                               target:(SFSyncUpTarget *)target
                             soupName:(NSString *)soupName
                                 name:(nullable NSString *)name
                                store:(SFSmartStore *)store;

+ (nullable SFSyncState *)byId:(NSNumber *)syncId store:(SFSmartStore *)store;
+ (nullable SFSyncState *)byName:(NSString *)name store:(SFSmartStore *)store;

+ (void)setupSyncsSoupIfNeeded:(SFSmartStore *)store;
+ (void)cleanupSyncsSoupIfNeeded:(SFSmartStore *)store;  // RUNNING → STOPPED on startup
```

---

## SFSyncOptions

`Util/SFSyncOptions.h`

```objc
@property (nonatomic, strong, readonly) NSArray *fieldlist;          // sync-up fields
@property (nonatomic, readonly) SFSyncStateMergeMode mergeMode;
```

### Factory Methods

```objc
+ (SFSyncOptions *)newSyncOptionsForSyncDown:(SFSyncStateMergeMode)mergeMode;
+ (SFSyncOptions *)newSyncOptionsForSyncUp:(NSArray *)fieldlist;
+ (SFSyncOptions *)newSyncOptionsForSyncUp:(NSArray *)fieldlist
                                 mergeMode:(SFSyncStateMergeMode)mergeMode;
```

---

## Sync-Down Targets

### Target Class Hierarchy

```
SFSyncDownTarget (abstract)
├── SFSoqlSyncDownTarget
│   └── SFParentChildrenSyncDownTarget
├── SFSoslSyncDownTarget
├── SFMruSyncDownTarget
├── SFRefreshSyncDownTarget
├── BriefcaseSyncDownTarget   (Swift)
├── SFLayoutSyncDownTarget
└── SFMetadataSyncDownTarget
```

Custom targets: add `iOSImpl` key to the target JSON with the Obj-C class name. `SFSyncDownTarget.newFromDict:` uses it for deserialization.

### Dirty-Flag Constants (on all soup records)

| Constant | Field | Meaning |
|---|---|---|
| `kSyncTargetLocal` | `__local__` | Has unsynchronized changes |
| `kSyncTargetLocallyCreated` | `__locally_created__` | Created offline |
| `kSyncTargetLocallyUpdated` | `__locally_updated__` | Updated offline |
| `kSyncTargetLocallyDeleted` | `__locally_deleted__` | Pending deletion |
| `kSyncTargetSyncId` | `__sync_id__` | Which sync last wrote this record |
| `kSyncTargetLastError` | `__last_error__` | Last server error JSON |

---

### SFSoqlSyncDownTarget

```objc
+ (instancetype)newSyncTarget:(NSString *)query;
+ (instancetype)newSyncTarget:(NSString *)query maxBatchSize:(NSInteger)maxBatchSize;
+ (instancetype)newSyncTargetWithIdFieldName:(NSString *)idFieldName
                    modificationDateFieldName:(NSString *)modificationDateFieldName
                                        query:(NSString *)query
                                 maxBatchSize:(NSInteger)maxBatchSize;
```

Query is auto-mutated at construction: `Id`, `LastModifiedDate`, and an ORDER BY clause are injected if absent.

`isSyncDownSortedByLatestModification` returns `YES` when ORDER BY is `LastModifiedDate`. When `YES`, `SFSyncDownTask` updates `maxTimeStamp` incrementally per page.

**Time stamp hold-back (`LEAVE_IF_CHANGED`):** two things are separate here: the checkpoint that is stored, and whether the next re-sync can fetch a record again.

- *Stored checkpoint.* When a run skips records (they have local changes, or the target's `getIdsToSkip` hook or the save left them out), the stored `maxTimeStamp` is held at the earliest skipped modification date minus 1 ms, instead of the maximum of the records fetched. This holds for every target except `RefreshSyncDownTarget` (which computes its own cutoff). The capped `maxTimeStamp` is persisted on the sync state like any checkpoint; only the skip tracking that computes it is transient (it is never stored on the sync state). The hold-back applies to every page of a sorted sync as well as to the end of an unsorted one, and never goes below the time stamp the run started from. A skipped record without a usable modification date keeps the checkpoint where the run started. For a parent-children target, a skipped tree is held by the earliest date of the parent and its children; for a Briefcase, the target's `modificationDateFieldName` is used. `OVERWRITE` skips nothing, so nothing is held. After a stopped run, the next re-sync starts its cursor 1 ms before the stored checkpoint, as before; the checkpoint that run finally stores need not stay 1 ms below the previous run's value (it is capped again from the new start).
- *Refetch eligibility.* A held checkpoint only makes the record eligible: a target whose query does not filter on the checkpoint the same way (a bounded query result window, or the Briefcase priming stamp) can still leave a skipped record out of the next fetch, and it is then not fetched again until it changes on the server.

**reSync filter:**
```objc
+ (NSString *)addFilterForReSync:(NSString *)query
                modDateFieldName:(NSString *)modDateFieldName
                    maxTimeStamp:(long long)maxTimeStamp;
// Appends: WHERE/AND LastModifiedDate > <ISO8601>
```

---

### SFSoslSyncDownTarget

```objc
+ (instancetype)newSyncTarget:(NSString *)query;
```

One-shot — no pagination, no incremental timestamp.

---

### SFMruSyncDownTarget

```objc
+ (instancetype)newSyncTarget:(NSArray *)fieldlist objectType:(NSString *)objectType;
```

Fetches `recentItems` from `/sobjects/<objectType>` describe, then runs SOQL `WHERE Id IN (...)`. No incremental sync.

---

### SFRefreshSyncDownTarget

```objc
+ (instancetype)newSyncTarget:(NSArray *)fieldlist
                   objectType:(NSString *)objectType
                     soupName:(NSString *)soupName;

+ (instancetype)newSyncTarget:(NSArray *)fieldlist
                   objectType:(NSString *)objectType
                     soupName:(NSString *)soupName
              countIdsPerSoql:(NSUInteger)countIdsPerSoql;  // default 500
```

Paginates local IDs. First run fetches all; `reSync` fetches only records changed since the local max timestamp.

---

### BriefcaseSyncDownTarget (Swift)

```swift
@objc(SFBriefcaseSyncDownTarget)
public class BriefcaseSyncDownTarget: SyncDownTarget {
    @objc public init(infos: [BriefcaseObjectInfo])
}
```

`BriefcaseObjectInfo` fields: `sobjectType`, `fieldlist`, `idFieldName`, `modificationDateFieldName`, `soupName`.

Uses `/connect/briefcase/priming-records` with relay-token pagination. `totalSize` is an estimate: the number of ids discovered so far, plus one while the server has more pages, so the sync only completes once the target has returned its last page (`SFSyncDownTask` re-reads `target.totalSize` after each fetch). Fetches full records via Collection Retrieve. Routes records to different soups based on `attributes.type`. A page is saved in one transaction, one group per soup and record key (each object type uses its own `idFieldName`): a failure rolls back every soup of the page and its queue entry drops. Ghost cleanup paginates the priming API without a timestamp filter.

---

### SFParentChildrenSyncDownTarget

```objc
+ (instancetype)newSyncTargetWithParentInfo:(SFParentInfo *)parentInfo
                            parentFieldlist:(NSArray<NSString *> *)parentFieldlist
                           parentSoqlFilter:(NSString *)parentSoqlFilter
                               childrenInfo:(SFChildrenInfo *)childrenInfo
                          childrenFieldlist:(NSArray<NSString *> *)childrenFieldlist
                           relationshipType:(SFParentChildrenRelationshipType)relationshipType;
```

`SFParentInfo` properties: `sobjectType`, `soupName`, `idFieldName`, `modificationDateFieldName`, `externalIdFieldName`.

`SFChildrenInfo` extends `SFParentInfo` with: `sobjectTypePlural`, `parentIdFieldName`.

Generates a nested SOQL with a subquery and a semi-join reSync filter. Saves parents and children to separate soups in one transaction.

`SFParentChildrenRelationshipType` enum: `SFParentChildrenRelationshipTypeLookup`, `SFParentChildrenRelationshipTypeMasterDetail`.

---

### SFLayoutSyncDownTarget

```objc
+ (instancetype)newSyncTarget:(NSString *)objectAPIName
                   formFactor:(nullable NSString *)formFactor
                   layoutType:(nullable NSString *)layoutType
                         mode:(nullable NSString *)mode
                 recordTypeId:(nullable NSString *)recordTypeId;
```

Fetches `/ui-api/layout/<objectAPIName>`. SmartStore key: `"<objectAPIName>-<formFactor>-<layoutType>-<mode>-<recordTypeId>"`. Ghost cleanup is a no-op.

---

### SFMetadataSyncDownTarget

```objc
+ (instancetype)newSyncTarget:(NSString *)objectType;
```

Fetches `/sobjects/<objectType>/describe`. SmartStore key = `objectType`. Ghost cleanup is a no-op.

---

## Sync-Up Targets

### Target Class Hierarchy

```
SFSyncUpTarget (base, Obj-C)
├── SFBatchSyncUpTarget    (Composite Batch API; max 25/call; Obj-C + Swift)
│   └── CollectionSyncUpTarget  (Collections API; max 200/call; Swift) ← DEFAULT
└── SFParentChildrenSyncUpTarget  (one parent-tree per Composite Batch; Obj-C)

SFAdvancedSyncUpTarget (protocol) — adopted by all three above
```

`CollectionSyncUpTarget` is the default when the target JSON has no `iOSImpl` key.

---

### SFSyncUpTarget

`Target/SFSyncUpTarget.h`

```objc
@property (nonatomic, strong, readonly) NSArray<NSString*> *createFieldlist;
@property (nonatomic, strong, readonly) NSArray<NSString*> *updateFieldlist;
@property (nonatomic, copy) NSString *externalIdFieldName;   // enables upsert

+ (instancetype)newSyncTarget;
+ (instancetype)newSyncTargetWithCreateFieldlist:(nullable NSArray *)createFieldlist
                                 updateFieldlist:(nullable NSArray *)updateFieldlist;
```

Server operations (overrideable):

```objc
- (void)createOnServer:(SFMobileSyncSyncManager *)syncManager
                record:(NSDictionary *)record
             fieldlist:(NSArray *)fieldlist
       completionBlock:(SFSyncUpTargetCompleteBlock)completionBlock
             failBlock:(SFSyncUpTargetErrorBlock)failBlock;

- (void)updateOnServer:(SFMobileSyncSyncManager *)syncManager
                record:(NSDictionary *)record
             fieldlist:(NSArray *)fieldlist
       completionBlock:(SFSyncUpTargetCompleteBlock)completionBlock
             failBlock:(SFSyncUpTargetErrorBlock)failBlock;

- (void)deleteOnServer:(SFMobileSyncSyncManager *)syncManager
                record:(NSDictionary *)record
       completionBlock:(SFSyncUpTargetCompleteBlock)completionBlock
             failBlock:(SFSyncUpTargetErrorBlock)failBlock;
```

If `externalIdFieldName` is set and has a non-local server ID value, `createOnServer:` uses `PATCH /sobjects/<Type>/<extIdField>/<value>` (upsert).

Conflict detection:

```objc
- (void)isNewerThanServer:(SFMobileSyncSyncManager *)syncManager
                   record:(NSDictionary *)record
              resultBlock:(SFSyncUpRecordNewerThanServerBlock)resultBlock;
// resultBlock: ^(BOOL isNewerThanServer)
```

Returns `YES` (proceed) for locally created records, when local mod date is nil, or when local `LastModifiedDate >= server LastModifiedDate`.

---

### SFAdvancedSyncUpTarget Protocol

```objc
@protocol SFAdvancedSyncUpTarget <NSObject>
@property (nonatomic, assign, readonly) NSUInteger maxBatchSize;
- (void)syncUpRecords:(SFMobileSyncSyncManager *)syncManager
              records:(NSArray *)records
            fieldlist:(NSArray *)fieldlist
            mergeMode:(SFSyncStateMergeMode)mergeMode
         syncSoupName:(NSString *)syncSoupName
      completionBlock:(SFSyncUpTargetCompleteBlock)completionBlock
            failBlock:(SFSyncUpTargetErrorBlock)failBlock;
@end
```

---

### SFBatchSyncUpTarget

```objc
+ (instancetype)newSyncTarget;
+ (instancetype)newSyncTargetWithCreateFieldlist:(nullable NSArray *)createFieldlist
                                 updateFieldlist:(nullable NSArray *)updateFieldlist;
+ (instancetype)newSyncTargetWithCreateFieldlist:(nullable NSArray *)createFieldlist
                                 updateFieldlist:(nullable NSArray *)updateFieldlist
                                    maxBatchSize:(NSUInteger)maxBatchSize;
```

Uses `/composite/batch`. Max batch size: 25.

---

### CollectionSyncUpTarget (Swift)

```swift
@objc(SFCollectionSyncUpTarget)
public class CollectionSyncUpTarget: BatchSyncUpTarget {
    @objc public override class func newSyncTarget() -> Self
    @objc public override class func newSyncTarget(
        createFieldlist: [String]?,
        updateFieldlist: [String]?
    ) -> Self
}
```

Default target. Groups requests by operation type and sends each group via `/composite/sobjects`. Max batch size: 200.

Overrides `areNewerThanServer:` to batch-fetch `LastModifiedDate` via Collection Retrieve.

---

### SFParentChildrenSyncUpTarget

```objc
+ (instancetype)newSyncTargetWithParentInfo:(SFParentInfo *)parentInfo
                     parentCreateFieldlist:(NSArray<NSString*>*)parentCreateFieldlist
                     parentUpdateFieldlist:(NSArray<NSString*>*)parentUpdateFieldlist
                              childrenInfo:(SFChildrenInfo *)childrenInfo
                   childrenCreateFieldlist:(NSArray<NSString*>*)childrenCreateFieldlist
                   childrenUpdateFieldlist:(NSArray<NSString*>*)childrenUpdateFieldlist
                          relationshipType:(SFParentChildrenRelationshipType)relationshipType;
```

Max batch size: 1 (one parent + children per request). Uses `@{refId.id}` substitution for child creates referencing a new parent's server ID.

`isNewerThanServer:` checks parent and all children timestamps in a single SOQL.

#### Fieldlist Configuration

Both the parent and children fieldlists passed to `SFParentChildrenSyncUpTarget` must contain only **user-writable fields**. Salesforce will reject the Composite API request with `INVALID_FIELD_FOR_INSERT_UPDATE` if any of the following system/audit fields are included:

- `Id`
- `CreatedDate`
- `LastModifiedDate`
- `SystemModstamp`
- `IsDeleted`

**The child's `parentIdFieldName` must not appear in `childrenCreateFieldlist`.** When a child record is being created alongside a new parent, the SDK injects the parent reference automatically using `@{refId.id}` substitution in the Composite API request body. This tells Salesforce to resolve the child's lookup field to the server-assigned ID of the just-created parent record. If you also include that field name explicitly in `childrenCreateFieldlist`, the request will contain a conflicting explicit value alongside the reference substitution, and Salesforce will return `INVALID_FIELD_FOR_INSERT_UPDATE`.

The `parentIdFieldName` **may** appear in `childrenUpdateFieldlist` when updating existing child records (where no reference substitution is used), provided the field is user-writable in that context.

**Example — Account (parent) + Contact (child)**

```objc
// CORRECT
SFParentInfo *parentInfo = [SFParentInfo newWithSObjectType:@"Account"
                                                   soupName:@"accounts"
                                                      idFieldName:@"Id"
                                         modificationDateFieldName:@"LastModifiedDate"
                                                        externalIdFieldName:nil];

SFChildrenInfo *childrenInfo = [SFChildrenInfo newWithSObjectType:@"Contact"
                                                   soupName:@"contacts"
                                          parentIdFieldName:@"AccountId"  // lookup to Account
                                                idFieldName:@"Id"
                                   modificationDateFieldName:@"LastModifiedDate"];

// AccountId is intentionally absent from childrenCreateFieldlist — the SDK substitutes it automatically.
SFParentChildrenSyncUpTarget *target =
    [SFParentChildrenSyncUpTarget newSyncTargetWithParentInfo:parentInfo
                                         parentCreateFieldlist:@[@"Name", @"BillingCity"]     // no Id, CreatedDate, etc.
                                         parentUpdateFieldlist:@[@"Name", @"BillingCity"]
                                                  childrenInfo:childrenInfo
                                       childrenCreateFieldlist:@[@"LastName", @"FirstName"]   // AccountId omitted
                                       childrenUpdateFieldlist:@[@"LastName", @"FirstName", @"AccountId"]
                                              relationshipType:SFParentChildrenRelationshipTypeMasterDetail];

// INCORRECT — causes INVALID_FIELD_FOR_INSERT_UPDATE
// childrenCreateFieldlist:@[@"LastName", @"FirstName", @"AccountId"]  // AccountId must NOT be here
```

**Summary of rules:**

| Fieldlist | Exclude system fields | Exclude `parentIdFieldName`? |
|---|---|---|
| `parentCreateFieldlist` | Yes (`Id`, `CreatedDate`, `LastModifiedDate`, `SystemModstamp`, `IsDeleted`) | N/A |
| `parentUpdateFieldlist` | Yes | N/A |
| `childrenCreateFieldlist` | Yes | **Yes — always** |
| `childrenUpdateFieldlist` | Yes | No (optional, if user-writable) |

---

## Sync-Up Queue and Local Write API

The sync manager can record local changes in an ordered queue, one entry per change, for any number of record soups. `QueueSyncUpTarget` replays the queue in the order the changes were made, sending only the fields that changed (`updateLocal` rejects `Id` and `LastModifiedDate`, which are read-only: the modification date belongs to sync down; the SDK cannot know a custom `modificationDateFieldName`, so the app must not write that field either, see [local write](#local-write-api)). The flag-based sync-up targets do not read the queue. Besides `QueueSyncUpTarget`, a sync down also reads and removes the queued entries of the records it saves, in either merge mode (see [sync down](#sync-down-consistency)), when the queue soup exists. Apps that never call the write API are unaffected.



### Queue Soup (`mobilesync_queue`)

`SFSDKSyncQueue` (Swift, `Util/SyncQueue.swift`) registers the soup `mobilesync_queue` when the sync manager of a store is created, next to the syncs soup (`+[SFSDKSyncQueue setupQueueSoupIfNeeded:]`).

- **The name is not reserved.** If a soup with that name already exists with different index paths or types, it is assumed to be an older queue and is altered with re-indexing. **If an app owns a soup with that name, its indexes are replaced and its data is re-indexed, so do not use that name.**
- **No visible effect without the write API:** the soup stays empty.
- **`sequence`** is the `_soupEntryId` of the entry row: the entry is inserted and then numbered in the same write transaction. The soup table is `AUTOINCREMENT`, so it is unique and monotonic across record soups, is never reused after the queue drains (a sequence listed earlier cannot designate a newer entry), and a rolled-back write does not use a number. Entries written by earlier versions keep their sequence, which never exceeds their entry id, so new entries sort after them.

| Path | Index type | Content |
|---|---|---|
| `sequence` | integer | Global order of the entries, across all record soups |
| `soupName` | string | Soup that holds the record |
| `recordId` | string | `Id` of the record (local id or server id) |
| `sobjectType` | string | `attributes.type` of the record |
| `kind` | string | `CREATE`, `UPDATE` or `DELETE` |
| `changes` | json1 | Changed fields and their new values (all non-internal fields for `CREATE`, absent for `DELETE`) |
| `base` | json1 | Reserved, not written yet |
| `status` | string | `PENDING` or `PARKED` (new entries are `PENDING`) |
| `lastError` | json1 | Last error written by the replay: a rejected request (server) or a local problem (for example a record missing from its soup); absent until the replay writes one |
| `attempts` | integer | Failed replay attempts (starts at 0) |
| `plainCreate` | boolean | Set on a `CREATE` whose external id field held a local id that the replay replaced: the entry stays a plain `POST`. Never set for the old server id of a re-created record, which stays a valid upsert key |
| `acceptedUnresolved` | boolean | Set on a `CREATE` that the server accepted but whose record could not be identified. A later local-id `DELETE` of the record is deferred instead of dropped |
| `localIdFields` | not indexed | Names of the `changes` fields of a `CREATE` whose local id was replaced by the server id of a record that a sync down saved in place of the local one |
| `skipConflictCheck` | not indexed | Set by `retryParkedEntries` on the entries it was given: the replay sends them without the conflict check. Removed with the entry when it succeeds |
| `parentRef` | string | Written by `createLocal(soupName:record:parent:)` on the `CREATE` of a record written with a parent: the `Id` of the parent row (a local id until the parent's `CREATE` is replayed, then remapped to the server id; a server id for a parent already on the server). The replay orders, remaps and parks through it. `updateLocal` and `deleteLocal` never write it |
| `impreciseFields` | not indexed | Names of `changes` fields whose `NSDecimalNumber` value the soup cannot keep exactly. The replay consults it for the external id field only |

### Local Write API

Extension of `SyncManager` (`SFMobileSyncSyncManager`) in `Extensions/SyncManager+LocalWrite.swift`. All the calls are synchronous and run in one SmartStore transaction (`performTransaction`): the record write and the queue entry both happen or neither does.

```swift
func createLocal(soupName: String, record: [String: Any]) throws -> [String: Any]
func createLocal(soupName: String, record: [String: Any], parent: LocalParent?) throws -> [String: Any]
func updateLocal(soupName: String, id: String, changes: [String: Any]) throws -> [String: Any]
func deleteLocal(soupName: String, id: String) throws -> [String: Any]
```

```objc
// Objective-C selectors
- (NSDictionary *)createLocalInSoup:(NSString *)soupName record:(NSDictionary *)record error:(NSError **)error;
- (NSDictionary *)createLocalInSoup:(NSString *)soupName record:(NSDictionary *)record parent:(nullable SFLocalParent *)parent error:(NSError **)error;
- (NSDictionary *)updateLocalInSoup:(NSString *)soupName id:(NSString *)id changes:(NSDictionary *)changes error:(NSError **)error;
- (NSDictionary *)deleteLocalInSoup:(NSString *)soupName id:(NSString *)id error:(NSError **)error;
```

| Call | Record | Flags | Queue entry |
|---|---|---|---|
| `createLocal` | Inserted (never overwrites). `Id` is the given local id, or a new local id | `__local__` and `__locally_created__` true; `__locally_updated__` and `__locally_deleted__` false; `__last_error__` removed | `CREATE`, `changes` = all fields except the internal ones |
| `updateLocal` | `changes` merged into the stored record | `__local__` and `__locally_updated__` true; `__locally_created__` is kept | `UPDATE`, `changes` = the given fields only |
| `deleteLocal` | Kept in its soup (soft delete) | `__local__` and `__locally_deleted__` true | `DELETE`, no `changes` |

An *unsent* record is the exception for `deleteLocal`: it is removed at once, with its descendants and all its entries, and no `DELETE` is queued (see "Deleting an unsent record" below). A second `deleteLocal` of it fails with record not found (910).

Rules:
- The soup must exist and have an index on `Id`. The dirty-record query of a sync down reads the `__local__` index (the flag-based sync up reads the four flags: `__local__`, `__locally_created__`, `__locally_updated__`, `__locally_deleted__`), so index them as **string** indexes in the record soup, as in all MobileSync soups (the queue-based sync up does not read them). The write API stores the flags as booleans and does not check their indexes. Index them as strings or leave them unindexed; an integer index is not supported.
- `createLocal` needs the object type in `attributes.type`. It rejects a record with an `Id` that is not a local id, with an `Id` that already exists, with a `_soup*` key, or with values that cannot be serialized to JSON. The dictionary passed in is not modified.
- `updateLocal` and `deleteLocal` accept a locally created record or a record that came from sync down (server id). They fail (error 907, nothing written) if the stored record has no non-empty `attributes.type`, since the queue entry needs the object type; and they fail if the record does not exist or is already flagged deleted.
- Internal fields are never part of `changes` and are rejected in the `changes` of `updateLocal`: `Id`, `attributes`, `_soup*` keys, the four dirty flags, `__last_error__`, `__sync_id__`, `__display__`. `LastModifiedDate` is rejected too (error 913, nothing written): the modification date belongs to sync down, and the conflict check of the replay reads it from the record soup as the last-synced time, so an offline edit must not move it. `updateLocal` is the only call that merges into an existing record (`createLocal` accepts the field, but a created record has no sync-down value: when its create is replayed, after the queued edits are applied, the stored date is dropped, or replaced by the cached one if an upsert updated a record that was already in the soup. A record without a baseline has its first later update sent without a conflict check; an upsert onto a cached row keeps that row's baseline, and a later run can detect a conflict against it). Calls rejected as invalid fail before anything is touched (the queue soup is not registered). The SDK cannot know a custom `modificationDateFieldName` of a target: the app must not write that field either. `changes` must not be empty. To clear a field, pass `NSNull()` (`[NSNull null]`).
- A record soup must use either the queue or flag-based sync up, never both. The write API sets the same dirty flags that flag-based sync-up targets read, and `QueueSyncUpTarget` (below) replays the queue and ignores the flags, so mixing them on one soup gives inconsistent results (unsupported).
- `__display__` is neither written nor refreshed.
- The calls do not check whether the sync manager is stopped (they are local writes, not syncs). They block while holding the store, so do not use them from the main thread for large volumes.

#### Parent links

`createLocal(soupName:record:parent:)` writes a record that belongs to another record created or held locally, so that a tree (an account, its contacts, their cases...) can be written offline in separate calls. `LocalParent` (`SFLocalParent` in Objective-C) has three non-optional strings: `soupName` (the soup that holds the parent row, which may differ from the soup of the child), `id` (the `Id` of the parent row: a local id or a server id) and `referenceField` (the field of the record that points to the parent, e.g. `AccountId`). With `parent` nil the call is the same as `createLocal(soupName:record:)`; both Objective-C selectors exist.

- The row and the `CREATE` entry hold `referenceField = parent.id` (set when the record has no value or null; kept when it already equals `parent.id`; any other value fails with 920). The entry gets `parentRef` = the `Id` of the parent row, as stored (a 15- or 18-character id is never normalized). The dictionary passed in is not modified.
- Validation, after the usual `createLocal` checks and before anything is written: the parent soup exists and indexes `Id` (905 / 906); `referenceField` is a non-empty top-level field that is not an internal field (`Id`, `attributes`, `__display__`, the dirty flags, `__last_error__`, `__sync_id__`, `_soup*`) and not `LastModifiedDate` (916; a target's custom modification date field cannot be detected: do not use it); the parent row exists in the parent soup (917), and a parent with a local id also has a `CREATE` entry for it (917); the parent row is not flagged deleted (918); the record is not its own parent (919).
- Replay: entries replay in `sequence` order, and a child written after its parent always replays after it, at any depth. When the parent `CREATE` succeeds, `parentRef` and the `changes` reference of the children, and the lookup field of the child rows, are rewritten from the local id to the server id before a child is sent. When an entry is parked (permanent error, `maxAttempts`), all its dependants are parked with it, through `parentRef`, through the same record and through the references in `changes`, at any depth, with the exceptions of Dependants below (for example a `DELETE` of a local id is not parked with them, except when the blocked `CREATE` of the same record is `acceptedUnresolved`: the `DELETE` is then parked with it). `retryParkedEntries` of the root puts the whole tree back; `discardParkedEntries` of the root removes the tree's entries and the rows of its locally created records; a server-backed row (for example the parent of the tree) is kept, and its dirty flags are cleared when no entry remains for it.
- Reparenting an existing record and removing the link on update are not supported: `updateLocal` and `deleteLocal` never write `parentRef`.

**Deleting an unsent record.** `deleteLocal` of a record that is *unsent* (its id is a local id, it has a `CREATE` entry, pending or parked, and neither that entry nor the `CREATE` of a descendant is `acceptedUnresolved`) does not flag the record or queue a `DELETE`. In the same transaction, with no request: the record and all its descendants, if any (the records whose `CREATE` has the id of the record as `parentRef`, recursively, found from the entries, so they may be in other soups) are deleted from their soups (soups that no longer exist or no longer index `Id` are skipped), and all their queue entries (any kind, any status) are removed. The call returns the record as stored before the removal. If a write fails nothing changes. The existing checks run first (record exists, not already deleted, has an object type). Falls back to the usual flag and `DELETE` (for that record only, its descendants stay untouched) when the record or a descendant has an `acceptedUnresolved` `CREATE`, when the `CREATE` of the record or of a descendant is in flight (a running replay has sent its request and not handled the answer yet: the `CREATE` entry is needed to remap what was queued meanwhile, so the `DELETE` is remapped to the server id when the answer arrives and is sent by the next replay, because a running replay does not pick up entries appended after it started; the in-flight set is kept in memory per store, nothing is persisted), or when the local id of the record or a descendant is held by rows or entries of more than one soup. A record with a server id, an `acceptedUnresolved` record, and a record without a `CREATE` entry keep the usual behavior (a parent that was already sent is a normal `DELETE`: the children written before the send keep their `parentRef` with the server id, and the server decides). Only `parentRef` links count: an `UPDATE`, or a `CREATE` that merely holds the deleted id in a field, stays queued with an id that no longer exists; the server rejects it and it is parked. Writing a new child under a parent that is flagged deleted fails (918).

Errors are `NSError`s in `kSFMobileSyncErrorDomain`, with a localized description. Nothing is written when a call fails.

| Code | Meaning |
|---|---|
| 905 | Soup does not exist |
| 906 | Soup has no index on `Id` |
| 907 | Invalid record (`createLocal`): no object type, `_soup*` key, or not serializable to JSON |
| 908 | `createLocal`: `Id` is present and is not a local id |
| 909 | `createLocal`: a record with this `Id` already exists, or the `Id` is used by a record or queue entry of another soup (local ids are unique store-wide) |
| 910 | Record not found |
| 911 | More than one record with this `Id` |
| 912 | Record is already flagged deleted |
| 913 | Invalid `changes`: empty, internal field, `LastModifiedDate`, or not serializable to JSON |
| 914 | Store failure (the write did not produce a record) |
| 915 | `retryParkedEntries` / `discardParkedEntries`: a sequence does not exist or is not `PARKED` |
| 916 | `createLocal` with a parent: invalid `referenceField` (empty, internal field, `_soup*`, nested path, or `LastModifiedDate`) |
| 917 | `createLocal` with a parent: the parent row does not exist in the parent soup, or a local parent has no `CREATE` entry |
| 918 | `createLocal` with a parent: the parent row is flagged deleted |
| 919 | `createLocal` with a parent: the record is its own parent (its `Id` is the parent id) |
| 920 | `createLocal` with a parent: `referenceField` already holds a value other than the parent id |

Other failures (for example a SmartStore error that makes the transaction fail) are returned as the underlying `NSError`.

### Replaying the Queue (`QueueSyncUpTarget`)

A queue sync is a normal sync up whose target is `QueueSyncUpTarget` and whose soup name is `SyncQueue.soupName` (`mobilesync_queue`). `SFMobileSyncSyncManager` runs it with `QueueSyncUpTask` (`SFSyncTask.h` is a public header so that Swift can subclass it).

```swift
let target = QueueSyncUpTarget()               // optionally: target.externalIdFieldName = "ExtId__c"
let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite)
try syncManager.syncUp(target: target, options: options, soupName: SyncQueue.soupName, syncName: "queueSync") { sync in ... }
```

Summary of the replay:
- Pending entries are replayed one at a time in `sequence` order, across soups. `PARKED` entries are skipped.
- Requests come from the entry (`kind`, `sobjectType`, `changes`), not from the dirty flags: `POST` for `CREATE` (or an upsert on `externalIdFieldName`), `PATCH` with the changed fields only for `UPDATE`, `DELETE` for `DELETE`.
- Local-id `DELETE`: a `DELETE` entry of a record that never reached the server sends nothing: the record and its entries are removed. `deleteLocal` no longer queues one for an unsent record (it removes the record at write time), so such an entry exists only when it was written before an upgrade, or for a record that is not unsent (for example one whose `CREATE` is `acceptedUnresolved`: the `DELETE` then waits instead of being dropped). A local-id `DELETE` can still be parked: when the `CREATE` of the same record is blocked (parked) and is `acceptedUnresolved`, the `DELETE` is parked with it instead of being dropped.
- `createFieldlist` and `updateFieldlist` are ignored: a `QueueSyncUpTarget` never keeps them, even when restored from a dict that has them, and does not persist them.
- `mergeMode` of the sync options decides the [conflict check](#conflict-check) (`LEAVE_IF_CHANGED` only) and the [404 on update](#404-on-update) rule; `fieldlist` is read only by the 404 recovery (re-creating the record).
- `sync.totalSize` is the number of pending entries at the start.
- One replay runs at a time per store: a queue sync started while another one runs on the same store waits until the first is `DONE`, `FAILED` or `STOPPED`.

**External id value (`NSNumber` / `NSDecimalNumber` specifics)**

| Value of the external id field | Result |
|---|---|
| String that is not blank and not a local id | Upsert key |
| Integer-typed number (including an integral `NSDecimalNumber` that fits a `long long`) | Upsert key, as plain digits (`12345`, never `12345.0`) |
| Floating-point number (double, float, non-integral `NSDecimalNumber`) | Upsert key only if its shortest round-trip decimal has at most 15 significant digits, written without exponent (`12345.5`) |
| Any other number (for example `123456789012345.678`) | Rejected before any request (record-level error: "External id <field> is a number whose precision cannot be preserved; store it as a string") |
| Missing, `NSNull`, blank string, local id string | No upsert key: plain `POST`, external id field left out of the body |
| Boolean, object, array | Rejected before any request (record-level error, "unsupported external id value type") |

- **A string is always exact**, so it is the way to carry long decimals.
- **Why `impreciseFields`:** the persistence round trip can silently turn a long `NSDecimalNumber` into a double (`1.0000000000000001` comes back as `1`), which a check at replay cannot see. The write API records such field names in the entry. The replay rejects a `CREATE`, or an `UPDATE` whose `changes` hold the external id field, if that field is listed. Other decimal fields (Currency, Double) are sent as before.

**Classification of errors (iOS)**
- An error is **record-level** only if it is a MobileSync error (`kSFMobileSyncErrorDomain`) or a REST error with an HTTP status below 500 other than 401, 408, 429 and `REQUEST_LIMIT_EXCEEDED`.
- Everything else (no network, cancelled, OAuth errors, 401, 5xx, 408, 429) is a **transport** error.
- A failing destination lookup after an upsert is a transport error whatever its status (300, 4xx or 5xx), and so is a 2xx answer without a usable id. Internally these use `QueueSyncUpTarget.unresolvedUpsertDomain`, and the entry gets `acceptedUnresolved`.
- A destination lookup is skipped, and every outcome of it (also a cached or inconclusive answer) is ignored, for an entry that was discarded meanwhile (a parked upsert discarded while the replay looks up its destination), and what that entry had blocked (its external id, temp id and destination) is taken back from both blocker sets (a retried upsert included), and so is every other blocker that the same discard removed (the queue is read again for all of them): the replay goes on without it.

### Temp-id remapping

When a `CREATE` of local id `L` returns server id `S`, one transaction (together with removing the replayed entry):

1. Rewrites the record in place by soup entry id (`Id` = `S`; the dirty flags are recomputed from the entries that remain for the record, so `__local__` stays true while any pending or parked entry is left for the record and is cleared only when none is, and `__locally_updated__` stays true only while an `UPDATE` is left among them: a `CREATE` followed by a `DELETE` leaves `__local__` true and `__locally_updated__` false until the `DELETE` is replayed). If a row with `Id` = `S` already exists (an upsert onto a stored record, or a sync down got there first), that duplicate row is removed: no second row is created.
2. Replaces `recordId` = `L` by `S` in the entries of **the same soup** only (pending and parked).
3. In entries of **any soup**, replaces `parentRef` and the **top-level** `changes` values that are exactly `L` (a lookup field to the new record). Nested values and substrings are not touched. Matching uses decoded values, so ids that need JSON escaping are remapped too.
4. Replaces `L` by `S` in the **record soup rows** that hold it in a lookup field, in the same transaction. The rows are those of the records named by the entries rewritten in step 3 (pending and parked, any soup), plus the new record itself when it references its own local id. Only a top-level string field that is exactly `L` is rewritten: the id field, the internal fields (`__*`, `_soup*`, `__last_error__`) and the modification date field are never touched, nor are nested values. A row is updated in place, only if a field changed; a row (or soup, or soup without an index on the id field) that cannot be found is skipped. A field edited to another value in the meantime keeps that value. This applies to a `CREATE` of a local id only: the 404 re-create replaces an old server id and does not rewrite rows. If writing a row fails, the whole transaction rolls back and the entry stays pending and the next run sends the `CREATE` again. For a plain `CREATE` that is a second `POST`, which can duplicate the record if the first one was accepted (see the limitations below); a `CREATE` with a stable, usable external id key is retried through the same `PATCH` upsert, so it does not duplicate.
5. Sets `plainCreate` on a pending `CREATE` whose external id field held exactly `L`, so it stays a plain `POST` and is not turned into an upsert on `S`. After a 404 re-create the replaced id is an old server id, which stays a valid upsert key: the external id field of a pending `CREATE` keeps that value (it is not rewritten in the entry nor mapped at send time), and the other fields holding the old id are rewritten.

The 15- and 18-character forms of a server id are one record. The `(soupName, localId) -> serverId` map of the run is applied to later requests of the same run; it is not persisted, because the rewrite above already persisted every completed `CREATE`. Local ids are unique store-wide, because references are rewritten across soups: `createLocal` rejects a caller-supplied id already used by a record or an entry of another soup.

### Batched replay

Consecutive entries that do not depend on each other are sent in one Composite request (`allOrNone=false`, up to `maxBatchSize` sub-requests, in sequence order) instead of one request each. Each entry gets the outcome and the error policy of a single request, with two exceptions that come from deciding several entries before the first failure is known: (1) under `STOP`, a later `CREATE` already sent in the same Composite request can succeed and complete after an earlier entry fails, where a single replay would have left it unsent; (2) the conflict lookups run before any write, so a later entry can be parked by a conflict, or a DELETE of a record already deleted on the server completed locally, before an earlier write stops the run. After a failure, entries after the failing one are therefore not guaranteed to still be pending.

```swift
target.maxBatchSize = 10             // JSON "maxBatchSize": default 25, clamped to 1...25, 1 turns batching off
```

- An entry joins a batch only if it is `PENDING`, has no record-level problem, is not an upsert, is not the DELETE of a local id, is not an UPDATE under `OVERWRITE` (its 404 can trigger the re-create, which runs alone), and does not depend on a member, in either direction: its record id, its `parentRef` and the ids in its `changes` differ from the record ids of the members, and its record id is not the `parentRef` or a `changes` value of a member. The Composite request states `"collateSubrequests": false` explicitly (some API versions default to collating when the key is absent), so the server runs the sub-requests in the order listed. While the run holds blocks or upsert state (for example a parked entry), no new batch is built and entries are sent alone; a batch that was already built is not split (if one of its entries is parked by the conflict lookup, the others are still sent in one Composite request). A batch of one entry is a single request.
- Under `LEAVE_IF_CHANGED`, the modification dates of the entries that need a conflict check are read in one Composite request of GETs before anything of the batch is written, so the checks see the server as it was before the batch's own writes. Each answer is handled as the answer of a single check, with the second exception above: the lookups are decided before any write of the batch. A failure of the whole lookup stops the sync before any write, and only the first entry that took part in it gets the attempt, and only if it is still unchanged when re-read (a rewritten or removed one is not charged or parked: the replay restarts at the start of the batch, so a leading `CREATE` still goes first). The outcomes of the lookups before the one that stops the sync are already persisted (a conflict is parked, a delete of a record already deleted on the server is completed locally); the stopping entry is charged as a failure of its own check, and the entries after it are untouched, their lookup answers are not evaluated.
- The answer of each sub-request is persisted in sequence order through the code of a single response. The first stopping outcome (a transport failure, or a rejection under `STOP`) is remembered, the other answers are still persisted (failed ones after it are left alone), then the sync fails. A failure of the whole request stops the sync and only the first entry of the batch gets the attempt.
- Before a batch is sent every member is read again: a removed one is dropped, a changed or parked one abandons the batch (nothing is sent, the replay resumes at its first entry, with fresh conflict checks).
- A `QueueSyncUpTarget` subclass that overrides `createOnServer`, `updateOnServer` or `deleteOnServer` is not called for batched entries: set `maxBatchSize` to `1`.

### Error policy and parked entries

Three options on `QueueSyncUpTarget` (the third, `maxBatchSize`, is described under [Batched replay](#batched-replay)). They are properties of the target, persisted in its JSON, so `reSync` and named syncs keep them. Missing keys mean the defaults.

```swift
let target = try QueueSyncUpTarget(onPermanentError: .park, maxAttempts: 5)   // or set the properties
target.onPermanentError = .stop      // JSON "onPermanentError": "PARK" (default) or "STOP"
target.maxAttempts = 3               // JSON "maxAttempts": 0 (default) means never
```

- The throwing initializer rejects a negative `maxAttempts`.
- A persisted target with an unknown policy, or a negative or non-numeric `maxAttempts`, still loads: the defaults are used and a warning is logged.

Summary of the behavior:

| Class of error | Result |
|---|---|
| Transient (transport) | Sync ends `FAILED`; `attempts` + 1 and `lastError`; entry stays `PENDING` at the head. With `maxAttempts` reached the entry is parked with its dependants, and the sync still ends `FAILED` |
| Permanent (record-level), `PARK` | The entry and its dependants are parked; the sync goes on and ends `DONE` |
| Permanent (record-level), `STOP` | Sync ends `FAILED` at the entry, which stays `PENDING` at the head. With `maxAttempts` reached the entry is parked with its dependants, and the sync still ends `FAILED` |
| 404 on `DELETE` | Success |
| 404 on `UPDATE` | See [404 on update](#404-on-update) |
| Conflict (`LEAVE_IF_CHANGED`) | See [conflict check](#conflict-check): the entry is parked whatever the policy |

**Dependants.** A parked entry blocks the later entries that depend on it: the same record (or the same server id in another soup), a record that refers to it (`parentRef` or a top-level `changes` value), and an `UPDATE` that assigns the external id of a blocked upsert. A dependant is parked with its root, without a request or an attempt. An upsert `CREATE` of another external id may land on a blocked record, so with `PARK` its destination is looked up when the replay reaches it. When the sync ends at the failure (`STOP`, or a transport error at `maxAttempts`) there is no later replay: every dependant of the root is parked with it, upserts included. An upsert `CREATE` of the same external id as its root is always parked with it (its destination is the root's), also under `PARK`. The dependants are read from the queue at the moment of the failure, so an entry appended while the request was in flight is parked too.

### Inspecting, retrying and discarding parked entries

Three synchronous calls on `SyncManager` (`SFMobileSyncSyncManager`), keyed by the entry `sequence`. Each runs in one SmartStore transaction and is all-or-nothing. They are not blocked by a running replay.

```swift
let parked = try syncManager.listParkedEntries()        // [[String: Any]], ordered by sequence
// Retry: send it again at the next replay
try syncManager.retryParkedEntries([NSNumber(value: 12)])
```

or, as an alternative (after a retry the entry is `PENDING`, so a discard of the same sequence would throw 915):

```swift
// Discard: drop it and revert its record
try syncManager.discardParkedEntries([NSNumber(value: 12)])
```

- `listParkedEntries` returns the `PARKED` entries: `soupName`, `recordId`, `sobjectType`, `kind`, `changes`, `status`, `attempts`, `sequence` and, when the replay wrote an error, `lastError` (a server error or a local one, such as a record missing from its soup). Entries with a `lastError` are the root causes; a dependant parked before any send has none. The record's local edits are still in its soup (a root cause's record carries `__last_error__`).
- `retryParkedEntries` unparks the given roots and their parked dependants, resets `attempts` to 0 and marks the roots `skipConflictCheck`, so the next replay sends them without the conflict check (the user chose to overwrite the server); the later entries of the same record are not checked either in that run. `lastError` is kept until the next failure.
- `discardParkedEntries` removes the given roots and their dependants. A record left with no entries is reverted: a locally created record is deleted; any other record gets its dirty flags and `__last_error__` cleared and keeps its values. So discarding the parked root of a server-backed row (for example an `UPDATE` of a server parent that has parked children written with `parent`) keeps the row, with its dirty flags cleared, and removes the descendants written under it. Discarding a root `CREATE` of a local id removes all entries of that record.
- If a retry happens while a replay runs, the entries that depend on the retried entry are left `PENDING` by that replay (not parked): the status of a blocker is read again before an entry is parked behind it, the same live check covers the destination that a parked upsert resolved to and the bulk parking of the dependants of a rejected entry, an entry left pending by a retry is itself a blocker for the entries behind it (a chain of dependants stays pending as a whole), an upsert left pending behind a retried entry has its destination resolved and blocked too (the later updates of that destination stay pending, also when the retry comes after the replay loaded the entry), and the destination of a retried upsert stays blocked (also after a later write moves its external id) so that a newer update of that record waits too. The next run sends them in order.
- The startup read of the queue is one SmartStore transaction: an entry written meanwhile is not part of the run.
- `retryParkedEntries` and `discardParkedEntries` fail with `LocalWriteError.entryNotParked` (915) if a sequence does not exist or is not `PARKED`; nothing is changed. `listParkedEntries` takes no sequence and does not raise it.
- Dependants are computed with the same blocking rules as the replay, except that upsert-key dependants cannot be resolved without a target (see limitations).

### 404 on update

An `UPDATE` answered with HTTP 404 and error code `NOT_FOUND` or `ENTITY_IS_DELETED` means the record was deleted on the server. The sync's `mergeMode` decides (it is read from the sync state, so `reSync` keeps it):

| Merge mode | Result |
|---|---|
| `LEAVE_IF_CHANGED` | The entry is parked with its dependants (`lastError` is the server error) |
| `OVERWRITE` with a non-empty `fieldlist` | The record is re-created with `POST /sobjects/<type>` from the `fieldlist` fields of the record soup, and the entries are remapped to the new id |
| `OVERWRITE` without a `fieldlist` | The entry is parked: "404 on update: no fieldlist to re-create the record" |

- Pass the `fieldlist` to `SyncOptions.newSyncOptions(forSyncUp:mergeMode:)`. It is ignored for everything else.
- If the local row was removed while the update was in flight, nothing is re-created: the entry gets a normal record-level permanent error.
- A stop requested while the update is in flight is honored before the re-create: nothing is posted, the entry stays pending.
- The re-create happens only when the replayed update is the only queue entry of the record (same soup and record id, any status), the target has no external id field or the row holds no value for it, and no body value is a reference that is not safe: a local id, the id of a record that has any queue entry (any soup, any status) or is blocked in the run, or a server-id-like value (15 or 18 alphanumerics) while the run still has an unresolved upsert destination. Otherwise the update is parked with the error "404 on update: not re-created, the record has other queue entries, has an external id, or references a queued or unsent record", and it stays parked until it is retried (replay selects only pending entries), after which the next run decides again. Ids are compared by their first 15 characters (a false match only parks).
- The body holds the `fieldlist` fields present in the row, except `Id`, the id field of the target, the modification date field (read-only), `attributes`, `__*` and `_soup*`. A field's value is the replayed entry's own change when it has the field (read when the answer comes: a sync down may have remapped it), else the row's value; string values go through the id map of the run (references to records created earlier in the run get their server id). Explicit nulls are sent.
- The decision is made from fresh reads in one transaction: if a sync down dropped the entry meanwhile nothing is written; if the row or its soup is gone the entry gets a normal record-level permanent error.

### Conflict check

With `mergeMode` `LEAVE_IF_CHANGED`, an `UPDATE` or server-id `DELETE` entry triggers a classified fetch of the record's modification date before it is sent: at most one GET per record per run, and none when the local copy has no modification date. If the server record is newer than the local copy (same comparison as the flag-based sync up), or was deleted (only a 404 with error code `NOT_FOUND` or `ENTITY_IS_DELETED` means deleted), the entry is parked with its dependants (`lastError`: "Server record changed since the last sync down" or "Server record was deleted"). A transport error on the fetch ends the sync `FAILED` as for any transient error; other errors are record-level permanent errors. A `DELETE` of a record already deleted on the server completes locally without a DELETE request (the record is removed from its soup and the entry is dropped). The entry is read again when the answer arrives: if a sync down dropped it meanwhile, nothing is sent or written.

- A conflict parks the entry whatever `onPermanentError` is (it is a decision, not a failure); the sync goes on and ends `DONE`.
- `OVERWRITE` never checks. `CREATE` and local-id `DELETE` are never checked, and records created or re-created in the same run are exempt.
- The fetch is skipped when the local copy has no modification date. That includes a record created by the queue (the replay of a create drops any date the caller supplied, so its first later update is sent without a check); an upsert onto a record already in the soup keeps the cached sync-down date as the baseline and is checked like any other record in a later run. The local date is always the last sync-down value, never an app-written one.
- Resolve a parked conflict with `retryParkedEntries` (overwrite the server) or `discardParkedEntries` (take the server's version at the next sync down).

### JSON sync config

`type: "queue"` in a sync-up config maps to `QueueSyncUpTarget`. `soupName` defaults to `mobilesync_queue`; `onPermanentError`, `maxAttempts` and `externalIdFieldName` are read from the target dict. The same default applies to an `iOSImpl` target that is a queue target.

```json
{ "syncName": "queueSyncUp", "syncType": "syncUp", "target": {"type": "queue"}, "options": {"mergeMode": "LEAVE_IF_CHANGED"} }
```

### Sync Down Consistency

The sync-down save paths drop the queue entries (any status) of every record they save, in the same SmartStore transaction as the save (`performTransaction`). Merge mode decides what happens to a record with entries: `OVERWRITE` drops them; `LEAVE_IF_CHANGED` leaves alone the records that the check finds dirty (by default, rows whose dirty flag is set, with the entries they have). A queue entry does not protect a record by itself: a row with a queued `UPDATE` and a cleared `__local__` flag can be overwritten, and its entry is dropped with the save.

iOS save paths:

| Path | Transaction |
|---|---|
| `SFSyncTarget cleanAndSaveRecordsToLocalStore` (SOQL, MRU, SOSL, refresh targets) | One |
| Briefcase target | One for all the soups of a page (one group per soup and key): a failure rolls back every soup and its queue entry drops |
| Parent-children tree save | One for the parents and children of a page: a failure saving a child rolls back the parents too |
| Layout and metadata targets | None (they do not save app records) |

iOS details:
- **Matching:** ids are matched on `(soupName, recordId)`, in chunks of 500. Queue entries are keyed by the record's `Id`: with a target whose `idFieldName` is another field, the entries dropped are those of the `Id` of the row that the save replaces (read in the transaction before the save; none for a new row), not those of the id field's value, which can be the `Id` of an unrelated row. A dotted id field (`Parent.Id`) is followed the way SmartStore follows it when it upserts. If the store has no queue soup, nothing happens and nothing is created.
- **`LEAVE_IF_CHANGED` re-check:** dirtiness is read again inside the save transaction, and the pages are not filtered beforehand (the snapshot of the start of the sync is not used), so with the default check an edit made while the sync down runs is never overwritten, and a record cleaned since the fetch is saved. A parent-children sync skips the whole tree when the parent or any child is dirty, a child being dirty by its own row too (a child moved locally to another parent protects the incoming tree of its former parent). With the default briefcase target a record is skipped when it is dirty in the soup being saved: the dirty rows of its other soups never cause a skip. A subclass that overrides `getIdsToSkip:soupName:` (even to return `super`'s result plus its own key) gets the aggregated dirty ids of all the soups, as before; its answer replaces the default and is used as it is (it is not additive, and the never-overwritten guarantee of the previous bullet does not apply: its answer is read once per sync and an edit made after that is overwritten), including in a parent-children sync down, where no child-dirty check is added on top. It is compared on the incoming key only. The default dirty check recognizes the flag as `'true'` or `1`, so it is found whether the soup indexes `__local__` as a string or leaves it unindexed; an integer index is not supported.
- **Failure:** if the transaction fails, the sync down fails (status `failed`) and the page is not reported as saved.
- **Internal API:** the entries are removed through `SyncQueue.dropEntries` (not public).
- **Not dropping:** `SFSyncTarget cleanAndSaveInLocalStore` and the replay's own record rewrites.
- **Overriding the save without calling `super`** bypasses the drop and the in-transaction dirty check. The pages are still filtered before such a save (a target of the app that overrides the 4-argument save) with the dirty ids that the default `getIdsToSkip:soupName:` reads when the sync starts, as before the queue, so a record that was already dirty then never reaches it; one edited after that is not protected. Calling `super` keeps both checks: the sync down always calls the merge-mode entry point, which calls the overridable 4-argument save with the mode set (there is no separate filter that survives an override).
- **Legacy `getIdsToSkip` override:** a target that overrides `getIdsToSkip:soupName:` but not `getIdsToSkipInTransaction:soupName:error:` keeps its own policy (so does a subclass of a target that overrides both, such as the briefcase target, that overrides `getIdsToSkip:soupName:`). Its ids are evaluated once, outside the transaction (the hook may read the store, which SmartStore transactions do not allow), and are used as they are: no dirty check is added on top (an edit made after the hook was read is not protected and the save overwrites it, whatever the page: the hook is read once per sync, when the sync starts). The sync down task applies the answer once, to the incoming key of each page: the app's own save override receives the pages already filtered and the base save does not apply the answer again (an override that changes the key before calling `super` is not filtered a second time).

### Known Limitations (iOS)

- **Sync down edge cases (they exist without the queue):** a custom id key held by another row, a soup entry id that clashes with the row holding the incoming `Id`, a dotted key, ids held in the other form (15 or 18 characters), and flags indexed as integers are not reconciled by the save: the save does what it did before the queue (a sync down that moved a unique key between two rows can leave both rows with it).
- `mergeMode` drives the conflict check and the 404-on-update rule; `fieldlist` is used only for the re-create there.
- The inspection API cannot resolve dependants that are blocked only through an upsert key (it has no target); such entries stay parked and must be listed and retried or discarded explicitly.
- A sync down with a custom `idFieldName` that replaces a local row by its server key remaps the queue entries but not the lookup fields of other rows.
- The stored time stamp is held back for every target except refresh, but a bounded query result window or the Briefcase priming stamp can still exclude a skipped record from the next fetch: it is then not fetched again until it changes on the server.
- `mobilesync_queue` and `syncs_soup` are not reserved names: setup alters the indexes of an existing soup with one of these names if its schema differs. An app that owns a soup with one of these names must rename it.
- Field names containing `.` are treated as JSON paths by the request builder.
- A plain `CREATE` or a 404 re-create is a `POST`: if the server commits it but the answer or the local commit is lost, a retry creates a second record. Set `externalIdFieldName` to a **Unique** External Id field with a stable value to make the CREATE an upsert.
- Ghost cleanup removes only clean records, so it can leave an entry for a record it deleted. That entry is parked later as "record missing".
- Not covered yet: reparenting, per-field conflict resolution (the conflict check compares the record's modification date), coalescing, batching of upserts and of `OVERWRITE` updates, and Cordova / React Native bridges.

- **In-flight race:** if a sync down saves a record while the replay is already sending an entry of that record, the entry's row is dropped but the request may already be on the wire. The server then holds the local edit, and the next sync down brings it back.
- **Interrupted `CREATE`:** a `CREATE` whose answer was lost is not dropped by sync down (its local id is never a server id) and is sent again on the next run, unless a sync down with a custom `idFieldName` replaced the local row by that key: the replaced row's entries are then dropped, and the entries that referred to the local id are rewritten to the server id. A queued `CREATE` whose external id field held the replaced local id stays a plain create (the fields that held the local id are recorded in the entry, so a create that only referenced the local id in a lookup field is still sent as an upsert if it has an external id).
- **Cascade delete race:** the write API does not take the replay lock. If `deleteLocal` removes the tree of an unsent parent while the replay has a request of one of its descendants in flight, the server may hold an orphan record, and the completion finds no entry to remap (it is skipped, as for any entry dropped while in flight). A `CREATE` whose request was sent and whose answer was not handled when the process died is not known as in flight after the restart: a `deleteLocal` then removes the record and its entry, and the server record created by that request stays without a delete (known limitation).
- **Cascade and references that are not `parentRef`:** the entries that only hold the id of a cascaded record in `changes` stay queued (see "Parent links"). Reusing a cascaded local id while such a reference is still queued can remap that reference to the new record.
- **Sync down on a custom id key replacing a local create:** when an `OVERWRITE` sync down replaces the row of a create that was not sent (matched on its id field), the entries of that record are dropped and the references to its local id (`parentRef`, top-level `changes` values) of the other entries are rewritten to the id of the saved record.
- **Entry dropped while in flight:** when a sync down drops an entry while its request is in flight, nothing is recorded for it (no `attempts`, `lastError` or parking, and a create's response does not touch the row that the sync down saved). The replay goes on after a record-level or permanent answer only; a transport error (such as a 503) still fails the run, as for any entry.
- **Re-create guards:** see the rules of the 404 re-create above. A `DELETE` whose entry was dropped by a sync down while it was in flight removes nothing when it succeeds (what is queued then is newer). If a sync down dropped the entry while its re-create `POST` was in flight, the saved row and the edits queued since are left as they are (they are not moved to the new id), and the posted record is orphaned on the server (a known limitation). With `LEAVE_IF_CHANGED`, a record addressed by `_soupEntryId` is skipped when the row it replaces is dirty, whatever its incoming `Id`. `SyncQueue.dropEntries` matches entries of any kind by record id, so a custom-key sync down can drop the unsent `CREATE` of the row it replaces. A sync down save addressed by `_soupEntryId` drops the entries of the row that it replaces, whatever the incoming `Id`.
- **Update giving the key of a blocked upsert:** an `UPDATE` that assigns the external id of an upsert that is parked, rejected or deferred (alone or with other fields) waits behind that upsert, like the entries that address its destination by id: otherwise the older upsert, retried later, would land on that record and restore its older values over the edits already sent.
- **Cross-soup copies:** copies of the same server id in other soups are not rewritten by the 404 re-create; under `OVERWRITE` each gets its own re-create, which can create a duplicate.
- **`OVERWRITE` window:** an edit made between the page snapshot and its save is overwritten and its entries are dropped (the server wins, by design).
- **Crash between a send and its commit:** a crash after a successful send leaves the entry, which is replayed on the next run.

---

## Layout and Metadata Sync

### SFLayoutSyncManager

```objc
+ (instancetype)sharedInstanceForUser:(SFUserAccount *)user;
+ (instancetype)sharedInstanceForUser:(SFUserAccount *)user communityId:(nullable NSString *)communityId;

- (void)fetchLayoutForObjectAPIName:(NSString *)objectAPIName
                         formFactor:(nullable NSString *)formFactor
                         layoutType:(nullable NSString *)layoutType
                               mode:(nullable NSString *)mode
                       recordTypeId:(nullable NSString *)recordTypeId
                           syncMode:(SFSDKFetchMode)syncMode
                    completionBlock:(SFLayoutSyncCompletionBlock)completionBlock;
// completionBlock: ^(SFLayout *layout)
```

Uses soup `sfdcLayouts`.

### SFMetadataSyncManager

```objc
+ (instancetype)sharedInstanceForUser:(SFUserAccount *)user;

- (void)fetchMetadataForObject:(NSString *)objectType
                          mode:(SFSDKFetchMode)mode
               completionBlock:(SFMetadataSyncCompletionBlock)completionBlock;
// completionBlock: ^(SFMetadata *metadata)
```

Uses soup `sfdcMetadata`.

### SFSDKFetchMode

```objc
typedef NS_ENUM(NSInteger, SFSDKFetchMode) {
    SFSDKFetchModeCacheOnly,    // SmartStore only
    SFSDKFetchModeCacheFirst,   // SmartStore first; fall back to server
    SFSDKFetchModeServerFirst   // always sync from server first
};
```

---

## Swift Extensions and Combine Support

`Extensions/MobileSync.swift` adds Result-based and Combine-based APIs on `SFMobileSyncSyncManager`:

```swift
extension SFMobileSyncSyncManager {

    // Result-based callback (no update block)
    func reSyncWithoutUpdates(
        named syncName: String,
        _ completionBlock: @escaping (Result<SFSyncState, MobileSyncError>) -> Void
    )

    func cleanGhosts(
        named syncName: String,
        _ completionBlock: @escaping (Result<UInt, MobileSyncError>) -> Void
    )

    // Combine publishers
    func publisher(for syncName: String) -> Future<SFSyncState, MobileSyncError>
    func cleanGhostsPublisher(for syncName: String) -> Future<UInt, MobileSyncError>
}

enum MobileSyncError: Error {
    case notStarted(_ error: Error?)
    case stopped
    case failed(_ syncState: SFSyncState?)
    case unknown
}
```

---

## JSON-Driven Configuration

### SFSDKSyncsConfig

```objc
- (nullable instancetype)initWithResourceAtPath:(NSString *)path;
- (void)createSyncs:(SFSmartStore *)store;  // idempotent
- (BOOL)hasSyncs;
```

### MobileSyncSDKManager

```objc
- (void)setupGlobalSyncsFromDefaultConfig;  // reads globalsyncs.json → global store
- (void)setupUserSyncsFromDefaultConfig;    // reads usersyncs.json → current user store
```

Call these from the SDK post-launch action.

### JSON Format

```json
{
  "syncs": [
    {
      "syncType": "syncDown",
      "syncName": "myAccountsSync",
      "soupName": "accounts",
      "target": {
        "type": "soql",
        "query": "SELECT Id, Name, Phone FROM Account ORDER BY LastModifiedDate"
      },
      "options": { "mergeMode": "OVERWRITE" }
    },
    {
      "syncType": "syncUp",
      "syncName": "myAccountsUpSync",
      "soupName": "accounts",
      "target": { "type": "rest" },
      "options": {
        "fieldlist": ["Name", "Phone"],
        "mergeMode": "LEAVE_IF_CHANGED"
      }
    }
  ]
}
```

Target `type` values: `soql`, `sosl`, `mru`, `refresh`, `briefcase`, `parent_children`, `layout`, `metadata`, `custom`, for sync down; for sync up, `rest` (the default) and `queue` (a `QueueSyncUpTarget`; `soupName` defaults to `mobilesync_queue`).

For custom targets, add `"iOSImpl": "MyTargetClassName"` — the class must extend `SFSyncDownTarget` or `SFSyncUpTarget`.

---

## Testing

MobileSync tests live in `libs/MobileSync/MobileSyncTests/`:

```bash
xcodebuild test -workspace SalesforceMobileSDK-iOS.xcworkspace \
    -scheme MobileSyncTests -destination 'platform=iOS Simulator,...'
```

Key test files: `SyncManagerTestCase.m`, `SyncDownTests.m`, `SyncUpTests.m`, `ParentChildrenSyncTests.m`, `BriefcaseSyncDownTests.swift`, `SyncQueueTests.swift`, `LocalWriteTests.swift`, `QueueConflictTests.swift`, `QueueInspectionTests.swift`.

`SyncQueueTests`, `LocalWriteTests` and `QueueSyncUpTests` need no network or org login: plain `XCTestCase`s on a global store. `QueueSyncUpTests` intercepts the REST helper methods with a `QueueSyncUpTarget` subclass (`RecordingQueueTarget`).

Tests use `MockRestClient` / `MockRestResponse` to intercept REST calls without hitting a live org.
