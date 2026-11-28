import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class TravelTrainStore: ObservableObject {
    @Published private(set) var journal = TrainJournal()
    @Published private(set) var cityIndex: [String: City] = [:]
    @Published private(set) var notice: String?
    @Published var autoTour: Bool {
        didSet { preferences?.set(autoTour, forKey: Self.autoTourKey) }
    }

    private static let autoTourKey = "travelTrain.autoTour"
    private let store: LibraryStore
    private let work: DispatchQueue
    private let preferences: UserDefaults?
    private let mapRoute: (String?) -> Void
    private let showAttachment: (JSON) -> Void
    private var footprintIDs: [String: String] = [:]
    private var photos: [String: JSON] = [:]
    private var operationInProgress = false
    private var pendingRefresh = false
    let geography: Geography

    init(store: LibraryStore, work: DispatchQueue, resources: URL?, isolated: Bool,
         showMap: @escaping (String?) -> Void, showAttachment: @escaping (JSON) -> Void) throws {
        self.store = store
        self.work = work
        preferences = isolated ? nil : .standard
        autoTour = preferences?.bool(forKey: Self.autoTourKey) ?? false
        mapRoute = showMap
        self.showAttachment = showAttachment
        guard let resource = Geography.bundledURL(resources: resources) else {
            throw LibraryError("旅行列车的离线地图资源缺失。")
        }
        _ = try LibraryStore.requireFile(resource, limit: 64 * 1024 * 1024)
        geography = try JSONDecoder().decode(Geography.self, from: Data(contentsOf: resource))
    }

    var allVisitedIDs: Set<String> { Set(journal.visits.map(\.cityID)).subtracting([""]) }

    func countryName(_ city: City) -> String {
        guard let country = geography.countries.first(where: { $0.id == city.countryID }) else {
            return tF("区域", "Regional")
        }
        return tF(country.name, country.english)
    }

    func showMap(cityID: String?) { mapRoute(cityID.flatMap { footprintIDs[$0] }) }

    func photoURL(_ id: String) -> URL? {
        guard let photo = photos[id] else { return nil }
        return try? store.readableAttachment(photo, verifyHash: false)
    }

    func openPhoto(_ id: String) {
        if let photo = photos[id] { showAttachment(photo) }
    }

    func syncTrain() {
        if operationInProgress { pendingRefresh = true; return }
        update(.refresh)
    }

    func finishCruise() { update(.finish(autoTour: autoTour)) }
    func cruiseTrain() { update(.depart) }
    func upgradeTrain(_ carriage: TrainCarriage) { update(.upgrade(carriage)) }
    func setTrainRoute(_ cityID: String) { update(.route(cityID)) }
    func reorderTrainCarriage(_ id: String, toX x: Double) { update(.reorder(id, x)) }

    private func update(_ action: TravelTrainAction) {
        guard !operationInProgress else { return }
        operationInProgress = true
        let libraryStore = store
        work.async { [weak self] in
            let result = Result { try TravelTrainSnapshot.load(libraryStore, action: action) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                operationInProgress = false
                switch result {
                case .success(let snapshot):
                    notice = nil
                    cityIndex = snapshot.cities
                    footprintIDs = snapshot.footprintIDs
                    photos = snapshot.photos
                    journal = snapshot.journal
                case .failure(let error):
                    notice = error.localizedDescription
                }
                if pendingRefresh {
                    pendingRefresh = false
                    syncTrain()
                }
            }
        }
    }
}
