#!/usr/bin/env bash
# Local Apple Silicon preview. Never uploads or changes the published feed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[[ $# == 2 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $2 =~ ^[1-9][0-9]*$ ]] || {
    echo "Usage: bash scripts/build-docktrio.sh 1.13.3 136" >&2
    exit 2
}
[[ "$(uname -m)" == arm64 ]] || { echo "Requires native Apple Silicon" >&2; exit 1; }
APP="$ROOT/dist/DockTrio.app"
ZIP="DockTrio-$2.zip"
export DOCKTRIO_UPDATE_CHANNEL="${DOCKTRIO_UPDATE_CHANNEL:-stable}"
case "$DOCKTRIO_UPDATE_CHANNEL" in
    stable) branch=main ;;
    preview) branch=preview ;;
    *) echo "Expected stable or preview" >&2; exit 2 ;;
esac
ROOT_URL=https://raw.githubusercontent.com/anwalld/DockTrio
BASE=$ROOT_URL/$branch
SIGNER="$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update"

python3 - "$1" "$2" "$ROOT_URL/main" <<'PY'
import base64, pathlib, plistlib, sys, xml.etree.ElementTree as ET

version, build, base = sys.argv[1:]
target = tuple(map(int, version.split(".")))
info = plistlib.loads(pathlib.Path("Support/Info.plist").read_bytes())
feeds = ("appcast.xml",)
feed = next((path for path in feeds if info["SUFeedURL"] == base + "/" + path), None)
if not feed or len(base64.b64decode(info["SUPublicEDKey"], validate=True)) != 32:
    sys.exit("Configure DockTrio Sparkle feed and public key first")
if target < tuple(map(int, info["CFBundleShortVersionString"].split("."))) or int(build) < int(info["CFBundleVersion"]):
    sys.exit("Version or build is older than Support/Info.plist")
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
for path in (pathlib.Path(feed), pathlib.Path("dist/appcast.xml")):
    if not path.exists():
        continue
    items = ET.parse(path).findall("./channel/item")
    if not items:
        sys.exit(f"No update items in {path}")
    for item in items:
        old = tuple(map(int, item.findtext(ns + "shortVersionString").split(".")))
        number = int(item.findtext(ns + "version"))
        if target <= old or int(build) <= number:
            sys.exit(f"Both version and build must increase over {path}")
PY

BUNDLE_ID=com.anwalld.DockTrio APP_NAME=DockTrio APP_VERSION="$1" BUILD_NUMBER="$2" \
    APP_OUTPUT_PATH="$APP" DEVELOPMENT_CODENAME="" SU_FEED_URL="" UNIVERSAL_BUILD=0 \
    PRIVILEGED_HELPER=0 TELEMETRY_PRODUCTION=0 DISABLE_PRODUCTION_UPDATES=0 \
    bash scripts/build-app.sh release no-open
[[ "$(lipo -archs "$APP/Contents/MacOS/StatusTrio")" == arm64 ]]
python3 - "$APP" "$1" "$2" <<'PY'
import os, pathlib, plistlib, sys
app, version, build = sys.argv[1:]
info = plistlib.loads((pathlib.Path(app) / "Contents/Info.plist").read_bytes())
source = plistlib.loads(pathlib.Path("Support/Info.plist").read_bytes())
if info.get("STUpdateChannel", "stable") != os.environ["DOCKTRIO_UPDATE_CHANNEL"]:
    sys.exit("Unexpected update channel")
expected = dict(CFBundleIdentifier="com.anwalld.DockTrio", CFBundleName="DockTrio",
                CFBundleVersion=build, CFBundleShortVersionString=version,
                STIncludesPrivilegedHelper=False, STTelemetryProduction=False,
                SUFeedURL=source["SUFeedURL"], SUPublicEDKey=source["SUPublicEDKey"],
                SUEnableInstallerLauncherService=True)
for key, value in expected.items():
    if info.get(key) != value:
        sys.exit(f"Unexpected built setting: {key}")
if "STDevelopmentCodename" in info:
    sys.exit("Unexpected development codename")
PY

stage="$(mktemp -d "$ROOT/dist/.docktrio.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$stage/$ZIP"
signature="$("$SIGNER" --account anwalld.DockTrio "$stage/$ZIP")"
python3 - "$stage/$ZIP" "$signature" "$1" "$2" "$BASE" <<'PY' > "$stage/appcast.xml"
import base64, pathlib, sys, xml.etree.ElementTree as ET
from email.utils import formatdate

archive, output, version, build, base = sys.argv[1:]
archive = pathlib.Path(archive)
namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
attrs = ET.fromstring(f'<enclosure xmlns:sparkle="{namespace}" {output}/>').attrib
signature = attrs["{" + namespace + "}edSignature"]
length = archive.stat().st_size
if not length or attrs["length"] != str(length) or len(base64.b64decode(signature, validate=True)) != 64:
    sys.exit("Invalid Sparkle signature or ZIP length")
print(f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{namespace}">
  <channel>
    <title>DockTrio</title>
    <item>
      <title>DockTrio {version} (arm64)</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      {"<sparkle:channel>preview</sparkle:channel>" if base.endswith("/preview") else ""}
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
      <enclosure url="{base}/updates/{archive.name}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>''')
PY
mv "$stage/$ZIP" dist/
mv "$stage/appcast.xml" dist/
echo "Local preview only: $APP, dist/$ZIP, dist/appcast.xml"
