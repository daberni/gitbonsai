#!/bin/zsh
# Builds the app bundle from the `GitBonsai` product: release binary, the resource bundles with the compiled String Catalogs of the app and GitBonsaiCore, Info.plist, the compiled app icon (Assets.car plus a classic .icns) and a signature.
# Usage: scripts/make-app-bundle.sh [--release] [output directory, default .build/app]
#   Without --release it builds "GitBonsai Dev.app" with bundle id app.gitbonsai.dev, so a bundle built for trying out never shares defaults, open tabs or settings with an installed release.
#   --release builds GitBonsai.app with bundle id app.gitbonsai.
# Environment:
#   GITBONSAI_VERSION   marketing version; default: the version tag on HEAD (1.2.3), else the latest one, else 0.1; an earlier v1.2.3 tag counts only where no plain one exists
#   GITBONSAI_BUILD     build number; default: the commit count of HEAD
#   GITBONSAI_SIGN_IDENTITY  codesign identity ("Developer ID Application: …" or its SHA-1); signs with hardened runtime and a secure timestamp. Unset or "-" signs ad hoc.
#   GITBONSAI_KEYCHAIN  keychain that holds the identity (CI uses a temporary one)
#   GITBONSAI_SIGN_LOCAL  set to 1 to sign with GITBONSAI_SIGN_IDENTITY without hardened runtime and timestamp, for an Apple Development identity on one's own Mac (docs/development.md)
#   GITBONSAI_SPARKLE_PUBLIC_KEY  overrides the public EdDSA key below, for testing an update with a key of one's own
#   GITBONSAI_FEED_URL  overrides the appcast URL, for testing against a local feed
set -euo pipefail

root=${0:A:h:h}
variant=dev
if [[ ${1:-} == --release ]]; then variant=release; shift; fi
out=${1:-$root/.build/app}
if [[ $variant == release ]]; then
	name=GitBonsai
	bundle_id=app.gitbonsai
else
	name="GitBonsai Dev"
	bundle_id=app.gitbonsai.dev
