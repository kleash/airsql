// Running a JavaScript file with mongosh (Run Script with mongosh…, mongo_run_script): the password on mongosh's standard
// input, never its command line; then, against the Mongo lab (AIRSQL_MONGO_LAB=1), an agent's script waits for the
// person's Run, writes, stops at its first error, and is refused where it may not run.
import AppKit
import Foundation
import Testing
@testable import AirSQL
@testable import AirSQLCore

struct MongoScriptRunTests {
    /// A stand-in mongosh that asks for the password as mongosh does on a pipe, then says what it got.
    @Test func thePasswordGoesOnStandardInputAndItsPromptIsLeftOut() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("airsql-script-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("mongosh")
        let fake = "#!/bin/sh\nprintf 'Enter password: '\nread pw\nprintf '******\\n'\necho \"args: $*\"\necho \"got: $pw\"\n"
            + "echo 'MongoServerError: E11000 duplicate key' >&2\nexit 1\n"
        #expect(FileManager.default.createFile(atPath: tool.path, contents: Data(fake.utf8), attributes: [.posixPermissions: 0o755]))
        let argv = [tool.path, "mongodb://127.0.0.1:1/shop?authSource=admin", "--username", "ana"]
        let result = await MongoShell.runScript(argv, file: "/x/go live.js", password: "S3cret w", cancellation: Cancellation())
        #expect(result.status == 1)
        #expect(result.output == "args: mongodb://127.0.0.1:1/shop?authSource=admin --username ana --quiet --norc --file /x/go live.js\n"
                + "got: S3cret w\n", "\(result.output)")
        #expect(MongoScriptRun.output(result).hasSuffix("got: S3cret w\nMongoServerError: E11000 duplicate key"))
        #expect(MongoScriptRun.summary(result, name: "go live.js")
                == "go live.js stopped (status 1): MongoServerError: E11000 duplicate key What ran before stays.")
        #expect(MongoScriptRun.summary(CommandResult(status: 0), name: "a.js") == "Ran a.js.")

        // No user: nothing is asked, and an empty line on standard input changes nothing.
        let quiet = await MongoShell.runScript([tool.path], file: "/a.js", password: nil, cancellation: Cancellation())
        #expect(quiet.output.hasPrefix("args: --quiet --norc --file /a.js\ngot: \n"))
    }

    @Test func theToolIsListedAsOneThatWrites() throws {
        let tool = try #require(AgentTools.list.first { $0["name"] as? String == "mongo_run_script" })
        let annotations = try #require(tool["annotations"] as? [String: Any])
        #expect(annotations["readOnlyHint"] as? Bool == false && annotations["destructiveHint"] as? Bool == true)
        #expect(((tool["inputSchema"] as? [String: Any])?["required"] as? [String]) == ["connection", "script"])
    }
}

