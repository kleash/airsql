import AirSQLCore
import AppKit

/// Settings ▸ Client Tools: the mysql (or mariadb) and mysqldump (or mariadb-dump) AirSQL runs for export, restore and
/// Terminal, and MongoDB's mongosh, mongodump and mongorestore. Empty fields: AirSQL finds them (Homebrew,
/// /usr/local/mysql/bin, MAMP, PATH and the login shell's PATH) and picks the best for each server. Each field says which
/// program it found, or why there is none or it can't be used.
final class ClientToolsPane: SettingsPaneController {
    override var helpPage: HelpPage { .clientTools }

    private var fields: [ClientTool.Kind: NSTextField] = [:]
    private var notes: [ClientTool.Kind: NSTextField] = [:]
    private let found = label("", font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor, wraps: true)
    private let spinner = NSProgressIndicator()
    private var finding: Task<Void, Never>?
    private nonisolated static let mongoTools = ["mongosh", "mongodump", "mongorestore"]
    private var mongoFields: [String: NSTextField] = [:]
    private var mongoNotes: [String: NSTextField] = [:]

    override func build() {
        for kind in [ClientTool.Kind.client, .dump] {
            let what = kind == .client ? "mysql or mariadb" : "mysqldump or mariadb-dump"
            let field = AirSQL.textField(model.data.settings[keyPath: Self.path(kind)], placeholder: "Found automatically",
                                         id: kind == .client ? "settings.clientPath" : "settings.dumpPath",
                                         tip: "Type the \(what) program to run; empty: found automatically", width: 300)
            field.target = self
            field.action = #selector(fieldChanged(_:))
            fields[kind] = field
            let choose = action("Choose…", id: kind == .client ? "settings.chooseClient" : "settings.chooseDump",
                                tip: "Choose the \(what) program to use") { [weak self] in self?.choose(kind, what: what) }
            form.row(kind == .client ? "Client" : "Dump tool", [field, choose])
            let note = caption("", width: 400)
            note.setAccessibilityIdentifier(kind == .client ? "settings.clientFound" : "settings.dumpFound")
            notes[kind] = note
            form.grid.addRow(with: [NSGridCell.emptyContentView, note]).topPadding = -4
        }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let again = action("Find Again", id: "settings.findTools",
                           tip: "Look for client tools again, after installing or updating them") { [weak self] in self?.find() }
        form.row("Found", [again, spinner], caption: "AirSQL looks in Homebrew's folders, /usr/local/mysql/bin, MAMP and your "
            + "PATH (also as your login shell sets it, in ~/.zshrc say), and picks for each server the tools of its family (MariaDB's for MariaDB, MySQL's for MySQL) and release. "
            + "A connection keeps the tool you choose in its Export or Restore sheet.")
        found.preferredMaxLayoutWidth = 400
        found.setAccessibilityIdentifier("settings.toolsFound")
        found.isSelectable = true
        form.grid.addRow(with: [NSGridCell.emptyContentView, found])
        form.heading("MongoDB")
        for name in Self.mongoTools {
            let field = AirSQL.textField(model.data.settings.mongoPaths[name] ?? "", placeholder: "Found automatically",
                                         id: "settings.\(name)Path", tip: "Type the \(name) program to run; empty: found automatically",
                                         width: 300)
            field.target = self
            field.action = #selector(mongoFieldChanged(_:))
            mongoFields[name] = field
            let choose = action("Choose…", id: "settings.choose.\(name)", tip: "Choose the \(name) program to use") { [weak self] in
                self?.chooseMongo(name)
            }
            form.row(name, [field, choose])
            let note = caption("", width: 400)
            note.setAccessibilityIdentifier("settings.\(name)Found")
            mongoNotes[name] = note
            form.grid.addRow(with: [NSGridCell.emptyContentView, note]).topPadding = -4
        }
        find()
    }

    @objc private func mongoFieldChanged(_ sender: NSTextField) {
        guard let name = mongoFields.first(where: { $0.value === sender })?.key else { return }
        let path = sender.stringValue.trimmingCharacters(in: .whitespaces)
        model.data.settings.mongoPaths[name] = path.isEmpty ? nil : path
        find()
    }

