import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
import WidgetKit

enum FootprintWidgetPublisher {
    private static let log = Logger(subsystem: "com.gaoseries.GaoXingCheng", category: "FootprintWidget")
    private static let queue = DispatchQueue(label: "com.gaoseries.GaoXingCheng.footprint-widget")
    private static var assets: (URL, FootprintWidgetAtlas, FootprintWidgetCatalog)?
    private static var published: (URL, String, Date)?

    /// Call on the host's serial library queue after a successful read or commit.
    static func publish(_ library: [String: Any], resources: URL?, isolated: Bool) {
        guard !isolated, let resources else { return }
        let input = FootprintWidgetInput(library)
        queue.async {
            guard let directory = FootprintWidgetSnapshot.directory else {
                log.error("The footprint widget App Group is unavailable.")
                return
            }
            do {
                if try write(input, resources: resources, directory: directory) {
                    DispatchQueue.main.async {
                        WidgetCenter.shared.reloadTimelines(ofKind: FootprintWidgetSnapshot.kind)
                    }
                }
            } catch {
                log.error("Unable to publish the footprint widget snapshot.")
            }
        }
    }

    static func finishPendingPublishes(_ completion: @escaping @MainActor () -> Void) {
        queue.async { DispatchQueue.main.async { completion() } }
    }

    /// Explicit output directory makes the same publisher usable with synthetic data.
    @discardableResult
    static func write(_ library: [String: Any], resources: URL, directory: URL) throws -> Bool {
        let input = FootprintWidgetInput(library)
        return try queue.sync { try write(input, resources: resources, directory: directory) }
    }

    private static func write(_ input: FootprintWidgetInput, resources: URL, directory: URL) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(input)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let digest = SHA256.hash(data: Data("widget-map-v1/\(version)/\(build)\n".utf8) + bytes)
            .map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(FootprintWidgetSnapshot.filename)
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let modified, published?.0 == file, published?.1 == digest, published?.2 == modified { return false }
        if FootprintWidgetSnapshot.load(from: directory)?.digest == digest {
            published = modified.map { (file, digest, $0) }
            return false
        }
        let atlas: FootprintWidgetAtlas, catalog: FootprintWidgetCatalog
        if let cached = assets, cached.0 == resources {
            atlas = cached.1
            catalog = cached.2
        } else {
            atlas = try FootprintWidgetAtlas(resources: resources)
            let file = resources.appendingPathComponent("FootprintWidgetPlaces.json")
            catalog = try JSONDecoder().decode(FootprintWidgetCatalog.self, from: Data(contentsOf: file))
            assets = (resources, atlas, catalog)
        }
        let places = input.mapped(using: atlas, catalog: catalog)
        let home = input.home?.mapped(using: atlas, catalog: catalog)
        let countries = Set(places.compactMap(\.country).filter { $0 != "ATA" })
        let continents = Set(countries.compactMap { catalog.continents[$0] })
        let chinaPlaces = places.filter { $0.country == "CHN" }.count
        let chinaUnits = places.filter { catalog.cities[$0.key]?.first == "CHN" }.count
        let chinaTotal = catalog.cities.values.filter { $0.first == "CHN" }.count
        let scope = (home?.country == "CHN" || (home?.country == nil && chinaPlaces > 0)) ? "china" : "world"
        let snapshot = FootprintWidgetSnapshot(schema: 1, updated: Date(), digest: digest, visits: input.visits.count,
            places: places.count, countries: countries.count, continents: continents.count, chinaPlaces: chinaPlaces,
            chinaUnits: chinaUnits, chinaTotal: chinaTotal, home: input.home?.title, preferredScope: scope,
            world: try atlas.png(places, home: home, scope: "world"), china: try atlas.png(places, home: home, scope: "china"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(snapshot).write(to: file, options: .atomic)
        let publishedAt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        published = publishedAt.map { (file, digest, $0) }
        return true
    }
}

private struct FootprintWidgetCatalog: Decodable {
    let continents: [String: String]
    let cities: [String: [String]]
}

private struct FootprintWidgetInput: Encodable {
    let visits: [FootprintWidgetPlace]
    let home: FootprintWidgetPlace?
    init(_ source: [String: Any]) {
        visits = (source["footprints"] as? [[String: Any]] ?? []).compactMap { FootprintWidgetPlace($0) }
        home = (source["footprintHome"] as? [String: Any]).flatMap { FootprintWidgetPlace($0, isHome: true) }
    }

