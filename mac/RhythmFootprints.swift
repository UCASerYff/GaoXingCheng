import Foundation
import SQLite3

struct RhythmFootprints {
    static let groupID = "5G96498KGJ.com.gaojiezou.rhythm"
    static let sourceBundleID = "com.gaojiezou.rhythm"
    static let archiveKey = "rhythmMac"
    static let archiveFormat = "GaoJieZou.mac.sqlite.items"
    static let handoffFilename = "footprints-mac-handoff-v2.json"

    let directory: URL
    let geography: URL?
    let group: URL?

    static func automatic(geography: URL?) throws -> RhythmFootprints {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw LibraryError("无法打开搞节奏共享容器，可手动选择资料目录。")
        }
        let integration = group.appendingPathComponent("Integration", isDirectory: true)
        let marker = integration.appendingPathComponent("authority.json")
        _ = try LibraryStore.requireFile(marker, limit: 1_048_576)
        let authority = try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as? JSON
        guard authority?["state"] as? String == "active", authority?["schemaVersion"] as? Int == 1,
              let transaction = authority?["transactionID"] as? String, !transaction.isEmpty,
              let paths = authority?["modulePaths"] as? [String: String], paths["footprints"] == "Modules/Footprints" else {
            throw LibraryError("搞节奏足迹资料尚未完成整合，原应用仍可查看。")
        }
        return RhythmFootprints(directory: integration.appendingPathComponent("Modules/Footprints", isDirectory: true),
                               geography: geography, group: group)
    }

    static func availableAutomatic(geography: URL?) throws -> RhythmFootprints? {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID),
              try LibraryStore.exists(group.appendingPathComponent("Integration/Modules/Footprints/footprints.sqlite")) else { return nil }
        return try automatic(geography: geography)
    }

    static func needsArchivedTrain(_ library: JSON) -> Bool {
        library[TrainTransfer.migrationKey] == nil && (library["imports"] as? JSON)?[archiveKey] is JSON
    }

    var database: URL { directory.appendingPathComponent("footprints.sqlite") }

    func importInto(_ store: LibraryStore) throws -> JSON {
        // Retain the old database and publish one new library revision only after the full read and file verification.
        let source = try read()
        var library = try store.read()
        var imports = library["imports"] as? JSON ?? [:]
        let previous = imports[Self.archiveKey] as? JSON
        var footprints = library["footprints"] as? [JSON] ?? []
        guard let revision = library["revision"] as? Int else { throw LibraryError("资料版本无效。") }

        let places = try source.places(geography: geography)
        var attachments: [String: JSON] = [:]
        for photo in source.photos {
            let verified = try readPhoto(photo)
            attachments[verified.id] = try store.storeAttachment(verified.bytes, name: verified.name)
        }

        let previousRawIDs = Set((previous?["visitIDs"] as? [String]) ?? [])
        let trips = try Self.index(source.trips)
        var locations: [String: Int] = [:]
        for (index, footprint) in footprints.enumerated() {
            if let id = footprint["id"] as? String { locations[id] = index }
        }
        var currentIDs = Set<String>()
        var added = 0
        var updated = 0
        for visit in source.visits {
            guard let oldID = visit["id"] as? String else { throw LibraryError("旧足迹缺少 ID。") }
            let id = "rhythm:" + oldID.lowercased()
            guard currentIDs.insert(id).inserted else { throw LibraryError("旧足迹 ID 大小写冲突。") }
            let migrated = try Self.footprint(from: visit, id: id, places: places, trips: trips, attachments: attachments)
            if let index = locations[id] {
                let before = footprints[index]
                guard let old = before["legacy"] as? JSON, old["platform"] as? String == "mac",
                      old["id"] as? String == oldID else { throw LibraryError("已保存足迹与旧记录的标识冲突。") }
                let current = try Self.merge(before, with: migrated, previous: old)
                if try LibraryStore.jsonData(current) != LibraryStore.jsonData(before) {
                    footprints[index] = current
                    updated += 1
                }
            } else if !previousRawIDs.contains(id) {
                footprints.append(migrated)
                added += 1
            }
        }

        let after = try read()
        guard after.fingerprint == source.fingerprint else {
            throw LibraryError("迁移期间搞节奏足迹发生变化，请正常退出搞节奏后重试。")
        }
        let archive: JSON = ["format": Self.archiveFormat, "fingerprint": source.fingerprint,
                             "rows": source.rows, "meta": source.meta, "trips": source.trips,
                             "cities": places, "photos": attachments,
                             "counts": ["visits": source.visits.count, "trips": source.trips.count,
                                        "places": places.count, "attachments": attachments.count],
                             "visitIDs": previousRawIDs.union(currentIDs).sorted()]
        let sameArchive = try LibraryStore.jsonData(previous ?? [:]) == LibraryStore.jsonData(archive)
        let train = try TrainTransfer.importTrain(source.meta["train"], into: &library)
        if !sameArchive || added > 0 || updated > 0 || train.changed {
            imports[Self.archiveKey] = archive
            library["imports"] = imports
            library["footprints"] = footprints
            library = try store.commit(library, revision: revision)
        }
        return ["library": library, "importResult": ["added": added, "updated": updated,
                "total": source.visits.count, "attachments": attachments.count,
                "unchanged": sameArchive && !train.changed, "trainStatus": train.status]]
    }

    private func readPhoto(_ photo: JSON) throws -> (id: String, name: String, bytes: Data) {
        guard let id = photo["id"] as? String, UUID(uuidString: id) != nil,
              let name = photo["filename"] as? String, name == id + ".jpg",
              let sha = photo["sha256"] as? String, LibraryStore.isSHA(sha),
              let bytesCount = photo["size"] as? Int else { throw LibraryError("旧足迹照片清单无效。") }
        let photoDirectory = directory.appendingPathComponent("Photos", isDirectory: true)
        try LibraryStore.requireDirectory(photoDirectory)
        let file = photoDirectory.appendingPathComponent(name)
        let size = try LibraryStore.requireFile(file, limit: 30 * 1024 * 1024)
        let bytes = try Data(contentsOf: file)
        guard size == bytesCount, bytes.count == bytesCount, LibraryStore.hash(bytes) == sha else {
            throw LibraryError("旧足迹照片校验失败。请检查原资料后重试。")
        }
        return (id, name, bytes)
    }

    func prepareHandoff(_ store: LibraryStore, confirmSourceIdle: () throws -> Void = {}) throws {
        let source = try read()
        let library = try store.read()
        var proof = try Self.verifyHandoff(library, in: store, source: source, evidence: "sqlite")
        proof["sourcePath"] = database.resolvingSymlinksInPath().standardizedFileURL.path
        for photo in source.photos { _ = try readPhoto(photo) }
        guard try read().fingerprint == source.fingerprint else {
            throw LibraryError("校验期间原足迹发生变化，请重新导入。")
        }
        try confirmSourceIdle()
        try Self.writeHandoff(proof, in: store)
    }

    static func prepareArchivedHandoff(_ store: LibraryStore, currentSource: RhythmFootprints?) throws {
        _ = try seedArchivedTrain(in: store, currentSource: currentSource)
        let library = try store.read()
        let source = try archivedSource(library)
        var proof = try verifyHandoff(library, in: store, source: source, evidence: "verified-import")
        proof["sourcePath"] = NSNull()
        if let currentSource {
            guard try currentSource.read().fingerprint == source.fingerprint else {
                throw LibraryError("原足迹资料在归档后有变动，请从原资料重导。")
            }
            for photo in source.photos { _ = try currentSource.readPhoto(photo) }
        }
        try writeHandoff(proof, in: store)
    }

    static func seedArchivedTrain(in store: LibraryStore, currentSource: RhythmFootprints?) throws -> String {
        var library = try store.read()
        let source = try archivedSource(library)
        if let currentSource {
            guard try currentSource.read().fingerprint == source.fingerprint else {
                throw LibraryError("原足迹资料在归档后有变动，请从原资料重导。")
            }
            for photo in source.photos { _ = try currentSource.readPhoto(photo) }
        }
        _ = try verifiedRecords(library, in: store, source: source)
        let train = try TrainTransfer.importTrain(source.meta["train"], into: &library)
        if train.changed {
            guard let revision = library["revision"] as? Int else { throw LibraryError("资料版本无效。") }
            _ = try store.commit(library, revision: revision)
        }
        return train.status
    }

    private static func archivedSource(_ library: JSON) throws -> Source {
        guard let imports = library["imports"] as? JSON, let archive = imports[archiveKey] as? JSON,
              archive["format"] as? String == archiveFormat, let rows = archive["rows"] as? [JSON],
              let fingerprint = archive["fingerprint"] as? String,
              LibraryStore.hash(try LibraryStore.jsonData(rows)) == fingerprint else {
            throw LibraryError("搞行程中的旧足迹归档摘要无效或资料不存在，请从原资料重新导入。")
        }
        var source = Source()
        var identities = Set<String>()
        for row in rows {
            guard let kind = row["kind"] as? String, let id = row["id"] as? String,
                  let payload = row["payload"] as? String, let bytes = Data(base64Encoded: payload),
                  identities.insert(kind + ":" + id).inserted else {
                throw LibraryError("搞行程中的旧足迹归档记录无效。")
            }
            try source.append(kind: kind, id: id, bytes: bytes)
        }
        guard !source.meta.isEmpty else { throw LibraryError("搞行程中的旧足迹归档缺少元数据。") }
        source.fingerprint = fingerprint
        return source
    }

    private static func writeHandoff(_ proof: JSON, in store: LibraryStore) throws {
        try LibraryStore.jsonData(proof).write(to: store.directory.appendingPathComponent(handoffFilename), options: .atomic)
    }

    private static func verifyHandoff(_ library: JSON, in store: LibraryStore, source: Source, evidence: String) throws -> JSON {
        let observed = try verifiedRecords(library, in: store, source: source)
        let train = try TrainTransfer.proof(source.meta["train"], in: library)
        return ["schemaVersion": 2, "platform": "mac", "sourceEvidence": evidence,
                "source": archiveFormat, "sourceFormat": archiveFormat, "fingerprint": source.fingerprint,
                "footprintFingerprint": try handoffFingerprint(source.rows), "visitIds": observed.ids,
                "assets": observed.assets, "train": train]
    }

    private static func verifiedRecords(_ library: JSON, in store: LibraryStore, source: Source) throws -> (ids: [String], assets: [JSON]) {
        let imports = library["imports"] as? JSON
        let archive = imports?[Self.archiveKey] as? JSON
        guard archive?["format"] as? String == Self.archiveFormat,
              archive?["fingerprint"] as? String == source.fingerprint,
              let rows = archive?["rows"] as? [JSON], LibraryStore.hash(try LibraryStore.jsonData(rows)) == source.fingerprint,
              let photos = archive?["photos"] as? [String: JSON], photos.count == source.photos.count,
              let records = library["footprints"] as? [JSON] else {
            throw LibraryError("搞行程尚未保存当前全部旧足迹，请重新导入并查阅后再交接。")
        }
        let visits = try Self.index(records)
        let ids = try source.visits.map { row -> String in
            guard let originalID = row["id"] as? String else { throw LibraryError("原足迹缺少标识。") }
            let id = "rhythm:" + originalID.lowercased()
            guard let legacy = visits[id]?["legacy"] as? JSON, legacy["platform"] as? String == "mac",
                  legacy["id"] as? String == originalID else {
                throw LibraryError("搞行程缺少至少一条原足迹记录，暂不能交接。")
            }
            return id
        }.sorted()
        let assets = try source.photos.map { photo -> JSON in
            guard let originalID = photo["id"] as? String, let asset = photos[originalID],
                  asset["name"] as? String == photo["filename"] as? String,
                  asset["sha256"] as? String == photo["sha256"] as? String,
                  asset["size"] as? Int == photo["size"] as? Int else {
                throw LibraryError("搞行程中的原足迹附件清单不完整，暂不能交接。")
            }
            _ = try store.readableAttachment(asset)
            return asset
        }
        return (ids, assets)
    }

    private static func handoffFingerprint(_ rows: [JSON]) throws -> String {
        let projected = try rows.map { row -> JSON in
            guard row["kind"] as? String == "meta", let payload = row["payload"] as? String,
                  let data = Data(base64Encoded: payload), var meta = try JSONSerialization.jsonObject(with: data) as? JSON else { return row }
            // This legacy checksum covers footprints. The receipt also verifies the train separately.
            meta.removeValue(forKey: "train")
            meta.removeValue(forKey: "modifiedAt")
            var value = row
            value["payload"] = try LibraryStore.jsonData(meta).base64EncodedString()
            return value
        }
        return LibraryStore.hash(try LibraryStore.jsonData(projected))
    }

    private func read() throws -> Source {
        try LibraryStore.requireDirectory(directory)
        if let group {
            let integration = group.appendingPathComponent("Integration", isDirectory: true)
            for marker in [group.appendingPathComponent(".rhythm-integration-maintenance.json"),
                           integration.appendingPathComponent("health-restore-in-progress.json"),
                           integration.appendingPathComponent("footprints-restore-in-progress.json")] where try LibraryStore.exists(marker) {
                throw LibraryError("搞节奏仍有资料维护任务。请先在搞节奏完成，再重新导入。")
            }
            let active = try Self.automatic(geography: geography)
            guard active.directory.path == directory.path else { throw LibraryError("搞节奏足迹资料路径已经变化。") }
        }
        _ = try LibraryStore.requireFile(database, limit: 512 * 1024 * 1024)
        let wal = URL(fileURLWithPath: database.path + "-wal")
        let shm = URL(fileURLWithPath: database.path + "-shm")
        if try LibraryStore.exists(wal) {
            _ = try LibraryStore.requireFile(wal, limit: 512 * 1024 * 1024, allowEmpty: true)
            _ = try LibraryStore.requireFile(shm, limit: 64 * 1024 * 1024)
        } else if try LibraryStore.exists(shm) {
            _ = try LibraryStore.requireFile(shm, limit: 64 * 1024 * 1024)
        }

        var db: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { throw LibraryError("无法只读打开原足迹 SQLite。") }
        sqlite3_busy_timeout(db, 1500)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; BEGIN", nil, nil, nil) == SQLITE_OK else {
            throw LibraryError("无法获取原足迹资料的只读事务。")
        }
        var check: OpaquePointer?
        let integrity = sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &check, nil)
        defer { sqlite3_finalize(check) }
        guard integrity == SQLITE_OK, sqlite3_step(check) == SQLITE_ROW,
              let status = sqlite3_column_text(check, 0), String(cString: status) == "ok",
              sqlite3_step(check) == SQLITE_DONE else { throw LibraryError("原足迹数据库完整性校验失败。") }

        var query: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "SELECT kind, id, payload FROM items ORDER BY kind, id", -1, &query, nil)
        defer { sqlite3_finalize(query) }
        guard prepared == SQLITE_OK else { throw LibraryError("原足迹数据库缺少兼容的 items 表。") }
        var source = Source()
        var total = 0
        var rowStatus = sqlite3_step(query)
        while rowStatus == SQLITE_ROW {
            guard let kindText = sqlite3_column_text(query, 0), let idText = sqlite3_column_text(query, 1),
                  let payload = sqlite3_column_blob(query, 2) else { throw LibraryError("原足迹资料含不完整记录。") }
            let count = Int(sqlite3_column_bytes(query, 2))
            total += count
            guard count > 0, total <= 96 * 1024 * 1024 else { throw LibraryError("原足迹资料超出可导入范围。") }
            let kind = String(cString: kindText)
            let id = String(cString: idText)
            let bytes = Data(bytes: payload, count: count)
            try source.append(kind: kind, id: id, bytes: bytes)
            rowStatus = sqlite3_step(query)
        }
        guard rowStatus == SQLITE_DONE, !source.meta.isEmpty else {
            throw LibraryError("原足迹读取未完成或数据库元数据缺失。")
        }
        source.fingerprint = LibraryStore.hash(try LibraryStore.jsonData(source.rows))
        return source
    }

    private static func index(_ records: [JSON]) throws -> [String: JSON] {
        var result: [String: JSON] = [:]
        for record in records {
            guard let id = record["id"] as? String, result.updateValue(record, forKey: id) == nil else {
                throw LibraryError("原足迹资料包含缺失或重复的引用 ID。")
            }
        }
        return result
    }

    private static func footprint(from visit: JSON, id: String, places: [String: JSON], trips: [String: JSON], attachments: [String: JSON]) throws -> JSON {
        guard let oldID = visit["id"] as? String, let cityID = visit["cityID"] as? String, let city = places[cityID],
              let title = city["name"] as? String, !title.isEmpty,
              let latitude = city["latitude"] as? Double, (-90...90).contains(latitude),
              let longitude = city["longitude"] as? Double, (-180...180).contains(longitude),
              let notes = visit["note"] as? String, let date = visit["date"] as? JSON,
              let photoIDs = visit["photoIDs"] as? [String], Set(photoIDs).count == photoIDs.count else {
            throw LibraryError("原足迹引用的地点、照片或日期信息无效。")
        }
        var legacyTrip: JSON = [:]
        if let tripID = visit["tripID"] as? String {
            guard let previous = trips[tripID], previous["name"] is String else { throw LibraryError("原足迹引用的旅行不存在。") }
            legacyTrip = previous
        }
        let photos = try photoIDs.map { id in
            guard let photo = attachments[id] else { throw LibraryError("原足迹引用的照片缺失。") }
            return photo
        }
        let (precision, visitedAt) = try dateLabel(date)
        let address = [city["province"] as? String, city["countryName"] as? String ?? city["countryID"] as? String]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let sourceFields: JSON = ["title": title, "address": address, "latitude": latitude, "longitude": longitude,
                                  "visitedAt": visitedAt, "notes": notes, "attachments": photos]
        let legacy: JSON = ["platform": "mac", "id": oldID, "cityId": cityID, "datePrecision": precision,
                            "tripId": legacyTrip["id"] ?? NSNull(), "tripTitle": legacyTrip["name"] ?? NSNull(),
                            "countryId": city["countryID"] ?? NSNull(), "record": visit, "sourceFields": sourceFields]
        var result = sourceFields
        result["id"] = id
        result["tripId"] = NSNull()
        result["legacy"] = legacy
        return result
    }

    private static func merge(_ local: JSON, with new: JSON, previous: JSON) throws -> JSON {
        var result = local
        let oldFields = previous["sourceFields"] as? JSON ?? [:]
        for key in ["title", "address", "latitude", "longitude", "visitedAt", "notes", "attachments"] {
            let localField = local[key] ?? NSNull()
            let original = oldFields[key] ?? NSNull()
            if try LibraryStore.jsonData([localField]) == LibraryStore.jsonData([original]) { result[key] = new[key] }
        }
        result["legacy"] = new["legacy"]
        return result
    }

    private static func dateLabel(_ date: JSON) throws -> (String, Any) {
        let precision = date["precision"] as? String ?? ""
        if precision == "unknown", date["year"] == nil, date["month"] == nil, date["day"] == nil { return (precision, NSNull()) }
        guard let year = date["year"] as? Int, (1...9999).contains(year) else { throw LibraryError("原足迹的年份无效。") }
        if precision == "year", date["month"] == nil, date["day"] == nil { return (precision, String(format: "%04d", year)) }
        guard let month = date["month"] as? Int, (1...12).contains(month) else { throw LibraryError("原足迹的月份无效。") }
        if precision == "month", date["day"] == nil { return (precision, String(format: "%04d-%02d", year, month)) }
        guard precision == "day", let day = date["day"] as? Int, (1...31).contains(day) else {
            throw LibraryError("原足迹的日精度无效。")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let resolved = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            throw LibraryError("原足迹的具体日期无效。")
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: resolved)
        guard parts.year == year, parts.month == month, parts.day == day else {
            throw LibraryError("原足迹的具体日期无效。")
        }
        return (precision, String(format: "%04d-%02d-%02d", year, month, day))
    }

    private struct Source {
        var visits: [JSON] = []
        var trips: [JSON] = []
        var cities: [JSON] = []
        var photos: [JSON] = []
        var meta: JSON = [:]
        var rows: [JSON] = []
        var fingerprint = ""

        mutating func append(kind: String, id: String, bytes: Data) throws {
            guard !id.isEmpty, id.count < 200, let json = try JSONSerialization.jsonObject(with: bytes) as? JSON,
                  kind == "meta" || json["id"] as? String == id else { throw LibraryError("原足迹记录的标识或格式无效。") }
            switch kind {
            case "visit": visits.append(json)
            case "trip": trips.append(json)
            case "city": cities.append(json)
            case "photo": photos.append(json)
            case "meta":
                guard id == "main", meta.isEmpty, json["schema"] as? Int == 1 else {
                    throw LibraryError("原足迹数据库元数据无效或版本不兼容。")
                }
                meta = json
            default: throw LibraryError("原足迹数据库包含当前版本无法识别的记录。")
            }
            rows.append(["kind": kind, "id": id, "payload": bytes.base64EncodedString()])
        }

        func places(geography: URL?) throws -> [String: JSON] {
            var index = try RhythmFootprints.index(cities)
            var required = Set(visits.compactMap { $0["cityID"] as? String })
            if let resident = meta["residentCityID"] as? String { required.insert(resident) }
            let missing = required.subtracting(index.keys)
            if !missing.isEmpty {
                guard let geography else { throw LibraryError("搞行程缺少离线地理资料。") }
                _ = try LibraryStore.requireFile(geography, limit: 64 * 1024 * 1024)
                guard let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: geography)) as? JSON,
                      let cities = catalog["cities"] as? [JSON], let countries = catalog["countries"] as? [JSON] else {
                    throw LibraryError("原足迹的离线地点资源无法读取。")
                }
                let countryIndex = try RhythmFootprints.index(countries)
                for var city in cities {
                    guard let id = city["id"] as? String, missing.contains(id) else { continue }
                    if let countryID = city["countryID"] as? String { city["countryName"] = countryIndex[countryID]?["name"] }
                    index[id] = city
                }
            }
            guard required.isSubset(of: index.keys) else { throw LibraryError("原足迹的部分地点无法解析，请核对资料目录及地点记录。") }
            return index
        }
    }
}
