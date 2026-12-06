"""Imports DCMM runtime exports into the SpacetimeDB module (owner-only admin_load_map).

    python tools/import_map.py client/maps/hub.json client/maps/crypt.json
    python tools/import_map.py --server https://maincloud.spacetimedb.com --db mygame client/maps/hub.json

The server parses the file itself and rejects maps that use actions or conditions it can't
run (the reasons are printed). The file's sha256 goes with it, so clients can check that the
map they ship (client/maps/<id>.json) is the one the server loaded.

The call is made over HTTP with the spacetime CLI's own token (`spacetime login show --token`),
which is the module owner's identity when you published from this machine. Passing the map as
an HTTP body avoids the Windows command-line length limit that `spacetime call` would hit.
"""
import argparse
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.request

SUPPORTED_SCHEMA = 1


def cli_path():
    found = shutil.which("spacetime")
    if found:
        return found
    local = pathlib.Path(os.environ.get("LOCALAPPDATA", "")) / "SpacetimeDB" / "spacetime.exe"
    if local.exists():
        return str(local)
    sys.exit("spacetime CLI not found; pass --token")


def cli_token():
    out = subprocess.run([cli_path(), "login", "show", "--token"], capture_output=True, text=True)
    # "Your auth token (don't share this!) is eyJ..."
    match = re.search(r"\b(eyJ[\w-]+\.[\w-]+\.[\w-]+)", out.stdout + out.stderr)
    if not match:
        sys.exit("could not read a token from `spacetime login show --token`; pass --token")
    return match.group(1)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("maps", nargs="+", type=pathlib.Path)
    ap.add_argument("--server", default="http://127.0.0.1:3000")
    ap.add_argument("--db", default="dungeon")
    ap.add_argument("--token", default=None, help="defaults to the spacetime CLI's token")
    args = ap.parse_args()
    token = args.token or cli_token()

    failed = 0
    for path in args.maps:
        raw = path.read_bytes()
        try:
            doc = json.loads(raw)
        except json.JSONDecodeError as e:
            print(f"{path}: not JSON ({e})")
            failed += 1
            continue
        if doc.get("format") != "dcmm-map" or doc.get("schemaVersion") != SUPPORTED_SCHEMA:
            print(f"{path}: not a dcmm-map v{SUPPORTED_SCHEMA} export")
            failed += 1
            continue
        digest = hashlib.sha256(raw).hexdigest()
        body = json.dumps([raw.decode("utf-8"), digest]).encode("utf-8")
        req = urllib.request.Request(
            f"{args.server.rstrip('/')}/v1/database/{args.db}/call/admin_load_map",
            data=body, method="POST",
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"})
        try:
            with urllib.request.urlopen(req) as resp:
                resp.read()
            print(f"{path}: loaded '{doc['map']['id']}' ({len(raw)} bytes, sha256 {digest[:12]})")
        except urllib.error.HTTPError as e:
            print(f"{path}: rejected ({e.code})\n  {e.read().decode('utf-8', 'replace').strip()}")
            failed += 1
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
