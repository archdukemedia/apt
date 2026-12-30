#!/usr/bin/env bash
# Builds the apt repository from a folder of .deb files.
#   scripts/build-repo.sh <debs-dir> <out-dir>
# Signs it with the key in $GNUPGHOME whose fingerprint matches
# site/archdukemedia.gpg; with UNSIGNED=1 it skips signing (local tries only).
#
# Layout (one suite for every supported system, see README.md):
#   <out>/pool/main/<letter>/<package>/<package>_<version>_amd64.deb
#   <out>/dists/stable/{Release,InRelease,Release.gpg}
#   <out>/dists/stable/main/binary-amd64/Packages{,.gz,.xz}
#   <out>/dists/stable/main/dep11/   AppStream catalogue and icons, so GNOME
#                                    Software and KDE Discover list the apps
#   <out>/media/                     icons by URL, for the catalogue
#   <out>/screenshots/<app>/         screenshots the apps' metainfo links to
#   <out>/archdukemedia.gpg, archdukemedia.asc, archdukemedia.sources, index.html
#   <out>/<package>.deb   the newest version, for download links
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEBS="${1:?usage: build-repo.sh <debs-dir> <out-dir>}"
OUT="${2:?usage: build-repo.sh <debs-dir> <out-dir>}"
# Only these packages belong here. Merchant was packaged as "trader" (a name
# Ubuntu already uses, so those are left out on purpose) and then as
# "bittrader"; Herald was packaged as "tvcast". The old names are kept so
# their older versions stay installable.
PACKAGES=" theatre herald merchant moat tvcast bittrader "

rm -rf "$OUT"
mkdir -p "$OUT/pool/main" "$OUT/dists/stable/main/binary-amd64"
cp "$ROOT"/site/* "$OUT/"
# Screenshots fetch-debs.sh got from the apps, at the URLs their metainfo
# gives (the AppStream catalogue links to them there).
if [ -d "$DEBS/screenshots" ]; then cp -r "$DEBS/screenshots" "$OUT/screenshots"; fi

count=0
for deb in "$DEBS"/*.deb; do
  [ -e "$deb" ] || continue
  pkg="$(dpkg-deb --field "$deb" Package)"
  arch="$(dpkg-deb --field "$deb" Architecture)"
  ver="$(dpkg-deb --field "$deb" Version)"
  if [[ "$PACKAGES" != *" $pkg "* || "$arch" != amd64 ]]; then
    echo "Skipping $(basename "$deb") ($pkg, $arch)"
    continue
  fi
  dir="$OUT/pool/main/${pkg:0:1}/$pkg"
  mkdir -p "$dir"
  cp "$deb" "$dir/${pkg}_${ver}_${arch}.deb"
  count=$((count + 1))
done
[ "$count" -gt 0 ] || { echo "No packages found in $DEBS" >&2; exit 1; }

# A link that always downloads the newest version of each app, for people
# who install by opening the .deb: <out>/<package>.deb (theatre.deb, ...).
# The package then offers to add this repository (debconf question).
for dir in "$OUT"/pool/main/*/*/; do
  pkg="$(basename "$dir")"
  newest="$(ls "$dir" | sort -V | tail -1)"
  cp "$dir/$newest" "$OUT/$pkg.deb"
done

TMP_RELEASE="$(mktemp)"
trap 'rm -f "$TMP_RELEASE"' EXIT
cd "$OUT"
BIN=dists/stable/main/binary-amd64
apt-ftparchive packages pool/main > "$BIN/Packages"
gzip -9nk "$BIN/Packages"
xz -9k "$BIN/Packages"

