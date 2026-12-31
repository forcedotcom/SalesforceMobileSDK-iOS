# Explicit App Attestation operations

App Attestation uses `UserAccountManager.shared.appAttestationEnabled`, which
defaults to `false`. Turning it off preserves saved App Attest key identifiers
and unfinished attempts to register those keys with Salesforce. An explicit
App Attestation call already admitted by the App Attestation Coordinator can
finish while its original SDK account or authentication attempt remains valid.
The next call observes the new setting. Mobile SDK does not schedule application
or OAuth retries.

Use the exact credentials object supplied by the SDK for the intended account or
active authentication attempt. A detached copy cannot acquire authority merely
by repeating an identifier. Removing an account, cancelling its attempt or
changing the Salesforce authentication host, OAuth client ID or Mobile SDK
credential identifier invalidates outstanding App Attestation work. Selecting
another current account does not redirect the original App Attestation call.

## Salesforce and Mobile SDK identifiers

| Value | Source | Meaning here |
|---|---|---|
| Salesforce authentication host | `OAuthCredentials.domain` | Host used to start Salesforce authentication and receive the App Attestation challenge and request to register the Apple App Attest key. Use a host such as `example.my.salesforce.com`, without a URL scheme or path. |
| Salesforce OAuth client ID (consumer key) | `OAuthCredentials.clientId` | Identifies the configured Salesforce External Client App or legacy Connected App. It is sent as `consumerKey` to Salesforce App Attestation endpoints. |
| Mobile SDK credential identifier | `OAuthCredentials.identifier` | Identifies this set of OAuth credentials and its Keychain entries when stored. Exact text is retained; repeating it on a copied object does not make that object SDK-recognized credentials. |

The account-less host/client-ID API requires no credential identifier. A
credential identifier retained with saved registration data describes its
original SDK request; it does not own the app's Apple App Attest key. These
values are distinct from the Mobile SDK device identifier, Apple App Attest key
identifier and UUID for an attempt to register that key with Salesforce.

## Account changes and interrupted key registration

Logout and cancellation end the original SDK request without deleting its saved
Apple App Attest inputs. A later eligible SDK request for the same Mobile SDK
device, Salesforce authentication host and OAuth client ID can continue supported
saved registration steps. Its credential identifier may differ, including when
switching between credential-bound and account-less calls. Mobile SDK checks the
new request's account or login validity independently; continuing this app's
registration does not revive the earlier OAuth request or its credentials.

Each call retains its original validity check through preparation and result
delivery. Once invalidated, that check remains invalid even if Mobile SDK later
tracks the same credentials again. New calls use the current eligible SDK
account or active authentication attempt. Loading an eligible saved account
after a failed account save/delete or a cache clear does not itself require
reauthentication for App Attestation. Mobile SDK keeps no process-long history
of logged-out credential identifiers to block those new calls.

Only one App Attestation operation runs at a time. A new call cannot take over a
running operation. A signed-in account or another login merely being present in
memory does not reserve the app's Apple App Attest key or pending registration
data. Each App Attestation call still validates its own SDK request.

When no other App Attestation operation is running, a valid call removes a saved
pending attempt whose Mobile SDK device identifier, Salesforce authentication
host or Salesforce OAuth client ID differs from its current request. Mobile SDK
rechecks the exact saved data and verifies Keychain removal before proceeding.
Normal optional preparation and explicit registration can then start a fresh
attempt using current identifiers. Retention of a confirmed Apple
serverUnavailable key/hash applies only while those identifiers remain compatible.
Cleanup also discards confirmed serverUnavailable progress for an incompatible
request, not only requests whose outcomes are unknown. Mobile
SDK does not resend that request under the new identifiers or delete Apple's
private key. A usable Salesforce-accepted key for the current device is preserved;
an accepted-key association for a stale device follows the SDK's removal rule.

After completed, verified cleanup, the old pending key identifier and challenge
hash are not retained as a cache for that Salesforce host or OAuth client ID.
The Apple private key may remain without a Mobile SDK association because Mobile
SDK does not delete Apple's private keys. This is the intended tradeoff for
allowing another eligible Salesforce request to prepare App Attestation.

| Request change | Pending Apple serverUnavailable inputs | Returning to the earlier request |
|---|---|---|
| Only the Mobile SDK credential identifier changes | Retain the key and exact challenge hash when device, Salesforce host and OAuth client ID still match. | Continue compatible saved progress using independently valid current SDK credentials. |
| Salesforce authentication host or OAuth client ID changes | Verify removal of the incompatible pending attempt before preparing the new request. | Use the currently usable Salesforce-accepted app/device key when available; otherwise normal registration can create a fresh key. The discarded attempt is not restored. |
| Mobile SDK device identifier changes | Remove the old-device pending attempt and any stale accepted-key association, with verification. | Apply normal key selection for the current device; do not revive old-device data. |

