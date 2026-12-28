# A main thread for each Space

`local:` plan (`plans/space-main-thread.md`). T1 to T8 are done and shipped December 28; T9 waits for an approved list. The repository is public, so this plan names no real Spaces or clients and has no GitHub issue.

## Summary

Give every Space one **main thread**: opening the Space goes to it, it knows where the Space's work stands, and the Hub's agent sends news to it. What it knows is kept in a file in the Space (`STATUS.md`), so the conversation can be started fresh at any time without losing the thread of the work. Everything else a Space does today stays.

## Problem

Today (evidence):

- **A Space is only a filter.** Its pill or card sets `selectedSpaceFilter` (`Core/Chatterbox/Views/HubsView.swift:819-850`); on the phone, `selectedSpaceID` (`Core/ChatterboxMobile/MobileHubsView.swift:485-499`). Nothing opens, and nothing says which thread carries the Space's work.
- **Agents have to guess where news goes.** A Hub Agent is told to `tell` "the right thread" (`ProjectAutomations.agentRunInstructions`, `Prompts.agentMemoryNote`). It works that out from its own `projects.md`, thread by thread.
- **State lives in conversations.** `CONTEXT.md` holds rules and standing facts, not where things stand. Archive the thread and that's lost.

How it's really used (open top-level threads per Space on the MacBook, December 28): of 49 Spaces, **25 have exactly one, 17 have two or more, 7 have none**. Most main threads already exist; they only aren't marked.

Wanted: "where are we on this?" has one place to be asked, in every Space, on every device.

## What it looks like

Today:

![Today: Spaces filter one mixed list of threads](assets/space-main-thread/today-mac.png)

Target, Mac and phone (sample data; source `assets/space-main-thread/target.html`):

![Target: the Space opens its main thread, with the other threads listed under it](assets/space-main-thread/target.png)

How work and news move:

```mermaid
flowchart LR
  You -->|open the Space| Main[Main thread]
  Agent[Hub agent] -->|tell --main| Main
  Main <-->|reads and keeps current| Status[(STATUS.md)]
  Job[Other threads in the Space] -->|one line when done| Status
  Context[(CONTEXT.md: rules)] --> Main
  Context --> Job
  Main -->|Start Fresh| New[New main thread]
  Status --> New
```

## Decisions

### Which thread is the main one

1. **The mark is on the thread**: a new optional `mainSince: Date?` on `ConversationRecord`. Not a pointer in `Hubs.json`: the Mac-to-Mac sync copies only fixed fields of a Space (`kind target label role domainFile`), conversations never sync, and a pointer could outlive its thread.
2. **One per Space across both Macs.** The main thread is the open one with the newest `mainSince`. Marking a thread clears the old mark on this Mac, and on the other Mac when it can be reached (otherwise at the next contact). The other Mac's mark arrives in `ThreadPlace`, which already carries each thread's Space.
3. **Who can be main:** an open, top-level thread in that Space. Not a Sidechat, worktree, work thread, sidequest, routine run or Agent chat. Moving it to another Space, archiving it or deleting it ends the role.
4. **It's an ordinary thread**, not an Agent: no name to invent, no schedule, no watcher, nothing used until someone writes to it.

### Opening a Space

| The Space has | Opening it |
|---|---|
| A main thread | Shows the Space and opens the main thread. The rest are under "Other threads" |
| Threads, none main | Shows them as today, with a "Choose a main thread" row suggesting the most recent. Nothing is chosen on its own |
| No threads | Opens a new chat in the Space; its first message makes it the main thread |

- Choosing the selected Space again goes back to the whole Hub, as today, and leaves the open chat alone.
- **iPhone:** the main thread opens; Back returns to the Hub with that Space's other threads showing. **Duo, open:** list on one side, chat on the other.
- A main thread on the other Mac opens through the existing link. If that Mac is away, the Space shows with its last-known card marked offline; no second main thread is created.
- Playbook views show the same main threads.
- Thread menu: **Make Main Thread** / **Stop Being Main Thread**. Archiving a main thread asks first and offers Start Fresh.

### Its memory: `STATUS.md` in the Space's folder

