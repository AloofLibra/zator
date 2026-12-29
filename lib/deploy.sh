# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# Развёртывание zator из tar-архивов релизов GitHub или локальных файлов.
# Источник: releases/download/<tag>/zator-<variant>.tar.gz (core|webui|full).
# Архивы собирает webui-src/scripts/pack-zator-tar.mjs; карта файлов и классы
# защиты — в manifest.tsv внутри архива:
#   path|dest|class|sha256|size|exec, class = auto|keep-if-exists|payload.
#
# Модуль самодостаточен: z2r.sh source-ит его для меню, лаунчер z2r вызывает
# standalone: /opt/zator/z2r_lib/deploy.sh from-tar <файл|url> [variant] [tag].
# Файл обязан парситься и работать под busybox sh: при недоступном bash
# (наблюдалось на Merlin после сбоя монтирования Entware) лаунчер выполняет
# его под ash, где bash-измы дают «syntax error: bad substitution». Запрещены
# ${var^^}/${var,,}, ${!var}, ${BASH_SOURCE}, RETURN-ловушки, массивы;
# охраняется tests/deploy_tar_smoke.sh.

ZATOR_ROOT="${ZATOR_ROOT:-/opt/zator}"
ZAPRET2_ROOT="${ZAPRET2_ROOT:-/opt/zapret2}"
DEPLOY_CACHE_DIR="$ZATOR_ROOT/extra_strats/cache/deploy"
DEPLOY_VERSION_FILE="$DEPLOY_CACHE_DIR/version.env"
DEPLOY_LATEST_FILE="$DEPLOY_CACHE_DIR/latest.env"
DEPLOY_PAYLOAD_DIR="$ZATOR_ROOT/.deploy-payload"
DEPLOY_MANIFEST_REL="extra_strats/cache/deploy/manifest.tsv"
DEPLOY_MARGIN_KB="${Z2R_DEPLOY_MARGIN_KB:-8192}"
DEPLOY_SLACK_KB="${Z2R_DEPLOY_SLACK_KB:-1024}"
DEPLOY_RELEASES_LIST="/tmp/z2r_deploy_releases.txt"
Z2R_SCRIPT_DEST="${Z2R_SCRIPT_DEST:-/opt/z2r.sh}"

# Манифест хранит канонические dest (/opt/zator/..., /opt/z2r.sh); при
# переопределённых корнях (тесты, staging) пути перегоняются сюда.
deploy_dest_for() {
  case "$1" in
    /opt/z2r.sh) printf '%s' "$Z2R_SCRIPT_DEST" ;;
    /opt/zator/*) printf '%s/%s' "$ZATOR_ROOT" "${1#/opt/zator/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# цвета и сеть определены в z2r.sh; при standalone-вызове даём минимум
if [ -z "${yellow:-}" ]; then
  plain='' red='' green='' yellow='' Fyellow='' Fcyan='' Bred='' Fplain=''
fi
if ! command -v z2r_fetch_url_to_file >/dev/null 2>&1; then
  z2r_fetch_url_to_file() {
    local dest="$1" url="$2" attempt
    for attempt in 1 2 3; do
      if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 -o "$dest" "$url" && return 0
      elif command -v wget >/dev/null 2>&1; then
        wget -q -T 10 -O "$dest" "$url" && return 0
      else
        return 127
      fi
      rm -f "$dest"
      [ "$attempt" -lt 3 ] && sleep 2
    done
    return 1
  }
fi

if ! command -v ui_is_number_in_range >/dev/null 2>&1; then
  ui_is_number_in_range() {
    case "$2" in ''|*[!0-9]*) return 1 ;; esac
    case "$3" in ''|*[!0-9]*) return 1 ;; esac
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
  }
fi

deploy_sources_file() {
  printf '%s/extra_strats/cache/deploy/sources.env' "${ZATOR_ROOT:-/opt/zator}"
}

deploy_releases_base() {
  if [ -n "${Z2R_RELEASES_BASE:-}" ]; then
    printf '%s' "$Z2R_RELEASES_BASE"
    return 0
  fi
  local mirror
  mirror="$(deploy_env_get "$(deploy_sources_file)" RELEASES_MIRROR)"
  if [ -n "$mirror" ]; then
    printf '%s' "$mirror"
    return 0
  fi
  local base="${Z2R_PROJECT_RAW_BASE:-}"
  # CGI и прямой запуск z2r.sh не наследуют env лаунчера: репозиторий берём
  # из его же конфига (RAW_URL пишет туда лаунчер с URL-аргументом форка).
  if [ -z "$base" ] && [ -f "${Z2R_CONF:-/opt/z2r.conf}" ]; then
    base="$(deploy_env_get "${Z2R_CONF:-/opt/z2r.conf}" RAW_URL)"
  fi
  [ -n "$base" ] || base="https://raw.githubusercontent.com/AloofLibra/zator/zator"
  local owner repo
  owner="$(printf '%s' "$base" | cut -d/ -f4)"
  repo="$(printf '%s' "$base" | cut -d/ -f5)"
  if [ -n "$owner" ] && [ -n "$repo" ]; then
    printf 'https://github.com/%s/%s/releases/download' "$owner" "$repo"
  else
    printf 'https://github.com/AloofLibra/zator/releases/download'
  fi
}

deploy_env_get() {
  # всегда rc=0, отсутствие файла = пустое значение: присваивания без защиты
  # не должны ронять вызывающий скрипт под set -e
  local file="$1" key="$2" line deploy_value=''
  # Короткие env-файлы меню: не запускать grep и head на каждое поле.
  if [ -f "$file" ] && [ -r "$file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        "$key="*)
          line=${line#*=}
          line=${line#\"}
          deploy_value=${line%\"}
          break ;;
      esac
    done 2>/dev/null < "$file" || :
  fi
  # Третий аргумент — имя переменной вызывающего кода: без $(...) и eval.
  if [ -n "${3:-}" ]; then
    IFS= read -r "$3" <<EOF
$deploy_value
EOF
  else
    printf '%s' "$deploy_value"
  fi
  return 0
}

deploy_version_field() { deploy_env_get "$DEPLOY_VERSION_FILE" "$@"; }
deploy_latest_field() { deploy_env_get "$DEPLOY_LATEST_FILE" "$@"; }

deploy_json_str() {
  sed -n "s/^.*\"$2\": *\"\([^\"]*\)\".*$/\1/p" "$1" | head -n1
}

deploy_asset_field() {
  local file="$1" variant="$2" key="$3" section
  section="$(awk -v v="\"${variant}\":" 'index($0, v) > 0 {inb = 1; next} inb && index($0, "}") > 0 {exit} inb {print}' "$file")"
  printf '%s\n' "$section" | sed -n "s/^.*\"${key}\": *\"\([^\"]*\)\".*$/\1/p" | head -n1
  printf '%s\n' "$section" | sed -n "s/^.*\"${key}\": *\([0-9][0-9]*\).*$/\1/p" | head -n1
}

# Верхний регистр имени варианта ассета: ${var^^} — bash-изм и под busybox sh
# падает bad substitution, поэтому явная таблица трёх известных вариантов.
deploy_asset_upper() {
  case "$1" in
    core) printf 'CORE' ;;
    webui) printf 'WEBUI' ;;
    full) printf 'FULL' ;;
    *) printf '%s' "$1" ;;
  esac
}

# Забирает latest.json релиза <tag> и заполняет DEPLOY_META_* по сборке и
# DEPLOY_META_ASSET_<VARIANT>_{SIZE,SHA,UNPACKED} по ассетам.
deploy_fetch_release_meta() {
  local tag="$1"
  local tmp="/tmp/z2r_deploy_meta_$$.json"
  rm -f "$tmp"
  if ! z2r_fetch_url_to_file "$tmp" "$(deploy_releases_base)/${tag}/latest.json"; then
    rm -f "$tmp"
    return 1
  fi
  DEPLOY_META_RELEASE="$(deploy_json_str "$tmp" release)"
  DEPLOY_META_BUILD_DATE="$(deploy_json_str "$tmp" buildDate)"
  DEPLOY_META_ZATOR_SHA="$(deploy_json_str "$tmp" zatorSha)"
  DEPLOY_META_WEBUI_SHA="$(deploy_json_str "$tmp" webuiSha)"
  DEPLOY_META_ZATOR_DATE="$(deploy_json_str "$tmp" zatorDate)"
  DEPLOY_META_WEBUI_DATE="$(deploy_json_str "$tmp" webuiDate)"
  local v u
  for v in core webui full; do
    u="$(deploy_asset_upper "$v")"
    eval "DEPLOY_META_ASSET_${u}_SIZE=\"\$(deploy_asset_field \"\$tmp\" \"\$v\" size)\""
    eval "DEPLOY_META_ASSET_${u}_SHA=\"\$(deploy_asset_field \"\$tmp\" \"\$v\" sha256)\""
    eval "DEPLOY_META_ASSET_${u}_UNPACKED=\"\$(deploy_asset_field \"\$tmp\" \"\$v\" unpackedSize)\""
  done
  rm -f "$tmp"
  [ -n "$DEPLOY_META_RELEASE" ]
}

# Пофайловые (raw) установки/обновления живут без version.env: шапка меню и
# панель показывают пустые версии, сравнивать обновления не с чем. Заполняем
# один раз датой коммита ветки (её z2r.sh и так получает для «zeefeer
# обновлен»). Существующий version.env не трогаем; дата неизвестна — пропуск.
deploy_version_bootstrap() {
  local date="${1:-}" vf
  [ -n "$date" ] || return 0
  vf="$DEPLOY_VERSION_FILE"
  if [ -f "$vf" ] && grep -q '^ZATOR_DATE=' "$vf"; then
    return 0
  fi
  mkdir -p "$DEPLOY_CACHE_DIR"
  {
    printf 'ZATOR_VERSION="branch"\nZATOR_DATE="%s"\n' "$date"
    if [ -e "$ZATOR_ROOT/webui/run-webui.sh" ]; then
      printf 'WEBUI_VERSION="branch"\nWEBUI_DATE="%s"\n' "$date"
    fi
    printf 'TRACKING="latest"\n'
  } > "${vf}.tmp.$$" && mv -f "${vf}.tmp.$$" "$vf"
  return 0
}

# Перезапись кэша latest.env из DEPLOY_META_* (заполняются
# deploy_fetch_release_meta или точечным фетчем веб-панели).
deploy_latest_write_cache() {  mkdir -p "$DEPLOY_CACHE_DIR"
  cat > "${DEPLOY_LATEST_FILE}.tmp" <<EOF
LATEST_RELEASE="$DEPLOY_META_RELEASE"
LATEST_BUILD_DATE="$DEPLOY_META_BUILD_DATE"
LATEST_ZATOR_DATE="$DEPLOY_META_ZATOR_DATE"
LATEST_WEBUI_DATE="$DEPLOY_META_WEBUI_DATE"
LATEST_ZATOR_SHA="$DEPLOY_META_ZATOR_SHA"
LATEST_WEBUI_SHA="$DEPLOY_META_WEBUI_SHA"
LATEST_CHECKED_AT="$(date -u '+%Y-%m-%d %H:%M')"
EOF
  mv -f "${DEPLOY_LATEST_FILE}.tmp" "$DEPLOY_LATEST_FILE"
}

deploy_check_latest() {
  DEPLOY_UPDATE_ZATOR=0
  DEPLOY_UPDATE_WEBUI=0
  if ! deploy_fetch_release_meta latest; then
    echo -e "${yellow}Не достучались до сервера обновлений.${plain}"
    if [ -n "$(deploy_env_get "$(deploy_sources_file)" RELEASES_MIRROR)" ]; then
      echo -e "${yellow}Проверьте зеркало или сбросьте источник: п.5 -> п.10.${plain}"
    fi
    return 1
  fi
  deploy_latest_write_cache

  local zator_sha webui_sha
  zator_sha="$(deploy_version_field ZATOR_SHA)"
  webui_sha="$(deploy_version_field WEBUI_SHA)"
  [ -n "$zator_sha" ] && [ "$zator_sha" != "$DEPLOY_META_ZATOR_SHA" ] && DEPLOY_UPDATE_ZATOR=1
  # без установленной панели обновлять нечего: WEBUI_SHA в version.env
  # присутствует даже на core-установках (общая сборка)
  if [ -e "$ZATOR_ROOT/webui/run-webui.sh" ]; then
    [ -n "$webui_sha" ] && [ "$webui_sha" != "$DEPLOY_META_WEBUI_SHA" ] && DEPLOY_UPDATE_WEBUI=1
  fi
  if [ "$DEPLOY_UPDATE_ZATOR" = 1 ] || [ "$DEPLOY_UPDATE_WEBUI" = 1 ]; then
    if [ -n "$DEPLOY_META_RELEASE" ]; then
      echo -e "${yellow}Есть обновление (релиз ${green}$DEPLOY_META_RELEASE${yellow}):${plain}"
    else
      echo -e "${yellow}Есть обновление:${plain}"
    fi
    [ "$DEPLOY_UPDATE_ZATOR" = 1 ] && echo -e "  zator от ${green}$DEPLOY_META_ZATOR_DATE${plain}"
    [ "$DEPLOY_UPDATE_WEBUI" = 1 ] && echo -e "  Web-панель от ${green}$DEPLOY_META_WEBUI_DATE${plain}"
  else
    echo -e "${green}Обновлений нет (релиз $DEPLOY_META_RELEASE).${plain}"
  fi
  return 0
}

free_kb() {
  df -Pk "$1" 2>/dev/null | awk 'NR==2 {print $4}'
}

deploy_check_memory() {
  local available
  available="$(awk '/^MemAvailable:/ {a=$2; found=1} /^MemFree:/ {f=$2} END {if (found) print a; else if (f != "") print f}' /proc/meminfo 2>/dev/null)"
  if [ -z "$available" ]; then
    echo -e "${yellow}Не удалось определить доступную ОЗУ. Проверка пропущена.${plain}"
    return 0
  fi
  if [ "$available" -lt 16384 ]; then
    echo -e "${red}Недостаточно оперативной памяти: доступно $available КБ, нужно не менее 16 МБ.${plain}"
    return 1
  fi
}

deploy_confirm_economy() {
  local answer
  echo -e "${yellow}Для обычного обновления недостаточно свободной памяти или места на /opt.${plain}" >&2
  echo -e "${yellow}Экономный режим временно остановит zapret2 и удалит старые файлы перед записью новых.${plain}" >&2
  echo -e "${red}При отключении питания или перезагрузке во время записи файл может пропасть. Может потребоваться ручное восстановление установки: резервная копия в /tmp тоже потеряется.${plain}" >&2
  if [ ! -t 0 ]; then
    echo "Экономный режим требует подтверждения в интерактивном терминале. Обновление отменено." >&2
    return 1
  fi
  printf 'Воспользоваться экономным режимом? 1 — да, Enter — отмена: ' >&2
  IFS= read -r answer || return 1
  [ "$answer" = 1 ]
}

# Выбор режима staging по свободному месту:
#   A — staging в /tmp (архив + развёрнутое одновременно);
#   B — staging на /opt (архив + развёрнутое на разделе установки);
#   C — без хранения архива: распаковка в новый каталог с послеченной сверкой;
#   D — экономное обновление core: staging в /tmp, замена без второй копии на /opt.
deploy_space_mode_select() {
  local archive_kb="$1" unpacked_kb="$2"
  DEPLOY_MODE=""
  local tmp_free opt_free
  tmp_free="$(free_kb /tmp)"
  opt_free="$(free_kb "$ZATOR_ROOT")"
  if [ "${DEPLOY_ECONOMY:-0}" = 1 ]; then
    if [ -z "$tmp_free" ] || [ "$tmp_free" -lt "$((unpacked_kb + 512))" ]; then
      echo -e "${red}Недостаточно места в /tmp для экономного обновления.${plain}"
      return 1
    fi
    DEPLOY_MODE=D
    return 0
  fi
  if [ -z "$tmp_free" ] || [ -z "$opt_free" ]; then
    echo -e "${yellow}Не удалось определить свободное место (df). Проверки пропущены.${plain}"
    DEPLOY_MODE=A
    return 0
  fi
  local need="$((unpacked_kb + DEPLOY_MARGIN_KB + DEPLOY_SLACK_KB))"
  # При staging в /tmp на /opt нужны только рост файлов и временная копия одного файла.
  if [ "$tmp_free" -ge "$((archive_kb + unpacked_kb + 512))" ]; then
    need=5120
    if [ ! -d "$ZATOR_ROOT/z2r_lib" ] && [ "$((unpacked_kb + DEPLOY_SLACK_KB))" -gt "$need" ]; then
      need="$((unpacked_kb + DEPLOY_SLACK_KB))"
    fi
  fi
  if [ "$opt_free" -lt "$need" ]; then
    echo -e "${red}Недостаточно места на разделе /opt: свободно $opt_free КБ, нужно не менее $need КБ.${plain}"
    return 1
  fi
  if [ "$tmp_free" -ge "$((archive_kb + unpacked_kb + 512))" ]; then
    DEPLOY_MODE=A
  elif [ "$opt_free" -ge "$((archive_kb + unpacked_kb + DEPLOY_MARGIN_KB + DEPLOY_SLACK_KB))" ]; then
    echo -e "${yellow}Мало места в /tmp — staging будет на /opt.${plain}"
    DEPLOY_MODE=B
  else
    echo -e "${yellow}Совсем мало места — установка без хранения архива, с пофайловой сверкой.${plain}"
    DEPLOY_MODE=C
  fi
}

deploy_gzip_ok() {
  # od есть не везде (OpenWrt): gzip -t сам ловит и HTML-страницы, и битые архивы
  gzip -t "$1" 2>/dev/null || { echo -e "${red}Файл не является gzip-архивом (возможно, страница ошибки).${plain}"; return 1; }
}

# члены архива не должны выбираться за пределы каталога распаковки
deploy_tar_paths_ok() {
  tar -tzf "$1" 2>/dev/null | while IFS= read -r entry; do
    case "$entry" in
      /*|../*|*/../*|*/..) exit 1 ;;
    esac
  done
}

