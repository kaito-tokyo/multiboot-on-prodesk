# Shared target checks for the Linux installers.
verify_target_mount() {
  local expected actual
  expected=$(lsblk -dnr -o MAJ:MIN -- "$DEV") || return 1
  actual=$(findmnt -rn -o MAJ:MIN --mountpoint "$M") || return 1
  if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
    printf 'Refusing to use %s: its mount is not the selected LV %s\n' "$M" "$DEV" >&2
    return 1
  fi
}

mount_target() {
  mkdir -p "$M"
  if mountpoint -q "$M"; then
    verify_target_mount
  else
    mount "$DEV" "$M"
  fi
}

read_target_account() {
  local account name password gecos shell
  account=$("$1" getent passwd "$USERNAME") || return 1
  IFS=: read -r name password TARGET_UID TARGET_GID gecos TARGET_HOME shell <<< "$account"
  [[ "$name" == "$USERNAME" && "$TARGET_UID" =~ ^[0-9]+$ && "$TARGET_GID" =~ ^[0-9]+$ && "$TARGET_HOME" == /* ]] \
    || { printf 'Invalid account record for %s\n' "$USERNAME" >&2; return 1; }
  TARGET_HOME="$M$TARGET_HOME"
}
