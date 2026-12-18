# Working in this repository

Instructions for any agent (Claude, Codex) working on Chatterbox. Several agents work here at
once, and Chatterbox runs the chats they work in, so leftovers and blind restarts hurt other work.

## Chatterbox Dev: where new work is tried

Chatterbox Dev is a second, separate copy that runs beside the real app (plans/dev-environment.md):
`/Applications/Chatterbox Dev.app`, its own service `chatterboxd-dev` (LaunchAgent
`com.shelbyklein.chatterboxd.dev`), host, data (`~/Library/Application Support/Chatterbox Dev`),
Studios (`~/Chatterbox Dev/Studios`), ports (phone 47421, Bonjour `_chatterbox-dev._tcp`, connector
47431 on this Mac only) and iPhone app (Chatterbox Dev, no widget). Its identities are all in
`Core/Shared/Flavor.swift`; the build configuration `Dev` makes it.

- **Finished work goes straight to the real app (Shelby, November 13).** The app is only
  Shelby's, and Dev-then-ship doubled every delivery. Once a change's tests pass (below), commit
  it and install it for real: `scripts/install.sh` + `scripts/restart-service.sh` on the Mac
  (only when the Mac app or service changed), `scripts/install-phone.sh "Shelby's Duo"` for the
  phone. Say what was installed. A bad Mac install is undone with `scripts/rollback.sh`.
- **Dev is for risky changes, new features/UI screens, and on request (updated December 11).**
  Use Chatterbox Dev first when a change introduces a new feature or UI screen that Shelby will
  want to poke around and iterate on (seed realistic sample data/threads in Dev when the screen
  depends on live data, and stay in Dev through the polish loop so the real window isn't
  disrupted), when a change touches the service's saved data or its protocol with the hosts or
  the phone, when it can't be tested and a mistake would break every chat, or when Shelby asks.
  Small, one-shot fixes and tweaks still go straight to the real app. `scripts/install-dev.sh`
  builds this checkout, replaces only Chatterbox Dev, restarts only Dev's service (after its
  replies finish; `--now` doesn't wait) and reopens only Dev's app
  (`scripts/restart-service.sh --dev` restarts Dev's service alone; on the phone,
  `scripts/install-phone.sh --dev "Shelby's Duo"`). Say why it went to Dev, and end the reply
  with a Ship button:

  ````
  ```actions
  Ship to the real app | ship
  ```
  ````

  A button only sends text; tapping Ship is Shelby saying ship.
- **Every shipped change gets a changelog line (Shelby, November 13).** Add one plain-language
  line per user-visible change to today's day in `Core/Shared/Changelog.swift` (newest day
  first; a new day goes on top), in the same commit as the change. It's what Settings → What's
  New shows on the Mac and the phone, and the note after an update. Write it for Shelby: what
  she'll notice and where, no code names. Internal tooling and tests don't get one.
- **After a ship, clear the work threads it delivered:** `work done <id>` (or `work done --ready`)
  from their front thread, so their tasks leave the Desk's Ready column. Tooling that doesn't ship
  is marked done once it's on main.
- Dev never touches the real app, service, data, ports, pairings or `~/.local/bin` links. Keep it
  that way: a new identity (path, port, id, label, Keychain name) goes in `Flavor.swift` with a
  value for each copy, and `scripts/test-flavor.sh` checks the real ones haven't moved.

## Build and test hygiene

- **Builds go in these folders only**, one build each, reused run to run:
  - `build/DerivedData`: the Mac app, service and host (`install.sh`, `ship.sh`, Mac tests)
  - `build/DerivedDataMobile`: iPhone/iPad device builds
  - `build/DerivedData-MobileTests`: simulator tests
  - `build/runtime`: the service built by `scripts/build-chatterbox-daemon.sh`
  - `build/TestFlight`: the newest TestFlight archive (`scripts/testflight.sh`)
  - `build/DerivedData-Dev`: Chatterbox Dev on the Mac (`install-dev.sh`)
  - `build/DerivedDataMobile-Dev`: Chatterbox Dev on the phone (`install-phone.sh --dev`)

  Never build into `/tmp` or a per-run folder. Each extra build leaves a full app copy that macOS
  then offers as Chatterbox.
