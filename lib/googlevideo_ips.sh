#!/bin/bash
# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.

googlevideo_config_path() {
  local value=
  if type config_get_var >/dev/null 2>&1; then
    value=$(config_get_var "${Z2R_GV_CONFIG:-${ZAPRET2_ROOT:-/opt/zapret2}/config}" "$1" 2>/dev/null || true)
  fi
  printf '%s\n' "${value:-$2}"
}

GOOGLEVIDEO_IPS_URL="${Z2R_GOOGLEVIDEO_IPS_URL:-https://alooflibra.fun/z4r/googlevideo-ips.txt}"
GOOGLEVIDEO_IPS_FILE="${Z2R_GOOGLEVIDEO_IPS_FILE:-${Z2R_WSSIZE_RAMP_IPSET:-$(googlevideo_config_path Z2R_WSSIZE_RAMP_IPSET "${ZATOR_ROOT:-/opt/zator}/lists/googlevideo-ipv4.txt")}}"
GOOGLEVIDEO_IPS_CACHE_TTL="${Z2R_GOOGLEVIDEO_IPS_CACHE_TTL-21600}"
GOOGLEVIDEO_INGEST_URL="${Z2R_GOOGLEVIDEO_INGEST_URL:-https://alooflibra.fun/z4r/googlevideo-observations}"
GOOGLEVIDEO_LOCAL_FILE="${GOOGLEVIDEO_LOCAL_FILE:-${Z2R_GOOGLEVIDEO_LOCAL_FILE:-${Z2R_GV_TMPDIR:-/tmp/z2r-googlevideo}/local.tsv}}"
GOOGLEVIDEO_PENDING_FILE="${GOOGLEVIDEO_PENDING_FILE:-${Z2R_GOOGLEVIDEO_PENDING_FILE:-${Z2R_GV_TMPDIR:-/tmp/z2r-googlevideo}/pending.tsv}}"
GOOGLEVIDEO_REPORTED_FILE="${GOOGLEVIDEO_REPORTED_FILE:-${Z2R_GV_REPORTED_FILE:-${Z2R_GV_TMPDIR:-/tmp/z2r-googlevideo}/reported.tsv}}"
GOOGLEVIDEO_LOG_FILE="${GOOGLEVIDEO_LOG_FILE:-${Z2R_GV_LOG_FILE:-${Z2R_GV_TMPDIR:-/tmp/z2r-googlevideo}/collector.log}}"
GOOGLEVIDEO_UPLOAD_INTERVAL="${Z2R_GOOGLEVIDEO_UPLOAD_INTERVAL:-10800}"
GOOGLEVIDEO_RUNTIME_IPSET="${Z2R_WSSIZE_RAMP_RUNTIME_IPSET:-${Z2R_GV_RUNTIME_IPSET:-$(googlevideo_config_path Z2R_WSSIZE_RAMP_RUNTIME_IPSET "${Z2R_GV_TMPDIR:-/tmp/z2r-googlevideo}/active-ipv4.txt")}}"
GOOGLEVIDEO_SYNC_LOCK="${Z2R_GV_SYNC_LOCK:-${GOOGLEVIDEO_RUNTIME_IPSET}.lock}"

googlevideo_log() {
  local line
  mkdir -p "${GOOGLEVIDEO_LOG_FILE%/*}" 2>/dev/null || return 0
  line="$(date '+%Y-%m-%dT%H:%M:%S%z' 2>/dev/null) $*"
  printf '%s\n' "$line" >> "$GOOGLEVIDEO_LOG_FILE" 2>/dev/null || return 0
  if [ "$(wc -c < "$GOOGLEVIDEO_LOG_FILE" 2>/dev/null || echo 0)" -gt 131072 ]; then
    tail -n 800 "$GOOGLEVIDEO_LOG_FILE" > "${GOOGLEVIDEO_LOG_FILE}.tmp.$$" && mv -f "${GOOGLEVIDEO_LOG_FILE}.tmp.$$" "$GOOGLEVIDEO_LOG_FILE"
  fi
}

googlevideo_sync_lock_acquire() {
  local attempt=0
  mkdir -p "${GOOGLEVIDEO_SYNC_LOCK%/*}" || return 1
  while ! mkdir "$GOOGLEVIDEO_SYNC_LOCK" 2>/dev/null; do
    # Do not reap by PID: competing reapers could steal a new owner's lock.
    attempt=$((attempt + 1))
    [ "$attempt" -lt 30 ] || { googlevideo_log "runtime_publish_lock_timeout path=$GOOGLEVIDEO_SYNC_LOCK"; return 1; }
    sleep 1
  done
  printf '%s\n' "${BASHPID:-$$}" > "$GOOGLEVIDEO_SYNC_LOCK/pid" || { rmdir "$GOOGLEVIDEO_SYNC_LOCK"; return 1; }
}

googlevideo_sync_lock_release() {
  rm -f "$GOOGLEVIDEO_SYNC_LOCK/pid"
  rmdir "$GOOGLEVIDEO_SYNC_LOCK" 2>/dev/null || :
}

googlevideo_with_sync_lock() (
  googlevideo_sync_lock_acquire || return 1
  trap 'googlevideo_sync_lock_release' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  "$@"
)

# Byte 6 of the ELF header: 1 = little-endian data, 2 = big-endian.
# With an explicit file argument the answer is about THAT file only —
# googlevideo_sniffer_binary_matches_arch relies on it. Without an argument
# this is a platform probe: Z2R_GV_ELF_FILE override first, then the running
# interpreter (/proc/self/exe — always present on Linux, always the right
# ABI) and well-known binaries. OpenWRT keeps busybox in /bin, Entware on
# Keenetic in /opt/bin — hardcoding either one silently breaks the other.
googlevideo_sniffer_elf_endian() {
  local elf value
  if [ -n "${1:-}" ]; then
    [ -r "$1" ] || return 1
    elf="$1"
  else
    elf=""
    for elf in "${Z2R_GV_ELF_FILE:-}" /proc/self/exe /bin/busybox /opt/bin/busybox /bin/sh /opt/bin/bash /opt/bin/opkg; do
      { [ -n "$elf" ] && [ -r "$elf" ]; } && break
      elf=""
    done
    [ -n "$elf" ] || return 1
  fi
  if command -v hexdump >/dev/null 2>&1; then
    value="$(hexdump -v -s 5 -n 1 -e '1/1 "%u"' "$elf" 2>/dev/null)"
  elif command -v od >/dev/null 2>&1; then
    value="$(dd if="$elf" bs=1 skip=5 count=1 2>/dev/null | od -b 2>/dev/null | awk 'NR==1 {print $2; exit}')"
  else
    return 1
  fi
  case "$value" in
    001|1) echo little; return 0 ;;
    002|2) echo big; return 0 ;;
    *) return 1 ;;
  esac
}

googlevideo_sniffer_elf_identity() {
  local binary="${1:-}" bytes
  [ -r "$binary" ] || return 1
  if command -v hexdump >/dev/null 2>&1; then
    bytes="$(hexdump -v -n 20 -e '1/1 "%u "' "$binary" 2>/dev/null)" || return 1
  elif command -v od >/dev/null 2>&1; then
    bytes="$(dd if="$binary" bs=1 count=20 2>/dev/null | od -b 2>/dev/null | awk '
      function octal(s, i, n) { n=0; for(i=1;i<=length(s);i++) n=n*8+substr(s,i,1); return n }
      { for(i=2;i<=NF;i++) if ($i ~ /^[0-7][0-7][0-7]$/) printf "%d ", octal($i) }
    ')" || return 1
  else
    return 1
  fi
  printf '%s\n' "$bytes" | awk '
    NF == 20 && $1 == 127 && $2 == 69 && $3 == 76 && $4 == 70 {
      class=$5; data=$6; lo=$19; hi=$20
      if (data == 1) machine=lo + hi * 256
      else if (data == 2) machine=lo * 256 + hi
      else exit 1
      printf "%d:%d:%d", class, data, machine
    }
  '
}

