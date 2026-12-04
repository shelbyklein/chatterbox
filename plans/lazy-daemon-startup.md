<!-- lazy-daemon-startup-2026-12-04 -->
# The service starts from a chat index, not every chat's history

Tracking: https://github.com/shelbyklein/chatterbox/issues/73

## Summary

When the Chatterbox service (chatterboxd) starts, it reads and fully decodes every saved chat: 888 files and 88.6 MB today, including 699 archived chats. Only then does it start the phone API and Claude's connector. After a busy reboot this took more than 8 minutes, and Claude's connector showed a 502 the whole time. The service should start from a small index of chats and load a chat's full history only when something needs it.

## Problem

**Who it affects:** Shelby, after every restart of the service (reboot, install, crash). Until startup finishes, the Mac app, the phone app and Claude's Chatterbox connector all get no answer.

**Current behavior (evidence):**
- `ConversationRuntime.init` (`Core/ChatterboxRuntime/ConversationRuntime.swift:102-141`) lists every `*.json` in `Conversations/` and decodes each into a full `ConversationRecord`, including `items` (the history), across cores with `DispatchQueue.concurrentPerform`. Then it builds a `ChatSession` for each one.
- `ChatterboxDaemon/main.swift:31` builds the runtime before the companion server (`:66`) and the connector (`:73`) start, so nothing listens until every chat is decoded.
- Data on 2026-12-04: 888 files, 88.6 MB; 86% of the bytes are `items`; 699 chats are archived; 272 changed in the last week; the largest file is 9.4 MB (the "Chatterbox" chat).
- 2026-12-04 00:00 incident: right after a reboot (load average 103 to 124; fileproviderd at about 180% CPU), chatterboxd ran at `ProcessType` Background (priority 4). `sample` showed all four decode threads in `JSONDecoder` under `ConversationRuntime.swift:121`. After 8 minutes it had used 1.1 s of CPU and logged nothing, and port 47331 refused connections, so claude.ai got 502 through the tunnel. Switching the LaunchAgent to `Standard` got it running in about 3 s, but the full decode is still there.
- Startup also rewrites many chats: the restart at 00:01 rewrote 234 of 888 files. The causes are `settleInterruptedWork()` (`Core/Chatterbox/Engine/ChatSession+Host.swift:151`), which walks every unlinked chat's full `items`; `adoptAsSidequestIfAutomationRun`; and saves triggered by reattachment.
- Startup also scans every chat's `items` for pending approvals (`ConversationRuntime.swift:141`), and the chat lists build their summaries from `items` (`navigationSnapshot`, `ConversationRuntime.swift:410-443`).

**Already lazy (unchanged by this plan):** the Mac app gets summaries first and asks the service for history when a chat opens (`d61c312`, `instructions/lazy-session-loading.md`, `AppModel.transcriptLoaded`). This plan applies the same idea inside the service.

**Desired behavior:** startup reads one index file plus a `stat` of each chat file. A chat's `items` are decoded only when something uses them.

```mermaid
flowchart LR
  subgraph Today
    A[Conversations/*.json<br/>888 files, 88.6 MB] -->|decode everything| B[888 full ChatSessions]
    B --> C[listen: phone, connector, app]
  end
  subgraph Planned
    D[conversation-index.json<br/>metadata + list summary] -->|decode| E[888 ChatSessions, history not loaded]
    F[stat each chat file] -->|stale or missing entry| G[decode that file only]
    E --> H[listen]
    E -->|open, send, reattach, phone or connector read| I[load that chat's history]
  end
```

## Settled decisions

