import Foundation

struct City: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var english: String
    var aliases: String
    var countryID: String
    var provinceID: String
    var province: String
    var continent: String
    var longitude: Double
    var latitude: Double
    var isCustom: Bool
}

struct GeoRegion: Codable, Identifiable {
    let id: String
    let name: String
    let countryID: String
    let rings: [[[Double]]]
}

struct TrainCountry: Codable {
    let id: String
    let name: String
    let english: String
}

struct Geography: Codable {
    var countries: [TrainCountry] = []
    var world: [GeoRegion] = []
    var china: [GeoRegion] = []

    static func bundledURL(resources: URL?) -> URL? {
        resources?.appendingPathComponent("Geography.json")
    }
}

struct TrainVisitDate {
    let sortKey: Int
}

struct TrainVisit: Identifiable {
    let id: String
    let cityID: String
    let date: TrainVisitDate
    let tripIDs: [String]
    let note: String
    let photoIDs: [String]
    let createdAt: Date
}

struct TrainTrip: Identifiable {
    let id: String
    let name: String
}

struct TrainJournal {
    var train = TrainState()
    var visits: [TrainVisit] = []
    var trips: [TrainTrip] = []
}

func tF(_ zh: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == false ? en : zh
}

enum TrainTransfer {
    static let route = "gaoxingcheng://footprints/train"
    static let stateKey = "travelTrain"
    static let migrationKey = "travelTrainMigration"
    static let sourceFingerprint = "sourceTrainFingerprint"
    static let baselineFingerprint = "receiverTrainBaselineFingerprint"
    static let stateLabel = "receiverTrainState"
    static let gameFields = ["materials", "lifetimeMaterials", "carriageLevels", "claimedVisitIDs", "claimedCityIDs",
                             "claimedPhotoIDs", "claimedTripIDs", "claimedNoteIDs", "lastCruiseAt", "cruiseCount",
                             "carriageOrder", "routeCityID", "currentStation", "journey"]

    static func hash(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return LibraryStore.hash(data)
    }

    static func decode(_ value: Any?) throws -> TrainState {
        guard let value else { return TrainState() }
        guard let object = value as? JSON else { throw LibraryError("旅行列车存档格式无效。") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            if let seconds = try? value.decode(Double.self), seconds.isFinite {
                return Date(timeIntervalSinceReferenceDate: seconds)
            }
            if let timestamp = try? value.decode(String.self) {
                // The old Mac SQLite writer used .iso8601; existing receiver state uses Cocoa seconds.
                if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp) {
                    return date
                }
                if let date = try? Date.ISO8601FormatStyle().parse(timestamp) { return date }
            }
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid travel train timestamp")
        }
        let train = try decoder.decode(TrainState.self, from: LibraryStore.jsonData(object))
        try TrainEngine.validate(train)
        return train
    }

    static func encode(_ state: TrainState) throws -> JSON {
        try TrainEngine.validate(state)
        guard let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? JSON else {
            throw LibraryError("无法保存旅行列车进度。")
        }
        return result
    }

    // The first nonempty save can replace a fresh receiver. Later changes can replace that baseline only until the receiver has progressed.
    static func importTrain(_ value: Any?, into library: inout JSON) throws -> (changed: Bool, status: String) {
        let raw = value ?? NSNull()
        let source = try decode(value)
        let fingerprint = try hash(raw)
        let previous = library[migrationKey] as? JSON
        if previous?[sourceFingerprint] as? String == fingerprint,
           let state = previous?[stateLabel] as? String, state == "imported" || state == "empty" {
            return (false, state)
        }

        let current = try decode(library[stateKey])
        let currentFingerprint = try hash(encode(current))
        let emptyFingerprint = try hash(encode(TrainState()))
        let priorBaseline = previous?[baselineFingerprint] as? String ?? emptyFingerprint
        if value == nil {
            if previous?[stateLabel] as? String == "imported", currentFingerprint != priorBaseline {
                return (false, "conflict")
            }
            library[migrationKey] = [sourceFingerprint: fingerprint, baselineFingerprint: priorBaseline, stateLabel: "empty"]
            return (true, "empty")
        }
        if previous == nil, source == TrainState(), currentFingerprint != emptyFingerprint {
            library[migrationKey] = [sourceFingerprint: fingerprint, baselineFingerprint: emptyFingerprint, stateLabel: "imported"]
            return (true, "imported")
        }
        guard currentFingerprint == priorBaseline else { return (false, "conflict") }
        // Preserve the entire legacy object, including fields added by newer source builds. Gameplay updates known keys only.
        let baseline = try hash(encode(source))
        library[stateKey] = raw
        library[migrationKey] = [sourceFingerprint: fingerprint, baselineFingerprint: baseline, stateLabel: "imported"]
        return (true, "imported")
    }

    static func proof(_ value: Any?, in library: JSON) throws -> JSON {
        let originalState = try decode(value)
        let expectedState = value == nil ? "empty" : "imported"
        let fingerprint = try hash(value ?? NSNull())
        let originalBaseline = try hash(encode(originalState))
        guard let proof = library[migrationKey] as? JSON, proof[sourceFingerprint] as? String == fingerprint,
              proof[stateLabel] as? String == expectedState, let baseline = proof[baselineFingerprint] as? String,
              LibraryStore.isSHA(baseline),
              expectedState != "imported" || (library[stateKey] is JSON && baseline == originalBaseline) else {
            throw LibraryError("原旅行列车尚未完整迁入。若两端都已有新进度，当前不生成交接回执。")
        }
        let current = try decode(library[stateKey])
        let currentSHA = try hash(encode(current))
        let outcome = value == nil ? "no-source-train" : (currentSHA == baseline ? "seeded" : "retained")
        return ["sourceSHA256": value == nil ? (NSNull() as Any) : fingerprint,
                "archiveVerified": true, "available": true, "outcome": outcome, "receiverBaselineSHA256": baseline]
    }
}