file_sha256() {
  sha256sum "$1" 2>/dev/null | awk '{print $1}'
}

deploy_download_archive() {
  local dest="$1" tag="$2" variant="$3"
  local url="${4:-}" expected
  if [ -z "$url" ]; then
    url="$(deploy_releases_base)/${tag}/zator-${variant}.tar.gz"
  fi
  if ! z2r_fetch_url_to_file "$dest" "$url"; then
    echo -e "${red}Не удалось скачать архив zator-${variant}.tar.gz (релиз $tag).${plain}"
    return 1
  fi
  local meta_key="DEPLOY_META_ASSET_$(deploy_asset_upper "$variant")_SHA"
  eval "expected=\"\${${meta_key}:-}\""
  if [ -n "$expected" ] && command -v sha256sum >/dev/null 2>&1; then
    if [ "$(file_sha256 "$dest")" != "$expected" ]; then
      echo -e "${red}Контрольная сумма архива не совпала.${plain}"
      rm -f "$dest"
      return 1
    fi
  fi
}

deploy_unpack() {
  local archive="$1" dir="$2"
  mkdir -p "$dir"
  if tar -xzf "$archive" -C "$dir" 2>/dev/null; then
    return 0
  fi
  (cd "$dir" && tar -xzf "$archive")
}

deploy_stream_unpack() {
  local url="$1" dir="$2"
  mkdir -p "$dir"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 10 "$url" | tar -xz -C "$dir"
  else
    wget -q -T 10 -O - "$url" | tar -xz -C "$dir"
  fi
}

deploy_verify_staging() {
  local dir="$1" failed=0 checked=0
  local manifest="$dir/$DEPLOY_MANIFEST_REL"
  if [ ! -f "$manifest" ]; then
    echo -e "${red}В архиве нет манифеста — отказ разворачивать.${plain}"
    return 1
  fi
  if ! command -v sha256sum >/dev/null 2>&1; then
    echo -e "${yellow}sha256sum недоступен — сверка пропущена.${plain}"
    return 0
  fi
  local path dest cls sha size exec
  while IFS='|' read -r path dest cls sha size exec; do
    case "$path" in ''|'#'*) continue ;; esac
    checked=$((checked + 1))
    if [ ! -f "$dir/$path" ] || [ "$(file_sha256 "$dir/$path")" != "$sha" ]; then
      echo -e "${red}Повреждён файл в архиве: $path${plain}"
      failed=$((failed + 1))
    fi
  done < "$manifest"
  if [ "$failed" -ne 0 ]; then
    echo -e "${red}Сверка не пройдена: $failed из $checked файлов.${plain}"
    return 1
  fi
  echo -e "${green}Сверка архива пройдена ($checked файлов).${plain}"
}

deploy_install_file() {
  local src="$1" dest="$2" exec="$3" tmp="${dest}.z2rtmp.$$" expected="${4:-}"
  mkdir -p "$(dirname "$dest")" || return 1
  if [ "${DEPLOY_MODE:-}" = D ]; then
    # shortcut: при потере питания между rm и cp файл пропадёт; для атомарной замены нужен свободный диск.
    [ ! -L "$dest" ] || return 1
    DEPLOY_RESTORE_EXISTS=0
    if [ -e "$dest" ]; then
      [ -f "$dest" ] || return 1
      DEPLOY_RESTORE_SHA="$(file_sha256 "$dest")"
      [ -n "$DEPLOY_RESTORE_SHA" ] || return 1
      cp -p "$dest" "$tmpbase/old-file" || return 1
      [ "$(file_sha256 "$tmpbase/old-file")" = "$DEPLOY_RESTORE_SHA" ] || return 1
      DEPLOY_RESTORE_EXISTS=1
    fi
    DEPLOY_RESTORE_DEST="$dest"
    rm -f "$dest" || return 1
    sync
    cp "$src" "$dest" || return 1
    [ -n "$expected" ] && [ "$(file_sha256 "$dest")" = "$expected" ] || return 1
    if [ "$exec" = 1 ]; then chmod 755 "$dest"; else chmod 644 "$dest"; fi || return 1
    DEPLOY_RESTORE_DEST=""
    rm -f "$tmpbase/old-file"
    return 0
  fi
  rm -f "$tmp"
  cp "$src" "$tmp" || return 1
  mv -f "$tmp" "$dest" || return 1
  if [ "$exec" = "1" ]; then chmod 755 "$dest"; else chmod 644 "$dest"; fi
}

