# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
telemetry_notify() {
    type send_stats >/dev/null 2>&1 && send_stats || true
}

orch_max_strategy_for_profile() {
    config_profile_max_strategy "$1"
}

profile_strategy_restart_notice() {
    if [ -n "${ZAPRET2_INIT:-}" ] && [ -x "$ZAPRET2_INIT" ]; then
        z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
        echo -e "${green}zapret2 перезапущен для применения изменений config.${plain}"
    else
        echo -e "${yellow}Перезапустите zapret2, чтобы изменения config вступили в силу.${plain}"
    fi
}

profile_strategy_restart_if_needed() {
    if profile_config_voice_ports_changed "$1" "$2" "$3"; then
        profile_strategy_restart_notice
    fi
    return 0
}

orch_profile_try() {
    local profile="$1"
    local title="$2"
    local proto_list="$3"
    local test_url="$4"
    local max_strat=""
    local start_strat=""
    local current_strat=""
    local current_state=""
    local answer=""
    local cfg=""
    local old_udp_ports=""
    local first_proto="${proto_list%% *}"
    local -A prev_map

    max_strat="$(orch_max_strategy_for_profile "$profile")"
    if [ -z "$max_strat" ] || [ "$max_strat" -le 0 ]; then
        echo "Не удалось определить число стратегий для профиля $profile."
        pause_enter
        return
    fi

    current_state="$(profile_state_display "$profile" "$first_proto")"
    current_strat="$current_state"
    if [ "$current_strat" = "auto" ] || [ "$current_strat" = "0" ] || [ -z "$current_strat" ]; then
        current_strat=1
    fi

    echo "$title"
    echo "Текущее состояние: ${current_state/auto/def}"
    # Общая точка входа всех меню подбора, включая Discord.
    type show_hint >/dev/null 2>&1 && show_hint "$profile"
    # Профиль 5: при наличии QUIC-модуля в промпте есть A. h3-curl может
    # отсутствовать — тогда спросить про установку СРАЗУ, до промпта
    # (фидбэк: оффер после ввода стратегии и видео «слишком поздно»).
    local quic_ok=0
    if [ "$profile" = 5 ] && type z2r_quic_media_run >/dev/null 2>&1; then
        quic_ok=1
    fi
    if [ "$quic_ok" = 1 ] && [ "${Z2R_QUIC_OFFER_DONE:-0}" != 1 ] \
        && ! z2r_quic_curl_detect >/dev/null 2>&1 \
        && { [ -t 0 ] || [ "${Z2R_QUIC_ASSUME_TTY:-0}" = 1 ]; }; then
        z2r_quic_offer_install || true
        Z2R_QUIC_OFFER_DONE=1   # один раз за сессию: не переспрашивать
    fi
    local prompt_text="Введите номер стратегии 1-${max_strat} (0 - отключить профиль"
    if printf '%s' "$test_url" | grep -q '^https://'; then
        prompt_text="${prompt_text}, A - автопрогон"
    elif [ "$quic_ok" = 1 ]; then
        prompt_text="${prompt_text}, A - автопрогон с проверкой видео (QUIC)"
    fi
    read -re -p "${prompt_text}, Enter - без изменений): " start_strat || start_strat=""
    case "$start_strat" in
        a|A|а|А)
            if printf '%s' "$test_url" | grep -q '^https://'; then
                orch_run_auto_sweep "profile" "$profile" "$proto_list" "$test_url" 1 "$max_strat"
            elif [ "$profile" = 5 ] && type z2r_quic_media_run >/dev/null 2>&1; then
                z2r_quic_media_run
            fi
            return
            ;;
    esac
    if [ -z "$start_strat" ]; then
        echo "Без изменений."
        return
    fi
    if [ "$start_strat" = "0" ]; then
        if ! cfg="$(get_config_file)"; then
            echo -e "${red}Не найден config/config.default — сначала установите zapret2 (п.5).${plain}"
            return 0
        fi
        old_udp_ports="$(config_get_var "$cfg" NFQWS2_PORTS_UDP)" || old_udp_ports=""
        if profile_state_set_and_apply "$profile" "$proto_list" "0" "$cfg"; then
            echo "Профиль $profile выключен и сохранён как 0."
            profile_strategy_restart_if_needed "$profile" "$cfg" "$old_udp_ports"
        else
            echo -e "${red}Не удалось выключить профиль $profile.${plain}"
        fi
        telemetry_notify
        pause_enter
        return
    fi
    if ! ui_is_number_in_range "$start_strat" 1 "$max_strat"; then
        echo "Неверный номер стратегии или вне диапазона. Начинаем с 1."
        start_strat=1
    fi

    local Z2R_MEDIA_VIDEO_ID="${Z2R_MEDIA_VIDEO_ID:-}"
    if [ "$profile" = 2 ] && type z2r_media_ask_video >/dev/null 2>&1; then
        Z2R_MEDIA_VIDEO_ID=$(z2r_media_ask_video) || { echo 'Отмена.'; return 0; }
    fi
    # Профиль 5: для ручной QUIC-проверки видео спрашиваем так же, как у 2.
    if [ "$profile" = 5 ] && [ "$quic_ok" = 1 ] && type z2r_media_ask_video >/dev/null 2>&1; then
        Z2R_MEDIA_VIDEO_ID=$(z2r_media_ask_video) || { echo 'Отмена.'; return 0; }
    fi

    if [ "$profile" = 2 ] && type z2r_media_prepare >/dev/null 2>&1; then
        # Как supersweep_menu: Ctrl+C ребёнка не должен закрыть родительское меню.
        trap ':' INT
        orch_gv_trial _orch_profile_manual_sweep || echo 'Подбор Googlevideo прерван; прежняя стратегия восстановлена.'
        trap - INT
    elif [ "$profile" = 5 ] && type _z2r_quic_trial >/dev/null 2>&1; then
        # Ручной подбор профиля 5 с QUIC-проверкой каждой стратегии.
        # SOFT-режим обёртки: без h3-curl/медиа подбор продолжается без проверки.
        trap ':' INT
        Z2R_QUIC_MEDIA_VIDEO_ID="$Z2R_MEDIA_VIDEO_ID" Z2R_QUIC_TRIAL_SOFT=1 \
            _z2r_quic_trial _orch_profile_manual_sweep \
            || echo 'Подбор QUIC прерван; прежняя стратегия восстановлена.'
        trap - INT
    else
        _orch_profile_manual_sweep
    fi
}

# Дополнительный хост проверки профиля (аватарки/постеры YT): сам сайт может
# открываться, а соседний хост того же списка — нет (другой SNI, ТСПУ пропускает
# его иначе). Источник: env Z2R_PROFILE_EXTRA_URL_<N> > строка в check_extra.tsv
# (profile<TAB>url) > встроенный дефолт; «-» в tsv выключает проверку.
Z2R_PROFILE_EXTRA_DEFAULT_1='https://yt3.ggpht.com/yti/ANjgQV9XnNfBrrLyFPrYhPNTC9xkDdgISTqBCdX5DtVkgd8=s88-c-k-c0x00ffffff-no-rj'
orch_profile_extra_url() {
    local profile="$1" var def url=""
    var="Z2R_PROFILE_EXTRA_URL_${profile}"; def="Z2R_PROFILE_EXTRA_DEFAULT_${profile}"
    url="${!var:-}"
    if [ -z "$url" ] && [ -f "$ORCH_DIR/check_extra.tsv" ]; then
        url="$(awk -F'\t' -v p="$profile" '$1==p {u=$2} END{print u}' "$ORCH_DIR/check_extra.tsv" 2>/dev/null)" || url=""
    fi
    url="${url:-${!def:-}}"
    url="${url%$'\r'}"
    case "$url" in https://*) printf '%s\n' "$url" ;; *) return 1 ;; esac
}

# tok|текст — доп. хост проверяется тем же движком, зелёная любая семья.
orch_extra_verdict() {
    local url="$1" pref="${2:-any}" out v12 v13 dl v12_6 v13_6 dl_6
    if z2r_ipv6_available; then
        out="$(z2r_tls_check_target_dual "$url")" || return 1
        { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; IFS= read -r v12_6; IFS= read -r v13_6; IFS= read -r dl_6; } <<< "$out"
        if [ -n "$v12_6" ] && [ "${v12_6%%|*}" != "N" ]; then
            z2r_tls_short_result_dual "$v12" "$v13" "$dl" "$v12_6" "$v13_6" "$dl_6" "$pref"
        else
            z2r_tls_short_result "$v12" "$v13" "$dl" "$pref"
        fi
    else
        out="$(z2r_tls_check_target "$url")" || return 1
        { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; } <<< "$out"
        z2r_tls_short_result "$v12" "$v13" "$dl" "$pref"
    fi
}

orch_profile_extra_host() {
    local h="${1#*://}"
    h="${h%%/*}"
    printf '%s\n' "$h"
}

