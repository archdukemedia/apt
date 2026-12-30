#!/usr/bin/env bash
# Downloads the .deb files of the newest releases of each Arch-Duke Media app,
# and the screenshots their newest release lists for software centres.
#   scripts/fetch-debs.sh <out-dir>
# Screenshots: an app's metainfo points them at
# https://archdukemedia.github.io/apt/screenshots/<app>/<file>, and they are
# docs/images/<file> in the app repository at that release's tag (the app
# repositories are private, so their own URLs don't work for the public).
# They land in <out-dir>/screenshots/<app>/; build-repo.sh publishes them.
# GitHub Releases are the source of truth: nothing is kept between runs, the
# whole repository is rebuilt from them each time. Needs GH_TOKEN with read
# access to the app repositories (they are private).
set -euo pipefail
OUT="${1:?usage: fetch-debs.sh <out-dir>}"
KEEP="${KEEP:-3}"   # releases kept per app, so people can go back a version
APPS=(archdukemedia/theatre archdukemedia/herald archdukemedia/merchant archdukemedia/moat)

mkdir -p "$OUT"
for repo in "${APPS[@]}"; do
  tags="$(gh release list -R "$repo" --limit "$KEEP" --exclude-drafts --exclude-pre-releases \
            --json tagName --jq '.[].tagName')"
  if [ -z "$tags" ]; then
    echo "::warning::$repo has no releases" >&2
    continue
  fi
  for tag in $tags; do
    gh release download "$tag" -R "$repo" --pattern '*_amd64.deb' --dir "$OUT" --skip-existing
    echo "$repo $tag"
  done

  newest="${tags%%$'\n'*}"
  app="${repo#*/}"
  deb="$(ls "$OUT/${app}_${newest#v}_amd64.deb" 2>/dev/null || true)"
  [ -n "$deb" ] || continue
  prefix="https://archdukemedia.github.io/apt/screenshots/$app/"
  for url in $(dpkg-deb --fsys-tarfile "$deb" | tar -xO --wildcards './usr/share/metainfo/*.metainfo.xml' |
               grep -o "<image[^>]*>$prefix[^<]*</image>" | sed 's#<image[^>]*>##; s#</image>##'); do
    file="${url#"$prefix"}"
    mkdir -p "$OUT/screenshots/$app"
    gh api -H "Accept: application/vnd.github.raw" "repos/$repo/contents/docs/images/$file?ref=$newest" \
      > "$OUT/screenshots/$app/$file"
    echo "  screenshot $app/$file"
  done
done
