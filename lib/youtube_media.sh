#!/bin/sh
# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# Необязательный resolver/probe. URL живут только в приватном tmpfs вне архива sweep.
Z2R_MEDIA_DEFAULT_VIDEO_ID=BPk1uJ4txPc

# Только известные YouTube URL; никакие страницы по пользовательскому адресу не загружаются.
z2r_media_video_id() {
    local value="$1" host path query part id=""
    case "$value" in
        https://*|http://*)
            path=${value#*://}; host=${path%%/*}; path=${path#*/}
            case "$host" in
                youtu.be|www.youtu.be) id=${path%%[/?#]*} ;;
                youtube.com|www.youtube.com|m.youtube.com|music.youtube.com)
                    case "$path" in
                        shorts/*|embed/*|live/*) id=${path#*/}; id=${id%%[/?#]*} ;;
                        watch\?*)
                            query=${path#*\?}; query=${query%%#*}
                            while [ -n "$query" ]; do
                                part=${query%%&*}
                                case "$query" in *'&'*) query=${query#*&} ;; *) query="" ;; esac
                                case "$part" in v=*) [ -z "$id" ] || return 1; id=${part#v=} ;; esac
                            done ;;
                    esac ;;
                *) return 1 ;;
            esac ;;
        *) id=$value ;;
    esac
    case "$id" in ''|*[!a-zA-Z0-9_-]*) return 1 ;; esac
    [ "${#id}" = 11 ] || return 1
    printf '%s\n' "$id"
}

# Как остальные диалоги меню: stdout — только ответ, сообщения — stderr.
z2r_media_ask_video() {
    local answer id default="${Z2R_MEDIA_VIDEO_ID:-$Z2R_MEDIA_DEFAULT_VIDEO_ID}"
    while :; do
        printf 'Видео для Googlevideo: URL или ID (Enter — %s, 0 — отмена): ' "$default" >&2
        IFS= read -r answer || return 1
        case "$answer" in 0) return 1 ;; '') answer=$default ;; esac
        if id=$(z2r_media_video_id "$answer"); then printf '%s\n' "$id"; return 0; fi
        # Готовая подписанная ссылка googlevideo: пропустить резолвер.
        if z2r_media_url_valid "$answer"; then printf '%s\n' "$answer"; return 0; fi
        echo 'Неверный YouTube URL, video ID или googlevideo-ссылка. Повторите ввод.' >&2
    done
}

z2r_media_ua() {
    printf '%s' 'com.google.visionos.youtube/1.04(RealityDevice17,1; U; CPU visionOS 26_6_0 like Mac OS X; US)'
}

z2r_media_status() {
    printf '%s\n' "$1" > "$2/status"
}

# Человекочитаемый вердикт состояния резолвера (bare state из status).
z2r_media_state_hint() {
    case "$1" in
        auth_required) printf '%s' 'YouTube требует авторизацию: бот-проверка вашего IP (LOGIN_REQUIRED). Стратегии тут не при чём — API не выдал ссылки, медиазагрузка не подтверждена' ;;
        po_token_required) printf '%s' 'YouTube требует PO-токен для этого клиента — API не выдал ссылки' ;;
        rate_limited) printf '%s' 'YouTube ограничил частоту запросов (429) — повторите позже' ;;
        innertube_denied) printf '%s' 'YouTube отказал API-запросу (403) — IP или клиент под фильтром' ;;
        network_error) printf '%s' 'YouTube API не отвечает (сеть/DNS)' ;;
        *) printf '%s' "Media UNKNOWN ($1)" ;;
    esac
}

# Причина из player.json (playabilityStatus.reason) — различает бот-проверку
# («sign in to confirm you're not a bot») и возрастное видео («confirm your
# age»). Отдельный файл status.reason: media-status суперсвипа читается awk'ом
# по первому слову, причина туда не попадает.
z2r_media_reason() {
    local dir="$1" r="" parser
    parser=$(z2r_media_parser) || return 0
    case "$parser" in
        jq) r=$(jq -er '.playabilityStatus.reason | select(type=="string")' "$dir/player.json" 2>/dev/null) ;;
        jsonfilter) r=$(jsonfilter -q -i "$dir/player.json" -e '@.playabilityStatus.reason' 2>/dev/null) ;;
        *) return 0 ;;
    esac
    printf '%s' "$r" | tr -d '\n\r\t|' | cut -c1-160
}

# jsonfilter штатно доступен в OpenWrt; jq нужен только при его отсутствии.
z2r_media_parser() {
    if command -v jsonfilter >/dev/null 2>&1; then printf 'jsonfilter\n'
    elif command -v jq >/dev/null 2>&1; then printf 'jq\n'
    else return 1; fi
}

z2r_media_install_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    echo 'Media probe: jq отсутствует, пробую установить пакет jq.' >&2
    if command -v opkg >/dev/null 2>&1; then
        opkg install jq >&2 || { opkg update >&2 && opkg install jq >&2; } || :
    elif command -v apk >/dev/null 2>&1; then
        apk add jq >&2 || :
    elif command -v apt-get >/dev/null 2>&1; then
        apt-get install -y jq >&2 || { apt-get update >&2 && apt-get install -y jq >&2; } || :
    fi
    command -v jq >/dev/null 2>&1 && return 0
    echo 'Media probe: установить jq не удалось; медиапроверка недоступна.' >&2
    return 1
}

# Только установщик/обновление вызывают этот диалог с живого терминала.
z2r_media_ask_jq() {
    z2r_media_parser >/dev/null 2>&1 && return 0
    local answer
    printf 'Установить jq для проверки настоящих медиаданных YouTube? 1 — да, Enter — нет: ' >&2
    IFS= read -r answer || answer=""
    if [ "$answer" = 1 ]; then
        z2r_media_install_jq || :
    else
        echo 'Установка jq пропущена. Без него используется плюшевый TLS/CDN-тест.' >&2
    fi
    return 0
}

# Старый deploy.sh уже работает в памяти при обновлении: новый CLI завершает setup.
z2r_media_offer_jq() {
    [ -t 0 ] || return 0
    z2r_media_parser >/dev/null 2>&1 && return 0
    local cache="${ZATOR_ROOT:-/opt/zator}/extra_strats/cache" version answered
    version=$(sed -n 's/^ZATOR_SHA="\([^"]*\)"$/\1/p' "$cache/deploy/version.env" 2>/dev/null) || version=""
    version=${version:-legacy}
    answered=""
    [ ! -f "$cache/jq-offer" ] || IFS= read -r answered < "$cache/jq-offer" || true
    [ "$answered" != "$version" ] || return 0
    z2r_media_ask_jq
    mkdir -p "$cache" && printf '%s\n' "$version" > "$cache/jq-offer" || true
}

z2r_media_url_valid() {
    local url="$1" authority
    case "$url" in https://*.googlevideo.com/videoplayback\?*) ;; *) return 1 ;; esac
    case "$url" in *[![:print:]]*|*\"*|*\\*) return 1 ;; esac
    authority=${url#https://}; authority=${authority%%/*}
    case "$authority" in *[!a-zA-Z0-9.-]*|.*|*..*) return 1 ;; esac
    case "$authority" in *.googlevideo.com) ;; *) return 1 ;; esac
    case "$url" in "https://$authority/videoplayback?"*) ;; *) return 1 ;; esac
    case "&${url#*\?}" in *'&sig='*|*'&signature='*) ;; *) return 1 ;; esac
}

# Старый curl не ограничивает chunked-ответы; FIFO не хранит медиаданные в tmpfs.
_z2r_media_curl() (
    trap - EXIT
    local dir="$1" limit="$2" output="$3" fifo reader="" child="" wakeup="" rc=0 read_rc=0 task
    shift 3
    if [ ! -f "$dir/curl-stream-limit" ]; then exec curl "$@" -o "$output"; fi
    fifo="$dir/body.fifo"
    trap '{ [ -z "$child" ] || { kill "$child" 2>/dev/null || :; wait "$child" 2>/dev/null || :; }
        for task in "$reader" "$wakeup"; do
        [ -z "$task" ] || { kill -KILL "$task" 2>/dev/null || :; wait "$task" 2>/dev/null || :; }
        done; rm -f "$fifo"; } 2>/dev/null' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    mkfifo "$fifo" || return 1
    ( trap - EXIT INT TERM HUP; exec head -c "$((limit + 1))" < "$fifo" > "$output" ) &
    reader=$!
    curl "$@" -o "$fifo" &
    child=$!
    wait "$child" || rc=$?
    child=""
    # При DNS/пустом ответе curl мог вообще не открыть FIFO; разбудить читателя.
    ( trap - EXIT INT TERM HUP; : > "$fifo" ) &
    wakeup=$!
    wait "$reader" || read_rc=$?
    reader=""
    # Не дать helper при раннем сигнале выполнить унаследованный EXIT cleanup.
    kill -KILL "$wakeup" 2>/dev/null || :; wait "$wakeup" 2>/dev/null || :
    wakeup=""
    [ "$read_rc" = 0 ] || return 23
    if [ "$output" != /dev/null ] && [ "$(wc -c < "$output")" -gt "$limit" ]; then return 63; fi
    return "$rc"
)

