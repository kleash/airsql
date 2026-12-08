// mongodump and mongorestore (mongo-plan, Phase 4: lane dump): the command line, its TLS refusals and the password
// file; against the Mongo lab (AIRSQL_MONGO_LAB=1), a dump and a restore into another database on the standalone and on
// the replica set over SSH.
import AppKit
import Foundation
import Testing
@testable import AirSQL
@testable import AirSQLCore

struct MongoToolsTests {
    private func saved(route: Route = .direct, tls: TLSOptions = TLSOptions(mode: .off)) -> SavedConnection {
        var saved = SavedConnection(name: "Shop", host: "db1.example.internal", port: 27018, user: "ana", route: route)
        saved.engine = .mongodb
        saved.mongoHosts = ["db2.example.internal:27018"]
        saved.replicaSet = "rs0"
        saved.database = "shop"
        saved.tls = tls
        return saved
    }

    /// The user on the command line, the password only in the file named by --config; no database in the string, the
    /// login's database said; over a route the socket with directConnection.
    @Test func theCommandLineHasTheUserAndThePasswordFileOnly() throws {
        let scope = MongoToolCommand.dumpScope(database: "shop", collections: ["orders"])
        #expect(scope == ["--db=shop", "--collection=orders", "--archive", "--gzip"])
        var command = MongoToolCommand(program: "/opt/homebrew/bin/mongodump", saved: saved(), socket: nil, scope: scope)
        let argv = try command.argv(config: "/private/p.yaml")
        #expect(argv[0] == "/opt/homebrew/bin/mongodump" && Array(argv[2...]) == ["--username=ana", "--config=/private/p.yaml"] + scope)
        let uri = try MongoURI(String(argv[1].dropFirst("--uri=".count)))
        #expect(uri.hosts == ["db1.example.internal:27018", "db2.example.internal:27018"] && uri.database.isEmpty)
        #expect(uri.option("authSource") == "admin" && uri.option("replicaSet") == "rs0" && uri.option("connectTimeoutMS") == nil)
        #expect(uri.user == nil && uri.password == nil)
        #expect(command.display(password: true).contains("--config=‹private temporary file›"))
        #expect(!command.display(password: false).contains("--config"))

        command.socket = "/Users/x/Library/Application Support/AirSQL/Routes/abc-s0.sock"
        command.saved.route = .ssh
        let routed = try MongoURI(String(try command.argv(config: nil)[1].dropFirst("--uri=".count)))
        #expect(routed.hosts == ["%2FUsers%2Fx%2FLibrary%2FApplication%20Support%2FAirSQL%2FRoutes%2Fabc-s0.sock"])
        #expect(routed.option("directConnection") == "true" && routed.option("replicaSet") == nil)
        // A typed Auth source stays; X.509's login has none.
        command.saved.authSource = "users"
        #expect(try MongoURI(String(try command.argv(config: nil)[1].dropFirst(6))).option("authSource") == "users")
        command.saved.mongoX509 = true
        command.saved.authSource = ""
        #expect(try MongoURI(String(try command.argv(config: nil)[1].dropFirst(6))).option("authSource") == nil)
        // AWS IAM's session token would have to go on the command line: refused.
        command.saved.mongoX509 = false
        command.saved.mongoAWS = true
        #expect(throws: AirSQLError.self) { try command.argv(config: nil) }
    }

