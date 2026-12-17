import Darwin
import Foundation

/// Test Route: goes through a connection's proxy and SSH hosts, then sees whether each database server takes a connection
/// from there. It never logs in to the database, and nothing stays open.
public enum RouteTest {
    /// Runs the steps in order; `report` gets them all as text, a line each, whenever one changes (on any thread). Every
    /// server is tried, also after one that failed. The last text, and whether every step went well.
    public static func run(_ saved: SavedConnection, proxyPassword: String, askpass: AskpassServer?,
                           report: @escaping (String) -> Void) async -> (text: String, reached: Bool) {
        let steps = Steps(report)
        do {
            let servers = [(saved.host, saved.port ?? saved.engine.defaultPort)]
                + (saved.engine == .mongodb ? saved.mongoHosts.compactMap(MongoURI.split).map { ($0.host, $0.port ?? 27017) } : [])
            if saved.route == .proxy {
                for (host, port) in servers where !saved.mongoSRV {
                    steps.next("\(saved.proxy.kind.title) proxy \(saved.proxy.host) to \(host):\(port)")
                    do { try await throughProxy(saved.proxy, proxyPassword, host, port) } catch { steps.fail(error) }
                }
            } else {
                try await throughSSH(saved, proxyPassword, askpass, saved.mongoSRV ? [] : servers, steps)
            }
        } catch {
            steps.fail(error)
        }
        return steps.finish(saved.mongoSRV ? "The servers DNS lists for \(saved.host) aren't tried here: use Test Connection." : nil)
    }

    /// The proxy's answer to CONNECT says whether it reached host:port.
    private static func throughProxy(_ proxy: ProxySettings, _ password: String, _ host: String, _ port: Int) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { close(try ProxyConnect.open(proxy, password: password, host: host, port: port).fd) })
            }
        }
    }

    private static func throughSSH(_ saved: SavedConnection, _ proxyPassword: String, _ askpass: AskpassServer?,
                                   _ servers: [(host: String, port: Int)], _ steps: Steps) async throws {
        guard let askpass else { throw AirSQLError(.other, "This route's SSH needs somewhere to ask for passwords.") }
        // Names of its own: the connection may be open meanwhile.
        let name = "-test"
        var relay: ProxyRelay?
        defer { relay?.close() }
        if saved.route == .sshProxy {
            steps.next("\(saved.proxy.kind.title) proxy \(saved.proxy.host)")
            let (host, port) = try await SSHConfig.firstHopAddress(saved)
            steps.next("\(saved.proxy.kind.title) proxy \(saved.proxy.host) to \(host):\(port)", replacing: true)
            try await throughProxy(saved.proxy, proxyPassword, host, port)
            relay = try ProxyRelay(socket: RouteFolder.base(for: saved.id) + name + ".proxy", proxy: saved.proxy,
                                   password: proxyPassword, host: host, port: port)
        }
        let tunnel: Tunnel
        do {
            tunnel = try await Tunnel.open(saved, askpass: askpass, proxySocket: relay?.socket,
                                           forwards: servers.isEmpty ? nil : servers, name: name) { step in
                if step.hasPrefix("SSH to ") { steps.next(step) }
            }
        } catch {
            throw relay?.lastError ?? error
        }
        defer { tunnel.close() }
        for (server, socket) in zip(servers, tunnel.sockets) {
            steps.next("\(saved.sshHost.host) to \(server.host):\(server.port)")
            do {
                try await reach(server, through: tunnel, at: socket, ssh: saved.sshHost.host, mongo: saved.engine == .mongodb)
            } catch { steps.fail(error) }
        }
    }

    /// ssh takes a connection to its socket at once, and only then tries the server: so something has to come back.
    /// MySQL greets first. MongoDB answers a hello, or hangs up on it when it wants TLS; either way it is there.
    private static func reach(_ server: (host: String, port: Int), through tunnel: Tunnel, at socket: String, ssh: String,
                              mongo: Bool) async throws {
        // shortcut: ssh doesn't say which server a failure is about, so a late one of an earlier server that timed out
        // would count here; a tunnel per server would tell, at the price of a login each.
        func failures() -> Int { tunnel.errorOutput.components(separatedBy: ": open failed: ").count }
        let before = failures(), name = "\(server.host):\(server.port)"
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard var address = Askpass.unixAddress(socket), withUnsafePointer(to: &address, { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }) == 0 else { throw AirSQLError(.noRoute, "The route didn't take the connection.") }
        if mongo { _ = try hello().withUnsafeBytes { ProxyConnect.writeAll(fd, $0) } }
        let deadline = Date().addingTimeInterval(20)
        var ended = false
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            if failures() > before, let failure = ErrorMapping.forward(tunnel.errorOutput, host: ssh, servers: [name]) { throw failure }
            if !tunnel.isRunning { throw AirSQLError(.disconnected, "The SSH tunnel closed.", details: tunnel.errorOutput) }
            // Hung up: that round waited for ssh's reason, if it has one.
            if ended { return }
            var byte: UInt8 = 0
            let count = recv(fd, &byte, 1, MSG_DONTWAIT)
            if count > 0 { return }
            ended = count == 0 || errno != EAGAIN && errno != EINTR
        }
        throw AirSQLError(.timeout, "The SSH host \(ssh) got no answer from \(name) within 20 s: a firewall between them may be "
            + "dropping the connection.")
    }

    /// MongoDB's hello as it goes over the network (OP_MSG), which needs no login.
    private static func hello() throws -> [UInt8] {
        let body = try [0, 0, 0, 0, 0] + BSONDocument([("hello", .int32(1)), ("$db", .string("admin"))]).bytes()
        return [Int32(16 + body.count), 1, 0, 2013].flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } } + body
    }

    /// The steps so far, as text: "✓ SSH to … (1 of 1), 210 ms", "✗ bastion to db1:27017: why", "… bastion to db2:27017".
    private final class Steps: @unchecked Sendable {
        private let lock = NSLock(), report: (String) -> Void
        private var lines: [String] = [], current: String?, started = Date(), failed = false

        init(_ report: @escaping (String) -> Void) { self.report = report }

        /// The step under way went well; `name` is the next (or only says more about the same one: `replacing`).
        func next(_ name: String?, replacing: Bool = false) {
            lock.locked {
                if let current, !replacing { lines.append("✓ \(current), \(Int(Date().timeIntervalSince(started) * 1000)) ms") }
                if !replacing { started = Date() }
                current = name
                report((lines + (name.map { ["… " + $0] } ?? [])).joined(separator: "\n"))
            }
        }

        /// The step under way failed.
        func fail(_ error: Error) {
            lock.locked {
                lines.append("✗ \(current ?? "Route"): \(error.localizedDescription)")
                (current, failed) = (nil, true)
                report(lines.joined(separator: "\n"))
            }
        }

        func finish(_ note: String?) -> (text: String, reached: Bool) {
            next(nil)
            return lock.locked { ((lines + (note.map { [$0] } ?? [])).joined(separator: "\n"), !failed) }
        }
    }
}