extension AppTests {
    @Test(.enabled(if: MongoLab.enabled && MongoShell.find() != nil))
    func anAgentsScriptRunsOnlyAfterThePersonsRun() async throws {
        let (main, harness, service, solo) = try await proposalWindow(try scratch())
        defer { service.close() }
        let model = main.model, database = "lane_mongo_script"
        func structured(_ reply: [String: Any]) -> [String: Any] { reply["structuredContent"] as? [String: Any] ?? [:] }
        func message(_ reply: [String: Any]) -> String {
            ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
        func run(_ script: String) -> Task<[String: Any], Never> {
            Task { await service.handle("mongo_run_script", ["connection": solo.name, "database": database, "script": script,
                                                             "name": "golive.js"], client: "test agent") }
        }
        // The tree's database menu has the person's command.
        let row = SidebarNode.Kind.mongo(solo.id, MongoTreeItem(database: "shop"))
        let shop = try #require(main.sidebar.treeNodes[row])
        #expect(main.sidebar.treeMenu([shop]).items.contains { $0.action == Commands.mongoRunScript.action })

        // It waits on the preview sheet, which the agent can't press; the person's Run runs it.
        let write = run("db.t.drop(); db.t.insertMany([{ _id: 1 }, { _id: 2 }]); print('count=' + db.t.countDocuments())")
        #expect(await eventually(timeout: 10) { main.window?.attachedSheet != nil })
        #expect(await agentCall(service, "press", ["id": "preview.run"]).error != nil)
        #expect(await call(harness, "press", ["id": "preview.run"]).error == nil)
        let wrote = structured(await write.value)
        #expect(wrote["ok"] as? Bool == true && wrote["status"] as? Int == 0 && wrote["database"] as? String == database, "\(wrote)")
        #expect((wrote["output"] as? String)?.contains("count=2") == true, "\(wrote)")

        // It stops at its first error; what ran before stays.
        let failing = run("db.t.insertOne({ _id: 3 }); db.t.insertOne({ _id: 1 }); print('never')")
        #expect(await eventually(timeout: 10) { main.window?.attachedSheet != nil })
        #expect(await call(harness, "press", ["id": "preview.run"]).error == nil)
        let failed = structured(await failing.value)
        #expect(failed["ok"] as? Bool == false && (failed["status"] as? Int ?? 0) != 0)
        let output = failed["output"] as? String ?? ""
        #expect(output.contains("E11000") && !output.contains("never"), "\(output)")

        // Declined: nothing runs.
        let declined = run("db.t.drop()")
        #expect(await eventually(timeout: 10) { main.window?.attachedSheet != nil })
        #expect(await call(harness, "press", ["id": "preview.cancel"]).error == nil)
        #expect(message(await declined.value).contains("declined"))

        // Refused before anyone is asked: a read-only connection, Schema access only.
        let index = try #require(model.data.connections.firstIndex { $0.id == solo.id })
        model.data.connections[index].readOnly = true
        #expect(message(await run("db.t.drop()").value).contains("read-only"))
        model.data.connections[index].readOnly = false
        model.data.connections[index].agentAccess = .schema
        #expect(message(await run("db.t.drop()").value).contains("needs Schema + read"))
        model.data.connections[index].agentAccess = .schemaRead
        #expect(main.window?.attachedSheet == nil)

        // The person's window: the script's text, Run asks first, then what mongosh printed (the documents are there),
        // and the scratch database goes.
        let open = try #require(model.openMongo[solo.id])
        let sheet = MongoScriptSheet(model: model, ref: MongoCollectionRef(open: open, database: database, collection: "", kind: .collection),
                                     program: try #require(MongoShell.find()))
        sheet.show(on: try #require(main.window))
        defer { sheet.close() }
        #expect(!sheet.runButton.isEnabled && sheet.runButton.toolTip == "Choose the script to run first")
        sheet.use(URL(fileURLWithPath: try scriptFile("print('left=' + db.t.countDocuments()); db.dropDatabase()")))
        let content = try #require(sheet.window?.contentView)
        let text = try #require(descendants(of: content).first { $0.accessibilityIdentifier() == "mongoScript.text" } as? NSTextView)
        #expect(await eventually(timeout: 5) { text.string.hasPrefix("print('left=") })
        sheet.runButton.performClick(nil)
        let alert = try #require(await eventually(timeout: 5) { sheet.window?.attachedSheet != nil } ? sheet.window?.attachedSheet : nil)
        sheet.window?.endSheet(alert, returnCode: .alertSecondButtonReturn)
        #expect(await eventually(timeout: 30) { !sheet.running && sheet.status.stringValue == "Ran script.js." }, "\(sheet.status.stringValue)")
        #expect(text.string.hasPrefix("left=3\n"), "\(text.string)")
        let names = try await open.connection.session(.main).command(BSONDocument([("listDatabases", .int32(1)), ("nameOnly", .bool(true))]),
                                                                     database: "admin")
        #expect(!names.extendedJSON(.relaxed).contains(database))
        await open.connection.close()
    }

    private func scriptFile(_ text: String) throws -> String {
        let url = URL(fileURLWithPath: try scratch()).appendingPathComponent("script.js")
        try Data(text.utf8).write(to: url)
        return url.path
    }
}
