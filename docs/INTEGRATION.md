# iOS 对接记录

本次对应 [服务端仓库的 2.12.2 快照](https://github.com/hitwh-toolbox/hawei-toolbox/tree/9ff07d69866a6a1eb60bdc6fdc9ee63280af7c4d/docs/api)。后续先对照[最新变更记录](https://github.com/hitwh-toolbox/hawei-toolbox/blob/main/docs/api/CHANGELOG.md)和对应版本说明，检查服务器权限与界面入口。服务端可能独立更新。

| 模块 | iOS 入口与源码 | 验收重点 |
| --- | --- | --- |
| 老师与课程 | `NativeReviews.swift` | 运营账号与普通账号一样可填本人评分和正文。请求只包含目标、分数和正文，服务端按会话决定作者。管理他人评价仅可删除。 |
| 双账号 | `NativeReviews.swift`、`CommunityBadges.swift` | 添加时独立调用登录接口。切换前用备用登录凭证读取 `GET /api/me`，确认账号 ID 和最新角色。退出或 401 不自动切号。验证旧版单账号迁移、角色变化、未读和通知偏好、切换失败、重新启动和本机移除。 |
| 账号、称号与投票 | `NativeReviews.swift`、`CommunityTitles.swift`、`CommunityIdeas.swift` | 新注册赠券由后端执行。检查改名后角色、昵称旁徽章、个人总榜和月榜排名、投票贡献。不要在本地重复加分。 |
| 成员分页 | `CommunityAdmin.swift` | 完整管理员以昵称和编号查询，切换到末页再搜索应回到第一页。服务端按 20 条分页。 |
| 私信与通知 | `CommunityInbox.swift`、`CommunityBadges.swift` | 成员管理只有完整管理员可用。用户需已收到来信才能回复。确认清空后复查会话仍在，后续新通知可见。 |
| 称号后台 | `StaffTitles.swift` | 管理员和运营管理员使用社区会话访问 `/api/staff/titles` 与 `/api/staff/title`。验证定制收件人不能替换、榜单范围、持有冲突和停用。禁用网页管理口令接口。 |
| 生活点评 | `Life*.swift` | 独立功能，界面显示校外，参数延用「周边」。管理操作使用社区会话。 |
| 雨课堂 | `RainCourseware.swift`、`LiveLessons.swift` | 核对预览和勾选的点击区域、动态签到返回、断网重试。下载使用系统 URLSession 下载任务，Android 的手动缓冲区不适用于该路径。 |
| 设置与实验 | `HomeLayout.swift`、`ToolboxGuide.swift`、`Web/lab.html` | 更新入口列出本地版本，可在公开的 GitHub Releases 查看最新安装包。拟合图调整不改公式。 |

## 复核依据

- [2.10.0 新用户、私信、分页和图表](https://github.com/hitwh-toolbox/hawei-toolbox/blob/main/docs/api/ios-2.10-sync.md)
- [2.11.0 投票管理、角色和课件](https://github.com/hitwh-toolbox/hawei-toolbox/blob/main/docs/api/ios-2.11-sync.md)
- [2.12.0 至 2.12.2 贡献值、消息和称号管理](https://github.com/hitwh-toolbox/hawei-toolbox/blob/main/docs/api/ios-2.12-sync.md)
- [运营管理员权限](https://github.com/hitwh-toolbox/hawei-toolbox/blob/main/docs/api/ops-admin.md)及[生活点评接口](https://github.com/hitwh-toolbox/hawei-toolbox/blob/main/docs/api/life-review.md)

## 验证

在 Mac 上从项目根目录运行以下离线检查。均不需要真实登录信息。

```sh
python3 Tests/community_accounts.py
python3 Tests/settings_layout.py
python3 Tests/review_permissions.py
python3 Tests/community_features.py
```

用 Xcode 打开项目构建主应用和小组件。线上写入、消息发送、删改和签到会产生实际业务结果，联调时应使用授权测试环境或专用测试数据。

## 安装包检查

对临时打包目录内独立的未签名 Payload 副本运行第一条命令。完成 ZIP 打包后执行第二条命令。两次都通过并核对资源来源后才能上传该文件。不要在已签名文件上执行 strip。

```sh
python3 Tests/ipa_privacy.py --strip-stage "$stage/Payload"
python3 Tests/ipa_privacy.py "$stage/HITWH-Toolbox-iOS-Unsigned.ipa"
```
