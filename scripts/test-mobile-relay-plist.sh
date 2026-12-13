#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -I - <<'PY'
import json, os, pathlib, plistlib, subprocess, tempfile

source = pathlib.Path("ChatterboxMobile/Info.plist")
with tempfile.TemporaryDirectory() as home:
    root = pathlib.Path(home) / "Library/Application Support"
    output = pathlib.Path(home) / "generated.plist"

    def generate(configuration, want=None, invalid=False):
        app = "Chatterbox Dev" if configuration == "Dev" else "Chatterbox"
        result = subprocess.run(["/usr/bin/python3", "-I", "scripts/mobile-relay-plist.py", source, output],
                                env=dict(os.environ, HOME=home, CONFIGURATION=configuration,
                                         CHATTERBOX_APP_NAME=app), capture_output=True)
        if invalid:
            assert result.returncode != 0, "expected invalid relay address to stop the build"
            return
        assert result.returncode == 0, result.stderr
        expected = plistlib.loads(source.read_bytes())
        ats = expected["NSAppTransportSecurity"]
        assert not ats.get("NSAllowsArbitraryLoads")
        if want:
            assert want not in ats["NSExceptionDomains"]
            ats["NSExceptionDomains"][want] = {"NSExceptionAllowsInsecureHTTPLoads": True}
        assert plistlib.loads(output.read_bytes()) == expected, configuration

    def configure(app, host):
        dest = root / app / "InternetRelay.json"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(json.dumps({"host":host, "peer":"must stay on the Mac"}))
        return dest

    generate("Release")
    prod = configure("Chatterbox", "45.55.22.33")
    generate("Release", "45.55.22.33")
    generate("Debug")
    generate("Dev")
    configure("Chatterbox Dev", "45.55.22.34")
    generate("Dev", "45.55.22.34")
    generate("Release", "45.55.22.33")
    for invalid in ("0.0.0.0/0", "127.0.0.1", "10.0.0.2", "*.example.org", "224.0.0.1", 1):
        configure("Chatterbox", invalid)
        generate("Release", invalid=True)
    prod.unlink()
    generate("Release")
print("PASS only the configured edition's public IP gets a transport exception")
PY
