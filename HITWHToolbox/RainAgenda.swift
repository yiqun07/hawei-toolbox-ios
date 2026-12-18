import SwiftUI
import UserNotifications

extension RainTask {
    static func agenda(_ entries: [RainTask], now: Date = .now) -> [RainTask] {
        var seen = Set<String>()
        return entries.filter { task in
            guard task.kind != .lesson else { return false }
            if task.kind == .exam && !task.directExam && entries.contains(where: {
                $0.directExam && $0.classroomID == task.classroomID && $0.title == task.title &&
                ($0.deadline == task.deadline || task.deadline == nil)
            }) { return false }
            return seen.insert(task.id).inserted
        }.sorted { left, right in
            if left.pending(at: now) != right.pending(at: now) { return left.pending(at: now) }
            let a = left.deadline ?? .distantFuture
            let b = right.deadline ?? .distantFuture
            return a == b ? left.id < right.id : a < b
        }
    }

    func checked(using api: RainAPI) async throws -> RainTask {
        var checked = self
        if kind == .exam {
            let exam = try await api.examIdentifier(self)
            let cover = try await api.examCover(self, id: exam)
            guard !cover.isEmpty else { throw RainError.response }
            checked.completed = (Int(cover.object("result").text("status")) ?? 0) >= 3
            checked.deadline = cover.timestamp("deadline") ?? deadline
            return checked
        }
        let detail = try await api.leafInfo(self)
        let info = detail.object("content_info")
        guard let business = [info.text("leaf_type_id"), info.text("courseware_id")].first(where: {
            (Int64($0) ?? 0) > 0
        }) else { throw RainError.response }
        // Only inspect read-only status endpoints. No opening or submitting papers.
        let result: RainJSON
        if kind == .assignment {
            let sku = Int64(detail.text("sku_id")) == nil ? classroomID : detail.text("sku_id")
            result = try await api.request("/mooc-api/v1/lms/exercise/get_exercise_list/\(business)/\(sku)/")
        } else {
            result = try await api.request("/v2/api/web/quiz/quiz_info", query: [
                .init(name: "classroom_id", value: classroomID), .init(name: "quiz_id", value: business)
            ])
        }
        guard !result.object("data").isEmpty else { throw RainError.response }
        checked.completed = Self.submitted(result.object("data"))
        return checked
    }
}

@MainActor
final class RainAgendaStore: ObservableObject {
    @Published var tasks: [RainTask] = []
    @Published var progress: String?
    @Published var notice: String?
    @Published var missing = 0
    @Published var loaded = false
    @Published var pendingOnly = false
    private var generation = UUID()

    func reset() {
        generation = UUID()
        tasks = []
        loaded = false
        pendingOnly = false
        missing = 0
        progress = nil
        notice = nil
    }

    func load(api: RainAPI, courses: [RainCourse]) async {
        let id = UUID()
        generation = id
        progress = "正在同步考试"
        defer { if generation == id { progress = nil } }
        var failures = 0
        var entries: [RainTask] = []
        do { entries = try await api.upcoming() }
        catch { failures += 1 }

        // Match the Android client’s five-course batches and keep partial results on network errors.
        for offset in stride(from: 0, to: courses.count, by: 5) {
            guard !Task.isCancelled, generation == id else { return }
            let end = min(offset + 5, courses.count)
            progress = "正在同步课程 \(end) / \(courses.count)"
            await withTaskGroup(of: [RainTask]?.self) { group in
                for course in courses[offset..<end] {
                    group.addTask { try? await api.chapters(course).flatMap(\.tasks) }
                }
                for await rows in group {
                    if let rows { entries.append(contentsOf: rows) }
                    else { failures += 1 }
                }
            }
        }
        let candidates = RainTask.agenda(entries)
        guard !Task.isCancelled, generation == id else { return }
        tasks = candidates
        loaded = true
        let active = candidates.filter { $0.pending(at: .now) }
        for offset in stride(from: 0, to: active.count, by: 5) {
            guard !Task.isCancelled, generation == id else { return }
            let end = min(offset + 5, active.count)
            progress = "正在核对提交状态 \(end) / \(active.count)"
            var updates: [String: RainTask] = [:]
            await withTaskGroup(of: RainTask?.self) { group in
                for task in active[offset..<end] {
                    group.addTask { try? await task.checked(using: api) }
                }
                for await result in group {
                    if let result { updates[result.id] = result }
                    else { failures += 1 }
                }
            }
            guard !Task.isCancelled, generation == id else { return }
            tasks = RainTask.agenda(tasks.map { $0.completed ? $0 : updates[$0.id] ?? $0 })
        }
        guard !Task.isCancelled, generation == id else { return }
        missing = failures
        loaded = true
        if let account = await api.draftNamespace(), generation == id {
            RainHomeSnapshot.save(tasks, account:account)
        }
        progress = nil
        if let account = await api.reminderAccount(), generation == id {
            do {
                let result = try await RainReminders.update(tasks, account: account, complete: failures == 0 && !courses.isEmpty)
                if generation == id { notice = result }
            } catch { if generation == id { notice = error.toolboxMessage } }
        }
    }
}