# Общий пошаговый цикл; GV-контекст добавляет только один кеш на всю серию.
# Без программной паузы: каждое переключение и так ждёт ответа человека
# («1 - сохранить, 0 - отмена, Enter - далее»), пауза нужна только автопрогону.
_orch_profile_manual_sweep() {
    for p in $proto_list; do
        prev_map["$p"]="$(orch_locked_state_get "$profile" "$p")"
        [ "$current_state" = "0" ] && prev_map["$p"]="0"
    done

    for ((s=start_strat; s<=max_strat; s++)); do
        [ "${_Z2R_GV_TRIAL:-0}" != 1 ] || trial_touched=1
        for p in $proto_list; do
            orch_locked_set "$profile" "$p" "$s" || true
        done
        echo "Стратегия $s применена."
        if [ "$profile" = "10" ]; then
            z2r_dns_check_print
        elif printf "%s" "$test_url" | grep -q '^http://'; then
            echo "Проверка HTTP-доступа: $test_url"
            if curl -L -k -A "$Z2R_CURL_UA" --connect-timeout 4 --max-time 8 -s -o /dev/null "$test_url"; then
                echo -e "${green}Есть ответ по HTTP.${plain}"
            else
                echo -e "${yellow}Нет ответа по HTTP. ${red}Проверьте доступность вручную. Возможно ошибка теста.${plain}"
            fi
        elif [ "$profile" = 2 ]; then
            _supersweep_settle
            check_googlevideo_access "$Z2R_MEDIA_VIDEO_ID"
        elif [ "$profile" = 5 ] && [ "${Z2R_MEDIA_READY:-0}" = 1 ] \
            && type z2r_quic_single_round >/dev/null 2>&1; then
            # Ручная QUIC-проверка: тот же круг из 5 проб, что и в переборе,
            # обе семьи параллельно — отдельные строки v4/v6.
            _z2r_quic_settle
            local quic_verdicts q4 q6
            quic_verdicts="$(z2r_quic_round_dual "$s")" || quic_verdicts=""
            q4="$(printf '%s\n' "$quic_verdicts" | sed -n 1p)"; q4="${q4#4|}"
            q6="$(printf '%s\n' "$quic_verdicts" | sed -n 2p)"; q6="${q6#6|}"
            if type z2r_quic_print_verdict >/dev/null 2>&1; then
                [ -n "$q4" ] && [ "${q4%%|*}" != "skip" ] && z2r_quic_print_verdict "$s" "$q4" "v4"
                [ -n "$q6" ] && [ "${q6%%|*}" != "skip" ] && z2r_quic_print_verdict "$s" "$q6" "v6"
            fi
        elif [ -n "$test_url" ]; then
            echo "Проверка доступа: $test_url"
            check_access "$test_url"
            # Доп. хост профиля (аватарки): отдельная строка вердикта под
            # основной проверкой — у пользователя виден оба хоста.
            local extra_url
            if extra_url="$(orch_profile_extra_url "$profile" 2>/dev/null)"; then
                echo "Доп. хост: $(orch_profile_extra_host "$extra_url")"
                check_access "$extra_url"
            fi
        fi

        # Ctrl+C в read возвращает не-ноль: считаем отменой, чтобы лок
        # испробованной стратегии не остался в locked.tsv (restore ниже по break).
        if ! read -re -p "1 - сохранить, 0 - отмена, Enter - далее: " answer; then
            echo
            answer="0"
        fi
        if [ "$answer" = "1" ]; then
            cfg="$(get_config_file)"
            old_udp_ports="$(config_get_var "$cfg" NFQWS2_PORTS_UDP)"
            if profile_state_set_and_apply "$profile" "$proto_list" "$s" "$cfg"; then
                [ "${_Z2R_GV_TRIAL:-0}" != 1 ] || completed=1
                echo "Стратегия $s сохранена для профиля $profile."
                profile_strategy_restart_if_needed "$profile" "$cfg" "$old_udp_ports"
            else
                echo -e "${red}Не удалось сохранить стратегию $s для профиля $profile.${plain}"
            fi
            telemetry_notify
            # Пауза косметическая: на EOF (обрыв SSH) она не должна превращать
            # успешное сохранение в «прервано» с откатом лока обёрткой.
            pause_enter || true
            return
        elif [ "$answer" = "0" ]; then
            break
        fi
    done

    for p in $proto_list; do
        # auto/пусто = лока не было: убираем лок (профиль возвращается
        # к стратегии по умолчанию), а не пишем 0 — 0 выключал бы профиль.
        case "${prev_map[$p]}" in
            ''|auto) orch_locked_clear "$profile" "$p" ;;
            *) orch_locked_set "$profile" "$p" "${prev_map[$p]}" ;;
        esac
    done
    echo "Изменения отменены."
    pause_enter || true
}

# Запрос интервала паузы между стратегиями автопрогона: частые переключения
# могут словить блок ТСПУ. Enter = 3 сек, 0 = отмена (пустой вывод),
# не-число или меньше 3 сек — ругаемся и спрашиваем заново (по EOF - 3 сек).
# Все пояснения — в stderr: stdout функции захватывает вызывающий код,
# там должна быть только цифра.
orch_ask_sweep_pause() {
    local pause
    while true; do
        read -re -p "Укажите интервал паузы между стратегиями. Минимум 3 сек (Enter - 3 сек, 0 - отмена): " pause || pause=""
        if [ "$pause" = "0" ]; then
            return 0
        fi
        [ -n "$pause" ] || pause=3
        case "$pause" in
            *[!0-9]*)
                echo -e "${yellow}Неверный ввод: нужно число секунд (минимум 3).${plain}" >&2
                ;;
            *)
                if [ "$pause" -lt 3 ]; then
                    echo -e "${yellow}Пауза не может быть меньше 3 секунд (введено ${pause}).${plain}" >&2
                else
                    echo "$pause"
                    return 0
                fi
                ;;
        esac
    done
}

# Запрос требуемых версий TLS для автопрогона: 12|13|both (Enter - both).
# 0 = отмена (пустой вывод).
orch_ask_sweep_tls_pref() {
    local pref
    echo "TLS 1.2 важен для ТВ и старых устройств, TLS 1.3 — для современных браузеров." >&2
    read -re -p "Какой TLS должен работать: 1 - TLS 1.2, 2 - TLS 1.3, 3 - обе (Enter - 3, 0 - отмена): " pref || pref=""
    case "$pref" in
        0) ;;
        1) echo "12" ;;
        2) echo "13" ;;
        ''|3) echo "both" ;;
        *)
            echo -e "${yellow}Неверный ввод, требуются обе версии.${plain}" >&2
            echo "both"
            ;;
    esac
    return 0
}

# Таймаут проверок автопрогона: Enter - оставить как есть, 0 - отмена,
# иначе целое 1..60 (HEAD-таймаут; докачка масштабируется вдвое).
# Чистый диалог по контракту orch_ask_*: stdout - ТОЛЬКО ответ. Применение
# (z2r_tls_timeouts_set с export) - в ВЫЗЫВАЮЩЕЙ оболочке: сеттер внутри
# $(...) умирал в command substitution, и ввод 30 оставлял фактические
# 5/10 с (ревью PR #92).
orch_ask_sweep_timeout() {
    local ans
    echo "Таймаут ожидания ответа сайта. При wssize стоит увеличить время ожидания, чтобы не пропустить рабочую стратегию." >&2
    while true; do
        read -re -p "Таймаут ожидания ответа, сек (Enter - оставить как есть, сейчас ${Z2R_TLS_MAX_TIME:-5}; 0 - отмена): " ans || ans=""
        case "$ans" in
            0) echo "0"; return 0 ;;
            '') return 0 ;;
            *[!0-9]*)
                echo -e "${yellow}Неверный ввод: нужно целое число секунд от 1 до 60.${plain}" >&2
                ;;
            *)
                if [ "$ans" -ge 1 ] && [ "$ans" -le 60 ]; then
                    echo "$ans"
                    return 0
                fi
                echo -e "${yellow}Число должно быть от 1 до 60.${plain}" >&2
                ;;
        esac
    done
}

# Диалог автопрогона (режим → требуемый TLS → таймаут → интервал паузы) и запуск.
# 0 на любом вопросе = отмена.
orch_run_auto_sweep() {
    local kind="$1" key="$2" proto_list="$3" test_url="$4" start="$5" max="$6"
    local mode tls_pref pause_total t_out
    local Z2R_MEDIA_VIDEO_ID="${Z2R_MEDIA_VIDEO_ID:-}"
    if [ "$kind" = profile ] && [ "$key" = 2 ] && type z2r_media_ask_video >/dev/null 2>&1; then
        Z2R_MEDIA_VIDEO_ID=$(z2r_media_ask_video) || { echo 'Отмена.'; return 0; }
    fi
    read -re -p "Режим: 1 - до первого успеха, 2 - полный прогон (Enter - 2, 0 - отмена): " mode || mode=""
    if [ "$mode" = "0" ]; then
        echo "Отмена."
        pause_enter
        return 0
    fi
    local sok=0
    [ "$mode" = "1" ] && sok=1

    tls_pref="$(orch_ask_sweep_tls_pref)"
    if [ -z "$tls_pref" ]; then
        echo "Отмена."
        pause_enter
        return 0
    fi

    t_out="$(orch_ask_sweep_timeout)"
    if [ "$t_out" = "0" ]; then
        echo "Отмена."
        pause_enter
        return 0
    fi
    # Применяем ЗДЕСЬ: сеттер внутри $(orch_ask_sweep_timeout) не выживал
    # (command substitution) — выбранный таймаут доезжал только до подсказки.
    [ -z "$t_out" ] || z2r_tls_timeouts_set "$t_out"

    pause_total="$(orch_ask_sweep_pause)"
    if [ -z "$pause_total" ]; then
        echo "Отмена."
        pause_enter
        return 0
    fi

    orch_auto_sweep "$kind" "$key" "$proto_list" "$test_url" "$start" "$max" "$sok" "$pause_total" "$tls_pref"
    pause_enter
}