# curl без пользовательского .curlrc, proxy/cookies и повторов. Никаких Player JS.
# Единый путь к файлу кук YouTube (меню п.24 и z2r_media_api).
z2r_media_cookies_file() {
    printf '%s\n' "${Z2R_MEDIA_COOKIES:-${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/yt_cookies.txt}"
}

# Разбор файла кук. stdout: "<cmode> <sapisid01>" (none|header|netscape, 0|1).
# Глобальные: _Z2R_MEDIA_COOKIE_MODE (none|header|netscape),
# _Z2R_MEDIA_COOKIE_SID (секрет, наружу не печатать) и
# _Z2R_MEDIA_COOKIE_LINE (строка для -H Cookie в header-режиме).
# ВАЖНО: вызов через $(...) оставляет stdout-строку, но ГЛОБАЛИ умирают в
# subshell — вызывающему, которому нужны значения (z2r_media_api), звать
# БЕЗ command substitution, stdout в /dev/null (ревью PR #92: строка Cookie
# распознавалась, но заголовок так и не отправлялся).
# Формат: Netscape cookies.txt (строки с табами, '#'-комментарии) → curl -b
# файл; строка заголовка Cookie (копипаста из браузера, возможен префикс
# "Cookie:") → curl -H. Смешивать нельзя: curl -b со строкой вместо файла
# шлёт мусорный заголовок.
z2r_media_cookies_parse() {
    local cf="$1" first sid
    _Z2R_MEDIA_COOKIE_SID=""; _Z2R_MEDIA_COOKIE_LINE=""
    _Z2R_MEDIA_COOKIE_MODE=none
    [ -s "$cf" ] || { printf 'none 0\n'; return 0; }
    local cmode=header
    while IFS= read -r first; do
        first=${first%$'\r'}
        case "$first" in ''|\#*) continue ;; esac
        case "$first" in *$'\t'*) cmode=netscape ;; esac
        break
    done < "$cf"
    sid=$(awk -F'\t' '$6=="SAPISID" || $6=="__Secure-1PAPISID" || $6=="__Secure-3PAPISID" {sub(/\r$/,"",$7); print $7; exit}' "$cf" 2>/dev/null)
    case "$sid" in ''|*[!a-zA-Z0-9_-]*)
        sid=$(sed -n 's/^.*[^A-Za-z0-9_-]SAPISID=\([A-Za-z0-9_-]*\).*$/\1/p; s/^SAPISID=\([A-Za-z0-9_-]*\).*$/\1/p' "$cf" 2>/dev/null | head -n 1) ;;
    esac
    case "$sid" in ''|*[!a-zA-Z0-9_-]*) sid="" ;; esac
    _Z2R_MEDIA_COOKIE_SID=$sid
    _Z2R_MEDIA_COOKIE_MODE=$cmode
    if [ "$cmode" = header ]; then
        first=${first#Cookie: }; first=${first#cookie: }
        case "$first" in *=*) ;; *) first="" ;; esac
        # не-ASCII/непечатаемое в строке кук — выбрасываем строку целиком
        [ -z "$(printf '%s' "$first" | tr -d '\40-\176')" ] || first=""
    fi
    _Z2R_MEDIA_COOKIE_LINE=$first
    if [ -n "$sid" ]; then printf '%s 1\n' "$cmode"; else printf '%s 0\n' "$cmode"; fi
}

# Текст состояния кук для строки меню п.24 (значения кук не показываются).
z2r_media_cookies_menu_text() {
    local cf st mode
    cf=$(z2r_media_cookies_file)
    st=$(z2r_media_cookies_parse "$cf")
    mode=${st%% *}
    case "$mode" in
        none) printf 'нет' ;;
        netscape)
            case "${st#* }" in
                1) printf 'есть (Netscape, SAPISID)' ;;
                *) printf 'есть (Netscape, без SAPISID)' ;;
            esac ;;
        *)
            case "${st#* }" in
                1) printf 'есть (строка Cookie, SAPISID)' ;;
                *) printf 'есть (строка Cookie)' ;;
            esac ;;
    esac
}

z2r_media_api() {
    local url="$1" request="$2" output="$3"
    set --
    if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ] && [ -n "${Z2R_TLS_LOCAL_PORTS:-}" ]; then
        set -- "$@" --local-port "$Z2R_TLS_LOCAL_PORTS"
    fi
    # Куки YouTube — «залогиненный» режим API: бот-гейт (LOGIN_REQUIRED/
    # auth_required) пропускает такие заметно чаще — штатный обход, тот же
    # механизм, что cookies-from-browser у yt-dlp. SAPISIDHASH — как у
    # youtube-dl: Authorization: SAPISIDHASH <unixtime>_<sha1hex> от строки
    # "<unixtime> <SAPISID> https://www.youtube.com"; без sha1sum остаётся
    # голый Cookie-заголовок. Файл НЕ входит в z2r_backup_state_files.
    local cf="" ts="" h="" ca="" kflag="-k"
    cf=$(z2r_media_cookies_file)
    if [ -s "$cf" ]; then
        # Парсер в ТОЙ ЖЕ оболочке (stdout гасим): вызов через $(...) оставлял
        # строку статуса, но убивал глобали _Z2R_MEDIA_COOKIE_* — строка Cookie
        # и SAPISIDHASH не попадали в запрос (ревью PR #92).
        z2r_media_cookies_parse "$cf" >/dev/null
        if [ -n "$_Z2R_MEDIA_COOKIE_SID" ]; then
            ts=$(date +%s)
            h=$(printf '%s %s %s' "$ts" "$_Z2R_MEDIA_COOKIE_SID" 'https://www.youtube.com' | sha1sum 2>/dev/null | cut -d' ' -f1)
            case "$h" in ''|*[!0-9a-f]*) h="" ;; esac
            [ -z "$h" ] || set -- "$@" -H "Authorization: SAPISIDHASH ${ts}_${h}"
        fi
        case "${_Z2R_MEDIA_COOKIE_MODE:-}" in
            netscape) set -- "$@" -b "$cf" ;;
            header) [ -z "$_Z2R_MEDIA_COOKIE_LINE" ] || set -- "$@" -H "Cookie: $_Z2R_MEDIA_COOKIE_LINE" ;;
        esac
        set -- "$@" -H 'Origin: https://www.youtube.com' -H 'Referer: https://www.youtube.com/'
        # Запрос несёт учётные данные (куки/SAPISIDHASH) — проверку сертификата
        # НЕ отключаем и без неё не повторяем (ревью PR #92); -k остаётся только
        # анонимным запросам (сетевая политика netcheck). На Entware
        # компилированный путь CA у curl бывает несуществующим (бандл лежит
        # в /opt/etc/ssl/certs) — подсунем найденный бандл явно.
        kflag=""
        for ca in /opt/etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt /etc/ssl/cert.pem; do
            [ -f "$ca" ] || continue
            set -- "$@" --cacert "$ca"
            break
        done
    fi
    _z2r_media_curl "${output%/*}" 262144 "$output" -q "${Z2R_MEDIA_FAMILY:--4}" --noproxy '*' --proto '=https' -s $kflag --connect-timeout 5 --max-time 15 \
        --max-filesize 262144 -A "$(z2r_media_ua)" \
        -H 'Content-Type: application/json' -H 'X-Goog-Api-Format-Version: 2' \
        --data-binary "@$request" -w '%{http_code}' "$url" "$@" 2>/dev/null
}

