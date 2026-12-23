"""Compile the production account model with in-memory storage and transport. Run on macOS."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "HITWHToolbox"


def part(file, start, end):
    text = (root / (file + ".swift")).read_text()
    offset = text.index(start)
    return text[offset:text.index(end, offset)]


swift = "import Foundation\nimport Combine\nenum RainError: Error { case response }\n"
swift += part("RainAPI", "typealias RainJSON", "struct RainCourse:")
swift += part("RainAssessment", "enum AssessmentFailure:", "struct RainAnswer:")
swift += part("CommunityIdeas", "extension Dictionary", "struct CommunityIdea:")
swift += part("NativeReviews", "@MainActor\nfinal class CommunitySession", "    private let network")
swift += """
    private let network = Fixture.shared
    private func readItem(_ name: String) throws -> Data? { network.items[name] }
    private func writeItem(_ data: Data?) throws {
        if network.locked { throw RainError.response }
        network.items["session.v2"] = data
    }
    private func removeLegacy() throws { network.items["session"] = nil }
"""
swift += part("NativeReviews", "    init() {", "struct NativeCommunity:")
swift += part("CommunityBadges", "extension CommunitySession", "struct CountDot:")
swift = swift.replace("UserDefaults.standard", "Fixture.shared")
swift = swift.replace("URL.applicationSupportDirectory", "Fixture.shared.testDirectory")
assert all(name not in swift for name in ["SecItem", "URLSession", "UserDefaults"])
swift += r'''
@MainActor final class Fixture {
    static let shared = Fixture()
    let testDirectory = URL.temporaryDirectory.appending(path:UUID().uuidString)
    var items: [String: Data] = [:]
    var prefs: [String: Any] = [:]
    var locked = false
    var status = 200
    var reply: RainJSON = [:]
    var headers: [String] = []
    var delayed: CheckedContinuation<Void, Never>?
    func removeObject(forKey key: String) { prefs.removeValue(forKey:key) }
    func dictionary(forKey key: String) -> RainJSON? { prefs[key] as? RainJSON }
    func string(forKey key: String) -> String? { prefs[key] as? String }
    func set(_ data: Any, forKey key: String) { prefs[key] = data }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let current = status
        let data = try JSONSerialization.data(withJSONObject: reply)
        let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
        headers.append(header)
        precondition(request.url!.scheme == "https" && request.url!.host == "jumaoqaq.cn")
        let path = request.url!.path
        if path == "/api/auth/login-code" {
            precondition(header.isEmpty && request.httpMethod == "POST")
            let body = try! JSONSerialization.jsonObject(with:request.httpBody!) as! RainJSON
            precondition(body["password"] == nil && body.text("email").hasSuffix("@stu.hit.edu.cn"))
        }
        if path == "/api/auth/login" { precondition(header.isEmpty && request.httpMethod == "POST") }
        if path == "/api/notifications" { await withCheckedContinuation { delayed = $0 } }
        return (data, HTTPURLResponse(url: request.url!, statusCode: current, httpVersion: nil, headerFields: nil)!)
    }
}

@main struct Checks {
    @MainActor static func rejected(_ action: () async throws -> Void) async {
        do { try await action(); fatalError("Unexpected success") } catch {}
    }

    @MainActor static func main() async throws {
        let student = String(repeating:"0", count:10)
        precondition(CommunityHost.schoolEmail(student) == student + "@stu.hit.edu.cn")
        precondition(CommunityHost.schoolEmail(student + "@example.org") == nil)
        precondition(CommunityHost.schoolEmail(student + "0") == nil)
        precondition(CommunityHost.api("/api/teachers?q=a%2Bb")?.query == "q=a%2Bb")
        for invalid in ["//example.org/api/me","https://example.org/api/me","/api/../me","/api/%2E%2E/me","/api/a#fragment"] {
            precondition(CommunityHost.api(invalid) == nil)
        }
        for invalid in ["//example.org/api/image","http://jumaoqaq.cn/img","https://jumaoqaq.cn.example.org/img",
                        "https://user@jumaoqaq.cn/x","https://jumaoqaq.cn:444/x","https://teacher-rating-api.pages.dev/api/me"] {
            precondition(CommunityHost.photo(invalid) == nil)
        }
        precondition(CommunityHost.photo("/api/life/a")?.host == "jumaoqaq.cn")
        precondition(CommunityHost.photo("https://teacher-rating-api.pages.dev/api/life/a?v=1")?.absoluteString == "https://jumaoqaq.cn/api/life/a?v=1")
        print("PASS server migration, query preservation, photo origin and email validation")
        let f = Fixture.shared
        f.items["session"] = Data("sample-a".utf8)
        let a: RainJSON = ["id":21, "nickname":"示例甲", "seq":3, "is_admin":1]
        let b: RainJSON = ["id":22, "nickname":"示例乙", "seq":5, "is_ops":1]
        let s = CommunitySession()
        precondition(s.signedIn && !s.canManage)
        f.reply = ["ok":true, "user":a]
        try await s.refresh()
        precondition(s.admin && s.storageAccount == "21" && f.items["session"] == nil)
        s.badges["dm"] = 7
        s.toggleMute("reply")
        s.openVotes = 3
        print("PASS legacy migration, identity and per-account preferences")

        f.status = 401
        await rejected { try await s.addAccount(nickname:student,password:"",code:"000000") }
        precondition(f.headers.last == "" && s.admin && s.otherProfile == nil)
        f.status = 503
        await rejected { try await s.refresh() }
        precondition(s.signedIn && s.storageAccount == "21")
        f.status = 401
        await rejected { try await s.addAccount(nickname:"示例乙",password:"invalid") }
        precondition(f.headers.last == "" && s.admin && s.otherProfile == nil)
        f.status = 200
        f.reply = ["ok":true,"token":"different","user":a]
        await rejected { try await s.addAccount(nickname:"duplicate",password:"input") }
        f.reply = ["ok":true,"token":"sample-b","user":b]
        f.locked = true
        await rejected { try await s.addAccount(nickname:"示例乙",password:"input") }
        precondition(s.admin && s.otherProfile == nil)
        f.locked = false
        try await s.addAccount(nickname:"示例乙",password:"example-input")
        precondition(s.operatorOnly && !s.admin && s.otherProfile?.text("id") == "21")
        precondition(s.unread == 0 && s.openVotes == 0 && s.badges["mute_reply"] == nil)
        let stored = String(decoding:f.items["session.v2"]!,as:UTF8.self)
        for field in ["is_admin","is_ops","password","example-input"] { precondition(!stored.contains(field)) }
        let count = f.headers.count
        await rejected { try await s.addAccount(nickname:"第三个",password:"input") }
        precondition(f.headers.count == count)
        print("PASS wrong password, duplicate identity, failed keychain write, two-account limit, role and badge isolation")

        let restored = CommunitySession()
        precondition(restored.storageAccount == "22" && !restored.canManage && restored.otherProfile?.text("id") == "21")
        try await restored.refresh()
        precondition(restored.operatorOnly)
        try restored.install("rotated-b",user:b)
        f.status = 503
        await rejected { try await restored.switchAccount() }
        precondition(f.headers.last == "Bearer sample-a" && restored.storageAccount == "22")
        f.status = 200
        await rejected { try await restored.switchAccount() }
        precondition(restored.otherProfile?.text("id") == "21")
        f.reply = ["ok":true,"user":a]
        try await restored.switchAccount()
        precondition(restored.admin && restored.unread == 7 && restored.badges["mute_reply"] == 1)
        print("PASS cold start without cached privileges, token rotation, failed switch, identity mismatch and reverse switch")

        f.status = 401
        let stale = Task { try await restored.request("/api/notifications") }
        while f.delayed == nil { await Task.yield() }
        f.status = 200
        f.reply = ["ok":true,"user":b]
        try await restored.switchAccount()
        precondition(f.headers.last == "Bearer rotated-b")
        f.reply = ["ok":true,"user":["id":21,"nickname":"示例甲"]]
        try await restored.switchAccount()
        f.delayed?.resume()
        do { _ = try await stale.value; fatalError("Stale response") } catch is CancellationError {}
        precondition(!restored.canManage && restored.signedIn)
        print("PASS fresh server roles and ignored delayed 401 after A to B to A")

        let snapshot = f.items
        f.status = 401
        await rejected { try await restored.switchAccount() }
        precondition(restored.otherProfile == nil && restored.storageAccount == "21")
        f.items = snapshot
        let activeExpired = CommunitySession()
        await rejected { try await activeExpired.refresh() }
        precondition(!activeExpired.signedIn && activeExpired.otherProfile?.text("id") == "22")
        let guest = CommunitySession()
        precondition(!guest.signedIn && guest.unread == 0 && guest.storageAccount == "guest")
        f.status = 200
        f.reply = ["ok":true,"user":b]
        try await guest.switchAccount()
        precondition(guest.storageAccount == "22" && guest.otherProfile == nil)
        try guest.install("",user:[:])
        precondition(f.items.isEmpty)
        f.items = snapshot
        let remove = CommunitySession()
        try remove.forgetOther()
        precondition(remove.storageAccount == "21" && CommunitySession().otherProfile == nil)
        print("PASS independent expiration, no automatic account takeover, explicit login, logout and removing the alternate")
        f.items = snapshot
        let deletion = CommunitySession()
        f.reply = ["ok":true,"user":a]
        try await deletion.refresh()
        f.status = 401
        await rejected { try await deletion.deleteAccount(account:"21",password:"bad") }
        precondition(deletion.signedIn && deletion.storageAccount == "21")
        f.status = 200
        let before = f.headers.count
        await rejected { try await deletion.deleteAccount(account:"22",password:"test") }
        await rejected { try await deletion.deleteAccount(account:"21",password:"") }
        precondition(f.headers.count == before)
        try await deletion.deleteAccount(account:"21",password:"test")
        precondition(!deletion.signedIn && CommunitySession().otherProfile?.text("id") == "22")
        f.reply = ["ok":true,"user":b]
        try await deletion.switchAccount()
        precondition(deletion.operatorOnly)
        await rejected { _ = try await deletion.request("/api/staff/announcement","POST",["action":"disable"]) }
        _ = try await deletion.request("/api/staff/ideas/1/voters")
        try deletion.install("",user:[:])
        await rejected { _ = try await deletion.request("/api/staff/ideas/1/voters") }
        print("PASS deletion credentials and isolation, admin-only publishing and staff voter visibility")
    }
}
'''
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory)
    (path / "check.swift").write_text(swift)
    subprocess.run(["swiftc", "-parse-as-library", "-module-cache-path", str(path / "modules"),
                    str(path / "check.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