# Package manager config is independent evidence of the platform ABI:
# Entware reports mipsel-3.4 / mips-3.4, OpenWRT mipsel_24kc / mips_24kc etc.
# The first non-generic line (highest priority) is the platform itself.
googlevideo_sniffer_opkg_endian() {
  command -v opkg >/dev/null 2>&1 || return 1
  local arch
  arch="$(opkg print-architecture 2>/dev/null | awk '$2 != "all" && $2 != "noarch" {print $2; exit}')"
  case "$arch" in
    mipsel*|mipsle*) echo little; return 0 ;;
    mips*) echo big; return 0 ;;
  esac
  return 1
}

googlevideo_sniffer_binary_matches_arch() {
  local arch="${1:-}" binary="${2:-${ZATOR_ROOT:-/opt/zator}/tools/bin/googlevideo-dns-sniffer}" identity expected_class expected_machine data
  [ -x "$binary" ] || return 1
  case "$arch" in
    arm) expected_class=1; expected_machine=40; data=1 ;;
    arm64) expected_class=2; expected_machine=183; data=1 ;;
    lexra|mipselsf) expected_class=1; expected_machine=8; data=1 ;;
    mipssf) expected_class=1; expected_machine=8; data=2 ;;
    mips64) expected_class=2; expected_machine=8; data=2 ;;
    ppc) expected_class=1; expected_machine=20; data=2 ;;
    x86) expected_class=1; expected_machine=3; data=1 ;;
    x86_64) expected_class=2; expected_machine=62; data=1 ;;
    riscv64) expected_class=2; expected_machine=243; data=1 ;;
    *) return 1 ;;
  esac
  identity="$(googlevideo_sniffer_elf_identity "$binary")" || {
    # Some minimal OpenWrt images ship neither hexdump nor od. In that case,
    # let the kernel validate the executable ABI with the collector's
    # side-effect-free DNS replay mode.
    "$binary" --replay </dev/null >/dev/null 2>&1
    return $?
  }
  [ "$identity" = "$expected_class:$data:$expected_machine" ]
}

googlevideo_sniffer_ensure_installed() {
  local arch
  arch="$(googlevideo_sniffer_arch)" || return 1
  if googlevideo_sniffer_binary_matches_arch "$arch" && googlevideo_sniffer_runtime_capable; then return 0; fi
  googlevideo_log "sniffer_upgrade_required expected=$arch runtime=wssize-runtime-v1"
  googlevideo_sniffer_install || return 1
  googlevideo_sniffer_binary_matches_arch "$arch" && googlevideo_sniffer_runtime_capable || {
    googlevideo_log "sniffer_arch_mismatch_after_install expected=$arch"
    return 1
  }
}

googlevideo_sniffer_runtime_capable() {
  # Old binaries treat unknown CLI options as capture mode. Inspect the protocol
  # marker without executing an unknown option on a privileged installed binary.
  LC_ALL=C grep -Fq 'wssize-runtime-v1' "${1:-${ZATOR_ROOT:-/opt/zator}/tools/bin/googlevideo-dns-sniffer}"
}

googlevideo_sniffer_arch() {
  local machine cpu
  machine="$(uname -m 2>/dev/null)"
  case "$machine" in
    aarch64|arm64) echo arm64 ;;
    arm|armv6l|armv7l|armv8l) echo arm ;;
    mips64) echo mips64 ;;
    mipsel*|mipsle*)
      cpu="$(tr '[:upper:]' '[:lower:]' <"${Z2R_GV_CPUINFO:-/proc/cpuinfo}" 2>/dev/null)"
      case "$cpu" in *lexra*|*5281*) echo lexra ;; *) echo mipselsf ;; esac ;;
    mips*)
      cpu="$(tr '[:upper:]' '[:lower:]' <"${Z2R_GV_CPUINFO:-/proc/cpuinfo}" 2>/dev/null)"
      case "$cpu" in
        *lexra*|*5281*) echo lexra ;;
        *)
          # uname(2) on MIPS returns "mips" with no endianness — resolve it
          # from the running binary's ELF header, then from opkg's platform
          # architecture. Little-endian is the last-resort guess (MT762x and
          # friends dominate the router space); the warning keeps it visible.
          case "$(googlevideo_sniffer_elf_endian)" in
            little) echo mipselsf ;;
            big) echo mipssf ;;
            *)
              case "$(googlevideo_sniffer_opkg_endian)" in
                little) echo mipselsf ;;
                big) echo mipssf ;;
                *)
                  echo "googlevideo: MIPS endianness not detected (uname=$(uname -m 2>/dev/null), no ELF/opkg evidence), assuming little-endian" >&2
                  echo mipselsf
                  ;;
              esac
              ;;
          esac
          ;;
      esac
      ;;
    powerpc|ppc) echo ppc ;;
    i386|i486|i586|i686) echo x86 ;;
    x86_64|amd64) echo x86_64 ;;
    riscv64) echo riscv64 ;;
    *) return 1 ;;
  esac
}

googlevideo_local_collection_supported() {
  case "${1:-}" in WRT|entware|VPS) return 0 ;; *) return 1 ;; esac
}

# Tar-based core updates must restore the zapret2 callback as well as the
# listener binary; zapret2 upgrades can remove this file from init.d.
googlevideo_listener_hook_install() {
  local init_root="${ZAPRET2_ROOT:-/opt/zapret2}/init.d" source="${ZATOR_ROOT:-/opt/zator}/tools/wssize-ramp-firewall.sh" dest
  [ -x "$source" ] || return 0
  case "${OSystem:-}" in
    WRT) dest="$init_root/openwrt/custom.d/90-z2r-wssize-ramp.sh" ;;
    entware|VPS) dest="$init_root/sysv/custom.d/90-z2r-wssize-ramp.sh" ;;
    *)
      # Detect OpenWrt from the platform marker alone. During standalone beta
      # deployment PATH can be restricted, so requiring `ubus` in PATH can
      # silently skip the startup hook even though procd will run it later.
      if [ -r /etc/openwrt_release ]; then
        dest="$init_root/openwrt/custom.d/90-z2r-wssize-ramp.sh"
      elif [ -x "$init_root/sysv/zapret2" ]; then
        dest="$init_root/sysv/custom.d/90-z2r-wssize-ramp.sh"
      elif command -v systemctl >/dev/null 2>&1 || [ -d /opt/etc/init.d ]; then
        dest="$init_root/sysv/custom.d/90-z2r-wssize-ramp.sh"
      elif [ -d "$init_root/openwrt" ] && [ ! -d "$init_root/sysv" ]; then
        dest="$init_root/openwrt/custom.d/90-z2r-wssize-ramp.sh"
      elif [ -d "$init_root/sysv" ] && [ ! -d "$init_root/openwrt" ]; then
        dest="$init_root/sysv/custom.d/90-z2r-wssize-ramp.sh"
      else
        return 0
      fi
      ;;
  esac
  [ -d "$init_root" ] || return 0
  mkdir -p "${dest%/*}" || return 1
  cp -f "$source" "$dest" && chmod 755 "$dest"
}