deploy_restore_file() {
  [ -n "${DEPLOY_RESTORE_DEST:-}" ] || return 0
  rm -f "$DEPLOY_RESTORE_DEST" || return 1
  if [ "$DEPLOY_RESTORE_EXISTS" = 1 ]; then
    cp -p "$tmpbase/old-file" "$DEPLOY_RESTORE_DEST" || return 1
    [ "$(file_sha256 "$DEPLOY_RESTORE_DEST")" = "$DEPLOY_RESTORE_SHA" ] || return 1
  fi
  DEPLOY_RESTORE_DEST=""
}

deploy_fix_interpreters() {
  local bash_bin f
  [ -x /opt/bin/bash ] || return 0
  bash_bin=/opt/bin/bash
  for f in "$ZATOR_ROOT/webui/run-webui.sh" "$ZATOR_ROOT"/webui/cgi-bin/*; do
    [ -f "$f" ] || continue
    sed -i "1s|^#!.*bash\$|#!$bash_bin|" "$f"
  done
}

deploy_webui_running() {
  [ -x "$ZATOR_ROOT/webui/run-webui.sh" ] || return 1
  case "$("$ZATOR_ROOT/webui/run-webui.sh" status 2>/dev/null)" in
    running:*) return 0 ;;
    *) return 1 ;;
  esac
}

deploy_write_version() {
  local new_env="$1" has_core="$2" has_webui="$3" tracking="$4"
  mkdir -p "$DEPLOY_CACHE_DIR"
  local zver zdate zcommit zsha wver wdate wsha
  zver="$(deploy_env_get "$new_env" ZATOR_VERSION)"
  zdate="$(deploy_env_get "$new_env" ZATOR_DATE)"
  zcommit="$(deploy_env_get "$new_env" ZATOR_COMMIT)"
  zsha="$(deploy_env_get "$new_env" ZATOR_SHA)"
  wver="$(deploy_env_get "$new_env" WEBUI_VERSION)"
  wdate="$(deploy_env_get "$new_env" WEBUI_DATE)"
  wsha="$(deploy_env_get "$new_env" WEBUI_SHA)"
  if [ "$has_core" != 1 ]; then
    zver="$(deploy_version_field ZATOR_VERSION)"
    zdate="$(deploy_version_field ZATOR_DATE)"
    zcommit="$(deploy_version_field ZATOR_COMMIT)"
    zsha="$(deploy_version_field ZATOR_SHA)"
  fi
  if [ "$has_webui" != 1 ]; then
    wver="$(deploy_version_field WEBUI_VERSION)"
    wdate="$(deploy_version_field WEBUI_DATE)"
    wsha="$(deploy_version_field WEBUI_SHA)"
  fi
  if [ -z "$tracking" ]; then tracking="$(deploy_version_field TRACKING)"; fi
  [ -n "$tracking" ] || tracking="latest"
  cat > "${DEPLOY_VERSION_FILE}.tmp" <<EOF || return 1
ZATOR_VERSION="${zver:-unknown}"
ZATOR_DATE="${zdate:-}"
ZATOR_COMMIT="${zcommit:-}"
ZATOR_SHA="${zsha:-}"
WEBUI_VERSION="${wver:-unknown}"
WEBUI_DATE="${wdate:-}"
WEBUI_SHA="${wsha:-}"
TRACKING="${tracking}"
EOF
  mv -f "${DEPLOY_VERSION_FILE}.tmp" "$DEPLOY_VERSION_FILE"
}

# Общие завершающие шаги, когда дерево архива уже на месте:
# сохранение манифеста, слияние version.env, шебанги webui, рестарт webui.
deploy_post_apply() {
  local tree="$1" tracking="$2" z2r_updated="$3" webui_updated="$4" core_updated="${5:-0}"
  local has_core=0 has_webui=0 name
  if [ -e "$tree/_root/z2r.sh" ] || [ -d "$tree/z2r_lib" ]; then has_core=1; fi
  if [ -e "$tree/webui/run-webui.sh" ]; then has_webui=1; fi
  case "$has_core$has_webui" in
    10) name=core ;;
    01) name=webui ;;
    *) name=full ;;
  esac
  mkdir -p "$DEPLOY_CACHE_DIR" || return 1
  # раздельные манифесты по компонентам: webui-деплой освежает только свой,
  # целостность проверяет оба без ложных «изменено»
  if [ "$has_core" = 1 ]; then
    awk -F'|' '$1 ~ /^#/ || $1 !~ /^webui\// {print}' "$tree/$DEPLOY_MANIFEST_REL" > "$DEPLOY_CACHE_DIR/manifest.core.tsv" || return 1
  fi
  if [ "$has_webui" = 1 ]; then
    awk -F'|' '$1 ~ /^#/ || $1 ~ /^webui\// {print}' "$tree/$DEPLOY_MANIFEST_REL" > "$DEPLOY_CACHE_DIR/manifest.webui.tsv" || return 1
  fi
  rm -f "$DEPLOY_CACHE_DIR/manifest.full.tsv" "$DEPLOY_CACHE_DIR/manifest.full.json"
  if [ -f "$tree/extra_strats/cache/deploy/manifest.json" ]; then
    cp -f "$tree/extra_strats/cache/deploy/manifest.json" "$DEPLOY_CACHE_DIR/manifest.${name}.json" || return 1
  fi
  deploy_write_version "$tree/extra_strats/cache/deploy/version.env" "$has_core" "$has_webui" "$tracking" || return 1

  # Platform binaries and the zapret2 startup callback are installed separately
  # from the runtime package assets; restore both on core updates.
  if [ "$has_core" = 1 ] && [ -r "$ZATOR_ROOT/z2r_lib/googlevideo_ips.sh" ]; then
    # A self-update may have replaced this library after the running menu
    # already sourced an older copy; use the freshly deployed implementation.
    . "$ZATOR_ROOT/z2r_lib/googlevideo_ips.sh" || true
    if type googlevideo_listener_hook_install >/dev/null 2>&1; then
      googlevideo_listener_hook_install || echo "Не удалось восстановить запуск Googlevideo DNS listener." >&2
    fi
    if type googlevideo_sniffer_install >/dev/null 2>&1; then
      googlevideo_sniffer_install || echo "Не удалось обновить Googlevideo DNS sniffer." >&2
    fi
    # A tar update does not necessarily restart zapret2 (for example, when
    # config.default is unchanged), so its custom-daemon callback may never
    # run. Start the collector directly after restoring its assets; it checks
    # the live config itself and does not restart nfqws2.
    if [ -x "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" ]; then
      "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" start \
        || echo "Не удалось запустить Googlevideo DNS listener после обновления." >&2
    fi
  fi

  if [ "$webui_updated" = 1 ]; then
    deploy_fix_interpreters
    if deploy_webui_running; then
      "$ZATOR_ROOT/webui/run-webui.sh" restart >/dev/null 2>&1 || true
      echo -e "${green}Web-панель перезапущена.${plain}"
    fi
  fi
  # Подсказка — только там, где меню не может перезапустить само себя (нет
  # маркера: standalone-режим лаунчера, CGI, тесты). В меню z2r.sh вместо неё
  # срабатывает z2r_relaunch.
  if [ "$z2r_updated" = 1 ] && [ -z "${Z2R_DEPLOY_RESTART_MARK:-}" ]; then
    echo -e "${yellow}z2r.sh обновлён — перезапустите меню, чтобы изменения вступили в силу.${plain}"
  fi
  # Маркер для меню (просьба владельца): работающее меню один раз загрузило
  # z2r.sh и z2r_lib/*.sh и после деплоя продолжает работать со старыми
  # функциями, а подсказку «перезапустите меню» пользователи не читали. Деплой
  # знает, что заменил; z2r.sh (deploy_consume_restart_mark → z2r_relaunch)
  # перезапускает само себя. Последний шаг: только полностью успешный деплой.
  if [ "$core_updated" = 1 ] && [ -n "${Z2R_DEPLOY_RESTART_MARK:-}" ]; then
    : > "$Z2R_DEPLOY_RESTART_MARK" 2>/dev/null || true
  fi
}

# Маркер «деплой заменил z2r.sh или z2r_lib/*.sh» (ставит deploy_post_apply):
# меню перезапускает само себя — z2r_relaunch в z2r.sh. Вызывается в начале
# каждой итерации подменю обновления. Без z2r_relaunch (standalone-режим
# лаунчера) маркер просто снимается.
deploy_consume_restart_mark() {
  [ -n "${Z2R_DEPLOY_RESTART_MARK:-}" ] && [ -e "$Z2R_DEPLOY_RESTART_MARK" ] || return 0
  rm -f "$Z2R_DEPLOY_RESTART_MARK" 2>/dev/null || true
  type z2r_relaunch >/dev/null 2>&1 || return 0
  z2r_relaunch
}

# Не спрашивать в CGI/автообновлении; свежая установка предложит jq в get_repo.
deploy_offer_media_jq() {
  [ -t 0 ] && [ -f "$ZAPRET2_ROOT/config" ] || return 0
  [ -f "$ZATOR_ROOT/z2r_lib/youtube_media.sh" ] || return 0
  (
    . "$ZATOR_ROOT/z2r_lib/youtube_media.sh"
    z2r_media_offer_jq
  ) || true
}

# Платформа нужна только Keenetic-ветке (init + WAN). Её неудача НЕ должна
# отменять применение config.default: урезанный standalone-payload без
# z2r_lib/config.sh оставляет hardware пустым, keenetic-ветка пропускается.
deploy_platform_ensure() {
  local config_lib
  if ! type z2r_detect_platform >/dev/null 2>&1 || ! type config_keenetic_init_sync >/dev/null 2>&1; then
    config_lib="$ZATOR_ROOT/z2r_lib/config.sh"
    [ -r "$config_lib" ] || config_lib="$ZAPRET2_ROOT/z2r_lib/config.sh"
    if [ -r "$config_lib" ]; then
      . "$config_lib" || echo -e "${yellow}Не удалось загрузить $config_lib: платформа не определена.${plain}"
    else
      echo -e "${yellow}Не найден z2r_lib/config.sh: платформа не определена, init Keenetic не обновится.${plain}"
      return 0
    fi
    if ! type z2r_detect_platform >/dev/null 2>&1; then
      echo -e "${yellow}config.sh без z2r_detect_platform: платформа не определена.${plain}"
      return 0
    fi
  fi
  [ "${Z2R_PLATFORM_DETECTED:-}" = 1 ] && return 0
  [ -n "${OSystem:-}" ] && [ -n "${release:-}" ] && return 0
  z2r_detect_platform || echo -e "${yellow}Не удалось определить платформу: init Keenetic не обновится.${plain}"
  return 0
}

# Режимы A/B/D: пофайловая установка из staging; совпадающие SHA256 пропускаются во всех трёх.
deploy_apply_staging() {
  local staging="$1" tracking="$2"
  local manifest="$staging/$DEPLOY_MANIFEST_REL"
  local path dest cls sha size exec z2r_updated=0 webui_updated=0 core_updated=0 kept=0 installed=0 unchanged=0
  while IFS='|' read -r path dest cls sha size exec; do
    case "$path" in ''|'#'*) continue ;; esac
    case "$path" in /*|../*|*/../*|*/..)
      echo -e "${red}Недопустимый путь в манифесте: $path${plain}"
      return 1
      ;;
    esac
    case "$dest" in */../*|*/..)
      echo -e "${red}Недопустимый dest в манифесте: $dest${plain}"
      return 1 ;;
    esac
    case "$dest" in
      /opt/zator/*|/opt/z2r.sh) ;;
      *)
        echo -e "${red}Недопустимый dest в манифесте: $dest${plain}"
        return 1
        ;;
    esac
    dest="$(deploy_dest_for "$dest")"
    if [ "$cls" = "keep-if-exists" ] && [ -e "$dest" ]; then
      kept=$((kept + 1))
      continue
    fi
    if [ -f "$dest" ] && [ ! -L "$dest" ] && command -v sha256sum >/dev/null 2>&1 && [ "$(file_sha256 "$dest")" = "$sha" ]; then
      unchanged=$((unchanged + 1))
      continue
    fi
    if ! deploy_install_file "$staging/$path" "$dest" "$exec" "$sha"; then
      echo -e "${red}Не удалось установить $dest${plain}"
      return 1
    fi
    [ "$dest" = "$Z2R_SCRIPT_DEST" ] && z2r_updated=1
    # Заменён z2r.sh или файл библиотеки: работающее меню держит старую копию
    # в памяти — маркер на самоперезапуск (см. deploy_post_apply).
    case "$dest" in "$Z2R_SCRIPT_DEST"|"$ZATOR_ROOT"/z2r_lib/*) core_updated=1 ;; esac
    case "$dest" in "$ZATOR_ROOT"/webui/*) webui_updated=1 ;; esac
    installed=$((installed + 1))
  done < "$manifest"
  echo -e "${green}Установлено файлов: $installed, без изменений: $unchanged, сохранено пользовательских: $kept.${plain}"
  if [ -d "$staging/webui/www" ]; then
    mkdir -p "$ZATOR_ROOT/webui/www"
    if [ ! -L "$ZATOR_ROOT/webui/www/cgi-bin" ]; then
      rm -rf "$ZATOR_ROOT/webui/www/cgi-bin"
      ln -sfn ../cgi-bin "$ZATOR_ROOT/webui/www/cgi-bin" 2>/dev/null || true
    fi
  fi
  deploy_post_apply "$staging" "$tracking" "$z2r_updated" "$webui_updated" "$core_updated" || return 1
  # config.default применяется только из core/full-архива: webui-only деплой
  # не должен трогать живой конфиг и эталон. Без проверки deploy_apply_config_default
  # срабатывает на устаревший payload от прошлого полного релиза (бэкап-промпт,
  # рестарт zapret2 при обычном обновлении панели).
  if [ "${DEPLOY_MODE:-}" != D ] && { [ -e "$staging/_root/z2r.sh" ] || [ -d "$staging/z2r_lib" ]; }; then
    deploy_apply_config_default || return 1
    deploy_offer_media_jq
  fi
}

# Режим C: наполнение нового дерева из старого. Перенос делается hardlink'ами
# (ln -f), а не mv: старое дерево остаётся целым до финального rm, любой сбой
# на этом этапе откатывается простым возвратом rename. Файлы манифеста класса
# auto не переносятся (новая версия уже в дереве), keep-if-exists заменяет
# копию из архива линком на пользовательский файл.
deploy_carry_over_old() {
  local old="$1" new="$2" manifest="$3"
  local rel cls
  (cd "$old" 2>/dev/null && find . \( -type f -o -type l \) 2>/dev/null) | sed 's#^./##' | while read -r rel; do
    [ -n "$rel" ] || continue
    cls="$(awk -F'|' -v p="$rel" '$1 == p {print $3; exit}' "$manifest")"
    if [ -n "$cls" ] && [ "$cls" != "keep-if-exists" ]; then
      continue
    fi
    mkdir -p "$new/$(dirname "$rel")"
    if [ "$cls" = "keep-if-exists" ]; then
      if [ -e "$old/$rel" ] || [ -L "$old/$rel" ]; then
        rm -f "$new/$rel"
        ln -f "$old/$rel" "$new/$rel" 2>/dev/null || cp -af "$old/$rel" "$new/$rel"
      fi
    elif [ -L "$old/$rel" ]; then
      ln -sfn "$(readlink "$old/$rel")" "$new/$rel" 2>/dev/null || true
    else
      ln -f "$old/$rel" "$new/$rel" 2>/dev/null || cp -af "$old/$rel" "$new/$rel"
    fi
  done
}

# Режим C: <newdir> — распакованное дерево рядом с $ZATOR_ROOT.
deploy_apply_newdir() {
  local newdir="$1" tracking="$2" fresh="$3"
  local z2r_updated=0 webui_updated=0 olddir="${ZATOR_ROOT}.old.$$"
  # ядро ли принёс этот архив — считаем ДО переноса: после mv дерево смешано
  # с перенесёнными файлами старой установки, z2r_lib есть даже при webui-only
  # (см. guard в deploy_apply_staging)
  local has_core=0
  if [ -e "$newdir/_root/z2r.sh" ] || [ -d "$newdir/z2r_lib" ]; then has_core=1; fi
  if [ -f "$newdir/_root/z2r.sh" ]; then
    deploy_install_file "$newdir/_root/z2r.sh" "$Z2R_SCRIPT_DEST" 1 || return 1
    rm -rf "$newdir/_root"
    z2r_updated=1
  fi
  if [ -e "$newdir/webui/run-webui.sh" ]; then webui_updated=1; fi

  local had_old=0
  if [ "$fresh" != 1 ] && [ -d "$ZATOR_ROOT" ]; then
    had_old=1
    mv -f "$ZATOR_ROOT" "$olddir" || return 1
  fi
  mkdir -p "$(dirname "$ZATOR_ROOT")"
  if ! mv -f "$newdir" "$ZATOR_ROOT"; then
    [ "$had_old" = 1 ] && mv -f "$olddir" "$ZATOR_ROOT"
    return 1
  fi
  if [ "$had_old" = 1 ]; then
    # старое дерево (уже переименованное) наполняло новое hardlink'ами
    deploy_carry_over_old "$olddir" "$ZATOR_ROOT" "$ZATOR_ROOT/$DEPLOY_MANIFEST_REL"
    rm -rf "$olddir"
  fi
  if [ -d "$ZATOR_ROOT/_payload" ]; then
    rm -rf "$ZATOR_ROOT/.deploy-payload"
    mv -f "$ZATOR_ROOT/_payload" "$ZATOR_ROOT/.deploy-payload"
  fi
  if [ -d "$ZATOR_ROOT/webui/www" ] && [ ! -L "$ZATOR_ROOT/webui/www/cgi-bin" ]; then
    rm -rf "$ZATOR_ROOT/webui/www/cgi-bin"
    ln -sfn ../cgi-bin "$ZATOR_ROOT/webui/www/cgi-bin" 2>/dev/null || true
  fi
  deploy_post_apply "$ZATOR_ROOT" "$tracking" "$z2r_updated" "$webui_updated" "$has_core"
  if [ "$has_core" = 1 ]; then
    deploy_apply_config_default || return 1
    deploy_offer_media_jq
  fi
}

# Основной вход: deploy_from_tar <файл|url> [variant] [tag]
# Для url: variant обязателен, tag = latest или номер релиза (пишется в TRACKING).
# Применяет config.default из payload релиза: эталон копируется в
# $ZAPRET2_ROOT, затем переносится на живой config (локи, client-scope,
# WAN кинетика) с рестартом zapret2. Пользовательские листы не трогаются.
# Без живого config (свежая установка) — только эталон, установочный
# поток z2r.sh соберёт config сам.
deploy_apply_config_default() {
  [ -f "$DEPLOY_PAYLOAD_DIR/config.default" ] || return 0
  local root="${ZAPRET2_ROOT:-/opt/zapret2}"
  if [ -f "$root/config" ]; then
    deploy_platform_ensure
  fi
  if [ "${hardware:-}" = keenetic ] && [ -f "$root/config" ]; then
    local init="$root/init.d/sysv/zapret2"
    # Фатален только сбой копирования РЕАЛЬНО доступного источника. Старые
    # релизы без _payload/Entware/zapret и standalone-лаунчер без функции
    # скачивания деградируют в жёлтый warning: конфиг применять они не мешают,
    # init доедет при следующем обновлении из меню.
    if ! type config_keenetic_init_sync >/dev/null 2>&1; then
      echo -e "${yellow}Нет config_keenetic_init_sync: init Keenetic не обновлён, доедет при следующем обновлении из меню.${plain}"
    elif [ -f "$DEPLOY_PAYLOAD_DIR/Entware/zapret" ]; then
      config_keenetic_init_sync "$DEPLOY_PAYLOAD_DIR/Entware/zapret" "$init" || return 1
    elif type z2r_download_project_file >/dev/null 2>&1; then
      local source_tmp="${init}.source.$$"
      if z2r_download_project_file "$source_tmp" "Entware/zapret"; then
        config_keenetic_init_sync "$source_tmp" "$init" || { rm -f "$source_tmp"; return 1; }
        rm -f "$source_tmp"
      else
        rm -f "$source_tmp"
        echo -e "${yellow}init Keenetic не обновлён (не удалось скачать Entware/zapret), доедет при следующем обновлении из меню.${plain}"
      fi
    else
      echo -e "${yellow}init Keenetic не обновлён (в payload нет Entware/zapret), доедет при следующем обновлении из меню.${plain}"
    fi
    # ndm-хук (Entware/000-zapret2.sh) едет тем же payload. Обновляется только
    # уже установленный: на не-Keenetic хук не ставят. Сбой не блокирует
    # применение конфига: на флеше остаётся прежний рабочий хук.
    if [ -f "$DEPLOY_PAYLOAD_DIR/Entware/000-zapret2.sh" ] && type config_keenetic_hook_sync >/dev/null 2>&1; then
      config_keenetic_hook_sync "$DEPLOY_PAYLOAD_DIR/Entware/000-zapret2.sh" || \
        echo -e "${yellow}ndm-хук Keenetic не обновлён, доедет при следующем обновлении из меню.${plain}"
    fi
  fi
  mkdir -p "$root"
  cp -f "$DEPLOY_PAYLOAD_DIR/config.default" "$root/config.default" || return 1
  if [ ! -f "$root/config" ]; then
    echo -e "${yellow}config.default обновлён (эталон); живой config появится при установке zapret2.${plain}"
    return 0
  fi
  deploy_apply_config_to_live
}

# Бэкап-промпт -> stop -> config_apply_from_default -> восстановление/рестарт.
# Рестарт при созданном бэкапе делает backup_update_offer_restore (сценарий А).
deploy_apply_config_to_live() {
  local root="${ZAPRET2_ROOT:-/opt/zapret2}"
  if ! type config_apply_from_default >/dev/null 2>&1; then
    # standalone-запуск лаунчера: применит меню z2r (п.5 -> п.7).
    # Подсказка нужна только когда эталон новее живого конфига, иначе
    # каждый деплой зря кричит о «новом конфиге».
    if ! type config_update_pending >/dev/null 2>&1 && [ -f "$ZATOR_ROOT/z2r_lib/config.sh" ]; then
      . "$ZATOR_ROOT/z2r_lib/config.sh" 2>/dev/null || true
    fi
    if type config_update_pending >/dev/null 2>&1; then
      config_update_pending || return 0
    fi
    echo -e "${yellow}config.default обновлён; примените его к живому конфигу: меню п.5 -> п.7.${plain}"
    return 0
  fi
  if [ "${DEPLOY_ECONOMY:-0}" = 1 ]; then
    # Сервис уже остановлен; /tmp должен быть очищен до единственного старта в EXIT.
    config_apply_from_default preserve_wssize
    return "$?"
  fi
  if type backup_helper_ask_and_create >/dev/null 2>&1; then
    backup_helper_ask_and_create
  fi
  if type z2r_service_action >/dev/null 2>&1; then
    z2r_service_action stop >/dev/null 2>&1 || true
  fi
  if ! config_apply_from_default preserve_wssize; then
    echo -e "${red}Не удалось применить config.default к живому конфигу.${plain}"
    if type z2r_service_action >/dev/null 2>&1; then
      z2r_service_action start >/dev/null 2>&1 || true
    fi
    return 1
  fi
  if [ "${BACKUP_HELPER_CREATED:-0}" = 1 ] && type backup_update_offer_restore >/dev/null 2>&1; then
    backup_update_offer_restore || true
  elif type z2r_service_action >/dev/null 2>&1; then
    z2r_service_action restart >/dev/null 2>&1 || true
    echo -e "${green}Живой config обновлён из config.default, zapret2 перезапущен.${plain}"
  fi
  return 0
}

# Лёгкий путь п.7: применить уже установленный config.default без сети.
# После применения эталон копируется в payload — офлайн-источник на будущее.
deploy_apply_installed_config() {
  local root="${ZAPRET2_ROOT:-/opt/zapret2}"
  local src=""
  if [ -f "$root/config.default" ]; then
    src="$root/config.default"
  elif [ -f "$DEPLOY_PAYLOAD_DIR/config.default" ]; then
    src="$DEPLOY_PAYLOAD_DIR/config.default"
  else
    echo -e "${red}Локальный config.default не найден. Обновитесь из релиза (п.2) или локального архива (п.5).${plain}"
    return 1
  fi
  if [ ! -f "$root/config" ]; then
    echo -e "${yellow}Живой config отсутствует: появится при установке zapret2.${plain}"
    return 0
  fi
  if type config_update_pending >/dev/null 2>&1; then
    config_update_pending
    [ "$?" = 1 ] && {
      echo -e "${green}Живой конфиг уже применён из актуального config.default.${plain}"
      return 0
    }
  fi
  if [ "$src" != "$root/config.default" ]; then
    mkdir -p "$root"
    cp -f "$src" "$root/config.default" || return 1
  fi
  deploy_apply_config_to_live || return 1
  mkdir -p "$DEPLOY_PAYLOAD_DIR"
  cp -f "$root/config.default" "$DEPLOY_PAYLOAD_DIR/config.default" 2>/dev/null || true
}

deploy_from_tar() {
  # Тело в subshell с EXIT-ловушкой: RETURN-ловушка — bash-изм, а лаунчер
  # может выполнять файл под busybox sh (см. шапку). exit покидает только
  # subshell, статус функции сохраняется.
  (
  source="$1" variant="${2:-}" tag="${3:-latest}" tracking="${3:-}"
  tmpbase="/tmp/z2r_deploy_$$"
  staging="$tmpbase/stage" newdir="$ZATOR_ROOT.deploy.new.$$"
  archive="" archive_kb="" unpacked_kb="" unpacked_bytes="" fresh=0 url="" meta_key=""
  DEPLOY_ECONOMY=0 DEPLOY_RESTART=0 DEPLOY_RESTORE_DEST=""
  trap '
    rc=$?
    trap "" INT TERM HUP
    if ! deploy_restore_file; then
      echo "Не удалось восстановить $DEPLOY_RESTORE_DEST. Резервная копия: $tmpbase/old-file. zapret2 оставлен остановленным." >&2
      exit 1
    fi
    rm -rf "$tmpbase" "$newdir" || exit 1
    if [ "$DEPLOY_RESTART" = 1 ]; then
      z2r_service_action start || exit 1
    fi
    exit "$rc"
  ' EXIT

  opt_free="$(free_kb "$ZATOR_ROOT")"
  if ! deploy_check_memory >/dev/null || { [ -n "$opt_free" ] && [ "$opt_free" -lt 5120 ]; }; then
    if [ -d "$ZATOR_ROOT/z2r_lib" ] && [ ! -e "$ZATOR_ROOT/webui/run-webui.sh" ] && { [ "$variant" = core ] || [ -z "$variant" ]; }; then
      command -v sha256sum >/dev/null 2>&1 || exit 1
      if ! deploy_confirm_economy; then
        echo -e "${yellow}Экономное обновление отменено.${plain}"
        exit 1
      fi
      if ! type z2r_service_action >/dev/null 2>&1; then
        . "$ZATOR_ROOT/z2r_lib/config.sh" || exit 1
        if [ -f "$ZAPRET2_ROOT/init.d/openwrt/zapret2" ]; then
          ZAPRET2_INIT="$ZAPRET2_ROOT/init.d/openwrt/zapret2"
        else
          ZAPRET2_INIT="$ZAPRET2_ROOT/init.d/sysv/zapret2"
        fi
      fi
      DEPLOY_ECONOMY=1
      trap 'exit 130' INT
      trap 'exit 143' TERM HUP
      pidof nfqws2 >/dev/null 2>&1 && DEPLOY_RESTART=1
      echo -e "${yellow}Экономное обновление core: остановка zapret2, проверка SHA256, замена файлов без второй копии на /opt.${plain}"
      z2r_service_action stop || exit 1
    fi
  fi
  deploy_check_memory || exit 1

  case "$source" in
    http://*|https://*)
      url="$source"
      if [ -z "$variant" ]; then
        echo -e "${red}Для URL нужно указать вариант (core|webui|full).${plain}"
        exit 1
      fi
      if ! deploy_fetch_release_meta "$tag"; then
        echo -e "${red}Не удалось получить метаданные релиза $tag.${plain}"
        exit 1
      fi
      mkdir -p "$tmpbase"
      archive="$tmpbase/zator-$variant.tar.gz"
      deploy_download_archive "$archive" "$tag" "$variant" "$url" || exit 1
      ;;
    *)
      archive="$source"
      if [ ! -f "$archive" ]; then
        echo -e "${red}Файл не найден: $archive${plain}"
        exit 1
      fi
      ;;
  esac

  deploy_gzip_ok "$archive" || exit 1
  if ! deploy_tar_paths_ok "$archive"; then
    echo -e "${red}Архив содержит небезопасные пути (выход за каталог распаковки).${plain}"
    exit 1
  fi

  if [ -n "$url" ]; then
    meta_key="DEPLOY_META_ASSET_$(deploy_asset_upper "$variant")_UNPACKED"
    eval "unpacked_bytes=\"\${${meta_key}:-}\""
  fi
  if [ -z "$unpacked_bytes" ]; then
    unpacked_bytes="$(gzip -l "$archive" 2>/dev/null | awk 'NR==2 {print $2}')"
  fi
  archive_kb="$(( ($(wc -c < "$archive") + 1023) / 1024))"
  unpacked_kb="$(( ${unpacked_bytes:-0} / 1024 + 1 ))"

  [ -d "$ZATOR_ROOT/z2r_lib" ] || fresh=1
  deploy_space_mode_select "$archive_kb" "$unpacked_kb" || exit 1

  if [ "$DEPLOY_MODE" = "C" ]; then
    if [ -n "$url" ]; then
      deploy_stream_unpack "$url" "$newdir" || { rm -rf "$newdir"; exit 1; }
    else
      deploy_unpack "$archive" "$newdir" || { rm -rf "$newdir"; exit 1; }
    fi
    deploy_verify_staging "$newdir" || { rm -rf "$newdir"; exit 1; }
    deploy_apply_newdir "$newdir" "$tracking" "$fresh" || { rm -rf "$newdir"; exit 1; }
    exit 0
  fi

  if [ "$DEPLOY_MODE" = "B" ]; then
    staging="$ZATOR_ROOT/.deploy-staging.$$"
    rm -rf "$staging"
  fi
  if ! deploy_unpack "$archive" "$staging"; then
    echo -e "${red}Не удалось распаковать архив.${plain}"
    rm -rf "$staging"
    exit 1
  fi
  if ! deploy_verify_staging "$staging"; then
    rm -rf "$staging"
    exit 1
  fi
  if [ "$DEPLOY_MODE" = D ] && { [ ! -d "$staging/z2r_lib" ] || [ -d "$staging/webui" ]; }; then
    echo -e "${red}Экономный режим поддерживает только архив core.${plain}"
    exit 1
  fi
  if [ "$DEPLOY_MODE" = "C" ]; then
    deploy_apply_newdir "$staging" "$tracking" "$fresh" || { rm -rf "$staging"; exit 1; }
  else
    deploy_apply_staging "$staging" "$tracking" || { rm -rf "$staging"; exit 1; }
  fi
  rm -rf "$staging"
  if [ "$DEPLOY_MODE" = D ]; then
    rm -rf "$tmpbase" || exit 1
    deploy_apply_config_default || exit 1
  fi
  exit 0
  )
}

deploy_integrity_check() {
  local m total=0 ok=0 missing=0 changed=0
  local path dest cls sha size exec
  for m in "$DEPLOY_CACHE_DIR"/manifest.*.tsv; do
    [ -f "$m" ] || continue
    while IFS='|' read -r path dest cls sha size exec; do
      case "$path" in ''|'#'*) continue ;; esac
      case "$dest" in
        /opt/zator/*|/opt/z2r.sh) ;;
        *)
          echo -e "${red}недопустимый dest в манифесте: $dest${plain}"
          missing=$((missing + 1))
          continue
          ;;
      esac
      dest="$(deploy_dest_for "$dest")"
      total=$((total + 1))
      if [ ! -f "$dest" ]; then
        echo -e "${red}отсутствует: $dest${plain}"
        missing=$((missing + 1))
      elif command -v sha256sum >/dev/null 2>&1 && [ "$(file_sha256 "$dest")" != "$sha" ]; then
        echo -e "${yellow}изменён:    $dest${plain}"
        changed=$((changed + 1))
      else
        ok=$((ok + 1))
      fi
    done < "$m"
  done
  if [ "$total" -eq 0 ]; then
    echo -e "${yellow}Сохранённых манифестов нет — целостность не проверить (обновитесь из релиза).${plain}"
    return 1
  fi
  echo -e "Файлов в манифестах: $total, совпадают: $ok, изменены: $changed, отсутствуют: $missing"
  [ "$missing" -eq 0 ]
}

deploy_pick_variant() {
  if [ -e "$ZATOR_ROOT/webui/run-webui.sh" ]; then printf full; else printf core; fi
}

deploy_parse_zapret2_tarball_name() {
  local name="${1##*/}"
  case "$name" in
    zapret2-v*-openwrt-embedded.tar.gz)
      name="${name#zapret2-v}"
      name="${name%-openwrt-embedded.tar.gz}"
      ;;
    zapret2-v*.tar.gz)
      name="${name#zapret2-v}"
      name="${name%.tar.gz}"
      ;;
    *)
      return 1
      ;;
  esac
  [ -n "$name" ] || return 1
  printf '%s' "$name"
}

