import SwiftUI

struct ToolboxGuide: View {
    var body: some View {
        List {
            Section("首页与账号") {
                Text("轻点首页的「编辑」可添加、隐藏或拖动卡片。仍可从「更多功能」打开已启用的功能。")
                Text("打开「设置」即可管理社区账号。雨课堂和学校账号在下方的「其他账号」中，功能开关可在 iOS 系统设置中调整。")
            }
            Section("如何切换社区账号？") {
                Text("在「设置」顶部轻点「添加第二个账号」，登录后点备用账号旁的「切换」即可换回。点旁边的更多按钮可从本机移除备用账号。退出当前账号不会自动登录另一个账号。")
            }
            Section("怎么修改评价？") {
                Text("登录社区后可直接点列表中的星星。打开老师或课程详情，可填写或修改自己的评价。列表改分会保留原文。")
            }
            Section("如何佩戴称号？") {
                Text("打开「设置 → 我的称号」，选中已拥有的称号并轻点「佩戴」。兑换不会自动佩戴。")
            }
            Section("清空消息会删除私信吗？") {
                Text("只清空通知。进入「消息 → 管理员私信」仍可查看会话。管理员发来消息后才能回复。")
            }
            Section("如何导出课件？") {
                Text("在雨课堂打开课件列表，选择「批量导出」。点左边预览，点右侧圆圈勾选。动态签到请使用微信扫描老师展示的二维码。")
            }
        }.navigationTitle("使用说明与常见问题").navigationBarTitleDisplayMode(.inline)
    }
}

struct ToolboxChanges: View {
    var body: some View {
        List {
            Section("2.12.2 · 构建 27") {
                Text("设置首页直接展示社区账号、快捷切换、消息、评价和称号。移除社区账号功能卡及设置内的功能开关和数据管理分组，显示设置移至下方。")
            }
            Section("2.12.2 · 构建 26") {
                Text("社区账号支持双账号快捷切换。切换前核对账号身份，切换后更新称号、贡献值、消息和管理入口。")
            }
            Section("2.12.2 · 构建 25") {
                Text("恢复运营管理员本人的老师与课程评价，新增称号管理、投票贡献和个人排名。")
                Text("支持私信、清空通知、成员分页与称号提醒。优化雨课堂进入方式与批量导出。")
                Text("冷却曲线纵轴改用电压单位，设置中增加更新入口。")
            }
            Section("2.9.3 · 构建 24") {
                Text("生活点评增加醒目的收藏入口，按分类确定校内或校外。社区账号显示编号和个人称号。")
            }
            Section("2.9.3 · 构建 23") {
                Text("上线生活点评与运营管理，支持图文点评、举报和收藏。")
            }
        }.navigationTitle("更新日志").navigationBarTitleDisplayMode(.inline)
    }
}

struct ToolboxUpdateCheck: View {
    var body: some View {
        List {
            Section("本机") {
                LabeledContent("iOS 版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("构建号", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
            }
            Section {
                Link("查看最新 iOS 测试包", destination: URL(string: "https://github.com/yiqun07/hawei-toolbox-ios/releases")!)
            } footer: {
                Text("在 Releases 页面选择版本，在 Assets 中下载 .ipa 文件。未签名安装包需要自行签名。")
            }
        }.navigationTitle("检查更新").navigationBarTitleDisplayMode(.inline)
    }
}
