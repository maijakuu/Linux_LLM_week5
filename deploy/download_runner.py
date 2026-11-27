"""Download the official GitHub runner and verify its published asset digest."""
import hashlib
import json
import sys
import urllib.request
from pathlib import Path

request = urllib.request.Request(
    "https://api.github.com/repos/actions/runner/releases/latest",
    headers={"User-Agent": "week5-bootstrap"},
)
with urllib.request.urlopen(request, timeout=30) as response:
    release = json.load(response)
asset = next(a for a in release["assets"] if a["name"].startswith("actions-runner-linux-x64-"))
digest = asset.get("digest", "")
if not digest.startswith("sha256:"):
    raise SystemExit("GitHub did not publish an asset SHA-256; verify the runner manually")
target = Path(sys.argv[1])
urllib.request.urlretrieve(asset["browser_download_url"], target)
if hashlib.sha256(target.read_bytes()).hexdigest() != digest.split(":", 1)[1]:
    raise SystemExit("Runner checksum mismatch")
print("Verified official runner", release["tag_name"])
