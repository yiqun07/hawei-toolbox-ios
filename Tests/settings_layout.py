"""Offline checks for the settings page and legacy card order, on macOS with Xcode."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "HITWHToolbox"
home = (root / "HomeLayout.swift").read_text()
app = (root / "ToolboxApp.swift").read_text()
reviews = (root / "NativeReviews.swift").read_text()
assert 'NativeCommunity(inSettings: true)' in app
assert 'if inSettings { ToolboxSettingsSections() }' in reviews
assert 'if session.canManage { Button("社区管理后台")' in reviews
assert 'Section("功能开关")' not in app and 'Section("数据管理")' not in app
assert app.index('Section("其他账号")') < app.index('Section("通用")') < app.index('Section("显示设置")')
assert 'HomeLayout.selectable.filter' in app and 'HomeLayout.selectable.filter' in home
assert 'case .community: NativeCommunity()' in app
assert 'NavigationLink("社区账号")' not in app
assert "CampusAccountLink()" not in app and "CampusHome()" not in app
assert "feature.haxiaogong" not in (root/"Settings.bundle/Root.plist").read_text()
assert "CampusWidget" not in (root.parent/"HITWHToolbox.xcodeproj/project.pbxproj").read_text()
assert 'case .seats: LibraryReservation()' in app and 'libspace.hitwh.edu.cn' in app
assert 'legacyFolder' in (root/"Campus.swift").read_text()
swift = "import SwiftUI\n" + app[app.index("enum Module:"):app.index("@MainActor\nfinal class FeatureSettings")]
swift += home[home.index("enum HomeLayout"):home.index("struct HomeCardIcon")]
swift += r'''
precondition(!HomeLayout.selectable.contains(.community))
precondition(Module(rawValue:"haxiaogong") == nil)
precondition(HomeLayout.cards("teachers,haxiaogong,seats,video") == [.teachers,.seats,.video])
precondition(HomeLayout.cards("community,community,life,teachers") == [.life,.teachers])
precondition(!HomeLayout.cards("community").contains(.community))
precondition(HomeLayout.cards("unknown,life,community,life,wish") == [.life,.wish])
let compactOrder="labs,rainClassroom,files,teachers,wish,video,life,seats,ideas,courses"
let compact = HomeLayout.cards(compactOrder,compact:true)
precondition(compact.count == 10 && HomeLayout.used(compact,compact:true) == 10)
precondition(HomeLayout.rows(compact,compact:true).allSatisfy{$0.count==2})
precondition(HomeLayout.cards(compactOrder).count < compact.count)
for _ in 0..<250 {
    let sequence = Module.allCases.shuffled()
    let order = sequence.map(\.rawValue).joined(separator: ",")
    let filtered = sequence.filter { $0 != .community }.map(\.rawValue).joined(separator: ",")
    let cards = HomeLayout.cards(order)
    precondition(!cards.contains(.community) && cards == HomeLayout.cards(filtered))
    precondition(HomeLayout.used(cards) <= 10 && !cards.isEmpty)
}
print("PASS settings sections, role gate, card picker and legacy layout migration")
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    (path / "test.swift").write_text(swift)
    subprocess.run(["swift", "-module-cache-path", str(path / "modules"), str(path / "test.swift")], check=True)
