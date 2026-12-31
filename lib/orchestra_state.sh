#!/bin/sh
# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.

ORCH_DIR="${ORCH_DIR:-/opt/zator/extra_strats/cache/orchestra}"
ORCH_LOCK_FILE="${ORCH_LOCK_FILE:-$ORCH_DIR/locked.tsv}"

# Меню, CGI и фоновый прогон — независимые писатели одного locked.tsv.
# PID принадлежит subshell-писателю; живую или старую блокировку без PID не снимаем.
_orch_write_run() (
  if [ "${_ORCH_WRITE_HELD:-0}" = 1 ]; then
    trap - EXIT
    "$@"; return $?
  fi
  local lock="${ORCH_LOCK_FILE}.write-lock" n=0 owner pid
  owner="$lock/owner.${BASHPID:-$$}"
  mkdir -p "$(dirname "$ORCH_LOCK_FILE")" || return 1
  until mkdir "$lock" 2>/dev/null; do
    for pid in "$lock"/owner.*; do
      [ -f "$pid" ] || continue
      pid=${pid##*/owner.}
      case "$pid" in ''|*[!0-9]*) continue ;; esac
      [ ! -d "/proc/$pid" ] || continue
      # Только один конкурент может удалить этот маркер и затем пустой каталог.
      if rm "$lock/owner.$pid" 2>/dev/null; then rmdir "$lock" 2>/dev/null || :; fi
    done
    n=$((n + 1))
    [ "$n" -lt 10 ] || {
      echo "Orchestra: write lock timeout ($lock). Если все тесты и изменения стратегий остановлены, удалите пустой каталог командой rmdir." >&2
      return 1
    }
    sleep 1
  done
  trap 'rm -f "$owner"; rmdir "$lock" 2>/dev/null || true' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  : > "$owner" || return 1
  _ORCH_WRITE_HELD=1
  "$@"
)

orch_scoped_locks_migrate() { _orch_write_run _orch_scoped_locks_migrate "$@"; }
orch_scoped_locked_set() { _orch_write_run _orch_scoped_locked_set "$@"; }
orch_scoped_locked_clear() { _orch_write_run _orch_scoped_locked_clear "$@"; }
orch_scoped_locked_rename() { _orch_write_run _orch_scoped_locked_rename "$@"; }

# Базовое чтение блокировки из locked.tsv. $3 — значение по умолчанию.
# Единый awk для orch_locked_get (default "0") и orch_locked_state_get (default "auto").
_orch_locked_read() {
  local profile="$1"
  local proto="$2"
  local default="${3:-0}"
  [ -f "$ORCH_LOCK_FILE" ] || { echo "$default"; return; }
  awk -v pr="$profile" -v p="$proto" -v d="$default" 'BEGIN{FS="\t"}{
    if ($1==pr && $2==p && NF>=3) {print $3; found=1; exit}
    if ($1==pr && NF==2 && p=="tls") {print $2; found=1; exit}
  } END{if (!found) print d}' "$ORCH_LOCK_FILE"
}

orch_locked_state_get() {
  local scope="${ORCH_ACTIVE_SCOPE:-default}" file v
  if [ "$scope" = default ]; then
    _orch_locked_read "$1" "$2" "auto"
    return 0
  fi
  file="$(_orch_scope_lock_file "$scope")" || { printf 'auto\n'; return 0; }
  if [ ! -f "$file" ]; then
    printf 'auto\n'
    return 0
  fi
  v="$(awk -F '\t' -v pr="$1" -v po="$2" '$1==pr && $2==po {print $3; exit}' "$file")"
  if [ -n "$v" ]; then
    printf '%s\n' "$v"
  else
    printf 'auto\n'
  fi
}

# Scoped locks retain legacy three-column rows for default and use
# scope/profile/proto/strategy rows for mark:<decimal> client scopes.
_orch_scope_basic_validate() {
  local scope="${1:-}"
  case "$scope" in *$'\t'*|*$'\n'*) return 1 ;; esac
  printf '%s' "$scope" | grep -Eq '^(default|mark:[0-9]+)$'
}

# Per-mark lock-файлы: $ORCH_DIR/scopes/mark_N.tsv, строки — profile<TAB>proto<TAB>strategy.
# Один mark — один файл: клиента можно бекапить/удалять целиком, файл читается сам
# по себе. default-локи остаются в locked.tsv (легаси-формат 2/3 колонки).
_orch_scopes_dir() {
  printf '%s\n' "${ORCH_DIR}/scopes"
}

_orch_scope_lock_file() {
  local n="${1#mark:}"
  printf '%s' "$n" | grep -Eq '^[1-9][0-9]*$' || return 1
  printf '%s\n' "$(_orch_scopes_dir)/mark_${n}.tsv"
}

# Разовая миграция старого формата: 4-колоночные mark: строки из locked.tsv
# переезжают в per-mark файлы. Идемпотентна; Lua до сих пор читает и старый
# формат, так что непромигрированные установки продолжают работать.
_orch_scoped_locks_migrate() {
  local f="${ORCH_LOCK_FILE}" dir tmp
  [ -f "$f" ] || return 0
  awk -F '\t' 'NF>=4 && $1 ~ /^mark:[1-9][0-9]*$/ {m=1} END {exit !m}' "$f" || return 0
  dir="$(_orch_scopes_dir)"
  mkdir -p "$dir" || return 1
  awk -F '\t' 'NF>=4 && $1 ~ /^mark:[1-9][0-9]*$/ {print substr($1,6) "\t" $2 "\t" $3 "\t" $4}' "$f" \
    | while IFS="$(printf '\t')" read -r n pr po st; do
        [ -n "$n" ] || continue
        printf '%s\t%s\t%s\n' "$pr" "$po" "$st" >> "$dir/mark_${n}.tsv"
      done
  tmp="${f}.migrate.$$"
  awk -F '\t' '!(NF>=4 && $1 ~ /^mark:[1-9][0-9]*$/)' "$f" > "$tmp" \
    && mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
  return 0
}

orch_scoped_locked_get() {
  local scope="${1:-}" profile="${2:-}" proto="${3:-}" file
  _orch_scope_basic_validate "$scope" || return 2
  [ -n "$profile" ] && [ -n "$proto" ] || return 2
  if [ "$scope" != default ]; then
    orch_scoped_locks_migrate
    file="$(_orch_scope_lock_file "$scope")" || return 2
    if [ -f "$file" ]; then
      awk -F '\t' -v pr="$profile" -v po="$proto" '$1==pr && $2==po {print $3; exit}' "$file"
    else
      printf '0\n'
    fi
    return 0
  fi
  [ -f "$ORCH_LOCK_FILE" ] || { printf '0\n'; return 0; }
  awk -F '\t' -v pr="$profile" -v po="$proto" '
    $1==pr && $2==po && NF==3 {print $3; found=1; exit}
    po=="tls" && $1==pr && NF==2 {print $2; found=1; exit}
    END {if (!found) print "0"}
  ' "$ORCH_LOCK_FILE"
}

_orch_scoped_locked_set() {
  local scope="${1:-}" profile="${2:-}" proto="${3:-}" strategy="${4:-}"
  local file tmp matches
  _orch_scope_basic_validate "$scope" || { echo "Invalid lock scope: $scope" >&2; return 2; }
  if type orch_scope_validate >/dev/null 2>&1; then
    orch_scope_validate "$scope" "$profile" "$proto" "$strategy" || return 2
  else
    [ -n "$profile" ] && [ -n "$proto" ] || return 2
    printf '%s' "$strategy" | grep -Eq '^(auto|clear|0|[1-9][0-9]*)$' || return 2
  fi
  case "$strategy" in auto|clear) orch_scoped_locked_clear "$scope" "$profile" "$proto"; return $? ;; esac
  if [ "$scope" != default ]; then
    orch_scoped_locks_migrate
    file="$(_orch_scope_lock_file "$scope")" || return 2
    mkdir -p "$(_orch_scopes_dir)" || return 1
    [ -f "$file" ] || : > "$file" || return 1
    matches="$(awk -F '\t' -v pr="$profile" -v po="$proto" '$1==pr && $2==po {n++} END {print n+0}' "$file")"
    [ "$matches" -le 1 ] || { echo "Conflicting duplicate lock rows for $scope/$profile/$proto" >&2; return 3; }
    tmp="${file}.tmp.$$"
    awk -F '\t' -v OFS='\t' -v pr="$profile" -v po="$proto" -v st="$strategy" '
      {if ($1==pr && $2==po) {if (!seen) {print pr, po, st; seen=1}; next} print}
      END {if (!seen) print pr, po, st}
    ' "$file" > "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; echo "Unable to update lock file" >&2; return 1; }
    return 0
  fi
  mkdir -p "$(dirname "$ORCH_LOCK_FILE")" || return 1
  [ -f "$ORCH_LOCK_FILE" ] || : > "$ORCH_LOCK_FILE" || return 1
  matches="$(awk -F '\t' -v pr="$profile" -v po="$proto" '((NF==3 && $1==pr && $2==po) || (po=="tls" && NF==2 && $1==pr)) {n++} END {print n+0}' "$ORCH_LOCK_FILE")"
  [ "$matches" -le 1 ] || { echo "Conflicting duplicate lock rows for $scope/$profile/$proto" >&2; return 3; }
  tmp="${ORCH_LOCK_FILE}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v po="$proto" -v st="$strategy" '
    function same() { return (NF==3 && $1==pr && $2==po) || (po=="tls" && NF==2 && $1==pr) }
    {if (same()) {if (!seen) {print pr, po, st; seen=1}; next} print}
    END {if (!seen) print pr, po, st}
  ' "$ORCH_LOCK_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_LOCK_FILE" || { rm -f "$tmp"; echo "Unable to update lock file" >&2; return 1; }
}

