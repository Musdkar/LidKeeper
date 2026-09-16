# LidKeeper

LidKeeper 是一个极简的 macOS 菜单栏工具，用于控制系统级 `SleepDisabled`。它不依赖 Codex、Claude 或其他应用；开启后，合盖运行中的下载、SSH、编译和脚本可以继续执行。

## 这次版本的变化

- 使用 IOKit 的 `IOPMrootDomain` 实时读取 `SleepDisabled`，不再把 `pmset -g` 文本解析当作唯一状态源。
- 电池状态使用 IOKit power-source API；电池读取失败不会让主开关变成“不可用”。
- 菜单栏使用 `sun.max.fill` / `moon.fill`：太阳表示保持唤醒，月亮表示系统允许正常睡眠；不再用会误导为“正在睡眠”的 `moon.zzz`，也不把闪电误作电源状态。
- App Icon 是独立的抽象图形：闭合面板 + 运行脉冲；没有电脑、月亮、Apple Logo 或文字。
- 加入 ownership session：只有 LidKeeper 自己从 `0 → 1` 创建的会话，才允许低电量、计时、热状态或 Low Power Mode 自动关闭。
- 加入持续运行的用户级 watchdog；它用 IOKit 观察 SleepDisabled 并维护带 monotonic heartbeat 的 generation ledger。watchdog 只发布健康证明，不在应用 crash / Force Quit 后写 `pmset 0`，因此失联时宁可保留当前全局状态，也不可能因 ABA/TOCTOU 误关外部程序的状态。
- ownership-based 自动关闭和安全退出在写入前会向 watchdog 发起一次本地 Unix socket health challenge；socket 只接受 `health` 读取请求、权限为 `0600`，实时返回 observer ID/generation/boot/state/heartbeat，任何 ledger 写失败或 observer 失效都会让 challenge 立即失败。
- 心跳、自动关闭和重试退避同时记录 boot-scoped monotonic uptime；系统手动改时间或 NTP 校时不会改变安全判定。
- 低电量保护、自动关闭计时、热状态保护、系统 Low Power Mode 保护和登录时启动均可配置。
- 普通手动切换仍可在没有无人值守权限时请求一次系统管理员授权；不会保存密码。

## 构建

当前环境可以使用 Swift 6 / Xcode Command Line Tools 构建 Apple Silicon 版本，不要求完整 Xcode：

```bash
chmod +x scripts/build-app.sh
./scripts/build-app.sh
```

产物：

```text
outputs/LidKeeper.app
```

构建脚本会：

1. 生成 1024×1024 master 及完整 `.iconset` 尺寸。
2. 使用 `iconutil` 生成 `AppIcon.icns`。
3. 构建 `LidKeeperApp` 和 `LidKeeperWatchdog`。
4. 把图标、Info.plist、watchdog 和两个可执行文件放入实际 `.app` bundle。

当前没有完整 Xcode / Icon Composer CLI，因此没有伪装成 Icon Composer 分层工程；本版本采用 Apple 文档允许的 `.icns` fallback，并实际复制到 bundle 的 `Contents/Resources/AppIcon.icns`。后续有完整 Xcode 时可以把同一视觉语言迁移到 Icon Composer 分层资源。

## 测试

执行核心非 UI 自测试：

```bash
swift run -c debug LidKeeperCoreSelfTest
```

测试覆盖 ownership、外部 SleepDisabled、低电量、无人值守权限缺失、热状态、Low Power Mode、timer、retry backoff、observer heartbeat、watchdog IPC liveness challenge，以及真实 IOKit 的 SleepDisabled / 电池读取。若已安装严格 sudoers，可额外运行真实 transition integration test：

```bash
LIDKEEPER_RUN_POWER_INTEGRATION=1 swift run -c debug LidKeeperCoreSelfTest
```

该可选测试会执行并恢复一次 `SleepDisabled` 的双向变化；未安装权限时只会安全跳过，不会弹认证。

## 无人值守保护

如果希望 LidKeeper 在 App 仍运行、Mac 合盖并离开后，让低电量 / 热状态 / timer 保护无需输入密码，必须显式安装严格的规则和 watchdog：

```bash
./scripts/install-unattended-protection.sh outputs/LidKeeper.app
```

它只安装以下两条固定 sudoers 权限，供 App 在自身仍运行且观测证明新鲜时使用：

```text
/usr/bin/pmset -a disablesleep 0
/usr/bin/pmset -a disablesleep 1
```

