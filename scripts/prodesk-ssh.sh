# Sourced by the Mac-side scripts prodesk-switch and prodesk-display: SSH to whichever OS the ProDesk runs now.
# The running OS is found by host key: every OS has its own Host in ~/.ssh/config (same IP, its own known_hosts), so
# only the running one accepts the connection.
#   prodesk_find        sets $PRODESK_HOST (ssh host) and $PRODESK_OS (windows, ubuntu, trixie, ...), or fails
#   prodesk_ssh <cmd>   runs a remote command on $PRODESK_HOST
#   prodesk_ps <cmd>    runs a PowerShell command on Windows (UTF-8 output); use single quotes inside <cmd>
# shellcheck shell=bash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH

PRODESK_SSH_PREFIX=${PRODESK_SSH_PREFIX:-prodesk}
PRODESK_LINUX_HOSTS=()
for prodesk_os in ubuntu trixie forky fedora arch; do
  PRODESK_LINUX_HOSTS+=("$PRODESK_SSH_PREFIX-$prodesk_os")
done
unset prodesk_os
PRODESK_WINDOWS_HOST=${PRODESK_WINDOWS_HOST:-$PRODESK_SSH_PREFIX}
PRODESK_WS_WIN=${PRODESK_WS_WIN:-'Syncthing\Workspaces\multiboot-on-prodesk'}  # relative to Windows $HOME
PRODESK_WS_WIN=${PRODESK_WS_WIN//\'/\'\'}  # escape a single quote in a PowerShell literal
PRODESK_SSH=(ssh -o BatchMode=yes -o ConnectTimeout=4 -o ConnectionAttempts=1
             -o ServerAliveInterval=2 -o ServerAliveCountMax=2)

prodesk_find() {
  local h
  PRODESK_HOST=; PRODESK_OS=
  for h in "$PRODESK_WINDOWS_HOST" "${PRODESK_LINUX_HOSTS[@]}"; do
    if "${PRODESK_SSH[@]}" "$h" exit 0 >/dev/null 2>&1; then PRODESK_HOST=$h; break; fi
  done
  [ -n "$PRODESK_HOST" ] || { echo "ProDesk に SSH で接続できません（電源オフ、または起動途中）"; return 1; }
  PRODESK_OS=${PRODESK_HOST#"$PRODESK_SSH_PREFIX"-}; [ "$PRODESK_HOST" = "$PRODESK_WINDOWS_HOST" ] && PRODESK_OS=windows
  echo "いま動いている OS: $PRODESK_OS"
}

prodesk_ssh() { "${PRODESK_SSH[@]}" "$PRODESK_HOST" "$@"; }

prodesk_ps() {
  prodesk_ssh "powershell -NoProfile -ExecutionPolicy Bypass -Command \"[Console]::OutputEncoding=[Text.Encoding]::UTF8; $1\""
}
