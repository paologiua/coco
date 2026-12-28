#!/usr/bin/env bash
# Assemble Coco.app by hand from a SwiftPM binary. No Xcode required.
set -euo pipefail

APP_NAME="Coco"
BUNDLE_ID="com.paologiua.coco"
BUILD="${COCO_BUILD:-1}"
SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"

NO_INSTALL=false
MAKE_ZIP=false
for arg in "$@"; do
  case "$arg" in
    --no-install) NO_INSTALL=true ;;
    --zip)        MAKE_ZIP=true ;;
    *) echo "Unknown argument: $arg"; exit 1 ;;
  esac
done

cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="$ROOT/dist/$APP_NAME.app"

# A tag made by publishing on GitHub is not here until it is fetched, and without it the
# version below can come out lower than what is already out there.
FETCHED=true
GIT_TERMINAL_PROMPT=0 git fetch --quiet --tags origin 2>/dev/null || FETCHED=false
[ "$FETCHED" = true ] || echo "warning: could not fetch the tags, the version may be too low"

if [ "$MAKE_ZIP" = true ]; then
  # Friends only ever receive a zip whose version is above the last release.
  [ "$FETCHED" = true ] || { echo "FATAL: a release needs the tags from GitHub"; exit 1; }
  [[ "${COCO_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || { echo "FATAL: say which version to release, e.g. COCO_VERSION=1.2.0 $0 --zip"; exit 1; }
  [ -z "$(git status --porcelain)" ] || { echo "FATAL: commit everything before a release"; exit 1; }
  LAST="$(git tag -l 'v[0-9]*' | sed -nE 's/^v([0-9]+\.[0-9]+(\.[0-9]+)?)$/\1/p' | sort -V | tail -1)"
  if [ -n "$LAST" ] && { [ "$LAST" = "$COCO_VERSION" ] \
      || [ "$(printf '%s\n' "$LAST" "$COCO_VERSION" | sort -V | tail -1)" != "$COCO_VERSION" ]; }; then
    echo "FATAL: $COCO_VERSION is not above the last release, $LAST"
    exit 1
  fi
fi

if [ -n "${COCO_VERSION:-}" ]; then
  VERSION="$COCO_VERSION"
else
  # Pick the highest stable semantic tag (`vX.Y` or `vX.Y.Z`, matching `AppVersion` in
  # AppUpdater.swift and skipping any pre-release tags like `-rc1`).
  LATEST_TAG=""
  while IFS= read -r tag; do
    if [[ "$tag" =~ ^v([0-9]+)\.([0-9]+)(\.([0-9]+))?$ ]]; then
      LATEST_TAG="$tag"
      MAJOR="${BASH_REMATCH[1]}"
      MINOR="${BASH_REMATCH[2]}"
      PATCH="${BASH_REMATCH[4]:-0}"
      break
    fi
  done < <(git tag -l 'v[0-9]*' --sort=-v:refname 2>/dev/null || true)

  if [ -n "$LATEST_TAG" ]; then
    if [ "$(git rev-parse HEAD 2>/dev/null)" = "$(git rev-parse "${LATEST_TAG}^{commit}" 2>/dev/null)" ] \
       && [ -z "$(git status --porcelain 2>/dev/null)" ]; then
      VERSION="${MAJOR}.${MINOR}.${PATCH}"
    else
      # Local build ahead of the latest published tag: bump patch so AppUpdater
      # never silently downgrades /Applications/Coco.app back to the older release.
      VERSION="${MAJOR}.${MINOR}.$((PATCH + 1))"
    fi
  else
    VERSION="1.0.0"
  fi
fi
echo "version: $VERSION"

# 0. Use the installed macOS 26+ SDK.
[ -d "$SDK_PATH" ] || { echo "FATAL: macOS SDK missing at $SDK_PATH"; exit 1; }
export SDKROOT="$SDK_PATH"

# 1. Build.
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/$APP_NAME"

# 2. Prove the deployment target landed.
vtool -show-build-version "$BIN" | grep -q "minos 26.0" \
  || { echo "FATAL: binary is not minos 26.0"; vtool -show-build-version "$BIN"; exit 1; }

# 3. Guard against Bundle.module creeping back in. A resource bundle in the bin path
#    means someone added `resources:` to Package.swift, which builds fine here and
#    crashes on the recipient's Mac.
if compgen -G "$(dirname "$BIN")/*.bundle" > /dev/null; then
  echo "FATAL: SwiftPM produced a resource bundle. Remove 'resources:' from Package.swift."
  exit 1
fi

# 4. Assemble.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

# 5. Sprites go straight into Contents/Resources, read at runtime via Bundle.main.
cp -R "$ROOT/Assets/Sprites" "$APP/Contents/Resources/Sprites"
cp -R "$ROOT/Assets/Hats" "$APP/Contents/Resources/Hats"
cp -R "$ROOT/Assets/Menubar" "$APP/Contents/Resources/Menubar"
cp -R "$ROOT/Assets/UI" "$APP/Contents/Resources/UI"
cp -R "$ROOT/Assets/Hatch" "$APP/Contents/Resources/Hatch"
cp -R "$ROOT/Assets/LetterAnim" "$APP/Contents/Resources/LetterAnim"
mkdir "$APP/Contents/Resources/Changelog"
cp "$ROOT/Assets/Changelog/changelog.png" "$APP/Contents/Resources/Changelog/"
# Plain text, not compiled in: the birthday message can be rewritten in later years
# by editing this file inside the bundle, with no toolchain and no rebuild.

# 6. Icon, once Assets/Icon exists (ticket 05). iconutil ships with the CLT.
if [ -d "$ROOT/Assets/Icon" ]; then
  rm -rf "$ROOT/build/$APP_NAME.iconset"
  mkdir -p "$ROOT/build/$APP_NAME.iconset"
  for s in 16 32 128 256 512; do
    cp "$ROOT/Assets/Icon/icon_${s}.png"     "$ROOT/build/$APP_NAME.iconset/icon_${s}x${s}.png"
    cp "$ROOT/Assets/Icon/icon_$((s*2)).png" "$ROOT/build/$APP_NAME.iconset/icon_${s}x${s}@2x.png"
  done
  iconutil -c icns "$ROOT/build/$APP_NAME.iconset" -o "$APP/Contents/Resources/$APP_NAME.icns"
  ICON_KEY="<key>CFBundleIconFile</key><string>$APP_NAME</string>"
else
  echo "note: Assets/Icon not present yet — building without an app icon"
  ICON_KEY=""
fi

# 7. Info.plist. LSUIElement is what keeps Coco out of the Dock and the app switcher.
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  $ICON_KEY
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDownloadsFolderUsageDescription</key><string>Coco needs this to give you back files from this folder. She never opens or uploads them.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Coco needs this to give you back files from this folder. She never opens or uploads them.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Coco needs this to give you back files from this folder. She never opens or uploads them.</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# 8. Sign, always with the same self-signed certificate ("Coco Code Signing", in the login
#    keychain). macOS ties the folders the human let Coco use to whoever signed her; signed
#    ad hoc, every build is a stranger and they are asked again after each update. It need not
#    be trusted on any Mac. Named by its SHA-1, so that a new one with the same name is noticed.
#    No --deep (deprecated since macOS 13), no hardened runtime, no entitlements: none are
#    needed and all of them cost trouble.
SIGNER="3EDBB2BBB901C6108B3AF55844324993E63E9825"
if ! security find-identity -p codesigning | grep -q "$SIGNER"; then
  if [ "$MAKE_ZIP" = true ]; then
    echo "FATAL: Coco's signing certificate is not in the keychain; a release must be signed with it"
    exit 1
  fi
  echo "warning: no signing certificate, signing ad hoc; macOS will ask for folder access again"
  SIGNER="-"
fi
codesign --force --sign "$SIGNER" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --strict "$APP"

echo "built $APP"
codesign -dvv "$APP" 2>&1 | grep -E "^(Identifier|Authority|Signature|TeamIdentifier)" || true

if [ "$MAKE_ZIP" = true ]; then
  ZIP="$ROOT/dist/${APP_NAME}-${VERSION}.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "packaged $ZIP"
  shasum -a 256 "$ZIP"
fi

# 9. Install into /Applications and relaunch, by default.
#
#    Coco is always run from /Applications, never from dist/. Two copies is how you
#    end up staring at a bug you already fixed: the build lands in dist/ while the
#    thing on screen is whatever was installed last. It is also the only place the
#    delivered app will ever live, so testing anywhere else tests the wrong bundle.
if [ "$NO_INSTALL" = true ]; then
  echo "skipped install (--no-install) — note that a running Coco is now older than this build"
  exit 0
fi

DEST="/Applications/$APP_NAME.app"
# She saves every minute and on quit, so at worst a minute of decay is lost.
pkill -x "$APP_NAME" 2>/dev/null && sleep 1 || true
rm -rf "$DEST"
# ditto rather than cp -R: it preserves the signature and the bundle's metadata.
ditto "$APP" "$DEST"
codesign --verify --strict "$DEST"
open "$DEST"
echo "installed and launched $DEST"
