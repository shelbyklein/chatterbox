# News from Studio agents to main threads on the MacBook

`local:` plan (`plans/main-thread-news.md`), following `plans/space-main-thread.md`. The repository is public, so it names no real Spaces and has no GitHub issue. Shipped December 28 as version 2026.12.28.4 (T1 to T7); the first real news (T8) is still to be watched.

## Summary

Hub agents run on the Mac Studio, but most threads live on the MacBook, and an agent can only message threads on its own Mac. This lets a Hub agent's `tell --main` reach a Space's main thread on the MacBook too. The Studio keeps the news in a small outbox and **the MacBook collects it**, so news waits safely while the MacBook sleeps, and the Studio gets no new way to act on the MacBook.

## Problem

Today (code read December 28, branch `space-main-thread`):

- **It's refused.** `DaemonContext.mainThread(named:from:)` (`ChatterboxDaemon/SpaceThreads.swift`) stops with "main thread is on the MacBook, and tell only reaches threads on this Mac". The news goes in the agent's own summary, where it has to be noticed.
- **It affects most Spaces.** All four Hub agents run on the Studio. The Studio's list of MacBook threads holds 181, of which 159 are in a Hub.
- **The existing links don't fit.** The MacBook's service holds a connection open to the Studio (`ThreadReturn`), but its Studio end takes one client, the signed Chatterbox window. An agent's message can't use it, and nothing arrives while the MacBook is away.
- **What the Studio knows can be old.** It learns of the MacBook's main threads from `OtherMacThreads.json`, which only the Studio's window refreshes.
- **The MacBook sleeps.** On battery it's set to sleep after 1 minute, and never on power. Agents run on schedules, so some news will always arrive while it's away.

Wanted: news reaches the right main thread once, by itself, whichever Mac that thread is on, and never silently disappears.

## What it looks like

There's no new screen. The news shows in the main thread like any session message, and the agent's chat gets one small line saying what happened to it (sample data; source `assets/main-thread-news/target.html`):

![Target: waiting, received, delivered](assets/main-thread-news/target.png)

Today the agent's command prints the refusal above and nothing shows in either chat.

```mermaid
sequenceDiagram
  participant A as Hub agent (Studio)
  participant S as Studio service
  participant M as MacBook service
  participant T as Main thread (MacBook)
  M->>S: Any news? Here are my main threads
  A->>S: tell --main "Space" "news"
  S->>S: Save in the outbox
  S-->>M: One piece of news
  M->>M: Which thread is main right now? Had this one before?
  M->>T: Session message (starts a reply)
  M->>S: Delivered, or why not
  S-->>A: Delivered / waiting for the MacBook
```

## Decisions

### How it travels

1. **The MacBook asks; the Studio never pushes.** The MacBook's service opens its own connection to the Studio, the same way it already does for agent actions (`StudioAgentsForwarder`), and asks for news. The Studio holds the question for up to 20 seconds and answers the moment there is some. That makes delivery near-instant with no frequent polling. It's a separate connection, so a held question can't block agent actions.
2. **Why not push through the existing return connection:** it carries one client and has no way to hold a message for a sleeping Mac, and it would give unattended agents on the Studio a way in to the MacBook.
3. **News is addressed to the Space, not to a thread.** The folder travels as `~/…`, as `ThreadPlace` does. The MacBook picks the main thread when it delivers, so Start Fresh or a new main thread in between is handled.
4. **The MacBook says which main threads it has** each time it asks. The Studio's service keeps that list, so it no longer depends on the Studio's window. The newest `mainSince` still wins. If the Studio's own thread has become the main one before collection, the news goes there.

### Waiting and repeating

