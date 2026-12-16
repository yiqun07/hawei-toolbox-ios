import Foundation
import WidgetKit

struct CampusWidgetStyle: Codable, Equatable {
    var title = "哈小工日程"
    var layout = 0
    var color = 0
    var content = 0
}

struct CampusWidgetEvent: Codable, Identifiable {
    let id: UUID
    let name: String
    let time: Date
}

enum CampusWidgetStore {
    static var group: URL? {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "CampusAppGroup") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
    private static func read<T: Decodable>(_ type: T.Type, file: String) -> T? {
        guard let url = group?.appending(path: file), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    private static func write(_ data: Data, file: String) throws {
        guard let url = group?.appending(path: file) else { throw CocoaError(.fileWriteNoPermission) }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        WidgetCenter.shared.reloadTimelines(ofKind: "CampusAgenda")
    }
    static func style(slot: Int) -> CampusWidgetStyle {
        read(CampusWidgetStyle.self, file: "style-\(slot).json") ?? CampusWidgetStyle()
    }
    static func save(_ style: CampusWidgetStyle, slot: Int) throws {
        try write(JSONEncoder().encode(style), file: "style-\(slot).json")
    }
    static func events(exams: Bool) -> [CampusWidgetEvent] {
        read([CampusWidgetEvent].self, file: exams ? "exams.json" : "agenda.json") ?? []
    }
    static func updateAgenda(_ data: Data) {
        try? write(data, file: "agenda.json")
    }
    static func updateExams(_ exams: [CampusWidgetEvent]) {
        if let data = try? JSONEncoder().encode(exams) { try? write(data, file: "exams.json") }
    }
}
