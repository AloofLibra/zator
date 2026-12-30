#!/usr/bin/env bash

# Тест серии стабильности медиаканала (z2r_media_stability, lib/youtube_media.sh):
# последовательные куски своими соединениями, сводка N/K + скорости + список
# оборванных; фиксированное смещение куска в z2r_media_probe (8-й аргумент).
# Мок curl в PATH отвечает по плану ok/cut/fail; работает только в /tmp.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

fail() { echo "FAIL: $*" >&2; exit 1; }

TMP_DIR="$(mktemp -d /tmp/zator-media-stab.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

bash -n "$REPO_DIR/lib/youtube_media.sh" || fail "bash -n youtube_media.sh"

# --- мок curl: план вызовов в STAB_PLAN ("ok cut fail ..."), лог диапазонов ---
mkdir -p "$TMP_DIR/bin"
cat > "$TMP_DIR/bin/curl" <<'MOCK'
#!/bin/bash
# аргументы: ... --config F --range A-B ... -D H ... -w FMT
config="" range="" hdr="" fmt=""
while [ $# -gt 0 ]; do
  case "$1" in
    --config) config="$2"; shift 2 ;;
    --range) range="$2"; shift 2 ;;
    -D) hdr="$2"; shift 2 ;;
    -w) fmt="$2"; shift 2 ;;
    *) shift ;;
  esac
done
idx=$(( $(cat "$STAB_SEQ" 2>/dev/null || echo 0) + 1 ))
echo "$idx" > "$STAB_SEQ"
act="$(awk -v i="$idx" '{print $i}' <<<"$STAB_PLAN")"
[ -n "$act" ] || act=ok
echo "$range" >> "$STAB_LOG"
dir="${config%/*}"
params="${config##*/}"; params="${params%.curl}.params"
IFS='|' read -r length mime _h _e < "$dir/$params"
a="${range%-*}"; b="${range#*-}"; want=$((b - a + 1))
out() { # code bytes total speed
  sed -e "s|%{http_code}|$1|" -e "s|%{size_download}|$2|" \
      -e "s|%{time_connect}|0.01|" -e "s|%{time_appconnect}|0.02|" \
      -e "s|%{time_starttransfer}|0.03|" -e "s|%{time_total}|$3|" \
      -e "s|%{speed_download}|$4|" <<<"$fmt"
}
case "$act" in
  ok)
    printf 'HTTP/1.1 206 Partial Content\r\nContent-Range: bytes %s/%s\r\nContent-Type: %s\r\n\r\n' "$range" "$length" "$mime" > "$hdr"
    out 206 "$want" 0.50 2097152; exit 0 ;;
  cut)
    printf 'HTTP/1.1 206 Partial Content\r\nContent-Range: bytes %s/%s\r\nContent-Type: %s\r\n\r\n' "$range" "$length" "$mime" > "$hdr"
    out 206 "$((want / 2))" 0.25 2097152; exit 23 ;;
  fail)
    : > "$hdr"
    out 000 0 0.00 0; exit 28 ;;
esac
MOCK
chmod +x "$TMP_DIR/bin/curl"
PATH="$TMP_DIR/bin:$PATH"
export STAB_SEQ="$TMP_DIR/seq" STAB_LOG="$TMP_DIR/ranges"

source "$REPO_DIR/lib/ui.sh" >/dev/null 2>&1
source "$REPO_DIR/lib/youtube_media.sh" >/dev/null 2>&1

# --- фикстура медиа-кеша (16 МБ mp4-поток) ---
MD="$TMP_DIR/media"
mkdir -p "$MD"
printf '16777216|video/mp4|rr3---sn-stab.example.googlevideo.com|4102444800\n' > "$MD/video.params"
printf 'url = "https://rr3---sn-stab.example.googlevideo.com/videoplayback?expire=4102444800&sig=STAB"\n' > "$MD/video.curl"
printf '4102444800\n' > "$MD/expires"

# Размер куска закреплён: тест проверяет механику серии и смещения,
# а не дефолт (дефолт поднят до 2 МиБ 12.22).
export Z2R_MEDIA_VIDEO_BYTES=524288

# --- 1. смещения: серия 4х512К идёт подряд с нуля -----------------------------
: > "$STAB_SEQ"; : > "$STAB_LOG"
export STAB_PLAN="ok ok ok ok"
out="$(z2r_media_stability "$MD" 4 2>/dev/null)" || out=""
grep -q "4/4 кусков по 512 КБ" <<<"$out" || fail "1: нет 4/4 в: $out"
grep -q "скорости: 2.0, 2.0, 2.0, 2.0 МБ/с" <<<"$out" || fail "1: нет скоростей: $out"
grep -q "^0-524287$" "$STAB_LOG" || fail "1: кусок 1 не с нуля"
grep -q "^524288-1048575$" "$STAB_LOG" || fail "1: кусок 2 не подряд"
grep -q "^1572864-2097151$" "$STAB_LOG" || fail "1: кусок 4 не подряд"