googlevideo_sniffer_install() {
  local arch base fallback tracking tmp compressed size release reason
  [ "${Z2R_OFFLINE:-0}" != 1 ] || return 0
  arch="$(googlevideo_sniffer_arch)" || {
    echo "Googlevideo sniffer: не удалось определить архитектуру платформы ($(uname -m 2>/dev/null)), установка пропущена." >&2
    return 1
  }
  base="${Z2R_GV_SNIFFER_RELEASE_BASE:-}"
  fallback=""
  if [ -z "$base" ]; then
    tracking="$(sed -n 's/^TRACKING="\([A-Za-z0-9._-]*\)"$/\1/p' "${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/deploy/version.env" 2>/dev/null | head -n1)"
    if [ -n "$tracking" ] && [ "$tracking" != latest ]; then
      base="https://github.com/AloofLibra/zator/releases/download/$tracking"
      fallback="https://github.com/AloofLibra/zator/releases/download/latest"
    else
      base="https://github.com/AloofLibra/zator/releases/download/latest"
    fi
  fi
  mkdir -p "${ZATOR_ROOT:-/opt/zator}/tools/bin" || {
    echo "Googlevideo sniffer: не удалось создать каталог ${ZATOR_ROOT:-/opt/zator}/tools/bin." >&2
    return 1
  }
  tmp="${ZATOR_ROOT:-/opt/zator}/tools/bin/googlevideo-dns-sniffer.tmp.$$"
  compressed="$tmp.gz"
  # Every failure path leaves a visible reason — silent skips here cost hours
  # of debugging (the release binary can also outgrow the size cap on CI).
  reason="не удалось скачать z2r-googlevideo-dns-sniffer-linux-$arch.gz (нет curl/wget или источник недоступен)"
  for release in "$base" "$fallback"; do
    [ -n "$release" ] || continue
    reason="не удалось скачать z2r-googlevideo-dns-sniffer-linux-$arch.gz с $release"
    if { if command -v curl >/dev/null 2>&1; then
           curl -fLsS --connect-timeout 8 --max-time 30 "$release/z2r-googlevideo-dns-sniffer-linux-$arch.gz" -o "$compressed" 2>/dev/null
         elif command -v wget >/dev/null 2>&1; then
           wget -q -T 30 -O "$compressed" "$release/z2r-googlevideo-dns-sniffer-linux-$arch.gz" 2>/dev/null
         else
           false
         fi
       } && gzip -t "$compressed" 2>/dev/null; then
      gzip -dc "$compressed" > "$tmp" 2>/dev/null || { reason="повреждённый архив с $release"; continue; }
      size="$(wc -c < "$tmp" | tr -d ' ')"
      case "$size" in ''|*[!0-9]*) reason="нечитаемый размер артефакта с $release"; continue ;; esac
      if [ "$size" -le 143360 ] && [ -s "$tmp" ]; then
        if chmod 755 "$tmp" && googlevideo_sniffer_binary_matches_arch "$arch" "$tmp" && googlevideo_sniffer_runtime_capable "$tmp"; then
          mv -f "$tmp" "${ZATOR_ROOT:-/opt/zator}/tools/bin/googlevideo-dns-sniffer" && reason="" && break
        fi
        reason="артефакт с $release не подходит архитектуре $arch или не поддерживает IP-фильтрацию Ramp"
        googlevideo_log "sniffer_download_invalid arch=$arch release=$release"
      else
        reason="артефакт с $release отброшен: ${size:-?} байт при лимите 143360"
      fi
    fi
  done
  [ -z "$reason" ] || echo "Googlevideo sniffer: бинарник не установлен ($reason)." >&2
  rm -f "$tmp" "$compressed"
  [ -z "$reason" ] && return 0
  googlevideo_log "sniffer_download_failed arch=$arch tracking=${tracking:-latest}"
  return 1
}

googlevideo_hostname_valid() {
  local host="${1,,}"
  host="${host%.}"
  case "$host" in
    *[!a-z0-9.-]*|.*|*..*|*.) return 1 ;;
    *.googlevideo.com) [ "$host" != googlevideo.com ] ;;
    *) return 1 ;;
  esac
}

# Event payload is passed as discrete fields by the UBus listener. Local
# observations live on tmpfs and never get merged into the central feed file.
_googlevideo_observe_local_locked() {
  local host="${1,,}" ip="$2" ttl="$3" now expires tmp central=0 set_rc=0
  host="${host%.}"
  googlevideo_hostname_valid "$host" || { googlevideo_log "observation rejected reason=hostname host=$host ip=$ip"; return 1; }
  [ "${4:-A}" = A ] || { googlevideo_log "observation rejected reason=record_type host=$host ip=$ip type=${4:-A}"; return 1; }
  googlevideo_ipv4_public "$ip" || { googlevideo_log "observation rejected reason=non_public_ip host=$host ip=$ip"; return 1; }
  case "$ttl" in ''|*[!0-9]*) googlevideo_log "observation rejected reason=ttl host=$host ip=$ip"; return 1 ;; esac
  [ "${#ttl}" -le 6 ] || ttl=604800
  ttl=$((10#$ttl))
  [ "$ttl" -gt 0 ] || { googlevideo_log "observation rejected reason=zero_ttl host=$host ip=$ip"; return 1; }
  [ "$ttl" -le 604800 ] || ttl=604800
  # Preserve the DNS observation even if a platform's kernel set is unavailable.
  if [ -s "$GOOGLEVIDEO_IPS_FILE" ] && grep -Fxq "$ip" "$GOOGLEVIDEO_IPS_FILE"; then
    central=1
  fi
  now="$(date +%s)"; expires=$((now + ttl))
  mkdir -p "${GOOGLEVIDEO_LOCAL_FILE%/*}" || return 1
  tmp="${GOOGLEVIDEO_LOCAL_FILE}.tmp.$$"
  awk -F '\t' -v h="$host" -v ip="$ip" -v now="$now" '$3>now && !($1==h && $2==ip) {print}' "$GOOGLEVIDEO_LOCAL_FILE" 2>/dev/null > "$tmp" || :
  printf '%s\t%s\t%s\t%s\n' "$host" "$ip" "$expires" "$now" >> "$tmp"
  # Bound tmpfs state; newest rows survive.
  tail -n 8192 "$tmp" > "${tmp}.bounded" && mv -f "${tmp}.bounded" "$tmp" && mv -f "$tmp" "$GOOGLEVIDEO_LOCAL_FILE"
  googlevideo_kernel_set_add "$ip" "$ttl" "$central" || {
    set_rc=1
    googlevideo_log "set_add_failed host=$host ip=$ip fwtype=$(googlevideo_kernel_fwtype)"
  }
  [ "$set_rc" = 1 ] || _googlevideo_native_file_add_locked "$ip" || {
    set_rc=1
    googlevideo_log "native_file_add_failed host=$host ip=$ip"
  }
  # Queue hostname/IP history even when the IP already appears in the central feed.
  if [ -s "$GOOGLEVIDEO_REPORTED_FILE" ] && awk -F '\t' -v h="$host" -v ip="$ip" -v cutoff="$((now - 2592000))" '$1==h && $2==ip && $3>=cutoff {found=1; exit} END {exit !found}' "$GOOGLEVIDEO_REPORTED_FILE"; then
    googlevideo_log "observation host=$host ip=$ip result=already_reported"
    return "$set_rc"
  fi
  # Keep a telemetry spool independent of the DNS/kernel TTL. It lives in tmpfs
  # and is deleted only after the server acknowledges the batch.
  mkdir -p "${GOOGLEVIDEO_PENDING_FILE%/*}" || { googlevideo_log "queue_error host=$host ip=$ip reason=mkdir"; return 1; }
  # Repeated DNS answers for one address must not grow the spool continuously.
  local candidate
  for candidate in "$GOOGLEVIDEO_PENDING_FILE" "$GOOGLEVIDEO_PENDING_FILE".sending.* "${GOOGLEVIDEO_PENDING_FILE%/*}"/pending.retry.*; do
    [ -s "$candidate" ] || continue
    if awk -F '\t' -v ip="$ip" -v h="$host" '$1==ip && $3==h {found=1; exit} END {exit !found}' "$candidate"; then
      googlevideo_log "observation host=$host ip=$ip result=already_queued"
      return "$set_rc"
    fi
  done
  printf '%s\t%s\t%s\n' "$ip" "$now" "$host" >> "$GOOGLEVIDEO_PENDING_FILE" || { googlevideo_log "queue_error host=$host ip=$ip reason=append"; return 1; }
  googlevideo_log "observation host=$host ip=$ip result=queued observed_at=$now central_ip=$central"
  if [ "$(wc -l < "$GOOGLEVIDEO_PENDING_FILE")" -gt 8192 ]; then
    tmp="${GOOGLEVIDEO_PENDING_FILE}.tmp.$$"
    tail -n 8192 "$GOOGLEVIDEO_PENDING_FILE" > "$tmp" && mv -f "$tmp" "$GOOGLEVIDEO_PENDING_FILE" || rm -f "$tmp"
  fi
  [ "$central" = 0 ] || return "$set_rc"
  return "$set_rc"
}

googlevideo_observe_local() {
  googlevideo_with_sync_lock _googlevideo_observe_local_locked "$@"
}

googlevideo_ips_validate() {
  local file="$1" line count=0 oldifs octet
  [ -s "$file" ] && [ "$(wc -c < "$file")" -le 262144 ] || return 1
  IFS= read -r line < "$file" || return 1
  case "$line" in '# googlevideo IPv4; generated='*) ;; *) return 1 ;; esac
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    case "$line" in *[!0-9.]*|.*|*.|*..*) return 1 ;; esac
    oldifs="$IFS"; IFS=.; set -- $line; IFS="$oldifs"
    [ "$#" -eq 4 ] || return 1
    for octet in "$@"; do
      case "$octet" in 0|[1-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5]) ;; *) return 1 ;; esac
    done
    googlevideo_ipv4_public "$line" || return 1
    count=$((count + 1))
    [ "$count" -le 8192 ] || return 1
  done < <(tail -n +2 "$file")
  [ "$count" -gt 0 ]
}

