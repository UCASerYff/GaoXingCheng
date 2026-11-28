import CoreGraphics
import Foundation
import ImageIO

@main
struct WidgetSmoke {
    static func main() throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 3)
        let resources = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let legacy: [String: Any] = ["title": "Wuhan fixture", "latitude": 30.59, "longitude": 114.30,
                                      "legacy": ["cityId": "cn-420100", "countryId": "CHN", "provinceId": "420000"]]
        let manual: [String: Any] = ["title": "London fixture", "latitude": 51.50, "longitude": -0.12]
        let home: [String: Any] = ["id": "gb-fixture", "name": "London fixture", "countryID": "GBR",
                                   "latitude": 51.50, "longitude": -0.12]
        let library: [String: Any] = ["footprints": [legacy, manual, legacy], "footprintHome": home]
        precondition(FootprintWidgetSnapshot.load(from: directory) == nil)
        let wrote = try FootprintWidgetPublisher.write(library, resources: resources, directory: directory)
        precondition(wrote)
        guard let first = FootprintWidgetSnapshot.load(from: directory) else { preconditionFailure("Missing widget snapshot") }
        precondition(first.visits == 3 && first.places == 2 && first.countries == 2 && first.continents == 2)
        precondition(first.chinaPlaces == 1 && first.chinaUnits == 1 && first.chinaTotal > 0)
        precondition(first.mapURL?.absoluteString == "gaoxingcheng://footprints/map?scope=world")
        for png in [first.china, first.world] {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let frame = CGImageSourceCreateImageAtIndex(source, 0, nil) else { preconditionFailure("Invalid widget PNG") }
            precondition(frame.width == 680 && frame.height == 440)
        }
        let identical = try FootprintWidgetPublisher.write(library.merging(["revision": 2]) { _, new in new },
                                                           resources: resources, directory: directory)
        precondition(!identical)
        let changed = try FootprintWidgetPublisher.write(["footprints": [legacy]], resources: resources, directory: directory)
        precondition(changed)
        let next = FootprintWidgetSnapshot.load(from: directory)
        precondition(next?.digest != first.digest && next?.visits == 1 &&
                     next?.mapURL?.absoluteString == "gaoxingcheng://footprints/map?scope=china")
        print("搞行程 WidgetKit 快照、离线地图、重复发布及两种点击路由通过。")
    }
}
