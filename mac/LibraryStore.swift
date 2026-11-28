import CryptoKit
import Darwin
import Foundation

typealias JSON = [String: Any]

struct LibraryError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct LibraryInUse: LocalizedError {
    var errorDescription: String? { "搞行程资料目录正在使用。" }
}

final class LibraryStore {
    static let maxAttachmentSize = 64 * 1024 * 1024
    private static let maxLibrarySize = 256 * 1024 * 1024
    let directory: URL
    private let libraryFile: URL
    private let attachmentDirectory: URL
    private var lock: Int32 = -1

    init(directory: URL) throws {
        self.directory = directory
        libraryFile = directory.appendingPathComponent("library.json")
        attachmentDirectory = directory.appendingPathComponent("attachments", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.requireDirectory(directory)

        let lockFile = directory.appendingPathComponent(".library.lock")
        let descriptor = Darwin.open(lockFile.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw LibraryError("无法锁定搞行程资料目录。") }
        var identity = stat()
        guard fstat(descriptor, &identity) == 0, identity.st_mode & S_IFMT == S_IFREG,
              identity.st_uid == getuid() else {
            Darwin.close(descriptor)
            throw LibraryError("搞行程资料锁文件无效。")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw LibraryInUse()
        }
        do {
            if try Self.exists(libraryFile) {
                _ = try read()
            } else {
                let contents = try files.contentsOfDirectory(atPath: directory.path)
                guard contents.allSatisfy({ $0 == ".library.lock" }) else {
                    throw LibraryError("资料目录已有内容而 library.json 缺失，已停止写入。")
                }
                try persist(["schemaVersion": 1, "revision": 0, "trips": [], "footprints": [], "imports": JSON()])
            }
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        lock = descriptor
    }

    deinit { if lock >= 0 { Darwin.close(lock) } }

    func read() throws -> JSON {
        _ = try Self.requireFile(libraryFile, limit: Self.maxLibrarySize)
        guard let library = try JSONSerialization.jsonObject(with: Data(contentsOf: libraryFile)) as? JSON else {
            throw LibraryError("无法读取搞行程资料。")
        }
        try validate(library)
        return library
    }

    func write(_ proposed: JSON, expectedRevision: Int) throws -> JSON {
        let current = try read()
        guard current["revision"] as? Int == expectedRevision else {
            throw LibraryError("资料版本已经变化，请重新打开搞行程后再提交。")
        }
        guard proposed["schemaVersion"] as? Int == 1,
              let proposedRows = proposed["footprints"] as? [JSON], let trips = proposed["trips"] as? [JSON],
              let currentRows = current["footprints"] as? [JSON] else { throw LibraryError("提交资料的格式无效。") }
        try Self.requireUniqueIDs(proposedRows)
        try Self.requireUniqueIDs(trips)
        let tripItems = Dictionary(uniqueKeysWithValues: trips.compactMap { trip -> (String, Set<String>)? in
            guard let id = trip["id"] as? String else { return nil }
            return (id, Set((trip["items"] as? [JSON] ?? []).compactMap { $0["id"] as? String }))
        })
        var history: [String: JSON] = [:]
        for row in currentRows {
            guard let id = row["id"] as? String, row["legacy"] is JSON else { continue }
            history[id] = row
        }
        let updatedRows = try proposedRows.map { row -> JSON in
            guard let id = row["id"] as? String else { throw LibraryError("足迹记录缺少标识。") }
            let tripID = row["tripId"].flatMap { $0 as? String }
            guard row["tripId"] == nil || row["tripId"] is NSNull || tripID.flatMap({ tripItems[$0] }) != nil else {
                throw LibraryError("足迹关联的行程不存在。")
            }
            if let value = row["itemId"], !(value is NSNull) {
                guard let item = value as? String, let tripID, tripItems[tripID]?.contains(item) == true else {
                    throw LibraryError("足迹关联的停靠点不存在。")
                }
            }
            if let value = row["day"], !(value is NSNull) {
                guard let day = value as? String, day.isEmpty || (tripID != nil && Self.validCalendarDay(day)) else {
                    throw LibraryError("足迹关联的日期无效。")
                }
            }
            guard var old = history.removeValue(forKey: id) else {
                guard row["legacy"] == nil, !id.hasPrefix("rhythm:") else { throw LibraryError("请使用迁移入口添加历史足迹。") }
                return row
            }
            for key in ["tripId", "itemId", "day"] { old[key] = row[key] }
            guard try Self.jsonData(row) == Self.jsonData(Self.publicFootprint(old)) else {
                throw LibraryError("历史足迹只支持更新行程、日期和停靠点关联。")
            }
            return old
        }
        guard history.isEmpty else { throw LibraryError("历史足迹需要保留。") }
        var updated = current
        updated["trips"] = trips
        updated["footprints"] = updatedRows
        for key in ["inbox", "checklistTemplates"] {
            if let value = proposed[key] { updated[key] = value }
        }
        return Self.publicLibrary(try commit(updated, revision: expectedRevision))
    }

    static func publicLibrary(_ library: JSON) -> JSON {
        var result = library
        result.removeValue(forKey: "travelTrain")
        result.removeValue(forKey: "travelTrainMigration")
        let imports = library["imports"] as? [String: JSON] ?? [:]
        result["imports"] = imports.mapValues { $0.filter { ["fingerprint", "counts"].contains($0.key) } }
        result["footprints"] = (library["footprints"] as? [JSON] ?? []).map(publicFootprint)
        return result
    }

    private static func publicFootprint(_ row: JSON) -> JSON {
        guard let legacy = row["legacy"] as? JSON else { return row }
        var result = row
        result["legacy"] = legacy.filter { ["platform", "id", "cityId", "datePrecision", "dateLabel", "tripId", "tripTitle", "countryId"].contains($0.key) }
        return result
    }

    func commit(_ proposed: JSON, revision: Int) throws -> JSON {
        guard revision < Int.max, try read()["revision"] as? Int == revision else {
            throw LibraryError("资料版本已经变化，请重新打开搞行程后再提交。")
        }
        var library = proposed
        library["revision"] = revision + 1
        try validate(library)
        let trips = library["trips"] as? [JSON] ?? []
        let items = trips.flatMap { $0["items"] as? [JSON] ?? [] }
        let rows = items + (library["footprints"] as? [JSON] ?? []) + (library["inbox"] as? [JSON] ?? [])
        for attachment in rows.flatMap({ $0["attachments"] as? [JSON] ?? [] }) {
            _ = try readableAttachment(attachment, verifyHash: false)
        }
        try persist(library)
        return library
    }

    // The app's only writer also owns the train. Gameplay leaves planner revisions stable and planner writes retain native progress.
    func updateTrainFields(_ fields: JSON, ownedKeys: [String]) throws {
        var library = try read()
        var state = library["travelTrain"] as? JSON ?? [:]
        for key in ownedKeys { state[key] = fields[key] }
        library["travelTrain"] = state
        try persist(library)
    }

    func attachment(from url: URL) throws -> JSON {
        _ = try Self.requireFile(url, limit: Self.maxAttachmentSize, allowEmpty: true)
        return try storeAttachment(Data(contentsOf: url), name: url.lastPathComponent)
    }

    @discardableResult
    func storeAttachment(_ bytes: Data, name: String) throws -> JSON {
        let sha = Self.hash(bytes)
        let descriptor: JSON = ["name": name, "sha256": sha, "size": bytes.count]
        let url = try attachmentPath(descriptor)
        let files = FileManager.default
        if try !Self.exists(attachmentDirectory) {
            try files.createDirectory(at: attachmentDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try Self.requireDirectory(attachmentDirectory)
        if try Self.exists(url) {
            let size = try Self.requireFile(url, limit: Self.maxAttachmentSize, allowEmpty: true)
            guard size == bytes.count, Self.hash(try Data(contentsOf: url)) == sha else {
                throw LibraryError("现有附件内容与校验值不一致。")
            }
        } else {
            try bytes.write(to: url, options: .atomic)
        }
        return descriptor
    }

    func readableAttachment(_ attachment: JSON, verifyHash: Bool = true) throws -> URL {
        let url = try attachmentPath(attachment)
        try Self.requireDirectory(attachmentDirectory)
        let size = try Self.requireFile(url, limit: Self.maxAttachmentSize, allowEmpty: true)
        guard size == attachment["size"] as? Int else {
            throw LibraryError("离线附件已损坏或缺失。")
        }
        if verifyHash, Self.hash(try Data(contentsOf: url)) != attachment["sha256"] as? String {
            throw LibraryError("离线附件校验失败。")
        }
        return url
    }

    private func attachmentPath(_ attachment: JSON) throws -> URL {
        guard let name = attachment["name"] as? String, !name.isEmpty, name.utf8.count <= 255,
              name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
              let sha = attachment["sha256"] as? String, Self.isSHA(sha),
              let size = attachment["size"] as? Int, (0...Self.maxAttachmentSize).contains(size) else {
            throw LibraryError("附件元数据无效。")
        }
        return attachmentDirectory.appendingPathComponent(sha)
    }

    private func validate(_ library: JSON) throws {
        guard library["schemaVersion"] as? Int == 1, let revision = library["revision"] as? Int, revision >= 0,
              let trips = library["trips"] as? [JSON], let footprints = library["footprints"] as? [JSON],
              library["imports"] is JSON else { throw LibraryError("资料不完整或版本无效，已停止写入。") }
        try Self.requireUniqueIDs(trips)
        try Self.requireUniqueIDs(footprints)
        for trip in trips {
            guard let title = trip["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let items = trip["items"] as? [JSON], let checklist = trip["checklist"] as? [JSON] else {
                throw LibraryError("行程资料不完整。")
            }
            try Self.requireUniqueIDs(items)
            try Self.requireUniqueIDs(checklist)
            for item in items {
                try Self.validateText(item, ["origin", "destination", "checkIn", "checkOut", "source", "importKey"], limit: 4096)
                try validateAttachments(item)
            }
            for row in checklist { try Self.validateText(row, ["group"], limit: 240) }
        }
        if let value = library["inbox"] {
            guard let rows = value as? [JSON], rows.count <= 2_000 else { throw LibraryError("行程收件箱资料无效。") }
            try Self.requireUniqueIDs(rows)
            for row in rows {
                try Self.validateText(row, ["title", "kind", "date", "startTime", "endDate", "endTime", "zone", "endZone",
                                            "transport", "origin", "destination", "venue", "address", "confirmation", "notes",
                                            "source", "checkIn", "checkOut", "importKey", "createdAt"], limit: 20_000)
                try validateAttachments(row)
            }
        }
        if let value = library["checklistTemplates"] {
            guard let templates = value as? [JSON], templates.count <= 200 else { throw LibraryError("清单模板资料无效。") }
            try Self.requireUniqueIDs(templates)
            for template in templates {
                guard let title = template["title"] as? String, !title.isEmpty, title.utf8.count <= 1_000,
                      let rows = template["rows"] as? [JSON], rows.count <= 1_000 else {
                    throw LibraryError("清单模板内容无效。")
                }
                try Self.requireUniqueIDs(rows)
                for row in rows { try Self.validateText(row, ["text", "group"], limit: 2_000) }
            }
        }
        for footprint in footprints { try validateAttachments(footprint) }
    }

    private static func validateText(_ row: JSON, _ keys: [String], limit: Int) throws {
        guard keys.allSatisfy({ key in
            guard let value = row[key] else { return true }
            return (value as? String).map { $0.utf8.count <= limit && !$0.contains("\0") } == true
        }) else { throw LibraryError("行程文字字段无效或过长。") }
    }

    static func validCalendarDay(_ value: String) -> Bool {
        guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return false }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let requested = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: requested) else { return false }
        let observed = calendar.dateComponents([.year, .month, .day], from: date)
        return observed.year == parts[0] && observed.month == parts[1] && observed.day == parts[2]
    }

    private func validateAttachments(_ record: JSON) throws {
        guard let attachments = record["attachments"] else { return }
        guard let list = attachments as? [JSON] else { throw LibraryError("附件列表无效。") }
        for attachment in list { _ = try attachmentPath(attachment) }
    }

    private static func requireUniqueIDs(_ rows: [JSON]) throws {
        let ids = rows.compactMap { $0["id"] as? String }
        guard ids.count == rows.count, ids.allSatisfy({ !$0.isEmpty && $0.count <= 512 }), Set(ids).count == ids.count else {
            throw LibraryError("记录标识缺失、过长或重复。")
        }
    }

    private func persist(_ library: JSON) throws {
        let content = try Self.jsonData(library)
        guard content.count <= Self.maxLibrarySize else { throw LibraryError("行程资料超过当前版本可保存的大小。") }
        try content.write(to: libraryFile, options: .atomic)
    }

    static func jsonData(_ value: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(value) else { throw LibraryError("资料格式无效。") }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func isSHA(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func exists(_ url: URL) throws -> Bool {
        var details = stat()
        if lstat(url.path, &details) == 0 { return true }
        if errno == ENOENT { return false }
        throw LibraryError("无法核验资料路径。")
    }

    static func requireDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw LibraryError("资料路径不是可用的本机目录。") }
    }

    @discardableResult
    static func requireFile(_ url: URL, limit: Int, allowEmpty: Bool = false) throws -> Int {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              (allowEmpty ? 0 : 1) <= size, size <= limit else { throw LibraryError("资料文件缺失、大小无效或是符号链接。") }
        return size
    }
}
