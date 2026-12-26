#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 6 -module-name RFBProtocol -emit-module -emit-library -static \
    -emit-module-path "$work/RFBProtocol.swiftmodule" -o "$work/libRFBProtocol.a" \
    Vendor/rootshell-vnc/Sources/RFBProtocol/Types/{ProtocolVersion,VNCProtocolError}.swift
cat >"$work/Run.swift" <<'SWIFT'
@main struct Run {
    static func main() async {
        print(await LocalSharingCheck.run(port: UInt16(CommandLine.arguments[1])!).rawValue)
    }
}
SWIFT
swiftc -swift-version 6 -I "$work" -L "$work" -lRFBProtocol \
    Packages/OpenScreensKit/Sources/OpenScreensUI/Library/LocalSharingCheck.swift "$work/Run.swift" -o "$work/check"
python3 - "$work/check" <<'PY'
import socket, subprocess, sys, time
for banner, expected in [(b'RFB 003.889\n','apple'),(b'RFB 003.008\n','vnc'),
                         (b'HTTP/1.1 200','unexpected'),(b'RFB','unexpected'),(None,'unavailable')]:
    with socket.socket() as listener:
        listener.bind(('127.0.0.1',0))
        listener.listen()
        listener.settimeout(5)
        port = str(listener.getsockname()[1])
        proc = subprocess.Popen([sys.argv[1],port], stdout=subprocess.PIPE)
        with listener.accept()[0] as peer:
            peer.settimeout(5)
            if banner:
                peer.sendall(banner[:3])
                time.sleep(.03)
                peer.sendall(banner[3:])
                peer.shutdown(socket.SHUT_WR)
            value = proc.communicate(timeout=5)[0].decode().strip()
            assert value == expected, (banner,value)
            assert peer.recv(1) == b''
            print(expected, 'passed')
assert subprocess.check_output([sys.argv[1],port], timeout=5).strip() == b'unavailable'
print('closed port passed')
PY