# Локальный архив zapret2 из /tmp: каноническое имя для ZAPRET2_ARCHIVE_DIR,
# версия из имени файла, суффикс сборки закрепляет флэвор fork.
_deploy_local_zapret2_draw() {
  echo -e "${yellow}Архивы zapret2:${plain}$found"
}

deploy_local_zapret2_pick() {
  local tar_file ver canon other i=1 found="" pick
  local scan_dir="${Z2R_TMP_DIR:-/tmp}"
  local dir="$scan_dir/z2r_local_zapret2"
  for tar_file in "$scan_dir"/*.tar.gz; do
    [ -f "$tar_file" ] || continue
    deploy_parse_zapret2_tarball_name "$tar_file" >/dev/null 2>&1 || continue
    found="$found
$i. ${tar_file##*/}"
    eval "DEPLOY_LOCAL_Z2_$i=\"\$tar_file\""
    i=$((i + 1))
  done
  if [ -z "$found" ]; then
    echo -e "${yellow}В ${scan_dir} нет архивов zapret2-v<версия>.tar.gz. Положите архив туда и повторите.${plain}"
    return 1
  fi
  if [ "${Z2R_TUI_MODE:-0}" = 1 ]; then
    ui_menu_read "Архивы zapret2" _deploy_local_zapret2_draw 0
    pick=$MENU_ANSWER
  else
    _deploy_local_zapret2_draw
    read -re -p "Номер архива (0 - отмена): " pick || pick=""
  fi
  if [ "$pick" = "0" ] || ! ui_is_number_in_range "$pick" 1 $((i - 1)); then
    echo -e "${yellow}Отменено.${plain}"
    return 0
  fi
  eval "tar_file=\"\$DEPLOY_LOCAL_Z2_$pick\""
  ver="$(deploy_parse_zapret2_tarball_name "$tar_file")" || return 1
  printf '%s' "$ver" | grep -Eq '^[0-9]+(\.[0-9]+)*(-[A-Za-z0-9.-]+)?$' || {
    echo -e "${red}Некорректная версия в имени архива: $ver${plain}"
    return 1
  }
  case "$ver" in
    *-*)
      if type zapret2_flavor_save >/dev/null 2>&1; then
        zapret2_flavor_save fork
        echo -e "${yellow}Сборка закреплена: форк (суффикс $ver).${plain}"
      fi
      ;;
  esac
  case "${tar_file##*/}" in
    *-openwrt-embedded.tar.gz) canon="zapret2-v${ver}-openwrt-embedded.tar.gz"; other="$scan_dir/zapret2-v${ver}.tar.gz" ;;
    *) canon="zapret2-v${ver}.tar.gz"; other="$scan_dir/zapret2-v${ver}-openwrt-embedded.tar.gz" ;;
  esac
  rm -rf "$dir"
  mkdir -p "$dir"
  cp -f "$tar_file" "$dir/$canon" || { echo -e "${red}Не удалось подготовить архив.${plain}"; return 1; }
  [ -f "$other" ] && cp -f "$other" "$dir/" 2>/dev/null
  export ZAPRET2_ARCHIVE_DIR="$dir"
  export ZAPRET2_VERSION="$ver"
  echo -e "${green}zapret2 ${ver} будет установлен из локального архива.${plain}"
  echo -e "${yellow}Начинается переустановка zapret2: сначала предложат бэкап.${plain}"
  DEPLOY_WANT_REINSTALL=1
  return 0
}

