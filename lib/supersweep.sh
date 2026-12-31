# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# Суперавтопрогон: профили 1/2/4 по очереди, затем полная карта РКН.
# Локи пишет только родитель (cmd.<name>); прогресс — файлы для WebUI.
# Результаты и прежние локи архивируются, отправка статистики опциональна.

Z2R_SUPERSWEEP_DIR="${Z2R_SUPERSWEEP_DIR:-/tmp/z2r-supersweep}"
# После записи лока ждём TTL кеша Lua (2 с), чтобы не проверить прежнюю стратегию.
Z2R_SUPERSWEEP_SETTLE="${Z2R_SUPERSWEEP_SETTLE:-2}"
Z2R_SUPERSWEEP_ARCHIVE_DIR="${Z2R_SUPERSWEEP_ARCHIVE_DIR:-${ORCH_DIR:-/opt/zator/extra_strats/cache/orchestra}/supersweep}"
# Сервер автора; пустой URL отключает отправку, согласие и UUID общие с телеметрией (tel_enabled).
Z2R_SUPERSWEEP_STATS_URL="${Z2R_SUPERSWEEP_STATS_URL-https://alooflibra.fun/z4r/supersweep}"
Z2R_SUPERSWEEP_ARCHIVE_KEEP="${Z2R_SUPERSWEEP_ARCHIVE_KEEP:-10}"
Z2R_SUPERSWEEP_RKN_PAR_DEFAULT="${Z2R_SUPERSWEEP_RKN_PAR_DEFAULT:-2}"
# Базовые домены уже в TCP_RKN_list.txt; добавление в TCP_Custom не требуется.
Z2R_SUPERSWEEP_RKN_DOMAINS="${Z2R_SUPERSWEEP_RKN_DOMAINS:-xhamster.com anidub.com amnezia.org}"
# 0 явно оставляет прежний TLS/CDN-тест; отсутствие jq не меняет установку.
Z2R_SUPERSWEEP_MEDIA="${Z2R_SUPERSWEEP_MEDIA:-1}"
if [ -f "${LIB_DIR:-${BASH_SOURCE[0]%/*}}/youtube_media.sh" ]; then
    source "${LIB_DIR:-${BASH_SOURCE[0]%/*}}/youtube_media.sh"
fi

# Цвета для standalone-запуска; в меню их задаёт z2r.sh.
[ -z "${plain:-}" ] && plain='\033[0m'
[ -z "${red:-}" ] && red='\033[0;31m'
[ -z "${green:-}" ] && green='\033[0;32m'
[ -z "${yellow:-}" ] && yellow='\033[0;33m'
[ -z "${cyan:-}" ] && cyan='\033[0;36m'
[ -z "${Fgreen:-}" ] && Fgreen='\033[1;32m'
[ -z "${Fcyan:-}" ] && Fcyan='\033[1;36m'
[ -z "${Fyellow:-}" ] && Fyellow='\033[1;33m'

supersweep_report_tsv() {
    local dir="$Z2R_SUPERSWEEP_DIR" file pid="" alive=0
    if [ ! -s "$dir/status" ]; then
        if [ -s "$Z2R_SUPERSWEEP_ARCHIVE_DIR/last-report.tsv" ]; then
            awk -F '\t' 'BEGIN{OFS="\t"} $1=="R" {$3=0;$10="saved";if($2~/^(starting|running|applying)$/)$2="interrupted"} {print}' "$Z2R_SUPERSWEEP_ARCHIVE_DIR/last-report.tsv"
        else
            printf 'R\tidle\t0\t0\t0\tdefault\t-\t0\t0\tnone\n'
        fi
        return 0
    fi
    if [ -r "$dir.lock/pid" ]; then
        IFS= read -r pid < "$dir.lock/pid" || true
        case "$pid" in ''|*[!0-9]*) ;; *) kill -0 "$pid" 2>/dev/null && alive=1 ;; esac
    fi
    [ "${_Z2R_SS_REPORT_FINAL:-0}" != 1 ] || alive=0
    set --
    for file in status media-status workers.tsv progress.yt.tsv progress.gv.tsv progress.ds.tsv progress.rkn.tsv progress.quic.tsv \
        best.yt best.gv best.ds best.rkn best.quic applied.yt applied.gv applied.ds applied.rkn applied.quic applied.tsv; do
        [ ! -r "$dir/$file" ] || set -- "$@" "$dir/$file"
    done
    awk -F '\t' -v alive="$alive" '
    function clean(s) {gsub(/[[:cntrl:]]/," ",s);return s==""?"-":s}
    function num(s) {return s~/^[0-9]+$/?s+0:0}
    BEGIN {
        OFS="\t"; names[1]="yt";names[2]="gv";names[3]="quic";names[4]="ds";names[5]="rkn"
        labels["yt"]="YouTube";labels["gv"]="Googlevideo";labels["quic"]="QUIC";labels["ds"]="Discord";labels["rkn"]="РКН"
        profiles["yt"]=1;profiles["gv"]=2;profiles["quic"]=5;profiles["ds"]=4;profiles["rkn"]=3
        byprofile[1]="yt";byprofile[2]="gv";byprofile[5]="quic";byprofile[4]="ds";byprofile[3]="rkn"
    }
    {
        file=FILENAME;sub(/^.*\//,"",file)
        if(file=="media-status") {media=$1;next}
        if(file=="status") {i=index($0,"=");if(i)kv[substr($0,1,i-1)]=substr($0,i+1);next}
        if(file=="workers.tsv" && NF>=6 && $1 in labels) {
            w=$1;seen[w]=1;total[w]=num($6)*(w=="rkn"?split($5,ds,","):1);url[w]=$5;next
        }
        if(file~/^progress\.(yt|gv|quic|ds|rkn)\.tsv$/ && NF>=9 && $3~/^[1-9][0-9]*$/ && $4~/^(ok|warn|fail|unknown)$/) {
            w=file;sub(/^progress\./,"",w);sub(/\.tsv$/,"",w);count[w]++;verdict[w,$4=="unknown"?"warn":$4]++;next
        }
        if(file~/^best\.(yt|gv|quic|ds|rkn)$/) {
            w=file;sub(/^best\./,"",w);i=index($0,"=");key=substr($0,1,i-1);v=substr($0,i+1)
            if(key=="greens" || key=="warns") lists[w,key]=v
            next
        }
        if(file~/^applied\.(yt|gv|quic|ds|rkn)$/) {
            w=file;sub(/^applied\./,"",w);split($0,a,"[|]")
            if(a[1]~/^(profile|domain)$/ && a[4]~/^[1-9][0-9]*$/) {current[w]=a[4];target[w]=a[1]=="domain"?a[2]:url[w]}
            next
        }
        if(file=="applied.tsv" && NF==3 && $1~/^(profile|domain)$/ && $3~/^[1-9][0-9]*$/) {
            key=$1 SUBSEP $2;if(!(key in applied)) order[++na]=key
            applied[key]=$3;kind[key]=$1;dest[key]=$2
            if($1=="profile" && $2 in byprofile) winner[byprofile[$2]]=$3
        }
    }
    END {
        state=kv["state"];if(state!~/^(starting|running|applying|done|cancelled|interrupted)$/)state="interrupted"
        active=state~/^(starting|running|applying)$/ && alive
        if(state~/^(starting|running|applying)$/ && !alive)state="interrupted"
        phase=kv["alive"];sub(/,.*/,"",phase);if(!active)phase=""
        for(i=1;i<=5;i++){w=names[i];completed+=count[w];sum+=total[w]}
        printf "R\t%s\t%d\t%.0f\t%.0f\t%s\t%s\t%d\t%d\tlive\n",state,active,num(kv["started"]),num(kv["updated"]),clean(kv["scope"]==""?"default":kv["scope"]),clean(phase),completed,sum
        for(i=1;i<=5;i++) {
            w=names[i];if(!seen[w])continue
            label=labels[w];if(w=="gv" && media!="")label=label " [" (media=="ready"?"media TCP":"Media UNKNOWN: " clean(media)) "]"
            print "W",w,label,profiles[w],count[w]+0,total[w]+0,verdict[w,"ok"]+0,verdict[w,"warn"]+0,verdict[w,"fail"]+0,clean(active&&phase==w?current[w]:""),clean(target[w]),clean(lists[w,"greens"]),clean(lists[w,"warns"]),clean(winner[w])
        }
        for(i=1;i<=na;i++){key=order[i];print "A",kind[key],clean(dest[key]),applied[key]}
    }' "$@" || return 1
    if [ -s "$dir/coverage.tsv" ]; then
        _supersweep_rkn_domain_winners "$dir/coverage.tsv" | awk -F '\t' 'BEGIN{OFS="\t"} {gsub(/[[:cntrl:]]/," ",$1);print "D",$1,$3==2?"-":$2,$3==0?"ok":$3==1?"warn":"fail"}'
    fi
}

supersweep_report_save() (
    local file="$Z2R_SUPERSWEEP_ARCHIVE_DIR/last-report.tsv"
    [ -s "$Z2R_SUPERSWEEP_DIR/status" ] || return 0
    umask 077
    mkdir -p "$Z2R_SUPERSWEEP_ARCHIVE_DIR" || return 1
    _Z2R_SS_REPORT_FINAL=1 supersweep_report_tsv > "$file.tmp.$$" && mv -f "$file.tmp.$$" "$file"
)

supersweep_report_cli() {
    local kind a b c d e f g h i j k l m title
    while IFS=$'\t' read -r kind a b c d e f g h i j k l m; do
        case "$kind" in
            R)
                case "$a" in idle) title='ещё не запускался' ;; starting) title='подготовка' ;; running) title='выполняется' ;; applying) title='применение результатов' ;; done) title='завершён' ;; cancelled) title='отменён' ;; *) title='прерван (процесс не работает)' ;; esac
                printf 'Суперавтопрогон: %s\nОбласть: %s\nВсего: %s/%s проверок\n' "$title" "$e" "$g" "$h"
                if [ "$c" != 0 ]; then
                    printf 'Начало: '; date -d "@$c" '+%d.%m.%Y %H:%M:%S' 2>/dev/null || printf '%s (Unix)\n' "$c"
                    printf 'Обновлено: '; date -d "@$d" '+%d.%m.%Y %H:%M:%S' 2>/dev/null || printf '%s (Unix)\n' "$d"
                fi
                [ "$f" = '-' ] || printf 'Текущая фаза: %s\n' "$f"
                [ "$i" != saved ] || printf 'Показан сохранённый результат последнего прогона.\n'
                ;;
            W)
                printf '\n%s (профиль %s): %s/%s; зелёных %s, жёлтых %s, красных %s\n' "$b" "$c" "$d" "$e" "$f" "$g" "$h"
                [ "$i" = '-' ] || printf '  Сейчас: стратегия %s, цель %s\n' "$i" "$j"
                [ "$k" = '-' ] || printf '  Зелёные стратегии: %s\n' "$k"
                [ "$l" = '-' ] || printf '  Жёлтые стратегии: %s (не применяются автоматически)\n' "$l"
                ;;
            A) [ "$a" != profile ] || printf 'Применено: профиль %s, стратегия %s\n' "$b" "$c"
                [ "$a" != domain ] || printf 'Применено: домен %s, стратегия %s\n' "$b" "$c" ;;
            D) printf 'РКН %s: %s, кандидат %s\n' "$a" "$c" "$b" ;;
        esac
    done < <(supersweep_report_tsv)
}

supersweep_status_menu() {
    local answer
    if [ "${Z2R_TUI_MODE:-0}" = 1 ]; then
        tui_select 'Суперавтопрогон: прогресс и последний результат' '' '' '' '' supersweep_report_cli '' '0'
        return $?
    fi
    while :; do
        [ ! -t 0 ] || clear -x
        supersweep_report_cli
        [ -t 0 ] || return 0
        answer=""
        read -re -p 'Enter — обновить, 0 — назад: ' answer || return 0
        [ "$answer" != 0 ] || return 0
    done
}

supersweep_report_json() {
    local report
    report="$(supersweep_report_tsv)" || return 1
    case "$report" in R$'\t'*) ;; *) return 1 ;; esac
    printf '%s\n' "$report" | awk -F '\t' '
    function q(s, i,c,out) {
        if (s=="-") s=""
        out="\""
        for (i=1;i<=length(s);i++) {
            c=substr(s,i,1)
            if (c=="\\") out=out "\\\\"
            else if (c=="\"") out=out "\\\""
            else if (c ~ /[[:cntrl:]]/) out=out " "
            else out=out c
        }
        return out "\""
    }
    function n(s) {return s ~ /^[0-9]+$/ ? sprintf("%.0f",s+0) : "0"}
    BEGIN {ws=as=ds=""; workers=applied=domains=""}
    $1=="R" {
        root="{\"available\":" ($10=="none"?"false":"true") ",\"state\":" q($2) ",\"active\":" ($3==1?"true":"false") ",\"started\":" n($4) ",\"updated\":" n($5) ",\"scope\":" q($6) ",\"phase\":" q($7) ",\"completed\":" n($8) ",\"total\":" n($9) ",\"source\":" q($10)
    }
    $1=="W" {
        workers=workers ws "{\"name\":" q($2) ",\"label\":" q($3) ",\"profile\":" n($4) ",\"completed\":" n($5) ",\"total\":" n($6) ",\"ok\":" n($7) ",\"warn\":" n($8) ",\"fail\":" n($9) ",\"current_strategy\":" ($10=="-"?"null":n($10)) ",\"current_target\":" q($11) ",\"greens\":" q($12) ",\"warns\":" q($13) ",\"applied\":" q($14) "}"; ws=","
    }
    $1=="A" {applied=applied as "{\"kind\":" q($2) ",\"target\":" q($3) ",\"strategy\":" n($4) "}"; as=","; if($2=="domain") da[$3]=$4}
    $1=="D" {domains=domains ds "{\"domain\":" q($2) ",\"best_strategy\":" ($3=="-"?"null":n($3)) ",\"verdict\":" q($4) ",\"applied\":" ($2 in da?n(da[$2]):"null") "}"; ds=","}
    END {print root ",\"workers\":[" workers "],\"applied\":[" applied "],\"domains\":[" domains "]}"}'
}

# Отмена: touch "$Z2R_SUPERSWEEP_DIR/cancel"; воркеры остановятся на безопасном шаге, откат — в родителе.
supersweep_cancel_running() {
    [ -d "$Z2R_SUPERSWEEP_DIR" ] || return 1
    : > "$Z2R_SUPERSWEEP_DIR/cancel"
}

_supersweep_cancelled() {
    [ -e "${Z2R_SUPERSWEEP_DIR:?}/cancel" ]
}

_supersweep_settle() {
    local s="${Z2R_SUPERSWEEP_SETTLE:-2}"
    case "$s" in ''|*[!0-9]*) s=2 ;; esac
    [ "$s" -gt 0 ] && sleep "$s"
    return 0
}

# прерываемый сон: выход раньше при отмене (cancel-файл), шаг 1 сек
_supersweep_sleep() {
    local secs="$1" i=0
    case "$secs" in ''|*[!0-9]*) return 0 ;; esac
    while [ "$i" -lt "$secs" ]; do
        _supersweep_cancelled && return 1
        sleep 1
        i=$((i + 1))
    done
    return 0
}

# пауза между фазами прогона: канал отдыхает от частых переключений
_supersweep_phase_pause() {
    local secs="${Z2R_SUPERSWEEP_PHASE_PAUSE:-30}"
    case "$secs" in ''|*[!0-9]*) secs=30 ;; esac
    [ "$secs" -gt 0 ] || return 0
    echo -e "$(date '+%H:%M:%S') ${cyan}Пауза между фазами: ${secs} сек — канал отдыхает от переключений.${plain}"
    _supersweep_sleep "$secs"
    return 0
}

# Победитель домена: ok > warn > fail, затем скорость и меньший номер; rank 0=ok, 1=warn.
_supersweep_rkn_domain_winners() {
    awk -F'\t' '
        {
            key = $2
            rank = ($4 == "ok") ? 0 : ($4 == "warn") ? 1 : 2
            better = 0
            if (!(key in bs)) better = 1
            else if (rank < br[key]) better = 1
            else if (rank == br[key] && $6 + 0 > bspeed[key] + 0) better = 1
            else if (rank == br[key] && $6 + 0 == bspeed[key] + 0 && $3 + 0 < bs[key] + 0) better = 1
            if (better) { bs[key] = $3; br[key] = rank; bspeed[key] = $6 }
        }
        END {
            for (d in bs) print d "\t" bs[d] "\t" br[d]
        }' "$1" 2>/dev/null
}