# Один jq разбирает player; после выбора парсер больше не нужен для media GET.
_z2r_media_select_jq() {
    # $2 — качество видео (low|mid|high); mid = прежняя логика выбора.
    local quality="${2:-high}"
    jq -r --arg q "$quality" '
        def choose($kind):
            [.streamingData.adaptiveFormats[]? |
                select(.url? | strings | startswith("https://")) |
                select(.mimeType? | strings | startswith($kind + "/")) |
                select((.drmFamilies // [] | length) == 0) |
                select((try (.contentLength | tonumber) catch 0) >= 4096)] |
            sort_by(.bitrate) |
            ([.[] | select(.contentLength|tonumber >= (if $kind=="video" then 8388608 else 1048576 end))] + .) | .[0];
        # low — минимальный битрейт; high — максимальный; mid — choose().
        def chooseq($kind; $q):
            [.streamingData.adaptiveFormats[]? |
                select(.url? | strings | startswith("https://")) |
                select(.mimeType? | strings | startswith($kind + "/")) |
                select((.drmFamilies // [] | length) == 0) |
                select((try (.contentLength | tonumber) catch 0) >= 4096)] |
            (if $q == "low" then (sort_by(.bitrate) | .[0])
             elif $q == "high" then (sort_by(.bitrate) | .[-1])
             else (([.[] | select(.contentLength|tonumber >= (if $kind=="video" then 8388608 else 1048576 end))] + .) | sort_by(.bitrate) | .[0])
             end);
        . as $r | choose("audio") as $a | chooseq("video"; $q) as $v |
        (if $r.playabilityStatus.status=="OK" then "OK"
         elif ($r.playabilityStatus.reason // "" | ascii_downcase | contains("po token") or contains("potoken")) then "po_token_required"
         elif $r.playabilityStatus.status=="LOGIN_REQUIRED" then "auth_required" else "video_unavailable" end),
        ($r.videoDetails.videoId // ""),
        ([$r.streamingData.adaptiveFormats[]? | select(.signatureCipher != null or .cipher != null)] | length > 0),
        ($a.url // ""), ($a.itag // ""), ($a.mimeType // "" | split(";")[0]), ($a.contentLength // ""),
        ($v.url // ""), ($v.itag // ""), ($v.mimeType // "" | split(";")[0]), ($v.contentLength // ""),
        ($v.bitrate // 0)
    ' "$1" 2>/dev/null
}

_z2r_media_select_jsonfilter() {
    # $3 — качество видео (low|mid|high); mid = прежняя логика выбора.
    local file="$1" dir="$2" quality="${3:-high}" state actual="" reason cipher=false indices index base
    local url itag mime length rate drm_type drm extra has_extra kind large
    local au="" ai="" am="" al="" ar=0 ap=0 vu="" vi="" vm="" vl="" vr=0 vp=0
    state=$(jsonfilter -q -i "$file" -e '@.playabilityStatus.status') || {
        jsonfilter -q -l 0 -i "$file" -e '@' >/dev/null || return 1
        state=MISSING
    }
    if [ "$state" != OK ]; then
        reason=$(jsonfilter -q -i "$file" -e '@.playabilityStatus.reason' 2>/dev/null | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
        case "$reason" in *'po token'*|*potoken*) state=po_token_required ;;
            *) if [ "$state" = LOGIN_REQUIRED ]; then state=auth_required; else state=video_unavailable; fi ;;
        esac
    else
        actual=$(jsonfilter -q -i "$file" -e '@.videoDetails.videoId') || actual=""
        # Служебный вывод содержит только индексы массива, не значения. Никакого eval.
        indices=$(jsonfilter -q -i "$file" -F , -e 'indices=@.streamingData.adaptiveFormats') || indices=""
        indices=${indices#export indices=}; indices=${indices%'; '}
        while [ -n "$indices" ]; do
            index=${indices%%,*}
            case "$indices" in *,*) indices=${indices#*,} ;; *) indices="" ;; esac
            case "$index" in ''|*[!0-9]*) continue ;; esac
            base="@.streamingData.adaptiveFormats[$index]"
            jsonfilter -q -i "$file" -e "$base.url" -e "$base.itag" -e "$base.mimeType" \
                -e "$base.contentLength" -e "$base.bitrate" -t "$base.drmFamilies" -e "$base.drmFamilies" \
                > "$dir/format.fields" 2>/dev/null || :
            url=""; itag=""; mime=""; length=""; rate=""; drm_type=""; drm=""; has_extra=0
            { IFS= read -r url; IFS= read -r itag; IFS= read -r mime; IFS= read -r length
              IFS= read -r rate; IFS= read -r drm_type; IFS= read -r drm
              if IFS= read -r extra; then has_extra=1; fi
            } < "$dir/format.fields" || :
            [ "$has_extra" = 0 ] || continue
            case "$drm_type:$drm" in :|null:|'array:[]'|'array:[ ]') ;; *) continue ;; esac
            case "$url" in https://*) ;; *) continue ;; esac
            case "$itag" in ''|*[!0-9]*) continue ;; esac
            case "$length" in ''|*[!0-9]*) continue ;; esac
            case "$rate" in ''|*[!0-9]*) continue ;; esac
            case "$itag:$length" in 0?*:*|*:0?*) return 1 ;; esac
    [ "${#itag}" -le 6 ] && [ "${#length}" -le 15 ] && [ "${#rate}" -le 15 ] || continue
            [ "$length" -ge 4096 ] || continue
            mime=${mime%%;*}; large=0
            case "$mime" in
                audio/mp4|audio/webm) kind=audio; [ "$length" -lt 1048576 ] || large=1 ;;
                video/mp4|video/webm) kind=video; [ "$length" -lt 8388608 ] || large=1 ;;
                *) continue ;;
            esac
            if [ "$kind" = audio ]; then
                if [ -z "$au" ] || [ "$large" -gt "$ap" ] || { [ "$large" = "$ap" ] && [ "$rate" -lt "$ar" ]; }; then
                    au=$url; ai=$itag; am=$mime; al=$length; ar=$rate; ap=$large
                fi
            elif [ "$quality" = high ]; then
                if [ -z "$vu" ] || [ "$rate" -gt "$vr" ]; then
                    vu=$url; vi=$itag; vm=$mime; vl=$length; vr=$rate; vp=$large
                fi
            elif [ "$quality" = low ]; then
                if [ -z "$vu" ] || [ "$rate" -lt "$vr" ]; then
                    vu=$url; vi=$itag; vm=$mime; vl=$length; vr=$rate; vp=$large
                fi
            elif [ -z "$vu" ] || [ "$large" -gt "$vp" ] || { [ "$large" = "$vp" ] && [ "$rate" -lt "$vr" ]; }; then
                vu=$url; vi=$itag; vm=$mime; vl=$length; vr=$rate; vp=$large
            fi
        done
        if [ -z "$au" ] || [ -z "$vu" ]; then
            reason=$(jsonfilter -q -i "$file" -t '@.streamingData.adaptiveFormats[*].signatureCipher' -t '@.streamingData.adaptiveFormats[*].cipher') || :
            case "$reason" in *string*|*int*|*double*|*array*|*object*|*boolean*) cipher=true ;; esac
        fi
    fi
    printf '%s\n' "$state" "$actual" "$cipher" "$au" "$ai" "$am" "$al" "$vu" "$vi" "$vm" "$vl" "$vr"
}

# Проверенные скаляры, не shell-код: params читаются через read, URL — только curl -K.
_z2r_media_cache_stream() {
    local dir="$1" kind="$2" url="$3" itag="$4" mime="$5" length="$6" cpn="$7" host query part expire="" value
    z2r_media_url_valid "$url" || return 1
    case "$itag:$length" in *[!0-9:]*|:*|*:) return 1 ;; esac
    [ "${#itag}" -le 6 ] && [ "${#length}" -le 15 ] && [ "$length" -ge 4096 ] || return 1
    case "$kind:$mime" in audio:audio/mp4|audio:audio/webm|video:video/mp4|video:video/webm) ;; *) return 1 ;; esac
    host=${url#https://}; host=${host%%/*}; query=${url#*\?}
    while [ -n "$query" ]; do
        part=${query%%&*}
        case "$query" in *'&'*) query=${query#*&} ;; *) query="" ;; esac
        case "$part" in
            n=*) z2r_media_status unsupported_n "$dir"; return 2 ;;
            expire=*)
                value=${part#expire=}
                case "$value" in ''|*[!0-9]*|0?*) return 1 ;; esac
                [ "${#value}" -le 12 ] || return 1
                if [ -z "$expire" ] || [ "$value" -lt "$expire" ]; then expire=$value; fi ;;
        esac
    done
    [ -n "$expire" ] || return 1
    printf '%s|%s|%s|%s\n' "$length" "$mime" "$host" "$expire" > "$dir/$kind.params" || return 1
    printf 'url = "%s&cpn=%s"\n' "$url" "$cpn" > "$dir/$kind.curl"
}

