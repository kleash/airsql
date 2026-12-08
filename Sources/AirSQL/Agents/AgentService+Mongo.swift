import AirSQLCore
import AppKit

/// Agents and MongoDB tabs (mongo-plan, Agents): mongo_open puts a find or a pipeline in a new tab marked as proposed,
/// never run, as open_in_console does with SQL; context and read_console report the collection and pipeline tabs.

/// A collection or pipeline tab as agents see it. Both MongoDB tab controllers conform.
@MainActor
protocol AgentMongoTab: NSViewController {
    var agentKind: String { get }
    var database: String { get }
    var agentCollection: String { get }
    /// The fields as typed: the query bar's, or the pipeline with its options.
    var agentFields: [(String, String)] { get }
    var source: MongoDocumentSource { get }
    var viewer: GridViewer { get }
    var loading: Task<Void, Never>? { get }
    var problem: String? { get }
    /// Reads started: 0 while nothing has run (a proposed tab before Run).
    var reads: Int { get }
}

extension MongoCollectionController: AgentMongoTab {
    var agentKind: String { "collection" }
    var agentCollection: String { name }
    var agentFields: [(String, String)] {
        let query = bar.query
        return [("filter", query.filter), ("projection", query.projection), ("sort", query.sort), ("skip", query.skip),
                ("limit", query.limit), ("collation", query.collation), ("hint", query.hint), ("maxTimeMS", query.maxTimeMS)]
    }
}

extension MongoAggregationController: AgentMongoTab {
    var agentKind: String { "aggregation" }
    var agentCollection: String { collection }
    var agentFields: [(String, String)] {
        [("pipeline", editor.string), ("collation", collation.stringValue), ("maxTimeMS", maxTime.stringValue)]
    }
}