For example, request A can leave confirmed serverUnavailable progress, then
request B can discard it and finish registering a key. A later return to A may
use B's currently accepted app/device key without generating another key. If B
instead remains unavailable and no usable accepted key exists, returning to A
can discard B's pending attempt and register a fresh key. These are Mobile SDK's
key-selection rules, not a new guarantee of Salesforce service acceptance.
The interrupted/unverified cleanup handling below remains distinct from this
completed-cleanup policy.

The assertion-only method also removes incompatible pending progress, but never
registers a key. If no usable Salesforce-accepted key remains, it returns
failed. A temporary cleanup or verification failure starts no fresh Apple or
Salesforce request. A later eligible call can proceed once removal is verified.
If removal succeeded before verification failed, returning to the original host
and client restores any in-memory started-request details before continuing
that request; it does not generate a replacement merely because those saved
details are absent. If Apple is unavailable during fresh preparation, OAuth
still continues without the optional attestation parameter and Salesforce
decides whether to accept the token request.

If the response to a Salesforce key-registration request is lost, a later
eligible SDK call resends the saved request identifiers, Apple App Attest key
identifier and Apple attestation object. Mobile SDK optimistically assumes
Salesforce will accept a duplicate request with the same result; this is a
client policy, not a verified Salesforce service guarantee. Each call sends at
most one registration request. It retains these request values after a failed
send and confirms acceptance only after a successful Salesforce response. No
Apple key or attestation object is regenerated for this resend, and no OAuth
request is automatically repeated. Salesforce can still reject the request; no
indefinite challenge lifetime is assumed.

Salesforce HTTP 4xx responses other than 408, 425 and 429 are reported as
`failed` by the explicit registration method. Request timeouts (408), too-early
responses (425) and throttling (429) remain retryable, along with unknown
Salesforce outcomes and server errors. HTTP 400, 409, 410 and 422 mean
Salesforce will not accept the saved request values, and a new key and
challenge can plausibly succeed. For these statuses Mobile SDK marks the
pending key rejected, and the next eligible call registers one replacement
Apple App Attest key with a new Salesforce challenge. Other 4xx statuses, such
as 401, 403 and 404, usually point at access or configuration, so a new key
would not help: the saved key and request values are kept and a later eligible
call can resend them. An accepted registered key is never replaced this way.
These failed results carry no requiredAction: an arbitrary 4xx response does
not establish a supported prerequisite Mobile SDK can name. Failure ends that
invocation and triggers no automatic retry. A replacement does not guarantee
that Salesforce will accept the request.

Apple provides no API to delete an App Attest key, so each replacement leaves
an unused key on the device. A rejection that replacement cannot fix, such as
an organization setting that rejects every registration, creates one
replacement per eligible call, never more. Mobile SDK accepts this and does not
bound consecutive replacements. The same applies after a lost response: if
Salesforce accepted a registration but the response was lost, the resend can
meet a consumed challenge and a rejection, and the call then recovers through
replacement. Salesforce may keep the earlier key registered and unused.

After a temporary Keychain failure, a later eligible call can resume once the
original saved Salesforce registration data can be verified. Changed or
unverifiable saved data remains preserved and cannot authorize a resend.

When Apple key generation has no saved result, a later eligible call verifies
that no accepted key exists and replaces the unfinished attempt with a fresh
key-generation attempt. It makes at most one new Apple key-generation call; a
failure leaves progress for another eligible invocation.

When an Apple attestation request has no saved outcome, a later eligible call
can retire that unfinished key and start one fresh attempt to register an Apple
App Attest key with Salesforce. Retiring means Mobile SDK stops using that key;
it does not delete Apple's private key.
It never repeats the uncertain Apple request using the old key. This requires
verified, compatible saved data proving Salesforce registration had not started.
Confirmed, readable Apple `serverUnavailable` progress instead reuses the exact
saved key identifier and challenge hash for compatible device/host/client
identifiers, including after temporary verification read failures. Incompatible
requests follow the completed-cleanup policy above. Confirmed Salesforce acceptance finishes locally without another
registration request. No general reset operation is exposed.