# Разбор отдельно от сети позволяет прогнать обе реализации на одних фикстурах.
z2r_media_select() {
    # Качество видео: по дефолту МАКСИМУМ (просьба автора затора: Range тянет
    # мегабайты одним запросом, качество задаёт лишь потолок contentLength,
    # выбор бесполезен). env Z2R_MEDIA_QUALITY остаётся для тестов/спец-случаев.
    local file="$1" id="$2" cpn="$3" dir="$4" parser="${5:-}" quality="${6:-${Z2R_MEDIA_QUALITY:-high}}"
    local state actual cipher au ai am al vu vi vm vl vr ah ae vh ve expires metadata rc
    case "$quality" in low|mid|high) ;; *) quality=high ;; esac
    rm -f "$dir/audio.params" "$dir/video.params" "$dir/audio.curl" "$dir/video.curl" "$dir/expires" "$dir/media.json" "$dir/meta.json"
    [ -n "$parser" ] || parser=$(z2r_media_parser) || { z2r_media_status parser_missing "$dir"; return 1; }
    case "$id$cpn" in *[!a-zA-Z0-9_-]*) z2r_media_status invalid_video_id "$dir"; return 1 ;; esac
    [ "${#id}" = 11 ] && [ "${#cpn}" = 16 ] || { z2r_media_status invalid_video_id "$dir"; return 1; }
    case "$parser" in
        jq) _z2r_media_select_jq "$file" "$quality" > "$dir/selection" ;;
        jsonfilter) _z2r_media_select_jsonfilter "$file" "$dir" "$quality" > "$dir/selection" ;;
        *) z2r_media_status parser_missing "$dir"; return 1 ;;
    esac || { z2r_media_status invalid_json "$dir"; return 1; }
    { IFS= read -r state; IFS= read -r actual; IFS= read -r cipher
      IFS= read -r au; IFS= read -r ai; IFS= read -r am; IFS= read -r al
      IFS= read -r vu; IFS= read -r vi; IFS= read -r vm; IFS= read -r vl
      IFS= read -r vr
    } < "$dir/selection" || { z2r_media_status invalid_json "$dir"; return 1; }
    [ "$state" = OK ] || { z2r_media_status "$state" "$dir"; return 1; }
    [ "$actual" = "$id" ] || { z2r_media_status video_id_mismatch "$dir"; return 1; }
    if [ -z "$au" ] || [ -z "$vu" ]; then
        state=no_format; [ "$cipher" != true ] || state=signature_cipher
        z2r_media_status "$state" "$dir"; return 1
    fi
    for state in audio video; do
        rc=0
        if [ "$state" = audio ]; then _z2r_media_cache_stream "$dir" audio "$au" "$ai" "$am" "$al" "$cpn" || rc=$?
        else _z2r_media_cache_stream "$dir" video "$vu" "$vi" "$vm" "$vl" "$cpn" || rc=$?; fi
        [ "$rc" != 2 ] || return 1
        [ "$rc" = 0 ] || { z2r_media_status invalid_url "$dir"; return 1; }
    done
    IFS='|' read -r al am ah ae < "$dir/audio.params"
    IFS='|' read -r vl vm vh ve < "$dir/video.params"
    expires=$ae; [ "$ve" -ge "$expires" ] || expires=$ve
    printf '%s\n' "$expires" > "$dir/expires"
    z2r_media_fresh "$dir" || { z2r_media_status expired "$dir"; return 1; }
    printf '{"video_id":"%s","audio_itag":%s,"video_itag":%s,"video_quality":"%s","video_bitrate":%s,"mime_type":{"audio":"%s","video":"%s"},"cdn_hostname":{"audio":"%s","video":"%s"},"audio_length":%s,"video_length":%s,"audio_expires_at":%s,"video_expires_at":%s,"expires_at":%s,"resolver_status":"ready"}\n' \
        "$id" "$ai" "$vi" "$quality" "${vr:-0}" "$am" "$vm" "$ah" "$vh" "$al" "$vl" "$ae" "$ve" "$expires" > "$dir/meta.json" || return 1
    IFS= read -r metadata < "$dir/meta.json"
    printf '%s %s %s\n' "$quality" "$vi" "${vr:-0}" > "$dir/quality" || return 1
    printf '{"audio_url":"%s&cpn=%s","video_url":"%s&cpn=%s",%s\n' "$au" "$cpn" "$vu" "$cpn" "${metadata#\{}" > "$dir/media.json" || return 1
    rm -f "$dir/selection" "$dir/format.fields"
    z2r_media_status ready "$dir"
}

z2r_media_fresh() {
    local expires now
    IFS= read -r expires < "$1/expires" || return 1
    case "$expires" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#expires}" -le 12 ] || return 1
    now=$(date +%s) || return 1
    [ "$expires" -gt "$((now + 120))" ]
}

# Прямая подписанная videoplayback-ссылка: resolve не нужен — expire/clen/mime/
# itag/id лежат в самом URL. Разбор только whitelist-параметров, значения
# валидируются посимвольно; запись кеша — те же файлы, что у резолвера.
# Проверяется ровно один поток (audio ИЛИ video), не пара.
z2r_media_direct_prepare() (
    umask 077
    local url="$1" dir="$2" authority host query part key value
    local kind="" length="" mime="" expire="" itag="" vid=""
    z2r_media_url_valid "$url" || { z2r_media_status direct_invalid "$dir"; return 1; }
    authority=${url#https://}; host=${authority%%/*}
    query=${url#*\?}
    while [ -n "$query" ]; do
        part=${query%%&*}
        case "$query" in *'&'*) query=${query#*&} ;; *) query="" ;; esac
        case "$part" in *=*) key=${part%%=*}; value=${part#*=} ;; *) continue ;; esac
        case "$key" in
            expire)
                case "$value" in ''|*[!0-9]*|0?*) z2r_media_status direct_invalid "$dir"; return 1 ;; esac
                [ "${#value}" -le 12 ] || { z2r_media_status direct_invalid "$dir"; return 1; }
                expire=$value ;;
            clen)
                case "$value" in ''|*[!0-9]*|0?*) z2r_media_status direct_invalid "$dir"; return 1 ;; esac
                [ "${#value}" -le 15 ] || { z2r_media_status direct_invalid "$dir"; return 1; }
                length=$value ;;
            itag)
                case "$value" in ''|*[!0-9]*|0?*) z2r_media_status direct_invalid "$dir"; return 1 ;; esac
                [ "${#value}" -le 6 ] || { z2r_media_status direct_invalid "$dir"; return 1; }
                itag=$value ;;
            id)
                case "$value" in ''|*[!a-zA-Z0-9_-]*) z2r_media_status direct_invalid "$dir"; return 1 ;; esac
                [ "${#value}" = 11 ] || { z2r_media_status direct_invalid "$dir"; return 1; }
                vid=$value ;;
            mime)
                # URL-decode только %2F; набор символов ограничен, как у резолвера.
                value=$(printf '%s' "$value" | awk '{gsub(/%2[Ff]/,"/"); print}')
                case "$value" in
                    audio/mp4|audio/webm) kind=audio ;;
                    video/mp4|video/webm) kind=video ;;
                    *[!a-z0-9/+.-]*|'') z2r_media_status direct_invalid "$dir"; return 1 ;;
                    *) z2r_media_status direct_invalid "$dir"; return 1 ;;
                esac
                mime=$value ;;
        esac
    done
    if [ -z "$kind" ] || [ -z "$length" ] || [ -z "$expire" ]; then
        z2r_media_status direct_invalid "$dir"; return 1
    fi
    printf '%s|%s|%s|%s\n' "$length" "$mime" "$host" "$expire" > "$dir/$kind.params" || return 1
    printf 'url = "%s"\n' "$url" > "$dir/$kind.curl" || return 1
    printf '%s\n' "$expire" > "$dir/expires" || return 1
    z2r_media_fresh "$dir" || { z2r_media_status expired "$dir"; return 1; }
    if [ "$kind" = audio ]; then
        printf '{"video_id":"%s","audio_itag":%s,"mime_type":{"audio":"%s"},"cdn_hostname":{"audio":"%s"},"audio_length":%s,"audio_expires_at":%s,"expires_at":%s,"resolver_status":"direct"}\n' \
            "$vid" "${itag:-0}" "$mime" "$host" "$length" "$expire" "$expire" > "$dir/meta.json" || return 1
    else
        printf '{"video_id":"%s","video_itag":%s,"mime_type":{"video":"%s"},"cdn_hostname":{"video":"%s"},"video_length":%s,"video_expires_at":%s,"expires_at":%s,"resolver_status":"direct"}\n' \
            "$vid" "${itag:-0}" "$mime" "$host" "$length" "$expire" "$expire" > "$dir/meta.json" || return 1
    fi
    z2r_media_status ready "$dir"
)

z2r_media_request() {
    printf '%s' '{"context":{"client":{"clientName":"VISIONOS","clientVersion":"1.04","clientScreen":"WATCH","platform":"MOBILE","deviceMake":"Apple","deviceModel":"RealityDevice17,1","osName":"visionOS","osVersion":"26.6.0.23O770","hl":"en","gl":"US","utcOffsetMinutes":0'
    [ -z "${3:-}" ] || printf ',"visitorData":"%s"' "$3"
    printf '%s' '},"request":{"internalExperimentFlags":[],"useSsl":true},"user":{"lockedSafetyMode":false}}'
    [ -z "${1:-}" ] || printf ',"videoId":"%s","cpn":"%s","contentCheckOk":true,"racyCheckOk":true' "$1" "$2"
    printf '}\n'
}

