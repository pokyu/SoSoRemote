# 账号设备目录 · 本地开发

使用 Node.js 24 和 Swift 6。在仓库根目录运行 `Service/check.sh`，脚本启动临时服务，用 Swift 模拟同账号 Mac、iPhone 和 iPad，结束时删除临时数据库。

运行 `node Service/directory.mjs` 可在本机 127.0.0.1 的 8787 端口启动服务。环境变量 PORT 和 DIRECTORY_DB 可指定端口和数据库路径，默认在当前目录创建 directory.sqlite。请仅使用测试账号。

注册和登录每次创建一个独立设备会话，有效期 30 天。同一安装再次登录会替换旧会话。Mac 就绪时每 15 秒上报一次可被控状态，45 秒未续期后显示离线。移除设备使其目录令牌失效。手动连接和账号连接分开管理。

当前仅供本机联调。在设备库工具栏点“账号与设备”，输入测试服务地址、邮箱和密码。Mac 和模拟器可使用默认回环地址，真机需可访问的 HTTPS 服务。登录信息保存在系统钥匙串。公网部署前还需要邮箱验证、账号恢复和审计。限流范围见 [HTTPS 服务说明](HTTPS.md)。

## 同一局域网连接 Mac

1. 在目标 Mac 的账号面板点击“检查本机屏幕共享”。可通过“打开共享设置”进入系统设置，开启屏幕共享并指定允许访问的用户。首次手动检查后，从设置回到面板会再次检查。本机检查仅验证 127.0.0.1 的 5900 端口是否回应屏幕共享协议，不代表其他设备能访问或登录。
2. 在“账号与设备”登录并打开“允许同账号设备发现这台 Mac”。开启后可以关闭设备库窗口。此选项只发布 Bonjour 主机名，不改变系统权限，也不检测屏幕共享是否已开启。
3. 在同一局域网的另一台设备登录同一服务、同一账号。点在线 Mac 的“连接”，核对目标主机并使用 macOS 屏幕共享凭证登录。网络必须支持 .local 名称解析。不同网络可能出现同名主机。

从账号面板发起的连接使用独立临时会话。客户端每隔 5 秒向目录核对发布标识及主机名。关闭发现、移除任意一端、登录失效、地址变化或重新发布后，客户端在核对失败后结束该会话。对于已建立会话的只读核对，临时网络错误或 HTTP 502、503、504 最多重试两次，分别等待 250 和 750 毫秒。单轮核对共用 8 秒等待预算，任务取消及系统调度可能增加实际耗时。明确拒绝、证书错误和发布标识变化不重试。应用挂起时无法保证检查时间。升级服务后需等 Mac 下一次心跳创建发布标识。

这项检查由客户端执行。它不会关闭系统屏幕共享，也不能撤销已知系统凭证、手动连接或其他客户端的访问权限。设备离线后，最后一次发布最多有效 45 秒。本项目没有自建公网打洞或中继。跨网时可选用已有的 [Tailscale 私有网络](HTTPS.md)。

## Mac 本机快速安装版

使用 Apple 芯片 Mac，macOS 15 或更高版本。打开开发版 DMG，将 SoSoRemote 拖入 Applications。打开应用，在设备库工具栏点击人像，用默认地址创建测试账号。登录或恢复登录会自动启动内置服务，端口被其他进程占用时会拒绝登录。手动停止后，在本次运行中后台同步不会重启它。应用退出后服务随之停止，数据库保留在用户资源库的 Application Support/dev.pokyu.sosoremote/directory.sqlite。仅支持同一台 Mac 和本机模拟器，不向其他设备开放。此版本使用本地临时签名，未公证。

在项目根目录用 Xcode 26.6 和独立安装的 arm64 Node 24.12.0 构建。打包时需要 Node 可执行文件上级目录中的 LICENSE。应用已内置运行环境，安装者无需另装 Node。测试需要本机 TCP 8787 空闲。