# Ручная GV-серия и автопрогон используют рабочую очередь и один кеш ссылок.
orch_gv_trial() (
    local run="$1"
    shift
    local shared_lock="${Z2R_SUPERSWEEP_DIR:-/tmp/z2r-supersweep}.lock"
    local Z2R_SUPERSWEEP_DIR="" Z2R_MEDIA_DIR="" Z2R_MEDIA_READY=0
    local Z2R_SUPERSWEEP_ISOLATED=0 Z2R_TLS_LOCAL_PORTS="" _Z2R_GV_TRIAL=1
    local Z2R_SUPERSWEEP_SETTLE="${Z2R_SUPERSWEEP_SETTLE:-2}"
    local completed=0 trial_touched=0 prior gh
    case "$Z2R_SUPERSWEEP_SETTLE" in ''|*[!0-9]*) Z2R_SUPERSWEEP_SETTLE=2 ;; esac
    prior="$(orch_locked_state_get 2 tls)"
    (umask 077; mkdir "$shared_lock") 2>/dev/null || {
        echo 'Другой прогон уже выполняется: Googlevideo не запущен.' >&2
        return 0
    }
    printf '%s\n' "$BASHPID" > "$shared_lock/pid"
    trap 'trap "" INT TERM HUP
        if [ "$completed" = 0 ] && [ "$trial_touched" = 1 ]; then
            case "$prior" in ""|auto) orch_locked_clear 2 tls ;; *) orch_locked_set 2 tls "$prior" ;; esac
        fi
        [ -z "$Z2R_MEDIA_DIR" ] || rm -rf "$Z2R_MEDIA_DIR"
        [ -z "$Z2R_SUPERSWEEP_DIR" ] || rm -rf "$Z2R_SUPERSWEEP_DIR"
        rm -f "$shared_lock/pid"; rmdir "$shared_lock" 2>/dev/null || true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    Z2R_SUPERSWEEP_DIR=$(umask 077; mktemp -d /tmp/zator-gv-trial.XXXXXX) || return 1
    if type z2r_media_prepare >/dev/null 2>&1; then
        z2r_media_prepare || return 1
    else
        echo 'Googlevideo Media UNKNOWN: нет media-модуля. Плюшевый TLS/CDN-тест, без выбора media-победителя.' >&2
    fi
    # Preflight «жив ли googlevideo-кеш»: один раз перед прогоном стучимся по
    # IP:443 без SNI (просьба владельца — на VPS кеш может не отвечать вовсе,
    # тогда стратегии не при чём). Хост — CDN из media-кеша; prepare упал —
    # хост цели из test_url. Прогон не останавливаем: вердикт виден, решение
    # за пользователем.
    if type z2r_gv_cache_preflight >/dev/null 2>&1; then
        gh=""
        if [ "${Z2R_MEDIA_READY:-0}" = 1 ] && [ -s "${Z2R_MEDIA_DIR:-}/video.params" ]; then
            IFS='|' read -r _ _ gh _ < "${Z2R_MEDIA_DIR}/video.params" 2>/dev/null || gh=""
        fi
        if [ -z "$gh" ]; then
            gh="${4:-}"; gh="${gh#*://}"; gh="${gh%%/*}"
        fi
        [ -z "$gh" ] || z2r_gv_cache_preflight "$gh" | z2r_gv_cache_preflight_print >&2 || :
    fi
    # DNS-гейт googlevideo: мусорный резолв — громкое предупреждение перед
    # прогоном. Хост — CDN из media-кеша (его и резолвят media-пробы);
    # prepare упал — гейтим хост цели из test_url. Прогон не останавливаем.
    if type z2r_gv_dns_gate >/dev/null 2>&1; then
        gh=""
        if [ "${Z2R_MEDIA_READY:-0}" = 1 ] && [ -s "${Z2R_MEDIA_DIR:-}/video.params" ]; then
            IFS='|' read -r _ _ gh _ < "${Z2R_MEDIA_DIR}/video.params" 2>/dev/null || gh=""
        fi
        if [ -z "$gh" ]; then
            gh="${4:-}"; gh="${gh#*://}"; gh="${gh%%/*}"
        fi
        if [ -n "$gh" ]; then
            z2r_gv_dns_gate "$gh" >&2 || :
        fi
    fi
    "$run" "$@" || return 1
    completed=1
)

# Бейдж одной TLS-версии для строки автопрогона (окрашенный, ширина 17).
_orch_badge_line() {
    local badge btxt bst bcol
    badge="$(z2r_tls_version_badge "$1" "$2")"
    btxt="${badge%%|*}"; bst="${badge#*|}"
    case "$bst" in
        ok) bcol="$green" ;;
        http) if [ "${_Z2R_GV_TRIAL:-0}" = 1 ]; then bcol="$green"; else bcol="$yellow"; fi ;;
        fail) bcol="$red" ;;
        *) bcol="$plain" ;;
    esac
    printf '%b%-17s%b' "$bcol" "$btxt" "$plain"
}

# Лучшая по скорости докачки внутри одного семейного пула (dual|v4|v6).
_orch_best_by_fam() {
    printf '%s\n' "$1" | awk -F'|' -v want="$2" 'BEGIN{max=-1} $5==want {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}'
}

