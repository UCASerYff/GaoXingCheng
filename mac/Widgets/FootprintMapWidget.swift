import AppKit
import SwiftUI
import WidgetKit

struct FootprintMapEntry: TimelineEntry {
    let date: Date
    let snapshot: FootprintWidgetSnapshot?

    var image: NSImage? {
        guard let snapshot else { return nil }
        return NSImage(data: snapshot.preferredScope == "china" ? snapshot.china : snapshot.world)
    }
}

struct FootprintMapProvider: TimelineProvider {
    func placeholder(in context: Context) -> FootprintMapEntry {
        FootprintMapEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (FootprintMapEntry) -> Void) {
        completion(load())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FootprintMapEntry>) -> Void) {
        let entry = load()
        completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(15 * 60))))
    }

    private func load() -> FootprintMapEntry {
        let snapshot = FootprintWidgetSnapshot.directory.flatMap { FootprintWidgetSnapshot.load(from: $0) }
        return FootprintMapEntry(date: Date(), snapshot: snapshot)
    }
}

private enum WidgetInk {
    static let text = Color(red: 0.24, green: 0.21, blue: 0.17)
    static let muted = Color(red: 0.49, green: 0.42, blue: 0.32)
    static let panel = Color(red: 0.99, green: 0.98, blue: 0.94)
    static let ochre = Color(red: 0.68, green: 0.37, blue: 0.17)
    static let line = Color(red: 0.63, green: 0.53, blue: 0.38).opacity(0.35)
    static let canvas = Color(red: 0.92, green: 0.87, blue: 0.74)
}

private struct FootprintMapWidgetView: View {
    let entry: FootprintMapEntry

    var body: some View {
        Group {
            if let snapshot = entry.snapshot, let image = entry.image {
                HStack(spacing: 3) {
                    statistics(snapshot)
                        .padding(.leading, 10)
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(snapshot.preferredScope == "china" ? "中国足迹地图" : "世界足迹地图")
                }
            } else {
                VStack(spacing: 7) {
                    Image(systemName: "map")
                        .font(.system(size: 25, weight: .light))
                    Text("点亮地图")
                        .font(.system(size: 13, weight: .semibold))
                    Text("打开搞行程，开始记录足迹。")
                        .font(.system(size: 11))
                }
                .foregroundStyle(WidgetInk.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .containerBackground(WidgetInk.canvas, for: .widget)
        .widgetURL(entry.snapshot?.mapURL ?? FootprintWidgetSnapshot.mapURL(for: "world"))
    }

    private func statistics(_ snapshot: FootprintWidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: snapshot.home == nil ? 6 : 4) {
            HStack(spacing: 3) {
                Text("搞行程 · 足迹")
                    .fontWeight(.medium)
                Spacer(minLength: 0)
                Text(snapshot.updated, format: .dateTime.month(.defaultDigits).day())
                    .accessibilityLabel(Text("资料更新时间"))
            }
            .lineLimit(1)
            .font(.system(size: 9))
            .foregroundStyle(WidgetInk.muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(snapshot.places, format: .number)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(WidgetInk.text)
                Text("个地点").font(.system(size: 10)).foregroundStyle(WidgetInk.muted)
            }
            if let home = snapshot.home {
                Label("常驻 · \(home)", systemImage: "house.fill")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color(red: 0.17, green: 0.39, blue: 0.36))
                    .lineLimit(1)
            }
            row("国家或地区", value: String(snapshot.countries))
            row("大洲", value: String(snapshot.continents))
            row("中国地点", value: String(snapshot.chinaPlaces))
            if snapshot.chinaTotal > 0 {
                row("城市图鉴", value: "\(snapshot.chinaUnits)/\(snapshot.chinaTotal)")
                ProgressView(value: min(1, Double(snapshot.chinaUnits) / Double(snapshot.chinaTotal)))
                    .progressViewStyle(.linear)
                    .tint(WidgetInk.ochre)
                    .accessibilityLabel("中国城市图鉴")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(width: 119)
        .background(WidgetInk.panel.opacity(0.95), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(WidgetInk.line, lineWidth: 1))
    }

    private func row(_ label: String, value: String) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(WidgetInk.muted)
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).foregroundStyle(WidgetInk.text)
        }
        .font(.system(size: 9))
        .lineLimit(1)
    }
}

struct FootprintMapWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: FootprintWidgetSnapshot.kind, provider: FootprintMapProvider()) { entry in
            FootprintMapWidgetView(entry: entry)
        }
        .configurationDisplayName("点亮地图")
        .description("在桌面查看搞行程的离线足迹地图和到访进度。")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

@main
struct GaoXingChengFootprintsWidgets: WidgetBundle {
    var body: some Widget {
        FootprintMapWidget()
    }
}
