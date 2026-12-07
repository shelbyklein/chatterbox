# Desk Assistants: One Desk, Multiple Scoped Assistants

## Summary

Keep Chatterbox's **Desk** as one unified board (segmented by the existing Studio/project filter strip), and introduce **Assistants**—dedicated agent sessions that each own a domain or slice of the larger picture (for example, *USA Archery Assistant*, *PlayCase Assistant*, a specific client/project, or *General Assistant*).

Each Assistant:
- Has its own **persistent chat session** you can talk to directly to steer priorities, add standing rules, ask for status rollups, or trigger ad-hoc checks.
- Owns its own **automations** (scheduled checks for ClickUp, email, ReviewStudio, GitHub, App Store, etc., plus lightweight watchers where available).
- Keeps its own **isolated memory folder** and **secret/context scope**, so USA Archery rules and accounts never bleed into PlayCase or client work.
- Reads and maintains **cards on the shared Desk** within its scope: creating auto-tagged cards (always landing in **To do** waiting for Shelby), updating status/notes on existing cards, deduplicating, resuming On Hold cards when blockers clear, and suggesting completion when upstream sources finish.

---

## Problem & Current Evidence

Today's Desk automation pipeline (`plans/always-on-desk.md`, `plans/general-automations.md`) was built around a single global intake source:

1. **Single hardcoded source routine:** `Core/Chatterbox/Engine/ProjectAutomations.swift` (`deskSourceRoutine(in:)`) looks up **one** routine (`deskSourceKey` or `"ClickUp + Outlook morning priorities"`) and throws an error if more than one routine mentions ClickUp and Outlook. There is no way to give PlayCase, Geekify, or a client its own Desk-updating automations without fighting that single routine.
2. **One global memory & inbox:** `DeskMemory` and `DeskInbox` (`Core/Chatterbox/Engine/DeskInbox.swift`) assume one shared memory directory and one worker queue. Rules learned for USA Archery (stakeholders, proof cadence, email filters) sit in the same prompt context as everything else.
3. **Automations feel detached from the Desk:** Scheduled routines live in a separate Automations panel grouped by project or `General` (`ProjectAutomation.projectFolder` / `reportSessionID`), rather than under the Desk Assistant responsible for keeping that slice of the board accurate.
4. **Hard to steer conversationally:** Changing what gets tracked or how cards are phrased currently means editing raw automation instruction blocks instead of just telling the responsible agent *"stop creating cards for vendor newsletters"* or *"check ClickUp for anything due Friday."*
5. **What is already built and worth reusing:**
   - Single Desk board (`Core/Chatterbox/Engine/DeskStore.swift`) with Studio/project tagging (`proposed: Companion.DeskPlace`) and the filter strip on Mac (`DeskView.swift`) and iPhone/iPad (`MobileDesk.swift`).
   - `AutomationRunner` (`ChatterboxDaemon/AutomationRunner.swift`) firing scheduled runs as sidequests that report back to a stable `reportSessionID`.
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

  subgraph A1["USA Archery Assistant (Studio scope)"]
    A1Chat["Persistent Assistant Chat + Memory"]
    A1Auto["Automations: ClickUp · Archery Email · ReviewStudio"]
    A1Run["Background Run (sidequest)"]
    A1Auto --> A1Run --> A1Chat
  end

  subgraph A2["PlayCase Assistant (Studio scope)"]
    A2Chat["Persistent Assistant Chat + Memory"]
    A2Auto["Automations: App Store · Ad Metrics · GitHub"]
    A2Run["Background Run (sidequest)"]
    A2Auto --> A2Run --> A2Chat
  end

  subgraph A3["General / Client Assistant"]
    A3Chat["Persistent Assistant Chat + Memory"]
    A3Auto["Automations: Custom Checks"]
    A3Run["Background Run (sidequest)"]
    A3Auto --> A3Run --> A3Chat
  end

  A1Run -->|"scoped desk CLI\n(auto-tagged USA Archery)"| B
  A2Run -->|"scoped desk CLI\n(auto-tagged PlayCase)"| B
  A3Run -->|"scoped desk CLI\n(auto-tagged Scope)"| B
  A1Chat <-->|"conversational steering\n& ad-hoc checks"| B
  A2Chat <-->|"conversational steering\n& ad-hoc checks"| B
