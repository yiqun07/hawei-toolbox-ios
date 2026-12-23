"""Compile the production decoders with synthetic data. No requests, keychain or campus account."""
import subprocess
import tempfile
from pathlib import Path

src = Path(__file__).resolve().parents[1] / "HITWHToolbox"
def part(file, start, end):
    s = (src/(file+".swift")).read_text()
    i = s.index(start)
    return s[i:s.index(end,i)] + "\n"

code = "import Foundation\n"
code += part("RainAPI","typealias RainJSON","struct RainLesson:")
code += part("RainAssessment","enum AssessmentFailure:", "struct RainAnswer:")
code += part("CommunityIdeas","extension Dictionary","struct IdeaPage:")
code += part("FeedbackPhotos","enum CommunityImages","struct ReplyImages")
code += part("ToolboxGuide","struct ToolboxBulletin","    static func latest")
code += part("ToolboxGuide","    static func payload","struct BulletinEditor")
code += part("LiveLessons","struct LiveResponse","private struct LiveRoom")
code += part("ToolboxGuide","enum IOSRelease", "    static func check() async") + "}\n"
code += r'''
var release: RainJSON = ["tag_name":"v3.10.0","draft":false,"prerelease":false,"assets":[["name":"example.ipa"]]]
precondition(IOSRelease.newer(release,than:"3.2.0") == "v3.10.0")
precondition(IOSRelease.newer(release,than:"3.10.0") == nil)
release["prerelease"] = true
precondition(IOSRelease.newer(release,than:"3.2.0") == nil)
release["prerelease"] = false
release["assets"] = [["name":"example.apk"]]
precondition(IOSRelease.newer(release,than:"3.2.0") == nil)
print("PASS stable iOS release selection and APK exclusion")
let bulletin: RainJSON = ["enabled":true,"body":"内容","title":"通知","id":"one"]
precondition(ToolboxBulletin(bulletin,seen:"")?.title == "通知")
precondition(ToolboxBulletin(bulletin,seen:"one") == nil)
precondition(ToolboxBulletin(["enabled":false,"id":"two","body":"关闭"],seen:"") == nil)
precondition(ToolboxBulletin.payload("一","内容") == nil)
precondition(ToolboxBulletin.payload("通知",String(repeating:"x", count:3001)) == nil)
precondition(ToolboxBulletin.payload(" 通知 "," 内容 ")?.text("body") == "内容")
let row: RainJSON = ["id":2, "options":[["id":4,"label":"A","count":1],["id":5,"label":"B","count":2]],
                     "images":[["key":"one"],["key":"two"],["key":"three"],["key":"four"]]]
let idea = CommunityIdea(row)!
precondition(idea.images == ["one","two","three"] && idea.canVote && !idea.visible && idea.total == 3)
var body: RainJSON = [:]
try CommunityImages.add([Data([1]),Data([2]),Data([3])],to:&body)
precondition(body.rows("images").count == 3 && body.rows("images")[1].text("data") == "Ag==")
for invalid in [[Data()], [Data(count:880641)],Array(repeating:Data([1]),count:4)] {
    do { try CommunityImages.add(invalid,to:&body); fatalError("bad image accepted") } catch {}
}
print("PASS announcement deduplication, bounds, vote visibility and JPEG payloads")
let courseRow: RainJSON = ["id":3,"sku_id":55,"name":"示例","teacher_name":"教师"]
for data in [[courseRow] as Any, ["list":[courseRow]], ["classrooms":[courseRow]]] {
    let list = RainCatalog.rows(["data":data])!
    let course = RainCourse(list[0])!
    precondition(course.id == "3" && course.sku == "55" && course.teacher == "教师")
    let leaf: RainJSON = ["leaf_type":6,"id":40,"name":"作业","score_deadline":5000]
    let nested: RainJSON = ["section_leaf_list":[["leaf_list":[leaf,leaf]]]]
    let chapters = RainCatalog.chapters([nested],course:course)
    precondition(chapters[0].tasks.count == 1 && chapters[0].tasks[0].title == "作业")
}
precondition(RainCatalog.expired(["op":"web_redirect"]) && RainCatalog.expired(["errcode":401002]))
precondition(!RainCatalog.expired(["code":0]))
var answer = LiveResponse()
let prompt: RainJSON = ["problemType":1,"options":[["key":"A"],["key":"B"]]]
precondition(answer.result(prompt) == nil)
answer.toggle("A",type:"1"); answer.toggle("B",type:"1")
precondition((answer.result(prompt) as? [String]) == ["B"])
print("PASS nested chapters, course sources, expiry, preselection")
'''
with tempfile.TemporaryDirectory() as temp:
    p = Path(temp)
    (p/"test.swift").write_text(code)
    subprocess.run(["swift","-module-cache-path",str(p/"cache"),str(p/"test.swift")],check=True)
