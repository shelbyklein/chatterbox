<!-- browser-tab-rail-2026-12-06 -->
# Visible left-hand tabs in mobile Agent Browser

The current mobile browser hides tabs behind a small numbered top-bar button and sheet, which Shelby could not initially find. Add a visible left tab rail inspired by vertical browser tabs, preserving Chatterbox's native style. Compact rail is the default (preference question offered); expand for titles and close actions, highlight the selected tab, and keep New Tab visible. On narrow widths expansion overlays the page; on the open Duo it shares page width. The rail belongs only beside the page, above the keyboard/trackpad. Existing selectTab/newTab/closeTab actions and browser session ownership remain unchanged.

Target sketch:
```
[navigation + address bar                        ]
[expand | page                                  ]
[ tab A |                                       ]
[ tab B |                                       ]
[   +   |                                       ]
[keyboard + trackpad, unchanged                  ]
```
Current source: Core/ChatterboxMobile/MobileAgentBrowserView.swift, showingTabs/tabsSheet. No new backend/API/data changes, no favicon requests or change to shared sign-in state. Existing unrelated bin/agent-browser and seven screenshot modifications stay untouched.

## Preparation
User asked to implement visible left tabs; routine UX choices within that request. Optional preference offered; proceed compact expandable rail unless corrected. Linear, current session; exact model/effort unavailable. R1-R13 pass, no blocking questions. Tracking: [issue76](https://github.com/shelbyklein/chatterbox/issues/76). Straight-to-real phone delivery under standing approval after focused verification. Rollback: revert this source change and rebuild phone; pairing and browser state preserved.

- [x] TR1 Implement rail, active highlight, expansion, selection, new/close tab using existing actions. Acceptance: compact/expanded/narrow layouts expose discoverable actions; opening another tab resets stale page frame. Add today's changelog.
- [x] TR2 Add/run a named native UI regression via test-mobile-home-nav.sh duo (not the entire suite). Fixture-only browser responses verify selecting/new/closing tabs; capture/inspect native screenshots. Preserve backend isolation.
- [x] TR3 Commit/push, install real Duo and record actual delivery/visual coverage separately. No Mac/service restart or TestFlight. Keep issue open for physical acceptance.


## Delivered
UI Core66663e2 / parent0772c29 committed and pushed. One focused native test passed through Projects -> Connection -> Agent Browser (`browser-tab-rail-test-menu` exit0); compact/expanded/created captures inspected. The earlier deeplink setup did not open the browser and remains undiagnosed; no claim that route was repaired. Closed Duo simulator checked; full unfolded/hinge layout remains pending physical acceptance.

Real `browser-tab-rail-install` exit0: Installed and opened on Shelby's Duo; strict signature passed. This build also contains the other agent's completed-but-uncommitted optimistic tab selection/frame transport changes used in the passing native integration check. Those changes remain owned/unstaged by that agent; only our rail/changelog was committed via a scoped index patch. No Mac/service restart or TestFlight for this UI task; that agent handles its separate backend delivery. Read-only tidy exit0, no cleanup applied. No work threads created. Keep issue76 open for physical acceptance.