# --- 2. нестабильный канал: 2/4, оборваны 2 и 3 --------------------------------
: > "$STAB_SEQ"; : > "$STAB_LOG"
export STAB_PLAN="ok cut cut ok"
out="$(z2r_media_stability "$MD" 4 2>/dev/null)" || out=""
grep -q "2/4 кусков" <<<"$out" || fail "2: нет 2/4 в: $out"
grep -q "оборваны: 2 (256 КБ), 3 (256 КБ)" <<<"$out" || fail "2: нет списка оборванных: $out"

# --- 3. всё рвётся: красный 0/N -------------------------------------------------
: > "$STAB_SEQ"; : > "$STAB_LOG"
export STAB_PLAN="cut cut cut cut"
out="$(z2r_media_stability "$MD" 4 2>/dev/null)" || out=""
grep -q "0/4 кусков" <<<"$out" || fail "3: нет 0/4 в: $out"

# --- 4. probe с фиксированным смещением (8-й аргумент) --------------------------
: > "$STAB_SEQ"; : > "$STAB_LOG"
export STAB_PLAN="ok"
row="$(z2r_media_probe "$MD" video 524288 0 0 "" 2 1048576)"
case "$row" in OK\|media_range\|*) ;; *) fail "4: проба с offset не OK: $row" ;; esac
grep -q "^1048576-1572863$" "$STAB_LOG" || fail "4: диапазон не с фиксированным смещением: $(cat "$STAB_LOG")"

# --- 4a. вердикт-грейдинг: срез последней (verify) ступени -> WARN|verify_cut ----
: > "$STAB_SEQ"; : > "$STAB_LOG"
export STAB_PLAN="ok ok cut"
export Z2R_MEDIA_DIR="$MD" Z2R_MEDIA_READY=1 Z2R_MEDIA_AUDIO_BYTES=262144 Z2R_MEDIA_VIDEO_BYTES=524288 Z2R_MEDIA_VERIFY_BYTES=1048576
printf '2097152|audio/mp4|rr3---sn-stab.example.googlevideo.com|4102444800
' > "$MD/audio.params"
printf 'url = "https://rr3---sn-stab.example.googlevideo.com/videoplayback?expire=4102444800&sig=STAB2"
' > "$MD/audio.curl"
row="$(z2r_media_check t1)"
case "$row" in WARN\|verify_cut\|*) ;; *) fail "4a: verify-срез не WARN: $row" ;; esac
# срез БАЗОВОЙ (video) ступени с начавшимися байтами тоже жёлтый (решение
# владельца 30.12: 206+данные = частичный успех, пользователь должен видеть
# «канал жив, объём режется», а не плоский FAIL)
: > "$STAB_SEQ"; : > "$STAB_LOG"
export STAB_PLAN="ok cut"
row="$(z2r_media_check t2)"
case "$row" in WARN\|incomplete_transfer\|*) ;; *) fail "4a2: срез базовой должен быть WARN|incomplete_transfer: $row" ;; esac
unset Z2R_MEDIA_DIR Z2R_MEDIA_READY Z2R_MEDIA_AUDIO_BYTES Z2R_MEDIA_VIDEO_BYTES Z2R_MEDIA_VERIFY_BYTES

# --- 5. статическая проводка ------------------------------------------------------
YM="$(tr -d '\r' < "$REPO_DIR/lib/youtube_media.sh")"
grep -q '^z2r_media_stability()' <<<"$YM" || fail "5: нет функции стабильности"
grep -q 'z2r_media_stability "\$Z2R_MEDIA_DIR"' <<<"$YM" || fail "5: одиночная проверка не зовёт серию"
grep -q 'Z2R_MEDIA_STABILITY_CHUNKS:-4' <<<"$YM" || fail "5: нет дефолта series chunks"
grep -q 'offset_fix="${8:-}"' <<<"$YM" || fail "5: проба без параметра смещения"
grep -q "WARN|verify_cut" <<<"$YM" || fail "5: нет грейдинга verify_cut"
grep -q "12:WARN:\*|13:\*:WARN" <<<"$YM" || fail "5: WARN не смаплен в жёлтый токен"

echo "media stability smoke ok"
