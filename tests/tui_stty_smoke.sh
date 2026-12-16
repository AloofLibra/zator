#!/usr/bin/env bash
set -euo pipefail
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
source "$repo/lib/tui.sh"
export TUI_HOST_PATH=$PATH

make_mock_stty() {
  printf '#!/bin/sh\nexit 0\n' > "$mockbin/stty"
  chmod +x "$mockbin/stty"
}

# An existing stty must avoid package-manager/network work.
mockbin=$work/existing
mkdir -p "$mockbin"
make_mock_stty
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$TUI_PACKAGE_LOG"\n' > "$mockbin/opkg"
chmod +x "$mockbin/opkg"
export TUI_PACKAGE_LOG=$work/existing.log
PATH=$mockbin tui_ensure_stty
[[ ! -e $TUI_PACKAGE_LOG ]]

# OpenWrt with opkg refreshes stale indexes then installs coreutils-stty.
mockbin=$work/opkg
mkdir -p "$mockbin"
cat > "$mockbin/opkg" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TUI_PACKAGE_LOG"
case "$*" in
  'update') : > "$TUI_UPDATED" ;;
  'install coreutils-stty')
    [ -f "$TUI_UPDATED" ] || exit 1
    printf '#!/bin/sh\nexit 0\n' > "$TUI_MOCKBIN/stty"
    PATH="$TUI_HOST_PATH" chmod +x "$TUI_MOCKBIN/stty"
    ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$mockbin/opkg"
export TUI_PACKAGE_LOG=$work/opkg.log TUI_UPDATED=$work/updated TUI_MOCKBIN=$mockbin
PATH=$mockbin tui_ensure_stty
[[ $(<"$TUI_PACKAGE_LOG") == $'install coreutils-stty\nupdate\ninstall coreutils-stty' ]]

# OpenWrt with apk updates package indexes and installs the same applet.
mockbin=$work/apk
mkdir -p "$mockbin"
cat > "$mockbin/apk" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$TUI_PACKAGE_LOG"
[ "$*" = '-U add coreutils-stty' ] || exit 2
printf '#!/bin/sh\nexit 0\n' > "$TUI_MOCKBIN/stty"
PATH="$TUI_HOST_PATH" chmod +x "$TUI_MOCKBIN/stty"
EOF
chmod +x "$mockbin/apk"
export TUI_PACKAGE_LOG=$work/apk.log TUI_MOCKBIN=$mockbin
PATH=$mockbin tui_ensure_stty
[[ $(<"$TUI_PACKAGE_LOG") == '-U add coreutils-stty' ]]

# Debian-family systems provide stty from coreutils via apt-get.
mockbin=$work/apt
mkdir -p "$mockbin"
cat > "$mockbin/apt-get" <<'EOF'
#!/bin/sh
printf '%s|%s\n' "$DEBIAN_FRONTEND" "$*" >> "$TUI_PACKAGE_LOG"
case "$*" in
  update) : ;;
  'install -y coreutils')
    printf '#!/bin/sh\nexit 0\n' > "$TUI_MOCKBIN/stty"
    PATH="$TUI_HOST_PATH" chmod +x "$TUI_MOCKBIN/stty"
    ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$mockbin/apt-get"
export TUI_PACKAGE_LOG=$work/apt.log TUI_MOCKBIN=$mockbin
PATH=$mockbin tui_ensure_stty
[[ $(<"$TUI_PACKAGE_LOG") == $'noninteractive|update\nnoninteractive|install -y coreutils' ]]

echo 'tui stty smoke ok'
