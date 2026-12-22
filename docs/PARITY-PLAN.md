# Parity plan

How the iOS app reaches the LibreChat web app, in stages. The gap list is [PARITY.md](PARITY.md), pinned to LibreChat dev [65c6a93](https://github.com/LibreChat-AI/LibreChat/commit/65c6a93003520c090219a60f318c3d3ff9def0c9) on December 14, 2026. Each stage is a few pull requests under about 1,500 changed lines, stacked when one needs another. A stage ends with a refresh of PARITY.md, so the status there stays the record of what shipped.

## Rules for every pull request

- Match the web behaviour and the server contract on LibreChat dev. Build only against merged dev code, never against open upstream pull requests.
- Use the app's own SwiftUI components and patterns: protocol DTOs and mappers in `LibreChatProtocol`, domain models in `LibreChatDomain`, a repository extension, then a feature model and view.
- Add a few behavioural tests: a contract test for each new request and response shape, and a model test when the view model has real logic. UI tests run on the macOS runners through the existing workflows.
- Check live only against an `lc` dev server or a runner, with disposable accounts and data.
- Make no LibreChat server changes. A feature that needs a route dev lacks stops for an owner decision.

## Stage 1: accounts

| PR | Scope | Server contract |
| --- | --- | --- |
| 1.1 | Required two-factor enrollment during sign-in: QR and secret, confirmation, backup code acknowledgement, finalize and cancel. | `/auth/2fa/setup`, `/auth/2fa/setup/{confirm,acknowledge,finalize,cancel}` |
| 1.2 | Balance in settings and the composer error state, and the server banner. | `/balance`, `/banner`, `balance` in `/config` |
| 1.3 | Personal API keys: list, create with one-time reveal, delete, and agent access grants, gated by the remote agents permission. | `/api-keys[/:id]`, `/api-keys/agents`, `/api-keys/:id/agents/:agentId[/mcp-consent]` |
| 1.4 | Display name and email change: rename, change request and confirmation. | `/user/name`, `/user/email/{change,verify}` |
| 1.5 | Passkeys: list, rename and delete natively. | `/auth/passkey[/:id]` |

Passkey registration and sign-in are an owner decision. A native WebAuthn ceremony on iOS only works when the app's Associated Domains entitlement names the server and the server publishes an `apple-app-site-association` file for the app, which a client for arbitrary self-hosted servers cannot do. Two options remain: run the ceremonies in the existing web sign-in sheet, where Safari handles WebAuthn for the server's own origin, or support native passkeys only for named domains. The owner chose the sign-in sheet: registration ships there, and passkey sign-in waits on a server mobile-auth route.

Tool credentials (`/user/plugins`) belong with the agent tools editor in stage 3.

## Stage 2: chat

| PR | Scope | Server contract |
| --- | --- | --- |
| 2.1 | Reasoning and token configuration in the parameter controls. | `/endpoints/{reasoning-capabilities,token-config}` |
| 2.2 | Unread markers, bulk select (archive, delete, move) and the combined pinned order. | `/convos/{seen,unread}`, `/user/settings/pinned-order` |
| 2.3 | Chat import from a file. | `/convos/import` |
| 2.4 | Server queued turns replacing the local follow-up queue where the server supports it, and steering delivery. | `/agents/chat/{queued-turns,steer/*}` |
| 2.5 | Manual compaction and fixed dispatch. | `/agents/chat/{compact,fixed/dispatch}` |
| 2.6 | Playground state. | `/messages/playground/:conversationId` |
| 2.7 | Subagent threads, background tasks and handoff targets. | `/convos/:id/{subagents,background-tasks}`, `/messages/:id/:messageId/subagent-calls`, `/agents/handoff-targets` |
| 2.8 | File catalog, trash and restore, and per-chat file exclusions. | `/files/{catalog,trash}`, `/convos/:id/files/exclusion` |

2.4 and 2.5 touch the generation path, so they stack. SharePoint picking needs a Microsoft Graph sign-in and stays out unless the owner asks for it.

## Stage 3: workspace

| PR | Scope | Server contract |
| --- | --- | --- |
| 3.1 | Skill authoring, import and file editing. | `/skills[/:id]`, `/skills/import`, `/skills/:id/files[/*path]` |
| 3.2 | Marketplace pages, categories and tool favorites. | `/agents`, `/agents/categories`, `/categories`, `/user/settings/favorites[/tools]` |
| 3.3 | MCP management: server builder, OAuth sign-in and cancel, reinitialize, credentials and resources. | `/mcp/servers[/:name]`, `/mcp/:name/{oauth/initiate,reinitialize,auth-values}`, `/mcp/oauth/{status,cancel,bind}`, `/mcp/resources/*` |
| 3.4 | Project instructions, files and context. | `/projects/:id`, `/projects/:id/files[/available]` |
| 3.5 | Agent tools and actions editor, with tool credentials. | `/agents/{tools,actions}`, `/agents/actions/:id`, `/user/plugins` |
| 3.6 | Sharing and grants for agents, prompts, skills and projects. | `/permissions/:type/:id[/effective]`, people search |

MCP Apps render server-provided HTML in a sandbox. Whether iOS hosts them in a web view is an owner decision taken when 3.3 lands.

## Stage 4: automations and integrations

Settings supports creating, editing, running and deleting schedules, including fixed destinations and library files. Where enabled, users can select workspace roots, manage background access, follow a live fixed run, stop it or respond to an interruption. Discord and Slack installation and channel bindings remain open (`/channels/*`, `/agents/:id/channels`).

## Stage 5: insights, traces, code environments and administration

| PR | Scope | Server contract |
| --- | --- | --- |
| 5.1 | Insights dashboards. | `/insights[/access]`, `/insights/conversations` |
| 5.2 | Conversation traces. | `/traces/:id/{availability,records}` |
| 5.3 | Code environments in Settings: pairing, status, permissions and removal. | `/code-environments/*` |
| 5.4 | Pull requests from conversations. | `/pull-requests/*`, `/convos/:id/pull-request` |
| 5.5 | Administration: role permissions first, then the rest of the admin console. | `/roles/:name/*`, `/admin/*` |
| 5.6 | Composer code workspace (attach, move, detach) and the approval-mode picker, ported from the web's `packages/chat/src/core/code`. Ordered after 5.5 by owner decision; parity is not complete without it. | `/code-environments/conversations/:id/decision`, `/convos/:id/code-approval-mode` |

5.5 covers what the web client exposes to admins (role permissions); the separate admin panel app's `/admin/*` routes are out of scope by owner decision. Web telemetry (`/rum`) and the service-facing v1 API are not client features and stay out.

### Agent events

Settings lists paged event outcomes, linked chats and subscriptions when the server enables events and grants `AGENT_EVENTS.USE`. Event connections checks setup grants independently. Managers can add, rotate and remove webhook sources and suspend, resume or disconnect accounts. Token connections follow deployment policy and delete grants. GitHub App and Linear installation still return to the web callback. Response owners can use a review link or ID in Settings independently of the feed. Subscription creation, prompt edits, enablement, deletion and failed deliveries are native. Connection sharing and advanced subscription rules remain on the web.
