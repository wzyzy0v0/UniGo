<div align="center">
  <h1>UniGo</h1>
  <p>江苏科技大学张家港校区校园整合 App —— 宿舍热水、教务课表、校园卡装进一个 iOS 原生应用，液态玻璃界面，小组件、灵动岛、控制中心、快捷指令全套。</p>
  <p>
    <img src="https://img.shields.io/badge/iOS-26%2B-0078D4?style=flat-square" alt="iOS 26+" />
    <img src="https://img.shields.io/badge/SwiftUI-Liquid%20Glass-0078D4?style=flat-square" alt="SwiftUI" />
    <img src="https://img.shields.io/badge/License-AGPL--3.0-blue?style=flat-square" alt="AGPL-3.0" />
  </p>
</div>

> 本项目以 GNU AGPL-3.0 协议开源。

## 功能

### 热水

- **开关热水**：云端与蓝牙双通道，自动识别宿舍设备类型，一条不通自动切另一条；关水后等待设备状态确认，订单中断可恢复结算。
- **余额与账单**：趣智校园余额、消费账单与单笔详情，上次消费一目了然，方便核对用水支出。
- **使用码**：查看与领取洗浴使用码，打开页面不自动生成，不白耗当日额度。
- **用水计时**：出水期间灵动岛与锁屏实时活动显示设备名和计时，一键结束；使用结束、自动关停有通知提醒。

### 课表

- **今日课程**：首页直接看今天的课、下一节是什么、几点、在哪间教室，不用点进课表页翻。
- **周课表**：整周课程网格，左右滑动切周，课程名、教师、教室、上课节次一并显示，当前节次高亮。
- **WebVPN 同步**：在学校 WebVPN 官方页登录一次，之后课表经 WebVPN 原生查询与缓存，断网也能看上次同步的结果；会话过期重新登录一次即可。
- **上课提醒**：下一节课开课前通知提醒，锁屏小组件常驻显示下一节课。

### 校园卡

- **一键直达**：首页与生活页直达科港 ecard 小程序，充值、付款、挂失都在小程序里完成。
- **临时查询**：导入令牌后两小时内在 App 里看余额、账单、出付款码，Face ID 验证后显示，过期自动清除。

### 首页与系统集成

- **首页聚合**：今日课程、热水状态、校园卡余额、趣智余额一屏看完，常用操作一步直达。
- **桌面与锁屏小组件**：今日课表、下一节课、双余额、热水开关入口，小型与中型两种尺寸。
- **灵动岛**：用水计时与一键结束常驻灵动岛和锁屏，不用解锁找 App。
- **控制中心**：控制中心、锁屏底部、操作按钮添加热水开关，一键开关上次使用的设备。
- **快捷指令**：查下一节课、查校园卡余额、开关热水，可绑 Siri 与自动化。
- **原生界面**：iOS 26 液态玻璃导航与工具栏，系统配色与 SF Symbols 图标，深色模式、动态字体跟随系统。

## 三个账号，按需登录

- **学校 WebVPN / 信息门户** — 课表。官方页面登录，App 不保存密码。
- **趣智校园** — 热水、余额、账单、使用码。短信验证码或密码登录。
- **科港 ecard** — 校园卡跳转小程序，导入令牌临时查余额、账单与付款码。

三个账号互相独立，用到哪个登哪个，退出登录各自清理。

## 下载安装

最新版在 [Releases](https://github.com/wzyzy0v0/UniGo/releases/latest) 下载 `UniGo.ipa`，用 SideStore 自签安装。

也可以在 SideStore 里添加软件源，之后在软件源里更新：

```
https://raw.githubusercontent.com/wzyzy0v0/UniGo/main/source.json
```

- 需要 iOS 26 及以上。
- 签名时保留小组件扩展与共享权限，小组件、灵动岛、控制中心开关才能正常工作。
- 覆盖更新保留登录状态与本地数据，签名续期按 SideStore 的说明操作。

## 还没做的（第二版）

- 成绩与绩点查询
- 考试安排与倒计时
- 空教室查询
- 网上图书馆入口

## 从源码构建

需要 Xcode 26 与 XcodeGen：

```bash
brew install xcodegen
xcodegen generate
open UniGo.xcodeproj
```

## 作者

[wzyzy0v0](https://github.com/wzyzy0v0)

## 致谢

- [LinYu iOS](https://github.com/yehu-imei/linyu-ios) — 热水核心来源（MIT，声明见 [NOTICE](./NOTICE)）
- [江大生活](https://github.com/Cainite07/JiangdaLife) — 校园整合的信息架构参考
- [BUCT One iOS](https://github.com/STAR-10086/buct-one-ios) — iOS 26 液态玻璃与自签分发参考
- [Food Truck](https://github.com/apple/sample-food-truck)、[Backyard Birds](https://github.com/apple/sample-backyard-birds) — Apple 官方示例，灵动岛与小组件参考
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) — 工程生成
- [SideStore](https://github.com/SideStore/SideStore) — 自签安装与更新
- [justvpn](https://github.com/Koswu/justvpn) — 学校 WebVPN 地址改写规则参考

## License

[GNU AGPL-3.0](./LICENSE)
