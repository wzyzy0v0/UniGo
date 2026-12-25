<div align="center">
  <img src="assets/logo.png" width="120" alt="UniGo" />
  <h1>UniGo</h1>
  <p>江苏科技大学张家港校区校园整合 App —— 宿舍热水、教务课表、校园卡装进一个 iOS 原生应用，液态玻璃界面，小组件、灵动岛、控制中心、快捷指令全套。</p>
  <p>
    <img src="https://img.shields.io/badge/iOS-26%2B-0078D4?style=flat-square" alt="iOS 26+" />
    <img src="https://img.shields.io/badge/SwiftUI-Liquid%20Glass-0078D4?style=flat-square" alt="SwiftUI" />
    <img src="https://img.shields.io/badge/License-AGPL--3.0-blue?style=flat-square" alt="AGPL-3.0" />
  </p>
</div>

> 本项目以 GNU AGPL-3.0 协议开源。
>
> 非官方个人开源工具，与江苏科技大学及各系统运营方无隶属、合作或授权关系，详见文末「声明」。

## 功能

### 热水

- **开关热水**：云端与蓝牙双通道，自动识别宿舍设备类型，一条不通自动切另一条；关水后等待设备状态确认，订单中断可恢复结算。
- **余额与账单**：趣智校园余额、消费账单与单笔详情；月账单按月切换，本月总消费、笔数、单笔平均一并汇总。
- **钱包充值**：充值套餐与自定义金额，确认金额后支付宝付款，回到 App 自动刷新余额。
- **低余额提醒**：阈值可设，余额低于阈值本地通知提醒，一天最多一次。
- **公共浴室与公告**：浴室空闲与排队状态、趣智公告消息列表。
- **使用码**：查看与领取洗浴使用码，打开页面不自动生成，不白耗当日额度。
- **用水计时**：出水期间灵动岛与锁屏实时活动显示设备名和计时，一键结束；使用结束、自动关停有通知提醒。

### 课表

- **今日课程**：首页下一节课大卡、今日时间轴、考试倒计时，今天的课、几点、在哪间教室一屏看完。
- **周课表**：整周课程网格，左右滑动切周，周次菜单点选，节假日标注，当前节次高亮。
- **教务导入**：App 内打开 WebVPN 教务页，登录后点到课表页一键导入，预览课程与变更、冲突后确认保存；门户首页日程可导入今日课程；也支持粘贴或文件导入 WakeUp JSON、ICS。导入后本地缓存，断网也能看。
- **成绩与绩点**：按学期查成绩、学分、绩点，加权平均绩点与总学分汇总。
- **考试安排**：考试时间、地点、座位列表，最近一场倒计时。
- **空教室**：按周次、星期、节次查空教室。
- **手动课程**：手动添加、编辑、删除课程，与教务课表合并展示。
- **提醒包**：课前提醒、每日课程摘要、考试双提醒，总开关默认关，提前量可设。
- **导出分享**：课表导出 ICS 进 Apple 日历，或文本分享。

教务导入、成绩、考试、空教室按正方教务页面与接口结构实现，待真机校准；同步或导入失败时可一键复制脱敏诊断。

### 校园卡

校园卡只走科港 ecard。

- **校园码**：首页点校园码复制链接打开微信科港 ecard，粘贴点开即到校园码页；充值、挂失也在小程序里完成。
- **临时查询**：导入令牌后两小时内在 App 里看余额、账单、出校园码，过期自动清除。

### 首页与系统集成

- **首页聚合**：下一节课、今日时间轴、考试倒计时、教学周与假期倒计时、热水状态与趣智余额、科港校园卡入口一屏看完，常用操作一步直达。
- **应用中心**：教务、个人日程、网上图书馆、缴费等学校应用入口集中一处，校外受限的标明需走 WebVPN。图书馆只做网上图书馆入口。
- **桌面与锁屏小组件**：今日课表、下一节课、双余额、热水开关入口，小型与中型两种尺寸。
- **灵动岛**：用水计时与一键结束常驻灵动岛和锁屏，不用解锁找 App。
- **控制中心**：控制中心、锁屏底部、操作按钮添加热水开关，一键开关上次使用的设备。
- **快捷指令**：查下一节课、查校园卡余额、开关热水，可绑 Siri 与自动化。
- **原生界面**：iOS 26 液态玻璃导航与工具栏，系统配色与 SF Symbols 图标，深色模式、动态字体跟随系统。

## 三个账号，按需登录

- **学校 WebVPN / 信息门户** — 课表。官方页面登录，App 不保存密码。
- **趣智校园** — 热水、余额、账单、使用码。短信验证码或密码登录。
- **科港 ecard** — 校园卡跳转小程序，导入令牌临时查余额、账单与校园码。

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
- WakeUp 课程表 — 教务网页导入流程与今日课程、考试倒计时形态参考
- [Sleepy 轻课表](https://github.com/lingion/sleepy) — 导入预览、冲突提示与替换/追加/合并思路参考
- [OpenWakeUp](https://github.com/LonelyMarch/OpenWakeUp) — 教务网页导入思路参考
- [ZZUPocket](https://github.com/3beuml/ZZUPocket) — 今日首页与小组件分工参考
- [Food Truck](https://github.com/apple/sample-food-truck)、[Backyard Birds](https://github.com/apple/sample-backyard-birds) — Apple 官方示例，灵动岛与小组件参考
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) — 工程生成
- [SideStore](https://github.com/SideStore/SideStore) — 自签安装与更新

## 声明

本项目是个人开发的非官方开源工具，与江苏科技大学及趣智校园、科港 ecard 等系统运营方无隶属、合作或授权关系；文中出现的学校与系统名称仅用于说明适用对象与数据来源，应用名称与图标不使用校名、校徽及运营方标识。

本项目仅供使用者以本人账号查询、操作本人数据。使用者应遵守学校及各系统运营方的使用规则，不得用于获取他人数据、绕过计费或认证、干扰系统正常运行等用途，并自行评估使用是否符合学校相关规定。

账号凭证与课表、余额等数据仅保存在使用者设备本地（凭证存于系统钥匙串），不上传至开发者服务器，本项目不含统计与追踪。本项目按现状提供，不保证接口可用性与数据准确性，重要信息请以官方系统为准；因接口变更、数据延迟等造成的一般损失，开发者不承担责任。本声明不排除法律规定不得排除的责任。

本项目以 AGPL-3.0 许可发布（见 [LICENSE](./LICENSE)），其中第 15、16 条为无担保与责任限制条款；本中文说明与许可证英文原文不一致时，以英文原文为准。

如权利方认为本项目侵犯其合法权益，请通过 [GitHub Issues](https://github.com/wzyzy0v0/UniGo/issues) 联系，开发者将及时核实并处理。

## License

[GNU AGPL-3.0](./LICENSE)