If Apple returns `invalidKey` while attesting a pending key, a later eligible
registration or optional-preparation call retires that pending key and creates
one fresh attempt. Repeated rejection returns control to the caller rather than
starting an internal retry loop. Confirmed `serverUnavailable` remains a same-
key, same-hash retry.

If Apple returns `invalidKey` while generating an assertion with a Salesforce-
accepted key, Mobile SDK marks that key unusable and stops selecting it for
assertions. A later registration or eligible optional-preparation call
generates a fresh key and requests Salesforce registration. The old
registration details remain retired while replacement is pending; they are
replaced only after a successful Salesforce response and verified local storage
of the new accepted key. Interrupted replacement resumes its saved replacement
key and Salesforce key-registration request instead of creating another
replacement merely because the Salesforce response was lost.

The assertion-only `generateSalesforceAttestationParameter(for:)` method never
registers a replacement. Use the registration method, or normal optional SDK
preparation, before requesting an assertion from a replacement key. Salesforce
can reject the fresh registration; Mobile SDK never treats that failure as
acceptance and never overwrites another key's saved Salesforce acceptance
details.

## Registering an App Attest key with Salesforce and generating assertions

`AppAttestation.registerAppAttestKeyWithSalesforce(for:)` registers an Apple App Attest key with
Salesforce or finishes saving Salesforce's confirmed acceptance locally. It
chooses the supported saved steps internally. Repeating a successful call makes
no further request to register the key. Saved Apple key identifiers, challenge
hashes and confirmed Salesforce acceptance are retained. Success returns no
Apple assertion or Salesforce attestation parameter and exchanges no OAuth tokens.

`AppAttestation.generateSalesforceAttestationParameter(for:)` creates a fresh Salesforce attestation
parameter using a compatible App Attest key already accepted by Salesforce. It
never registers a key. Without such a usable key, this operation fails. When
eligible, the optional `attestationIfEnabled` path registers the App Attest key
with Salesforce as needed, then obtains a fresh Apple assertion.

Both explicit methods are asynchronous main-actor APIs. Their Objective-C
completion handlers expose the same result/error contract. The optional
`attestationIfEnabled(for:consumerKey:)` method remains available before login.
It accepts a Salesforce authentication host and OAuth client ID without an SDK
account. It tracks that independent call's validity and may continue compatible
saved registration data whose original request had an SDK credential identifier.
Credential-bound SDK preparation uses its own current account or login-attempt
validity checks. Optional preparation returns `nil` when unavailable; Mobile
SDK's OAuth flow then handles Salesforce's token response.

An App Attest key accepted by Salesforce remains shared by this app on this
device. If Salesforce's acceptance is saved but the accepted key identifier still
needs to be saved locally, a later eligible request can complete that local step.
When the accepted key identifier is already saved, another current SDK request
can use it without clearing the earlier request's pending cleanup.

## Three failure categories

`AppAttestationOperationError` has three cases:

- `retry`: the same method can be invoked again with the same SDK-provided
  credentials and Salesforce authentication host/OAuth client ID. Mobile SDK
  has established a supported way to repeat that method; the app chooses when
  to try again, delays between attempts and attempt limits. A new assertion
  attempt obtains a fresh Salesforce challenge and Apple assertion.
- `actionRequired(action)`: perform the named supported prerequisite first.
  `enableAppAttestation` refers to the existing flag, if the app chooses to enable
  App Attestation. `useCurrentAccountCredentials` refers to the exact
  OAuthCredentials object recognized by Mobile SDK for the **same intended
  account**, without switching to another selected account.
  `correctDomain` and `correctConsumerKey` identify known invalid supplied inputs;
  the SDK does not invent their correct values.
- `failed`: this operation has no known supported safe retry or concrete
  prerequisite. This does not mean every later authenticated workflow is unusable.

Cancellation retains its native error and is not an instruction to retry. Key
retirement is limited to the verified recovery cases described above.
Incompatible pending attempts follow the cleanup rule above. Malformed or
changed saved data and Keychain results that cannot be verified remain
preserved failures. Apps receive no general key-erasure, reinstall or
private-key export instruction; Mobile SDK manages supported retirement and
fresh registration internally.

The result describes the supported next call, not a guarantee that a service or
Keychain will have recovered. Mobile SDK validates the original SDK request
before classifying a failure and never delivers data prepared for replaced saved
key details. The app controls whether and when to make another call.

