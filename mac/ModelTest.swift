import Foundation
import ImageIO
import SQLite3

@main
struct ModelTest {
    private static let visitIDs = ["Day", "month", "unknown", "year"]
    private static let orphanPhotoID = "B66523BA-C935-49CA-BB92-32420FE4D76E"

    static func main() throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard let path = arguments.last, path.hasPrefix("/"), arguments.count == 1 || arguments.first == "--prepare" else {
            throw LibraryError("需要一个新建隔离夹具目录。")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard try !LibraryStore.exists(root) else { throw LibraryError("测试目录已存在。") }
        let sourceRoot = root.appendingPathComponent("legacy", isDirectory: true)
        let photos = sourceRoot.appendingPathComponent("Photos", isDirectory: true)
        let photoID = "E7CEB223-997E-4E62-9D17-607F1C72C0F6"
        let photo = photos.appendingPathComponent(photoID + ".jpg")
        let jpeg = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAACAAIBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAAAP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AP//Z"
        guard let content = Data(base64Encoded: jpeg) else { throw LibraryError("fixture photo invalid") }
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try content.write(to: photos.appendingPathComponent(orphanPhotoID + ".jpg"))
        let source = RhythmFootprints(directory: sourceRoot, geography: nil, group: nil)
        try generateLegacy(source.database, photo: photo.lastPathComponent, photoID: photoID, bytes: content)
        if arguments.first == "--prepare" {
            try content.write(to: photo)
            print(sourceRoot.path)
            return
        }
        try verifyRouteContract(source)
        let target = root.appendingPathComponent("new", isDirectory: true)
        try verifyMigration(source, photo: photo, content: content, target: target)
        try verifyAfterReopen(source, photoID: photoID, original: content, target: target)
        try verifyTrain(source, photoID: photoID, root: root)
        try verifyStandaloneTrain(root)
        try verifyBundledCatalog(root)
        try verifyInboxAndTemplates(root.appendingPathComponent("planner", isDirectory: true))
        let corrupt = root.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: false)
        try Data("no library".utf8).write(to: corrupt.appendingPathComponent("user-file"))
        try expectError("missing main library") { _ = try LibraryStore(directory: corrupt) }
        print("合成旧足迹、重开后原 ID、JPEG 附件、列车重试和一次性结算、原资料保留和链接契约核验通过。")
    }

    private static func verifyMigration(_ source: RhythmFootprints, photo: URL, content: Data, target: URL) throws {
        let before = try Data(contentsOf: source.database)
        let store = try LibraryStore(directory: target)
        try expectError("duplicate writer") { _ = try LibraryStore(directory: target) }
        try expectError("missing legacy photo fails atomically") { _ = try source.importInto(store) }
        try check(try store.read()["revision"] as? Int == 0, "failed import changed the live library")
        try content.write(to: photo)

        let first = try source.importInto(store)
        let result = first["importResult"] as? JSON
        try check(result?["added"] as? Int == 4, "historical visit count")
        let imported = try store.read()
        let visits = imported["footprints"] as? [JSON]
        let dates = Dictionary(uniqueKeysWithValues: (visits ?? []).compactMap { visit -> (String, String)? in
            guard let id = visit["id"] as? String, let date = visit["visitedAt"] as? String else { return nil }
            return (id, date)
        })
        try check(dates == ["rhythm:year": "1999", "rhythm:month": "2020-08", "rhythm:day": "2020-02-29"], "date precision")
        var edited = LibraryStore.publicLibrary(imported)
        var records = edited["footprints"] as? [JSON] ?? []
        guard let row = records.firstIndex(where: { $0["id"] as? String == "rhythm:day" }),
              let assets = records[row]["attachments"] as? [JSON], let attachment = assets.first else {
            throw LibraryError("fixture photo not reachable")
        }
        let importedPhoto = try store.readableAttachment(attachment)
        try check(try Data(contentsOf: importedPhoto) == content, "historical bytes not preserved")
        try source.prepareHandoff(store)
        let proofFile = target.appendingPathComponent(RhythmFootprints.handoffFilename)
        let proof = try JSONSerialization.jsonObject(with: Data(contentsOf: proofFile)) as? JSON
        try check((proof?["visitIds"] as? [String])?.count == 4, "handoff visit count")
        try check((proof?["assets"] as? [JSON])?.count == 2, "handoff attachment count includes unlinked original")
        try check(proof?["schemaVersion"] as? Int == 2 && proof?["sourceEvidence"] as? String == "sqlite", "v2 SQLite proof")
        try check(proof?["sourcePath"] as? String == source.database.resolvingSymlinksInPath().path, "v2 SQLite source path")
        try check((proof?["train"] as? JSON)?["outcome"] as? String == "seeded", "train handoff outcome")
        let orphan = photo.deletingLastPathComponent().appendingPathComponent(orphanPhotoID + ".jpg")
        try Data([0xFF]).write(to: orphan, options: .atomic)
        try expectError("handoff validates old unlinked original bytes again") { try source.prepareHandoff(store) }
        try content.write(to: orphan, options: .atomic)

        let rawImports = (imported["imports"] as? JSON)?[RhythmFootprints.archiveKey] as? JSON
        let visibleImports = (edited["imports"] as? JSON)?[RhythmFootprints.archiveKey] as? JSON
        try check(rawImports?["rows"] != nil && visibleImports?["rows"] == nil, "raw rows crossed the bridge")
        try check((records[row]["legacy"] as? JSON)?["record"] == nil, "raw visit crossed the bridge")
        records[row]["tripId"] = "itinerary-fixture"
        records[row]["itemId"] = "arrival-fixture"
        records[row]["day"] = "2020-02-29"
        edited["trips"] = [["id": "itinerary-fixture", "title": "会议", "kind": "会议",
                            "items": [["id": "arrival-fixture", "title": "到站"]], "checklist": []]]
        edited["footprints"] = records
        var changed = edited
        records[row]["notes"] = "本机行程备注"
        changed["footprints"] = records
        try expectError("immutable historical contents") { _ = try store.write(changed, expectedRevision: 1) }
        changed = edited
        changed["footprints"] = (edited["footprints"] as? [JSON] ?? []).filter { $0["id"] as? String != "rhythm:year" }
        try expectError("immutable historical identity") { _ = try store.write(changed, expectedRevision: 1) }
        _ = try store.write(edited, expectedRevision: 1)
        try expectError("stale revision") { _ = try store.write(edited, expectedRevision: 1) }
        let second = try source.importInto(store)
        try check((second["library"] as? JSON)?["revision"] as? Int == 2, "import repeated write")
        try check(try Data(contentsOf: source.database) == before, "old SQLite bytes changed")
        try check(try Data(contentsOf: photo) == content, "old photo bytes changed")

        let fixtureWriter = try modifyLegacyInWAL(source.database)
        defer { sqlite3_close(fixtureWriter) }
        let liveWAL = URL(fileURLWithPath: source.database.path + "-wal")
        let beforeWAL = try Data(contentsOf: liveWAL)
        try expectError("source revision invalidates handoff") { try source.prepareHandoff(store) }
        _ = try source.importInto(store)
        let revised = try store.read()["footprints"] as? [JSON]
        let updated = revised?.first { $0["id"] as? String == "rhythm:day" }
        try check(updated?["tripId"] as? String == "itinerary-fixture", "reimport removed local linkage")
        try check(updated?["itemId"] as? String == "arrival-fixture" && updated?["day"] as? String == "2020-02-29",
                  "reimport removed stop and day linkage")
        try check(updated?["notes"] as? String == "旧记录", "reimport changed a historical note")
        try check((updated?["legacy"] as? JSON)?["tripTitle"] as? String == "变更会议名", "reimport missed source metadata")
        try check(try Data(contentsOf: liveWAL) == beforeWAL, "read-only import modified source WAL")
        try source.prepareHandoff(store)
    }

    private static func verifyAfterReopen(_ source: RhythmFootprints, photoID: String, original: Data, target: URL) throws {
        let reopened = try LibraryStore(directory: target)
        let library = try reopened.read()
        let visits = library["footprints"] as? [JSON] ?? []
        let visibleIDs = visits.compactMap { $0["id"] as? String }.sorted()
        let originalIDs = visits.compactMap { ($0["legacy"] as? JSON)?["id"] as? String }.sorted()
        let normalizedIDs = visitIDs.map { "rhythm:" + $0.lowercased() }
        try check(visibleIDs == normalizedIDs && originalIDs == visitIDs, "exact visit IDs after reopen")
        guard let visit = visits.first(where: { $0["id"] as? String == "rhythm:day" }),
              let attachments = visit["attachments"] as? [JSON], attachments.count == 1,
              let attachment = attachments.first else { throw LibraryError("reopened historical attachment missing") }
        try check(visit["tripId"] as? String == "itinerary-fixture", "trip linkage after reopen")
        try check(visit["itemId"] as? String == "arrival-fixture" && visit["day"] as? String == "2020-02-29", "stop and day linkage after reopen")
        let archive = (library["imports"] as? JSON)?[RhythmFootprints.archiveKey] as? JSON
        let rows = archive?["rows"] as? [JSON] ?? []
        let archivedIDs = rows.compactMap { row -> String? in
            guard let kind = row["kind"] as? String, let id = row["id"] as? String else { return nil }
            return kind + ":" + id
        }.sorted()
        let expected = (["city:c-fixture", "meta:main", "photo:" + photoID, "photo:" + orphanPhotoID,
                         "trip:t-fixture"] + visitIDs.map { "visit:" + $0 }).sorted()
        try check(archivedIDs == expected, "exact old SQLite row identities after reopen")
        let attachmentURL = try reopened.readableAttachment(attachment)
        let bytes = try Data(contentsOf: attachmentURL)
        try check(bytes == original && attachment["sha256"] as? String == LibraryStore.hash(original), "reopened attachment differs from source digest")
        guard let imageSource = CGImageSourceCreateWithURL(attachmentURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw LibraryError("reopened attachment cannot be decoded as an image")
        }
        try check(image.width == 2 && image.height == 2, "reopened fixture image dimensions")

        let repeated = try source.importInto(reopened)
        let statistics = repeated["importResult"] as? JSON
        try check(statistics?["added"] as? Int == 0 && statistics?["updated"] as? Int == 0, "reopened import added duplicate records")
        let final = try reopened.read()
        try check(final["revision"] as? Int == library["revision"] as? Int, "reopened import changed revision")
    }

    private static func verifyInboxAndTemplates(_ target: URL) throws {
        do {
            let store = try LibraryStore(directory: target)
            let incoming: JSON = ["id": "draft", "title": "合成火车票", "kind": "transit", "createdAt": "2026-11-28",
                                  "origin": "甲站", "destination": "乙站", "source": "测试文字", "importKey": "fixture-key"]
            let template: JSON = ["id": "template", "title": "模板", "rows": [["id": "list", "text": "车票", "group": "交通"]]]
            var proposed = try store.read()
            proposed["inbox"] = [incoming]
            proposed["checklistTemplates"] = [template]
            let saved = try store.write(proposed, expectedRevision: 0)
            try check((saved["inbox"] as? [JSON])?.first?["importKey"] as? String == "fixture-key", "saving inbox")
            var invalid = saved
            invalid["checklistTemplates"] = [["id": "bad", "title": "模板", "rows": [["id": "x", "group": 1]]]]
            try expectError("invalid template group") { _ = try store.write(invalid, expectedRevision: 1) }
        }
        let store = try LibraryStore(directory: target)
        let after = try store.read()
        try check((after["inbox"] as? [JSON])?.first?["destination"] as? String == "乙站", "reading inbox after reopen")
        let rows = (after["checklistTemplates"] as? [JSON])?.first?["rows"] as? [JSON]
        try check(rows?.first?["group"] as? String == "交通", "reading templates after reopen")
    }

    private static func verifyRouteContract(_ source: RhythmFootprints) throws {
        try check(RhythmFootprints.groupID == "5G96498KGJ.com.gaojiezou.rhythm", "legacy group identity changed")
        try check(RhythmFootprints.sourceBundleID == "com.gaojiezou.rhythm", "legacy app identity changed")
        try check(TrainTransfer.route == "gaoxingcheng://footprints/train", "incoming train URL changed")
        try check(source.database.path == source.directory.appendingPathComponent("footprints.sqlite").path, "legacy database basename changed")
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: assets.appendingPathComponent("Info.plist")), options: [], format: nil) as? JSON
        let urlTypes = plist?["CFBundleURLTypes"] as? [JSON]
        try check(urlTypes?.first?["CFBundleURLSchemes"] as? [String] == ["gaoxingcheng"], "incoming route scheme changed")
    }

    private static func verifyTrain(_ source: RhythmFootprints, photoID: String, root: URL) throws {
        let directory = root.appendingPathComponent("train", isDirectory: true)
        let before = try Data(contentsOf: source.database)
        let initial = try fixtureTrain(photoID: photoID)
        let now = Date(timeIntervalSinceReferenceDate: 700_000_200)
        let initialState = try TrainTransfer.decode(initial)
        try check(initial["lastCruiseAt"] is String
                  && (initial["journey"] as? JSON)?["startedAt"] is String
                  && (initial["journey"] as? JSON)?["arrivesAt"] is String, "v4.13 SQLite dates are ISO-8601 strings")
        try check(initialState.journey?.startedAt == Date(timeIntervalSinceReferenceDate: 700_000_050)
                  && initialState.journey?.arrivesAt == Date(timeIntervalSinceReferenceDate: 700_000_180)
                  && initialState.lastCruiseAt == initialState.journey?.startedAt, "preserve all official v4.13 train timestamps")
        do {
            let store = try LibraryStore(directory: directory)
            _ = try source.importInto(store)
            let imported = try store.read()
            try check(try TrainTransfer.hash(imported[TrainTransfer.stateKey] ?? [:]) == TrainTransfer.hash(initial),
                      "original train, complete route, claim IDs and unknown field")
            let priorFile = directory.appendingPathComponent("footprints-mac-handoff.json")
            let priorReceipt = Data("v1 left intact".utf8)
            try priorReceipt.write(to: priorFile)
            var firstVersion = imported
            firstVersion.removeValue(forKey: TrainTransfer.stateKey)
            firstVersion.removeValue(forKey: TrainTransfer.migrationKey)
            _ = try store.commit(firstVersion, revision: 1)
            try RhythmFootprints.prepareArchivedHandoff(store, currentSource: nil)
            let proofFile = directory.appendingPathComponent(RhythmFootprints.handoffFilename)
            let proof = try JSONSerialization.jsonObject(with: Data(contentsOf: proofFile)) as? JSON
            try check(proof?["sourceEvidence"] as? String == "verified-import", "v1 raw archive can seed a train without the old app")
            try check(proof?["sourcePath"] is NSNull, "archive-only receipt does not claim an SQLite source")
            try check(try (proof?["train"] as? JSON)?["sourceSHA256"] as? String == TrainTransfer.hash(initial),
                      "archive receipt hashes the original ISO strings")
            try check(try Data(contentsOf: priorFile) == priorReceipt, "v1 handoff receipt was overwritten")
            let settled = try TravelTrainSnapshot.load(store, action: .finish(autoTour: false), now: now)
            try check(settled.journal.train.materials == initialState.materials + 3 && settled.journal.train.cruiseCount == 8,
                      "gains one claimed arrival reward")
            try check(settled.journal.train.journey?.completed == true && settled.journal.train.currentStation?.id == "cn-110000",
                      "arrived from original v4.13 ISO timestamps and City snapshots")
            _ = try source.importInto(store)
            let second = try TravelTrainSnapshot.load(store, action: .refresh, now: now)
            try check(second.journal.train == settled.journal.train, "duplicate import or poll charged the old trip again")
            try check(try Data(contentsOf: source.database) == before, "train migration wrote to source")
            try source.prepareHandoff(store)
            let retained = try JSONSerialization.jsonObject(with: Data(contentsOf: proofFile)) as? JSON
            try check((retained?["train"] as? JSON)?["outcome"] as? String == "retained", "retains receiver changes in the proof")
            try check(try (retained?["train"] as? JSON)?["sourceSHA256"] as? String == TrainTransfer.hash(initial),
                      "receiver gameplay and reimport preserve the ISO source evidence")
        }
        let reopened = try LibraryStore(directory: directory)
        let beforeConflict = try TrainTransfer.decode(reopened.read()[TrainTransfer.stateKey])
        let arrivalAfterRestart = try TravelTrainSnapshot.load(reopened, action: .refresh, now: now).journal.train
        try check(arrivalAfterRestart.journey?.startedAt == initialState.journey?.startedAt
                  && arrivalAfterRestart.journey?.arrivesAt == initialState.journey?.arrivesAt
                  && arrivalAfterRestart.journey?.completed == true
                  && arrivalAfterRestart.materials == initialState.materials + 3
                  && arrivalAfterRestart.cruiseCount == initialState.cruiseCount + 1,
                  "reopening preserves the v4.13 journey and does not award it again")
        var changed = initial
        changed["materials"] = 32
        try writeTrain(changed, in: source.database)
        let conflict = try source.importInto(reopened)
        let statistics = conflict["importResult"] as? JSON
        try check(statistics?["trainStatus"] as? String == "conflict", "divergent trains conflict")
        try check(try TrainTransfer.decode(reopened.read()[TrainTransfer.stateKey]) == beforeConflict,
                  "divergent train overwrote receiver progress")
        try expectError("divergent trains cannot create a new success receipt") { try source.prepareHandoff(reopened) }
        try writeTrain(initial, in: source.database)
        try verifyTrainDateVariants(initial, source: source, root: root)
    }

    private static func verifyTrainDateVariants(_ initial: JSON, source: RhythmFootprints, root: URL) throws {
        let departure = 700_000_050.125
        let arrival = 700_000_180.75
        let departed = Date(timeIntervalSinceReferenceDate: departure)
        let arrived = Date(timeIntervalSinceReferenceDate: arrival)
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let variants: [(String, Any, Any)] = [
            ("cocoa", departure, arrival),
            ("fractional-iso", format.format(departed), format.format(arrived)),
        ]
        for (name, start, finish) in variants {
            var raw = initial
            var journey = initial["journey"] as? JSON ?? [:]
            journey["startedAt"] = start
            journey["arrivesAt"] = finish
            raw["journey"] = journey
            raw["lastCruiseAt"] = start
            try writeTrain(raw, in: source.database)
            let before = try Data(contentsOf: source.database)
            let store = try LibraryStore(directory: root.appendingPathComponent("train-" + name, isDirectory: true))
            _ = try source.importInto(store)
            let saved = try store.read()[TrainTransfer.stateKey]
            let state = try TrainTransfer.decode(saved)
            try check(state.lastCruiseAt == departed && state.journey?.startedAt == departed &&
                      state.journey?.arrivesAt == arrived, "exact timestamp compatibility for " + name)
            try check(try TrainTransfer.hash(saved ?? [:]) == TrainTransfer.hash(raw), "keeps raw storage for " + name)
            try source.prepareHandoff(store)
            let file = store.directory.appendingPathComponent(RhythmFootprints.handoffFilename)
            let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON
            try check(try (receipt?["train"] as? JSON)?["sourceSHA256"] as? String == TrainTransfer.hash(raw),
                      "keeps the raw source hash for " + name)
            try check(try Data(contentsOf: source.database) == before, "import writes no old bytes for " + name)
        }
        try writeTrain(initial, in: source.database)
    }

    private static func verifyBundledCatalog(_ root: URL) throws {
        guard let catalogPath = ProcessInfo.processInfo.environment["GAO_TEST_GEOGRAPHY"] else { return }
        let sourceDirectory = root.appendingPathComponent("builtin-source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
        let source = RhythmFootprints(directory: sourceDirectory, geography: URL(fileURLWithPath: catalogPath), group: nil)
        var db: OpaquePointer?
        guard sqlite3_open(source.database.path, &db) == SQLITE_OK else { throw LibraryError("builtin fixture open failed") }
        defer { sqlite3_close(db) }
        try execute(db, "CREATE TABLE items(kind TEXT NOT NULL, id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(kind,id))")
        try row(db, "meta", "main", ["schema": 1])
        try row(db, "visit", "builtin", ["id": "builtin", "cityID": "cn-110000", "date": ["precision": "unknown"],
                                         "note": "", "photoIDs": []])
        let store = try LibraryStore(directory: root.appendingPathComponent("builtin-receiver", isDirectory: true))
        let result = try source.importInto(store)
        let saved = (result["library"] as? JSON)?["footprints"] as? [JSON]
        try check((saved?.first?["legacy"] as? JSON)?["cityId"] as? String == "cn-110000" &&
                  saved?.first?["latitude"] is Double, "built-in Beijing resolves from the receiver catalog alone")
        try source.prepareHandoff(store)
        let file = store.directory.appendingPathComponent(RhythmFootprints.handoffFilename)
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON
        let train = receipt?["train"] as? JSON
        try check(train?["sourceSHA256"] is NSNull && train?["outcome"] as? String == "no-source-train", "absent train receipt")
    }

    private static func verifyStandaloneTrain(_ root: URL) throws {
        let directory = root.appendingPathComponent("standalone-receiver", isDirectory: true)
        let start = Date(timeIntervalSinceReferenceDate: 700_100_000)
        let visitIDs = ["brand-new-dalian", "brand-new-qingdao"]
        do {
            let store = try LibraryStore(directory: directory)
            var library = try store.read()
            library["footprints"] = [
                ["id": visitIDs[0], "title": "大连", "latitude": 38.90, "longitude": 121.62],
                ["id": visitIDs[1], "title": "青岛", "latitude": 36.07, "longitude": 120.38],
            ] as [JSON]
            _ = try store.write(library, expectedRevision: 0)
            let built = try TravelTrainSnapshot.load(store, action: .upgrade(.dining), now: start)
            try check(built.journal.train.materials == 0 && built.journal.train.carriageLevels["dining"] == 1, "local footprint rewards build a carriage")
            let departed = try TravelTrainSnapshot.load(store, action: .depart, now: start)
            try check(departed.journal.train.journey?.reward == 3 && departed.journal.train.journey?.completed == false, "independent receiver departs")
        }
        let reopened = try LibraryStore(directory: directory)
        let loaded = try TravelTrainSnapshot.load(reopened, action: .finish(autoTour: false), now: start.addingTimeInterval(601))
        try check(loaded.journal.train.cruiseCount == 1 && loaded.journal.train.materials == 3,
                  "local journey resumes and settles after independent restart")
        let recorded = try reopened.read()["footprints"] as? [JSON]
        try check(recorded?.compactMap { $0["id"] as? String } == visitIDs, "virtual rides leave real visits intact")

        var staged: JSON = [:]
        try expectError("legacy train null is different from a missing key") { _ = try TrainTransfer.importTrain(NSNull(), into: &staged) }
        try expectError("invalid train fields cannot produce an empty substitute") {
            _ = try TrainTransfer.importTrain(["materials": "broken"], into: &staged)
        }
        try expectError("invalid timestamps cannot produce an empty substitute") {
            _ = try TrainTransfer.importTrain(["lastCruiseAt": "invalid"], into: &staged)
        }
        _ = try TrainTransfer.importTrain(JSON(), into: &staged)
        let proof = try TrainTransfer.proof(JSON(), in: staged)
        try check(proof["sourceSHA256"] is String && proof["outcome"] as? String == "seeded", "explicit empty train still authenticates as a source object")
    }

    private static func check(_ assertion: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try assertion() else { throw LibraryError(message) }
    }

    private static func expectError(_ message: String, operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw LibraryError("Expected rejection: \(message)")
    }

    private static func execute(_ db: OpaquePointer?, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw LibraryError("fixture SQL error") }
    }

    private static func row(_ db: OpaquePointer?, _ kind: String, _ id: String, _ json: JSON) throws {
        let data = try LibraryStore.jsonData(json)
        let hex = data.map { String(format: "%02x", $0) }.joined()
        try execute(db, "INSERT OR REPLACE INTO items VALUES ('\(kind)', '\(id)', x'\(hex)')")
    }

    private static func fixtureTrain(photoID: String) throws -> JSON {
        let origin = City(id: "c-fixture", name: "合成市", english: "Fixture", aliases: "", countryID: "JPN",
                          provinceID: "", province: "合成省", continent: "亚洲", longitude: 139.2, latitude: 35.1, isCustom: true)
        let destination = City(id: "cn-110000", name: "北京", english: "Beijing", aliases: "", countryID: "CHN",
                               provinceID: "110000", province: "北京市", continent: "亚洲", longitude: 116.40, latitude: 39.90, isCustom: false)
        guard let id = UUID(uuidString: "A6B1EA74-70A4-47B0-ACC0-979B6386426B") else {
            throw LibraryError("fixture UUID invalid")
        }
        var train = TrainState()
        train.materials = 31
        train.lifetimeMaterials = 123
        train.carriageLevels = ["dining": 1, "sleeper": 2]
        train.carriageOrder = ["dining", "sleeper"]
        train.claimedVisitIDs = visitIDs
        train.claimedCityIDs = [origin.id, destination.id]
        train.claimedPhotoIDs = [photoID]
        train.claimedTripIDs = ["t-fixture"]
        train.claimedNoteIDs = ["Day"]
        train.lastCruiseAt = Date(timeIntervalSinceReferenceDate: 700_000_050)
        train.cruiseCount = 7
        train.currentStation = origin
        train.routeCityID = destination.id
        train.journey = TrainJourney(id: id, origin: origin, destination: destination,
                                     startedAt: Date(timeIntervalSinceReferenceDate: 700_000_050),
                                     arrivesAt: Date(timeIntervalSinceReferenceDate: 700_000_180), reward: 3)
        // Match the released GaoJieZou Mac repository's encoder for the SQLite meta/main row.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard var raw = try JSONSerialization.jsonObject(with: encoder.encode(train)) as? JSON else {
            throw LibraryError("fixture train invalid")
        }
        raw["extensionFixture"] = ["keep": "原字段"]
        return raw
    }

    private static func writeTrain(_ train: JSON, in url: URL) throws {
        var db: OpaquePointer?
        let opened = sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { throw LibraryError("fixture reopen failed") }
        try row(db, "meta", "main", ["schema": 1, "datasetVersion": "2026-09-21.1", "residentCityID": "c-fixture",
                                     "modifiedAt": "2026-01-01T00:00:00Z", "train": train])
    }

    private static func generateLegacy(_ url: URL, photo: String, photoID: String, bytes: Data) throws {
        var db: OpaquePointer?
        let opened = sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { throw LibraryError("fixture open failed") }
        try execute(db, "CREATE TABLE items(kind TEXT NOT NULL, id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(kind,id))")
        try row(db, "meta", "main", ["schema": 1, "datasetVersion": "2026-09-21.1", "residentCityID": "c-fixture",
                                     "modifiedAt": "2026-01-01T00:00:00Z", "train": try fixtureTrain(photoID: photoID)])
        try row(db, "city", "c-fixture", ["id": "c-fixture", "name": "合成市", "countryID": "JPN", "isCustom": true,
                                         "province": "合成省", "latitude": 35.1, "longitude": 139.2, "aliases": "Fixture"])
        try row(db, "trip", "t-fixture", ["id": "t-fixture", "name": "原旅行", "note": "历史", "createdAt": "2020-02-29T09:10:00Z"])
        try row(db, "photo", photoID, ["id": photoID, "filename": photo, "sha256": LibraryStore.hash(bytes), "size": bytes.count])
        try row(db, "photo", orphanPhotoID, ["id": orphanPhotoID, "filename": orphanPhotoID + ".jpg",
                                             "sha256": LibraryStore.hash(bytes), "size": bytes.count])
        let dates: [JSON] = [["precision": "unknown"], ["precision": "year", "year": 1999],
                             ["precision": "month", "year": 2020, "month": 8],
                             ["precision": "day", "year": 2020, "month": 2, "day": 29]]
        for date in dates {
            guard let precision = date["precision"] as? String else { throw LibraryError("fixture date") }
            let id = precision == "day" ? "Day" : precision
            try row(db, "visit", id, ["id": id, "cityID": "c-fixture", "date": date, "tripID": "t-fixture",
                                       "note": "旧记录", "photoIDs": precision == "day" ? [photoID] : [],
                                       "createdAt": "2020-02-29T09:10:00Z", "modifiedAt": "2020-03-01T14:45:12Z"])
        }
    }

    private static func modifyLegacyInWAL(_ url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        let opened = sqlite3_open(url.path, &db)
        guard opened == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw LibraryError("fixture reopen failed")
        }
        do {
            try execute(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
            try row(db, "trip", "t-fixture", ["id": "t-fixture", "name": "变更会议名", "note": "历史", "createdAt": "2020-02-29T09:10:00Z"])
            return db
        } catch {
            sqlite3_close(db)
            throw error
        }
    }
}
