# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# Network / access checks

# Цвета (определяются глобально в z2r.sh; fallback для автономного запуска)
[ -z "${plain:-}" ] && plain='\033[0m'
[ -z "${red:-}" ] && red='\033[0;31m'
[ -z "${green:-}" ] && green='\033[0;32m'
[ -z "${yellow:-}" ] && yellow='\033[0;33m'
[ -z "${Z2R_CURL_UA:-}" ] && Z2R_CURL_UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/151.0.0.0 Safari/537.36'

get_yt_cluster_domain() {
    local letters_map_a='uzpkfa50vqlgb61wrmhc72xsnid83ytoje94-'
    local letters_map_b='0123456789abcdefghijklmnopqrstuvwxyz-'
    local cluster_codename converted_name
    local i

    for i in 1 2; do
        cluster_codename="$(curl -4 -s -k -A "$Z2R_CURL_UA" --max-time 4 "https://redirector.xn--ngstr-lra8j.com/report_mapping?di=no" | sed -n 's/.*=>[[:space:]]*\([^ (:)]*\).*/\1/p')"
    done

    [ -z "$cluster_codename" ] && {
        echo "Не удалось получить cluster_codename. Используем тогда rr2---sn-4g5ednly.googlevideo.com" >&2
        echo "rr2---sn-4g5ednly.googlevideo.com"
        return
    }

    converted_name="$(printf '%s' "$cluster_codename" | tr "$letters_map_a" "$letters_map_b")"
    echo "rr1---sn-${converted_name}.googlevideo.com"
}

Z2R_TLS_CONNECT_TIMEOUT=3
# Таймауты — env-override, не присвоение: значение задаёт диалог
# (z2r_tls_timeouts_set экспортирует в вызывающей оболочке), и оно обязано
# переживать повторный source — фоновый re-exec суперсвипа source-ит эту
# библиотеку заново и прежним присвоением затирал экспорт обратно в 5/10
# (ревью PR #92).
Z2R_TLS_MAX_TIME="${Z2R_TLS_MAX_TIME:-5}"
Z2R_TLS_DL_RANGE=65536
Z2R_TLS_DL_MAX_TIME="${Z2R_TLS_DL_MAX_TIME:-10}"
Z2R_TLS_DL_SPEED_LIMIT=2048
Z2R_TLS_DL_SPEED_TIME=1

# Таймаут проверок задаётся интерактивно (п.01, автопрогон, суперсвип):
# HEAD = T, докачка = 2T; connect-timeout не трогаем.
z2r_tls_timeouts_set() {
    local t="$1"
    case "$t" in ''|*[!0-9]*) return 2 ;; esac
    [ "$t" -ge 1 ] && [ "$t" -le 60 ] || return 2
    Z2R_TLS_MAX_TIME="$t"
    Z2R_TLS_DL_MAX_TIME=$((t * 2))
    export Z2R_TLS_MAX_TIME Z2R_TLS_DL_MAX_TIME
}

# Бюджеты медиа/QUIC-зондов от выбранного в диалоге таймаута проверок.
# stdout: "<connect> <max>". Connect-фаза следует T (живой кейс пользователя:
# T=10 в диалоге, шапка прогона честно писала «таймаут 10 сек», а медиа-ступени
# умирали ровно на 5.00 с «соединение не установлено» — жёсткий connect-timeout
# срезал повторный SYN до наступления выбранных 10 с; при дропающих SYN
# стратегиях повторное рукопожатие ложится на ~6-7 с). Данные — 2T с прежним
# минимумом 15 (4 МиБ на придушенном wssize-канале); ни одно T не сужает
# прежние 5/15. Оверрайды окружения: Z2R_MEDIA_CONNECT_TIMEOUT /
# Z2R_MEDIA_MAX_TIME (тесты и спец-случаи).
z2r_media_probe_timeouts() {
    local t="${Z2R_TLS_MAX_TIME:-5}" ct mt
    case "$t" in ''|*[!0-9]*) t=5 ;; esac
    ct=5; [ "$t" -le 5 ] || ct="$t"
    mt=$((t * 2)); [ "$mt" -ge 15 ] || mt=15
    printf '%s %s\n' "${Z2R_MEDIA_CONNECT_TIMEOUT:-$ct}" "${Z2R_MEDIA_MAX_TIME:-$mt}"
}

# --- IPv6 ---

# rc: 0 = v6 есть. Z2R_IPV6_AVAILABLE=1|0 — явный override (тесты, изолированный
# прогон: транспорт iptables только v4). Результат кешируется на процесс.
z2r_ipv6_available() {
    case "${Z2R_IPV6_AVAILABLE:-}" in
        1|yes|true) return 0 ;;
        0|no|false|off) return 1 ;;
    esac
    if [ -n "${Z2R_IPV6_STATE:-}" ]; then
        [ "$Z2R_IPV6_STATE" = "1" ]
        return
    fi
    local ok=0
    if command -v ip >/dev/null 2>&1; then
        if ip -6 addr show scope global 2>/dev/null | grep -q 'inet6'; then
            ok=1
            ip -6 route show default 2>/dev/null | grep -q . || ok=0
        fi
    elif [ -r /proc/net/if_inet6 ]; then
        awk '{c=substr($1,1,1); if (c=="2"||c=="3") f=1} END{exit !f}' /proc/net/if_inet6 2>/dev/null && ok=1
    fi
    Z2R_IPV6_STATE="$ok"
    [ "$ok" = 1 ]
}

z2r_ipv6_config_disabled() {
    local cfg="${1:-${ZAPRET2_ROOT:-/opt/zapret2}/config}"
    [ -f "$cfg" ] || return 1
    grep -qE '^DISABLE_IPV6="?1"?' "$cfg"
}

# rc: 0 = AAAA есть, 1 = нет AAAA, 2 = DoH недоступен (решает сам curl -6).
# Результат кешируется на процесс по домену; используется как гейт -6 проб.
z2r_ipv6_aaaa() {
    local domain="$1" key var cached out r
    key="$(printf '%s' "$domain" | tr -c 'A-Za-z0-9' '_')"
    var="Z2R_AAAA_$key"
    cached="${!var:-}"
    case "$cached" in
        0|1|2) return "$cached" ;;
    esac
    r=2
    for src in "https://dns.google/resolve?name=$domain&type=AAAA" "https://8.8.8.8/resolve?name=$domain&type=AAAA"; do
        out="$(curl -4 -s --connect-timeout 3 --max-time 5 -A "$Z2R_CURL_UA" "$src" 2>/dev/null)" || out=""
        if [ -n "$out" ]; then
            if printf '%s' "$out" | grep -qE '"data":"[0-9A-Fa-f]*:[0-9A-Fa-f:]*"'; then r=0; else r=1; fi
            break
        fi
    done
    printf -v "$var" '%s' "$r"
    return "$r"
}


# Функции движка всегда возвращают 0 (вызовы под set -e в z2r.sh):
# код возврата curl передаётся внутри данных, а не статусом функции.

# mkdir атомарно резервирует приватный каталог без зависимости от mktemp.
# В $(...) и фоновых пробах $$ совпадает: коллизии обходим счётчиком.
z2r_tls_tmpdir() (
    umask 077
    local dir i=0
    while [ "$i" -lt 100 ]; do
        dir="${TMPDIR:-/tmp}/z2r_tls.$$.$i"
        if mkdir "$dir" 2>/dev/null; then
            printf '%s\n' "$dir"
            return 0
        fi
        i=$((i + 1))
    done
    echo "Не удалось создать временный каталог TLS в ${TMPDIR:-/tmp}" >&2
    return 1
)

# Только изолированный supersweep задаёт порты; обычные проверки не меняются.
z2r_tls_curl() {
    if [ -n "${Z2R_TLS_LOCAL_PORTS:-}" ]; then
        # Не дать proxy/редиректу увести пробу мимо отдельной NFQUEUE.
        curl --local-port "$Z2R_TLS_LOCAL_PORTS" --noproxy '*' --proxy '' "$@" --no-location
    else
        curl "$@"
    fi
}

z2r_tls_head_once() {
    local url="$1" hdr="$2" fam out rc
    shift 2
    fam="${1:--4}"
    case "$fam" in -4|-6) shift ;; esac
    rc=0
    out="$(z2r_tls_curl "$fam" -s -L -k -g -I -o /dev/null -A "$Z2R_CURL_UA" \
        --connect-timeout "$Z2R_TLS_CONNECT_TIMEOUT" --max-time "$Z2R_TLS_MAX_TIME" \
        -D "$hdr" -w '%{time_total} %{remote_ip}' \
        "$@" "$url" 2>/dev/null)" || rc=$?
    printf '%s|%s\n' "$rc" "${out:-- -}"
}

z2r_tls_probe_version() (
    local url="$1" ver="$2" flags tmp hdr="${3:-}" fam="${4:--4}" raw rc rest time ip first proto code
    case "$ver" in
        12) flags="--tlsv1.2 --tls-max 1.2" ;;
        13) flags="--tlsv1.3" ;;
        *) return 1 ;;
    esac
    if [ -z "$hdr" ]; then
        tmp="$(z2r_tls_tmpdir)" || return 1
        trap 'rm -rf "$tmp"' EXIT
        hdr="$tmp/headers"
    fi
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    : >"$hdr"
    raw="$(z2r_tls_head_once "$url" "$hdr" "$fam" $flags)"
    rc="${raw%%|*}"; rest="${raw#*|}"
    case "$rest" in
        *' '*) time="${rest%% *}"; ip="${rest##* }" ;;
        *) time="-"; ip="-" ;;
    esac
    first="$(grep '^HTTP/' "$hdr" 2>/dev/null | tail -n 1 | tr -d '\r')"
    proto="${first%% *}"; code="${first#* }"; code="${code%% *}"
    [ -n "$proto" ] || proto="-"
    case "$code" in ''|*[!0-9]*) code=000 ;; esac
    printf '%s|%s|%s|%s|%s\n' "$rc" "$code" "$proto" "$time" "$ip"
)

z2r_tls_probe_download() {
    local url="$1" fam="${2:--4}" out rc code rest size time
    rc=0

    out="$(z2r_tls_curl "$fam" -s -L -k -g -o /dev/null -A "$Z2R_CURL_UA" \
        --connect-timeout "$Z2R_TLS_CONNECT_TIMEOUT" --max-time "$Z2R_TLS_DL_MAX_TIME" \
        --speed-limit "$Z2R_TLS_DL_SPEED_LIMIT" --speed-time "$Z2R_TLS_DL_SPEED_TIME" \
        -H "Range: bytes=0-$((Z2R_TLS_DL_RANGE - 1))" \
        -w '%{http_code} %{size_download} %{time_total}' \
        "$url" 2>/dev/null)" || rc=$?
    code="${out%% *}"; rest="${out#* }"; size="${rest%% *}"; time="${rest##* }"
    case "$out" in *' '*) ;; *) size=""; time="" ;; esac
    case "$code" in ''|*[!0-9]*) code=000 ;; esac
    case "$size" in ''|*[!0-9]*) size=0 ;; esac
    [ -n "$time" ] || time="-"
    printf '%s|%s|%s|%s\n' "$rc" "$code" "$size" "$time"
}