# dir создаёт вызывающий с umask 077. Только /tmp: никаких записей URL на flash.
z2r_media_resolve() (
    umask 077
    local id="$1" dir="$2" code rc cpn t version major minor parser visitor visitor_type visitor_extra
    case "$id" in ''|*[!a-zA-Z0-9_-]*) z2r_media_status invalid_video_id "$dir"; return 1 ;; esac
    [ "${#id}" = 11 ] || { z2r_media_status invalid_video_id "$dir"; return 1; }
    parser=$(z2r_media_parser) || {
        echo 'Нет jsonfilter или jq: реальная медиапроверка недоступна.' >&2
        z2r_media_status parser_missing "$dir"; return 1
    }
    # До 8.4 ограничивать поток отдельно от --max-filesize.
    version=$(curl -q --version 2>/dev/null) || { z2r_media_status curl_unavailable "$dir"; return 1; }
    version=${version#curl }; version=${version%% *}
    major=${version%%.*}; minor=${version#*.}; minor=${minor%%.*}
    case "$major:$minor" in *[!0-9:]*|:*|*:) z2r_media_status curl_unsupported "$dir"; return 1 ;; esac
    if [ "$major" -lt 8 ] || { [ "$major" = 8 ] && [ "$minor" -lt 4 ]; }; then
        if ! command -v mkfifo >/dev/null 2>&1 || ! head -c 0 /dev/null >/dev/null 2>&1; then
            z2r_media_status stream_limit_unavailable "$dir"; return 1
        fi
        : > "$dir/curl-stream-limit" || return 1
    fi
    # 16 URL-safe случайных символов: nonce воспроизведения, не PO-токен.
    cpn=$(cat /proc/sys/kernel/random/uuid | tr -d '\n-')
    cpn=${cpn%????????????????}; t=${cpn%????}
    [ "${#cpn}" = 16 ] || { z2r_media_status random_failed "$dir"; return 1; }
    z2r_media_request > "$dir/request.json"
    code=$(z2r_media_api 'https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false' "$dir/request.json" "$dir/visitor.json"); rc=$?
    if [ "$rc" != 0 ] || [ "$code" != 200 ]; then
        case "$code" in 403) code=innertube_denied ;; 429) code=rate_limited ;; 000) code=network_error ;; *) code=api_error ;; esac
        z2r_media_status "$code" "$dir"; return 1
    fi
    case "$parser" in
        jsonfilter)
            jsonfilter -q -i "$dir/visitor.json" -t '@.responseContext.visitorData' -e '@.responseContext.visitorData' > "$dir/visitor.fields" || :
            visitor_type=""; visitor=""
            { IFS= read -r visitor_type; IFS= read -r visitor; if IFS= read -r visitor_extra; then visitor_type=invalid; fi; } < "$dir/visitor.fields" || :
            [ "$visitor_type" = string ] || visitor="" ;;
        jq) visitor=$(jq -er '.responseContext.visitorData | select(type=="string" and length>0)' "$dir/visitor.json" 2>/dev/null) || visitor="" ;;
    esac
    case "$visitor" in ''|*[!a-zA-Z0-9_%=+/.-]*) z2r_media_status visitor_missing "$dir"; return 1 ;; esac
    [ "${#visitor}" -le 4096 ] || { z2r_media_status visitor_missing "$dir"; return 1; }
    z2r_media_request "$id" "$cpn" "$visitor" > "$dir/player-request.json"
    code=$(z2r_media_api "https://www.youtube.com/youtubei/v1/player?prettyPrint=false&t=$t&id=$id&%24fields=playabilityStatus,videoDetails(videoId,lengthSeconds),streamingData" \
        "$dir/player-request.json" "$dir/player.json"); rc=$?
    if [ "$rc" != 0 ] || [ "$code" != 200 ]; then
        case "$code" in 403) code=innertube_denied ;; 429) code=rate_limited ;; 000) code=network_error ;; *) code=api_error ;; esac
        z2r_media_status "$code" "$dir"; return 1
    fi
    z2r_media_select "$dir/player.json" "$id" "$cpn" "$dir" "$parser" || return 1
    z2r_media_reason "$dir" > "$dir/status.reason" 2>/dev/null || :
    if [ "${Z2R_MEDIA_DEBUG:-0}" = 1 ]; then
        mkdir -p /tmp/z2r-media-debug 2>/dev/null
        cp "$dir/player.json" "/tmp/z2r-media-debug/player-${id}-$(date +%Y%m%d-%H%M%S).json" 2>/dev/null
        echo "Googlevideo debug: player.json сохранён в /tmp/z2r-media-debug/" >&2
    fi
    rm -f "$dir/request.json" "$dir/visitor.json" "$dir/player-request.json" "$dir/player.json" "$dir/visitor.fields"
)

# Подготовка через рабочее соединение ДО установки тестового транспорта.
# В Z2R_MEDIA_VIDEO_ID допустима готовая подписанная googlevideo-ссылка:
# тогда резолвер (и JSON-парсер) не нужны — кеш строится из самого URL.
z2r_media_prepare() {
    local status kind length mime host expire direct=0
    Z2R_MEDIA_DIR=$(umask 077; mktemp -d /tmp/zator-media.XXXXXX) || return 1
    Z2R_MEDIA_READY=0
    case "${Z2R_MEDIA_VIDEO_ID:-}" in
        https://*)
            if z2r_media_direct_prepare "$Z2R_MEDIA_VIDEO_ID" "$Z2R_MEDIA_DIR"; then
                Z2R_MEDIA_READY=1
                direct=1
            fi ;;
        *)
            if z2r_media_resolve "${Z2R_MEDIA_VIDEO_ID:-$Z2R_MEDIA_DEFAULT_VIDEO_ID}" "$Z2R_MEDIA_DIR"; then
                Z2R_MEDIA_READY=1
            fi ;;
    esac
    IFS= read -r status < "$Z2R_MEDIA_DIR/status"
    status=${status%%|*}
    if [ -n "${Z2R_SUPERSWEEP_DIR:-}" ]; then
        printf '%s\n' "$status" > "$Z2R_SUPERSWEEP_DIR/media-status"
    fi
    if [ "$Z2R_MEDIA_READY" = 1 ]; then
        if [ -n "${Z2R_SUPERSWEEP_DIR:-}" ]; then cp "$Z2R_MEDIA_DIR/meta.json" "$Z2R_SUPERSWEEP_DIR/media-meta.json"; fi
        # Хвост сообщения: в QUIC-контексте «TCP (QUIC не проверяется)»
        # сбивает с толку. Ставится вызывающей стороной (quic_media.sh).
        local prep_tail=', TCP (QUIC не проверяется)'
        if [ "${_Z2R_MEDIA_FOR_QUIC:-0}" = 1 ]; then
            prep_tail=', дальше QUIC-проверка'
        fi
        if [ "$direct" = 1 ]; then
            echo "Googlevideo: готовая ссылка принята; проверка её потока (начало + середина)${prep_tail}." >&2
        else
            echo "Googlevideo: подписанные media URL подготовлены; аудио + видео + удалённый диапазон${prep_tail}." >&2
        fi
        for kind in audio video; do
            [ -f "$Z2R_MEDIA_DIR/$kind.params" ] || continue
            IFS='|' read -r length mime host expire < "$Z2R_MEDIA_DIR/$kind.params" || return 1
            printf 'Googlevideo %s: %s\n' "$kind" "$host" >&2
        done
        if [ -s "$Z2R_MEDIA_DIR/quality" ]; then
            IFS=' ' read -r _q _itag _rate < "$Z2R_MEDIA_DIR/quality" || _itag=""
            printf 'Видеопоток для проверок: itag %s, %s\n' "${_itag:-?}" "$(ui_bitrate_human "${_rate:-0}")" >&2
        fi
    else
        local zreason=""
        [ -n "$status" ] || status=resolver_error
        [ -s "$Z2R_MEDIA_DIR/status.reason" ] && { IFS= read -r zreason < "$Z2R_MEDIA_DIR/status.reason"; }
        echo "Googlevideo: $(z2r_media_state_hint "${status%%|*}")." >&2
        [ -z "$zreason" ] || echo "Googlevideo reason: $zreason" >&2
        echo "Медиазагрузка не подтверждена, победитель профиля 2 автоматически не применяется." >&2
        if [ "${status%%|*}" = auth_required ]; then
            echo "Обход: куки YouTube в ${Z2R_MEDIA_COOKIES:-${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/yt_cookies.txt} (Netscape cookies.txt или строка Cookie из браузера, chmod 600, в бэкапы не попадает), затем повторить; либо другое видео/позже." >&2
        fi
    fi
    return 0
}