    private func chooseMongo(_ name: String) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.showsHiddenFiles = true
        panel.message = "Choose the \(name) program."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.model.data.settings.mongoPaths[name] = url.path
            self.mongoFields[name]?.stringValue = url.path
            self.find()
        }
    }

    /// What a MongoDB program's field gets: the one chosen, or found, or why there is none.
    static func mongoNote(_ name: String, chosen: String?, found: String?) -> (String, NSColor) {
        if let chosen, !chosen.isEmpty {
            return found == nil ? ("\(chosen) isn't there, or can't be run: choose the \(name) program again, or empty the "
                                   + "field to find it automatically.", .statusBad) : ("✓ " + chosen, .statusOK)
        }
        guard let found else {
            let install = name == "mongosh" ? "MongoDB Shell (brew install mongosh)"
                : "MongoDB Database Tools (brew install mongodb-database-tools)"
            return ("No \(name) found. Install the \(install) and choose Find Again, or choose the program.", .statusBad)
        }
        return ("Found: " + SettingsPaneController.shown(URL(fileURLWithPath: found)), .secondaryLabelColor)
    }

    private static func path(_ kind: ClientTool.Kind) -> WritableKeyPath<AppSettings, String> {
        kind == .client ? \.clientPath : \.dumpPath
    }

    @objc private func fieldChanged(_ sender: NSTextField) {
        guard let kind = fields.first(where: { $0.value === sender })?.key else { return }
        model.data.settings[keyPath: Self.path(kind)] = sender.stringValue.trimmingCharacters(in: .whitespaces)
        find()
    }

    private func choose(_ kind: ClientTool.Kind, what: String) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.message = "Choose the \(what) program."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.model.data.settings[keyPath: Self.path(kind)] = url.path
            self.fields[kind]?.stringValue = url.path
            self.find()
        }
    }

    /// Looks for the tools off the main thread and says what each field gets.
    func find() {
        finding?.cancel()
        spinner.startAnimation(nil)
        for note in Array(notes.values) + Array(mongoNotes.values) {
            note.stringValue = "Looking…"
            note.textColor = .secondaryLabelColor
        }
        let settings = model.data.settings
        finding = Task {
            await ClientTools.readShellPath()
            let mongo = await Task.detached {
                Self.mongoTools.map { ($0, ClientTools.mongo($0, chosen: settings.mongoPaths[$0])) }
            }.value
            let clients = await ClientTools.find(.client, chosen: settings.clientPath)
            let dumps = await ClientTools.find(.dump, chosen: settings.dumpPath)
            guard !Task.isCancelled else { return }
            show(clients, kind: .client, chosen: settings.clientPath)
            show(dumps, kind: .dump, chosen: settings.dumpPath)
            for (name, path) in mongo {
                guard let note = mongoNotes[name] else { continue }
                (note.stringValue, note.textColor) = Self.mongoNote(name, chosen: settings.mongoPaths[name], found: path)
            }
            let all = (clients + dumps).filter { $0.found && $0.version != nil }
            found.stringValue = all.isEmpty ? "" : all.map { "\($0.title) · \(SettingsPaneController.shown(URL(fileURLWithPath: $0.path)))" }
                .joined(separator: "\n")
            found.toolTip = all.isEmpty ? nil : "The client tools on this Mac"
            spinner.stopAnimation(nil)
            // The notes' lengths changed: the Settings window takes the pane's new height.
            view.layoutSubtreeIfNeeded()
            preferredContentSize = view.fittingSize
        }
    }

    private func show(_ tools: [ClientTool], kind: ClientTool.Kind, chosen: String) {
        guard let note = notes[kind] else { return }
        (note.stringValue, note.textColor) = Self.note(tools, kind: kind, chosen: chosen)
    }

    /// What a tool's field gets (`tools` as `ClientTools.find` gives them for `chosen`): the program found or chosen and
    /// its version, or why there is none or it can't be used. The connection editor says the same of a connection's own.
    static func note(_ tools: [ClientTool], kind: ClientTool.Kind, chosen: String) -> (String, NSColor) {
        let names = kind == .client ? "mysql or mariadb" : "mysqldump or mariadb-dump"
        guard let tool = chosen.isEmpty ? ClientTools.best(tools, for: nil) : tools.first else {
            return ("No \(names) found. Install MySQL's or MariaDB's client tools (for example with Homebrew) and choose "
                + "Find Again, or choose the program." + (kind == .dump ? " Until then Export uses AirSQL's own." : ""), .statusBad)
        }
        if case .unusable(let why) = ClientTools.fit(tool, server: nil) { return (why, .statusBad) }
        return ((chosen.isEmpty ? "Found: " : "✓ ") + tool.title + (chosen.isEmpty ? " · " + tool.path : "")
            + " (\(tool.version?.family.title ?? ""))", chosen.isEmpty ? .secondaryLabelColor : .statusOK)
    }
}