| Internal reason | Public result | Supported next call |
|---|---|---|
| Temporary Keychain access failure; no invalid saved data is known | `retry` | Read and validate saved data again after access recovers. Known nonrecoverable Keychain statuses remain `failed`. |
| Saved data could not be verified after a write, but a compatible continuation is verified | `retry` | Continue the verified saved step; preserve partial writes and known Apple/Salesforce outcomes. Conflicting or malformed data remains `failed`. |
| Unknown Apple attestation result with matching saved request values | `retry` from registration | Preserve the started request if an older step was left in storage, then retire its uncertain key and register one fresh key. Never repeat the uncertain Apple call. |
| Unknown Salesforce key-registration result with the identical saved request values | `retry` from registration | Resend those values optimistically. An increased revision alone does not change the request. Changed key/hash/attestation values are preserved failures. |
| Confirmed Apple `serverUnavailable` for compatible request identifiers | `retry` | Reuse the exact saved key identifier and challenge hash. An older response does not describe a newer started request. |
| Valid saved registration progress advanced while the SDK request remains current | `retry` | Start a new method invocation using verified saved progress; discard this call's stale result. |
| Accepted-key details changed to a usable key during assertion-only preparation | `retry` | Obtain a fresh Salesforce challenge and Apple assertion using the newly read accepted key. Never register a key in the assertion-only method. |
| Temporary Salesforce challenge connection failure, HTTP 408/425/429 or HTTP 5xx | `retry` | Request a challenge again; registration retains its known Apple key. A definitive HTTP rejection takes precedence; successful headers do not hide a temporary body-read failure. |
| Salesforce HTTP 400, 409, 410 or 422 on key registration | `failed` | Retire the pending key. A later eligible call registers a replacement key and challenge. No required action is added. |
| Other Salesforce HTTP 4xx (not 408/425/429), such as 401, 403 or 404, on key registration | `failed` | Keep the saved key; a later eligible call can resend it. No required action is added. |
| Locally invalid Salesforce request, exhausted revision, invalid/unsupported data | `failed` | No supported repetition of this failed step is promised; no guessed required action is added. |
| Assertion-only preparation with a known absent/unusable accepted key | `failed` | This method cannot register or replace a key. |
| Cancellation or invalidated/replaced original SDK request | Native cancellation or existing stale-request failure | Do not convert the old request into a retry or deliver its result. |

If a later verified read already establishes successful Salesforce key
registration and completed local storage, registration can return success after
an earlier storage error. A failure to read storage is not proof that the stored
key is absent, unusable or corrupt.

```swift
@MainActor
func registerRequiredAppAttestKeyWithSalesforce(for credentials: OAuthCredentials) async throws {
    do {
        try await AppAttestation.registerAppAttestKeyWithSalesforce(for: credentials)
    } catch {
        // Cancellation or an unrelated error has no App Attestation category.
        guard let failure = AppAttestationOperationError(classifying: error) else {
            throw error
        }
        switch failure {
        case .retry:
            // The app may offer another registerAppAttestKeyWithSalesforce
            // call. Mobile SDK does not start a retry loop.
            break
        case .actionRequired(let action):
            // Present the named prerequisite for this same SDK account and
            // Salesforce OAuth configuration.
            _ = action
        case .failed:
            // End this App Attestation call without deleting saved key
            // identifiers or progress for registering the key with Salesforce.
            break
        }
        throw error
    }
}
```

The classification also bridges through `NSError.userInfo`, using
`SFSDKAppAttestation.operationErrorCategoryKey` and
`SFSDKAppAttestation.requiredActionKey`. Category values are `retry`,
`actionRequired` and `failed`; actions use the Swift case names above. The typed
Swift initializer reads this same metadata. OAuth errors retain their original
domain, code, wire string, localization and other information.

## A retry promise belongs to its method

Safely repeating `registerAppAttestKeyWithSalesforce` or `generateSalesforceAttestationParameter` does **not**
establish that an entire OAuth exchange can be repeated safely. Failure to prepare
the optional Salesforce attestation parameter may already have been followed by
a token request. An authorization code might have been consumed, a refresh token
rotated or a transport result lost. The existing `app_attest_failed` and
`app_attest_failed_retry` wire values remain unchanged; neither establishes that
repeating the entire OAuth method is safe. Without that guarantee, their added
category is `failed`, preserving the original OAuth error. Existing limited DPoP
nonce handling remains separate from an app deciding to call an OAuth method again.

Never replay a captured token-request body or reuse a consumed authorization code.
Never log Apple attestation objects, Apple assertions, the encoded Salesforce
attestation parameter, OAuth tokens, Apple key identifiers or saved challenge
hashes. These APIs do not add signing/provider setup, Native Login integration or
external qualification. Controlled SDK tests establish local behavior only.
