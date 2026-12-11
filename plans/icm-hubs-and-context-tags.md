# ICM Context Architecture: Hubs & Context Tags

## Summary

Migrate Chatterbox from **stacked upfront system prompts + 1:1 Place-to-repo coupling** to a pragmatic **ICM (Interpretable Context Methodology)** architecture built on two additive primitives:

1. **Hubs (Vertical & Tag-Backed):** A new top-level operational surface alongside Studios encapsulating related work across diverse properties—e.g. **PlayCase** (vertical brand Hub spanning `playcase.gg`, physical product/marketing, and `PlayCase Arcade`), **USA Archery** (vertical Hub with nested initiative folders), and **iPhone Apps** (horizontal tag-backed Hub spanning all `#ios-app` projects).
2. **Context Tags (Horizontal Craft Bindings):** A curated set of functional tags (`#ios-app`, `#wordpress`, `#oxygen`, `#meta-ads`, `#email`) backed by plain Markdown shelves on disk, scoped tools, and scoped secrets—replacing bloated global instructions with pull-based progressive disclosure.

**Verdict from codebase audit:** **Migrate incrementally inside Chatterbox—do not start a fresh app.** Chatterbox already has ~60–70% of the underlying machinery (ordered `ToolScopes` inheritance, per-place `SecretVault` scoping, centralized `Prompts.fullInstructions`, file-backed `AGENTS.md` / Studio `design.md` / Desk Agent memory folders, `ConversationRecord.tags`, `ProjectStudioLinks`, and multi-dir mounting for Claude and Gemini), plus `Chatterbox Dev` (`Flavor.swift`) to test storage and protocol changes safely.

---

## Decisions (Locked 2026-12-11)

1. **Folder location:** `~/Chatterbox/Hubs/` and `~/Chatterbox/Tags/` (Dev: `~/Chatterbox Dev/Hubs/` and `~/Chatterbox Dev/Tags/` via `Flavor.swift`), consistent with `~/Chatterbox/Studios/`.
2. **Hubs alongside Studios:** Keep **Hubs** as a separate top-level surface alongside **Studios**. Studios remain lightweight single-folder creative workspaces that can act as spokes inside a Hub (e.g., `PlayCase Product` Studio as a spoke in the `PlayCase` Hub). Hubs also support nested folders (such as initiative subfolders under `work/` for Hubs like USA Archery).
3. **Hub-root thread write policy (v1 — Option A, Scoped Writes):** Hub-root threads write inside their own Hub folder (`<hub>/work/`, `<hub>/brand/`, `CONTEXT.md`) and read linked spoke descriptors/catalogs. Code edits in linked repos happen through spoke-scoped threads (or `sidequest` / `work` threads targeted at that spoke) rather than granting direct multi-repo writes from a Hub-root brainstorm.

---

## Problem & Audit Evidence

### 1. Context Stuffing in the Global Prompt
Today, every session—even a quick thought experiment in `Vibes/sandbox`—receives:
- The full monolithic `Prompts.agentInstructions` block (`Core/Chatterbox/Engine/Prompts.swift:181-212`) covering every CLI tool (`snippet`, `sidequest`, `tell`, `agent-browser`, `desk`, `pc-errand`, `work`, `issue`).
- The full global `AGENTS.md` (`Prompts.userInstructions`, `Prompts.swift:23-29`), which previously held domain-specific runbooks like the SKD Studio WordPress pulling procedure and Oxygen CSS cache gotchas.
- All saved secrets in `<app_note>` when `SecretEntry.projects` and `SecretEntry.studios` are left empty (`isEverywhere == true`, `Core/Chatterbox/Engine/Secrets.swift:22-30`).

### 2. Forced Fragmentation of Multi-Property Brands (PlayCase Example)
PlayCase is currently split across three separate Places/Studios (`playcase.gg`, `PlayCase Product`, `PlayCase Arcade`) because Chatterbox couples one Place to one folder and one prompt:
- Merging them via stacked prompts would dump WordPress/Oxygen, Meta Ads, and Xcode/TestFlight instructions into every PlayCase chat.
- Keeping them split causes brand voice and product specs to drift, fragments chat search, and gives cross-channel Desk initiatives (e.g., launching a new Arcade game on the website and in ads) no single home.