_orch_scoped_locked_clear() {
  local scope="${1:-}" profile="${2:-}" proto="${3:-}" file tmp
  _orch_scope_basic_validate "$scope" || return 2
  if type orch_scope_validate >/dev/null 2>&1; then orch_scope_validate "$scope" "$profile" "$proto" clear || return 2; fi
  if [ "$scope" != default ]; then
    orch_scoped_locks_migrate
    file="$(_orch_scope_lock_file "$scope")" || return 2
    [ -f "$file" ] || return 0
    tmp="${file}.tmp.$$"
    awk -F '\t' -v pr="$profile" -v po="$proto" '!($1==pr && $2==po)' "$file" > "$tmp" \
      && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
    # Пустой per-mark файл не оставляем: «клиент целиком» = нет файла.
    [ -s "$file" ] || rm -f "$file"
    return 0
  fi
  [ -f "$ORCH_LOCK_FILE" ] || return 0
  tmp="${ORCH_LOCK_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" -v po="$proto" '!((NF==3 && $1==pr && $2==po) || (po=="tls" && $1==pr && NF==2)) {print}' "$ORCH_LOCK_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_LOCK_FILE" || { rm -f "$tmp"; return 1; }
}

# Explain where an effective lock came from for CLI/WebUI diagnostics.
orch_scoped_lock_source() {
  local scope="${1:-default}" profile="${2:-}" proto="${3:-}" file="${ORCH_LOCK_FILE:-}"
  local exact_count default_count
  _orch_scope_basic_validate "$scope" || return 2
  [ -n "$profile" ] && [ -n "$proto" ] || return 2
  if [ "$scope" != default ]; then
    orch_scoped_locks_migrate
    file="$(_orch_scope_lock_file "$scope")" || return 2
    if [ ! -f "$file" ]; then
      exact_count=0
    else
      exact_count="$(awk -F '\t' -v pr="$profile" -v po="$proto" '$1==pr && $2==po {n++} END{print n+0}' "$file")"
    fi
    [ "$exact_count" -gt 1 ] && { printf 'conflict\n'; return 0; }
    [ "$exact_count" -eq 1 ] && { printf 'scoped\n'; return 0; }
    [ -f "$ORCH_LOCK_FILE" ] || { printf 'auto\n'; return 0; }
    default_count="$(awk -F '\t' -v pr="$profile" -v po="$proto" '((NF==3 && $1==pr && $2==po) || (NF==2 && po=="tls" && $1==pr)) {n++} END{print n+0}' "$ORCH_LOCK_FILE")"
    [ "$default_count" -gt 1 ] && printf 'conflict\n' || { [ "$default_count" -eq 1 ] && printf 'default\n' || printf 'auto\n'; }
    return 0
  fi
  [ -f "$file" ] || { printf 'auto\n'; return 0; }
  default_count="$(awk -F '\t' -v pr="$profile" -v po="$proto" '((NF==3 && $1==pr && $2==po) || (NF==2 && po=="tls" && $1==pr)) {n++} END{print n+0}' "$file")"
  [ "$default_count" -gt 1 ] && printf 'conflict\n' || { [ "$default_count" -eq 1 ] && printf 'default\n' || printf 'auto\n'; }
}

orch_scoped_list_scopes() {
  local dir
  printf 'default\n'
  orch_scoped_locks_migrate
  {
    [ -f "$ORCH_LOCK_FILE" ] && awk -F '\t' '$1 ~ /^mark:[1-9][0-9]*$/ {print $1}' "$ORCH_LOCK_FILE"
    dir="$(_orch_scopes_dir)"
    if [ -d "$dir" ]; then
      ls "$dir" 2>/dev/null | sed -n 's/^mark_\([1-9][0-9]*\)\.tsv$/mark:\1/p'
    fi
  } | sort -u
  return 0
}

# CLI-managed client mapping: one canonical row is scope<TAB>IP.
client_scope_map_file() {
  printf '%s\n' "${CLIENT_SCOPE_MAP_FILE:-${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/client_scope.tsv}"
}

client_scope_ip_validate() {
  local ip="$1" part count=0 old_ifs
  if printf '%s\n' "$ip" | grep -Eq '^[0-9]+(\.[0-9]+){3}$'; then
    old_ifs="$IFS"; IFS=.
    read -r -a parts <<EOF
$ip
EOF
    IFS="$old_ifs"
    for part in "${parts[@]}"; do
      [ "$part" -le 255 ] 2>/dev/null || return 1
      count=$((count + 1))
    done
    [ "$count" -eq 4 ]
    return
  fi
  printf '%s\n' "$ip" | grep -Eq '^[0-9A-Fa-f:]+$' && printf '%s\n' "$ip" | grep -q ':'
}

client_scope_mark_validate() {
  local scope="${1:-}" id max
  printf '%s\n' "$scope" | grep -Eq '^mark:[1-9][0-9]*$' || return 1
  id="${scope#mark:}"
  max="$(config_get_var "${ZAPRET2_ROOT:-/opt/zapret2}/config" CLIENT_SCOPE_MARK_MAX 2>/dev/null || printf 255)"
  [ "$id" -le "$max" ] 2>/dev/null
}

client_scope_ip_get() {
  local ip="$1" file="$(client_scope_map_file)"
  [ -f "$file" ] || return 0
  awk -F '\t' -v ip="$ip" '$2==ip {print $1; exit}' "$file"
}

client_scope_ip_set() {
  local ip="$1" scope="$2" file tmp
  client_scope_ip_validate "$ip" || return 2
  client_scope_mark_validate "$scope" || return 2
  file="$(client_scope_map_file)"; tmp="${file}.tmp.$$"
  mkdir -p "$(dirname "$file")" || return 1
  [ -f "$file" ] || : > "$file" || return 1
  awk -F '\t' -v OFS='\t' -v ip="$ip" -v sc="$scope" '$2==ip {if (!seen) {print sc,ip; seen=1}; next} {print} END{if (!seen) print sc,ip}' "$file" > "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
}

client_scope_ip_clear() {
  local ip="$1" file tmp
  client_scope_ip_validate "$ip" || return 2
  file="$(client_scope_map_file)"; tmp="${file}.tmp.$$"
  [ -f "$file" ] || return 0
  awk -F '\t' -v ip="$ip" '$2!=ip' "$file" > "$tmp" && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
}

client_scope_ip_list() {
  local file="$(client_scope_map_file)"
  [ -f "$file" ] || return 0
  awk -F '\t' 'NF>=2 && $1 ~ /^mark:[1-9][0-9]*$/ {print $2 " -> " $1}' "$file"
}

client_scope_ip_add() {
  local ip="$1" scope="$2" enabled
  client_scope_ip_validate "$ip" || return 2
  client_scope_mark_validate "$scope" || return 2
  case "$(client_scope_firewall_script)" in
    *client-scope-iptables.sh)
      printf '%s\n' "$ip" | grep -Eq ':' && { echo "IPv6 mapping requires nftables" >&2; return 2; }
      ;;
  esac
  client_scope_ip_set "$ip" "$scope" || return $?
  enabled="$(config_get_var "${ZAPRET2_ROOT:-/opt/zapret2}/config" CLIENT_SCOPE_ENABLE 2>/dev/null || printf 0)"
  [ "$enabled" = 1 ] || return 0
  client_scope_firewall_reconcile
}

client_scope_ip_remove() {
  local ip="$1"
  client_scope_ip_clear "$ip" || return $?
  # Режим НЕ выключаем автоматически: удаление последнего клиента часто
  # часть переформирования группы. Вопрос о выключении — в визарде удаления.
  client_scope_firewall_reconcile
}

# Следующий свободный mark (2..CLIENT_SCOPE_MARK_MAX), не занятый в маппинге.
# mark:1 зарезервирован под собственный трафик роутера (тесты/автоподбор),
# mark:0 использовать нельзя (0 = «метки нет»). Печатает "mark:N"; 1 если все заняты.
client_scope_next_mark() {
  local max file used id
  max="$(config_get_var "${ZAPRET2_ROOT:-/opt/zapret2}/config" CLIENT_SCOPE_MARK_MAX 2>/dev/null || printf 255)"
  printf '%s' "$max" | grep -Eq '^[1-9][0-9]*$' || max=255
  file="$(client_scope_map_file)"
  used=""
  [ -f "$file" ] && used="$(awk -F '\t' '$1 ~ /^mark:[1-9][0-9]*$/ {print substr($1,6)}' "$file" | sort -n | tr '\n' ' ')"
  id=2
  while [ "$id" -le "$max" ]; do
    case " $used " in
      *" $id "*) id=$((id + 1)) ;;
      *) printf 'mark:%s\n' "$id"; return 0 ;;
    esac
  done
  return 1
}

