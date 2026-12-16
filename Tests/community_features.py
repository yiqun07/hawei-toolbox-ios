"""Offline checks for iOS integration with server 2.10–2.12.2."""
import subprocess
import tempfile
from pathlib import Path

folder = Path(__file__).resolve().parents[1] / "HITWHToolbox"


def read(name):
    return (folder / (name + ".swift")).read_text()


def segment(file, start, end):
    text = read(file)
    offset = text.index(start)
    return text[offset:text.index(end, offset)]


swift = "import Foundation\n"
swift += segment("RainAPI", "typealias RainJSON", "struct RainCourse:")
swift += segment("CommunityIdeas", "extension Dictionary", "struct CommunityIdea:")
swift += segment("LifeCore", "enum LifeAPI", "    // The API stores") + "}\n"
swift += segment("StaffTitles", "struct StaffTitleDraft", "struct StaffTitles:")
swift += segment("CommunityInbox", "enum MemberQuery", "struct CommunityChat:")
swift += r'''
let member = Conversation(memberID: 41)
let own = Conversation(memberID: nil)
precondition(member.path == "/api/users/41/messages" && own.path == "/api/messages")
precondition(!member.canWrite(admin:false,response:["can_reply":true]))
precondition(member.canWrite(admin:true,response:[:]))
precondition(!own.canWrite(admin:false,response:[:]) && own.canWrite(admin:false,response:["can_reply":true]))
precondition(member.payload(" \n ") == nil && own.payload(String(repeating:"a", count:1001)) == nil)
precondition(own.payload(String(repeating:"a", count:1000)) != nil)
precondition(own.payload("  你好 ")?.text("body") == "你好")
let q = URLComponents(string:MemberQuery.path(page:3,search:"A+B & C"))!.queryItems!
precondition(q.first{$0.name=="q"}?.value=="A+B & C" && q.first{$0.name=="page"}?.value=="3")
precondition(MemberQuery.path(page:0,search:"#00026").contains("page=1&q=00026"))
print("PASS DM routes, reply gate, UTF-16 limits, member search and pagination")
var d = StaffTitleDraft()
precondition(d.validation != nil)
d.name = "测试称号"
precondition(d.validation == nil && d.payload["id"] == nil)
for i in 0..<5 {
    d.color = i
    precondition(d.payload.text("color_from") == StaffTitleDraft.colors[i].1)
}
d.mode = "rank"
d.lower = 4
d.upper = 2
precondition(d.validation != nil)
d.upper = 10
d.board = "month"
precondition(d.validation == nil && d.payload.text("rank_max") == "10" && d.payload.text("board")=="month")
d.custom = true
d.mode = "exclusive"
precondition(d.validation != nil)
d.recipient = "#00026"
precondition(d.validation == nil && d.payload.text("owner_seq")=="26" && d.payload["rank_max"]==nil)
var edited = StaffTitleDraft(["name":"原称号","id":12,"mode":"exclusive","owner_id":7,"owner_seq":26,"owners":1])
precondition(edited.deletable && edited.personal)
edited.recipient = "32"
precondition(edited.payload["owner_seq"]==nil && edited.payload["owner_id"]==nil)
edited.custom = false
precondition(edited.validation != nil)
var existing = StaffTitleDraft(["name":"原称号","id":8,"owners":2,"mode":"redeem","color_from":"#000001","color_to":"#000002"])
existing.active = false
precondition(!existing.deletable && existing.payload.text("id")=="8" && existing.payload.text("status")=="disabled")
precondition(existing.payload.text("color_from")=="#000001")
print("PASS five palettes, title validation, ranking ranges, personal owner lock, disable and deletion rules")
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    src = path / "check.swift"
    src.write_text(swift)
    subprocess.run(["xcrun", "swift", "-module-cache-path", str(path / "cache"), str(src)], check=True)