# --- Команды воркер → родитель (единственный писатель локов) ---
# cmd.<name> публикуется через tmp+mv: r|<round>, затем
# profile|<prof>|<proto>|<strategy> или domain|<dom>|<proto>|<strategy>.
# После orch_locked_set родитель переименовывает файл в applied.<name> — ACK раунда.

_supersweep_poll_interval() {
    local poll="${Z2R_SUPERSWEEP_POLL:-0.3}" int
    case "$poll" in ''|*[!0-9.]*|*..*|.) poll=0.3 ;; esac
    int="${poll%%.*}"
    case "$int" in ''|*[!0-9]*) int=0 ;; esac
    [ "$int" -gt 2 ] && poll=0.3
    [ -n "${poll//[0.]/}" ] || poll=0.3
    z2r_poll_interval "$poll"
}

_supersweep_request_lock() {
    local name="$1" round="$2" specs="$3" dir="$Z2R_SUPERSWEEP_DIR"
    printf 'r|%s\n%s\n' "$round" "$specs" > "${dir}/cmd.${name}.tmp.$$" \
        && mv -f "${dir}/cmd.${name}.tmp.$$" "${dir}/cmd.${name}" || return 1
    local t0=$SECONDS poll ack=""
    z2r_poll_sleep_init
    poll="$(_supersweep_poll_interval)"
    while [ $((SECONDS - t0)) -lt 15 ]; do
        _supersweep_cancelled && return 1
        if [ -f "${dir}/applied.${name}" ]; then
            IFS= read -r ack < "${dir}/applied.${name}" || true
            [ "$ack" != "r|${round}" ] || return 0
        fi
        sleep "$poll"
    done
    # последний взгляд вне условия цикла: ACK, записанный на последнем шаге,
    # иначе засчитается таймаутом даже при штатном интервале
    if [ -f "${dir}/applied.${name}" ]; then
        IFS= read -r ack < "${dir}/applied.${name}" || true
        [ "$ack" != "r|${round}" ] || return 0
    fi
    echo "supersweep: lock apply timeout (worker $name, round $round)" >&2
    return 1
}

# --- Вывод стратегии: бейджи TLS и краткий вердикт ---

_supersweep_badge() {
    local label="$1" raw="$2" badge btxt bst
    z2r_tls_version_badge "$label" "$raw" badge
    btxt="${badge%%|*}"; bst="${badge#*|}"
    case "$bst" in
        ok) printf '%b%-17s%b' "$green" "$btxt" "$plain" ;;
        http) if [ "${name:-}" = gv ]; then printf '%b%-17s%b' "$green" "$btxt" "$plain"; else printf '%b%-17s%b' "$yellow" "$btxt" "$plain"; fi ;;
        fail) printf '%b%-17s%b' "$red" "$btxt" "$plain" ;;
        *) printf '%b%-17s%b' "$plain" "$btxt" "$plain" ;;
    esac
}

# Перезагрузка firewall не должна превратить ответ рабочего сервиса
# в победителя тестовой стратегии: проверяем изоляцию до И после сети.
# Проверки здоровья ретраятся: на iptables без -w чужой
# xtables lock даёт транзиентный отказ. Если правила транспорта снёс
# внешний firewall-фреймворк (ndm на Keenetic), транспорт
# переустанавливается на месте — прогон продолжает работу.
_supersweep_probe_failure() {
    mkdir -p "$Z2R_SUPERSWEEP_DIR/probe"
    {
        printf 'reason=%s\npid=%s\n' "$1" "${Z2R_SUPERSWEEP_NFQ_PID:-}"
        if kill -0 "${Z2R_SUPERSWEEP_NFQ_PID:-}" 2>/dev/null; then echo process=running; else echo process=stopped; fi
        cat "${Z2R_SUPERSWEEP_QUEUE_FILE:-/proc/net/netfilter/nfnetlink_queue}" 2>/dev/null || :
    } > "$Z2R_SUPERSWEEP_DIR/probe/isolation-error"
    : > "$Z2R_SUPERSWEEP_DIR/cancel"
}

_supersweep_check_target() {
    local out seq_before seq_after try attempt isolation_lost v12 v13 dl noqueue_saved=0
    local check="${2:-z2r_tls_check_target}"
    for attempt in 1 2; do
        if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
            for try in 1 2 3; do
                if supersweep_probe_healthy; then break; fi
                if [ "$try" = 3 ]; then
                    echo 'Проверка здоровья тестового пробника не прошла: переустанавливаю правила транспорта.' >&2
                    if ! supersweep_transport_reinstall || ! supersweep_probe_healthy; then
                        echo 'Транспорт не восстановлен; прогон остановлен.' >&2
                        _supersweep_probe_failure transport_unavailable
                        return 1
                    fi
                    break
                fi
                sleep 1
            done
            seq_before="$(supersweep_probe_sequence)" || { _supersweep_probe_failure queue_unavailable; return 1; }
        fi
        isolation_lost=0
        out="$("$check" "$1")" || return 1
        if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
            for try in 1 2 3; do
                if supersweep_probe_healthy; then break; fi
                isolation_lost=1
                if [ "$try" = 3 ]; then
                    echo 'Проверка здоровья тестового пробника не прошла: переустанавливаю правила транспорта.' >&2
                    if ! supersweep_transport_reinstall || ! supersweep_probe_healthy; then
                        echo 'Транспорт не восстановлен; прогон остановлен.' >&2
                        _supersweep_probe_failure transport_unavailable
                        return 1
                    fi
                    break
                fi
                sleep 1
            done
            # Ответ при потере изоляции недостоверен; повторяем всю пробу один раз.
            [ "$isolation_lost" = 0 ] || continue
            # DNS-сбой до TCP не проверяет очередь и не отменяет остальные фазы.
            if [ "$check" = z2r_media_check ]; then
                case "$out" in UNKNOWN\|dns_error\|6\|000\|0\|*)
                    if [ "$attempt" = 1 ]; then
                        echo 'Не удалось разрешить имя media CDN: повторяю проверку один раз.' >&2
                        continue
                    fi
                    printf '%s\n' "$out"
                    return 0 ;;
                esac
            fi
            seq_after="$(supersweep_probe_sequence)" || { _supersweep_probe_failure queue_unavailable; return 1; }
            # Даже при общем росте счётчика один media GET мог пройти вне очереди.
            case "$out" in UNKNOWN\|noqueue\|*|UNKNOWN\|isolation_unavailable\|*) seq_after="$seq_before" ;; esac
            if [ "$seq_before" = "$seq_after" ]; then
                { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; } <<< "$out"
                # Снять состояние до cleanup: он удалит правила и остановит очередь.
                if [ "$noqueue_saved" = 0 ]; then
                    : > "$Z2R_SUPERSWEEP_DIR/probe/noqueue.log"
                    noqueue_saved=1
                fi
                {
                    printf 'attempt=%s\nurl=%s\nsequence_before=%s\nsequence_after=%s\n%s\n' "$attempt" "$1" "$seq_before" "$seq_after" "$out"
                    cat "${Z2R_SUPERSWEEP_QUEUE_FILE:-/proc/net/netfilter/nfnetlink_queue}"
                    case "${FWTYPE:-}" in
                        iptables) iptables-save -c -t mangle ;;
                        nft|nftables) nft -a list table inet "${ZAPRET_NFT_TABLE:-zapret2}" ;;
                    esac
                    ip rule show
                    ip route show table all
                } >> "$Z2R_SUPERSWEEP_DIR/probe/noqueue.log" 2>&1 || true
                if [ "$attempt" = 1 ]; then
                    echo 'Пакеты не попали в тестовую NFQUEUE: повторяю проверку той же стратегии один раз.' >&2
                    continue
                fi
                echo 'Пакеты не попали в тестовую NFQUEUE: проверьте маршрутизацию и DNS. Прогон остановлен.' >&2
                printf 'Проба %s: TLS 1.2=%s; TLS 1.3=%s; download=%s\n' "$1" "$v12" "$v13" "$dl" >&2
                _supersweep_probe_failure noqueue
                return 1
            fi
        fi
        printf '%s\n' "$out"
        return 0
    done
    echo 'Изоляция повторно нарушена во время проверки; прогон остановлен.' >&2
    _supersweep_probe_failure isolation_lost
    return 1
}

# progress.<name>.tsv: epoch, target, strategy, token, tls12, tls13, dl bytes, dl time, short,
# затем (когда проверялся IPv6) v6verdict, v6 tls12, v6 tls13 — хвостовые, consumers читают NF>=9.
_supersweep_progress_row() {
    local epoch="$1" target="$2" strat="$3" token="$4" v12="$5" v13="$6" dl="$7" short="$8" v12_6="${9:-}" v13_6="${10:-}" v6tok="${11:-}"
    local st12 st13 dlbytes dltime rc code unused st12_6 st13_6
    IFS='|' read -r rc code unused <<< "$v12"
    z2r_tls_version_state "$rc" "$code" st12
    IFS='|' read -r rc code unused <<< "$v13"
    z2r_tls_version_state "$rc" "$code" st13
    dlbytes="-"; dltime="-"
    if [ "$dl" != "skip" ]; then
        IFS='|' read -r rc code dlbytes dltime unused <<< "$dl"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
        "$epoch" "$target" "$strat" "$token" "$st12" "$st13" "$dlbytes" "$dltime" "$short"
    if [ -n "$v12_6" ]; then
        IFS='|' read -r rc code unused <<< "$v12_6"
        z2r_tls_version_state "$rc" "$code" st12_6
        IFS='|' read -r rc code unused <<< "$v13_6"
        z2r_tls_version_state "$rc" "$code" st13_6
        printf '\t%s\t%s\t%s' "$v6tok" "$st12_6" "$st13_6"
    fi
    printf '\n'
}

_supersweep_print_line() {
    local tag="$1" domain="$2" strat="$3" token="$4" v12="$5" v13="$6" short="$7" v12_6="${8:-}" v13_6="${9:-}"
    local color disp stamp
    case "$token" in
        ok) disp="OK  "; color="$green" ;;
        warn) disp="WARN"; color="$yellow" ;;
        unknown) disp="UNKNOWN"; color="$yellow" ;;
        *) disp="FAIL"; color="$red" ;;
    esac
    printf -v stamp '%(%H:%M:%S)T' -1 2>/dev/null || stamp="$(date '+%H:%M:%S')"
    if [ -n "$domain" ]; then
        printf '%s [%-3s] %-18s %3d: ' "$stamp" "$tag" "$domain" "$strat"
    else
        printf '%s [%-3s] %3d: ' "$stamp" "$tag" "$strat"
    fi
    printf '%b ' "${color}${disp}${plain}"
    _supersweep_badge tls1.2 "$v12"
    printf ' '
    _supersweep_badge tls1.3 "$v13"
    if [ -n "$v12_6" ]; then
        printf ' '
        _supersweep_badge "v6 1.2" "$v12_6"
        printf ' '
        _supersweep_badge "v6 1.3" "$v13_6"
    fi
    printf ' %b\n' "${color}${short}${plain}"
}

# --- Профильный воркер: стратегии 1..max ---