- Sections: **Now**, **Next**, **Waiting on**, **Decisions** (dated), **Recent** (dated one-liners). About 150 lines at most; the main thread trims it.
- `CONTEXT.md` stays for rules and standing facts, changed only when asked. `STATUS.md` is for the state of the work, and the main thread keeps it current without being asked.
- **Other threads in the Space** are told to read it and, when they finish something, add one line under Recent. They change nothing else in it. This costs no extra reply.
- **When something else changed it** since the main thread's last reply, the next message carries a short `<app_note>` saying so. The note alone never starts a reply.
- Made when a Space first gets a main thread, never over an existing file.
- **Spaces that are code repositories (23 of 49):** `STATUS.md` is added to that repository's `.git/info/exclude`, so it can't be committed or published by accident. `.gitignore` isn't touched.
- Never secrets, passwords or whole emails.
- **Stays on the main thread's Mac.** The sync shares standing guides only, and its rules say to keep task details out of them.

### Start Fresh

For a main thread that's grown long. Different from today's Restart Thread, which reconnects the *same* conversation.

1. The old thread is asked to bring `STATUS.md` up to date (one reply).
2. A new thread starts in the same Space with the same agent, model and settings, told to read `CONTEXT.md` and `STATUS.md`.
3. The mark moves, and only then is the old thread archived. Its history stays readable.

If step 1 fails (usage limit, no connection), nothing changes, and it offers "Start anyway with the current STATUS.md". It can't run while the thread is replying or waiting on an answer.

### Hub agents

- New: `tell --main "<Space>" "<message>"`. The service finds the main thread by the Space's name or folder, only within that Agent's own Hubs.
- Agents are told: news about a Space goes to its main thread; a thread already working on exactly that item gets it instead. One message per Space per run, with everything in it, because **each message starts a reply and uses the plan**.
- It never guesses. No main thread, an unclear name, or a main thread on the other Mac each give a plain error, and the agent puts the news in its own summary. (`tell` only reaches threads on its own Mac.)
- Today's limits still apply: messages per turn, no replies to replies, nothing sent outside without approval.

## Won't change

- Hub agents, their schedules, scopes and memory; pins; Studios; Projects outside Hubs.
- `CONTEXT.md` files, `domains/` guides, folder names, `Hubs.json`, and the sync scripts on the MacBook.
- Existing threads: none is renamed, moved, merged or archived. Approval rules are the same.

Not in this plan: a full Agent for each Space, scheduled check-ins by main threads, main threads for Hubs, sharing `STATUS.md` between Macs, `tell` between Macs, a status dashboard.

## Tasks

- [x] **T1 Mark and service.** `mainSince`, who can be main, one per Space, a UI-only service operation plus the phone's route, and the mark in `HubSpaceSummary` and `ThreadPlace` (all optional). *Accept:* marking B unmarks A; archiving or moving clears it; with two Macs the newest wins; old records, an older phone and an older Mac still load. *Done December 28:* `scripts/test-space-main.sh`.
- [x] **T2 `STATUS.md` and instructions.** Template, repository exclusion, separate notes for the main thread and for others, the "it changed" note. *Accept:* an existing file is byte-for-byte unchanged; `git status` in a repository Space stays clean; only threads in the Space get the notes; a changed file is mentioned once. *Done December 28:* `scripts/test-space-main.sh`.
- [x] **T3 Mac.** Opening, Main thread and Other threads sections, choose row, thread menu, archive question, chat title label. *Accept:* each row of the opening table works by clicking; a half-written message in the chat you leave is kept. *Done December 28:* `scripts/test-hubs.sh` (each opening, rendered).
- [x] **T4 iPhone and Duo.** The same, plus Back. *Accept:* UI tests for each row of the table, on iPhone and Duo. *Done December 28:* `testSpaceMainOpens`, `…Choose`, `…Empty`, `…Fresh` on iPhone and Duo.
- [x] **T5 Start Fresh.** *Accept:* a failed update leaves one main thread and nothing archived; on success there's one main thread, the old one is archived, and the new one's first answer uses `STATUS.md`. *Done December 28:* `scripts/test-space-main.sh`, and one run with a real Claude thread: the new thread gave the same Now, Next and Waiting on.
- [x] **T6 Agents.** `tell --main` and both sets of agent instructions. *Accept:* it reaches the main thread; the three error cases send nothing; an Agent can't reach a Hub outside its scope. *Done December 28:* `scripts/test-space-main.sh`.
- [x] **T7 Try it in Chatterbox Dev** (Mac and Duo) with sample Hubs covering all three opening cases. **Gate: Shelby tries it.** *December 28:* installed on the Studio and the Duo; Shelby said ship.
- [x] **T8 Ship** to the Studio, MacBook and Duo together, with a changelog line. **Gate: Shelby says ship.** *Done December 28:* version 2026.12.28.3 on all three.
- [ ] **T9 Choose the first main threads.** One list of every Space with a suggestion: its only thread, or the most recent of several. **Gate: Shelby approves the list; nothing is marked before that.** *Accept:* exactly the approved Spaces have a main thread.