不允许任意参数、shell wrapper 或任意 root 命令。脚本会用 `visudo` 校验规则，并安装一个 `KeepAlive` 用户级 `LaunchAgent`，让 watchdog 持续运行并在自身内部进行低频观察。该过程不会修改当前 `SleepDisabled` 状态。

卸载：

```bash
./scripts/uninstall-unattended-protection.sh
```

如果应用放在 `/Applications`，请用实际路径安装，并保持应用位置不变，否则 LaunchAgent 里的 watchdog 路径会失效。

## ownership 与 fail-safe

开启成功后，LidKeeper 会保存一个权限为 `0600` 的 session 文件：

```text
~/Library/Application Support/LidKeeper/owned-session.json
```

session 记录前置状态、随机 ownership token、当前 boot identity、watchdog observer ID/generation、墙上时钟显示时间、boot-scoped monotonic 启动/心跳/自动关闭时间。watchdog 同时保存权限为 `0600` 的 observation ledger：

```text
~/Library/Application Support/LidKeeper/sleep-observation.json
```

每次观察到真实的 SleepDisabled 状态变化，generation 增加；watchdog 每秒更新一次 boot-scoped monotonic heartbeat。watchdog 重启会生成新的 observer ID，使旧 session 自动失去连续 observation 资格。App 在任何无人值守 `pmset 0` 或安全退出写入前，还必须通过 `watchdog.sock` 的实时 health challenge；旧 JSON heartbeat 本身不能单独授权写入。

启动或刷新时：

- `SleepDisabled = 0`：清除自己的 session。
- `SleepDisabled = 1` 且没有自己的 session：显示“外部启用”，自动保护不会关闭它。
- 有自己的 session 且心跳新鲜：显示“LidKeeper 已拥有”。
- session 的 boot identity 与当前启动不一致：清除旧 sentinel，并把当前状态视为外部状态。
- 心跳超过 90 秒：显示“会话失联”；watchdog 不会因为失联而写 `pmset 0`。
- 如果 watchdog 重启、ledger 无法读写、状态观察失败、状态曾离开预期值、monotonic heartbeat 过期/无效，或者 session 没有 observation proof，App 会拒绝无人值守写入，watchdog 会放弃当前 observation；系统全局状态保持不变。这是为了避免用旧 sentinel 误关闭外部程序刚刚重新建立的状态。

退出菜单有两个明确选项：

- “安全退出”：只有 ownership proof 仍新鲜的会话才会恢复正常睡眠并验证 live state；stale 会话只放弃 sentinel 并保留系统状态。
- “保持状态并退出”：清除 ownership，让全局状态继续保持，但同时失去保护；这是显式危险操作。

当界面显示“外部启用”或“会话失联”时，关闭按钮会先显示“关闭全局 SleepDisabled？”确认框；这属于用户明确要求的全局强制操作，不再伪装成安全 ownership 恢复。

由于 macOS 的 `SleepDisabled` 是全局布尔值，没有公开的“哪个进程拥有它”字段，应用无法从系统读取一个绝对的 owner token。即使连续观察成立，最终从 `true` 写回 `false` 仍没有 compare-and-swap；因此本版本选择强 fail-closed 语义：当前 boot identity + 随机 token + IOKit generation/heartbeat 只能授权**运行中的 App**执行低电量、计时或热保护，watchdog 在 crash、Force Quit、观察失败或状态不确定时绝不自动写 `pmset 0`，保留系统状态等待用户明确操作。

## 准确的行为说明

`SleepDisabled` 是系统级设置，不只是“合盖不睡眠”的应用局部开关，也不等同于普通 `caffeinate`。开启后系统不会正常进入 sleep；屏幕可以关闭，但后台任务仍可能继续运行。不要把高负载运行中的合盖 Mac 放进包内，以免发热和耗尽电量。

## 权限与签名边界

本地 ad-hoc / unsigned 构建：

- 手动切换可通过系统管理员授权运行固定 `pmset`。
- `SMAppService.mainApp` 登录项注册可能需要用户在系统设置中批准，且签名状态会影响结果。
- 无人值守保护使用显式 sudoers 安装脚本；不会偷偷安装宽泛 root helper。

正式 Developer ID / notarized 构建可以进一步把 watchdog 纳入正式安装器，并按 Apple 的 ServiceManagement 签名要求交付；本版本不把 watchdog 做成任意 root helper。