# Автопрогон стратегий: применяет локи по очереди и проверяет каждую одним
# прогоном движка z2r_tls_* (компактная строка на стратегию), затем сводка
# и выбор сохранения. kind=profile|domain; key=профиль или домен.
# $8 (pause_total) — интервал паузы между стратегиями, сек (из диалога
# всегда >= 3); пауза нужна против срабатывания ТСПУ. Z2R_SWEEP_PAUSE —
# технический override на весь интервал (smoke-тесты гоняют с 0).
# $9 (tls_pref: any|12|13|both) — какие версии TLS обязаны работать, чтобы
# стратегия считалась зелёной (в диалоге по умолчанию обе).
orch_auto_sweep() {
    if [ "$1" = profile ] && [ "$2" = 2 ] && [ "${_Z2R_GV_TRIAL:-0}" != 1 ]; then
        orch_gv_trial orch_auto_sweep "$@" || echo 'Проверка Googlevideo прервана; media-победитель не применён.' >&2
        return 0
    fi
    local kind="$1" key="$2" proto_list="$3" test_url="$4" start="$5" max="$6" stop_on_ok="$7"
    local s p out v12 v13 dl v12_6 v13_6 dl_6 short token color vcolor
    local s4 s6 s4tok s6tok famm mfam v6_on=0 v6_used=0 dluse
    local ok_list="" warn_list="" ok6_list="" n_ok=0 n_warn=0 n_fail=0 n_unknown=0
    local n_a12=0 n_a13=0 n_a12_6=0 n_a13_6=0
    local psleep
    local ok_stats="" best="" best_short=""
    local full_list="" full_stats="" best_full="" best_full_short=""
    local warn_stats="" best_from_warn=0
    local prev_str="" interrupted=0 svc_was_running=0
    local -A prev_map
    local code12 code13 q12 q13 badge btxt bst bcol line12 line13 line12_6 line13_6

    # case-проверка всей строки: grep -E '^[0-9]+$' построчный и пропускает
    # многострочный мусор, у которого одна из строк — число.
    local pause_sec="${8:-${Z2R_SWEEP_PAUSE:-3}}"
    case "$pause_sec" in ''|*[!0-9]*) pause_sec=3 ;; esac
    # Интервал из диалога не бывает < 3; технический override может быть любым.
    if [ -z "${Z2R_SWEEP_PAUSE:-}" ] && [ "$pause_sec" -lt 3 ]; then
        pause_sec=3
    fi

    local tls_pref="${9:-any}"
    case "$tls_pref" in
        12|13|both) ;;
        *) tls_pref="any" ;;
    esac
    local goal_txt="" goal_list=""
    case "$tls_pref" in
        12)   goal_txt=", цель TLS 1.2";      goal_list=" (нужен TLS 1.2)" ;;
        13)   goal_txt=", цель TLS 1.3";      goal_list=" (нужен TLS 1.3)" ;;
        both) goal_txt=", цель TLS 1.2+1.3";  goal_list=" (нужен TLS 1.2 и 1.3)" ;;
    esac
    # Доп. хост профиля (аватарки): задаётся orch_profile_extra_url.
    local extra_url="" extra_host="" extra_out="" extra_tok=""
    if [ "$kind" = profile ]; then
        extra_url="$(orch_profile_extra_url "$key" 2>/dev/null)" || extra_url=""
    fi
    [ -z "$extra_url" ] || extra_host="$(orch_profile_extra_host "$extra_url")"
    if [ "${_Z2R_GV_TRIAL:-0}" = 1 ]; then
        goal_txt="$goal_txt, media audio/video/середина"
    fi

    if [ "$kind" = "domain" ]; then
        prev_str="$(orch_locked_state_get "$key" "tls")"
    else
        for p in $proto_list; do
            prev_map["$p"]="$(orch_locked_state_get "$key" "$p")"
        done
    fi

    local total=$((max - start + 1))
    echo -e "${cyan}Автопрогон: стратегии ${start}-${max} (${total} шт., примерно $((total * 5 + (total - 1) * pause_sec)) сек, пауза ${pause_sec} сек между стратегиями, таймаут ${Z2R_TLS_MAX_TIME} сек${goal_txt}). Ctrl+C - прервать.${plain}"
    if [ -n "$extra_url" ]; then
        echo "Доп. хост: ${extra_host} — стратегия зелёная только при успехе обоих хостов."
    fi
    # Ctrl+C не должен ронять скрипт: под set -e прерванный curl/sleep завершает
    # всю функцию раньше флага. Отключаем -e на время прогона и восстанавливаем.
    local had_e=0
    case "$-" in *e*) had_e=1 ;; esac
    set +e
    trap 'orch_auto_sweep_interrupted=1' INT
    orch_auto_sweep_interrupted=0
    # В каждой строке нужен статус обеих версий TLS — движок не должен
    # добивать медленную пробу (z2r_tls_check_target смотрит эту переменную).
    local wait_both_prev="${Z2R_TLS_WAIT_BOTH:-}"
    Z2R_TLS_WAIT_BOTH=1
    zapret2_running && svc_was_running=1

    for ((s=start; s<=max; s++)); do
        # Пин SNI-пула на время прогона (обновляется на каждой стратегии —
        # долгий прогон не перерастает TTL пина): без него round-robin раздаёт
        # разным стратегиям разные SNI и вердикты замусориваются; снят в конце,
        # сдохший прогон истекает сам (SNI_POOL_PIN_MAX_AGE в lua/sni-pool.lua).
        sni_pool_pin 2>/dev/null || true
        if [ "$kind" = "domain" ]; then
            orch_locked_set "$key" "tls" "$s" || true
        else
            [ "${_Z2R_GV_TRIAL:-0}" != 1 ] || trial_touched=1
            for p in $proto_list; do
                orch_locked_set "$key" "$p" "$s" || true
            done
        fi

        v12_6=""; v13_6=""; dl_6=""; s4tok=""; s6tok=""
        v6_on=0; famm="v4"; mfam=""; media_text=""
        if [ "${_Z2R_GV_TRIAL:-0}" = 1 ] && [ "${Z2R_MEDIA_READY:-0}" = 1 ]; then
            _supersweep_settle
            out="$(z2r_media_target "$s" "$tls_pref")" || {
                echo 'Медиапроверка недействительна; автопрогон остановлен.' >&2
                orch_auto_sweep_interrupted=1
                break
            }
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
                out="$(z2r_tls_check_target_dual "$test_url")"
            else
                out="$(z2r_tls_check_target "$test_url")"
            fi
            # Один here-string на все шесть строк: отдельный второй блок
            # <<< "$out" читает вывод С НАЧАЛА и забирал v4-строки в
            # v6-переменные (движок dual печатает v4 строками 1-3, v6 — 4-6).
            { IFS= read -r v12; IFS= read -r v13; IFS= read -r dl; \
              IFS= read -r v12_6; IFS= read -r v13_6; IFS= read -r dl_6; } <<< "$out"
            if z2r_ipv6_available && [ -n "$v12_6" ] && [ "${v12_6%%|*}" != "N" ]; then
                v6_on=1
            fi
            # Вердикт dual из общего движка: зелёная любая семья, при победе
            # только v6 — токен ok с суффиксом « (IPv6)». Прежде short
            # оставался вердиктом v4, и стратегия, зелёная лишь по v6,
            # считалась FAIL (ревью PR #92).
            if [ "$v6_on" = 1 ]; then
                short="$(z2r_tls_short_result_dual "$v12" "$v13" "$dl" "$v12_6" "$v13_6" "$dl_6" "$tls_pref")"
            else
                short="$(z2r_tls_short_result "$v12" "$v13" "$dl" "$tls_pref")"
            fi
            if [ "${_Z2R_GV_TRIAL:-0}" = 1 ]; then
                short="unknown|Плюшевый TLS/CDN-тест — медиаданные не проверены; ${short#*|}"
            fi
        fi
        # Учёт семей общий для TLS-dual и media: зелёная любая семья.
        # Вердикт НЕ затираем: TLS-ветке его собрал z2r_tls_short_result_dual,
        # медиа-вердикт посчитан z2r_media_target — суффикс « (IPv6)» нужен
        # только медиа-строке (её row-режим семью не тегирует).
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
        # Доп. хост профиля (аватарки): зелёная только при успехе обоих хостов;
        # проверяется лишь когда основной хост прошёл, остальное не стоит времени.
        if [ "$token" = ok ] && [ -n "$extra_url" ]; then
            if extra_out="$(orch_extra_verdict "$extra_url" "$tls_pref")"; then
                extra_tok="${extra_out%%|*}"; extra_out="${extra_out#*|}"
                # Сайт работает, отвалился только доп. хост — частичный успех
                # (WARN), а не провал; в зелёные такая стратегия всё равно не попадает.
                case "$extra_tok" in
                    ok) ;;
                    *) token=warn; short="сайт OK, ${extra_host} не прошёл (${extra_tok}): ${extra_out}" ;;
                esac
            fi
        fi
        if [ "$orch_auto_sweep_interrupted" = 1 ] || {
            [ "${_Z2R_GV_TRIAL:-0}" = 1 ] && [ -n "${Z2R_SUPERSWEEP_DIR:-}" ] && [ -e "$Z2R_SUPERSWEEP_DIR/cancel" ]
        }; then
            orch_auto_sweep_interrupted=1
            echo -e "${yellow}Проверка прервана пользователем на стратегии ${s}.${plain}"
            break
        fi

        q12=0; q13=0
        if z2r_tls_code_ok "$(z2r_tls_field "$v12" 2)"; then q12=1; fi
        if z2r_tls_code_ok "$(z2r_tls_field "$v13" 2)"; then q13=1; fi
        # Для подсказки «TLS X не прошёл ни одной стратегией» считаем ответившие
        # версии (включая 4xx — googlevideo на корневой путь отвечает 404).
        case "$(z2r_tls_version_state "$(z2r_tls_field "$v12" 1)" "$(z2r_tls_field "$v12" 2)")" in
            ok|http) n_a12=$((n_a12 + 1)) ;;
        esac
        case "$(z2r_tls_version_state "$(z2r_tls_field "$v13" 1)" "$(z2r_tls_field "$v13" 2)")" in
            ok|http) n_a13=$((n_a13 + 1)) ;;
        esac
        if [ "$v6_on" = 1 ]; then
            v6_used=1
            case "$(z2r_tls_version_state "$(z2r_tls_field "$v12_6" 1)" "$(z2r_tls_field "$v12_6" 2)")" in
                ok|http) n_a12_6=$((n_a12_6 + 1)) ;;
            esac
            case "$(z2r_tls_version_state "$(z2r_tls_field "$v13_6" 1)" "$(z2r_tls_field "$v13_6" 2)")" in
                ok|http) n_a13_6=$((n_a13_6 + 1)) ;;
            esac
            [ "$token" = "ok" ] && [ "$s6tok" = "ok" ] && ok6_list="${ok6_list}${ok6_list:+ }${s}"
        fi

        dluse="$dl"
        [ "$famm" = "v6" ] && dluse="$dl_6"
        case "$token" in
            ok)
                color="$green"; disp="OK  "; n_ok=$((n_ok + 1)); ok_list="${ok_list}${ok_list:+ }${s}"
                dlsize2="$(z2r_tls_field "$dluse" 3)"; dltime2="$(z2r_tls_field "$dluse" 4)"
                if [ "$q12" = "1" ] && [ "$q13" = "1" ]; then
                    full_list="${full_list}${full_list:+ }${s}"
                fi
                if [ "$dluse" != "skip" ] && printf '%s' "$dltime2" | grep -Eq '^[0-9]+\.?[0-9]*$'; then
                    ok_stats="${ok_stats}${s}|${dltime2}|${dlsize2}|${short}|${famm}"$'\n'
                    if [ "$q12" = "1" ] && [ "$q13" = "1" ]; then
                        full_stats="${full_stats}${s}|${dltime2}|${dlsize2}|${short}|${famm}"$'\n'
                    fi
                fi
                ;;
            warn)
                color="$yellow"; disp="WARN"; n_warn=$((n_warn + 1)); warn_list="${warn_list}${warn_list:+ }${s}"
                dlsize2="$(z2r_tls_field "$dluse" 3)"; dltime2="$(z2r_tls_field "$dluse" 4)"
                if [ "$dluse" != "skip" ] && printf '%s' "$dltime2" | grep -Eq '^[0-9]+\.?[0-9]*$'; then
                    warn_stats="${warn_stats}${s}|${dltime2}|${dlsize2}|${short}|${famm}"$'\n'
                fi
                ;;
            unknown) color="$yellow"; disp="UNKNOWN"; n_unknown=$((n_unknown + 1)) ;;
            *) color="$red"; disp="FAIL"; token="fail"; n_fail=$((n_fail + 1)) ;;
        esac

        line12="$(_orch_badge_line tls1.2 "$v12")"
        line13="$(_orch_badge_line tls1.3 "$v13")"
        if [ "$v6_on" = 1 ]; then
            # Две отдельные строки — по одной на семью: видно, что именно
            # прошло по v4, а что по v6.
            line12_6="$(_orch_badge_line tls1.2 "$v12_6")"
            line13_6="$(_orch_badge_line tls1.3 "$v13_6")"
            case "$s4tok" in
                ok) dcol="$green"; dtxt="OK  " ;;
                warn|unknown) dcol="$yellow"; dtxt="WARN" ;;
                *) dcol="$red"; dtxt="FAIL" ;;
            esac
            printf '%s %3d: v4: %b %b %b %b\n' "$(date '+%H:%M:%S')" "$s" \
                "${dcol}${dtxt}${plain}" "$line12" "$line13" "${dcol}${s4#*|}${plain}"
            case "$s6tok" in
                ok) dcol="$green"; dtxt="OK  " ;;
                warn|unknown) dcol="$yellow"; dtxt="WARN" ;;
                *) dcol="$red"; dtxt="FAIL" ;;
            esac
            s6text="${s6#*|}"
            if [ "$famm" = "v6" ] && [ -n "$media_text" ]; then s6text="$media_text"; fi
            printf '%s %3d: v6: %b %b %b %b\n' "$(date '+%H:%M:%S')" "$s" \
                "${dcol}${dtxt}${plain}" "$line12_6" "$line13_6" "${dcol}${s6text}${plain}"
        else
            printf '%s %3d: %b %b %b %b\n' "$(date '+%H:%M:%S')" "$s" \
                "${color}${disp}${plain}" "$line12" "$line13" "${color}${short}${plain}"
        fi

        if [ "$stop_on_ok" = "1" ] && [ "$token" = "ok" ]; then
            break
        fi
        # Пауза между стратегиями, чтобы частыми переключениями не словить блок ТСПУ.
        if [ "$s" -lt "$max" ] && [ "$pause_sec" -gt 0 ]; then
            psleep="$pause_sec"
            if [ "${_Z2R_GV_TRIAL:-0}" = 1 ] && [ "${Z2R_MEDIA_READY:-0}" = 1 ]; then
                psleep=$((pause_sec - ${Z2R_SUPERSWEEP_SETTLE:-2}))
                [ "$psleep" -ge 0 ] || psleep=0
            fi
            [ "$psleep" -le 0 ] || sleep "$psleep"
            if [ "$orch_auto_sweep_interrupted" = "1" ]; then
                echo -e "${yellow}Прервано пользователем на стратегии ${s}.${plain}"
                break
            fi
        fi
    done
    if [ "${_Z2R_GV_TRIAL:-0}" = 1 ]; then trap ':' INT; else trap - INT; fi
    if [ "$had_e" = "1" ]; then set -e; fi
    Z2R_TLS_WAIT_BOTH="$wait_both_prev"

    if [ "$svc_was_running" = "1" ] && ! zapret2_running; then
        echo -e "${red}zapret2 был остановлен: процесс nfqws2 убит (похоже, Ctrl+C). Перезапускаю...${plain}"
        z2r_service_action restart >/dev/null 2>&1 || true
        if zapret2_running; then
            echo -e "${green}zapret2 снова работает.${plain}"
        else
            echo -e "${red}Не удалось перезапустить zapret2. Запустите вручную: пункт 22 главного меню.${plain}"
        fi
    fi

    # Лучшая = самая быстрая зелёная по скорости докачки (байт/с), а не первая
    # попавшаяся; при равной скорости выигрывает меньший номер.
    best=""
    best_short=""
    if [ -n "$ok_stats" ]; then
        win="$(_orch_best_by_fam "$ok_stats" dual)"
        [ -n "$win" ] || win="$(_orch_best_by_fam "$ok_stats" v4)"
        [ -n "$win" ] || win="$(_orch_best_by_fam "$ok_stats" v6)"
        if [ -n "$win" ]; then
            best="${win%%|*}"
            best_short="$(printf '%s' "$win" | cut -d'|' -f4)"
        fi
    fi
    if [ -z "$best" ] && [ -n "$ok_list" ]; then
        best="${ok_list%% *}"
        best_short="сервер ответил (без докачки)"
    fi
    if [ -z "$best" ] && [ -n "$warn_list" ]; then
        best_from_warn=1
        best="${warn_list%% *}"
        best_short="жёлтая (единственная без красных)"
        if [ -n "$warn_stats" ]; then
            win="$(printf '%s' "$warn_stats" | awk -F'|' 'BEGIN{max=-1} {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}')"
            best="${win%%|*}"
            best_short="$(printf '%s' "$win" | cut -d'|' -f4)"
        fi
    fi

    # Самая быстрая из «полных» (обе версии TLS + докачка) — та же метрика
    # скорости, что и у главной лучшей.
    best_full=""
    best_full_short=""
    if [ -n "$full_stats" ]; then
        win="$(printf '%s' "$full_stats" | awk -F'|' 'BEGIN{max=-1} {t=$2+0; sz=$3+0; if (t>0 && sz/t>max) {max=sz/t; line=$0}} END{print line}')"
        best_full="${win%%|*}"
        best_full_short="$(printf '%s' "$win" | cut -d'|' -f4)"
    fi

    echo ""
    echo "================================================"
    echo -e " Итог автопрогона: ${green}OK ${n_ok}${plain}, ${yellow}жёлтых ${n_warn}${plain}, ${red}красных ${n_fail}${plain}"
    [ -n "$ok_list" ] && echo -e " Зелёные стратегии${goal_list}: ${green}${ok_list}${plain}"
    if [ -n "$full_list" ] && [ "$full_list" != "$ok_list" ]; then
        echo -e " Полные (TLS 1.2 и 1.3): ${green}${full_list}${plain}"
    fi
    [ -n "$warn_list" ] && echo -e " Жёлтые стратегии: ${yellow}${warn_list}${plain}"
    if [ -n "$ok6_list" ]; then
        echo -e " Зелёные (IPv6): ${green}${ok6_list}${plain}"
    elif [ "$v6_used" = 1 ]; then
        echo -e " ${yellow}IPv6 не прошёл ни одной стратегией — цель недоступна и по v6 (или у доменов нет AAAA-записей).${plain}"
    fi
    [ "$n_unknown" = 0 ] || echo " Media UNKNOWN: $n_unknown (не участвуют в выборе победителя)."
    if [ -n "$best" ]; then
        if [ "$best_from_warn" = "1" ]; then
            echo -e " Лучшая из жёлтых (зелёных нет): ${yellow}${best}${plain} (${best_short})"
        else
            echo -e " Лучшая (самая быстрая из зелёных): ${Fgreen}${best}${plain} (${best_short})"
        fi
    else
        echo -e " ${red}Рабочих стратегий не найдено.${plain}"
        # YouTube весь красный — дело не в стратегиях: советуем перезагрузить
        # роутер (просьба автора; только для цели YouTube)
        case "$test_url" in
            *youtube.com*)
                if [ "$n_ok" = "0" ] && [ "$n_warn" = "0" ] && [ "$n_fail" -gt 0 ]; then
                    z2r_youtube_reboot_advice
                fi
                ;;
        esac
    fi
    if [ -n "$best_full" ] && [ "$best_full" != "$best" ]; then
        echo -e " Самая быстрая полная (TLS 1.2 и 1.3): ${Fgreen}${best_full}${plain} (${best_full_short})"
    fi
    # Нужная версия TLS не прошла ни одной стратегией — это свойство сайта
    # или блокировки, стратегии тут не помогут; подсказываем, что делать.
    # Зелёные через v6 снимают сам вопрос — подсказки не нужны.
    if [ -z "$ok6_list" ] && [ "$n_a12" = "0" ] && { [ "$tls_pref" = "both" ] || [ "$tls_pref" = "12" ]; }; then
        echo -e " ${yellow}TLS 1.2 не прошёл ни одной стратегией: сайт или блокировка его не пускает.${plain}"
        if [ "$tls_pref" = "both" ]; then
            echo -e " ${yellow}Если TLS 1.2 не нужен, перезапустите автопрогон с целью TLS 1.3.${plain}"
        fi
    fi
    if [ -z "$ok6_list" ] && [ "$n_a13" = "0" ] && { [ "$tls_pref" = "both" ] || [ "$tls_pref" = "13" ]; }; then
        echo -e " ${yellow}TLS 1.3 не прошёл ни одной стратегией: сайт или блокировка его не пускает.${plain}"
        if [ "$tls_pref" = "both" ]; then
            echo -e " ${yellow}Если TLS 1.3 не нужен, перезапустите автопрогон с целью TLS 1.2.${plain}"
        fi
    fi
    echo "================================================"

    local answer
    if [ -n "$best" ]; then
        read -re -p "Enter - сохранить ${best}, номер - сохранить другую, 0 - вернуть как было: " answer || answer="0"
    else
        read -re -p "0 или Enter - вернуть как было: " answer || answer="0"
    fi

    if [ "$kind" = "domain" ]; then
        if [ -n "$answer" ] && [ "$answer" != "0" ] && printf '%s' "$answer" | grep -Eq '^[0-9]+$' \
            && [ "$answer" -ge 1 ] && [ "$answer" -le "$max" ]; then
            orch_locked_set "$key" "tls" "$answer" || true
            echo "Стратегия ${answer} сохранена для домена ${key}."
            telemetry_notify
        elif [ -z "$answer" ] && [ -n "$best" ]; then
            orch_locked_set "$key" "tls" "$best" || true
            echo "Стратегия ${best} сохранена для домена ${key}."
            telemetry_notify
        else
            # auto/пусто = домен не имел лока: убираем лок, а не пишем 0.
            case "$prev_str" in
                ''|auto) orch_locked_clear "$key" "tls" ;;
                *) orch_locked_set "$key" "tls" "$prev_str" ;;
            esac
            echo "Изменения отменены, прежняя стратегия домена возвращена."
        fi
    else
        if [ -n "$answer" ] && [ "$answer" != "0" ] && printf '%s' "$answer" | grep -Eq '^[0-9]+$' \
            && [ "$answer" -ge 1 ] && [ "$answer" -le "$max" ]; then
            :
        elif [ -z "$answer" ] && [ -n "$best" ]; then
            answer="$best"
        else
            answer="0"
        fi
        if [ "$answer" != "0" ]; then
            local cfg old_udp_ports
            cfg="$(get_config_file)"
            old_udp_ports="$(config_get_var "$cfg" NFQWS2_PORTS_UDP)"
            if profile_state_set_and_apply "$key" "$proto_list" "$answer" "$cfg"; then
                [ "${_Z2R_GV_TRIAL:-0}" != 1 ] || completed=1
                echo "Стратегия ${answer} сохранена для профиля ${key}."
                profile_strategy_restart_if_needed "$key" "$cfg" "$old_udp_ports"
            else
                echo -e "${red}Не удалось сохранить стратегию ${answer} для профиля ${key}.${plain}"
            fi
            telemetry_notify
        else
            for p in $proto_list; do
                # auto/пусто = профиль не имел лока (работала стратегия по
                # умолчанию): убираем лок, а не пишем 0 — 0 выключал бы профиль.
                case "${prev_map[$p]}" in
                    ''|auto) orch_locked_clear "$key" "$p" ;;
                    *) orch_locked_set "$key" "$p" "${prev_map[$p]}" ;;
                esac
            done
            echo "Изменения отменены, прежние стратегии профиля возвращены."
        fi
    fi
    sni_pool_unpin 2>/dev/null || true
    return 0
}