deploy_releases_list_url() {
  local path
  path="$(deploy_releases_base)"
  case "$path" in
    https://github.com/*/releases/download)
      path="${path#https://github.com/}"
      path="${path%/releases/download}"
      ;;
    *)
      return 1
      ;;
  esac
  printf 'https://api.github.com/repos/%s/releases?per_page=20' "$path"
}

deploy_list_releases() {
  local tmp="/tmp/z2r_deploy_releases_$$.json" i=1 tag date url
  if ! url="$(deploy_releases_list_url)"; then
    echo -e "${yellow}Источник-зеркало не отдаёт список релизов: смените источник (п.10) или обновляйтесь с latest (п.2).${plain}"
    return 1
  fi
  if ! z2r_fetch_url_to_file "$tmp" "$url"; then
    echo -e "${red}Не удалось получить список релизов.${plain}"
    return 1
  fi
  # склейка tag+date чистым awk: paste есть не во всех busybox-сборках
  : > "$DEPLOY_RELEASES_LIST"
  while IFS="$(printf '\t')" read -r tag date; do
    [ -n "$tag" ] || continue
    printf '%s. %s  %s\n' "$i" "$tag" "$date" >> "$DEPLOY_RELEASES_LIST"
    i=$((i + 1))
  done <<EOF
$(awk '
  /"tag_name"/ { tag = $0; sub(/.*"tag_name": *"/, "", tag); sub(/".*/, "", tag) }
  /"published_at"/ { date = $0; sub(/.*"published_at": *"/, "", date); sub(/T.*/, "", date); if (tag != "" && tag != "latest") printf "%s\t%s\n", tag, date; tag = "" }
' "$tmp")
EOF
  rm -f "$tmp"
  cat "$DEPLOY_RELEASES_LIST"
  if [ ! -s "$DEPLOY_RELEASES_LIST" ]; then
    echo -e "${red}Релизы не найдены или ответ источника не распознан.${plain}"
    return 1
  fi
  return 0
}

# Выборочный сброс пользовательских файлов к эталону текущей версии
# (архив релиза, на котором стоит установка; TRACKING из version.env).
deploy_reset_user_files() {
  # subshell + EXIT-ловушка: RETURN-ловушка — bash-изм (см. deploy_from_tar)
  (
  source="${1:-}"
  tmpbase="/tmp/z2r_deploy_reset_$$"
  staging="$tmpbase/stage"
  trap 'rm -rf "$tmpbase"' EXIT
  if ! command -v sha256sum >/dev/null 2>&1; then
    echo -e "${yellow}sha256sum недоступен — сравнение невозможно.${plain}"
    exit 1
  fi
  mkdir -p "$tmpbase"

  if [ -z "$source" ]; then
    tag="$(deploy_version_field TRACKING)"
    [ -n "$tag" ] || tag="latest"
    variant="$(deploy_pick_variant)"
    if ! deploy_fetch_release_meta "$tag"; then
      echo -e "${red}Не удалось получить метаданные релиза $tag.${plain}"
      exit 1
    fi
    source="$tmpbase/zator-$variant.tar.gz"
    deploy_download_archive "$source" "$tag" "$variant" || exit 1
  fi
  deploy_gzip_ok "$source" || exit 1
  if ! deploy_tar_paths_ok "$source"; then
    echo -e "${red}Архив содержит небезопасные пути.${plain}"
    exit 1
  fi
  if ! deploy_unpack "$source" "$staging"; then
    echo -e "${red}Не удалось распаковать архив.${plain}"
    exit 1
  fi

  m="$staging/$DEPLOY_MANIFEST_REL"
  path="" dest="" cls="" sha="" size="" exec="" idx=0 n="" answer="" pick="" reset_count=0 i=""
  while IFS='|' read -r path dest cls sha size exec; do
    case "$path" in ''|'#'*) continue ;; esac
    [ "$cls" = "keep-if-exists" ] || continue
    case "$path" in /*|../*|*/../*|*/..)
      echo -e "${red}Недопустимый путь в манифесте: $path${plain}"
      exit 1
      ;;
    esac
    case "$dest" in
      /opt/zator/*|/opt/z2r.sh) ;;
      *)
        echo -e "${red}Недопустимый dest в манифесте: $dest${plain}"
        exit 1
        ;;
    esac
    dest="$(deploy_dest_for "$dest")"
    if [ -f "$dest" ] && [ "$(file_sha256 "$dest")" != "$sha" ]; then
      idx=$((idx + 1))
      eval "DEPLOY_RESET_${idx}_PATH=\"\$path\""
      eval "DEPLOY_RESET_${idx}_DEST=\"\$dest\""
      echo -e "${yellow}$idx. $path${plain}"
    fi
  done < "$m"

  if [ "$idx" -eq 0 ]; then
    echo -e "${green}Пользовательские файлы не отличаются от эталона.${plain}"
    exit 0
  fi
  echo -e "${yellow}Введите номера через пробел (например: 1 3), all — все, 0 — отмена:${plain}"
  read -re -p "" answer || answer=""
  [ "$answer" = "0" ] && { echo "Отменено."; exit 0; }
  pick=""
  for n in $answer; do
    if [ "$n" = "all" ]; then pick="all"; break; fi
    if [ "$n" -ge 1 ] 2>/dev/null && [ "$n" -le "$idx" ] 2>/dev/null; then
      pick="$pick $n"
    fi
  done
  [ -n "$pick" ] || { echo -e "${yellow}Ничего не выбрано.${plain}"; exit 0; }

  if [ "$pick" = "all" ]; then
    i=1
    while [ "$i" -le "$idx" ]; do
      eval "deploy_install_file \"\$staging/\$DEPLOY_RESET_${i}_PATH\" \"\$DEPLOY_RESET_${i}_DEST\" 0" && reset_count=$((reset_count + 1))
      i=$((i + 1))
    done
  else
    for n in $pick; do
      eval "deploy_install_file \"\$staging/\$DEPLOY_RESET_${n}_PATH\" \"\$DEPLOY_RESET_${n}_DEST\" 0" && reset_count=$((reset_count + 1))
    done
  fi
  echo -e "${green}Восстановлено файлов к эталону: $reset_count.${plain}"
  if type z2r_service_action >/dev/null 2>&1; then
    z2r_service_action restart || true
    echo -e "${green}zapret2 перезапущен (листы перечитаются).${plain}"
  else
    echo -e "${yellow}Перезапустите zapret2, чтобы листы перечитались.${plain}"
  fi
  exit 0
  )
}

# Переменные для шапки главного меню: даты zator/webui и уведомление об обновлении.
deploy_menu_header() {
  deploy_version_field ZATOR_DATE MENU_ZATOR_DATE
  deploy_version_field WEBUI_DATE MENU_WEBUI_DATE
  deploy_version_field ZATOR_VERSION MENU_ZATOR_VERSION
  deploy_version_field TRACKING MENU_DEPLOY_TRACKING
  [ -n "$MENU_ZATOR_DATE" ] || MENU_ZATOR_DATE="неизвестно"
  [ -n "$MENU_WEBUI_DATE" ] || MENU_WEBUI_DATE="неизвестно"
  [ -n "$MENU_DEPLOY_TRACKING" ] || MENU_DEPLOY_TRACKING="latest"
  # номер релиза для шапки: пусто/unknown не показываем, "branch" — как есть
  MENU_ZATOR_VER=""
  case "$MENU_ZATOR_VERSION" in
    ""|"unknown") ;;
    *) MENU_ZATOR_VER=" ${plain}${MENU_ZATOR_VERSION}${yellow}" ;;
  esac
  # без установленной панели ничего про неё не пишем: поля WEBUI_* в
  # version.env приходят из общей сборки даже для core-варианта
  MENU_WEBUI_PART=""
  local has_webui=0 what=""
  if [ -e "$ZATOR_ROOT/webui/run-webui.sh" ]; then
    has_webui=1
    MENU_WEBUI_PART=", Web-панель от: ${plain}${MENU_WEBUI_DATE}${yellow}"
  fi
  MENU_DEPLOY_NOTICE=""
  MENU_DEPLOY_SOURCE=""
  local mirror
  deploy_env_get "$(deploy_sources_file)" RELEASES_MIRROR mirror
  if [ -n "$mirror" ]; then
    MENU_DEPLOY_SOURCE=", источник: ${plain}зеркало $(printf '%s' "$mirror" | sed 's#^[a-z]*://##; s#/.*##')${yellow}"
  fi
  local zsha wsha lz lw lrel release_date
  deploy_version_field ZATOR_SHA zsha
  deploy_version_field WEBUI_SHA wsha
  deploy_latest_field LATEST_ZATOR_SHA lz
  deploy_latest_field LATEST_WEBUI_SHA lw
  # номер релиза, к которому привязан rolling-latest (поле release в
  # latest.json); в старом кэше latest.env его нет — тогда только даты
  deploy_latest_field LATEST_RELEASE lrel
  if [ -n "$lz" ] && [ -n "$zsha" ] && [ "$zsha" != "$lz" ]; then
    deploy_latest_field LATEST_ZATOR_DATE release_date
    what="zator${lrel:+ $lrel} от $release_date"
  fi
  if [ "$has_webui" = 1 ] && [ -n "$lw" ] && [ -n "$wsha" ] && [ "$wsha" != "$lw" ]; then
    [ -n "$what" ] && what="$what, "
    deploy_latest_field LATEST_WEBUI_DATE release_date
    what="${what}Web-панель от $release_date"
  fi
  if [ -n "$what" ]; then
    if [ "$MENU_DEPLOY_TRACKING" != "latest" ]; then
      MENU_DEPLOY_NOTICE="${yellow}Закреплена версия ${plain}${MENU_DEPLOY_TRACKING}${yellow}, доступен latest: ${plain}${what}${yellow} (п.5 -> п.2 снимет закрепление)
"
    else
      MENU_DEPLOY_NOTICE="${red}⬆ Доступно обновление: ${what} — п.5${yellow}
"
    fi
  fi
  if type config_update_pending >/dev/null 2>&1 && config_update_pending; then
    local cfg_date
    cfg_date="$(config_default_last_modified)"
    cfg_date="${cfg_date%% *}"
    MENU_DEPLOY_NOTICE="${MENU_DEPLOY_NOTICE}${Bgreen}${Fplain}⬆ Есть новый конфиг от ${cfg_date}. Для применения: п.5 -> п.7${plain}
"
  fi
  return 0
}

# П.11 подменю обновлений: h3-curl (curl с HTTP/3) для QUIC-проверок видео.
# Функции z2r_quic_curl_* живут в необязательном quic_media.sh — старый
# bootstrap мог его не доставить, тогда пункт честно отправляет обновлять zator.
_deploy_h3curl_menu_draw() {
  echo -e "${Fcyan}===== h3-curl: curl с HTTP/3 для QUIC-проверок =====${plain}"
  if [ -n "$arch" ] && [ -x "$dest" ]; then
    echo -e "Наш бинарник: ${green}установлен${plain} ($dest)"
  elif [ -n "$arch" ]; then
    echo -e "Наш бинарник: ${yellow}не установлен${plain} (curl-h3-$arch)"
  else
    echo -e "Наш бинарник: ${red}архитектура не определена ($(uname -m 2>/dev/null))${plain}"
  fi
  if used="$(z2r_quic_curl_detect 2>/dev/null)"; then
    echo -e "Для QUIC-проверок будет использован: ${green}$used${plain}"
  else
    echo -e "Для QUIC-проверок будет использован: ${red}нет curl с HTTP/3 — проверки видео недоступны${plain}"
  fi
  echo ""
  submenu_item 1 "Установить/обновить (скачать с z2r-curl-h3)"
  submenu_item 2 "Удалить наш бинарник (QUIC-проверки отключатся, если нет другого curl с HTTP/3)"
  submenu_item 0 "Назад"
  echo ""
}

deploy_h3curl_menu() {
  local answer arch dest used
  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    if ! type z2r_quic_curl_detect >/dev/null 2>&1 \
        || ! type z2r_quic_curl_install >/dev/null 2>&1 \
        || ! type z2r_quic_curl_remove >/dev/null 2>&1; then
      echo -e "${Fcyan}===== h3-curl: curl с HTTP/3 для QUIC-проверок =====${plain}"
      echo -e "${yellow}Модуль quic_media.sh не установлен (старая версия zator).${plain}"
      echo -e "${yellow}Обновите zator: п.5 -> п.2, затем вернитесь сюда.${plain}"
      pause_enter
      return 0
    fi
    arch="$(z2r_quic_curl_arch 2>/dev/null)" || arch=""
    dest="${ZATOR_ROOT:-/opt/zator}/tools/bin/curl-h3-$arch"
    ui_menu_read "h3-curl: curl с HTTP/3 для QUIC-проверок" _deploy_h3curl_menu_draw "${answer:-}" ""
    answer=$MENU_ANSWER
    case "$answer" in
      1)
        if [ -n "$arch" ] && [ -x "$dest" ]; then
          echo -e "${yellow}Бинарник уже установлен.${plain}"
          read -re -p "Перекачать заново (обновить)? 1 - да, Enter - нет: " answer || answer=""
          if [ "$answer" = "1" ]; then
            rm -f "$dest" || true
          else
            echo -e "${yellow}Отменено.${plain}"
            pause_enter
            continue
          fi
        fi
        if [ "${Z2R_OFFLINE:-0}" = 1 ]; then
          echo -e "${yellow}Офлайн-режим: установка из сети недоступна.${plain}"
        elif [ -z "$arch" ]; then
          echo -e "${red}Не удалось определить архитектуру платформы ($(uname -m 2>/dev/null)).${plain}"
        elif z2r_quic_curl_install; then
          echo -e "${green}Готово: QUIC-проверки видео (профиль 5, меню 01) теперь доступны.${plain}"
        else
          echo -e "${red}Установить h3-curl не удалось (причина выше).${plain}"
        fi
        pause_enter
        ;;
      2)
        if [ -n "$arch" ] && [ -x "$dest" ]; then
          read -re -p "Удалить $dest? 1 - да, Enter - нет: " answer || answer=""
          [ "$answer" = "1" ] || { echo -e "${yellow}Отменено.${plain}"; pause_enter; continue; }
        fi
        if z2r_quic_curl_remove; then
          echo -e "${green}Удаление завершено.${plain}"
        else
          echo -e "${red}Удалить h3-curl не удалось (причина выше).${plain}"
        fi
        pause_enter
        ;;
      0|"")
        return 0
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

_deploy_update_menu_draw() {
  echo -e "${Fcyan}============ Обновление zator и zapret2 ============${plain}"
  echo -e "zator${MENU_ZATOR_VER} от: ${green}${MENU_ZATOR_DATE}${yellow}${MENU_WEBUI_PART}, режим: ${plain}${MENU_DEPLOY_TRACKING}${yellow}${MENU_DEPLOY_SOURCE}"
  echo ""
  submenu_item 1 "Проверить обновления (даты zator/webui: локально vs сервер)"
  submenu_item 2 "Обновить zator (код, листы, lua; конфиг применится к живому, рестарт zapret2)"
  submenu_item 3 "Обновить только Web-панель"
  submenu_item 4 "Выбрать номерной релиз (список с датами; установка закрепляет версию)"
  submenu_item 5 "Установить из локального tar.gz (по умолчанию ищется в /tmp)"
  submenu_item 6 "Обновить/переустановить zapret2"
  submenu_item 7 "Обновить конфиг, стратегии, lua и листы"
  submenu_item 8 "Сбросить пользовательские файлы к эталону (netrogat и др.)"
  submenu_item 9 "Проверить целостность установки"
  submenu_item 10 "Источник обновлений (зеркало или стандартный GitHub)"
  if type z2r_quic_curl_detect >/dev/null 2>&1; then
    if z2r_quic_curl_detect >/dev/null 2>&1; then
      submenu_item 11 "h3-curl для QUIC-проверок (установить/удалить)" "[есть]"
    else
      submenu_item 11 "h3-curl для QUIC-проверок (установить/удалить)" "[нет]" 0
    fi
  else
    submenu_item 11 "h3-curl для QUIC-проверок (установить/удалить)"
  fi
  submenu_item 0 "Назад в главное меню"
  echo ""
}

_deploy_release_pick_draw() {
  printf '%s\n' "$release_out"
}

_deploy_local_zator_draw() {
  echo -e "${yellow}Файлы:${plain}$found"
}

_deploy_zapret2_source_draw() {
  echo -e "${yellow}Источник zapret2:${plain}"
  echo -e "  ${Fcyan}1${plain} — скачать с GitHub (выбор версии)"
  echo -e "  ${Fcyan}2${plain} — локальный архив из /tmp"
  echo -e "  ${Fyellow}0${plain} — отмена"
}

deploy_update_menu() {
  DEPLOY_WANT_REINSTALL=0
  unset ZAPRET2_ARCHIVE_DIR ZAPRET2_VERSION
  local answer ans tag variant ver tar_file file_num i found rel_num webui_answer pin_answer release_out
  answer=""
  while true; do
    # После деплоя, заменившего z2r.sh или библиотеки, — самоперезапуск меню.
    deploy_consume_restart_mark || true
    if [ "${Z2R_TUI_MODE:-0}" = 1 ]; then
      deploy_menu_header
      tui_select 'Обновление zator и zapret2' "$(_deploy_update_menu_draw)" '' "$answer" '' '' '' '0 6' || TUI_ANSWER=0
      answer=$TUI_ANSWER
    else
      clear -x
      deploy_menu_header
      _deploy_update_menu_draw
      read -re -p "" answer || answer=""
    fi
    case "$answer" in
      1)
        deploy_check_latest || true
        pause_enter
        ;;
      2)
        if ! deploy_check_latest; then
          pause_enter
          continue
        fi
        variant="$(deploy_pick_variant)"
        if [ "$DEPLOY_UPDATE_ZATOR" = "1" ]; then
          if [ "$(deploy_version_field TRACKING)" != "latest" ]; then
            echo -e "${yellow}Закреплена версия $(deploy_version_field TRACKING); обновление до latest снимет закрепление.${plain}"
            read -re -p "1 - продолжить, 0 - отмена: " pin_answer || pin_answer=""
            if [ "$pin_answer" != "1" ]; then
              echo -e "${yellow}Отменено.${plain}"
              pause_enter
              continue
            fi
          fi
          deploy_from_tar "$(deploy_releases_base)/latest/zator-${variant}.tar.gz" "$variant" latest || true
        elif [ "$DEPLOY_UPDATE_WEBUI" = "1" ]; then
          echo -e "${green}Ядро zator актуально, есть обновление Web-панели — п.3.${plain}"
        else
          echo -e "${green}Ядро zator актуально.${plain}"
        fi
        pause_enter
        ;;
      3)
        if [ ! -e "$ZATOR_ROOT/webui/run-webui.sh" ]; then
          echo -e "${yellow}Web-панель не установлена (п.14 главного меню).${plain}"
        elif deploy_check_latest && [ "$DEPLOY_UPDATE_WEBUI" = "1" ]; then
          deploy_from_tar "$(deploy_releases_base)/latest/zator-webui.tar.gz" webui latest || true
        else
          echo -e "${green}Web-панель актуальна.${plain}"
        fi
        pause_enter
        ;;
      4)
        echo -e "${yellow}Релизы:${plain}"
        if [ "${Z2R_TUI_MODE:-0}" = 1 ]; then
          if ! release_out="$(deploy_list_releases)"; then
            printf '%s\n' "$release_out"
            pause_enter
            continue
          fi
          ui_menu_read "Номерные релизы zator" _deploy_release_pick_draw 0
          rel_num=$MENU_ANSWER
        else
          if ! deploy_list_releases; then
            pause_enter
            continue
          fi
          read -re -p "Номер релиза (0 - отмена): " rel_num || rel_num=""
        fi
        if [ "$rel_num" = "0" ] || ! ui_is_number_in_range "$rel_num" 1 99; then
          echo -e "${yellow}Отменено.${plain}"
          pause_enter
          continue
        fi
        tag="$(sed -n "${rel_num}p" "$DEPLOY_RELEASES_LIST" | awk '{print $2}')"
        if [ -z "$tag" ]; then
          echo -e "${red}Релиз не найден.${plain}"
          pause_enter
          continue
        fi
        variant="$(deploy_pick_variant)"
        if deploy_from_tar "$(deploy_releases_base)/${tag}/zator-${variant}.tar.gz" "$variant" "$tag"; then
          echo -e "${yellow}Версия закреплена ($tag): автообновление лаунчера выключено, обновления вручную (п.2/п.4).${plain}"
        fi
        pause_enter
        ;;
      5)
        i=1
        found=""
        for tar_file in /tmp/*.tar.gz; do
          [ -f "$tar_file" ] || continue
          found="$found
$i. $tar_file"
          eval "DEPLOY_LOCAL_TAR_$i=\"\$tar_file\""
          i=$((i + 1))
        done
        if [ -z "$found" ]; then
          echo -e "${yellow}В /tmp нет tar.gz-файлов. Положите архив туда и повторите.${plain}"
          pause_enter
          continue
        fi
        ui_menu_read "Локальные архивы zator" _deploy_local_zator_draw 0 "Номер файла (0 - отмена): "
        file_num=$MENU_ANSWER
        if [ "$file_num" != "0" ] && ui_is_number_in_range "$file_num" 1 $((i - 1)); then
          eval "tar_file=\"\$DEPLOY_LOCAL_TAR_$file_num\""
          if deploy_from_tar "$tar_file"; then
            read -re -p $'\033[33mЗакрепить установленную версию (выключить автообновление лаунчера)? 1 - Да, Enter - нет (следить за latest)\033[0m\n' pin_answer || pin_answer=""
            if [ "$pin_answer" = "1" ]; then
              ver="$(deploy_version_field ZATOR_VERSION)" || ver=""
              if [ ! -f "$DEPLOY_VERSION_FILE" ]; then
                mkdir -p "$DEPLOY_CACHE_DIR"
                : > "$DEPLOY_VERSION_FILE"
              fi
              sed -i "s/^TRACKING=.*/TRACKING=\"${ver:-local}\"/" "$DEPLOY_VERSION_FILE"
              echo -e "${yellow}Версия закреплена: автообновление лаунчера выключено.${plain}"
            fi
          fi
        fi
        pause_enter
        ;;
      6)
        ui_menu_read "Источник zapret2" _deploy_zapret2_source_draw 0 "" '0'
        ans=$MENU_ANSWER
        case "$ans" in
          1)
            echo -e "${yellow}Вы уверены, что хотите переустановить/обновить zapret2?${plain}"
            echo -e "${yellow}5 - Да, Enter/0 - Нет (вернуться в меню)${plain}"
            read -re -p "" ans || ans=""
            if [ "$ans" = "5" ] || [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then
              DEPLOY_WANT_REINSTALL=1
              return 0
            fi
            ;;
          2)
            deploy_local_zapret2_pick || true
            if [ "$DEPLOY_WANT_REINSTALL" = 1 ]; then
              return 0
            fi
            ;;
        esac
        ;;
      7)
        deploy_transition_menu
        ;;
      8)
        deploy_reset_user_files || true
        pause_enter
        ;;
      9)
        deploy_integrity_check || true
        pause_enter
        ;;
      10)
        deploy_sources_menu
        ;;
      11)
        deploy_h3curl_menu
        ;;
      0|"")
        return 0
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

