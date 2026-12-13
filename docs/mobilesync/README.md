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

Uses `/connect/briefcase/priming-records` with relay-token pagination. `totalSize` is an estimate: the number of ids discovered so far, plus one while the server has more pages, so the sync only completes once the target has returned its last page (`SFSyncDownTask` re-reads `target.totalSize` after each fetch). Fetches full records via Collection Retrieve. Routes records to different soups based on `attributes.type`. Ghost cleanup paginates the priming API without a timestamp filter.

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

The sync manager can record local changes in an ordered queue, one entry per change, for any number of record soups. `QueueSyncUpTarget` (see [Replaying the Queue](#replaying-the-queue-queuesyncuptarget)) replays the queue in the order the changes were made and with only the fields that changed. The flag-based sync-up targets do not read the queue, and apps that never call the write API are unaffected.

### Queue Soup (`mobilesync_queue`)

`SFSDKSyncQueue` (Swift, `Util/SyncQueue.swift`) registers the soup `mobilesync_queue` in a store when the sync manager of that store is created, next to the syncs soup (`+[SFSDKSyncQueue setupQueueSoupIfNeeded:]`). The name is not reserved: if a soup with that name already exists with index paths or types that differ from the expected ones, it is assumed to be an older queue and is altered with re-indexing. **If an app owns a soup with that name, its indexes are replaced and its data is re-indexed, so do not use that name** (see Known Limitations). The only visible effect for an app that does not use the write API is an empty soup.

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
| `lastError` | json1 | Last replay error (record-level or transport), written by the replay; absent until an error happens |
| `attempts` | integer | Number of failed replay attempts (starts at 0; the replay adds 1 on a record-level or transport error, not when an entry is deferred) |
| `plainCreate` | boolean | Set on a `CREATE` when the id of its external id field was a local id that the replay replaced by a server id: the entry stays a plain `POST` (never an upsert on the new id). Never set for the old server id of a re-created record, which stays a valid upsert key |
| `acceptedUnresolved` | boolean | Set on a `CREATE` when the server accepted it (a 2xx without id, or an upsert whose lookup failed) but the record could not be identified. A later local-id `DELETE` of the record is then deferred instead of dropped |
| `parentRef` | string | Not written by the write API. If present it names a record the entry depends on: the replay defers the entry while that record is blocked, and rewrites it when the record's temp id is replaced |

`sequence` is allocated inside the write transaction as `MAX(sequence) + 1` (1 for an empty queue), so it is unique and monotonic across record soups, and a rolled-back write does not use a number.

### Local Write API

Extension of `SyncManager` (`SFMobileSyncSyncManager`) in `Extensions/SyncManager+LocalWrite.swift`. All three calls are synchronous and run in one SmartStore transaction (`performTransaction`): the record write and the queue entry both happen or neither does.

```swift
func createLocal(soupName: String, record: [String: Any]) throws -> [String: Any]
func updateLocal(soupName: String, id: String, changes: [String: Any]) throws -> [String: Any]
func deleteLocal(soupName: String, id: String) throws -> [String: Any]
```

```objc
// Objective-C selectors
- (NSDictionary *)createLocalInSoup:(NSString *)soupName record:(NSDictionary *)record error:(NSError **)error;
- (NSDictionary *)updateLocalInSoup:(NSString *)soupName id:(NSString *)id changes:(NSDictionary *)changes error:(NSError **)error;
- (NSDictionary *)deleteLocalInSoup:(NSString *)soupName id:(NSString *)id error:(NSError **)error;
```

| Call | Record | Flags | Queue entry |
|---|---|---|---|
| `createLocal` | Inserted (never overwrites). `Id` is the given local id, or a new local id | `__local__` and `__locally_created__` true; `__locally_updated__` and `__locally_deleted__` false; `__last_error__` removed | `CREATE`, `changes` = all fields except the internal ones |
| `updateLocal` | `changes` merged into the stored record | `__local__` and `__locally_updated__` true; `__locally_created__` is kept | `UPDATE`, `changes` = the given fields only |
| `deleteLocal` | Kept in its soup (soft delete) | `__local__` and `__locally_deleted__` true | `DELETE`, no `changes` |

Rules:
- The soup must exist and have an index on `Id`. The flags (`__local__`, `__locally_created__`, `__locally_updated__`, `__locally_deleted__`) should be **string** indexes in the record soup, as in all MobileSync soups, for sync-down skip logic and the flag-based sync up to work. The write API stores the flags as booleans and does not check their indexes.
- `createLocal` needs the object type in `attributes.type`. It rejects a record with an `Id` that is not a local id, with an `Id` that already exists, with a `_soup*` key, or with values that cannot be serialized to JSON. The dictionary passed in is not modified.
- `updateLocal` and `deleteLocal` accept a locally created record or a record that came from sync down (server id). They fail (error 907, nothing written) if the stored record has no non-empty `attributes.type`, since the queue entry needs the object type; and they fail if the record does not exist or is already flagged deleted.
- Internal fields are never part of `changes` and are rejected in the `changes` of `updateLocal`: `Id`, `attributes`, `_soup*` keys, the four dirty flags, `__last_error__`, `__sync_id__`, `__display__`. `changes` must not be empty. To clear a field, pass `NSNull()` (`[NSNull null]`).
- A record soup must use either the queue or flag-based sync up, never both. The write API sets the same dirty flags that flag-based sync-up targets read, and `QueueSyncUpTarget` (below) replays the queue and ignores the flags, so mixing them on one soup gives inconsistent results (unsupported).
- `__display__` is neither written nor refreshed.
- The calls do not check whether the sync manager is stopped (they are local writes, not syncs). They block while holding the store, so do not use them from the main thread for large volumes.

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
| 913 | Invalid `changes`: empty, internal field, or not serializable to JSON |
| 914 | Store failure (the write did not produce a record) |

Other failures (for example a SmartStore error that makes the transaction fail) are returned as the underlying `NSError`.

### Replaying the Queue (`QueueSyncUpTarget`)

A queue sync is a normal sync up whose target is `QueueSyncUpTarget` and whose soup name is `SyncQueue.soupName` (`mobilesync_queue`). `SFMobileSyncSyncManager` runs it with `QueueSyncUpTask` (`SFSyncTask.h` is now a public header so that Swift can subclass it).

```swift
let target = QueueSyncUpTarget()               // optionally: target.externalIdFieldName = "ExtId__c"
let options = SyncOptions.newSyncOptions(forSyncUp: [], mergeMode: .overwrite)   // merge mode and fieldlist are read only by the 404-on-update rule (see below); (`createFieldlist` and `updateFieldlist` are ignored: a `QueueSyncUpTarget` never keeps them, even when restored from a dict that has them, and does not persist them)
try syncManager.syncUp(target: target, options: options, soupName: SyncQueue.soupName, syncName: "queueSync") { sync in ... }
```

- Pending entries are replayed one at a time in `sequence` order (strict order, across soups). `PARKED` entries are skipped. `totalSize` is the number of pending entries at the start. The requests are built from the entry (`kind`, `sobjectType`, `changes`): `POST` for `CREATE` (or an upsert on `externalIdFieldName`), `PATCH` with only the changed fields for `UPDATE`, `DELETE` for `DELETE`. The dirty flags are not used: flagged records without an entry are never sent.
- Success: the entry is removed. If no other entry (pending or parked) for the record remains in the queue, the record is cleaned (the four flags false, `__last_error__` removed). Otherwise it stays dirty for the remaining entries and `__last_error__` is kept: `__local__` true, `__locally_created__` false, `__locally_updated__` true only if an `UPDATE` remains, `__locally_deleted__` unchanged (a pending `DELETE` stays flagged). The last replayed entry of a record cleans it. A deleted record is removed from its soup. A `DELETE` answered by 404 is a success.
- External id value: one validated value decides everything (request, body, 204 lookup, destination lookup, cache key, same-value deferral). A string that is not blank and not a local id is the upsert key. A JSON number (not a boolean) is also an upsert key, in its canonical string form: integers as plain digits (`12345`, never `12345.0` or `1.2345e4`), other numbers as the shortest decimal that reads back the same, without an exponent (`12345.5`, `0.00001`); the key is URL-encoded in the path like a string, and `12345` and `"12345"` are the same key. A number is accepted only if persistence can hold it exactly (SmartStore stores JSON, so floating-point values go through doubles): an integer-typed value (including an integral `NSDecimalNumber` that fits a long long) is sent as plain digits; a floating-point value (double, float, or a non-integral `NSDecimalNumber`) only if its shortest round-trip decimal has at most 15 significant digits. Anything else (for example `123456789012345.678` as a number, which comes back as `123456789012345.67`) is rejected before any request as a record-level error (`External id <field> is a number whose precision cannot be preserved; store it as a string`), like a boolean. A string is always exact, so it is the way to carry long decimals. The persistence round trip can silently turn a long `NSDecimalNumber` into a double (`1.0000000000000001` comes back as `1`), which a check at replay cannot see. So when a queue entry is written, the names of its `changes` fields whose `NSDecimalNumber` value is not exactly what the soup keeps are recorded in the entry (`impreciseFields`; `changes` itself is untouched). The replay consults the list only for the external id field and rejects the entry with the same precision error; other decimal fields (Currency, Double) are sent as before. The same applies to an `UPDATE`: if its `changes` contain the target's external id field and that field is listed in `impreciseFields`, the entry is rejected before any request (record-level error with the same message, `attempts` + 1, the entry stays queued, the sync ends `DONE`, normal blocking). An `UPDATE` with an exact number or a string there, one that does not touch the external id field, and one with an inexact decimal in another field are sent as before. A remapped entry keeps `impreciseFields`, and deferred entries get the same check when they are finally replayed. A missing key, JSON `null`, a blank or whitespace-only string, or a local id string (`local_...`) is no upsert key: the `CREATE` goes out as a plain `POST`, and the external id field is left out of its body. A boolean, object or array is not supported: the entry is rejected before any request is sent, as a record-level error (`lastError` says the external id value type is unsupported, `attempts` + 1, the entry stays, the sync goes on and ends `DONE`, and the usual blocking applies to the record and what depends on it).
- Upsert on `externalIdFieldName`: the external id value is in the path and the field is left out of the body (the server refuses it in both). A 201 carries the new `id`; on a live org a repeated upsert answers 200 with `{created: 0, id, success}`, so no lookup is needed. A 204 (if a server answers so) has no body: the id is read with `GET /sobjects/<type>/<externalIdField>/<value>?fields=Id` (value from the entry's `changes`, URL-encoded like in the upsert `PATCH` path), then the entry is completed like a normal create. A failing lookup is a **transport** error whatever its status (300, 4xx or 5xx), and so is a 2xx answer without a usable id: the upsert was accepted, so the record is unknown but not rejected. The sync fails with the entry kept, and the entry gets `acceptedUnresolved` (see below). A 300 (several matches) on the upsert itself is a record-level error.
- Record-level (permanent) error (HTTP 4xx other than the transport-class codes below, an entry with no object type or kind, a missing record or soup): handled by the [error policy](#error-policy-and-parked-entries). With the default policy (`PARK`) the entry and its dependants are parked, `lastError` and `attempts` + 1 are written on the entry, `__last_error__` on the record, and the sync goes on and ends `DONE`. With `STOP` the sync fails at the entry, which stays `PENDING` at the head.
- Transport error: `attempts` + 1 and `lastError` on the entry, the sync ends `FAILED` and the entry stays at the head of the queue (unless `maxAttempts` is reached: then it is parked with its dependants, and the sync still ends `FAILED`). Running `reSync` (by id or name) resumes from the head. An error is record-level only if it is a MobileSync error (`kSFMobileSyncErrorDomain`) or a REST error with HTTP status below 500 other than 401, 408, 429 and `REQUEST_LIMIT_EXCEEDED`; everything else (no network, cancelled, OAuth errors, 401, 5xx, 408, 429) is a transport error. A 401 is sync-wide: the sync fails, the head entry gets `attempts` + 1 and `lastError` like any transport error, and the entries behind it are untouched.
- Deferral after a record-level error (in-run rule; under `PARK` the entries it would defer are **parked** instead of left `PENDING`, see [Error policy](#error-policy-and-parked-entries); under `STOP` the run ends at the entry, so nothing is deferred): for the rest of the run, every later entry for the same record (same `soupName` and `recordId`) is deferred, and so is every entry whose `parentRef` or top-level `changes` value is the id of a rejected or deferred record (so a `CREATE` that refers to a rejected `CREATE` waits too). A deferred entry stays `PENDING`: nothing is sent, `attempts` and `lastError` are unchanged. The sync goes on with the unrelated records and ends `DONE`. On the next run the rejected entry is again the first entry of its record, so an older edit is never sent after a newer one. While the run has a blocked entry, an upsert `CREATE` (one with `externalIdFieldName` and an external id value) resolves its destination first with `GET /sobjects/<type>/<field>/<value>?fields=Id` (no lookup is made when nothing is blocked). If the Id found is the `recordId` of a blocked entry of the same type, the `CREATE` is deferred. A 404, or an Id that is not blocked, means the upsert is sent as usual. A transport-class failure of the lookup fails the sync (the `CREATE` stays, `attempts` + 1, `lastError` set, nothing sent). A 2xx answer whose `Id` is blank (including whitespace only), missing or unparseable is a transport-class failure like the one above (the sync fails, the `CREATE` stays at the head with `attempts` + 1 and `lastError` set, nothing is sent). Any other 4xx answer (other than 404, for example 300 or 403) is inconclusive and the `CREATE` is deferred. A rejected upsert `CREATE` has no server id: later upsert `CREATE`s with the same object type, external id field and value are deferred without a lookup. After a rejected upsert `CREATE` the destination is looked up the same way (this is the only lookup made after a rejection): an Id found blocks that server record, a 404 blocks nothing more, a transport-class failure fails the sync (the `CREATE` keeps `attempts` + 1 and `lastError`), a 2xx answer with a blank, missing or unparseable Id fails the sync too (the rejection already counted as the one attempt), and any other 4xx answer is inconclusive: later entries of that object type with a server `recordId` are deferred. A server record is one record whichever soup holds its row: a rejected entry for a server id defers the later entries for that `(type, serverId)` in every soup. A blank id (empty or whitespace only) is never accepted as a server id: in a create response, an upsert lookup or a destination lookup it is a transport-class failure. An upsert `CREATE` that is itself deferred (by a blocked parent or dependency, or by an earlier entry of its record) resolves its destination with the same lookup and blocks it the same way, so a newer edit of that server record cannot reach the server before the deferred upsert; a failure of that lookup is handled as above (the deferred `CREATE` gets `attempts` + 1 once). The answer is cached per run by object type, external id field and value: a value is looked up once as long as no write has succeeded in between. Every write that the server accepts (a 2xx answer to a `CREATE`, `UPDATE`, `DELETE` or upsert) clears the whole cache, because it may have moved an external id to another record; rejected writes and lookups do not. No lookup is made after a rejected upsert `CREATE`, or for a deferred one, when no entry follows it in the run. Only the lookup before sending an upsert while a block is active is always made, because it decides whether the upsert is sent. A `CREATE` without an external id is never affected. **Stale refresh:** after every write that the server accepts, each deferred or parked upsert is marked stale; before the next entry that addresses a server record of the same type (or refers to a server id), its destination is looked up again, reading the upsert's current row whatever its status (parked rows too). A failed refresh lookup fails the sync, but adds no attempt to an upsert that is already parked or rejected. A `DELETE` of a record that still has a local id sends nothing and is not deferred, unless its `CREATE` has `acceptedUnresolved` (below).
- One replay at a time per store: a queue sync started while another one runs on the same store waits until the first is `DONE`, `FAILED` or `STOPPED` (the gate is held through the last request and the local commit), then reads the queue as the first left it. This keeps two syncs from sending the same `CREATE`.
- Unexpected answer (a 2xx without the expected content, e.g. a create without id): treated like a transport error (`attempts` + 1, sync `FAILED`).

#### Temp-id remapping

A `createLocal` record has a local id. When its `CREATE` succeeds, the server id replaces the local id in one transaction: the record is rewritten in place (`Id` = server id, `__last_error__` removed, flags as described under Success: clean unless entries for the record remain); the pending entries of the same soup get their `recordId` rewritten, and the pending entries of any soup get `parentRef` and the top-level string values of `changes` that are exactly the local id (a lookup such as `AccountId`) rewritten; the replayed entry is removed. If another row of the soup already has the server id (for example after a sync down, or an upsert that updated an existing record), the duplicate is removed in the same transaction, and the surviving row starts from the cached fields of the existing row (so fields the upsert did not change, such as a `Phone` that was not edited, are kept) overlaid with the fields of the created row. The pending `UPDATE` entries for that server id that are newer than the replayed `CREATE` (higher `sequence`; an older parked or pending edit is not applied over the upsert) are then applied in sequence order, so a newer local edit is not lost. The row stays dirty (locally updated, not created) while entries remain, and a pending `DELETE` marks it locally deleted again. Only exact top-level values are rewritten (not substrings and not nested values). The map of replaced ids is keyed by `(soupName, localId)`. If a `CREATE` fails, the entries that refer to its local id are deferred (see above), not sent. A `DELETE` of a record that still has a local id is not sent: the record is removed locally and all of its entries (the failed `CREATE`, any `UPDATE`, parked or not) are dropped. The exception is a record whose `CREATE` has `acceptedUnresolved` (see Queue entry fields): the record may exist on the server, so the `DELETE` waits like any entry of a blocked record. A `DELETE` that the server accepts (or answers 404) also removes every other entry of the record.

**Local ids are unique store-wide.** Because references (`parentRef`, `changes` values) are rewritten in all soups, `createLocal` rejects a caller-supplied `Id` that is already used by a record of any soup with an `Id` index or by a queue entry of another soup (error 909, nothing written). Generated local ids get the same check: `createLocal` retries (up to 100 times) when a generated id collides with a record or queue entry of another soup.

### Error policy and parked entries

Two options on `QueueSyncUpTarget` (properties of the target, persisted in its JSON, so `reSync` and named syncs keep them; missing keys mean the defaults):

```swift
let target = try QueueSyncUpTarget(onPermanentError: .park, maxAttempts: 5)   // or set the properties
target.onPermanentError = .stop      // JSON "onPermanentError": "PARK" (default) or "STOP"
target.maxAttempts = 3               // JSON "maxAttempts": 0 (default) means never
```

The throwing initializer rejects a negative `maxAttempts`. A persisted target with an unknown policy or a negative or non-numeric `maxAttempts` still loads: the defaults are used and a warning is logged.

| Class of error | Examples | Result |
|---|---|---|
| Transient (transport) | no response, 5xx, 401, 408, 429, 403 `REQUEST_LIMIT_EXCEEDED`, a 2xx without a usable id | The sync ends `FAILED`; `attempts` + 1 and `lastError` on the entry, which stays `PENDING` at the head. If `maxAttempts` is reached the entry is parked with its dependants, and the sync still ends `FAILED` |
| Permanent (record-level) | other 4xx, missing record, soup or `sobjectType` | `PARK` (default): the entry and its dependants are parked and the replay goes on; the sync ends `DONE`. `STOP`: the sync ends `FAILED` at the entry, which stays `PENDING` at the head (`attempts` + 1, `lastError`); with `maxAttempts` reached it is parked too |
| 404 on `DELETE` | | Success (unchanged) |
| 404 on `UPDATE` | | See [404 on update](#404-on-update) |
| Any other 404 | unknown or inaccessible sobject type | Permanent error |

**Parking.** `status = PARKED` entries are never read or sent by the replay. Parking entry E of record R, in one transaction with the record's `__last_error__`: E gets `status = PARKED`, `lastError` and `attempts` + 1; its **dependants** (every `PENDING` entry with a higher `sequence` that belongs to R, that is the same `(soupName, recordId)` or the same server id (same `sobjectType` and `recordId`) in another soup, that refers to R's id in `parentRef` or a top-level `changes` value, that is an upsert `CREATE` on the same external id value, or that depends on an already parked dependant) get `status = PARKED` only (an upsert `CREATE` is parked by the replay when it reaches it, with the same result): their `lastError` and `attempts` are left alone, so a root cause (it has a `lastError`) can be told from a dependant (it has none). A `DELETE` of a record that still has a local id is not parked: it sends nothing and removes the record and all its entries (unless the record's `CREATE` has `acceptedUnresolved` and is blocked: then the `DELETE` is deferred, and so parked, with it). The record of a parked entry stays dirty (flags unchanged), so `LEAVE_IF_CHANGED` sync downs keep it and ghost cleanup does not delete it. A dependant record's `__last_error__` is not touched.

The write API still works on a record that has parked entries: the new entries are `PENDING`, and the next replay parks them as dependants when it reaches them (a newer edit never reaches the server before an older parked one). Parked entries are remapped like pending ones when a `CREATE` they refer to succeeds. `sync.totalSize` is the number of `PENDING` entries at the start; parking dependants does not change it.

**Inspecting parked entries.** There is no inspection, retry or discard API yet (planned). Until it ships, query the queue soup with SmartStore, for example:

```swift
let sql = "SELECT {mobilesync_queue:_soup} FROM {mobilesync_queue} WHERE {mobilesync_queue:status} = 'PARKED' ORDER BY {mobilesync_queue:sequence}"
let spec = QuerySpec.buildSmartQuerySpec(smartSql: sql, pageSize: 100)
```

Each entry has `soupName`, `recordId`, `sobjectType`, `kind`, `changes`, `status`, `lastError` (a JSON dictionary written by the replay: root causes only), `attempts` and `sequence`; the record carries `__last_error__`. Entries with `lastError` are the root causes. The record's local edits are still in its soup.

### 404 on update

The server answered an `UPDATE` with HTTP 404 and error code `NOT_FOUND` or `ENTITY_IS_DELETED` (the record was deleted on the server; a bare 404 may also mean an unknown sobject type, which is a plain permanent error). The sync's merge mode decides (it is read from the sync state, so `reSync` keeps it; this is the only use of `mergeMode` by queue syncs):

- `LEAVE_IF_CHANGED`: the entry is parked with its dependants (`lastError` is the server error), so the app can see that the record was deleted remotely.
- `OVERWRITE` (the default of the examples above) with a non-empty `fieldlist` in the sync options: the record is **re-created** with `POST /sobjects/<type>`, sending the fields of the record soup that are in `fieldlist` (never `Id`, `attributes`, `__*` or `_soup*` fields). The answer is treated like a `CREATE` of a record whose "local id" is the old server id: the record is rewritten in place with the new id (clean unless other entries remain), the `UPDATE` entry is removed, and entries of the same soup with the old `recordId`, and `parentRef` and top-level `changes` values equal to the old id in any soup, are rewritten to the new id (field values equal to an id re-created earlier in the same run are replaced too). A later `DELETE` entry for the record deletes the new one. A pending CREATE whose external id field holds the old server id of the re-created record stays an upsert on that value (the value is a valid external id, not a local id).
- If the local row was removed while the update was in flight, nothing is re-created: the entry gets a normal record-level permanent error (parked under `PARK`, the sync fails under `STOP`).
- `OVERWRITE` without a `fieldlist` (nil or empty): the entry is parked with `lastError` "404 on update: no fieldlist to re-create the record" (no guessing of createable fields).

Pass the `fieldlist` of the record fields to re-create to `SyncOptions.newSyncOptions(forSyncUp:mergeMode:)`; it is ignored for everything else.

### Sync Down Consistency

A record that a sync down overwrites must not keep queue entries that would replay stale edits over the fresh server copy. The sync-down save paths drop the queue entries (any status, `PENDING` or `PARKED`) of every record they save: `SFSyncTarget cleanAndSaveRecordsToLocalStore` (SOQL, MRU, SOSL, refresh and briefcase targets; the briefcase target goes through it once per soup, one transaction per soup), and the parent-children tree save (parent and children soups, each with its own `idFieldName`; parents and children of a page are saved in **one** transaction, so a failure saving a child rolls back the parents too). Layout and metadata targets do not save app records and skip it. The ids are matched on `(soupName, recordId)` with each target's own `idFieldName`, in chunks of 500, so entries of the same `recordId` in another soup are untouched. If the store has no queue soup nothing happens, and nothing is created.

| Merge mode | Result for a record with queue entries |
|---|---|
| `OVERWRITE` | The record is overwritten with the server version (flags clean, a locally deleted record is undeleted) and its entries are dropped, parked ones too. Other records' entries stay |
| `LEAVE_IF_CHANGED` | Dirty records (any record with a pending or parked entry stays dirty) are skipped: record and entries are left alone. Clean records of the same page are saved. Dirtiness is checked again **inside the save transaction** (see below), so an edit made while the sync down runs is never overwritten. A parent-children sync skips the whole tree when the parent or any child is dirty; a Briefcase sync uses the dirty ids of all its soups |

The drop runs in the same SmartStore transaction as the save (`performTransaction`; one per soup, and a single one for the parents and children of a parent-children page): either the records and the removal of their entries are both committed, or neither is, so a failure or a crash cannot leave a stale entry (for example a `DELETE`) on a record that the sync down restored. If the transaction fails, the sync down fails (status `failed`) and the page is not reported as saved. The queue entries of a soup are removed through the internal `SyncQueue.dropEntries` (not public API). `SFSyncTarget cleanAndSaveInLocalStore` and the replay's own record rewrites (sync up) do not drop anything. Apps whose `SyncDownTarget` subclass overrides the save without calling `super` bypass the drop, and also the in-transaction dirty check of `LEAVE_IF_CHANGED`. A target that overrides the legacy `getIdsToSkip:soupName:` but not `getIdsToSkipInTransaction:soupName:error:` keeps its own policy: its ids are evaluated once, outside the transaction (the hook may read the store), and are added to the dirty ids read inside the transaction.

### Known Limitations

- `mergeMode` is used only by the 404-on-update rule, and `fieldlist` only for the re-create there; `createFieldlist` and `updateFieldlist` are ignored by queue syncs; there is no conflict check yet.
- Lookup fields in the **record soup copies** of later, still-unsent records keep the local id. Their queue entries are remapped (that is what is sent, so what the server receives is correct), and the copies heal on the next sync down. Tracked as W-25080581 (iOS) and W-25080584 (Android).
- A parked entry stays parked: there is no retry, discard or repair API yet (the inspection story). Inspect parked entries with SmartStore queries on `mobilesync_queue` (see Error policy and parked entries). `SyncQueue.unpark` is internal.
- **A CREATE can be duplicated.** A plain CREATE is a `POST`. If the server commits it but the response is lost (or the local step that records the server id fails), the next run sends the `POST` again and the server creates a second record. This is the same behavior as the existing sync-up targets (`SyncUpTarget`, batch, collection and advanced targets). Apps that cannot accept a duplicate set `externalIdFieldName` to a **Unique** External Id field and put a stable value in it: the CREATE is then an upsert, and a retry updates the first record instead.
- The names `mobilesync_queue` and `syncs_soup` are not reserved: setup alters (with re-indexing) the indexes of an existing soup with one of these names if its schema differs, which is the same convention as `syncs_soup`. An app that owns a soup with one of these names must rename it. Marker-based ownership for both soups is tracked as W-25146001 (iOS) and W-25146003 (Android).
- Field names containing `.` are treated as JSON paths by the request builder.
- **The re-create after a 404 on update is a plain `POST`.** It does not use `externalIdFieldName` and is not an upsert, so if the server committed it and the answer was lost, a retry creates a second record (same as the `CREATE` limitation above). Only the fields in `fieldlist` are sent, and only the record's own soup is rewritten: copies of the record in other soups keep the old id (**cross-soup duplicate**).
- **In-flight race.** The sync-down drop does not take the replay guard. A replay that already read the entry list re-reads each entry before sending it and skips one that was dropped; an entry that is already being sent when the drop runs completes normally (its request is out), and its completion cleans or dirties the record as usual. This is the same race as flag-based sync up against sync down.
- **An interrupted `CREATE` is not dropped by a sync down.** A `CREATE` keeps its local `recordId` until it succeeds and a sync down only returns server ids, so a `CREATE` whose `POST` was sent but whose answer was lost stays, and the duplicate limitation above applies.
- **Ghost cleanup can leave an entry.** Ghost cleanup removes only clean records, so it can leave an entry for a record it deleted; that entry is parked later as "record missing".
- **A failed re-create commit can duplicate.** The re-create after a 404 on update is a `POST`; if the server commits it but the local step that records the new id fails (store failure after the `POST`), the entry stays and the next run sends the `POST` again, creating a second record.
- A record edited with `updateLocal` while a `OVERWRITE` sync down runs is overwritten and its new entry dropped when its page is saved, as the flag-based path overwrites it today. With `LEAVE_IF_CHANGED` there is no such window: the dirty ids are read again inside the save transaction, so `updateLocal` either commits first (the record is skipped and its entry kept) or after the save (its entry is queued afterwards).
- Not covered yet: parent/children trees (`parentRef`, M2), per-field conflicts, batching, coalescing, the inspection, retry and discard API, `type: "queue"` in the JSON sync config, and Cordova / React Native bridges.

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

Target `type` values: `soql`, `sosl`, `mru`, `refresh`, `briefcase`, `parent_children`, `layout`, `metadata`, `custom`.

For custom targets, add `"iOSImpl": "MyTargetClassName"` — the class must extend `SFSyncDownTarget` or `SFSyncUpTarget`.

---

## Testing

MobileSync tests live in `libs/MobileSync/MobileSyncTests/`:

```bash
xcodebuild test -workspace SalesforceMobileSDK-iOS.xcworkspace \
    -scheme MobileSyncTests -destination 'platform=iOS Simulator,...'
```

Key test files: `SyncManagerTestCase.m`, `SyncDownTests.m`, `SyncUpTests.m`, `ParentChildrenSyncTests.m`, `BriefcaseSyncDownTests.swift`, `SyncQueueTests.swift`, `LocalWriteTests.swift`.

`SyncQueueTests`, `LocalWriteTests` and `QueueSyncUpTests` need no network or org login: plain `XCTestCase`s on a global store. `QueueSyncUpTests` intercepts the REST helper methods with a `QueueSyncUpTarget` subclass (`RecordingQueueTarget`).

Tests use `MockRestClient` / `MockRestResponse` to intercept REST calls without hitting a live org.