struct RainAgenda: View {
    let api: RainAPI
    let courses: [RainCourse]
    @ObservedObject var store: RainAgendaStore
    var body: some View {
        List {
            if let progress = store.progress { ProgressView(progress) }
            if store.missing > 0 {
                Section {
                    Text("有 \(store.missing) 处数据未能核实，部分待办或交卷状态可能尚未更新。")
                    Button("重新同步") { Task { await store.load(api: api, courses: courses) } }
                }
            }
            if let notice = store.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            if store.loaded {
                ForEach([RainTask.Kind.exam, .assignment, .quiz], id: \.self) { kind in
                    let rows = store.tasks.filter { $0.kind == kind && (!store.pendingOnly || $0.pending(at: .now)) }
                    Section {
                        if rows.isEmpty {
                            Text("暂无\(kind.rawValue)").foregroundStyle(.secondary)
                        }
                        ForEach(rows) { task in RainTaskLink(api: api, task: task) }
                    } header: {
                        HStack {
                            Text(kind.rawValue).font(.headline).foregroundStyle(.primary)
                            Spacer()
                            Text("\(rows.count) 项")
                        }
                    }
                }
            }
        }
        .task { if !store.loaded { await store.load(api: api, courses: courses) } }
        .refreshable { await store.load(api: api, courses: courses) }
        .onReceive(NotificationCenter.default.publisher(for: .rainPaperSubmitted)) { note in
            if let id = note.object as? String, let index = store.tasks.firstIndex(where: { $0.id == id }) {
                store.tasks[index].completed = true
                store.tasks = RainTask.agenda(store.tasks)
            }
        }
    }
}

extension Notification.Name {
    static let rainPaperSubmitted = Notification.Name("rain.paper.submitted")
}

struct RainTaskLink: View {
    let api: RainAPI
    let task: RainTask
    @State private var reminder = false
    var body: some View {
        HStack {
            NavigationLink {
                RainAnswerPage(api: api, task: task)
            } label: { RainTaskRow(task: task) }
            if task.isUpcoming && !task.completed {
                Button("截止提醒", systemImage: "bell") { reminder = true }
                    .buttonStyle(.borderless).labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 44)
            }
        }
        .sheet(isPresented: $reminder) {
            RainReminderSettings(api: api, tasks: [task], single: task) { _ in }
        }
    }
}

struct RainTaskRow: View {
    let task: RainTask
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(task.title).font(.headline)
            Text(task.course).font(.subheadline).foregroundStyle(.secondary)
            if let start = task.starts, start > .now {
                Text("开始 \(start.formatted(date: .abbreviated, time: .shortened))").font(.footnote)
            }
            if let deadline = task.deadline {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let expired = deadline <= context.date
                    let status = task.completed ? task.completedLabel : expired ? "已截止" : "还剩 " + RainReminders.label(max(1, Int(ceil(deadline.timeIntervalSince(context.date) / 60))))
                    Text(status + " · " + deadline.formatted(date: .abbreviated, time: .shortened) + " 截止")
                        .font(.footnote).foregroundStyle(expired && !task.completed ? Color.red : .secondary)
                }
            } else if task.kind != .lesson {
                Text(task.completed ? task.completedLabel : "不限时").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5)
    }
}

struct RainReminderPlan: Codable {
    var options = [1440, 360, 60, 30]
    var enabled: Set<Int> = [1440, 60]
    var modes: [Int: String] = [:]
    var quiet = true

    static func read(_ account: String) -> Self {
        let prefs = UserDefaults.standard
        if let data = prefs.data(forKey: "rain.plan." + account),
           let plan = try? JSONDecoder().decode(Self.self, from: data) { return plan }
        var plan = Self()
        plan.quiet = prefs.object(forKey: "rain.quiet." + account) as? Bool ?? true
        for m in plan.options { plan.modes[m] = prefs.string(forKey: "rain.mode.\(account).\(m)") ?? "sound" }
        return plan
    }

