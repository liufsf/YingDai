# 影袋 / YingDai 0.2.0

一个 iOS 17+ 的原生 SwiftUI 收片工具。深海军蓝 + 暖金色，四个页面：收片、搜索、进度、设置。

## 当前交付状态

- 本地片单 JSON 原子保存、系统分享扩展、Keychain 凭据、真实资源只读查询、任务阶段读取。
- 0.2.0：TMDB 电影候选→16:9 横图详情→资源筛选；PureBot 同款八种保存目录选择；跟随系统/浅色/深色；连接测试；精准 TMDB 查库与收藏关联。
- **真实提交、积分解锁及下载全部关闭**。目录选择仅保存本机偏好，不创建任务或目录。
- 0.1.0 已经 Xcode 编译成功并有用户安装反馈；0.2.0 仍须以本次 Actions 成功和真机验收为准，不能用静态检查替代。
- 网页 Preview 是旧版独立设计稿，不是新版原生截图。现有 OneStrm / Rex API 不等于影袋网关，不能直接替换接口地址。
- 未实现：自动网页标题识别、后台下载、推送、Live Activity、播放器、片单删除与编辑。

## 文件结构

```
App/                SwiftUI App、模型、Keychain、网络与本地存储
ShareExtension/     UIKit 系统分享扩展
project.yml         XcodeGen 双目标工程
.github/workflows/  macOS 自动编译、归档、unsigned IPA
Preview/index.html  独立的交互视觉预览
Docs/               接口契约、现有服务调查、验收清单
```

## 使用 macOS / Xcode 构建

1. 安装 Xcode 16+ 和 XcodeGen：`brew install xcodegen`。
2. 工程根目录执行 `xcodegen generate`。
3. 打开 `YingDai.xcodeproj`，选择 YingDai scheme。
4. 两个 target 使用同一签名团队；根据自己的账号修改主应用与扩展的 Bundle ID。
5. 同时修改两个 entitlements 与代码中的 App Group ID，确保描述文件实际授权同一个 group。分享扩展依赖此权限；仅改 entitlements 不能获得权限。
6. Build / Archive，按签名方式安装。SideStore 或其他重签工具要支持主 App + 扩展和对应权限；免费账号是否可完整授权分享能力以签名工具及实际 profile 为准，不能保证。

Info.plist、entitlements、图标已包含。需要重新生成时可运行 `python3 tools/prepare.py`（需要 Pillow）。

## GitHub Actions

将目录作为**仓库根目录**上传自己的 GitHub 仓库（包含隐藏的 `.github` 目录），在 Actions → Build YingDai IPA → Run workflow。流程先编译模拟器目标，再归档设备目标；任意编译失败则不会产出假 IPA。

成功后下载 `YingDai-0.2.0-unsigned` artifact。里面的 IPA **未签名，不可直接安装**，仍须处理证书、描述文件、App Groups 和扩展签名。仓库可以私有；不要提交任何真实服务凭据。

仓库构建只产生未签名安装包，不包含任何 Apple 证书或真实服务授权。

## 服务配置

默认启用演示模式，不向真实服务发请求。片单本身始终是真实本地数据，不会由示例内容污染。

真实模式需要：

- Emby 地址（可含 `/emby` 路径）、用户 ID、访问令牌。通过 `X-Emby-Token` 请求头鉴权，查询不写 Emby。
- 影袋网关地址与 Bearer token。见 `Docs/gateway-contract.md`。
- 默认拒绝 HTTP。只有你显式允许才发明文 HTTP 请求，建议仅用于已加密的私网隧道内。Info.plist 的 ATS 放宽仅为支持自托管 HTTP；应用层仍检查开关，HTTPS 不跳过证书校验。
- 不自动跟随 HTTP 重定向，避免凭据跨站转发。

令牌只存本机 Keychain（WhenUnlockedThisDeviceOnly），不写片单/配置 JSON、不进 App Group、不出现在 URL 中。**演示切换不会删除凭据。** 开源代码没有真实地址、令牌或账户信息。

关联 TMDB 的收藏使用 ProviderIds 精准匹配，未关联的旧片单仍以名称/原名回退查询。“未找到同名条目”不等于确定库内没有；查询失败也不能当不存在。片单查库状态是历史快照。主 App 在启动和回到前台时导入分享，扩展不自动拉起主 App，也不自动搜索/提交下载。

## 数据与限制

本地片单和设置位于 App Application Support。分享草稿以 UUID JSON 放 App Group Inbox，每条只导入一次，原草稿保留。当前未提供清理功能；来源内容可能包含私人链接，注意不要分享带访问凭据的 URL。卸载 App 前请注意本版没有导出 UI。

只获取你有权访问的内容。所有真实资源提交必须由用户在界面确认。不会自动改动家庭服务或执行媒体删除。