    func mapped(using atlas: FootprintWidgetAtlas, catalog: FootprintWidgetCatalog) -> [FootprintWidgetPlace] {
        var places: [String: FootprintWidgetPlace] = [:]
        for place in visits {
            if let previous = places[place.key], previous.coordinates != nil || place.coordinates == nil { continue }
            places[place.key] = place.mapped(using: atlas, catalog: catalog)
        }
        return places.values.sorted { $0.key < $1.key }
    }
}

private struct FootprintWidgetPlace: Encodable {
    struct Coordinates: Hashable, Encodable {
        let longitude: Double
        let latitude: Double
    }

    let key: String
    let title: String
    var country: String?
    var province: String?
    let coordinates: Coordinates?

    init?(_ row: [String: Any], isHome: Bool = false) {
        let legacy = row["legacy"] as? [String: Any] ?? [:]
        guard let title = row[isHome ? "name" : "title"] as? String, !title.isEmpty else { return nil }
        self.title = title
        key = (row[isHome ? "id" : "cityId"] as? String) ?? (legacy["cityId"] as? String)
            ?? (title + "|" + (row["address"] as? String ?? "")).lowercased()
        country = (row[isHome ? "countryID" : "countryId"] as? String) ?? (legacy["countryId"] as? String)
        province = (row[isHome ? "provinceID" : "provinceId"] as? String) ?? (legacy["provinceId"] as? String)
        if let longitude = row["longitude"] as? Double, let latitude = row["latitude"] as? Double,
           (-180...180).contains(longitude), (-90...90).contains(latitude) {
            coordinates = Coordinates(longitude: longitude, latitude: latitude)
        } else {
            coordinates = nil
        }
    }

    func mapped(using atlas: FootprintWidgetAtlas, catalog: FootprintWidgetCatalog) -> Self {
        var mapped = self
        let known = catalog.cities[key] ?? []
        mapped.country = country ?? known.first ?? coordinates.flatMap { atlas.region($0, scope: "world") }
        mapped.province = province ?? known.dropFirst().first
        if mapped.province == nil, mapped.country == "CHN", let coordinates {
            mapped.province = atlas.region(coordinates, scope: "china")
        }
        return mapped
    }
}

/// Geometry and Equal Earth / Albers projections match the offline footprint atlas.
private struct FootprintWidgetAtlas {
    private struct Region: Decodable {
        let id: String
        let countryID: String
        let rings: [[[Double]]]
    }
    private struct Source: Decodable { let world, china: [Region] }
    private struct Shape {
        let id: String
        let ring: [CGPoint]
        let geographicBounds: CGRect
        let path: CGPath
    }
    private struct Bin: Hashable {
        let longitude: Int
        let latitude: Int
    }
    private struct Map {
        var bounds = CGRect.null
        var shapes: [Shape] = []
        var index: [Bin: [Int]] = [:]
    }
    private let maps: [String: Map]

    init(resources: URL) throws {
        let file = resources.appendingPathComponent("app/footprint-atlas-data.js")
        let contents = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "globalThis.GaoFootprintAtlas = "
        guard contents.hasPrefix(prefix), contents.hasSuffix(";") else { throw CocoaError(.fileReadCorruptFile) }
        let data = Data(contents.dropFirst(prefix.count).dropLast().utf8)
        let source = try JSONDecoder().decode(Source.self, from: data)
        maps = ["world": Self.compile(source.world, scope: "world"), "china": Self.compile(source.china, scope: "china")]
    }

    private static func compile(_ regions: [Region], scope: String) -> Map {
        var map = Map()
        for region in regions {
            let id = scope == "china" ? region.id : region.countryID
            for ring in region.rings {
                var parts: [[CGPoint]] = [[]]
                for coordinate in ring where coordinate.count == 2 {
                    let point = CGPoint(x: coordinate[0], y: coordinate[1])
                    if let previous = parts.last?.last, abs(point.x - previous.x) > 180 { parts.append([]) }
                    parts[parts.count - 1].append(point)
                }
                for part in parts where part.count >= 3 {
                    let geographic = CGMutablePath(), path = CGMutablePath()
                    geographic.addLines(between: part)
                    path.addLines(between: part.map { project($0.x, $0.y, scope: scope) })
                    geographic.closeSubpath()
                    path.closeSubpath()
                    let limits = geographic.boundingBoxOfPath
                    map.bounds = map.bounds.union(path.boundingBoxOfPath)
                    let index = map.shapes.count
                    map.shapes.append(Shape(id: id, ring: part, geographicBounds: limits, path: path))
                    for lon in bin(limits.minX)...bin(limits.maxX) {
                        for lat in bin(limits.minY)...bin(limits.maxY) {
                            map.index[Bin(longitude: lon, latitude: lat), default: []].append(index)
                        }
                    }
                }
            }
        }
        return map
    }

