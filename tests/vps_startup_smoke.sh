#!/usr/bin/env bash
# Определение Mageia и постоянный отказ от предложения 3x-ui на VPS.
set -eu
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

sed -n '/^z2r_detect_platform() {/,/^}/p' "$REPO_DIR/lib/config.sh" |
  sed -e 's|/etc/os-release|./os-release|g' -e 's|/usr/lib/os-release|./usr-os-release|g' > detect_platform.sh
sed -n '/^detect_os() {/,/^}/p' "$REPO_DIR/z2r.sh" > detect_os.sh
sed -n '/^get_panel() {/,/^}/p' "$REPO_DIR/z2r.sh" > get_panel.sh
. ./detect_platform.sh
. ./detect_os.sh
. ./get_panel.sh

hardware="" yellow="" plain=""
ZATOR_ROOT="$WORK/zator"
read() {
  printf '%s\n' "$3" >> prompts
  builtin read -r "${@: -1}"
}

printf 'ID=mageia\nID_LIKE=mandriva\n' > os-release
detected="$(detect_os </dev/null; printf '%s\n' "$OSystem")"
[[ "$detected" == *$'\nVPS' ]]
[ ! -e prompts ]

# Enter пропускает предложение один раз, 9 сохраняет выбор между запусками.
(get_panel <<< '')
(get_panel <<< '9')
[ "$(wc -l < prompts)" -eq 2 ]
grep -qF '9 — нет и больше не спрашивать' prompts
[ -f "$ZATOR_ROOT/.skip-tunnel-install-prompt" ]
rm prompts
(get_panel </dev/null)
[ ! -e prompts ]
echo 'VPS startup smoke ok'
