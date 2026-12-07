# Desk Secretaries: One Desk, Multiple Scoped Secretaries

## Summary

Keep Chatterbox's **Desk** as one unified board (segmented by the existing Studio/project filter strip), and introduce **Secretaries**—dedicated agent sessions that each own a domain or slice of the larger picture (for example, *USA Archery*, *PlayCase*, a specific client/project, or *General*).

Each Secretary:
- Has its own **persistent chat session** you can talk to directly to steer priorities, add standing rules, ask for status rollups, or trigger ad-hoc checks.
- Owns its own **automations** (scheduled checks for ClickUp, email, ReviewStudio, GitHub, App Store, etc., plus lightweight watchers where available).
- Keeps its own **isolated memory folder** and **secret/context scope**, so USA Archery rules and accounts never bleed into PlayCase or client work.
- Reads and maintains **cards on the shared Desk** within its scope: creating auto-tagged cards, updating status/notes on existing cards, deduplicating, resuming On Hold cards when blockers clear, and flagging items that genuinely need Shelby.

---

## Problem & Current Evidence

Today's Desk automation pipeline (`plans/always-on-desk.md`, `plans/general-automations.md`) was built around a single global intake source:

1. **Single hardcoded source routine:** `Core/Chatterbox/Engine/ProjectAutomations.swift` (`deskSourceRoutine(in:)`, lines 72–96) looks up **one** routine (`deskSourceKey` or `"ClickUp + Outlook morning priorities"`) and throws an error if more than one routine mentions ClickUp and Outlook. There is no way to give PlayCase, Geekify, or a client its own Desk-updating automations without fighting that single routine.
2. **One global memory & inbox:** `DeskMemory` and `DeskInbox` (`Core/Chatterbox/Engine/DeskInbox.swift`) assume one shared memory directory and one worker queue. Rules learned for USA Archery (stakeholders, proof cadence, email filters) sit in the same prompt context as everything else.
3. **Automations feel detached from the Desk:** Scheduled routines live in a separate Automations panel grouped by project or `General` (`ProjectAutomation.projectFolder` / `reportSessionID`), rather than under the Desk steward responsible for keeping that slice of the board accurate.
4. **Hard to steer conversationally:** Changing what gets tracked or how cards are phrased currently means editing raw automation instruction blocks instead of just telling the responsible agent *"stop creating cards for vendor newsletters"* or *"check ClickUp for anything due Friday."*
5. **What is already built and worth reusing:**
   - Single Desk board (`Core/Chatterbox/Engine/DeskStore.swift`) with Studio/project tagging (`proposed: Companion.DeskPlace`) and the filter strip on Mac (`DeskView.swift`) and iPhone/iPad (`MobileDesk.swift`).
   - `AutomationRunner` (`ChatterboxDaemon/AutomationRunner.swift`) firing scheduled runs as fresh sidequests that report back to a stable `reportSessionID` and auto-archive.
   - `bin/desk` CLI (`desk list --json`, `desk add`, `desk track`, `desk goal`, `desk ingest`, `desk source --resume`, `desk notify`, `desk remind`).
   - Deduplication by source reference, preparation confidence scoring, and safe outbound boundaries.

---

## Target Architecture

