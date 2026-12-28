<!--
TEMPORARY REVIEW WALKTHROUGH: Describe the Apple data used for Salesforce App
Attestation
The guide distinguishes Apple's key-attestation object from an Apple assertion,
Mobile SDK's JSON wrapper and Salesforce's attestation parameter. It also
describes the existing enablement setting and the exact account or
authentication-attempt credentials used by these methods.
END TEMPORARY REVIEW WALKTHROUGH
-->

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

The account-less host/client-ID API stores no credential identifier. These three
values are distinct from the Mobile SDK device identifier, Apple App Attest key
identifier and UUID for an attempt to register that key with Salesforce.

<!--
TEMPORARY REVIEW WALKTHROUGH: Separate registering the Apple key with
Salesforce from making assertions
registerAppAttestKeyWithSalesforce continues supported saved steps for
registering an App Attest key with Salesforce.
generateSalesforceAttestationParameter instead requires a key Salesforce
already accepted. Neither returns an OAuth token or requires the app to choose
a saved internal step.
END TEMPORARY REVIEW WALKTHROUGH
-->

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
account. It tracks the original call's validity and does not continue a saved
attempt to register an Apple App Attest key with Salesforce when that attempt
is associated with an account's Mobile SDK credential identifier. Optional
preparation returns `nil` when unavailable; Mobile SDK's OAuth flow then handles
Salesforce's token response.

An App Attest key accepted by Salesforce remains shared by this app on this
device. If one SDK account's saved registration attempt confirms Salesforce
acceptance but awaits local cleanup, another SDK account can use a compatible
accepted key. It cannot resume or remove the first account's saved attempt to
register that key with Salesforce.

<!--
TEMPORARY REVIEW WALKTHROUGH: Explain retry and supported app actions without
scheduling another call
The documented errors match the explicit methods: retry the same method when
safe, perform the named supported prerequisite, or stop with failed. The Swift
example illustrates these choices; its earlier type-check evidence remains
unchanged.
END TEMPORARY REVIEW WALKTHROUGH
-->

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

Cancellation retains its native error and is not an instruction to retry. Unknown
Apple or Salesforce outcomes, unusable App Attest keys, saved App Attest data
that conflicts with the intended request, and Keychain reads, writes or removals
whose results could not be verified cannot be made retryable by erasing
evidence. There is no
supported reset, rekey, reinstall or private-key export instruction in this API.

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

<!--
TEMPORARY REVIEW WALKTHROUGH: Keep App Attestation retry separate from
repeating an OAuth exchange
Safe continuation of Apple-key work does not prove that an authorization code
is unused or a refresh token still works. The guide preserves those limits and
describes DPoP nonce handling as separate from an app decision to retry.
END TEMPORARY REVIEW WALKTHROUGH
-->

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
