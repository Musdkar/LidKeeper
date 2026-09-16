#!/bin/zsh
set -euo pipefail
umask 077

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="${1:-$PROJECT_ROOT/outputs/LidKeeper.app}"
if [[ "$APP_PATH" != /* ]]; then
    APP_PATH="$PROJECT_ROOT/$APP_PATH"
fi
APP_PATH="$(cd "$APP_PATH" && pwd)"
WATCHDOG_PATH="$APP_PATH/Contents/MacOS/LidKeeperWatchdog"
TEMPLATE_PATH="$APP_PATH/Contents/Resources/com.kalieri.LidKeeper.watchdog.plist"
POLICY_PATH="/etc/sudoers.d/com.kalieri.LidKeeper"
USER_NAME="$(id -un)"
USER_ID="$(id -u)"
AGENT_DIR="$HOME/Library/LaunchAgents"
AGENT_PATH="$AGENT_DIR/com.kalieri.LidKeeper.watchdog.plist"
TEMP_POLICY="$(mktemp -t lidkeeper-policy.XXXXXX)"

cleanup() {
    /bin/rm -f -- "$TEMP_POLICY"
}
trap cleanup EXIT

if [[ ! -x "$WATCHDOG_PATH" ]]; then
    print -u2 "找不到可执行 watchdog：$WATCHDOG_PATH"
    exit 1
fi
if [[ ! -f "$TEMPLATE_PATH" ]]; then
    print -u2 "找不到 watchdog LaunchAgent 模板：$TEMPLATE_PATH"
    exit 1
fi

# This is intentionally the complete rule. It grants no shell, wrapper, or
# arbitrary-argument access: only the two fixed pmset state transitions.
printf '%s\n' "$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1" > "$TEMP_POLICY"
/usr/sbin/visudo -cf "$TEMP_POLICY"
/usr/bin/sudo /usr/bin/install -o root -g wheel -m 0440 "$TEMP_POLICY" "$POLICY_PATH"
/usr/bin/sudo /usr/sbin/visudo -cf "$POLICY_PATH"

/bin/mkdir -p "$AGENT_DIR"
/usr/bin/install -m 0600 "$TEMPLATE_PATH" "$AGENT_PATH"
/usr/bin/plutil -replace ProgramArguments.0 -string "$WATCHDOG_PATH" "$AGENT_PATH"

/bin/launchctl bootout "gui/$USER_ID" "$AGENT_PATH" >/dev/null 2>&1 || true
/bin/launchctl bootstrap "gui/$USER_ID" "$AGENT_PATH"

print "已安装严格的无人值守保护权限。"
print "规则：$POLICY_PATH"
print "watchdog：$AGENT_PATH"
print "此脚本没有修改当前 SleepDisabled 状态。"
