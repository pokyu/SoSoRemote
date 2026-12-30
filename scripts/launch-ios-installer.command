#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -x "安装资源/安装到iPhone或iPad.command" || ! -d "安装资源/OpenScreens.xcodeproj" ]]; then
    echo '找不到安装资源。请完整解压 iPhone 和 iPad 安装包，保留同目录下的「安装资源」文件夹。'
    exit 1
fi
exec "./安装资源/安装到iPhone或iPad.command"