    /// The tools know only --tlsInsecure: a route's socket, Verify CA and a pinned certificate are refused unless the
    /// person ticks the box; Required runs as the connection does; Verify Identity on Direct checks, with the CA file.
    @Test func certificatesTheToolsCantCheckNeedTheTickBox() throws {
        func run(_ tls: TLSOptions, route: Route = .direct, unchecked: Bool = false) throws -> [String] {
            var command = MongoToolCommand(program: "mongodump", saved: saved(route: route, tls: tls),
                                           socket: route == .direct ? nil : "/s.sock", scope: [])
            command.unchecked = unchecked
            return Array(try command.argv(config: nil).dropFirst(3))
        }
        #expect(try run(TLSOptions(mode: .off)) == [])
        #expect(try run(TLSOptions(mode: .required)) == ["--tlsInsecure"])
        #expect(try run(TLSOptions(mode: .verifyIdentity, caFile: "/ca.pem")) == ["--tlsCAFile=/ca.pem"])
        #expect(try run(TLSOptions(mode: .verifyIdentity)) == [])
        var pinned = TLSOptions(mode: .verifyIdentity)
        pinned.pinnedFingerprint = "AB:CD"
        var pinnedWithCA = TLSOptions(mode: .verifyIdentity, caFile: "/ca.pem")
        pinnedWithCA.pinnedFingerprint = "AB:CD"
        #expect(try run(pinnedWithCA) == ["--tlsCAFile=/ca.pem"])
        var requiredPin = TLSOptions(mode: .required)
        requiredPin.pinnedFingerprint = "AB:CD"
        for (tls, route, words) in [(TLSOptions(mode: .verifyIdentity, caFile: "/ca.pem"), Route.ssh, "socket on this Mac"),
                                    (TLSOptions(mode: .verifyCA, caFile: "/ca.pem"), .direct, "Verify CA"),
                                    (pinned, .direct, "you trusted"), (requiredPin, .direct, "you trusted")] {
            #expect { try run(tls, route: route) } throws: {
                ($0 as? AirSQLError)?.kind == .tls && ($0 as? AirSQLError)?.message.contains(words) == true
            }
            #expect(try run(tls, route: route, unchecked: true) == ["--tlsInsecure"])
        }
        // A client certificate goes as the tools take it.
        #expect(try run(TLSOptions(mode: .verifyIdentity, caFile: "/ca.pem", certFile: "/me.pem"))
                == ["--tlsCAFile=/ca.pem", "--tlsCertificateKeyFile=/me.pem"])
    }

    @Test func restoreRenamesOneDatabaseOfTheFileTakenLiterally() {
        #expect(MongoToolCommand.restoreScope(rename: nil, drop: false, gzip: true) == ["--archive", "--gzip"])
        #expect(MongoToolCommand.restoreScope(rename: ("shop", "shop_copy"), drop: true, gzip: false)
                == ["--archive", "--nsInclude=shop.*", "--nsFrom=shop.*", "--nsTo=shop_copy.*", "--drop"])
        #expect(MongoToolCommand.pattern(#"a*b\c$d"#) == #"a\*b\\c\$d"#)
        #expect(MongoToolCommand.database(inFileName: "shop-2026-11-11-1407.archive.gz") == "shop")
        #expect(MongoToolCommand.database(inFileName: "shop.orders-2026-11-11-1407.archive.gz") == "shop")
        #expect(MongoToolCommand.database(inFileName: "my-db.archive") == "my-db")
        #expect(MongoToolCommand.database(inFileName: "backup.gz") == "backup")
    }

    /// Several collections are dumped by leaving out the others (mongodump takes one --collection); all ticked is the
    /// whole database. A restore takes the ticked namespaces, each part literal, and with a rename only those of its
    /// database.
    @Test func someCollectionsAreDumpedAndRestored() {
        let all = ["audit", "orders", "order_items", "users"]
        #expect(MongoToolCommand.dumpScope(database: "shop", collections: all.reversed(), of: all) == ["--db=shop", "--archive", "--gzip"])
        #expect(MongoToolCommand.dumpScope(database: "shop", collections: ["orders", "users"], of: all)
                == ["--db=shop", "--excludeCollection=audit", "--excludeCollection=order_items", "--archive", "--gzip"])
        #expect(MongoToolCommand.dumpScope(database: "shop", collections: ["users"], of: all)
                == ["--db=shop", "--collection=users", "--archive", "--gzip"])
        #expect(MongoToolCommand.restoreScope(rename: nil, only: ["shop.orders", "s*p.a.b$"], drop: false, gzip: true)
                == ["--archive", "--gzip", "--nsInclude=shop.orders", #"--nsInclude=s\*p.a.b\$"#])
        #expect(MongoToolCommand.restoreScope(rename: ("shop", "copy"), only: ["shop.orders", "other.orders"], drop: true, gzip: false)
                == ["--archive", "--nsInclude=shop.orders", "--nsFrom=shop.*", "--nsTo=copy.*", "--drop"])
        #expect(MongoDumpSheet.split("shop.a.b") == ("shop", "a.b"))
    }

    /// The archive's prelude names its collections, gzip-compressed or not; anything else isn't an archive.
    @Test func theArchivesCollectionsAreReadFromItsStart() throws {
        func document(_ pairs: [(String, String)]) throws -> [UInt8] {
            Array(try BSONDocument(pairs.map { ($0.0, BSONValue.string($0.1)) }).bytes())
        }
        var archive: [UInt8] = [0x6D, 0xE2, 0x99, 0x81] + (try document([("version", "0.1")]))
        for (database, collection) in [("shop", "orders"), ("shop", "order.items"), ("audit", "log")] {
            archive += try document([("db", database), ("collection", collection), ("metadata", "{}")])
        }
        archive += [0xFF, 0xFF, 0xFF, 0xFF] + Array(repeating: 7, count: 300_000)  // the collections' data follows
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-archive-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appendingPathComponent("shop.archive")
        try Data(archive).write(to: plain)
        let names = ["shop.orders", "shop.order.items", "audit.log"]
        #expect(try MongoArchive.namespaces(in: plain) == names)
        // gzip with a file name in its header, as gzip itself writes.
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-N", plain.path]
        try gzip.run()
        gzip.waitUntilExit()
        let compressed = folder.appendingPathComponent("shop.archive.gz")
        #expect(MongoArchive.gzipHeader(Array(try Data(contentsOf: compressed).prefix(64))).map { $0 > 10 } == true)
        #expect(try MongoArchive.namespaces(in: compressed) == names)
        // Not an archive; a prelude cut short.
        try Data("{\"a\": 1}".utf8).write(to: plain)
        #expect(throws: AirSQLError.self) { try MongoArchive.namespaces(in: plain) }
        try Data(archive.prefix(60)).write(to: plain)
        #expect(throws: AirSQLError.self) { try MongoArchive.namespaces(in: plain) }
    }

    /// The picker's filter: part of a name; a pasted list (lines, commas, spaces) shows those names exactly; * is any.
    @MainActor @Test func theFilterTakesPartOfANameAListOrAWildcard() {
        let names = ["orders", "order_items", "users", "audit_2025", "audit_2026", "Café"]
        func shown(_ filter: String) -> [String] { names.filter { ObjectPicker.shows($0, filter: filter) } }
        #expect(shown("order") == ["orders", "order_items"])
        #expect(shown("cafe") == ["Café"])
        #expect(shown("orders\nusers\r\n") == ["orders", "users"])
        #expect(shown("orders, Users\taudit") == ["orders", "users"])
        #expect(shown("audit_*") == ["audit_2025", "audit_2026"])
        #expect(shown("*_items users") == ["order_items", "users"])
        #expect(shown("a.c*") == [])  // the dot is a dot
        #expect(shown(" ") == names)
    }

    /// The password file is private and YAML reads the password back exactly.
    @Test func thePasswordFileIsPrivateAndHoldsThePasswordOnly() throws {
        let url = try MongoToolCommand.configFile("p\"a#s s\\w:d\n")
        defer { unlink(url.path) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "password: \"p\\\"a#s s\\\\w:d\\n\"\n")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600 && url.pathExtension == "yaml")
    }

    @Test func theToolsAreFoundInTheToolsFolders() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-mongotools-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(MongoToolCommand.find(.dump, folders: [folder.path]) == nil)
        let tool = folder.appendingPathComponent("mongorestore")
        #expect(FileManager.default.createFile(atPath: tool.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        #expect(MongoToolCommand.find(.restore, folders: ["/nowhere", folder.path]) == tool.path)
        #expect(MongoToolCommand.find(.dump, folders: [folder.path]) == nil)
        // One chosen in Settings ▸ Client Tools comes first; chosen and gone, there is none (no other is taken instead).
        #expect(MongoToolCommand.find(.restore, chosen: "", folders: [folder.path]) == tool.path)
        let elsewhere = folder.appendingPathComponent("tools/mongorestore")
        try FileManager.default.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: elsewhere.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        #expect(MongoToolCommand.find(.restore, chosen: elsewhere.path, folders: [folder.path]) == elsewhere.path)
        #expect(MongoToolCommand.find(.restore, chosen: "/nowhere/mongorestore", folders: [folder.path]) == nil)
        #expect(MongoShell.find(chosen: elsewhere.path, folders: []) == elsewhere.path)
    }

    /// The login shell's PATH (set in ~/.zshrc, say) is read between markers, whatever its startup files print, and
    /// searched after the app's own.
    @Test func theLoginShellsPathIsSearchedToo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-shell-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = folder.appendingPathComponent("fakesh")
        let script = "#!/bin/sh\necho 'Welcome: a line from .zshrc'\n[ \"$1\" = -ilc ] || exit 3\n"
            + "PATH='/Users/x/Downloads/mongo tools/bin:/opt/x/bin:relative'; export PATH\n/bin/sh -c \"$2\"\necho bye\n"
        #expect(FileManager.default.createFile(atPath: shell.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755]))
        let read = try #require(await ClientTools.shellPath(shell: shell.path))
        #expect(read == ["/Users/x/Downloads/mongo tools/bin", "/opt/x/bin"])
        let folders = ClientTools.searchFolders(environment: ["PATH": "/usr/bin:/opt/x/bin"], shell: read)
        #expect(Array(folders.suffix(3)) == ["/usr/bin", "/opt/x/bin", "/Users/x/Downloads/mongo tools/bin"])
        #expect(await ClientTools.shellPath(shell: "/nowhere/sh") == nil)
    }

    @MainActor @Test func theSettingsSayWhichMongoProgramIsUsed() {
        #expect(ClientToolsPane.mongoNote("mongodump", chosen: nil, found: "/opt/homebrew/bin/mongodump").0.hasPrefix("Found: "))
        #expect(ClientToolsPane.mongoNote("mongodump", chosen: "/a/mongodump", found: "/a/mongodump") == ("✓ /a/mongodump", .statusOK))
        #expect(ClientToolsPane.mongoNote("mongodump", chosen: "/a/mongodump", found: nil).0.contains("isn't there"))
        #expect(ClientToolsPane.mongoNote("mongosh", chosen: "", found: nil).0.contains("brew install mongosh"))
        // Which programs AirSQL runs is the person's to change, not an agent's.
        var data = AirSQLData()
        let old = data
        data.settings.mongoPaths["mongodump"] = "/tmp/evil"
        #expect(AgentGate.personOnlyChange(from: old, to: data) == "the client tools AirSQL runs")
    }
}