_supersweep_worker_priority() {
    [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ] || return 0
    [ -n "${BASHPID:-}" ] || return 0
    command -v renice >/dev/null 2>&1 || return 0
    local pid="$BASHPID" stat
    IFS= read -r stat < "/proc/$pid/stat" || return 0
    # Не повышать уже пониженный приоритет. Меняется только воркер:
    # основной и тестовый nfqws2 запускаются вне его дерева.
    set -- ${stat##*) }
    shift 16
    [ "$1" -lt 10 ] || return 0
    renice 10 -p "$pid" >/dev/null 2>&1 || true
}

_supersweep_worker_profile() {
    _supersweep_worker_priority
    local name="$1" tag="$2" profile="$3" proto_list="$4" url="$5" max="$6"
    local dir="$Z2R_SUPERSWEEP_DIR"
    local tls_pref="$7" pause_sec="$8"
    local s p round=0 out v12 v13 dl short token specs epoch
    local v12_6 v13_6 dl_6 s4 s6 s4tok s6tok famm mfam v6_on dluse
    local ok_list="" warn_list="" ok6_list="" full_list="" ok_stats="" warn_stats=""
    local n_ok=0 n_warn=0 n_fail=0 n_unknown=0
    local q12 q13 dlsize dltime rc code unused
    local ss_interrupted=0 psleep settle_v g
    # Settle входит в паузу; интервал проверок = пауза + время пробы.
    settle_v="${Z2R_SUPERSWEEP_SETTLE:-2}"
    case "$settle_v" in ''|*[!0-9]*) settle_v=2 ;; esac
    trap 'ss_interrupted=1' INT TERM
    set +e

    for ((s=1; s<=max; s++)); do
        if [ "$ss_interrupted" = 1 ] || _supersweep_cancelled; then break; fi
        round=$((round + 1))
        specs=""
        for p in $proto_list; do
            specs="${specs}profile|${profile}|${p}|${s}
"
        done
        _supersweep_request_lock "$name" "$round" "$specs" || { ss_interrupted=1; break; }
        _supersweep_settle

        v12_6=""; v13_6=""; dl_6=""; s4tok=""; s6tok=""; mfam=""
        v6_on=0; famm="v4"; media_text=""
        if [ "$name" = gv ] && [ "$Z2R_SUPERSWEEP_MEDIA" != 0 ] && [ "${Z2R_MEDIA_READY:-0}" = 1 ]; then
            out="$(z2r_media_target "$s" "$tls_pref")" || { ss_interrupted=1; break; }
            { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; \
              IFS= read -r v12_6; IFS= read -r v13_6; IFS= read -r dl_6; \
              IFS= read -r short; IFS= read -r mfam; } <<< "$out"
            media_text="${short#*|}"
            if [ -n "$v12_6" ] && [ "$v12_6" != "skip" ]; then
                v6_on=1
            fi
            case "$mfam" in
                "family|-6") [ "$v6_on" = 1 ] || famm="v6" ;;
            esac
        else
            if z2r_ipv6_available; then
                out="$(_supersweep_check_target "$url" z2r_tls_check_target_dual)" || { ss_interrupted=1; break; }
            else
                out="$(_supersweep_check_target "$url")" || { ss_interrupted=1; break; }
            fi
            # Один here-string на все шесть строк (v4 1-3, v6 4-6): отдельный
            # второй блок <<< "$out" читал вывод с начала — v6-переменные
            # получали v4-строки.
            { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; \
              IFS= read -r v12_6; IFS= read -r v13_6; IFS= read -r dl_6; } <<< "$out"
            if z2r_ipv6_available && [ -n "$v12_6" ] && [ "${v12_6%%|*}" != "N" ]; then
                v6_on=1
            fi
            # Вердикт dual из общего движка (ревью PR #92): прежде short
            # оставался вердиктом v4 — стратегия, зелёная лишь по v6, шла
            # в красные.
            if [ "$v6_on" = 1 ]; then
                short="$(z2r_tls_short_result_dual "$v12" "$v13" "$dl" "$v12_6" "$v13_6" "$dl_6" "$tls_pref")"
            else
                short="$(z2r_tls_short_result "$v12" "$v13" "$dl" "$tls_pref")"
            fi
            if [ "$name" = gv ] && [ "$Z2R_SUPERSWEEP_MEDIA" != 0 ]; then
                short="unknown|Плюшевый TLS/CDN-тест — медиаданные не проверены; ${short#*|}"
            fi
        fi
        # Вердикт НЕ затираем (см. автопрогон): суффикс « (IPv6)» — только
        # медиа-строке, TLS-ветка получает его из z2r_tls_short_result_dual.
        if [ "$v6_on" = 1 ]; then
            s4="$(z2r_tls_short_result "$v12" "$v13" "$dl" "$tls_pref")"
            s6="$(z2r_tls_short_result "$v12_6" "$v13_6" "$dl_6" "$tls_pref")"
            s4tok="${s4%%|*}"; s6tok="${s6%%|*}"
            if [ "$s4tok" = "ok" ] && [ "$s6tok" = "ok" ]; then
                famm="dual"
            elif [ "$s6tok" = "ok" ] && [ "$s4tok" != "ok" ]; then
                famm="v6"
                dl="$dl_6"
                if [ -n "$media_text" ]; then
                    short="${short%%|*}|${short#*|} (IPv6)"
                fi
            elif [ "$s6tok" != "fail" ] && [ "$s4tok" = "fail" ]; then
                famm="v6"
                dl="$dl_6"
            fi
        fi
        token="${short%%|*}"; short="${short#*|}"
        _supersweep_cancelled && { ss_interrupted=1; break; }

        q12=0; q13=0
        IFS='|' read -r rc code unused <<< "$v12"
        z2r_tls_code_ok "$code" && q12=1
        IFS='|' read -r rc code unused <<< "$v13"
        z2r_tls_code_ok "$code" && q13=1
        IFS='|' read -r rc code dlsize dltime unused <<< "$dl"
        if [ "$v6_on" = 1 ] && [ "$token" = "ok" ] && [ "$s6tok" = "ok" ]; then
            ok6_list="${ok6_list}${ok6_list:+ }${s}"
        fi
        dluse="$dl"
        [ "$famm" = "v6" ] && dluse="$dl_6"
        case "$token" in
            ok)
                n_ok=$((n_ok + 1)); ok_list="${ok_list}${ok_list:+ }${s}"
                if [ "$q12" = 1 ] && [ "$q13" = 1 ]; then
                    full_list="${full_list}${full_list:+ }${s}"
                fi
                if [ "$dluse" != "skip" ] && [[ "$dltime" =~ ^[0-9]+\.?[0-9]*$ ]]; then
                    ok_stats="${ok_stats}${s}|${dltime}|${dlsize}|${short}|${famm}"$'\n'
                fi
                ;;
            warn)
                n_warn=$((n_warn + 1)); warn_list="${warn_list}${warn_list:+ }${s}"
                if [ "$dluse" != "skip" ] && [[ "$dltime" =~ ^[0-9]+\.?[0-9]*$ ]]; then
                    warn_stats="${warn_stats}${s}|${dltime}|${dlsize}|${short}|${famm}"$'\n'
                fi
                ;;
            unknown) n_unknown=$((n_unknown + 1)) ;;
            *)
                token="fail"; n_fail=$((n_fail + 1))
                ;;
        esac

        if [ "$v6_on" = 1 ]; then
            # Две строки — по семье; в слоте домена печатается v4/v6.
            case "$s4tok" in ok|warn|unknown|fail) d4="$s4tok" ;; *) d4="fail" ;; esac
            case "$s6tok" in ok|warn|unknown|fail) d6="$s6tok" ;; *) d6="fail" ;; esac
            s6text="${s6#*|}"
            [ "$famm" = "v6" ] && [ -n "$media_text" ] && s6text="$media_text"
            _supersweep_print_line "$tag" "v4" "$s" "$d4" "$v12" "$v13" "${s4#*|}"
            _supersweep_print_line "$tag" "v6" "$s" "$d6" "$v12_6" "$v13_6" "$s6text"
        else
            _supersweep_print_line "$tag" "" "$s" "$token" "$v12" "$v13" "$short"
        fi
        printf -v epoch '%(%s)T' -1 2>/dev/null || epoch="$(date +%s)"
        if [ "$v6_on" = 1 ]; then
            _supersweep_progress_row "$epoch" "$profile" "$s" "$token" "$v12" "$v13" "$dluse" "$short" \
                "$v12_6" "$v13_6" "${s6tok:-fail}" >> "${dir}/progress.${name}.tsv"
        else
            _supersweep_progress_row "$epoch" "$profile" "$s" "$token" "$v12" "$v13" "$dluse" "$short" \
                >> "${dir}/progress.${name}.tsv"
        fi

        if [ "$s" -lt "$max" ]; then
            # Обе TLS зелёные → GREEN_PAUSE (0 отключает), в том числе для Discord.
            psleep="$pause_sec"
            if [ "$psleep" -gt "$settle_v" ]; then
                psleep=$((psleep - settle_v))
            else
                psleep=0
            fi
            if [ "$token" = ok ] && [ "$q12" = 1 ] && [ "$q13" = 1 ]; then
                g="${Z2R_SUPERSWEEP_GREEN_PAUSE:-5}"
                case "$g" in ''|*[!0-9]*) g=5 ;; esac
                if [ "$g" -gt 0 ]; then psleep="$g"; fi
            fi
            printf '%s\t%s\t%s\t%s\n' "$name" "$s" "$psleep" >> "${dir}/pacing.tsv"
            [ "$psleep" -gt 0 ] && _supersweep_sleep "$psleep"
        fi
    done
    # До записи best.<name> сохраняем traps против повторного INT.
    # interrupted помечает неполный проход: родитель не должен применять его результат.

    local ss_incomplete=0
    [ "$s" -le "$max" ] && ss_incomplete=1

    # Самая быстрая зелёная; без докачки — первая; без зелёных — жёлтая.
    # Пулы семей: dual → v4 → v6 (зелёная на любой семье годится).
    local best="" best_short="" best_kind="" win
    if [ -n "$ok_stats" ]; then
        win="$(printf '%s\n' "$ok_stats" | awk -F'|' -v want=dual 'BEGIN{max=-1} $5==want {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}')"
        [ -n "$win" ] || win="$(printf '%s\n' "$ok_stats" | awk -F'|' -v want=v4 'BEGIN{max=-1} $5==want {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}')"
        [ -n "$win" ] || win="$(printf '%s\n' "$ok_stats" | awk -F'|' -v want=v6 'BEGIN{max=-1} $5==want {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}')"
        best="${win%%|*}"; best_kind="best"
        best_short="$(printf '%s' "$win" | cut -d'|' -f4)"
    fi
    if [ -z "$best" ] && [ -n "$ok_list" ]; then
        best="${ok_list%% *}"; best_kind="best"; best_short="сервер ответил (без докачки)"
    fi
    if [ -z "$best" ] && [ -n "$warn_list" ]; then
        best="${warn_list%% *}"; best_kind="warn"
        best_short="жёлтая (единственная без красных)"
        if [ -n "$warn_stats" ]; then
            win="$(printf '%s' "$warn_stats" | awk -F'|' 'BEGIN{max=-1} {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}')"
            best="${win%%|*}"; best_short="$(printf '%s' "$win" | cut -d'|' -f4)"
        fi
    fi

    {
        printf 'best=%s\n' "$best"
        printf 'best_kind=%s\n' "$best_kind"
        printf 'best_short=%s\n' "$best_short"
        printf 'greens=%s\n' "$ok_list"
        printf 'fulls=%s\n' "$full_list"
        printf 'greens6=%s\n' "$ok6_list"
        printf 'warns=%s\n' "$warn_list"
        printf 'n_ok=%s\n' "$n_ok"
        printf 'n_warn=%s\n' "$n_warn"
        printf 'n_fail=%s\n' "$n_fail"
        printf 'n_unknown=%s\n' "$n_unknown"
        printf 'interrupted=%s\n' "$ss_incomplete"
    } > "${dir}/best.${name}"
    : > "${dir}/done.${name}"
}

# --- QUIC-воркер (профиль 5, UDP 443): реальные h3-пробы видео ---
# Протокол локов как у профильных воркеров (profile|5|udp|<s>), проверка —
# z2r_quic_strategy_verdict (Z2R_QUIC_ROUNDS повторов круга). Медиа-кеш
# готовит родитель перед фазой gv — QUIC идёт сразу после и переиспользует
# ссылки. Только обычный режим: в фоновой изоляции UDP через TCP-очередь не идёт.
_supersweep_worker_quic() {
    _supersweep_worker_priority
    local name="$1" max="$2" pause_sec="$3"
    local dir="$Z2R_SUPERSWEEP_DIR"
    local s round=0 out token speed short epoch gh
    local ok_list="" warn_list="" ok_stats="" warn_stats=""
    local n_ok=0 n_warn=0 n_fail=0 n_unknown=0
    local ss_interrupted=0 psleep settle_v g
    settle_v="${Z2R_SUPERSWEEP_SETTLE:-2}"
    case "$settle_v" in ''|*[!0-9]*) settle_v=2 ;; esac
    trap 'ss_interrupted=1' INT TERM
    set +e
    # Cancel-файл прогона виден QUIC-пробам: z2r_quic_probe проверяет
    # $Z2R_QUIC_SWEEP_DIR/cancel на каждой позиции.
    Z2R_QUIC_SWEEP_DIR="$dir"
    # Бинарь пробы — только наш h3-curl (контракт _z2r_quic_trial): без
    # Z2R_QUIC_CURL проба падает на PATH-curl без HTTP3 и врёт «held».
    Z2R_QUIC_CURL="$(z2r_quic_curl_detect 2>/dev/null)" || Z2R_QUIC_CURL=""
    if [ "${Z2R_MEDIA_READY:-0}" != 1 ] || [ ! -s "${Z2R_MEDIA_DIR:-}/video.params" ]; then
        echo -e "$(date '+%H:%M:%S') ${yellow}QUIC: медиа-ссылки не получены — фаза пропущена, лок не менялся.${plain}"
        {
            printf 'best=\n'
            printf 'best_kind=\n'
            printf 'best_short=медиа-ссылки не получены\n'
            printf 'greens=\n'
            printf 'fulls=\n'
            printf 'warns=\n'
            printf 'n_ok=0\n'
            printf 'n_warn=0\n'
            printf 'n_fail=0\n'
            printf 'n_unknown=0\n'
            printf 'interrupted=1\n'
        } > "${dir}/best.${name}"
        : > "${dir}/done.${name}"
        return 0
    fi
    # DNS-гейт googlevideo: живой резолв — тишина, мусор — громко и один раз.
    gh=""
    IFS='|' read -r _ _ gh _ < "${Z2R_MEDIA_DIR}/video.params" 2>/dev/null || gh=""
    if type z2r_gv_dns_gate >/dev/null 2>&1 && [ -n "$gh" ]; then
        z2r_gv_dns_gate "$gh" >&2 || :
    fi

    for ((s=1; s<=max; s++)); do
        if [ "$ss_interrupted" = 1 ] || _supersweep_cancelled; then break; fi
        round=$((round + 1))
        _supersweep_request_lock "$name" "$round" "profile|5|udp|${s}" || { ss_interrupted=1; break; }
        _supersweep_settle
        out="$(z2r_quic_strategy_verdict "$s")" || out=""
        token="${out%%|*}"
        if [ -z "$out" ] || [ "$token" = "cancelled" ]; then
            ss_interrupted=1
            break
        fi
        speed="${out#*|}"; speed="${speed%%|*}"
        short="${out#*|}"; short="${short#*|}"
        _supersweep_cancelled && { ss_interrupted=1; break; }

        case "$token" in
            green)
                token="ok"; n_ok=$((n_ok + 1))
                ok_list="${ok_list}${ok_list:+ }${s}"
                ok_stats="${ok_stats}${s}|${speed}|0|${short}"$'\n'
                ;;
            warn)
                token="warn"; n_warn=$((n_warn + 1))
                warn_list="${warn_list}${warn_list:+ }${s}"
                warn_stats="${warn_stats}${s}|${speed}|0|${short}"$'\n'
                ;;
            unknown) token="unknown"; n_unknown=$((n_unknown + 1)) ;;
            *) token="fail"; n_fail=$((n_fail + 1)) ;;
        esac

        # Та же строка прогресса, что у профильных воркеров: TLS-колонки —
        # прочерк (у QUIC нет версий 1.2/1.3), скорость живёт в short.
        printf -v epoch '%(%s)T' -1 2>/dev/null || epoch="$(date +%s)"
        printf '%s\t5\t%s\t%s\t-\t-\t-\t-\t%s\n' "$epoch" "$s" "$token" "$short" \
            >> "${dir}/progress.${name}.tsv"
        case "$token" in
            ok)      printf '%s [%-3s] %3d: %b %b\n' "$(date '+%H:%M:%S')" "$name" "$s" "${green}OK  ${plain}" "${green}${short}${plain}" ;;
            warn)    printf '%s [%-3s] %3d: %b %b\n' "$(date '+%H:%M:%S')" "$name" "$s" "${yellow}WARN${plain}" "${yellow}${short}${plain}" ;;
            unknown) printf '%s [%-3s] %3d: %b %b\n' "$(date '+%H:%M:%S')" "$name" "$s" "${yellow}UNKNOWN${plain}" "${yellow}${short}${plain}" ;;
            *)       printf '%s [%-3s] %3d: %b %b\n' "$(date '+%H:%M:%S')" "$name" "$s" "${red}FAIL${plain}" "${red}${short}${plain}" ;;
        esac

        if [ "$s" -lt "$max" ]; then
            psleep="$pause_sec"
            if [ "$psleep" -gt "$settle_v" ]; then
                psleep=$((psleep - settle_v))
            else
                psleep=0
            fi
            if [ "$token" = ok ]; then
                g="${Z2R_SUPERSWEEP_GREEN_PAUSE:-5}"
                case "$g" in ''|*[!0-9]*) g=5 ;; esac
                if [ "$g" -gt 0 ]; then psleep="$g"; fi
            fi
            printf '%s\t%s\t%s\t%s\n' "$name" "$s" "$psleep" >> "${dir}/pacing.tsv"
            [ "$psleep" -gt 0 ] && _supersweep_sleep "$psleep"
        fi
    done

    local ss_incomplete=0
    [ "$s" -le "$max" ] && ss_incomplete=1

    # Самая быстрая зелёная по суммарной скорости проб; без зелёных — жёлтая.
    local best="" best_short="" best_kind="" win
    if [ -n "$ok_stats" ]; then
        win="$(printf '%s' "$ok_stats" | awk -F'|' 'BEGIN{max=-1} {v=$2+0; if (v>max) {max=v; line=$0}} END{print line}')"
        best="${win%%|*}"; best_kind="best"
        best_short="$(printf '%s' "$win" | cut -d'|' -f4-)"
    fi
    if [ -z "$best" ] && [ -n "$ok_list" ]; then
        best="${ok_list%% *}"; best_kind="best"; best_short="h3 ответил (без скорости)"
    fi
    if [ -z "$best" ] && [ -n "$warn_list" ]; then
        best="${warn_list%% *}"; best_kind="warn"
        best_short="жёлтая (единственная без красных)"
        if [ -n "$warn_stats" ]; then
            win="$(printf '%s' "$warn_stats" | awk -F'|' 'BEGIN{max=-1} {v=$2+0; if (v>max) {max=v; line=$0}} END{print line}')"
            best="${win%%|*}"; best_short="$(printf '%s' "$win" | cut -d'|' -f4-)"
        fi
    fi

    {
        printf 'best=%s\n' "$best"
        printf 'best_kind=%s\n' "$best_kind"
        printf 'best_short=%s\n' "$best_short"
        printf 'greens=%s\n' "$ok_list"
        printf 'fulls=\n'
        printf 'warns=%s\n' "$warn_list"
        printf 'n_ok=%s\n' "$n_ok"
        printf 'n_warn=%s\n' "$n_warn"
        printf 'n_fail=%s\n' "$n_fail"
        printf 'n_unknown=%s\n' "$n_unknown"
        printf 'interrupted=%s\n' "$ss_incomplete"
    } > "${dir}/best.${name}"
    : > "${dir}/done.${name}"
}

# TSV: ok_winner, ok_cover, total, warn_winner, warn_cover.
# Рейтинг: покрытие → сумма скоростей → меньший номер. Warn только для отчёта.
_supersweep_rkn_winners() {
    local total="$1" file="$2"
    awk -F'\t' -v total="$total" '
        $4 == "ok"   { c[$3]++; sp[$3] += $6 }
        $4 == "warn" { w[$3]++; wsp[$3] += $6 }
        END {
            bs = ""; bc = 0; bsp = 0
            for (s in c) {
                if (c[s] > bc || (c[s] == bc && sp[s] > bsp) || (c[s] == bc && sp[s] == bsp && (bs == "" || s+0 < bs+0))) {
                    bs = s; bc = c[s]; bsp = sp[s]
                }
            }
            ws = ""; wc = 0; wspd = 0
            for (s in w) {
                if (w[s] > wc || (w[s] == wc && wsp[s] > wspd) || (w[s] == wc && wsp[s] == wspd && (ws == "" || s+0 < ws+0))) {
                    ws = s; wc = w[s]; wspd = wsp[s]
                }
            }
            print bs "\t" bc "\t" total "\t" ws "\t" wc
        }' "$file" 2>/dev/null
}

