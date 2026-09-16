# LidKeeper v2 构建与安装说明

## 构建

在源码根目录执行：

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
```

输出：

```text
outputs/LidKeeper.app
```

这是 Apple Silicon、最低 macOS 13 的菜单栏应用。构建脚本会将新的 `AppIcon.icns` 真正放入 `LidKeeper.app/Contents/Resources/`，并同时打包持续运行的 `LidKeeperWatchdog`。watchdog 使用当前 boot identity、observer ID/generation ledger 和 IOKit 状态观察，只发布带 monotonic heartbeat 的健康证明，不在 crash/stale 后执行 `pmset 0`；无法证明连续 ownership 时保持全局状态。App 在每次 ownership-based 写入前还要通过权限为 0600 的本地 health socket 实时 challenge；心跳/计时安全判定使用 boot-scoped monotonic uptime。

## 核心自测试

```bash
swift run -c debug LidKeeperCoreSelfTest
```

这组 22 项测试不修改 `SleepDisabled`，只读取当前 IOKit 状态，并在短路径临时目录中验证 watchdog health IPC 的请求/响应；测试结束后不会留下 root 权限、sudoers 或 watchdog。

如已安装严格 sudoers，可用下面的可选 integration test 真实执行并恢复一次 `SleepDisabled` 双向变化，验证 IOKit callback/changeCount：

```bash
LIDKEEPER_RUN_POWER_INTEGRATION=1 swift run -c debug LidKeeperCoreSelfTest
```

当前机器未安装该权限，因此该模式只会安全跳过。

## 无人值守保护

手动开关没有权限时会弹出 macOS 系统授权界面；支持 Touch ID 时可直接完成认证。要让 App 仍运行时合盖后的低电量 / 热状态 / timer 保护无需人工认证，执行：

```bash
./scripts/install-unattended-protection.sh outputs/LidKeeper.app
```

安装的是严格的 `/etc/sudoers.d/com.kalieri.LidKeeper`，只允许固定的：

```text
/usr/bin/pmset -a disablesleep 0
/usr/bin/pmset -a disablesleep 1
```

以及当前用户的 `~/Library/LaunchAgents/com.kalieri.LidKeeper.watchdog.plist`。不会保存密码，也不会修改当前 SleepDisabled 状态。App crash 或 watchdog 失联时不会自动关闭全局 SleepDisabled；这是为了消除全局布尔值 API 无法避免的 ABA/TOCTOU 误关风险。

卸载：

```bash
./scripts/uninstall-unattended-protection.sh
```

## 状态验证

应用内部从 `IOPMrootDomain.SleepDisabled` 读取 live state；可在终端用下面的只读命令辅助观察：

```bash
ioreg -rd1 -c IOPMrootDomain | grep SleepDisabled
```

`Yes` 是系统禁止睡眠，`No` 是系统允许正常睡眠。完成测试后，应在应用中执行“安全退出”或关闭开关，并再次确认是 `No`；如果原本是外部工具开启的，LidKeeper 不会在安全机制中擅自关闭它。跨 reboot 的旧 session 会被丢弃，重启后留下的 `Yes` 需要用户明确关闭。

## 当前环境限制

当前机器没有完整 Xcode / Icon Composer CLI，因此交付的是 Apple 风格的 `.icns` fallback，而不是伪造一个未验证的 Icon Composer 分层工程。当前 `.app`、图标、watchdog、资源和 Info.plist 都在本地构建流程中实际验证；未在本轮执行真实合盖数小时、真实电量耗尽或正式 Developer ID/notarization 流程。
