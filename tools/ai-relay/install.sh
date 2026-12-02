#!/usr/bin/env bash
# Install (or remove) PrintDeck AI on a Centauri Carbon running COSMOS: the service the Design page's AI… button
# asks for models (port 8092). It calls Claude with your Anthropic API key, which stays on the printer.
#   tools/ai-relay/install.sh <printer-ip>            install / update, start, and start on every boot
#                                                     (asks for the API key if none is installed yet)
#   tools/ai-relay/install.sh <printer-ip> --key      replace the API key
#   tools/ai-relay/install.sh <printer-ip> --remove   stop it and remove it, key included
# The key comes from the Claude Console (console.anthropic.com → API keys); API use is billed there, separately
# from a Claude subscription. Needs SSH as root to the printer. Files go to /data (kept across COSMOS updates)
# and /etc (COSMOS's overlay).
set -euo pipefail
IP=${1:?usage: $0 <printer-ip> [--key|--remove]}
HERE=$(cd "$(dirname "$0")" && pwd)
SSH="ssh -o ConnectTimeout=8 ${SSH_OPTS:-} root@$IP"
if [ "${2:-}" = --remove ]; then
	$SSH '/etc/init.d/printdeck-ai stop 2>/dev/null; rm -f /etc/init.d/printdeck-ai /etc/rc?.d/S92printdeck-ai /data/printdeck/printdeck-ai.py /data/printdeck/anthropic-key'
	echo "Removed."; exit 0
fi
$SSH 'mkdir -p /data/printdeck && cat > /data/printdeck/printdeck-ai.py' < "$HERE/printdeck-ai.py"
$SSH 'cat > /etc/init.d/printdeck-ai && chmod 755 /etc/init.d/printdeck-ai' < "$HERE/printdeck-ai.init"
if [ "${2:-}" = --key ] || ! $SSH 'test -s /data/printdeck/anthropic-key'; then
	read -rsp "Anthropic API key (input hidden): " KEY || KEY=; echo
	[ -n "$KEY" ] || { echo "No key entered; the service will say so until you run: $0 $IP --key"; }
	# Over SSH's stdin, so the key never appears on a command line.
	[ -n "$KEY" ] && printf '%s' "$KEY" | $SSH 'umask 077 && cat > /data/printdeck/anthropic-key'
	unset KEY
fi
$SSH 'for r in 2 3 4 5; do [ -d /etc/rc$r.d ] && ln -sf ../init.d/printdeck-ai /etc/rc$r.d/S92printdeck-ai; done; /etc/init.d/printdeck-ai restart'
sleep 2
curl -fsS "http://$IP:8092/info" && echo && echo "Running on http://$IP:8092 (PrintDeck: Design page → AI…)."