### 3. What Is Already Built & Reusable
| Capability | Current Location | Readiness |
|---|---|---|
| Multi-level tool & skill inheritance + SHA-256 restart fingerprinting | `Core/Chatterbox/Engine/ToolScopes.swift:75-146` | Ready — add `.hub(UUID)` and `.tag(String)` to `ToolScope` |
| Scoped secrets + live diffing (`sentSecretsKey`) | `Core/Chatterbox/Engine/Secrets.swift:22-30, 196-204` | Ready — add optional `hubs: [UUID]` and `tags: [String]` |
| Single prompt funnel + cross-provider `AGENTS.md`/`CLAUDE.md`/`GEMINI.md` | `Core/Chatterbox/Engine/Prompts.swift:23-70` | Ready — localize L0 trim & Hub/Tag pointers here |
| File-backed Studio guide (`design.md`) & Desk Agent memory folders | `Core/ChatterboxRuntime/Studio.swift:36-62`, `Prompts.swift:74-87` | Proven ICM-like pattern on disk |
| Decoupled Studio identity vs. working folder | `Core/Chatterbox/Engine/Models.swift:264-270, 334` | `boundFolder` already supports `studioWorkingFolder` |
| Conversation tags + index + mobile sync | `Models.swift:281`, `AppModel.swift:244`, `CompanionAPI.swift:251` | Already persisted and synced |
| Multi-scope Desk Agents | `Core/Shared/CompanionAPI.swift:641-689` | `DeskAgent.scopes` already models multi-place ownership |
| Multi-directory mounting (Claude & Gemini) | `ChatSession+Claude.swift:199-201`, `ClaudeCode.swift:115`, `ChatSession+Gemini.swift:141-144` | Already wired via `--add-dir` / `addDirs` |

### 4. The 4 Real Coupling Points to Address
1. **`ProjectStudioLinks` is Mac-local `UserDefaults`, not daemon state** (`Core/Chatterbox/Engine/Studios.swift:302-337`, key `macProjectStudioLinks`). Neither `chatterboxd`, `Prompts`, `Secrets`, `DeskStore`, nor iOS can see those links.
2. **4-way Navigation Enum Across Mac & iOS** (`AppModel.MainView` at `AppModel.swift:73-82` and `Companion.ChatGroup.Kind` at `CompanionAPI.swift:204-215`). **Backward-compat gotcha:** `ChatGroup.Kind.init(from:)` throws on unknown strings, so Hubs must be served via dedicated `/v1/hubs` (or optional fields on `ChatList`) rather than mutating `ChatGroup.Kind` before iOS updates.
3. **Tags only live on `ConversationRecord`** — `Studio` (`Core/ChatterboxRuntime/Studio.swift:6-19`) has no `tags: [String]?`, and there is no Context Tag registry binding a tag to an on-disk shelf or secret scope.
4. **Codex passes a single `cwd`** (`Core/Chatterbox/Engine/ChatSession+Codex.swift:306-343`) without extra readable/writable roots in `config`.

---

## Target Architecture (Pragmatic ICM Hybrid)

### Core Principles (from `RinDig/icm-architect`, adapted for a chat app)
1. **Push behavioral invariants; pull domain knowledge.**
   - **Stay pushed in L0 (~500–800 tokens):** Personality, inline media/path rules, `draft` / `actions` / `a2ui` output syntax, question tool rules, and secrets safety. Agents cannot know to pull a formatting invariant before deciding how to format.
   - **Move to pull-based shelves (L1–L3):** Rarely used CLI manuals (`snippet`, `pc-errand`, `desk`, `agent-browser`, `work`, `issue`), domain runbooks (SKD Studio, Oxygen CSS cache, App Store Connect uploads), brand guides, and project details.
2. **Folder structure is agent architecture (Factory vs. Product).**
   - **Factory** (stable `CONTEXT.md`, `brand/`, `tags/<slug>/`, playbooks, contracts) is cleanly separated from **Product** (`work/<initiative>/` nested folders, outputs, screenshots, audits, Desk task artifacts).
   - **The Walk Test:** Any cold-start agent (fresh session, `sidequest`, `pc-errand`, or provider switch across Claude / Codex / Gemini) should be able to open a Hub or `work/<initiative>/` folder with zero chat transcript and immediately orient itself from disk.
