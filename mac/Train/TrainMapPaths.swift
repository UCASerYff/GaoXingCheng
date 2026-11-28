import SwiftUI
import UniformTypeIdentifiers

struct MapShape {
    var region: GeoRegion
    var path: Path
}
final class AtlasPaths {
    static func project(_ lon: Double, _ lat: Double) -> CGPoint {
        let phi = lat * .pi / 180, p2 = phi * phi, p4 = p2*p2
        let x = lon * (0.8707 - 0.131979*p2 + p4*(-0.013791 + p4*(0.003971*p2 - 0.001529*p4)))
        let y = lat * (1.007226 + p2*(0.015085 + p4*(-0.044475 + 0.028874*p2 - 0.005916*p4)))
        return CGPoint(x:x,y:-y)
    }
    static func projectChina(_ lon: Double, _ lat: Double) -> CGPoint {
        let d = Double.pi / 180
        let p1 = 25*d, p2 = 47*d, l0 = 105*d, p0 = 18*d
        let n = (sin(p1)+sin(p2))/2
        let c = cos(p1)*cos(p1) + 2*n*sin(p1)
        func rho(_ phi: Double) -> Double { sqrt(max(c-2*n*sin(phi),0))/n }
        let r = rho(lat*d), r0 = rho(p0), theta = n*(lon*d-l0)
        return CGPoint(x:r*sin(theta)*100, y:-(r0-r*cos(theta))*100)
    }
    static func make(_ region: GeoRegion, projection: (Double, Double) -> CGPoint) -> MapShape {
        var path = Path()
        for ring in region.rings {
            guard let first = ring.first, first.count>=2 else { continue }
            path.move(to:projection(first[0],first[1]))
            var last = first[0]
            for point in ring.dropFirst() where point.count>=2 {
                if abs(point[0]-last)>180 { path.move(to:projection(point[0],point[1])) } else { path.addLine(to:projection(point[0],point[1])) }; last=point[0]
            }
            path.closeSubpath()
        }
        return MapShape(region:region,path:path)
    }
    static func bounds(of shapes: [MapShape]) -> CGRect {
        shapes.reduce(into: CGRect.null) { $0 = $0.union($1.path.boundingRect) }
    }
}