z2r_tls_field() {
    local line rest field n
    # Callers request one positive field number; delimiter-free lines pass through.
    [[ "$2" =~ ^0*[1-9][0-9]*$ ]] || return 1
    while IFS= read -r line; do
        rest="$line"; n=$((10#$2))
        case "$line" in
            *'|'*)
                while [ "$n" -gt 1 ]; do
                    case "$rest" in *'|'*) rest="${rest#*|}" ;; *) rest=""; break ;; esac
                    n=$((n - 1))
                done
                field="${rest%%|*}"
                ;;
            *) field="$line" ;;
        esac
        printf '%s\n' "$field"
    done <<< "$1"
}

z2r_tls_code_ok() {
    case "$1" in
        2??|3??) return 0 ;;
        *) return 1 ;;
    esac
}

# Optional $3 names a caller variable; omit it for the original stdout API.
z2r_tls_version_state() {
    local _z2r_rc="$1" _z2r_code="$2" _z2r_state
    if [ "$#" -gt 2 ]; then
        [[ "$3" =~ ^[a-zA-Z_][a-zA-Z_0-9]*$ ]] || return 1
    fi
    if [ "$_z2r_code" != "000" ]; then
        if z2r_tls_code_ok "$_z2r_code"; then _z2r_state=ok; else _z2r_state=http; fi
    else
        case "$_z2r_rc" in
            X) _z2r_state=aborted ;;
            N) _z2r_state=noaddr ;;
            6) _z2r_state=dns ;;
            28) _z2r_state=timeout ;;
            7) _z2r_state=conn ;;
            4) _z2r_state=unsupported ;;
            35|16|53|54|56|60|77) _z2r_state=tls ;;
            *) _z2r_state=none ;;
        esac
    fi
    if [ "$#" -gt 2 ]; then printf -v "$3" '%s' "$_z2r_state"
    else printf '%s\n' "$_z2r_state"; fi
}

# 206/2xx/3xx + rc=0 и любые байты > 0 — тело дошло целиком (страница может
# быть просто меньше запрошенных 64КБ). Обрыв ("cut") — только когда байты
# пошли, но curl закончился ошибкой.
z2r_tls_download_state() {
    local rc="$1" code="$2" size="$3"
    if [ "$code" = "206" ] || z2r_tls_code_ok "$code"; then
        if [ "$size" -gt 0 ]; then
            if [ "$rc" -eq 0 ]; then echo ok; else echo cut; fi
        else
            echo zero
        fi
    else
        if [ "$rc" -eq 0 ]; then echo zero; else echo fail; fi
    fi
}

# Initialize in the owning shell before resolving intervals in $(...).
z2r_poll_sleep_init() {
    case "${Z2R_POLL_FRACTIONAL:-}" in
        0|1) ;;
        *) if sleep 0.001 2>/dev/null; then Z2R_POLL_FRACTIONAL=1; else Z2R_POLL_FRACTIONAL=0; fi ;;
    esac
    export Z2R_POLL_FRACTIONAL
}

z2r_poll_interval() {
    local requested="$1" whole fraction
    if ! [[ "$requested" =~ ^([0-9]+([.][0-9]*)?|[.][0-9]+)$ ]]; then
        printf '1\n'
    elif [ "${Z2R_POLL_FRACTIONAL:-0}" = 1 ]; then
        printf '%s\n' "$requested"
    else
        whole="${requested%%.*}"; fraction="${requested#*.}"
        [ "$fraction" != "$requested" ] || fraction=0
        whole=$((10#${whole:-0}))
        case "$fraction" in *[1-9]*) whole=$((whole + 1)) ;; esac
        [ "$whole" -gt 0 ] || whole=1
        printf '%s\n' "$whole"
    fi
}

z2r_tls_poll_sleep() {
    sleep "${Z2R_TLS_POLL_INTERVAL:-1}"
}

z2r_tls_check_target() (
    local url="$1" fam="${2:--4}" tmp v12 v13 dl dl1 dl2 p12 p13 d1_pid d2_pid peek t0 tls_gap pids
    local rc code rc13 code13 size time unused Z2R_TLS_POLL_INTERVAL
    z2r_poll_sleep_init
    Z2R_TLS_POLL_INTERVAL="$(z2r_poll_interval 0.3)"
    tmp="$(z2r_tls_tmpdir)" || return 1
    trap 'trap "" INT TERM HUP; pids="$(jobs -pr)"; if [ -n "$pids" ]; then kill $pids 2>/dev/null || true; wait $pids 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    z2r_tls_probe_version "$url" 12 "$tmp/h12" "$fam" >"$tmp/v12" 2>/dev/null </dev/null &
    p12=$!
    # Z2R_TLS_PROBE_GAP: интервал между пробами TLS 1.2 и 1.3 — одновременные
    # попытки обеих версий на одну цель читаются ТСПУ как сканер
    tls_gap="${Z2R_TLS_PROBE_GAP:-0}"
    case "$tls_gap" in ''|*[!0-9]*) tls_gap=0 ;; esac
    [ "$tls_gap" -gt 0 ] && sleep "$tls_gap"
    z2r_tls_probe_version "$url" 13 "$tmp/h13" "$fam" >"$tmp/v13" 2>/dev/null </dev/null &
    p13=$!

    t0=$SECONDS
    while [ $((SECONDS - t0)) -lt $((Z2R_TLS_MAX_TIME + 2)) ]; do
        z2r_tls_poll_sleep
        if [ -s "$tmp/v12" ] && [ -s "$tmp/v13" ]; then
            break
        fi
        # Z2R_TLS_WAIT_BOTH=1 (автопрогон): не добиваем вторую пробу — нужен
        # честный статус каждой версии TLS, а не только факт прохода.
        if [ -z "${Z2R_TLS_WAIT_BOTH:-}" ]; then
            if [ -s "$tmp/v12" ] && [ ! -s "$tmp/v13" ]; then
                peek="$(cat "$tmp/v12" 2>/dev/null)" || peek=""
                IFS='|' read -r rc code unused <<< "$peek"
                if z2r_tls_code_ok "$code"; then
                    kill "$p13" 2>/dev/null || true
                    wait "$p13" 2>/dev/null || true
                    break
                fi
            elif [ -s "$tmp/v13" ] && [ ! -s "$tmp/v12" ]; then
                peek="$(cat "$tmp/v13" 2>/dev/null)" || peek=""
                IFS='|' read -r rc code unused <<< "$peek"
                if z2r_tls_code_ok "$code"; then
                    kill "$p12" 2>/dev/null || true
                    wait "$p12" 2>/dev/null || true
                    break
                fi
            fi
        fi
    done
    # Явные pid'ы: голый wait в bash 5.3+ сыплет «pid is not a child of this
    # shell» по уже собранным пробам (kill+wait выше или естественный выход).
    # Явный wait по завершённому ребёнку молча отдаёт сохранённый статус.
    wait "$p12" "$p13" 2>/dev/null || true
    v12="$(cat "$tmp/v12" 2>/dev/null)" || v12=""
    v13="$(cat "$tmp/v13" 2>/dev/null)" || v13=""
    # Пустой файл = проба добита досрочно (вторая версия уже ответила)
    # или упала — помечаем "aborted", а не ложным таймаутом 28.
    [ -n "$v12" ] || v12="X|000|-|-|-"
    [ -n "$v13" ] || v13="X|000|-|-|-"
    dl="skip"
    IFS='|' read -r rc code unused <<< "$v12"
    IFS='|' read -r rc13 code13 unused <<< "$v13"
    if z2r_tls_code_ok "$code" || z2r_tls_code_ok "$code13"; then
        z2r_tls_probe_download "$url" "$fam" >"$tmp/d1" 2>/dev/null </dev/null &
        d1_pid=$!
        wait "$d1_pid" 2>/dev/null || true
        dl1="$(cat "$tmp/d1" 2>/dev/null)" || dl1=""
        [ -n "$dl1" ] || dl1="28|000|0|-"
        dl="$dl1"
        IFS='|' read -r rc code size time unused <<< "$dl1"
        if [ "$(z2r_tls_download_state "$rc" "$code" "$size")" != "ok" ]; then
            z2r_tls_probe_download "$url" "$fam" >"$tmp/d2" 2>/dev/null </dev/null &
            d2_pid=$!
            wait "$d1_pid" "$d2_pid" 2>/dev/null || true
            dl2="$(cat "$tmp/d2" 2>/dev/null)" || dl2=""
            [ -n "$dl2" ] || dl2="28|000|0|-"
            IFS='|' read -r rc code size time unused <<< "$dl2"
            if [ "$(z2r_tls_download_state "$rc" "$code" "$size")" = "ok" ]; then
                dl="$rc|$code|$size|$time|retry"
            fi
        fi
    fi
    printf '%s\n%s\n%s\n' "$v12" "$v13" "$dl"
)

# Обе семьи параллельно: v4-строки первыми (позиционный контракт прежний),
# затем v12_6/v13_6/dl_6. Нет v6 или у домена нет AAAA (rc "N") — только 3 строки.
z2r_tls_check_target_dual() {
    local url="$1" host dir p4 p6 aaaa out
    if ! z2r_ipv6_available; then
        z2r_tls_check_target "$url"
        return 0
    fi
    host="${url#*://}"
    host="${host%%/*}"
    host="${host%%:*}"
    aaaa=2
    if z2r_ipv6_aaaa "$host"; then aaaa=0; else aaaa=$?; fi
    dir="$(z2r_tls_tmpdir)" || return 1
    if [ "$aaaa" = "1" ]; then
        z2r_tls_check_target "$url" -4 >"$dir/out" 2>/dev/null
        printf 'N|000|-|-|-\nN|000|-|-|-\nskip\n' >>"$dir/out"
    else
        ( z2r_tls_check_target "$url" -4 ) >"$dir/v4" 2>/dev/null </dev/null &
        p4=$!
        ( z2r_tls_check_target "$url" -6 ) >"$dir/v6" 2>/dev/null </dev/null &
        p6=$!
        wait "$p4" "$p6" 2>/dev/null || true
        cat "$dir/v4" "$dir/v6" 2>/dev/null >"$dir/out"
    fi
    cat "$dir/out" 2>/dev/null
    rm -rf "$dir"
    return 0
}

# Вердикт по обеим семьям: зелёная любая. v6 без AAAA (rc N) не участвует —
# тогда вердикт ровно прежний по v4.
z2r_tls_verdict_dual() {
    local v12="$1" v13="$2" dl="$3" v12_6="$4" v13_6="$5" dl_6="$6"
    local verdict4 verdict6 tok4 tok6 rc6
    rc6="${v12_6%%|*}"
    if [ -z "$v12_6" ] || [ "$rc6" = "N" ]; then
        z2r_tls_target_verdict "$v12" "$v13" "$dl"
        return 0
    fi
    verdict4="$(z2r_tls_target_verdict "$v12" "$v13" "$dl")"
    verdict6="$(z2r_tls_target_verdict "$v12_6" "$v13_6" "$dl_6")"
    tok4="${verdict4%%|*}"
    tok6="${verdict6%%|*}"
    if [ "$tok4" = "ok" ]; then
        printf '%s\n' "$verdict4"
        return 0
    fi
    if [ "$tok6" = "ok" ]; then
        brief="$(z2r_tls_short_result "$v12" "$v13" "$dl" any)"
        printf 'ok|Сайт доступен только по IPv6 (по IPv4: %s)\n' "${brief#*|}"
        return 0
    fi
    if [ "$tok4" = "warn" ]; then
        printf '%s\n' "$verdict4"
        return 0
    fi
    if [ "$tok6" = "warn" ]; then
        printf 'warn|IPv4 недоступен; по IPv6 работает с ограничениями TLS.\n'
        return 0
    fi
    printf '%s\n' "$verdict4"
}

