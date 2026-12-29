# CASPlayer iOS

CAS片池苹果播放器（未签名 IPA，TrollStore 安装，最低 iOS 15，支持 iPhone 与 iPad）。

链路：设备码授权 CAS片池（免配额）→ 海报墙浏览/搜索 → 点集取 CAS →
App 内天翼账号秒传还原到个人云 `CASPlayer` 文件夹 → 取直链 → 三内核播放
（KSPlayer / mpv / 系统 AV）。

- 片池令牌与天翼账号密码只存手机 Keychain，不上传任何服务器。
- refresh 轮换单飞串行，旧 refresh 不重试（作者对接指南 §7.2）。
- 构建：GitHub Actions macos-26 + XcodeGen，无签名打包 Payload IPA。

## 1.08

- 当前播放集不删除，换集删上一集，播完或退出播放直删当前集，不留回收站。
- 三内核大预加载，拖进度尽量命中已缓冲范围；拖后停滞自动重新还原取链续播。
- 进度条显示已缓冲段（三内核）。
- 设置名称统一为 CAS片池。

首次使用：装 IPA → 开始授权 → 网页输入短码同意 → 设置页填天翼账号密码 → 点集播放。
