#!/usr/bin/env bash
# Offline contract only. All tools that build, archive or sign are fixtures.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sandbox="$(mktemp -d "$root/.docktrio-test.XXXXXX")"
trap 'rm -rf "$sandbox"' EXIT
cd "$sandbox"
bin="$sandbox/.build/artifacts/sparkle/Sparkle/bin"
mkdir -p "$bin" scripts Support
cp "$root/scripts/build-docktrio.sh" scripts/
export PATH="$bin:$PATH" DISABLE_PRODUCTION_UPDATES=1 DEVELOPMENT_CODENAME=wrong
python3 - <<'PY'
import plistlib, base64
with open("Support/Info.plist", "wb") as dest:
    plistlib.dump(dict(SUFeedURL="https://raw.githubusercontent.com/anwalld/DockTrio/main/appcast.xml",
                       SUPublicEDKey=base64.b64encode(bytes(32)).decode(),
                       CFBundleShortVersionString="1.13.3", CFBundleVersion="136",
                       SUEnableInstallerLauncherService=True), dest)
PY
cat > scripts/build-app.sh <<'MOCK'
set -eu
[[ "$*" == "release no-open" && "$DISABLE_PRODUCTION_UPDATES$UNIVERSAL_BUILD$PRIVILEGED_HELPER$TELEMETRY_PRODUCTION" == 0000 ]]
[[ -z "$DEVELOPMENT_CODENAME$SU_FEED_URL" && "$APP_OUTPUT_PATH" == "$PWD/dist/DockTrio.app" ]]
mkdir -p "$APP_OUTPUT_PATH/Contents"
python3 - <<'PY'
import plistlib, os
env = os.environ
with open("Support/Info.plist", "rb") as source:
    info = plistlib.load(source)
info.update(CFBundleIdentifier=env["BUNDLE_ID"], CFBundleName=env["APP_NAME"],
            CFBundleVersion=env["BUILD_NUMBER"], CFBundleShortVersionString=env["APP_VERSION"],
            STTelemetryProduction=False, STIncludesPrivilegedHelper=False)
with open("dist/DockTrio.app/Contents/Info.plist", "wb") as dest:
    plistlib.dump(info, dest)
PY
MOCK
printf '#!/bin/bash\necho arm64\n' > "$bin/uname"
cp "$bin/uname" "$bin/lipo"
cat > "$bin/ditto" <<'MOCK'
#!/bin/bash
[[ "$*" == "-c -k --norsrc --noextattr --keepParent $PWD/dist/DockTrio.app "* ]] || exit 1
printf fake > "$7"
MOCK
cat > "$bin/sign_update" <<'MOCK'
#!/bin/bash
[[ "$1 $2" == "--account anwalld.DockTrio" && -f "$3" ]] || exit 1
python3 - <<'PY'
import base64, os
sig = base64.b64encode(bytes(int(os.getenv("SIZE", "64")))).decode()
print(f'sparkle:edSignature="{sig}" length="{os.getenv("LENGTH", "4")}"')
PY
MOCK
chmod +x "$bin"/*
reject() {
    if bash scripts/build-docktrio.sh "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}
LENGTH=3 reject 1.13.3 136
SIZE=63 reject 1.13.3 136
[[ ! -e dist/appcast.xml && ! -e dist/DockTrio-136.zip ]]
bash scripts/build-docktrio.sh 1.13.3 136
[[ -f dist/DockTrio-136.zip ]]
grep -Fq 'url="https://raw.githubusercontent.com/anwalld/DockTrio/main/updates/DockTrio-136.zip" length="4"' dist/appcast.xml
reject 1.13.3 136
mv dist/appcast.xml .
reject 1.13.4 136
reject 1.13.3 137
bash scripts/build-docktrio.sh 1.13.4 137
echo "Offline DockTrio preview contract passed"