    func save(_ account: String) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "rain.plan." + account)
    }

    func fireDate(deadline: Date, minutes: Int, calendar: Calendar = .current) -> Date {
        let date = deadline.addingTimeInterval(-Double(minutes) * 60)
        guard quiet else { return date }
        let time = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        guard time >= 1410 || time < 450 else { return date }
        return calendar.nextDate(after: date, matching: DateComponents(hour: 7, minute: 30), matchingPolicy: .nextTime) ?? date
    }
}

@MainActor
enum RainReminders {
    private static let prefix = "rain.deadline."
    private static let center = UNUserNotificationCenter.current()
    private static var generation = UUID()
    private static func overrides(_ account: String) -> [String: [Int]] {
        UserDefaults.standard.dictionary(forKey: "rain.leads." + account) as? [String: [Int]] ?? [:]
    }

    nonisolated static func label(_ minutes: Int) -> String {
        let values = [(minutes / 1440, "天"), (minutes % 1440 / 60, "小时"), (minutes % 60, "分钟")]
        return values.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }

    static func selected(_ task: RainTask, account: String, defaults: Set<Int>) async -> Set<Int> {
        if let own = overrides(account)[task.id] { return Set(own) }
        let key = prefix + account + "." + task.id + "."
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(key) }
        if pending.isEmpty { return defaults }
        return Set(pending.compactMap { $0.content.userInfo["minutes"] as? Int })
    }

    static func save(_ plan: RainReminderPlan, account: String, single: RainTask?) throws {
        if let single {
            var saved = overrides(account)
            saved[single.id] = Array(plan.enabled)
            UserDefaults.standard.set(saved, forKey: "rain.leads." + account)
        } else { try plan.save(account) }
    }

    private static func configure(_ content: UNMutableNotificationContent, mode: String) {
        content.sound = mode == "silent" ? nil : .default
        content.interruptionLevel = mode == "important" ? .timeSensitive : mode == "silent" ? .passive : .active
    }

    static func test(mode: String, minutes: Int) async throws {
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw RainError.reminderDenied }
        let content = UNMutableNotificationContent()
        content.title = "雨课堂 · 测试提醒"
        content.body = "截止前 " + label(minutes)
        configure(content, mode: mode)
        try await center.add(UNNotificationRequest(identifier: "rain.preview", content: content, trigger: nil))
    }

    static func update(_ tasks: [RainTask], account: String, complete: Bool, single: RainTask? = nil,
                       requested: Bool = false) async throws -> String? {
        let revision = UUID()
        generation = revision
        let base = prefix + account + "."
        let plan = RainReminderPlan.read(account)
        let own = overrides(account)
        let now = Date()
        var reminders: [(task: RainTask, deadline: Date, fire: Date, minutes: Int)] = []
        for task in tasks where !task.completed {
            guard let deadline = task.deadline, deadline > now else { continue }
            for lead in own[task.id] ?? Array(plan.enabled) {
                let date = plan.fireDate(deadline: deadline, minutes: lead)
                if date.timeIntervalSince(now) >= 1 { reminders.append((task, deadline, date, lead)) }
            }
        }
        reminders.sort { $0.fire < $1.fire }
        if !reminders.isEmpty {
            let auth = await center.notificationSettings().authorizationStatus
            if auth == .notDetermined && !requested { return "点左上角铃铛开启截止提醒。" }
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw RainError.reminderDenied }
        }
        let pending = await center.pendingNotificationRequests()
        guard generation == revision, !Task.isCancelled else { return nil }
        let taskIDs = Set(tasks.map(\.id))
        let replacing = pending.filter { request in
            let key = request.identifier
            guard key.hasPrefix(base) else { return false }
            if let single { return key.hasPrefix(base + single.id + ".") }
            if complete { return true }
            let taskKey = key.dropFirst(base.count).split(separator: ".").dropLast().joined(separator: ".")
            return taskIDs.contains(taskKey)
        }
        let capacity = max(0, 64 - (pending.count - replacing.count))
        let upcoming = reminders.prefix(capacity)
        func identifier(_ task: RainTask, _ lead: Int) -> String { base + task.id + ".\(lead)" }
        let next = Set(upcoming.map { identifier($0.task, $0.minutes) })
        center.removePendingNotificationRequests(withIdentifiers: replacing.map(\.identifier).filter { !next.contains($0) })
        var scheduled = 0
        for (task, deadline, fire, minutes) in upcoming {
            guard generation == revision else { return nil }
            let content = UNMutableNotificationContent()
            content.title = task.title
            content.body = "\(task.course) · \(task.kind.rawValue)截止于 \(deadline.formatted(date: .abbreviated, time: .shortened))"
            let mode = plan.modes[minutes] ?? "sound"
            configure(content, mode: mode)
            content.userInfo = ["account": account, "minutes": minutes]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSinceNow), repeats: false)
            let request = UNNotificationRequest(identifier: identifier(task, minutes), content: content, trigger: trigger)
            do {
                try await center.add(request)
                scheduled += 1
            } catch { continue }
        }
        if scheduled < reminders.count { return "已安排 \(scheduled) 条提醒，另有 \(reminders.count - scheduled) 条未能安排。" }
        return requested ? "已安排 \(scheduled) 条截止提醒。" : nil
    }

    static func remove(_ task: RainTask, api: RainAPI) async {
        guard let account = await api.reminderAccount() else { return }
        let key = prefix + account + "." + task.id + "."
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(key) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func clear(except account: String? = nil) async {
        generation = UUID()
        func matches(_ key: String) -> Bool {
            key.hasPrefix(prefix) && !(account.map { key.hasPrefix(prefix + $0 + ".") } ?? false)
        }
        center.removePendingNotificationRequests(withIdentifiers: await center.pendingNotificationRequests().map(\.identifier).filter(matches))
        center.removeDeliveredNotifications(withIdentifiers: await center.deliveredNotifications().map { $0.request.identifier }.filter(matches))
    }
}