# Scoped/default lock-строки для одного scope. Печатает "profile<TAB>proto<TAB>strategy".
# default — legacy 3- и 2-колоночные строки из locked.tsv; mark:N — его per-mark файл.
client_scope_scope_locks() {
  local scope="${1:-default}" file
  _orch_scope_basic_validate "$scope" || return 2
  if [ "$scope" = default ]; then
    [ -f "$ORCH_LOCK_FILE" ] || return 0
    awk -F '\t' 'NF==3 {print $1 "\t" $2 "\t" $3} NF==2 {print $1 "\t" "tls" "\t" $2}' "$ORCH_LOCK_FILE"
  else
    orch_scoped_locks_migrate
    file="$(_orch_scope_lock_file "$scope")" || return 2
    [ -f "$file" ] || return 0
    awk -F '\t' 'NF==3 {print $1 "\t" $2 "\t" $3}' "$file"
  fi
}

# Краткая сводка lock для scope в одну строку: "3/tls=7, 5/udp=2" (пусто если нет).
client_scope_lock_summary() {
  local scope="${1:-default}" out line prof proto strat
  out=""
  while IFS="$(printf '\t')" read -r prof proto strat; do
    [ -n "$prof" ] || continue
    [ -n "$out" ] && out="$out, "
    out="${out}${prof}/${proto}=${strat}"
  done <<< "$(client_scope_scope_locks "$scope" 2>/dev/null)"
  printf '%s\n' "$out"
}

# Машиночитаемая сводка по всем scope: "scope<TAB>ip<TAB>lock_summary".
# default — первая строка (ip пустой), далее mark:N в порядке id.
# Один scope может иметь несколько IP — они склеиваются через запятую.
# Mark'и берутся и из маппинга, и из каталога per-mark локов: локи без
# маппинга (клиент удалён, локи оставлены) видны и доступны для чистки.
# Единый источник данных для CLI-таблицы и будущего WebUI.
client_scope_table() {
  local file dir scope ips locks
  file="$(client_scope_map_file)"
  dir="$(_orch_scopes_dir)"
  orch_scoped_locks_migrate
  printf 'default\t\t%s\n' "$(client_scope_lock_summary default)"
  {
    [ -f "$file" ] && awk -F '\t' '$1 ~ /^mark:[1-9][0-9]*$/ {print $1}' "$file"
    if [ -d "$dir" ]; then
      ls "$dir" 2>/dev/null | sed -n 's/^mark_\([1-9][0-9]*\)\.tsv$/mark:\1/p'
    fi
  } | sort -u | sort -t: -k2,2n | while IFS= read -r scope; do
      [ -n "$scope" ] || continue
      ips=""
      if [ -f "$file" ]; then
        # Склейка IP через запятую на чистом awk: paste есть не во всех busybox-сборках.
        ips="$(awk -F '\t' -v sc="$scope" '$1==sc { printf "%s%s", sep, $2; sep="," }' "$file")"
      fi
      locks="$(client_scope_lock_summary "$scope")"
      printf '%s\t%s\t%s\n' "$scope" "$ips" "$locks"
    done
  return 0
}

# Backward-compatible default-scope wrappers. Дефолтные wrapper'ы уважают
# активный scope меню стратегий: пока меню работает в контексте mark:N
# (client scopes включены), подборы и фиксации пишутся в его per-mark файл.
# Во всех остальных контекстах ORCH_ACTIVE_SCOPE не задан → default.
orch_locked_get() { orch_scoped_locked_get "${ORCH_ACTIVE_SCOPE:-default}" "$1" "$2"; }
orch_locked_set() { orch_scoped_locked_set "${ORCH_ACTIVE_SCOPE:-default}" "$1" "$2" "$3"; }
orch_locked_clear() { orch_scoped_locked_clear "${ORCH_ACTIVE_SCOPE:-default}" "$1" "$2"; }

# Удаление лока из всех scope сразу (default + каждый per-mark файл).
# Нужно при удалении домена из списка: стратегия для него могла быть
# назначена разным клиентам.
orch_locked_clear_everywhere() {
  local profile="$1" proto="$2" scope
  orch_scoped_locked_clear default "$profile" "$proto" || true
  orch_scoped_list_scopes | while IFS= read -r scope; do
    if [ "$scope" != default ] && [ -n "$scope" ]; then
      orch_scoped_locked_clear "$scope" "$profile" "$proto" || true
    fi
  done
  return 0
}

# Переименование профиля/домена в lock-файле одного scope с сохранением
# позиции строки. Меняется только первое поле (2/3-колоночные строки).
_orch_scoped_locked_rename() {
  local scope="$1" old="$2" new="$3" file tmp
  _orch_scope_basic_validate "$scope" || return 2
  if [ "$scope" != default ]; then
    orch_scoped_locks_migrate
    file="$(_orch_scope_lock_file "$scope")" || return 2
    [ -f "$file" ] || return 0
    tmp="${file}.rename.$$"
    awk -F '\t' -v OFS='\t' -v old="$old" -v new="$new" '$1==old {$1=new} {print}' "$file" > "$tmp" \
      && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
    return 0
  fi
  [ -f "$ORCH_LOCK_FILE" ] || return 0
  tmp="${ORCH_LOCK_FILE}.rename.$$"
  awk -F '\t' -v OFS='\t' -v old="$old" -v new="$new" '$1==old {$1=new} {print}' "$ORCH_LOCK_FILE" > "$tmp" \
    && mv -f "$tmp" "$ORCH_LOCK_FILE" || { rm -f "$tmp"; return 1; }
}

# Переименование во всех scope сразу (симметрично orch_locked_clear_everywhere).
orch_locked_rename_everywhere() {
  local profile="$1" new="$2" scope rc=0
  orch_scoped_locked_rename default "$profile" "$new" || rc=1
  orch_scoped_list_scopes | while IFS= read -r scope; do
    if [ "$scope" != default ] && [ -n "$scope" ]; then
      orch_scoped_locked_rename "$scope" "$profile" "$new" || true
    fi
  done
  return "$rc"
}

zapret2_running() {
  pidof nfqws2 >/dev/null 2>&1
}

# --- Состояние профилей: единственный источник — locked.tsv ---
# Исторически выбор пользователя дублировался в /opt/etc/z2r/profile.lock
# (когда locked.tsv жил в /opt/zapret2 и умирал при каждом обновлении
# zapret2). Теперь locked.tsv в /opt/zator и переживает обновления, поэтому
# profile.lock упразднён: profile_state_* — API над locked.tsv, локи
# профилей 8/9 (fallback) живут в locked.manual.tsv через ORCH_LOCK_FILE.

profile_state_normalize() {
  case "$1" in
    ""|"auto")
      echo "auto"
      ;;
    "0"|"skip")
      echo "0"
      ;;
    *)
      if printf '%s' "$1" | grep -Eq '^[1-9][0-9]*$'; then
        echo "$1"
      else
        return 1
      fi
      ;;
  esac
}

profile_state_get() {
  profile_state_normalize "$(orch_locked_state_get "$1" "$2")" || echo "auto"
}

profile_state_display() {
  profile_state_get "$1" "$2"
}

profile_state_validate_strategy() {
  local profile="$1"
  local strategy="$2"
  local max

  printf '%s' "$strategy" | grep -Eq '^[0-9]+$' || return 1
  [ "$strategy" = "0" ] && return 0
  if type config_profile_max_strategy >/dev/null 2>&1; then
    max="$(config_profile_max_strategy "$profile" 2>/dev/null || true)"
    if printf '%s' "$max" | grep -Eq '^[1-9][0-9]*$' && [ "$strategy" -gt "$max" ]; then
      return 1
    fi
  fi
  return 0
}

profile_state_set() {
  local profile="$1"
  local proto="$2"
  local state saved rc=0

  state="$(profile_state_normalize "$3")" || return 1
  [ "$state" = "auto" ] && { profile_state_clear "$profile" "$proto"; return $?; }
  profile_state_validate_strategy "$profile" "$state" || return 1
  saved="$ORCH_LOCK_FILE"
  case "$profile" in 8|9) ORCH_LOCK_FILE="$ORCH_DIR/locked.manual.tsv" ;; esac
  orch_locked_set "$profile" "$proto" "$state" || rc=$?
  ORCH_LOCK_FILE="$saved"
  return "$rc"
}

profile_state_clear() {
  local profile="$1"
  local proto="$2"
  local saved rc=0

  saved="$ORCH_LOCK_FILE"
  case "$profile" in 8|9) ORCH_LOCK_FILE="$ORCH_DIR/locked.manual.tsv" ;; esac
  orch_locked_clear "$profile" "$proto" || rc=$?
  ORCH_LOCK_FILE="$saved"
  return "$rc"
}

# Разовая миграция legacy profile.lock (/opt/etc/z2r) в lock-файлы.
# При конфликте побеждает существующий лок (рантайм-истина): строки
# profile.lock дозаполняют только отсутствующие профили. Профили 8/9
# пишутся в locked.manual.tsv (маршрут profile_config_orch_set). Файл
# удаляется, пустой каталог /opt/etc/z2r убирается. Идемпотентна.
orch_profile_lock_migrate() {
  local legacy="${Z2R_PROFILE_STATE_FILE:-/opt/etc/z2r/profile.lock}"
  local saved_lock profile proto state cur
  [ -f "$legacy" ] || return 0

  saved_lock="$ORCH_LOCK_FILE"
  while IFS="$(printf '\t')" read -r profile proto state; do
    case "$profile" in ""|\#*) continue ;; esac
    [ -n "$state" ] || { state="$proto"; proto="tls"; }
    printf '%s' "$state" | grep -Eq '^(0|[1-9][0-9]*)$' || continue
    case "$profile" in 8|9) ORCH_LOCK_FILE="$ORCH_DIR/locked.manual.tsv" ;; esac
    cur="$(orch_locked_state_get "$profile" "$proto")"
    if [ "$cur" = "auto" ]; then
      orch_scoped_locked_set default "$profile" "$proto" "$state" || true
    fi
    ORCH_LOCK_FILE="$saved_lock"
  done <<EOF