get_orchestra_locks_info() {
    local output_var="${1:-}"
    # fallback для автономного вызова (CGI/WebUI не наследует палитру z2r.sh)
    [ -z "${gray:-}" ] && gray='\033[0;90m'

    local _pairs="1:tls|2:tls|3:tls|4:tls|5:udp|6:udp|7:udp|8:tls|9:http|10:udp"
    local orch_line
    if [ "${ORCH_ACTIVE_SCOPE:-default}" = default ]; then
      # Локи 8/9 (fallback) живут в locked.manual.tsv: строки обоих файлов
      # читаются одним потоком, первая совпавшая пара побеждает.
      orch_line="$(_orchestra_multi_state "$_pairs" "$ORCH_LOCK_FILE" "$ORCH_DIR/locked.manual.tsv")"
    else
      # Контекст mark'и (client scopes): показываем локи только этого клиента.
      orch_line="$(_orchestra_multi_state "$_pairs" "$(_orch_scope_lock_file "$ORCH_ACTIVE_SCOPE" 2>/dev/null || printf '%s\n' "$ORCH_LOCK_FILE")")"
    fi

    local o_vals
    IFS=$'\t' read -ra o_vals <<< "$orch_line"
    local labels=("YT_TLS" "GV_TLS" "RKN_TLS" "DS_TLS" "YT_QUIC_UDP" "VOICE_UDP" "GAMES_UDP" "FB_TLS" "FB_HTTP" "DNS_UDP")
    local state_vars=("STRATEGY_STATE_YT_TLS" "STRATEGY_STATE_GV_TLS" "STRATEGY_STATE_RKN_TLS" "STRATEGY_STATE_DS_TLS" "STRATEGY_STATE_YT_QUIC_UDP" "STRATEGY_STATE_VOICE_UDP" "STRATEGY_STATE_GAMES_UDP" "STRATEGY_STATE_FB_TLS" "STRATEGY_STATE_FB_HTTP" "STRATEGY_STATE_DNS_UDP")
    local i raw eff colored rendered=""
    for ((i = 0; i < ${#labels[@]}; i++)); do
        raw="${o_vals[i]:-auto}"
        case "$raw" in
            ""|auto)
                eff="auto"
                printf -v colored "%b" "${gray}def${plain}"
                ;;
            0|skip)
                eff="0"
                printf -v colored "%b" "${red}0${plain}"
                ;;
            *[!0-9]*|0*)
                eff="auto"
                printf -v colored "%b" "${gray}def${plain}"
                ;;
            *)
                eff="$raw"
                printf -v colored "%b" "${Fgreen}${eff}${plain}"
                ;;
        esac
        printf -v "${state_vars[i]}" "%s" "$eff"
        rendered="${rendered}${rendered:+ }${labels[i]}=${colored}"
    done

    if [ -n "$output_var" ]; then
        printf -v "$output_var" "%s" "$rendered"
    else
        printf "%s" "$rendered"
    fi
}

