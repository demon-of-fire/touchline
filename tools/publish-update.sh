#!/usr/bin/env bash
# Offers a finished build to every phone: tools/publish-update.sh <release tag> ["what is new"]
set -euo pipefail
TAG=${1:?usage: tools/publish-update.sh <release tag> [notes]}
NOTES=${2:-}
REPO=demon-of-fire/touchline
HOST=ubuntu@132.145.17.30
KEY=~/.ssh/oracle_server
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

gh release download "$TAG" --repo "$REPO" -p Touchline.ipa -p release-manifest.json -D "$WORK"
NOTES="$NOTES" python3 -I - "$WORK" <<'PY'
import hashlib, json, os, sys
work = sys.argv[1]
manifest = json.load(open(f"{work}/release-manifest.json"))
digest = hashlib.sha256(open(f"{work}/Touchline.ipa", "rb").read()).hexdigest()
if digest != manifest["sha256"]:
    sys.exit("The IPA does not match its manifest.")
json.dump({k: manifest[k] for k in ("version", "build", "commit", "sha256")} | {"notes": os.environ["NOTES"]},
          open(f"{work}/release.json", "w"))
PY
SHA=$(sha256sum "$WORK/Touchline.ipa" | cut -d' ' -f1)
ssh -i "$KEY" -o BatchMode=yes "$HOST" 'mkdir -p updates/release'
scp -q -i "$KEY" "$WORK/Touchline.ipa" "$HOST:updates/release/Touchline.ipa.new"
scp -q -i "$KEY" "$WORK/release.json" "$HOST:updates/release/release.json.new"
# The app goes in before the version number that announces it.
ssh -i "$KEY" -o BatchMode=yes "$HOST" "cd updates/release && echo '$SHA  Touchline.ipa.new' | sha256sum -c - && mv Touchline.ipa.new Touchline.ipa && mv release.json.new release.json"
curl -fsS https://132-145-17-30.sslip.io/updates/latest