$(awk 'BEGIN{FS="[ \t]+"} /^[[:space:]]*#/ || NF==0 {next} NF>=3 {print $1 "\t" $2 "\t" $3} NF==2 {print $1 "\ttls\t" $2}' "$legacy")
EOF
  rm -f "$legacy"
  rmdir "$(dirname "$legacy")" 2>/dev/null || true
  return 0
}

# --- per-profile TLS/QUIC blob override (blob_override.tsv) ---
# Единый источник «профиль -> имя блоба» для CLI (подменю п.16) и WebUI.
# Формат: profile<TAB>имя, нет строки = глобальный блоб. Файл читает locked.lua
# (TTL-кэш 2с) — вкл/выкл переопределения применяется без рестарта nfqws2.
# Профили 1-4/8 — TLS (слоты z2r_prof_N, источники maxru|fake_default_tls),
# профиль 5 — QUIC/UDP 443 (слот z2r_prof_5, источники — именованные QUIC-блобы).
ORCH_BLOB_FILE="${ORCH_BLOB_FILE:-$ORCH_DIR/blob_override.tsv}"
Z2R_BLOB_PROFILES="${Z2R_BLOB_PROFILES:-1 2 3 4 5 8}"
Z2R_BLOB_SLOT_PREFIX="${Z2R_BLOB_SLOT_PREFIX:-z2r_prof_}"
Z2R_BLOB_FAKE_DIR="${Z2R_BLOB_FAKE_DIR:-${ZATOR_ROOT:-/opt/zator}/files/fake}"

blob_override_slot() {
  printf '%s%s' "$Z2R_BLOB_SLOT_PREFIX" "$1"
}

blob_override_supported_profiles() {
  printf '%s\n' $Z2R_BLOB_PROFILES
}

# Имя блоба из строки TSV (пусто = глобальный).
blob_override_name() {
  [ -f "$ORCH_BLOB_FILE" ] || return 0
  awk -F '\t' -v pr="$1" '$1==pr {print $2; exit}' "$ORCH_BLOB_FILE"
}

# Отображаемое значение для меню/панели: "" = глобальный, fake_default_tls,
# файл слота z2r_prof_N из декларации конфига ($2, по умолчанию живой config).
blob_override_get() {
  local profile="$1" cfg="${2:-${ZAPRET2_ROOT:-/opt/zapret2}/config}" name file
  name="$(blob_override_name "$profile")"
  [ -n "$name" ] || return 0
  [ "$name" = fake_default_tls ] && { echo fake_default_tls; return 0; }
  case "$name" in
    "$Z2R_BLOB_SLOT_PREFIX"*)
      file="$(sed -n -E "s#.*--blob=$(blob_override_slot "$profile"):@/opt/(zapret2|zator)/files/fake/([^[:space:]]+).*#\2#p" "$cfg" 2>/dev/null | head -n1)"
      case "$file" in
        zver/prof"$profile"_*) file="${file#zver/prof"$profile"_}" ;;
        zver/*) file="${file#zver/}" ;;
      esac
      [ -n "$file" ] && echo "$file" || echo "$name"
      ;;
    *) echo "$name" ;;
  esac
}

# Имя файла внутри custom_blob/ («Свои блобы»): тот же строгий формат, что при
# загрузке, но проверка самодостаточна (custom_blobs.sh сорсится позже этого
# модуля): без '/' и '..', не скрытый, начинается с буквы/цифры, только
# [A-Za-z0-9._-].
_blob_custom_base_ok() {
  local base="$1"
  [ -n "$base" ] || return 1
  case "$base" in
    */*|.*|.|..) return 1 ;;
  esac
  case "$base" in
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  case "$base" in
    [A-Za-z0-9]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Валидация файла-кандидата: TLS-профили — tls_*.bin / custom_tls.bin, QUIC
