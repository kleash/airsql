import AppKit

/// MongoDB's own commands (mongo-plan, Phase 1): opening a collection from the tree, a collection tab's pages and its
/// sub-documents, and copying documents. Running, refreshing, counting, cancelling and the history are the console's and
/// the grid's commands, which a collection tab answers too.
extension Commands {
    static let openCollection = Command("Open Collection", #selector(SidebarController.openCollection(_:)), "O", [.command, .option],
                                        tip: "Open the selected collections' documents in tabs of their own")
    static let collectionDocuments = Command("Documents", #selector(MongoCollectionController.showCollectionPage(_:)), "4", [.control, .option],
                                             tag: MongoCollectionController.Page.documents.rawValue, tip: "Show the collection's documents in the grid")
    static let collectionJSON = Command("JSON", #selector(MongoCollectionController.showCollectionPage(_:)), "5", [.control, .option],
                                        tag: MongoCollectionController.Page.json.rawValue,
                                        tip: "Show the documents loaded as Extended JSON, or the grid again")
    static let collectionSchema = Command("Schema", #selector(MongoCollectionController.showCollectionPage(_:)), "6", [.control, .option],
                                          tag: MongoCollectionController.Page.schema.rawValue,
                                          tip: "Sample the collection and show each field's types, values and range")
    static let expandField = Command("Expand Field", #selector(MongoCollectionController.toggleField(_:)),
                                     tip: "Show a sub-document's fields as columns of their own, or as one column again")
    static let copyDocuments = Command("Copy Documents", #selector(MongoCollectionController.copyDocuments(_:)), "C", [.command, .option],
                                       tip: "Copy the selected rows' documents as Extended JSON, one per line")

    static let mongoCommands = [openCollection, collectionDocuments, collectionJSON, collectionSchema, expandField, copyDocuments]
        + aggregationCommands + [editValue, removeField] + mongoIndexCommands + mongoBulkCommands + mongoAdminCommands + mongoHostCommands + mongoCompareCommands + mongoUsersCommands
        + mongoWatchCommands + mongoDumpCommands + mongoStageCommands + mongoQueryCommands + mongoScriptCommands
}

// MARK: Aggregation (lane M4-app)

extension Commands {
    static let newAggregation = Command("New Aggregation", #selector(SidebarController.newAggregation(_:)), "a", [.command, .option],
                                        tip: "Open a tab that runs and explains an aggregation pipeline on the collection")

    static let aggregationCommands = [newAggregation] + pipelineCommands
}

// MARK: Pipelines (lane P2-aggregate)

extension Commands {
    static let runToStage = Command("Run to Here", #selector(MongoAggregationController.runToStage(_:)), "\r", [.control, .command],
                                    tip: "Run the pipeline up to the stage at the caret and show what that stage gives")
    static let countStages = Command("Count Each Stage", #selector(MongoAggregationController.countStages(_:)),
                                     tip: "Count the documents each stage gives, running the pipeline once per stage")
    static let savePipeline = Command("Save Pipeline…", #selector(MongoAggregationController.savePipeline(_:)),
                                      tip: "Keep the pipeline under a name, to open it again in this collection")
    static let renamePipeline = Command("Rename Saved Pipeline…", #selector(MongoAggregationController.renamePipeline(_:)),
                                        tip: "Give the saved pipeline open in this tab another name")
    static let deletePipeline = Command("Delete Saved Pipeline…", #selector(MongoAggregationController.deletePipeline(_:)),
                                        tip: "Forget the saved pipeline open in this tab; the editor keeps its text")
    static let saveAsView = Command("Save as View…", #selector(MongoAggregationController.saveAsView(_:)),
                                    tip: "Make a view on the collection that gives what the pipeline gives; the command shows first")
    static let openMongosh = Command("Open mongosh in Terminal", #selector(MongoShellMenu.openMongosh(_:)),
                                     tip: "Open your own mongosh in Terminal on this connection, through its route")

    static let pipelineCommands = [runToStage, countStages, savePipeline, renamePipeline, deletePipeline, saveAsView, openMongosh]
}

// MARK: Export and import (lane M5)

extension Commands {
    static let exportDocuments = Command("Export Documents…", #selector(MongoTransferMenu.exportDocuments(_:)),
                                         tip: "Write the collection's documents, or what its tab finds, to Extended JSON or CSV")
    static let importDocuments = Command("Import Documents…", #selector(MongoTransferMenu.importDocuments(_:)),
                                         tip: "Insert the documents of an Extended JSON or CSV file into a collection")

    static let mongoTransferCommands = [exportDocuments, importDocuments]
}

// MARK: Editing documents (lane M3-app). Insert, duplicate, delete, revert and Apply are the grid's commands, which a
// collection tab answers under its own titles.
extension Commands {
    static let editValue = Command("Edit Value…", #selector(MongoCollectionController.editValue(_:)),
                                   tip: "Edit the selected field in shell form, or change its type; a new document opens whole")
    static let removeField = Command("Remove Field", #selector(MongoCollectionController.removeField(_:)),
                                     tip: "Remove the selected fields from their documents, as a pending change")
}

