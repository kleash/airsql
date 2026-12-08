import AirSQLCore
import AppKit

/// The target of Dump with mongodump… and Restore with mongorestore… (Tools menu; a MongoDB connection's, database's and
/// collection's menus in the sidebar): the tree's row while the tree has the focus, else the tab in front's collection,
/// else the window's connection. The tools are the person's own, found where mongosh is.
@MainActor
final class MongoDumpMenu: NSObject, NSMenuItemValidation {
    static let shared = MongoDumpMenu()
    static let downloadPage = URL(string: "https://www.mongodb.com/try/download/database-tools")!

    private var main: MainWindowController? {
        let windows = [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 } + NSApp.orderedWindows
        return windows.lazy.compactMap { $0.windowController as? MainWindowController }.first
    }

    /// The connection, and the database and collection the command starts on (empty: none).
    func target(in main: MainWindowController) -> MongoCollectionRef? {
        if let (open, database, _) = selectedCollections(in: main) {
            return MongoCollectionRef(open: open, database: database, collection: "", kind: .collection)
        }
        if let focus = main.window?.firstResponder as? NSView, focus.isDescendant(of: main.sidebar.view) { return main.sidebar.mongoAdminRef }
        if let ref = MongoTransferMenu.shared.target(in: main) { return ref }
        return main.activeConnection.flatMap { main.model.openMongo[$0.id] }.map { MongoCollectionRef(open: $0, database: "", collection: "", kind: .collection) }
    }

    /// Several collections of one database selected in the tree, which a dump starts with ticked.
    func selectedCollections(in main: MainWindowController) -> (OpenMongoConnection, String, [String])? {
        guard let focus = main.window?.firstResponder as? NSView, focus.isDescendant(of: main.sidebar.view),
              let (open, items) = main.sidebar.mongoSelection, items.count > 1,
              items.allSatisfy({ $0.collection != nil && $0.index == nil && $0.database == items[0].database }) else { return nil }
        return (open, items[0].database, items.compactMap(\.collection))
    }

    /// Why the command can't run now, if it can't.
    func refusal(_ action: Selector?, in main: MainWindowController) -> String? {
        if main.window?.attachedSheet != nil { return "A sheet is open: answer it first" }
        guard let ref = target(in: main) else {
            if let saved = main.selectedConnections.first ?? main.activeConnection, saved.engine == .mongodb, main.model.openMongo[saved.id] == nil {
                return "Connect to \(saved.displayName) first: the tools go through its route with its login"
            }
            return "Select a MongoDB connection, database or collection first"
        }
        let name = ref.open.saved.displayName
        if ref.open.saved.mongoAWS { return MongoToolCommand.awsRefusal }
        if action == Commands.mongoRestore.action || action == Commands.mongoRunScript.action,
           main.model.connection(ref.open.saved.id)?.readOnly ?? ref.open.saved.readOnly {
            return "\(name) is read-only: turn that off in the connection's settings to write to it"
        }
        return nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let reason = main.map { refusal(item.action, in: $0) } ?? "Select a MongoDB connection, database or collection first"
        item.explain(enabled: reason == nil, reason: reason)
        return reason == nil
    }

    @objc func dumpMongo(_ sender: Any?) { start(.dump) }
    @objc func restoreMongo(_ sender: Any?) { start(.restore) }

    @objc func runMongoScript(_ sender: Any?) {
        guard let main, let window = main.window, refusal(Commands.mongoRunScript.action, in: main) == nil,
              let ref = target(in: main) else { return NSSound.beep() }
        // The gate (plan §2.8): mongosh runs anything, with no gate in front of it; agents use mongo_run_script.
        guard !AgentGuard.refuses("Only the person at the Mac can run a script from this window: agents use mongo_run_script.") else { return }
        let chosen = main.model.data.settings.mongoPaths["mongosh"]
        Task {
            guard let program = await Task.detached(operation: { MongoShell.find(chosen: chosen) }).value else {
                return MongoShellMenu.notInstalled(on: window)
            }
            MongoScriptSheet(model: main.model, ref: ref, program: program).show(on: window)
        }
    }

