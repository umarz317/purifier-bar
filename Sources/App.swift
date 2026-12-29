import OSLog
import SwiftUI

private let log = Logger(subsystem: "local.airbar", category: "purifier")

@main
struct PurifierBarApp: App {
    @State private var store = Store()

    var body: some Scene {
        MenuBarExtra {
            Panel(store: store)
        } label: {
            // Keep the same views at all times; MenuBarExtra labels don't pick up views added later.
            HStack(spacing: 4) {
                Image(systemName: store.offline ? "wifi.slash" : "aqi.medium")
                Text(store.offline ? "–" : store.state.map { "\($0.pm25)" } ?? "–")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

enum Login {
    case idle, loading, searching, manual
    case qr(NSImage)
    case pick([CloudDevice])
}

@MainActor @Observable
final class Store {
    var host = UserDefaults.standard.string(forKey: "host") ?? ""
    var token = UserDefaults.standard.string(forKey: "token") ?? ""
    var name = UserDefaults.standard.string(forKey: "name") ?? ""
    var state: PurifierState?
    var error: String?
    var offline = false
    var retrying = false
    var lastSeen: Date?
    var setup = false
    var login = Login.idle
    /// Mi Home sign-in for reaching the purifier through Xiaomi's cloud when it's not on this network.
    var remote = Keychain.load(Remote.self)
    /// The last reading came through the cloud rather than the local network.
    var viaCloud = false
    private var client: MiIO?
    private var loginTask: Task<Void, Never>?
    private var pendingSession: XiaomiCloud.Session?
    /// Bumped on every change the user makes and on connecting; readings that started earlier are dropped,
    /// so a slow in-flight read can't flip the UI back to the old value.
    private var writeGeneration = 0

    struct Remote: Codable {
        var session: XiaomiCloud.Session
        var did: String
        var server: String
    }

    var connected: Bool { client != nil }

    init() {
        client = try? MiIO(host: host, token: token)
        setup = client == nil
        Task {
            while true {
                await refresh()
                try? await Task.sleep(for: .seconds(offline ? 10 : 30))
            }
        }
    }

    func signIn() {
        loginTask?.cancel()
        error = nil
        loginTask = Task {
            do {
                login = .loading
                let cloud = XiaomiCloud()
                let qr = try await cloud.startLogin()
                login = .qr(qr.image)
                try await cloud.waitForScan(qr)
                pendingSession = cloud.session
                login = .searching
                let devices = try await cloud.purifiers()
                switch devices.count {
                case 0: throw CloudError.failed("No 4 Compact or 4 Lite in this Mi Home account")
                case 1: use(devices[0])
                default: login = .pick(devices)
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                login = .idle
            }
        }
    }

    func cancelLogin() {
        loginTask?.cancel()
        login = .idle
        error = nil
    }

    func use(_ device: CloudDevice) {
        guard !device.ip.isEmpty else {
            error = "\(device.name) is offline"
            login = .idle
            return
        }
        if let session = pendingSession {
            remote = Remote(session: session, did: device.id, server: device.server)
            Keychain.save(remote)
        }
        UserDefaults.standard.removeObject(forKey: "did")
        host = device.ip
        token = device.token
        name = device.name
        connect()
    }

    /// `manual`: the IP and token were typed in, rather than coming from Mi Home sign-in.
    func connect(manual: Bool = false) {
        do {
            client = try MiIO(host: host, token: token)
            writeGeneration += 1
            if manual, token != UserDefaults.standard.string(forKey: "token") {
                // A different token is a different purifier, so drop everything tied to the previous one.
                UserDefaults.standard.removeObject(forKey: "did")
                name = ""
                remote = nil
                Keychain.delete()
            }
            for (key, value) in ["host": host, "token": token, "name": name] {
                UserDefaults.standard.set(value, forKey: key)
            }
            state = nil
            error = nil
            offline = false  // show a spinner, not a stale Offline, until the first reading
            viaCloud = false
            setup = false
            login = .idle
            Task { await refresh() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refresh() async {
        guard let client else { return }
        let generation = writeGeneration
        // Away from home, show the cloud reading first: the local attempt below takes seconds to
        // time out, and only checks whether we're back.
        let cloudFirst = viaCloud
        var cloudWorked = false
        if cloudFirst {
            error = nil
            cloudWorked = await refreshViaCloud(generation)
        }
        do {
            let reading = try await Task.detached { try client.readState() }.value
            guard generation == writeGeneration else { return }
            showLocal(reading)
            if UserDefaults.standard.object(forKey: "did") == nil, client.id != 0 {
                UserDefaults.standard.set(Int(client.id), forKey: "did")
            }
            // The custom Mi Home name only comes from cloud sign-in; otherwise name it by model.
            if name.isEmpty, let model = try? await Task.detached(operation: { try client.model() }).value {
                name = MiIO.productName(model)
                UserDefaults.standard.set(name, forKey: "name")
            }
        } catch MiIOError.timeout {
            log.notice("Local read timed out")
            guard generation == writeGeneration else { return }
            if !cloudFirst { error = nil }
            if let reading = await rediscover() {
                if generation == writeGeneration { showLocal(reading) }
                return
            }
            guard self.client === client else { return }  // another refresh found it first
            if !cloudFirst { cloudWorked = await refreshViaCloud(generation) }
            guard !cloudWorked, generation == writeGeneration else { return }
            offline = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func showLocal(_ reading: PurifierState) {
        state = reading
        error = nil
        offline = false
        viaCloud = false
        lastSeen = Date()
    }

    /// The router may hand the purifier a new IP after it reconnects. Find it again by device ID
    /// (or, before the ID is known, by which device accepts our token) and return its reading.
    private func rediscover() async -> PurifierState? {
        let previous = client
        let token = token, did = UserDefaults.standard.object(forKey: "did") as? Int
        let match = await Task.detached { () -> (ip: String, client: MiIO, state: PurifierState)? in
            for device in MiIO.discover() where did == nil || Int(device.did) == did {
                guard let candidate = try? MiIO(host: device.ip, token: token),
                      let state = try? candidate.readState() else { continue }
                return (device.ip, candidate, state)
            }
            return nil
        }.value
        guard let match, client === previous else { return nil }
        host = match.ip
        UserDefaults.standard.set(host, forKey: "host")
        client = match.client
        return match.state
    }

    /// False if the cloud couldn't give a reading.
    private func refreshViaCloud(_ generation: Int) async -> Bool {
        guard let remote else { return false }
        do {
            let cloud = XiaomiCloud(session: remote.session)
            var online: Bool?
            do {
                online = try await cloud.isOnline(did: remote.did, server: remote.server)
            } catch CloudError.expired {
                throw CloudError.expired
            } catch {
                log.error("Cloud online check failed: \(String(describing: error), privacy: .public)")  // fall back to the reading
            }
            log.notice("Cloud says online: \(String(describing: online), privacy: .public)")
            if online == false { return false }
            let reading = try await cloud.readState(did: remote.did, server: remote.server)
            guard generation == writeGeneration else { return true }
            state = reading
            offline = false
            viaCloud = true
            lastSeen = Date()
            return true
        } catch CloudError.expired {
            log.error("Cloud sign-in expired")
            signOutRemote()
        } catch {
            log.error("Cloud read failed: \(String(describing: error), privacy: .public)")
        }
        return false
    }

    private func signOutRemote() {
        remote = nil
        viaCloud = false
        Keychain.delete()
        error = CloudError.expired.localizedDescription
    }

    func retry() async {
        retrying = true
        await refresh()
        retrying = false
    }

    func set(_ prop: Prop, _ value: some Sendable, apply: (inout PurifierState) -> Void) {
        guard let client, var next = state else { return }
        apply(&next)
        state = next  // optimistic; the refresh below corrects it if the purifier disagrees
        writeGeneration += 1
        let remote = remote, viaCloud = viaCloud  // of the purifier on screen when the change was made
        Task {
            var failure: String?
            var usedCloud = false
            do {
                if viaCloud, let remote {
                    usedCloud = true
                    try await XiaomiCloud(session: remote.session).set(prop, value, did: remote.did, server: remote.server)
                } else {
                    do {
                        try await Task.detached { try client.set(prop, value) }.value
                    } catch MiIOError.timeout {
                        // It may have a new IP, which a refresh may already have found.
                        if self.client === client { _ = await rediscover() }
                        if let moved = self.client, moved !== client, moved.token == client.token {
                            try await Task.detached { try moved.set(prop, value) }.value
                        } else if let remote {
                            usedCloud = true
                            try await XiaomiCloud(session: remote.session).set(prop, value, did: remote.did, server: remote.server)
                        } else {
                            throw MiIOError.timeout
                        }
                    }
                }
                log.notice("Set \(prop.rawValue, privacy: .public) to \(String(describing: value), privacy: .public) (\(usedCloud ? "cloud" : "local", privacy: .public))")
            } catch CloudError.expired {
                signOutRemote()
            } catch {
                failure = error.localizedDescription
                log.error("Set \(prop.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
            // The cloud reports the old value for a moment after a change.
            if usedCloud { try? await Task.sleep(for: .seconds(2)) }
            await refresh()
            if let failure { self.error = failure }  // after refresh, which would otherwise clear it
        }
    }
}
