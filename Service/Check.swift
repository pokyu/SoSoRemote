import Foundation

@main struct Check {
    static func main() async throws {
        if CommandLine.arguments[1] == "--discovery" {
            let suite = CommandLine.arguments[2]
            let defaults = UserDefaults(suiteName: suite)!
            let service = URL(string: "https://example.org")!
            let session = DirectorySession(accountID: UUID(uuidString: CommandLine.arguments[3])!,
                                           deviceID: UUID(uuidString: CommandLine.arguments[4])!, token: "TEST_SECRET")
            typealias Preference = MacDiscoveryPreference
            typealias Host = MacHostAccess
            func host(_ allowed: Bool) -> Host {
                Host.restore(server: service, session: session, defaults: defaults, authorized: allowed)
            }
            func picture() -> AccountPicturePreset {
                .load(account: session.accountID, host: session.deviceID, defaults: defaults)
            }
            func savePicture(_ choice: AccountPicturePreset) {
                choice.save(account: session.accountID, host: session.deviceID, defaults: defaults)
            }
            func load() -> Preference? { Preference.load(server: service, session: session, defaults: defaults) }
            switch CommandLine.arguments[5] {
            case "save":
                precondition(host(true) == .disabled)
                precondition(Host.disabled.rechecked(authorized: true) == .disabled)
                defaults.set(true, forKey:"nativeHost." + session.deviceID.uuidString)
                precondition(host(false) == .waitingForPermission)
                precondition(picture() == .inherit && picture().targetFPS == nil)
                savePicture(.smooth)
                precondition(picture() == .smooth && picture().targetFPS == 60)
                savePicture(.economical)
                precondition(load() == nil)
                Preference.lan.save(server: service, session: session, defaults: defaults)
                precondition(load() == .lan)
                Preference.tailscale.save(server: service, session: session, defaults: defaults)
                precondition(defaults.synchronize())
            case "restore":
                let paused = host(false)
                precondition(paused == .waitingForPermission)
                precondition(paused.rechecked(authorized: true) == .enabled)
                precondition(host(true).rechecked(authorized: false) == .waitingForPermission)
                precondition(host(true) == .enabled)
                precondition(picture() == .economical && picture().targetFPS == 30)
                precondition(AccountPicturePreset.load(account: UUID(), host: session.deviceID, defaults: defaults) == .inherit)
                precondition(AccountPicturePreset.load(account: session.accountID, host: UUID(), defaults: defaults) == .inherit)
                savePicture(.lossless)
                precondition(picture() == .lossless && picture().targetFPS == 60)
                savePicture(.inherit)
                precondition(load() == .tailscale)
                precondition(!String(describing: defaults.persistentDomain(forName: suite)).contains(session.token))
                let other = URL(string: "https://other.example.org")!
                precondition(Preference.load(server: other, session: session, defaults: defaults) == nil)
                precondition(Host.restore(server:other, session:session, defaults:defaults, authorized:true) == .disabled)
                for changed in [DirectorySession(accountID: UUID(), deviceID: session.deviceID, token: session.token),
                                DirectorySession(accountID: session.accountID, deviceID: UUID(), token: session.token)] {
                    precondition(Preference.load(server: service, session: changed, defaults: defaults) == nil)
                    precondition(Host.restore(server:service, session:changed, defaults:defaults, authorized:true) == .disabled)
                }
                Host.clear(session: session, defaults: defaults)
                precondition(host(true) == .disabled)
                Host.enable(server: service, session: session, defaults: defaults)
                precondition(host(false) == .waitingForPermission)
                Host.clear(session: session, defaults: defaults)
                Preference.clear(defaults: defaults)
                precondition(defaults.synchronize())
            default:
                precondition(host(true) == .disabled)
                print("Mac host opt-in survived missing permission and restart. Explicit stop and account boundaries held.")
                precondition(load() == nil)
                precondition(picture() == .inherit)
                print("Picture presets persisted, isolated and reset across launches")
                defaults.removePersistentDomain(forName: suite)
                print("Discovery preference restored, scoped and cleared across launches")
            }
            return
        }
        if CommandLine.arguments[1] == "--installation" {
            let suite = "SoSoRemote.installation." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let old = UUID()
            defaults.set(old.uuidString, forKey: "directory.installation.https://DEVICE.Example.org:443/Team/")
            func identify(_ text: String) throws -> UUID {
                try DirectoryClient.installationID(for: URL(string: text)!, defaults: defaults)
            }
            for address in ["https://device.example.org/Team", "https://Device.Example.org/Team/",
                            "https://device.example.org:443/Team"] {
                let result = try identify(address)
                precondition(result == old)
            }
            for address in ["https://device.example.org/team", "https://device.example.org:8443/Team",
                            "https://other.example.org/Team", "https://device.example.org/Team%2F"] {
                let result = try identify(address)
                precondition(result != old)
            }
            let root = try identify("https://DEVICE.example.org:443/")
            let same = try identify("https://device.example.org")
            precondition(root == same && root != old)
            print("Installation identifier migration, aliases and service isolation passed")
            return
        }
        let client = try DirectoryClient(endpoint: URL(string: CommandLine.arguments[1])!)
        if CommandLine.arguments.contains("--expect-untrusted") {
            do {
                try await client.checkService()
                fatalError("Untrusted server accepted")
            } catch let error as URLError {
                guard [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                       .secureConnectionFailed].contains(error.code) else { throw error }
            }
            print("Swift rejected test-only certificate")
            return
        }
        if CommandLine.arguments.contains("--probe") {
            for status in [401, 404, 302] {
                do {
                    try await client.checkService()
                    fatalError("Unexpected status accepted")
                } catch DirectoryClient.Failure.status(let actual) { precondition(actual == status) }
            }
            for _ in 0..<2 {
                do {
                    try await client.checkService()
                    fatalError("Unexpected service accepted")
                } catch let error as URLError { precondition(error.code == .badServerResponse) }
            }
            let legacy = try await client.checkService()
            precondition(legacy.registration == nil && legacy.relay == nil)
            let closed = try await client.checkService()
            precondition(closed.registration == "closed" && closed.relay == true)
            return
        }
        if CommandLine.arguments.contains("--revalidate") {
            let session = DirectorySession(accountID: UUID(), deviceID: UUID(), token: "fixture")
            let id = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
            let publication = try await client.resolve(id, session: session)
            for expected in [true, false, false, false, false, false, false] {
                let ok = await client.revalidate(publication, session: session)
                precondition(ok == expected)
            }
            let task = Task { await client.revalidate(publication, session: session) }
            try await Task.sleep(for: .milliseconds(100))
            task.cancel()
            let cancelled = await task.value
            precondition(!cancelled)
            let start = ContinuousClock.now
            let stalled = await client.revalidate(publication, session: session)
            let elapsed = start.duration(to: .now)
            precondition(!stalled && elapsed >= .seconds(8) && elapsed < .seconds(10))
            print("Stalled revalidation stopped after", elapsed)
            return
        }
        let status = try await client.checkService()
        if CommandLine.arguments.contains("--invite") { precondition(status.registration == "invite") }
        let invitation = CommandLine.arguments.contains("--invite") ? readLine() : nil
        let password = UUID().uuidString
        let macInstallation = UUID()
        func join(_ platform: AccountDevice.Platform) async throws -> DirectorySession {
            try await client.signIn(email: "test@example.org", password: password, name: platform.rawValue,
                                    platform: platform, register: platform == .mac, installation: platform == .mac ? macInstallation : nil, invitation: invitation)
        }
        let mac = try await join(.mac)
        let phone = try await join(.iPhone)
        let pad = try await join(.iPad)
        _ = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local")
        if CommandLine.arguments.contains("--presence") {
            let heartbeat = MacPublicationHeartbeat()
            var renewals = 0
            let original = try await client.resolve(mac.deviceID, session: phone)
            heartbeat.start {
                do {
                    _ = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local")
                    renewals += 1
                } catch { fatalError("Renewal failed: \(error)") }
            }
            heartbeat.start { fatalError("Duplicate heartbeat started") }
            // Cross the real service lease with no library view or manual refresh.
            try await Task.sleep(for: .seconds(49))
            heartbeat.stop()
            let continued = try await client.resolve(mac.deviceID, session: pad)
            precondition(continued == original && renewals >= 2)
            let stoppedAt = renewals
            _ = try await client.snapshot(mac, heartbeat: false)
            try await Task.sleep(for: .seconds(16))
            precondition(renewals == stoppedAt)
            do {
                _ = try await client.resolve(mac.deviceID, session: phone)
                fatalError("Heartbeat revived a withdrawn Mac")
            } catch DirectoryClient.Failure.status(404) {}
            print("Mac publication survived 49 seconds without a window and stayed withdrawn for 16 seconds")
            return
        }
        let address = try await client.resolve(mac.deviceID, session: phone)
        precondition(address.hostname == "studio.local")
        let ticket = try await client.issueTicket(for: address, session: phone)
        let accepted = try await client.redeemTicket(ticket.ticket, session: mac)
        precondition(accepted.controllerID == phone.deviceID && accepted.generation == address.generation)
        do {
            _ = try await client.redeemTicket(ticket.ticket, session: mac)
            fatalError("Ticket reused")
        } catch DirectoryClient.Failure.status(404) {}
        print("Swift controller and host ticket exchange passed")
        let listening = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local", responds: true)
        precondition(listening.ticketInbox == true)
        let responding = try await client.resolve(mac.deviceID, session: pad)
        precondition(responding.responds == true)
        async let received = client.answerNextTicket(session: mac)
        try await client.authorizeDial(responding, session: pad)
        let answer = try await received
        precondition(answer?.controllerID == pad.deviceID && answer?.generation == responding.generation)
        do {
            try await client.authorizeDial(responding, session: pad)
            fatalError("Missing listener was ignored")
        } catch DirectoryClient.Failure.status(409) {}
        print("Swift host and controller rendezvous passed")
        _ = try await client.snapshot(mac, heartbeat: false)
        do {
            _ = try await client.resolve(mac.deviceID, session: phone)
            fatalError("Disabled publication still resolved")
        } catch DirectoryClient.Failure.status(404) {}
        _ = try await client.snapshot(mac, heartbeat: true, hostname: "studio.local")
        let resumed = try await client.resolve(mac.deviceID, session: phone)
        precondition(resumed != address)
        do {
            try await client.authorizeDial(responding, session: pad)
            fatalError("Accepted a changed publication on reconnect")
        } catch let error as URLError where error.code == .resourceUnavailable {}
        var directory = AccountDirectory(accountID: pad.accountID)
        let snapshot = try await client.snapshot(pad)
        precondition(directory.apply(snapshot, sessionID: directory.sessionID))
        precondition(directory.devices.count == 3)
        guard let serverTime = snapshot.serverTime else { fatalError("Directory time missing") }
        for skew: Double in [-3600, 3600] {
            var shifted = AccountDirectory(accountID: pad.accountID)
            let received = serverTime.addingTimeInterval(skew)
            precondition(shifted.apply(snapshot, sessionID: shifted.sessionID, receivedAt: received))
            precondition(shifted.availableHosts(excluding: pad.deviceID, at: received).map(\.id) == [mac.deviceID])
            let later = received.addingTimeInterval(46)
            precondition(!shifted.apply(snapshot, sessionID: shifted.sessionID, receivedAt: later))
            precondition(shifted.availableHosts(excluding: pad.deviceID, at: later).isEmpty)
        }
        print("Clock skew and stale lease checks passed")
        let unchangedList = try await client.changes(pad, since: directory.revision)
        precondition(unchangedList == nil)
        let waitingSince = ContinuousClock.now
        let idle = try await client.changes(pad, since: directory.revision, wait: true)
        precondition(idle == nil && waitingSince.duration(to: .now) >= .seconds(7))
        print("Swift conditional read and idle long poll passed")
        for device in directory.devices {
            precondition(device.lastSeenAt?.addingTimeInterval(45) == device.onlineUntil)
            precondition(device.displayCode == String(device.id.uuidString.prefix(8)))
        }
        precondition(directory.availableHosts(excluding: pad.deviceID, at: Date()).map(\.id) == [mac.deviceID])
        let legacy = Data("""
        {"id":"\(mac.deviceID)","platform":"mac","name":"Studio","canHost":true,"onlineUntil":0}
        """.utf8)
        let oldDevice = try JSONDecoder().decode(AccountDevice.self, from: legacy)
        precondition(oldDevice.lastSeenAt == nil && oldDevice.id == mac.deviceID && oldDevice.network == nil)
        let future = Data("""
        {"id":"\(mac.deviceID)","platform":"mac","name":"Studio","canHost":true,"onlineUntil":0,"network":"future"}
        """.utf8)
        let futureDevice = try JSONDecoder().decode(AccountDevice.self, from: future)
        precondition(futureDevice.network == nil)
        let renamed = try await client.rename(mac.deviceID, name: "办公室 Mac", session: phone)
        guard let observed = try await client.changes(pad, since: directory.revision) else {
            fatalError("Missed remote rename")
        }
        precondition(renamed.revision == observed.revision)
        precondition(directory.apply(observed, sessionID: directory.sessionID))
        precondition(directory.devices.first(where: { $0.id == mac.deviceID })?.name == "办公室 Mac")
        let code = String(mac.deviceID.uuidString.prefix(8)).lowercased()
        for search in ["办公室", "mac", code] {
            precondition(directory.availableHosts(excluding: pad.deviceID, at: Date(), matching: search).map(\.id) == [mac.deviceID])
        }
        precondition(directory.availableHosts(excluding: mac.deviceID, at: Date(), matching: code).isEmpty)
        precondition(directory.availableHosts(excluding: pad.deviceID, at: Date().addingTimeInterval(60), matching: code).isEmpty)
        precondition(directory.availableHosts(excluding: pad.deviceID, at: Date(), matching: "not-found").isEmpty)
        let unchanged = try await client.resolve(mac.deviceID, session: phone)
        precondition(resumed == unchanged)
        let privateHost = "studio.tail-example.ts.net"
        for invalid in ["studio.ts.net", "a..ts.net", "a.b.ts.net.attacker.test", "a.b.ts.net:5900",
                        "a.b.c.ts.net", "a.-b.ts.net", "127.0.0.1", "a.b.ts.net/"] {
            precondition(!DirectoryClient.validPublicationHost(invalid))
            do {
                _ = try await client.snapshot(mac, heartbeat: true, hostname: invalid)
                fatalError("Invalid publication accepted")
            } catch DirectoryClient.Failure.status(400) {}
        }
        _ = try await client.snapshot(mac, heartbeat: true, hostname: privateHost)
        let advertised = try await client.snapshot(pad)
        precondition(advertised.devices.first { $0.id == mac.deviceID }?.network == .tailscale)
        let route = try await client.resolve(mac.deviceID, session: pad)
        precondition(route.hostname == privateHost && route.generation != unchanged.generation)
        _ = try await client.snapshot(mac, heartbeat: true, hostname: privateHost)
        let renewed = try await client.resolve(mac.deviceID, session: phone)
        precondition(route == renewed)
        print("MagicDNS publication, rotation and refresh passed")
        let registry = AccountSessionRegistry()
        let otherMac = try await client.signIn(email: "test@example.org", password: password,
                                               name: "Second", platform: .mac)
        let both = try await client.snapshot(otherMac, heartbeat: true, hostname: "other.local")
        precondition(directory.apply(both, sessionID: directory.sessionID))
        var closed: [UUID] = []
        func watch(_ host: UUID) -> UUID {
            let id = UUID()
            registry.register(id, host: host) {
                closed.append(id)
                registry.unregister(id)
            }
            return id
        }
        var phoneCloses = 0
        registry.registerPhone(UUID(),device:phone.deviceID) { phoneCloses += 1 }
        registry.registerPhone(UUID(),device:otherMac.deviceID) { phoneCloses += 1 }
        registry.registerPhone(UUID(),device:UUID()) { phoneCloses += 1 }
        let first = watch(mac.deviceID), second = watch(mac.deviceID)
        let independent = watch(otherMac.deviceID)
        let ended = watch(otherMac.deviceID)
        registry.unregister(ended)
        registry.reconcile(directory)
        precondition(phoneCloses == 2)
        registry.endPhoneAssistance()
        registry.endPhoneAssistance()
        precondition(phoneCloses == 3 && closed.isEmpty)
        print("Phone membership, nested session exclusion and desktop isolation passed")
        let withdrawn = try await client.snapshot(mac, heartbeat: false)
        precondition(directory.apply(withdrawn, sessionID: directory.sessionID))
        registry.reconcile(directory)
        precondition(closed.count == 2 && Set(closed) == [first, second])
        let returned = try await client.snapshot(mac, heartbeat: true, hostname: privateHost)
        precondition(directory.apply(returned, sessionID: directory.sessionID))
        precondition(withdrawn.devices.first { $0.id == mac.deviceID }?.network == nil)
        precondition(both.devices.first { $0.id == otherMac.deviceID }?.network == .lan)
        let resumedSession = watch(mac.deviceID)
        precondition(!directory.apply(withdrawn, sessionID: directory.sessionID))
        registry.reconcile(directory)
        precondition(closed.count == 2)
        try await client.remove(mac.deviceID, session: phone)
        registry.revoke(host: mac.deviceID)
        precondition(closed.count == 3 && closed.last == resumedSession)
        registry.revokeAll()
        registry.revokeAll()
        precondition(closed.count == 4 && closed.last == independent)
        try await client.remove(otherMac.deviceID, session: phone)
        print("Targeted withdrawal, stale snapshot, local removal and sign-out passed")
        do {
            _ = try await client.snapshot(mac)
            fatalError("Revoked session still accepted")
        } catch DirectoryClient.Failure.status(401) {}
        let preferences = "SoSoRemote.Check." + UUID().uuidString
        let local = UserDefaults(suiteName: preferences)!
        defer { local.removePersistentDomain(forName: preferences) }
        let previousMac = returned.devices.first { $0.id == mac.deviceID }!
        precondition(previousMac.pictureKey != nil)
        AccountPicturePreset.smooth.save(account: pad.accountID, host: mac.deviceID, defaults: local)
        AccountPicturePreset.migrate(account: pad.accountID, device: previousMac, defaults: local)
        precondition(AccountPicturePreset.load(account: pad.accountID, host: mac.deviceID, defaults: local) == .inherit)
        let login = try await client.signIn(email: "test@example.org", password: password, name: "Renamed",
                                            platform: .mac, installation: macInstallation)
        let newMac = try await client.snapshot(pad).devices.first { $0.id == login.deviceID }!
        precondition(newMac.id != previousMac.id && !newMac.canHost)
        precondition(AccountPicturePreset.load(account: pad.accountID, device: newMac, defaults: local) == .smooth)
        precondition(AccountPicturePreset.load(account: UUID(), device: newMac, defaults: local) == .inherit)
        AccountPicturePreset.inherit.save(account: pad.accountID, device: newMac, defaults: local)
        precondition(AccountPicturePreset.load(account: pad.accountID, device: previousMac, defaults: local) == .inherit)
        try await client.remove(login.deviceID, session: pad)
        print("Migrated picture preset survived host removal and fresh login without restoring sharing")
        let updated = try await client.snapshot(pad)
        precondition(directory.apply(updated, sessionID: directory.sessionID))
        precondition(directory.devices.count == 2)
        let changed = try await client.changePassword(current: password, replacement: UUID().uuidString, session: pad)
        precondition(directory.apply(changed, sessionID: directory.sessionID))
        precondition(directory.devices.map(\.id) == [pad.deviceID])
        do {
            _ = try await client.snapshot(phone)
            fatalError("Password change retained another login")
        } catch DirectoryClient.Failure.status(401) {}
        _ = try await client.snapshot(pad)
        print("Password change revoked phone and kept tablet signed in")
        print("Swift directory integration passed")
    }
}