# Компактный результат автопрогона по обеим семьям; зелёная только v6 —
# суффикс " (IPv6)". Формат прежний: "verdict|текст".
z2r_tls_short_result_dual() {
    local v12="$1" v13="$2" dl="$3" v12_6="$4" v13_6="$5" dl_6="$6" pref="${7:-any}"
    local s4 s6 tok4 tok6 rc6
    s4="$(z2r_tls_short_result "$v12" "$v13" "$dl" "$pref")"
    rc6="${v12_6%%|*}"
    if [ -z "$v12_6" ] || [ "$rc6" = "N" ]; then
        printf '%s\n' "$s4"
        return 0
    fi
    s6="$(z2r_tls_short_result "$v12_6" "$v13_6" "$dl_6" "$pref")"
    tok4="${s4%%|*}"
    tok6="${s6%%|*}"
    if [ "$tok4" = "ok" ]; then
        printf '%s\n' "$s4"
        return 0
    fi
    if [ "$tok6" = "ok" ]; then
        printf 'ok|%s (IPv6)\n' "${s6#*|}"
        return 0
    fi
    if [ "$tok4" = "warn" ]; then
        printf '%s\n' "$s4"
        return 0
    fi
    if [ "$tok6" = "warn" ]; then
        printf '%s\n' "$s6"
        return 0
    fi
    printf '%s\n' "$s4"
}

# Версия строки проверки: "факт|подсказка". Подсказка пустая только при успехе;
# в CLI факт красится жёлтым/зелёным, подсказка — красным (как в эталонном выводе).
# $3 — метка семьи ("IPv6"), попадает в текст факта.
z2r_tls_version_parts() {
    local ver="$1" raw="$2" fam="${3:-}" label
    local rc code proto time state why fact hint unused
    label="$ver${fam:+ ($fam)}"
    IFS='|' read -r rc code proto time unused <<< "$raw"
    z2r_tls_version_state "$rc" "$code" state
    if [ "$ver" = "1.2" ]; then
        why="важно для ТВ и т.п."
    else
        why="важно в основном для всего современного"
    fi
    hint="Проверьте доступность вручную. Возможно ошибка теста."
    case "$state" in
        ok|http) fact="Есть ответ по TLS $label ($why): $proto $code за $time с"; hint="" ;;
        aborted) fact="Проверка остановлена: сайт уже ответил по другой версии TLS"; hint="" ;;
        noaddr) fact="IPv6: у домена нет AAAA-записи — проверка по IPv6 не выполнялась"; hint="" ;;
        dns)
            if [ "$fam" = "IPv6" ]; then
                fact="IPv6: адрес не получен (нет AAAA-записи или системный DNS не отдаёт v6)."
            else
                fact="Нет ответа по TLS $label ($why) Домен не разрешается (DNS)."
            fi
            ;;
        timeout) fact="Нет ответа по TLS $label ($why) Таймаут ${Z2R_TLS_MAX_TIME}сек." ;;
        tls) fact="Нет ответа по TLS $label ($why) Ошибка TLS-рукопожатия." ;;
        conn) fact="Нет ответа по TLS $label ($why) Соединение не устанавливается." ;;
        unsupported) fact="Нет ответа по TLS $label ($why) Локальный curl не поддерживает эту версию TLS." ;;
        *) fact="Нет ответа по TLS $label ($why) curl rc=$rc." ;;
    esac
    printf '%s|%s\n' "$fact" "$hint"
}

z2r_tls_version_text() {
    local parts fact hint
    parts="$(z2r_tls_version_parts "$1" "$2" "${3:-}")"
    fact="${parts%%|*}"; hint="${parts#*|}"
    if [ -n "$hint" ]; then
        printf '%s %s\n' "$fact" "$hint"
    else
        printf '%s\n' "$fact"
    fi
}

z2r_tls_download_parts() {
    local raw="$1" rc code size time state fact hint retry unused
    if [ "$raw" = "skip" ]; then
        printf '|\n'
        return
    fi
    IFS='|' read -r rc code size time retry unused <<< "$raw"
    state="$(z2r_tls_download_state "$rc" "$code" "$size")"
    hint="Проверьте доступность вручную. Возможно ошибка теста."
    case "$state" in
        ok)
            fact="Данные: получено $(ui_bytes_human "$size") за $(ui_seconds_human "$time") (код $code)"
            if [ "$retry" = "retry" ]; then
                fact="Данные: получено $(ui_bytes_human "$size") за $(ui_seconds_human "$time") (код $code) — со второй попытки, первая оборвалась"
            fi
            hint=""
            ;;
        cut) fact="Данные оборвались: получено $(ui_num_group "$size") байт и поток остановился." ;;
        zero)
            if [ "$code" != "000" ]; then
                fact="Данные: код $code, 0 байт — сервер не отдал тело ответа."
            else
                fact="Данные: 0 байт — TLS работает, но тело ответа не приходит."
            fi
            ;;
        fail)
            if [ "$rc" = "28" ]; then
                fact="Данные: таймаут — тело ответа не начало приходать за ${Z2R_TLS_DL_MAX_TIME} сек."
            else
                fact="Данные: скачать не удалось (curl rc=$rc)."
            fi
            ;;
    esac
    printf '%s|%s\n' "$fact" "$hint"
}

z2r_tls_download_text() {
    local parts fact hint
    parts="$(z2r_tls_download_parts "$1")"
    fact="${parts%%|*}"; hint="${parts#*|}"
    if [ -n "$hint" ]; then
        printf '%s %s\n' "$fact" "$hint"
    else
        printf '%s\n' "$fact"
    fi
}

z2r_tls_target_verdict() {
    local v12="$1" v13="$2" dl="$3"
    local rc12 code12 rc13 code13 s12 s13 t12 t13 best dlrc dlcode dlsize dstate reason dltime retry unused
    IFS='|' read -r rc12 code12 unused <<< "$v12"
    IFS='|' read -r rc13 code13 unused <<< "$v13"
    z2r_tls_version_state "$rc12" "$code12" s12
    z2r_tls_version_state "$rc13" "$code13" s13
    case "$s12" in ok|http) t12=1 ;; *) t12=0 ;; esac
    case "$s13" in ok|http) t13=1 ;; *) t13=0 ;; esac
    if [ "$t12" -eq 0 ] && [ "$t13" -eq 0 ]; then
        if [ "$s12" = "dns" ] || [ "$s13" = "dns" ]; then
            reason="домен не разрешается системным DNS; браузер может работать через свой DoH"
        elif [ "$s12" = "tls" ] || [ "$s13" = "tls" ]; then
            reason="TLS-рукопожатие не проходит"
        elif [ "$s12" = "timeout" ] || [ "$s13" = "timeout" ]; then
            reason="нет ответа от сервера (таймаут)"
        else
            reason="соединение не устанавливается"
        fi
        printf 'fail|Нет ответа: %s. Стратегия, скорее всего, не работает. Проверьте доступность вручную. Возможно ошибка теста.' "$reason"
        return
    fi
    if ! z2r_tls_code_ok "$code12" && ! z2r_tls_code_ok "$code13"; then
        if [ "$t12" -eq 1 ]; then best="$code12"; else best="$code13"; fi
        printf 'ok|Доступ есть: TLS работает, сервер ответил кодом %s.' "$best"
        return
    fi
    if [ "$dl" != "skip" ]; then
        IFS='|' read -r dlrc dlcode dlsize dltime retry unused <<< "$dl"
        dstate="$(z2r_tls_download_state "$dlrc" "$dlcode" "$dlsize")"
        if [ "$dstate" = "cut" ]; then
            printf 'fail|TLS работает, но поток данных срезается после %s байт - похоже на блокировку «16кб». Проверьте доступность вручную. Возможно ошибка теста.' "$(ui_num_group "$dlsize")"
            return
        fi
        if [ "$dstate" = "zero" ] || [ "$dstate" = "fail" ]; then
            printf 'fail|TLS работает, но данные не приходят — страница не скачивается. Проверьте доступность вручную. Возможно ошибка теста.'
            return
        fi
        if [ "$retry" = "retry" ]; then
            printf 'warn|Поток иногда срезается — повторное соединение прошло, страница может открываться не с первого раза. Проверьте доступность вручную.'
            return
        fi
    fi
    if [ "$t13" -eq 0 ]; then
        printf 'warn|Сайт отвечает только по TLS 1.2 — TLS 1.3 недоступен, современные браузеры могут не открыться. Проверьте вручную.'
        return
    fi
    printf 'ok|Сайт доступен: TLS работает, данные идут.'
}