```mermaid
flowchart TB
  subgraph Desk["One Unified Desk (desk.json)"]
    F["Filter Strip: All · USA Archery · PlayCase · Client X · General"]
    B["Board Columns: Needs You · To Do · Working · On Hold · Review · Done"]
  end

  subgraph S1["USA Archery Secretary (Studio scope)"]
    S1Chat["Persistent Secretary Chat + Memory"]
    S1Auto["Automations: ClickUp · Archery Email · ReviewStudio"]
    S1Run["Fresh Background Run (sidequest)"]
    S1Auto --> S1Run --> S1Chat
  end

  subgraph S2["PlayCase Secretary (Studio scope)"]
    S2Chat["Persistent Secretary Chat + Memory"]
    S2Auto["Automations: App Store · Ad Metrics · GitHub"]
    S2Run["Fresh Background Run (sidequest)"]
    S2Auto --> S2Run --> S2Chat
  end

  subgraph S3["General / Client Secretary"]
    S3Chat["Persistent Secretary Chat + Memory"]
    S3Auto["Automations: Custom Checks"]
    S3Run["Fresh Background Run (sidequest)"]
    S3Auto --> S3Run --> S3Chat
  end

  S1Run -->|"scoped desk CLI\n(auto-tagged USA Archery)"| B
  S2Run -->|"scoped desk CLI\n(auto-tagged PlayCase)"| B
  S3Run -->|"scoped desk CLI\n(auto-tagged Scope)"| B
  S1Chat <-->|"conversational steering\n& ad-hoc checks"| B
  S2Chat <-->|"conversational steering\n& ad-hoc checks"| B
```

### Core Principles

1. **One Desk, many Secretaries:** Never split into multiple disconnected boards. Every card still lives on the one Desk; Secretaries organize their slice, and the existing filter strip slices the view cleanly.
2. **Lean main thread, fresh automation runs:** A Secretary's persistent session is for *your conversation with it* (rules, ad-hoc questions, digests). Its scheduled automations run as **fresh, short-lived sidequests** under that Secretary (reading the Secretary's `instructions.md` + `memory/`), update Desk cards via `desk`, and only post a concise summary back to the Secretary thread when something actually changed. Zero context bloat.
3. **Organize and prepare, never act outbound alone:** Secretaries can read cards in their scope, add new cards, update notes/status/goals, merge duplicates, and resume On Hold cards when blockers resolve. They never send external emails/messages, mutate ClickUp/GitHub, or auto-archive/delete completed work without explicit authorization.
4. **Right-sized to scope:** Secretaries are opt-in and flexible—a Studio like *USA Archery* or *PlayCase* can have one, a high-volume project/client can have its own, or a *General* Secretary can cover cross-cutting/personal items. Small projects don't need one.

---

## Data Model & Storage

### 1. `DeskSecretary` (`DeskStore` / `desk.json` or `secretaries.json` owned by the service)

```swift
struct DeskSecretary: Codable, Identifiable, Equatable, Hashable {
    enum ScopeKind: String, Codable, Hashable {
        case studio    // Owns one Studio (and all projects inside it)
        case project   // Owns one specific project folder
        case general   // Cross-cutting / ungrouped items
    }

    var id: UUID
    var name: String                     // e.g. "USA Archery Secretary", "PlayCase Secretary"
    var scopeKind: ScopeKind
    var scopeID: String?                 // Studio UUID string, project folder path, or nil for general
    var scopeLabel: String               // Display name ("USA Archery", "PlayCase", "General")
    var sessionID: UUID                  // Dedicated persistent ConversationRecord ID
    var backend: String?                 // Default agent for this secretary & its runs ("claude" / "codex")
    var model: String?
    var effort: String?
    var enabled: Bool = true
    var autoStartClearTasks: Bool = false // Optional per-secretary override (default: wait for Shelby)
    var createdAt: Date
    var lastCheckedAt: Date?
    var lastSummary: String?             // Quiet status line ("3 updates · 12m ago" or "All clear · 8m ago")
}
```

### 2. Per-Secretary Memory Folder

Each Secretary gets its own isolated memory directory under the data folder:

```text
~/Library/Application Support/Chatterbox/Desk/Secretaries/<secretary-id>/
  instructions.md    # Standing rules Shelby gave this secretary (edited via chat or UI)
  index.md           # Short summary of tracked items and active context
  reported.md        # Deduplication log of what Shelby was already notified about
  notes/             # Learned preferences, key stakeholders, source quirks
  progress/          # Per-task tracking notes (<task-id>.md)
  checkpoints.json   # Verified source coverage checkpoints (ClickUp, Mail, etc.)
```

### 3. Automations Linked to a Secretary (`Core/Chatterbox/Engine/ProjectAutomations.swift`)

