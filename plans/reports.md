# Reports on the phone

`local:` plan (`plans/reports.md`). The repository is public, so it names no real Spaces, clients or pages, and has no GitHub issue.

Called **Doodles** in the app since 2026.12.30.5 (it holds any page, not only reports); the code, routes and folders keep the name reports.

## Summary

Pages agents make (reports, mockups, dashboards) behave like artifacts, privately: a card in the chat, full screen on a tap, and a Reports page listing them all. The Mac keeps the versions; the phone keeps what was opened. Nothing is published or leaves the user's own devices.

## Step 1: pages arrive complete (shipped December 30, 2026.12.30.3)

A page fetched by the phone used to arrive alone, without the pictures, styles, fonts and scripts next to it. `PagePacker` folds them in as it's sent (pictures resized; 15 MB a file, 30 MB a page).

## Step 2: Reports (shipped December 30, 2026.12.30.4)

**On the Mac**, `ReportLibrary` (`Application Support/Chatterbox/Reports`):

- As a turn that wrote or linked a page ends, a packed copy is kept. A changed page is the next version; the same content isn't.
- Ten versions a report, 1 GB in all. Files a project tracks in git, templates and packages aren't reports.
- Pages from earlier chats are added once, as they are now.
- Removing a report deletes the copies here, never the page, and it doesn't come back.
- `GET /v1/reports`, `POST /v1/reports/<id>` (pin, remove), `GET /v1/reports/<id>/page?version=N`.

**On the phone**, `MobileReports.swift`:

- Reports, in the list's ⋯ menu: pinned first, then by Space (or newest first), search, every paired Mac together.
- A report full screen: scroll, zoom, links inside the page, web links in Safari, versions, Pin, Open Chat, Share as one file.
- Opened reports stay on the device (300 MB; the ones opened longest ago go first, pinned ones stay and are fetched ahead).
- In a chat, a page is a card with its top showing.

## Limits

- A page that loads data from a server it needs running shows only what's in the file.
- Pages written on a Mac without this version open as before, without versions.
- The Mac app has no Doodles page yet: planned in `plans/doodles-mac.md`.

## Checks

`scripts/test-reports.sh` (library and routes), `scripts/test-page-packer.sh`, and `testReports` and `testReportCard` in `scripts/test-mobile-home-nav.sh` (iPhone and Duo).
