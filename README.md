# Chatterbox

A native macOS and iOS/iPadOS workspace for working with **Claude**, **Codex**, **Gemini**, and **Amazon Bedrock** agents—built around the ideas that make OpenAI's Codex ([github.com/openai/codex](https://github.com/openai/codex), Apache-2.0) feel conversational, with a persistent background service (`chatterboxd`) and companion phone/Duo app.

Pick a backend per chat or switch models mid-thread (the incoming agent receives a handoff of what it missed). Every provider gets its own customizable accent color, model/effort presets, and live usage tracking.

## Quick start

```bash
git submodule update --init --recursive
xcodegen generate
```

Build and install the Mac app:

```bash
./scripts/install.sh
./scripts/restart-service.sh
```

Or build from Xcode (`Chatterbox.xcodeproj`) or the command line:

```bash
source scripts/lib/build-lock.sh
xcodebuild -project Chatterbox.xcodeproj -scheme Chatterbox -derivedDataPath build/DerivedData build
```

Install the iOS companion directly onto a paired device:

```bash
./scripts/install-phone.sh "<Device Name>"
```

To try risky service or protocol changes side-by-side without touching the real app, data, ports, or pairings, use **Chatterbox Dev** (`./scripts/install-dev.sh` on Mac, `./scripts/install-phone.sh --dev "<Device Name>"` on iOS).

### Backends

- **Claude** — Runs your installed **Claude Code** (`claude` CLI) in `stream-json` mode using your Claude subscription (no API key), inheriting `~/.claude` settings, `CLAUDE.md`, skills, MCP servers, and hooks.
- **Codex** — Runs a shared `codex app-server` over JSON-RPC on stdio using your `~/.codex` config, MCP servers, hooks, and ChatGPT sign-in.
- **Gemini** — Runs Google's **Antigravity CLI** (`agy`) with your Google sign-in, session resume, effort levels, question cards, MCP servers/skills, and 5-hour/weekly usage limits.
- **Amazon Bedrock** — Supports native Claude on Bedrock plus on-demand Bedrock models (Amazon Nova, Llama, DeepSeek, Qwen, Kimi, Mistral, etc.) via Chatterbox's local Bedrock bridge using your AWS CLI login.

## Highlights

