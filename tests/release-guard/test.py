"""Exercise the production gate against disposable repositories and stand-in suites."""
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

gate = Path("scripts/check-release.py").resolve()
settings = runpy.run_path(str(gate))
os.environ["CHATTERBOX_LOCAL_ONLY"] = "1"


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), "-c", "user.name=Fixture",
                                    "-c", "user.email=test@example.invalid", *args], text=True).strip()


def check(*args, reject=None):
    p = subprocess.run([str(script), *args], text=True, capture_output=True)
    if reject:
        assert p.returncode and reject in p.stderr, (p.returncode, p.stderr)
        print("PASS blocked", reject)
    else:
        assert not p.returncode, p.stderr
    return p.stdout.strip()


def commit(repo, message):
    git(repo, "add", "Core" if repo == root and (repo / ".git/index").exists() else ".")
    git(repo, "commit", "-qm", message)


with tempfile.TemporaryDirectory(prefix="chatterbox-release-guard.") as tmp:
    root = Path(tmp)
    core = root / "Core"
    core.mkdir()
    for repo in (root, core):
        git(repo, "init", "-q")
    script = root / "scripts/check-release.py"
    script.parent.mkdir()
    shutil.copy(gate, script)
    for path in ["project.yml", "scripts/lib/mobile-test-project.sh", "ChatterboxMobile/ChatterboxMobileApp.swift"]:
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).touch()
    for platform, suites in settings["CHECKS"].items():
        for suite, files, required in suites:
            for path in files:
                (core / path).parent.mkdir(parents=True, exist_ok=True)
                (core / path).write_text("good")
            runner = script.parent / f"test-{suite}.sh"
            runner.write_text("#!/bin/bash\nset -e\necho invoked >> runs\n"
                              "grep -q good Core/ChatterboxMobile/MobileNewChat.swift\n" +
                              "".join(f'echo "PASS {label}"\n' for label in required))
            runner.chmod(0o755)
    commit(core, "initial")
    git(root, "update-index", "--add", "--cacheinfo", "160000", git(core, "rev-parse", "HEAD"), "Core")
    git(root, "add", "scripts", "ChatterboxMobile", "project.yml")
    git(root, "commit", "-qm", "release")
    for platform in ("mobile", "mac"):
        tree = check(platform, "prepare")
        check(platform, "verify", tree)
        assert tree == check(platform, "prepare")
    assert len((root / "runs").read_text().splitlines()) == 4
    print("PASS reuse only verified test inputs")
    check("mobile", "record", tree)
    old = git(root, "rev-parse", "HEAD")
    field = core / "ChatterboxMobile/MobileNewChat.swift"
    field.write_text("old form")
    check("mobile", "verify", tree, reject="Uncommitted inputs")
    commit(core, "restore old form")
    check("mac", "prepare", reject="Core reference")
    commit(root, "merge includes rollback")
    check("mobile", "verify", tree, reject="changed during the build")
    check("mobile", "prepare", reject="mobile-home-nav failed")
    assert len((root / "runs").read_text().splitlines()) == 5
    git(root, "update-ref", settings["MOBILE_REF"], git(root, "rev-parse", "HEAD"))
    git(root, "switch", "-q", "--detach", old)
    git(core, "switch", "-q", "--detach", git(root, "rev-parse", "HEAD:Core"))
    check("mobile", "prepare", reject="refs/chatterbox/deployed/mobile")
    git(root, "update-ref", "refs/remotes/origin/main", git(root, "rev-parse", settings["MOBILE_REF"]))
    check("mac", "prepare", reject="origin/main")

for entry in ("install.sh", "ship.sh", "install-phone.sh", "testflight.sh"):
    source = (gate.parent / entry).read_text()
    platform = "mobile" if entry in ("install-phone.sh", "testflight.sh") else "mac"
    assert source.index(f"check-release.py {platform} prepare") < source.index(f"check-release.py {platform} verify")
    if platform == "mobile":
        assert source.index("mobile verify") < source.index("mobile record")
print("PASS production install and upload entry points")