    private func start(_ tool: MongoToolCommand.Tool) {
        guard let main, let window = main.window, refusal(tool == .dump ? Commands.mongoDump.action : Commands.mongoRestore.action, in: main) == nil,
              let ref = target(in: main) else { return NSSound.beep() }
        // The gate (plan §2.8): a program AirSQL runs, writing a file or the server, with no gate in front of it.
        guard !AgentGuard.refuses("Only the person at the Mac can run \(tool.rawValue).") else { return }
        let collections = tool == .dump ? selectedCollections(in: main)?.2 : nil
        let chosen = main.model.data.settings.mongoPaths[tool.rawValue]
        Task {
            guard let program = await Task.detached(operation: { MongoToolCommand.find(tool, chosen: chosen) }).value else {
                return Self.notInstalled(tool, on: window)
            }
            MongoDumpSheet(model: main.model, ref: ref, tool: tool, program: program, collections: collections).show(on: window)
        }
    }

    /// The tools aren't on this Mac: where to get them (AirSQL downloads nothing).
    private static func notInstalled(_ tool: MongoToolCommand.Tool, on window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "\(tool.rawValue) isn't installed"
        alert.informativeText = "AirSQL runs your own MongoDB Database Tools (mongodump and mongorestore) and found no "
            + "\(tool.rawValue) on this Mac, or the one chosen in Settings ▸ Client Tools isn't there. Download them from MongoDB's "
            + "website (mongodb.com/try/download/database-tools) or install them with Homebrew (brew install "
            + "mongodb-database-tools), or choose where they are in Settings ▸ Client Tools, then try again."
        alert.addButton(withTitle: "OK").toolTip = "Close this message"
        alert.addButton(withTitle: "Open Download Page").toolTip = "Open MongoDB's download page for the Database Tools in your browser"
        alert.addButton(withTitle: "Client Tools Settings…").toolTip = "Choose the \(tool.rawValue) to use"
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { NSWorkspace.shared.open(downloadPage) }
            if response == .alertThirdButtonReturn { (NSApp.delegate as? AppDelegate)?.showSettings(pane: .clientTools) }
        }
    }

    // MARK: The sidebar's menus

    private static func item(_ command: Command) -> NSMenuItem {
        let item = command.item()
        item.target = shared
        return item
    }

    /// One MongoDB connection's menu: Dump and Restore where SQL's Export… and Restore… are, Run Script after Restore.
    static func replaceExportRestore(in menu: NSMenu, connections: [SavedConnection]) {
        guard connections.count == 1, connections[0].engine == .mongodb else { return }
        for (sql, mongo) in [(Commands.export, Commands.mongoDump), (Commands.restore, Commands.mongoRestore)] {
            guard let index = menu.items.firstIndex(where: { $0.action == sql.action }) else { continue }
            menu.removeItem(at: index)
            menu.insertItem(item(mongo), at: index)
            if mongo.action == Commands.mongoRestore.action { menu.insertItem(item(Commands.mongoRunScript), at: index + 1) }
        }
    }

    /// A database's menu in the tree gets Dump, Restore and Run Script, a collection's Dump.
    static func addItems(to menu: NSMenu, for row: MongoTreeItem) {
        guard row.index == nil else { return }
        menu.addItem(.separator())
        menu.addItem(item(Commands.mongoDump))
        if row.collection == nil {
            menu.addItem(item(Commands.mongoRestore))
            menu.addItem(item(Commands.mongoRunScript))
        }
    }
}

