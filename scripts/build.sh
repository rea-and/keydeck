#!/bin/zsh
# Builds build/Keydeck.app and signs it with the local certificate, so macOS keeps
# the Accessibility permission from one build to the next.
set -euo pipefail
cd "${0:a:h}/.."

xcodegen generate --quiet
xcodebuild -project Keydeck.xcodeproj -scheme Keydeck -configuration Release \
  -derivedDataPath build/derived CODE_SIGNING_ALLOWED=NO -quiet build
rm -rf build/Keydeck.app
ditto build/derived/Build/Products/Release/Keydeck.app build/Keydeck.app
codesign --force --sign "Keydeck Local Signing" build/Keydeck.app
codesign --verify --strict build/Keydeck.app
ditto -c -k --keepParent build/Keydeck.app build/Keydeck.zip
echo "Built build/Keydeck.app and build/Keydeck.zip"
