# NodePulse

[English](README.md) | 简体中文

在 macOS 菜单栏查看远程机器的状态。NodePulse 是原生 SwiftUI 应用，实时接收 `pulse-agent` 发来的数据；`pulse-agent` 是运行在每台 Linux 或 macOS 机器上的 Rust 小型后台程序。

## 功能

- 一眼看到 CPU、内存、磁盘、网络、温度和功耗，附最近几分钟的趋势图
- GPU 与传感器、Docker 容器、高占用进程的详情页
- 可通过 Tailscale、局域网地址或由应用管理的 SSH 隧道连接
- 从 Tailscale 设备列表中发现节点
- CPU 过高、磁盘将满、容器不健康时提醒
- 一键在默认终端中打开 SSH
- 使用 Sparkle 自动检查并安装更新，也可在设置中手动检查
- Token 保存在 macOS 钥匙串中

应用界面目前只有简体中文。

## 环境要求

| 组件 | 要求 |
|---|---|
| 应用 | Apple Silicon 上的 macOS 27 或更高版本；只有自行构建时才需要 Xcode 27 或对应的命令行工具 |
| Agent | 使用 systemd 的 Linux，或 Apple Silicon 上的 macOS；构建需要 Rust 稳定版 |

应用提供已签名并经过 Apple 公证的下载，agent 需要从源码构建。

## 安装

### 1. 在每台要监控的机器上安装 agent

```sh
git clone https://github.com/qianmokano/node-pulse.git
cd node-pulse/agent
cargo build --release
```

macOS（安装为 LaunchAgent，不需要 root；只在该用户登录桌面后运行，没有显示器的 Mac 请开启自动登录）：

```sh
./deploy/launchd/install-macos.sh target/release/pulse-agent
```

Linux（安装为 systemd 服务，以专用的 `pulse-agent` 用户运行）：

```sh
sudo ./deploy/systemd/install-linux.sh target/release/pulse-agent
```

首次安装会生成随机 Token，升级时保留已有配置。添加节点时需要用到配置文件里的 `token`：

- macOS：`~/.config/pulse-agent/config.toml`
- Linux：`/etc/pulse-agent/config.toml`

如果机器上装了 Docker，Linux 安装脚本会把 `pulse-agent` 用户加入 `docker` 组，用来读取容器状态。这个组的权限等同于 root；不需要容器数据时，请把该用户移出。

### 2. 在你的 Mac 上安装应用

1. 从[最新版本](https://github.com/qianmokano/node-pulse/releases/latest)下载 `NodePulse-<版本号>.zip` 并解压。
2. 把 `NodePulse.app` 移到“应用程序”文件夹后打开。它显示在菜单栏，不会出现在程序坞。
3. 从菜单栏面板打开设置，用地址和 Token 添加节点。

也可以自行构建：

```sh
cd node-pulse/macos
./scripts/package-app.sh
open dist/NodePulse.app
```

自行构建的应用使用临时签名，每次重新构建后，macOS 可能会再次询问钥匙串权限。

## 配置

运行 `pulse-agent print-config` 可查看带注释的示例。主要选项：

| 选项 | 默认值 | 说明 |
|---|---|---|
| `listen` | `auto-tailscale` | 监听 Tailscale IP 和 `127.0.0.1`；没有 Tailscale 时只监听 `127.0.0.1`，Tailscale 就绪后自动补上。也可填 `地址:端口` |
| `port` | `9199` | 配合 `auto-tailscale` 使用的端口 |
| `token` | 必填 | Bearer Token，至少 16 个字符 |
| `allow_all_interfaces` | `false` | 监听 `0.0.0.0` 或 `[::]` 时必须设为 `true` |
| `fast_interval_secs` | `2` | CPU、内存、网络、GPU、温度和功耗的采集间隔 |
| `slow_interval_secs` | `5` | 磁盘、容器和进程的采集间隔 |
| `docker_socket` | 自动检测 | Docker Unix socket 路径 |

## 安全

agent 使用明文 HTTP，请通过 Tailscale 或 SSH 隧道访问，不要把端口暴露到公网。除 `/v1/health` 外，所有接口都需要 Token。详见 [SECURITY.md](SECURITY.md)。

## 数据支持情况

- **Apple Silicon 功耗**是整机功耗，读取自未公开的系统传感器，macOS 更新后可能变化。只有系统刷新足够频繁时才显示 CPU 和神经网络引擎的功耗，因此很多机器上看不到。
- **Linux GPU** 只支持 NVIDIA，需要 `nvidia-smi`。
- **Intel Mac** 不提供 GPU、温度和功耗数据。

## 目录

- `agent/`：Rust 后台程序和安装脚本
- `macos/`：SwiftUI 应用
- `protocol/`：JSON 协议（由 agent 测试检查）和两边测试共用的样例

## 参与贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)，更新记录见 [CHANGELOG.md](CHANGELOG.md)。

## 许可证

[MIT](LICENSE)