// MARK: Indexes (lane M-index)

extension Commands {
    static let collectionIndexes = Command("Indexes", #selector(MongoCollectionController.showCollectionPage(_:)), "7", [.control, .option],
                                           tag: MongoCollectionController.Page.indexes.rawValue,
                                           tip: "Show the collection's indexes with their sizes and how often each is used")
    static let createIndex = Command("Create Index…", #selector(MongoCollectionController.createIndex(_:)),
                                     tip: "Make a new index on the collection; its command shows before it runs")
    static let dropIndex = Command("Drop Index…", #selector(MongoCollectionController.dropIndex(_:)),
                                   tip: "Delete the selected index; its command shows before it runs")
    static let hideIndex = Command("Hide Index…", #selector(MongoCollectionController.toggleIndexHidden(_:)),
                                   tip: "Hide the selected index from the query planner, or show it again; it stays up to date")

    static let mongoIndexCommands = [collectionIndexes, createIndex, dropIndex, hideIndex]
}

// MARK: Update Many and Delete Many (lane P2-bulk)

extension Commands {
    static let updateMany = Command("Update Many…", #selector(MongoCollectionController.updateMany(_:)),
                                    tip: "Change every document a filter matches; the command and how many it matches show first")
    static let deleteMany = Command("Delete Many…", #selector(MongoCollectionController.deleteMany(_:)),
                                    tip: "Delete every document a filter matches; the command and how many it matches show first")

    static let mongoBulkCommands = [updateMany, deleteMany]
}

// MARK: Collections, views and databases (lane P2-admin)

extension Commands {
    static let createCollection = Command("Create Collection…", #selector(SidebarController.createCollection(_:)),
                                          tip: "Make a collection in the database: plain, capped, time-series or with rules")
    static let createView = Command("Create View…", #selector(SidebarController.createView(_:)),
                                    tip: "Make a read-only view of a collection through an aggregation pipeline")
    static let createMongoDatabase = Command("Create Database…", #selector(SidebarController.createMongoDatabase(_:)),
                                             tip: "Make a database with its first collection: MongoDB keeps no empty database")
    static let renameCollection = Command("Rename Collection…", #selector(SidebarController.renameCollection(_:)),
                                          tip: "Give the collection a new name in its database")
    static let editValidation = Command("Validation Rules…", #selector(SidebarController.editValidation(_:)),
                                        tip: "See and change the rules the collection's documents must follow")
    static let dropCollection = Command("Drop Collection…", #selector(SidebarController.dropCollection(_:)),
                                        tip: "Delete the collection with its documents and indexes, or the view")
    static let dropMongoDatabase = Command("Drop Database…", #selector(SidebarController.dropMongoDatabase(_:)),
                                           tip: "Delete the database with every collection and view in it")

    static let mongoAdminCommands = [createCollection, createView, createMongoDatabase, renameCollection, editValidation,
                                     dropCollection, dropMongoDatabase]
}

// MARK: Host (lane P2-host)

extension Commands {
    static let mongoServer = Command("Server", #selector(SidebarController.showMongoHost(_:)), tag: MongoHostContent.Pane.server.rawValue,
                                     tip: MongoHostContent.Pane.server.tip)
    static let mongoMembers = Command("Members", #selector(SidebarController.showMongoHost(_:)), tag: MongoHostContent.Pane.members.rawValue,
                                      tip: MongoHostContent.Pane.members.tip)
    static let mongoOperations = Command("Operations", #selector(SidebarController.showMongoHost(_:)), tag: MongoHostContent.Pane.operations.rawValue,
                                         tip: MongoHostContent.Pane.operations.tip)
    static let mongoDiskUsage = Command("Disk Usage", #selector(SidebarController.showMongoDiskUsage(_:)),
                                        tip: "Show where the space went on the MongoDB server, or in the selected database")
    static let killOperation = Command("Kill Operation…", #selector(MongoHostContent.killOperation(_:)),
                                       tip: "Stop the selected operations on the server (asks first)")

    static let mongoHostCommands = [mongoServer, mongoMembers, mongoOperations, mongoDiskUsage, killOperation]
}

// MARK: Compare (lane P2-compare)

extension Commands {
    static let compareCollection = Command("Compare With…", #selector(SidebarController.compareCollection(_:)),
                                           tip: "Compare the collection's documents, indexes and options with another collection's")
    static let reconcileCollection = Command("Reconcile…", #selector(MongoCompareWindowController.reconcile(_:)),
                                             tip: "Make the target's documents match the source's; the commands show before they run")

    static let mongoCompareCommands = [compareCollection, reconcileCollection]
}

// MARK: Users and roles (lane P4-users)

