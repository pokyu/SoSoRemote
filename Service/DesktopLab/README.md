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

该模式从原生远程画布发送测试鼠标事件和按键。测试检查虚拟显示器上的按下、释放、坐标和编辑器保存的文件内容，并核对控制端解码的 JPEG 与保存完成后虚拟机产生的帧是否一致。通过后将画面写入指定路径。模拟端仅保留最新待发帧，鼠标移动使用控制端本地指针。设置 LAB_KEEP_OPEN=1 可在验收后继续手动操作。

两端使用独立临时设备和内存密钥，经过公网账号服务和加密中继。容器没有外部网络、宿主目录挂载或公开端口。Swift 桥接进程负责将虚拟显示器画面送到中继，并将事件交付给 X11。测试覆盖 Mac 控制端的真实窗口、画面解码和键鼠传输，不覆盖设备库点击、macOS 被控端的 ScreenCaptureKit、辅助功能授权或中文输入法。
