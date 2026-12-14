# Berth

Berth 是 macOS 菜单栏里的 SMB 共享管理工具。它会在 Mac 唤醒或网络恢复后检查 NAS 共享，并重连你已经勾选的卷。它先用当前账号枚举真实共享，再挂载确认存在的目录。

暂时消失或对当前账号不可见的共享会保留配置并显示状态。共享以同名重新出现后，Berth 会再次尝试连接。手动暂停的共享按暂停设置处理。

## 安装

需要 macOS 13 或更新版本。发布包包含 Apple Silicon 和 Intel 两种架构。自行构建需要支持 Swift 6 的 Xcode 命令行工具。

```
git clone https://github.com/G3NSOU/Berth.git
cd Berth
swift build
./tools/build.sh
```

安装时把 dist/Berth.app 放入「应用程序」，打开后从菜单栏进入设置。发布的 ZIP / DMG 采用本地 ad-hoc 签名，未经过 Apple 公证。组织内部可用自己的 Developer ID 签名和公证。

## 第一次使用

1. 在菜单栏打开设置。用 Bonjour 发现 NAS，或输入它的稳定主机名、完整 SMB 地址或 IP。为同一台 NAS 保持一个惯用地址，可和 Finder 使用相同写法。
2. 填写你的 NAS 账号，按需输入密码并查询共享。密码存入本机登录钥匙串。
3. 勾选需要连接的共享。普通挂载在 Finder 中可见。启用私有挂载时，卷放在应用的数据目录。
4. 按需开启「登录时启动」。需要临时断开时，通过 Berth 菜单断开并暂停重连。

发现失败时检查 macOS 的「隐私与安全性 → 本地网络」，也可手动填地址。账号看不到某个共享时，从 NAS 检查共享名称及权限。默认关闭自动订阅新共享、自动连接打印机及自动修复失效挂载，可在设置里按需打开。

## 迁移到其他 Mac 或 NAS

- 新 Mac 可以在设置里重新发现 NAS、填写账号和选择共享。需要保留原选择时，退出 Berth 后复制 ~/Library/Application Support/Berth/config.json，再在新 Mac 设置页重新录入密码。
- 换 NAS 地址或账号时，在设置里重新查询新地址上的共享。共享名与服务端名称一致。调整可见或私有挂载路径前，先确认旧路径上没有仍在使用的卷。
- config.json 含 NAS 地址、用户名和共享名称，应当留在用户自己的环境。凭据保存在钥匙串中。
- 开发测试可设置 BERTH_DIR 指向独立的临时配置目录。改应用标识时同步修改 Sources/Berth/AppInfo.swift 和打包脚本中的标识，并重新配置登录项及钥匙串。

## 实现与验证范围

Swift / AppKit 菜单栏，Bonjour SMB 服务发现，smbutil 共享枚举，NetFS 挂载和 macOS 登录钥匙串。已验证共享枚举与挂载对账。恢复行为依赖 macOS、NAS 权限和局域网连通性，跨设备睡眠唤醒尚无统一测试矩阵。

[MIT 许可](LICENSE)