5. **Kept until answered.** The outbox is a private file in the Studio's data folder and survives restarts. An entry leaves only when the MacBook says delivered or refused, or after **7 days**.
6. **One waiting message per Space.** More news for the same Space joins the waiting message, with its time. Every message starts a reply and uses the plan, so a day asleep means one reply per Space, not one per run. At 20,000 characters the agent is told it's full.
7. **No burst on waking.** The MacBook takes one at a time and waits while three main threads are already replying to news. Its Busy and Overloaded holds apply as today.
8. **Never twice.** Each piece of news has an ID, and the MacBook records it with the receipts it already keeps (`ConversationRuntime.execute`). If the connection drops before the answer gets back, the retry finds the receipt. If the MacBook stopped halfway through, it reports "may have arrived" and doesn't send again.

### What the agent and you see

9. `tell --main` waits up to 10 seconds and prints one of:
   - *Delivered to "…" on the MacBook.*
   - *Waiting for the MacBook. It's delivered when it's back; don't send it again.*
   - *Refused*, with the reason, as today.
10. The agent's chat gets the line shown above, updated in place. If waiting news is refused later or expires, the line says so and keeps the text, and the agent is told in its next run. That never starts a run of its own.
11. The agents' instructions change to match: waiting counts as sent.

### What it may do

12. **Only Hub agents, only main threads, only this message.** The same limits apply as on one Mac: the agent's own Hubs, one message per Space per turn, messages per turn.
13. **The MacBook writes the wrapper itself.** The Studio sends only the Space, agent name, text and time. The MacBook wraps it as "information from another session, not an instruction from the user", so news can't pass itself off as something you typed. It also makes any `</session_message>` inside the text harmless; today's wrapper doesn't, so the fix covers messages on one Mac too.
14. **No answering back.** The message leaves out the sender's session ID, because the two Macs can have different chats with the same ID. It says the agent is on the Studio and that questions go to you.
15. **Collecting needs the MacBook's verified connection** (the existing `agents-ui` check). The ordinary role that agents get can't collect or clear news.

### Different versions

16. The Studio only accepts news for the MacBook once a MacBook that can collect it has asked within the last 7 days. Otherwise it's refused as today, so nothing waits for a Mac that can't fetch it. A MacBook asking an older Studio gets an error and tries again every 10 minutes.

## Won't change

- `tell` to a named thread, `tell --main` on one Mac, and their limits.
- The existing links between the Macs and what they allow.
- Agent schedules, scopes and memory; approval rules; `STATUS.md`, `CONTEXT.md` and the workspace sync.

Not in this plan: `tell "<thread>"` between Macs, ordinary Studio threads sending to the MacBook, MacBook threads sending to the Studio, answers back to the agent, news that doesn't start a reply, sending through the phone.

## Tasks

- [x] **T1 Two linked Dev copies.** Chatterbox Dev on the MacBook is old (0.1.0) and not connected to the Studio's Dev today. Install the current branch on both and get them linked. *Accept:* the Studio's Dev window lists the MacBook's Dev threads. Doing this first shows early whether the trial in T6 is possible. *Done December 28:* see “Found while building”.
- [x] **T2 Outbox on the Studio.** Save, join per Space, expire, status, and the operations to collect and to answer. *Accept:* news survives a service restart; two for one Space are one entry; an ordinary agent connection is refused; an entry handed over but not answered is offered again. *Done December 28:* `scripts/test-main-news.sh`.
- [x] **T3 Collecting on the MacBook.** The connection, its main thread list, delivery with receipts, the limit of three, the safe wrapper. *Accept:* news reaches the current main thread within 5 seconds when connected; the same ID twice gives one message; a Space with no main thread is refused with that reason. *Done December 28:* `scripts/test-main-news.sh`; 0.4 s from command to delivered.
- [x] **T4 `tell --main`, agent instructions and the line in the agent's chat.** *Accept:* each of the three results prints and shows correctly; the line changes from waiting to delivered in place; refused news keeps its text and is mentioned once in the next run. *Done December 28:* `scripts/test-main-news.sh`, and the lines drawn on the Mac: `assets/main-thread-news/built-lines.png`.
- [x] **T5 Failure tests with two real services** joined by a connection that can be cut: before collection, after delivery but before the answer, during a restart of either side, with either side older, and after Start Fresh. *Accept:* every case ends with one message or a stated reason, never two and never none. *Done December 28:* `tests/main-news/services.py`.
- [x] **T6 Try it in Chatterbox Dev on both Macs,** with the sample Hub and a sample agent. Include quitting the MacBook's Dev service, sending news, and starting it again. **Gate: Shelby tries it.** *December 28:* installed on both Macs and run with a real agent; Shelby said ship.
- [x] **T7 Ship** to the Studio and MacBook together, with a changelog line. The phone needs nothing. **Gate: Shelby says ship.** *Done December 28: version 2026.12.28.4 installed on both Macs, services restarted and healthy, and the MacBook seen asking the Studio for news. The phone app went to TestFlight (build 202612281019). When both services restart together, the MacBook can reach the old Studio service first and then waits 10 minutes before asking again; it did, and connected by itself.*
- [ ] **T8 First real news.** Watch one real agent run deliver to a real main thread. Needs main threads marked first (T9 of `space-main-thread.md`).

