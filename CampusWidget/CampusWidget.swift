import AppIntents
import SwiftUI
import WidgetKit

enum CampusWidgetSlot: Int, AppEnum {
    case one = 1, two, three
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "小组件方案"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .one: "方案一", .two: "方案二", .three: "方案三"
    ]
}

struct CampusWidgetOptions: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "哈小工日程"
    static let description = IntentDescription("显示哈小工的日程、考试或手动指定的倒计时。")
    @Parameter(title: "方案", default: .one)
    var slot: CampusWidgetSlot
    @Parameter(title: "单独指定事项")
    var event: String?
    @Parameter(title: "单独指定时间")
    var eventDate: Date?
}

struct CampusWidgetEntry: TimelineEntry {
    let date: Date
    let style: CampusWidgetStyle
    let events: [CampusWidgetEvent]
}

struct CampusWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> CampusWidgetEntry {
        CampusWidgetEntry(date: .now, style: .init(), events: [
            CampusWidgetEvent(id: UUID(), name: "课程报告", time: .now.addingTimeInterval(86400))
        ])
    }
    func snapshot(for configuration: CampusWidgetOptions, in context: Context) async -> CampusWidgetEntry {
        entry(configuration)
    }
    func timeline(for configuration: CampusWidgetOptions, in context: Context) async -> Timeline<CampusWidgetEntry> {
        let current = entry(configuration)
        let refresh = current.events.first.flatMap { $0.time > current.date ? $0.time : nil }
        return Timeline(entries: [current], policy: refresh.map { .after($0.addingTimeInterval(60)) } ?? .never)
    }
    private func entry(_ options: CampusWidgetOptions) -> CampusWidgetEntry {
        let date = Date()
        let style = CampusWidgetStore.style(slot: options.slot.rawValue)
        let imported = CampusWidgetStore.events(exams: style.content == 1).filter { $0.time > date }.sorted { $0.time < $1.time }
        let events: [CampusWidgetEvent]
        if let event = options.event, let time = options.eventDate, !event.isEmpty {
            events = [CampusWidgetEvent(id: UUID(), name: event, time: time)]
        } else { events = imported }
        return CampusWidgetEntry(date: date, style: style, events: events)
    }
}

@main
struct CampusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "CampusAgenda", intent: CampusWidgetOptions.self, provider: CampusWidgetProvider()) { entry in
            let colors: [Color] = [.teal, .indigo, .orange, .pink]
            let tint = colors[min(max(entry.style.color, 0), colors.count - 1)]
            VStack(alignment: .leading, spacing: 5) {
                Label(entry.style.title, systemImage: entry.style.content == 1 ? "pencil.and.list.clipboard" : "calendar")
                    .font(.caption.bold()).foregroundStyle(tint)
                if let upcoming = entry.events.first, entry.style.layout == 0 {
                    Text(upcoming.name).font(.headline).lineLimit(2)
                    Text(upcoming.time, style: .relative).font(.title3.monospacedDigit())
                    Text(upcoming.time, format: .dateTime.month().day().hour().minute()).font(.caption2)
                } else {
                    ForEach(entry.events.prefix(3)) { event in
                        HStack {
                            Text(event.name).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(event.time, format: .dateTime.month().day())
                        }.font(.caption2)
                    }
                }
                if entry.events.isEmpty { Text("暂无近期事项").font(.caption) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(tint.opacity(0.14), for: .widget)
            .widgetURL(URL(string: "hitwh-toolbox://campus/widget"))
        }
        .configurationDisplayName("哈小工日程")
        .description("显示哈小工的近期日程或考试安排。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
