"""Prepare the phone Info.plist without putting this Mac's relay in source control."""
import ipaddress
import json
import os
import pathlib
import plistlib
import sys


def prepare(source, output, config):
    info = plistlib.loads(source.read_bytes())
    if config is not None and config.exists():
        # ATS otherwise rejects our private CA before asking for the paired
        # client's certificate. DevTrust still requires pinned HTTPS and TLS 1.3.
        try:
            host = json.loads(config.read_bytes())["host"]
            address = ipaddress.IPv4Address(host)
            if str(address) != host or not address.is_global or address.is_multicast:
                raise ValueError
        except (KeyError, TypeError, ValueError):
            raise SystemExit("Invalid public IPv4 address in InternetRelay.json") from None
        domains = info["NSAppTransportSecurity"]["NSExceptionDomains"]
        domains[host] = {"NSExceptionAllowsInsecureHTTPLoads": True}
    data = plistlib.dumps(info)
    if not output.exists() or output.read_bytes() != data:
        output.write_bytes(data)


if __name__ == "__main__":
    config = None
    if os.environ["CONFIGURATION"] in ("Release", "Dev"):
        app = os.environ["CHATTERBOX_APP_NAME"]
        config = pathlib.Path.home() / "Library/Application Support" / app / "InternetRelay.json"
    prepare(pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), config)