    private static func bin(_ coordinate: CGFloat) -> Int { Int(floor(coordinate / 10)) }

    func region(_ coordinates: FootprintWidgetPlace.Coordinates, scope: String) -> String? {
        guard let map = maps[scope] else { return nil }
        let x = CGFloat(coordinates.longitude), y = CGFloat(coordinates.latitude)
        let bin = Bin(longitude: Self.bin(x), latitude: Self.bin(y))
        var ids = Set<String>()
        for index in map.index[bin] ?? [] {
            let shape = map.shapes[index], bounds = shape.geographicBounds
            guard x >= bounds.minX, x <= bounds.maxX, y >= bounds.minY, y <= bounds.maxY else { continue }
            if Self.contains(shape.ring, x: x, y: y) {
                if ids.remove(shape.id) == nil { ids.insert(shape.id) }
            }
        }
        return ids.count == 1 ? ids.first : nil
    }

    private static func contains(_ ring: [CGPoint], x: CGFloat, y: CGFloat) -> Bool {
        guard var previous = ring.last else { return false }
        var inside = false
        for point in ring {
            if (previous.y > y) != (point.y > y),
               x < (point.x - previous.x) * (y - previous.y) / (point.y - previous.y) + previous.x {
                inside.toggle()
            }
            previous = point
        }
        return inside
    }

    func png(_ places: [FootprintWidgetPlace], home: FootprintWidgetPlace?, scope: String) throws -> Data {
        let width = 680, height = 440
        guard let map = maps[scope], map.bounds.width > 0, map.bounds.height > 0,
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        canvas.setFillColor(Self.color(0.92, 0.87, 0.74))
        canvas.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        canvas.translateBy(x: 0, y: CGFloat(height))
        canvas.scaleBy(x: 2, y: -2)
        let scale = min(320 / map.bounds.width, 200 / map.bounds.height)
        var transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                          tx: 170 - map.bounds.midX * scale, ty: 110 - map.bounds.midY * scale)
        let china = scope == "china"
        let lit = Set(places.compactMap { china ? $0.province : $0.country })
        for shape in map.shapes {
            guard let path = shape.path.copy(using: &transform) else { continue }
            canvas.addPath(path)
            canvas.setFillColor(lit.contains(shape.id) ? Self.color(0.72, 0.50, 0.30) : Self.color(0.85, 0.81, 0.69))
            canvas.setStrokeColor(Self.color(0.52, 0.46, 0.37, 0.55))
            canvas.setLineWidth(0.45)
            canvas.drawPath(using: .eoFillStroke)
        }
        let markers = Set(places.filter { !china || $0.country == "CHN" }.compactMap(\.coordinates))
        for place in markers { Self.mark(place, in: canvas, scope: scope, transform: transform, home: false) }
        if let home, !china || home.country == "CHN", let location = home.coordinates {
            Self.mark(location, in: canvas, scope: scope, transform: transform, home: true)
        }
        guard let image = canvas.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
        return output as Data
    }

    private static func mark(_ coordinates: FootprintWidgetPlace.Coordinates, in canvas: CGContext,
                             scope: String, transform: CGAffineTransform, home: Bool) {
        let point = project(CGFloat(coordinates.longitude), CGFloat(coordinates.latitude), scope: scope).applying(transform)
        let radius: CGFloat = home ? 4 : 2.25
        canvas.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        canvas.setFillColor(home ? color(0.17, 0.39, 0.36) : color(0.40, 0.23, 0.12))
        canvas.setStrokeColor(color(0.99, 0.98, 0.94))
        canvas.setLineWidth(0.6)
        canvas.drawPath(using: .fillStroke)
    }

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func project(_ longitude: CGFloat, _ latitude: CGFloat, scope: String) -> CGPoint {
        if scope == "china" {
            let d = CGFloat.pi / 180
            let n = (sin(25 * d) + sin(47 * d)) / 2
            let c = pow(cos(25 * d), 2) + 2 * n * sin(25 * d)
            let radians = (longitude - 105) * d
            let r = sqrt(c - 2 * n * sin(latitude * d)) / n
            return CGPoint(x: r * sin(n * radians) * 100, y: (r * cos(n * radians) - sqrt(c) / n) * 100)
        }
        let phi = latitude * .pi / 180
        let p2 = phi * phi, p4 = p2 * p2
        let x = longitude * (0.8707 - 0.131979 * p2 + p4 * (-0.013791 + p4 * (0.003971 * p2 - 0.001529 * p4)))
        let y = -latitude * (1.007226 + p2 * (0.015085 + p4 * (-0.044475 + 0.028874 * p2 - 0.005916 * p4)))
        return CGPoint(x: x, y: y)
    }
}
