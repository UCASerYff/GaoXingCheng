import SwiftUI
import AppKit
import ImageIO

enum Theme {
    static let teal = Color(red: 0.30, green: 0.43, blue: 0.35)
}

private extension View {
    func card(_ padding: CGFloat = 20) -> some View {
        self.padding(padding).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).stroke(Color.primary.opacity(0.065)))
            .shadow(color:Color.black.opacity(0.035),radius:10,y:4)
    }
}
// Panel keeps its call-site shape but renders as the series card.
struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { content.card() }
}
struct Heading: View {
    var title: String; var subtitle: String = ""
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.system(size:25,weight:.semibold))
            if !subtitle.isEmpty { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
    }
}
struct Tile: View {
    var symbol: String; var color: Color = Theme.teal
    var body: some View {
        Image(systemName:symbol).font(.system(size:18,weight:.semibold)).foregroundStyle(color)
            .frame(width:42,height:42).background(color.opacity(0.1),in:RoundedRectangle(cornerRadius:11))
    }
}
struct PhotoTile: View {
    let url: URL?
    var size: CGFloat = 76
    var body: some View {
        Group { if let url, let image = thumbnail(url) { Image(nsImage:image).resizable().scaledToFill() } else { Image(systemName:"photo").foregroundStyle(.secondary).frame(maxWidth:.infinity,maxHeight:.infinity).background(Color.primary.opacity(0.06)) } }
            .frame(width:size,height:size).clipped().clipShape(RoundedRectangle(cornerRadius:8))
    }
    private static let cache = NSCache<NSString, NSImage>()
    private func thumbnail(_ url: URL) -> NSImage? {
        let key = url.path as NSString
        if let hit = Self.cache.object(forKey: key) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil), let cg = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:240,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary) else { return nil }
        let image = NSImage(cgImage:cg,size:.zero)
        Self.cache.setObject(image, forKey: key)
        return image
    }
}