_deploy_sources_menu_draw() {
  echo -e "${Fcyan}===== Источник обновлений =====${plain}"
  if [ -n "$mirror" ]; then
    echo -e "Сейчас: ${green}зеркало ${plain}${mirror}${yellow}"
  else
    echo -e "Сейчас: ${green}стандартный (GitHub)${plain}"
  fi
  echo -e "${yellow}Зеркало — ваш сервер с тем же лэйаутом релизов: <base>/latest/latest.json и <base>/<тег>/zator-<вариант>.tar.gz${plain}"
  echo ""
  submenu_item 1 "Указать зеркало (URL)"
  submenu_item 2 "Сбросить на стандартный (GitHub)"
  submenu_item 0 "Назад"
  echo ""
}

deploy_sources_menu() {
  local answer url mirror
  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    mirror="$(deploy_env_get "$(deploy_sources_file)" RELEASES_MIRROR)"

    ui_menu_read "Источник обновлений" _deploy_sources_menu_draw "${answer:-}" ""
    answer=$MENU_ANSWER
    case "$answer" in
      1)
        read -re -p "Базовый URL зеркала (0 - отмена): " url || url=""
        case "$url" in
          0|"") ;;
          http://*|https://*)
            if printf '%s' "$url" | grep -q '[^A-Za-z0-9:/.?&=%~_-]'; then
              echo -e "${red}URL содержит недопустимые символы.${plain}"
            else
              url="${url%/}"
              mkdir -p "$DEPLOY_CACHE_DIR"
              printf 'RELEASES_MIRROR="%s"\n' "$url" > "$(deploy_sources_file)"
              echo -e "${green}Зеркало сохранено: $url${plain}"
              deploy_check_latest || true
            fi
            ;;
          *)
            echo -e "${red}URL должен начинаться с http:// или https://${plain}"
            ;;
        esac
        pause_enter
        ;;
      2)
        rm -f "$(deploy_sources_file)"
        echo -e "${green}Сброшено на стандартный источник (GitHub).${plain}"
        pause_enter
        ;;
      0|"")
        return 0
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# Механизм перехода п.7: как обновлять конфиг/стратегии/lua/листы.
_deploy_transition_menu_draw() {
  echo -e "${Fcyan}===== Обновление конфига, стратегий, lua и листов =====${plain}"
  echo -e "${yellow}Пользовательские файлы (netrogat.txt, TCP_Custom.txt, substrings-листы, custom_tls.bin) не перезаписываются молча.${plain}"
  echo ""
  submenu_item 1 "Применить установленный config.default (без скачивания)"
  submenu_item 2 "Перекачать релиз и применить (обновит и листы, lua)"
  submenu_item 3 "Полный сброс листов и config до эталона (прежнее поведение п.5)"
  submenu_item 0 "Назад"
  echo ""
}