fi
app="$out/$name.app"
# Sparkle's public EdDSA key as `generate_keys` prints it (docs/release.md); its private key, the SPARKLE_ED_PRIVATE_KEY secret, signs every update.
# The pair stays the same for good, also when Developer ID signing comes, or installed copies reject every later update.
release_public_key="ERRxGFfgnu7CjCNEBbxE+Glf+XDDtMhAFEpC7eG4BP4="
sparkle_public_key=${GITBONSAI_SPARKLE_PUBLIC_KEY:-$release_public_key}
feed_url=${GITBONSAI_FEED_URL:-https://github.com/daberni/gitbonsai/releases/latest/download/appcast.xml}
icon=$root/docs/design/app-icon/AppIcon.icon

latest_tag() { git -C $root describe --tags --exact-match --match $1 HEAD 2>/dev/null || git -C $root describe --tags --abbrev=0 --match $1 HEAD 2>/dev/null || true }
tag=$(latest_tag '[0-9]*')
[[ -n $tag ]] || tag=$(latest_tag 'v[0-9]*')
version=${GITBONSAI_VERSION:-${${tag#v}:-0.1}}
build=${GITBONSAI_BUILD:-$(git -C $root rev-list --count HEAD)}
identity=${GITBONSAI_SIGN_IDENTITY:--}
work=$(mktemp -d)
trap 'rm -rf $work' EXIT

echo "› $name $version ($build), $bundle_id"
echo "› swift build -c release --product GitBonsai"
swift build --package-path $root -c release --product GitBonsai
bin=$(swift build --package-path $root -c release --show-bin-path)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp $bin/GitBonsai "$app/Contents/MacOS/GitBonsai"
# Sparkle comes as a dynamic framework; the binary finds it through an rpath into Contents/Frameworks instead of SwiftPM's build folders.
ditto $bin/Sparkle.framework "$app/Contents/Frameworks/Sparkle.framework"
# The XPC services serve sandboxed apps only; GitBonsai is not sandboxed.
rm -rf "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$app/Contents/Frameworks/Sparkle.framework/XPCServices"
for rpath in $(otool -l "$app/Contents/MacOS/GitBonsai" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }'); do
	install_name_tool -delete_rpath $rpath "$app/Contents/MacOS/GitBonsai"
done
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/GitBonsai"
# Bundle.module looks for SwiftPM's resource bundles in Contents/Resources; the app's bundle holds en.lproj and de.lproj compiled from their own Localizable.xcstrings.
cp -R $bin/GitBonsai_GitBonsai.bundle "$app/Contents/Resources/"
# The text viewer's highlight queries.
cp -R $bin/GitBonsai_TextViewerModel.bundle "$app/Contents/Resources/"
cp $root/THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"

# actool turns the layered Icon Composer document into Assets.car, which macOS 26 renders in every appearance.
echo "› actool AppIcon.icon"
xcrun actool $icon --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist $work/icon.plist --errors --warnings >/dev/null

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>$name</string>
	<key>CFBundleExecutable</key>
	<string>GitBonsai</string>
	<key>CFBundleLocalizations</key>
	<array>
$(for lproj in "$app"/Contents/Resources/GitBonsai_GitBonsai.bundle/Contents/Resources/*.lproj; do echo "		<string>${lproj:t:r}</string>"; done)
	</array>
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key>
			<string>Folder</string>
			<key>CFBundleTypeRole</key>
			<string>Viewer</string>
			<key>LSHandlerRank</key>
			<string>None</string>
			<key>LSItemContentTypes</key>
			<array>
				<string>public.folder</string>
			</array>
		</dict>
	</array>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIconName</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$bundle_id</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$name</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$version</string>
	<key>CFBundleVersion</key>
	<string>$build</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.developer-tools</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>NSHumanReadableCopyright</key>
	<string>© Bernhard Danecker. PolyForm Noncommercial 1.0.0; commercial use needs a license.</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
$(if [[ $variant == release && -n $sparkle_public_key ]]; then cat <<SPARKLE
	<key>SUFeedURL</key>
	<string>$feed_url</string>
	<key>SUPublicEDKey</key>
	<string>$sparkle_public_key</string>
SPARKLE
fi)
</dict>
</plist>
PLIST

# actool's own AppIcon.icns holds only 16 and 128 pt; replace it with every classic size rendered from the compiled icon.
echo "› AppIcon.icns"
swift $root/scripts/app-icon-iconset.swift "$app" $work/AppIcon.iconset
iconutil -c icns $work/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"

# The framework's helpers (Autoupdate, Updater.app) are signed inside out before the framework, the framework before the app.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sparkle_parts=($sparkle/Versions/B/Autoupdate $sparkle/Versions/B/Updater.app $sparkle)
if [[ $identity == - ]]; then
	echo "› codesign (ad hoc)"
	for part in $sparkle_parts; do codesign --force --sign - --timestamp=none "$part"; done
	codesign --force --sign - --timestamp=none "$app"
elif [[ ${GITBONSAI_SIGN_LOCAL:-} == 1 ]]; then
	# Installs on one's own Mac need only a signature that stays the same across builds, so the Keychain keeps its access grant; a development identity gets no secure timestamp, and the hardened runtime is for notarization.
	echo "› codesign ($identity, local)"
	for part in $sparkle_parts; do codesign --force --sign "$identity" ${GITBONSAI_KEYCHAIN:+--keychain "$GITBONSAI_KEYCHAIN"} --timestamp=none "$part"; done
	codesign --force --sign "$identity" ${GITBONSAI_KEYCHAIN:+--keychain "$GITBONSAI_KEYCHAIN"} --timestamp=none "$app"
else
	# Hardened runtime and a secure timestamp are what notarization requires; the app needs no entitlements, since running /usr/bin/git is allowed under the hardened runtime.
	echo "› codesign ($identity, hardened runtime)"
	for part in $sparkle_parts; do codesign --force --sign "$identity" ${GITBONSAI_KEYCHAIN:+--keychain "$GITBONSAI_KEYCHAIN"} --options runtime --timestamp "$part"; done
	codesign --force --sign "$identity" ${GITBONSAI_KEYCHAIN:+--keychain "$GITBONSAI_KEYCHAIN"} --options runtime --timestamp "$app"
fi
codesign --verify --deep --strict "$app"

echo "$app"