googlevideo_runtime_validate() {
  local file="$1" line count=0
  [ -s "$file" ] && [ "$(wc -c < "$file")" -le 262144 ] || return 1
  IFS= read -r line < "$file" || return 1
  case "$line" in '# googlevideo IPv4; generated=runtime'*) ;; *) return 1 ;; esac
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    googlevideo_ipv4_public "$line" || return 1
    count=$((count + 1)); [ "$count" -le 8192 ] || return 1
  done < <(tail -n +2 "$file")
}

googlevideo_ipv4_public() {
  local a b c d oldifs="$IFS"
  case "$1" in ''|*[!0-9.]*|.*|*.|*..*) return 1 ;; esac
  IFS=.; set -- $1; IFS="$oldifs"
  [ "$#" -eq 4 ] || return 1
  a="$1"; b="$2"; c="$3"; d="$4"
  for octet in "$@"; do
    case "$octet" in 0|[1-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5]) ;; *) return 1 ;; esac
  done
  case "$a" in 0|10|127|224|225|226|227|228|229|230|231|232|233|234|235|236|237|238|239|240|241|242|243|244|245|246|247|248|249|250|251|252|253|254|255) return 1 ;; esac
  [ "$a" -eq 169 ] && [ "$b" -eq 254 ] && return 1
  [ "$a" -eq 172 ] && [ "$b" -ge 16 ] && [ "$b" -le 31 ] && return 1
  [ "$a" -eq 192 ] && [ "$b" -eq 168 ] && return 1
  [ "$a" -eq 192 ] && [ "$b" -eq 0 ] && [ "$c" -le 2 ] && return 1
  [ "$a" -eq 192 ] && [ "$b" -eq 88 ] && [ "$c" -eq 99 ] && return 1
  [ "$a" -eq 192 ] && [ "$b" -eq 31 ] && [ "$c" -eq 196 ] && return 1
  [ "$a" -eq 192 ] && [ "$b" -eq 52 ] && [ "$c" -eq 193 ] && return 1
  [ "$a" -eq 192 ] && [ "$b" -eq 175 ] && [ "$c" -eq 48 ] && return 1
  [ "$a" -eq 198 ] && { [ "$b" -eq 18 ] || [ "$b" -eq 19 ]; } && return 1
  [ "$a" -eq 198 ] && [ "$b" -eq 51 ] && [ "$c" -eq 100 ] && return 1
  [ "$a" -eq 203 ] && [ "$b" -eq 0 ] && [ "$c" -eq 113 ] && return 1
  [ "$a" -eq 100 ] && [ "$b" -ge 64 ] && [ "$b" -le 127 ] && return 1
  return 0
}

googlevideo_ips_count() {
  [ -s "$GOOGLEVIDEO_IPS_FILE" ] || { printf '0\n'; return; }
  awk '!/^#/ && NF==1 {n++} END {print n+0}' "$GOOGLEVIDEO_IPS_FILE"
}

# The native nfqws2 file is the additive runtime generation. Kernel members are
# installed first; only then is this file atomically published.
_googlevideo_native_file_add_locked() {
  local ip="$1"
  googlevideo_ipv4_public "$ip" || return 1
  _googlevideo_runtime_publish_locked "$GOOGLEVIDEO_IPS_FILE" "$ip"
}

googlevideo_native_file_add() {
  googlevideo_with_sync_lock _googlevideo_native_file_add_locked "$1"
}

googlevideo_runtime_sync_kernel() {
  googlevideo_with_sync_lock _googlevideo_runtime_publish_locked "$GOOGLEVIDEO_IPS_FILE"
}

googlevideo_ips_build_generation() {
  local source="$1" output="$2" extra="${3:-}" now fwtype table
  now=$(date +%s)
  mkdir -p "${output%/*}" || return 1
  [ ! -e "$source" ] || googlevideo_ips_validate "$source" || return 1
  [ ! -e "$GOOGLEVIDEO_RUNTIME_IPSET" ] || googlevideo_runtime_validate "$GOOGLEVIDEO_RUNTIME_IPSET" || return 1
  {
    printf '# googlevideo IPv4; generated=runtime\n'
    awk '!/^#/ && NF==1 {print $1}' "$source" 2>/dev/null || :
    awk '!/^#/ && NF==1 {print $1}' "$GOOGLEVIDEO_RUNTIME_IPSET" 2>/dev/null || :
    awk -F '\t' -v now="$now" '$3 ~ /^[0-9]+$/ && $3>now {print $2}' "$GOOGLEVIDEO_LOCAL_FILE" 2>/dev/null || :
    [ -z "$extra" ] || printf '%s\n' "$extra"
    # dnsmasq owns this TTL-based source set, never the active late-queue set.
    fwtype=$(googlevideo_kernel_fwtype)
    if [ "$fwtype" = iptables ]; then
      ipset save z2r_googlevideo4 2>/dev/null | awk '$1=="add" && $2=="z2r_googlevideo4" {print $3}' || :
    elif [ "$fwtype" = nftables ]; then
      table=$(googlevideo_nft_table_name)
      nft list set inet "$table" z2r_googlevideo4 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' || :
    fi
  } | awk 'NF && !seen[$0]++' > "$output" || return 1
  googlevideo_runtime_validate "$output"
}

_googlevideo_runtime_publish_locked() {
  local tmp="${GOOGLEVIDEO_RUNTIME_IPSET}.generation.${BASHPID:-$$}"
  [ -f "${GOOGLEVIDEO_RUNTIME_IPSET}.ready" ] || return 1
  if ! googlevideo_ips_build_generation "$1" "$tmp" "${2:-}" || ! googlevideo_active_set_sync "$tmp"; then
    rm -f "$tmp"; return 1
  fi
  # Avoid reloading an unchanged native filter on every collector tick.
  if cmp -s "$tmp" "$GOOGLEVIDEO_RUNTIME_IPSET"; then rm -f "$tmp"; return 0; fi
  chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$GOOGLEVIDEO_RUNTIME_IPSET" || { rm -f "$tmp"; return 1; }
}

