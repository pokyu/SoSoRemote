# SoSoRemote 本机交互测试

在已部署账号服务的开发 Mac 上运行。需要 Docker Desktop、Xcode 和可访问的 remote.sosobase.com。首次构建会下载 Debian 图形桌面组件。不会安装到系统目录或开启 macOS 屏幕共享。

从仓库根目录启动交互窗口

```sh
bash scripts/desktop-lab.sh
```

窗口连接一个临时 Linux 桌面，里面有 Mousepad 文本编辑器。可以点击、输入英文、拖动窗口并保存文件。关闭后销毁测试桌面和临时账号。请勿输入真实密码或保存需要保留的文件。

自动验收模式

```sh
LAB_RESULT="$HOME/Desktop/SoSoRemote-Lab.png" bash scripts/desktop-lab.sh --test
```

该模式从原生远程画布发送测试鼠标事件和按键。测试检查虚拟显示器上的按下、释放、坐标和编辑器保存的文件内容，并核对控制端解码的载荷与虚拟机保存完成后发出的载荷是否一致。通过后将画面写入指定路径。模拟端仅保留最新待发帧，鼠标移动使用控制端本地指针。设置 LAB_KEEP_OPEN=1 可在验收后继续手动操作。

两端使用独立临时设备和内存密钥，经过公网账号服务和加密中继。容器没有外部网络、宿主目录挂载或公开端口。Swift 桥接进程负责将虚拟显示器画面送到中继，并将事件交付给 X11。测试覆盖 Mac 控制端的真实窗口、画面解码和键鼠传输，不覆盖设备库点击、macOS 被控端的 ScreenCaptureKit、辅助功能授权或中文输入法。

### 响应时间排查

自动验收日志以同一台 Mac 的单调时钟记录毫秒时间。key 表示本地生成按键，input arrived 表示模拟端收到解密事件，capture 表示桥接进程读到 JPEG，compact 表示压缩后的载荷字节数与原始 JPEG 字节数，decoded 表示控制端解码完成。日志不记录按键内容。

First key to visible text 从首个按键计时，直到编辑器首行出现文字并刷新原生视图。Last character to confirmed display 从最后一个文字按键计时，包含保存快捷键、虚拟机约 300 毫秒的文件稳定等待以及回传展示。Updated text reached viewer after typing 从整段输入和快捷键发送完成计时，用于和原版对比。以上数据均为应用内测量，未测量显示器物理刷新。

### 公网直连验收

默认通过两套临时设备凭据建立加密中继，再在其中交换 Cloudflare STUN 返回的公网 IPv4 候选和会话密钥。两端均出现 Authenticated UDP path 为 true 才能证明双向探测成功。结合后续日志确认测试期间未回退。局域网地址不会用作候选。如果测试运行在同一个路由器后方，公网映射可能由路由器回环转发，不能据此预测跨运营商表现。

以下开关只在编译为模拟器时生效。每次启动新的临时会话，依次运行。

```sh
bash scripts/desktop-lab.sh --test
LAB_RELAY_ONLY=1 bash scripts/desktop-lab.sh --test
LAB_DROP_UDP=1 bash scripts/desktop-lab.sh --test
LAB_LOSE_ACK=1 bash scripts/desktop-lab.sh --test
```

第二项跳过候选获取。第三项从第 5 条消息起模拟 UDP 数据丢失。第四项从第 7 条消息起丢弃累计确认，验证已投递的内容不会在回退时执行第二次。后两项需要先直连成功，再确认两个方向出现 Switched to encrypted relay，并通过文件内容、点击和图像验证。

新版优先使用 VideoToolbox HEVC 或 H.264，JPEG 增量作为兼容路径。直连支持 8 条在途消息、累计确认和按缺片反馈重发，超时后通过中继对未确认的消息去重补发。公网直连要求 IPv4、双方互信和可互通的 UDP 映射。连接期间保留中继用于授权撤销和故障回退，账号服务断开仍会结束会话。暂未覆盖 IPv6、持续高丢包、长时视频和真实双 Mac 跨网压力测试。

### 同账号接入和高清解码

测试设备使用同一临时账号，不预先确认设备或手工比对。控制端与被控端都通过正式互联网版的同账号验证逻辑。自动测试结束后会撤销被控端对控制端的信任，再检查该控制端是否被拒绝。保留手动窗口时跳过撤销测试。

测试开头用含有中英文文字的 3840×2160 JPEG 检查三种画质的解码尺寸、缩略图尺寸及高清文字区域像素。此项只验证原生显示端。后续键鼠和画面回传使用 1040×650 的 Linux 桌面，不能当作双 Mac 的 4K 帧率测试。

### 视频与传输回归

从仓库根目录运行 bash scripts/check-video.sh 检查硬件编码和移动图块逐帧解码。测试需要支持相应规格的 Mac。使用 LAB_H264=1、LAB_JPEG=1 或 LAB_REORDER=1 分别运行 bash scripts/desktop-lab.sh --test，可强制 H.264、JPEG 或模拟缺片与乱序。日志中的 video 2 表示 HEVC，video 1 表示 H.264。缺片测试中检查 selective retry 及最后的文件、点击、像素和撤销验证。仅在两端都协商直连时才会触发 UDP 故障注入。

### 对照中继交互延迟

在运行更新后中继的 Mac 上依次执行，避免多个测试窗口抢焦点。

```sh
LAB_PUBLIC_ONLY=1 LAB_RELAY_ONLY=1 bash scripts/desktop-lab.sh --test
LAB_RELAY_ONLY=1 bash scripts/desktop-lab.sh --test
```

第一组两端走公网，第二组只允许控制端从本机接入，模拟被控端仍通过公网。确认第二组打印 “Controller connected to authenticated local relay origin”，且两组都没有启用 UDP 直连。比较 First key to visible text（首次按键到控制端视图更新），与 Updated text reached viewer after typing（输入后画面更新）。这些时间包含虚拟机和编解码开销，不测量物理屏幕刷新。

运行 `bash scripts/check-congestion.sh` 检查帧级反馈、排队和码率恢复。中继使用有序加密流，按帧到达间隔估算排队，无法直接测量 RTP 包丢失。

### iPhone 与 iPad 原生中继测试

在配置了上述桌面实验环境的 Mac 上运行，指定已启动的模拟器 UDID 和构建出的 OpenScreens.app。保留 Xcode 模拟器默认签名，测试需要访问钥匙串。

```sh
xcodebuild -project OpenScreens.xcodeproj -scheme 'OpenScreens iOS' -configuration Debug -destination 'generic/platform=iOS Simulator' OPENSCREENS_BUNDLE_ID=dev.pokyu.sosoremote.mobilelab CODE_SIGN_ENTITLEMENTS= build
bash scripts/mobile-lab.sh "$UDID" "$APP" "$PWD/mobile.png"
```

脚本卸载并重装专用 mobilelab 测试包，创建一次性账号，经公网中继进入隔离桌面，使用画布的坐标映射和输入法接口注入点击与文本，检查编辑器保存的全文及坐标，结束时移除测试包和账号。测试钩子仅适用于专用 Debug 模拟器包。截图用于检查显示结果，自动输入不覆盖手势识别或中文选词。
