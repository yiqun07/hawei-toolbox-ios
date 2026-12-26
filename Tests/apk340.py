"""Offline 3.4 regression suite. Compile actual Swift models with a recording transport."""
from pathlib import Path
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "HITWHToolbox"


def segment(file, first, stop):
    text = (root / (file + ".swift")).read_text()
    begin = text.index(first)
    return text[begin:text.index(stop, begin)] + "\n"


source = """import Foundation
import Combine
import UniformTypeIdentifiers
enum RainError: Error { case response }
"""
source += segment("RainAPI", "typealias RainJSON", "struct RainCourse:")
source += segment("RainAssessment", "enum AssessmentFailure:", "struct RainAnswer:")
source += segment("CommunityIdeas", "extension Dictionary", "struct CommunityIdea:")
source += segment("NativeReviews", "@MainActor\nfinal class CommunitySession", "    private let network")
source += """
    let network = Recorder()
    func install(_ value: String, user: RainJSON) throws { token = value; self.user = user; generation = UUID() }
"""
source += segment("NativeReviews", "    var storageAccount:", "    func deleteAccount").replace(
    'UserDefaults.standard.string(forKey: "community.userID") ?? "pending"', '"pending"')
source += "}\n"
rain = (root / "RainAPI.swift").read_text()
source += rain[rain.index("extension Error {"):]
source += segment("LifeCore", "enum LifeAPI", "struct LifeFooter:")
source += segment("MajorReviews", "enum MajorAPI", "struct MajorReviews:")
source += segment("FriendGroups", "struct GroupForm", "struct FriendGroups:")
source += segment("ClubEditor", "enum ClubPermissions", "struct ClubEditor:")
source += segment("StudyManual", "struct StudyBank", "private struct StudyRound:")
assert all(key not in source for key in ["URLSession", "SecItem", "UserDefaults"])

