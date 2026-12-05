# Account Usage layout verification

Mac-only layout refinement. Before: the outer adaptive grid reserved two account columns, putting each primary account in half the popover. After: full-width direct accounts and a vertical rollover stack; usage windows inside each card use two equal columns, a single full-width column for one window, and a one-column fallback below 456pt of inner space. Collection, values, routing, ordering, refresh, iOS and saved data are unchanged.

First native ImageRenderer pass (`account-usage-layout` exit0) at580pt: account identity fits on one line, both Claude and Gemini cards span the content, their two windows have visible labels/bars/reset text. Inspected screenshot: popover.png. The real ProxyQuotaView is rendered, not a reconstructed mockup. Final render fixture adds a single-window Codex card and checks420/580/800pt widths. Native screenshots and final build/install results follow.

Source membership, whitespace checks and the layout detector passed (no findings). Tests match a visual-only change: native render plus affected Mac build; no phone, navigation or release suite. Seven pre-existing unrelated screenshot edits remain untouched.

Final native render run `account-usage-layout-final` exit0:580pt (1160×1331),420pt (840×1547),800pt (1600×1305). Second and final batched visual pass inspected all three. Popover/wide captures show full-width Claude/Codex/Gemini cards, two windows per inner row, and a single Codex window spanning its card. Narrow capture confirms the one-column fallback without clipping. Native colors, fonts, borders and 12/16pt spacing are preserved. No follow-up styling changes were needed. Images: popover.png, narrow.png, wide.png.

Live app automation was unavailable (`bootstrapTimedOut` before reading the window), so these are native render checks, not a live popover interaction claim. Build and installation evidence follow.

Mac Release and Debug build run `account-usage-mac-build` completed exit0, strict signature verification passed. Existing compiler warnings and nonfatal cache diagnostics were emitted; no green full-suite claim. Source checks passed. Installation pending.
