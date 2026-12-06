# HiDeck Handset iOS — 开发进展与问题排查记录

> 更新：2026-12-06 · 设备：iPhone iOS 15.7（TrollStore 安装）· 服务器：HiDeck VoWiFi/PSTN 网关 `http://10.0.0.15:7575`

---

## 1. 项目概况

- **功能**：对标安卓版 `hideck-handset/`（登录、拨号盘、通话、短信、通话记录、设置、通话录音查看）。
- **UI 基准**：已确认的设计稿 `ui-mockup/hideck-ios-v1.1.html`（Apple 电话风拨号盘、微信风选卡弹层、安卓同款 App 图标、iOS 原生通话页）。
- **当前状态**：v1.1 + 录音查看 + 短信时间修复 + 原生通话 UI，全部编译通过并实机验收 OK（最新包 `ci10`）。

## 2. 构建与安装链路（重要，勿改动顺序）

```
本地改代码 → git push (github.com/yangg1992/hideck-handset-ios, public 仓库)
→ gh workflow run build-ipa.yml --repo yangg1992/hideck-handset-ios
→ gh run watch <id> --exit-status          # 约 2 分钟
→ gh run download <id> -D hideck-ios-ipa   # 产物: HiDeckHandset-0.0-ciN-unsigned.ipa (~5MB)
→ AirDrop 到 iPhone 文件 App → 长按 IPA → 共享 → TrollStore 覆盖安装（登录态保留）
```