3. **Two orthogonal primitives eliminate taxonomy fights:**
   - **Vertical Hub** = *who/what it's for* (brand, venture, client) — owns `brand/` Factory + cross-channel `work/` Product (with nested folders) + explicitly linked spokes.
   - **Context Tag** = *how it's built/operated* (craft/toolchain) — owns a playbook Shelf + scoped tools/secrets, and can optionally be promoted to a **Tag-Backed Hub** (dynamic spokes + fleet `work/` shelf).
4. **Catalog + Shelf everywhere; Sequences only for repeatable workflows.**
   - Ad-hoc chats stay lightweight. Multi-step recurring workflows (WP site pulls, game launches, TestFlight sweeps) can use numbered ICM Sequences (`01_`, `02_`, `03_`) whose exit checks map to validation scripts or Chatterbox A2UI approval cards.

### Context Layers (L0–L4) & On-Disk Layout

New folder identities go in `Core/Shared/Flavor.swift` (so `Chatterbox Dev` stays isolated under `~/Chatterbox Dev/` and `Application Support/Chatterbox Dev/`):

```text
~/Library/Application Support/Chatterbox/
├── AGENTS.md                       # L0: Slim global user invariants + Context Shelves pointer index
├── Hubs.json                       # Daemon-owned Hub registry (vertical + tag-backed)
├── ContextTags.json                # Daemon-owned Context Tag registry
├── Capabilities/                   # L3 Built-in App Shelf (read on demand via L0 index)
│   ├── desk.md
│   ├── agent-browser.md
│   ├── sidequest-and-tell.md
│   ├── pc-errand.md
│   ├── snippet.md
│   └── work-threads.md
└── ... (existing Conversations/, Studios.json, Secrets.json, ToolScopes.json, desk.json)

~/Chatterbox/                       # (Dev: ~/Chatterbox Dev/)
├── Studios/                        # Existing Studio folders (untouched; can act as Hub spokes)
├── Tags/                           # L3 Horizontal Craft Shelves (also backs Tag-Backed Hubs)
│   ├── ios-app/
│   │   ├── CONTEXT.md              #   App Store Connect upload flow, TestFlight rules
│   │   └── work/                   #   L4 Fleet outputs (e.g. iOS SDK deprecation audit)
│   ├── wordpress/
│   │   └── CONTEXT.md              #   SKD Studio CLI, server map (camp/pc/rc3), pull steps
│   ├── oxygen/
│   │   └── CONTEXT.md              #   Oxygen CSS cache regen gotchas, signed shortcodes rule
│   └── meta-ads/
│       └── CONTEXT.md              #   Ad account conventions & approval gates
└── Hubs/                           # L1 Vertical Hubs (linked spokes stay in their real repos!)
    └── PlayCase/
        ├── CONTEXT.md              #   Thin L1 router: brand summary + map to 3 spokes
        ├── brand/                  #   L3 Shared Reference Shelf (all spokes read this)
        │   ├── voice.md
        │   ├── hardware.md
        │   └── visual-identity.md
        ├── domains/                #   L2 Spoke descriptors pointing to real repos/Studios
        │   ├── web.md              #     playcase.gg → ~/Vibes/playcase.gg + ~/.skdstudio/sites/playcase-dev
        │   ├── marketing.md        #     PlayCase Product Studio (physical product & ads)
        │   └── arcade.md           #     PlayCase Arcade → ~/Vibes/playcase-arcade
        ├── workflows/              #   Optional ICM Sequences (e.g. game-launch/)
        └── work/                   #   L4 Shared Product Shelf (nested cross-channel initiatives)
```

### Pilot Mapping: PlayCase + iPhone Apps

```mermaid
flowchart LR
  subgraph Vertical["Vertical Hub: PlayCase"]
    PC_CTX["PlayCase/CONTEXT.md + brand/ + work/"]
  end

  subgraph Spokes["Existing Properties (repos stay in place)"]
    W["playcase.gg\n#wordpress #oxygen"]
    M["PlayCase Product (Marketing)\n#marketing #meta-ads #email"]
    A["PlayCase Arcade\n#ios-app"]
    O["Other iOS Apps\n#ios-app"]
  end

  subgraph Horizontal["Tag-Backed Hub: iPhone Apps (#ios-app)"]
    IOS_CTX["Tags/ios-app/CONTEXT.md + work/\n(App Store Connect API key + TestFlight playbook)"]
  end

  PC_CTX --> W
  PC_CTX --> M
  PC_CTX --> A
  IOS_CTX -. "dynamic by #ios-app" .-> A
  IOS_CTX -. "dynamic by #ios-app" .-> O
```

