# 雨课堂签到（iOS 极简版）

只做一件事：**远程签到**。没有课件、没有动态、没有 AI 答题。

- **原生登录**：二维码 / 账号密码 / 短信 / Cookie，四种都在 App 内完成
- **安全验证**：账号密码和短信登录会先跑一次雨课堂自己的腾讯验证码（App 内 WKWebView，只加载 turing.captcha.qcloud.com）
- **登录态**：`sessionid` / `csrftoken` 存 Keychain，重启不丢；二维码和登录接口的 `Set-Cookie` 由原生 `URLSession` 直接解析
- **签到**：`GET /api/v3/classroom/on-lesson` → `POST /api/v3/lesson/checkin`
- **位置签到**：`eligibility` 拿课堂坐标并自动填入，可改；`submit` 上报坐标（雨课堂只认上报值，不读手机定位）
- **日志**：每秒级带时间戳、错误标红，一键复制全部

> 登录凭据只存在手机 Keychain；App 不含任何第三方服务器。

## 一、构建（不需要 Mac）

推到 GitHub 后，Actions 会自动跑 `.github/workflows/ios.yml`：

1. 装 XcodeGen，从 `project.yml` 生成 Xcode 工程
2. `xcodebuild` 编一个**未签名**的 `.app`
3. 打成 `Payload/ykt-checkin.ipa`，作为 artifact 上传

Actions → 最近的 run → **Artifacts** → 下载 `ykt-checkin-ipa`。

## 二、安装（iOS 27 只能自签）

1. 手机装签名工具（轻松签 / ESign / GBox），自己先信任企业证书
2. 导入 ipa → 选证书 → 签名 → 安装
3. 掉签后重签覆盖安装即可，**别卸载**（卸载会丢 Keychain 里的登录态）

## 三、登录与签到

1. 先选对「雨课堂版本」（雨课堂 / 荷塘 / 长江 / 黄河）
2. 点「登录」，四种方式任选：
   - **二维码**：显示二维码，用另一台设备扫码；单机可「保存到相册」后用微信扫一扫从相册选
   - **账号密码**：先过官方安全验证，再提交
   - **短信**：过验证 → 发验证码 → 填码登录
   - **Cookie**：粘贴 `a=b; c=d`，只取 `sessionid` / `csrftoken`
3. 登录后自动列「正在上课」，点「签到」
4. 位置签到：先「查询位置签到状态」自动填课堂坐标，再提交

## 四、已知限制

- 只有签到相关接口；数字签到口令、二维码签到暂未接入
- 接口与请求头来自 Android 版 `ykt_assistant` 的逆向结果，雨课堂改版后可能需要更新
- 需要 `Photo Library` 写入权限（保存二维码用）

## 五、目录

```
YktCheckin/
  App.swift          入口
  ContentView.swift  主界面（课堂、位置签到、日志）
  LoginView.swift    四种登录方式
  CaptchaView.swift  官方安全验证（腾讯验证码）
  QRCode.swift       二维码生成与保存
  YktClient.swift    HTTP 封装 + Keychain 会话
  Keychain.swift     会话持久化
support/Info.plist   由 XcodeGen 生成
project.yml          XcodeGen 工程描述
.github/workflows/   云端构建
```
