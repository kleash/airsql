import AirSQLCore
import AppKit
import UniformTypeIdentifiers

/// Running a JavaScript file with the person's own mongosh (`MongoShell.runScript`), for the person (Run Script with
/// mongosh…) and for agents (mongo_run_script, after the person approved it): the connection's login as connected, through
/// its route, in the database chosen.
@MainActor
enum MongoScriptRun {
    /// Runs `file` in `database` of `open`. A script can write anything, so a read-only connection is refused here, for
    /// everyone. Each run is noted in the SQL log.
    static func run(file: String, name: String, database: String, open: OpenMongoConnection, model: AppModel,
                    cancellation: Cancellation) async throws -> CommandResult {
        var saved = model.connection(open.saved.id) ?? open.saved
        guard !saved.readOnly else {
            throw AirSQLError(.readOnly, "\(saved.displayName) is read-only, and a script can write: turn that off in the connection's "
                              + "settings to run one")
        }
        guard !saved.mongoAWS else { throw AirSQLError(.other, MongoToolCommand.awsRefusal + ".") }
        // The login as connected: the user typed at its prompt, the certificate trusted then.
        saved.user = open.connection.user ?? saved.user
        saved.tls = open.connection.tls
        saved.database = database
        let password = saved.mongoX509 ? nil : open.connection.password
        let (route, primary, context) = (open.connection.route, open.server.primary, saved.displayName + " mongosh")
        let chosen = model.data.settings.mongoPaths["mongosh"]
        return try await Task.detached {
            guard let mongosh = MongoShell.find(chosen: chosen) else {
                throw AirSQLError(.notFound, "mongosh isn't installed: AirSQL runs scripts with your own MongoDB Shell. Install it "
                                  + "from mongodb.com/try/download/shell or with Homebrew (brew install mongosh), or choose it in "
                                  + "Settings ▸ Client Tools.")
            }
            let socket = try MongoShell.socket(route, saved: saved, primary: primary)
            let argv = MongoShell.arguments(saved, mongosh: mongosh, socket: socket).argv
            SQLLog.shared.note("mongosh runs the script \(name) in \(database.isEmpty ? "test" : database)", context: context)
            return await MongoShell.runScript(argv, file: file, password: password, cancellation: cancellation)
        }.value
    }

    /// What mongosh printed, then what it wrote as errors.
    nonisolated static func output(_ result: CommandResult) -> String {
        let errors = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.output + (errors.isEmpty ? "" : (result.output.isEmpty || result.output.hasSuffix("\n") ? "" : "\n") + errors)
    }

    /// How a run ended, in a line: its last error line when it failed.
    nonisolated static func summary(_ result: CommandResult, name: String) -> String {
        if result.status == 0 { return "Ran \(name)." }
        let last = result.stderr.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return "\(name) stopped (status \(result.status))" + (last.map { ": " + $0 } ?? ".") + " What ran before stays."
    }
}