googlevideo_active_set_sync() {
  local source="$1" fwtype table tmp missing attempt
  fwtype=$(googlevideo_kernel_fwtype)
  case "$fwtype" in
    iptables)
      ipset create z2r_wssize4 hash:ip family inet maxelem 8192 -exist || return 1
      awk '!/^#/ && NF==1 {print "add z2r_wssize4 " $1 " -exist"}' "$source" | ipset restore -exist
      ;;
    nftables)
      table=$(googlevideo_nft_table_name)
      case "$table" in ''|*[!a-zA-Z0-9_]*) return 1 ;; esac
      nft list set inet "$table" z2r_wssize4 >/dev/null 2>&1 ||
        nft add set inet "$table" z2r_wssize4 '{ type ipv4_addr; size 8192; }' || return 1
      tmp="${GOOGLEVIDEO_RUNTIME_IPSET}.nft.${BASHPID:-$$}"
      for attempt in 1 2; do
        missing=$( { nft list set inet "$table" z2r_wssize4 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' || :
          printf '#Z2R_IP_END\n'
          awk '!/^#/ && NF==1 {print $1}' "$source"
        } | awk '$0=="#Z2R_IP_END" {phase=1; next} !phase {seen[$0]=1; next} !seen[$0] {print}') || return 1
        [ -n "$missing" ] || return 0
        printf '%s\n' "$missing" | awk -v t="$table" 'BEGIN {printf "add element inet %s z2r_wssize4 { ",t} {if(n++)printf ", "; printf "%s",$0} END {print " }"}' > "$tmp" || return 1
        if nft -f "$tmp"; then rm -f "$tmp"; return 0; fi
      done
      rm -f "$tmp"; return 1
      ;;
    *) return 1 ;;
  esac
}

googlevideo_nft_table_name() {
  local table="${GOOGLEVIDEO_KERNEL_NFT_TABLE:-${ZAPRET_NFT_TABLE:-}}"
  if [ -z "$table" ]; then
    table="$(config_get_var "${ZAPRET2_ROOT:-/opt/zapret2}/config" ZAPRET_NFT_TABLE 2>/dev/null || true)"
  fi
  printf '%s\n' "${table:-zapret2}"
}

googlevideo_kernel_fwtype() {
  local fwtype="${GOOGLEVIDEO_KERNEL_FWTYPE:-}" config="${ZAPRET2_ROOT:-/opt/zapret2}/config" table
  if [ -z "$fwtype" ] && type config_get_var >/dev/null 2>&1; then
    fwtype="$(config_get_var "$config" FWTYPE 2>/dev/null || true)"
  fi
  if [ -z "$fwtype" ] && [ -r "$config" ]; then
    fwtype="$(sed -n 's/^[[:space:]]*FWTYPE[[:space:]]*=[[:space:]]*//p' "$config" | sed -n '1p' | tr -d "\"'[:space:]")"
  fi
  if [ -z "$fwtype" ]; then
    table="$(googlevideo_nft_table_name)"
    if command -v nft >/dev/null 2>&1 && nft list set inet "$table" z2r_googlevideo4 >/dev/null 2>&1; then
      fwtype=nftables
    elif command -v ipset >/dev/null 2>&1 && ipset list z2r_googlevideo4 >/dev/null 2>&1; then
      fwtype=iptables
    fi
  fi
  printf '%s\n' "$fwtype"
}

googlevideo_kernel_set_add() {
  local ip="$1" ttl="$2" central="${3:-0}" fwtype table tmp rc
  [ "$central" = 1 ] && ttl=604800
  [ "$ttl" -ge 3600 ] 2>/dev/null || ttl=3600
  fwtype="$(googlevideo_kernel_fwtype)"
  case "$fwtype" in
    iptables)
      command -v ipset >/dev/null 2>&1 || return 1
      ipset create z2r_googlevideo4 hash:ip family inet timeout 604800 -exist >/dev/null 2>&1 || return 1
      ipset add z2r_googlevideo4 "$ip" timeout "$ttl" -exist >/dev/null 2>&1
      ;;
    nftables)
      command -v nft >/dev/null 2>&1 || return 1
      table="$(googlevideo_nft_table_name)"
      if nft add element inet "$table" z2r_googlevideo4 "{ $ip timeout ${ttl}s }" >/dev/null 2>&1; then
        return 0
      fi
      nft get element inet "$table" z2r_googlevideo4 "{ $ip }" >/dev/null 2>&1 || return 1
      tmp="${TMPDIR:-/tmp}/z2r-googlevideo-set.$$"
      {
        printf 'delete element inet %s z2r_googlevideo4 { %s }\n' "$table" "$ip"
        printf 'add element inet %s z2r_googlevideo4 { %s timeout %ss }\n' "$table" "$ip" "$ttl"
      } > "$tmp" || return 1
      nft -f "$tmp" >/dev/null 2>&1; rc=$?
      rm -f "$tmp"
      return "$rc"
      ;;
    *) return 1 ;;
  esac
}

googlevideo_dnsmasq_has_feature() {
  local feature="$1"
  dnsmasq -v 2>&1 | sed -n 's/^Compile time options:[[:space:]]*//p' | tr ' ' '\n' | grep -Fxq "$feature"
}

googlevideo_dnsmasq_rule_present() {
  local fwtype="$1" table="$2" file="$3" expected
  case "$fwtype" in
    nftables) expected="nftset=/googlevideo.com/4#inet#$table#z2r_googlevideo4" ;;
    iptables) expected="ipset=/googlevideo.com/z2r_googlevideo4" ;;
    *) return 1 ;;
  esac
  grep -Fxq "$expected" "$file"
}

googlevideo_openwrt_dnsmasq_state() {
  local listener="${Z2R_GV_LISTENER:-/opt/zator/tools/googlevideo-dns-listener.sh}" supported=0
  if [ -r /etc/openwrt_release ] && command -v ubus >/dev/null 2>&1 && ubus list 2>/dev/null | grep -Fxq dnsmasq.dns; then
    supported=1
  else
    [ -x "${Z2R_GV_SNIFFER:-/opt/zator/tools/bin/googlevideo-dns-sniffer}" ] && supported=1
  fi
  [ "$supported" = 1 ] || { printf 'unsupported\n'; return 0; }
  if [ -x "$listener" ] && "$listener" status; then
    printf 'enabled\n'
  else
    printf 'disabled\n'
  fi
}

googlevideo_local_last_observation() {
  local row host ip observed now age
  [ -s "$GOOGLEVIDEO_LOCAL_FILE" ] || { printf 'нет наблюдений\n'; return 0; }
  row="$(awk -F '\t' '$4 ~ /^[0-9]+$/ && $4>seen {seen=$4; host=$1; ip=$2} END {if (seen) printf "%s\t%s\t%d\n", host, ip, seen}' "$GOOGLEVIDEO_LOCAL_FILE")"
  [ -n "$row" ] || { printf 'нет наблюдений\n'; return 0; }
  IFS="$(printf '\t')" read -r host ip observed <<EOF
$row
EOF
  now="$(date +%s)"
  age=$((now - observed)); [ "$age" -ge 0 ] || age=0
  printf '%s → %s; %s с назад\n' "$host" "$ip" "$age"
}

googlevideo_local_kernel_ips() {
  local now="$(date +%s)" ip
  [ -s "$GOOGLEVIDEO_LOCAL_FILE" ] || return 0
  awk -F '\t' -v now="$now" '$3>now {print $2}' "$GOOGLEVIDEO_LOCAL_FILE" | sort -u | head -n 128 | while IFS= read -r ip; do
    googlevideo_ipv4_public "$ip" || continue
    [ ! -s "$GOOGLEVIDEO_IPS_FILE" ] || ! grep -Fxq "$ip" "$GOOGLEVIDEO_IPS_FILE" || continue
    printf '%s\n' "$ip"
  done
}

