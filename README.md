# CASPlayer iOS

caspool 片池苹果播放器（未签名 IPA，TrollStore 安装，最低 iOS 16）。

链路：设备码授权片池（免配额）→ 海报墙浏览/搜索 → 点集取 CAS →
App 内天翼账号秒传还原到个人云 `CASPlayer` 文件夹 → 取直链 → MobileVLCKit 播放 MKV/H.265。

- 片池令牌与天翼账号密码只存手机 Keychain，不上传任何服务器。
- refresh 轮换单飞串行，旧 refresh 不重试（作者对接指南 §7.2）。
- 构建：GitHub Actions macos-15 + XcodeGen + CocoaPods MobileVLCKit，无签名打包 Payload IPA。

首次使用：装 IPA → 片池页开始授权 → 网页输入短码同意 → 设置页填天翼账号密码 → 回片池点集播放。
