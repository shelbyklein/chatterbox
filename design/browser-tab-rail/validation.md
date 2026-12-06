# Mobile browser vertical tabs

The native fixture opens Projects -> Connection -> Agent Browser. It selects the second tab, verifies its Selected accessibility value and returned URL, expands the rail, closes the first tab, then creates a new tab; the fixture records exactly selectTab(tab-two), closeTab(tab-one), newTab. No real websites, sign-ins or browser profiles are touched.

`browser-tab-rail-test-menu` exit0: one focused HomeNavTests/testBrowserVerticalTabs test passed on the closed iPhone Duo simulator/iOS27.1. Captures browser-tabs-compact.png, browser-tabs-expanded.png and browser-tabs-created.png were inspected together in one visual pass. The fixture intentionally returns no page frame (204), so the page area says Connecting; this verifies tab controls/layout/actions, not web rendering. Expanded names, close targets, selected highlight and New Tab fit. On narrow widths the expanded list overlays the page and selection dismisses it. The wide inline branch and real unfolded keyboard/hinge layout still need physical acceptance.

The first deeplink-based setup did not open the browser (the hierarchy remained Projects); it failed before testing the rail. Switching the test to the actual menu entry passed. The custom URL route failure is not diagnosed or claimed fixed. No full navigation suite was run.

The affected Release phone build `browser-tab-rail-build` also passed. Source membership, whitespace, Python fixture syntax and the layout detector passed. Existing build warnings/nonfatal cache diagnostics remain.

Concurrency: another agent is fixing tab-switch transport while this feature is built. It added optimistic tab selection, frame tagging, backend changes and helper methods in this same view. Core66663e2 stages only this task's rail/layout and changelog, preserving the other agent's unfinished changes unstaged. The native integration check ran against the combined working source. Transport changes are not this task's commit or verification claim. Parent's unrelated bin/agent-browser edit and seven old screenshots remain untouched. Actual final phone delivery follows; issue76 stays open for physical acceptance.


Real install: `browser-tab-rail-install` exit0 reported Installed and opened on Shelby's Duo; strict signature passed. Phone binary includes the rail and the concurrently developed tab-switch helper/transport changes that were present in the passing native test; their source remains owned by the other agent and uncommitted here. UI commit66663e2, parent0772c29. No Mac/service update or TestFlight from this task; backend delivery belongs to the other agent. Read-only tidy exit0, no cleanup applied. Full unfolded/hinge acceptance still pending; issue76 remains open. No work threads created.
