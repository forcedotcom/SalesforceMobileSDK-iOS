# Authentication engineering documentation

This directory contains implementation guides for authentication behavior in the iOS Mobile
SDK.

## Documents

<!--
TEMPORARY REVIEW WALKTHROUGH: Link the guide for registering an App Attest key
with Salesforce
The linked guide documents registerAppAttestKeyWithSalesforce, fresh Apple
assertion generation and what retry means for each method. It explains that
local controlled tests do not qualify real Apple or Salesforce services.
END TEMPORARY REVIEW WALKTHROUGH
-->

| Document | Purpose |
|---|---|
| [`token-lifecycle.md`](token-lifecycle.md) | Web/native code exchange, native ownership and fallback, the debug Native Login mode, token refresh, DPoP/UI-session request-path authentication, nonce handling, Refresh Token Rotation, and REST replay concurrency. |
| [`app-attestation-recovery.md`](app-attestation-recovery.md) | Registering Apple App Attest keys with Salesforce, generating Salesforce attestation parameters, failure actions, SDK account checks and retry limits. |