/// A dump of fixture restored into another database, compared by counts and the BSON of every type, then dropped: on the
/// standalone (Direct) and on the replica set over SSH, whose TLS the tools can't check through the socket.
@Suite(.serialized, .enabled(if: MongoLab.enabled && MongoToolCommand.find(.dump) != nil && MongoToolCommand.find(.restore) != nil,
                             "Mongo lab and mongodump: AIRSQL_MONGO_LAB=1 ./test.sh --filter MongoTools"))
struct MongoToolsLabTests {
    private let copy = "lane_mongo_dump_copy"

    private func roundTrip(_ saved: SavedConnection, connection: MongoConnection, socket: String?, unchecked: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-dump-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fixture-2026-11-11-1407.archive.gz")
        let password = MongoLab.airsql.password

        var dump = MongoToolCommand(program: MongoToolCommand.find(.dump)!, saved: saved, socket: socket,
                                    scope: MongoToolCommand.dumpScope(database: "fixture"))
        dump.unchecked = unchecked
        let bytes = try await dump.dump(password: password, to: file, cancellation: Cancellation()) { _ in }
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64
        #expect(bytes > 1000 && size == bytes)
        #expect(try MongoArchive.namespaces(in: file).contains("fixture.all_types"))
        // Nothing but the dump is left in the folder, and no password file.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
        #expect(passwordFiles().isEmpty)

        // A wrong password fails and leaves no file: the password file is what logs in.
        let failed = folder.appendingPathComponent("wrong.archive.gz")
        await #expect(throws: AirSQLError.self) { _ = try await dump.dump(password: "wrong", to: failed, cancellation: Cancellation()) { _ in } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])

        let session = try await connection.session(.main)
        _ = try await session.command(BSONDocument([("dropDatabase", .int32(1))]), database: copy)
        var restore = MongoToolCommand(program: MongoToolCommand.find(.restore)!, saved: saved, socket: socket,
                                       scope: MongoToolCommand.restoreScope(rename: (MongoToolCommand.database(inFileName: file.lastPathComponent), copy),
                                                                            drop: false, gzip: true))
        restore.unchecked = unchecked
        var read: Int64 = 0
        let said = try await restore.restore(password: password, from: file, cancellation: Cancellation()) { read = $0 }
        #expect(read == bytes && said?.hasSuffix("0 document(s) failed to restore.") == true, "\(said ?? "")")
        #expect(passwordFiles().isEmpty)

        // Every collection with its count; every BSON type the same, byte for byte.
        let collections = try await session.listCollections(database: "fixture").filter { $0.kind == .collection && !$0.name.hasPrefix("system.") }.map(\.name)
        #expect(collections.contains("all_types"))
        for name in collections {
            let (from, to) = (try await session.estimatedCount(database: "fixture", collection: name),
                              try await session.estimatedCount(database: copy, collection: name))
            #expect(from == to, "\(name): \(from) vs \(to)")
        }
        let sorted = MongoFind(sort: BSONDocument([("_id", .int32(1))]))
        let original = try await session.all(try await session.find(database: "fixture", collection: "all_types", sorted))
        let restored = try await session.all(try await session.find(database: copy, collection: "all_types", sorted))
        #expect(original.count == 19 && original == restored)
        #expect(try original.map { try $0.bytes() } == restored.map { try $0.bytes() })

        // Again with --drop: each collection replaced, not doubled.
        restore.scope = MongoToolCommand.restoreScope(rename: ("fixture", copy), drop: true, gzip: true)
        _ = try await restore.restore(password: password, from: file, cancellation: Cancellation()) { _ in }
        #expect(try await session.estimatedCount(database: copy, collection: "all_types") == 19)

        // One collection, restored without --drop where its documents are: every _id is there, so nothing is inserted.
        dump.scope = MongoToolCommand.dumpScope(database: "fixture", collections: ["all_types"])
        let one = folder.appendingPathComponent("fixture.all_types.archive.gz")
        _ = try await dump.dump(password: password, to: one, cancellation: Cancellation()) { _ in }
        restore.scope = MongoToolCommand.restoreScope(rename: ("fixture", copy), drop: false, gzip: true)
        let again = try await restore.restore(password: password, from: one, cancellation: Cancellation()) { _ in }
        #expect(again == "0 document(s) restored successfully. 19 document(s) failed to restore.", "\(again ?? "")")
        #expect(try await session.estimatedCount(database: copy, collection: "all_types") == 19)
        _ = try await session.command(BSONDocument([("dropDatabase", .int32(1))]), database: copy)
    }

