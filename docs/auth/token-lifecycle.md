# Token Lifecycle: Code Exchange, Refresh, DPoP, and RTR

This document describes how the iOS SDK acquires and renews OAuth tokens, attaches DPoP proofs,
manages nonces, handles Refresh Token Rotation (RTR), and safely replays REST requests under
concurrency.

The primary classes are:

- **`NativeLoginManagerInternal`**, **`SFUserAccountManager`** — native REST exchange, owning-session/attempt checks, identity handoff and account completion.
- **`SFOAuthCoordinator`** — drives interactive authentication and authorization-code exchange.
- **`SFSDKOAuth2`** — sends token-endpoint requests and handles DPoP nonce challenges.
- **`SFSDKTokenRefreshCoordinator`** — coalesces refresh requests per credential.
- **`SFOAuthSessionRefresher`** — builds a refresh request, updates credentials, and records RTR.
- **`SFRestRequest`** — builds an authenticated resource request with Bearer or DPoP headers.
- **`SFRestAPI`** — tracks request attempts, starts refresh, and replays active requests.
- **`DPoPRequestDecorator`**, **`DPoPProofBuilder`**, **`DPoPKeyStore`**, **`DPoPURL`**, and
  **`DPoPNonceCache`** — DPoP proof construction, key storage, URL canonicalization, and nonce
  caching.

---

## 1. Authorization Code Exchange

**Entry point:** `SFOAuthCoordinator.beginTokenEndpointFlow`

After web authentication (embedded WebView or system browser) returns an authorization code, `SFOAuthCoordinator`:

1. Obtains an App Attestation assertion when attestation is enabled for the login domain.
2. Creates `SFSDKOAuthTokenEndpointRequest` with the client ID, redirect URI, server URL,
   credential identifier, token type, authorization code, PKCE verifier, and optional assertion.
3. Calls `SFSDKOAuth2.accessTokenForApprovalCode`.
4. `SFSDKOAuth2` builds `POST /services/oauth2/token` using the authorization-code grant.
5. If the credential is on the DPoP path, it adds a proof without `ath`, because no access token
   exists yet.
6. `sendTokenEndpointRequest` harvests `DPoP-Nonce` and retries exactly once when the server
   returns a nonce challenge.
7. On success, `SFOAuthCoordinator` updates `SFOAuthCredentials` with the access token, refresh
   token, instance URL, token type, and additional OAuth fields.

The credential identifier is established before token exchange. It is the stable scope for the
DPoP keypair, nonce cache, and later refresh coalescing.

---

### 1.1 Native Login code exchange

**Entry point:** `NativeLoginManagerInternal.sendAuthenticationRequest`, used by password
login, passwordless authorization completion and registration completion. These direct REST
requests do not use `SFOAuthCoordinator.beginTokenEndpointFlow` for the initial exchange.

- Resolve the owning native auth session by scene, client ID, callback and normalized community
  URL. `beginNativeAuthentication:` records a new attempt identity. The native
  `AuthenticationContext` captures `usesDPoP` from the session request's optional `useDPoP` override, otherwise from the current process flag. Later flag changes do
  not alter that context during authorize/token exchange.
- With DPoP enabled, use the session credentials identifier/keypair for both POSTs. Append
  `dpop_jkt` to the authorize form body and attach a proof. Parse a JSON response with code,
  community URL and community ID; then send a token POST using the configured native callback,
  PKCE verifier and `authorization_code` or `hybrid_auth_code` grant. These proofs have no `ath`.
- Before each send and around asynchronous crypto work, verify the attempt is still current.
  Key loading and proof creation use `performCrypto` off the main thread.
- Cache nonempty nonce headers from either response. Retry an individual authorize/token
  request once only for HTTP 400/401, exact JSON `error=use_dpop_nonce`, and a nonempty
  `DPoP-Nonce`. Preserve the body/key and generate a fresh proof. Malformed/unrelated errors,
  missing nonce and a second challenge do not trigger another retry. This does not broaden or
  narrow the existing shared `DPoPRequestDecorator.isNonceChallenge` rule.
- `completeNativeAuthentication:context:` validates ownership and hands token data to
  `createNativeUserAccount:authSession:`. Token-response handling updates the same session
  credentials and starts identity retrieval. Returning native success means the token handoff
  was accepted; identity retrieval, account persistence and app success notification complete
  through the existing account-manager lifecycle afterward.

A nonce received at authorize can seed token exchange, so an empty nonce cache at the first
native token POST is not guaranteed. A signing/key failure aborts native authentication rather
than retrying unsigned. With DPoP disabled, requests retain the native Bearer exchange while
still enforcing ownership checks.

### 1.2 Native ownership and fallback