- **The index lives outside `Conversations/`:** `<data dir>/conversation-index.json`. Older builds decode every `*.json` in `Conversations/` and abort startup on the first failure. An index file in that folder would break a rollback.
- **The chat files stay the source of truth,** in the same format. The index is a cache: if it's missing, unreadable, or from another schema, it's rebuilt from the files, and the service still starts.
- **Every chat still gets a `ChatSession` at startup,** with its history not loaded. Callers keep working through one loading path (`ensureHistory()` or similar) rather than each learning about the index. This keeps the change to the roughly 24 files that use `sessions`.
- **A chat whose history isn't loaded is never written back to disk.** Saving one would replace its history with nothing. The save path must load the history first, or refuse and log.
- **An index entry is fresh** when it matches its file's modification date and size; otherwise that file is decoded and its entry rebuilt.
- **Each index entry holds:** the record's metadata (`navigationMetadata()` plus what startup and routing need: host links `claudeHost`/`codexHost`/`geminiHost`, `codex`/`gemini` session IDs, `projectFolder`, `worktreeOf`, `sidechatOf`, `sidequestOf`, `workOf`, `automationID`, `archivedAt`, `updatedAt`); the list summary (`SessionListSummary`, `totalCount`); the IDs of pending approvals and questions; and `needsSettle` (any pending approval, running tool, streaming item or background task). These are the inputs startup reads today.

## Success criteria

1. **Startup time does not grow with history.** With the 888-chat fixture (a copy of real data, or 900 seeded chats totaling 85 MB or more), the service answers `health` and the connector returns 200 on `/.well-known/oauth-authorization-server` in under 2 s from launch, measured by the new test. Today it takes a full decode.
2. **Only the chats that need their history load at startup:** those with host links, plus those with `needsSettle`. The test asserts a load counter equals exactly that set.
3. **No history is ever lost.** In the test, renaming, archiving, pinning and changing the model of a chat whose history isn't loaded leaves its file's `items` byte-for-byte intact. A full round trip through the app and the phone API returns the same history as before.
4. **A restart with no activity rewrites 0 chat files** (test: compare modification dates of every file across two restarts).
5. **On Dev, then on the real service once Shelby says go:** the app, phone and connector list chats with the same titles, previews, thumbnails and waiting badges as before, and opening any chat (including an archived one) shows its full history.

## Deliverables

| Deliverable | End state |
|---|---|
| Index, lazy history loading, save guard, startup settle limited to `needsSettle` chats (`Core/ChatterboxRuntime`, `Core/Chatterbox/Engine`) | Committed and pushed in the `Core` submodule (chatterbox-core `main`), with the gitlink bumped in this repo's `main` |
| `tests/lazy-daemon-startup/main.swift` + `scripts/test-lazy-daemon-startup.sh` | Committed, passing |
| Changelog line in `Core/Shared/Changelog.swift` ("Chatterbox starts in seconds after a restart, however many chats you have") | Committed with the change |
| Install to Chatterbox Dev (`scripts/install-dev.sh`): this changes how the service handles saved data | Installed and checked on Dev |
| Install for real (`scripts/install.sh` + `scripts/restart-service.sh`) | **Awaiting Shelby's go-ahead** after the Dev check |
| GitHub issue checklist | Updated as tasks finish; closed by Shelby |

## Workflow