### Conversational transcripts & controls
- **Commentary vs. final reply:** Progress notes stay visible while a turn runs and fold into completed step groups once the reply finishes.
- **Steering & prompt delay:** Keep typing while an agent works (queued messages persist across restarts and run automatically at the next step), or enable optional **Delay sending prompts** (with selectable countdown animations) to combine follow-ups, recall to edit, or send immediately.
- **Interactive replies:**
  - **Approval & question cards:** Live permission prompts and multi-question cards on both Mac and phone.
  - **Action buttons (` ```actions `):** One-tap follow-up pills under replies, including reusable `Open Agent Browser | chatterbox://browser` buttons that open the browser directly without sending a message.
  - **Interactive A2UI cards (` ```a2ui `):** Native forms, pickers, tabs, progress bars, and Swift Charts rendered directly in transcripts on Mac and iOS.
  - **Editable Draft cards (` ```draft `):** Edit email subjects/bodies or form text right inside the transcript (synced across devices) with one-click Copy and Open in Mail.
  - **Rich media & markup:** Multi-column image grids, GIF/video/Lottie/3D previews, `"Made this turn"` outputs, and tap/click-to-annotate markup (numbered pins + drawing) on both received and pending composer images.
- **Live plan cards, tone switching, and presets:** Track `TodoWrite` / `turn/plan/updated` checklists, switch personalities (`prompts/personalities/`), and jump between saved agent/model/effort preset pills.
- **Quick switcher (`⌘K`), Context ring & Usage:** Jump across sessions, inspect context fullness and 5-hour/7-day usage windows across Claude, Codex, and Gemini.

### Workspaces & multi-agent workflows
- **Projects, Studios, and Command Center:** Bind chats to folders/GitHub repos (with live branch, PR, and GitHub Issues panel via `gh`), organize creative workflows into reorderable **Studios** (with linked Studio Projects and shared instructions), or monitor active threads in **Command Center**.
- **Desk & Automations:** Track tasks across **To do / Working / Review / On hold / Needs you** (with scheduled Outlook/ClickUp sync, one-click Sync per card, and recurring automations).
- **Agent CLI tools (`bin/`):**
  - `sidequest` — Hand a task to another agent in a linked sidechat; its answer returns automatically and archives cleanly.
  - `work` — Spin up an isolated work thread linked to a Desk card, with one-tap status pills at the top of the front chat.
  - `tell` — Send `<session_message>` handoffs between active Chatterbox sessions.
  - `pc-errand` — Delegate tasks (with attached files) to a paired Windows PC.
  - `desk`, `issue`, `snippet` — Manage Desk cards, project issue boards, and published HTML snippets.
- **Secrets & Accounts (Keychain-backed):** Store credentials and optional TOTP secrets scoped to projects or tools, editable from both Mac and iPhone/iPad (write-only from mobile; secrets are injected into agent environments and `agent-browser` without ever printing passwords).

### Persistent Agent Browser (Mac & Remote Mobile)
- **Isolated headless Chrome (`bin/agent-browser`):** CLI and MCP server running a dedicated persistent Chrome profile (`AgentBrowser/Profile`) so third-party logins stay alive without touching personal Chrome. Supports zero-exposure secret/TOTP auto-login via `agent-browser login <site>` and saved site recipes.
- **Automatic per-session tabs:** Every Chatterbox session (Claude, Codex, and Gemini) automatically receives its own dedicated tab tracked in `AgentBrowser/session-tabs.json` so parallel chats share logins without colliding.
- **Embedded Mac Browser tab (`⌥⌘B` or globe toolbar button):** On-demand CDP screencast with tabs, URL bar, Saved Sites, Downloads shortcut, Fit-Window toggle, and Floating Chat in the corner. Zero streaming overhead when closed.
- **Remote Mobile & Duo Laptop Mode:** Proxied securely through `chatterboxd` over home Wi-Fi or Tailscale with a permanent globe button in chat headers, left tab rail (`+`, switch, close), and one-tap reply buttons that jump straight to the active chat's tab. On an open **iPhone Duo in portrait**, the browser fills the top half with a live macOS-style pointer while the bottom half becomes a native-sized multi-touch keyboard (`ABC` / `123` / `#+=`) and glass trackpad (1-finger pointer, tap/double-tap, hold-to-drag, 2-finger scroll & right-click).

### iPhone, iPad, and iPhone Duo companion
- **Adaptive layouts:** Native split-view on iPad/landscape Duo, slide-over session shelf in portrait Duo, foldable hinge awareness, quick `↑` turn-by-turn reply jump, and synchronized read/unread state with the Mac.
- **PDF review & offline library:** Streaming PDF downloads with PDFKit viewing, two-page spreads, text selection, Save to Files/Share, and offline **Saved PDFs**.
- **Push notifications:** Optional APNs delivery for approvals, questions, and finished replies (configured in Mac Settings → iPhone → Push notifications; see [design/mobile-push/delivery.md](design/mobile-push/delivery.md)).

## Background service & host

Chatterbox splits long-running work across two background helpers inside the app bundle:

- **`chatterboxd` (Background service):** LaunchAgent (`com.shelbyklein.chatterboxd`) that owns live session state, automations, Desk watchers, the paired mobile companion HTTP/SSE API, remote Agent Browser proxying, Mac pressure throttling, and the Claude MCP connector. Restart cleanly between turns with `./scripts/restart-service.sh`.
- **`ChatterboxHost` (Agent process host):** Detaches agent child processes (`claude`, `codex app-server`, `agy`) onto a private Unix socket (`~/Library/Application Support/Chatterbox/Host/`) so active replies keep running if you quit or relaunch Chatterbox and replay seamlessly from byte offsets on reconnect.

Conversations are stored in `~/Library/Application Support/Chatterbox/Conversations/` with attachments in `Attachments/` beside it. The Mac app is unsandboxed so agents can access your local tools and project folders.

## Claude connector (claude.ai)

Claude can connect to Chatterbox as a remote MCP connector (`ConnectorServer` on loopback port `47331`, published via Cloudflare tunnel `chatterbox-mcp` at `https://chatterbox-mcp.shelbyklein.com/mcp`). Add it in Claude under **Settings → Connectors → Add custom connector**; approving the prompt on the Mac pairs it like a mobile device, exposing session listing/reading/messaging, approvals, images, 24-hour file download links (`/share/…`), and model/effort controls. Test with `scripts/test-connector.sh`.

## Testing & shipping

- **Targeted tests:** `./scripts/tests-for.sh --why` and `./scripts/tests-for.sh --run --fail-fast` select the tests matching your changes (`scripts/test-map.txt`).
- **Build & simulator hygiene:** Builds share a lock (`scripts/lib/build-lock.sh`) and fixed `build/DerivedData*` folders so parallel worktrees don't overload the Mac.
- **Ship & rollback:** `./scripts/ship.sh` verifies sources, builds, installs, and restarts; `./scripts/rollback.sh` restores the previous installed app bundle from `build/previous`.

## Repository layout

- `Core/` — Pinned Git submodule ([chatterbox-core](https://github.com/shelbyklein/chatterbox-core)) holding shared Swift sources:
  - `Core/Chatterbox/` — Mac views, engine (`ChatSession`, Claude/Codex/Gemini/Bedrock bridges, `AgentBrowserClient`, `CompanionServer`, `ConnectorServer`, `HostClient`, `Prompts`), and support utilities.
  - `Core/ChatterboxMobile/` — iPhone, iPad, and iPhone Duo companion views (`ChatListView`, `ChatDetailView`, `MobileDesk`, `MobileAgentBrowserView`, `MobileRail`, `MobileStore`).
  - `Core/Shared/` — Cross-platform models, companion API, `Flavor.swift`, `Changelog.swift`, and A2UI renderer.
- `Chatterbox/`, `ChatterboxMobile/`, `ChatterboxDaemon/`, `ChatterboxHost/`, `ChatterboxWidget/` — App/service entrypoints, assets, and target configs.
- `bin/` — Bundled agent CLI utilities (`agent-browser`, `sidequest`, `work`, `tell`, `desk`, `issue`, `pc-errand`, `snippet`).
- `prompts/` — Editable personality tone files bundled into the app.
- `scripts/` & `tests/` — Build, install, rollback, hygiene, and regression suites.
- `project.yml` — XcodeGen spec generating `Chatterbox.xcodeproj`.

Edit reusable Swift sources in `Core/`, commit and push there first, then update the tested `Core` submodule gitlink in this repository.

## Graft development tools

[Graft](https://github.com/NanoNets/context-graph-engine) indexes Chatterbox's source for coding agents (project-local Node.js 20+ dev dependency, separate from the app):

```sh
npm ci
npm run graft:setup   # adds graft_development to this checkout's .codex/config.toml and .mcp.json
npm run graft:build   # structural index; no model or API key
npm run graft:check
npm run graft:map
```

## License

Apache License 2.0. See [LICENSE](LICENSE). Chatterbox builds on ideas from [OpenAI Codex](https://github.com/openai/codex), also Apache-2.0; see [NOTICE](NOTICE).