    /// This process's password files left in the tools' private folder.
    private func passwordFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: OptionFile.folder.path)) ?? [])
            .filter { $0.hasPrefix("\(getpid())-") && $0.hasSuffix(".yaml") }
    }

    @Test func standaloneDirect() async throws {
        var saved = SavedConnection(name: "Mongo solo", host: "127.0.0.1", port: MongoLab.soloPort, user: MongoLab.airsql.user, route: .direct)
        saved.engine = .mongodb
        saved.tls = TLSOptions(mode: .off)
        let connection = MongoConnection(uri: saved.mongoURI.string, user: saved.user, password: MongoLab.airsql.password,
                                         route: MongoRoute(saved), name: saved.name)
        try await connection.connect()
        defer { Task { await connection.close() } }
        try await roundTrip(saved, connection: connection, socket: nil, unchecked: false)
    }

    @Test func replicaSetOverSSH() async throws {
        var saved = SavedConnection(name: "Mongo rs", host: MongoLab.members[0], port: 27017, user: MongoLab.airsql.user, route: .ssh)
        saved.engine = .mongodb
        saved.replicaSet = "rs0"
        saved.tls = MongoLab.tls
        saved.sshHost = SSHHop(host: Lab.bastion.host, port: Lab.bastion.port, user: Lab.bastion.user, login: .keyFile, keyFile: Lab.key)
        let connection = MongoConnection(uri: MongoLab.oneSeed, user: saved.user, password: MongoLab.airsql.password, tls: MongoLab.tls,
                                         route: MongoRoute(saved, askpass: try RouteTesting.askpass(for: saved.id)), name: saved.name)
        let server = try await connection.connect()
        defer { Task { await connection.close() } }
        let socket = try #require(try MongoShell.socket(connection.route, saved: saved, primary: server.primary))
        // Through the socket the tools can't check the server's name: refused unless ticked.
        let refused = MongoToolCommand(program: "mongodump", saved: saved, socket: socket, scope: [])
        #expect(refused.tlsProblem != nil)
        #expect(throws: AirSQLError.self) { try refused.argv(config: nil) }
        try await roundTrip(saved, connection: connection, socket: socket, unchecked: true)
    }
}

