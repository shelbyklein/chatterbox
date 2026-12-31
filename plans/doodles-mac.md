# Doodles on the Mac

`local:` plan (`plans/doodles-mac.md`), following `plans/reports.md`. The repository is public, so it names no real Spaces, pages or clients, and has no GitHub issue. **Status: shipped December 30 as 2026.12.30.6.**

## Summary

The phone has a Doodles page; the Mac apps don't. This adds one to the Mac window: every page your agents made, on **both** Macs, as cards with pictures of the pages, by Space. A doodle opens in the window with its versions, and with its chat in the corner to ask for changes.

## Problem

Today (code read December 30, `95897ae`):

- Each Mac's service already keeps the doodles and their versions (`ReportLibrary`), but only answers the phone (`CompanionServer`, `/v1/reports`). The window has no way to ask for them.
- On the Mac a page shows only inside the reply that made it (`HTMLPreview`), so finding an old one means finding its chat.
- Doodles are kept where they were made: 32 on the MacBook and 3 on the Studio on the day this shipped. A page showing one Mac's doodles would be nearly empty on the Studio.

## What it looks like

Sample data; source `assets/doodles-mac/target.html`:

![Target: the page, and one open with its chat](assets/doodles-mac/target.png)

## Decisions

### The page

1. **Where:** a squiggle button in the window's toolbar beside Automations and Browser, and ⌘5 (free today). It takes the chat's place and the sidebar stays, as Agent Browser does.
2. **Cards, not rows.** The Mac has the room, and doodles are easier to recognize by sight than by name. Pinned first, then by Space, or newest first; search over title, file, Space and chat, as on the phone.
3. **Both Macs in one list,** each card saying which Mac it's on. If the other Mac can't be reached, its doodles stay listed from the last time, and the ones saved here still open.
4. **Right-click a card:** Pin, Open Chat, Show in Finder (this Mac's), Remove from Doodles. Remove asks first, since its saved versions are deleted; the file itself is never touched.
5. **A blue dot** for new or changed ones, by the phone's rule. What you've opened is remembered on each device separately.

### One open

6. **In the window,** with Doodles (back), the versions, Pin, Share and a ••• menu: Open Chat, Open in Browser, Show in Finder, Publish Link (the existing `snippet` choices).
7. **It shows the kept copy,** the same one the phone gets, so versions work and it opens after its files have moved.
8. **Its chat floats in the corner** (`FloatingChat`, as for pinned websites), folded to start with. When a reply changes the doodle, the page moves to the new version by itself. If an older version is open it stays, and says a newer one exists.
9. **A doodle from the other Mac** has Open Chat, which goes to that thread the way the sidebar does, but no floating chat: that view only takes this Mac's chats.
10. **Private by default.** Cookies and storage aren't kept or shared with pinned sites; web links open in the browser. Only Publish Link puts anything online.
11. **From a chat:** the page preview in a reply gets an Open in Doodles button. The live preview stays.

### Pictures

12. The window draws each card's picture from the kept copy, one at a time, only for cards on screen, and saves it by version. A page that won't draw in 5 seconds shows the squiggle. Pages run their own scripts, so nothing is drawn while the Mac is Busy or Overloaded.

### Between the Macs

13. **The window asks its own service** through new operations that only the signed window may use: list, page, change (pin, remove).
14. **For the other Mac it uses the connection that's already there,** in both directions: `StudioLink` from the MacBook, `ThreadReturn` from the Studio. No new ports, logins or keys.
15. **Pages travel in pieces of 1 MB.** That connection carries one request at a time and refuses anything over 16 MB, and a page can be 30 MB. Pieces let thread updates through in between. The largest kept page today is 4 MB; most are about 45 KB.
16. **This widens what the Studio's window may do on the MacBook,** from reading and messaging threads to also reading doodles, and pinning or removing them. It can only name a doodle by its ID, never a file path. Agents get none of it.
17. **Saved copies of the other Mac's doodles:** opened and pinned ones, 300 MB, the ones opened longest ago go first. Kept apart from this Mac's own library.
18. **With an older version on the other Mac,** its doodles are left out with a line saying it needs the update.

## Won't change

- The phone's Doodles, its routes, and how pages are found and kept.
- Reply previews other than the added button; pinned websites; Agent Browser.
- What agents can do.

Not in this plan: better names for pages without a title (it would help the phone too, so it's its own change), editing, comments on a page, folders or tags, one shared "opened" mark for all devices, copying doodles between Macs for good.

## Tasks

- [x] **T1 Pictures first.** Prove that pages can be drawn without being on screen, including a game and a page with large photos. *Accept:* 30 real pages drawn one at a time, the window stays responsive, and nothing keeps running afterwards. If it doesn't hold up, cards use the page's first picture or the squiggle.
- [x] **T2 The service.** List, page in pieces, change, and a notice when the list changes. *Accept:* only the signed window is answered; a 30 MB page arrives whole; pins made on the phone show in the window.
- [x] **T3 The page:** cards, sections, search, order, pin, remove, toolbar button and ⌘5. *Accept:* matches the target in light and dark, in a narrow window, and with none, one and 200 doodles.
- [x] **T4 One open:** versions, Share, ••• menu, floating chat, following new versions. *Accept:* a reply that changes the page moves it to the new version; web links leave the page alone.
- [x] **T5 The other Mac,** both directions, with saved copies. *Accept:* the Studio lists and opens the MacBook's; with the MacBook asleep, an opened one still opens; everything else `ThreadReturn` refuses today is still refused; thread updates keep arriving while a large page is sent.
- [x] **T6 Open in Doodles** from a reply's preview.
- [x] **T7 Chatterbox Dev on both Macs,** with the sample doodles there plus a game and a larger page. **Gate: Shelby tries it.** Installed December 30: each Mac lists the other's, and a pinned page came across whole each way (1 MB and 4 MB).
- [x] **T8 Ship** to both Macs with a changelog line; the phone gets the same version number. **Gate: Shelby says ship.** Shipped as 2026.12.30.6 on December 30.

Order: T1 and T2, then T3 to T6, T7, T8. T1 to T4 work on one Mac alone, so they could go to Dev first if the look needs a round of changes.

## Done when

1. Either Mac shows every doodle from both, and opens it. *T5 tests; T7 on both Macs.*
2. A doodle found by its picture is open in two clicks from any chat. *T7.*
3. Asking its chat for a change shows the new version without leaving the page. *T4 test; T7 with a real reply.*
4. Nothing goes online without Publish Link, and agents have nothing new. *T2 and T5 tests.*

## Tests

- `scripts/test-reports.sh` extended for T2; new `scripts/test-mac-doodles.sh` for the page, one open, and two services joined by the link; both in `scripts/test-map.txt`.
- `scripts/test-studio-client.sh` and the `ThreadReturn` checks in `tests/fixtures/daemon-core.swift` (existing link unchanged).
- Rendered pictures of T3 and T4 beside the target.

## Risks

- **Drawing pages off screen** may come out blank or be slow. That's why it's first.
- **The link is shared with thread updates.** Pieces keep it moving; T5 measures it.
- **Removing works on the other Mac too,** and its versions can't be brought back. The question names the Mac.

## Undoing it

`scripts/rollback.sh` on either Mac, in any order. The library's format doesn't change, and an older version ignores the saved copies and pictures.