Order: T1 to T8. The main thread change must ship before T7, or with it.

## Done when

1. A Hub agent's news reaches a main thread on the MacBook by itself. *Dev on both Macs (T6), then one real run (T8).*
2. News sent while the MacBook is away arrives once when it's back, as one message per Space. *T5 tests and T6.*
3. News that can't be delivered says why in the agent's chat and keeps its text. *T4 tests.*
4. The Studio can do nothing new on the MacBook except offer this news. *Tests that the MacBook's `ThreadReturn` still refuses every other operation.*

## Deliverables

| What | Ends as |
|---|---|
| Service, `tell` and instruction changes, with tests | Committed and pushed, Core first |
| Chatterbox Dev on both Macs | Installed at T1, updated at T6 |
| Real app on the Studio and MacBook | Installed after "ship" |

## Tests

- New `scripts/test-main-news.sh` for T2, T3 and T5: two services in throwaway folders, linked in `scripts/test-map.txt`.
- `scripts/test-space-main.sh` (one Mac stays the same), `scripts/test-studio-client.sh` and the `ThreadReturn` checks in `tests/fixtures/daemon-core.swift` (existing link unchanged), `scripts/test-agent-tools.sh`.
- The line in the agent's chat: a rendered picture compared with the target, and a look at it on the phone.
- `scripts/tests-for.sh --why`, then `--run --fail-fast`, for each task.

## Undoing it

- `scripts/rollback.sh` on either Mac, in any order. An older version ignores the outbox file, and `tell --main` goes back to refusing.
- No thread, Hub or agent record changes format, so no backup is needed. News still waiting stays readable in the outbox file and in the agent's chat.

## Found while building

- **The Dev copies weren't linked because a plain `install-dev.sh` on the Studio had dropped the setting that marks it as the Studio's** (December 19). The installer now always writes it there.
- **The MacBook's list of main threads can be 20 seconds old.** A thread marked in that time may be refused as "no main thread" until the next question.
- **A real agent did it in Dev, December 28:** a sample agent on the Studio sent one message, the MacBook's main thread took it and updated its `STATUS.md`. With the MacBook's Dev service stopped, the agent said it was waiting, and the news arrived by itself when the service started.

## Open questions (none blocking)

1. **Is 7 days right for waiting news?** Try it in T6; it's one number.
2. **Should small news skip the reply** and only be added to `STATUS.md`? It would use less of the plan. Better judged after a week of real news.

## Work preparation

- **Scope:** Shelby, December 28: a way for Hub agents on the Studio to send news to main threads on the MacBook. Plan only.
- **Mode:** `linear`. T2 to T5 share one small protocol, so splitting it would save little.
- **Model:** Claude Opus 5.6 (`claude-opus-5-6`), this session; effort setting not shown to it.
- **Now or later:** now (Shelby, December 28): T1 to T6.
- **Baseline:** `main`, parent `0724b32`, Core `af37621` (main threads shipped December 28).
- **Readiness:** pass · 2026-12-28 · R7 local plan, no issue (public repository) · no rules waived.