---

## Data Model & Storage Changes

All new fields are optional with backward-compatible `Codable` decoding so existing `Conversations/*.json`, `Studios.json`, `Secrets.json`, `ToolScopes.json`, and `desk.json` load untouched.

### 1. `ContextTag` (`Core/ChatterboxRuntime/ContextTag.swift`, persisted in `ContextTags.json`)
```swift
struct ContextTag: Codable, Identifiable, Equatable, Hashable {
    var id: String                  // Normalized slug, e.g. "ios-app", "wordpress", "oxygen"
    var name: String                // Display label, e.g. "iOS App"
    var folder: String              // ~/Chatterbox/Tags/<slug>
    var summary: String? = nil      // 1-line routing blurb shown in L0/L1 catalog
    var isHubSurface: Bool = false  // When true, appears under top-level Hubs (e.g. "iPhone Apps")
    var hubTitle: String? = nil     // Optional display title when shown as a Hub ("iPhone Apps")
    var sortOrder: Int? = nil
    var archivedAt: Date? = nil
}
```
*Hygiene rule:* Only curated tags registered in `ContextTags.json` carry ICM folders, tools, or secrets. Ad-hoc string tags on `ConversationRecord.tags` remain plain UI filter pills and never pollute agent context.

### 2. `Hub` (`Core/ChatterboxRuntime/Hub.swift`, persisted in `Hubs.json`)
```swift
struct HubSpoke: Codable, Identifiable, Equatable, Hashable {
    enum Kind: String, Codable { case project, studio }
    var id: String { "\(kind.rawValue):\(target)" }
    var kind: Kind
    /// Normalized project folder path (for .project) or Studio UUID string (for .studio).
    var target: String
    var role: String? = nil         // e.g. "Website", "Marketing", "iOS App"
    var domainFile: String? = nil   // Optional L2 doc path inside <hub>/domains/
}

struct Hub: Codable, Identifiable, Equatable, Hashable {
    enum Kind: String, Codable { case vertical, tagBacked }
    var id = UUID()
    var name: String                // e.g. "PlayCase" or "iPhone Apps"
    var kind: Kind                  // .vertical uses explicit spokes; .tagBacked queries `tagSlug`
    var folder: String              // ~/Chatterbox/Hubs/<Name> (or ~/Chatterbox/Tags/<slug>)
    var spokes: [HubSpoke] = []     // Used when kind == .vertical
    var tagSlug: String? = nil      // Used when kind == .tagBacked (e.g. "ios-app")
    var summary: String? = nil
    var sortOrder: Int? = nil
    var archivedAt: Date? = nil
}
```

### 3. Minimal Additions to Existing Models
- **`Studio`** (`Core/ChatterboxRuntime/Studio.swift`): add `var tags: [String]? = nil`.
- **`ConversationRecord`** (`Core/Chatterbox/Engine/Models.swift`): add `var hubID: UUID? = nil`, `var sentHubKey: String? = nil`, `var sentTagsKey: String? = nil`. Update `ConversationRecord.Place` and `navigationMetadata()` accordingly.
- **`SecretEntry`** (`Core/Chatterbox/Engine/Secrets.swift`): add `var hubs: [UUID] = []` and `var tags: [String] = []` (default `[]` in `init(from:)`), and update `SecretVault.inScope(of:)` to match the session's active Hub and resolved Context Tags.
- **`ToolScope`** (`Core/Chatterbox/Engine/ToolScopes.swift`): add `.hub(UUID)` and `.tag(String)`. Resolution order in `ToolScopes.scopes(for:)`:
  `chatterbox → context tags (sorted) → hub → agent parents → studio/project/chats → agent → chat`.
- **`DeskPlace` / `DeskAgentScope`** (`Core/Shared/CompanionAPI.swift`): add `"hub"` as a supported `kind` alongside `"studio"`, `"project"`, and `"loose"`.

---

## Context Assembly, Multi-Dir Mounting & Safety Boundaries