Extend `ProjectAutomation` cleanly (backward-compatible with existing `Automations.json`):

- Add `var secretaryID: UUID? = nil`.
- Target validation allows three explicit scopes:
  1. **Secretary** (`secretaryID != nil`, `reportSessionID == secretary.sessionID`, `projectFolder == nil`)
  2. **Project** (`projectFolder != nil`, existing behavior preserved)
  3. **General** (`projectFolder == nil`, `secretaryID == nil`, `reportSessionID != nil`, existing behavior preserved)
- Each Secretary can have **0..N** automations—each with its own schedule (daily, weekdays, hourly/interval, or manual-only), source instructions, and optional model/effort override.
- Lightweight zero-AI watchers (like ClickUp API / Apple Mail index from `DeskWatchers.swift`) bind to a `secretaryID` instead of a single global `deskSourceRoutine`, routing their batched events into that Secretary's inbox queue and memory.

### 4. Card Provenance & Scope Binding (`DeskStore.TaskRecord` & `Companion.DeskRequest` / `DeskTask`)

Add optional lightweight provenance fields to `TaskRecord` (all optional for full backward compatibility):

```swift
var secretaryID: UUID? = nil             // Which secretary created or last updated this card
var lastUpdatedBySecretaryAt: Date? = nil
var lastSecretaryNote: String? = nil     // e.g. "ClickUp: Samantha commented on proof"
```

When a Secretary creates a card without an explicit `--place`, the service automatically sets `proposed` to the Secretary's scope (`DeskPlace`), so the card immediately appears under the matching Studio/project filter pill.

---

## Execution & Scoped `desk` CLI

### How a Secretary Run Executes

1. **Trigger:** Scheduled automation fires in `AutomationRunner`, a watcher batches new events for that `secretaryID`, or Shelby taps **Check now** / asks the Secretary in chat.
2. **Environment:** The daemon injects `CHATTERBOX_SECRETARY_ID=<uuid>` (alongside `CHATTERBOX_CHAT_ID`) into both the Secretary's persistent session and its automation sidequest runs.
3. **Scoped prompt injection:** Automation runs receive:
   - The Secretary's `instructions.md` and `memory/` (`index.md`, `reported.md`)
   - The specific automation's instructions and verified source checkpoint
   - Scoped Desk rules (`desk list --mine --json`, update existing cards first, dedupe before adding, never act outbound)
4. **Quiet reporting:**
   - If nothing changed: update `lastCheckedAt` / `lastSummary` ("No changes"), archive the sidequest, do **not** clutter the Secretary's chat or trigger a notification.
   - If cards were added/updated/resumed: post a tight 2–5 bullet summary to the Secretary's chat (linking card titles), update `lastSummary`, and only push a notification if an item is urgent or explicitly flagged via `desk notify --urgent`.

### New / Enhanced `bin/desk` Subcommands

Keep existing commands intact and add surgical card-maintenance actions for Secretaries:

- `desk list --json [--scope <studio|project|general> | --mine]` — lets a Secretary inspect only cards in its scope (plus check for cross-scope duplicates when needed).
- `desk update <TASK_ID> [--title ...] [--note ...] [--append-note ...] [--goal ...] [--place ...] [--hold [reason] | --resume]` — lets a Secretary update an existing card cleanly (status notes, due date changes, blocker notes, resuming On Hold cards) without creating duplicates.
- `desk suggest-done <TASK_ID> --reason "..."` — flags a card in Review/Needs You with a clear *"Upstream source marked complete — Mark Done?"* banner rather than silently archiving Shelby's work.
- Existing `desk add`, `desk ingest`, `desk source --resume`, `desk notify`, and `desk remind` automatically tag provenance with `$CHATTERBOX_SECRETARY_ID` and default `--place` to the Secretary's scope.

### Guardrails