# The AppStream catalogue: what software centres (GNOME Software, KDE
# Discover) read to show the apps as apps, with name, icon, description and
# release notes, rather than as bare packages. apt downloads it with the
# package lists (the "appstream" package's apt config asks for main/dep11/*).
# appstream-generator reads each app's metainfo and icons out of the .debs,
# so it must be in the Release file below to be signed. Locally, without
# the generator, the repository is built without it; CI always has it.
if command -v appstream-generator >/dev/null; then
  WORK="$(mktemp -d)"
  cat > "$WORK/asgen-config.json" <<CONFIG
{
  "ProjectName": "archdukemedia",
  "ArchiveRoot": "$PWD",
  "Backend": "debian",
  "MediaBaseUrl": "https://archdukemedia.github.io/apt/media",
  "Features": { "createScreenshotsStore": false, "noDownloads": true },
  "Suites": { "stable": { "sections": ["main"], "architectures": ["amd64"] } },
  "Icons": {
    "48x48": {"cached": true}, "48x48@2": {"cached": true},
    "64x64": {"cached": true}, "64x64@2": {"cached": true},
    "128x128": {"cached": true}, "128x128@2": {"cached": true}
  }
}
CONFIG
  appstream-generator process --workspace "$WORK" stable
  CATALOGUE="$WORK/export/data/stable/main"
  # Every app must be in it, or it would quietly vanish from Software. (An
  # app is left out when its .deb has no DEBIAN/md5sums, or its metainfo or
  # icon has a problem; the hints say which.)
  for pkg in theatre herald merchant moat; do
    if grep -q "^Package: $pkg\$" "$BIN/Packages" &&
       ! zgrep -qs "^Package: $pkg\$" "$CATALOGUE/Components-amd64.yml.gz"; then
      echo "::error::$pkg is missing from the AppStream catalogue. Hints:" >&2
      zcat "$WORK"/export/hints/stable/main/Hints-amd64.json.gz >&2 || true
      exit 1
    fi
  done
  # Software centres show screenshots from their URLs; ours must be here.
  missing=0
  for url in $(zcat "$CATALOGUE/Components-amd64.yml.gz" |
               grep -o 'https://archdukemedia.github.io/apt/screenshots/[^ ]*' | sort -u); do
    if [ ! -f "screenshots/${url#https://archdukemedia.github.io/apt/screenshots/}" ]; then
      echo "::error::the catalogue links to $url, which isn't in the repository" >&2; missing=1
    fi
  done
  [ "$missing" = 0 ] || exit 1
  install -d dists/stable/main/dep11
  cp "$CATALOGUE"/Components-amd64.yml.* "$CATALOGUE"/icons-*.tar.gz dists/stable/main/dep11/
  # apt only fetches an index whose uncompressed form is listed in Release
  # (it checks the unpacked file against it), as for Packages above.
  gzip -dk dists/stable/main/dep11/*.gz
  # Icons by URL, under MediaBaseUrl. (Screenshots stay at the URLs the
  # metainfo gives: with no downloads, the generator doesn't need them to be
  # online yet, as they aren't on a first publish.)
  cp -a "$WORK/export/media" media
  rm -rf "$WORK"
elif [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "::error::appstream-generator is not installed" >&2; exit 1
else
  echo "appstream-generator not found: building without the AppStream catalogue" >&2
fi

apt-ftparchive \
  -o APT::FTPArchive::Release::Origin="Arch-Duke Media" \
  -o APT::FTPArchive::Release::Label="Arch-Duke Media" \
  -o APT::FTPArchive::Release::Suite="stable" \
  -o APT::FTPArchive::Release::Codename="stable" \
  -o APT::FTPArchive::Release::Architectures="amd64" \
  -o APT::FTPArchive::Release::Components="main" \
  -o APT::FTPArchive::Release::Description="Theatre, Herald, Merchant and Moat from Arch-Duke Media" \
  release dists/stable > "$TMP_RELEASE"
mv "$TMP_RELEASE" dists/stable/Release
chmod 644 dists/stable/Release

if [ "${UNSIGNED:-0}" != 1 ]; then
  # Sign with the key whose public half is published, never another one.
  fpr="$(gpg --show-keys --with-colons "$ROOT/site/archdukemedia.gpg" | awk -F: '/^fpr/{print $10; exit}')"
  gpg --batch --yes --digest-algo SHA512 --local-user "$fpr" --clearsign \
      --output dists/stable/InRelease dists/stable/Release
  gpg --batch --yes --digest-algo SHA512 --local-user "$fpr" --armor --detach-sign \
      --output dists/stable/Release.gpg dists/stable/Release
  gpgv --keyring "$ROOT/site/archdukemedia.gpg" dists/stable/InRelease
fi

echo "Built $OUT with $count packages:"
grep -E '^(Package|Version):' "$BIN/Packages" | paste - - | sed 's/^/  /'