Order: T1, T2, then T3 and T4, then T5, T6, T7, T8, T9.

## Done when

1. Opening any Space with a main thread lands in it, on both Macs, an iPhone and the Duo. *Installed apps, by hand; UI tests.*
2. "Where are we?" in a freshly started main thread gives the same Now, Next and Waiting on as before. *Dev, real agent, T7.*
3. A Hub agent's news arrives in the right Space's main thread, once. *Service test, then one real run after T9.*
4. No Space ever shows two main threads, and no `STATUS.md` shows up in a repository's changes. *Service tests.*

## Deliverables

| What | Ends as |
|---|---|
| App, service, phone and `tell` changes, with tests | Committed and pushed, Core first |
| Chatterbox Dev (Mac, Duo) | Installed at T7 |
| Real app on the Studio, MacBook and Duo | Installed after "ship" |
| Main thread marks and `STATUS.md` files | Made after the T9 list is approved |

## Tests

- `scripts/tests-for.sh --why`, then `--run --fail-fast` for each task.
- Service: extend `scripts/test-hubs.sh`, `test-hub-spaces-service.sh`, `test-studio-client.sh` (two Macs), `test-context-tags.sh` (instructions). New `scripts/test-space-main.sh` for the mark, `STATUS.md`, Start Fresh and `tell --main`, linked in `scripts/test-map.txt`.
- Mac: render each opening case through `HubsSidebarView` in `tests/hubs`, and compare with the target picture.
- Phone: new tests by name with `MOBILE_TEST_ONLY=… scripts/test-mobile-home-nav.sh iphone` and `duo`.

## Undoing it

- The mark and all protocol fields are optional, so `scripts/rollback.sh` is safe: older versions ignore them, and Spaces go back to filtering.
- Before T9, the thread records it will mark are copied to `ConfigBackups/`. To undo T9, clear the marks. `STATUS.md` files are left in place, since they may hold real notes.
- Start Fresh only archives, so the old thread can be reopened and made main again.

## Found while building

- **Marking a thread on the other Mac** isn't possible from a Mac's window: the link between the Macs can't change threads there, on purpose. Do it on that Mac or on the phone, which reaches both. Opening one there works.
- **Each Mac takes off its own older mark** when it hears of a newer one; the phone does it right away on every paired Mac it can reach.
- **Hub agents run on the Studio and `tell` stays on its own Mac.** While most main threads live on the MacBook, an agent's `tell --main` is refused with that reason, and the news goes in its summary. A way across is planned in [main-thread-news.md](main-thread-news.md).

## Open questions (none blocking)

1. **The name.** "Main thread" is the working name. Decide while trying it in T7.
2. **`STATUS.md` on both Macs.** Worth adding only if main threads move between Macs often.
3. **Very busy Spaces** (one has 37 open threads). Main threads may make some of those worth archiving, but that's a separate tidy-up.

## Work preparation

- **Scope:** confirmed by Shelby, December 28: a main thread for each Space, opening goes to it, memory in the Space's files, Hub agents send to it. Plan only.
- **Mode:** `linear`. T3 and T4 both sit on the same new fields from T1, and T5 changes both, so splitting it would save little.
- **Model:** Claude Opus 5.6 (`claude-opus-5-6`), this session; effort setting not shown to it.
- **Now or later:** now (Shelby, December 28): T1 to T7, on its own branch and worktree so nothing ships from `main` by accident.
- **Readiness:** pass · 2026-12-28 · R7 local plan, no issue (public repository) · no rules waived.