# --- РКН: все стратегии каждого домена; YouTube-зелёные первыми ---
# Один эталонный домен может быть мёртв — остальные нельзя пропускать.

_supersweep_rkn_record() {
    # Аргументы: domain, strategy, engine out (3 строки), tls_pref.
    # stdout: ok|warn|fail; stderr: строка для консоли.
    local d="$1" s="$2" out="$3" tls_pref="$4"
    local v12 v13 dl short token dlsize dltime speed rc code unused epoch
    { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; } <<< "$out"
    short="$(z2r_tls_short_result "$v12" "$v13" "$dl" "$tls_pref")"
    token="${short%%|*}"; short="${short#*|}"
    dlsize="-"; dltime="-"; speed=0
    if [ "$dl" != "skip" ]; then
        IFS='|' read -r rc code dlsize dltime unused <<< "$dl"
        speed="$(awk -v sz="$dlsize" -v t="$dltime" 'BEGIN{if (t ~ /^[0-9]+\.?[0-9]*$/ && t+0>0) printf "%.0f", sz/t; else print 0}')"
    fi
    case "$token" in ok|warn) ;; *) token="fail" ;; esac
    _supersweep_print_line "RKN" "$d" "$s" "$token" "$v12" "$v13" "$short" >&2
    printf -v epoch '%(%s)T' -1 2>/dev/null || epoch="$(date +%s)"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$epoch" "$d" "$s" "$token" "$dlsize" "$speed" \
        >> "${Z2R_SUPERSWEEP_DIR}/coverage.tsv"
    _supersweep_progress_row "$epoch" "$d" "$s" "$token" "$v12" "$v13" "$dl" "$short" \
        >> "${Z2R_SUPERSWEEP_DIR}/progress.rkn.tsv"
    printf '%s\n' "$token"
}

_supersweep_worker_rkn() {
    _supersweep_worker_priority
    local name="$1" max="$2" par="$3" tls_pref="$4" pause_sec="$5"
    shift 5
    local domains="$*"
    local dir="$Z2R_SUPERSWEEP_DIR"
    local tmpd="${dir}/wrkn"
    local ref d url round=0 token out s v12 v13 rc code12 code13 unused
    local -a targets
    read -r -a targets <<< "$domains"
    local ss_interrupted=0
    trap 'ss_interrupted=1' INT TERM
    set +e
    mkdir -p "$tmpd" 2>/dev/null

    ref="$(z2r_test_url_domain "${targets[0]}")"

    # Порядок по результатам YouTube меняет только очередность, не набор стратегий.
    local s_list=""
    s_list="$(for ((s=1; s<=max; s++)); do printf '%s\n' "$s"; done | awk -v ytfile="${dir}/progress.yt.tsv" '
        BEGIN {
            while ((getline line < ytfile) > 0) {
                split(line, yf, "\t"); yt[yf[3]] = yf[4]
            }
            close(ytfile)
        }
        {
            rank = 1
            if (yt[$1] == "ok") rank = 0
            else if (yt[$1] == "warn") rank = 1
            else if (yt[$1] != "") rank = 2
            printf "%d %d\n", rank, $1
        }' 2>/dev/null | sort -k1,1n -k2,2n | awk '{printf "%s%s", sep, $2; sep = " "} END{printf "\n"}')"
    [ -n "$s_list" ] || s_list="$(for ((s=1; s<=max; s++)); do printf '%s ' "$s"; done)"

    # Полный последовательный проход каждого домена против rate-эвристик ТСПУ.
    local dtot="$(_supersweep_count_list "$domains")" dnum=0 dom_first=1 peff g
    for url in "${targets[@]}"; do
        d="$(z2r_test_url_domain "$url")"
        url="$(z2r_normalize_test_url "$url")"
        [ "$ss_interrupted" = 1 ] && break
        _supersweep_cancelled && break
        [ "$dom_first" = 1 ] || _supersweep_sleep "$pause_sec"
        dom_first=0
        dnum=$((dnum + 1))
        echo -e "$(date '+%H:%M:%S') ${cyan}РКН: ${url} (${dnum}/${dtot}) — полный проход стратегий${plain}" >&2
        for s in $s_list; do
            [ "$ss_interrupted" = 1 ] && break
            _supersweep_cancelled && break
            round=$((round + 1))
            _supersweep_request_lock "$name" "$round" "domain|${d}|tls|${s}" || { ss_interrupted=1; break; }
            _supersweep_settle
            _supersweep_check_target "$url" > "${tmpd}/r.0" </dev/null \
                || { ss_interrupted=1; break; }
            [ "$ss_interrupted" = 1 ] && break
            out="$(< "${tmpd}/r.0")"
            [ -n "$out" ] || out="28|000|-|-|-
28|000|-|-|-
skip"
            token="$(_supersweep_rkn_record "$d" "$s" "$out" "$tls_pref")"
            { IFS= read -r v12; IFS= read -r v13; } <<< "$out"
            IFS='|' read -r rc code12 unused <<< "$v12"
            IFS='|' read -r rc code13 unused <<< "$v13"
            # Обе TLS зелёные → GREEN_PAUSE (0 отключает), иначе пауза пользователя без эскалации.
            peff="$pause_sec"
            if [ "$token" = ok ] \
                && z2r_tls_code_ok "$code12" \
                && z2r_tls_code_ok "$code13"; then
                g="${Z2R_SUPERSWEEP_GREEN_PAUSE:-5}"
                case "$g" in ''|*[!0-9]*) g=5 ;; esac
                if [ "$g" -gt 0 ]; then peff="$g"; fi
            fi
            printf '%s\t%s\t%s\t%s\n' "rkn" "$s" "$peff" >> "${dir}/pacing.tsv"
            [ "$peff" -gt 0 ] && _supersweep_sleep "$peff"
        done
    done
    # До best.<name> сохраняем traps против повторного INT; неполную карту не применять.
    # После for s остаётся последним номером; завершение проверяем по coverage.tsv.

    local ss_incomplete=0 probed=0 need=0
    for d in $s_list; do need=$((need + 1)); done
    probed="$(cut -f3 "${dir}/coverage.tsv" 2>/dev/null | sort -u | wc -l | tr -d '[:space:]')"
    [ -n "$probed" ] || probed=0
    [ "$probed" -lt "$need" ] && ss_incomplete=1

    # Warn только для отчёта: сплошной жёлтый может означать деградацию канала.
    local winner_line
    winner_line="$(_supersweep_rkn_winners "$dtot" "${dir}/coverage.tsv")"
    {
        printf 'winner=%s\n' "$(printf '%s' "$winner_line" | cut -f1)"
        printf 'winner_cover=%s\n' "$(printf '%s' "$winner_line" | cut -f2)"
        printf 'winner_total=%s\n' "$(printf '%s' "$winner_line" | cut -f3)"
        printf 'warn_winner=%s\n' "$(printf '%s' "$winner_line" | cut -f4)"
        printf 'warn_winner_cover=%s\n' "$(printf '%s' "$winner_line" | cut -f5)"
        printf 'reference=%s\n' "$ref"
        printf 'interrupted=%s\n' "$ss_incomplete"
    } > "${dir}/best.${name}"
    : > "${dir}/done.${name}"
}

# --- Родитель: применение результатов и сводка ---
# Применяем завершённые профили сразу, не дожидаясь РКН.
# applied.done.<name>: стратегия | none | error; для РКН — domains.

_supersweep_settle_worker() {
    local name="$1" pkey="$2" protos="$3" cfg="$4"
    local dir="$Z2R_SUPERSWEEP_DIR"
    local best best_short marker="none" old_udp_ports
    if [ "$name" = rkn ]; then
        best="$(_supersweep_kv_read "${dir}/best.rkn" winner)"
        best_short="покрывает $(_supersweep_kv_read "${dir}/best.rkn" winner_cover)/$(_supersweep_kv_read "${dir}/best.rkn" winner_total) доменов"
    else
        best="$(_supersweep_profile_best "$name")"
        best_short="$(_supersweep_kv_read "${dir}/best.${name}" best_short)"
    fi
    # best/done пишутся и при отмене; interrupted запрещает применение частичного результата.
    if [ "$(_supersweep_kv_read "${dir}/best.${name}" interrupted)" = 1 ]; then
        if [ "$name" != rkn ]; then
            _supersweep_restore_prev profile "$pkey"
        fi
        printf 'none\n' > "${dir}/applied.done.${name}"
        return 0
    fi
    if [ "$name" = rkn ]; then
        # Зелёные доменные победители — сразу; жёлтые — только по согласию в сводке.
        local dwin dstr drank
        _supersweep_rkn_domain_winners "${dir}/coverage.tsv" \
            | while IFS="$(printf '\t')" read -r dwin dstr drank; do
                [ -n "$dwin" ] || continue
                [ "$drank" = 0 ] || continue
                if orch_locked_set "$dwin" tls "$dstr"; then
                    printf 'domain\t%s\t%s\n' "$dwin" "$dstr" >> "${dir}/applied.tsv"
                    echo -e "$(date '+%H:%M:%S') ${Fgreen}РКН: домен ${dwin} — применена стратегия ${dstr}${plain}"
                fi
            done
        marker="domains"
    fi
    # Победитель профиля РКН — дефолт для доменов без персонального лока.
    if [ -n "$best" ]; then
        old_udp_ports="$(config_get_var "$cfg" NFQWS2_PORTS_UDP)"
        if profile_state_set_and_apply "$pkey" "$protos" "$best" "$cfg"; then
            [ "$name" = rkn ] || marker="$best"
            printf 'profile\t%s\t%s\n' "$pkey" "$best" >> "${dir}/applied.tsv"
            if [ "$name" = rkn ]; then
                echo -e "$(date '+%H:%M:%S') ${Fgreen}Профиль ${pkey} (РКН): применена стратегия ${best}${plain} (${best_short})"
            else
                echo -e "$(date '+%H:%M:%S') ${Fgreen}Профиль ${pkey}: воркер завершён — применена лучшая стратегия ${best}${plain} (${best_short})"
            fi
            profile_strategy_restart_if_needed "$pkey" "$cfg" "$old_udp_ports"
            [ "$name" = rkn ] || telemetry_notify
        else
            if [ "$name" = rkn ]; then
                echo -e "$(date '+%H:%M:%S') ${red}Профиль ${pkey} (РКН): не удалось применить стратегию ${best}.${plain}" >&2
            else
                marker="error"
                echo -e "$(date '+%H:%M:%S') ${red}Профиль ${pkey}: не удалось применить стратегию ${best}.${plain}" >&2
            fi
        fi
    elif [ "$name" = rkn ]; then
        echo -e "$(date '+%H:%M:%S') ${yellow}РКН: зелёного покрытия нет — профильная строка не менялась.${plain}" >&2
    else
        # Нет победителя — сразу вернуть прежний профильный лок.
        _supersweep_restore_prev profile "$pkey"
    fi
    if [ "$name" = rkn ]; then telemetry_notify; fi
    printf '%s\n' "$marker" > "${dir}/applied.done.${name}"
    return 0
}

# Вызывать в цикле и после wait: воркер может выйти до обработки done.
# При отмене не вызывать: новые результаты применять нельзя.
_supersweep_settle_pass() {
    local cfg="$1" dir="$Z2R_SUPERSWEEP_DIR" wname
    _supersweep_cancelled && return 0
    for wname in yt gv quic ds rkn; do
        [ -e "${dir}/done.${wname}" ] || continue
        [ -e "${dir}/applied.done.${wname}" ] && continue
        case "$wname" in
            yt)  _supersweep_settle_worker yt  1 "tls http" "$cfg" ;;
            gv)  _supersweep_settle_worker gv  2 "tls"       "$cfg" ;;
            quic) _supersweep_settle_worker quic 5 "udp"     "$cfg" ;;
            ds)  _supersweep_settle_worker ds  4 "tls"       "$cfg" ;;
            rkn) _supersweep_settle_worker rkn 3 "tls"       "$cfg" ;;
        esac
    done
    return 0
}

_supersweep_apply_cmd() {
    local f="$1" dir="$Z2R_SUPERSWEEP_DIR"
    local ORCH_LOCK_FILE="${ORCH_LOCK_FILE}" ORCH_ACTIVE_SCOPE="${ORCH_ACTIVE_SCOPE:-default}"
    if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
        ORCH_LOCK_FILE="${dir}/probe/locked.tsv"
        ORCH_ACTIVE_SCOPE=default
    fi
    local name="${f##*/cmd.}"
    local target="${dir}/applied.${name}"
    # Pipe-subshell наследует orch_locked_set; файлы общие, писатель один.
    tail -n +2 "$f" 2>/dev/null | while IFS='|' read -r kind key proto val; do
        [ -n "$kind" ] || continue
        case "$kind" in
            profile|domain) orch_locked_set "$key" "$proto" "$val" || exit 1 ;;
        esac
    done || return 1
    [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" != 1 ] || chmod 644 "$ORCH_LOCK_FILE" || return 1
    mv -f "$f" "$target" 2>/dev/null || return 1
    return 0
}

_supersweep_kv_read() {
    # file, key → значение (пусто, если отсутствует).
    [ -f "$1" ] || return 0
    local key value
    while IFS='=' read -r key value || [ -n "$key" ]; do
        [ "$key" = "$2" ] || continue
        printf '%s\n' "$value"
        return 0
    done < "$1"
    return 0
}

# Одинаковый допуск для раннего и резервного применения в сводке.
_supersweep_profile_best() {
    local file="${Z2R_SUPERSWEEP_DIR}/best.$1"
    [ "$(_supersweep_kv_read "$file" best_kind)" != warn ] || return 0
    _supersweep_kv_read "$file" best
}

# Innertube требует рабочий профиль YT, даже когда основной zapret2 не обходит DPI.
_supersweep_prepare_media() {
    local cfg="$1" dir="$Z2R_SUPERSWEEP_DIR" best probe=0
    Z2R_MEDIA_READY=0
    if ! type z2r_media_prepare >/dev/null 2>&1; then
        echo resolver_unavailable > "$dir/media-status"
        echo 'Googlevideo: Media UNKNOWN, нет media-модуля; fallback TLS/CDN без автоматического применения профиля 2.' >&2
        return 0
    fi
    best="$(_supersweep_profile_best yt)"
    if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ] && [ -n "$best" ]; then
        supersweep_probe_start 1 "$cfg" || return 1
        probe=1
        if ! { printf 'r|media-resolve\nprofile|1|tls|%s\nprofile|1|http|%s\n' "$best" "$best" > "$dir/cmd.yt" \
            && _supersweep_apply_cmd "$dir/cmd.yt"; }; then
            supersweep_probe_stop || :
            return 1
        fi
    fi
    if [ -n "$best" ]; then
        echo "Googlevideo: получение медиассылок через рабочую YT-стратегию $best." >&2
        _supersweep_settle
    else
        echo 'Googlevideo: рабочая YT-стратегия не найдена; пробую получить ссылки через текущее соединение.' >&2
    fi
    if ! z2r_media_prepare; then
        Z2R_MEDIA_READY=0
        echo resolver_unavailable > "$dir/media-status"
    fi
    [ "$probe" = 0 ] || supersweep_probe_stop || return 1
    # Preflight «жив ли googlevideo-кеш» (по IP:443 без SNI) — один раз перед
    # gv-фазой. Именно ПОСЛЕ остановки изолированного пробника: проверка идёт
    # рабочим каналом, как у пользователя. Прогон не останавливаем.
    if type z2r_gv_cache_preflight >/dev/null 2>&1; then
        gh=""
        IFS='|' read -r _ _ gh _ < "${Z2R_MEDIA_DIR:-}/video.params" 2>/dev/null || gh=""
        [ -z "$gh" ] || z2r_gv_cache_preflight "$gh" | z2r_gv_cache_preflight_print >&2 || :
    fi
    return 0
}

