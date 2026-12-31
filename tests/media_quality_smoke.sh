#!/usr/bin/env bash

# Тест выбора формата видеопотока для медиапроверок (lib/youtube_media.sh).
# По решению автора затора диалог выбора качества УДАЛЁН: Range тянет мегабайты
# одним запросом, качество задаёт лишь потолок contentLength — по дефолту
# берётся МАКСИМУМ. env Z2R_MEDIA_QUALITY остаётся ручкой для тестов.
# Проверяем: дефолт = максимум в обоих селекторах (jq/jsonfilter), ветки
# low/mid/high работают при явном задании, диалога нет в lib, meta.json
# несёт video_quality/video_bitrate. jq/jsonfilter — опционально (нет
# парсера — блок пропускается; полный прогон на CI и OpenWRT-ВМ).

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"

fail() { echo "FAIL: $*" >&2; exit 1; }

TMP_DIR="$(mktemp -d /tmp/zator-media-quality.XXXXXX)"
# селекторы живут в youtube_media.sh (в проде его сортсят раньше вызова)
source "$REPO_DIR/lib/youtube_media.sh" >/dev/null 2>&1
trap 'rm -rf "$TMP_DIR"' EXIT

# --- 0. Синтаксис -------------------------------------------------------------

bash -n "$REPO_DIR/lib/youtube_media.sh" || fail "bash -n youtube_media.sh"
for f in lib/strategies.sh lib/netcheck.sh lib/quic_media.sh lib/supersweep.sh; do
  bash -n "$REPO_DIR/$f" || fail "bash -n $f"
done

# --- 1. Статический контракт ----------------------------------------------------

YM="$(tr -d '\r' < "$REPO_DIR/lib/youtube_media.sh")"

grep -q 'Z2R_MEDIA_QUALITY:-high' <<<"$YM" \
  || fail "дефолт качества не максимум (Z2R_MEDIA_QUALITY:-high)"
if grep -rq "z2r_media_ask_quality" "$REPO_DIR/lib" 2>/dev/null; then
  fail "диалог качества z2r_media_ask_quality не удалён из lib"
fi
grep -q 'chooseq("video"; $q)' <<<"$YM" || fail "jq-селектор не использует chooseq"
grep -q '\$q == "low"' <<<"$YM" || fail "jq-селектор без ветки low"
grep -q '\$q == "high"' <<<"$YM" || fail "jq-селектор без ветки high"
# mid-ветка = прежняя логика с порогом 8МБ остаётся (env-ручка)
grep -qF 'if $kind=="video" then 8388608 else 1048576 end' <<<"$YM" \
  || fail "jq-селектор потерял прежний порог 8МБ (mid)"
grep -q 'quality" = high' <<<"$YM" || fail "jsonfilter-селектор без ветки high"
grep -q 'quality" = low' <<<"$YM" || fail "jsonfilter-селектор без ветки low"
grep -q 'video_quality' <<<"$YM" || fail "meta.json не несёт video_quality"
grep -q 'Видеопоток для проверок' <<<"$YM" || fail "prepare не печатает выбранный формат"

# --- 2. Фикстура плеера: три качества видео + аудио ---------------------------

FIX="$TMP_DIR/player.json"
cat > "$FIX" <<'JSON'
{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"M7lc1UVf-VE"},
 "streamingData":{"adaptiveFormats":[
  {"url":"https://rr1---sn-qa.example.googlevideo.com/videoplayback?expire=4102444800&clen=1048576&itag=160","itag":160,"mimeType":"video/mp4; codecs=avc1","contentLength":"1048576","bitrate":120000},
  {"url":"https://rr1---sn-qb.example.googlevideo.com/videoplayback?expire=4102444800&clen=16777216&itag=137","itag":137,"mimeType":"video/mp4; codecs=avc1","contentLength":"16777216","bitrate":2200000},
  {"url":"https://rr1---sn-qc.example.googlevideo.com/videoplayback?expire=4102444800&clen=41943040&itag=315","itag":315,"mimeType":"video/webm; codecs=vp9","contentLength":"41943040","bitrate":18000000},
  {"url":"https://rr1---sn-qd.example.googlevideo.com/videoplayback?expire=4102444800&clen=2097152&itag=140","itag":140,"mimeType":"audio/mp4; codecs=mp4a","contentLength":"2097152","bitrate":129000}
 ]}}
JSON

sel_field() { sed -n "$2p" "$1"; }

# --- 3. jq-селектор (если jq есть) ---------------------------------------------

if command -v jq >/dev/null 2>&1; then
  # дефолт без аргумента — МАКСИМУМ
  _z2r_media_select_jq "$FIX" > "$TMP_DIR/sel.def" 2>/dev/null \
    || fail "jq-селектор упал на дефолте"
  itag="$(sel_field "$TMP_DIR/sel.def" 9)"
  [ "$itag" = "315" ] || fail "jq дефолт: должен быть максимум (315), получено $itag"
  for q in low:160 mid:137 high:315; do
    quality="${q%%:*}"; want="${q##*:}"
    _z2r_media_select_jq "$FIX" "$quality" > "$TMP_DIR/sel.$quality" 2>/dev/null \
      || fail "jq-селектор упал на $quality"
    itag="$(sel_field "$TMP_DIR/sel.$quality" 9)"
    [ "$itag" = "$want" ] || fail "jq $quality: itag=$itag, ожидался $want"
    atag="$(sel_field "$TMP_DIR/sel.$quality" 5)"
    [ "$atag" = "140" ] || fail "jq $quality: audio itag=$atag, ожидался 140 (audio не трогаем)"
  done
  # битрейт — 12-е поле
  br="$(sel_field "$TMP_DIR/sel.high" 12)"
  [ "$br" = "18000000" ] || fail "jq: битрейт видео не в выводе ($br)"
else
  echo "skip: jq недоступен — прогон jq-веток оставлен CI/роутеру"
fi

# --- 4. jsonfilter-селектор (если есть — на роутерах) ---------------------------

if command -v jsonfilter >/dev/null 2>&1; then
  mkdir -p "$TMP_DIR/jf.dir"
  _z2r_media_select_jsonfilter "$FIX" "$TMP_DIR/jf.dir" > "$TMP_DIR/jsel.def" 2>/dev/null \
    || fail "jsonfilter упал на дефолте"
  itag="$(sel_field "$TMP_DIR/jsel.def" 9)"
  [ "$itag" = "315" ] || fail "jsonfilter дефолт: должен быть максимум (315), получено $itag"
  for q in low:160 mid:137 high:315; do
    quality="${q%%:*}"; want="${q##*:}"
    _z2r_media_select_jsonfilter "$FIX" "$TMP_DIR/jf.dir" "$quality" > "$TMP_DIR/jsel.$quality" 2>/dev/null \
      || fail "jsonfilter-селектор упал на $quality"
    itag="$(sel_field "$TMP_DIR/jsel.$quality" 9)"
    [ "$itag" = "$want" ] || fail "jsonfilter $quality: itag=$itag, ожидался $want"
  done
else
  echo "skip: jsonfilter недоступен — прогон веток оставлен OpenWRT-ВМ"
fi

echo "media quality smoke ok"