| ID | Task | Acceptance check |
|---|---|---|
| T1 | Write the failing test first: seed 900 chats (85 MB or more; some archived, some with host links, pending approvals and streaming items), launch `build/runtime/chatterboxd`, and time `health` plus the connector probe. Add the load counter and the "unchanged history" and "0 rewrites" checks. | `scripts/test-lazy-daemon-startup.sh` runs and fails today on criteria 1, 2 and 4, printing the measured times and counts |
| T2 | Add `ConversationIndex`: entry type, read/write at `<data>/conversation-index.json` (atomic write), schema version, freshness by modification date and size, rebuild of missing or stale entries from their files | Unit check in the test: delete the index, corrupt it, and change one chat file. Each time startup succeeds, and only the changed or missing entries are decoded (counter) |
| T3 | Make `ChatSession` able to exist without its history: `historyLoaded` state and `ensureHistory()`, which loads `items` from the chat's file on the main actor. Route every reader of `items`/`record.items` in the service and engine through it (audit the call sites under `Core/ChatterboxRuntime`, `Core/Chatterbox/Engine` and `ChatterboxDaemon`). `navigationSnapshot` uses the index summary until the history is loaded. | `grep` audit list in the PR description. Test: listing chats loads no history; opening, sending, phone `read_session` and connector `read_session` each load exactly that chat |
| T4 | Save guard: `takeDirty`/`prepareForSave` never writes a chat whose history isn't loaded (load first, or skip with a `RuntimeHooks.note`). Changing metadata only updates the index entry and the file through a loaded record. | Criterion 3 passes: metadata edits on unloaded chats keep each file's `items` byte-for-byte |
| T5 | Startup uses the index: decode only stale or missing files; build unloaded sessions; take `pendingByChat` from the index; run `settleInterruptedWork` only for `needsSettle` chats (loading them); load host-linked chats for `reattach`; mark chats dirty only on a real change. Keep the index updated on every save. | Criteria 1, 2 and 4 pass in `scripts/test-lazy-daemon-startup.sh` |
| T6 | Run the focused tests: `scripts/tests-for.sh --why` then `scripts/tests-for.sh --run --fail-fast` (plus the suites listed in the Test plan that it doesn't pick). Fix what breaks. | Pass/fail/not-run counts recorded in the issue; no failures outside `scripts/known-flaky.txt` |
| T7 | Changelog line; `xcodegen generate` if source files were added (commit `Chatterbox.xcodeproj`); commit and push `Core`, then this repo with the gitlink bump | `scripts/check-sources.sh` passes; both commits pushed; this repo's commit includes tests, changelog and gitlink |
| T8 | Install to Dev (`scripts/install-dev.sh`). Copy the real `Conversations/` into Dev's data first only with Shelby's OK; otherwise use Dev's own chats. Check criterion 5 on Dev. Report why it went to Dev (it changes how the service handles saved data) and end the reply with the Ship button from AGENTS.md. | Dev's service log shows `ready` within seconds of restart; app and phone (Dev) list and open chats correctly |
| T9 | **Gate: Shelby taps Ship / says go.** Back up `~/Library/Application Support/Chatterbox/Conversations` (see Rollback), then `scripts/install.sh` + `scripts/restart-service.sh` (default idle wait; never kill `chatterboxd` directly) | Real service `ready` within seconds; `curl https://chatterbox-mcp.shelbyklein.com/.well-known/oauth-authorization-server` returns 200; criterion 5 on the real app and phone |

The person's gates: T8 (copying real chats into Dev, only if wanted) and T9 (real install). Closing the issue is Shelby's.

## Scope boundaries

**Not in this plan:**
- The LaunchAgent `ProcessType`. The real one was set to `Standard` by hand on 2026-12-04; `scripts/install-dev.sh:80` still writes `Background` (open question 1).
- Starting the listeners before the runtime, or logging the connector listener's failures (`ConnectorServer.start()` has no `stateUpdateHandler`). This is a separate fix (open question 2).
- Changes to the Mac app's existing lazy loading, the phone's pagination (#12), or the host socket work (#10).
- Unloading histories again after they're loaded (memory trimming).
- Searching across all chats' history.

**Must not change:**
- The on-disk chat file format and its location (`Conversations/<id>.json`). Older builds must still read every file.
- What the app, phone and connector show: titles, previews, thumbnails, waiting badges, counts, ordering, archived view.
- Reattachment to running replies in the background host, Codex app-server resumption, Gemini session splitting, sidequest and work-thread returns, automation adoption.
- Every chat's history: nothing may be truncated or lost.

## Rollback

- **Before the real install (T9):** `ditto "~/Library/Application Support/Chatterbox/Conversations" "~/Library/Application Support/Chatterbox/Backups/Conversations-pre-lazy-2026-12-XX"` (or equivalent), and confirm the file count matches.
- **Undo:** `scripts/rollback.sh` reinstalls the previous build. The previous build ignores `conversation-index.json`, because it lives outside `Conversations/`, and reads the unchanged chat files. Delete the index file to force a rebuild.
- **If a chat's history were ever found shortened:** restore that file from the backup.

## Test plan

- **Selector:** `scripts/tests-for.sh --why` / `--run --fail-fast` (AGENTS.md). Add a `scripts/test-map.txt` line linking `ConversationRuntime.swift` and the index file to the new test.
- **New:** `scripts/test-lazy-daemon-startup.sh` (sources `scripts/lib/test-hygiene.sh`, uses `CHATTERBOX_COMPANION_PORT=$(free_port)` and a free connector port via `CHATTERBOX_CONNECTOR_PORT`). Startup time, load counter, history byte-for-byte check, zero-rewrite check, and index corruption and staleness recovery. Behavioral evidence: printed timings and counts.
- **Regression:** `scripts/test-lazy-session-loading.sh`, `scripts/test-archived-view.sh`, `scripts/test-host-handoff.sh`, `scripts/test-host-upgrade.sh`, `scripts/test-connector.sh`, `scripts/test-sidequest.sh`, `scripts/test-work-threads.sh`, `scripts/test-automation-routines.sh`, `scripts/test-pressure.sh`, `scripts/test-chat-find.sh`, `scripts/test-flavor.sh`.
- **Rendered-state check (no new UI, but the lists must look the same):** on Dev, after a restart, the Mac app's sidebar and the phone's home list show the same previews, thumbnails and waiting badges as before the change. Open one archived chat and the largest chat, scroll to the top, and confirm the full history.

## Open questions (none blocking)

1. Should `scripts/install-dev.sh` also write `ProcessType` `Standard`, to match the real LaunchAgent?
2. Should the connector and companion listeners start before the runtime (with logging of their state), so a slow startup still answers with "starting" rather than refusing connections?

## Checklist

- [x] T1: Write the failing test first: seed 900 chats (85 MB or more; some archived, some with host links, pending approvals and streaming items), la
- [x] T2: Add `ConversationIndex`: entry type, read/write at `<data>/conversation-index.json` (atomic write), schema version, freshness by modificatio
- [x] T3: Make `ChatSession` able to exist without its history: `historyLoaded` state and `ensureHistory()`, which loads `items` from the chat's file 
- [x] T4: Save guard: `takeDirty`/`prepareForSave` never writes a chat whose history isn't loaded (load first, or skip with a `RuntimeHooks.note`)
- [x] T5: Startup uses the index: decode only stale or missing files; build unloaded sessions; take `pendingByChat` from the index; run `settleInterru
- [x] T6: Run the focused tests: `scripts/tests-for.sh --why` then `scripts/tests-for.sh --run --fail-fast` (plus the suites listed in the Test plan t
- [x] T7: Changelog line; `xcodegen generate` if source files were added (commit `Chatterbox.xcodeproj`); commit and push `Core`, then this repo with 
- [ ] T8: Install to Dev (`scripts/install-dev.sh`)
- [ ] T9: Gate: Shelby taps Ship / says go. Back up `~/Library/Application Support/Chatterbox/Conversations` (see Rollback), then `scripts/install.sh`

## Work preparation

- **Confirmed scope:** Shelby, 2026-12-04 ("yes" to scoping the index plus lazy history plan; send it to the Chatterbox session).
- **Plan:** `plans/lazy-daemon-startup.md`; issue linked above.
- **Mode:** `linear`. One executor: the changes share `ChatSession`, `ConversationRuntime` and the save path, so parallel lanes would collide.
- **Models:** executor is the Chatterbox chat in Chatterbox (`2B4E7854-8976-4FAB-91D2-64307D6D5C09`), as Shelby directed: Gemini · Gemini 4 Neon · default effort, as of 2026-12-04. Planner: Claude Code, Opus 5.5 (`claude-opus-5-5`).
- **Recipient / handoff:** sent to that chat as its next message, pointing to this plan and the issue.
- **Now or later:** now (Shelby asked for it to be sent to the Chatterbox chat).
- **Readiness:** pass · 2026-12-04 · R3 flow diagram (Mermaid, in Problem) · R12 rollback included (saved data + install) · no waivers
- **Remaining questions:** open questions 1 and 2 (not blocking).
