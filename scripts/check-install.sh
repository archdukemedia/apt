#!/usr/bin/env bash
# Checks the published repository the way a new user meets it: on a clean
# system (run as root in a fresh ubuntu:24.04 or debian:trixie container),
# follow the README's steps word for word, install all four apps, check
# every program finds its libraries and that software centres can list the
# apps, then check an older version upgrades.
#   scripts/check-install.sh
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
APPS=(theatre herald merchant moat)

# A desktop already has these; a bare container doesn't.
apt-get update -qq
# "appstream" is what makes apt fetch the AppStream catalogue, as on any
# desktop with GNOME Software or KDE Discover.
apt-get install -y -qq wget ca-certificates appstream >/dev/null
sudo() { "$@"; }   # containers run as root and have no sudo

echo "== The README's steps"
sudo install -d -m 0755 /etc/apt/keyrings
sudo wget -qO /etc/apt/keyrings/archdukemedia.gpg https://archdukemedia.github.io/apt/archdukemedia.gpg
sudo wget -qO /etc/apt/sources.list.d/archdukemedia.sources https://archdukemedia.github.io/apt/archdukemedia.sources
sudo apt update
sudo apt install -y "${APPS[@]}"

echo "== Every program finds its libraries"
status=0
for app in "${APPS[@]}"; do
  echo "$app $(dpkg-query -W -f='${Version}' "$app")"
  for bin in $(dpkg -L "$app" | grep '^/usr/bin/'); do
    if ldd "$bin" | grep 'not found'; then
      echo "::error::$bin is missing libraries"; status=1
    fi
  done
done

echo "== Software centres list the apps (the AppStream catalogue)"
appstreamcli refresh-cache --force >/dev/null
for id in Theatre Herald Merchant Moat; do
  if appstreamcli get "io.github.archdukemedia.$id" | grep -q '^Icon:'; then
    echo "io.github.archdukemedia.$id is listed, with its icon"
  else
    appstreamcli get "io.github.archdukemedia.$id" || true
    echo "::error::io.github.archdukemedia.$id is not in the AppStream catalogue with an icon"; status=1
  fi
done

echo "== The download links give the newest version"
# GitHub Pages' CDN may serve the previous file for up to 10 minutes after a
# deploy; a query string asks for the new one, as a browser would after then.
for app in "${APPS[@]}"; do
  wget -qO "/tmp/$app.deb" "https://archdukemedia.github.io/apt/$app.deb?check=$(date +%s)"
  got="$(dpkg-deb --field "/tmp/$app.deb" Version)"
  want="$(apt-cache madison "$app" | awk '{print $3}' | sort -V | tail -1)"
  echo "$app.deb is $got"
  [ "$got" = "$want" ] || { echo "::error::$app.deb is $got, newest is $want"; status=1; }
done

echo "== An older version upgrades with apt upgrade"
old="$(apt-cache madison theatre | awk '{print $3}' | sort -V | head -1)"
new="$(apt-cache madison theatre | awk '{print $3}' | sort -V | tail -1)"
if [ "$old" != "$new" ]; then
  apt-get install -y -qq --allow-downgrades "theatre=$old" >/dev/null
  sudo apt upgrade -y
  got="$(dpkg-query -W -f='${Version}' theatre)"
  [ "$got" = "$new" ] || { echo "::error::theatre stayed at $got, expected $new"; status=1; }
  echo "theatre $old -> $got"
fi
exit $status