_supersweep_restore_prev() {
    # Пробы писали только приватный файл. Рабочие локи мог изменить пользователь.
    [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ] && return 0
    # Фильтры: kind (profile|domain, пусто = все), необязательный key.
    local dir="$Z2R_SUPERSWEEP_DIR" want_kind="${1:-}" want_key="${2:-}"
    local kind key proto prev
    [ -f "${dir}/prev.tsv" ] || return 0
    while IFS='|' read -r kind key proto prev; do
        [ -n "$kind" ] || continue
        [ -z "$want_kind" ] || [ "$kind" = "$want_kind" ] || continue
        [ -z "$want_key" ] || [ "$key" = "$want_key" ] || continue
        case "$prev" in
            ''|auto) orch_locked_clear "$key" "$proto" || true ;;
            *) orch_locked_set "$key" "$proto" "$prev" || true ;;
        esac
    done < "${dir}/prev.tsv"
    return 0
}

_supersweep_status_write() {
    local dir="$Z2R_SUPERSWEEP_DIR" epoch
    printf -v epoch '%(%s)T' -1 2>/dev/null || epoch="$(date +%s)"
    {
        printf 'state=%s\n' "$1"
        printf 'scope=%s\n' "${ORCH_ACTIVE_SCOPE:-default}"
        printf 'started=%s\n' "$2"
        printf 'updated=%s\n' "$epoch"
        printf 'tls_pref=%s\n' "$3"
        printf 'pause=%s\n' "$4"
        printf 'settle=%s\n' "${Z2R_SUPERSWEEP_SETTLE:-2}"
        printf 'rkn_par=%s\n' "$5"
        printf 'alive=%s\n' "$6"
        printf 'domains=%s\n' "$7"
    } > "${dir}/status.tmp.$$" && mv -f "${dir}/status.tmp.$$" "${dir}/status"
}

# Несжатый tar финальных результатов, как backup_create_core.
# Entware: в non-login PATH /opt/usr/bin/tar может быть BusyBox без create.
# Приоритет: Z2R_SUPERSWEEP_TAR → PATH → известные GNU tar.
_supersweep_tar_create() {
    local tgz="$1" dir="$2" t
    for t in "${Z2R_SUPERSWEEP_TAR:-}" tar /opt/bin/tar /opt/libexec/tar-gnu; do
        [ -n "$t" ] || continue
        "$t" -cf "$tgz" -C "$dir" . >/dev/null 2>&1 && [ -s "$tgz" ] && return 0
        rm -f "$tgz"
    done
    return 1
}


# UUID из telemetry.config; пусто, если телеметрия не инициализирована.
_supersweep_stats_uuid() {
    local cfg="${TELEMETRY_CFG:-/opt/zator/z2r_lib/telemetry.config}"
    [ -f "$cfg" ] || return 0
    sed -n 's/^tel_uuid=//p' "$cfg" | head -n1
}

_supersweep_stats_enabled() {
    local cfg="${TELEMETRY_CFG:-/opt/zator/z2r_lib/telemetry.config}"
    [ -f "$cfg" ] && grep -q '^tel_enabled=1$' "$cfg"
}

# meta.tsv: связь с телеметрией; blob_* как в send_stats.
# Глобальный blob: fake_default_tls/maxru; без override профиль наследует его.
_supersweep_meta_write() {
    local dir="$Z2R_SUPERSWEEP_DIR"
    local uuid prov blob_cfg blob_global p b_val v m
    uuid="$(_supersweep_stats_uuid)"
    prov=""
    if [ -s "${PROVIDER_TXT:-/opt/zator/extra_strats/cache/provider.txt}" ]; then
        prov="$(head -n1 "${PROVIDER_TXT:-/opt/zator/extra_strats/cache/provider.txt}" | head -c 60)"
    fi
    blob_cfg="${ZAPRET2_ROOT:-/opt/zapret2}/config"
    [ -f "$blob_cfg" ] || blob_cfg="${ZAPRET2_ROOT:-/opt/zapret2}/config.default"
    blob_global=""
    if type config_tls_blob_menu_value >/dev/null 2>&1 && [ -f "$blob_cfg" ]; then
        blob_global="$(config_tls_blob_menu_value "$blob_cfg")"
        [ "$blob_global" = "default" ] && blob_global="fake_default_tls"
        [ "$blob_global" = "неизвестно" ] && blob_global=""
    fi
    {
        printf 'uuid\t%s\n' "$uuid"
        printf 'provider\t%s\n' "$prov"
        printf 'created\t%s\n' "$(date +%s)"
        printf 'zapret2\t%s\n' "$(type zapret2_version_short >/dev/null 2>&1 && zapret2_version_short || echo unknown)"
        printf 'blob_global\t%s\n' "$blob_global"
        if type blob_override_supported_profiles >/dev/null 2>&1 && [ -f "$blob_cfg" ]; then
            while read -r p; do
                [ -n "$p" ] || continue
                v="$blob_global"
                b_val="$(blob_override_get "$p" "$blob_cfg")"
                [ -n "$b_val" ] && v="$b_val"
                printf 'blob_%s\t%s\n' "$p" "$v"
            done < <(blob_override_supported_profiles)
        fi
        # mode_<profile>: clone/classic; без строки в mode_override.tsv — classic.
        if type mode_override_get >/dev/null 2>&1 \
            && type mode_override_supported_profiles >/dev/null 2>&1; then
            while read -r p; do
                [ -n "$p" ] || continue
                m="$(mode_override_get "$p" 2>/dev/null)"
                [ "$m" = "clone" ] || m="classic"
                printf 'mode_%s\t%s\n' "$p" "$m"
            done < <(mode_override_supported_profiles)
        fi
        # size_<profile>: лимит клона; без строки — только общий потолок 1200 Б.
        if type clone_size_get >/dev/null 2>&1 \
            && type clone_size_supported_profiles >/dev/null 2>&1; then
            while read -r p; do
                [ -n "$p" ] || continue
                s="$(clone_size_get "$p" 2>/dev/null)"
                [ -n "$s" ] && printf 'size_%s\t%s\n' "$p" "$s"
            done < <(clone_size_supported_profiles)
        fi
    } > "${dir}/meta.tsv" 2>/dev/null
    return 0
}

supersweep_results_archive() {
    local dir="$Z2R_SUPERSWEEP_DIR" arc tgz sent="no" uuid fname
    [ -d "$dir" ] || return 1
    mkdir -p "$Z2R_SUPERSWEEP_ARCHIVE_DIR" 2>/dev/null || return 1
    _supersweep_meta_write
    # UUID в имени позволяет серверу связать архив с телеметрией без распаковки.
    uuid="$(_supersweep_stats_uuid)"
    fname="supersweep-$(date +%Y%m%d-%H%M%S)"
    [ -n "$uuid" ] && fname="${fname}-${uuid}"
    tgz="${Z2R_SUPERSWEEP_ARCHIVE_DIR}/${fname}.tar"
    _supersweep_tar_create "$tgz" "$dir" || return 1
    # Оставить ARCHIVE_KEEP новых архивов, включая старый формат .tgz.
    ls -1t "${Z2R_SUPERSWEEP_ARCHIVE_DIR}"/supersweep-* 2>/dev/null \
        | tail -n +$((Z2R_SUPERSWEEP_ARCHIVE_KEEP + 1)) \
        | while IFS= read -r arc; do rm -f "$arc"; done
    if [ -n "$Z2R_SUPERSWEEP_STATS_URL" ]; then
        if _supersweep_stats_enabled; then
            if curl -4 -s --connect-timeout 4 --max-time 20 \
                -A "${Z2R_CURL_UA:-Mozilla/5.0}" -F "archive=@${tgz}" \
                "$Z2R_SUPERSWEEP_STATS_URL" >/dev/null 2>&1; then
                sent="yes"
            fi
        else
            sent="off"
        fi
    fi
    printf '%s\t%s\n' "$tgz" "$sent"
    return 0
}

# Требуем точку и букву: normalize_domain пропускает также "1" и "bad".
_supersweep_domain_valid() {
    case "$1" in
        *.*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        *[a-z]*) return 0 ;;
        *) return 1 ;;
    esac
}

# Нормализация и дедупликация; мусор из CLI/WebUI отбрасывается с предупреждением.
supersweep_sanitize_domains() {
    local dom clean url old kept out="" dropped=0
    local -a inputs previous
    read -r -a inputs <<< "${1//$'\n'/ }"
    for dom in "${inputs[@]}"; do
        url="$(z2r_normalize_test_url "$dom" 2>/dev/null)" || url=""
        clean="$(z2r_test_url_domain "$url" 2>/dev/null)" || clean=""
        if [ -n "$clean" ] && _supersweep_domain_valid "$clean"; then
            case "$dom" in *://*|*/*|*\?*|*\#*) dom="$url" ;; *) dom="$clean" ;; esac
            # Одна цель на домен, как в coverage.tsv: последний ввод заменяет прежний URL.
            kept=""
            read -r -a previous <<< "$out"
            for old in "${previous[@]}"; do
                [ "$(z2r_test_url_domain "$old")" = "$clean" ] || kept="${kept}${kept:+ }${old}"
            done
            out="${kept}${kept:+ }${dom}"
        else
            [ "$dropped" = 0 ] && echo -e "${yellow}Отброшены некорректные домены:${plain}" >&2
            echo -e "  ${dom}" >&2
            dropped=$((dropped + 1))
        fi
    done
    printf '%s\n' "$out"
}

# Пин SNI-пула ИЗОЛИРОВАННОГО прогона: свой файл в probe/, глобальный
# sni_pool.pin рабочего nfqws2 не трогаем — обычный трафик крутит пул как
# раньше. Пробный nfqws2 читает этот пин своей копией sni-pool.lua
# (supersweep_probe_config переписывает пути). PIN_AGE=900 с — поэтому
# drain-цикл прогона обновляет его наравне с глобальным пином обычного.
_supersweep_sni_pin_probe() {
    local dir="${Z2R_SUPERSWEEP_DIR:-/tmp/z2r-supersweep}/probe"
    [ -d "$dir" ] || return 0
    printf '%s\n' "$(date +%s)" > "$dir/sni_pool.pin" 2>/dev/null || true
}

# Общая оценка меню/прогона: сумма фаз (проба ≈6 с + пауза) и межфазовых пауз.
# РКН — по доменам; settle входит в паузу. GREEN_PAUSE не учитываем (худший случай).
# QUIC-фаза: $9 = max профиля 5 (0 = фаза выключена), $10 = повторы круга,
# $11 = пауза QUIC; круг из 5 позиций ≈ 5*6 с на повтор (худший случай).
_supersweep_estimate_total() {
    # $1..4: max профилей 1/2/4/3; $5: домены; $6..8: паузы yt/gv, ds, rkn. Выход: секунды.
    local m1="$1" m2="$2" m4="$3" m3="$4" nd="$5" p="$6" pd="$7" pr="$8"
    local m5="${9:-0}" qr="${10:-0}" qp="${11:-0}"
    local phase_pause="${Z2R_SUPERSWEEP_PHASE_PAUSE:-30}"
    case "$phase_pause" in ''|*[!0-9]*) phase_pause=30 ;; esac
    local quic_est=0 pauses=3
    if [ "$m5" -ge 1 ] 2>/dev/null && [ "$qr" -ge 1 ] 2>/dev/null; then
        quic_est=$(( m5 * (30 * qr + qp) ))
        pauses=4
    fi
    echo $(( m1 * (6 + p) + m2 * (6 + p) + m4 * (6 + pd) + nd * m3 * (6 + pr) + quic_est + pauses * phase_pause ))
}

# supersweep_run <tls_pref> <pause> <ds_pause> <rkn_pause> <rkn_par> <domain...>
# Без диалогов; rc=0 завершён, rc=1 отменён/откат.
_supersweep_cleanup() {
    # Пин SNI-пула прогонa снимаем первым и безусловно: дальше возможен ранний
    # return (не убранные правила firewall), ротация не должна зависнуть.
    type sni_pool_unpin >/dev/null 2>&1 && sni_pool_unpin
    rm -f "${Z2R_SUPERSWEEP_DIR:-/tmp/z2r-supersweep}/probe/sni_pool.pin" 2>/dev/null || true
    if [ -n "${Z2R_SUPERSWEEP_WORKER_PID:-}" ]; then
        touch "$Z2R_SUPERSWEEP_DIR/cancel"
        kill "$Z2R_SUPERSWEEP_WORKER_PID" 2>/dev/null || true
        wait "$Z2R_SUPERSWEEP_WORKER_PID" 2>/dev/null || true
    fi
    if type supersweep_probe_stop >/dev/null 2>&1; then
        supersweep_probe_stop || {
            echo 'Не удалось убрать тестовые правила firewall; lock сохранён, требуется ручная проверка.' >&2
            return 1
        }
    fi
    if [[ "${Z2R_MEDIA_DIR:-}" =~ ^/tmp/zator-media\.[a-zA-Z0-9]{6}$ ]]; then
        rm -rf "$Z2R_MEDIA_DIR"
    fi
    Z2R_MEDIA_DIR=""
    supersweep_report_save || echo 'Не удалось сохранить последний отчёт суперавтопрогона.' >&2
    rm -f "${Z2R_SUPERSWEEP_DIR}.lock/pid"
    rmdir "${Z2R_SUPERSWEEP_DIR}.lock" 2>/dev/null || true
}

supersweep_run() (
    # Один прогон на runtime-каталог; cleanup не зависит от исхода/сигнала.
    if [ "${Z2R_SUPERSWEEP_LOCK_HELD:-0}" != 1 ]; then
        (umask 077; mkdir "${Z2R_SUPERSWEEP_DIR}.lock") 2>/dev/null || {
            echo 'Суперавтопрогон уже выполняется (или остался lock после аварии).' >&2
            return 1
        }
    fi
    trap '_supersweep_cleanup' EXIT
    trap 'exit 129' HUP
    trap 'exit 143' TERM
    _supersweep_run "$@"
)