# Called by consented telemetry and the collector's low-rate timer. Successful
# uploads advance the three-hour timer; failed batches remain in tmpfs.
_googlevideo_upload_local_batch() {
  local uuid="$1" force="${2:-0}" ips observations stamp now cache snapshot tmp uploaded retry queue_dir reported_tmp curl_rc=0 http_code=000
  GOOGLEVIDEO_UPLOAD_LAST_COUNT=0
  GOOGLEVIDEO_UPLOAD_LAST_STATUS=disabled
  if [ "${tel_enabled:-0}" != 1 ] || [ -z "${STATS_TOKEN:-}" ]; then
    GOOGLEVIDEO_UPLOAD_LAST_STATUS=consent_or_token_missing
    googlevideo_log "upload skipped reason=consent_or_token_missing consent=${tel_enabled:-0}"
    return 0
  fi
  cache="${Z2R_GV_TMPDIR:-${TMPDIR:-/tmp}/z2r-googlevideo}/googlevideo-upload.ts"
  stamp=0; [ ! -f "$cache" ] || read -r stamp < "$cache"
  now="$(date +%s)"; case "$stamp:$now" in *[!0-9:]*) stamp=0 ;; esac
  case "$GOOGLEVIDEO_UPLOAD_INTERVAL" in ''|*[!0-9]*) GOOGLEVIDEO_UPLOAD_INTERVAL=10800 ;; esac
  [ "$GOOGLEVIDEO_UPLOAD_INTERVAL" -ge 1 ] || GOOGLEVIDEO_UPLOAD_INTERVAL=10800
  if [ "$force" != 1 ] && [ "$force" != force ] && [ $((now - stamp)) -lt "$GOOGLEVIDEO_UPLOAD_INTERVAL" ]; then
    GOOGLEVIDEO_UPLOAD_LAST_STATUS=throttled
    googlevideo_log "upload deferred reason=interval now=$now last=$stamp interval=$GOOGLEVIDEO_UPLOAD_INTERVAL"
    return 0
  fi
  queue_dir="${GOOGLEVIDEO_PENDING_FILE%/*}"
  snapshot=""
  for retry in "$queue_dir"/pending.retry.*; do
    [ -s "$retry" ] || continue
    snapshot="${GOOGLEVIDEO_PENDING_FILE}.sending.$$"
    mv -f "$retry" "$snapshot" 2>/dev/null || { googlevideo_log "upload queue_error reason=claim_retry"; return 0; }
    googlevideo_log "upload claimed source=$(basename "$retry")"
    break
  done
  if [ -z "$snapshot" ] && [ -s "$GOOGLEVIDEO_PENDING_FILE" ]; then
    snapshot="${GOOGLEVIDEO_PENDING_FILE}.sending.$$"
    mv -f "$GOOGLEVIDEO_PENDING_FILE" "$snapshot" 2>/dev/null || { googlevideo_log "upload queue_error reason=claim_pending"; return 0; }
    googlevideo_log "upload claimed source=pending.tsv"
  fi
  [ -n "$snapshot" ] && [ -s "$snapshot" ] || { GOOGLEVIDEO_UPLOAD_LAST_STATUS=no-pending; googlevideo_log "upload skipped reason=no_pending"; return 0; }
  # New rows are ip<TAB>observed_at<TAB>hostname. Older two-column rows are
  # still uploaded as IP-only batches for upgrade compatibility.
  observations="$(awk -F '\t' -v now="$now" '$3!="" && $2+604800>now {print $3 "\t" $1}' "$snapshot" | while IFS="$(printf '\t')" read -r host ip; do
    googlevideo_hostname_valid "$host" && googlevideo_ipv4_public "$ip" || continue
    if [ -s "$GOOGLEVIDEO_REPORTED_FILE" ] && awk -F '\t' -v h="$host" -v ip="$ip" -v cutoff="$((now - 2592000))" '$1==h && $2==ip && $3>=cutoff {found=1; exit} END {exit !found}' "$GOOGLEVIDEO_REPORTED_FILE"; then continue; fi
    printf '%s=%s\n' "$host" "$ip"
  done | sort -u | head -n 24 | awk 'BEGIN { sep="" } NF { printf "%s%s", sep, $0; sep="," } END { print "" }')"
  ips="$(awk -F '\t' -v now="$now" '$3=="" && $2+604800>now {print $1}' "$snapshot" | sort -u | while IFS= read -r ip; do
    googlevideo_ipv4_public "$ip" || continue
    [ ! -s "$GOOGLEVIDEO_IPS_FILE" ] || ! grep -Fxq "$ip" "$GOOGLEVIDEO_IPS_FILE" || continue
    printf '%s\n' "$ip"
  done | head -n 64 | awk 'BEGIN { sep="" } NF { printf "%s%s", sep, $0; sep="," } END { print "" }')"
  if [ -z "$ips" ] && [ -z "$observations" ]; then
    local rows age_valid
    rows="$(wc -l < "$snapshot" | tr -d ' ')"
    age_valid="$(awk -F '\t' -v now="$now" '$2+604800>now {n++} END {print n+0}' "$snapshot")"
    rm -f "$snapshot"
    GOOGLEVIDEO_UPLOAD_LAST_STATUS=no-new
    googlevideo_log "upload discarded rows=$rows age_valid=$age_valid reason=no_valid_unlisted_ips"
    return 0
  fi
  # POSIX-совместимые аргументы curl: файл целиком парсится busybox ash
  # (listener живёт в /bin/sh и вызывается ndm-хуками без bash), поэтому
  # bash-массивы здесь недопустимы. uuid уже сохранён в local выше, $@ после
  # этого блока не используется.
  set -- --data-urlencode "token=$STATS_TOKEN" --data-urlencode "uuid=$uuid"
  [ -z "$ips" ] || set -- "$@" --data-urlencode "ips=$ips"
  [ -z "$observations" ] || set -- "$@" --data-urlencode "observations=$observations"
  googlevideo_log "upload sending legacy_ips=$(printf '%s\n' "$ips" | tr ',' '\n' | awk 'NF{n++} END{print n+0}') host_ip_pairs=$(printf '%s\n' "$observations" | tr ',' '\n' | awk 'NF{n++} END{print n+0}')"
  http_code="$(curl -4 -fsS --connect-timeout 3 --max-time 8 -o /dev/null -w '%{http_code}' \
      "$@" "$GOOGLEVIDEO_INGEST_URL" 2>/dev/null)" || curl_rc=$?
  if [ "$curl_rc" -eq 0 ] && [ "$http_code" -ge 200 ] 2>/dev/null && [ "$http_code" -lt 300 ] 2>/dev/null; then
    mkdir -p "${cache%/*}" || { mv -f "$snapshot" "$queue_dir/pending.retry.$now.$$"; return 1; }
    printf '%s\n' "$now" > "$cache.tmp.$$" && mv -f "$cache.tmp.$$" "$cache" || { rm -f "$cache.tmp.$$"; mv -f "$snapshot" "$queue_dir/pending.retry.$now.$$"; return 1; }
    uploaded="${GOOGLEVIDEO_PENDING_FILE}.uploaded.$$"
    tmp="${GOOGLEVIDEO_PENDING_FILE}.leftover.$$"
    reported_tmp="${GOOGLEVIDEO_REPORTED_FILE}.tmp.$$"
    : > "$uploaded"
    printf '%s\n' "$ips" | tr ',' '\n' | while IFS= read -r ip; do [ -n "$ip" ] && printf '%s\t\n' "$ip"; done >> "$uploaded"
    printf '%s\n' "$observations" | tr ',' '\n' | while IFS='=' read -r host ip; do [ -n "$host" ] && printf '%s\t%s\n' "$ip" "$host"; done >> "$uploaded"
    mkdir -p "${GOOGLEVIDEO_REPORTED_FILE%/*}" || { rm -f "$uploaded"; mv -f "$snapshot" "$queue_dir/pending.retry.$now.$$"; return 1; }
    awk -F '\t' -v cutoff="$((now - 2592000))" '$3>=cutoff {print}' "$GOOGLEVIDEO_REPORTED_FILE" 2>/dev/null > "$reported_tmp" || :
    printf '%s\n' "$observations" | tr ',' '\n' | while IFS='=' read -r host ip; do [ -n "$host" ] && printf '%s\t%s\t%s\n' "$host" "$ip" "$now"; done >> "$reported_tmp"
    tail -n 8192 "$reported_tmp" > "${reported_tmp}.bounded" && mv -f "${reported_tmp}.bounded" "$reported_tmp" && mv -f "$reported_tmp" "$GOOGLEVIDEO_REPORTED_FILE"
    [ ! -s "$GOOGLEVIDEO_IPS_FILE" ] || awk '!/^#/ && NF==1 {print $1 "\t"}' "$GOOGLEVIDEO_IPS_FILE" >> "$uploaded"
    awk -F '\t' -v now="$now" 'NR==FNR {if ($2=="") sent_ip[$1]=1; else sent_pair[$1 SUBSEP $2]=1; next} ($2+604800<=now) || (NF>=3 && sent_pair[$1 SUBSEP $3]) || (NF<3 && sent_ip[$1]) {next} {print}' "$uploaded" "$snapshot" > "$tmp" || { rm -f "$uploaded" "$tmp"; mv -f "$snapshot" "$queue_dir/pending.retry.$now.$$"; return 1; }
    if [ -s "$tmp" ]; then mv -f "$tmp" "$queue_dir/pending.retry.$now.$$"; else rm -f "$tmp"; fi
    rm -f "$uploaded" "$snapshot"
    GOOGLEVIDEO_UPLOAD_LAST_COUNT="$(printf '%s\n%s\n' "$ips" "$observations" | tr ',' '\n' | awk 'NF{n++} END{print n+0}')"
    GOOGLEVIDEO_UPLOAD_LAST_STATUS=uploaded
    googlevideo_log "upload result=accepted http=$http_code legacy_ips=$ips host_ip_pairs=$observations"
  else
    if mv -f "$snapshot" "$queue_dir/pending.retry.$now.$$"; then
      googlevideo_log "upload result=failed curl_rc=$curl_rc http=$http_code retry=pending.retry.$now.$$ legacy_ips=$ips host_ip_pairs=$observations"
    else
      rm -f "$snapshot"
      googlevideo_log "upload result=failed curl_rc=$curl_rc http=$http_code retry=restore_failed snapshot_removed=1 legacy_ips=$ips host_ip_pairs=$observations"
    fi
    GOOGLEVIDEO_UPLOAD_LAST_STATUS=failed
    return 1
  fi
  return 0
}

