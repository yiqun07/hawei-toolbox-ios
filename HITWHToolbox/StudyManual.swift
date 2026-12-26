import SwiftUI

// 题库来自用户提供的哈威工具箱 3.4.0，简答背诵手册作者窈冥。
struct StudyBank: Decodable {
    struct Block: Decodable { let n: Int; let text: String }
    struct Question: Decodable, Identifiable {
        let id: String
        let label: String
        let title: String
        let isSupplement: Bool
        let points: [Block]
        let essay: [Block]
        func matches(_ keyword: String) -> Bool {
            let text = ([label, title] + (points + essay).map(\.text)).joined()
            return keyword.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
        }
    }
    let questions: [Question]
    static func load(_ url: URL?) throws -> StudyBank {
        guard let url else { throw RainError.response }
        let bank = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard !bank.questions.isEmpty, Set(bank.questions.map(\.id)).count == bank.questions.count else { throw RainError.response }
        return bank
    }
}

struct StudyProgress: Codable {
    enum Grade: String, Codable, CaseIterable {
        case again = "没想起", partial = "不完整", good = "能复述"
    }
    struct Record: Codable {
        var grade: Grade
        var level: Int
        var due: Date
    }
    var records: [String: Record] = [:]
    var reading = ""
    var practicing = ""
    var rematch = true
    var newCount = 0

    mutating func rate(_ id: String, _ grade: Grade, now: Date) {
        let days = [1, 2, 4, 7, 15, 30]
        let level = grade == .good ? min(days.count, (records[id]?.level ?? 0) + 1) : 0
        let delay = grade == .good ? Double(days[level - 1] * 86400) : (grade == .partial ? 3600.0 : 600.0)
        if records[id] == nil { newCount += 1 }
        records[id] = Record(grade: grade, level: level, due: now.addingTimeInterval(delay))
    }
    func pending(_ list: [StudyBank.Question], now: Date) -> [StudyBank.Question] {
        let due = list.filter { (records[$0.id]?.due ?? .distantFuture) <= now }
            .sorted { (records[$0.id]?.due ?? now) < (records[$1.id]?.due ?? now) }
        return due + list.filter { records[$0.id] == nil }
    }
}

private struct StudyRound: Identifiable {
    enum Mode: String { case read = "背诵模式", practice = "练习模式", daily = "今日背练", random = "随机抽背" }
    let id = UUID()
    let mode: Mode
    let questions: [StudyBank.Question]
    var index = 0
}

struct StudyManual: View {
    @AppStorage("study.xishixiang.v1") private var data = Data()
    @State private var record = StudyProgress()
    @State private var questions: [StudyBank.Question] = []
    @State private var page = 0
    @State private var filter = 0
    @State private var search = ""
    @State private var round: StudyRound?
    @State private var confirm = false
    @State private var failure = false
    @State private var randomCount = 5
    @State private var now = Date()
    @Environment(\.scenePhase) private var scene

