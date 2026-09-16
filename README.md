# LidKeeper

LidKeeper 是一个原生 macOS 菜单栏工具，用来控制系统级的 `SleepDisabled`。

开启后，MacBook 合盖仍可以继续运行下载、SSH、编译、脚本以及其他后台任务。它不依赖 Codex、Claude 或任何特定应用。

> 注意：`SleepDisabled` 影响整个 macOS，不只是合盖动作，也不等同于普通 `caffeinate`。开启后系统不会正常进入睡眠；高负载运行时请保持通风，不要把 Mac 放进包里。

## 功能

- 菜单栏一键开启或关闭系统级合盖运行
- 从 IOKit 读取实时 `SleepDisabled` 状态
- 菜单栏用月亮 / 太阳区分“允许睡眠”和“保持唤醒”
- 低电量自动关闭保护，默认阈值为 20%
- 自动关闭计时：30 分钟、1/2/4/8 小时或永不
- 严重或临界热状态自动关闭
- macOS Low Power Mode 自动关闭保护
- 可选登录时启动
- 外部程序已经开启 `SleepDisabled` 时，不会自动替它关闭

## 系统要求

- macOS 13 或更高版本
- Apple Silicon Mac
- 从源码构建需要 Swift 6 / Xcode Command Line Tools

## 构建与安装

```bash
git clone git@github.com:Musdkar/LidKeeper.git
cd LidKeeper
chmod +x scripts/build-app.sh
./scripts/build-app.sh
```

构建结果位于 `outputs/LidKeeper.app`。将它安装到 Applications 文件夹并启动：

```bash
sudo ditto outputs/LidKeeper.app /Applications/LidKeeper.app
open -a /Applications/LidKeeper.app
```

也可以直接运行构建目录中的 App。

## 使用

1. 点击菜单栏中的 LidKeeper 图标。
2. 点击主按钮开启或关闭合盖运行。
3. 首次手动切换时，macOS 可能会请求管理员授权；应用不会保存密码。
4. 在“自动保护”中设置低电量、热状态、Low Power Mode 和自动关闭计时。

“安全退出”会在条件允许时恢复正常睡眠；“保持状态并退出”会退出应用但保留当前系统状态。状态不明确时，应用会要求明确确认后才执行全局关闭。

## 无人值守保护（可选）

如果希望 Mac 合盖运行期间，低电量、热状态和计时保护无需再次输入密码，可以安装严格的无人值守权限：

```bash
./scripts/install-unattended-protection.sh /Applications/LidKeeper.app
```

该功能只允许固定执行以下两个命令：

```text
/usr/bin/pmset -a disablesleep 0
/usr/bin/pmset -a disablesleep 1
```

不会安装任意命令执行器，也不会保存管理员密码。卸载方式：

```bash
./scripts/uninstall-unattended-protection.sh
```

不安装此功能时，手动开关仍可使用系统管理员授权；后台自动保护不会自行弹出认证窗口。

## 测试

```bash
swift run -c debug LidKeeperCoreSelfTest
```

测试覆盖状态读取、电池读取、ownership、计时、低电量与热保护策略，以及 watchdog 健康检查。需要实际切换系统状态的集成测试只有在安装无人值守权限后才会运行：

```bash
LIDKEEPER_RUN_POWER_INTEGRATION=1 swift run -c debug LidKeeperCoreSelfTest
```

## 项目结构

- `Sources/LidKeeperApp`：菜单栏 App 和 SwiftUI 界面
- `Sources/LidKeeperCore`：电源状态、策略、session 和 watchdog 通信
- `Sources/LidKeeperWatchdog`：后台状态观察器
- `scripts`：构建、安装和卸载脚本
- `Resources`：App 图标、Info.plist 和 LaunchAgent 模板

![LidKeeper App Icon](outputs/LidKeeper-AppIcon-preview.png)