# (профиль 5) — UDP-полезные нагрузки из каталога фейков. Без второго
# аргумента — прежний TLS-фильтр (совместимость WebUI/старых вызовов).
# Значения custom_blob/<файл> — пользовательские блобы («Свои блобы»): имя уже
# прошло строгую валидацию при загрузке, поэтому basename-паттерны не
# применяются — проверяются только формат имени и существование файла.
# Зеркало перечислителей (_tls_blob_list_files CLI, api_quic_blobs_json /
# api_state / api_tls_blob_get WebUI) — держать синхронно при изменении любого.
blob_override_file_valid() {
  local file="$1" profile="${2:-}"
  case "$file" in
    custom_blob/*)
      local base="${file#custom_blob/}"
      _blob_custom_base_ok "$base" || return 1
      [ -f "$Z2R_BLOB_FAKE_DIR/custom_blob/$base" ]
      return
      ;;
  esac
  case "$profile" in
    5)
      case "$file" in
        quic_*.bin|QUIC_*.bin|fake_quic_*.bin|discord_udp_*.bin|wg_initial_fake_*.bin|stun*.bin) ;;
        *) return 1 ;;
      esac
      ;;
    *)
      case "$file" in
        tls_*.bin|custom_tls.bin) ;;
        *) return 1 ;;
      esac
      ;;
  esac
  [ -f "$Z2R_BLOB_FAKE_DIR/$file" ]
}

blob_override_set() {
  local profile="$1" name="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  printf '%s' "$name" | grep -Eq '^[A-Za-z0-9_]+$' || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_BLOB_FILE" ] || : > "$ORCH_BLOB_FILE"
  tmp="${ORCH_BLOB_FILE}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v nm="$name" '
    {if ($1==pr) {if (!seen) {print pr, nm; seen=1}; next} print}
    END {if (!seen) print pr, nm}
  ' "$ORCH_BLOB_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_BLOB_FILE" || {
    rm -f "$tmp"
    echo "Unable to update blob override file" >&2
    return 1
  }
  return 0
}

blob_override_clear() {
  local profile="$1" tmp
  [ -f "$ORCH_BLOB_FILE" ] || return 0
  tmp="${ORCH_BLOB_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" '{if ($1==pr) next; print}' "$ORCH_BLOB_FILE" > "$tmp" \
    && mv -f "$tmp" "$ORCH_BLOB_FILE" || { rm -f "$tmp"; return 1; }
  return 0
}

# --- Персист выбора файлов блобов (blob_files.tsv) ---
# Выбор блоба (глобальный maxru / файлы слотов z2r_prof_N) раньше жил ТОЛЬКО в
# строках живого конфига и терялся при каждой регенерации из config.default
# (меню 5 -> 7, деплой, сброс) — локи переживали, блобы нет. Теперь пары
# «имя блоба -> файл» фиксируются в TSV (как локи в locked.tsv) и ре-применяются
# во все пути пересборки конфига. Формат: NAME<TAB>file.bin; спец-значение для
# глобального режима: maxru<TAB>fake_default_tls (встроенный блоб, режим п.16).
ORCH_BLOB_FILES_TSV="${ORCH_BLOB_FILES_TSV:-$ORCH_DIR/blob_files.tsv}"

blob_files_set() {
  local name="$1" file="$2" tmp
  printf '%s' "$name" | grep -Eq '^[A-Za-z0-9_]+$' || return 2
  # файл: плоское имя ИЛИ custom_blob/<файл> («Свои блобы», один уровень
  # без '..' — см. _blob_custom_base_ok / blob_override_file_valid)
  case "$file" in
    custom_blob/*)
      _blob_custom_base_ok "${file#custom_blob/}" || return 2
      ;;
    *)
      printf '%s' "$file" | grep -Eq '^[A-Za-z0-9_.-]+$' || return 2
      ;;
  esac
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_BLOB_FILES_TSV" ] || : > "$ORCH_BLOB_FILES_TSV"
  tmp="${ORCH_BLOB_FILES_TSV}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v nm="$name" -v fl="$file" '
    {if ($1==nm) {if (!seen) {print nm, fl; seen=1}; next} print}
    END {if (!seen) print nm, fl}
  ' "$ORCH_BLOB_FILES_TSV" > "$tmp" && mv -f "$tmp" "$ORCH_BLOB_FILES_TSV" || {
    rm -f "$tmp"
    echo "Unable to update blob files tsv" >&2
    return 1
  }
  return 0
}

blob_files_get() {
  local name="$1"
  [ -f "$ORCH_BLOB_FILES_TSV" ] || return 0
  awk -F '\t' -v nm="$name" '$1==nm {print $2; exit}' "$ORCH_BLOB_FILES_TSV"
}

blob_files_clear() {
  local name="$1" tmp
  [ -f "$ORCH_BLOB_FILES_TSV" ] || return 0
  tmp="${ORCH_BLOB_FILES_TSV}.tmp.$$"
  awk -F '\t' -v nm="$name" '{if ($1==nm) next; print}' "$ORCH_BLOB_FILES_TSV" > "$tmp" \
    && mv -f "$tmp" "$ORCH_BLOB_FILES_TSV" || { rm -f "$tmp"; return 1; }
  return 0
}

ORCH_BLOB_VERS_TSV="${ORCH_BLOB_VERS_TSV:-$ORCH_DIR/blob_vers.tsv}"
Z2R_BLOB_VERS_PROFILES="1 2 3 4 8"

blob_vers_supported_profiles() {
  printf '%s\n' $Z2R_BLOB_VERS_PROFILES
}

blob_vers_get() {
  local profile="$1"
  [ -f "$ORCH_BLOB_VERS_TSV" ] || return 0
  awk -F '\t' -v pr="$profile" '$1==pr {print $2; exit}' "$ORCH_BLOB_VERS_TSV"
}

blob_vers_valid() {
  case "$1" in
    01|02|03|orig|alt) return 0 ;;
  esac
  return 1
}

blob_vers_set() {
  local profile="$1" value="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  blob_vers_valid "$value" || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_BLOB_VERS_TSV" ] || : > "$ORCH_BLOB_VERS_TSV"
  tmp="${ORCH_BLOB_VERS_TSV}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v vl="$value" '
    {if ($1==pr) {if (!seen) {print pr, vl; seen=1}; next} print}
    END {if (!seen) print pr, vl}
  ' "$ORCH_BLOB_VERS_TSV" > "$tmp" && mv -f "$tmp" "$ORCH_BLOB_VERS_TSV" || {
    rm -f "$tmp"
    echo "Unable to update blob vers tsv" >&2
    return 1
  }
  return 0
}

blob_vers_clear() {
  local profile="$1" tmp
  [ -f "$ORCH_BLOB_VERS_TSV" ] || return 0
  tmp="${ORCH_BLOB_VERS_TSV}.tmp.$$"
  awk -F '\t' -v pr="$profile" '{if ($1==pr) next; print}' "$ORCH_BLOB_VERS_TSV" > "$tmp" \
    && mv -f "$tmp" "$ORCH_BLOB_VERS_TSV" || { rm -f "$tmp"; return 1; }
  return 0
}

# Ре-применяет записанный выбор к конфигу $1: декларации --blob=NAME:@... (по
# совпадению имён, path-agnostic) + глобальный режим maxru|fake_default_tls
# (sed-зеркало menu_action_set_tls_blob, strategy=26 не трогаем). Отсутствующий
# на устройстве файл — пропуск с warning (не ломаем конфиг). Идемпотентна;
# имена, которых нет в конфиге (старый конфиг), молча пропускаются.
blob_files_apply() {
  local cfg="$1" name file ereg
  [ -f "$cfg" ] || return 0
  [ -f "$ORCH_BLOB_FILES_TSV" ] || return 0
  ereg="$(config_sed_ereg 2>/dev/null || echo -E)"
  while IFS="$(printf '\t')" read -r name file; do
    case "$name" in ''|\#*) continue ;; esac
    [ -n "$file" ] || continue
    if [ "$name" = "maxru" ] && [ "$file" = "fake_default_tls" ]; then
      # режим встроенного блоба: ссылки maxru -> fake_default_tls
      sed -i $ereg '/--lua-desync=/ { /strategy=26/! s#(--lua-desync=[^[:space:]]*blob=)maxru#\1fake_default_tls#g; }' "$cfg"
      continue
    fi
    [ -f "$Z2R_BLOB_FAKE_DIR/$file" ] || {
      echo "blob_files: файл $file для $name отсутствует — пропущен" >&2
      continue
    }
    grep -qE -- "--blob=${name}:@/opt/(zapret2|zator)/files/fake/" "$cfg" || continue
    if [ "$name" = "maxru" ]; then
      # файл выбран: гарантируем режим maxru (зеркало обратного переключения)
      sed -i $ereg '/--lua-desync=/ { /strategy=26/! s#(--lua-desync=[^[:space:]]*blob=)fake_default_tls#\1maxru#g; }' "$cfg"
    fi
    sed -i $ereg "s#(--blob=${name}:@/opt/(zapret2|zator)/files/fake/)[^[:space:]]+#\\1${file}#g" "$cfg"
  done < "$ORCH_BLOB_FILES_TSV"
  return 0
}

blob_vers_base_for() {
  local cfg="$1" profile="$2" slot="z2r_prof_${2}" decl base
  decl="$(sed -n -E "s#.*--blob=${slot}:@/opt/(zapret2|zator)/files/fake/([^[:space:]]+).*#\\2#p" "$cfg" 2>/dev/null | head -n1)"
  case "$decl" in
    "zver/prof${profile}_"*)
      base="$(blob_files_get "$slot")"
      [ -n "$base" ] || base="${decl#zver/prof${profile}_}"
      printf '%s\n' "$base"
      ;;
    *) [ -n "$decl" ] && printf '%s\n' "$decl" ;;
  esac
}

_blob_vers_is_tls() {
  head -c 2 "$1" 2>/dev/null | grep -q "$(printf '\026\003')"
}

blob_vers_apply_file() {
  local cfg="$1" profile ver slot decl base bn src copy o ereg
  [ -f "$cfg" ] || return 0
  ereg="$(config_sed_ereg 2>/dev/null || echo -E)"
  for profile in $Z2R_BLOB_VERS_PROFILES; do
    ver="$(blob_vers_get "$profile")"
    blob_vers_valid "$ver" || ver=""
    [ "$ver" = "alt" ] && ver="03"
    slot="z2r_prof_${profile}"
    decl="$(sed -n -E "s#.*--blob=${slot}:@/opt/(zapret2|zator)/files/fake/([^[:space:]]+).*#\\2#p" "$cfg" 2>/dev/null | head -n1)"
    if [ -z "$ver" ]; then
      case "$decl" in
        "zver/prof${profile}_"*)
          base="${decl#zver/prof${profile}_}"
          if [ -f "$Z2R_BLOB_FAKE_DIR/$base" ]; then
            sed -i $ereg "s#--blob=${slot}:@/opt/(zapret2|zator)/files/fake/[^[:space:]]+#--blob=${slot}:@/opt/zator/files/fake/${base}#g" "$cfg"
          fi
          ;;
      esac
      continue
    fi
    if [ -z "$decl" ]; then
      echo "blob_vers: нет декларации ${slot} — пропуск" >&2
      continue
    fi
    base="$(blob_vers_base_for "$cfg" "$profile")"
    if [ -z "$base" ] || [ ! -f "$Z2R_BLOB_FAKE_DIR/$base" ]; then
      echo "blob_vers: файл $base для ${slot} отсутствует — пропуск" >&2
      continue
    fi
    bn="${base##*/}"
    src="$Z2R_BLOB_FAKE_DIR/$base"
    if [ "$base" = "$bn" ] && [ -f "${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/fake_orig/$bn" ]; then
      src="${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/fake_orig/$bn"
    fi
    mkdir -p "$Z2R_BLOB_FAKE_DIR/zver" || continue
    copy="zver/prof${profile}_${bn}"
    cp -f "$src" "$Z2R_BLOB_FAKE_DIR/$copy" || continue
    if [ "$ver" != "orig" ]; then
      if ! _blob_vers_is_tls "$Z2R_BLOB_FAKE_DIR/$copy"; then
        echo "blob_vers: $copy не TLS-рекорд — пропуск" >&2
        rm -f "$Z2R_BLOB_FAKE_DIR/$copy"
        continue
      fi
      case "$ver" in
        01) o='\001' ;;
        02) o='\002' ;;
        03) o='\003' ;;
        04) o='\004' ;;
      esac
      printf "\\003$o" | dd of="$Z2R_BLOB_FAKE_DIR/$copy" bs=1 seek=1 count=2 conv=notrunc 2>/dev/null
    fi
    sed -i $ereg "s#--blob=${slot}:@/opt/(zapret2|zator)/files/fake/[^[:space:]]+#--blob=${slot}:@/opt/zator/files/fake/${copy}#g" "$cfg"
    if [ "$(blob_override_name "$profile")" != "$slot" ]; then
      blob_override_set "$profile" "$slot" || true
    fi
  done
  return 0
}

# --- per-profile SNI override (sni_override.tsv) ---
# Единый источник «профиль -> SNI» для CLI-меню и WebUI. Подменяет арг
# sni_first клон-стратегий перед исполнением (locked.lua, TTL-кэш 2с,
# применяется без рестарта nfqws2). Нет строки = SNI из конфига стратегии.
ORCH_SNI_FILE="${ORCH_SNI_FILE:-$ORCH_DIR/sni_override.tsv}"
Z2R_SNI_PROFILES="${Z2R_SNI_PROFILES:-1 2 3 4 8}"

sni_override_supported_profiles() {
  printf '%s\n' $Z2R_SNI_PROFILES
}

sni_override_get() {
  [ -f "$ORCH_SNI_FILE" ] || return 0
  awk -F '\t' -v pr="$1" '$1==pr {print $2; exit}' "$ORCH_SNI_FILE"
}

# домен для невинного SNI: строчные буквы/цифры/точки/дефис, до 254 символов
sni_override_valid() {
  printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?){0,4}$' \
    && [ "${#1}" -le 254 ]
}

sni_override_set() {
  local profile="$1" sni="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  sni_override_valid "$sni" || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_SNI_FILE" ] || : > "$ORCH_SNI_FILE"
  tmp="${ORCH_SNI_FILE}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v nm="$sni" '
    {if ($1==pr) {if (!seen) {print pr, nm; seen=1}; next} print}
    END {if (!seen) print pr, nm}
  ' "$ORCH_SNI_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_SNI_FILE" || {
    rm -f "$tmp"
    echo "Unable to update sni override file" >&2
    return 1
  }
  return 0
}

