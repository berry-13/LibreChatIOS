# Native features plan

Proposed companion to the [parity plan](PARITY-PLAN.md), checked against [LibreChat dev 43f9a38](https://github.com/LibreChat-AI/LibreChat/tree/43f9a38b7bb1c5d6c4ebec3cc13ec5826ba2fc5d) on December 15, 2026. [PARITY.md](PARITY.md) tracks shipped behaviour. All new routes and settings below are proposals. Wait for owner approval and merged upstream contracts before building dependent app features.

| Order | Feature | Size | What has to ship outside iOS |
| --- | --- | --- | --- |
| 1 | Push notifications | L | Owner-operated relay and opt-in LibreChat PRs |
| 2 | Share to LibreChat | S | Nothing |
| 3 | Finish uploads and recover replies | M | Nothing |
| 4 | Universal links | S | Static file on each supported host, no API change |
| 5 | Native Sign in with Apple | M | Opt-in LibreChat auth PRs, no relay |

S is one focused PR, M is a few related PRs, L spans services. Start with push because it covers replies that finish while iOS suspends the app. Ship 2 and 3 independently while upstream reviews 1. The App ID capabilities are enabled. Verify each target's signed entitlements and provisioning on a device.

## 1. Push notifications

### One gateway for the distributed app

Use [Mattermost's hosted proxy](https://docs.mattermost.com/configure/environment-configuration-settings) model with [Rocket.Chat's per-workspace limits](https://docs.rocket.chat/docs/push). Element's Matrix homeservers use a [push gateway](https://spec.matrix.org/latest/push-gateway-api/) such as [Sygnal](https://github.com/matrix-org/sygnal). Borrow its opaque event lookup approach. A single iOS bundle needs only registration, revocation and delivery, so skip the Matrix protocol.

The app owner runs one HTTPS service with a small persistent database and a worker. Only that service holds the APNs signing key in a secret store. Fix the topic to `com.berry13.librechat.app` and separate sandbox from production. Self-hosters need outbound HTTPS only.

### Registration and trust

1. **Operator.** Start with manual enrollment. The owner approves a server origin and issues a random server ID and rotatable bearer secret. Store only its digest at the relay. Require TLS and scope every request to that server. Revoke a compromised server independently.
2. **App.** After permission, [register with APNs](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns) at launch. For each enabled profile, get a short-lived registration ID from authenticated `POST /api/push/challenge`, bound to tenant, user and installation. The app contacts the owner's fixed relay directly for a single-use challenge.
3. **Relay.** Verify [App Attest](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server) at first enrollment, including Apple chain, challenge, app identity and environment. Verify subsequent assertions with the saved public key and increasing counter. Bind the proof to challenge, server ID, selected origin, registration ID, installation, environment and token digest. Issue a short-lived single-use receipt. Unsupported devices keep in-app alerts only.
4. **Server.** Authenticated `PUT /api/push/devices/:installationId` receives the APNs token, environment, receipt, registration ID and event preferences. Check ownership and redeem the receipt with the relay over authenticated HTTPS. The relay checks all bindings, encrypts the token and returns a random subscription handle. Persist the handle only on LibreChat. Redact request bodies.
5. **Lifecycle.** Upsert on token rotation, renew expiring subscriptions and keep separate handles per account. Authenticated `DELETE /api/push/devices/:installationId` revokes on opt-out or logout. Revoke on account deletion too. Retry offline cleanup, expire abandoned handles and retire invalid APNs tokens. Ignore taps for removed profiles.

### Relay data and privacy

Keep server enrollment, attestation keys and counters, subscription mappings, short-lived challenges, deduplication IDs and quota counters at the relay. Discard delivered jobs and expire retries. Keep conversation IDs, user identities, text and credentials for LibreChat sessions out of it. Disclose that the owner can still observe delivery timing and device associations.

### Upstream PRs and delivery

- **1a. Registration.** Add a disabled-by-default `push` section to `librechat.yaml` with server ID, event switches and long-run threshold. Read the secret from `PUSH_RELAY_SECRET`. Advertise enabled categories in `/api/config` only when configured. Add the routes above and a `PushDevice` model unique by tenant, user and installation with preferences and expiry.
- **1b. Delivery.** Add a `PushEvent` outbox with recipient, source ID, kind, target, expiry and per-device delivery state. Deduplicate by recipient, kind and source occurrence. Enqueue after persistence, independently of SSE listeners. Recheck access and preferences before sending. Bound retries with backoff so relay outages never block chat.
- **1c. Producers.** Start with replies and approvals, then add schedule outcomes and directed sharing. The web [reply alerts](https://github.com/LibreChat-AI/LibreChat/blob/43f9a38b7bb1c5d6c4ebec3cc13ec5826ba2fc5d/client/src/hooks/Conversations/useReplyAlerts.ts) use browser notifications and cannot wake an iPhone.

| Event | Trigger and recipient | Interruption |
| --- | --- | --- |
| Long reply | After successful chat finalization, notify the owner once if still unread after a run of at least 60 seconds by default. Exclude stopped, temporary and scheduled runs. | Active |
| Approval | When `ApprovalLifecycle` exposes a persisted `requires_action`, notify the authorized reviewer once per pending action. Expire by its deadline and suppress resolved requests. | Time Sensitive only while urgent and opted in |
| Automation | After a schedule run settles with success or error, notify its owner once per run. Skip interrupted runs. | Active |
| Share or mention | Notify a named recipient after a direct grant or persisted human mention with read access. Defer absent recipient events. Public link creation and composer agent selections have no human addressee. | Active |

### Delivery limits and taps

Accept only an owned handle, opaque event ID, allowed kind and bounded expiry at relay `POST /v1/events`. Enforce per-server and per-device quotas, stricter approval limits, replay deduplication and a kill switch. App Attest establishes app integrity. It cannot certify a server's claim of urgency. Use fixed generic alerts and let iOS honor [Time Sensitive settings](https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel/timesensitive).

On tap, resolve the handle locally and fetch authenticated `GET /api/push/events/:id` from that profile. Check recipient, current access and freshness again. Open the conversation, run or review screen. Never approve from the lock screen. Suppress foreground duplicates. Test two servers on one phone, token rotation, revoked access, an expired approval and a relay outage before rollout.

## 2. Share to LibreChat

Add a Share Extension target for Safari URLs, plain text and Photos images. Sign both targets into the same [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups). Copy temporary item-provider files before completing the extension request. Bound count and bytes, validate types and atomically publish a protected draft manifest after all copies succeed.

On next foreground, let the user choose a profile and conversation, preview the draft and explicitly send through the existing composer. Keep credentials out of the group. Clean up after import, cancellation or expiry. Test interrupted multi-image imports and switching accounts. The main risks are extension memory limits and disclosing content to the wrong server.

## 3. Background finishing

**Replies.** On iOS 17 and later, use [brief background time](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time) to persist the profile, account, conversation, stream ID, creation time and protocol version. End promptly on completion or expiration. Disconnecting SSE must leave the server job running. No iOS task guarantees a continuous socket.

Reuse the repository's recovery path on foreground. Check `GET /api/agents/chat/active` and generation status, reconnect via `GET /api/agents/chat/stream/:streamId?resume=true` with the original generation parameters, or reload saved messages if finished. Reserve `POST /api/agents/chat/resume` for interactive actions. Never resubmit a prompt after an uncertain disconnect.

**Uploads.** Reuse staged multipart files with a profile-scoped [background URLSession](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background). Persist task-to-draft mappings, restore delegates on relaunch and finish system callbacks after recording results. Keep files until completion. Cancel on logout. Reconcile ambiguous failures before offering manual retry.

A force quit cancels transfers, and locked files or expired authorization can prevent completion.

System-scheduled refresh and processing are opportunistic. On iOS 26+, consider [continued processing](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados) only for user-started local work with visible progress and cancellation. Test suspension, system relaunch, force quit and a reply that finishes during disconnection.

## 4. Universal links

Start with named, consenting hosts. Add `applinks:<host>` to the signed [Associated Domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) entitlement. A server entered at runtime cannot add itself. Other hosts keep opening in the browser.

Each operator serves `https://<host>/.well-known/apple-app-site-association` as JSON over HTTPS without redirects. In `applinks.details`, set `appIDs` to the signed application identifier (App ID prefix plus `.com.berry13.librechat.app`) and restrict `components` to `/c/*` and `/share/*`, including the deployment prefix where applicable. Leave OAuth, admin and all other routes on the web.

Validate the exact origin, base path and one ID segment. Open an authorized conversation or shared snapshot only in the matching profile. Offer the browser if no profile matches. Test a real install after Apple's association cache refreshes, including a revoked share and another host with the same conversation ID.

## 5. Native Sign in with Apple

Keep the [web strategy](https://github.com/LibreChat-AI/LibreChat/blob/43f9a38b7bb1c5d6c4ebec3cc13ec5826ba2fc5d/api/strategies/appleStrategy.js) on its Services ID (`APPLE_CLIENT_ID`) and existing `/oauth/apple/callback`. Its profile decoder runs inside Passport. Decoding alone cannot authenticate a token supplied by an app.

1. **Upstream configuration and challenge.** Add opt-in `APPLE_IOS_CLIENT_ID=com.berry13.librechat.app` and expose `appleNative` in `/api/config` only when social login and this audience are enabled. Rate-limit `POST /api/auth/apple/challenge` and return a random nonce and transaction ID. Store a short-lived, single-use record scoped to the pre-auth tenant and public server origin.
2. **iOS.** Show the native Apple button only on supporting servers. Set the AuthenticationServices nonce to the SHA-256 digest of the challenge nonce and canonical selected server origin together. Send the transaction ID, identity token and optional first-login display name to `POST /api/auth/apple/exchange` on that same server. Keep the web sheet available.
3. **Upstream exchange.** Apply login limits and tenant resolution. [Verify Apple's signature](https://developer.apple.com/documentation/signinwithapple/verifying-a-user) with cached Apple public keys, refreshing on key rotation. Require RS256, issuer `https://appleid.apple.com`, exact native audience, valid expiry and issuance time, nonempty subject and matching nonce digest. Consume the transaction atomically before issuing any session. Reject replay and web tokens here.
4. **Account checks.** Feed verified subject, email and verification status into [authenticateSocialUser](https://github.com/LibreChat-AI/LibreChat/blob/43f9a38b7bb1c5d6c4ebec3cc13ec5826ba2fc5d/packages/api/src/auth/social.ts) for Apple. Preserve registration, domain, account binding, balance and ban checks.
5. **Session response.** Follow existing login challenges for required enrollment or 2FA. Only after success use `setAuthTokens` with the Apple auth method and return the normal login JSON (token and user) plus refresh cookie. Reuse profile-scoped session storage and refresh.

This exchanges an identity token for a LibreChat session. No self-hoster receives the app owner's Apple key. Independently owned Services IDs may yield different subjects. Check [Apple grouping](https://developer.apple.com/help/account/capabilities/group-apps-for-sign-in-with-apple) before promising continuity. Reject conflicting identities and retain web login.

Test repeat login without a name, private relay email, wrong audience, reused challenge, disabled registration and unchanged browser login.