# Значения пар profile:proto из перечисленных lock-файлов, порядок пар
# сохраняется. Файлы читаются одним потоком: первая совпавшая строка
# побеждает (locked.tsv раньше locked.manual.tsv).
_orchestra_multi_state() {
    local pairs="$1" _f
    shift
    if [ "$#" -eq 0 ]; then
        printf 'auto\tauto\tauto\tauto\tauto\tauto\tauto\tauto\tauto\tauto\n'
        return 0
    fi
    {
        for _f in "$@"; do
            [ -n "$_f" ] && [ -f "$_f" ] && cat -- "$_f" 2>/dev/null
        done
    } | awk -v pairs="$pairs" '
        BEGIN {
            FS = "[ \t]+"
            n = split(pairs, P, "|")
            for (i = 1; i <= n; i++) {
                split(P[i], kv, ":")
                PR[i] = kv[1]; PROTO[i] = kv[2]
                R[i] = "auto"
            }
        }
        /^[[:space:]]*#/ || NF == 0 { next }
        {
            for (i = 1; i <= n; i++) {
                if (R[i] != "auto") continue
                if ($1 == PR[i] && $2 == PROTO[i] && NF >= 3) { R[i] = $3 }
                else if ($1 == PR[i] && NF == 2 && PROTO[i] == "tls") { R[i] = $2 }
            }
        }
        END {
            out = ""
            for (i = 1; i <= n; i++) out = out R[i] (i < n ? "\t" : "")
            print out
        }
    '
    return 0
}

# Нормализация введённого значения в чистый домен.
# Убирает пробелы, схему, userinfo, путь, порт и крайние точки.
z2r_normalize_domain() {
    local d="$1"
    d="${d#"${d%%[![:space:]]*}"}"
    d="${d%"${d##*[![:space:]]}"}"
    [ -z "$d" ] && return 1
    d="$(printf '%s' "$d" | sed 'y/ABCDEFGHIJKLMNOPQRSTUVWXYZ/abcdefghijklmnopqrstuvwxyz/')"
    d="${d#*://}"
    d="${d##*@}"
    d="${d%%/*}"
    d="${d%%:*}"
    d="${d#.}"
    d="${d%.}"
    [ -z "$d" ] && return 1
    case "$d" in *[!a-z0-9.-]*) return 1 ;; esac
    case "$d" in *[a-z0-9]*) : ;; *) return 1 ;; esac
    printf '%s\n' "$d"
}

# Путь и query сохраняются буквально; hostlist и локи получают только домен.
z2r_test_url_domain() {
    local host="${1#*://}"
    host="${host%%[/?#]*}"
    z2r_normalize_domain "$host"
}

z2r_normalize_test_url() {
    local url="$1" scheme authority host
    url="${url#"${url%%[![:space:]]*}"}"
    url="${url%"${url##*[![:space:]]}"}"
    case "$url" in ''|*[[:space:][:cntrl:]]*|*\\*) return 1 ;; esac
    case "$url" in
        *://*)
            scheme="$(printf '%s' "${url%%://*}" | tr 'A-Z' 'a-z')"
            case "$scheme" in http|https) ;; *) return 1 ;; esac
            url="$scheme://${url#*://}"
            ;;
        *) url="https://$url" ;;
    esac
    authority="${url#*://}"; authority="${authority%%[/?#]*}"
    printf '%s' "$authority" | grep -Eq '^[a-zA-Z0-9.-]+(:[0-9]+)?$' || return 1
    host="$(z2r_test_url_domain "$url")" || return 1
    [ -n "$host" ] || return 1
    printf '%s\n' "$url"
}

# Пути к доменным спискам, общие для CLI и WebUI.
custom_rkn_file() {
    printf '%s\n' "${ZATOR_ROOT:-/opt/zator}/extra_strats/TCP_Custom.txt"
}

netrogat_file() {
    echo "/opt/zator/lists/netrogat.txt"
}

netrogat_substring_file() {
    echo "/opt/zator/lists/netrogat_substrings.txt"
}

rkn_substring_file() {
    echo "/opt/zator/extra_strats/TCP_RKN_domains_by_substring.txt"
}

domain_list_prepare() {
    local file="$1"
    mkdir -p "$(dirname "$file")"
    touch "$file" 2>/dev/null || true
    sed -i '/^[[:space:]]*$/d' "$file" 2>/dev/null || true
}

domain_list_remove() {
    local file="$1" domain="$2" tmp
    [ -n "$domain" ] || return 1
    [ -f "$file" ] || return 0
    tmp="${file}.tmp.$$"
    grep -Fxv -- "$domain" "$file" > "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$file" 2>/dev/null || true
    sed -i '/^[[:space:]]*$/d' "$file" 2>/dev/null || true
}

domain_list_add() {
    local file="$1" domain="$2" label="$3" item_name="${4:-Домен}"
    local quiet="${5:-0}" result_var="${6:-}" result="added"
    [ -n "$domain" ] || return 1
    domain_list_prepare "$file"
    if grep -Fixq "$domain" "$file" 2>/dev/null; then
        result="duplicate"
        [ -n "$result_var" ] && printf -v "$result_var" '%s' "$result"
        [ "$quiet" = "1" ] || echo -e "$item_name ${yellow}$domain${plain} уже есть в $label."
        return 0
    fi
    printf '%s\n' "$domain" >> "$file"
    [ -n "$result_var" ] && printf -v "$result_var" '%s' "$result"

    [ "$quiet" = "1" ] && return 0

    local action="добавлен"
    [ "$item_name" = "Подстрока" ] && action="добавлена"

    echo -e "$item_name ${yellow}$domain${plain} $action в $label."
}

domain_list_read() {
    local file="$1" line
    domains=()
    while IFS= read -r line; do
        if [ -n "$line" ] && ! printf "%s" "$line" | grep -Eq '^[[:space:]]*#'; then
            domains+=("$line")
        fi
    done < "$file"
}

_domain_list_manage_draw() {
  echo -e "${cyan}--- $title ---${plain}"
  echo ""

  echo -e "${yellow}$list_text${plain}"
  echo ""
  i=1
  for d in "${domains[@]}"; do
      if [ "$with_strategy" = "1" ]; then
          strat="$(orch_locked_get "$d" "tls")"
          if printf "%s" "$strat" | grep -Eq '^[0-9]+$' && [ "$strat" -gt 0 ]; then
              printf "  ${Fcyan}%s.${plain} ${green}%s${plain} [стратегия ${Fcyan}%s${plain}]\n" "$i" "$d" "$strat"
          else
              printf "  ${Fcyan}%s.${plain} ${green}%s${plain} [${yellow}Стратегии RKN${plain}]\n" "$i" "$d"
          fi
      else
          printf "  ${Fcyan}%s.${plain} ${green}%s${plain}\n" "$i" "$d"
      fi
      i=$((i+1))
  done
  echo ""
  echo -e "Введите номер ${item_genitive} для удаления, ${Fyellow}0${plain} - назад."
  if [ "${Z2R_TUI_MODE:-0}" = 1 ]; then submenu_item "0" "Назад"; fi
}

domain_list_manage() {
    local file="$1" title="$2" empty_text="$3" list_text="$4" remove_message="$5" with_strategy="$6"
    local item_genitive="${7:-домена}"    # для фразы "Введите номер ..."
    local item_accusative="${8:-домен}"   # для фразы "Удалить ..."

    local choice confirm i target strat
    local domains=()

    domain_list_prepare "$file"
    while true; do
        [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
        domain_list_read "$file"
        if [ "${#domains[@]}" -eq 0 ]; then
            echo -e "${cyan}--- $title ---${plain}"
            echo ""
            echo -e "${yellow}$empty_text${plain}"
            echo ""
            pause_enter
            return 0
        fi

        ui_menu_read "$title" _domain_list_manage_draw "${choice:-}"
        choice=$MENU_ANSWER

        case "$choice" in
            "0"|"")
                return 0
                ;;
            *[!0-9]*)
                echo -e "${red}Некорректный ввод.${plain}"
                sleep 1
                ;;
            *)
                if [ "$choice" -lt 1 ] || [ "$choice" -gt "${#domains[@]}" ]; then
                    echo -e "${red}Номер вне диапазона.${plain}"
                    sleep 1
                    continue
                fi
                target="${domains[$((choice-1))]}"
                # Используем подставленную форму слова
                echo -e "${yellow}Удалить ${item_accusative} $target?${plain}"
                echo "1 - да, удалить"
                echo "0 - отмена"
                read -re -p "Ваш выбор: " confirm || confirm=""
                if [ "$confirm" = "1" ]; then
                    domain_list_remove "$file" "$target"
                    [ "$with_strategy" = "1" ] && {
                        orch_locked_clear "$target" "tls"
                        orch_locked_clear "$target" "http" || true
                        orch_locked_clear "$target" "udp" || true
                    }
                    echo -e "${green}$remove_message${plain}"
                    pause_enter
                else
                    echo "Отменено."
                    sleep 1
                fi
                ;;
        esac
    done
}