### 1. Thin L0 + Progressive L1/L3 Injection (`Core/Chatterbox/Engine/Prompts.swift`)
- **L0 (`agentInstructions`):** Keep behavioral/rendering invariants pushed (~600–800 tokens), and replace the long `snippet`, `sidequest`, `tell`, `agent-browser`, `desk`, `pc-errand`, and `work` paragraphs with a compact **Capability Catalog** (1 line + file path inside `Capabilities/` per tool) so agents read full CLI manuals on demand. Keep `instructionsVersion` migration cleanly bumpable.
- **L1 (`hubNote(_:)`):** When a session belongs to a Hub (either at the Hub root or inside a linked spoke), inject a compact routing header pointing to `<hub>/CONTEXT.md`, `<hub>/brand/`, `<hub>/work/`, and its linked spokes—not the full body of every reference doc.
- **L3 (`contextTagsNote(_:)`):** For each active Context Tag resolved from the session's project/Studio/Hub, inject a 1-line catalog entry (`#wordpress` → `~/Chatterbox/Tags/wordpress/CONTEXT.md — SKD Studio pulls & servers`).
- **Mid-session updates:** Reuse the existing `sent*` diffing pattern (`takeHubContextUpdate()`, `takeTagsContextUpdate()`) in `ChatSession+Claude.swift`, `ChatSession+Codex.swift`, and `ChatSession+Gemini.swift`.

### 2. Multi-Directory Mounting & Write-Boundary Safety (Option A)
Consolidating PlayCase must **not** erase the accidental safety boundary that separate Studios gave you:
- **Spoke-scoped thread** (e.g., `PlayCase → PlayCase Arcade`):
  - `cwd` = spoke repo (`~/Vibes/playcase-arcade`).
  - Extra mounted directories = Hub `brand/` + Hub `work/` + active Context Tag folders (e.g., `~/Chatterbox/Tags/ios-app/`).
  - Agent can read brand docs and write deliverables to `PlayCase/work/<initiative>/` without having write access to `playcase.gg`.
- **Hub-root thread** (e.g., `PlayCase` cross-channel strategy/launch):
  - `cwd` = `~/Chatterbox/Hubs/PlayCase/` (write access to `work/` and `CONTEXT.md`/`brand/` when asked; read-only awareness of spoke catalogs in `domains/`).
  - **v1 safety rule (Option A):** Editing live spoke codebases happens either by opening/delegating a spoke-scoped thread (or `sidequest` / `work start` targeted at that spoke) rather than silently giving every Hub brainstorm write access to every linked repo.
- **Provider wiring:**
  - **Claude:** append Hub/Tag dirs to `extraDirectories` (`--add-dir`) in `ChatSession+Claude.swift:199-201`.
  - **Gemini:** append Hub/Tag dirs to `addDirs` in `ChatSession+Gemini.swift:141-144`.
  - **Codex:** pass extra roots via `config` (`sandbox_workspace_write.writable_roots`) in `ChatSession+Codex.swift:306-343`.

---

## Daemon, Wire Protocol & UI Surfaces

### Daemon & Companion API
- **`ConversationRuntime.swift`:** Own `hubs: [Hub]` (`Hubs.json`) and `contextTags: [ContextTag]` (`ContextTags.json`) beside `studios: [Studio]`, with a one-time import helper for existing `ProjectStudioLinks` (`macProjectStudioLinks`).
- **`RuntimeServer.swift`:** Add UI-only RPCs (`getHubs`, `hubs`, `getContextTags`, `contextTags`, `createHub`, `newHubChat`) matching the existing `getStudios` / `studios` pattern (`RuntimeServer.swift:89, 113, 416`).
- **`CompanionServer.swift` & `CompanionAPI.swift`:** Expose `GET /v1/hubs`, `POST /v1/hubs/<id>/chats`, and `GET /v1/context-tags`. Keep `Companion.ChatGroup.Kind` untouched initially so older iOS builds never fail to decode `/v1/chats`.