```sh
xcodebuild -project OpenScreens.xcodeproj -scheme OpenScreens -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/SoSoRemoteBuild CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM= OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote build
scripts/local-mac-dmg.sh /tmp/SoSoRemoteBuild/Build/Products/Debug/OpenScreens.app /tmp/SoSoRemote.dmg
scripts/check-local-mac.sh /tmp/SoSoRemote.dmg
```

## 跨设备联调

请参考 [HTTPS 账号服务部署](HTTPS.md)。

## 双模拟器界面回归

在 Apple Silicon Mac 上使用空闲的本机 8787 端口，执行 `scripts/check-account-ui.sh <iPhone 模拟器 UDID> <iPad 模拟器 UDID>`。测试使用独立应用标识、临时数据库和示例邮箱。手机注册、重启恢复账号后，平板登录同一账号并重启，再修改手机名称、移除手机和退出平板。脚本验证设备表清空后再次启动手机，确认已撤销的登录失效且重启后不会恢复。随后手机重新登录，脚本停止临时服务并验证仅在本机退出。此时临时数据库应保留一条记录。两端还会在设备列表打开时发布测试主机，无需手动刷新，测试要求 9 秒内出现主机名称。随后关闭面板，从首页连接卡片进入本地 RFB 测试桌面，验证点击事件到达服务端，并在移除测试主机后检查连接是否在 9 秒内断开、界面是否返回设备库以及连接卡片是否在返回后 18 秒内消失。该流程未覆盖真实 Mac 屏幕共享认证或公网性能。

## Mac 发现与窗口生命周期

开启同账号发现后，只要 Mac 保持唤醒、联网且 App 仍在运行，账号会每 15 秒尝试续期。关闭设备库窗口不会停止续期。关闭发现或退出账号会停止续期。直接退出 App 或网络中断后，服务端最迟在最后一次成功续期的 45 秒后停止提供连接地址。默认在重新启动 App 后需要再次开启发现。可选中“下次打开应用时恢复发现”，仅在恢复同一服务、账号及设备登录时使用上次选择的网络方式。关闭发现或退出账号会取消此选项。没有开启系统登录时自动启动。若恢复时 Tailscale 不可用，会关闭发现，不会改用局域网。

运行 `bash Service/check.sh --presence` 可在独立数据库中验证账号续期任务。测试不创建窗口，49 秒后从另一设备解析同一发布记录，撤销后再等 16 秒检查记录没有恢复。此测试不覆盖系统休眠、App Nap 或真机网络。


## 服务不可用时退出

优先使用“退出登录并移除本机”。如果请求失败，可选“仅在本机退出”，确认后清除本机钥匙串中的账号登录及 Mac 发现偏好。此操作无法确认服务端已撤销设备登录。请从另一台已登录的设备检查并移除原记录。重新登录会产生新的设备记录。本操作不改变系统屏幕共享权限或手动保存的连接。

## 远控直接输入验收

在远程画面中点选目标，移动端可用工具栏键盘按钮显示系统键盘，外接键盘可直接打字。普通输入不会打开编辑弹窗，也不需要点击发送。登录凭证和远程操作确认框仍保留。

双模拟器测试从账号列表连接 RFB 测试桌面，点击后依次输入 `lin`、退格、`u`。每次编辑均等待服务端收到相应的按键释放事件，并检查完整按键顺序，没有额外回车。该测试检查传输事件，未验证真实 Mac 文本框中的显示结果。

真机待验项目包括实体键盘退格、中文拼音选词、更换输入法和多行输入。在真实 Mac 文本编辑器中输入“李明”，退格一次再选“华”，应只留下“李华”，不会输入拼音中间态或多余换行。模拟器的外接键盘按键模拟未向画布交付退格事件，系统文本输入路径的删除测试不能代替这项真机验证。

## 首页直连