custom_rkn_remove_domain() {
    local domain="$1"
    domain_list_remove "$(custom_rkn_file)" "$domain" || return 1
    # Домен мог получить стратегию в любом client-scope — вычищаем отовсюду.
    orch_locked_clear_everywhere "$domain" "tls"
    orch_locked_clear_everywhere "$domain" "http"
    orch_locked_clear_everywhere "$domain" "udp"
}

# Самолечение списка: домены, дожившие в locked.tsv (default scope), но
# отсутствующие в TCP_Custom.txt, возвращаются в список с сохранением порядка.
# Старые обновления затирали TCP_Custom.txt пустым Custom.txt из репозитория,
# при этом лок-файл не деплоился и домены в ней переживали. Печатает число
# восстановленных доменов (0, если добавлять нечего).
custom_rkn_restore_from_locks() {
    local custom_file lock_file domain added=0
    custom_file="$(custom_rkn_file)"
    lock_file="${ORCH_LOCK_FILE:-${ORCH_DIR:-/opt/zator/extra_strats/cache/orchestra}/locked.tsv}"
    [ -f "$lock_file" ] || { printf '0\n'; return 0; }
    domain_list_prepare "$custom_file"
    # Доменная строка лока: $1 не число (профили 1..N) и не mark:* (клиентские
    # скоупы), содержит букву и не является IP-адресом.
    while IFS= read -r domain; do
        [ -n "$domain" ] || continue
        grep -Fixq -- "$domain" "$custom_file" 2>/dev/null && continue
        printf '%s\n' "$domain" >> "$custom_file"
        added=$((added+1))
    done <<EOF
$(awk -F '\t' '
    NF >= 2 && $1 !~ /^mark:/ && $1 !~ /^[0-9]+$/ && $1 !~ /^[0-9.]+$/ && $1 ~ /[A-Za-z]/ {print tolower($1)}
' "$lock_file" | sort -u)
EOF
    printf '%s\n' "$added"
    return 0
}

# Переименование записи в любом списке доменов/подстрок с сохранением позиции
# строки. Возвращает: 0 - успех, 2 - записи нет в списке, 1 - ошибка записи.
domain_list_rename() {
    local file="$1" old="$2" new="$3" tmp
    domain_list_prepare "$file"
    grep -Fxq -- "$old" "$file" 2>/dev/null || return 2
    tmp="${file}.rename.$$"
    awk -v old="$old" -v new="$new" '$0 == old {print new; next} {print}' "$file" > "$tmp" \
        && mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
    return 0
}

# Переименование домена в TCP_Custom.txt с переносом локов во всех
# client-scope (общий случай без локов — domain_list_rename).
# Возвращает: 0 - успех, 2 - старого домена нет в списке, 1 - ошибка записи.
custom_rkn_rename_domain() {
    domain_list_rename "$(custom_rkn_file)" "$1" "$2" || return $?
    orch_locked_rename_everywhere "$1" "$2" || return 1
    return 0
}

custom_rkn_add_domain() {
    domain_list_add "$(custom_rkn_file)" "$1" "TCP_Custom"
}

manage_custom_rkn_domain() {
    local user_domain="" test_url="" custom_file="" mode="" strategy_num=""
    local max_strat="" current_strat="" prev_strat="" answer=""
    local only_add=0
    local need_mode_prompt=1
    local existing_strat=""

    user_domain="${1:-}"
    if [ -z "$user_domain" ]; then
        read -re -p "Введите домен для добавления в TCP_Custom (RKN-обработка, например example.com): " user_domain || user_domain=""
    fi
    if [ -z "$user_domain" ]; then
        echo "Ввод пустой, ничего не добавлено."
        pause_enter
        return 0
    fi

    test_url="$(z2r_normalize_test_url "$user_domain")" || test_url=""
    if [ -z "$test_url" ] || ! user_domain="$(z2r_test_url_domain "$test_url")"; then
        echo -e "${red}Не удалось распознать домен из ввода.${plain}"
        echo -e "Укажите домен или ссылку, например: example.com или https://www.youtube.com/watch?v=..."
        pause_enter
        return 0
    fi

    custom_file="$(custom_rkn_file)"
    domain_list_prepare "$custom_file"

    # Проверка: существует ли уже домен и есть ли для него подобранная стратегия.
    if grep -Fxq "$user_domain" "$custom_file" 2>/dev/null; then
        existing_strat="$(orch_locked_get "$user_domain" "tls")"
        if printf "%s" "$existing_strat" | grep -Eq '^[0-9]+$' && [ "$existing_strat" -gt 0 ]; then
            echo -e "${yellow}Домен $user_domain уже есть в TCP_Custom, для него подобрана стратегия ${existing_strat}.${plain}"
            echo "1 - подобрать новую стратегию"
            echo "2 - удалить домен и заново добавить (без подбора стратегии)"
            echo "0 - отменить и оставить всё как есть"
            read -re -p "Ваш выбор: " mode || mode=""
            case "$mode" in
                "1")
                    echo -e "${green}Домен $user_domain оставлен в TCP_Custom, запускаю подбор новой стратегии.${plain}"
                    only_add=0
                    need_mode_prompt=0
                    ;;
                "2")
                    custom_rkn_remove_domain "$user_domain"
                    echo -e "${green}Домен $user_domain удалён, добавляю заново.${plain}"
                    only_add=1
                    need_mode_prompt=0
                    ;;
                *)
                    echo "Отменено. Всё оставлено как есть."
                    pause_enter
                    return 0
                    ;;
            esac
        else
            echo -e "${yellow}Домен $user_domain уже есть в TCP_Custom, общие стратегии RKN.${plain}"
            # Падаем в обычный выбор режима: добавление будет no-op, но можно подобрать стратегию.
        fi
    fi

    if [ "$need_mode_prompt" -eq 1 ]; then
        echo "1 - только добавить домен в список TCP_Custom"
        echo "2 - добавить и подобрать стратегию для этого домена"
        echo "0 - отмена"
        read -re -p "Ваш выбор: " mode || mode=""

        case "$mode" in
            "1")
                only_add=1
                ;;
            "2")
                ;;
            "0"|"")
                echo "Отменено."
                pause_enter
                return 0
                ;;
            *)
                echo "Отменено."
                pause_enter
                return 0
                ;;
        esac
    fi

    custom_rkn_add_domain "$user_domain"

    if [ "$only_add" -eq 1 ]; then
        pause_enter
        return 0
    fi

    # Домен попадает в лист глобально (обрабатывается у всех), а подобранная
    # стратегия закрепляется за конкретным клиентом: при включённых Client
    # scopes спрашиваем марку, остальное — как раньше (default).
    # local + динамический скоп bash: все вложенные вызовы (подбор,
    # автопрогон, восстановление) видят этот ORCH_ACTIVE_SCOPE, а после
    # выхода из функции глобальное значение не меняется.
    local ORCH_ACTIVE_SCOPE="default"
    if type client_scope_mode_text >/dev/null 2>&1 \
      && [ "$(client_scope_mode_text)" = "включен" ] \
      && type client_scopes_ask_scope_for_strategies >/dev/null 2>&1; then
        echo "Стратегия закрепляется за клиентом (Client scopes включены)."
        if client_scopes_ask_scope_for_strategies; then
            ORCH_ACTIVE_SCOPE="$CLIENT_SCOPE_ASK_RESULT"
        else
            echo -e "${yellow}Подбор отменён. Домен $user_domain остался в TCP_Custom (удалить можно в п.4).${plain}"
            pause_enter
            return 0
        fi
        if [ "$ORCH_ACTIVE_SCOPE" != default ]; then
            echo -e "${yellow}Подбор и сохранение стратегии — для клиента ${ORCH_ACTIVE_SCOPE}.${plain}"
        fi
    fi

    max_strat="$(orch_max_strategy_for_profile 3)"
    if [ -z "$max_strat" ] || [ "$max_strat" -le 0 ]; then
        max_strat=19
    fi

    current_strat="$(orch_locked_get "$user_domain" "tls")"
    if ! printf "%s" "$current_strat" | grep -Eq '^[0-9]+$' || [ "$current_strat" -le 0 ]; then
        current_strat=1
    fi
    # Прежняя стратегия — в контексте выбранного клиента; подмешивать
    # default-значение нельзя (это другой scope).
    prev_strat="$(orch_locked_get "$user_domain" "tls")"
    if ! printf "%s" "$prev_strat" | grep -Eq '^[0-9]+$' || [ "$prev_strat" -le 0 ]; then
        prev_strat=""
    fi

    read -re -p "Введите номер стратегии для старта (Enter - текущая $current_strat, A - автопрогон всех): " strategy_num || strategy_num=""
    case "$strategy_num" in
        a|A|а|А)
            orch_run_auto_sweep "domain" "$user_domain" "tls" "$test_url" 1 "$max_strat"
            return 0
            ;;
    esac
    if [ -z "$strategy_num" ]; then
        strategy_num="$current_strat"
    fi
    if ! ui_is_number_in_range "$strategy_num" 1 "$max_strat"; then
        echo "Некорректный номер стратегии или вне диапазона. Начинаем с 1."
        strategy_num=1
    fi

    for ((s=strategy_num; s<=max_strat; s++)); do
        orch_locked_set "$user_domain" "tls" "$s" || true

        echo -e "Стратегия $s применена для домена ${cyan}${user_domain}${plain}"
        echo -e "${yellow}Запускается проверка, пожалуйста подождите:${plain}"
        check_access "$test_url"

        # Ctrl+C в read возвращает не-ноль: считаем отменой (локи восстанавливаются ниже).
        if ! read -re -p "1 - сохранить, 0 - отмена, Enter - далее: " answer; then
            echo
            answer="0"
        fi
        if [ "$answer" = "1" ]; then
            if [ "$ORCH_ACTIVE_SCOPE" != default ]; then
                echo "Стратегия $s сохранена для $user_domain (клиент $ORCH_ACTIVE_SCOPE)."
            else
                echo "Стратегия $s сохранена для $user_domain."
            fi
            telemetry_notify
            pause_enter
            return 0
        elif [ "$answer" = "0" ]; then
            break
        fi
    done

    if printf "%s" "$prev_strat" | grep -Eq '^[0-9]+$' && [ "$prev_strat" -gt 0 ]; then
        orch_locked_set "$user_domain" "tls" "$prev_strat"
    else
        orch_locked_clear "$user_domain" "tls"
    fi
    echo "Изменения по стратегии для домена отменены."
    pause_enter
}

