#!/bin/sh
# Installs or updates legacy PrintDeck on a jailbroken iPad (iOS 5) from a Linux or macOS computer, in one go.
#
#   legacy/tools/install-on-ipad.sh <ipad-address> [file.deb]
#
# <ipad-address> is the iPad's Wi-Fi address (Settings → Wi-Fi → the network's blue arrow), or a host from your
# ~/.ssh/config. With no .deb given, it downloads the newest release from GitHub on this computer, so the iPad
# doesn't need to reach GitHub itself. The iPad needs OpenSSH (from Cydia). It asks for the iPad's root password
# once ("alpine" unless you've changed it, and you should).
set -eu

repo=jeparks808/PrintDeck
host=${1:-}
deb=${2:-}
if [ -z "$host" ]; then
    sed -n '2,9s/^# \{0,1\}//p' "$0"
    exit 1
fi

if [ -z "$deb" ]; then
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    echo "Finding the newest PrintDeck release…"
    url=$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" \
        | python3 -c 'import json, sys; print(next(a["browser_download_url"] for a in json.load(sys.stdin)["assets"] if a["name"].endswith(".deb")))')
    echo "Downloading $(basename "$url")…"
    curl -fL --progress-bar -o "$tmp/printdeck.deb" "$url"
    deb=$tmp/printdeck.deb
fi
[ -f "$deb" ] || { echo "No such file: $deb" >&2; exit 1; }

case $host in
    *@*) target=$host ;;
    *) target=root@$host ;;
esac

# iOS 5's OpenSSH only offers the old RSA host key and key exchange that current clients turn off by default.
echo "Installing on $host (enter the iPad's root password if asked)…"
ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa \
    -o KexAlgorithms=+diffie-hellman-group14-sha1 "$target" \
    'cat > /tmp/printdeck.deb && dpkg -i /tmp/printdeck.deb; s=$?; rm -f /tmp/printdeck.deb;
     [ $s -eq 0 ] && su mobile -c uicache && dpkg-query -W -f "Installed PrintDeck \${Version}.\n" local.ipadjailbreak.printdeck;
     exit $s' < "$deb"
echo "PrintDeck is on the iPad's home screen."