登录后，在“所有电脑”页上方横向浏览同账号已发布且在线的 Mac。输入设备名或设备编号可筛选卡片。点击卡片会重新向账号服务查询当前地址，连接失败时可在账号面板查看提示。手动收藏的主机和账号主机分别管理，即使地址相同也不会自动复用手动连接的密码。真实 Mac 的屏幕共享认证仍然适用。

## 账号会话撤销

本机清除登录时，客户端会关闭本次账号下打开的所有远控会话。成功移除一台设备，或收到更新的设备列表确认该主机已移除或停止共享时，只关闭该主机的账号会话。手动建立的连接不纳入此范围。其他设备上的操作需要客户端收到更新才会生效，原有的定期授权复核仍在运行。仅在本机退出无法撤销服务端凭证。

`bash Service/check.sh` 使用两台测试主机验证多会话关闭回调、重复关闭、旧快照和重新发布。界面测试另行验证模拟器连接测试桌面后，服务端移除主机会导致实际断开。

## 按 Mac 设置画质

在 iPhone 或 iPad 上长按首页的 Mac 卡片，在 Mac 上右键点击卡片，选择“下次连接画质”。也可以从“账号与设备”中目标 Mac 的更多菜单设置，包括离线的 Mac。

| 选择 | 下次连接使用的模式 | 目标帧率 |
| --- | --- | --- |
| 跟随全局设置 | 使用当前客户端的连接默认值 | 由全局设置决定 |
| 流畅 | 优先使用高性能模式，保留原有的协商和回退机制 | 60 fps |
| 省流量 | 标准模式 | 30 fps |
| 无损 | 全画质模式，适合高速局域网 | 60 fps |

偏好保存在当前客户端，按账号和目标设备登录编号区分。目标 Mac 重新登录生成新编号后会跟随全局设置。切换偏好不会重连已有会话。帧率是客户端请求值，实际帧率和流量取决于网络、画面变化及远端能力。模拟器通过测试桌面验证操作路径，不能测量真实 Mac 高性能模式的画质或吞吐量。

### 登录自动登记

Mac、iPhone 和 iPad 注册或登录成功时自动加入设备列表。名称默认由平台和四位随机标识组成，后续可改名。登录不授予屏幕共享权限。客户端在本地偏好设置中按服务地址保存随机安装编号，不使用硬件序列号。该编号仅用于去重，不能用来登录。

升级服务后，同一账号、平台和安装编号再次登录会在事务中替换仍存在的旧记录，保留自定义名称并撤销旧令牌与发布。主动退出会移除记录，再次登录时重新登记。清除本地偏好、重装或更换服务地址可能生成新编号。旧版本未携带编号的记录不会按名称合并，可在设备列表中移除。不同客户端请各自登录，避免复制应用偏好。

### 设备列表条件读取

账号面板每 4 秒请求一次设备列表。已有当前会话快照时，客户端在 GET /v1/devices 上附带 X-Directory-Revision。服务端先验证令牌和清理过期设备，版本一致时返回 204，客户端保留原快照。首次读取、版本变化或旧服务忽略该请求头时返回完整列表。在线状态仍以 onlineUntil 和本地时间计算。心跳和连接授权检查不使用此优化。

### 双端原生账号演示

在 Apple 芯片 Mac 上准备 iPhone 17 Pro 和 iPad Pro 11-inch (M5) 两台模拟器。用 Xcode 模拟器默认签名构建，未签名应用无法访问钥匙串。项目根目录执行以下命令。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/SoSoPairBuild \
  ARCHS=arm64 OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote.accountdemo build