manage_custom_rkn_list() {
    domain_list_manage "$(custom_rkn_file)" \
        "TCP_Custom: домены и стратегии" \
        "Список TCP_Custom пуст. Домены добавляются через пункт 6-3." \
        "Домены в TCP_Custom и подобранные стратегии:" \
        "Домен удалён из TCP_Custom и locked.tsv." \
        1
}

netrogat_add_domain() {
    local user_domain="" clean_domain="" net_file
    net_file="$(netrogat_file)"
    domain_list_prepare "$net_file"

    read -re -p "Введите домен, который добавить в исключения (например, mydomain.com): " user_domain || user_domain=""
    if [ -z "$user_domain" ]; then
        echo "Ввод пустой, ничего не добавлено"
        pause_enter
        return 0
    fi

    if clean_domain="$(z2r_normalize_domain "$user_domain")"; then
        domain_list_add "$net_file" "$clean_domain" "исключениях (netrogat.txt)"
    else
        echo -e "${red}Не удалось распознать домен из ввода:${plain} ${yellow}$user_domain${plain}"
        echo -e "Укажите домен или ссылку, например: example.com или https://www.youtube.com/watch?v=..."
    fi
    pause_enter
}

manage_netrogat_list() {
    domain_list_manage "$(netrogat_file)" \
        "netrogat.txt: домены-исключения" \
        "Список netrogat.txt пуст." \
        "Домены в netrogat.txt (лист исключений):" \
        "Домен удалён из netrogat.txt." \
        0
}

netrogat_substring_warn_old_config() {
    local cfg
    cfg="$(get_config_file 2>/dev/null)" || return 0
    [ -n "$cfg" ] || return 0
    grep -q "exclude_substrings=" "$cfg" 2>/dev/null && return 0
    echo -e "${yellow}Внимание: текущий config не содержит exclude_substrings.${plain}"
    echo -e "Подстроки исключений начнут действовать после обновления конфига (пункт 5 главного меню)."
    return 1
}

netrogat_substring_add_line() {
    local file line
    file="$(netrogat_substring_file)"

    clear -x
    netrogat_substring_warn_old_config || true
    echo ""
    echo -e "${cyan}--- Исключения по части имени ---${plain}"
    echo "Добавьте часть имени домена, и все домены с таким текстом будут исключены из обработки."
    echo "Аналог netrogat.txt, но работает по части имени, а не по полному домену."
    echo "Например, если добавить bank, исключены будут: sber-bank.ru, banki.ru"
    echo "и другие домены, в названии которых есть bank."
    echo ""
    read -re -p "Введите подстроку для исключения: " line || line=""
    if [ -z "$line" ]; then
        echo "Отменено."
        pause_enter
        return 0
    fi

    domain_list_add "$file" "$line" "список подстрок исключений (netrogat_substrings.txt)" "Подстрока"
    pause_enter
}

netrogat_substring_manage_lines() {
    netrogat_substring_warn_old_config || pause_enter
    domain_list_manage "$(netrogat_substring_file)" \
        "Управление строками netrogat_substrings" \
        "Файл пуст. Добавьте подстроки через соответствующий пункт меню." \
        "Текущие подстроки исключений в файле:" \
        "Подстрока успешно удалена." \
        0 \
        "подстроки" \
        "подстроку"
}

rkn_substring_add_line() {
    local file line
    file="$(rkn_substring_file)"

    if [ ! -f "$file" ]; then
        echo -e "${red}Файл $file не найден.${plain}"
        echo -e "${yellow}Обновите конфиг через пункт 5 главного меню.${plain}"
        pause_enter
        return 1
    fi

    clear -x
    echo -e "${cyan}--- Домены по части имени ---${plain}"
    echo "Добавьте часть имени домена, и все домены с таким текстом будут обрабатываться стратегией РКН."
    echo "Например, если добавить cdn, стратегия РКН будет применяться к:"
    echo "cdn-1.mysite.com, mycdn.com и другим доменам, в названии которых есть cdn."
    echo "Примеры корректного ввода: cdn, media, static, assets"
    echo "Примеры некорректного ввода: rkn.ru, youtube.com и т.д., где содержатся домены"
    echo ""

    read -re -p "Введите подстроку для добавления: " line || line=""

    if [ -z "$line" ]; then
        echo "Отменено."
        pause_enter
        return 0
    fi

    domain_list_add "$file" "$line" "список подстрок РКН" "Подстрока"
    pause_enter
}

rkn_substring_manage_lines() {
    local file
    file="$(rkn_substring_file)"

    if [ ! -f "$file" ]; then
        echo -e "${red}Файл $file не найден.${plain}"
        pause_enter
        return 1
    fi

    domain_list_manage "$file" \
        "Управление строками TCP_RKN_domains_by_substring" \
        "Файл пуст. Добавьте подстроки через соответствующий пункт меню." \
        "Текущие подстроки в файле:" \
        "Подстрока успешно удалена." \
        0 \
        "подстроки" \
        "подстроку"
}

Strats_Tryer() {
  local mode_domain="$1"

  case "$mode_domain" in
    "1")
      orch_profile_try "5" "Профиль 5: UDP 443 (QUIC)" "udp" ""
      ;;
    "2")
      orch_profile_try "1" "Профиль 1: TCP 443 (YouTube)" "tls http" "https://www.youtube.com/"
      ;;
    "3")
      orch_profile_try "2" "Профиль 2: TCP 443 (Googlevideo)" "tls" "https://$(get_yt_cluster_domain)"
      ;;
    "4")
      if rkn_trial_domain_pick; then
        orch_profile_try "3" "Профиль 3: TCP 443 (RKN)" "tls" "$RKN_TRIAL_URL"
      fi
      ;;
    *)
      manage_custom_rkn_domain "$mode_domain"
      ;;
  esac
}

# --- домен проверки для подбора профиля 3 (RKN) -----------------------------
# Enter — базовый meduza.io; свой домен проверяется по РКН-спискам
# (TCP_RKN_list.txt + TCP_Custom.txt; hostlist-семантика рантайма: сам домен
# или родительский суффикс). Отсутствующего предлагаем добавить в
# TCP_Custom.txt — тот же путь, что у суперавтопрогона. Результат —
# в RKN_TRIAL_DOMAIN и полный URL в RKN_TRIAL_URL, rc!=0 = отмена подбора.

RKN_TRIAL_DOMAIN_DEFAULT="meduza.io"

rkn_list_has_domain() {
    local domain="$1" f
    for f in "${ZATOR_ROOT:-/opt/zator}/extra_strats/TCP_RKN_list.txt" \
             "${ZATOR_ROOT:-/opt/zator}/extra_strats/TCP_Custom.txt"; do
        [ -f "$f" ] || continue
        if awk -v d="$domain" '
            {
                line = $0
                sub(/\r$/, "", line)
                gsub(/^[[:space:]]+/, "", line)
                gsub(/[[:space:]]+$/, "", line)
                if (line == "" || line ~ /^#/) next
                if (line == d) { found = 1; exit }
                dot = "." line
                if (length(d) > length(dot) && substr(d, length(d) - length(dot) + 1) == dot) { found = 1; exit }
            }
            END { exit !found }
        ' "$f" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

rkn_trial_domain_pick() {
    local ans="" add_ans="" url=""
    clear -x
    echo -e "${cyan}--- Домен проверки профиля 3 (RKN) ---${plain}"
    echo -e "Enter — ${RKN_TRIAL_DOMAIN_DEFAULT} (базовый), свой домен или ссылка"
    echo -e "Путь и параметры ссылки сохраняются для проверки загрузки; 0 — отмена."
    echo -e "Свой домен должен быть в РКН-списках; если его там нет — предложу добавить в TCP_Custom.txt."
    read -re -p "Домен: " ans || ans=""
    if [ "$ans" = "0" ]; then
        echo "Отменено."
        return 1
    fi
    if [ -z "$ans" ]; then
        RKN_TRIAL_DOMAIN="$RKN_TRIAL_DOMAIN_DEFAULT"
        RKN_TRIAL_URL="https://${RKN_TRIAL_DOMAIN_DEFAULT}"
        return 0
    fi
    url="$(z2r_normalize_test_url "$ans" 2>/dev/null)" && ans="$(z2r_test_url_domain "$url")" || {
        echo -e "${red}Не удалось распознать домен. Пример: example.com или https://site.ru/path${plain}"
        pause_enter
        return 1
    }
    if rkn_list_has_domain "$ans"; then
        echo -e "${green}Домен ${ans} найден в РКН-списках.${plain}"
        RKN_TRIAL_DOMAIN="$ans"
        RKN_TRIAL_URL="$url"
        return 0
    fi
    echo -e "${yellow}Домена ${ans} нет в РКН-списках — профиль 3 не будет его обрабатывать.${plain}"
    read -re -p "Добавить в TCP_Custom.txt и продолжить? (1 - да, 0/Enter - отмена): " add_ans || add_ans=""
    if [ "$add_ans" = "1" ]; then
        domain_list_add "$(custom_rkn_file)" "$ans" "РКН-список (TCP_Custom.txt)" "Домен"
        RKN_TRIAL_DOMAIN="$ans"
        RKN_TRIAL_URL="$url"
        return 0
    fi
    echo "Отменено."
    return 1
}