deploy_transition_menu() {
  local answer
  while true; do
    # После «перекачать релиз и применить» — самоперезапуск меню.
    deploy_consume_restart_mark || true
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    ui_menu_read "Обновление конфига, стратегий, lua и листов" _deploy_transition_menu_draw "${answer:-}" ""
    answer=$MENU_ANSWER
    case "$answer" in
      1)
        deploy_apply_installed_config || true
        pause_enter
        ;;
      2)
        deploy_from_tar "$(deploy_releases_base)/latest/zator-$(deploy_pick_variant).tar.gz" "$(deploy_pick_variant)" "" || true
        pause_enter
        ;;
      3)
        if type menu_action_update_config_reset >/dev/null 2>&1; then
          backup_helper_ask_and_create
          menu_action_update_config_reset || true
          backup_update_offer_restore || true
        else
          echo -e "${red}Полный сброс доступен только из меню z2r.${plain}"
        fi
        pause_enter
        ;;
      0|"")
        return 0
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# ${BASH_SOURCE[0]} — bash-изм: под busybox sh его нет. Standalone-детект по
# $0: z2r.sh и тесты source-ят файл под своими именами, лаунчер исполняет файл.
case "$0" in
  */deploy.sh|deploy.sh)
    case "${1:-}" in
      from-tar)
        shift
        deploy_from_tar "$@"
        ;;
      check)
        deploy_check_latest
        ;;
      *)
        echo "использование: deploy.sh from-tar <файл|url> [variant] [tag] | check" >&2
        exit 2
        ;;
    esac
    ;;
esac
