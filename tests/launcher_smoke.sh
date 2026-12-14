#!/usr/bin/env bash
# Real launcher and deploy.sh, local release fixtures, no router or Internet writes.
# Usage: SMOKE_DIST=/path/to/dist bash tests/launcher_smoke.sh [old-launcher-file]
set -euo pipefail
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
old=${1:-}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [ -z "${SMOKE_DIST:-}" ]; then
  SMOKE_DIST=$work/dist
  # node под MSYS понимает только нативные пути: /tmp/... превращается в корень диска
  dist_out="$SMOKE_DIST"
  command -v cygpath >/dev/null 2>&1 && dist_out="$(cygpath -w "$SMOKE_DIST")"
  (cd "$repo/webui-src" && node scripts/pack-zator-tar.mjs --version=launcher-smoke --out "$dist_out") >/dev/null
fi
export REPO_FIXTURE=$repo RELEASE_FIXTURE=$SMOKE_DIST
export LAUNCHER_FIXTURE=$repo/zator NET_LOG=$work/net.log
export Z2R_RELEASES_URL=https://releases.invalid/download Z2R_NO_EXEC=1
legacy=https://raw.githubusercontent.com/AloofLibra/z4r/z2r/z2r
canonical=https://raw.githubusercontent.com/AloofLibra/zator/zator/zator
mkdir "$work/mock"
cat > "$work/mock/nslookup" <<'EOF'
#!/bin/sh
printf '%s\n' dns >> "$NET_LOG"
printf '%s\n' 'Address: 192.0.2.1'
EOF
cat > "$work/mock/curl" <<'EOF'
#!/bin/sh
out=/dev/stdout
code=0
url=''
while [ "$#" -gt 0 ]; do
  case $1 in
    -o) out=$2; shift ;;
    -w) code=1; shift ;;
    https://*) url=$1 ;;
  esac
  shift
done
printf '%s\n' "$url" >> "$NET_LOG"
case "$url" in
  https://raw.githubusercontent.com/) exit 0 ;;
  */latest.json|*/zator-*.tar.gz|*/zator-*.sha256) cp "$RELEASE_FIXTURE/${url##*/}" "$out" ;;
  */zator|https://raw.githubusercontent.com/AloofLibra/z4r/z2r/z2r|https://override.invalid/launcher) cp "$LAUNCHER_FIXTURE" "$out" ;;
  */contents* ) printf '[]\n' > "$out" ;;
  */z2r.sh) cp "$REPO_FIXTURE/z2r.sh" "$out" ;;
  */lib/*) cp "$REPO_FIXTURE/lib/${url##*/}" "$out" ;;
  */orchestra/*) cp "$REPO_FIXTURE/orchestra/${url##*/}" "$out" || exit 22 ;;
  *) printf 'Unexpected URL: %s\n' "$url" >&2; exit 97 ;;
esac
[ "$code" != 1 ] || printf 200
EOF
chmod +x "$work/mock/"*
base_path=$PATH
setup() {
  export Z2R_INSTALL_DIR=$work/$1/opt Z2R_BIN_PATH=$work/$1/bin/z2r Z2R_ZAPRET2_ROOT=$work/$1/opt/zapret2
  mkdir -p "$Z2R_INSTALL_DIR" "${Z2R_BIN_PATH%/*}"
  export PATH="${Z2R_BIN_PATH%/*}:$work/mock:$base_path"
  conf=$Z2R_INSTALL_DIR/z2r.conf
  version=$Z2R_INSTALL_DIR/zator/extra_strats/cache/deploy/version.env
  : > "$NET_LOG"
}
check_alias() {
  if [ -L "$Z2R_BIN_PATH" ]; then
    test "$(readlink "$Z2R_BIN_PATH")" = zator
    cmp "$Z2R_BIN_PATH" "${Z2R_BIN_PATH%/*}/zator"
  else
    # ФС без симлинков (MSYS/git-bash): z2r — обёртка на соседний zator.
    # Строгая проверка симлинка и диспетчеризации — в WSL/Linux-прогоне.
    test -x "$Z2R_BIN_PATH"
  fi
}

setup clean
sh "$LAUNCHER_FIXTURE" --variant=core
check_alias
cmp "$repo/z2r.sh" "$Z2R_INSTALL_DIR/z2r.sh"
test -r "$Z2R_INSTALL_DIR/zator/z2r_lib/tui.sh"
grep -qx 'TRACKING="latest"' "$version"
echo 'fresh tar installation: ok'

# Use the actual pre-move launcher when supplied. Its self-update fetches
# the exact candidate by the old URL, then executes the installed file.
if [ -n "$old" ]; then
  rm "$Z2R_BIN_PATH" "${Z2R_BIN_PATH%/*}/zator"
  sed 's/\r$//' "$old" > "$Z2R_BIN_PATH"; chmod 755 "$Z2R_BIN_PATH"
else
  rm "$Z2R_BIN_PATH"; cp "$LAUNCHER_FIXTURE" "$Z2R_BIN_PATH"; chmod 755 "$Z2R_BIN_PATH"