source += r'''
@MainActor final class Recorder {
    var requests: [URLRequest] = []
    var response: RainJSON = [:]
    func data(for req: URLRequest) async throws -> (Data, URLResponse) {
        precondition(req.url?.host == "jumaoqaq.cn" && req.url?.scheme == "https")
        precondition(req.value(forHTTPHeaderField:"X-Client") == "ios")
        requests.append(req)
        let http = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion:nil, headerFields:nil)!
        response["ok"] = true
        return (try JSONSerialization.data(withJSONObject: response), http)
    }
}
@main struct Checks {
    @MainActor static func main() async throws {
        let bank = try StudyBank.load(URL(fileURLWithPath: CommandLine.arguments[1]))
        let qs = bank.questions
        precondition(qs.count == 68 && qs.filter(\.isSupplement).count == 3)
        precondition(qs.flatMap(\.points).count == 263 && qs.flatMap(\.essay).count == 136)
        for q in qs {
            precondition(!q.points.isEmpty && !q.essay.isEmpty && q.matches(q.title))
            precondition(q.matches(q.essay[0].text))
        }
        let start = Date(timeIntervalSince1970: 10_000)
        var progress = StudyProgress()
        for (q,grade) in zip(qs,StudyProgress.Grade.allCases) { progress.rate(q.id,grade,now:start) }
        precondition(progress.pending(qs,now:start).count == 65 && progress.newCount == 3)
        precondition(progress.pending(qs,now:start.addingTimeInterval(601)).first?.id == qs[0].id)
        let restored = try JSONDecoder().decode(StudyProgress.self,from:JSONEncoder().encode(progress))
        precondition(restored.pending(qs,now:start.addingTimeInterval(3601)).count == 67)
        precondition(restored.records[qs[2].id]?.level == 1)
        print("PASS manual 68/263/136, full text search, interval scheduling and persistence")

        precondition(CommunityHost.loginName(" 0000000001 ") == "0000000001" + "@stu.hit.edu.cn")
        precondition(CommunityHost.loginName("昵称") == "昵称")
        precondition(CommunityHost.loginName("123") == "123")
        let query = MajorAPI.list(" A+B & C ", college:"工学院", sort:"new", mine:true)
        let parts = URLComponents(string:query)!.queryItems!
        precondition(parts.contains(URLQueryItem(name:"keyword",value:"A+B & C")))
        precondition(parts.contains(URLQueryItem(name:"filter",value:"mine")))
        precondition(MajorAPI.review(1,6,"正文") == nil && MajorAPI.review(1,5," ") == nil)
        precondition(MajorAPI.review(1,5,String(repeating:"学",count:501)) == nil)
        precondition(MajorAPI.report(2,String(repeating:"文",count:201)) == nil)
        precondition(MajorAPI.report(3,"意见")?.text("target_type") == "review")
        let session = CommunitySession()
        let net = session.network
        let page = LifePage()
        net.response = ["majors":[["id":1],["id":2]], "colleges":["工学院"], "total":3, "has_more":true]
        await page.load(session,path:query,key:"majors")
        precondition(page.more && page.rows.count == 2)
        net.response = ["majors":[["id":2],["id":3]], "has_more":false]
        await page.load(session,path:query,key:"majors",next:true)
        precondition(page.rows.map(\.id) == [1,2,3] && !page.more && page.metadata.countValue("total") == 3)
        precondition(net.requests.last!.url!.query!.contains("offset=2"))
        net.response = ["teachers":[["id":1]], "has_more":true]
        await page.load(session,path:"/api/teachers?sort=avg",key:"teachers",minimum:Int.max)
        precondition(!page.more && page.rows.count == 1 && page.metadata["colleges"] == nil)
        print("PASS login normalization, major review bounds, filters, paging, deduplication and stop on repeated page")

        var group = GroupForm(["id":4,"name":"社团群","group_no":"A 12","status":"hidden"])
        precondition((try? group.payload()) == nil)
        group.number = "A123"
        group.sort = "100000"
        precondition((try? group.payload()) == nil)
        group.sort = "-1"
        group.clearQR = true
        let hidden = try group.payload()
        precondition(hidden.flag("qr_clear") && hidden.text("status") == "hidden" && hidden.text("sort") == "-1")
        group.qr = Data([1,2,3])
        let updated = try group.payload()
        precondition(updated["qr_clear"] == nil && updated.text("qr_data").hasPrefix("data:image/jpeg;base64,"))
        let count = net.requests.count
        _ = try? await session.request("/api/majors/reviews","POST",MajorAPI.review(3,5,"课程体验"))
        _ = try? await session.request("/api/club/posts","POST",[:])
        _ = try? await session.request("/api/stickers/store?sort=hot")
        for ops in [0,1] {
            try session.install("test-only",user:["id":11,"is_ops":ops])
            _ = try? await session.request("/api/admin/friend-groups/save","POST",updated)
        }
        precondition(net.requests.count == count)
        let basic = try group.payload(includeManagement:false)
        precondition(basic["sort"] == nil && basic["status"] == nil)
        _ = try? await session.request("/api/admin/friend-groups/list?status=all")
        _ = try? await session.request("/api/admin/friend-groups/action","POST",["id":4,"action":"hide"])
        _ = try? await session.request("/api/admin/other","POST",basic)
        precondition(net.requests.count == count)
        _ = try await session.request("/api/admin/friend-groups/save","POST",basic)
        _ = try await session.request("/api/admin/friend-groups/action","POST",["id":4,"action":"delete"])
        precondition(net.requests.count == count+2)
        try session.install("test-only",user:["id":12,"is_admin":1])
        _ = try await session.request("/api/admin/friend-groups/save","POST",updated)
        precondition(net.requests.count == count+3)
        _ = try await session.request("/api/majors/reviews","POST",MajorAPI.review(2,4," 体验 "))
        let review = try JSONSerialization.jsonObject(with: net.requests.last!.httpBody!) as! RainJSON
        precondition(review.text("major_id") == "2" && review.text("body") == "体验" && review["user_id"] == nil)
        _ = try await session.request("/api/stickers/store?sort=hot")
        precondition(net.requests.last!.value(forHTTPHeaderField:"Authorization") == "Bearer test-only")
        print("PASS QR replace/remove, guest and operator restrictions, admin, review and sticker requests")

        precondition(!ClubPermissions.canPublish([:]))
        precondition(ClubPermissions.canPublish(["staff_admin":true]) && ClubPermissions.canPublish(["club_admin":["id":5]]))
        precondition(ClubPermissions.byline(["author_staff":true,"author_nickname":"发布者"]).contains("发布者"))
        var post = ClubDraft(section:"posts", row:["title":"活动","is_pinned":true,"images":[["id":9]]])
        let normal = try post.fields(staff:false), staff = try post.fields(staff:true)
        precondition(normal["is_pinned"] == nil && staff.flag("is_pinned") && staff["club_id"] == nil)
        precondition(post.assets.first?.remote == 9)
        post.starts = true; post.ends = true; post.end = post.start.addingTimeInterval(-120)
        precondition((try? post.fields(staff:true)) == nil)
        var mat = ClubDraft(section:"materials", row:["id":8,"title":"讲义","files":[["kind":"link","name":"资料","url":"https://example.org"],["id":7]]])
        mat.note = "修正"
        let record = try mat.fields(staff:false)
        precondition(record.text("edit_note") == "修正" && mat.links.count == 1 && mat.assets.first?.remote == 7)
        mat.body = String(repeating:"文",count:20001)
        precondition((try? mat.fields(staff:true)) == nil)
        let file = ClubAsset(name:"safe.txt\r\nX-Bad: true",size:3,data:Data("abc".utf8),type:"text/plain")
        let part = try file.upload(image:false,club:nil)
        let text = String(decoding:part.bytes,as:UTF8.self)
        precondition(text.contains("name=\"kind\"\r\n\r\nfile") && !text.contains("club_id") && !text.contains("\r\nX-Bad:"))
        _ = try await session.request("/api/club/upload","POST",upload:part)
        precondition(net.requests.last!.httpBody == part.bytes)
        print("PASS club publishing, pin and version fields, no club selection, attachment rules and multipart data")
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    swift = folder / "Checks.swift"
    swift.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-module-cache-path",
                    str(folder / "cache"), str(swift), "-o", str(folder / "checks")], check=True)
    subprocess.run([str(folder / "checks"), str(root / "Web/StudyManual.json")], check=True)

prefs = plistlib.loads((root / "Settings.bundle/Root.plist").read_bytes())["PreferenceSpecifiers"]
keys = [entry.get("Key") for entry in prefs]
app = (root / "ToolboxApp.swift").read_text()
for name in ("majors", "groups", "manual"):
    assert keys.count("feature." + name) == 1 and f"case .{name}:" in app
assert "称号系统上线了" not in app and "ModuleSharing(module: module)" in app
print("PASS module routing and feature switches")