```

### Core Principles

1. **One Desk, many Assistants:** Never split into multiple disconnected boards. Every card still lives on the one Desk; Assistants organize their slice, and the existing filter strip slices the view cleanly.
2. **Lean main thread, focused automation runs:** An Assistant's persistent session is for *your conversation with it* (rules, ad-hoc questions, digests). Its scheduled automations run as short-lived sidequests under that Assistant (reading the Assistant's `instructions.md` + `memory/`), update Desk cards via `desk`, and stay quiet when nothing changed.
3. **Organize and prepare, never act outbound alone:** Assistants can read cards in their scope, add new cards (always landing in **To do** waiting for Shelby), update notes/status/goals, merge duplicates, resume On Hold cards when blockers resolve, and suggest marking cards Done (`suggest-done`). They never auto-start work, auto-complete/delete cards, or send external emails/messages/ClickUp mutations.
4. **Right-sized to scope:** Assistants are opt-in and flexible—a Studio like *USA Archery* or *PlayCase* can have one, a high-volume project/client can have its own, or a *General* Assistant can cover cross-cutting/personal items. Small projects don't need one.

---

## Data Model & Storage

### 1. `DeskAssistant` (`DeskStore` / `desk.json`, owned by the service)

```swift
struct DeskAssistant: Codable, Identifiable, Equatable, Hashable {
    enum ScopeKind: String, Codable, Hashable {
        case studio    // Owns one Studio (and all projects inside it)
        case project   // Owns one specific project folder
        case general   // Cross-cutting / ungrouped items
    }

    var id: UUID
    var name: String                     // e.g. "USA Archery Assistant", "PlayCase Assistant"
    var scopeKind: ScopeKind
    var scopeID: String?                 // Studio UUID string, project folder path, or nil for general
    var scopeLabel: String               // Display name ("USA Archery", "PlayCase", "General")
    var sessionID: UUID                  // Dedicated persistent ConversationRecord ID
    var backend: String?                 // Default agent for this assistant & its runs ("claude" / "codex")
    var model: String?
    var effort: String?
    var enabled: Bool = true
    var createdAt: Date
    var lastCheckedAt: Date?
    var lastSummary: String?             // Quiet status line ("3 updates · 12m ago" or "No changes")
}
```

### 2. Per-Assistant Memory Folder

Each Assistant gets its own isolated memory directory under the data folder:

```text
~/Library/Application Support/Chatterbox/Desk/Assistants/<assistant-id>/
  instructions.md    # Standing rules Shelby gave this assistant (edited via chat or UI)
  index.md           # Short summary of tracked items and active context
  reported.md        # Deduplication log of what Shelby was already notified about
  notes/             # Learned preferences, key stakeholders, source quirks
  progress/          # Per-task tracking notes (<task-id>.md)
  checkpoints.json   # Verified source coverage checkpoints (ClickUp, Mail, etc.)
