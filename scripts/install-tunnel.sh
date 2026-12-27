#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root="$HOME/Library/Application Support/SoSoRemoteServer"
label=dev.pokyu.sosoremote.server
plist="$HOME/Library/LaunchAgents/$label.plist"
mkdir -p "$root/tunnel" "$HOME/Library/LaunchAgents"
cp Service/{directory,relay}.mjs "$root/"
cp Service/tunnel/{package*.json,server.mjs} "$root/tunnel/"
cd "$root"
npm ci --prefix tunnel --ignore-scripts --no-audit --no-fund
if [[ ! -f cert.pem || ! -f key.pem ]]; then
  /opt/homebrew/opt/openssl/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 -subj /CN=localhost -addext subjectAltName=DNS:localhost -keyout key.pem -out cert.pem
fi
python3 - "$plist" "$label" "$root" "$(command -v node)" <<'PY'
import plistlib,sys
_,path,label,root,node=sys.argv
with open(path,'wb') as file:
 plistlib.dump(dict(Label=label,WorkingDirectory=root,ProgramArguments=[node,root+'/tunnel/server.mjs'],RunAtLoad=True,KeepAlive=True,StandardErrorPath=root+'/server.log'),file)
PY
domain="gui/$(id -u)"
if launchctl print "$domain/$label" >/dev/null 2>&1; then launchctl bootout "$domain/$label"; fi
launchctl bootstrap "$domain" "$plist"
curl --retry 6 --retry-connrefused -fsS http://127.0.0.1:47880/v1/status