fi
printf 'INSTALLER_URL=%s\nAUTOUPDATE=off\nCHANNEL=beta\nDEPLOY_VARIANT=core\nUSER_NOTE=keep me\n' "$legacy" > "$conf"
sed 's/^TRACKING=.*/TRACKING="pinned"/' "$version" > "$work/pin"
cp "$work/pin" "$version"
sed "s|$legacy|$canonical|" "$conf" > "$work/expected-conf"
: > "$NET_LOG"
sh "$Z2R_BIN_PATH"
check_alias
cmp "$conf" "$work/expected-conf"
cmp "$version" "$work/pin"
if [ -n "$old" ]; then grep -Fxq "$legacy" "$NET_LOG"; fi
grep -Fxq "$canonical" "$NET_LOG"
{ cat "$repo/zator"; printf '\n# second version fixture\n'; } > "$work/new"
LAUNCHER_FIXTURE="$work/new" "${Z2R_BIN_PATH%/*}/zator" check
# Симлинковый z2r сам отражает обновление zator; обёртка (ФС без симлинков)
# всегда выполняет актуальный zator — проверяем, что обновлён именно он.
if [ -L "$Z2R_BIN_PATH" ]; then
  cmp "$Z2R_BIN_PATH" "$work/new"
else
  cmp "${Z2R_BIN_PATH%/*}/zator" "$work/new"
fi
cmp "$conf" "$work/expected-conf"
cmp "$version" "$work/pin"
echo 'legacy migration and repeat self-update: ok'

# A missing or down network is not probed for TUI. Check argv passthrough
# separately from the real PTY test, which covers the complete core.
printf '#!/bin/bash\nfor arg; do printf "<%%s>\\n" "$arg"; done\n' > "$Z2R_INSTALL_DIR/z2r.sh"
: > "$NET_LOG"
for cmd in "$Z2R_BIN_PATH" "${Z2R_BIN_PATH%/*}/zator"; do
  [[ $("$cmd" --tui 'a b') == $'<--tui>\n<a b>' ]]
done
test ! -s "$NET_LOG"
echo 'both names dispatch TUI without probing network: ok'

setup fork
fork=https://raw.githubusercontent.com/example/zator/feat/tui
sh "$repo/zator" --variant=core "$fork"
check_alias
grep -Fxq 'BRANCH=feat/tui' "$conf"
"$Z2R_BIN_PATH" check
grep -Fxq "$fork/zator" "$NET_LOG"
printf 'RAW_URL=%s\nINSTALLER_URL=https://override.invalid/launcher\nAUTOUPDATE=off\n' "$fork" > "$conf"
cp "$conf" "$work/fork.conf"
"$Z2R_BIN_PATH" check
grep -Fxq 'https://override.invalid/launcher' "$NET_LOG"
cmp "$conf" "$work/fork.conf"
echo 'fork and explicit URL: ok'

setup raw
sh "$repo/zator" -raw-update
cmp "$repo/lib/tui.sh" "$Z2R_INSTALL_DIR/zator/z2r_lib/tui.sh"
cmp "$repo/z2r.sh" "$Z2R_INSTALL_DIR/z2r.sh"
echo 'raw fallback: ok'

setup conflict
foreign=${Z2R_BIN_PATH%/*}/zator
# Фиктивный «чужой» zator. Shebang-скрипт, а не ELF: в MSYS/git-bash sh'овский
# `command -v` находит по PATH только исполняемые (или shebang-) файлы, и NTFS
# не даёт выставить unix exec-bit; Linux находит оба варианта (chmod ниже).
printf '#!/bin/sh\n# foreign zator fixture\nexit 0\n' > "$foreign"
chmod 751 "$foreign"
cp -p "$foreign" "$work/foreign"
Z2R_LAUNCHER_INSTALL_ONLY=1 sh "$repo/zator"
cmp "$foreign" "$work/foreign"
# Точные биты режима осмысленны только на ФС, где chmod/stat работают по-Unix
# (Linux). Под MSYS/NTFS режимы эмулируются и не сохраняются побитово, там
# проверка сводится к сохранности содержимого (cmp выше). Проба в том же
# каталоге, что и foreign, чтобы не гадать о файловой системе.
probe_mode="${Z2R_BIN_PATH%/*}/.mode_probe"
: > "$probe_mode"
chmod 751 "$probe_mode" 2>/dev/null
if [ "$(stat -c %a "$probe_mode" 2>/dev/null)" = 751 ]; then
  test "$(stat -c %a "$foreign")" = 751
fi
rm -f "$probe_mode"
test ! -L "$Z2R_BIN_PATH"
cmp "$Z2R_BIN_PATH" "$repo/zator"
# Also leave a foreign zator earlier in PATH unshadowed.
setup external
mkdir "$work/foreign-bin"
cp -p "$work/foreign" "$work/foreign-bin/zator"
PATH="$work/foreign-bin:$PATH" Z2R_LAUNCHER_INSTALL_ONLY=1 sh "$repo/zator"
test ! -e "${Z2R_BIN_PATH%/*}/zator"
cmp "$work/foreign-bin/zator" "$work/foreign"
echo 'local and PATH command conflicts: ok'

setup wrapper
printf '%s\n' '#!/bin/sh' 'case "${1:-}" in' \
  '  --tui) exec bash /opt/z2r.sh "$@" ;;' '  *) exec z2r "$@" ;;' 'esac' > "${Z2R_BIN_PATH%/*}/zator"
chmod 755 "${Z2R_BIN_PATH%/*}/zator"
Z2R_LAUNCHER_INSTALL_ONLY=1 sh "$repo/zator"
check_alias
if [ -L "$Z2R_BIN_PATH" ]; then
  cmp "$Z2R_BIN_PATH" "$repo/zator"
else
  cmp "${Z2R_BIN_PATH%/*}/zator" "$repo/zator"
fi
echo 'exact old TUI wrapper replaced: ok'
