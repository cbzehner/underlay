#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mode=local
version=0.1.0
build_number=1
no_dmg=false
render_only=false

usage() {
    cat <<'HELP'
Usage: package-release.sh [--local | --release] [--version X.Y.Z]
                          [--build-number N] [--no-dmg] [--render-cask DMG OUT] [--help]
Build a native arm64 application bundle and, unless omitted, a DMG and cask.
Release mode requires APPLE_DEVELOPER_ID_IDENTITY and APPLE_NOTARY_KEYCHAIN_PROFILE.
SPARKLE_FEED_URL and SPARKLE_PUBLIC_ED_KEY populate the application plist.
HELP
}

while (($#)); do
    case "$1" in
        --local) mode=local ;;
        --release) mode=release ;;
        --version|--build-number)
            if (($# < 2)); then echo "Missing value for $1" >&2; exit 1; fi
            if [[ $1 == --version ]]; then version=$2; else build_number=$2; fi
            shift ;;
        --render-cask)
            if (($# < 3)); then echo 'Missing paths for --render-cask' >&2; exit 1; fi
            render_only=true
            render_dmg=$2
            render_out=$3
            shift 2 ;;
        --no-dmg) no_dmg=true ;;
        --help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
    shift
done

if [[ $mode == release && $render_only == false ]]; then
    missing=()
    [[ -n ${APPLE_DEVELOPER_ID_IDENTITY:-} ]] || missing+=(APPLE_DEVELOPER_ID_IDENTITY)
    [[ -n ${APPLE_NOTARY_KEYCHAIN_PROFILE:-} ]] || missing+=(APPLE_NOTARY_KEYCHAIN_PROFILE)
    if ((${#missing[@]})); then
        printf 'Missing required release environment variables: %s\n' "${missing[*]}" >&2
        exit 1
    fi
    if [[ $no_dmg == true ]]; then echo '--no-dmg cannot be used with --release' >&2; exit 1; fi
fi
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo 'Version must be X.Y.Z' >&2; exit 1; fi
if [[ ! $build_number =~ ^[0-9]+$ ]]; then echo 'Build number must be numeric' >&2; exit 1; fi

render_cask() {
    local dmg_path=$1 out_path=$2 sha256 dmg_url
    sha256=$(shasum -a 256 "$dmg_path")
    export UNDERLAY_DMG_SHA256="${sha256%% *}"
    if [[ $mode == release ]]; then
        dmg_url='https://github.com/cbzehner/underlay/releases/download/v#{version}/Underlay-#{version}-arm64.dmg'
    else
        dmg_url=$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve().as_uri())' "$dmg_path")
    fi
    export UNDERLAY_DMG_URL="$dmg_url" UNDERLAY_VERSION="$version"
    python3 - "$root/packaging/underlay.rb.template" "$out_path" <<'PY'
import os
import sys
from pathlib import Path

template = Path(sys.argv[1]).read_text(encoding='utf-8')
rendered = template.replace('@VERSION@', os.environ['UNDERLAY_VERSION'])
rendered = rendered.replace('@DMG_SHA256@', os.environ['UNDERLAY_DMG_SHA256'])
rendered = rendered.replace('@DMG_URL@', os.environ['UNDERLAY_DMG_URL'])
Path(sys.argv[2]).write_text(rendered, encoding='utf-8')
PY
}

if [[ $render_only == true ]]; then
    render_cask "$render_dmg" "$render_out"
    exit 0
fi

env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift build -c release --arch arm64
bin_dir=$(env -u SDKROOT -u DEVELOPER_DIR -u MACOSX_DEPLOYMENT_TARGET /usr/bin/swift build -c release --arch arm64 --show-bin-path)
app_path="$root/dist/Underlay.app"
mkdir -p "$root/dist"
rm -rf "$app_path"
mkdir -p "$app_path/Contents/MacOS"
cp "$bin_dir/Underlay" "$bin_dir/underlay-cli" "$app_path/Contents/MacOS/"
python3 "$root/scripts/audit_bundle.py" "$app_path"
export UNDERLAY_VERSION="$version" UNDERLAY_BUILD_NUMBER="$build_number"
python3 - "$root/packaging/Info.plist.template" "$app_path/Contents/Info.plist" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], 'rb') as source:
    plist = plistlib.load(source)
plist['CFBundleShortVersionString'] = os.environ['UNDERLAY_VERSION']
plist['CFBundleVersion'] = os.environ['UNDERLAY_BUILD_NUMBER']
for key, env_var in (('SUFeedURL', 'SPARKLE_FEED_URL'),
                     ('SUPublicEDKey', 'SPARKLE_PUBLIC_ED_KEY')):
    value = os.environ.get(env_var, '')
    if value:
        plist[key] = value
    else:
        plist.pop(key, None)
with open(sys.argv[2], 'wb') as destination:
    plistlib.dump(plist, destination, sort_keys=False)
PY

if [[ $mode == release ]]; then
    if ! codesign --force --options runtime --timestamp --entitlements packaging/Underlay.entitlements --sign "$APPLE_DEVELOPER_ID_IDENTITY" "$app_path/Contents/MacOS/underlay-cli"; then
        echo 'Developer ID CLI signing failed.' >&2; exit 1
    fi
    if ! codesign --force --options runtime --timestamp --entitlements packaging/Underlay.entitlements --sign "$APPLE_DEVELOPER_ID_IDENTITY" "$app_path"; then
        echo 'Developer ID app signing failed.' >&2; exit 1
    fi
else
    codesign --force --sign - --entitlements packaging/Underlay.entitlements "$app_path/Contents/MacOS/underlay-cli"
    codesign --force --sign - --entitlements packaging/Underlay.entitlements "$app_path"
fi
codesign --verify --deep --strict "$app_path"
if [[ $no_dmg == true ]]; then exit 0; fi

staging_dir=$(mktemp -d "${TMPDIR:-/tmp}/underlay-package.XXXXXX")
trap 'rm -rf "$staging_dir"' EXIT
cp -R "$app_path" "$staging_dir/Underlay.app"
ln -s /Applications "$staging_dir/Applications"
dmg_path="$root/dist/Underlay-$version-arm64.dmg"
hdiutil create -volname Underlay -srcfolder "$staging_dir" -ov -format UDZO "$dmg_path"
if [[ $mode == release ]]; then
    if ! codesign --force --timestamp --sign "$APPLE_DEVELOPER_ID_IDENTITY" "$dmg_path"; then
        echo 'Developer ID DMG signing failed.' >&2; exit 1
    fi
    notary_rc=0
    notary_json=$(xcrun notarytool submit "$dmg_path" --keychain-profile "$APPLE_NOTARY_KEYCHAIN_PROFILE" --wait --output-format json) || notary_rc=$?
    python3 - "$notary_json" "$notary_rc" "$APPLE_NOTARY_KEYCHAIN_PROFILE" <<'PY'
import json, shlex, sys
raw, rc, profile = sys.argv[1], int(sys.argv[2]), sys.argv[3]
try:
    payload = json.loads(raw) if raw.strip() else {}
except json.JSONDecodeError:
    print(f"Notarization failed (exit={rc}): {raw.strip() or 'no output'}", file=sys.stderr)
    sys.exit(1)
status = payload.get("status")
sub_id = payload.get("id")
if rc != 0 or status != "Accepted":
    if isinstance(sub_id, str) and sub_id:
        print(f"Notarization failed (exit={rc}, status={status}, id={sub_id}). Run: xcrun notarytool log {shlex.quote(str(sub_id))} --keychain-profile {shlex.quote(profile)}", file=sys.stderr)
    else:
        print(f"Notarization failed (exit={rc}, status={status}): {raw.strip() or 'no output'}", file=sys.stderr)
    sys.exit(1)
print(f"Notarization accepted (id={sub_id})")
PY
    xcrun stapler staple "$dmg_path"
    spctl -a -t open --context context:primary-signature -vv "$dmg_path"
    xcrun stapler staple "$app_path"
    spctl -a -t exec -vv "$app_path"
    if [[ -n ${SPARKLE_EDDSA_PRIVATE_KEY:-} ]]; then
        echo 'Sparkle private key is available; generate signed update metadata separately.'
    fi
fi
render_cask "$dmg_path" "$root/dist/underlay.rb"