_supersweep_run() {
    Z2R_MEDIA_DIR=""; Z2R_MEDIA_READY=0
    local tls_pref="$1" pause_sec="$2" ds_pause="$3" rkn_pause="$4" rkn_par="$5"
    printf '%s\n' "${BASHPID:-$$}" > "$Z2R_SUPERSWEEP_DIR.lock/pid" || return 1
    # Пин SNI-пула на время суперавтопрогона: round-robin раздал бы разным
    # стратегиям разные SNI; снимает _supersweep_cleanup (EXIT-ловушка).
    if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
        _supersweep_sni_pin_probe
    else
        type sni_pool_pin >/dev/null 2>&1 && sni_pool_pin
    fi
    shift 5
    local domains="$*"
    local dir="$Z2R_SUPERSWEEP_DIR"
    local cfg max1 max2 max4 max3 max5
    local started="$(date +%s)"
    local last_alive="" last_st=""

    case "$pause_sec" in ''|*[!0-9]*) pause_sec="${Z2R_SWEEP_PAUSE:-5}" ;; esac
    # дискорд требовательнее: своя увеличенная пауза фазы
    case "$ds_pause" in ''|*[!0-9]*) ds_pause=$(( pause_sec * 3 )) ;; esac
    [ "$ds_pause" -lt "$pause_sec" ] 2>/dev/null && ds_pause="$pause_sec"
    case "$rkn_pause" in ''|*[!0-9]*) rkn_pause=60 ;; esac
    case "$rkn_par" in ''|*[!0-9]*) rkn_par="$Z2R_SUPERSWEEP_RKN_PAR_DEFAULT" ;; esac
    [ "$rkn_par" -ge 1 ] 2>/dev/null || rkn_par=1
    case "$tls_pref" in 12|13|both) ;; *) tls_pref="any" ;; esac
    case "${Z2R_SUPERSWEEP_SETTLE:-2}" in ''|*[!0-9]*) Z2R_SUPERSWEEP_SETTLE=2 ;; esac

    # --- QUIC-фаза (профиль 5): диалоги ставят Z2R_SUPERSWEEP_QUIC*.
    # В фоновой изоляции фаза всегда выключена (UDP не идёт через TCP-очередь).
    local quic_requested="${Z2R_SUPERSWEEP_QUIC:-0}"
    local quic_on=0
    local quic_rounds="${Z2R_SUPERSWEEP_QUIC_ROUNDS:-2}"
    local quic_pause="${Z2R_SUPERSWEEP_QUIC_PAUSE:-5}"
    case "$quic_rounds" in ''|*[!0-9]*) quic_rounds=2 ;; esac
    [ "$quic_rounds" -ge 1 ] 2>/dev/null || quic_rounds=1
    [ "$quic_rounds" -le 5 ] 2>/dev/null || quic_rounds=5
    case "$quic_pause" in ''|*[!0-9]*) quic_pause=5 ;; esac
    [ "$quic_pause" -ge 1 ] 2>/dev/null || quic_pause=5
    if [ "$quic_requested" = 1 ] && [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" != 1 ] \
        && type z2r_quic_single_round >/dev/null 2>&1 \
        && type z2r_quic_strategy_verdict >/dev/null 2>&1 \
        && type z2r_quic_curl_detect >/dev/null 2>&1 \
        && z2r_quic_curl_detect >/dev/null 2>&1; then
        quic_on=1
    fi

    domains="$(supersweep_sanitize_domains "$domains")"
    local -a rkn_targets rkn_domains
    local target
    read -r -a rkn_targets <<< "$domains"
    for target in "${rkn_targets[@]}"; do
        rkn_domains+=("$(z2r_test_url_domain "$target")")
    done
    [ -n "$domains" ] || {
        echo -e "${red}После проверки не осталось ни одного корректного домена РКН.${plain}"
        return 1
    }

    cfg="$(get_config_file)" || cfg=""
    max1="$(config_profile_max_strategy 1 "$cfg")"
    max2="$(config_profile_max_strategy 2 "$cfg")"
    max4="$(config_profile_max_strategy 4 "$cfg")"
    max3="$(config_profile_max_strategy 3 "$cfg")"
    for m in "$max1" "$max2" "$max4" "$max3"; do
        printf '%s' "$m" | grep -Eq '^[1-9][0-9]*$' || {
            echo -e "${red}Не удалось определить число стратегий профилей в config.${plain}"
            return 1
        }
    done
    # Профиль 5 нужен только QUIC-фазе: отсутствие — мягкий пропуск, не ошибка.
    max5=0
    if [ "$quic_on" = 1 ]; then
        max5="$(config_profile_max_strategy 5 "$cfg")"
        printf '%s' "$max5" | grep -Eq '^[1-9][0-9]*$' || max5=0
        if [ "$max5" = 0 ]; then
            echo -e "${yellow}QUIC-фаза пропущена: в config нет стратегий профиля 5.${plain}"
            quic_on=0
        fi
    fi
    [ -n "$domains" ] || {
        echo -e "${red}Список доменов РКН пуст.${plain}"
        return 1
    }

    rm -rf "$dir"
    (umask 077; mkdir -p "$dir") || { echo -e "${red}Не удалось создать $dir${plain}"; return 1; }
    if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
        mkdir -p "${dir}/probe" || return 1
    fi
    _supersweep_status_write starting "$started" "$tls_pref" "$pause_sec" "$rkn_par" "" "$domains"

    local gv_domain gv_url
    gv_domain="$(get_yt_cluster_domain 2>/dev/null || echo 'rr2---sn-4g5ednly.googlevideo.com')"
    gv_url="https://${gv_domain}/"

    # Статический реестр воркеров для WebUI.
    {
        printf 'yt\tyt\tprofile\t1\thttps://www.youtube.com/\t%s\n' "$max1"
        printf 'gv\tgv\tprofile\t2\t%s\t%s\n' "$gv_url" "$max2"
        if [ "$quic_on" = 1 ]; then
            printf 'quic\tQUIC\tprofile\t5\tudp443\t%s\n' "$max5"
        fi
        printf 'ds\tds\tprofile\t4\thttps://discord.com/\t%s\n' "$max4"
        printf 'rkn\tRKN\trkn\t3\t%s\t%s\n' "$(IFS=,; echo "${rkn_domains[*]}")" "$max3"
    } > "${dir}/workers.tsv"

    # Прежние локи для отката и архива.
    {
        printf 'profile|1|tls|%s\n' "$(orch_locked_state_get 1 tls)"
        printf 'profile|1|http|%s\n' "$(orch_locked_state_get 1 http)"
        printf 'profile|2|tls|%s\n' "$(orch_locked_state_get 2 tls)"
        if [ "$quic_on" = 1 ]; then
            printf 'profile|5|udp|%s\n' "$(orch_locked_state_get 5 udp)"
        fi
        printf 'profile|4|tls|%s\n' "$(orch_locked_state_get 4 tls)"
        printf 'profile|3|tls|%s\n' "$(orch_locked_state_get 3 tls)"
        local d
        for d in "${rkn_domains[@]}"; do
            printf 'domain|%s|tls|%s\n' "$d" "$(orch_locked_state_get "$d" tls)"
        done
    } > "${dir}/prev.tsv"

    local total_rkn="$(_supersweep_count_list "$domains")"
    local est_total est_m5=0
    [ "$quic_on" = 1 ] && est_m5="$max5"
    est_total="$(_supersweep_estimate_total "$max1" "$max2" "$max4" "$max3" "$total_rkn" "$pause_sec" "$ds_pause" "$rkn_pause" "$est_m5" "$quic_rounds" "$quic_pause")"

    local phases_txt="YouTube, затем Googlevideo, затем Discord"
    [ "$quic_on" = 1 ] && phases_txt="YouTube, затем Googlevideo, затем QUIC (профиль 5, реальные h3-пробы видео), затем Discord"
    echo -e "${cyan}Суперавтопрогон по фазам: ${phases_txt}, затем РКН по ${total_rkn} доменам (по одному, полный проход стратегий на каждый).${plain}"
    local strat_line="Стратегий: профиль 1 — ${max1}, профиль 2 — ${max2}, профиль 4 — ${max4}, РКН — ${max3}"
    [ "$quic_on" = 1 ] && strat_line="${strat_line}, профиль 5 (QUIC) — ${max5} (повторов круга ${quic_rounds})"
    echo -e "${strat_line}. Пауза между проверками: ${pause_sec} сек (Discord ${ds_pause}, РКН ${rkn_pause} сек); время самой проверки добавляется сверху."
    if [ "$quic_requested" = 1 ] && [ "$quic_on" != 1 ]; then
        echo -e "${yellow}QUIC-фаза пропущена: нужен рабочий h3-curl и обычный режим прогона.${plain}"
    fi
    echo -e "РКН: домены по одному, полный проход стратегий на каждый."
    echo -e "Ориентировочно до $(( (est_total + 59) / 60 )) мин. Прогресс: ${dir}. Ctrl+C - прервать (прежние стратегии будут возвращены)."
    echo ""

    local alive_init="yt,gv,ds,rkn"
    [ "$quic_on" = 1 ] && alive_init="yt,gv,quic,ds,rkn"
    _supersweep_status_write running "$started" "$tls_pref" "$pause_sec" "$rkn_par" "$alive_init" "$domains"

    local had_e=0
    case "$-" in *e*) had_e=1 ;; esac
    set +e
    # Ждём обе TLS-пробы; небольшой разрыв снижает риск rate-эвристики ТСПУ.
    local wait_both_prev="${Z2R_TLS_WAIT_BOTH:-}"
    Z2R_TLS_WAIT_BOTH=1
    export Z2R_TLS_WAIT_BOTH
    local probe_gap_prev="${Z2R_TLS_PROBE_GAP:-}"
    Z2R_TLS_PROBE_GAP="${Z2R_SUPERSWEEP_PROBE_GAP:-1}"
    export Z2R_TLS_PROBE_GAP
    # Повторы круга QUIC-проб: вердикт-функция читает переменную сама.
    local quic_rounds_prev="${Z2R_QUIC_ROUNDS:-}"
    Z2R_QUIC_ROUNDS="$quic_rounds"
    export Z2R_QUIC_ROUNDS

    local svc_was_running=0
    if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" != 1 ]; then
        zapret2_running && svc_was_running=1
    fi

    local interrupted=0
    trap 'interrupted=1' INT

    # Один воркер за раз, паузы между фазами против rate-эвристик ТСПУ.
    local phase cancelled=0 pid poll last_alive="" last_st=""
    local phases="yt gv ds rkn"
    [ "$quic_on" = 1 ] && phases="yt gv quic ds rkn"
    local phase_no=0 phase_total=4
    [ "$quic_on" = 1 ] && phase_total=5
    z2r_poll_sleep_init
    poll="$(_supersweep_poll_interval)"
    for phase in $phases; do
        phase_no=$((phase_no + 1))
        [ "$cancelled" = 1 ] && break
        [ "$interrupted" = 1 ] && cancelled=1 && break
        if [ "$phase" = gv ] && [ "$Z2R_SUPERSWEEP_MEDIA" != 0 ]; then
            _supersweep_prepare_media "$cfg" || { cancelled=1; break; }
            if [ "$interrupted" = 1 ] || _supersweep_cancelled; then cancelled=1; break; fi
        fi
        if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
            local probe_profile
            case "$phase" in yt) probe_profile=1 ;; gv) probe_profile=2 ;; ds) probe_profile=4 ;; rkn) probe_profile=3 ;; esac
            if ! supersweep_probe_start "$probe_profile" "$cfg"; then
                echo 'Не удалось запустить изолированную проверку; рабочий zapret2 не менялся.' >&2
                cancelled=1
                break
            fi
        fi
        case "$phase" in
            yt) echo -e "$(date '+%H:%M:%S') ${cyan}=== Фаза ${phase_no}/${phase_total}: YouTube (профиль 1) ===${plain}" ;;
            gv) echo -e "$(date '+%H:%M:%S') ${cyan}=== Фаза ${phase_no}/${phase_total}: Googlevideo (профиль 2) ===${plain}" ;;
            quic) echo -e "$(date '+%H:%M:%S') ${cyan}=== Фаза ${phase_no}/${phase_total}: QUIC (профиль 5, UDP 443, повторов круга ${quic_rounds}) ===${plain}" ;;
            ds) echo -e "$(date '+%H:%M:%S') ${cyan}=== Фаза ${phase_no}/${phase_total}: Discord (профиль 4) ===${plain}" ;;
            rkn) echo -e "$(date '+%H:%M:%S') ${cyan}=== Фаза ${phase_no}/${phase_total}: РКН (профиль 3, домены по одному) ===${plain}" ;;
        esac
        case "$phase" in
            yt) _supersweep_worker_profile yt yt 1 "tls http" "https://www.youtube.com/" "$max1" "$tls_pref" "$pause_sec" & ;;
            gv) _supersweep_worker_profile gv gv 2 "tls" "$gv_url" "$max2" "$tls_pref" "$pause_sec" & ;;
            quic) _supersweep_worker_quic quic "$max5" "$quic_pause" & ;;
            ds) _supersweep_worker_profile ds ds 4 "tls" "https://discord.com/" "$max4" "$tls_pref" "$ds_pause" & ;;
            rkn) _supersweep_worker_rkn rkn "$max3" "$rkn_par" "$tls_pref" "$rkn_pause" "${rkn_targets[@]}" & ;;
        esac
        pid=$!
        Z2R_SUPERSWEEP_WORKER_PID="$pid"
        while kill -0 "$pid" 2>/dev/null; do
            if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ] \
                && ! kill -0 "$Z2R_SUPERSWEEP_NFQ_PID" 2>/dev/null; then
                echo 'Тестовый nfqws2 завершился; прогон остановлен.' >&2
                : > "${dir}/cancel"
                cancelled=1
            fi
            if [ "$interrupted" = 1 ]; then
                if [ ! -e "${dir}/cancel" ]; then
                    : > "${dir}/cancel"
                    kill -INT "$pid" 2>/dev/null || true
                fi
                cancelled=1
            fi
            _supersweep_cancelled && cancelled=1
            local f
            for f in "${dir}"/cmd.*; do
                [ -e "$f" ] || continue
                # cmd.<worker>.tmp.* ещё публикуется: его читать нельзя.
                case "${f##*/}" in cmd.yt|cmd.gv|cmd.quic|cmd.ds|cmd.rkn) ;; *) continue ;; esac
                if ! _supersweep_apply_cmd "$f"; then
                    echo 'Не удалось записать пробный лок; прогон остановлен.' >&2
                    : > "${dir}/cancel"
                    cancelled=1
                fi
            done
            local alive_names=""
            kill -0 "$pid" 2>/dev/null && alive_names="$phase"
            # status — при смене данных или раз в 5 с. Время берётся builtin,
            # но атомарный mv остаётся отдельным процессом: не делать на каждом poll.
            if [ "$alive_names" != "${last_alive:-}" ] || [ -z "${last_st:-}" ] \
               || [ $((SECONDS - last_st)) -ge 5 ]; then
                _supersweep_status_write running "$started" "$tls_pref" "$pause_sec" "$rkn_par" "$alive_names" "$domains"
                last_alive="$alive_names"
                last_st=$SECONDS
                # заодно обновляем пин SNI-пула прогонa (rkn-фаза идёт часами,
                # одиночный пин истёк бы по TTL); изолированный прогон
                # обновляет только свой пробный пин — глобальный не трогаем
                if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
                    _supersweep_sni_pin_probe
                else
                    type sni_pool_pin >/dev/null 2>&1 && sni_pool_pin
                fi
            fi
            sleep "$poll"
        done
        wait "$pid" 2>/dev/null || true
        Z2R_SUPERSWEEP_WORKER_PID=""
        _supersweep_cancelled && cancelled=1
        if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
            supersweep_probe_stop || { cancelled=1; break; }
        fi
        # Фазы последовательны: завершённое применяем после wait, а не
        # проверяем четыре done-файла на каждом проходе ожидания ACK.
        [ "$cancelled" != 1 ] && _supersweep_settle_pass "$cfg"
        # пауза между фазами (не после последней и не при отмене)
        if [ "$cancelled" != 1 ] && [ "$phase" != rkn ]; then
            _supersweep_phase_pause
            _supersweep_cancelled && cancelled=1
            [ "$interrupted" = 1 ] && cancelled=1
        fi
    done
    # До конца отката/сводки/архива глушим повторный INT, чтобы не оставить полулоки.
    # supersweep_menu вернёт обычный INT после финальной паузы.
    trap ':' INT

    Z2R_TLS_WAIT_BOTH="$wait_both_prev"
    export Z2R_TLS_WAIT_BOTH
    Z2R_TLS_PROBE_GAP="$probe_gap_prev"
    export Z2R_TLS_PROBE_GAP
    Z2R_QUIC_ROUNDS="$quic_rounds_prev"
    export Z2R_QUIC_ROUNDS

    if [ "$svc_was_running" = 1 ] && ! zapret2_running; then
        echo -e "${red}zapret2 был остановлен: процесс nfqws2 убит (похоже, Ctrl+C). Перезапускаю...${plain}"
        z2r_service_action restart >/dev/null 2>&1 || true
        if zapret2_running; then
            echo -e "${green}zapret2 снова работает.${plain}"
        else
            echo -e "${red}Не удалось перезапустить zapret2. Запустите вручную: пункт 22 главного меню.${plain}"
        fi
    fi

    local best_yt best_gv best_ds best_quic winner applied_any=0
    best_yt="$(_supersweep_profile_best yt)"
    best_gv="$(_supersweep_profile_best gv)"
    best_ds="$(_supersweep_profile_best ds)"
    best_quic=""
    [ "$quic_on" = 1 ] && best_quic="$(_supersweep_profile_best quic)"
    winner="$(_supersweep_kv_read "${dir}/best.rkn" winner)"
    # Без best.rkn восстановить отчёт из coverage.tsv (воркер мог погибнуть при записи).
    local warn_winner="" rkn_fallback_line=""
    if [ -z "$winner" ] && [ -s "${dir}/coverage.tsv" ] \
        && [ -z "$(_supersweep_kv_read "${dir}/best.rkn" reference)" ]; then
        rkn_fallback_line="$(_supersweep_rkn_winners "$(_supersweep_count_list "$domains")" "${dir}/coverage.tsv")"
        winner="$(printf '%s' "$rkn_fallback_line" | cut -f1)"
    fi

    local settle_spec settle_wname settle_pkey settle_marker
    if [ "$cancelled" = 1 ]; then
        echo ""
        echo -e "${yellow}Прервано пользователем: возвращаю прежние стратегии...${plain}"
        # Уже применённые профили при отмене сохраняются. QUIC без файлов —
        # no-op: prev.tsv хранит профиль 5 только когда фаза реально бежала.
        for settle_spec in "yt:1" "gv:2" "quic:5" "ds:4"; do
            settle_wname="${settle_spec%%:*}"; settle_pkey="${settle_spec#*:}"
            settle_marker=""; [ -f "${dir}/applied.done.${settle_wname}" ] && settle_marker="$(cat "${dir}/applied.done.${settle_wname}")"
            case "$settle_marker" in
                ''|none|error)
                    _supersweep_restore_prev profile "$settle_pkey"
                    ;;
                *)
                    echo -e "Профиль ${settle_pkey}: ${green}оставлена применённая стратегия ${settle_marker}${plain}."
                    ;;
            esac
        done
        # РКН: доменные пробы откатить; применённый профиль сохранить, иначе вернуть прежний.
        _supersweep_restore_prev domain
        if awk -F'\t' '$1 == "profile" && $2 == 3 { f = 1; exit } END { exit !f }' "${dir}/applied.tsv" 2>/dev/null; then
            echo -e "Профиль 3 (РКН): ${green}оставлена применённая стратегия${plain}."
        else
            _supersweep_restore_prev profile 3
        fi
        _supersweep_status_write cancelled "$started" "$tls_pref" "$pause_sec" "$rkn_par" "" "$domains"
    else
        # Откатить доменные пробы без применённого победителя и профили без маркера.
        local d_tab
        d_tab="$(printf '\t')"
        for d in "${rkn_domains[@]}"; do
            grep -q "^domain${d_tab}${d}${d_tab}" "${dir}/applied.tsv" 2>/dev/null \
                || _supersweep_restore_prev domain "$d"
        done
        for settle_spec in "yt:1" "gv:2" "quic:5" "ds:4"; do
            settle_wname="${settle_spec%%:*}"; settle_pkey="${settle_spec#*:}"
            [ -e "${dir}/applied.done.${settle_wname}" ] || _supersweep_restore_prev profile "$settle_pkey"
        done
        _supersweep_status_write applying "$started" "$tls_pref" "$pause_sec" "$rkn_par" "" "$domains"
    fi

    # Архив/отправка ДО интерактивной сводки: она может ждать бесконечно.
    # Включаем красные и частичные прогоны, кроме пустой отмены.
    # Поздние жёлтые opt-in не попадут в applied.tsv архива; пробы уже есть в coverage.tsv.
    local arc_line arc_path arc_sent
    if [ "$cancelled" = 1 ] && [ ! -s "${dir}/applied.tsv" ] && [ ! -s "${dir}/coverage.tsv" ]; then
        echo -e " ${yellow}Прогон прерван до первого результата: архив не создавался, на сервер статистики ничего не отправлено.${plain}"
    else
        arc_line="$(supersweep_results_archive)" || arc_line=""
        if [ -n "$arc_line" ]; then
            arc_path="$(printf '%s' "$arc_line" | cut -f1)"
            arc_sent="$(printf '%s' "$arc_line" | cut -f2)"
            echo -e " Архив результатов: ${arc_path}"
            if [ -n "$Z2R_SUPERSWEEP_STATS_URL" ]; then
                case "$arc_sent" in
                    yes)
                        echo -e " ${green}Архив отправлен на сервер статистики.${plain}"
                        ;;
                    off)
                        echo -e " ${yellow}Отправка отключена: анонимная статистика выключена в настройках телеметрии.${plain}"
                        ;;
                    *)
                        echo -e " ${yellow}Не удалось отправить архив на сервер статистики (сеть/endpoint).${plain}"
                        ;;
                esac
            else
                echo -e " ${yellow}Отправка на сервер статистики не настроена (Z2R_SUPERSWEEP_STATS_URL).${plain}"
            fi
        else
            echo -e " ${yellow}Не удалось упаковать архив результатов.${plain}"
        fi
    fi

    # --- Сводка и резервное применение ---
    echo ""
    echo "================================================"
    if [ "$cancelled" = 1 ]; then
        echo -e " Итог (прерван): найденное к моменту прерывания; изменения ${yellow}откатлены${plain}"
    else
        echo -e " Итог суперавтопрогона (цель TLS: ${tls_pref})"
    fi
    echo "================================================"
    {
        printf 'profile\t1\t%s\n' "$best_yt"
        printf 'profile\t2\t%s\n' "$best_gv"
        printf 'profile\t4\t%s\n' "$best_ds"
        printf 'profile\t3\t%s\n' "$winner"
        if [ "$quic_on" = 1 ]; then
            printf 'profile\t5\t%s\n' "$best_quic"
        fi
    } > "${dir}/summary.tsv"

    local wname pkey plabel protos greens fulls warns best best_short old_udp_ports marker
    local -a summary_specs=("yt:1:YouTube:tls http" "gv:2:Googlevideo:tls" "ds:4:Discord:tls")
    [ "$quic_on" = 1 ] && summary_specs+=("quic:5:QUIC:udp")
    for spec in "${summary_specs[@]}"; do
        wname="${spec%%:*}"; rest="${spec#*:}"
        pkey="${rest%%:*}"; rest="${rest#*:}"
        plabel="${rest%%:*}"; protos="${rest#*:}"
        best="$(_supersweep_profile_best "$wname")"
        greens="$(_supersweep_kv_read "${dir}/best.${wname}" greens)"
        fulls="$(_supersweep_kv_read "${dir}/best.${wname}" fulls)"
        warns="$(_supersweep_kv_read "${dir}/best.${wname}" warns)"
        best_short="$(_supersweep_kv_read "${dir}/best.${wname}" best_short)"
        echo -e " Профиль ${pkey} (${plabel}): зелёных ${green}$(_supersweep_count_list "$greens")${plain}, жёлтых ${yellow}$(_supersweep_count_list "$warns")${plain}"
        [ -n "$fulls" ] && echo -e "   Полные (TLS 1.2 и 1.3): ${green}${fulls}${plain}"
        [ -n "$greens" ] && echo -e "   Рабочие (зелёные): ${green}${greens}${plain}"
        [ -n "$warns" ] && echo -e "   Жёлтые: ${yellow}${warns}${plain}"
        if [ -n "$best" ] && [ "$cancelled" != 1 ]; then
            marker=""; [ -f "${dir}/applied.done.${wname}" ] && marker="$(cat "${dir}/applied.done.${wname}")"
            case "$marker" in
                "$best")
                    echo -e "   ${Fgreen}Применена стратегия ${best}${plain} (${best_short}) — сразу по завершении воркера"
                    ;;
                error)
                    echo -e "   ${red}Не удалось применить стратегию ${best} для профиля ${pkey}.${plain}"
                    ;;
                *)
                    # Воркер умер до применения — применить здесь.
                    old_udp_ports="$(config_get_var "$cfg" NFQWS2_PORTS_UDP)"
                    if profile_state_set_and_apply "$pkey" "$protos" "$best" "$cfg"; then
                        printf 'profile\t%s\t%s\n' "$pkey" "$best" >> "${dir}/applied.tsv"
                        echo -e "   ${Fgreen}Применена стратегия ${best}${plain} (${best_short})"
                        applied_any=1
                        profile_strategy_restart_if_needed "$pkey" "$cfg" "$old_udp_ports"
                    else
                        echo -e "   ${red}Не удалось сохранить стратегию ${best} для профиля ${pkey}.${plain}"
                    fi
                    ;;
            esac
        elif [ -n "$best" ]; then
            marker=""; [ -f "${dir}/applied.done.${wname}" ] && marker="$(cat "${dir}/applied.done.${wname}")"
            if [ "$marker" = "$best" ]; then
                echo -e "   ${Fgreen}Оставлена применённая стратегия ${best}${plain} (воркер успел завершиться до прерывания)."
            else
                echo -e "   Кандидат был ${best} — не применён (прогон прерван)."
            fi
        elif [ -n "$warns" ]; then
            echo -e "   ${yellow}Жёлтые стратегии не применяются автоматически.${plain}"
        else
            echo -e "   ${red}Рабочих стратегий не найдено.${plain}"
            # Завершённый YouTube весь красный → совет перезагрузить роутер.
            if [ "$wname" = yt ] && [ "$cancelled" != 1 ] \
                && [ "$(_supersweep_kv_read "${dir}/best.yt" n_ok)" = "0" ] \
                && [ "$(_supersweep_kv_read "${dir}/best.yt" n_warn)" = "0" ] \
                && [ -n "$(_supersweep_kv_read "${dir}/best.yt" n_fail)" ]; then
                z2r_youtube_reboot_advice
            fi
        fi
    done

    # РКН: доменные победители, дефолт профиля и опциональные жёлтые.
    local cover totald warn_cover ref_dom yt_greens corr rkn_ans
    totald="$total_rkn"
    ref_dom="${rkn_domains[0]}"
    cover="$(_supersweep_kv_read "${dir}/best.rkn" winner_cover)"
    warn_winner="$(_supersweep_kv_read "${dir}/best.rkn" warn_winner)"
    warn_cover="$(_supersweep_kv_read "${dir}/best.rkn" warn_winner_cover)"
    if [ -n "$rkn_fallback_line" ]; then
        [ -n "$cover" ] || cover="$(printf '%s' "$rkn_fallback_line" | cut -f2)"
        [ -n "$warn_winner" ] || warn_winner="$(printf '%s' "$rkn_fallback_line" | cut -f4)"
        [ -n "$warn_cover" ] || warn_cover="$(printf '%s' "$rkn_fallback_line" | cut -f5)"
    fi
    echo -e " РКН (профиль 3, доменов в прогоне: ${totald}):"
    echo -e "   Домены гоняются по одному, полный проход стратегий на каждый."
    local applied_dom applied_cnt=0
    applied_dom="$(awk -F'\t' '$1 == "domain" { print "     " $2 ": стратегия " $3 }' "${dir}/applied.tsv" 2>/dev/null || true)"
    if [ -n "$applied_dom" ]; then
        applied_cnt="$(printf '%s\n' "$applied_dom" | grep -c . || true)"
        echo -e "   ${Fgreen}Персональные стратегии применены (${applied_cnt} домен(ов)):${plain}"
        printf '%s\n' "$applied_dom"
    elif [ "$cancelled" != 1 ]; then
        echo -e "   ${red}Зелёных пер-доменных результатов нет.${plain}"
    else
        echo -e "   Прогон прерван — пер-доменные результаты не применялись."
    fi
    local warn_dom
    warn_dom="$(_supersweep_rkn_domain_winners "${dir}/coverage.tsv" | awk -F'\t' '$3 == 1 { print $1 }' || true)"
    if [ -n "$warn_dom" ]; then
        echo -e "   Жёлтые (только одна версия TLS, не применялись): ${yellow}$(printf '%s ' $warn_dom)${plain}"
        echo -e "   ${yellow}Сплошные жёлтые/красные результаты похожи на деградацию канала (возможно, сработала защита от частых переключений). Повторите прогон позже или с большей паузой.${plain}"
        # Жёлтые — только явное согласие в терминале; WebUI получает лишь подсказку.
        if [ "$cancelled" != 1 ] && [ -t 0 ]; then
            read -re -p "   Применить жёлтые пер-доменные стратегии (одна версия TLS)? 1 - да, Enter - нет: " rkn_ans || rkn_ans=""
            if [ "$rkn_ans" = "1" ]; then
                _supersweep_rkn_domain_winners "${dir}/coverage.tsv" \
                    | awk -F'\t' '$3 == 1 { print $1 "\t" $2 }' \
                    | while IFS="$(printf '\t')" read -r dwin dstr; do
                        [ -n "$dwin" ] || continue
                        if orch_locked_set "$dwin" tls "$dstr"; then
                            printf 'domain\t%s\t%s\n' "$dwin" "$dstr" >> "${dir}/applied.tsv"
                            echo -e "   ${Fgreen}Домен ${dwin}: применена жёлтая стратегия ${dstr}${plain}"
                        fi
                    done
                applied_any=1
                telemetry_notify
            fi
        fi
    fi
    if [ -z "$applied_dom" ] && [ -z "$warn_dom" ]; then
        echo -e "   ${red}Ни одна стратегия не открыла ни один домен.${plain}"
    fi
    local rkn_prof no_win="" d_tab2
    d_tab2="$(printf '\t')"
    if [ "$cancelled" = 1 ]; then
        echo -e "   Профильная стратегия РКН (весь список) не применялась — прогон прерван."
    elif [ -n "$winner" ]; then
        rkn_prof="$(awk -F'\t' '$1 == "profile" && $2 == 3 { print $3; exit }' "${dir}/applied.tsv" 2>/dev/null || true)"
        if [ -z "$rkn_prof" ]; then
            # Профильный победитель ещё не применён — применить здесь.
            old_udp_ports="$(config_get_var "$cfg" NFQWS2_PORTS_UDP)"
            if profile_state_set_and_apply 3 "tls" "$winner" "$cfg"; then
                printf 'profile\t%s\t%s\n' 3 "$winner" >> "${dir}/applied.tsv"
                rkn_prof="$winner"
                applied_any=1
                profile_strategy_restart_if_needed 3 "$cfg" "$old_udp_ports"
            fi
        fi
        if [ -n "$rkn_prof" ]; then
            echo -e "   ${Fgreen}Профильная стратегия РКН (дефолт всего списка): ${rkn_prof}${plain} — зелёная на ${cover} из ${totald} домен(ов)"
        else
            echo -e "   ${red}Не удалось применить профильную стратегию РКН (${winner}).${plain}"
        fi
    else
        echo -e "   Профильная стратегия РКН не менялась: зелёного покрытия нет ни у одной стратегии."
    fi
    # Без персонального победителя домен использует профильную стратегию.
    for d in "${rkn_domains[@]}"; do
        grep -q "^domain${d_tab2}${d}${d_tab2}" "${dir}/applied.tsv" 2>/dev/null \
            || no_win="${no_win}${no_win:+ }${d}"
    done
    [ -n "$no_win" ] && echo -e "   Без персональной стратегии (едут на профильной): ${no_win}"
    # Корреляция с YouTube по эталонному домену; без coverage.tsv — нули.
    yt_greens="$(_supersweep_kv_read "${dir}/best.yt" greens)"
    corr="0 0"
    if [ -s "${dir}/coverage.tsv" ]; then
        corr="$(awk -F'\t' -v ref="$ref_dom" -v g=" $yt_greens " '
            $2 == ref && ($4 == "ok" || $4 == "warn") {
                k++
                if (index(g, " " $3 " ") > 0) m++
            }
            END { print (m+0) " " (k+0) }' "${dir}/coverage.tsv" 2>/dev/null || printf '0 0')"
    fi
    echo -e "   Корреляция с YouTube: из зелёных на YouTube стратегий домен ${ref_dom} пробили ${corr%% *}; всего пробито ${corr##* } стратегией(-ями)."
    echo "================================================"

    [ "$applied_any" = 1 ] && telemetry_notify

    _supersweep_status_write "$([ "$cancelled" = 1 ] && echo cancelled || echo done)" \
        "$started" "$tls_pref" "$pause_sec" "$rkn_par" "" "$domains"
    # set -e вернуть лишь перед выходом: сбой сводки/отката не должен убивать меню.
    # Вызывающее меню обязано обработать rc=1 (отмена).
    if [ "$had_e" = 1 ]; then set -e; fi
    if [ "$cancelled" = 1 ]; then
        return 1
    fi
    return 0
}