- gh CLI 不在 PATH：`/c/Users/yangg/AppData/Local/Temp/ghcli/bin/gh.exe`（已登录 yangg1992，带 `workflow` scope）。
- CI：GitHub Actions **`macos-latest`**（注意 `macos-14` 已退役，写死会报 "configuration not supported"）；仓库必须 **public**（Free 计划私有仓库不能用 macOS runner）。
- 工程由 **XcodeGen** 生成：改文件后无需手动维护 `.xcodeproj`，只改 `project.yml`（版本在 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`）。
- WebRTC 走 SPM：`stasel/WebRTC` `from: "118.0.0"`。
- 无签名编译：`CODE_SIGNING_ALLOWED=NO`，产物未签名 IPA，仅 TrollStore 可装。
- 编译报错查看：`gh run view <id> --log-failed | grep "error:"`。

## 3. 服务器 API 事实清单（已实测验证）

- 鉴权：`Authorization: Bearer <token>`，API 前缀 `/api`。
- 通话：`POST /phone/calls`（支持 `record:true` 字段）、answer/hangup/hold 等均带 `media_id` + lease。
- 通话记录：`GET /phone/history` — 字段含 `call_id, device_id, iccid, direction, peer, status, started_at, ended_at, duration_seconds, codec`；**有录音的条目带 `recording_name`**（如 `call_wwan1_20261206_192656.224841496_mixed.mp3`），服务器默认在录音。
- 录音下载：**`GET /api/phone/recordings/{文件名}` → audio/mpeg**（实测 200）。**没有** `/phone/recordings` 列表端点——录音列表是从 history 里过滤 `recording_name` 得到的。
- 短信：`GET /sms/contacts` + `GET /sms/thread?peer=&iccid=`；消息字段 `type`（1=收 2=发）、`timestamp`、`created_at`、`sender`。
- 时间戳格式：RFC3339 带纳秒小数（位数不定，最长 9 位）与混合时区偏移（同一会话可能同时出现 `+08:00` 和 `-08:00`，美国线路）。

## 4. 问题排查记录（按时间序）

### 4.1 通话页不刷新 / 幽灵拨号
- **症状**：点拨号后通话界面延迟出现或不出现；拨打中挂断后电话仍然拨出。
- **根因**：① RootView 没有直接观察 CallManager，UI 不随状态刷新；② 拨号信令是异步 Task，挂断后旧 Task 继续跑完 createMedia/POST offer。
- **修复**：`RootView` 持 `@ObservedObject cm`；`CallManager` 加 `callGeneration` 代际号——每次 cleanup +1，异步流程每步校验 `gen == callGeneration`，过期即 releaseMedia/hangup 自我终止。

### 4.2 短信收/发顺序颠倒、显示时间比发送早（两次修复）
- **第一轮（时区解析）**：iOS `ISO8601DateFormatter` 解析不了 9 位纳秒小数秒 → 排序退化到服务器原始顺序、显示直接截断原始字符串（美国线路按 -08:00 显示）。修复：`parseRFC3339()` 把小数秒截断到 3 位 + `xxxxx` 偏移严格解析（`SMSViews.swift`）。
- **第二轮（排序键，关键）**：运营商机器短信（10001 等）的回复 `timestamp` 是运营商系统时间 SCT，**比触发它的发送时间还早**（实测：发送 21:12:31 ts=21:12:31；回复 created=21:14:29 但 ts=21:13:15）。任何按 `timestamp` 的排序都会错。
- **最终方案**：`dateOf()` 的键序为 **`["created_at", "timestamp", "time", "date"]`**——排序与显示都优先用服务器入库时间 `created_at`（唯一能正确还原对话顺序的字段）；`epochMs` 同秒时用 `created_at` 兜底。安卓端 `OffsetDateTime.parse` 正常是因为它总能解析，但排序键问题安卓同样存在（未验证）。

### 4.3 通话录音（方案演变）
- 最初想做客户端双端录音 → **确认不可行**：WebRTC iOS 预编译框架（stasel 及官方）无公开音频帧回调 API（无 RTCAudioRenderer），拿不到双端 PCM。安卓可以是因为有 `AudioTrack.addSink`。
- **最终方案（服务器侧）**：拨号时按「录音」开关传 `record:true`；服务器默认录 mixed.mp3；App 从 history 的 `recording_name` 出列表，`/api/phone/recordings/{name}` 下载后 `AVAudioPlayer` 播放（`RecordingsView.swift` + `RecordingPlayer`），支持进度条/导出分享（`ShareSheet`）。通话页的录音按钮是状态显示（红色高亮=录音中），点击提示"通话中不可更改"。

### 4.4 WebRTC iOS 框架 API 差异（踩过的坑）
- `setRemoteDescription` / `RTCRtpTransceiverInit` 方向用 `.sendRecv`；无 `setParameters`；`URLSession.bytes(for:)` 返回元组取 `.0`；`NWEndpoint.Port(rawValue:)`；扬声器切换用 `AVAudioSession.PortOverride`。
- ICE 只收集 host candidates（局域网），gather 最多等 5s。

### 4.5 CI 历史失败模式（速查）
| 症状 | 原因 | 处理 |
|---|---|---|
| `The configuration 'macos-14-arm64-us-default' is not supported` | macos-14 退役 | 用 `macos-latest` |
| 私有仓库 macOS job 排队不跑 | Free 计划限制 | 仓库 public |
| Swift `error:` 编译失败 | 语法/框架 API | `gh run view <id> --log-failed \| grep "error:"` |
| SwiftUI `.sheet(item:)` 传 URL 不编译 | URL 非 Identifiable | 包 `IdentifiableURL` |
| `overlay(cond ? X : nil)` 编译失败 | 三元含 nil 无法推断 | 改条件 fill，去掉 overlay |

## 5. 代码结构速查（`HiDeckHandset/`）

| 文件 | 职责 |
|---|---|
| `App/HiDeckHandsetApp.swift` | 入口、RootView（`@ObservedObject cm`，通话 overlay 挂这里） |
| `Core/ApiClient.swift` | REST 封装 + token、`startCall(record:)`、`recordingURL/downloadRecording` |
| `Call/CallManager.swift` | 通话状态机：代际守卫 `callGeneration`、mute/hold/speaker/DTMF、`recordEnabled`（UserDefaults `auto_record`） |
| `Call/CallInfo.swift` | 通话记录模型（含 `recordingName` / `hasRecording`） |
| `Views/MainView.swift` | 拨号/记录/短信/设置 Tab |
| `Views/DialpadView.swift`（MainView 内） | Apple 风拨号盘 + 线路/录音胶囊 |
| `Views/LinePickerSheet.swift` | 微信风选卡弹层（拨号/记录/短信/新建短信四处复用） |
| `Views/CallOverlayView.swift` | 通话页：3×2 原生控件网格 ↔ 大号圆形 DTMF 键盘（白数字红字母）+ 底部控件行 |
| `Views/SMSViews.swift` | 会话列表/线程；`dateOf/parseRFC3339/epochMs/createdMs` 是排序显示核心 |
| `Views/HistoryView.swift` | 通话记录，红色「〰 录音」角标 |
| `Views/RecordingsView.swift` | 录音列表 + 播放器 + 分享 |
| `Views/SettingsView.swift` | 设置入口（含通话录音入口） |

## 6. 待办 / 可继续优化的点

- [ ] 通话中**动态开关录音**：需服务器支持运行中控制（当前 record 只在拨号时决定）。
- [ ] 安卓端同样存在按 timestamp 排序的隐患（运营商 SCT 早于发送），如有反馈照搬 `created_at` 优先方案。
- [ ] 拨号盘「通讯录」标签目前仅为 Apple 风格占位，可接服务器联系人（如果服务器有 API）。
- [ ] 录音列表上限是 history `limit:200` 过滤，若录音多了考虑分页。
- [ ] 版本号目前 IPA 文件名仍显示 `0.0`（CI 用 run number 拼的 `ciN`），如需正式版本名改 workflow 打包步骤。

## 7. 调试小技巧

- 直接探服务器 API：浏览器登录 `http://10.0.0.15:7575`，`localStorage.getItem('token')` 拿 token，`fetch('/api/...', {headers:{Authorization:'Bearer '+tok}})`。
- 排序/时间类 bug：先拉真实数据对比 `timestamp` vs `created_at`，不要猜。
- 本地验证 UI 改动：改 `ui-mockup/hideck-ios-v1.1.html` 给用户确认后再写码编译（用户要求）。
