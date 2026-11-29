# 雨课堂签到（iOS 极简版）

只做一件事：**远程签到**。没有课件、没有动态、没有 AI 答题。

- 登录：App 内打开雨课堂官方网页登录（账号密码 / 短信 / 扫码都走官方页面），登录态存在 `WKWebsiteDataStore`
- 签到：读取正在上课的课堂 → 一键 `POST /api/v3/lesson/checkin`
- 位置签到：可选，填坐标后 `POST /api/v3/lesson/location-checkin/submit`

> 登录态只在手机本地；App 不含任何第三方服务器。

## 一、构建（不需要 Mac）

推到 GitHub 后，Actions 会自动跑 `.github/workflows/ios.yml`：

1. 装 XcodeGen，从 `project.yml` 生成 Xcode 工程
2. `xcodebuild` 编一个**未签名**的 `.app`
3. 打成 `Payload/ykt-checkin.ipa`，作为 artifact 上传

在手机或电脑上：仓库 → **Actions** → 最近的 run → **Artifacts** → 下载 `ykt-checkin-ipa`（是个 zip，解开得到 `.ipa`）。

也可以手动触发：Actions → build-ipa → Run workflow。

## 二、安装（iOS 27 只能自签）

ipa 是未签名的，必须用签名工具签一次才能装：

1. 手机装一个签名工具（轻松签 / ESign / GBox 之类），它自己需要用企业证书装，装完在「设置 → 通用 → VPN与设备管理」信任
2. 工具里导入 `ykt-checkin.ipa`，选一张可用证书签名，然后安装
3. 掉签后 App 打不开，重新签一次即可

注意：

- 免费证书通常 7 天到 3 个月有效，掉签是常态
- iOS 27 太新，签名工具对它的支持要看工具版本，装不上先升级工具
- **别用同一个账号在两地同时签到**，雨课堂会查异常

## 三、使用

1. 打开 App，先选对「雨课堂版本」（雨课堂 / 荷塘 / 长江 / 黄河，用错服务器读不到课堂）
2. 点「打开雨课堂网页登录」，在网页里登录，完成后点右上「完成」
3. App 会读到 `sessionid` 并拉出「正在上课」列表
4. 点对应的「签到」按钮
5. 需要位置签到时，填坐标后点「提交位置签到」

日志区会显示每一步的结果，出错时把日志发我。

## 四、已知限制

- 只有签到相关接口；数字签到口令、二维码签到暂未接入
- 接口地址、请求头来自 Android 版 `ykt_assistant` 的逆向结果，雨课堂改版后可能需要更新
- 位置签到的坐标服务端不校验（和 Android 版一致），但学校后台可能有自己的异常检测

## 五、目录

```
YktCheckin/
  App.swift          入口
  ContentView.swift  界面与操作
  YktClient.swift    HTTP 封装（会话头、Bearer、签到接口）
  LoginWeb.swift     WKWebView 登录 + 读取 Cookie
support/Info.plist   由 XcodeGen 生成
project.yml          XcodeGen 工程描述
.github/workflows/   云端构建
```