    private var pending: [StudyBank.Question] { record.pending(questions, now: now) }
    private var matched: [StudyBank.Question] {
        questions.filter { q in
            let grade = record.records[q.id]?.grade
            let status = grade == nil ? 1 : (grade == .good ? 3 : 2)
            return (filter == 0 || filter == status) && q.matches(search)
        }
    }
    var body: some View {
        List {
            if failure {
                ContentUnavailableView("题库读取失败", systemImage: "book.closed")
            } else if !questions.isEmpty {
                Picker("手册", selection: $page) {
                    Text("今天").tag(0)
                    Text("题库").tag(1)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if page == 0 { today } else { library }
            }
        }
        .navigationTitle("习思想背诵手册").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if questions.isEmpty {
                do {
                    questions = try StudyBank.load(Bundle.main.url(forResource: "StudyManual", withExtension: "json", subdirectory: "Web")).questions
                    record = (try? JSONDecoder().decode(StudyProgress.self, from: data)) ?? StudyProgress()
                } catch { failure = true }
            }
            now = Date()
        }
        .task(id: scene) {
            while scene == .active && !Task.isCancelled {
                now = Date()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onChange(of: record.rematch) { _, _ in persist() }
        .sheet(item: $round, onDismiss: { now = Date() }) { run in
            StudySession(round: run, bank: questions, progress: $record, save: persist)
        }
        .confirmationDialog("清除全部掌握状态和阅读进度？题库会保留。", isPresented: $confirm, titleVisibility: .visible) {
            Button("清除学习记录", role: .destructive) { record = StudyProgress(); persist() }
        }
    }
    private func persist() {
        if let encoded = try? JSONEncoder().encode(record) { data = encoded }
    }
    @ViewBuilder private var today: some View {
        let mastered = questions.filter { record.records[$0.id]?.grade == .good }.count
        let remaining = pending
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label("简答背诵手册 · 窈冥", systemImage: "book.fill").font(.subheadline.bold())
                Text("习近平新时代中国特色社会主义思想").font(.title2.bold())
                Text("\(questions.count) 题 · \(questions.reduce(0) { $0 + $1.points.count }) 个要点 · \(questions.reduce(0) { $0 + $1.essay.count }) 段论述")
                    .font(.footnote)
                ProgressView(value: Double(mastered), total: Double(questions.count)).tint(.white)
                Text("能复述 \(mastered) 题    待巩固 \(record.records.count - mastered) 题").font(.caption)
            }.padding(.vertical, 8).foregroundStyle(.white)
        }.listRowBackground(LinearGradient(colors: [Color(red: 0.57, green: 0.09, blue: 0.14), Color(red: 0.78, green: 0.22, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing))
        Section {
            Button {
                round = StudyRound(mode: .daily, questions: remaining)
            } label: {
                Label(remaining.isEmpty ? "今天的背练完成了" : "开始背练 · \(remaining.count) 题待练", systemImage: "play.fill")
                    .font(.headline)
            }.disabled(remaining.isEmpty)
            Toggle("回马枪", isOn: $record.rematch)
        } footer: { Text("先复习到期题目，再学新题。开启回马枪后，每学 3 道新题随机回练 1 道已掌握的题。") }
        Section("专项练习") {
            modeButton(.read, previous: record.reading, icon: "book")
            modeButton(.practice, previous: record.practicing, icon: "rectangle.and.pencil.and.ellipsis")
            Stepper("随机抽背 \(randomCount) 题", value: $randomCount, in: 1...max(1,questions.count))
            Button("随机抽背", systemImage: "shuffle") {
                round = StudyRound(mode: .random, questions: Array(questions.shuffled().prefix(randomCount)))
            }
            Button("查看全部题目", systemImage: "list.bullet") { page = 1 }
        }
        Section {
            Button("清除学习记录", role: .destructive) { confirm = true }
        } footer: { Text("学习记录仅保存在本机。") }
    }
    private func modeButton(_ mode: StudyRound.Mode, previous: String, icon: String) -> some View {
        let index = questions.firstIndex { $0.id == previous }
        return Button {
            round = StudyRound(mode: mode, questions: questions, index: index ?? 0)
        } label: {
            HStack {
                Label(mode.rawValue, systemImage: icon)
                Spacer()
                if let index { Text(questions[index].label).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
    @ViewBuilder private var library: some View {
        Section {
            TextField("搜索题目或答案关键词", text: $search)
            Picker("掌握状态", selection: $filter) {
                Text("全部").tag(0); Text("未练").tag(1); Text("需巩固").tag(2); Text("能复述").tag(3)
            }.pickerStyle(.segmented)
        }
        let rows = matched
        Section("找到 \(rows.count) 题") {
            if rows.isEmpty { Button("清除搜索和筛选") { search = ""; filter = 0 } }
            ForEach(rows) { q in
                Button {
                    round = StudyRound(mode: .read, questions: questions, index: questions.firstIndex { $0.id == q.id } ?? 0)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(q.title).foregroundStyle(.primary).font(.headline)
                        Text(q.label + (q.isSupplement ? " · 补充" : "") + " · " + (record.records[q.id]?.grade.rawValue ?? "未练"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct StudySession: View {
    let round: StudyRound
    let bank: [StudyBank.Question]
    @Binding var progress: StudyProgress
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [StudyBank.Question] = []
    @State private var index = 0
    @State private var stage = 0
    @State private var marks: [StudyProgress.Grade] = []
    @State private var rematchIDs = Set<String>()
    @State private var reading = false
    @State private var tip = ""
    private var free: Bool { round.mode == .read || round.mode == .practice }
    var body: some View {
        NavigationStack {
            Group {
                if queue.indices.contains(index) {
                    let q = queue[index]
                    List {
                        Section {
                            ProgressView(value: Double(index + 1), total: Double(queue.count)).tint(.red)
                            Text(q.label + (rematchIDs.contains(q.id) ? " · 回马枪" : "")).font(.caption).foregroundStyle(.secondary)
                            Text(q.title).font(.title2.bold())
                            if !tip.isEmpty { Text(tip).font(.footnote).foregroundStyle(.secondary) }
                        }
                        if stage >= 1 { blocks(q.points, title: "要点提示") }
                        if stage == 2 { blocks(q.essay, title: "论述原文") }
                        if reading {
                            Button("我记住了，开始自测") { reading = false; stage = 0 }
                        } else if stage < 2 {
                            if stage == 0 { Button("看要点提示") { stage = 1 } }
                            Button("显示全文答案") { stage = 2 }
                        } else {
                            Section("这道题记得怎么样？") {
                                ForEach(StudyProgress.Grade.allCases, id: \.self) { grade in
                                    Button(grade.rawValue) { rate(q, grade) }
                                }
                            }
                        }
                        if free {
                            HStack {
                                Button("上一题") { move(index - 1) }.disabled(index == 0)
                                Spacer()
                                Button(index + 1 == queue.count ? "查看总结" : "下一题") { move(index + 1) }
                            }.buttonStyle(.borderless)
                        } else { Button("跳过") { move(index + 1) } }
                    }.id("\(index)-\(reading)").textSelection(.enabled)
                } else {
                    List {
                        Section("本轮完成 \(marks.count) 题") {
                            ForEach(StudyProgress.Grade.allCases, id: \.self) { grade in
                                LabeledContent(grade.rawValue, value: "\(marks.filter { $0 == grade }.count)")
                            }
                        }
                        if !tip.isEmpty { Text(tip) }
                        Button("返回首页") { dismiss() }
                    }
                }
            }
            .navigationTitle(round.mode.rawValue + "  \(min(index + 1,queue.count))/\(queue.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onAppear { if queue.isEmpty { queue = round.questions; move(round.index) } }
        }
    }
    private func blocks(_ items: [StudyBank.Block], title: String) -> some View {
        Section(title) {
            ForEach(items.indices, id: \.self) { i in
                HStack(alignment: .top) {
                    Text("\(items[i].n)").font(.subheadline.bold()).foregroundStyle(.red)
                    Text(items[i].text).lineSpacing(5)
                }
            }
        }
    }
    private func move(_ next: Int) {
        index = next
        guard queue.indices.contains(next) else { return }
        let id = queue[next].id
        reading = round.mode == .read || (round.mode == .daily && progress.records[id] == nil)
        stage = reading ? 2 : 0
        if round.mode == .read { progress.reading = id }
        if round.mode == .practice { progress.practicing = id }
        save()
    }
    private func rate(_ q: StudyBank.Question, _ grade: StudyProgress.Grade) {
        let first = progress.records[q.id] == nil
        progress.rate(q.id, grade, now: Date())
        marks.append(grade)
        if let due = progress.records[q.id]?.due {
            tip = "\(q.label)已记为「\(grade.rawValue)」，\(due.formatted(.relative(presentation: .numeric)))复习"
        }
        if first && progress.rematch && round.mode == .daily && progress.newCount.isMultiple(of: 3) {
            let later = Set(queue.dropFirst(index + 1).map(\.id))
            if let extra = bank.filter({ $0.id != q.id && progress.records[$0.id]?.grade == .good && !later.contains($0.id) }).randomElement() {
                queue.insert(extra, at: index + 1)
                rematchIDs.insert(extra.id)
            }
        }
        save()
        move(index + 1)
    }
}