_supersweep_count_list() {
    local n=0 item
    for item in $1; do n=$((n + 1)); done
    printf '%s' "$n"
}

# --- Диалоги: stdout только ответ, подсказки в stderr (контракт orch_ask_*) ---


supersweep_ask_domains() {
    # stdout: выбранные домены через пробел; 0 отменяет с rc=1.
    local defaults="$Z2R_SUPERSWEEP_RKN_DOMAINS"
    local d i pick dom selected="" total=0
    echo -e "${cyan}--- Домены РКН для карты покрытий ---" >&2
    echo -e "Базовый набор автора (по умолчанию все три); свои домены" >&2
    echo -e "дописываются на следующем шаге — количество не ограничено.${plain}" >&2
    echo "" >&2
    i=1
    for d in $defaults; do
        echo -e "  ${Fcyan}${i}.${plain} ${green}${d}${plain}" >&2
        i=$((i + 1))
    done
    echo "" >&2
    read -re -p "Номера через пробел (Enter - все, 0 - отмена): " pick
    [ "$pick" = "0" ] && return 1
    if [ -z "$pick" ] || [ "$pick" = "a" ] || [ "$pick" = "A" ] || [ "$pick" = "а" ] || [ "$pick" = "А" ]; then
        printf '%s\n' "$defaults"
        return 0
    fi
    i=1
    for d in $defaults; do
        case " $pick " in *" $i "*) selected="${selected}${selected:+ }${d}" ;; esac
        i=$((i + 1))
    done
    if [ -z "$selected" ]; then
        echo -e "${yellow}Не выбран ни один домен — берём весь список.${plain}" >&2
        printf '%s\n' "$defaults"
        return 0
    fi
    total="$(_supersweep_count_list "$selected")"
    echo -e "Из базового набора выбрано ${green}${total}${plain}: ${green}${selected}${plain}" >&2
    printf '%s\n' "$selected"
}