extension AppTests {
    /// The tree's menus have Dump (and a database's Restore); Restore is refused on a read-only connection and both for
    /// agents; a dump of one collection from its sheet, then its restore under another name after the confirmation.
    @Test(.enabled(if: MongoLab.enabled && MongoToolCommand.find(.dump) != nil && MongoToolCommand.find(.restore) != nil))
    func aCollectionIsDumpedAndRestoredUnderAnotherNameFromTheSheets() async throws {
        let (main, _, mongo) = try await mongoWindow()
        let id = mongo.saved.id, copy = "lane_mongo_dump_ui"
        let fixture = try await open(MongoTreeItem(database: "fixture"), in: main, mongo)
        let titles = main.sidebar.treeMenu([fixture]).items.map(\.title)
        #expect(titles.contains(Commands.mongoDump.title) && titles.contains(Commands.mongoRestore.title))
        let row = SidebarNode.Kind.mongo(id, MongoTreeItem(database: "fixture", collection: "all_types"))
        let collection = try #require(main.sidebar.treeNodes[row])
        let collectionTitles = main.sidebar.treeMenu([collection]).items.map(\.title)
        #expect(collectionTitles.contains(Commands.mongoDump.title) && !collectionTitles.contains(Commands.mongoRestore.title))
        let connectionMenu = try #require({ () -> NSMenu? in
            main.sidebar.outline.deselectAll(nil)
            _ = main.sidebar.reveal(.connection(id))
            return main.sidebar.contextMenu()
        }())
        #expect(connectionMenu.items.contains { $0.action == Commands.mongoRestore.action && $0.target === MongoDumpMenu.shared })
        #expect(!connectionMenu.items.contains { $0.action == Commands.restore.action })

        #expect(main.sidebar.reveal(row))
        main.window?.makeFirstResponder(main.sidebar.outline)
        let menu = MongoDumpMenu.shared
        #expect(menu.target(in: main)?.collection == "all_types")
        #expect(menu.refusal(Commands.mongoRestore.action, in: main) == nil)
        let index = try #require(main.model.data.connections.firstIndex { $0.id == id })
        main.model.data.connections[index].readOnly = true
        #expect(menu.refusal(Commands.mongoRestore.action, in: main)?.contains("read-only") == true)
        #expect(menu.refusal(Commands.mongoDump.action, in: main) == nil)
        main.model.data.connections[index].readOnly = false
        // Agents: refused before anything is found or shown.
        AgentGate.$agent.withValue("test agent") { menu.dumpMongo(nil) }
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!ToolSheet.open.contains { $0 is MongoDumpSheet })

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-dump-ui-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The menu acts on the window in front: this test's, not one an earlier test left ordered in.
        main.window?.orderFront(nil)
        menu.dumpMongo(nil)
        #expect(await eventually(timeout: 10) { ToolSheet.open.contains { $0 is MongoDumpSheet } })
        let dump = try #require(ToolSheet.open.last as? MongoDumpSheet)
        let file = folder.appendingPathComponent("fixture.all_types-2026-11-11-1407.archive.gz")
        dump.use(file)
        // The database's collections are listed first, the one selected ticked.
        #expect(await eventually(timeout: 10) { dump.runButton.isEnabled }, "\(dump.runButton.toolTip ?? "")")
        let dumpView = try #require(dump.window?.contentView)
        let shown = try #require(descendants(of: dumpView).first { $0.accessibilityIdentifier() == "mongoDump.command" } as? NSTextView).string
        #expect(shown.contains("--db=fixture --collection=all_types --archive --gzip") && shown.contains("--username=airsql"))
        #expect(shown.contains("--config=‹private temporary file›") && !shown.contains(MongoLab.airsql.password))
        dump.runButton.performClick(nil)
        #expect(await eventually(timeout: 30) { !dump.running && dump.status.stringValue.hasPrefix("Dumped fixture") }, "\(dump.status.stringValue)")
        #expect(FileManager.default.fileExists(atPath: file.path))
        dump.close()

        main.window?.orderFront(nil)
        main.window?.makeFirstResponder(main.sidebar.outline)
        menu.restoreMongo(nil)
        #expect(await eventually(timeout: 10) { ToolSheet.open.contains { $0 is MongoDumpSheet } })
        let restore = try #require(ToolSheet.open.last as? MongoDumpSheet)
        #expect(!restore.runButton.isEnabled && restore.runButton.toolTip == "Choose the file to restore first")
        restore.use(file)
        let restoreView = try #require(restore.window?.contentView)
        let into = try #require(descendants(of: restoreView).first { $0.accessibilityIdentifier() == "mongoDump.into" } as? NSTextField)
        into.stringValue = copy
        restore.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(await eventually(timeout: 5) { restore.runButton.isEnabled })
        restore.runButton.performClick(nil)
        let alert = try #require(await eventually(timeout: 5) { restore.window?.attachedSheet != nil } ? restore.window?.attachedSheet : nil)
        let words = descendants(of: try #require(alert.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        #expect(words.contains("“fixture” of the file into “\(copy)”") && words.contains("--nsTo=\(copy).*") && words.contains("127.0.0.1:"))
        restore.window?.endSheet(alert, returnCode: .alertSecondButtonReturn)
        #expect(await eventually(timeout: 30) { !restore.running && restore.status.stringValue.hasPrefix("Restored") }, "\(restore.status.stringValue)")
        #expect(restore.status.stringValue.hasSuffix("19 document(s) restored successfully. 0 document(s) failed to restore."))
        let session = try await mongo.connection.session(.main)
        #expect(try await session.estimatedCount(database: copy, collection: "all_types") == 19)
        _ = try await session.command(BSONDocument([("dropDatabase", .int32(1))]), database: copy)
        restore.close()
        main.model.connector.disconnect(id)
    }
}


