#!/bin/bash
# Publishes what release-mac.sh built: signs it for the updater (macOS may ask
# to use the "pilotlight" key in your keychain), pushes the files, then pushes
# the source with the feed that points to them, so no Mac is sent to a file
# that isn't there yet.
# With --stage it stops before pushing and prints the push command.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(git branch --show-current)" = main ] || { echo "Switch to main first."; exit 1; }
stage=; [ "${1:-}" = --stage ] && stage=1
if [ -z "$stage" ] && ! git push --dry-run --quiet origin main; then
  echo "Can't push to $(git remote get-url origin). Unlock 1Password (it holds the SSH key) and try again."
  exit 1
fi
repo=dist/releases
version=$(cat "$repo/version") build=$(cat "$repo/build") notes=$(cat "$repo/notes")
zip="Pilotlight-$version.zip"
base=$(sed -n 's/.*PULSEWATCH_FEED_URL: \(.*\)\/main\/appcast.xml/\1/p' project.yml)/releases
signature=$(.build/dd-cloud/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update --account pilotlight "$repo/$zip")

NOTES="$notes" python3 - appcast.xml "$version" "$build" "$base/$zip" "$signature" <<'PY'
import os, sys
from email.utils import formatdate
from xml.sax.saxutils import escape
path, version, build, url, signature = sys.argv[1:]
items = "".join("<li>%s</li>" % escape(n) for n in os.environ["NOTES"].splitlines() if n.strip())
open(path, "w").write(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Pilotlight</title>
    <item>
      <title>{version}</title>
      <pubDate>{formatdate()}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<ul>{items}</ul>]]></description>
      <enclosure url="{escape(url)}" type="application/octet-stream" {signature}/>
    </item>
  </channel>
</rss>
""")
PY
xmllint --noout appcast.xml

# One commit with only the current files, replacing the last one.
index=$(mktemp -u)
for file in "$zip" Pilotlight.zip pilotlight-linux.tgz pilotlight-windows.zip; do
  blob=$(git hash-object -w "$repo/$file")
  GIT_INDEX_FILE=$index git update-index --add --cacheinfo "100644,$blob,$file"
done
commit=$(git commit-tree "$(GIT_INDEX_FILE=$index git write-tree)" -m "Pilotlight $version")
rm -f "$index"
git branch --quiet --force releases "$commit"

git add -A
git diff --cached --quiet || git commit --quiet -m "Pilotlight $version"
if [ -n "$stage" ]; then
  echo "Staged $version. Publish it with:"
  echo "  git push --force origin releases && git push origin main"
  exit
fi
git push --force origin releases
git push origin main
echo "Published $version."
