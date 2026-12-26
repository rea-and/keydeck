#!/bin/zsh
# Builds, installs and cleans Keydeck. Run ./build.sh help for usage.
set -euo pipefail
cd "${0:a:h}"

certificate="Keydeck Local Signing"

usage() {
  cat <<'TEXT'
Usage: ./build.sh [command]

  build              Build and sign build/Keydeck.app and build/Keydeck.zip (default)
  dmg                Build, then package build/Keydeck-<version>.dmg for a release
  deploy [mac ...]   Build, then install and open Keydeck on this Mac and on each Mac named,
                     for example: ./build.sh deploy mini.local user@macbook.local
                     The other Macs need Remote Login (System Settings > General > Sharing).
  clean              Delete everything that was built
  help               Show this text

Set INSTALL_DIR to install this Mac's copy somewhere other than /Applications.
TEXT
}

fail() {
  print -u2 "Error: $1"
  exit 1
}

build() {
  command -v xcodegen >/dev/null || fail "xcodegen is missing. Install it with: brew install xcodegen"
  security find-identity -p codesigning | grep -q "\"$certificate\"" \
    || fail "The \"$certificate\" certificate is not in your keychain."

  print "Building…"
  mkdir -p build
  xcodegen generate --quiet
  if ! xcodebuild -project Keydeck.xcodeproj -scheme Keydeck -configuration Release \
      -derivedDataPath build/derived CODE_SIGNING_ALLOWED=NO build > build/build.log 2>&1; then
    grep -E "error:" build/build.log | sort -u >&2 || tail -20 build/build.log >&2
    fail "The build failed. Full log: build/build.log"
  fi

  # Always the same certificate, so macOS keeps the Accessibility permission between builds.
  rm -rf build/Keydeck.app build/Keydeck.zip
  ditto build/derived/Build/Products/Release/Keydeck.app build/Keydeck.app
  codesign --force --sign "$certificate" build/Keydeck.app 2>> build/build.log \
    || fail "Signing failed. Full log: build/build.log"
  codesign --verify --strict build/Keydeck.app
  ditto -c -k --keepParent build/Keydeck.app build/Keydeck.zip
  print "Built build/Keydeck.app and build/Keydeck.zip"
}

dmg() {
  local version image staging
  build
  version=$(plutil -extract CFBundleShortVersionString raw build/Keydeck.app/Contents/Info.plist)
  image="build/Keydeck-$version.dmg"
  staging=build/dmg
  rm -rf "$staging" "$image"
  mkdir -p "$staging"
  ditto build/Keydeck.app "$staging/Keydeck.app"
  ln -s /Applications "$staging/Applications"
  hdiutil create -volname "Keydeck $version" -srcfolder "$staging" -fs HFS+ -format UDZO "$image" \
    >> build/build.log 2>&1 || fail "Packaging failed. Full log: build/build.log"
  rm -rf "$staging"
  hdiutil verify -quiet "$image" || fail "$image is damaged."
  print "Built $image"
}

# Runs on the Mac being installed to, with Keydeck.zip as its input. The old copy is only
# removed once the new one is in place.
installer='
set -eu
folder="${INSTALL_DIR:-/Applications}"
app="$folder/Keydeck.app"
if [[ -e "$app" ]]; then
  found=$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null || true)
  if [[ "$found" != com.rea-and.keydeck ]]; then
    print -u2 "$app is a different app, so it was left alone."
    exit 1
  fi
fi
work=$(mktemp -d "$folder/.keydeck.XXXXXX")
trap "rm -rf ${(q)work}" EXIT
cat > "$work/Keydeck.zip"
ditto -x -k "$work/Keydeck.zip" "$work/new"
codesign --verify --strict "$work/new/Keydeck.app"

pkill -f "^$app/Contents/MacOS/Keydeck" || true
for _ in {1..25}; do pgrep -f "^$app/Contents/MacOS/Keydeck" >/dev/null || break; sleep 0.2; done

if [[ -e "$app" ]] && ! mv "$app" "$work/old"; then
  print -u2 "macOS did not allow replacing $app. Check System Settings > Privacy & Security > App Management."
  exit 1
fi
if ! mv "$work/new/Keydeck.app" "$app"; then
  [[ -e "$work/old" ]] && mv "$work/old" "$app"
  exit 1
fi
open "$app" || print "Installed, but it could not be opened from here. Open Keydeck on that Mac."
'

deploy() {
  local mac failed=()
  build
  print "Installing on this Mac…"
  zsh -c "$installer" < build/Keydeck.zip || failed+=("this Mac")
  for mac in "$@"; do
    print "Installing on $mac…"
    ssh -- "$mac" "/bin/zsh -c ${(qq)installer}" < build/Keydeck.zip || failed+=("$mac")
  done
  (( $#failed == 0 )) || fail "Not installed on: ${(j:, :)failed}"
  print "Done"
}

clean() {
  rm -rf build Core/.build
  print "Removed build and Core/.build"
}

command=${1:-build}
(( $# )) && shift
case $command in
  build|dmg|clean) (( $# == 0 )) || fail "$command takes no arguments"; $command ;;
  deploy) deploy "$@" ;;
  help|-h|--help) usage ;;
  *) usage >&2; fail "Unknown command: $command" ;;
esac
