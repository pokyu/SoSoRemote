#!/bin/bash
# Exercise the Mac account coordinator with a local fixture instead of system sharing.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'if [[ -n "${pid:-}" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
src=Packages/OpenScreensKit/Sources
swiftc -swift-version 6 -module-name RFBProtocol -emit-module -emit-library -static \
    -emit-module-path "$work/RFBProtocol.swiftmodule" -o "$work/libRFBProtocol.a" \
    Vendor/rootshell-vnc/Sources/RFBProtocol/Types/{ProtocolVersion,VNCProtocolError}.swift
# Isolate keychain, network identity and defaults from real application data.
sed -e '/^struct AccountPanel: View/,$d' -e '/^import OpenScreensCore/d' \
    -e '/^    init() {/,/^    }/c\
    init() {}
' -e 's/LocalSharingCheck.run()/LocalSharingCheck.run(port: UInt16(CommandLine.arguments[2])!)/g' \
    -e 's/SCDynamicStoreCopyLocalHostName(nil) as String?/Optional("testmac")/' \
    "$src/OpenScreensUI/Library/AccountPanel.swift" > "$work/Coordinator.swift"
cat >> "$work/Coordinator.swift" <<'SWIFT'
// The local HTTP fixture must never start a real desktop or LAN server.
struct NativeHostIndicator {
    static let shared = Self()
    func show(_ enabled:Bool) { precondition(!enabled) }
}
struct MacLANService {
    static let shared = Self()
    func didLogin() { fatalError("Unexpected LAN login") }
}
extension DirectoryClient {
    func shareLocalScreen(_ grant:AcceptedConnection, session:DirectorySession) async throws {
        fatalError("Unexpected sharing request")
    }
}
struct TailscaleLocalSource {
    let timeout: Duration
    struct Node { let isSelf: Bool; let isOnline: Bool; let dnsName: String }
    func devices() async throws -> [Node] { fatalError("Unexpected Tailscale query") }
}
extension DeviceAccount {
    func seed(_ value: Login) {
        login = value
        directory = AccountDirectory(accountID: value.session.accountID)
    }
    func restore(_ value: Login) { resumeDiscovery(value) }
    func backgroundSync(_ value:Bool) { busy = value }
}
@main struct GateTest {
    @MainActor static func main() async throws {
        let server = URL(string: CommandLine.arguments[1])!
        let client = try DirectoryClient(endpoint: server)
        let email = "test@example.org", password = UUID().uuidString
        let mac = try await client.signIn(email: email, password: password, name: "Mac", platform: .mac, register: true)
        let pad = try await client.signIn(email: email, password: password, name: "Pad", platform: .iPad)
        let login = DeviceAccount.Login(server: server, email: email, session: mac)
        let account = DeviceAccount()
        account.seed(login)
        func expect(_ visible: Bool) async throws {
            let snapshot = try await client.snapshot(pad)
            precondition(snapshot.devices.count == 2)
            precondition(snapshot.devices.first(where: { $0.id == mac.deviceID })?.canHost == visible)
            do {
                let host = try await client.resolve(mac.deviceID, session: pad)
                precondition(visible && host.hostname == "testmac.local")
            } catch DirectoryClient.Failure.status(404) { precondition(!visible) }
        }
        await account.setPublishing(true)
        precondition(!account.publishing && account.sharingStatus == .unexpected)
        try await expect(false)
        await account.setPublishing(true)
        precondition(account.publishing && account.sharingStatus == .apple)
        try await expect(true)
        await account.refresh(force: true)
        try await expect(true)
        await account.checkSharing()
        precondition(!account.publishing && account.sharingStatus == .unavailable)
        try await expect(false)
        _ = try await client.snapshot(mac, heartbeat: true, hostname: "testmac.local")
        MacDiscoveryPreference.lan.save(server: server, session: mac)
        account.restore(login)
        for _ in 0..<100 where account.publishing { try await Task.sleep(for: .milliseconds(50)) }
        precondition(!account.publishing && account.sharingStatus == .unexpected)
        try await expect(false)
        print("Discovery rejection, publication, renewal, withdrawal and failed restore passed")
        account.backgroundSync(true)
        let waiting = Task { await account.remove(pad.deviceID) }
        try await Task.sleep(for:.milliseconds(150))
        // Replacing a login invalidates pending work even if both sessions share a device ID.
        account.seed(login)
        account.backgroundSync(false)
        await waiting.value
        let retained = try await client.snapshot(mac)
        precondition(retained.devices.count == 2)
        account.backgroundSync(true)
        let confirmed = Task { await account.remove(pad.deviceID) }
        try await Task.sleep(for:.milliseconds(150))
        account.backgroundSync(false)
        await confirmed.value
        let removed = try await client.snapshot(mac)
        precondition(removed.devices.map(\.id) == [mac.deviceID] && !account.busy)
        print("Confirmed removal waits for sync and cannot cross logins")
    }
}
SWIFT
swiftc -swift-version 6 -I "$work" -L "$work" -lRFBProtocol \
    "$src"/OpenScreensCore/Models/{AccountDirectory,DirectoryClient,NativeDesktop,DesktopVideo,DesktopPath,MediaCongestion,RelayStream,SecureRelay}.swift "$src/OpenScreensCore/Store/SecretStorage.swift" \
    "$src"/OpenScreensUI/Library/{LocalDirectory,LocalSharingCheck}.swift \
    "$src/OpenScreensUI/Library/HostWakefulness.swift" "$work/Coordinator.swift" -o "$work/GateTest"
PORT=0 DIRECTORY_DB="$work/db" node Service/directory.mjs >"$work/address" &
pid=$!
for i in {1..100}; do [[ -s "$work/address" ]] && break; sleep .05; done
address=$(awk '/^Directory listening on 127\.0\.0\.1:/{print $4}' "$work/address")
test -n "$address"
python3 - "$work/GateTest" "http://$address" <<'PY'
import socket, subprocess, sys
with socket.socket() as listener:
    listener.bind(('127.0.0.1', 0))
    listener.listen()
    listener.settimeout(7)
    with subprocess.Popen([*sys.argv[1:], str(listener.getsockname()[1])]) as proc:
        try:
            for greeting in [b'HTTP/1.1 200', b'RFB 003.889\n', b'', b'HTTP/1.1 200']:
                with listener.accept()[0] as peer:
                    peer.sendall(greeting)
            assert proc.wait(timeout=8) == 0
        finally:
            if proc.poll() is None: proc.kill()
PY