Ownership is scene/auth-session plus attempt identity, not merely the current user or manager.
Late identity callbacks and identity-refresh results must still belong to the owning attempt.
Failure/cancellation cleanup removes native key/nonce state only when no persisted account or
other auth session references it. Once token data is handed to identity retrieval, that session
is not treated as an abandoned pre-token attempt. Replacement-account cleanup must preserve
its newly published credentials.

`fallbackToWebAuthentication()` resets the native authentication and starts an independent
web flow. It transfers no native identifier, keypair, nonce or proof. The existing browser
flow determines its own DPoP state; cancellation can return to a fresh Native Login. The
normal account-completion path records token type and feature markers for native sessions too.

### 1.3 Debug Native Login mode

Apps with developer support enabled (the default in debug builds) can switch to Native Login, unless they register their own Native Login, from the developer
support **Login Options** screen (**Authentication Mode**: Browser / Native). The choice and its
External Client App (consumer key, HTTPS callback URL, community URL with path, DPoP, hybrid)
persist in `SalesforceManager.debugLoginSettings` (`NativeLoginDebugSettings`, its own
`UserDefaults` suite), apart from the boot config and the global `usesDPoP` /
`useHybridAuthentication` flags. They are inert unless `isDevSupportEnabled` is true and the app
did not call `useNativeLogin` (`appRegisteredNativeLogin`). `apply(json:)` takes the same JSON keys
as Android; `resetForUITesting` clears them.

- **Routing.** `applyDebugNativeLoginSettings` runs at the end of `initializeSDK` and before each
  auth request is built (`authenticateWithCompletion:` and Login Options restarts). In Native mode
  with a complete configuration it registers `SFSDKDebugNativeLoginViewController` and a
  `NativeLoginManagerInternal` for the debug config, so the regular native routing
  (`nativeLoginEnabled`) presents the SDK's debug form; otherwise it unregisters them. Running at
  `initializeSDK` keeps the `NL` marker of a restored native session, like an app calling
  `useNativeLogin` at launch.
- **DPoP and hybrid.** The native auth request carries the debug `useDPoP` choice as its
  `useDPoP` override (see 1.1), and the manager's `useHybridAuthenticationOverride` selects the
  token grant. The browser values are untouched.
- **Restart.** Closing Login Options rebuilds the scene's request through
  `authRequestAfterLoginOptionsChangeForSession:`, native or browser per the new settings. A
  browser request built after a native one uses the selected login host, not the community URL.
- **Fallback.** **Log In with Browser** calls `fallbackToWebAuthentication()`; the browser login
  uses the boot config and browser options.
- **Diagnostics.** With developer support enabled `sendAuthenticationRequest` records each authorize/token
  attempt in the internal `NativeLoginDiagnostics` (also written to the SDK log at debug level through `SFSDKCoreLogger`): stage, HTTP
  status, OAuth error and truncated description, whether a proof was sent and a nonce received,
  and the retry count. Nonce values, proofs, codes, verifiers, tokens and passwords are never kept.

---

## 2. Token Refresh

Refresh can be requested by multiple SDK components, including `SFRestAPI`,
`SFIdentityCoordinator`, `SFUserAccountManager`, and `SFOAuthCoordinator` (whose own refresh
branch — used by apps that drive `SFOAuthCoordinator` directly with existing credentials —
delegates here rather than refreshing directly). They all use the shared
`SFSDKTokenRefreshCoordinator`; callers should not construct an independent refresher. Routing
every refresh through the single coordinator means there is one refresh implementation and one
single-flight gate: no path can bypass coalescing and double-spend a rotated refresh token.

### 2.1 Per-credential coordination

**Entry point:** `SFSDKTokenRefreshCoordinator.refreshSessionForCredentials`

The coordinator owns a serial queue and a dictionary keyed by `credentials.identifier`:

```text
activeRefreshes[credentials.identifier] = {
    refresher,
    completionBlocks[],
    errorBlocks[],
    backgroundTaskId
}
```

The first caller for a credential creates the entry and starts one `SFOAuthSessionRefresher`.
Later callers for that credential append their callbacks to the same entry. Refreshes for different
credential identifiers remain independent.

```text
Caller A                         Caller B, same credential
-------------------------------- --------------------------------
serial queue:
  no active entry
  create entry
  append A callbacks
  start refresher
                                 serial queue:
                                   find active entry
                                   append B callbacks
                                   return without another POST

token endpoint completes
serial queue:
  remove active entry
  end background task
main queue:
  notify A and B with one result
```

The coordinator serial queue protects only bookkeeping. It is not held during App Attestation or
network I/O. Completion and error callbacks are delivered on the main queue.

If iOS background time expires, the coordinator removes the active entry and delivers a
cancellation error to its waiters. A later network completion for that removed entry is ignored.

### 2.2 Refresh execution

