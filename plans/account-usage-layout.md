<!-- account-usage-layout-2026-12-05 -->
# Account Usage: full-width accounts, paired usage windows

The Mac Account Usage popover wastes its right half: its outer adaptive grid places each sole account in one of two slots, while usage windows stack within that half-width card. Shelby requested one outer column and two inner columns. Preserve the existing native style, quota values, account order, refresh and routing behavior; phone UI, provider collection and storage are out of scope.

[Before](../design/account-usage-layout/before.png). Target:
```
Claude
[ account name                                  Primary ]
[ Available                                             ]
[ 5-hour window              | 7-day window              ]
[ bar + remaining + reset    | bar + remaining + reset   ]
Codex
[ account / single window fills the card                 ]
```

## Work preparation
Explicit layout request authorizes implementation now; standing repo approval covers real Mac delivery after visual verification. Linear: this session handles the coupled grid change; exact model/effort unavailable. R1–R13 pass; no blocking questions. Same visual hierarchy/spacing/style, with account identity first, then paired window details. Preserve seven unrelated screenshot edits. Tracking: [issue74](https://github.com/shelbyklein/chatterbox/issues/74).

## Success and delivery
Full-width accounts stack vertically in the toolbar popover and Mac Settings usage view. Multiple windows use two equal inner columns where room permits; single-window accounts use full width. Build/render at popover and narrow widths, visually inspect once (at most two passes), commit/push Core then parent, and install/reopen real Mac. App-only; no service restart or phone install. Rollback: scripts/rollback.sh keeps/restores the replaced app; no data change.

- [x] UL1 Change layout/changelog and inspect the native render: full-width account name, paired windows, all bars/reset text visible, no overflow. Verify with scripts/test-proxy-quota.sh plus affected Mac build; no simulator or full suite for layout-only work.
- [ ] UL2 Commit/push, install real Mac with scripts/install.sh, report actual reopen separately; retain screenshots and leave issue open for acceptance.