### Mac UI (`Core/Chatterbox/Views/`)
Add **Hubs** as a top-level section alongside existing Projects / Studios / Chats / Agents (reusing `StudioOverview.swift`'s split left-rail + inspector/card layout):
- **Left column:** Vertical Hubs (`PlayCase`, `USA Archery`, …) and Tag-Backed Hubs (`iPhone Apps`, …).
- **Hub overview pane:**
  1. **Factory header:** Quick open/edit buttons for `CONTEXT.md`, `brand/` shelf, scoped Tools, and scoped Secrets.
  2. **Spokes strip:** Cards for linked projects & Studios (`playcase.gg`, `PlayCase Product`, `PlayCase Arcade` — with Context Tag pills and 1-click "New Thread in Spoke").
  3. **Active Work & Threads:** Cross-channel Hub threads + linked Desk tasks + nested `work/` product folders.
- **Existing Projects & Studios remain untouched** until Shelby chooses to tag or link them into a Hub.

### iOS UI (`Core/ChatterboxMobile/`)
- Consumes `/v1/hubs` and `/v1/context-tags` additively in `MobileStore.swift`, exposing a Hubs list/detail view showing spokes, Hub threads, and linked Desk cards without disrupting existing tabs.

---

## Phased Migration & Verification Plan

All risky storage/protocol phases ship to **`Chatterbox Dev`** (`scripts/install-dev.sh`) first, following `AGENTS.md`.

### Phase 0 — Zero-Code Disk Prototype (1–2 days of real use)
- Create `~/Chatterbox/Hubs/PlayCase/` (`CONTEXT.md`, `brand/`, `domains/`, `work/`) and `~/Chatterbox/Tags/{wordpress,oxygen,ios-app}/CONTEXT.md`.
- Move SKD Studio / Oxygen runbooks out of global `AGENTS.md` into those tag files, leaving a short Context Shelves pointer index in `AGENTS.md` (with backup in `ConfigBackups/`).
- Run 3–5 real PlayCase / WordPress tasks (one Arcade, one `playcase.gg`, one cross-channel) and verify the **ICM Walk Test** on Claude, Codex, and Gemini.
- *Exit check:* Confirm token savings and confirm agents reliably pull L2/L3 files without missing critical gotchas (like Oxygen CSS cache regen).

### Phase 1 — Thin L0 Capability Shelf + Context Tags (Dev → Real)
- Add `Flavor.swift` paths (`capabilitiesDirectory`, `tagsDirectory`, `hubsDirectory`) and update `scripts/test-flavor.sh`.
- Add `ContextTag` (`ContextTags.json`), `Studio.tags`, `ToolScope.tag`, `SecretEntry.tags`, and L0 capability shelf extraction in `Prompts.swift`.
- Add Settings UI to manage Context Tags and assign tags to Projects, Studios, and Secrets.
- Migrate existing global secrets (`$RUNCLOUD`, `$META_ADS_TOKEN`, `$REVIEWSTUDIO`, etc.) onto Context Tags / Studios.
- *Exit check:* `scripts/tests-for.sh --run --fail-fast`, `scripts/test-flavor.sh`, backward-compat `Codable` decode tests, and verified prompt token reduction in a fresh sandbox chat.

### Phase 2 — Daemon-Owned Hubs + Multi-Dir Mounting (Dev → Real)
- Add `Hub` / `HubSpoke` (`Hubs.json`) in `ConversationRuntime`, RPCs in `RuntimeServer`, and one-time migration of `ProjectStudioLinks`.
- Wire Hub L1 catalog injection + `extraDirectories` / `addDirs` / Codex extra roots across Claude, Gemini, and Codex.
- Pilot with **`PlayCase`** (vertical Hub linking `playcase.gg`, `PlayCase Product` Studio, `PlayCase Arcade`) and **`iPhone Apps`** (tag-backed Hub on `#ios-app`).
- *Exit check:* Cold-start Walk Test across all 3 providers inside PlayCase; verify Option A write-boundary isolation (Hub-root vs. spoke-scoped threads).

### Phase 3 — Top-Level `Hubs` Surface (Mac + iOS) & Desk Integration
- Build Mac `HubsView` (modeled on `StudioOverview.swift`), wire `AppModel` navigation, and add `"hub"` scope support to `DeskStore` / `bin/desk` (`desk track --hub PlayCase`).
- Add `/v1/hubs` + `/v1/context-tags` to `CompanionServer` and additive Hubs UI in `ChatterboxMobile`.
- *Exit check:* Focused Mac + mobile UI tests (`scripts/tests-for.sh`), confirm older iOS build still decodes `/v1/chats` cleanly, install to `Chatterbox Dev` (Mac + Duo) for review before shipping to real.

### Phase 4 (Optional, Later) — ICM Sequences & Checks on the Desk
- Add lightweight recognition of numbered `workflows/<name>/01_*/` stage folders inside Hubs so Desk cards and Hub Overview can show stage progress and wire human exit checks directly to A2UI approval cards.