# Пункт 1 меню: проверяется рабочее соединение, без подмены стратегий/firewall.
z2r_media_check_manual() (
    umask 077
    trap - EXIT
    local Z2R_MEDIA_DIR="${Z2R_MEDIA_DIR:-}" Z2R_MEDIA_READY="${Z2R_MEDIA_READY:-0}"
    local Z2R_SUPERSWEEP_DIR="${Z2R_SUPERSWEEP_DIR:-}" Z2R_SUPERSWEEP_ISOLATED=0 reason
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    if [ -z "$Z2R_MEDIA_DIR" ]; then
        # Отдельная проверка владеет кешем; в ручной серии им владеет orch_gv_trial.
        Z2R_SUPERSWEEP_DIR=""
        trap '[ -z "$Z2R_MEDIA_DIR" ] || rm -rf "$Z2R_MEDIA_DIR"' EXIT
        z2r_media_prepare || return 1
    fi
    if [ "$Z2R_MEDIA_READY" != 1 ]; then
        local rstatus="" rreason=""
        IFS= read -r rstatus < "$Z2R_MEDIA_DIR/status" || rstatus=resolver_error
        rstatus=${rstatus%%|*}; [ -n "$rstatus" ] || rstatus=resolver_error
        [ -s "$Z2R_MEDIA_DIR/status.reason" ] && { IFS= read -r rreason < "$Z2R_MEDIA_DIR/status.reason"; }
        printf '%bGooglevideo: %s%b\n' "${yellow:-}" "$(z2r_media_state_hint "$rstatus")" "${plain:-}"
        [ -z "$rreason" ] || printf '%b  reason: %s%b\n' "${yellow:-}" "$rreason" "${plain:-}"
        [ "$rstatus" = auth_required ] || return 1
        printf '%b  обход: куки YouTube -> %s (Netscape cookies.txt или строка Cookie из браузера, chmod 600), повторить%b\n' \
            "${yellow:-}" "${Z2R_MEDIA_COOKIES:-${ZATOR_ROOT:-/opt/zator}/extra_strats/cache/yt_cookies.txt}" "${plain:-}"
        return 1
    fi
    echo 'Googlevideo: реальная загрузка аудио/видео по TCP (QUIC не проверяется).'
    z2r_media_target '' both print
    if [ "${Z2R_MEDIA_STABILITY_CHUNKS:-4}" != "0" ]; then
        z2r_media_stability "$Z2R_MEDIA_DIR"
    fi
)

# Один план для всех режимов: аудио+видео+удалённый диапазон у резолвера;
# у прямой ссылки — начало и середину её единственного потока. Ступеньки
# 256К/2М/4М (12.22: 512К-резка 18.11 ушла — TCP-куски 4 МиБ проходят целиком
# и от начала, и с позиции verify через лок стратегии; скорости на длинных
# кусках выше — короткие не выходят из slow-start). Verify-ступень по-прежнему
# локализует порог среза; если резка вернётся — env-ручки вниз:
# Z2R_MEDIA_VIDEO_BYTES=524288 Z2R_MEDIA_VERIFY_BYTES=1048576.
z2r_media_check() {
    local strategy="${1:-}" item kind count middle row state reason
    local rc code bytes tcp tls ttfb total speed plan_n plan_i audio_skip
    if [ "${Z2R_MEDIA_READY:-0}" != 1 ]; then
        printf 'UNKNOWN|resolver_unavailable|0|000|0|0|0|0|0|0\n'; return 0
    fi
    if [ -f "$Z2R_MEDIA_DIR/audio.params" ] && [ -f "$Z2R_MEDIA_DIR/video.params" ]; then
        set -- "audio:${Z2R_MEDIA_AUDIO_BYTES:-262144}:0" "video:${Z2R_MEDIA_VIDEO_BYTES:-2097152}:0" "video:${Z2R_MEDIA_VERIFY_BYTES:-4194304}:1"
    elif [ -f "$Z2R_MEDIA_DIR/audio.params" ]; then
        set -- "audio:${Z2R_MEDIA_AUDIO_BYTES:-262144}:0" "audio:${Z2R_MEDIA_VERIFY_BYTES:-4194304}:1"
    elif [ -f "$Z2R_MEDIA_DIR/video.params" ]; then
        set -- "video:${Z2R_MEDIA_VIDEO_BYTES:-2097152}:0" "video:${Z2R_MEDIA_VERIFY_BYTES:-4194304}:1"
    else
        printf 'UNKNOWN|no_stream|0|000|0|0|0|0|0|0\n'; return 0
    fi
    plan_n=$#
    # Отказ аудио-объекта на CDN — не вето на вердикт стратегии: это состояние
    # объекта на узле, а не транспорта (живой кейс 12.22: медленный 503 только
    # на аудио при зелёном видео того же хоста). Первый отказ помечаем маркером
    # в кеше и продолжаем видео-ступенями; дальнейшие лестницы этого кеша
    # аудио не зондируют вовсе (иначе таймауты × 2 TLS-версии × все стратегии).
    audio_skip=0
    if [ -f "$Z2R_MEDIA_DIR/audio_skip" ]; then
        audio_skip=1
        plan_n=$((plan_n - 1))
    fi
    plan_i=0
    for item in "$@"; do
        kind=${item%%:*}; item=${item#*:}; count=${item%%:*}; middle=${item#*:}
        if [ "$kind" = audio ] && [ "$audio_skip" = 1 ]; then
            continue
        fi
        plan_i=$((plan_i + 1))
        row=$(z2r_media_probe "$Z2R_MEDIA_DIR" "$kind" "$count" "$middle" "${Z2R_SUPERSWEEP_ISOLATED:-0}") || row='UNKNOWN|probe_error|0|000|0|0|0|0|0|0'
        if [ -n "${Z2R_SUPERSWEEP_DIR:-}" ]; then
            printf '%s\t%s\t%s\t%s\t%s\n' "$strategy" "$kind" "$middle" "$row" "${Z2R_MEDIA_TLS_VERSION:-auto}" >> "$Z2R_SUPERSWEEP_DIR/media.tsv"
        fi
        IFS='|' read -r state reason rc code bytes tcp tls ttfb total speed <<EOF
$row
EOF
        if [ "$state" != OK ]; then
            if [ "$kind" = audio ] && [ -f "$Z2R_MEDIA_DIR/video.params" ]; then
                audio_skip=1
                : > "$Z2R_MEDIA_DIR/audio_skip" 2>/dev/null || :
                printf '%bGooglevideo: аудио недоступно на CDN (%s), вердикт по видео-ступеням.%b\n' "${yellow:-}" "$reason" "${plain:-}" >&2
                continue
            fi
            break
        fi
    done
    # Срез именно ПОСЛЕДНЕЙ (verify) ступени при начавшихся байтах: базовые
    # куски прошли, транспорт жив — канальный лимит размера одного ответа,
    # а не мёртвая стратегия (срез базы — incomplete_transfer, тоже WARN,
    # но с другой причиной: там режет ТСПУ/шейпер на объёме). Переклейка
    # теперь с WARN: базовый срез сам стал жёлтым (решение владельца).
    if [ "$plan_i" = "$plan_n" ] && [ "$state" = WARN ] \
       && [ "$reason" = incomplete_transfer ] && [ "${bytes:-0}" -gt 0 ]; then
        row="WARN|verify_cut|$rc|$code|$bytes|$tcp|$tls|$ttfb|$total|$speed"
    fi
    printf '%s\n' "$row"
}

_z2r_media_fam_tag() {
    case "${Z2R_MEDIA_FAMILY:--4}" in
        -6) printf ' (IPv6)' ;;
        *) printf '' ;;
    esac
}

