import Foundation
import ImageIO
import SQLite3

@main
struct ModelTest {
    private static let visitIDs = ["Day", "month", "unknown", "year"]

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
        try verifyInboxAndTemplates(root.appendingPathComponent("planner", isDirectory: true))
        let corrupt = root.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corrupt, withIntermediateDirectories: false)
        try Data("no library".utf8).write(to: corrupt.appendingPathComponent("user-file"))
        try expectError("missing main library") { _ = try LibraryStore(directory: corrupt) }
        print("合成旧足迹、重开后原 ID、JPEG 附件、重试去重、原资料保留和链接契约核验通过。")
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
        let proofFile = target.appendingPathComponent("footprints-mac-handoff.json")
        let proof = try JSONSerialization.jsonObject(with: Data(contentsOf: proofFile)) as? JSON
        try check((proof?["visitIds"] as? [String])?.count == 4, "handoff visit count")
        try check((proof?["assets"] as? [JSON])?.count == 1, "handoff attachment count")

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
        let expected = (["city:c-fixture", "meta:main", "photo:" + photoID, "trip:t-fixture"] + visitIDs.map { "visit:" + $0 }).sorted()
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
        try check(RhythmFootprints.sourceURL == "gaojiezou://footprints/map", "legacy fallback URL changed")
        try check(source.database.path == source.directory.appendingPathComponent("footprints.sqlite").path, "legacy database basename changed")
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: assets.appendingPathComponent("Info.plist")), options: [], format: nil) as? JSON
        let urlTypes = plist?["CFBundleURLTypes"] as? [JSON]
        try check(urlTypes?.first?["CFBundleURLSchemes"] as? [String] == ["gaoxingcheng"], "incoming route scheme changed")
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

    private static func generateLegacy(_ url: URL, photo: String, photoID: String, bytes: Data) throws {
        var db: OpaquePointer?
        let opened = sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { throw LibraryError("fixture open failed") }
        try execute(db, "CREATE TABLE items(kind TEXT NOT NULL, id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(kind,id))")
        try row(db, "meta", "main", ["schema": 1, "datasetVersion": "2026-09-21.1", "residentCityID": "c-fixture",
                                     "modifiedAt": "2026-01-01T00:00:00Z", "train": ["lifetimeMaterials": 123, "claimedVisitIDs": ["Day"]]])
        try row(db, "city", "c-fixture", ["id": "c-fixture", "name": "合成市", "countryID": "JPN", "isCustom": true,
                                         "province": "合成省", "latitude": 35.1, "longitude": 139.2, "aliases": "Fixture"])
        try row(db, "trip", "t-fixture", ["id": "t-fixture", "name": "原旅行", "note": "历史", "createdAt": "2020-02-29T09:10:00Z"])
        try row(db, "photo", photoID, ["id": photoID, "filename": photo, "sha256": LibraryStore.hash(bytes), "size": bytes.count])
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