# Компактный результат одной стратегии для таблицы автопрогона:
# печатает "verdict|короткий текст" (цвета накладывает вызывающий).
# $4 tls_pref (any|12|13|both, по умолчанию any — старое поведение):
# при 12/13/both зелёным считается только прохождение выбранных версий
# TLS (докачка по-прежнему обязательна), иначе жёлтая с пояснением.
z2r_tls_short_result() {
    local v12="$1" v13="$2" dl="$3" pref="${4:-any}"
    local rc12 code12 rc13 code13 s12 s13 t12 t13 q12 q13 best unused
    local dlrc dlcode dlsize dltime dstate short retry
    IFS='|' read -r rc12 code12 unused <<< "$v12"
    IFS='|' read -r rc13 code13 unused <<< "$v13"
    z2r_tls_version_state "$rc12" "$code12" s12
    z2r_tls_version_state "$rc13" "$code13" s13
    case "$s12" in ok|http) t12=1 ;; *) t12=0 ;; esac
    case "$s13" in ok|http) t13=1 ;; *) t13=0 ;; esac
    q12=0; q13=0
    if z2r_tls_code_ok "$code12"; then q12=1; fi
    if z2r_tls_code_ok "$code13"; then q13=1; fi
    short=""
    if [ "$t12" -eq 0 ] && [ "$t13" -eq 0 ]; then
        if [ "$s12" = "dns" ] || [ "$s13" = "dns" ]; then
            short="нет ответа (DNS)"
        elif [ "$s12" = "tls" ] || [ "$s13" = "tls" ]; then
            short="TLS-рукопожатие не проходит"
        elif [ "$s12" = "timeout" ] || [ "$s13" = "timeout" ]; then
            short="нет ответа (таймаут)"
        else
            short="нет ответа"
        fi
        printf 'fail|%s\n' "$short"
        return
    fi
    if [ "$q12" -eq 0 ] && [ "$q13" -eq 0 ]; then
        if [ "$t12" -eq 1 ]; then best="$code12"; else best="$code13"; fi
        case "$pref" in
            both)
                if [ "$t12" -eq 1 ] && [ "$t13" -eq 1 ]; then
                    printf 'ok|сервер ответил кодом %s (обе версии)\n' "$best"
                elif [ "$t12" -eq 1 ]; then
                    printf 'warn|работает только TLS 1.2, код %s\n' "$best"
                else
                    printf 'warn|работает только TLS 1.3, код %s\n' "$best"
                fi
                ;;
            12)
                if [ "$t12" -eq 1 ]; then
                    printf 'ok|сервер ответил кодом %s\n' "$best"
                else
                    printf 'warn|работает только TLS 1.3, код %s\n' "$best"
                fi
                ;;
            13)
                if [ "$t13" -eq 1 ]; then
                    printf 'ok|сервер ответил кодом %s\n' "$best"
                else
                    printf 'warn|работает только TLS 1.2, код %s\n' "$best"
                fi
                ;;
            *)
                printf 'ok|сервер ответил кодом %s\n' "$best"
                ;;
        esac
        return
    fi
    if [ "$dl" != "skip" ]; then
        IFS='|' read -r dlrc dlcode dlsize dltime retry unused <<< "$dl"
        dstate="$(z2r_tls_download_state "$dlrc" "$dlcode" "$dlsize")"
        case "$dstate" in
            cut) printf 'fail|срез после %s байт\n' "$(ui_num_group "$dlsize")"; return ;;
            zero) printf 'fail|тело не приходит\n'; return ;;
            fail) printf 'fail|докачка не началась\n'; return ;;
            ok)
                if [ "$retry" = "retry" ]; then
                    printf 'warn|срез нестабильный, повтор прошёл\n'
                    return
                fi
                case "$pref" in
                    both)
                        if [ "$q12" -eq 1 ] && [ "$q13" -eq 1 ]; then
                            printf 'ok|данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        elif [ "$q12" -eq 1 ]; then
                            printf 'warn|работает только TLS 1.2, данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        else
                            printf 'warn|работает только TLS 1.3, данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        fi
                        ;;
                    12)
                        if [ "$q12" -eq 1 ]; then
                            printf 'ok|данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        else
                            printf 'warn|работает только TLS 1.3, данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        fi
                        ;;
                    13)
                        if [ "$q13" -eq 1 ]; then
                            printf 'ok|данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        else
                            printf 'warn|работает только TLS 1.2, данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        fi
                        ;;
                    *)
                        printf 'ok|данные %s за %s\n' "$(ui_bytes_human "$dlsize")" "$(ui_seconds_human "$dltime")"
                        ;;
                esac
                return
                ;;
        esac
    fi
    if [ "$t13" -eq 0 ]; then
        printf 'warn|только TLS 1.2\n'
        return
    fi
    printf 'ok|данные идут\n'
}

# Статус одной версии TLS для таблицы автопрогона: "текст|состояние"
# (ok|http|fail|aborted — состояние выбирает цвет вызывающий).
# Для ответивших версий добавляем время ответа, как в выводе пункта 01.
z2r_tls_version_badge() {
    local _z2r_badge_label="$1" _z2r_badge_raw="$2" _z2r_badge_rc _z2r_badge_code _z2r_badge_state
    local _z2r_badge_time _z2r_badge_int _z2r_badge_frac _z2r_badge_btime="" _z2r_badge_proto _z2r_badge_unused _z2r_badge_text
    if [ "$#" -gt 2 ]; then
        [[ "$3" =~ ^[a-zA-Z_][a-zA-Z_0-9]*$ ]] || return 1
    fi
    IFS='|' read -r _z2r_badge_rc _z2r_badge_code _z2r_badge_proto _z2r_badge_time _z2r_badge_unused <<< "$_z2r_badge_raw"
    z2r_tls_version_state "$_z2r_badge_rc" "$_z2r_badge_code" _z2r_badge_state
    case "$_z2r_badge_time" in
        [0-9]*)
            _z2r_badge_int="${_z2r_badge_time%.*}"; _z2r_badge_frac="${_z2r_badge_time#*.}"
            [ "$_z2r_badge_frac" = "$_z2r_badge_time" ] && _z2r_badge_frac=""
            _z2r_badge_btime="${_z2r_badge_int}.${_z2r_badge_frac:0:1}с"
            ;;
    esac
    case "$_z2r_badge_state" in
        ok) _z2r_badge_text="$_z2r_badge_label OK $_z2r_badge_btime|ok" ;;
        http) _z2r_badge_text="$_z2r_badge_label $_z2r_badge_code $_z2r_badge_btime|http" ;;
        aborted) _z2r_badge_text="$_z2r_badge_label -|aborted" ;;
        noaddr) _z2r_badge_text="$_z2r_badge_label -|noaddr" ;;
        *) _z2r_badge_text="$_z2r_badge_label FAIL|fail" ;;
    esac
    if [ "$#" -gt 2 ]; then printf -v "$3" '%s' "$_z2r_badge_text"
    else printf '%s\n' "$_z2r_badge_text"; fi
}

# --- DNS-антиспуф (профиль 10): проверка резолва через nslookup/dig ---

# Эталонные адреса deb.torproject.org (CNAME static.torproject.org), сняты
# 2026-08-31 с настоящего ответа Google DNS. Набор у torproject ротируется:
# совпадение хотя бы одного адреса = ответ настоящий (ok); живые A-записи без
# совпадений = жёлтый (сверить вручную); пусто/NXDOMAIN = подмена или обрыв.
Z2R_DNS_KNOWN_ADDRS="204.8.99.144 204.8.99.146 95.216.163.36 116.202.120.165 116.202.120.166 2620:7:6002:0:466:39ff:fe7f:1826 2620:7:6002:0:466:39ff:fe32:e3dd 2a01:4f8:fff0:4f:266:37ff:feae:3bbc 2a01:4f8:fff0:4f:266:37ff:fe2c:5d19 2a01:4f9:c010:19eb::1"

Z2R_DNS_CHECK_DOMAIN="${Z2R_DNS_CHECK_DOMAIN:-deb.torproject.org}"
Z2R_DNS_CHECK_SERVER="${Z2R_DNS_CHECK_SERVER:-8.8.8.8}"
Z2R_DNS_TOOL="${Z2R_DNS_TOOL:-auto}"
# Серия проб: одиночный ответ у ТСПУ флаки (инъекция не на каждый запрос),
# закономерность видна на серии. Интервал - ТОЛЬКО целые секунды:
# BusyBox sleep на роутерах не умеет дробные значения.
Z2R_DNS_TRIES="${Z2R_DNS_TRIES:-3}"
Z2R_DNS_INTERVAL="${Z2R_DNS_INTERVAL:-1}"

z2r_dns_field() {
    printf '%s' "$1" | awk -F '|' -v f="$2" '{print $f}'
}

# Резолв-проба: dig (+short, тип A) при наличии, иначе nslookup (BusyBox).
z2r_dns_probe() {
    local domain="$1" server="$2"
    if [ "$Z2R_DNS_TOOL" = "nslookup" ] \
       || { [ "$Z2R_DNS_TOOL" = "auto" ] && ! command -v dig >/dev/null 2>&1; }; then
        nslookup "$domain" "$server" 2>&1
    else
        dig +short +time=2 +tries=1 "$domain" "@$server" 2>&1
    fi
}

# Адреса из вывода nslookup/dig: "v4 v4|v6 v6". Адрес резолвера исключается:
# первый Address в шапке nslookup — это сам сервер 8.8.8.8. BusyBox-совместимо
# (без grep-альтернаций и grep -o).
z2r_dns_parse_addrs() {
    awk -v srv="$1" '
        {
            gsub(/[,;()]/, " ")
            for (i = 1; i <= NF; i++) {
                t = $i
                sub(/#.*$/, "", t)
                sub(/:$/, "", t)
                if (t == "" || t == srv || seen[t]) continue
                ok4 = (t ~ /^[0-9][0-9.]*[0-9]$/)
                if (ok4) {
                    n = split(t, a, ".")
                    if (n != 4) ok4 = 0
                    for (j = 1; ok4 && j <= 4; j++)
                        if (a[j] !~ /^[0-9]+$/ || a[j] + 0 > 255) ok4 = 0
                }
                if (ok4) { seen[t] = 1; out4 = out4 " " t; continue }
                if (t ~ /:/ && t ~ /^[0-9A-Fa-f:]+$/) { seen[t] = 1; out6 = out6 " " t }
            }
        }
        END { sub(/^ /, "", out4); sub(/^ /, "", out6); printf "%s|%s\n", out4, out6 }
    '
}

# Проверка одной цели: строка "state|reason|v4|v6|hits".
# state: ok|warn|fail; reason: match|rotate|nxdomain|noanswer|empty.
z2r_dns_check_target() {
    local domain="${1:-$Z2R_DNS_CHECK_DOMAIN}" server="${2:-$Z2R_DNS_CHECK_SERVER}"
    local out rc parsed v4 v6 hits a k
    rc=0; out="$(z2r_dns_probe "$domain" "$server")" || rc=$?
    parsed="$(printf '%s\n' "$out" | z2r_dns_parse_addrs "$server")"
    v4="${parsed%%|*}"
    v6="${parsed#*|}"

    if [ -n "$v4" ]; then
        hits=""
        for a in $v4 $v6; do
            for k in $Z2R_DNS_KNOWN_ADDRS; do
                [ "$a" = "$k" ] && hits="$hits $a"
            done
        done
        if [ -n "$hits" ]; then
            printf 'ok|match|%s|%s|%s\n' "$v4" "$v6" "${hits# }"
        else
            printf 'warn|rotate|%s|%s|\n' "$v4" "$v6"
        fi
        return 0
    fi

    case "$out" in
        *NXDOMAIN*|*"not found"*|*"can't find"*|*"Non-existent"*|*"no answer"*)
            printf 'fail|nxdomain||||\n'
            ;;
        *"timed out"*|*"timeout"*|*"no servers"*|*"refused"*|*"unreachable"*|*"SERVFAIL"*|*"connection"*|*"Failure"*)
            printf 'fail|noanswer||||\n'
            ;;
        *)
            if [ "$rc" -ne 0 ]; then
                printf 'fail|noanswer||||\n'
            else
                printf 'fail|empty||||\n'
            fi
            ;;
    esac
}