# Человекочитаемая причина media-пробы для строк проверки. Токены
# (incomplete_transfer и т.д.) остаются в машиночитаемых местах.
z2r_media_reason_ru() {
    case "$1" in
        incomplete_transfer) printf '%s' 'поток оборван до конца диапазона (206 получен — канал тормозит/режет на объёмах)' ;;
        verify_cut) printf '%s' 'срез verify-ступени (лимит размера одного ответа)' ;;
        media_range) printf '%s' 'диапазон загружен целиком' ;;
        network_error) printf '%s' 'соединение не установлено' ;;
        *) printf '%s' "$1" ;;
    esac
}
# Серия последовательных кусков видеопотока для оценки стабильности канала:
# K кусков по Z2R_MEDIA_VIDEO_BYTES, каждый своим TCP/TLS-соединением (без
# пина версии), смещения 0, N, 2N... Итог одной строкой: сколько прошло,
# скорости прошедших, какие оборвались. Вызывается только одиночной
# проверкой (меню 01), не переборами стратегий. Z2R_MEDIA_STABILITY_CHUNKS
# (2..8, по умолчанию 4; 0 = выключить серию).
z2r_media_stability() {
    local dir="$1" chunks="${2:-${Z2R_MEDIA_STABILITY_CHUNKS:-4}}"
    local count="${Z2R_MEDIA_VIDEO_BYTES:-2097152}"
    local length mime host expire offset i row state reason rc code bytes total speed
    local ok=0 speeds="" fails="" chunk_label
    case "$chunks" in ''|*[!0-9]*) chunks=4 ;; esac
    [ "$chunks" -ge 2 ] && [ "$chunks" -le 8 ] || chunks=4
    [ -f "$dir/video.params" ] || return 0
    IFS='|' read -r length mime host expire < "$dir/video.params" || return 0
    [ "$count" -le $((length / 4)) ] || count=$((length / 4))
    for i in $(seq 0 $((chunks - 1))); do
        offset=$((i * count))
        row="$(z2r_media_probe "$dir" video "$count" 0 0 "" 2 "$offset")"
        IFS='|' read -r state reason rc code bytes _tcp _tls _ttfb total speed <<<"$row"
        if [ "$state" = OK ]; then
            ok=$((ok + 1))
            speeds="${speeds:+$speeds, }$(awk -v n="$speed" 'BEGIN{printf "%.1f", n/1048576}')"
        else
            fails="${fails:+$fails, }$((i + 1)) ($(ui_bytes_human "${bytes:-0}"))"
        fi
    done
    chunk_label="$(ui_bytes_human "$count")"
    if [ "$ok" = "$chunks" ]; then
        printf '%bСтабильность: %d/%d кусков по %s; скорости: %s МБ/с%b
'             "${green:-}" "$ok" "$chunks" "$chunk_label" "$speeds" "${plain:-}"
    elif [ "$ok" -gt 0 ]; then
        printf '%bСтабильность: %d/%d кусков по %s; оборваны: %s; скорости: %s МБ/с%b
'             "${yellow:-}" "$ok" "$chunks" "$chunk_label" "$fails" "$speeds" "${plain:-}"
    else
        printf '%bСтабильность: 0/%d кусков по %s — канал рвёт каждый кусок%b
'             "${red:-}" "$chunks" "$chunk_label" "${plain:-}"
    fi
    return 0
}

# Старый формат TLS-метрик, но каждый успех подтверждён медиаданными, не корнем CDN.
# v4 красный и v6 доступен (адрес + AAAA) — один повтор по v6. Вывод (не print):
# строки попытки 1 (v12/v13/dl), строки попытки 2 (v12_6/v13_6/dl_6, "skip" без
# фолбэка), short, family|-4|-6 — бейджи обеих семей рисует вызывающий.
z2r_media_target() {
    local strategy="$1" pref="${2:-both}" output_mode="${3:-}" version row state reason rc code bytes tcp tls ttfb total speed color
    local vA12 vA13 rA12 rA13 sA12 sA13 selected token label
    local v12 v13 dl v12_6 v13_6 dl_6 fam fam_first fam_last mhost plen pmime aaaa
    fam_first="${Z2R_MEDIA_FAMILY:--4}"
    fam="$fam_first"; fam_last="$fam"
    v12=""; v13=""; dl=""; v12_6=""; v13_6=""; dl_6=""
    while :; do
        Z2R_MEDIA_FAMILY="$fam"
        vA12=""; vA13=""; rA12=""; rA13=""; sA12=""; sA13=""
        for version in 12 13; do
            if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" = 1 ]; then
                row=$(Z2R_MEDIA_TLS_VERSION=$version _supersweep_check_target "$strategy" z2r_media_check) || return 1
            else
                row=$(Z2R_MEDIA_TLS_VERSION=$version z2r_media_check "$strategy") || return 1
            fi
            IFS='|' read -r state reason rc code bytes tcp tls ttfb total speed <<EOF
$row
EOF
            if [ "$output_mode" = print ]; then
                case "$state" in OK) color=${green:-} ;; FAIL) color=${red:-} ;; *) color=${yellow:-} ;; esac
                printf '%bTLS 1.%s%s: %s; HTTP %s, %s, %s (%s)%b\n' "$color" "${version#1}" "$(_z2r_media_fam_tag)" "$state" "$code" "$(ui_bytes_human "$bytes")" "$(ui_seconds_human "$total")" "$(z2r_media_reason_ru "$reason")" "${plain:-}"
            fi
            # HTTP 206 сам по себе не означает успешную передачу.
            if [ "$state" = OK ]; then selected="0|206|HTTP/1.1|$total|"; else selected="56|000|HTTP/1.1|$total|"; fi
            if [ "$version" = 12 ]; then vA12=$selected; rA12=$row; sA12=$state; else vA13=$selected; rA13=$row; sA13=$state; fi
            [ "$reason" != cancelled ] || break
        done
        rA13=${rA13:-$rA12}; sA13=${sA13:-UNKNOWN}; vA13=${vA13:-56|000|HTTP/1.1|0|}
        case "$pref:$sA12:$sA13" in
            12:OK:*|13:*:OK|any:OK:*|any:*:OK|both:OK:OK) token=ok; label=OK ;;
            12:WARN:*|13:*:WARN|any:WARN:*|any:*:WARN|both:WARN:WARN) token=warn; label=WARN ;;
            12:UNKNOWN:*|13:*:UNKNOWN|*:UNKNOWN:*|*:*:UNKNOWN) token=unknown; label=UNKNOWN ;;
            *:OK:*|*:*:OK) token=warn; label=WARN ;;
            *) token=fail; label=FAIL ;;
        esac
        case "$pref" in 12) selected=$rA12 ;; *) selected=$rA13 ;; esac
        if [ "$pref" = any ] && [ "$sA12" = OK ]; then selected=$rA12; fi
        if [ "$pref" = both ] && [ "$sA12" != OK ]; then selected=$rA12; fi
        if [ "$token" = warn ]; then
            if [ "$sA12" = OK ]; then selected=$rA12; else selected=$rA13; fi
        fi
        IFS='|' read -r state reason rc code bytes tcp tls ttfb total speed <<EOF
$selected
EOF
        if [ "$fam" = "$fam_first" ]; then
            v12="$vA12"; v13="$vA13"; dl="$rc|$code|$bytes|$total"
        else
            v12_6="$vA12"; v13_6="$vA13"; dl_6="$rc|$code|$bytes|$total"
        fi
        fam_last="$fam"
        # v6-попытка: не только при полном провале v4, но и при частичном
        # (warn/unknown) — у пользователя с рабочим v6 она может быть зеленее.
        [ "$token" = ok ] && break
        [ "$fam" = "$fam_first" ] || break
        [ "$fam_first" != "-6" ] || break
        type z2r_ipv6_available >/dev/null 2>&1 && z2r_ipv6_available || break
        mhost=""
        for plen in "$Z2R_MEDIA_DIR/audio.params" "$Z2R_MEDIA_DIR/video.params"; do
            if [ -f "$plen" ]; then
                IFS='|' read -r plen pmime mhost pmime < "$plen" || mhost=""
                break
            fi
        done
        if [ -n "$mhost" ]; then
            aaaa=2
            if z2r_ipv6_aaaa "$mhost"; then aaaa=0; else aaaa=$?; fi
            [ "$aaaa" = "1" ] && break
        fi
        fam="-6"
    done
    if [ "$output_mode" = print ]; then
        case "$token" in ok) color=${green:-} ;; fail) color=${red:-} ;; *) color=${yellow:-} ;; esac
        printf '%bMedia %s%s: %s; %s за %s%b\n' "$color" "$label" "$(_z2r_media_fam_tag)" "$(z2r_media_reason_ru "$reason")" "$(ui_bytes_human "$bytes")" "$(ui_seconds_human "$total")" "${plain:-}"
    else
        printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
            "$v12" "$v13" "$dl" \
            "${v12_6:-skip}" "${v13_6:-skip}" "${dl_6:-skip}" \
            "$token|Media $label: $(z2r_media_reason_ru "$reason"); $bytes байт за $total с" \
            "family|$fam_last"
    fi
}