```

### 3. Automations Linked to an Assistant (`Core/Chatterbox/Engine/ProjectAutomations.swift`)

Extend `ProjectAutomation` cleanly (backward-compatible with existing `Automations.json`):

- Add `var assistantID: UUID? = nil`.
- Target validation allows three explicit scopes:
  1. **Assistant** (`assistantID != nil`, `reportSessionID == assistant.sessionID`, `projectFolder == nil`)
  2. **Project** (`projectFolder != nil`, `assistantID == nil`, existing behavior preserved)
  3. **General** (`projectFolder == nil`, `assistantID == nil`, `reportSessionID != nil`, existing behavior preserved)
- Each Assistant can have **0..N** automations—each with its own schedule, source instructions, and optional model/effort override.
- Lightweight zero-AI watchers (`DeskWatchers.swift`) bind to an `assistantID` instead of a single global `deskSourceRoutine`, routing their batched events into that Assistant's memory and inbox.

### 4. Card Provenance & Scope Binding (`DeskStore.TaskRecord` & `Companion.DeskRequest` / `DeskTask`)

Add optional lightweight provenance fields to `TaskRecord` (all optional for full backward compatibility):

```swift
var assistantID: UUID? = nil             // Which assistant created or last updated this card
var lastUpdatedByAssistantAt: Date? = nil
var lastAssistantNote: String? = nil     // e.g. "ClickUp: Samantha commented on proof"
var suggestedDoneReason: String? = nil   // Set by `desk suggest-done`; shows one-tap Mark Done pill
```

When an Assistant creates a card without an explicit `--place`, the service automatically sets `proposed` to the Assistant's scope (`DeskPlace`) and marks `suggested = true` so it always lands in **To do** waiting for Shelby (never auto-starts).

---

## Execution & Scoped `desk` CLI

### How an Assistant Run Executes

1. **Trigger:** Scheduled automation fires in `AutomationRunner`, a watcher batches new events for that `assistantID`, or Shelby taps **Check now** / asks the Assistant in chat.
2. **Environment:** The daemon injects `CHATTERBOX_ASSISTANT_ID=<uuid>` (alongside `CHATTERBOX_CHAT_ID`) into both the Assistant's persistent session and its automation sidequest runs.
3. **Scoped prompt injection:** Automation runs receive:
   - The Assistant's `instructions.md` and `memory/` (`index.md`, `reported.md`)
   - The specific automation's instructions and verified source checkpoint
   - Scoped Desk rules (`desk list --mine --json`, update existing cards first, dedupe before adding, always land new cards in To do, use `desk suggest-done` instead of closing, never act outbound)
4. **Quiet reporting:**
   - If nothing changed: update `lastCheckedAt` / `lastSummary` ("No changes"), archive the sidequest, do **not** clutter the Assistant's chat or trigger a notification.
   - If cards were added/updated/resumed: post a tight summary to the Assistant's chat, update `lastSummary`, and only push a notification if an item is urgent or explicitly flagged via `desk notify --urgent`.

### New / Enhanced `bin/desk` Subcommands

Keep existing commands intact and add surgical card-maintenance actions for Assistants:

- `desk list --json [--mine | --scope <name>]` — lets an Assistant inspect only cards in its scope (plus full board when needed for dedupe).
- `desk update <TASK_ID> [--title ...] [--note ...] [--append-note ...] [--goal ...] [--place ...] [--hold [reason] | --resume]` — lets an Assistant update an existing card cleanly (status notes, due dates, blocker notes, resuming On Hold cards) without creating duplicates.
- `desk suggest-done <TASK_ID> --reason "..."` — flags a card with a clear *"Upstream source marked complete — Mark Done?"* pill rather than silently completing Shelby's work.
- Existing `desk add`, `desk ingest`, `desk source --resume`, `desk notify`, and `desk remind` automatically tag provenance with `$CHATTERBOX_ASSISTANT_ID` and default `--place` to the Assistant's scope (never auto-starting new cards).

### Guardrails

- **Scope enforcement in `DeskStore`:** When `CHATTERBOX_ASSISTANT_ID` is set on a non-General Assistant, `desk update` / `desk source` / `desk suggest-done` refuses to mutate cards belonging to a different Studio/project (preventing accidental cross-client edits).
- **One active run per Assistant at a time:** Serializes concurrent automations for the same Assistant so two checks don't race on `memory/` or create duplicate cards, while different Assistants (e.g., USA Archery and PlayCase) can run independently.
- **No silent destructive actions:** Assistants never auto-start work, delete cards, archive active user threads, or send outbound email/ClickUp mutations.

---

## Mac & iPhone/iPad UI

### 1. Desk Header & Filter Bar Integration (`DeskView.swift` & `MobileDesk.swift`)

- **All view (no filter selected):** A compact **Assistants** pill in the Desk header showing active count and live activity (e.g., `Assistants (2)` with a subtle spinner when one is checking). Clicking/tapping opens the Assistants popover/sheet listing each Assistant, its scope, quiet last-checked status, **Open Chat**, **Automations**, and **Check Now**, plus **+ New Assistant**.
- **Filtered view (e.g., `USA Archery` selected in the filter strip):** Directly under or beside the filter strip, show a single-line compact strip for that scope's Assistant:
  ```text
  USA Archery Assistant · Checked 8m ago (2 updates)     [Check now]  [Automations]  [Chat]
  ```
  If the selected Studio/project doesn't have an Assistant yet, offer a quiet, low-contrast `Add an Assistant for <Name>…` button.

### 2. Card Provenance & Suggest Done

- Cards created or updated by an Assistant show a subtle metadata line:
  `USA Archery Assistant · ClickUp: comment from Samantha · 12m ago`
- Cards flagged with `suggest-done` show a one-tap **Mark Done** pill right on the card.

### 3. Assistant Detail / Automations View & Sidebar

- Opening an Assistant's **Automations** view shows:
  - Scope badge (Studio / Project / General), agent/model picker, and standing instructions (`instructions.md`, editable in plain text or by chatting with the Assistant).
  - Its owned automations (toggle on/off, schedule, **Run Now**, add/edit/delete, adopt an existing General/Project automation).
- In the **Sidebar**, Assistant chats stay **tucked inside the Desk** (accessible from the Desk header and contextual filter strip, keeping the main session sidebar clean), while still opening as normal Chatterbox chats when clicked/tapped.
- In the top-bar **Automations** panel, keep one master schedule overview grouped by **Assistants · Projects · General** alongside managing automations inside each Assistant's own view.

---

## Companion & Daemon API Surface (`Core/Shared/CompanionAPI.swift`)

- Include `assistants: [Companion.DeskAssistant]` in `Companion.Desk` (so Mac and iPhone/iPad stay in sync automatically over existing `GET /v1/desk` and `desk.changed` events).
- Extend `POST /v1/desk` actions (and daemon `"desk"` socket op):
  - `createAssistant` (`name`, `scopeKind`, `scopeID`, `backend`, `model`, `effort`, `instructions`)
  - `updateAssistant` (`id`, editable fields + `enabled` + `instructions`)
  - `deleteAssistant` (`id`, keeping or archiving its session and detaching/disabling its automations safely)
  - `runAssistant` (`id`, optional `automationID` — runs one automation or all enabled automations for that Assistant)
  - `updateTask` (`id`, note/appendNote/title/goal/place/hold/resume updates with scope check)
  - `suggestDone` (`id`, `reason`)
- Extend `Companion.Automation` / `/v1/automations` with optional `assistantID` so Mac and phone automation editors can create, edit, and filter automations by Assistant.

---

## Migration of Existing Setup (Zero Breakage)

1. **Existing `USAA Updates` routine + ClickUp/Outlook watchers:**
   - Offer a clean one-click migration that creates **USA Archery Assistant** (scoped to the USA Archery Studio), binds `sessionID` to the existing `USAA Updates` reporting session, attaches the existing `Automations.json` entries via `assistantID`, and copies existing `DeskMemory` files into `Desk/Assistants/<usa-archery-id>/`.
2. **Legacy fallback:** If no Assistants exist yet, the existing `deskSourceRoutine` path continues to work unchanged until migrated.
3. **Other automations:** Project automations (e.g., WordPress maintenance) and General automations continue working untouched, and any of them can optionally be adopted into an Assistant later.

---

## Phased Delivery

### Phase 1 — Core Model, Scoped CLI & Execution (Daemon + Mac)
- `DeskAssistant` model + persistence in `DeskStore` (and `Companion.Desk` payload).
- Per-assistant memory folder (`Desk/Assistants/<id>/`) and serialized per-assistant execution.
- Link `ProjectAutomation.assistantID` in `AutomationRunner` + environment injection (`CHATTERBOX_ASSISTANT_ID`) + quiet "only report on change" hook.
- Scoped `bin/desk` additions (`desk update`, `desk suggest-done`, `--mine` scope filter, automatic scope tagging and provenance, no auto-start).
- Unit & daemon tests covering multi-assistant scope isolation, card updates without duplicates, `suggest-done`, and serialization.

### Phase 2 — Desk UI & Assistant Management (Mac + iPhone/iPad)
- **Assistants** header pill/popover + contextual filter-bar Assistant strip on Mac (`DeskView.swift`) and iPhone/iPad (`MobileDesk.swift`).
- Create/edit Assistant sheet (name, scope, agent/model, instructions) and per-Assistant Automations management (**Run Now**, add/edit/adopt), plus master Automations panel grouping (**Assistants · Projects · General**).
- Card provenance line + one-tap **Mark Done** for `suggest-done` cards.
- Hide Assistant sessions from main sidebar clutter (`record.assistantID != nil` or Desk-linked flag), opening normally when clicked from the Desk.

### Phase 3 — Watcher Binding & Existing Setup Migration
- Bind `DeskWatchers` (ClickUp API, Apple Mail index, timers) to `assistantID` so always-on watchers feed the right Assistant instead of a single global routine.
- One-click migration of `USAA Updates` into **USA Archery Assistant** (tested in **Chatterbox Dev** first).

---

## Confirmed Decisions (2026-12-07)

1. **Naming:** Called **Assistants** (e.g. *USA Archery Assistant*, *PlayCase Assistant*, *General Assistant*).
2. **Closing cards:** Always use **Suggest Done** — show a one-tap **Mark Done** pill on the card rather than auto-moving to Done.
3. **Starting work:** New cards added by an Assistant **always land in To Do** waiting for Shelby (never auto-start).
4. **Sidebar visibility:** Assistant chats stay **tucked inside the Desk** (accessible from the Desk header & filter strip, keeping the main sidebar clean).
5. **Automations panel:** Keep the top-bar **Automations** panel as a master schedule overview grouped by **Assistants · Projects · General**.