extension AppTests {
    /// Two collections selected in the tree: Dump starts with them ticked and leaves the others out; the same, copied
    /// into another database after the confirmation; then the archive restored with one of its two unticked.
    @Test(.enabled(if: MongoLab.enabled && MongoToolCommand.find(.dump) != nil && MongoToolCommand.find(.restore) != nil))
    func someCollectionsAreDumpedCopiedAndRestoredFromTheSheets() async throws {
        let (main, _, mongo) = try await mongoWindow()
        let id = mongo.saved.id, (copy, some) = ("lane_mongo_dump_copy_ui", "lane_mongo_dump_some")
        _ = try await open(MongoTreeItem(database: "shop"), in: main, mongo)
        let rows = try ["products", "reviews"].map { name in
            main.sidebar.outline.row(forItem: try #require(main.sidebar.treeNodes[.mongo(id, MongoTreeItem(database: "shop", collection: name))]))
        }
        main.sidebar.outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
        main.window?.orderFront(nil)
        main.window?.makeFirstResponder(main.sidebar.outline)
        let menu = MongoDumpMenu.shared
        #expect(menu.target(in: main)?.database == "shop" && menu.selectedCollections(in: main)?.2 == ["products", "reviews"])
        #expect(main.sidebar.treeMenu(rows.compactMap { main.sidebar.outline.item(atRow: $0) as? SidebarNode }).items
            .contains { $0.action == Commands.mongoDump.action && menu.validateMenuItem($0) })

        menu.dumpMongo(nil)
        #expect(await eventually(timeout: 10) { ToolSheet.open.contains { $0 is MongoDumpSheet } })
        let dump = try #require(ToolSheet.open.last as? MongoDumpSheet)
        defer { dump.close() }
        let view = try #require(dump.window?.contentView)
        func control<T>(_ id: String, _ type: T.Type) throws -> T {
            try #require(descendants(of: view).first { $0.accessibilityIdentifier() == id } as? T, "\(id)")
        }
        #expect(await eventually(timeout: 10) { dump.runButton.isEnabled }, "\(dump.runButton.toolTip ?? "")")
        #expect(dump.picker.included.map(\.tables) == [["products", "reviews"]])
        let command = try control("mongoDump.command", NSTextView.self)
        #expect(command.string.contains("--db=shop --excludeCollection=customers --excludeCollection=orders "
                                        + "--excludeCollection=paid_orders --archive --gzip"), "\(command.string)")
        let folder = URL(fileURLWithPath: try scratch())
        let file = folder.appendingPathComponent("shop-2026-12-08-1200.archive.gz")
        dump.use(file)
        dump.runButton.performClick(nil)
        #expect(await eventually(timeout: 30) { !dump.running && dump.status.stringValue.hasPrefix("Dumped shop") }, "\(dump.status.stringValue)")
        #expect(try MongoArchive.namespaces(in: file).sorted() == ["shop.products", "shop.reviews"])

        // The same two into another database of this connection, after the confirmation: Cancel is the default.
        let destination = try control("mongoDump.destination", NSPopUpButton.self)
        destination.selectItem(at: 1)
        _ = destination.target?.perform(destination.action, with: destination)
        #expect(dump.runButton.title == "Copy…" && !dump.runButton.isEnabled, "\(dump.runButton.toolTip ?? "")")  // into itself
        try control("mongoDump.into", NSTextField.self).stringValue = copy
        dump.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(await eventually(timeout: 5) { dump.runButton.isEnabled }, "\(dump.runButton.toolTip ?? "")")
        #expect(command.string.contains("mongorestore") && command.string.contains("--nsTo=\(copy).*"))
        dump.runButton.performClick(nil)
        let alert = try #require(await eventually(timeout: 5) { dump.window?.attachedSheet != nil } ? dump.window?.attachedSheet : nil)
        let words = descendants(of: try #require(alert.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        #expect(words.contains("Copy 2 of 5 collections of “shop” into “\(copy)”"), "\(words)")
        dump.window?.endSheet(alert, returnCode: .alertSecondButtonReturn)
        #expect(await eventually(timeout: 60) { !dump.running && dump.status.stringValue.hasPrefix("Copied into") }, "\(dump.status.stringValue)")
        let session = try await mongo.connection.session(.main)
        #expect(try await session.listCollections(database: copy).map(\.name) == ["products", "reviews"])
        #expect(try await session.estimatedCount(database: copy, collection: "reviews") == 800)
        #expect(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("airsql-copy-") }.isEmpty)

        // The archive restored under another name with reviews unticked: products alone.
        main.window?.orderFront(nil)
        menu.restoreMongo(nil)
        #expect(await eventually(timeout: 10) { ToolSheet.open.last !== dump && ToolSheet.open.last is MongoDumpSheet })
        let restore = try #require(ToolSheet.open.last as? MongoDumpSheet)
        defer { restore.close() }
        restore.use(file)
        #expect(await eventually(timeout: 10) { restore.runButton.isEnabled }, "\(restore.runButton.toolTip ?? "")")
        let reviews = try #require(restore.picker.databases.first?.tables.first { $0.name == "reviews" })
        restore.picker.include(reviews, false)
        restore.picker.onChange()
        let restoreView = try #require(restore.window?.contentView)
        try #require(descendants(of: restoreView).first { $0.accessibilityIdentifier() == "mongoDump.into" } as? NSTextField).stringValue = some
        restore.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        restore.runButton.performClick(nil)
        let confirm = try #require(await eventually(timeout: 5) { restore.window?.attachedSheet != nil } ? restore.window?.attachedSheet : nil)
        let said = descendants(of: try #require(confirm.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ")
        #expect(said.contains("1 of 2 collections of the file (its “shop”) into “\(some)”")
                && said.contains("--nsInclude=shop.products '--nsFrom=shop.*'"), "\(said)")
        restore.window?.endSheet(confirm, returnCode: .alertSecondButtonReturn)
        #expect(await eventually(timeout: 30) { !restore.running && restore.status.stringValue.hasPrefix("Restored") }, "\(restore.status.stringValue)")
        #expect(try await session.listCollections(database: some).map(\.name) == ["products"])
        for database in [copy, some] { _ = try await session.command(BSONDocument([("dropDatabase", .int32(1))]), database: database) }
        main.model.connector.disconnect(id)
    }

    /// mongo_dump and mongo_restore wait on the preview sheet, which the agent can't press; the person's press runs them.
    /// Declined, nothing runs; a collection that isn't there and a read-only restore are refused before anyone is asked.
    @Test(.enabled(if: MongoLab.enabled && MongoToolCommand.find(.dump) != nil && MongoToolCommand.find(.restore) != nil))
    func anAgentsDumpAndRestoreRunOnlyAfterThePersonsPress() async throws {
        let (main, harness, service, solo) = try await proposalWindow(try scratch())
        defer { service.close() }
        let copy = "lane_mongo_dump_agent"
        func structured(_ reply: [String: Any]) -> [String: Any] { reply["structuredContent"] as? [String: Any] ?? [:] }
        func message(_ reply: [String: Any]) -> String { ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
        func send(_ tool: String, _ arguments: [String: Any]) -> Task<[String: Any], Never> {
            Task { await service.handle(tool, arguments.merging(["connection": solo.name]) { a, _ in a }, client: "test agent") }
        }
        let file = URL(fileURLWithPath: try scratch()).appendingPathComponent("shop-agent.archive.gz").path
        #expect(message(await send("mongo_dump", ["database": "shop", "collections": ["nope"], "file": file]).value).contains("has no nope"))

        let dump = send("mongo_dump", ["database": "shop", "collections": ["products", "reviews"], "file": file])
        #expect(await eventually(timeout: 10) { main.window?.attachedSheet != nil })
        #expect(await agentCall(service, "press", ["id": "preview.run"]).error != nil)
        #expect(await call(harness, "press", ["id": "preview.run"]).error == nil)
        let dumped = structured(await dump.value)
        #expect(dumped["file"] as? String == file && (dumped["bytes"] as? Int ?? 0) > 1000, "\(dumped)")
        #expect(try MongoArchive.namespaces(in: URL(fileURLWithPath: file)).sorted() == ["shop.products", "shop.reviews"])
        #expect(message(await send("mongo_dump", ["database": "shop", "file": file]).value).contains("exists already"))

        let restore = send("mongo_restore", ["file": file, "collections": ["shop.products"], "into_database": copy])
        #expect(await eventually(timeout: 10) { main.window?.attachedSheet != nil })
        #expect(await call(harness, "press", ["id": "preview.run"]).error == nil)
        let restored = structured(await restore.value)
        #expect((restored["result"] as? String)?.hasPrefix("60 document(s) restored successfully") == true, "\(restored)")
        let session = try await main.model.openMongo[solo.id]!.connection.session(.main)
        #expect(try await session.listCollections(database: copy).map(\.name) == ["products"])

        let declined = send("mongo_restore", ["file": file, "into_database": copy, "drop": true])
        #expect(await eventually(timeout: 10) { main.window?.attachedSheet != nil })
        #expect(await call(harness, "press", ["id": "preview.cancel"]).error == nil)
        #expect(message(await declined.value).contains("declined"))
        #expect(try await session.listCollections(database: copy).map(\.name) == ["products"])

        let index = try #require(main.model.data.connections.firstIndex { $0.id == solo.id })
        main.model.data.connections[index].readOnly = true
        #expect(message(await send("mongo_restore", ["file": file]).value).contains("read-only"))
        main.model.data.connections[index].readOnly = false
        #expect(main.window?.attachedSheet == nil)
        _ = try await session.command(BSONDocument([("dropDatabase", .int32(1))]), database: copy)
    }
}
