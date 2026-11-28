import Foundation
import UniformTypeIdentifiers

enum TravelTrainAction {
    case refresh, depart, upgrade(TrainCarriage), route(String), reorder(String, Double), finish(autoTour: Bool)
}

struct TravelTrainSnapshot {
    var journal = TrainJournal()
    var cities: [String: City] = [:]
    var footprintIDs: [String: String] = [:]
    var photos: [String: JSON] = [:]

    static func load(_ store: LibraryStore, action: TravelTrainAction, now: Date = Date()) throws -> Self {
        let library = try store.read()
        if RhythmFootprints.needsArchivedTrain(library), library[TrainTransfer.stateKey] == nil {
            throw LibraryError("旧列车尚待核验。请退出原搞节奏后，在足迹页重新导入旧资料。")
        }
        var snapshot = try Self(library: library)
        let old = snapshot.journal.train
        var state = old
        _ = TrainEngine.settle(&state, journal: snapshot.journal)
        let arrived = TrainEngine.arrive(&state, now: now)
        TrainEngine.prepare(&state, cities: Array(snapshot.cities.values))
        switch action {
        case .refresh:
            break
        case .finish(autoTour: let autoTour):
            if arrived && autoTour, let destination = snapshot.cities[state.routeCityID] {
                _ = TrainEngine.depart(state: &state, destination: destination, now: now)
            }
        case .depart:
            if let destination = snapshot.cities[state.routeCityID] {
                _ = TrainEngine.depart(state: &state, destination: destination, now: now)
            }
        case .upgrade(let carriage):
            _ = TrainEngine.upgrade(carriage, state: &state)
        case .route(let cityID):
            if state.journey?.completed != false,
               cityID.isEmpty || (snapshot.cities[cityID] != nil && cityID != state.currentStation?.id) {
                state.routeCityID = cityID
            }
        case .reorder(let id, let x):
            if let moved = TrainCarriage(rawValue: id), (0...4).contains(TrainEngine.level(moved, in: state)),
               TrainEngine.level(moved, in: state) > 0, state.journey?.completed != false, x.isFinite {
                var order = state.carriageOrder.compactMap(TrainCarriage.init(rawValue:)).filter {
                    TrainEngine.level($0, in: state) > 0 && $0 != moved
                }
                for carriage in TrainCarriage.allCases where carriage != moved && TrainEngine.level(carriage, in: state) > 0 && !order.contains(carriage) {
                    order.append(carriage)
                }
                let position = ((x + 3.1) / 2.25).rounded()
                let slot = Int(max(0, min(Double(order.count), position)))
                order.insert(moved, at: slot)
                state.carriageOrder = order.map(\.rawValue)
            }
        }
        if state != old {
            try store.updateTrainFields(TrainTransfer.encode(state), ownedKeys: TrainTransfer.gameFields)
            snapshot.journal.train = state
        }
        return snapshot
    }

