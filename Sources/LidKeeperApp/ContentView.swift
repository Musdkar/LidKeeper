import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            primaryAction
            systemStatus
            protectionSection
            differenceNote
            footer
        }
        .padding(18)
        .frame(width: 390)
        .alert("保持系统状态并退出？", isPresented: $model.showKeepStateWarning) {
            Button("保持并退出", role: .destructive) {
                Task { await model.quit(keepingSystemState: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("SleepDisabled 是全局设置。退出后 LidKeeper 将不再提供低电量、计时和热保护；系统可能继续保持唤醒。")
        }
        .alert("关闭全局 SleepDisabled？", isPresented: $model.showForceCloseWarning) {
            Button("关闭全局状态", role: .destructive) {
                Task { await model.confirmForceClose() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前状态无法证明一定由 LidKeeper 独占。关闭会影响整个 macOS，并可能中断其他程序依赖的合盖运行；只有明确确认后才执行。")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: model.status.symbolName)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(statusColor)
                .frame(width: 36)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(model.status.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(model.status.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if model.isBusy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在处理")
            }
        }
    }

    private var primaryAction: some View {
        Group {
            if model.status == .unavailable {
                Button {
                    Task { await model.refreshNow() }
                } label: {
                    Label("重新检查状态", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
            } else {
                Button {
                    model.requestToggle()
                } label: {
                    Label(actionTitle, systemImage: actionSymbol)
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.isBusy || model.status == .checking)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private var systemStatus: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("实时系统状态")
                .font(.subheadline.weight(.semibold))

            statusRow(
                symbol: model.status.symbolName,
                title: "SleepDisabled",
                value: sleepDisabledValue,
                valueColor: statusColor
            )

            statusRow(
                symbol: "battery.75",
                title: "电源",
                value: model.battery.summary,
                valueColor: .secondary
            )

            statusRow(
                symbol: "thermometer.medium",
                title: "热状态",
                value: model.thermalSummary,
                valueColor: thermalColor
            )

            if model.lowPowerModeEnabled {
                statusRow(
                    symbol: "battery.100.bolt",
                    title: "系统低电量模式",
                    value: "已开启",
                    valueColor: .orange
                )
            }

            if let batteryReadError = model.batteryReadError {
                Text("电池读取暂不可用：\(batteryReadError)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private var protectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自动保护")
                .font(.subheadline.weight(.semibold))

            Toggle(isOn: $model.lowPowerProtectionEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("低电量保护")
                    Text("电池供电低于阈值时自动恢复正常睡眠")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            if model.lowPowerProtectionEnabled {
                HStack(spacing: 10) {
                    Text("阈值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(model.lowPowerThreshold) },
                            set: { model.lowPowerThreshold = Int($0.rounded()) }
                        ),
                        in: 5...50,
                        step: 5
                    )
                    Text("\(model.lowPowerThreshold)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }

            Toggle(isOn: $model.thermalProtectionEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("热状态保护")
                    Text("进入严重或临界状态时自动恢复正常睡眠")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Toggle(isOn: $model.lowPowerModeProtectionEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("系统低电量模式保护")
                    Text("macOS 进入 Low Power Mode 时自动关闭")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            HStack {
                Label("自动关闭", systemImage: "timer")
                    .font(.subheadline)
                Spacer(minLength: 8)
                Picker("自动关闭", selection: $model.autoOffMinutes) {
                    Text("永不").tag(0)
                    Text("30 分钟").tag(30)
                    Text("1 小时").tag(60)
                    Text("2 小时").tag(120)
                    Text("4 小时").tag(240)
                    Text("8 小时").tag(480)
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(model.autoOffSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            statusRow(
                symbol: model.unattendedProtectionAvailable ? "checkmark.shield" : "lock.shield",
                title: "无人值守保护",
                value: model.unattendedProtectionAvailable ? "已安装" : "未安装",
                valueColor: model.unattendedProtectionAvailable ? .green : .secondary
            )

            if !model.unattendedProtectionAvailable {
                Text("要让合盖后低电量、热状态和计时保护无需人工认证，请先运行项目中的 install-unattended-protection.sh。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle(isOn: Binding(
                get: { model.launchAtLoginEnabled },
                set: { model.setLaunchAtLogin($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("登录时启动")
                    Text("让状态检测和 watchdog 在登录后继续工作")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
        }
    }

    private var differenceNote: some View {
        Label {
            Text("这是系统级 SleepDisabled，不是普通 caffeinate；它影响整个 macOS，合盖后的任务会继续运行。高负载运行中的 Mac 不要放进包内。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = model.message {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(model.status == .staleOwned ? "放弃会话并退出" : "安全退出") {
                    if model.status == .staleOwned {
                        // Ownership is no longer proven. Require the same
                        // explicit keep-state warning used for abandonment;
                        // the stale path must never silently write pmset 0.
                        model.showKeepStateWarning = true
                    } else {
                        Task { await model.quit(keepingSystemState: false) }
                    }
                }
                .buttonStyle(.borderless)
                .disabled(model.isBusy)

                Button("保持状态并退出") {
                    model.showKeepStateWarning = true
                }
                .buttonStyle(.borderless)
                .disabled(model.isBusy)

                Spacer(minLength: 6)

                Button {
                    Task { await model.refreshNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("立即检查 SleepDisabled 状态")
                .accessibilityLabel("立即检查状态")
            }

            Text("切换时使用 macOS 系统授权；支持 Touch ID 时可直接认证，应用不会保存密码。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func statusRow(
        symbol: String,
        title: String,
        value: String,
        valueColor: Color
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
    }

    private var actionTitle: String {
        model.status.isSleepDisabled ? "关闭系统级合盖运行" : "开启系统级合盖运行"
    }

    private var actionSymbol: String {
        model.status.isSleepDisabled ? "moon.fill" : "sun.max.fill"
    }

    private var sleepDisabledValue: String {
        switch model.status {
        case .enabledOwned:
            return "1 · LidKeeper 已拥有"
        case .enabledExternal:
            return "1 · 外部启用"
        case .staleOwned:
            return "1 · 会话失联"
        case .disabled:
            return "0 · 系统允许睡眠"
        case .checking:
            return "检查中"
        case .unavailable:
            return "未知"
        }
    }

    private var statusColor: Color {
        switch model.status {
        case .enabledOwned:
            return .green
        case .enabledExternal, .staleOwned:
            return .orange
        case .disabled:
            return .secondary
        case .checking:
            return .blue
        case .unavailable:
            return .red
        }
    }

    private var thermalColor: Color {
        switch model.thermalState {
        case .nominal:
            return .secondary
        case .fair:
            return .yellow
        case .serious, .critical:
            return .orange
        @unknown default:
            return .secondary
        }
    }
}

struct MenuBarStatusLabel: View {
    let status: SleepStatus

    var body: some View {
        Image(systemName: status.symbolName)
            .accessibilityLabel(status.menuBarTitle)
            .help(status.title)
    }
}