- **Scope enforcement in `DeskStore`:** When `CHATTERBOX_SECRETARY_ID` is set on a non-General Secretary, `desk update` / `desk source` refuses to mutate cards belonging to a different Studio/project (preventing accidental cross-client edits).
- **One active run per Secretary at a time:** Serializes concurrent automations for the same Secretary so two checks don't race on `memory/` or create duplicate cards, while different Secretaries (e.g., USA Archery and PlayCase) can run independently.
- **No silent destructive actions:** Secretaries never delete cards, archive active user threads, or send outbound email/ClickUp mutations.

---

## Mac & iPhone/iPad UI

### 1. Desk Header & Filter Bar Integration (`DeskView.swift` & `MobileDesk.swift`)

- **All view (no filter selected):** A compact **Secretaries** pill in the Desk header showing active count and live activity (e.g., `Secretaries (2)` with a subtle spinner when one is checking). Clicking/tapping opens the Secretaries sheet/popover listing each Secretary, its scope, quiet last-checked status, **Open Chat**, **Automations**, and **Check Now**, plus **+ New Secretary**.
- **Filtered view (e.g., `USA Archery` selected in the filter strip):** Directly under or beside the filter strip, show a single-line compact strip for that scope's Secretary:
  ```text
  USA Archery Secretary · Checked 8m ago (2 updates)     [Check now]  [Automations]  [Chat]
  ```
  If the selected Studio/project doesn't have a Secretary yet, offer a quiet, low-contrast `Add a Secretary for <Name>…` button (never intrusive).

### 2. Card Provenance

- Cards created or updated by a Secretary show a subtle metadata line:
  `USA Archery Secretary · ClickUp: comment from Samantha · 12m ago`
- Cards flagged with `suggest-done` show a one-tap **Mark Done** pill right on the card.

### 3. Secretary Detail / Automations View (Mac & Mobile)

- Opening a Secretary's **Automations** view shows:
  - Scope badge (Studio / Project / General), agent/model picker, and standing instructions (`instructions.md`, editable in plain text or by chatting with the Secretary).
  - Its owned automations (toggle on/off, schedule, **Run Now**, add/edit/delete, adopt an existing General/Project automation).
  - Recent run history (last 10 runs, showing "No changes" vs "Updated 2 cards, added 1" with a link to inspect the archived run transcript if needed).
- In the **Sidebar**, Secretaries stay out of the main project/chat clutter by default (accessible from the Desk header or a collapsible `Secretaries` section / filter), while still being ordinary Chatterbox sessions you can open and chat with normally.

---

## Companion & Daemon API Surface (`Core/Shared/CompanionAPI.swift`)

- Include `secretaries: [Companion.DeskSecretary]` in `Companion.Desk` (so Mac and iPhone/iPad stay in sync automatically over existing `GET /v1/desk` and `desk.changed` events).
- Extend `POST /v1/desk` actions (and daemon `"desk"` socket op):
  - `createSecretary` (`name`, `scopeKind`, `scopeID`, `backend`, `model`, `effort`, `instructions`)
  - `updateSecretary` (`id`, editable fields + `enabled`)
  - `deleteSecretary` (`id`, keeping or archiving its session and detaching/disabling its automations safely)
  - `runSecretary` (`id`, optional `automationID` — runs one automation or all enabled automations for that Secretary)
  - `updateTask` (`taskID`, note/goal/status/hold/resume updates with scope check)
  - `suggestDone` (`taskID`, `reason`)
- Extend `Companion.Automation` / `/v1/automations` with optional `secretaryID` so Mac and phone automation editors can create, edit, and filter automations by Secretary.

---

## Migration of Existing Setup (Zero Breakage)

1. **Existing `USAA Updates` routine + ClickUp/Outlook watchers:**
   - Offer a clean one-click migration (or automatic Dev-tested migration after approval) that creates **USA Archery Secretary** (scoped to the USA Archery Studio), binds `sessionID` to the existing `USAA Updates` reporting session, attaches the existing `Automations.json` entries via `secretaryID`, and moves existing `DeskMemory` files into `Desk/Secretaries/<usa-archery-id>/`.
