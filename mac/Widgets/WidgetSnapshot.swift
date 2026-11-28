import Foundation

/// Both maps and the statistics come from one atomic snapshot.
struct FootprintWidgetSnapshot: Codable {
    static let group = "5G96498KGJ.com.gaoseries.GaoXingCheng"
    static let kind = "com.gaoseries.GaoXingCheng.footprints.map"
    static let filename = "FootprintWidget.json"
    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    let schema: Int
    let updated: Date
    let digest: String
    let visits: Int
    let places: Int
    let countries: Int
    let continents: Int
    let chinaPlaces: Int
    let chinaUnits: Int
    let chinaTotal: Int
    let home: String?
    let preferredScope: String
    let world: Data
    let china: Data

    var mapURL: URL? { Self.mapURL(for: preferredScope) }

    static func mapURL(for scope: String) -> URL? {
        URL(string: "gaoxingcheng://footprints/map?scope=" + (scope == "china" ? "china" : "world"))
    }

    static func load(from directory: URL) -> Self? {
        let url = directory.appendingPathComponent(filename)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: url), let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.schema == 1, snapshot.preferredScope == "world" || snapshot.preferredScope == "china"
        else { return nil }
        return snapshot
    }
}
