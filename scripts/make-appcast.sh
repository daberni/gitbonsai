#!/bin/zsh
# Writes Sparkle's appcast.xml for one release: a single item for the zip, signed with the EdDSA private key, whose notes are the version's CHANGELOG section and a link to its GitHub release.
# Sparkle only compares the newest item with the running version, so the feed never needs older releases.
# Usage: scripts/make-appcast.sh <path to GitBonsai.app> <update zip> <download URL of the zip> <release page URL> [output file, default: appcast.xml next to the zip]
# Environment:
#   SPARKLE_ED_PRIVATE_KEY  the private key as `generate_keys -x` exports it (base64); required
set -euo pipefail

root=${0:A:h:h}
app=${1:?usage: make-appcast.sh <app> <zip> <download URL> <release URL> [output]}
zip=${2:?usage: make-appcast.sh <app> <zip> <download URL> <release URL> [output]}
download_url=${3:?usage: make-appcast.sh <app> <zip> <download URL> <release URL> [output]}
release_url=${4:?usage: make-appcast.sh <app> <zip> <download URL> <release URL> [output]}
out=${5:-${zip:A:h}/appcast.xml}
: ${SPARKLE_ED_PRIVATE_KEY:?SPARKLE_ED_PRIVATE_KEY is not set}

plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
minimum=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")

# sign_update ships with the Sparkle artifact SwiftPM resolved for the build.
sign_update=$(print -l $root/.build/artifacts/sparkle/Sparkle/bin/sign_update(N) | head -n 1)
[[ -x $sign_update ]] || { echo "error: sign_update not found; run swift package resolve" >&2; exit 1 }
# Prints sparkle:edSignature="…" length="…" for the enclosure.
signature=$(print -rn -- "$SPARKLE_ED_PRIVATE_KEY" | $sign_update --ed-key-file - "$zip")

# The version's section of the changelog without its heading, as plain text in a CDATA block.
notes=$(awk -v v="$version" '/^## \[/ { if (found) exit; found = index($0, "[" v "]") > 0; next } found' $root/CHANGELOG.md | sed 's/]]>/]] >/g')
[[ -n ${notes//[[:space:]]/} ]] || notes="GitBonsai $version"

cat > "$out" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
	<channel>
		<title>GitBonsai</title>
		<link>https://github.com/daberni/gitbonsai</link>
		<item>
			<title>GitBonsai $version</title>
			<pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
			<sparkle:version>$build</sparkle:version>
			<sparkle:shortVersionString>$version</sparkle:shortVersionString>
			<sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
			<sparkle:fullReleaseNotesLink>$release_url</sparkle:fullReleaseNotesLink>
			<description sparkle:format="plain-text"><![CDATA[$notes]]></description>
			<enclosure url="$download_url" type="application/octet-stream" $signature/>
		</item>
	</channel>
</rss>
XML
echo "$out"