googlevideo_upload_local_batch() {
  local lock="${Z2R_GV_TMPDIR:-${TMPDIR:-/tmp}/z2r-googlevideo}/googlevideo-upload.lock" rc=0
  mkdir -p "${lock%/*}" || return 1
  mkdir "$lock" 2>/dev/null || return 0
  _googlevideo_upload_local_batch "$@" || rc=$?
  rmdir "$lock" 2>/dev/null || :
  return "$rc"
}

googlevideo_local_spool_has_pending() {
  local retry queue_dir="${GOOGLEVIDEO_PENDING_FILE%/*}"
  [ -s "$GOOGLEVIDEO_PENDING_FILE" ] && return 0
  for retry in "$queue_dir"/pending.retry.*; do [ -s "$retry" ] && return 0; done
  return 1
}

# Recover eligible local observations into the upload queue on explicit send.
# Older three-column rows lack observed_at; infer the oldest possible time
# within the seven-day DNS TTL cap so this migration never refreshes their age.
googlevideo_queue_local_observations() {
  local now host ip expires observed candidate duplicate
  now="$(date +%s)"
  GOOGLEVIDEO_QUEUED_LOCAL_COUNT=0
  [ -s "$GOOGLEVIDEO_LOCAL_FILE" ] || return 0
  mkdir -p "${GOOGLEVIDEO_PENDING_FILE%/*}" || return 1
  while IFS="$(printf '\t')" read -r host ip expires observed; do
    case "$expires" in ''|*[!0-9]*) continue ;; esac
    case "$observed" in ''|*[!0-9]*)
      observed=$((expires - 604800)); [ "$observed" -le "$now" ] || observed="$now"
      ;;
    esac
    [ "$observed" -le "$now" ] || continue
    [ $((now - observed)) -le 604800 ] || continue
    googlevideo_ipv4_public "$ip" || continue
    googlevideo_hostname_valid "$host" || continue
    if [ -s "$GOOGLEVIDEO_REPORTED_FILE" ] && awk -F '\t' -v h="$host" -v ip="$ip" -v cutoff="$((now - 2592000))" '$1==h && $2==ip && $3>=cutoff {found=1; exit} END {exit !found}' "$GOOGLEVIDEO_REPORTED_FILE"; then continue; fi
    duplicate=0
    for candidate in "$GOOGLEVIDEO_PENDING_FILE" "$GOOGLEVIDEO_PENDING_FILE".sending.* "${GOOGLEVIDEO_PENDING_FILE%/*}"/pending.retry.*; do
      [ -s "$candidate" ] || continue
      if awk -F '\t' -v ip="$ip" -v h="$host" '$1==ip && $3==h {found=1; exit} END {exit !found}' "$candidate"; then duplicate=1; break; fi
    done
    [ "$duplicate" = 0 ] || continue
    printf '%s\t%s\t%s\n' "$ip" "$observed" "$host" >> "$GOOGLEVIDEO_PENDING_FILE" || return 1
    GOOGLEVIDEO_QUEUED_LOCAL_COUNT=$((GOOGLEVIDEO_QUEUED_LOCAL_COUNT + 1))
  done < "$GOOGLEVIDEO_LOCAL_FILE"
}

_googlevideo_ips_update_locked() {
  local stamp now tmp generation request rc=1
  mkdir -p "${GOOGLEVIDEO_IPS_FILE%/*}" || return 1
  if [ -s "$GOOGLEVIDEO_IPS_FILE" ]; then
    stamp="$(stat -c %Y "$GOOGLEVIDEO_IPS_FILE" 2>/dev/null || stat -f %m "$GOOGLEVIDEO_IPS_FILE" 2>/dev/null || echo 0)"
    now="$(date +%s)"
    case "$stamp:$now" in *[!0-9:]*) stamp=0 ;; esac
    if [ "${1:-}" != force ] && [ $((now - stamp)) -lt "$GOOGLEVIDEO_IPS_CACHE_TTL" ]; then
      [ -f "${GOOGLEVIDEO_RUNTIME_IPSET}.ready" ] || return 0
      _googlevideo_runtime_publish_locked "$GOOGLEVIDEO_IPS_FILE"
      return $?
    fi
  fi
  tmp="${GOOGLEVIDEO_IPS_FILE}.download.$$"
  generation="${GOOGLEVIDEO_RUNTIME_IPSET}.generation.$$"
  request="${GOOGLEVIDEO_IPS_FILE}.request"
  mkdir -p "${GOOGLEVIDEO_RUNTIME_IPSET%/*}" || return 1
  if [ ! -f "${GOOGLEVIDEO_RUNTIME_IPSET}.ready" ]; then
    # Updating the feed while Ramp is disabled must not activate its profile.
    if curl -4 -fsS --connect-timeout 3 --max-time 10 --max-filesize 262144 "$GOOGLEVIDEO_IPS_URL" -o "$tmp" 2>/dev/null && googlevideo_ips_validate "$tmp"; then
      chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
      mv -f "$tmp" "$GOOGLEVIDEO_IPS_FILE"
      return $?
    fi
    rm -f "$tmp"; return 1
  fi
  if curl -4 -fsS --connect-timeout 3 --max-time 10 --max-filesize 262144 \
      "$GOOGLEVIDEO_IPS_URL" -o "$tmp" 2>/dev/null && googlevideo_ips_validate "$tmp" && googlevideo_ips_build_generation "$tmp" "$generation" && googlevideo_active_set_sync "$generation"; then
    chmod 644 "$generation" 2>/dev/null || true
    mv -f "$generation" "$GOOGLEVIDEO_RUNTIME_IPSET" || { rm -f "$tmp" "$generation"; return 1; }
    mv -f "$tmp" "$GOOGLEVIDEO_IPS_FILE" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    printf '%s\nok\n' "$(date +%s)" > "$request.tmp.$$"
    mv -f "$request.tmp.$$" "$request"
    rc=0
  fi
  rm -f "$tmp" "$generation"
  [ "$rc" = 0 ] || { printf '%s\nfailed\n' "$(date +%s)" > "$request.tmp.$$"; mv -f "$request.tmp.$$" "$request"; }
  return "$rc"
}