scripts/package-account-demo.sh /tmp/SoSoPairBuild/Build/Products/Debug-iphonesimulator/OpenScreens.app /tmp/SoSoPair
/tmp/SoSoPair/启动双端账号演示.command
```

打包依赖独立安装的 arm64 Node 24 和其上级目录中的 LICENSE。启动时会安装独立演示应用并打开两个模拟器。每次运行使用随机本机端口、新的内存数据库和随机测试口令。客户端只在专用 Debug 模拟器包中读取一次性配置，自动完成注册和登录。不要在演示应用内使用个人账号。退出其他设备或移除设备后，可重新运行启动器创建新演示。按 Control+C 结束服务，最长运行两小时。结束后数据库丢弃，模拟器钥匙串中可能保留已不可用的测试会话，下一次启动器运行将其替换。演示不打开 Mac 屏幕共享。

### 加入原生 Mac 客户端

三端演示沿用双端演示的运行条件。将上方 iOS 构建命令的应用标识改为 `dev.pokyu.sosoremote.trio`，再执行以下命令。Mac 使用独立应用标识和临时设备库。启动器结束时会关闭它启动的 Mac 演示进程。应用不会自动开启发现或更改系统屏幕共享权限。

```sh
xcodebuild -project OpenScreens.xcodeproj -scheme OpenScreens -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/SoSoMacBuild \
  CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM= \
  OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote.triomac build
scripts/package-account-demo.sh /tmp/SoSoPairBuild/Build/Products/Debug-iphonesimulator/OpenScreens.app \
  /tmp/SoSoTrio /tmp/SoSoMacBuild/Build/Products/Debug/OpenScreens.app
/tmp/SoSoTrio/启动三端账号演示.command
```

等启动器确认收到三台客户端各自的在线上报，再查看手机和平板的设备列表。这里的 Mac 是本机运行的应用。发现开关关闭时仍然能管理设备，在线不等于允许控制。若要尝试连接，需自行确认系统共享权限与可访问用户，参见同一局域网连接 Mac 的步骤。建议在结束当前演示后再重新启动，以免出现多个演示窗口。

### 共享清单演示

使用上方双端构建步骤，将 iOS 模拟器应用标识改为 `dev.pokyu.sosoremote.desk`。使用独立输出目录运行以下命令。

```sh
scripts/package-account-demo.sh /tmp/SoSoPairBuild/Build/Products/Debug-iphonesimulator/OpenScreens.app /tmp/SoSoDesk --shared
/tmp/SoSoDesk/启动共享桌面账号演示.command
```

两个客户端都点「共享清单 · 模拟桌面」旁的「连接」。点击一行后用键盘输入，退格删除末尾字符，回车切换到下一行。勾选左边的方框，另一台设备会收到同一张画面。两端共享当前选中行，建议轮流输入。

独立进程只绘制五行竖屏测试清单，使用本机回环上的 RFB 测试服务器，不读取 Mac 屏幕、不注入系统输入。演示应用走账号解析、票据和连接检查。测试画面端口不单独认证，同机进程可能访问，不可填写敏感内容或对外转发端口。此演示不用于测试真实 Mac 认证、跨网性能或 HEVC 帧率。停止启动器后清单丢弃。

从新启动的共享清单演示运行 `bash scripts/check-shared-desk-ui.sh <iPhone 模拟器 UDID> <iPad 模拟器 UDID>`。此测试只连接专用演示应用，依次点击两端账号页的连接按钮，在手机输入 Design review，再在平板输入时间、退格修正并勾选。测试在输出目录保留日志，截图附在 Xcode 测试报告中。检查两端都显示 Design review、15:00 和相同的勾选状态。底层两路画面一致性测试随打包执行。

### 账号连接触控方式

iPhone 和 iPad 从账号设备列表或首页卡片新建连接时默认直接点按。需要相对移动鼠标时，在「账号与设备」中关闭「直接点按远程画面」，下次连接使用触控板模式。此设置保存在当前客户端，不修改已有手动连接。

[观看双端点按和直接输入实录（20 秒）](../docs/SoSoRemote-Touch.mp4)。录制使用本机测试桌面与两台模拟器，已剪去等待时间。视频帧率为导出设置，不能作为实际网络性能指标。