/// Run Script with mongosh…: a .js file, the database `db` starts in, the script's text, then what mongosh printed, which
/// can be saved. Run asks first: a script may change anything, and nothing is undone.
@MainActor
final class MongoScriptSheet: ToolSheet {
    private let open: OpenMongoConnection
    private let databaseMenu: NSPopUpButton
    private let fileLabel = label("", font: .systemFont(ofSize: 12.5), truncates: true)
    private lazy var choose = button("Choose…", id: "mongoScript.choose", tip: "Choose the JavaScript file to run",
                                     target: self, action: #selector(chooseFile(_:)))
    private let note = label("", font: .systemFont(ofSize: 11.5), wraps: true)
    private var text: NSTextView?
    private lazy var saveButton = button("Save Output…", id: "mongoScript.save", tip: "Save what mongosh printed to a text file",
                                         target: self, action: #selector(saveOutput(_:)))
    private var file: URL?
    private var output: String?

    init(model: AppModel, ref: MongoCollectionRef, program: String) {
        open = ref.open
        var names = ref.open.databases?.map(\.name) ?? []
        if !ref.database.isEmpty, !names.contains(ref.database) { names.insert(ref.database, at: 0) }
        databaseMenu = popup(names, selected: max(names.firstIndex(of: ref.database) ?? 0, 0), id: "mongoScript.database",
                             tip: "Choose the database the script's db starts in", target: nil, action: nil)
        let saved = model.connection(ref.open.saved.id) ?? ref.open.saved
        super.init(model: model, connection: saved, options: saved.connectOptions(password: "", routeSocket: nil), width: 680,
                   action: "Run…", actionTip: "Run the script with mongosh; it asks first")
        heading.stringValue = "Run a script on \(saved.displayName) with mongosh"
        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.setAccessibilityIdentifier("mongoScript.file")
        note.preferredMaxLayoutWidth = 500
        var words = [program]
        if saved.route != .direct, saved.tls.mode != .off {
            words.append("Over this route mongosh reaches the server through a socket on this Mac, so it can't check the server's "
                         + "name in its certificate: only that an authority it trusts signed it.")
        }
        if saved.tls.pinnedFingerprint != nil {
            words.append("mongosh can't check the certificate you trusted in AirSQL; if it refuses the server, choose the authority's "
                         + "file in the connection's TLS tab.")
        }
        note.stringValue = words.joined(separator: "\n")
        note.textColor = .secondaryLabelColor
        saveButton.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var writes: Bool { true }

    override func makeForm() -> NSView {
        let form = Form()
        form.row("Database", [databaseMenu])
        form.row("Script", [fileLabel, choose])
        form.row("Tool", [toolNote(note)]).yPlacement = .top
        let grid = form.finish()
        grid.column(at: 1).width = 510
        databaseMenu.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        fileLabel.widthAnchor.constraint(equalToConstant: 400).isActive = true
        return grid
    }

    override func makeCodeBox() -> NSView? {
        let (box, text) = codeBox(id: "mongoScript.text", tip: "The script, then what mongosh printed", lines: 16)
        self.text = text
        return box
    }

    override func extraButtons() -> [NSButton] { [saveButton] }

    override func setFormEnabled(_ enabled: Bool) {
        for control in [databaseMenu, choose] as [NSControl] { control.isEnabled = enabled }
    }

    override func load() {
        showFile()
        updateRunButton()
    }

    private var database: String { databaseMenu.titleOfSelectedItem ?? "" }

    private func showFile() {
        fileLabel.stringValue = file.map(SettingsPaneController.shown) ?? "No file chosen"
        fileLabel.toolTip = file?.path
        fileLabel.textColor = file == nil ? .secondaryLabelColor : .labelColor
    }

    override func updateRunButton() {
        guard !running else { return }
        let reason = file == nil ? "Choose the script to run first"
            : connection.readOnly ? "\(connection.displayName) is read-only, and a script can write" : nil
        runButton.isEnabled = reason == nil
        runButton.toolTip = reason ?? "Run the script with mongosh; it asks first"
    }

    @objc private func chooseFile(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.javaScript]
        panel.message = "Choose a mongosh script (.js)."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.use(url)
        }
    }

    /// Takes `url` as the script and shows its text (read off the main thread).
    func use(_ url: URL) {
        file = url
        output = nil
        saveButton.isEnabled = false
        showFile()
        updateRunButton()
        Task {
            let script = await Task.detached { (try? String(contentsOf: url, encoding: .utf8)) ?? "‹The file can't be read as UTF-8 text›" }.value
            if self.file == url, self.output == nil { self.text?.string = script }
        }
    }

    override func run() {
        guard let file, let window else { return }
        // The gate (plan §2.8): mongosh runs anything, with no gate in front of it; agents use mongo_run_script.
        guard !AgentGuard.refuses("Only the person at the Mac can run a script from this window: agents use mongo_run_script.") else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Run \(file.lastPathComponent) on \(connection.displayName)?"
        alert.informativeText = "mongosh runs the whole script in “\(database.isEmpty ? "test" : database)”"
            + (connection.isProduction ? ", on a connection marked Production" : "")
            + ". It may change data or structure, and nothing is undone. It stops at the first error: what ran before stays."
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.toolTip = "Don't run it: nothing changes"
        cancel.keyEquivalent = "\r"  // the safe answer is the default
        let run = alert.addButton(withTitle: "Run")
        run.toolTip = "Run the script with mongosh now"
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { self.start(file) }
        }
    }

    private func start(_ file: URL) {
        let name = file.lastPathComponent, database = self.database
        let cancellation = begin("Running \(name) on \(connection.displayName)")
        progress("mongosh is running \(name)…", done: 0, total: nil)
        Task {
            do {
                let result = try await MongoScriptRun.run(file: file.path, name: name, database: database, open: open, model: model,
                                                          cancellation: cancellation)
                output = MongoScriptRun.output(result)
                text?.string = output ?? ""
                saveButton.isEnabled = true
                finish(cancellation.isCancelled ? "Stopped: what ran before stays." : MongoScriptRun.summary(result, name: name),
                       failed: result.status != 0)
            } catch {
                finish(error.localizedDescription, failed: true)
            }
        }
    }

    @objc private func saveOutput(_ sender: Any?) {
        guard let window, let output else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ((file?.deletingPathExtension().lastPathComponent) ?? "mongosh") + " output.txt"
        panel.message = "Choose where to save what mongosh printed."
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await Task.detached { try Data(output.utf8).write(to: url, options: .atomic) }.value
                } catch {
                    showError(error.localizedDescription, title: "Can't save the output", on: window)
                }
            }
        }
    }
}