/// Dump with mongodump… (a database, or the collections ticked of it, to one .archive.gz, or copied into a database of a
/// connected MongoDB connection) and Restore with mongorestore… (an archive into the server: the collections ticked of
/// it, every database under its own name, or one of them under another): the exact command, progress by bytes, Stop. The
/// connection's route and login: one server through its socket over a route; the password in a private file for the run.
/// A restore and a copy ask first, with the command, the server and what they write.
@MainActor
final class MongoDumpSheet: ToolSheet, NSTextFieldDelegate {
    private let tool: MongoToolCommand.Tool
    private let program: String
    private let open: OpenMongoConnection
    private let databaseMenu: NSPopUpButton
    /// The dump's database's collections, or the archive's namespaces by database, each with its tick box.
    let picker = ObjectPicker()
    /// What a dump's list ticks when it arrives (nil: all): the collections selected in the tree, or the one collection.
    private var preset: [String]?
    /// The dump's destination: a file, or one of `targets`.
    private let destination: NSPopUpButton
    /// The connected MongoDB connections a dump can be copied into, this one first.
    private let targets: [OpenMongoConnection]
    private let fileLabel = label("", font: .systemFont(ofSize: 12.5), truncates: true)
    private lazy var choose = button("Choose…", id: "mongoDump.choose",
                                     tip: tool == .dump ? "Choose the file to save the dump in" : "Choose the .archive.gz file to restore",
                                     target: self, action: #selector(chooseFile(_:)))
    private let fromField = AirSQL.textField("", placeholder: "The file's database", id: "mongoDump.from",
                                             tip: "Type the name of the database in the file that goes under the new name", width: 260)
    private let intoField: NSTextField
    private let drop = checkbox("Drop each collection first (--drop)", id: "mongoDump.drop",
                                tip: "Delete each collection on the server, with its documents and indexes, before restoring it",
                                on: false, target: nil, action: nil)
    private let note = label("", font: .systemFont(ofSize: 11.5), wraps: true)
    private var command: NSTextView?
    private lazy var copyButton = button("Copy Command", id: "mongoDump.copyCommand", tip: "Copy the command line (it holds no password)",
                                         target: self, action: #selector(copyCommand(_:)))
    /// The rows only a file (Save to) or only a copy (Into database, Options) has.
    private var fileRow: NSGridRow?
    private var copyRows: [NSGridRow] = []
    /// The route's socket for the server (nil for Direct), once found; or why it couldn't be.
    private var socket: String?
    private var routeReady: Bool
    private var routeProblem: String?
    /// The dump's file (until one is chosen, in Downloads after the database), or the archive to restore.
    private var file: URL?
    private var fileChosen = false
    private var fileSize: Int64 = 0
    /// The collections or namespaces listed, nil until read; or why they couldn't be.
    private var listed: [String]?
    private var listProblem: String?
    /// mongorestore, for a copy (found as the sheet loads).
    private var restoreProgram: String?

    init(model: AppModel, ref: MongoCollectionRef, tool: MongoToolCommand.Tool, program: String, collections: [String]? = nil) {
        self.tool = tool
        self.program = program
        open = ref.open
        let saved = Self.login(ref.open, model: model)
        routeReady = saved.route == .direct
        preset = tool == .restore ? nil : collections ?? (ref.collection.isEmpty ? nil : [ref.collection])
        var names = ref.open.databases?.map(\.name) ?? []
        if !ref.database.isEmpty, !names.contains(ref.database) { names.insert(ref.database, at: 0) }
        databaseMenu = popup(names, selected: max(names.firstIndex(of: ref.database) ?? 0, 0), id: "mongoDump.database",
                             tip: "Choose the database to dump", target: nil, action: nil)
        let others = model.openMongo.values.filter { $0 !== ref.open }.sorted { $0.saved.displayName < $1.saved.displayName }
        targets = [ref.open] + others
        destination = popup(["A file"] + targets.map { "A database of " + $0.saved.displayName }, selected: 0, id: "mongoDump.destination",
                            tip: "Save the dump in a file, or copy it into a database of a connected MongoDB connection", target: nil, action: nil)
        intoField = AirSQL.textField("", placeholder: tool == .dump ? "The same name" : "As named in the file", id: "mongoDump.into",
                                     tip: tool == .dump ? "Type the database to copy into; empty keeps the name"
                                        : "Type a database to restore the file's database into; empty keeps every name in the file",
                                     width: 260)
        // ToolSheet's options are MySQL's client tools': these tools take the connection from `connection` instead.
        super.init(model: model, connection: saved, options: saved.connectOptions(password: "", routeSocket: nil), width: 900,
                   action: tool == .dump ? "Dump" : "Restore…",
                   actionTip: tool == .dump ? "Write the dump to the file chosen in Save to" : "Show what the restore writes, then run it")
        heading.stringValue = tool == .dump ? "Dump from \(saved.displayName) with mongodump" : "Restore into \(saved.displayName) with mongorestore"
        for control in [databaseMenu, destination, drop, unchecked] as [NSControl] {
            control.target = self
            control.action = #selector(formChanged(_:))
        }
        databaseMenu.action = #selector(databaseChanged(_:))
        for field in [fromField, intoField] { field.delegate = self }
        picker.noun = "collection"
        picker.onChange = { [weak self] in self?.formChanged(nil) }
        fileLabel.lineBreakMode = .byTruncatingMiddle  // a path: its file name stays in sight
        fileLabel.setAccessibilityIdentifier("mongoDump.file")
        note.preferredMaxLayoutWidth = 440
        drop.contentTintColor = .statusBad  // destructive: ticked, it shows red
        if tool == .dump { file = defaultFile }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// `open`'s saved connection with its login as connected: the user typed at its prompt, the certificate trusted then.
    static func login(_ open: OpenMongoConnection, model: AppModel) -> SavedConnection {
        var saved = model.connection(open.saved.id) ?? open.saved
        saved.user = open.connection.user ?? saved.user
        saved.tls = open.connection.tls
        return saved
    }

    override var writes: Bool { tool == .restore }

    override var connections: Set<UUID> {
        var ids: Set = [connection.id]
        if let target { ids.insert(target.saved.id) }
        return ids
    }

    override var uncheckedTip: String {
        "Run this once with --tlsInsecure: the connection stays encrypted, but the tools can't prove which server they reach"
    }

    // MARK: Form

    override func makeForm() -> NSView {
        let form = Form()
        if tool == .dump {
            form.row("Database", [databaseMenu])
            form.row("Send to", [destination])
            fileRow = form.row("Save to", [fileLabel, choose])
            copyRows = [form.row("Into database", [intoField]), form.row("Options", [drop])]
        } else {
            form.row("File", [fileLabel, choose])
            form.row("Into database", [intoField])
            form.row("From database", [fromField], caption: "With a database typed above, only this one of the file's databases is restored, under that name.")
            form.row("Options", [drop])
        }
        let words = "Without --drop only documents with new _ids are inserted: those whose _id is there already are skipped, not "
            + "replaced. A restore that stops or fails stays partly applied."
        let dropNote = form.grid.addRow(with: [NSGridCell.emptyContentView, caption(words, width: 440)])
        dropNote.topPadding = -4
        if tool == .dump { copyRows.append(dropNote) }
        form.row("Tool", [toolNote(note)]).yPlacement = .top
        let grid = form.finish()
        grid.column(at: 1).width = 450
        grid.setContentHuggingPriority(.init(749), for: .vertical)  // its rows stay together at the top
        databaseMenu.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        destination.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        fileLabel.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let columns = NSStackView(views: [picker.view(height: 320), grid])
        columns.alignment = .top
        columns.spacing = 14
        columns.arrangedSubviews[0].widthAnchor.constraint(equalToConstant: 330).isActive = true
        return columns
    }

    override func makeCodeBox() -> NSView? {
        let (box, text) = codeBox(id: "mongoDump.command", tip: "The command AirSQL runs: no password in it, the password is in a "
                                  + "private file only you can read, removed when it ends", lines: 5)
        command = text
        return box
    }

    override func extraButtons() -> [NSButton] { [copyButton] }

    override func setFormEnabled(_ enabled: Bool) {
        for control in [databaseMenu, destination, choose, fromField, intoField, drop] as [NSControl] { control.isEnabled = enabled }
        picker.isEnabled = enabled
        if enabled { formChanged(nil) }
    }

    /// Finds the route's socket for the server (it may open its forward) and lists what can be ticked, off the main thread.
    override func load() {
        showFile()
        listContents()
        if tool == .dump {
            let chosen = model.data.settings.mongoPaths["mongorestore"]
            Task { restoreProgram = await Task.detached { MongoToolCommand.find(.restore, chosen: chosen) }.value }
        }
        guard !routeReady else { return formChanged(nil) }
        loading("Opening the route to \(connection.displayName)…")
        let (route, saved, primary) = (open.connection.route, connection, open.server.primary)
        Task {
            do {
                socket = try await Task.detached { try MongoShell.socket(route, saved: saved, primary: primary) }.value
            } catch {
                routeProblem = "Couldn't reach the server through the route: " + error.localizedDescription
            }
            routeReady = true
            loading(nil)
            formChanged(nil)
        }
    }

    // MARK: What to dump or restore

    /// Lists the database's collections (a dump) or the archive's namespaces (a restore) in the picker, the preset ticked.
    private func listContents() {
        listed = nil
        listProblem = nil
        picker.show([], expanding: nil)
        let (database, file, mongo) = (self.database, self.file, open.connection)
        guard tool == .dump ? !database.isEmpty : file != nil && fileChosen else { return formChanged(nil) }
        Task {
            do {
                let names: [String]
                if tool == .dump {
                    names = try await mongo.session(.main).listCollections(database: database).map(\.name).filter { !$0.hasPrefix("system.") }
                } else {
                    names = try await Task.detached { try MongoArchive.namespaces(in: file!) }.value
                }
                guard self.lists(database, file) else { return }
                show(names)
            } catch {
                guard self.lists(database, file) else { return }
                listProblem = error.localizedDescription
                formChanged(nil)
            }
        }
    }

    /// Whether a list read for `database` (a dump) or `file` (a restore) is still the one to show.
    private func lists(_ database: String, _ file: URL?) -> Bool {
        tool == .dump ? database == self.database : file == self.file
    }

    /// Fills the picker: a dump's collections under its database, a restore's namespaces under theirs.
    private func show(_ names: [String]) {
        listed = names
        var nodes: [PickerNode] = []
        for name in names {
            let (database, collection) = tool == .dump ? (self.database, name) : Self.split(name)
            if nodes.last?.name != database { nodes.append(PickerNode(name: database, database: database)) }
            let node = PickerNode(name: collection, database: database)
            node.note = ""
            node.parent = nodes.last
            node.included = preset?.contains(collection) ?? true
            nodes.last?.tables.append(node)
        }
        for node in nodes { node.included = node.state == .on }
        picker.show(nodes, expanding: nodes.first?.name)
        nodes.dropFirst().forEach { picker.outline.expandItem($0) }
        if tool == .restore, nodes.count == 1 { fromField.stringValue = nodes[0].name }
        formChanged(nil)
    }

    /// "shop.orders" as ("shop", "orders"): a database's name has no dot.
    nonisolated static func split(_ namespace: String) -> (String, String) {
        let dot = namespace.firstIndex(of: ".") ?? namespace.endIndex
        return (String(namespace[..<dot]), String(namespace[dot...].dropFirst()))
    }

    /// What is ticked: a dump's collections, a restore's namespaces.
    private var ticked: [String] {
        picker.included.flatMap { database in database.tables.map { tool == .dump ? $0 : database.database + "." + $0 } }
    }

    /// The ticked ones, nil when that is all of them.
    private var only: [String]? {
        let ticked = self.ticked
        return listed.map { Set($0) == Set(ticked) } == true ? nil : ticked
    }

    // MARK: The command

    private var database: String { databaseMenu.titleOfSelectedItem ?? "" }
    private var into: String { intoField.stringValue.trimmingCharacters(in: .whitespaces) }
    private var from: String { fromField.stringValue.trimmingCharacters(in: .whitespaces) }
    private var password: String? { connection.mongoX509 ? nil : open.connection.password }
    /// The connection a dump is copied into (this one for another of its databases); nil for a file.
    private var target: OpenMongoConnection? { tool == .dump && destination.indexOfSelectedItem > 0 ? targets[destination.indexOfSelectedItem - 1] : nil }
    /// The database a copy goes into.
    private var copyInto: String { into.isEmpty ? database : into }

    private var toolCommand: MongoToolCommand {
        let scope = tool == .dump ? MongoToolCommand.dumpScope(database: database, collections: only, of: listed ?? [])
            : MongoToolCommand.restoreScope(rename: into.isEmpty ? nil : (from, into), only: only, drop: drop.state == .on,
                                            gzip: file?.pathExtension == "gz")
        var command = MongoToolCommand(program: program, saved: connection, socket: socket, scope: scope)
        command.unchecked = unchecked.state == .on
        return command
    }

    /// A copy's restore into `target`, through `socket` (over a route, until it is found, a stand-in: the checks need
    /// only to know there is one).
    private func copyCommand(into target: OpenMongoConnection, socket: String?) -> MongoToolCommand {
        let saved = Self.login(target, model: model)
        var command = MongoToolCommand(program: restoreProgram ?? "mongorestore", saved: saved,
                                       socket: socket ?? (saved.route == .direct ? nil : "‹socket›"),
                                       scope: MongoToolCommand.restoreScope(rename: copyInto == database ? nil : (database, copyInto),
                                                                            drop: drop.state == .on, gzip: true))
        command.unchecked = unchecked.state == .on
        return command
    }

    /// Why a command can't check the certificate, the dump's first, then a copy's restore.
    private var tlsProblem: String? { toolCommand.tlsProblem ?? target.flatMap { copyCommand(into: $0, socket: nil).tlsProblem } }

    /// "shop.orders-2026-11-11-1407.archive.gz" in Downloads.
    private var defaultFile: URL {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
        let one = (only?.count == 1 ? only : nil) ?? (listed == nil && preset?.count == 1 ? preset : nil)
        let name = (database.isEmpty ? connection.displayName : database) + (one.map { "." + $0[0] } ?? "")
        return folder.appendingPathComponent(String(ExportSheet.fileName(name, gzip: false).dropLast(".sql".count)) + ".archive.gz")
    }

    private func showFile() {
        fileLabel.stringValue = file.map(SettingsPaneController.shown) ?? "No file chosen"
        fileLabel.toolTip = file?.path
        fileLabel.textColor = file == nil ? .secondaryLabelColor : .labelColor
    }

    func controlTextDidChange(_ notification: Notification) { formChanged(nil) }

    @objc private func databaseChanged(_ sender: Any?) {
        preset = nil
        listContents()
    }

    @objc private func formChanged(_ sender: Any?) {
        guard !running else { return }
        if tool == .dump, !fileChosen {
            file = defaultFile
            showFile()
        }
        fileRow?.isHidden = target != nil
        copyRows.forEach { $0.isHidden = target == nil }
        if tool == .restore { fromField.isEnabled = !into.isEmpty }
        let command = toolCommand, problem = tlsProblem
        unchecked.isHidden = problem == nil
        note.stringValue = problem.map { $0 + " Tick the box to run it once with --tlsInsecure." } ?? program
        note.textColor = problem == nil ? .secondaryLabelColor : unchecked.state == .on ? .statusWarning : .statusBad
        if unchecked.state == .on {
            note.stringValue = "This run won't check the server's certificate: it is encrypted, but the tools can't prove which server they reach."
        }
        if let target {
            let temporary = "‹temporary file›"
            self.command?.string = command.display(password: password != nil) + " > " + temporary + "\n"
                + copyCommand(into: target, socket: nil).display(password: true) + " < " + temporary
        } else {
            let path = file.map { ToolCommand.shellWord($0.path) } ?? "‹file›"
            self.command?.string = command.display(password: password != nil) + (tool == .dump ? " > " : " < ") + path
        }
        updateRunButton()
    }

    override func updateRunButton() {
        guard !running else { return }
        var reason: String?
        let target = self.target
        if !routeReady {
            reason = "AirSQL is opening the route to the server"
        } else if let routeProblem {
            reason = routeProblem
        } else if tool == .dump, database.isEmpty {
            reason = "Choose a database first"
        } else if tool == .restore, connection.readOnly {
            reason = "\(connection.displayName) is read-only: turn that off in the connection's settings to write to it"
        } else if file == nil, target == nil {
            reason = "Choose the file to restore first"
        } else if let listProblem {
            reason = listProblem
        } else if listed == nil {
            reason = tool == .dump ? "AirSQL is listing the database's collections" : "AirSQL is reading which collections the file holds"
        } else if ticked.isEmpty {
            reason = tool == .dump ? "Tick the collections to dump" : "Tick the collections to restore"
        } else if tool == .restore, !into.isEmpty, from.isEmpty {
            reason = "Type the database of the file to restore under the new name"
        } else if let target, model.connection(target.saved.id)?.readOnly ?? target.saved.readOnly {
            reason = "\(target.saved.displayName) is read-only: turn that off in the connection's settings to copy into it"
        } else if let target, target.saved.mongoAWS {
            reason = MongoToolCommand.awsRefusal
        } else if let target, target === open, copyInto == database {
            reason = "Type another database to copy into: this is the one dumped"
        } else if target != nil, restoreProgram == nil {
            reason = "mongorestore isn't installed: a copy needs it with mongodump"
        } else if let problem = tlsProblem, unchecked.state != .on {
            reason = problem
        }
        runButton.isEnabled = reason == nil
        runButton.title = tool == .restore ? "Restore…" : target == nil ? "Dump" : "Copy…"
        runButton.toolTip = reason ?? (tool == .restore ? "Show what the restore writes, then run it"
                                       : target == nil ? "Write the dump to the file chosen in Save to" : "Show what the copy writes, then run it")
    }

    @objc private func chooseFile(_ sender: Any?) {
        guard let window else { return }
        let panel: NSSavePanel
        if tool == .dump {
            panel = NSSavePanel()
            panel.nameFieldStringValue = file?.lastPathComponent ?? ""
            panel.directoryURL = file?.deletingLastPathComponent()
            panel.message = "Choose where to save the dump."
        } else {
            let openPanel = NSOpenPanel()
            openPanel.canChooseDirectories = false
            openPanel.allowsMultipleSelection = false
            openPanel.message = "Choose an archive mongodump wrote (.archive.gz or .archive)."
            panel = openPanel
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.use(url)
        }
    }

    /// Takes `url` as the dump's file, or the archive to restore (its size read off the main thread, for the progress;
    /// its collections listed; its database guessed from its name).
    func use(_ url: URL) {
        file = url
        fileChosen = true
        showFile()
        if tool == .restore {
            fromField.stringValue = MongoToolCommand.database(inFileName: url.lastPathComponent)
            Task { fileSize = await Task.detached { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0 }.value }
            listContents()
        }
        formChanged(nil)
    }

    @objc private func copyCommand(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command?.string ?? "", forType: .string)
    }

    // MARK: Running

    /// "3 of 270 collections of “shop”", "the 270 collections of “shop”".
    private var what: String {
        let count = ticked.count, total = listed?.count ?? count
        return (count == total ? "the " : "\(count) of ") + ObjectPicker.count(total, "collection")
    }

    override func run() {
        guard let window else { return }
        guard !AgentGuard.refuses("Only the person at the Mac can run \(tool.rawValue).") else { return }
        if tool == .dump, let target { return confirmCopy(into: target, on: window) }
        guard let file else { return }
        guard tool == .restore else { return start(file) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Restore \(file.lastPathComponent) into \(connection.displayName)?"
        let some = only == nil ? nil : what + " of the file"
        alert.informativeText = "mongorestore writes "
            + (into.isEmpty ? some.map { $0 + ", as named in it," } ?? "every database as named in the file"
               : (some.map { $0 + " (its “\(from)”)" } ?? "“\(from)” of the file") + " into “\(into)”")
            + " on \(Self.server(connection))"
            + (drop.state == .on ? ", dropping each of those collections first with its documents and indexes."
               : ". Documents whose _id is there already are skipped.")
            + (unchecked.state == .on ? " The server's certificate isn't checked on this run." : "")
            + "\n\n" + (command?.string ?? "")
        confirm(alert, action: drop.state == .on ? "Drop and Restore" : "Restore", on: window) { self.start(file) }
    }

    /// "Shop (db1:27017, db2:27017)".
    private static func server(_ saved: SavedConnection) -> String {
        saved.displayName + " (" + ([MongoURI.join(saved.host, saved.port)] + saved.mongoHosts).joined(separator: ", ") + ")"
    }

    /// Asks with `alert`: Cancel is the default, `action` runs `then`.
    private func confirm(_ alert: NSAlert, action: String, on window: NSWindow, then: @escaping () -> Void) {
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.toolTip = "Don't run it: nothing is written"
        cancel.keyEquivalent = "\r"  // the safe answer is the default
        let run = alert.addButton(withTitle: action)
        run.hasDestructiveAction = drop.state == .on
        run.toolTip = "Run it with this command now"
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { then() }
        }
    }

    private func confirmCopy(into target: OpenMongoConnection, on window: NSWindow) {
        let saved = Self.login(target, model: model)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Copy \(what) of “\(database)” into “\(copyInto)” on \(saved.displayName)?"
        alert.informativeText = "mongodump reads them from \(connection.displayName) into a temporary file; then mongorestore writes them "
            + "into “\(copyInto)” on \(Self.server(saved))"
            + (saved.isProduction ? ", a connection marked Production" : "")
            + (drop.state == .on ? ", dropping each of those collections first with its documents and indexes."
               : ". Documents whose _id is there already are skipped.")
            + (unchecked.state == .on ? " The servers' certificates aren't checked on this run." : "")
            + "\n\n" + (command?.string ?? "")
        confirm(alert, action: drop.state == .on ? "Drop and Copy" : "Copy", on: window) { self.startCopy(into: target) }
    }

    private func logUnchecked(_ command: MongoToolCommand, _ saved: SavedConnection) {
        guard command.unchecked, command.tlsProblem != nil else { return }
        let (text, context) = ("\(command.program.split(separator: "/").last ?? "") run without checking the server's certificate (--tlsInsecure)",
                               saved.displayName + " tools")
        DispatchQueue.global(qos: .utility).async { SQLLog.shared.note(text, context: context) }
    }

    private func start(_ file: URL) {
        let command = toolCommand, password = self.password, size = fileSize
        logUnchecked(command, connection)
        let cancellation = begin(tool == .dump ? "Dumping \(database) from \(connection.displayName)"
                                 : "Restoring \(file.lastPathComponent) into \(connection.displayName)")
        let updates = Throttle()
        Task {
            do {
                if tool == .dump {
                    let bytes = try await command.dump(password: password, to: file, cancellation: cancellation) { bytes in
                        updates.send { self.progress("Writing · " + Self.bytes(bytes), done: bytes, total: nil) }
                    }
                    updates.cancel()
                    finish("Dumped \(database): \(Self.bytes(bytes)) in \(file.lastPathComponent).", failed: false)
                } else {
                    let said = try await command.restore(password: password, from: file, cancellation: cancellation) { read in
                        updates.send { self.progress("Read \(Self.bytes(read)) of \(Self.bytes(size))", done: read, total: size) }
                    }
                    updates.cancel()
                    finish("Restored \(file.lastPathComponent)" + (said.map { ": " + $0 } ?? "."), failed: false)
                }
            } catch {
                updates.cancel()
                let stopped = tool == .dump ? "Stopped: no file was written." : "Stopped. What was restored before stays."
                finish(cancellation.isCancelled ? stopped : error.localizedDescription, failed: true)
            }
        }
    }

    /// A copy: the dump into a temporary file, then its restore into `target`'s database; the file goes either way.
    private func startCopy(into target: OpenMongoConnection) {
        let dump = toolCommand, password = self.password, saved = Self.login(target, model: model)
        let targetPassword = saved.mongoX509 ? nil : target.connection.password
        let (route, primary, name) = (target.connection.route, target.server.primary, saved.displayName)
        logUnchecked(dump, connection)
        let cancellation = begin("Copying \(database) from \(connection.displayName) into \(name)")
        let updates = Throttle()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-copy-\(UUID().uuidString).archive.gz")
        Task {
            defer { try? FileManager.default.removeItem(at: temporary) }
            var wrote = false
            do {
                let bytes = try await dump.dump(password: password, to: temporary, cancellation: cancellation) { bytes in
                    updates.send { self.progress("Reading from \(self.connection.displayName) · " + Self.bytes(bytes), done: bytes, total: nil) }
                }
                updates.cancel()
                let socket = try await Task.detached { try MongoShell.socket(route, saved: saved, primary: primary) }.value
                let restore = copyCommand(into: target, socket: socket)
                logUnchecked(restore, saved)
                wrote = true
                let said = try await restore.restore(password: targetPassword, from: temporary, cancellation: cancellation) { read in
                    updates.send { self.progress("Writing into \(name) · \(Self.bytes(read)) of \(Self.bytes(bytes))", done: read, total: bytes) }
                }
                updates.cancel()
                finish("Copied into “\(copyInto)” on \(name)" + (said.map { ": " + $0 } ?? "."), failed: false)
            } catch {
                updates.cancel()
                let stopped = wrote ? "Stopped. What was copied before stays." : "Stopped: nothing was written."
                finish(cancellation.isCancelled ? stopped : error.localizedDescription, failed: true)
            }
        }
    }
}