    init(library: JSON) throws {
        journal.train = try TrainTransfer.decode(library[TrainTransfer.stateKey])
        let imports = library["imports"] as? [String: JSON] ?? [:]
        let legacy = imports[RhythmFootprints.archiveKey] ?? [:]
        let legacyCities = legacy["cities"] as? [String: JSON] ?? [:]
        let legacyPhotos = legacy["photos"] as? [String: JSON] ?? [:]
        var oldPhotoByHash: [String: String] = [:]
        for id in legacyPhotos.keys.sorted() {
            if let hash = legacyPhotos[id]?["sha256"] as? String, oldPhotoByHash[hash] == nil {
                oldPhotoByHash[hash] = id
            }
        }
        let oldTrips = (legacy["trips"] as? [JSON] ?? []).compactMap { value -> TrainTrip? in
            guard let id = value["id"] as? String, let title = value["name"] as? String else { return nil }
            return TrainTrip(id: id, name: title)
        }
        let newTrips = (library["trips"] as? [JSON] ?? []).compactMap { value -> TrainTrip? in
            guard let id = value["id"] as? String, let title = value["title"] as? String else { return nil }
            return TrainTrip(id: id, name: title)
        }
        var tripIDs = Set<String>()
        journal.trips = (oldTrips + newTrips).filter { tripIDs.insert($0.id).inserted }
        let decoder = JSONDecoder()
        var seenVisits = Set<String>()
        for row in library["footprints"] as? [JSON] ?? [] {
            guard let id = row["id"] as? String else { continue }
            let metadata = row["legacy"] as? JSON ?? [:]
            let visitID = metadata["id"] as? String ?? id
            guard !visitID.isEmpty, visitID.count < 200, seenVisits.insert(visitID).inserted else { continue }
            let original = metadata["record"] as? JSON ?? [:]
            let city: City?
            if let cityID = metadata["cityId"] as? String, let oldCity = legacyCities[cityID] {
                // Built-in and imported custom city IDs are the original reward and route keys.
                if let canonical = try? decoder.decode(City.self, from: LibraryStore.jsonData(oldCity)) {
                    city = canonical
                } else {
                    city = Self.localCity(row, id: cityID, country: oldCity["countryID"] as? String)
                }
            } else {
                city = Self.localCity(row)
            }
            if let city {
                cities[city.id] = cities[city.id] ?? city
                footprintIDs[city.id] = footprintIDs[city.id] ?? id
            }
            let trips = [metadata["tripId"], row["tripId"]].compactMap { $0 as? String }.filter { tripIDs.contains($0) }
            let originalPhotos = original["photoIDs"] as? [String] ?? []
            let attachments = row["attachments"] as? [JSON] ?? []
            let photoIDs = attachments.compactMap { descriptor -> String? in
                guard let filename = descriptor["name"] as? String,
                      let hash = descriptor["sha256"] as? String, LibraryStore.isSHA(hash),
                      let type = UTType(filenameExtension: URL(fileURLWithPath: filename).pathExtension),
                      type.conforms(to: .image) else { return nil }
                let originalID = originalPhotos.first { legacyPhotos[$0]?["sha256"] as? String == hash }
                let photoID = originalID ?? oldPhotoByHash[hash] ?? "sha256:" + hash
                photos[photoID] = descriptor
                return photoID
            }
            let visited = (row["visitedAt"] as? String ?? "").prefix(10).split(separator: "-").compactMap { Int($0) }
            let year = visited.first ?? 0
            let month = visited.count > 1 ? visited[1] : 0
            let day = visited.count > 2 ? visited[2] : 0
            let createdAt = Date(timeIntervalSinceReferenceDate: original["createdAt"] as? Double ?? 0)
            journal.visits.append(TrainVisit(id: visitID, cityID: city?.id ?? "",
                date: TrainVisitDate(sortKey: year * 10000 + month * 100 + day),
                tripIDs: trips, note: row["notes"] as? String ?? "", photoIDs: photoIDs, createdAt: createdAt))
        }
    }

    private static func localCity(_ row: JSON, id: String? = nil, country: String? = nil) -> City? {
        guard let lat = row["latitude"] as? Double, let lon = row["longitude"] as? Double,
              (-90...90).contains(lat), (-180...180).contains(lon),
              let title = row["title"] as? String, !title.isEmpty else { return nil }
        let pk = Locale(identifier: "en_US_POSIX")
        let latitude = abs(lat) < 0.000005 ? 0 : lat
        let longitude = abs(lon) < 0.000005 ? 0 : lon
        let key = id ?? ("local:" + String(format: "%.5f,%.5f", locale: pk, latitude, longitude))
        return City(id: key, name: title, english: title, aliases: "", countryID: country ?? (row["countryId"] as? String ?? "UNK"),
                    provinceID: "", province: "", continent: "", longitude: lon, latitude: lat, isCustom: true)
    }
}