extension Commands {
    static let mongoUsers = Command("Users and Roles", #selector(SidebarController.showMongoUsers(_:)),
                                    tip: "Show the MongoDB server's users and custom roles, with the roles each holds")
    static let newMongoUser = Command("New User…", #selector(MongoUsersContent.newMongoUser(_:)),
                                      tip: "Make a user with a password and a role to start with (shows the command first)")
    static let changeMongoPassword = Command("Change Password…", #selector(MongoUsersContent.changeMongoPassword(_:)),
                                             tip: "Give the selected user a new password (shows the command first)")
    static let grantMongoRole = Command("Grant Role…", #selector(MongoUsersContent.grantMongoRole(_:)),
                                        tip: "Give the selected user a built-in or custom role on a database (shows the command first)")
    static let revokeMongoRole = Command("Revoke Role…", #selector(MongoUsersContent.revokeMongoRole(_:)),
                                         tip: "Take one of its roles away from the selected user (shows the command first)")
    static let dropMongoAccount = Command("Drop User…", #selector(MongoUsersContent.dropMongoAccount(_:)),
                                          tip: "Delete the selected user or custom role; its name is typed to confirm")

    static let mongoUsersCommands = [mongoUsers, newMongoUser, changeMongoPassword, grantMongoRole, revokeMongoRole, dropMongoAccount]
}

// MARK: Watch Changes (lane P4-watch)

extension Commands {
    static let watchChanges = Command("Watch Changes", #selector(SidebarController.watchChanges(_:)),
                                      tip: "Open a tab that shows the collection's or database's changes as they happen")

    static let mongoWatchCommands = [watchChanges]
}

// MARK: Dump and restore (lane P4-dump)

extension Commands {
    static let mongoDump = Command("Dump with mongodump…", #selector(MongoDumpMenu.dumpMongo(_:)),
                                   tip: "Write a database or a collection to one .archive.gz file with your own mongodump")
    static let mongoRestore = Command("Restore with mongorestore…", #selector(MongoDumpMenu.restoreMongo(_:)),
                                      tip: "Write an .archive.gz file's databases into the server with your own mongorestore; it asks first")

    static let mongoRunScript = Command("Run Script with mongosh…", #selector(MongoDumpMenu.runMongoScript(_:)),
                                        tip: "Run a JavaScript file with your own mongosh in a database of this connection; it asks first")

    static let mongoDumpCommands = [mongoDump, mongoRestore, mongoRunScript]
}

// MARK: Stages | Shell (lane P5-stages)

extension Commands {
    static let pipelineStages = Command("Edit as Stages", #selector(MongoAggregationController.showPipelineMode(_:)), "8", [.control, .option],
                                        tag: MongoAggregationController.Mode.stages.rawValue,
                                        tip: "Build the pipeline from cards: Join, Filter, Group, Sort… with SQL's words beside them")
    static let pipelineShell = Command("Edit as Shell", #selector(MongoAggregationController.showPipelineMode(_:)), "9", [.control, .option],
                                       tag: MongoAggregationController.Mode.shell.rawValue,
                                       tip: "Type the pipeline in shell form, as mongosh takes it")

    static let pipelineSQL = Command("Edit as SQL", #selector(MongoAggregationController.showPipelineMode(_:)), "0", [.control, .option],
                                     tag: MongoAggregationController.Mode.sql.rawValue,
                                     tip: "Write a SELECT with JOIN, GROUP BY and the rest; it becomes the pipeline")
    static let queryWithSQL = Command("Query with SQL…", #selector(SidebarController.queryWithSQL(_:)),
                                      tip: "Open a tab that turns a SELECT on the collection into a pipeline and runs it")

    static let mongoStageCommands = [pipelineStages, pipelineShell, pipelineSQL, queryWithSQL]
}

// MARK: Query builder (lane P5-query)

extension Commands {
    static let aggregateQuery = Command("Aggregate…", #selector(MongoCollectionController.aggregateQuery(_:)),
                                        tip: "Group, join and reshape these documents in steps: a pipeline that starts with this query")
    static let queryBuilder = Command("Query Builder", #selector(MongoCollectionController.toggleQueryBuilder(_:)),
                                      tip: "Build the query from fields, operators and values, or type it in shell form")

    static let mongoQueryCommands = [aggregateQuery, queryBuilder]
}

// MARK: Query as JavaScript

extension Commands {
    static let copyQueryScript = Command("Copy Query as JavaScript", #selector(MongoCollectionController.copyQueryScript(_:)),
                                         tip: "Copy the tab's find or pipeline as a script mongosh runs as it is")
    static let exportQueryScript = Command("Export Query as JavaScript…", #selector(MongoCollectionController.exportQueryScript(_:)),
                                           tip: "Save the tab's find or pipeline as a .js file mongosh runs as it is")

    static let mongoScriptCommands = [copyQueryScript, exportQueryScript]
}