googlevideo_ips_update() {
  googlevideo_with_sync_lock _googlevideo_ips_update_locked "$@"
}

googlevideo_kernel_set_sync() {
  local source="${1:-$GOOGLEVIDEO_IPS_FILE}" fwtype table tmp attempt missing
  fwtype="$(config_get_var "${ZAPRET2_ROOT:-/opt/zapret2}/config" FWTYPE 2>/dev/null || true)"
  if [ "$fwtype" = iptables ] && command -v ipset >/dev/null 2>&1; then
    ipset create z2r_googlevideo4 hash:ip family inet timeout 604800 -exist || return 1
    [ -s "$source" ] || return 0
    awk '!/^#/ && NF==1 {print "add z2r_googlevideo4 " $1 " -exist"}' "$source" | ipset restore -exist
    return $?
  fi
  if [ "$fwtype" = nftables ] && command -v nft >/dev/null 2>&1; then
    table="$(googlevideo_nft_table_name)"
    if ! nft list set inet "$table" z2r_googlevideo4 >/dev/null 2>&1; then
      nft add set inet "$table" z2r_googlevideo4 '{ type ipv4_addr; flags timeout; timeout 7d; size 8192; }' || return 1
    fi
    [ -s "$source" ] || return 0
    tmp="${TMPDIR:-/tmp}/z2r-googlevideo-nft.$$"
    for attempt in 1 2; do
      missing="$( { nft list set inet "$table" z2r_googlevideo4 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' || :
        printf '%s\n' '#Z2R_IP_END'
        awk '!/^#/ && NF==1 {print $1}' "$source"
      } | awk '$0 == "#Z2R_IP_END" { phase=1; next } !phase { present[$0]=1; next } NF && !present[$1] { print $1 }' | sort -u)" || { rm -f "$tmp"; return 1; }
      [ -n "$missing" ] || { rm -f "$tmp"; return 0; }
      awk -v table="$table" 'BEGIN {printf "add element inet %s z2r_googlevideo4 { ", table; sep=""} NF {printf "%s%s", sep, $1; sep=", "} END {if (sep!="") print " }"}' <<EOF > "$tmp"
$missing
EOF
      nft -f "$tmp" && { rm -f "$tmp"; return 0; }
    done
    rm -f "$tmp"
    return 1
  fi
  return 0
}

googlevideo_openwrt_sync_central() {
  local fwtype ip
  [ "${OSystem:-}" = WRT ] || return 0
  googlevideo_kernel_set_sync
}

googlevideo_openwrt_dnsmasq() {
  local action="${1:-status}" fwtype section_type marker name domain include table file feature
  command -v uci >/dev/null 2>&1 || return 1
  section_type="$(uci -q get dhcp.z2r_googlevideo 2>/dev/null || true)"
  marker="$(uci -q get dhcp.z2r_googlevideo.z2r_managed 2>/dev/null || true)"
  fwtype="$(config_get_var "${ZAPRET2_ROOT:-/opt/zapret2}/config" FWTYPE 2>/dev/null || true)"
  table="$(googlevideo_nft_table_name)"
  include=/etc/nftables.d/zz-z2r-googlevideo.nft
  case "$action" in
    status)
      [ "$marker" = 1 ] && [ "$section_type" = ipset ] || return 1
      uci -q get dhcp.z2r_googlevideo.domain | grep -Fxq googlevideo.com || return 1
      uci -q get dhcp.z2r_googlevideo.name | grep -Fxq z2r_googlevideo4 || return 1
      case "$fwtype" in nftables) feature=nftset ;; iptables) feature=ipset ;; *) return 1 ;; esac
      googlevideo_dnsmasq_has_feature "$feature" || return 1
      for file in /var/etc/dnsmasq.conf.*; do
        [ -f "$file" ] || continue
        googlevideo_dnsmasq_rule_present "$fwtype" "$table" "$file" && return 0
      done
      return 1
      ;;
    setup)
      [ "${OSystem:-}" = WRT ] || { echo "dnsmasq GGC source is OpenWrt-only" >&2; return 1; }
      if [ -n "$section_type" ] && { [ "$section_type" != ipset ] || [ "$marker" != 1 ]; }; then
        echo "Refusing to change unmanaged UCI section dhcp.z2r_googlevideo" >&2
        return 1
      fi
      if [ "$fwtype" = iptables ]; then
        command -v ipset >/dev/null 2>&1 || { echo "Optional dnsmasq→ipset needs ipset; automatic UBus collection does not" >&2; return 1; }
        googlevideo_dnsmasq_has_feature ipset || { echo "Optional dnsmasq→ipset is unavailable; automatic UBus collection does not need dnsmasq-full" >&2; return 1; }
        ipset create z2r_googlevideo4 hash:ip family inet timeout 604800 -exist || return 1
      elif [ "$fwtype" = nftables ]; then
        googlevideo_dnsmasq_has_feature nftset || { echo "Optional dnsmasq→nftset is unavailable; automatic UBus collection does not need dnsmasq-full" >&2; return 1; }
        googlevideo_kernel_set_sync || return 1
      else
        echo "Unsupported FWTYPE: $fwtype" >&2
        return 1
      fi
      if [ -z "$section_type" ]; then uci set dhcp.z2r_googlevideo=ipset || return 1; fi
      uci set dhcp.z2r_googlevideo.z2r_managed=1 || return 1
      uci -q delete dhcp.z2r_googlevideo.name || true
      uci -q delete dhcp.z2r_googlevideo.domain || true
      uci add_list dhcp.z2r_googlevideo.name=z2r_googlevideo4 || return 1
      uci add_list dhcp.z2r_googlevideo.domain=googlevideo.com || return 1
      if [ "$fwtype" = nftables ]; then
        uci set dhcp.z2r_googlevideo.table="$table"
        uci set dhcp.z2r_googlevideo.table_family=inet
        uci set dhcp.z2r_googlevideo.family=4
      fi
      uci commit dhcp || return 1
      if [ "$fwtype" = nftables ]; then
        if [ -f "$include" ] && grep -q '^# z2r-managed-googlevideo$' "$include"; then rm -f "$include" || return 1; fi
        /etc/init.d/firewall reload >/dev/null 2>&1 || return 1
      fi
      /etc/init.d/dnsmasq restart >/dev/null 2>&1 || return 1
      ;;
    remove)
      [ "$marker" = 1 ] || return 0
      uci -q delete dhcp.z2r_googlevideo || return 1
      uci commit dhcp || return 1
      if [ "$fwtype" = nftables ] && [ -f "$include" ] && grep -q '^# z2r-managed-googlevideo$' "$include"; then
        rm -f "$include" || return 1
        /etc/init.d/firewall reload >/dev/null 2>&1 || true
      fi
      /etc/init.d/dnsmasq restart >/dev/null 2>&1 || return 1
      ;;
    *) return 2 ;;
  esac
}

googlevideo_openwrt_export_local() {
  [ -s "$GOOGLEVIDEO_LOCAL_FILE" ] || return 1
  printf '%s\n' "$GOOGLEVIDEO_LOCAL_FILE"
}