# Серия проб с интервалом: одиночный ответ у ТСПУ флаки, вердикт ставим по
# серии (одного настоящего ответа достаточно - стратегия пропускает резолв).
# Выход - две строки: агрегат "state|reason|v4|v6|hits|ok|warn|fail" и
# состояния проб "ok/match fail/nxdomain ..." (по одной на пробу).
z2r_dns_check_series() {
    local domain="${1:-$Z2R_DNS_CHECK_DOMAIN}" server="${2:-$Z2R_DNS_CHECK_SERVER}"
    local i=0 res state reason states=""
    local n_ok=0 n_warn=0 n_fail=0
    local best_v4="" best_v6="" best_hits="" best_reason="" first_fail_reason=""
    while [ "$i" -lt "$Z2R_DNS_TRIES" ]; do
        i=$((i + 1))
        if [ "$i" -gt 1 ] && [ "$Z2R_DNS_INTERVAL" -gt 0 ] 2>/dev/null; then
            sleep "$Z2R_DNS_INTERVAL"
        fi
        res="$(z2r_dns_check_target "$domain" "$server")" || res=""
        state="$(z2r_dns_field "$res" 1)"
        reason="$(z2r_dns_field "$res" 2)"
        states="${states} ${state}/${reason}"
        case "$state" in
            ok)
                n_ok=$((n_ok + 1))
                if [ -z "$best_v4" ]; then
                    best_v4="$(z2r_dns_field "$res" 3)"
                    best_v6="$(z2r_dns_field "$res" 4)"
                    best_hits="$(z2r_dns_field "$res" 5)"
                    best_reason="match"
                fi
                ;;
            warn)
                n_warn=$((n_warn + 1))
                if [ -z "$best_v4" ]; then
                    best_v4="$(z2r_dns_field "$res" 3)"
                    best_v6="$(z2r_dns_field "$res" 4)"
                    best_reason="rotate"
                fi
                ;;
            *)
                n_fail=$((n_fail + 1))
                if [ -z "$first_fail_reason" ]; then
                    first_fail_reason="$reason"
                fi
                ;;
        esac
    done
    if [ "$n_ok" -gt 0 ]; then
        printf 'ok|match|%s|%s|%s|%s|%s|%s\n' "$best_v4" "$best_v6" "$best_hits" "$n_ok" "$n_warn" "$n_fail"
    elif [ "$n_warn" -gt 0 ]; then
        printf 'warn|rotate|%s|%s||%s|%s|%s\n' "$best_v4" "$best_v6" "$n_ok" "$n_warn" "$n_fail"
    else
        printf 'fail|%s||||%s|%s|%s\n' "${first_fail_reason:-empty}" "$n_ok" "$n_warn" "$n_fail"
    fi
    printf '%s\n' "${states# }"
}

z2r_dns_series_text() {
    local res="$1"
    local state reason v4 hits n_ok n_warn n_fail total
    state="$(z2r_dns_field "$res" 1)"; reason="$(z2r_dns_field "$res" 2)"
    v4="$(z2r_dns_field "$res" 3)"; hits="$(z2r_dns_field "$res" 5)"
    n_ok="$(z2r_dns_field "$res" 6)"; n_warn="$(z2r_dns_field "$res" 7)"
    n_fail="$(z2r_dns_field "$res" 8)"
    n_ok=$((n_ok + 0)); n_warn=$((n_warn + 0)); n_fail=$((n_fail + 0))
    total=$((n_ok + n_warn + n_fail))
    case "$state" in
        ok)
            printf 'резолв настоящий в %s из %s проверок (адреса: %s, эталон torproject:%s)\n' \
                "$n_ok" "$total" "$v4" "$hits"
            ;;
        warn)
            printf 'адреса приходят (%s из %s проверок), но не из эталонного набора torproject - возможно, набор сменился. Сверьте вручную: dig +tcp %s @%s\n' \
                "$n_warn" "$total" "$Z2R_DNS_CHECK_DOMAIN" "$Z2R_DNS_CHECK_SERVER"
            ;;
        *)
            case "$reason" in
                nxdomain)
                    printf 'подмена DNS во всех %s проверках: NXDOMAIN/без адресов от %s @ %s\n' \
                        "$total" "$Z2R_DNS_CHECK_DOMAIN" "$Z2R_DNS_CHECK_SERVER"
                    ;;
                noanswer)
                    printf 'DNS не отвечает ни в одной из %s проверок (%s @ %s) - вероятно, дропается оригинал запроса\n' \
                        "$total" "$Z2R_DNS_CHECK_DOMAIN" "$Z2R_DNS_CHECK_SERVER"
                    ;;
                *)
                    printf 'ответ DNS без IPv4-адресов во всех %s проверках (%s @ %s)\n' \
                        "$total" "$Z2R_DNS_CHECK_DOMAIN" "$Z2R_DNS_CHECK_SERVER"
                    ;;
            esac
            ;;
    esac
}