# OK/FAIL/UNKNOWN | reason | curl_rc | HTTP | bytes | TCP | TLS | TTFB | total | B/s.
# Для SuperSweep require_queue=1; standalone PoC проверяет только медиаресурс.
z2r_media_probe() (
    trap - EXIT
    umask 077
    local dir="$1" kind="$2" count="$3" middle="$4" require_queue="${5:-0}"
    local url_override="${6:-}" redirects="${7:-2}" offset_fix="${8:-}"
    local length mime host expire offset end row rc pid before after state reason headers
    local reader="" task body=/dev/null
    local media_ct media_mt
    local code bytes tcp tls ttfb total speed location url_override="${6:-}" redirects="${7:-2}" config="$dir/$kind.curl"
    case "$kind" in audio|video) ;; *) return 1 ;; esac
    case "$count" in ''|*[!0-9]*) return 1 ;; esac
    [ "$count" -ge 4096 ] && [ "$count" -le 4194304 ] || return 1
    IFS='|' read -r length mime host expire < "$dir/$kind.params" || return 1
    # Не скачивать целиком даже короткий поток; оба диапазона ограничены четвертью.
    [ "$count" -le $((length / 4)) ] || count=$((length / 4))
    offset=0; [ "$middle" != 1 ] || offset=$((length / 2))
    # Глубина verify-ступени ограничена (Z2R_MEDIA_DEEP_MAX_BYTES, 0 = кап выкл):
    # подписанный URL обслуживает только первые ~16-24 МиБ (сегментная схема
    # выдачи, живые измерения 12.21 — см. lib/quic_media.sh); явный offset_fix
    # (серия стабильности) перекрывает кап намеренно.
    local deep_max="${Z2R_MEDIA_DEEP_MAX_BYTES:-8388608}"
    case "$deep_max" in ''|*[!0-9]*) deep_max=8388608 ;; esac
    [ "$deep_max" -gt 0 ] && [ "$middle" = 1 ] && [ "$offset" -gt "$deep_max" ] && offset="$deep_max"
    case "$offset_fix" in ''|*[!0-9]*) ;; *) offset="$offset_fix" ;; esac
    [ "$offset" -le $((length - count)) ] || offset=$((length - count))
    end=$((offset + count - 1))
    # Таймауты зонда — от выбранного в диалоге таймаута проверок
    # (z2r_media_probe_timeouts в netcheck): connect-фаза следует T.
    # Отдельный source модуля без netcheck — прежние дефолты 5/15.
    media_ct=5; media_mt=15
    if [ "$(type -t z2r_media_probe_timeouts)" = function ]; then
        IFS=' ' read -r media_ct media_mt <<< "$(z2r_media_probe_timeouts)"
    fi
    # Один владелец FIFO/EXIT cleanup на всю цепочку перенаправлений.
    while :; do
        if ! z2r_media_fresh "$dir"; then printf 'UNKNOWN|expired|0|000|0|0|0|0|0|0\n'; return 0; fi
        if [ "$require_queue" = 1 ]; then
            if [ "${Z2R_SUPERSWEEP_ISOLATED:-0}" != 1 ] || ! supersweep_probe_healthy; then
                printf 'UNKNOWN|isolation_unavailable|0|000|0|0|0|0|0|0\n'; return 0
            fi
            before=$(supersweep_probe_sequence) || return 1
        fi
        if [ -n "$url_override" ]; then
            z2r_media_url_valid "$url_override" || return 1
            config="$dir/curl.conf"
            printf 'url = "%s"\n' "$url_override" > "$config" || return 1
        fi
        trap '{ [ -z "${pid:-}" ] || { kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; }
            for task in "$reader"; do
            [ -z "$task" ] || { kill "$task" 2>/dev/null || :; wait "$task" 2>/dev/null || :; }
            done; rm -f "$dir/body.fifo" "$dir/curl.conf" "$dir/headers" "$dir/metrics"; } 2>/dev/null' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM HUP
        set --
        if [ "$require_queue" = 1 ]; then set -- --local-port 62000-62999; fi
        case "${Z2R_MEDIA_TLS_VERSION:-}" in
            12) set -- "$@" --tlsv1.2 --tls-max 1.2 ;;
            13) set -- "$@" --tlsv1.3 --tls-max 1.3 ;;
        esac
        if [ -f "$dir/curl-stream-limit" ]; then
            body="$dir/body.fifo"
            mkfifo "$body" || return 1
            head -c "$((count + 1))" < "$body" > /dev/null &
            reader=$!
        fi
        # Один curl = новое TCP/TLS-соединение. stderr не должен раскрывать URL.
        # -k: на Keenetic у Entware-curl скомпилированный путь CA (/etc/ssl/certs)
        # не существует — без него все https-пробы падали в 000 ещё до
        # handshake; netcheck делает так же (политика проекта для роутеров).
        curl -q -k "${Z2R_MEDIA_FAMILY:--4}" --noproxy '*' --proto '=https' --http1.1 -s \
            --config "$config" -A "$(z2r_media_ua)" "$@" \
            --range "$offset-$end" --max-filesize "$count" --limit-rate 2M \
            --connect-timeout "$media_ct" --max-time "$media_mt" --speed-limit 1024 --speed-time 10 \
            -D "$dir/headers" -o "$body" \
            -w '%{http_code}|%{size_download}|%{time_connect}|%{time_appconnect}|%{time_starttransfer}|%{time_total}|%{speed_download}' \
            > "$dir/metrics" 2>/dev/null </dev/null &
        pid=$!
        while kill -0 "$pid" 2>/dev/null; do
            if [ -n "${Z2R_SUPERSWEEP_DIR:-}" ] && [ -e "$Z2R_SUPERSWEEP_DIR/cancel" ]; then
                kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; pid=
                printf 'UNKNOWN|cancelled|0|000|0|0|0|0|0|0\n'; return 0
            fi
            sleep 1
        done
        rc=0; wait "$pid" || rc=$?; pid=
        # Освободить FIFO до следующего соединения по redirect.
        if [ -n "$reader" ]; then
            { kill "$reader" 2>/dev/null || :; wait "$reader" 2>/dev/null || :; } 2>/dev/null
            reader=""
            rm -f "$body"
        fi
        IFS='|' read -r code bytes tcp tls ttfb total speed < "$dir/metrics" || :
        state=UNKNOWN; reason=invalid_response
        # curl 6 не открывал TCP-соединение: счётчик NFQUEUE расти не должен.
        if [ "$require_queue" = 1 ] && [ "$rc" != 6 ]; then
            after=$(supersweep_probe_sequence) || after=$before
            if ! supersweep_probe_healthy || [ "$after" = "$before" ]; then
                printf 'UNKNOWN|noqueue|%s|%s|%s|%s|%s|%s|%s|%s\n' "$rc" "${code:-000}" "${bytes:-0}" "${tcp:-0}" "${tls:-0}" "${ttfb:-0}" "${total:-0}" "${speed:-0}"; return 0
            fi
        fi
        case "$code" in
            301|302|307|308)
                location=$(awk 'tolower($1)=="location:" {sub(/^[^:]*:[ ]*/, "");sub(/\r$/, "");print;exit}' "$dir/headers")
                if [ "$rc" = 0 ] && [ "$redirects" -gt 0 ] && z2r_media_url_valid "$location"; then
                    # Только подписанный redirect CDN; каждое соединение проверяется отдельно.
                    url_override=$location
                    redirects=$((redirects - 1))
                    continue
                fi
                ;;
        esac
        headers=$(awk -v expected="bytes $offset-$end/$length" -v mime="$mime" '
            /^HTTP\// {range="";type=""}
            {sub(/\r$/, ""); key=tolower($1); if(key=="content-range:") {sub(/^[^:]*:[ ]*/, "");range=$0}
             if(key=="content-type:") {sub(/^[^:]*:[ ]*/, "");split($0,a,";");type=a[1]}}
            END {print (range==expected && type==mime)?"valid":"invalid"}' "$dir/headers")
        case "$code" in
            403) reason=cdn_403 ;;
            429) reason=rate_limited ;;
            206)
                if [ "$rc" = 0 ] && [ "$headers" = valid ] && [ "$bytes" = "$count" ]; then
                    state=OK; reason=media_range
                elif [ "$headers" = valid ] && [ "${bytes:-0}" -gt 0 ]; then
                    # 206 получен и данные пошли, но диапазон не донёсся: канал
                    # жив, стратегия несёт трафик, объём режется/тормозит.
                    # Жёлтый (как verify_cut), не красный — по решению владельца:
                    # пользователь должен видеть частичный успех, а не плоский
                    # FAIL. Зелёным это всё равно не становится: объём не
                    # подтверждён, авто-победитель профиля 2 не применяется.
                    case "$rc" in 0|18|23|28|56) state=WARN; reason=incomplete_transfer ;; esac
                fi ;;
            000)
                reason=network_error
                [ "$rc" != 6 ] || reason=dns_error
                # Передача может сломаться до HTTP; DNS/возможности curl не оценивают стратегию.
                case "$rc" in 7|18|23|28|35|52|55|56) state=FAIL ;; esac ;;
        esac
        printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$state" "$reason" "$rc" "${code:-000}" "${bytes:-0}" "${tcp:-0}" "${tls:-0}" "${ttfb:-0}" "${total:-0}" "${speed:-0}"
        return 0
    done
)