sni_override_clear() {
  local profile="$1" tmp
  [ -f "$ORCH_SNI_FILE" ] || return 0
  tmp="${ORCH_SNI_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" '{if ($1==pr) next; print}' "$ORCH_SNI_FILE" > "$tmp" \
    && mv -f "$tmp" "$ORCH_SNI_FILE" || { rm -f "$tmp"; return 1; }
  return 0
}

# --- per-profile пул невинных SNI с автосменой (sni_pool.tsv + файлы наборов) ---
# Единый источник «профиль -> набор невинных SNI» для CLI-меню (и позже WebUI).
# Назначения живут в sni_pool.tsv: строка «profile<TAB>@имя» ссылается на
# набор, строки «profile<TAB>домен» — свой список профиля (могут дополнять
# @имя). Наборы — секции «# set: имя» в двух файлах: sni_zator.txt (проектный,
# обновления перезаписывают: google, rkn, будущие) и sni_user.txt
# (пользовательский, едет в бэкапах; одноимённый набор перекрывает проектный).
# Читает lua/sni-pool.lua с TTL-кэшом 2с — применяется без рестарта nfqws2.
# Приоритет: пин sni_override.tsv -> пул -> прежнее поведение (дефолт/конфиг).
ORCH_SNI_POOL_FILE="${ORCH_SNI_POOL_FILE:-$ORCH_DIR/sni_pool.tsv}"
ORCH_SNI_POOL_POLICY_FILE="${ORCH_SNI_POOL_POLICY_FILE:-$ORCH_DIR/sni_pool_policy.tsv}"
ORCH_SNI_POOL_PIN="${ORCH_SNI_POOL_PIN:-$ORCH_DIR/sni_pool.pin}"
Z2R_SNI_ZATOR_FILE="${Z2R_SNI_ZATOR_FILE:-${ZATOR_ROOT:-/opt/zator}/extra_strats/sni_zator.txt}"
Z2R_SNI_USER_FILE="${Z2R_SNI_USER_FILE:-${ZATOR_ROOT:-/opt/zator}/extra_strats/sni_user.txt}"
Z2R_SNI_POOL_PROFILES="${Z2R_SNI_POOL_PROFILES:-1 2 3 4 8}"
Z2R_SNI_POOL_MAX="${Z2R_SNI_POOL_MAX:-32}"

sni_pool_supported_profiles() {
  printf '%s\n' $Z2R_SNI_POOL_PROFILES
}

# Имя набора: строчные буквы/цифры/подчёркивание, 1..32.
sni_pool_set_name_valid() {
  printf '%s' "$1" | grep -Eq '^[a-z0-9][a-z0-9_]{0,31}$'
}

# Секции файла наборов -> строки «имя<TAB>домен» (порядок сохранён).
# Кеш на процесс: на слабых роутерах каждый fork sed/awk стоит десятки мс,
# а один рендер п.16/ответ blobs.cgi читал эти файлы ~20 раз. Парсинг —
# один раз (сюда), дальше читатели идут по кеш-переменным чистым bash
# (printf/while — без fork). Сброс — sni_pool_cache_reset (писатели и
# каждая итерация циклов меню).
_Z2R_SNI_SECT_USER=""
_Z2R_SNI_SECT_USER_SET=""
_Z2R_SNI_SECT_ZATOR=""
_Z2R_SNI_SECT_ZATOR_SET=""
_Z2R_SNI_POOL_ROWS=""
_Z2R_SNI_POOL_ROWS_SET=""
_Z2R_SNI_POLICY_ROWS=""
_Z2R_SNI_POLICY_ROWS_SET=""
_Z2R_SNI_PIN_ROWS=""
_Z2R_SNI_PIN_SET=""
_Z2R_MODE_ROWS=""
_Z2R_MODE_SET=""

sni_pool_cache_reset() {
  _Z2R_SNI_SECT_USER_SET=""
  _Z2R_SNI_SECT_ZATOR_SET=""
  _Z2R_SNI_POOL_ROWS_SET=""
  _Z2R_SNI_POLICY_ROWS_SET=""
  _Z2R_SNI_PIN_SET=""
  _Z2R_MODE_SET=""
}

# Рендер меню захватывает stdout в subshell: заполняем кеш до захвата.
sni_pool_cache_warm() {
  sni_pool_pin_of ''
  sni_pool_mode_of ''
  sni_pool_list ''
  sni_pool_policy_get ''
  _z2r_sni_ensure
} >/dev/null

# Кеш-читалки пина (sni_override.tsv) и режима фейков (mode_override.tsv)
# для экранов п.16: на слабых роутерах awk-форк на вызов × профили съедал
# заметную долю секунды на каждый рендер меню.
sni_pool_pin_of() {
  local row out=""
  if [ -z "$_Z2R_SNI_PIN_SET" ]; then
    _Z2R_SNI_PIN_ROWS=""
    [ -f "$ORCH_SNI_FILE" ] && _Z2R_SNI_PIN_ROWS="$(cat "$ORCH_SNI_FILE")"
    _Z2R_SNI_PIN_SET=1
  fi
  while IFS= read -r row; do
    case "${row%%$'\t'*}" in "$1") out="${row#*$'\t'}"; break ;; esac
  done <<< "$_Z2R_SNI_PIN_ROWS"
  if [ -n "${2:-}" ]; then printf -v "$2" '%s' "$out"; elif [ -n "$out" ]; then printf '%s\n' "$out"; fi
  return 0
}

sni_pool_mode_of() {
  local row out=""
  if [ -z "$_Z2R_MODE_SET" ]; then
    _Z2R_MODE_ROWS=""
    [ -f "$ORCH_MODE_FILE" ] && _Z2R_MODE_ROWS="$(cat "$ORCH_MODE_FILE")"
    _Z2R_MODE_SET=1
  fi
  while IFS= read -r row; do
    case "${row%%$'\t'*}" in "$1") out="${row#*$'\t'}"; break ;; esac
  done <<< "$_Z2R_MODE_ROWS"
  if [ -n "${2:-}" ]; then printf -v "$2" '%s' "$out"; elif [ -n "$out" ]; then printf '%s\n' "$out"; fi
  return 0
}

# Разовый парсинг одного файла секций в кеш-переменную (выход подавлен).
_z2r_sni_sect_load() {
  local which="$1" f out=""
  if [ "$which" = user ]; then
    [ -n "$_Z2R_SNI_SECT_USER_SET" ] && return 0
    f="$Z2R_SNI_USER_FILE"
  else
    [ -n "$_Z2R_SNI_SECT_ZATOR_SET" ] && return 0
    f="$Z2R_SNI_ZATOR_FILE"
  fi
  if [ -f "$f" ]; then
    out="$(sed -e 's/\r$//' "$f" | awk '
      /^# set: / { name = tolower($3); next }
      !name { next }
      /^[[:space:]]*#/ { next }
      {
        sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "")
        if ($0 == "") next
        print name "\t" tolower($0)
      }
    ')"
  fi
  if [ "$which" = user ]; then
    _Z2R_SNI_SECT_USER="$out"
    _Z2R_SNI_SECT_USER_SET=1
  else
    _Z2R_SNI_SECT_ZATOR="$out"
    _Z2R_SNI_SECT_ZATOR_SET=1
  fi
  return 0
}

_z2r_sni_ensure() {
  _z2r_sni_sect_load user
  _z2r_sni_sect_load zator
}

# Совместимый помощник: содержимое секций файла (из кеша).
_sni_pool_sections() {
  _z2r_sni_ensure
  if [ "$1" = "$Z2R_SNI_USER_FILE" ]; then
    printf '%s' "$_Z2R_SNI_SECT_USER"
  else
    printf '%s' "$_Z2R_SNI_SECT_ZATOR"
  fi
}

# Имена наборов: сначала пользовательские, затем проектные (без повторов).
sni_pool_sets_list() {
  local nm d seen=" " out=""
  _z2r_sni_ensure
  while IFS=$'\t' read -r nm d; do
    [ -n "$nm" ] || continue
    case "$seen" in *" $nm "*) continue ;; esac
    seen="${seen}${nm} "
    out="${out}${nm}"$'\n'
  done <<< "$_Z2R_SNI_SECT_USER"
  while IFS=$'\t' read -r nm d; do
    [ -n "$nm" ] || continue
    case "$seen" in *" $nm "*) continue ;; esac
    seen="${seen}${nm} "
    out="${out}${nm}"$'\n'
  done <<< "$_Z2R_SNI_SECT_ZATOR"
  # один write на выход: читатель с ранним выходом (grep -q) не должен
  # ловить нас SIGPIPE посреди записи (rc 141 под pipefail)
  [ -n "$out" ] && printf '%s' "$out"
  return 0
}

# Откуда набор: user | zator | пусто (нет нигде).
sni_pool_set_origin() {
  local n="${1,,}" nm d
  _z2r_sni_ensure
  while IFS=$'\t' read -r nm d; do
    [ "$nm" = "$n" ] && { printf 'user'; return 0; }
  done <<< "$_Z2R_SNI_SECT_USER"
  while IFS=$'\t' read -r nm d; do
    [ "$nm" = "$n" ] && { printf 'zator'; return 0; }
  done <<< "$_Z2R_SNI_SECT_ZATOR"
  return 0
}