# CLI-вывод для перебора стратегий профиля 10 (цвета как у TLS-проверок):
# по одной короткой строке на пробу + цветной итог по серии.
z2r_dns_check_print() {
    local domain="${1:-$Z2R_DNS_CHECK_DOMAIN}" server="${2:-$Z2R_DNS_CHECK_SERVER}"
    local out res states state color short i=0 s
    echo "Проверка резолва: nslookup ${domain} @ ${server} (${Z2R_DNS_TRIES} проверки, интервал ${Z2R_DNS_INTERVAL} c)"
    out="$(z2r_dns_check_series "$domain" "$server")" || out=""
    res="$(printf '%s\n' "$out" | sed -n 1p)"
    states="$(printf '%s\n' "$out" | sed -n 2p)"
    for s in $states; do
        i=$((i + 1))
        case "$s" in
            ok/*) color="$green"; short="настоящие адреса (эталон torproject)" ;;
            warn/*) color="$yellow"; short="адреса есть, но не из эталона" ;;
            fail/nxdomain) color="$red"; short="подмена: NXDOMAIN/без адресов" ;;
            fail/noanswer) color="$red"; short="таймаут/нет ответа" ;;
            *) color="$red"; short="ответ без IPv4-адресов" ;;
        esac
        echo -e "  [${i}] ${color}${short}${plain}"
    done
    state="$(z2r_dns_field "$res" 1)"
    case "$state" in
        ok) color="$green" ;;
        warn) color="$yellow" ;;
        *) color="$red" ;;
    esac
    echo -e "${color}Итог: $(z2r_dns_series_text "$res")${plain}"
}

# Печать одной TLS-версии (п.01): факт + красная подсказка при неудаче.
z2r_tls_print_version() {
    local ver="$1" raw="$2" fam="${3:-}" parts fact hint st rc code unused
    IFS='|' read -r rc code unused <<< "$raw"
    z2r_tls_version_state "$rc" "$code" st
    case "$st" in
        ok|http) st="$green" ;;
        aborted|noaddr) st="${plain}" ;;
        *) st="$yellow" ;;
    esac
    parts="$(z2r_tls_version_parts "$ver" "$raw" "$fam")"
    fact="${parts%%|*}"; hint="${parts#*|}"
    if [ -n "$hint" ]; then
        echo -e "${st}${fact} ${red}${hint}${plain}"
    else
        echo -e "${st}${fact}${plain}"
    fi
}

z2r_tls_print_download() {
    local raw="$1" parts fact hint cd dlrc dlcode dlsize unused
    IFS='|' read -r dlrc dlcode dlsize unused <<< "$raw"
    case "$(z2r_tls_download_state "$dlrc" "$dlcode" "$dlsize")" in
        ok) cd="$green" ;;
        *) cd="$yellow" ;;
    esac
    parts="$(z2r_tls_download_parts "$raw")"
    fact="${parts%%|*}"; hint="${parts#*|}"
    if [ -n "$hint" ]; then
        echo -e "${cd}${fact} ${red}${hint}${plain}"
    else
        echo -e "${cd}${fact}${plain}"
    fi
}

check_access() {
    local TestURL="$1" out v12 v13 dl v12_6 v13_6 dl_6 verdict vcolor
    if z2r_ipv6_available; then
        out="$(z2r_tls_check_target_dual "$TestURL")"
    else
        out="$(z2r_tls_check_target "$TestURL")"
    fi
    v12="$(printf '%s\n' "$out" | sed -n 1p)"
    v13="$(printf '%s\n' "$out" | sed -n 2p)"
    dl="$(printf '%s\n' "$out" | sed -n 3p)"

    z2r_tls_print_version 1.2 "$v12"
    z2r_tls_print_version 1.3 "$v13"
    if [ "$dl" != "skip" ]; then
        z2r_tls_print_download "$dl"
    fi

    if z2r_ipv6_available; then
        v12_6="$(printf '%s\n' "$out" | sed -n 4p)"
        v13_6="$(printf '%s\n' "$out" | sed -n 5p)"
        dl_6="$(printf '%s\n' "$out" | sed -n 6p)"
        if [ -n "$v12_6" ] && [ "${v12_6%%|*}" != "N" ]; then
            echo -e "${plain}--- IPv6 ---${plain}"
            if z2r_ipv6_config_disabled; then
                echo -e "${yellow}zapret2 не обрабатывает IPv6 (DISABLE_IPV6=1 в config) — проверка выполнена напрямую.${plain}"
            fi
            z2r_tls_print_version 1.2 "$v12_6" "IPv6"
            z2r_tls_print_version 1.3 "$v13_6" "IPv6"
            if [ "$dl_6" != "skip" ]; then
                z2r_tls_print_download "$dl_6"
            fi
            verdict="$(z2r_tls_verdict_dual "$v12" "$v13" "$dl" "$v12_6" "$v13_6" "$dl_6")"
        else
            echo -e "${plain}IPv6: у домена нет AAAA-записи — проверка по v6 не выполнялась.${plain}"
            verdict="$(z2r_tls_target_verdict "$v12" "$v13" "$dl")"
        fi
    else
        verdict="$(z2r_tls_target_verdict "$v12" "$v13" "$dl")"
    fi
    case "${verdict%%|*}" in
        ok) vcolor="$green" ;;
        warn) vcolor="$yellow" ;;
        *) vcolor="$red" ;;
    esac
    echo -e "${vcolor}Итог: ${verdict#*|}${plain}"
}


# --- DoH-эталон и проверка подмены DNS (автор zator) -----------------------

# Каскад DoH-резолверов эталона: dns.google -> https://8.8.8.8 (тот же JSON-
# API по IP, работает когда имя dns.google само не резолвится) -> quad9
# wire-DoH. Четвёртый резерв — известные адреса рутрекера (см. гейт).
Z2R_DNS_DOH_URL="${Z2R_DNS_DOH_URL:-https://dns.quad9.net/dns-query}"
Z2R_DNS_DOH_TIMEOUT="${Z2R_DNS_DOH_TIMEOUT:-6}"
# Известные адреса rutracker.org (Cloudflare), сняты 2026-09-30. Ротация
# возможна — поэтому это крайний случай, а не единственный эталон.
Z2R_DNS_REF_DOMAIN="${Z2R_DNS_REF_DOMAIN:-rutracker.org}"
Z2R_DNS_REF_ADDRS="${Z2R_DNS_REF_ADDRS:-172.67.182.196 104.21.32.39}"

# A-запись по wire-формату RFC 8484 (quad9): запрос собирает printf (метки
# домена -> \xNN-байты), ответ разбирают hexdump+awk — xxd/dig не нужны
# (BusyBox). Печатает адреса построчно, пусто = не вышло.
z2r_doh_a_lookup() {
    local domain="$1" rest="$1" label fmt="" len
    printf '%s' "$domain" | grep -Eq '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$' || return 1
    while :; do
        label="${rest%%.*}"
        len="${#label}"
        [ "$len" -gt 0 ] || break
        fmt="${fmt}\\x$(printf '%02x' "$len")${label}"
        case "$rest" in *.*) rest="${rest#*.}" ;; *) break ;; esac
    done
    [ -n "$fmt" ] || return 1
    printf "\\x00\\x00\\x01\\x00\\x00\\x01\\x00\\x00\\x00\\x00\\x00\\x00${fmt}\\x00\\x00\\x01\\x00\\x01" \
        | curl -s -m "${Z2R_DNS_DOH_TIMEOUT:-6}" -A "${Z2R_CURL_UA:-}" \
            -H 'content-type: application/dns-message' \
            -H 'accept: application/dns-message' \
            --data-binary @- "${Z2R_DNS_DOH_URL:-https://dns.quad9.net/dns-query}" 2>/dev/null \
        | hexdump -v -e '1/1 "%d\n"' \
        | awk '
            function b(v) { return v < 0 ? v + 256 : v }
            { a[NR] = $1 }
            END {
                for (i = 1; i <= NR - 13; i++) {
                    if (b(a[i])==0 && b(a[i+1])==1 && b(a[i+2])==0 && b(a[i+3])==1 && b(a[i+8])==0 && b(a[i+9])==4)
                        print b(a[i+10]) "." b(a[i+11]) "." b(a[i+12]) "." b(a[i+13])
                }
            }' \
        | sort -u
}

# Эталонный резолв по каскаду DoH. Печатает строку "источник|адреса"
# (пустой источник = все резолверы недоступны). Источник возвращается в
# stdout, а не глобалькой: вызов из $(...) субшелл, присваивание наружу
# не доходит. Адреса — в одну строку через пробел: sort -u отдаёт колонку
# с переводами строк, и сравнение по пробелам в гейте тогда ложно видит
# подмену даже при полном совпадении.
z2r_doh_reference() {
    local domain="$1" raw ips
    raw="$(curl -s -A "$Z2R_CURL_UA" --max-time "${Z2R_DNS_DOH_TIMEOUT:-6}" \
        "https://dns.google/resolve?name=${domain}&type=A" 2>/dev/null)"
    if [ -n "$raw" ]; then
        ips="$(printf '%s\n' "$raw" | grep -E -o '([0-9]{1,3}\.){3}[0-9]{1,3}' | sort -u | tr '\n' ' ')"
        ips="${ips% }"
        [ -n "$ips" ] && { printf 'Google DoH (dns.google)|%s\n' "$ips"; return 0; }
    fi
    raw="$(curl -sk -A "$Z2R_CURL_UA" --max-time "${Z2R_DNS_DOH_TIMEOUT:-6}" \
        "https://8.8.8.8/resolve?name=${domain}&type=A" 2>/dev/null)"
    if [ -n "$raw" ]; then
        ips="$(printf '%s\n' "$raw" | grep -E -o '([0-9]{1,3}\.){3}[0-9]{1,3}' | sort -u | tr '\n' ' ')"
        ips="${ips% }"
        [ -n "$ips" ] && { printf 'Google DoH (8.8.8.8)|%s\n' "$ips"; return 0; }
    fi
    ips="$(z2r_doh_a_lookup "$domain" | sort -u | tr '\n' ' ')"
    ips="${ips% }"
    if [ -n "$ips" ]; then
        printf 'quad9 DoH (dns.quad9.net, wire)|%s\n' "$ips"
        return 0
    fi
    printf '|\n'
    return 1
}

# Пред-проверка DNS перед суперавтопрогоном. Сверяется СИСТЕМНЫЙ резолвер
# (им же резолвятся все пробы прогона — если роутерный DNS врёт, подбор
# стратегий бессмысленен). Эталон: каскад DoH, а при полной недоступности
# DoH — прямой UDP-запрос к 8.8.8.8. Возврат: 0 = чисто; 1 = неопределимо
# (эталона нет / системный DNS молчит — НЕ повод останавливать прогон);
# 2 = системный DNS подменён/сломан (NXDOMAIN или заглушка) — стоп.
z2r_dns_spoof_gate() {
    local domain="${1:-$Z2R_DNS_REF_DOMAIN}"
    local refline ref ref_src raw sys srv parsed hits a
    echo -e "${cyan:-}--- Проверка подмены DNS перед прогоном ---${plain:-}"
    refline="$(z2r_doh_reference "$domain")" || true
    ref_src="${refline%%|*}"
    ref="${refline#*|}"
    if [ -z "$ref" ]; then
        # DoH недоступны: резервный эталон — чистый UDP-запрос к 8.8.8.8
        raw="$(nslookup "$domain" 8.8.8.8 2>/dev/null)"
        parsed="$(printf '%s\n' "$raw" | z2r_dns_parse_addrs 8.8.8.8)"
        ref="$(z2r_dns_field "$parsed" 1)"
        [ -n "$ref" ] && ref_src="UDP 8.8.8.8 (DoH недоступны)"
    fi
    echo -e "Эталон (${ref_src:-все резолверы недоступны}): ${ref:-—}"
    # системный резолвер: адрес самого сервера из шапки исключаем, чтобы
    # он не попал в список ответов
    raw="$(nslookup "$domain" 2>/dev/null)"
    srv="$(printf '%s\n' "$raw" | sed -n 's/^Address:[[:space:]]*\([0-9][0-9.]*\).*$/\1/p' | head -n1)"
    parsed="$(printf '%s\n' "$raw" | z2r_dns_parse_addrs "$srv")"
    sys="$(z2r_dns_field "$parsed" 1)"
    echo -e "Системный DNS (nslookup ${domain}): ${sys:-нет IPv4 в ответе}"
    # совпадение с известными адресами или живым эталоном = чисто
    hits=""
    for a in $sys; do
        case " $Z2R_DNS_REF_ADDRS " in *" $a "*) hits="$hits $a" ;; esac
        case " $ref " in *" $a "*) hits="$hits $a" ;; esac
    done
    if [ -n "$hits" ]; then
        echo -e "${green:-}DNS чист: системные ответы совпадают с эталоном/известными адресами. Продолжаем прогон.${plain:-}"
        return 0
    fi
    case "$raw" in
        *NXDOMAIN*|*"can't find"*|*"not found"*)
            echo -e "${red:-}СИСТЕМНЫЙ DNS ПОДМЕНЁН/СЛОМАН: отвечает NXDOMAIN на существующий домен.${plain:-}"
            echo -e "${red:-}Подбор стратегий бессмысленен — все пробы прогона не смогут отрезолвить цели.${plain:-}"
            z2r_dns_spoof_gate_help
            return 2
            ;;
    esac
    if [ -n "$sys" ]; then
        if [ -n "$ref" ]; then
            echo -e "${red:-}СИСТЕМНЫЙ DNS ОТВЕЧАЕТ МИМО ЭТАЛОНА (похоже на заглушку провайдера).${plain:-}"
            echo -e "Ответ системного DNS: ${sys}"
            echo -e "Эталон (${ref_src}): ${ref}"
            z2r_dns_spoof_gate_help
            return 2
        fi
        # эталона нет: ротация CDN не отличима от заглушки — не останавливаем
        echo -e "${yellow:-}Не удалось сверить с эталоном (резолверы недоступны), адреса вне известного списка.${plain:-}"
        echo -e "${yellow:-}Если это заглушка — результаты прогона будут искажены. Продолжаю по вашей команде.${plain:-}"
        return 1
    fi
    echo -e "${yellow:-}Системный DNS не отвечает. Это не подтверждённая подмена — прогон продолжается,${plain:-}"
    echo -e "${yellow:-}но если резолв молчит и в системе, поможет подбор антиспуфа DNS (профиль 10).${plain:-}"
    return 1
}

z2r_dns_spoof_gate_help() {
    echo -e "${red:-}Суперавтопрогон ОСТАНОВЛЕН: при нерабочем/подменённом DNS все проверки дадут ложный результат.${plain:-}"
    echo ""
    echo " Что можно сделать:"
    echo "  - поискать в Google по модели вашего роутера, как сменить DNS"
    echo "    (обычно: веб-интерфейс роутера -> WAN/Internet -> DNS-серверы;"
    echo "    прописать 8.8.8.8 / 1.1.1.1 вместо DNS провайдера);"
    echo "  - прописать DNS вручную на устройствах, если роутер не позволяет;"
    echo "  - подобрать стратегию антиспуфинга DNS: Управление стратегиями ->"
    echo "    Профиль 10 (DNS антиспуф) -> номер стратегии или автопрогон;"
    echo "  - после исправления DNS запустить суперавтопрогон заново."
}

# --- DNS-гейт googlevideo: живой резолв - молчим, мусор - громко ------------

# «Домашние» /16-префиксы Google (GGC/googlevideo): адреса ротируются, но
# держатся внутри этих сетей. Ответ вне их — не приговор (GGC-кэш провайдера
# легитимен), а повод сверить с DoH-эталоном. Переопределяется.
Z2R_GV_DNS_PREFIXES="${Z2R_GV_DNS_PREFIXES:-74.125 173.194 142.250 142.251 172.217 172.253 216.239 64.233 72.14 209.85 108.177}"

# Публичный IPv4 vs bogon/зарезервированные сети (куда заглушки отвечают
# чаще всего; полный список — в коде). Печатает строку "pub|junk".
z2r_gv_dns_split4() {
    tr ' ' '\n' | awk '
        function junk(a1, a2, a3) {
            if (a1 >= 224) return 1
            if (a1 == 0 || a1 == 10 || a1 == 127) return 1
            if (a1 == 100 && a2 >= 64 && a2 <= 127) return 1
            if (a1 == 169 && a2 == 254) return 1
            if (a1 == 172 && a2 >= 16 && a2 <= 31) return 1
            if (a1 == 192 && (a2 == 0 || a2 == 168)) return 1
            if (a1 == 198 && (a2 == 18 || a2 == 19)) return 1
            if (a1 == 198 && a2 == 51 && a3 == 100) return 1
            if (a1 == 203 && a2 == 0 && a3 == 113) return 1
            return 0
        }
        {
            n = split($1, a, ".")
            if (n != 4) { j = j " " $1; next }
            bad = 0
            for (k = 1; k <= 4; k++) if (a[k] !~ /^[0-9]+$/ || a[k] + 0 > 255) bad = 1
            if (bad) { j = j " " $1; next }
            if (junk(a[1] + 0, a[2] + 0, a[3] + 0)) j = j " " $1
            else p = p " " $1
        }
        END {
            sub(/^ /, "", p); sub(/^ /, "", j)
            printf "%s|%s\n", p, j
        }'
}

# Гейт резолвинга googlevideo (меню 01, перебор профиля 2, QUIC-проба):
# системный резолвер — тот же, которым резолвят curl-пробы. Живой резолв —
# МОЛЧА; ошибка/заглушка — громко и красным (rc=2); живые, но не-Google
# адреса — кросс-чек с DoH-эталоном: ноль /16-пересечений — жёлтая подмена
# (rc=1), DoH мёртв — тишина. Кеш на процесс по последнему хосту (на переборе
# не спамим и не дёргаем nslookup на каждую стратегию); Z2R_GV_GATE_FORCE=1 —
# игнорировать кеш.
z2r_gv_dns_gate() {
    local host="$1" raw srv parsed v4 splitout pub junk a pfx p16 r16 overlap
    local refline ref ref_src
    case "$host" in http://*|https://*) host="${host#*://}"; host="${host%%/*}" ;; esac
    host="${host%%:*}"
    [ -n "$host" ] || return 0
    case "${_Z2R_GV_GATE_HOST:-}" in
        "$host") [ "${Z2R_GV_GATE_FORCE:-0}" = 1 ] || return "${_Z2R_GV_GATE_RC:-0}" ;;
    esac
    _Z2R_GV_GATE_HOST="$host"
    _Z2R_GV_GATE_RC=0

    # системный резолвер — как в z2r_dns_spoof_gate: адрес сервера из шапки
    # исключаем, чтобы он не попал в список ответов
    raw="$(nslookup "$host" 2>/dev/null)"
    srv="$(printf '%s\n' "$raw" | sed -n 's/^Address:[[:space:]]*\([0-9][0-9.]*\).*$/\1/p' | head -n1)"
    parsed="$(printf '%s\n' "$raw" | z2r_dns_parse_addrs "$srv")"
    v4="$(z2r_dns_field "$parsed" 1)"

    if [ -z "$v4" ]; then
        case "$raw" in
            *NXDOMAIN*|*"not found"*|*"can't find"*|*"Non-existent"*|*"no answer"*) junk="NXDOMAIN" ;;
            *"timed out"*|*"timeout"*|*"no servers"*|*"refused"*|*"unreachable"*|*"SERVFAIL"*|*"Failure"*) junk="нет ответа резолвера" ;;
            *) junk="пустой ответ" ;;
        esac
        echo -e "${red:-}ВНИМАНИЕ: DNS вернул ерунду для ${host} (${junk}).${plain:-}"
        echo -e "${red:-}Googlevideo-пробы будут врать: проверьте DNS роутера (или профиль 10, антиспуф DNS).${plain:-}"
        _Z2R_GV_GATE_RC=2
        return 2
    fi

    splitout="$(printf '%s\n' "$v4" | z2r_gv_dns_split4)"
    pub="${splitout%%|*}"
    junk="${splitout#*|}"
    if [ -z "$pub" ]; then
        echo -e "${red:-}ВНИМАНИЕ: DNS вернул заглушку для ${host} (${junk}).${plain:-}"
        echo -e "${red:-}Googlevideo-пробы будут врать: проверьте DNS роутера (или профиль 10, антиспуф DNS).${plain:-}"
        _Z2R_GV_GATE_RC=2
        return 2
    fi

    # «домашние» диапазоны Google — резолв живой, тишина
    for a in $pub; do
        pfx="${a%.*}"; pfx="${pfx%.*}"
        case " $Z2R_GV_DNS_PREFIXES " in *" $pfx "*) return 0 ;; esac
    done

    # живые, но не-Google адреса: сверяем с DoH-эталоном по /16-префиксам
    refline="$(z2r_doh_reference "$host" 2>/dev/null)" || refline=""
    ref_src="${refline%%|*}"
    ref="${refline#*|}"
    if [ -z "$ref" ]; then
        return 0
    fi
    overlap=0
    for a in $pub; do
        p16="${a%.*}"; p16="${p16%.*}"
        for r16 in $ref; do
            r16="${r16%.*}"; r16="${r16%.*}"
            if [ "$p16" = "$r16" ]; then overlap=1; break; fi
        done
        if [ "$overlap" = 1 ]; then break; fi
    done
    if [ "$overlap" = 0 ]; then
        echo -e "${yellow:-}ВНИМАНИЕ: DNS отвечает на ${host} адресами вне эталона DoH — похоже на подмену.${plain:-}"
        echo -e "Ответ системного DNS: ${pub}"
        echo -e "Эталон (${ref_src}): ${ref}"
        echo -e "${yellow:-}Googlevideo-пробы, скорее всего, пойдут не туда: проверьте DNS роутера.${plain:-}"
        _Z2R_GV_GATE_RC=1
        return 1
    fi
    return 0
}

# Preflight «жив ли googlevideo-кеш вообще» (просьба владельца): на некоторых
# VPS GGC-узел не отвечает даже на голый IP:443 — там никакая подмена SNI не
# поможет, а пользователь бьётся со стратегиями вслепую. Один раз перед прогоном
# резолвим хост кеша системным DNS и стучимся https://IP/ (SNI при этом НЕ
# отправляем — иначе проверка сама зависит от обхода). Любой HTTP-код
# (живой GGC на пустой путь отдаёт 301/404) = узел жив; 000 = не отвечает.
# Семьи: сначала IPv4 (до 3 адресов); если он не ответил — IPv6 (до 2 адресов,
# когда есть глобальный адрес с маршрутом и AAAA у хоста): живой кеш на VPS
# может отвечать только по v6 (живой кейс владельца: v4 network_error,
# v6 media OK). Override Z2R_IPV6_AVAILABLE=0 изолированного прогона здесь
# нейтрализуем: это прямая диагностика узла рабочим каналом, а не проба.
# Печатает строку «4|rc|code|time|ip», а когда v4 не ответил — ещё и
# «6|st|code|time|ip»: rc 0 = отвечает; 1 = не отвечает; 2 = нет публичных
# адресов;
# st (v6): 0 = отвечает, 1 = не отвечает, skip = не проверялся (ip = причина:
# noroute | noaddr). ip — проверенные адреса через запятую.
z2r_gv_cache_preflight() {
    local host="$1" parsed v4 v6 ip a6 out code=000 t=0 t0 tried="" rc6=skip code6=000 t6=0 ip6=""
    case "$host" in http://*|https://*) host="${host#*://}"; host="${host%%/*}" ;; esac
    host="${host%%:*}"
    [ -n "$host" ] || { printf '4|2|000|0|\n'; return 0; }
    # Системный резолвер — тот же, которым ходят медиа-пробы. Шапку ответа
    # (Server/Address самого резолвера, у systemd-resolved это 127.0.0.53)
    # отбрасываем: живой кейс — nginx на 0.0.0.0:443 VPS ответил 200 на
    # «адрес кеша» 127.0.0.53, и preflight ложно прошёл. От ответа шапку во всех
    # вариантах nslookup (systemd-resolved, busybox, Windows с любым языком
    # подписей и CRLF) отделяет пустая строка; нет её — берём весь вывод, но
    # первый адрес в нём всегда адрес резолвера. Второй слой — только публичные
    # адреса: серые адреса и заглушки (v4 — z2r_gv_dns_split4, v6 — 2000::/3).
    # stdin nslookup закрываем: в не-терминальных контекстах (скрипт из stdin,
    # CGI) nslookup может читать поток ввода.
    parsed="$(nslookup "$host" 2>/dev/null </dev/null | awk '
        function isip(t,   a, k) {
            if (t ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
                if (split(t, a, ".") != 4) return 0
                for (k = 1; k <= 4; k++) if (a[k] + 0 > 255) return 0
                return 1
            }
            if (t ~ /^[0-9a-fA-F:]+$/ && t ~ /:/) return 1
            return 0
        }
        function toks(s,   n, i, t) {
            sub(/\r$/, "", s); gsub(/[#,;()]/, " ", s)
            n = split(s, TOK, /[ \t]+/)
            for (i = 1; i <= n; i++) {
                t = TOK[i]; sub(/:$/, "", t); sub(/\.$/, "", t)
                TOKN[i] = (t != "" && isip(t)) ? t : ""
            }
            return n
        }
        function scan(s,   n, i, t) {
            n = toks(s)
            for (i = 1; i <= n; i++) {
                t = TOKN[i]
                if (t == "" || (t in seen)) continue
                seen[t] = 1
                if (!sep && !res) { res = 1; continue }
                if (t ~ /\./) v4 = v4 (v4 == "" ? "" : " ") t
                else if (tolower(t) ~ /^[23][0-9a-f]*:/) v6 = v6 (v6 == "" ? "" : " ") t
            }
        }
        function hasip(s,   n, i) {
            n = toks(s)
            for (i = 1; i <= n; i++) if (TOKN[i] != "") return 1
            return 0
        }
        {
            line[++n] = $0
            if (!sep && NR > 1 && /^[ \t\r]*$/) sep = n
        }
        END {
            if (n > 0) {
                start = 1
                if (sep) {
                    start = sep + 1
                    body = 0
                    for (i = start; i <= n; i++) if (hasip(line[i])) body = 1
                    if (!body) start = 1
                }
                for (i = start; i <= n; i++) scan(line[i])
            }
            printf "%s|%s\n", v4, v6
        }')"
    v4="$(printf '%s\n' "${parsed%%|*}" | tr ' ' '\n' | z2r_gv_dns_split4 | cut -d'|' -f1)"
    v6="${parsed#*|}"
    # Без SNI (curl на голый IP server_name не шлёт), -k: валидного
    # сертификата для IP не бывает. Короткий таймаут: живой узел отвечает < 1с.
    # Время меряем сами: %{time_total} у busybox-curl — микросекунды.
    for ip in $(printf '%s\n' "$v4" | tr ' ' '\n' | head -n 3); do
        [ -n "$ip" ] || continue
        tried="${tried:+$tried, }$ip"
        t0=$(date +%s)
        out="$(curl -4 -sk -o /dev/null --connect-timeout 3 --max-time 5 \
            -w '%{http_code}' "https://${ip}/" 2>/dev/null)"
        code="${out%%|*}"; t=$(( $(date +%s) - t0 ))
        case "$code" in ''|000) continue ;; esac
        printf '4|0|%s|%s|%s\n' "$code" "$t" "$ip"
        return 0
    done
    if [ -z "$v4" ] && [ -z "$v6" ]; then
        printf '4|2|000|0|\n'
        return 0
    fi
    if type z2r_ipv6_available >/dev/null 2>&1 && Z2R_IPV6_AVAILABLE= Z2R_IPV6_STATE= z2r_ipv6_available; then
        if [ -z "$v6" ]; then
            rc6=skip; ip6=noaddr
        else
            rc6=1
            for a6 in $(printf '%s\n' "$v6" | tr ' ' '\n' | head -n 2); do
                [ -n "$a6" ] || continue
                ip6="${ip6:+$ip6, }$a6"
                t0=$(date +%s)
                out="$(curl -6 -sk -o /dev/null --connect-timeout 3 --max-time 5 \
                    -w '%{http_code}' "https://[$a6]/" 2>/dev/null)"
                code6="${out%%|*}"; t6=$(( $(date +%s) - t0 ))
                case "$code6" in ''|000) continue ;; esac
                rc6=0; ip6="$a6"
                break
            done
        fi
    else
        rc6=skip; ip6=noroute
    fi
    printf '4|1|000|%s|%s\n6|%s|%s|%s|%s\n' "$t" "$tried" "$rc6" "$code6" "$t6" "$ip6"
}

# Громкий вердикт preflight в stderr (не ломает контракты orch_ask_*).
# Строки приходят аргументом либо по stdin (все точки вызова — конвейер за
# preflight); пустой/битый вывод трактуется как «не удалось определить», но
# никогда не как «кеш мёртв». rc: 0 = кеш отвечает (v4 или v6), 1 = не отвечает,
# 2 = определить не удалось.
z2r_gv_cache_preflight_print() {
    local line="${1:-}" l v4="" v6="" rc code t ip st code6 t6 ip6 why
    if [ -z "$line" ]; then
        [ -t 0 ] || while IFS= read -r l; do line="${line:+$line$'\n'}$l"; done
    fi
    while IFS= read -r l; do
        case "$l" in
            4\|*) v4="${l#4|}" ;;
            6\|*) v6="${l#6|}" ;;
            '') ;;
            *) v4="$l" ;;
        esac
    done <<< "$line"
    IFS='|' read -r rc code t ip <<< "$v4"
    case "$rc" in 0|1|2) ;; *) rc=2 ;; esac
    IFS='|' read -r st code6 t6 ip6 <<< "$v6"
    case "$rc" in
        0)
            echo -e "${green:-}Проверка googlevideo-кеша: ПРОЙДЕНА по IPv4 (${ip}, HTTP ${code} за ${t}с).${plain:-}" >&2
            return 0
            ;;
        2)
            echo -e "${yellow:-}Проверка googlevideo-кеша: не удалось определить (нет публичного IP у хоста).${plain:-}" >&2
            return 2
            ;;
    esac
    # v4 не ответил, v6 ответил: кеш жив, видео пойдёт только по IPv6.
    if [ "$st" = 0 ]; then
        local v4txt="IPv4 не отвечает"
        [ -n "$ip" ] || v4txt="IPv4-адресов нет"
        echo -e "${yellow:-}Проверка googlevideo-кеша: ${v4txt}, IPv6 отвечает (HTTP ${code6} за ${t6}с).${plain:-}" >&2
        echo "Узел IPv6: ${ip6}. Видео пойдёт только по IPv6." >&2
        return 0
    fi
    case "$st" in
        skip) case "$ip6" in noaddr) why="не проверялся, нет AAAA-записи у хоста" ;; *) why="не проверялся, нет глобального IPv6-адреса или маршрута" ;; esac ;;
        *) why="${ip6} — ответа нет" ;;
    esac
    echo "" >&2
    echo -e "${red:-}=================================================================${plain:-}" >&2
    echo -e "${red:-}  GOOGLEVIDEO-КЕШ НЕ ОТВЕЧАЕТ НА ПРЯМОЙ ЗАПРОС ПО IP:443.${plain:-}" >&2
    if [ -n "$ip" ]; then
        echo -e "${red:-}  По IPv4 (${ip}): ответа нет.${plain:-}" >&2
    else
        echo -e "${red:-}  По IPv4: адресов нет.${plain:-}" >&2
    fi
    echo -e "${red:-}  По IPv6: ${why}.${plain:-}" >&2
    echo -e "${red:-}  С подменой SNI видео через него не пойдёт — подбирать стратегии${plain:-}" >&2
    echo -e "${red:-}  googlevideo дальше почти бессмысленно.${plain:-}" >&2
    echo -e "${red:-}=================================================================${plain:-}" >&2
    echo "" >&2
    return 1
}

# Большая бирюзовая подсказка после ПОЛНОГО краса YouTube (просьба автора):
# когда ни одна стратегия не открыла youtube, дело почти всегда не в
# стратегиях, а в залипшем канале/сессиях провайдера — перезагрузка роутера
# (особенно Keenetic) часто возвращает доступ. WAN-порт показываем из config
# (config_get_iface_wan: только явно прописанный, раскомментированный
# IFACE_WAN — у Keenetic он задан установщиком, у OpenWRT/VPS эталонный
# #IFACE_WAN=eth1 закомментирован и не показывается), чтобы пользователь
# сверил, что обход вообще смотрит в тот интерфейс.
z2r_youtube_reboot_advice() {
    local wan=""
    if type config_get_iface_wan >/dev/null 2>&1; then
        wan="$(config_get_iface_wan 2>/dev/null || true)"
    fi
    echo ""
    echo -e "${Fcyan:-}=================================================================${plain:-}"
    echo -e "${Fcyan:-}   НИ ОДНА СТРАТЕГИЯ НЕ ОТКРЫЛА YOUTUBE.                          ${plain:-}"
    echo -e "${Fcyan:-}   ПОПРОБУЙТЕ ПЕРЕЗАГРУЗИТЬ РОУТЕР И ПОВТОРИТЬ ПОДБОР.            ${plain:-}"
    echo -e "${Fcyan:-}=================================================================${plain:-}"
    if [ -n "$wan" ]; then
        echo -e "${Fcyan:-}WAN-порт из config: IFACE_WAN=\"${wan}\" — проверьте, что это точно ваш интернет-интерфейс.${plain:-}"
    fi
    return 0
}

check_dns() {
    local DOMAIN="${1:-rutracker.org}"
    local DOH_LINE DOH_IPS DOH_SRC NS_RAW NS_IPS MATCH_IPS MATCH_COUNT DOH_COUNT NS_COUNT ip

    echo "================================================"
    echo " Анализ DNS для домена: $DOMAIN"
    echo "================================================"

    DOH_LINE="$(z2r_doh_reference "$DOMAIN")" || true
    DOH_SRC="${DOH_LINE%%|*}"
    DOH_IPS="${DOH_LINE#*|}"

    if [ -z "$DOH_IPS" ]; then
        echo -e "${red}[-] Ошибка: DoH-резолверы недоступны (dns.google, 8.8.8.8, quad9)${plain}"
        return 1
    fi

    echo -e "${yellow}-> Эталонные IP от ${DOH_SRC}:${plain}"
    for ip in $DOH_IPS; do
        echo "  $ip"
    done

    echo "----------------------------------------"

    NS_RAW=$(nslookup "$DOMAIN" 2>/dev/null)

    if [ -z "$NS_RAW" ]; then
        echo -e "${red}[-] Ошибка: nslookup не смог разрешить домен${plain}"
        return 1
    fi

    NS_IPS=$(
        echo "$NS_RAW" \
        | awk '
            /^Name:[[:space:]]/ { in_answer=1; next }
            in_answer && /^Address([[:space:]][0-9]+)?:/ { print }
        ' \
        | grep -E -o '([0-9]{1,3}\.){3}[0-9]{1,3}' \
        | sort -u
    )

    echo -e "${yellow}-> Полученные IP от nslookup:${plain}"

    if [ -z "$NS_IPS" ]; then
        echo "  Пустой ответ"
    else
        for ip in $NS_IPS; do
            echo "  $ip"
        done
    fi

    echo "================================================"

    if [ -z "$NS_IPS" ]; then
        echo -e "${red} ВНИМАНИЕ: DNS не вернул ни одного IPv4 адреса${plain}"
        echo "================================================"
        return 2
    fi

    if echo "$NS_IPS" | grep -Eq '^(127\.0\.0\.1|0\.0\.0\.0)$'; then
        echo -e "${red} ВНИМАНИЕ: ОБНАРУЖЕНА ЯВНАЯ DNS-ПОДМЕНА${plain}"
        echo " DNS вернул адрес блокировки: $NS_IPS"
        echo "================================================"
        return 2
    fi

    MATCH_IPS=""
    MATCH_COUNT=0

    # DOH_IPS теперь одна строка через пробел (нормализация каскада) —
    # grep -Fxq «целая строка == IP» больше не матчит; ищем по границам
    # слов, как в z2r_dns_spoof_gate
    for ip in $NS_IPS; do
        case " $DOH_IPS " in
            *" $ip "*)
                MATCH_IPS="$MATCH_IPS $ip"
                MATCH_COUNT=$((MATCH_COUNT + 1))
                ;;
        esac
    done

    DOH_COUNT=$(echo "$DOH_IPS" | wc -w | tr -d ' ')
    NS_COUNT=$(echo "$NS_IPS" | wc -w | tr -d ' ')

    if [ "$MATCH_COUNT" -eq "$DOH_COUNT" ] && [ "$DOH_COUNT" -eq "$NS_COUNT" ]; then

        echo -e "${green} ВЕРДИКТ: ВСЁ ЧИСТО${plain}"
        echo " IP из локального DNS полностью совпадают с DoH."
        echo " Явной подмены DNS не обнаружено."
        echo "================================================"
        return 0

    fi

    if [ "$MATCH_COUNT" -gt 0 ]; then

        echo -e "${green} ВЕРДИКТ: DNS РАБОТАЕТ КОРРЕКТНО${plain}"
        echo " Найдены совпадающие IP:"
        echo "$MATCH_IPS" | tr ' ' '\n' | grep -v "^$" | sed 's/^/  /'
        echo ""
        echo " Ответы отличаются частично."
        echo " Для Cloudflare/CDN это является нормальным поведением."
        echo " Признаков DNS-подмены не обнаружено."
        echo "================================================"
        return 0

    fi

    echo -e "${red} ВНИМАНИЕ: ВОЗМОЖНА DNS-ПОДМЕНА${plain}"
    echo " Совпадающих IP между DoH и локальным DNS не найдено."
    echo ""
    echo " Возможные причины:"
    echo " - DNS фильтрация провайдера"
    echo " - Подмена DNS"
    echo " - Некорректная работа DNS сервера"
    echo "================================================"

    return 2
}

check_googlevideo_access() {
   local rc=1 gv_host=""
   local Z2R_MEDIA_VIDEO_ID="${1:-${Z2R_MEDIA_VIDEO_ID:-}}"
   if [ "$#" = 0 ] && type z2r_media_ask_video >/dev/null 2>&1; then
      Z2R_MEDIA_VIDEO_ID=$(z2r_media_ask_video) || { echo 'Медиапроверка отменена.'; return 0; }
   fi
   # DNS-гейт: живой резолв — тишина, мусор — громко. Хост кластера и
   # CDN-хост медиапроверки живут в одной зоне — одного гейта достаточно;
   # хост снимаем один раз — он же нужен TLS-фолбэку ниже.
   gv_host="$(get_yt_cluster_domain 2>/dev/null)" || gv_host=""
   if type z2r_gv_dns_gate >/dev/null 2>&1; then
      z2r_gv_dns_gate "$gv_host" || true
   fi
   if type z2r_media_check_manual >/dev/null 2>&1; then
      z2r_media_check_manual && return 0
      rc=$?
   fi
   case "$rc" in 129|130|143) echo 'Googlevideo: медиапроверка прервана.'; return 0 ;; esac
   echo 'Googlevideo: плюшевый TLS/CDN-тест; реальные медиаданные не проверены.'
   check_access "https://${gv_host}"
}

check_access_list() {
   local gv_pf_host=""
   if ! check_dns "rutracker.org"; then
      echo -e "${yellow}DNS-проверка завершилась предупреждением, продолжаю остальные тесты.${plain}"
   fi

   echo "Проверка доступности youtube.com (YT TCP)"
   check_access "https://www.youtube.com/"
   # Preflight «жив ли googlevideo-кеш» (по IP:443 без SNI) — ОДИН раз за
   # пункт 01, до TCP- и QUIC-проверок видео (обе живут в сабшеллах и кеш
   # процесса не наследуют). Хост кластера — тот же, что у TLS-фолбэка ниже.
   if type z2r_gv_cache_preflight >/dev/null 2>&1; then
      gv_pf_host="$(get_yt_cluster_domain 2>/dev/null)" || gv_pf_host=""
      if [ -n "$gv_pf_host" ]; then
         z2r_gv_cache_preflight "$gv_pf_host" | z2r_gv_cache_preflight_print || true
      fi
   fi
   check_googlevideo_access "${Z2R_MEDIA_DEFAULT_VIDEO_ID:-}"
   # QUIC-проверка видео (профиль 5) — опциональный модуль: на старых
   # бутстрапах quic_media.sh нет, тогда пункт просто отсутствует.
   if type z2r_quic_access_check >/dev/null 2>&1; then
      z2r_quic_access_check || true
   fi
   echo "Проверка доступности meduza.io (RKN list)"
   check_access "https://meduza.io"
   echo "Проверка доступности www.instagram.com (RKN list + нужен рабочий DNS)"
   check_access "https://www.instagram.com/"
   echo "Проверка доступности discord.com (профиль 4, TLS)"
   check_access "https://discord.com/"

}