`SFOAuthSessionRefresher` validates that the credentials contain an instance URL, client ID, and
refresh token. It then:

1. Obtains an App Attestation assertion when enabled.
2. Builds `SFSDKOAuthTokenEndpointRequest` from the current credentials.
3. Calls `SFSDKOAuth2.accessTokenForRefresh`.
4. Sends `grant_type=refresh_token` (or the configured hybrid refresh grant).
5. Attaches a DPoP proof and handles one token-endpoint nonce challenge when required.
6. Updates the shared `SFOAuthCredentials` object from the response.
7. Posts `kSFNotificationUserDidRefreshToken` on success.
8. Returns the updated credentials to the coordinator, which fans the result out to every waiter.

---

## 3. Refresh Token Rotation

With RTR, a successful refresh can return a new refresh token and invalidate the token used for
that exchange. Concurrent refresh POSTs with the same old token can therefore cause a successful
request to be followed by `invalid_grant` and logout.

`SFSDKTokenRefreshCoordinator` prevents that double spend by allowing at most one refresh request
per credential identifier. Unlike the Android winner/loser wait model, iOS stores callback arrays
on the in-flight entry and broadcasts the single result asynchronously.

On a successful response, `SFOAuthSessionRefresher` compares the updated refresh token with the
one used for the request. When it changed, the refresher:

- records `lastTokenRotationDate` on `SFOAuthCredentials`; and
- registers the `RT` app feature marker for the account, when one exists.

During a first login the account does not exist yet while the identity fetch runs (see 6.1). If an
identity 401/403 triggers a refresh that rotates the token, the rotation is still recorded on the
credentials (`lastTokenRotationDate`, and the new refresh token is kept), and
`SFUserAccountManager finalizeAuthCompletion:` registers `RT` for the user as soon as the account is
created. So `RT` is in the user agent from the first screen after such a login. A refresh that does not
change the token (non-RTR apps) records and registers nothing.

`RT` is sticky and persisted with the user account. For a refresh of an existing account,
`SFOAuthSessionRefresher` also computes the token request's `User-Agent` from the account that owns
the credentials and passes it through `SFSDKOAuthTokenEndpointRequest`. `SFSDKOAuth2` installs that
request-scoped value before sending. This guarantees that the first refresh after an app restart
contains the owner's complete persisted feature set—including `RT` after a prior rotation—even if
ambient current-user state has not been restored yet or identifies another account. Token requests
without a known account retain `SFNetwork`'s current-user fallback.

If a refresh response omits `refresh_token`, `SFSDKOAuth2` carries the request's existing refresh
token into the parsed response. This preserves non-RTR sessions without making an omitted value
look like a rotation.

---

## 4. DPoP Proof Attachment

`SFRestRequest.prepareRequestForSend` delegates authentication headers to
`DPoPRequestDecorator.applyAuthHeaders(_:credentials:)` unless the caller already supplied
`Authorization`.

```text
applyAuthHeaders(request, credentials):
  if accessToken is empty -> leave request unchanged
  if shouldAttachDPoP(scope, tokenType):
    if tokenType explicitly identifies DPoP
       and uiSid is nonempty
       and SalesforceManager.shouldUseUiSidBearer(forPath) is true:
      set Authorization to "Bearer <uiSid>"
      remove any stale DPoP header
      return
    set Authorization to "DPoP <token>"
    LOAD (never create) the credential-scoped EC P-256 keypair:
      - found        -> use it
      - confirmed absent (errSecItemNotFound) -> throw boundKeyMissing (fail fast, no mint)
      - indeterminate (any other OSStatus, e.g. device locked) -> throw boundKeyUnavailable (retry)
    canonicalize the request URL for htu
    read a cached nonce for the URL and credential scope
    build a fresh proof with htm, htu, iat, jti, nonce, and ath
    set the DPoP header
  else:
    set Authorization to "Bearer <token>"
    remove any stale DPoP header
```

`SalesforceManager.uiSidBearerPathPolicy` is a synchronous, process-wide app override. Its
built-in default returns false for every path, so no request uses UI-session Bearer authentication
until an app registers a policy. `shouldUseUiSidBearer(forPath:)` resolves the override or the
default. Authentication calls it only after confirming both an explicit DPoP token type and a
nonempty `uiSid`; Bearer credentials, a missing UI session, and the nil-token-type transition
window never invoke the policy. Assigning `nil` restores the default.

The four-argument `applyAuthHeaders(_:scope:accessToken:tokenType:)` overload remains available to
callers that hold only raw token fields. It treats the explicit `tokenType` as authoritative and
cannot select `uiSid` because none is supplied.