# Домены набора (порядок файла): пользовательский файл выигрывает у проектного.
sni_pool_set_read() {
  local n="${1,,}" nm d found=0 out=""
  _z2r_sni_ensure
  while IFS=$'\t' read -r nm d; do
    [ "$nm" = "$n" ] || continue
    out="${out}${d}"$'\n'
    found=1
  done <<< "$_Z2R_SNI_SECT_USER"
  if [ "$found" != 1 ]; then
    while IFS=$'\t' read -r nm d; do
      [ "$nm" = "$n" ] && out="${out}${d}"$'\n'
    done <<< "$_Z2R_SNI_SECT_ZATOR"
  fi
  [ -n "$out" ] && printf '%s' "$out"
  return 0
}

# Создать/заменить секцию набора в ПОЛЬЗОВАТЕЛЬСКОМ файле: валидация доменов
# как sni_override_valid, нижний регистр, дедуп с сохранением порядка, лимит
# Z2R_SNI_POOL_MAX. Существующая секция заменяется на месте (заголовок файла
# и другие секции не трогаются), новой — дописывается в конец. Атомарно.
sni_pool_set_write() {
  local name="$1"; shift
  sni_pool_set_name_valid "$name" || return 2
  [ "$#" -ge 1 ] || return 2
  [ "$#" -le "$Z2R_SNI_POOL_MAX" ] || return 2
  local -a items=()
  local -A seen=()
  local d dir f sec tmp
  for d in "$@"; do
    d="${d,,}"
    sni_override_valid "$d" || return 2
    [ -z "${seen[$d]:-}" ] || continue
    seen[$d]=1
    items+=("$d")
  done
  dir="$(dirname "$Z2R_SNI_USER_FILE")"
  mkdir -p "$dir" || return 1
  [ -f "$Z2R_SNI_USER_FILE" ] || : > "$Z2R_SNI_USER_FILE"
  f="$Z2R_SNI_USER_FILE"
  sec="${f}.sec.$$"
  tmp="${f}.tmp.$$"
  {
    printf '# set: %s\n' "$name"
    for d in "${items[@]}"; do
      printf '%s\n' "$d"
    done
  } > "$sec" || { rm -f "$sec"; return 1; }
  awk -v secfile="$sec" -v want="# set: ${name}" '
    BEGIN { skip = 0; replaced = 0 }
    {
      line = $0
      sub(/\r$/, "", line)
      if (line ~ /^# set: /) {
        if (skip) skip = 0
        if (line == want) {
          skip = 1
          replaced = 1
          while ((getline l < secfile) > 0) print l
          close(secfile)
          next
        }
      }
      if (!skip) print line
    }
    END {
      if (!replaced) {
        print ""
        while ((getline l < secfile) > 0) print l
        close(secfile)
      }
    }
  ' "$f" > "$tmp" && mv -f "$tmp" "$f" || {
    rm -f "$tmp" "$sec"
    echo "Unable to update sni set file" >&2
    return 1
  }
  rm -f "$sec"
  sni_pool_cache_reset
  return 0
}

# Удалить секцию набора из пользовательского файла; отказ (rc=3), если на
# @имя ссылается sni_pool.tsv. Проектные наборы удалять нельзя — только
# перекрыть одноимённым пользовательским.
sni_pool_set_delete() {
  local name="$1" dir f tmp
  sni_pool_set_name_valid "$name" || return 2
  f="$Z2R_SNI_USER_FILE"
  [ -f "$f" ] || return 0
  if [ -f "$ORCH_SNI_POOL_FILE" ] \
     && awk -F '\t' -v s="@$name" '$2==s {found=1} END {exit !found}' "$ORCH_SNI_POOL_FILE"; then
    echo "Set @${name} is referenced by sni_pool.tsv" >&2
    return 3
  fi
  if [ "$(sni_pool_set_origin "$name")" != "user" ]; then
    echo "Set @${name} is not a user set" >&2
    return 3
  fi
  dir="$(dirname "$f")"
  mkdir -p "$dir" || return 1
  tmp="${f}.tmp.$$"
  awk -v want="# set: ${name}" '
    BEGIN { skip = 0 }
    {
      line = $0
      sub(/\r$/, "", line)
      if (line ~ /^# set: /) {
        if (skip) skip = 0
        if (line == want) { skip = 1; next }
      }
      if (!skip) print line
    }
  ' "$f" > "$tmp" && mv -f "$tmp" "$f" || {
    rm -f "$tmp"
    return 1
  }
  sni_pool_cache_reset
  return 0
}

# Сырые строки пула профиля из sni_pool.tsv (могут быть @ссылками).
# Файл читается в кеш один раз на процесс, фильтрация — чистым bash.
# CRLF срезается как в lua/sni-pool.lua (load_pools): файл, правленный с
# Windows, на реальном Linux оставлял «имя\r» и @ссылка не разрешалась
# (MSYS на десктопе маскировал проблему текстовым режимом).
sni_pool_list() {
  local row out=""
  if [ -z "$_Z2R_SNI_POOL_ROWS_SET" ]; then
    _Z2R_SNI_POOL_ROWS=""
    [ -f "$ORCH_SNI_POOL_FILE" ] && _Z2R_SNI_POOL_ROWS="$(cat "$ORCH_SNI_POOL_FILE")"
    _Z2R_SNI_POOL_ROWS_SET=1
  fi
  while IFS= read -r row; do
    row="${row%$'\r'}"
    case "${row%%$'\t'*}" in "$1") out="${out}${row#*$'\t'}"$'\n' ;; esac
  done <<< "$_Z2R_SNI_POOL_ROWS"
  if [ -n "${2:-}" ]; then printf -v "$2" '%s' "$out"; elif [ -n "$out" ]; then printf '%s' "$out"; fi
  return 0
}

# Эффективный пул профиля: @ссылки разворачиваются в домены наборов,
# простые строки идут как есть (порядок сохранён). Регистр имени набора
# приводится к нижнему — как в lua/sni-pool.lua.
sni_pool_effective() {
  local rows row name chunk out=""
  _z2r_sni_ensure
  sni_pool_list "$1" rows
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    case "$row" in
      @*)
        name="${row#@}"; name="${name,,}"
        chunk="$(sni_pool_set_read "$name")"
        [ -n "$chunk" ] && out="${out}${chunk}"$'\n'
        ;;
      *) out="${out}${row}"$'\n' ;;
    esac
  done <<< "$rows"
  [ -n "$out" ] && printf '%s' "$out"
  return 0
}

# Назначить набор профилю: одна строка-ссылка «profile<TAB>@имя».
sni_pool_assign_set() {
  local profile="$1" name="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  sni_pool_set_name_valid "$name" || return 2
  [ -n "$(sni_pool_set_read "$name")" ] || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_SNI_POOL_FILE" ] || : > "$ORCH_SNI_POOL_FILE"
  tmp="${ORCH_SNI_POOL_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" '$1!=pr' "$ORCH_SNI_POOL_FILE" > "$tmp" \
    && printf '%s\t@%s\n' "$profile" "$name" >> "$tmp" \
    && mv -f "$tmp" "$ORCH_SNI_POOL_FILE" || {
    rm -f "$tmp"
    echo "Unable to update sni pool file" >&2
    return 1
  }
  sni_pool_cache_reset
  return 0
}

# Свой список профиля: полная замена строк профиля (без @ссылок). Валидация
# (как sni_override_valid), нижний регистр, дедуп с сохранением порядка,
# лимит Z2R_SNI_POOL_MAX. Запись атомарная, чужие профили и комментарии
# не трогаются.
sni_pool_set_list() {
  local profile="$1"; shift
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  [ "$#" -ge 1 ] || return 2
  [ "$#" -le "$Z2R_SNI_POOL_MAX" ] || return 2
  local -a items=()
  local -A seen=()
  local d tmp
  for d in "$@"; do
    case "$d" in @*) return 2 ;; esac
    d="${d,,}"
    sni_override_valid "$d" || return 2
    [ -z "${seen[$d]:-}" ] || continue
    seen[$d]=1
    items+=("$d")
  done
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_SNI_POOL_FILE" ] || : > "$ORCH_SNI_POOL_FILE"
  tmp="${ORCH_SNI_POOL_FILE}.tmp.$$"
  {
    awk -F '\t' -v pr="$profile" '$1!=pr' "$ORCH_SNI_POOL_FILE"
    for d in "${items[@]}"; do
      printf '%s\t%s\n' "$profile" "$d"
    done
  } > "$tmp" && mv -f "$tmp" "$ORCH_SNI_POOL_FILE" || {
    rm -f "$tmp"
    echo "Unable to update sni pool file" >&2
    return 1
  }
  sni_pool_cache_reset
  return 0
}

# Убрать пул профиля (строки из файла). Файл не удаляем: пустой файл держит
# дефолт z2r.sh (нет файла -> стартовые 1/2 -> @google вернутся).
sni_pool_clear() {
  local profile="$1" tmp
  [ -f "$ORCH_SNI_POOL_FILE" ] || return 0
  tmp="${ORCH_SNI_POOL_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" '$1!=pr' "$ORCH_SNI_POOL_FILE" > "$tmp" \
    && mv -f "$tmp" "$ORCH_SNI_POOL_FILE" || { rm -f "$tmp"; return 1; }
  sni_pool_cache_reset
  return 0
}

# Пин ротации на время прогонов стратегий (автопрогон/супер-свип): pick
# всегда возвращает первый SNI пула, разные стратегии получают одно имя.
# В файле — метка времени: сдохший прогон (unpin не выполнился) истекает
# сам через 15 минут (PIN_AGE в lua/sni-pool.lua).
sni_pool_pin() {
  mkdir -p "$ORCH_DIR" || return 1
  local tmp="${ORCH_SNI_POOL_PIN}.tmp.$$"
  printf '%s\n' "$(date +%s)" > "$tmp" && mv -f "$tmp" "$ORCH_SNI_POOL_PIN" || {
    rm -f "$tmp"
    return 1
  }
}