struct RainReminderSettings: View {
    let api: RainAPI
    let tasks: [RainTask]
    var single: RainTask? = nil
    let onSave: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var account: String?
    @State private var plan = RainReminderPlan()
    @State private var number = ""
    @State private var unit = 60
    @State private var error: String?
    @State private var saving = false
    @State private var ready = false

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                if !ready { ProgressView() }
                else if account != nil {
                    if let single { Text(single.title).font(.headline) }
                    Section("提前提醒") {
                        ForEach(plan.options, id: \.self) { minutes in
                            Toggle(RainReminders.label(minutes), isOn: Binding(
                                get: { plan.enabled.contains(minutes) },
                                set: { if $0 { plan.enabled.insert(minutes) } else { plan.enabled.remove(minutes) } }
                            ))
                            if single == nil, plan.enabled.contains(minutes) { modePicker(minutes) }
                        }.onDelete { offsets in
                            for index in offsets { plan.enabled.remove(plan.options[index]) }
                            plan.options.remove(atOffsets: offsets)
                        }
                        HStack {
                            TextField("自定义", text: $number).keyboardType(.numberPad)
                            Picker("单位", selection: $unit) {
                                Text("分钟").tag(1)
                                Text("小时").tag(60)
                                Text("天").tag(1440)
                            }.labelsHidden()
                            Button("添加") {
                                guard let n = Int(number), n > 0, n <= 525600 / unit else {
                                    error = "请输入 1 分钟至 365 天之间的提前量。"
                                    return
                                }
                                let value = n * unit
                                if !plan.options.contains(value) { plan.options.append(value); plan.options.sort(by: >) }
                                plan.enabled.insert(value)
                                number = ""
                                error = nil
                            }.buttonStyle(.borderless)
                        }
                    }
                    if single == nil {
                        Section {
                            Toggle("夜间勿扰（23:30–07:30）", isOn: $plan.quiet)
                        } footer: {
                            Text("夜间提醒顺延至 07:30，可能晚于截止时间。打开作业页会自动更新提醒。声音和振动由 iOS 设置控制。")
                        }
                    } else {
                        Button("取消此项提醒", role: .destructive) { plan.enabled.removeAll(); save() }
                    }
                    Button("打开系统通知设置") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            .navigationTitle("截止提醒").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(account == nil || saving) }
            }
            .task {
                defer { ready = true }
                guard let id = await api.reminderAccount() else { error = RainError.signIn.localizedDescription; return }
                plan = RainReminderPlan.read(id)
                if let single {
                    plan.enabled = await RainReminders.selected(single, account: id, defaults: plan.enabled)
                    plan.options = Set(plan.options).union(plan.enabled).sorted(by: >)
                }
                account = id
            }
        }
    }

    private func modePicker(_ minutes: Int) -> some View {
        HStack {
            Picker("提醒方式", selection: Binding(get: { plan.modes[minutes] ?? "sound" }, set: { plan.modes[minutes] = $0 })) {
                Text("静默").tag("silent")
                Text("标准通知").tag("sound")
                Text("时效性通知").tag("important")
            }
            .pickerStyle(.menu)
            Button("测试") {
                Task {
                    do {
                        try await RainReminders.test(mode: plan.modes[minutes] ?? "sound", minutes: minutes)
                        error = nil
                    } catch { self.error = error.toolboxMessage }
                }
            }.buttonStyle(.borderless)
        }
    }

    private func save() {
        guard let account, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try RainReminders.save(plan, account: account, single: single)
                let result = try await RainReminders.update(tasks, account: account, complete: false, single: single, requested: true)
                onSave(result)
                dismiss()
            } catch { self.error = error.toolboxMessage }
        }
    }
}

