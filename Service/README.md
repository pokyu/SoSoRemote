# 账号设备目录 · 本地开发

使用 Node.js 24 和 Swift 6。在仓库根目录运行 `Service/check.sh`，脚本启动临时服务，用 Swift 模拟同账号 Mac、iPhone 和 iPad，结束时删除临时数据库。

运行 `node Service/directory.mjs` 可在本机 127.0.0.1 的 8787 端口启动服务。环境变量 PORT 和 DIRECTORY_DB 可指定端口和数据库路径，默认在当前目录创建 directory.sqlite。请仅使用测试账号。

注册和登录每次创建一个独立设备会话，有效期 30 天。客户端应持久保存会话，避免反复登录生成重复设备。Mac 就绪时每 15 秒上报一次可被控状态，45 秒未续期后显示离线。移除设备使其目录令牌失效。手动连接和账号连接分开管理。

当前仅供本机联调。在设备库工具栏点“账号与设备”，输入测试服务地址、邮箱、密码与设备名。Mac 和模拟器可使用默认回环地址，真机需可访问的 HTTPS 服务。登录信息保存在系统钥匙串。公网部署前还需要邮箱验证、账号恢复和审计。限流范围见 [HTTPS 服务说明](HTTPS.md)。

## 同一局域网连接 Mac

1. 在目标 Mac 的系统设置中开启屏幕共享，指定允许访问的用户。
2. 在“账号与设备”登录并打开“允许同账号设备发现这台 Mac”。开启后可以关闭设备库窗口。此选项只发布 Bonjour 主机名，不改变系统权限，也不检测屏幕共享是否已开启。
3. 在同一局域网的另一台设备登录同一服务、同一账号。点在线 Mac 的“连接”，核对目标主机并使用 macOS 屏幕共享凭证登录。网络必须支持 .local 名称解析。不同网络可能出现同名主机。

从账号面板发起的连接使用独立临时会话。客户端每隔 5 秒向目录核对发布标识及主机名。关闭发现、移除任意一端、登录失效、地址变化或重新发布后，客户端在核对失败后结束该会话。对于已建立会话的只读核对，临时网络错误或 HTTP 502、503、504 最多重试两次，分别等待 250 和 750 毫秒。单轮核对共用 8 秒等待预算，任务取消及系统调度可能增加实际耗时。明确拒绝、证书错误和发布标识变化不重试。应用挂起时无法保证检查时间。升级服务后需等 Mac 下一次心跳创建发布标识。

这项检查由客户端执行。它不会关闭系统屏幕共享，也不能撤销已知系统凭证、手动连接或其他客户端的访问权限。设备离线后，最后一次发布最多有效 45 秒。本项目没有自建公网打洞或中继。跨网时可选用已有的 [Tailscale 私有网络](HTTPS.md)。

## Mac 本机快速安装版

使用 Apple 芯片 Mac，macOS 15 或更高版本。打开开发版 DMG，将 SoSoRemote 拖入 Applications。打开应用，在设备库工具栏点击人像，选择“启动本地服务”。看到运行中后，用默认地址创建测试账号。应用退出后服务随之停止，数据库保留在用户资源库的 Application Support/dev.pokyu.sosoremote/directory.sqlite。仅支持同一台 Mac 和本机模拟器，不向其他设备开放。此版本使用本地临时签名，未公证。

在项目根目录用 Xcode 26.6 和独立安装的 arm64 Node 24.12.0 构建。打包时需要 Node 可执行文件上级目录中的 LICENSE。应用已内置运行环境，安装者无需另装 Node。测试需要本机 TCP 8787 空闲。

```sh
xcodebuild -project OpenScreens.xcodeproj -scheme OpenScreens -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/SoSoRemoteBuild CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM= OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote build
scripts/local-mac-dmg.sh /tmp/SoSoRemoteBuild/Build/Products/Debug/OpenScreens.app /tmp/SoSoRemote.dmg
scripts/check-local-mac.sh /tmp/SoSoRemote.dmg
```

## 跨设备联调

请参考 [HTTPS 账号服务部署](HTTPS.md)。

## 双模拟器界面回归

在 Apple Silicon Mac 上使用空闲的本机 8787 端口，执行 `scripts/check-account-ui.sh <iPhone 模拟器 UDID> <iPad 模拟器 UDID>`。测试使用独立应用标识、临时数据库和示例邮箱。手机注册、重启恢复账号后，平板登录同一账号并重启，再修改手机名称、移除手机和退出平板。脚本验证设备表清空。两端还会在设备列表打开时发布测试主机，无需手动刷新，测试要求 9 秒内出现主机名称。随后通过账号设备列表连接本地 RFB 测试桌面，验证点击事件到达服务端，并在移除测试主机后检查连接是否在 9 秒内断开、界面是否返回设备库。该流程未覆盖真实 Mac 屏幕共享认证或公网性能。

## Mac 发现与窗口生命周期

开启同账号发现后，只要 Mac 保持唤醒、联网且 App 仍在运行，账号会每 15 秒尝试续期。关闭设备库窗口不会停止续期。关闭发现或退出账号会停止续期。直接退出 App 或网络中断后，服务端最迟在最后一次成功续期的 45 秒后停止提供连接地址。默认在重新启动 App 后需要再次开启发现。可选中“下次打开应用时恢复发现”，仅在恢复同一服务、账号及设备登录时使用上次选择的网络方式。关闭发现或退出账号会取消此选项。没有开启系统登录时自动启动。若恢复时 Tailscale 不可用，会关闭发现，不会改用局域网。

运行 `bash Service/check.sh --presence` 可在独立数据库中验证账号续期任务。测试不创建窗口，49 秒后从另一设备解析同一发布记录，撤销后再等 16 秒检查记录没有恢复。此测试不覆盖系统休眠、App Nap 或真机网络。