sni_pool_unpin() {
  rm -f "$ORCH_SNI_POOL_PIN" 2>/dev/null || true
  return 0
}

sni_pool_pinned() {
  [ -f "$ORCH_SNI_POOL_PIN" ]
}

# Политика чередования профиля: rr (по кругу, нет строки/файла) | rand
# (случайно, без двух одинаковых подряд; осмысленно при >3 имён). Читает
# lua/sni-pool.lua тем же TTL-кэшом, применяется без рестарта.
sni_pool_policy_get() {
  local row out=""
  if [ -z "$_Z2R_SNI_POLICY_ROWS_SET" ]; then
    _Z2R_SNI_POLICY_ROWS=""
    [ -f "$ORCH_SNI_POOL_POLICY_FILE" ] && _Z2R_SNI_POLICY_ROWS="$(cat "$ORCH_SNI_POOL_POLICY_FILE")"
    _Z2R_SNI_POLICY_ROWS_SET=1
  fi
  while IFS= read -r row; do
    row="${row%$'\r'}"
    case "${row%%$'\t'*}" in "$1") out="${row#*$'\t'}"; break ;; esac
  done <<< "$_Z2R_SNI_POLICY_ROWS"
  [ -n "$out" ] && printf '%s\n' "$out"
  return 0
}

sni_pool_policy_valid() {
  case "$1" in rr|rand) return 0 ;; esac
  return 1
}

sni_pool_policy_set() {
  local profile="$1" policy="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  sni_pool_policy_valid "$policy" || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_SNI_POOL_POLICY_FILE" ] || : > "$ORCH_SNI_POOL_POLICY_FILE"
  tmp="${ORCH_SNI_POOL_POLICY_FILE}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v pol="$policy" '
    {if ($1==pr) {if (!seen) {print pr, pol; seen=1}; next} print}
    END {if (!seen) print pr, pol}
  ' "$ORCH_SNI_POOL_POLICY_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_SNI_POOL_POLICY_FILE" || {
    rm -f "$tmp"
    echo "Unable to update sni pool policy file" >&2
    return 1
  }
  sni_pool_cache_reset
  return 0
}

sni_pool_policy_label() {
  case "${1:-}" in
    rand) printf 'случайно' ;;
    *) printf 'по кругу' ;;
  esac
}

# Человекочитаемый статус для меню: единственная @строка -> «набор имя (N)»,
# иначе «свой список (N)» / «нет пула (один SNI)».
# Число непустых строк без fork (для display).
_z2r_sni_count_nonempty() {
  local cnt=0 l
  while IFS= read -r l; do
    [ -n "$l" ] && cnt=$((cnt + 1))
  done <<< "$1"
  printf '%s' "$cnt"
}

sni_pool_display() {
  local profile="$1" rows first name n pol raw_n
  sni_pool_list "$profile" rows
  if [ -z "$rows" ]; then
    printf 'нет пула (один SNI)'
    return 0
  fi
  n="$(_z2r_sni_count_nonempty "$(sni_pool_effective "$profile")")"
  pol="$(sni_pool_policy_label "$(sni_pool_policy_get "$profile")")"
  first="${rows%%$'\n'*}"
  case "$first" in
    @*)
      name="${first#@}"; name="${name,,}"
      raw_n="$(_z2r_sni_count_nonempty "$rows")"
      if [ "$raw_n" = "1" ]; then
        printf 'набор %s (%s имён, %s, автосмена)' "$name" "$n" "$pol"
      else
        printf 'набор %s + свои (%s имён, %s, автосмена)' "$name" "$n" "$pol"
      fi
      ;;
    *)
      printf 'свой список (%s имён, %s, автосмена)' "$n" "$pol"
      ;;
  esac
}


# --- per-profile режим фейков (mode_override.tsv) ---
# Единый источник «профиль -> clone|classic» для CLI-меню и WebUI. classic
# (нет строки) — штатные блобы стратегии из конфига; clone — блоб
# maxru|fake_default_tls в рантайме строится из ClientHello пользователя,
# SNI клона — из sni_override.tsv или невинный дефолт (locked.lua, TTL-кэш 2с,
# применяется без рестарта nfqws2).
ORCH_MODE_FILE="${ORCH_MODE_FILE:-$ORCH_DIR/mode_override.tsv}"
Z2R_MODE_PROFILES="${Z2R_MODE_PROFILES:-1 2 3 4 8}"

mode_override_supported_profiles() {
  printf '%s\n' $Z2R_MODE_PROFILES
}

mode_override_get() {
  [ -f "$ORCH_MODE_FILE" ] || return 0
  awk -F '\t' -v pr="$1" '$1==pr {print $2; exit}' "$ORCH_MODE_FILE"
}

mode_override_valid() {
  [ "$1" = "clone" ] || [ "$1" = "classic" ]
}

mode_override_set() {
  local profile="$1" mode="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  mode_override_valid "$mode" || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_MODE_FILE" ] || : > "$ORCH_MODE_FILE"
  tmp="${ORCH_MODE_FILE}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v nm="$mode" '
    {if ($1==pr) {if (!seen) {print pr, nm; seen=1}; next} print}
    END {if (!seen) print pr, nm}
  ' "$ORCH_MODE_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_MODE_FILE" || {
    rm -f "$tmp"
    echo "Unable to update mode override file" >&2
    return 1
  }
  return 0
}

mode_override_clear() {
  local profile="$1" tmp
  [ -f "$ORCH_MODE_FILE" ] || return 0
  tmp="${ORCH_MODE_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" '{if ($1==pr) next; print}' "$ORCH_MODE_FILE" > "$tmp" \
    && mv -f "$tmp" "$ORCH_MODE_FILE" || { rm -f "$tmp"; return 1; }
  return 0
}

# --- per-profile лимит размера клон-пакетов (clonesize.tsv) ---
# Четвёртый sibling рядом с blob/sni/mode override: «profile<TAB>байты»,
# нет строки = без пользовательского лимита (действует верхняя граница
# ТСПУ 1200 — её резать обязан любой TLS-фейк). Файл читает locked.lua
# (TTL-кэш 2с, применяется без рестарта nfqws2); резка клона — согласованная,
# группами расширений; резать не смогли — клоны профиля откатываются на
# штатный блоб конфига (отравленный фейк хуже отсутствия).
ORCH_CLONESIZE_FILE="${ORCH_CLONESIZE_FILE:-$ORCH_DIR/clonesize.tsv}"
Z2R_CLONE_SIZE_PROFILES="${Z2R_CLONE_SIZE_PROFILES:-1 2 3 4 8}"
Z2R_CLONE_SIZE_MIN="${Z2R_CLONE_SIZE_MIN:-196}"
Z2R_CLONE_SIZE_MAX="${Z2R_CLONE_SIZE_MAX:-1200}"
# пресеты меню: без ограничения / верхняя граница ТСПУ / консервативные
Z2R_CLONE_SIZE_PRESETS="${Z2R_CLONE_SIZE_PRESETS:-1200 964 512 196}"

clone_size_supported_profiles() {
  printf '%s\n' $Z2R_CLONE_SIZE_PROFILES
}

clone_size_presets() {
  printf '%s\n' $Z2R_CLONE_SIZE_PRESETS
}

clone_size_get() {
  [ -f "$ORCH_CLONESIZE_FILE" ] || return 0
  awk -F '\t' -v pr="$1" '$1==pr {print $2; exit}' "$ORCH_CLONESIZE_FILE"
}

clone_size_valid() {
  # 64..1200 (ниже 64 настоящий CH не бывает, выше 1200 всё равно режет ТСПУ)
  printf '%s' "$1" | grep -Eq '^[0-9]+$' || return 1
  [ "$1" -ge 64 ] && [ "$1" -le 1200 ]
}

clone_size_set() {
  local profile="$1" size="$2" tmp
  printf '%s' "$profile" | grep -Eq '^[0-9]+$' || return 2
  clone_size_valid "$size" || return 2
  mkdir -p "$ORCH_DIR" || return 1
  [ -f "$ORCH_CLONESIZE_FILE" ] || : > "$ORCH_CLONESIZE_FILE"
  tmp="${ORCH_CLONESIZE_FILE}.tmp.$$"
  awk -F '\t' -v OFS='\t' -v pr="$profile" -v nm="$size" '
    {if ($1==pr) {if (!seen) {print pr, nm; seen=1}; next} print}
    END {if (!seen) print pr, nm}
  ' "$ORCH_CLONESIZE_FILE" > "$tmp" && mv -f "$tmp" "$ORCH_CLONESIZE_FILE" || {
    rm -f "$tmp"
    echo "Unable to update clone size file" >&2
    return 1
  }
  return 0
}

clone_size_clear() {
  local profile="$1" tmp
  [ -f "$ORCH_CLONESIZE_FILE" ] || return 0
  tmp="${ORCH_CLONESIZE_FILE}.tmp.$$"
  awk -F '\t' -v pr="$profile" '{if ($1==pr) next; print}' "$ORCH_CLONESIZE_FILE" > "$tmp" \
    && mv -f "$tmp" "$ORCH_CLONESIZE_FILE" || { rm -f "$tmp"; return 1; }
  return 0
}