The credential-object convenience overload uses `shouldAttachDPoP(scope:tokenType:)`. An explicit
token type is still authoritative, but when `tokenType` is nil during the `/authorize` to `/token`
transition, that overload can fall back to credential-scoped key material. This fallback also does
not consult the global preference. Token-endpoint proofs omit `ath`; resource proofs bind the proof
to the current access token with `ath`.

`DPoPKeyStore` caches each credential-scoped `SecKey` handle in process memory, keyed by the derived
Keychain key name. The first keypair lookup for a scope performs the Keychain lookup (or Secure
Enclave key generation on a *binding* path's first use) and caches the resulting handle; every
subsequent proof build for that scope reuses the cached handle directly, skipping the Keychain
(`SecItemCopyMatching`/`securityd`) round-trip and the exclusive lock that previously serialized
every DPoP proof build across every credential. Proof signing still happens per request against the
Secure-Enclave/Keychain-backed private key — only the *lookup* is cached, so no private-key material
is exported or held in plaintext.

### 4.1 Key generation vs. load-only lookup (bound credentials never mint)

Key **generation** happens only on the two **binding** paths, where the key is first created and the
server is told its public thumbprint:

- `SFOAuthCoordinator` appends `dpop_jkt` at `/authorize` (`keyPair(forScope:)`).
- Native Login binding (`keyPair(forScope:)`).

Every other site that needs the key for an **already-bound** credential — refresh and resource-call
decoration (`DPoPRequestDecorator.decorate`) and the dev-info thumbprint display
(`SalesforceSDKManager`) — uses the **load-only** lookup `DPoPKeyStore.existingKeyPair(forScope:)`,
which **never generates** a key. This is a correctness requirement: if a bound credential's key were
re-minted on a miss, the SDK would sign the refresh with a key the server cannot accept, and because
the new key is persisted, every retry and restart would reuse it — the refresh token is then
permanently dead until re-login (the token endpoint rejects the replacement proof as
`invalid_dpop_proof` / `dpop thumbprint invalid for token`).

`existingKeyPair(forScope:)` returns one of four results so callers can react safely to a miss:

| Result | Meaning | Caller action |
|---|---|---|
| `found` | Key present (cache or Keychain). | Build the proof as normal. |
| `absent` | Keychain read succeeded with `errSecItemNotFound` — the bound key is confirmed gone. | Fail fast → re-auth (`boundKeyMissing`). |
| `invalid` | Keychain returned a key record that cannot be used as the expected DPoP key. | Fail fast → re-auth (`boundKeyInvalid`). |
| `unavailable` | Keychain read failed for any other reason (e.g. device locked, `errSecInteractionNotAllowed`). **Not** proof of absence. | Do **not** send a mis-signed request or re-auth. Complete as transient `boundKeyUnavailable`; do not retry the in-flight request. A later caller-initiated refresh can retry after Keychain access is restored. |

On the refresh path, `SFSDKOAuth2` classifies the decoration result (`DPoPRequestDecorator`'s
`classifyDecorationError:` / `DPoPDecorationFailure`) and aborts the refresh before it is sent for
either terminal result. `boundKeyMissing` and `boundKeyInvalid` complete with an `invalid_grant`-class error
(`kSFOAuthErrorDomain` / `kSFOAuthErrorInvalidGrant`), which `SFSDKAuthErrorManager` treats as
invalid credentials and routes to re-auth. `boundKeyUnavailable` completes with the transient
`kSFOAuthErrorRefreshFailed`, preserving the current session; the SDK does not retry that refresh
immediately, but a later caller-initiated refresh can retry after Keychain access is restored. A
non-key decoration error (e.g. signing or proof encoding failure) also aborts the request, retaining
the bound key and credentials. Token-endpoint callers receive `kSFOAuthErrorRefreshFailed` with
the original error under `NSUnderlyingErrorKey`; JWT and REST callers receive the original error.
Neither the initial request nor a nonce retry is sent without its required proof. Generic proof
failures do not trigger automatic re-authentication or logout. Viewing the dev-info screen shows
"Unavailable" for a missing/indeterminate key and never mints one as a display side effect.

The load-only change prevents new replacement keys, but an SDK version with the earlier mint-on-miss
behavior may already have persisted one. iOS has a bounded compatibility recovery for the observed
token-endpoint response from that state. It is **not** a general `invalid_dpop_proof` policy, a
server-defined subcode, or proof that the current local key differs from the key originally bound to
the refresh token.

`SFSDKOAuth2` preserves the raw OAuth error and adds an internal recovery marker only when every
condition below is true:

1. The request is a refresh that successfully attached a proof using the persisted bound key.
2. Its initial response is an HTTP 400 JSON object with `error` exactly `use_dpop_nonce` and a
   nonempty `DPoP-Nonce` header.
3. The single retry successfully attaches a proof containing that exact challenged nonce.
4. The retry response is HTTP 400 with `error` exactly `invalid_dpop_proof` and an
   `error_description` equal to `dpop thumbprint invalid for token`, after trimming outer
   whitespace and comparing case-insensitively.

Only a marked error follows the existing invalid-credentials/token-expired re-auth paths in
`SFSDKAuthErrorManager` and `SFRestAPI`. A generic `invalid_dpop_proof`, the observed description
without this verified retry provenance, a non-400 response, a missing nonce header, malformed
OAuth data, and code-exchange flows remain ordinary errors and preserve the session. When a verified
retry returns `invalid_dpop_proof` with a different description, the SDK emits a fixed warning that
does not include response text, proof data, nonce values, or tokens; it does not mark the error for
credential recovery.

For support diagnostics, `/authorize` and each successfully decorated refresh emit
`DPoP binding at ...: scope=<credential identifier> jkt=<public thumbprint>`. The refresh log is
emitted only after the request contains a DPoP proof and uses the load-only key lookup; it never
creates a key and never includes a proof, access token, refresh token, private-key material, or
server-controlled error text.

---

## 5. DPoP Nonce Lifecycle

`DPoPURL.htu()` strips query and fragment. Its temporary compatibility rewrite also removes
`vforcesite` from the end of the first path segment immediately after the leading slash,
case-insensitively, with a nonempty prefix before the suffix:
`/sitevforcesite/services/oauth2/token` → `/site/services/oauth2/token`. A later segment or
`/site/vforcesite/...` does not match. This affects proof `htu` and the nonce cache URL key,
not the network destination; it applies to native, refresh and resource paths. Remove the
rewrite when the server validation issue is resolved.

`DPoPNonceCache` is a process-lifetime, thread-safe cache keyed by canonicalized `htu` and
credential scope. Reads are non-destructive. A scope-wide fallback lets a resource request reuse
the most recently observed token-endpoint nonce when no exact URL entry exists.

Salesforce normally seeds and rotates the nonce at the token endpoint. `SFSDKOAuth2` harvests the
response header before interpreting a token response and retries one nonce challenge with a newly
built proof. Native Login harvests both authorize/token attempts with its own stricter
challenge rule (§1.1); the shared helper is unchanged.

`SFRestAPI` also defensively handles a resource-server HTTP 400 `use_dpop_nonce` response, but
only when the failed attempt actually carried both `Authorization: DPoP ...` and a `DPoP` proof:

1. Confirm that the response belongs to the request's current data task and used DPoP.
2. Under the REST state lock, confirm that this request has not already used its one resource
   nonce retry, mark the retry used, and clear the current task to reserve its successor.
3. Release the state lock, then harvest `DPoP-Nonce` for the response URL and credential scope.
4. Rebuild a suspended task, publish it only if the request is still active, and start it after
   releasing the state lock.

This REST branch deliberately checks `statusCode == 400` and searches the response body directly
for `use_dpop_nonce`. It does not call `DPoPRequestDecorator.isNonceChallenge`, whose broader token
endpoint detection also recognizes a 401 carrying `DPoP-Nonce`.

Resource-server 401 responses do not take this inline nonce path. They enter normal access-token
refresh, where the token endpoint can provide a fresh nonce before the resource request is replayed.
Requests authenticated as `Bearer <uiSid>` also bypass inline DPoP nonce handling.

Account deletion clears both the credential-scoped DPoP keypair and cached nonces. Credential
migration clears the old credential's DPoP state after the new credential state is established.
Both paths evict the corresponding entry from `DPoPKeyStore`'s in-process key-pair cache before
removing the persisted Keychain entry, so no later lookup for that scope can return a stale handle
to a now-deleted key.

---

## 6. REST Refresh and Replay

An authenticated `SFRestAPI` instance maintains:

- `activeRequests`, containing requests that have not reached a terminal outcome;
- `refreshCycleActive`, coalescing expired-token responses within that API instance; and
- `SFRestRequest.sessionDataTask`, identifying the request's current network attempt.

When an attempt receives an authentication failure accepted by the retry policy:

1. The completion verifies that its data task is still current.
2. Under `@synchronized(self)`, it atomically rechecks task ownership and elects one refresh cycle
   for the API instance; the lock protects only these state changes.
3. After releasing the lock, the API asks the shared `SFSDKTokenRefreshCoordinator` to refresh the
   credential.
4. Other failed requests remain in `activeRequests`; they do not start another refresh cycle.
5. On refresh success, `resendActiveRequestsRequiringAuthentication` snapshots the active set. It
   skips any newly admitted request whose initial task has not been published yet. For every
   published attempt, it clears `sessionDataTask` under the lock to reserve one replacement, then
   ends the completed refresh cycle before releasing that same lock.
6. After releasing the lock, it cancels each old task and creates, publishes, and starts the
   replacement with automatic auth retry disabled. It calls `enqueueRequest:` directly so cleanup
   cannot be undone by re-admitting a request through `send:`. A request admitted after the replay
   snapshot can start a new refresh rather than coalescing onto the already-completed cycle.
7. On refresh failure, the active set is atomically drained and each request receives one failure.

The local `refreshCycleActive` flag groups requests for one `SFRestAPI`. The shared refresh
coordinator is the cross-component, per-credential protection that prevents a second token POST.

### 6.1 Identity request attempts (diagnostics)

The identity request made at the end of login is not a REST request. `SFIdentityCoordinator` sends
a `GET` to the token response `id` URL and, on 401/403, refreshes the credentials through the shared
refresh coordinator and replays the request, without a cap. The coordinator counts the requests and
refreshes per retrieval and logs, at info level and without tokens or personal data:

- each rejection: `Identity request returned HTTP <401|403> errorCode=<e.g. Wrong_Org, Bad_OAuth_Token>`
- one summary when the retrieval finishes, on success or failure:
  `IDENTITY_ATTEMPTS attempts=N refreshes=M status=<final HTTP status, error or refresh_failed> elapsedMs=T dpop=<true|false> community=<true|false> pool=<true|false> host=<login host>`

`attempts=1` means the first access token was accepted. `pool` is true for login-pool hosts
(`login.*`, `test.*`, welcome discovery). Grep for `IDENTITY_ATTEMPTS` to measure how many replays
a login needs.

---

## 7. Request-Attempt Ownership

Refresh coalescing alone does not make REST replay safe. An old task can finish while refresh is
installing its replacement. `SFRestAPI` therefore treats `request.sessionDataTask` as an ownership
token for one network attempt.

All compound ownership transitions use the same `@synchronized(self)` domain, but the lock covers
only request state:

```text
terminal completion:
  lock
    require callbackTask == request.sessionDataTask
    request.sessionDataTask = nil
    remove request from activeRequests
    copy the attempt's callback block
  unlock
  invoke application or delegate code

DPoP retry reservation:
  lock
    require callbackTask == request.sessionDataTask
    request.sessionDataTask = nil
    mark the one-time nonce retry used
  unlock
  harvest the nonce and build the successor

authentication replay reservation after refresh:
  lock
    snapshot active requests with published tasks
    clear each request.sessionDataTask
  unlock
  cancel old tasks and build each successor
```

There is an inexpensive current-task check before response parsing, followed by another check in
the terminal claim. The second check is essential: parsing runs outside the lock, so refresh could
replace the task between parsing and delivery.

`enqueueRequest:` uses a suspended-task publication protocol:

1. Prepare the URL request, select the network, evaluate the public user-agent generator, and
   create an `NSURLSessionDataTask` outside the REST state lock. The new task is suspended.
2. Acquire the state lock and publish the task to `request.sessionDataTask` only if the request is
   still in `activeRequests`.
3. Release the lock and resume the published task. If the request was retired, cancel the
   suspended task without publishing or starting it.

The suspended state, rather than a long critical section, prevents an exceptionally fast
completion from observing the request before task ownership is published. Cleanup can win before
publication, after publication, or between publication and resume; in every ordering it removes
membership, clears ownership, and prevents a second terminal callback.

Admission to `activeRequests` intentionally happens before initial request preparation, so a newly
submitted request can appear in a refresh replay snapshot while `sessionDataTask` is still nil.
Replay skips that entry: only the original sender may publish the first task, while replay may only
replace an existing task. A nil task can also mean that replay has reserved a replacement and is
constructing it outside the lock; another replay likewise skips that entry. This prevents two
paths from independently creating successors for the same request.

`SFNetwork.sendRequest` preserves its public create-and-resume behavior. `SFRestAPI` uses private
create-suspended and resume operations so task construction does not execute while holding its
state lock. In particular, `SalesforceSDKManager` initialization, the application-overridable
user-agent block, URL-session setup, logging, task cancellation, and task resume all remain outside
the lock. This avoids lock inversion with main-thread login, logout, and screen-lock work.

Application blocks and delegate methods always run after the state lock is released. The terminal
claim removes the completed request before client code runs. This also permits a callback to reuse
the same `SFRestRequest`: the new send re-adds the request and cannot be removed later by cleanup
belonging to the old attempt.

---

## 8. Shared-Instance Acquisition and Lock Ordering

`SFRestAPI` instances are scoped per user and community. The class factory methods
`+sharedInstanceWithUser:`, `+sharedGlobalInstance`, and `+removeSharedInstanceWithUser:`
guard the shared-instance registry (`sfRestApiList`) with a **class-level** monitor,
`@synchronized([SFRestAPI class])`. This monitor is distinct from the per-instance
`@synchronized(self)` request-state lock in sections 6–7.

When a factory method is called without an explicit user, it resolves the current user
from `SFUserAccountManager`. The `currentUser` getter acquires the account manager's
`_accountsLock` when no user is cached — precisely the state a logout window creates,
because `setCurrentUserInternal:nil` nils the cached user. Independently,
`setCurrentUserInternal:` fires the `currentUser` KVO synchronously **while holding
`_accountsLock`**; an application observer of `currentUser` may re-enter `SFRestAPI`
(for example `+sharedInstance` or `RestClient.shared`) from that callback and take the
class monitor.

Those two facts form an ABBA lock-ordering hazard across a logout/login window:

```text
Thread B (background, request right after login)   Thread M (main, setCurrentUserInternal:)
  holds  @synchronized([SFRestAPI class])            holds  _accountsLock
  wants  _accountsLock  <──────────────────────────► fires currentUser KVO
                                                        -> app observer re-enters SFRestAPI
                                                        wants @synchronized([SFRestAPI class])
```

To remove the hazard, the factory methods resolve `currentUser` **before** acquiring
the class monitor. The class monitor therefore never nests `_accountsLock`, so the
cycle cannot close regardless of what an application `currentUser` observer does. The
monitor still serializes registry mutation; only the current-user read is hoisted out
of it. The closing hop is application-supplied — the SDK registers no `currentUser`
observer that re-enters `SFRestAPI`, and `notifyUserChange` posts its notification
outside `_accountsLock` — which is why only apps with such an observer could
reproduce the deadlock.

This ordering is exercised by
`SFRestAPIDataTaskRaceTests.test_givenLogoutWindow_whenCurrentUserKVOObserverReentersClassMonitor_thenSharedInstanceDoesNotDeadlock`,
which parks a thread at the class-monitor/`currentUser` seam and drives a `currentUser`
KVO observer that re-enters the class monitor while `_accountsLock` is held.

---

## 9. Cleanup and Failure Semantics

Normal success, network error, timeout, and terminal HTTP failure all use the terminal ownership
claim and can deliver at most one callback.

Logout cleanup and refresh-failure flushing follow an invalidate/drain/cancel/notify sequence:

1. Under the state lock, clear each current task, copy its failure block, drain `activeRequests`,
   and clear `refreshCycleActive`.
2. Release the lock.
3. Cancel the invalidated tasks.
4. Invoke the copied failure blocks.

Cancellation can enqueue a URL-session completion, but that completion sees that its task no longer
owns the request and is ignored. Calling client code outside the lock permits safe re-entry into
`SFRestAPI`.

On token-refresh failure, `SFRestAPI` preserves the established policy:

- `invalid_grant` triggers logout with `SFLogoutReasonTokenExpired`;
- `appAttestationFailed` triggers logout with `SFLogoutReasonAppAttestationFailed`; and
- `appAttestationFailedRetry` is reported without automatic logout.

---

## 10. End-to-End Scenarios

### 10.1 Successful authenticated request

```text
send request
  -> build Authorization and optional DPoP proof
  -> install current data task
  -> receive 2xx
  -> atomically claim terminal success
  -> invoke success callback outside the lock
```

### 10.2 UI-session path under a DPoP credential

```text
prepare request with tokenType=DPoP and nonempty uiSid
  -> resolve the URL path
  -> shouldUseUiSidBearer(forPath:) returns true
  -> set Authorization: Bearer <uiSid>
  -> remove any stale DPoP proof
  -> send as a Bearer attempt
  -> do not enter DPoP nonce retry for its response
```

Preparing the request again reevaluates the policy. This lets replay use current credential state
and prevents a previous attempt's authentication headers from deciding the next attempt.

### 10.3 Concurrent expired-token responses with RTR

```text
REST request A -> auth failure ----+     one token refresh POST
REST request B -> auth failure ----+---> SFSDKTokenRefreshCoordinator
identity request -> 401 -----------+     keyed by credentials.identifier
                                             |
                                             v
                                    rotated credentials published once
                                             |
                      +----------------------+----------------------+
                      v                      v                      v
                 replay A               replay B            retry identity
```

Each `SFRestAPI` still performs its own active-request replay, but every component observes the
same coordinated refresh result.

### 10.4 Resource-server nonce challenge

```text
task 1 -> HTTP 400 use_dpop_nonce + DPoP-Nonce
  -> verify task 1 is current
  -> reserve task 2 under the ownership lock by clearing task 1
  -> release the lock, harvest the nonce, and create task 2 suspended
  -> publish task 2 under the lock, then resume it after unlocking
  -> task 2 carries a fresh proof
  -> task 2 completes terminally
  -> any later task-1 completion is stale and ignored
```

If authentication replay installs a successor after task 1 recognizes the nonce challenge but
before it claims retry ownership, task 1 fails its ownership recheck and does not reserve another
successor. Conversely, if the DPoP retry reservation wins the lock first, authentication replay
sees a nil task and skips the replacement while it is being built. The two retry mechanisms
therefore preserve one current-task chain rather than creating independent successors.

### 10.5 Completion racing authentication replay

```text
old task passes the early stale check
old task parses outside the lock
refresh attempts to install a successor

Whichever acquires the ownership lock first wins:
  - terminal claim removes the request, so refresh cannot replay it; or
  - replay publishes the successor, so the old task fails its terminal recheck.
```

The request receives one terminal result in either ordering.

### 10.6 New request racing the replay snapshot

```text
new send adds request B to activeRequests
request B pauses before publishing its first task
refresh replay snapshots request B and sees sessionDataTask == nil
replay skips request B
the original send publishes B's first task
B's sole task claims and delivers its terminal callback
```

This is the admission-side counterpart to the completion race. Replay owns replacement of a
published attempt; it never creates the initial attempt on behalf of an in-progress sender.

### 10.7 Logout during an active refresh cycle

A logout can arrive after `startAuthenticationRefreshForRequest:response:` has begun a refresh but
before the coordinator resolves it. Cleanup does not wait for the refresh; it drains the queue
immediately, and the eventual refresh result finds nothing to act on.

```text
401 elects the refresh cycle (refreshCycleActive = YES)
  -> refresh POST is in flight at the coordinator

logout -> cleanup:
  under the lock: clear each current task, copy its failure block,
                  drain activeRequests, clear refreshCycleActive
  outside the lock: cancel the invalidated tasks, invoke the copied failure blocks

refresh resolves later:
  success -> resendActiveRequestsRequiringAuthentication snapshots an empty
             activeRequests -> nothing to resend (no-op)
  error   -> flushPendingRequestQueue snapshots an empty activeRequests ->
             no failure blocks to invoke; logout mapping still runs but the
             account is already being torn down (no-op on the request set)
```

Each pending request receives exactly one terminal callback — delivered by cleanup, not by the
refresh outcome. Because cleanup clears `refreshCycleActive` and empties `activeRequests` under the
lock, the later success and error branches operate on an empty snapshot and cannot deliver a second
callback. Cleanup calls client code only after releasing the lock, and the refresh callbacks take
the same lock to read the (now empty) queue, so neither path can deadlock against the other.

---

## 11. Concurrency Invariants

1. At most one active coordinator entry exists per credential identifier; concurrent callers
   coalesce onto that entry.
2. A refresh network call never runs while the coordinator serial queue is synchronously held.
3. At most one data-task attempt can deliver a terminal result for an `SFRestRequest`.
4. Terminal completion and successor reservation use the same request-state lock.
5. A successor task is created suspended outside the lock, published under the lock, and resumed
   only after publication and lock release.
6. DPoP and authentication retries remain nonterminal; clearing the old task under the lock
   reserves exactly one successor.
7. Application and delegate callbacks execute outside the request-state lock.
8. Network selection, user-agent generation, token refresh, nonce harvesting, logging, task
   construction, cancellation, and resume execute outside the request-state lock.
9. Cleanup invalidates request ownership before cancellation or client notification.
10. A replayed REST request cannot automatically start a second auth refresh cycle.
11. Refresh replay skips an active request with no published task; that state belongs either to
    its original sender or to the path already constructing a reserved successor.
12. Cleanup during an active refresh cycle drains `activeRequests` and clears `refreshCycleActive`
    under the lock; a later refresh success or error branch then operates on an empty snapshot and
    delivers no additional callback.
13. The `SFRestAPI` class monitor is never held while `SFUserAccountManager`'s `_accountsLock` is
    acquired: the shared-instance factory methods resolve the current user before entering
    `@synchronized([SFRestAPI class])`, so no class-monitor → `_accountsLock` ordering exists to
    deadlock against a `currentUser` KVO observer that re-enters `SFRestAPI`.
14. Request-path authentication is evaluated for each prepared attempt and only for an explicit
    DPoP token with a nonempty UI session. UI-session Bearer attempts never retain a DPoP proof or
    enter DPoP nonce retry.
15. Concurrent terminal DPoP recoveries may each schedule `logoutUser:reason:`, but only the first
    successful `LoggedIn -> LoggingOut` transition performs account teardown; later attempts are
    no-ops. The lifecycle therefore emits one effective logout for the user.

The focused regression coverage lives in `SFRestAPIDataTaskRaceTests` and
`SFRestAPIReplayRequestTests`, with coordinator behavior covered by
`SFSDKTokenRefreshCoordinatorTests` and token-endpoint nonce handling covered by the
`SFSDKOAuth2` test suites.
