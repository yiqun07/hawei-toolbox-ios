import SwiftUI

extension CommunitySession {
    private var cacheKey: String { "community.badges." + storageAccount }
    private var lastSeen: Int { badges["seen"] ?? 0 }
    var unread: Int {
        let alerts = (badges["dm"] ?? 0) + (badges["title"] ?? 0) + (badges["ticket"] ?? 0)
        return alerts + (badges["mute_reply"] == 1 ? 0 : badges["reply"] ?? 0)
            + (badges["mute_like"] == 1 ? 0 : badges["like"] ?? 0)
    }
    var pendingFeedback: Int { admin ? badges["feedback"] ?? 0 : 0 }
    var pendingReports: Int { admin ? badges["reports"] ?? 0 : 0 }
    var attention: Int { unread + pendingReports + pendingFeedback }

    func restoreBadges() {
        badges = signedIn ? UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: Int] ?? [:] : [:]
        openVotes = 0
    }
    func updateBadges() async {
        guard signedIn, storageAccount != "pending" else { return }
        let account = storageAccount
        let since = lastSeen
        guard let result = try? await request("/api/badge?since=\(since)"), !Task.isCancelled,
              storageAccount == account, lastSeen == since else { return }
        var next = badges
        for key in ["reply","like","ticket","dm","title"] { next[key] = min(9999, result.object("notif").countValue(key)) }
        for key in ["feedback","reports"] { next[key] = admin ? min(9999, result.countValue(key)) : 0 }
        badges = next
        UserDefaults.standard.set(next, forKey: cacheKey)
    }
    func markRead(_ rows: [RainJSON]) {
        guard signedIn else { return }
        badges["seen"] = max(lastSeen, rows.map { $0.countValue("created_at") }.max() ?? 0)
        for key in ["reply","like","ticket","dm","title"] { badges[key] = 0 }
        UserDefaults.standard.set(badges, forKey: cacheKey)
    }
    func toggleMute(_ kind: String) {
        let key = "mute_" + kind
        badges[key] = badges[key] == 1 ? 0 : 1
        UserDefaults.standard.set(badges, forKey: cacheKey)
    }
    func showMessage(_ row: RainJSON) -> Bool {
        switch row.text("src") {
        case "tk","ti","dm": return true
        case "l","lt","lc": return badges["mute_like"] != 1
        default: return badges["mute_reply"] != 1
        }
    }
}

struct CountDot: View {
    let value: Int
    var body: some View {
        if value > 0 {
            Text(value > 99 ? "99+" : String(value)).font(.caption2.bold())
                .foregroundStyle(.white).padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
                .background(.red, in: Capsule())
        }
    }
}
