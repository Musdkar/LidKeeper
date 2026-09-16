#!/bin/zsh
set -euo pipefail
umask 077

POLICY_PATH="/etc/sudoers.d/com.kalieri.LidKeeper"
AGENT_PATH="$HOME/Library/LaunchAgents/com.kalieri.LidKeeper.watchdog.plist"
USER_ID="$(id -u)"

/bin/launchctl bootout "gui/$USER_ID" "$AGENT_PATH" >/dev/null 2>&1 || true
/bin/rm -f -- "$AGENT_PATH"

if [[ -e "$POLICY_PATH" ]]; then
    /usr/bin/sudo /bin/rm -f -- "$POLICY_PATH"
    /usr/bin/sudo /usr/sbin/visudo -c
fi

print "已卸载无人值守保护权限和用户级 watchdog。"
print "此脚本没有修改当前 SleepDisabled 状态；如需恢复，请在 LidKeeper 中关闭或手动执行安全的状态切换。"
