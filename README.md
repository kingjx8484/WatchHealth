# WatchHealth

个人用的 iOS 健康监测 App（SwiftUI，iOS 17+）。读取 iPhone「健康」数据库里 Apple Watch 采集的数据，不联网、无账号、无第三方依赖。

## 功能

- 首页指标卡片网格：心率、HRV、血氧、呼吸频率、腕温、步数、距离、爬楼、活动能量、静息/步行心率、VO2 Max、听力音量、步态指标，显示最新值与采样时间，下拉刷新
- 指标详情：7 天 / 30 天趋势图（Swift Charts），最近 50 条原始采样
- 睡眠详情：最近一晚分期时间线（清醒 / REM / 核心 / 深睡），实际睡着 = 核心 + 深睡 + REM，最近 7 晚汇总
- 心电图：记录列表与波形图（抽稀到最多 2000 点），分类结果中文映射
- 步态与活动、听力页面
- 导出：7 天 / 30 天 / 全部范围、指标多选，导出 JSON / CSV 并通过分享面板发送
- 增量同步：HKAnchoredObjectQuery + 本地 30 天缓存；心率、睡眠、血氧后台投递更新缓存

## 编译（CI 出未签名 IPA）

推送到 `main` 分支后，GitHub Actions（macos runner）自动：

1. 安装 XcodeGen 并生成工程（`xcodegen generate`）
2. `xcodebuild` 无签名编译（`CODE_SIGNING_ALLOWED=NO`）
3. 打包 `WatchHealth-unsigned.ipa` 并上传为 artifact

在仓库的 Actions 页面下载 artifact 即可拿到未签名 IPA。

## 本地打开

需要 Mac + Xcode：

```sh
brew install xcodegen
xcodegen generate
open WatchHealth.xcodeproj
```

## 自签安装

未签名 IPA 需要自己签名后安装（SideStore / AltStore 等工具）。免费 Apple ID 签名有效期 7 天，到期需续签；HealthKit 权限在首次打开时按数据类型逐项授权，只读、不写。

注意：自签时 App 的 bundle id 会被改成签名工具生成的 id，HealthKit entitlement 需要签名工具保留；如果授权页不出现，检查签名时是否丢了 HealthKit 能力。