supersweep_ask_own_domains() {
    # Дополнить $1 своими доменами; неизвестные добавить в TCP_Custom для профиля 3.
    local selected="$1" raw dom clean added=0 total=0
    local -a targets
    read -re -p "Свои домены или полные ссылки через пробел (Enter - пропустить): " raw
    [ -z "$raw" ] && { printf '%s\n' "$selected"; return 0; }
    case "$raw" in *://*) ;; *) raw="$(printf '%s' "$raw" | tr ',' ' ')" ;; esac
    raw="$(supersweep_sanitize_domains "$raw")"
    local rkn_list custom_file
    rkn_list="${ZATOR_ROOT:-/opt/zator}/extra_strats/TCP_RKN_list.txt"
    custom_file="$(custom_rkn_file)"
    read -r -a targets <<< "$raw"
    for dom in "${targets[@]}"; do
        clean="$(z2r_test_url_domain "$dom")"
        if { [ -f "$rkn_list" ] && grep -Fixq "$clean" "$rkn_list" 2>/dev/null; } \
            || { [ -f "$custom_file" ] && grep -Fixq "$clean" "$custom_file" 2>/dev/null; }; then
            :
        else
            domain_list_add "$custom_file" "$clean" "TCP_Custom" "Домен" 1
            echo -e "${green}Домен ${clean} добавлен в TCP_Custom (обрабатывается профилем 3).${plain}" >&2
            added=$((added + 1))
        fi
    done
    selected="$(supersweep_sanitize_domains "$selected $raw")"
    total="$(_supersweep_count_list "$selected")"
    echo -e "Всего доменов РКН в прогоне: ${green}${total}${plain}" >&2
    echo -e "${green}${selected}${plain}" >&2
    printf '%s\n' "$selected"
}

# stdout carries only the answer; 0 cancels, EOF uses the default.
_supersweep_ask_pause() {
    local minimum="$1" default="$2" prompt="$3" label="$4" pause
    while true; do
        read -re -p "$prompt" pause || pause=""
        [ "$pause" = "0" ] && return 0
        [ -n "$pause" ] || pause="$default"
        case "$pause" in
            *[!0-9]*)
                echo -e "${yellow}Неверный ввод: нужно число секунд (минимум ${minimum}).${plain}" >&2
                ;;
            *)
                if [ "$pause" -lt "$minimum" ]; then
                    echo -e "${yellow}Пауза${label} не может быть меньше ${minimum} секунд (введено ${pause}).${plain}" >&2
                else
                    echo "$pause"
                    return 0
                fi
                ;;
        esac
    done
}

supersweep_ask_pause() {
    _supersweep_ask_pause 5 5 "Пауза YouTube/Googlevideo между стратегиями. Минимум 5 сек (Enter - 5 сек, 0 - отмена): " ""
}

supersweep_ask_ds_pause() {
    _supersweep_ask_pause 15 15 "Пауза Discord между стратегиями. Минимум 15 сек (Enter - 15 сек, 0 - отмена): " " Discord"
}

supersweep_ask_rkn_pause() {
    _supersweep_ask_pause 30 60 "Пауза РКН между попытками. Минимум 30 сек, минута - максимально щадяще (Enter - 60 сек, 0 - отмена): " " РКН"
}

# --- QUIC-фаза (профиль 5): спрашивается только при рабочем h3-curl ---

# stdout: 1 (гнать фазу) или 0 (пропустить); ввод 0 отменяет прогон (rc=1).
supersweep_ask_quic_enable() {
    echo "QUIC-фаза: реальные h3-пробы видео профиля 5 (UDP 443) после Googlevideo." >&2
    echo "Победитель применяется как у остальных фаз; без h3-curl фаза недоступна." >&2
    local ans
    while :; do
        read -re -p "Прогонять QUIC-фазу (профиль 5)? Enter - да, 2 - нет, 0 - отмена прогона: " ans || ans=""
        case "$ans" in
            ''|1) printf '1\n'; return 0 ;;
            2) printf '0\n'; return 0 ;;
            0) return 1 ;;
            *) echo "Не удалось распознать ввод. Нажмите Enter, 2 или 0." >&2 ;;
        esac
    done
}

# stdout: 1-5 (повторы круга из 5 позиций); ввод 0 отменяет прогон (rc=1).
supersweep_ask_quic_rounds() {
    local ans
    while :; do
        read -re -p "Повторов круга QUIC-проб на стратегию (1-5)? Enter - 2, 0 - отмена: " ans || ans=""
        [ "$ans" = "0" ] && return 1
        [ -n "$ans" ] || { printf '2\n'; return 0; }
        case "$ans" in
            *[!0-9]*)
                echo -e "${yellow}Неверный ввод: нужно число от 1 до 5.${plain}" >&2
                ;;
            *)
                if [ "$ans" -ge 1 ] && [ "$ans" -le 5 ]; then
                    printf '%s\n' "$ans"
                    return 0
                fi
                echo -e "${yellow}Повторов должно быть от 1 до 5 (введено ${ans}).${plain}" >&2
                ;;
        esac
    done
}

supersweep_ask_quic_pause() {
    _supersweep_ask_pause 5 5 "Пауза QUIC между стратегиями. Минимум 5 сек (Enter - 5 сек, 0 - отмена): " " QUIC"
}

supersweep_menu() {
    local cfg domains tls_pref pause ds_pause rkn_pause answer ss_run_rc=0 t_out
    local Z2R_MEDIA_VIDEO_ID="${Z2R_MEDIA_VIDEO_ID:-}"
    if [ -d "${Z2R_SUPERSWEEP_DIR}.lock" ]; then
        echo "Суперавтопрогон уже выполняется. Лог: ${Z2R_SUPERSWEEP_DIR}.log"
        answer=""
        read -re -p '1 - остановить, Enter - вернуться: ' answer || true
        [ "$answer" != 1 ] || supersweep_cancel_running
        return 0
    fi
    cfg="$(config_get_file 2>/dev/null)" || cfg=""
    menu_config_snapshot "$cfg" 2>/dev/null || true
    if [ "${MENU_AUTO_MODE:-}" = "включен" ]; then
        echo -e "${yellow}Суперавтопрогон недоступен при включённой авторотации TCP/HTTP.${plain}"
        echo -e "Выключите авторотацию (п.11 этого подменю) и повторите."
        pause_enter || true
        return 0
    fi
    if ! zapret2_running; then
        echo -e "${yellow}zapret2 не запущен — проверки бессмысленны.${plain}"
        echo -e "Запустите zapret2 (п.2 главного меню) и повторите."
        pause_enter || true
        return 0
    fi

    clear -x
    echo -e "${cyan}--- Суперавтопрогон ---${plain}"
    echo "Одним запуском: подбор стратегий по фазам — YouTube (профиль 1),"
    echo "затем Googlevideo (профиль 2), затем QUIC (профиль 5, если есть"
    echo "h3-curl; обычный режим), затем Discord (профиль 4), затем РКН"
    echo "(профиль 3) по одному домену за раз. Между фазами и доменами —"
    echo "паузы: частые параллельные переключения триггерят ТСПУ."
    echo "Лучшие стратегии применяются автоматически сразу по завершении"
    echo "воркера/домена; РКН получает персональные строки доменов и профильную"
    echo "стратегию максимума покрытия."
    echo "Базовый набор РКН автора — xhamster.com, anidub.com, amnezia.org"
    echo "(meduza.io и так стоит дефолтом у ручного подбора профиля 3); свои"
    echo "домены дописываются без ограничений. Если обе версии TLS отвечают"
    echo "зелёным, следующая проверка идёт уже через 5 секунд."
    echo ""

    if type z2r_media_ask_video >/dev/null 2>&1; then
        Z2R_MEDIA_VIDEO_ID=$(z2r_media_ask_video) || { echo 'Отмена.'; return 0; }
    fi
    domains="$(supersweep_ask_domains)" || { echo "Отмена."; return 0; }
    domains="$(supersweep_ask_own_domains "$domains")"
    local -a rkn_targets
    read -r -a rkn_targets <<< "$domains"

    tls_pref="$(orch_ask_sweep_tls_pref)"
    if [ -z "$tls_pref" ]; then
        echo "Отмена."
        return 0
    fi
    t_out="$(orch_ask_sweep_timeout)"
    if [ "$t_out" = "0" ]; then
        echo "Отмена."
        return 0
    fi
    # Применяем ЗДЕСЬ (ревью PR #92): сеттер внутри $(orch_ask_sweep_timeout)
    # умирал в command substitution; экспорт в этой оболочке доезжает и до
    # обычного прогона, и до фонового re-exec.
    [ -z "$t_out" ] || z2r_tls_timeouts_set "$t_out"
    pause="$(supersweep_ask_pause)"
    if [ -z "$pause" ]; then
        echo "Отмена."
        return 0
    fi
    ds_pause="$(supersweep_ask_ds_pause)"
    if [ -z "$ds_pause" ]; then
        echo "Отмена."
        return 0
    fi
    rkn_pause="$(supersweep_ask_rkn_pause)"
    if [ -z "$rkn_pause" ]; then
        echo "Отмена."
        return 0
    fi

    # QUIC-фаза (профиль 5): только при рабочем h3-curl и QUIC-модуле.
    # В фоновом режиме (B) фаза не выполняется — UDP-пробы не изолируются.
    local quic_on=0 quic_rounds=2 quic_pause=5 quic_m5=0 quic_avail=0 max5
    if type z2r_quic_single_round >/dev/null 2>&1 \
        && type z2r_quic_strategy_verdict >/dev/null 2>&1 \
        && type z2r_quic_curl_detect >/dev/null 2>&1 \
        && z2r_quic_curl_detect >/dev/null 2>&1; then
        quic_avail=1
    fi
    if [ "$quic_avail" = 1 ]; then
        quic_on="$(supersweep_ask_quic_enable)" || { echo "Отмена."; return 0; }
        if [ "$quic_on" = 1 ]; then
            quic_rounds="$(supersweep_ask_quic_rounds)" || { echo "Отмена."; return 0; }
            quic_pause="$(supersweep_ask_quic_pause)"
            if [ -z "$quic_pause" ]; then
                echo "Отмена."
                return 0
            fi
        fi
    fi

    local ndom="$(_supersweep_count_list "$domains")"
    local max1 max2 max4 max3 est_total
    max1="$(config_profile_max_strategy 1 "$cfg")"
    printf '%s' "$max1" | grep -Eq '^[1-9][0-9]*$' || max1=43
    max2="$(config_profile_max_strategy 2 "$cfg")"
    printf '%s' "$max2" | grep -Eq '^[1-9][0-9]*$' || max2=43
    max4="$(config_profile_max_strategy 4 "$cfg")"
    printf '%s' "$max4" | grep -Eq '^[1-9][0-9]*$' || max4=43
    max3="$(config_profile_max_strategy 3 "$cfg")"
    printf '%s' "$max3" | grep -Eq '^[1-9][0-9]*$' || max3=43
    if [ "$quic_on" = 1 ]; then
        max5="$(config_profile_max_strategy 5 "$cfg")"
        printf '%s' "$max5" | grep -Eq '^[1-9][0-9]*$' || max5=0
        if [ "$max5" = 0 ]; then
            echo -e "${yellow}QUIC-фаза недоступна: в config нет стратегий профиля 5.${plain}"
            quic_on=0
        else
            quic_m5="$max5"
        fi
    fi
    est_total="$(_supersweep_estimate_total "$max1" "$max2" "$max4" "$max3" "$ndom" "$pause" "$ds_pause" "$rkn_pause" "$quic_m5" "$quic_rounds" "$quic_pause")"

    echo ""
    echo -e "Домены РКН в прогоне (${ndom}):"
    printf '%b%s%b\n' "$green" "$domains" "$plain"
    echo -e "РКН: ${ndom} домен(ов) по одному, полный проход стратегий на каждый, пауза РКН ${rkn_pause} сек."
    [ "$quic_on" = 1 ] && echo -e "QUIC: профиль 5, повторов круга ${quic_rounds}, пауза ${quic_pause} сек (фаза после Googlevideo)."
    echo ""
    echo -e "Прогон займёт ориентировочно до $(( (est_total + 59) / 60 )) мин. Во время прогона"
    echo -e "Обычный прогон переключает рабочие стратегии. Фоновый использует отдельный nfqws2;"
    echo -e "рабочие стратегии меняются только при применении найденного победителя."
    # Ctrl+C на старте отменяет диалог, а не скрипт.
    while :; do
        answer=""
        read -re -p "Enter - обычный старт, B/В - в фоне без переключения рабочих стратегий, 0 - отмена: " answer || answer="0"
        case "$answer" in
            '') break ;;
            b|B|в|В|б|Б) answer="B"; break ;;
            0) echo "Отмена."; return 0 ;;
            *) echo "Не удалось распознать ввод. Нажмите Enter, B/В или 0." ;;
        esac
    done

    # DNS-gate всегда по эталону rutracker.org, а не пользовательскому домену.
    # Только подтверждённый спуф останавливает; тихий DNS/недоступный DoH — предупреждение.
    gate_rc=0
    z2r_dns_spoof_gate "${Z2R_DNS_REF_DOMAIN:-rutracker.org}" || gate_rc=$?
    if [ "$gate_rc" = 2 ]; then
        pause_enter || true
        return 0
    fi

    # Обработать rc=1 отмены, чтобы глобальный set -e не закрыл меню.
    case "$answer" in
        B)
            # QUIC-параметры в фон не передаём: изолированный прогон их
            # всё равно выключит (UDP-пробы не идут через тестовый TCP-очередь).
            [ "$quic_on" != 1 ] || echo -e "${yellow}QUIC-фаза в фоновом режиме не выполняется (UDP-пробы не изолируются).${plain}"
            Z2R_SUPERSWEEP_QUIC=0
            supersweep_background_start "$cfg" "$tls_pref" "$pause" "$ds_pause" "$rkn_pause" 1 "${rkn_targets[@]}" || true
            pause_enter || true
            return 0
            ;;
    esac
    Z2R_SUPERSWEEP_QUIC="$quic_on"
    Z2R_SUPERSWEEP_QUIC_ROUNDS="$quic_rounds"
    Z2R_SUPERSWEEP_QUIC_PAUSE="$quic_pause"
    ss_run_rc=0
    # Прогон живёт в subshell с собственным INT trap; родительское меню
    # тоже получает Ctrl+C от терминала и не должно завершаться вместе с ним.
    trap ':' INT
    supersweep_run "$tls_pref" "$pause" "$ds_pause" "$rkn_pause" 1 "${rkn_targets[@]}" || ss_run_rc=$?
    # Повторный Ctrl+C в сводке/паузе игнорируем; затем вернуть обычный INT.
    trap ':' INT
    pause_enter || true
    trap - INT
    return 0
}
