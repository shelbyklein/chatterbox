#!/usr/bin/python3 -I
"""Production checks shared by install, ship, direct iOS installs and TestFlight.

prepare runs focused checks for changed inputs and returns the exact Git tree.
verify rechecks the tree and release ancestry immediately before delivery.
record remembers a successful mobile delivery across all local worktrees.
"""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MOBILE_REF = "refs/chatterbox/deployed/mobile"
# Group by behavior. A merge can contain the right ancestors and the wrong files.
CHECKS = {
    "mac": [
        ("seen-sync", ["Shared/CompanionAPI.swift", "Chatterbox/Engine/CompanionServer.swift",
                       "Chatterbox/Views/WindowToolbar.swift"], ["service reads new Hubs choice", "service follows Reset Icons"]),
        ("companion-pdf", ["Chatterbox/Engine/CompanionDocuments.swift", "Chatterbox/Engine/CompanionServer.swift",
                           "Shared/CompanionAPI.swift", "Shared/FilePaths.swift"], ["HTML, image and ZIP links"]),
    ],
    "mobile": [
        ("mobile-home-nav", ["ChatterboxMobile/" + name + ".swift" for name in
                             ("MobileNewChat", "ChatSettingsSheet", "ChatListView", "MobileHubsView",
                              "MobileDeskAgentsUI", "MobileStore")] + ["Shared/CompanionAPI.swift"],
         ["testNewChatMessage", "testNewChatProjectFailure", "testNewChatHubSpace", "testSyncedViewIcons"]),
        ("mobile-pdf", ["ChatterboxMobile/" + name + ".swift" for name in
                        ("MobilePDFViewer", "MobileStore", "ChatDetailView", "MobileAboutPanel")] +
                       ["Shared/CompanionAPI.swift", "Chatterbox/Views/MarkdownText.swift", "Shared/FilePaths.swift"],
         ["testFileLinks"]),
    ]
}


def git(*args, repo=ROOT):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def require_ancestor(repo, ancestor, tip):
    if subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor", ancestor, tip]).returncode:
        sys.exit(f"Release stopped. Reconcile {ancestor} into {repo.name} before shipping.")


def snapshot(platform):
    core = ROOT / "Core"
    pin = git("rev-parse", ":Core")
    if pin != git("rev-parse", "HEAD", repo=core):
        sys.exit("Release stopped. The staged Core reference differs from the Core checkout.")
    for repo in (ROOT, core):
        if git("for-each-ref", "--format=%(objectname)", "refs/remotes/origin/main", repo=repo):
            require_ancestor(repo, "origin/main", "HEAD")
        # ship.sh permits staged root changes. Core must already be committed.
        source = ["Chatterbox", "ChatterboxMobile", "ChatterboxDaemon", "ChatterboxHost",
                  "ChatterboxRuntime", "Shared", "ChatterboxWidget", "ChatterboxShare", "prompts", "relay",
                  "bin", "scripts", "tests", "project.yml", "Chatterbox.xcodeproj"]
        base = ["HEAD"] if repo == core else []
        changed = git("diff", "--name-only", *base, "--", *source, repo=repo)
        untracked = git("ls-files", "--others", "--exclude-standard", "--", *source, repo=repo)
        if changed or untracked:
            sys.exit(f"Release stopped. Uncommitted inputs in {repo}:\n{changed or untracked}")
    tree = git("write-tree")
    if platform == "mobile":
        if tree != git("rev-parse", "HEAD^{tree}"):
            sys.exit("Release stopped. Commit the mobile release before installing or uploading it.")
        if git("for-each-ref", "--format=%(objectname)", MOBILE_REF):
            require_ancestor(ROOT, MOBILE_REF, "HEAD")
            require_ancestor(core, git("rev-parse", MOBILE_REF + ":Core"), pin)
    return tree


def results_dir():
    return (ROOT / git("rev-parse", "--git-common-dir")).resolve() / "release-checks"


def run_check(suite, files, expected):
    script = ROOT / "scripts" / f"test-{suite}.sh"
    inputs = [Path(__file__).resolve(), script, ROOT / "project.yml", *(ROOT / "Core" / f for f in files)]
    inputs += sorted((ROOT / "tests" / suite).glob("*.swift"))
    inputs += sorted((ROOT / "tests" / suite).glob("*.py"))
    if suite.startswith("mobile-"):
        inputs.extend([ROOT / "ChatterboxMobile/ChatterboxMobileApp.swift", ROOT / "scripts/lib/mobile-test-project.sh"])
    digest = hashlib.sha256()
    for path in inputs:
        digest.update(str(path.relative_to(ROOT)).encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    folder = results_dir()
    folder.mkdir(parents=True, exist_ok=True)
    proof = folder / (suite + ".passed")
    if proof.is_file() and proof.read_text().strip() == digest.hexdigest():
        print("Verified unchanged inputs:", suite, file=sys.stderr)
        return
    command = [str(script)]
    env = os.environ.copy()
    if suite.startswith("mobile-"):
        command.append("duo")
        if suite == "mobile-home-nav":
            env["MOBILE_TEST_ONLY"] = ",".join("HomeNavTests/HomeNavTests/" + name for name in expected)
    print("Checking release:", suite, file=sys.stderr, flush=True)
    logs = ROOT / "build/test-logs"
    logs.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=logs, prefix="release-" + suite + "-", suffix=".log", delete=False) as log:
        result = subprocess.run(command, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
    output = Path(log.name).read_text(errors="replace")
    passed = [line for line in output.splitlines() if line.startswith("PASS") or
              (line.startswith("Test Case ") and " passed (" in line)]
    missing = [name for name in expected if not any(name in line for line in passed)]
    if result.returncode or missing:
        sys.exit(f"Release stopped. {suite} failed or omitted {missing}. See {log.name}")
    with tempfile.NamedTemporaryFile(mode="w", dir=folder, delete=False) as receipt:
        receipt.write(digest.hexdigest() + "\n")
    os.replace(receipt.name, proof)
    print(f"Passed {suite} ({log.name})", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=CHECKS)
    parser.add_argument("action", choices=["prepare", "verify", "record"])
    parser.add_argument("tree", nargs="?")
    args = parser.parse_args()
    if args.action != "record" and not any(os.environ.get(k) == "1" for k in ("CHATTERBOX_LOCAL_ONLY", "CHATTERBOX_SKIP_FETCH")):
        for cwd in (ROOT, ROOT / "Core"):
            subprocess.run(["git", "fetch", "--quiet", "origin", "main"], cwd=cwd)
    current = snapshot(args.platform)
    if args.action == "prepare":
        for suite, paths, expected in CHECKS[args.platform]:
            run_check(suite, paths, expected)
        if current != snapshot(args.platform):
            sys.exit("Release inputs changed during verification. Re-run the release.")
        print(current)
    elif current != args.tree:
        sys.exit("Release inputs changed during the build. Re-run the release.")
    elif args.action == "record":
        if args.platform != "mobile":
            parser.error("Only the mobile installer records a mobile release.")
        previous = git("for-each-ref", "--format=%(objectname)", MOBILE_REF)
        if previous:
            require_ancestor(ROOT, previous, "HEAD")
        git("update-ref", MOBILE_REF, "HEAD", previous or "0" * 40)


if __name__ == "__main__":
    main()