/// The band on a tab an agent proposed: who proposed it, and that nothing ran; Dismiss hides it.
@MainActor
final class AgentProposalBar: NSView {
    init(agent: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let text = "Proposed by \(agent): review, then Run. Nothing has run yet."
        let image = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = .accent
        image.setContentHuggingPriority(.required, for: .horizontal)
        let words = label(text, font: .systemFont(ofSize: 12), wraps: true)
        words.setAccessibilityIdentifier("mongo.proposalText")
        let dismiss = button("Dismiss", id: "mongo.proposalDismiss", tip: "Hide this notice; the query stays as it is",
                             target: self, action: #selector(dismissed(_:)))
        dismiss.controlSize = .small
        let row = NSStackView(views: [image, words])
        row.addView(dismiss, in: .trailing)
        row.spacing = Spacing.unit
        let ground = SurfaceView(NSColor.accent.withAlphaComponent(0.12))
        ground.setAccessibilityIdentifier("mongo.proposal")
        addSubview(ground)
        ground.pin(to: self)
        addSubview(row)
        row.pin(to: self, insets: NSEdgeInsets(top: 5, left: Spacing.double, bottom: 5, right: Spacing.unit))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func dismissed(_ sender: Any?) { removeFromSuperview() }
}

extension MainWindowController {
    /// mongo_open's tab: always a new one, holding the find or the pipeline, which waits for the person's Run.
    func open(_ proposal: MongoProposal, title: String, agent: String, connection: UUID) -> Tab {
        if let pipeline = proposal.pipeline {
            let content = MongoAggregationController(model: model, connection: connection, database: proposal.database,
                                                     collection: proposal.collection)
            content.proposedBy = agent
            let tab = open(content, title: title, connection: connection)
            _ = content.view  // its own first pipeline goes in as it loads; the proposal replaces it
            content.editor.string = pipeline
            content.collation.stringValue = proposal.query.collation
            return tab
        }
        let info = model.openMongo[connection]?.collections[proposal.database]?.first { $0.name == proposal.collection }
            ?? MongoCollectionInfo(name: proposal.collection, kind: .collection)
        let content = MongoCollectionController(model: model, connection: connection, database: proposal.database, collection: info)
        content.proposedBy = agent
        content.bar.query = proposal.query
        return open(content, title: title, connection: connection)
    }
}

extension AgentService {
    func mongoOpen(_ arguments: [String: Any], client: String) throws -> [String: Any] {
        let target = try self.target(arguments)
        let proposal = try target.mongoProposal(arguments)
        guard let main else { throw AirSQLError(.other, "AirSQL has no main window open to put the tab in.") }
        let name = (arguments["title"] as? String).flatMap {
            $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : String($0.prefix(60))
        } ?? proposal.collection
        let tab = main.open(proposal, title: name + " · proposed by " + client, agent: client, connection: target.saved.id)
        return ["tab": tab.id.uuidString, "title": tab.title, "connection": target.saved.displayName,
                "kind": proposal.pipeline == nil ? "collection" : "aggregation"]
    }

    /// The MongoDB tabs agents may see, in every window: those of connections open to agents.
    func mongoTabs() -> [(Tab, AgentMongoTab, SavedConnection?)] {
        model.allTabs.compactMap { tab in
            guard let content = tab.shown as? AgentMongoTab, let saved = model.connection(tab.connectionID),
                  saved.agentAccess != .off else { return nil }
            return (tab, content, saved)
        }
    }

    /// A MongoDB tab for context's list.
    static func entry(_ tab: Tab, _ content: AgentMongoTab, _ saved: SavedConnection?) -> [String: Any] {
        ["tab": tab.id.uuidString, "title": tab.title, "connection": saved?.displayName ?? NSNull(), "kind": content.agentKind,
         "database": content.database, "collection": content.agentCollection]
    }

    /// read_console of a MongoDB tab: its place and fields (redacted as the command log is), how the last run went, and
    /// with Schema + read the selected documents' _ids and the first documents loaded.
    func readMongo(_ tab: Tab, _ content: AgentMongoTab, _ saved: SavedConnection?) -> [String: Any] {
        var reply = Self.entry(tab, content, saved)
        let fields = content.agentFields.map { ($0.0, AgentTarget.mongoRedacted($0.1)) }
        reply["text"] = fields[0].1  // the filter, or the pipeline
        // The same fields as relaxed Extended JSON, as mongo_find and mongo_aggregate take them; a field that doesn't
        // parse yet (half typed) is left out.
        func json(_ text: String) -> String? {
            text.isEmpty ? nil : (try? BSONDocument(shellForm: text))?.extendedJSON(.relaxed)
        }
        if content.agentKind == "collection" {
            reply["query"] = Dictionary(fields) { $1 }
            reply["queryJSON"] = Dictionary(fields.filter { ["filter", "projection", "sort", "collation"].contains($0.0) }
                .compactMap { name, text in json(text).map { (name, $0) } }) { $1 }
        } else {
            reply["pipeline"] = fields[0].1
            reply["options"] = Dictionary(fields.dropFirst().map { $0 }) { $1 }
            if let stages = try? MongoPipeline.stages(in: fields[0].1) {
                reply["pipelineJSON"] = "[" + stages.map { $0.document.extendedJSON(.relaxed) }.joined(separator: ",") + "]"
            }
        }
        let source = content.source
        var run: [String: Any] = ["documentsLoaded": source.loadedCount]
        if content.loading != nil {
            run["state"] = "running"
        } else if content.reads == 0 {
            run["state"] = "not run"
        } else if let problem = content.problem {
            run["state"] = problem.hasPrefix("Cancelled") ? "cancelled" : "failed"
            run["error"] = AgentTarget.mongoRedacted(problem)
        } else {
            run["state"] = "done"
        }
        reply["run"] = run
        let rows = content.viewer.selectedRows().filter { $0 < source.loadedCount }
        // Documents and their _ids are data: only with read access to the tab's connection.
        if (saved?.agentAccess.rank ?? 0) >= AgentAccess.schemaRead.rank {
            reply["selectedIds"] = rows.compactMap { source.document($0)?["_id"].map(AgentTarget.mongoText) }
            let documents = AgentTarget.mongoTexts((0..<min(source.loadedCount, 50)).compactMap(source.document))
            reply["documents"] = documents.texts
            reply["capped"] = documents.capped || source.loadedCount > documents.texts.count
        } else {
            reply["selectedCount"] = rows.count
            if source.loadedCount > 0 { reply["note"] = "Documents hidden: this connection allows agents Schema access only." }
        }
        return reply
    }
}

extension AgentService {
    /// mongo_run_script: the script waits for the person on the SQL preview sheet, always (JavaScript can't be proven
    /// read-only, whatever the Safety settings say), then runs with their mongosh (`MongoScriptRun`), listed in Activity
    /// with Cancel. The reply keeps the output's last 200 KB.
    func mongoRunScript(_ arguments: [String: Any], client: String) async throws -> [String: Any] {
        let saved = try target(arguments).saved
        guard saved.engine == .mongodb else {
            throw AirSQLError(.other, "“\(saved.displayName)” is a \(saved.engine.title) connection: mongo_run_script is for MongoDB.")
        }
        guard saved.agentAccess.rank >= AgentAccess.schemaRead.rank else {
            throw AirSQLError(.accessDenied, "“\(saved.displayName)” allows agents \(saved.agentAccess.title) access, and a script "
                              + "needs Schema + read. Only the person at the Mac can change that (Settings ▸ Agents).")
        }
        let script = arguments["script"] as? String ?? ""
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AirSQLError(.other, "mongo_run_script needs script: the JavaScript to run.")
        }
        guard let open = model.openMongo[saved.id] else {
            throw AirSQLError(.disconnected, "“\(saved.displayName)” isn't connected: ask the person to connect it in AirSQL.")
        }
        guard !saved.readOnly else {
            throw AirSQLError(.readOnly, "“\(saved.displayName)” is read-only, and a script can write: nothing ran.")
        }
        func text(_ key: String) -> String? {
            (arguments[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let database = text("database") ?? database(of: saved) ?? ""
        let name = String((text("name") ?? "script.js").prefix(80))
        guard model.data.settings.agentsAllowed, let window = main?.window else {
            throw AirSQLError(.readOnly, "AirSQL has nowhere to ask the person at the Mac: nothing ran.")
        }
        var preview = SQLPreviewRequest(
            change: ChangeSQL(title: "Agent", statements: [script], connection: saved.id),
            heading: "Run this mongosh script for \(client)?",
            caption: "\(client) asks to run \(name) with your mongosh on \(saved.displayName), in “\(database.isEmpty ? "test" : database)”. "
                + "It may change data or structure, and nothing is undone; it stops at the first error. Read it, then run it or decline.")
        preview.agent = client
        preview.actionTitle = "Run"
        preview.destructive = true
        preview.shellCommands = true
        preview.typeToConfirm = saved.isProduction ? saved.displayName : nil
        guard await AgentGuard.ask(preview, connection: saved, on: window) else {
            throw AirSQLError(.cancelled, AgentGate.declined)
        }
        let file = try await Task.detached {
            try OptionFile.create(Data(script.utf8), named: UUID().uuidString + ".js", mode: 0o600)
        }.value
        defer { unlink(file.path) }
        let cancellation = Cancellation()
        let activity = model.activity.start("Agent: \(name) on \(saved.displayName)", connection: saved.id) { cancellation.cancel() }
        defer { activity.end() }
        let result = try await MongoScriptRun.run(file: file.path, name: name, database: database, open: open, model: model,
                                                  cancellation: cancellation)
        let output = Data(MongoScriptRun.output(result).utf8), limit = 200_000
        return ["connection": saved.displayName, "database": database, "ok": result.status == 0 && !cancellation.isCancelled,
                "status": Int(result.status), "output": String(decoding: output.suffix(limit), as: UTF8.self),
                "truncated": output.count > limit]
    }
}

/// mongo_dump and mongo_restore: the person's own tools, as Dump with mongodump… and Restore with mongorestore… run them,
/// each after the person pressed its button on the SQL preview sheet, always: a dump carries every document out of the
/// server, a restore writes. A certificate the tools can't check goes unchecked only with that press, which says so.
extension AgentService {
    /// The connected MongoDB connection an agent's dump or restore runs on, with its login as connected; the tool's
    /// program; and the window to ask in.
    private func mongoToolTarget(_ arguments: [String: Any], _ name: String,
                                 _ tool: MongoToolCommand.Tool) async throws -> (SavedConnection, OpenMongoConnection, String, NSWindow) {
        let saved = try target(arguments).saved
        guard saved.engine == .mongodb else {
            throw AirSQLError(.other, "“\(saved.displayName)” is a \(saved.engine.title) connection: \(name) is for MongoDB.")
        }
        guard saved.agentAccess.rank >= AgentAccess.schemaRead.rank else {
            throw AirSQLError(.accessDenied, "“\(saved.displayName)” allows agents \(saved.agentAccess.title) access, and \(name) "
                              + "needs Schema + read. Only the person at the Mac can change that (Settings ▸ Agents).")
        }
        guard let open = model.openMongo[saved.id] else {
            throw AirSQLError(.disconnected, "“\(saved.displayName)” isn't connected: ask the person to connect it in AirSQL.")
        }
        guard !saved.mongoAWS else { throw AirSQLError(.other, MongoToolCommand.awsRefusal + ".") }
        if tool == .restore, saved.readOnly {
            throw AirSQLError(.readOnly, "“\(saved.displayName)” is read-only, and a restore writes: nothing ran.")
        }
        let chosen = model.data.settings.mongoPaths[tool.rawValue]
        guard let program = await Task.detached(operation: { MongoToolCommand.find(tool, chosen: chosen) }).value else {
            throw AirSQLError(.notFound, "\(tool.rawValue) isn't installed: AirSQL runs the person's own MongoDB Database Tools. "
                              + "Ask them to install them (brew install mongodb-database-tools), or to choose it in Settings ▸ Client Tools.")
        }
        guard model.data.settings.agentsAllowed, let window = main?.window else {
            throw AirSQLError(.readOnly, "AirSQL has nowhere to ask the person at the Mac: nothing ran.")
        }
        return (MongoDumpSheet.login(open, model: model), open, program, window)
    }

    /// `scope`'s command on `open`, through its route's socket; unchecked where the tools can't check the certificate,
    /// which the preview then says.
    private func mongoToolCommand(_ program: String, _ saved: SavedConnection, _ open: OpenMongoConnection,
                                  scope: [String]) async throws -> MongoToolCommand {
        let (route, primary) = (open.connection.route, open.server.primary)
        let socket = try await Task.detached { try MongoShell.socket(route, saved: saved, primary: primary) }.value
        var command = MongoToolCommand(program: program, saved: saved, socket: socket, scope: scope)
        command.unchecked = command.tlsProblem != nil
        return command
    }

    private func ask(_ command: MongoToolCommand, line: String, heading: String, caption: String, action: String,
                     destructive: Bool, saved: SavedConnection, client: String, window: NSWindow) async throws {
        var preview = SQLPreviewRequest(change: ChangeSQL(title: "Agent", statements: [line], connection: saved.id),
                                        heading: heading, caption: caption)
        preview.agent = client
        preview.actionTitle = action
        preview.destructive = destructive
        preview.shellCommands = true
        preview.typeToConfirm = destructive && saved.isProduction ? saved.displayName : nil
        if let problem = command.tlsProblem {
            preview.warnings = [problem + " It runs with --tlsInsecure: encrypted, but the server's certificate isn't checked."]
        }
        guard await AgentGuard.ask(preview, connection: saved, on: window) else { throw AirSQLError(.cancelled, AgentGate.declined) }
        if command.unchecked {
            let (text, context) = ("\(command.program.split(separator: "/").last ?? "") run without checking the server's certificate "
                                   + "(--tlsInsecure), as \(client) asked and the person approved", saved.displayName + " tools")
            DispatchQueue.global(qos: .utility).async { SQLLog.shared.note(text, context: context) }
        }
    }

    private func text(_ arguments: [String: Any], _ key: String) -> String? {
        (arguments[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// mongo_dump: the database, or the collections named of it, to one archive.
    func mongoDump(_ arguments: [String: Any], client: String) async throws -> [String: Any] {
        let (saved, open, program, window) = try await mongoToolTarget(arguments, "mongo_dump", .dump)
        guard let database = text(arguments, "database") else { throw AirSQLError(.other, "mongo_dump needs database: the one to dump.") }
        let all = try await open.connection.session(.main).listCollections(database: database).map(\.name).filter { !$0.hasPrefix("system.") }
        var collections: [String]?
        if let named = arguments["collections"] {
            guard let names = named as? [String], !names.isEmpty else {
                throw AirSQLError(.other, "collections is a list of the collections to dump; leave it out to dump every one.")
            }
            let unknown = names.filter { !all.contains($0) }
            guard unknown.isEmpty else { throw AirSQLError(.notFound, "“\(database)” has no \(unknown.joined(separator: ", ")).") }
            collections = names
        }
        let url: URL
        if let path = text(arguments, "file") {
            url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard path.hasPrefix("/") || path.hasPrefix("~"), url.lastPathComponent.hasSuffix(".archive.gz") else {
                throw AirSQLError(.other, "file is an absolute path ending .archive.gz.")
            }
            let (exists, folder) = await Task.detached {
                (FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
            }.value
            guard !exists else { throw AirSQLError(.other, "\(url.path) exists already: name a new file.") }
            guard folder else { throw AirSQLError(.notFound, "There is no folder \(url.deletingLastPathComponent().path).") }
        } else {
            let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            let name = database + (collections?.count == 1 ? "." + collections![0] : "")
            url = folder.appendingPathComponent(String(ExportSheet.fileName(name, gzip: false).dropLast(".sql".count)) + ".archive.gz")
        }
        let command = try await mongoToolCommand(program, saved, open, scope: MongoToolCommand.dumpScope(database: database, collections: collections, of: all))
        let password = saved.mongoX509 ? nil : open.connection.password
        let what = collections.map { "\($0.count) of the \(all.count) collections of “\(database)”" } ?? "every collection of “\(database)”"
        try await ask(command, line: command.display(password: password != nil) + " > " + ToolCommand.shellWord(url.path),
                      heading: "Dump \(database) for \(client)?",
                      caption: "\(client) asks to dump \(what) on \(saved.displayName) with your mongodump, every document, into "
                        + "\(url.path). Nothing on the server changes.", action: "Dump", destructive: false, saved: saved,
                      client: client, window: window)
        let cancellation = Cancellation()
        let activity = model.activity.start("Agent: dump \(database) from \(saved.displayName)", connection: saved.id) { cancellation.cancel() }
        defer { activity.end() }
        let bytes = try await command.dump(password: password, to: url, cancellation: cancellation) { _ in }
        return ["connection": saved.displayName, "database": database, "file": url.path, "bytes": Int(bytes)]
    }

    /// mongo_restore: an archive, or the namespaces named of it, into the server; one database under another name.
    func mongoRestore(_ arguments: [String: Any], client: String) async throws -> [String: Any] {
        let (saved, open, program, window) = try await mongoToolTarget(arguments, "mongo_restore", .restore)
        guard let path = text(arguments, "file"), path.hasPrefix("/") || path.hasPrefix("~") else {
            throw AirSQLError(.other, "mongo_restore needs file: the archive's absolute path.")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let namespaces = try await Task.detached { try MongoArchive.namespaces(in: url) }.value
        var only: [String]?
        if let named = arguments["collections"] {
            guard let names = named as? [String], !names.isEmpty else {
                throw AirSQLError(.other, "collections is a list of the file's namespaces (database.collection); leave it out to restore all.")
            }
            let unknown = names.filter { !namespaces.contains($0) }
            guard unknown.isEmpty else { throw AirSQLError(.notFound, "\(url.lastPathComponent) has no \(unknown.joined(separator: ", ")).") }
            only = names
        }
        var rename: (from: String, to: String)?
        if let into = text(arguments, "into_database") {
            let databases = Set(namespaces.map { MongoDumpSheet.split($0).0 })
            guard let from = text(arguments, "from_database") ?? (databases.count == 1 ? databases.first : nil) else {
                throw AirSQLError(.other, "The file holds \(databases.sorted().joined(separator: ", ")): name the one to restore in from_database.")
            }
            guard databases.contains(from) else { throw AirSQLError(.notFound, "\(url.lastPathComponent) has no database \(from).") }
            rename = (from, into)
        }
        let drop = arguments["drop"] as? Bool ?? false
        let command = try await mongoToolCommand(program, saved, open, scope: MongoToolCommand.restoreScope(
            rename: rename, only: only, drop: drop, gzip: url.pathExtension == "gz"))
        let password = saved.mongoX509 ? nil : open.connection.password
        let what = (only.map { "\($0.count) of the \(namespaces.count) collections" } ?? "every collection") + " of \(url.lastPathComponent)"
            + (rename.map { ", “\($0.from)” going into “\($0.to)”," } ?? "")
        try await ask(command, line: command.display(password: password != nil) + " < " + ToolCommand.shellWord(url.path),
                      heading: "Restore into \(saved.displayName) for \(client)?",
                      caption: "\(client) asks to restore \(what) on \(saved.displayName) with your mongorestore. "
                        + (drop ? "Each of those collections is dropped first, with its documents and indexes. "
                           : "Documents whose _id is there already are skipped. ")
                        + "A restore that stops or fails stays partly applied.",
                      action: drop ? "Drop and Restore" : "Restore", destructive: true, saved: saved, client: client, window: window)
        let cancellation = Cancellation()
        let activity = model.activity.start("Agent: restore \(url.lastPathComponent) into \(saved.displayName)", connection: saved.id) {
            cancellation.cancel()
        }
        defer { activity.end() }
        let said = try await command.restore(password: password, from: url, cancellation: cancellation) { _ in }
        return ["connection": saved.displayName, "file": url.path, "result": said ?? ""]
    }
}