@MainActor
enum RainHomeSnapshot {
    private static var saved: (account: String, at: Date, tasks: [RainTask])?
    static func clear() { saved = nil }
    static func save(_ rows: [RainTask], account: String) {
        saved = (account,.now,RainTask.agenda(rows))
    }
    static func nearest(_ api: RainAPI, account: String) async throws -> RainTask? {
        if saved?.account != account { clear() }
        if saved == nil || Date().timeIntervalSince(saved!.at) > 900 {
            let courses = try await api.courses()
            var rows = (try? await api.upcoming()) ?? []
            for offset in stride(from:0,to:courses.count,by:3) {
                try Task.checkCancellation()
                guard await api.draftNamespace() == account else { throw RainError.signIn }
                await withTaskGroup(of:[RainTask].self) { group in
                    for course in courses[offset..<min(offset+3,courses.count)] {
                        group.addTask { (try? await api.chapters(course).flatMap(\.tasks)) ?? [] }
                    }
                    for await batch in group { rows += batch }
                }
            }
            try Task.checkCancellation()
            guard await api.draftNamespace() == account else { throw RainError.signIn }
            save(rows,account:account)
        }
        return saved?.tasks.first { $0.deadline != nil && $0.pending(at:.now) }
    }
}

struct RainHomeStatus: View {
    let open: (Bool) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var api = RainAPI()
    @State private var live: ActiveLesson?
    @State private var next: RainTask?
    @State private var expired = false
    var body: some View {
        VStack(spacing:8) {
            if let live {
                status("正在上课",live.title,"dot.radiowaves.left.and.right",true)
            } else if let next, let deadline = next.deadline, deadline > .now {
                status("最近截止 · " + deadline.formatted(.dateTime.month().day().hour().minute()),
                       next.course + " · " + next.title,"calendar.badge.clock",false)
            } else if expired {
                status("长江雨课堂","登录已过期，点此重新登录","person.crop.circle.badge.exclamationmark",false)
            }
        }
        .task(id:phase) {
            live = nil; next = nil; expired = false
            while phase == .active && !Task.isCancelled {
                guard let account = await api.draftNamespace() else {
                    live = nil; next = nil; expired = false
                    RainHomeSnapshot.clear()
                    return
                }
                do {
                    let lessons = try await api.activeLessons()
                    guard !Task.isCancelled, await api.draftNamespace() == account else { return }
                    live = lessons.compactMap(ActiveLesson.init).first
                    expired = false
                    if live == nil {
                        let item = try await RainHomeSnapshot.nearest(api,account:account)
                        guard !Task.isCancelled, await api.draftNamespace() == account else { return }
                        next = item
                    }
                } catch RainError.signIn {
                    live = nil; next = nil; expired = true
                    return
                } catch { live = nil }
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
    }
    private func status(_ label: String, _ text: String, _ icon: String, _ isLive: Bool) -> some View {
        Button { open(isLive) } label: {
            HStack(spacing:12) {
                Image(systemName:icon).font(.title2).foregroundStyle(isLive ? Color.green : Color.blue)
                VStack(alignment:.leading,spacing:4) {
                    Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(text).font(.headline).lineLimit(2)
                }.multilineTextAlignment(.leading)
                Spacer()
                Image(systemName:"chevron.right").font(.footnote).foregroundStyle(.secondary)
            }.padding(14).background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:18))
        }.buttonStyle(.plain).padding(.bottom,8)
    }
}