2. **Legacy fallback:** If no Secretaries exist yet, the existing `deskSourceRoutine` path continues to work unchanged until migrated.
3. **Other automations:** Project automations (e.g., WordPress maintenance) and General automations continue working untouched, and any of them can optionally be adopted into a Secretary later.

---

## Phased Delivery

### Phase 1 — Core Model, Scoped CLI & Execution (Daemon + Mac)
- `DeskSecretary` model + persistence in `DeskStore` (and `Companion.Desk` payload).
- Per-secretary memory folder (`Desk/Secretaries/<id>/`) and serialized run queue.
- Link `ProjectAutomation.secretaryID` in `AutomationRunner` + quiet "only report on change" summary hook.
- Scoped `bin/desk` additions (`desk update`, `desk suggest-done`, `--mine` scope filter, automatic scope tagging and provenance).
- Fixture tests covering scope isolation, deduplication, quiet no-op runs, and serialization.

### Phase 2 — Desk UI & Secretary Management (Mac + iPhone/iPad)
- **Secretaries** header pill/drawer + contextual filter-bar Secretary strip on Mac (`DeskView.swift`) and iPhone/iPad (`MobileDesk.swift`).
- Create/edit Secretary sheet (name, scope, agent/model, instructions) and per-Secretary Automations list (**Run Now**, add/edit/adopt).
- Card provenance line + one-tap **Mark Done** for `suggest-done` cards.
- UI/render verification on Mac and Duo simulator.

### Phase 3 — Watcher Binding & Existing Setup Migration
- Bind `DeskWatchers` (ClickUp API, Apple Mail index, timers) to `secretaryID` so always-on watchers feed the right Secretary instead of a single global routine.
- One-click migration of `USAA Updates` into **USA Archery Secretary** (tested in Chatterbox Dev first per `AGENTS.md`, since it touches saved Desk/Automations state).

---

## Open Decisions to Confirm Before Building

1. **Closing cards:** Should a Secretary ever auto-move a card to **Done** when ClickUp/email says it's complete, or always use **Suggest Done** (moving it to Review / showing a one-tap **Mark Done** button for you)? *(Plan defaults to **Suggest Done**.)*
2. **Starting work:** When a Secretary adds a new card from an automation, should it always land in **To do** waiting for you, or be allowed to auto-start clear `Yes` preparation tasks per Secretary? *(Plan defaults to **To do** with an opt-in per-Secretary toggle.)*
3. **Sidebar visibility:** Should Secretary chats stay tucked inside the Desk (accessible from the Desk's Secretaries bar & filter strip) so they don't crowd the main session sidebar, or also appear in their Studio's sidebar list?
4. **Automations panel:** Should the existing top-bar Automations view keep showing all automations grouped by **Secretaries · Projects · General** so you still have one master schedule overview in addition to managing them inside each Secretary?

---

## Verification & Success Criteria

1. **Multi-secretary isolation:** Two Secretaries (*USA Archery* and *PlayCase*) run independently against fixture sources; each auto-tags its own cards, writes only to its own memory folder, and cannot mutate the other's cards via `bin/desk`.
2. **Card updates without duplicates:** Re-running a Secretary automation when an upstream item gets a new comment updates the existing card's note/provenance (and resumes it if On Hold) without creating a duplicate card.
3. **Quiet no-op runs:** A scheduled automation run that finds zero changes updates `lastCheckedAt` / `lastSummary`, archives its run thread, and adds zero messages or unread badges to the Secretary chat.
4. **Conversational steering:** Telling a Secretary in its chat to update a rule persists to its `instructions.md` and affects the next automation run.
5. **Cross-device parity:** Creating/editing a Secretary, running a check, and viewing card provenance work identically on Mac and iPhone/iPad via `/v1/desk`, verified with unit/daemon tests and Mac + Duo simulator UI checks.
6. **Safe rollout:** Phase 1 & 3 (touching `desk.json` / `Automations.json` schemas and companion protocol) go to **Chatterbox Dev** first for verification before shipping to the real app.