- **A few builds at a time, across every worktree, as the Mac's pressure allows.**
  `scripts/lib/build-lock.sh` (sourced by the build scripts and, through `test-hygiene.sh`, by
  every test) makes `xcodebuild`, `swiftc` and `swift build`/`test` wait for a shared slot in
  `~/Library/Caches/Chatterbox/build-lock`, printing "waiting for another build (pid N, worktree
  X)". The slot count follows the service's pressure level (`pressure.json`): 2 at OK, 1 at Busy,
  none new at Overloaded (running builds finish); 1 when there's no current reading. Builds share
  a capped core budget so live chats and the Mac UI stay responsive: half the cores at OK (8 on
  16 cores: 8 alone, 4 each for two builds) and a quarter at Busy (4 on 16 cores), floor 2.
  Unbounded builds plus simulator suites once took the Mac to a load average of 120.
  `CHATTERBOX_BUILD_SLOTS=N` overrides the count (not Overloaded's hold);
  `CHATTERBOX_BUILD_JOBS=N` sets `-jobs`/`-j`. A build run by hand should go through the lock too:
  `source scripts/lib/build-lock.sh` first.
- **New worktrees start warm.** `git worktree add` (yours, or a work thread's) runs
  `scripts/warm-worktree.sh` through a post-checkout hook in the shared `.git/hooks`: it clones
  the main checkout's build folders (the list above, minus TestFlight) into the new worktree
  copy-on-write, in seconds and with no extra disk, leaving app bundles, logs and per-run folders
  behind. A worktree made another way (`--no-checkout`, a fresh clone) runs
  `scripts/warm-worktree.sh` once before its first build; `--install-hook` puts the hook back.
  Never copy build folders with plain `cp`/`rsync` (full copies, app bundles included).
- **Compiles are shared between checkouts.** The build lock's `xcodebuild` turns on Xcode's
  compilation cache in `~/Library/Caches/Chatterbox/CompilationCache` with paths mapped, so a
  compile any checkout already did (same sources, same flags) is replayed, not redone. A new
  worktree's first Mac Debug build went from 49 s to 11 s, iOS Release from 85 s to 7 s (warm
  start plus cache; a module whose sources differ still recompiles). `CHATTERBOX_COMPILE_CACHE=0`
  builds without it. Run `xcodebuild` by hand only after `source scripts/lib/build-lock.sh`,
  or you miss the cache as well as the lock.
- **Offloading heavy builds, simulator suites, and releases to Mac Studio (`--studio`).**
  Shelby's M5 Max Mac Studio (`mac-studio`, 18 cores, 36 GB RAM) is set up as a remote builder
  in `~/Vibes/Chatterbox-builder` with its own dedicated build signing keychain
  (`chatterbox-build.keychain-db`, provisioned once via `scripts/studio-setup-signing.sh`) and
  ASC API keys. Check readiness anytime with `scripts/studio-run.sh --doctor`.
  - **Prefer `--studio` when on home LAN for heavy work:** full or multi-suite simulator runs
    (`scripts/tests-for.sh --studio --run --fail-fast`, or detached with
    `scripts/tests-for.sh --studio --detach NAME --run --all`), TestFlight builds/uploads
    (`scripts/testflight.sh --studio`, detached by default with live tail and automatic receipt +
    `MOBILE_REF` sync), Duo installs (`scripts/install-phone.sh --studio [--dev] "Shelby's Duo"`
    — installs directly if paired on Studio, else streams the signed `.app` back to MacBook),
    WMO/clean Mac builds (`scripts/install.sh --studio` / `scripts/install-dev.sh --studio`),
    and **dual-Mac single-compile ships** (`scripts/install.sh --studio --also-studio` or
    `scripts/install-dev.sh --studio --also-studio`, which compiles once on M5 Max, updates
    Studio atomically, and streams the exact same verified bundle back to MacBook).
  - **Stay local** for quick single-file incremental Mac builds or whenever away from home LAN
    (all `--studio` commands fast-fail in 3 s with exit 69 when `mac-studio` is unreachable).
  - **36 GB RAM & safety rules:** `scripts/studio-run.sh` defaults to `CHATTERBOX_SIM_SLOTS=1`
    on Studio, strips `CHATTERBOX_*` daemon env vars, serializes concurrent worktrees via
    `~/Library/Caches/Chatterbox/remote-builder.lock`, respects Studio's `pressure.json`, and
    re-verifies `codesign --verify --deep --strict`, Team `9F3MKVW9C5`, `ChatterboxFlavor`,
    `mac_check_no_overwrite`, and `check-release.py` before installing copied-back bundles
    (keeping rollback zips in `build/previous/` on both Macs).
- **C and C++ builds go through ccache**, in any project on this Mac: every zsh (so every agent
  shell) gets `CMAKE_C_COMPILER_LAUNCHER`/`CMAKE_CXX_COMPILER_LAUNCHER=ccache` and
  `CCACHE_DIR=~/Library/Caches/ccache` (20 GB) from `~/.zshenv` (`scripts/setup-ccache.sh`).
  CMake reads them when it first configures a build folder; one configured before needs one
  reconfigure. `ccache -s` shows hits.
- **The service holds Chatterbox's work back when the Mac is under pressure**
  (plans/mac-pressure.md). Since November 9 only a truly critical Mac counts: Overloaded once
  CPU or memory use stays over 95% for 2 minutes (Settings → Background service); Busy is off
  by default, and load, swap and temperature no longer decide. At Busy builds go one at a time (three at OK) and new work threads wait to start; at
  Overloaded new builds wait ("waiting: the Mac is overloaded (…)") and work threads don't start
  their next turn. Agents run at nice +10 with build caps (`CMAKE_BUILD_PARALLEL_LEVEL`,
  `MAKEFLAGS`, `CARGO_BUILD_JOBS`) in their environment, in any project. Don't work around it;
  `CHATTERBOX_BUILD_IGNORE_PRESSURE=1` only when Shelby asks.
- **Simulators: a simulator slot and a device per run, shut down when the run ends.** Phone
  suites build with `xcodebuild build-for-testing -testProductsPath "$artifacts/…"` under the
  build slot, then call `test_simulator iphone|duo` (test-hygiene.sh; iPhone and Mac only, no
  iPad runs) and run `xcodebuild test-without-building -testProductsPath …`, which takes no
  build slot. Booting takes a simulator slot (`scripts/lib/sim-lock.sh`,
  `~/Library/Caches/Chatterbox/simulator-lock`): two runs at once (`CHATTERBOX_SIM_SLOTS=N`),
  one while the Mac is busy and none new while it's overloaded (pressure.json), with the same
  dead-owner takeover and "waiting for a simulator slot (pid N, worktree X)" line as builds. The slot picks the device, "Chatterbox test iPhone 26.2" for slot 1 and "… 26.2 #2"
  for slot 2, reused run after run and shut down (not deleted) on every way out, a SIGKILL
  included (a watcher process). Build before booting, never the other way round, so no run
  holds a device while it waits to build. Booted devices are on record in
  `~/Library/Caches/Chatterbox/simulators/<udid>`; `scripts/tidy.sh --simulators` shuts down the
  ones whose run is gone and stops runtime processes of devices that aren't booted. The service
  also shuts down any booted simulator on the Mac that nothing has used for 30 minutes
  (Settings → Background service; `SimulatorSweeper`), never one on record.
- **Test ports: one per run.** Fixture servers (`tests/mobile-*/server.py`) bind port 0 and
  report the port they got; scripts start them with `start_test_server LOG CMD…`
  (test-hygiene.sh), which exports `CHATTERBOX_TEST_PORT` and `TEST_RUNNER_CHATTERBOX_TEST_PORT`
  (xcodebuild hands `TEST_RUNNER_*` to the XCUITests, which pass it to the app as
  `fixturePort`). Engine tests that serve the companion take `CHATTERBOX_COMPANION_PORT=$(free_port)`.
  Never hard-code a test port: two worktrees run the same suite at once.
- **Test scripts clean up after themselves.** Every `scripts/test-*.sh` starts with
  `source "$(dirname "$0")/lib/test-hygiene.sh"`; new ones must too. On exit it stops what the run
  started and deletes app bundles in its temp folders, keeping logs and screenshots.
  `KEEP_TEST_BUILDS=1` keeps the builds for debugging.
- **Tests match the change; the full suite only on a schedule or on request (Shelby, November 11).**
  Run the tests covering each change before installing it, using `scripts/tests-for.sh --why`
  and `scripts/tests-for.sh --run --fail-fast FILE…`. With no files it compares the current
  checkout with origin/main, including Core and uncommitted/new files. When work is already
  committed/pushed, use `--since BASE` with the parent commit before the change or batch:
  `scripts/tests-for.sh --run --fail-fast --since BASE`. It follows that commit's Core gitlink,
  so a clean pushed checkout cannot hide committed Core changes. Record the baseline and results.
  Weigh the tests by the change:
  - *Look or wording only* (a symbol, text, color, spacing, no logic): a build of the affected
    platform plus a look at it (a screenshot or a render test's image). No simulator suites.
  - *Behavior*: the focused tests from `tests-for.sh`, including UI/gesture/rendered checks for
    affected mobile views; don't swap those for a compile or a smaller test.
  - *A small phone change* runs only the tests of the screen it touches, not a whole phone
    suite (the navigation suite is 53 tests, 25 minutes): pick them by name with
    `MOBILE_TEST_ONLY="HomeNavTests/HomeNavTests/testA,…" scripts/test-mobile-home-nav.sh iphone`
    (`MOBILE_SCROLL_ONLY=testA` for the scroll suite). The whole suite runs for a broad change
    (navigation, the store, shared rows) or when Shelby asks. Say which tests ran.
  `scripts/test-map.txt` adds links the selector cannot infer; add one when coverage is missed.
  **Shipping takes the focused tests of what's in it, not the full suite.** Run the full suite
  (`scripts/tests-for.sh --run --all`, which keeps going past failures) only when Shelby asks
  or on a schedule she set; start it with `scripts/detach.sh` so it outlives the session.
  `scripts/known-flaky.txt` lists tests that fail intermittently for a known reason: they're
  still run and reported ("known flaky"), but don't stop `--fail-fast` or fail the run. Add a
  line only for a diagnosed intermittent failure, with why; remove it once fixed.
  Logs are in `build/test-logs`. A fail-fast run reports passed, failed, known-flaky and not-run
  counts; unrun tests are unverified. Disclose failures and incomplete coverage when reporting
  a ship; never call that green. A bad ship is undone with `scripts/rollback.sh` (below).
- **Never stop a process blind.** An idle-looking host can be carrying live chats. Use `safe_stop`
  from `scripts/lib/safe-stop.sh`, which refuses when Claude or Codex work runs under the process.
  Never kill `chatterboxd` or `ChatterboxHost` directly.
- **Restart the service only with `scripts/restart-service.sh`.** By default it restarts
  between turns: as soon as no reply has produced anything for 3 s (the agents live in the
  hosts, which the service reattaches to; replies carry on), 20 minutes at the latest; the rule
  that fired is in the report. `--now` doesn't wait, `--app` reopens the app too. It replaces any
  restart already queued, and reports to
  `~/Library/Application Support/Chatterbox/Diagnostics/service-restart.txt`.
  Restarts with `--now` while replies run need the user's go-ahead. `--dev` restarts Chatterbox Dev's
  service instead (report in `Application Support/Chatterbox Dev/Diagnostics`).
- **Install only with `scripts/install.sh` / `scripts/ship.sh` (the real app) or
  `scripts/install-dev.sh` (Dev).** Never `open` either app
  from an agent shell: it would inherit the service's `CHATTERBOX_*` variables.
- **Every real install keeps the app it replaced** (zipped in `build/previous`, with its commit).
  `scripts/rollback.sh` puts it back and queues the real service's restart (the service is inside
  the app); run again, it goes forward. `scripts/rollback.sh --show` says what's installed and kept.
- **Long runs go through `scripts/detach.sh NAME CMD…`** (full suites, freeze hunts, anything
  over a few minutes): it runs in its own session, so it survives the agent session ending, and
  writes `build/runs/NAME.log` and `NAME.status` ("exit N" when done). Wait on the status file.
- **Phone UI tests have a time limit:** `xcodebuild test-without-building` runs (build-lock.sh)
  give each test 180 s (`CHATTERBOX_TEST_ALLOWANCE=N`), so a hung app fails in about 3 minutes.
  A test that's long by design sets its own `executionTimeAllowance` (up to 600 s), with why.
- **Routine delivery has standing approval (Shelby, October 10, 2026; updated December 11).**
  After requested work is verified, install it (the real app, as above; Dev for a risky change)
  and queue any needed service restart with the default idle-wait behavior. Build only the platforms
  affected by the change; Mac-only work does not need an iOS build.
  For phone changes, prefer a direct install while Shelby's paired phone is reachable at home:
  `scripts/install-phone.sh "Shelby's Duo"` (`--dev` for a change being tried in Dev). If
  `"Shelby's Duo"` is not reachable on the network, assume it needs to go to TestFlight and
  upload using `scripts/testflight.sh` (existing internal TestFlight group).
  Give a brief heads-up before the Mac app reopens and report Mac installation, service status
  and actual phone installation / TestFlight upload separately; distinguish installed from merely built.
  This does not authorize interrupting active replies, stopping agent hosts, expanding tester
  access, or publishing to the App Store; those still need explicit approval. A later request
  to hold installation or delivery takes precedence.
- **New source files need the project regenerated.** After adding a file to `Core/` or any
  target, run `xcodegen generate` and commit `Chatterbox.xcodeproj`. `ship.sh` runs
  `scripts/check-sources.sh`, which stops when the project is out of date or a hand-written
  source list names a missing or duplicate file.
- **Commit as you go.** When a task is done and verified, commit and push it before starting the
  next, so finished work never waits for another session to sweep it up. Don't commit another
  session's unfinished work.
- **Remove your scratch.** Temporary worktrees and clones (under `/tmp`) go when you're done with
  them.
- **Tidy at the end of a session.** `scripts/tidy.sh` reports leftover test processes, temp and
  build folders, app copies, test simulators and queued restarts; `scripts/tidy.sh --apply`
  removes them after the user's OK. `/dev-sync` runs it as part of reconciling.
