# HiDeck Handset for iOS

HiDeck VoWiFi 话机的 iOS 客户端（SwiftUI），与 Android 版 `hideck-handset` 功能对齐：

- **登录**：服务器地址 + 用户名/密码（`POST /api/auth/login`），token 存 Keychain
- **拨号**：线路（设备）选择 + 拨号盘 + WebRTC 通话（PCMU、`/phone/media` SDP 信令、X-Phone-Lease）
- **通话**：拨打 / 来电振铃 / 接听 / 拒接 / 挂断 / 静音 / 保持 / 免提 / DTMF
- **记录**：通话记录列表（按卡过滤，点按回拨）
- **短信**：会话列表（未读角标）/ 会话详情 / 发送 / 新建
- **事件**：SSE `/api/phone/events` 来电推送 + 短信轮询角标；通话期间活动状态轮询兜底

运行要求：**iOS 15.0+**（适配 iOS 15.x + TrollStore 场景）。

## 为什么不需要 Apple 证书

本仓库的 CI 产出的是**未签名 IPA**（`CODE_SIGNING_ALLOWED=NO`）。
iOS ≤ 16.6.1（含 15.7）上的 **TrollStore（巨魔）** 利用 CoreTrust 漏洞在安装时自行注入合法外观签名，因此：

- 不需要 Apple 开发者账号
- 不需要 Apple ID 侧签、不会 7 天掉签
- 安装永不过期

## 用 GitHub Actions 出包（推荐，无需 Mac）

1. 把本目录推到一个 GitHub 仓库（公开仓库 macOS runner 免费额度更宽裕）
2. 仓库页面 → **Actions** → **build-ipa** → **Run workflow**
   （或者打 tag：`git tag v1.0 && git push --tags` 自动触发）
3. 等构建完成（约 5–10 分钟，含 WebRTC 预编译框架下载），在 Summary 底部下载
   `HiDeckHandset-unsigned-ipa` 产物，解压得到 `.ipa`
4. 把 IPA 传到 iPhone（AirDrop / 文件 App），**用 TrollStore 打开安装**

注意：首次用 TrollStore 安装前，需按要求设置
`Developer` → `Developer Mode`（如有）以及 TrollStore 自身的 normal/beta 配置均无需额外处理——TrollStore 能装上即可直接运行。

## 本机打包（有 Mac 时）

```bash
brew install xcodegen
./scripts/make-ipa.sh
# 产物：HiDeckHandset-unsigned.ipa
```

想直接在 Xcode 里跑（真机调试用免费证书签名）：

```bash
xcodegen generate
open HiDeckHandset.xcodeproj
```

## 工程结构

```
project.yml                 # XcodeGen 工程定义（WebRTC 用 stasel/WebRTC SPM 预编译包）
.github/workflows/build-ipa.yml
scripts/make-ipa.sh
HiDeckHandset/
├── App/        入口、AppSession（登录态/设备缓存/SSE/角标）
├── Core/       ApiClient（REST）、PhoneEventsStream（SSE）、Keychain
├── Call/       CallManager（WebRTC 状态机）、CallInfo
└── Views/      Login / Main(拨号) / History / SMS / Settings / CallOverlay
```

## 已知取舍（v1.0）

- 无通话录音（Android 版特性，需要后端/法务配合，iOS 端后续可加）
- 无 EasyTier 联动（iOS 无对应包）；服务器不可达时在登录页提示
- 来电监听仅在前台/通话后台（`audio` 后台模式）生效，未接来电以角标与记录为准
- 仅简体中文界面
