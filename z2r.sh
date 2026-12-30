#!/bin/bash

set -e

# Для самоперезапуска меню после обновления файлов zator (z2r_relaunch):
# аргументы запуска — до обработки --tui, PID основного процесса — чтобы не
# перезапускаться из сабшелла. Маркер ставит deploy_from_tar, когда деплой
# заменил z2r.sh или z2r_lib/*.sh; остаток от прошлого процесса снимаем.
Z2R_SCRIPT_ARGV=("$@")
Z2R_MAIN_PID="$BASHPID"
Z2R_DEPLOY_RESTART_MARK="/tmp/z2r-deploy-restart.$$"
rm -f "$Z2R_DEPLOY_RESTART_MARK" 2>/dev/null || true

Z2R_TUI_MODE=0
if [ "${1:-}" = --tui ]; then
  if [ "$#" -ne 1 ] || [ ! -t 0 ] || [ ! -t 1 ] || [ -z "${TERM:-}" ] || [ "$TERM" = dumb ]; then
    printf '%s\n' 'TUI: нужен интерактивный терминал и запуск без дополнительных аргументов. Классический интерфейс: z2r.' >&2
    exit 1
  fi
  Z2R_TUI_MODE=1
  shift
fi

#Переменная содержащая версию на случай невозможности получить информацию о lastest с github
DEFAULT_VER="0.8.2"

#Чтобы удобнее красить текст
plain='\033[0m'
red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[0;34m'
pink='\033[0;35m'
cyan='\033[0;36m'
gray='\033[0;90m'
Fplain='\033[1;37m'
Fred='\033[1;31m'
Fgreen='\033[1;32m'
Fyellow='\033[1;33m'
Fblue='\033[1;34m'
Fpink='\033[1;35m'
Fcyan='\033[1;36m'
Fblack='\033[1;30m'
Bplain='\033[47m'
Bred='\033[41m'
Bgreen='\033[48;5;22m'
Byellow='\033[43m'
Bblue='\033[44m'
Bpink='\033[45m'
Bcyan='\033[46m'


z2r_github_commit_date() {
  local path="$1" timeout="${2:-10}"
  [ "${Z2R_OFFLINE:-0}" != "1" ] || return 0
  # форк-aware: репозиторий и ветка из Z2R_PROJECT_RAW_BASE (прокидывается лаунчером),
  # иначе репозиторий автора и его ветка по умолчанию
  local api_repo="AloofLibra/zator" api_sha=""
  case "${Z2R_PROJECT_RAW_BASE:-}" in
    https://raw.githubusercontent.com/*/*/*)
      api_repo="$(printf '%s' "$Z2R_PROJECT_RAW_BASE" | cut -d/ -f4,5)"
      api_sha="&sha=$(printf '%s' "$Z2R_PROJECT_RAW_BASE" | cut -d/ -f6)"
      ;;
  esac
  curl -s --max-time "$timeout" "https://api.github.com/repos/${api_repo}/commits?path=${path}${api_sha}&per_page=1" \
    | grep '"date"' | head -n1 | cut -d'"' -f4
}

# Прямой вход TUI не проходит через z2r; для форков сохраняем выбранный
# источник, не исполняя z2r.conf как shell-файл.
if [ "$Z2R_TUI_MODE" = 1 ] && [ -z "${Z2R_PROJECT_RAW_BASE:-}" ] && [ -r "${Z2R_CONF:-/opt/z2r.conf}" ]; then
  while IFS='=' read -r z2r_key z2r_value; do
    z2r_value=${z2r_value%$'\r'}
    case "$z2r_key:$z2r_value" in
      RAW_URL:http://*|RAW_URL:https://*)
        [[ $z2r_value == *[[:space:]]* ]] || Z2R_PROJECT_RAW_BASE=$z2r_value ;;
      BRANCH:*)
        [[ $z2r_value == *[[:space:]]* ]] || Z2R_BRANCH=${Z2R_BRANCH:-$z2r_value} ;;
    esac
  done < "${Z2R_CONF:-/opt/z2r.conf}"
fi
Z2R_BRANCH="${Z2R_BRANCH:-zator}"
Z2R_PROJECT_RAW_BASE="${Z2R_PROJECT_RAW_BASE:-https://raw.githubusercontent.com/AloofLibra/zator/${Z2R_BRANCH}}"
# Зеркала — ТОЛЬКО явным заданием env (по умолчанию выключены): прежнее
# дефолтное зеркало умерло, попытки фолбэка на него лишь добавляли ~36
# секунд таймаутов на каждый файл при лежащем GitHub (3 попытки x 10с).
Z2R_PROJECT_MIRROR_BASE="${Z2R_PROJECT_MIRROR_BASE:-}"
Z2R_INSTALLER_URL="${Z2R_INSTALLER_URL:-${Z2R_PROJECT_RAW_BASE}/z2r.sh}"
ZAPRET2_UPSTREAM_RAW_BASE="${ZAPRET2_UPSTREAM_RAW_BASE:-https://raw.githubusercontent.com/bol-van/zapret2/master}"
ZAPRET2_UPSTREAM_MIRROR_BASE="${ZAPRET2_UPSTREAM_MIRROR_BASE:-}"
ZAPRET2_RELEASE_BASE="${ZAPRET2_RELEASE_BASE:-https://github.com/bol-van/zapret2/releases/download}"
ZAPRET2_FORK_RELEASE_BASE="${ZAPRET2_FORK_RELEASE_BASE:-https://github.com/MarkinAlexander/zapret2/releases/download}"
ZAPRET2_RELEASE_MIRROR_BASE="${ZAPRET2_RELEASE_MIRROR_BASE:-}"
ZAPRET2_YANDEX_0952="${ZAPRET2_YANDEX_0952:-https://disk.yandex.ru/d/M26CLc7XCEV_og}"
ZAPRET2_YANDEX_0952_OPENWRT="${ZAPRET2_YANDEX_0952_OPENWRT:-https://disk.yandex.ru/d/ER1R2TNw8f7KYA}"
Z2R_LIB_FILES="ui.sh provider.sh telemetry.sh recommendations.sh googlevideo_ips.sh netcheck.sh youtube_media.sh quic_media.sh premium.sh strategies.sh supersweep.sh supersweep_probe.sh supersweep_transport.sh submenus.sh actions.sh config.sh orchestra_state.sh custom_strategies.sh custom_blobs.sh tui.sh"

# Release assets are separate from the deploy tar so each router stores only
# its own static binary. This is optional: the central Googlevideo feed works
# when the platform or asset is unavailable.
z2r_install_googlevideo_sniffer() {
  googlevideo_sniffer_install
}

# Два корня установки:
#   ZAPRET2_ROOT — zapret2-native (бинарники, init.d, install_*.sh, config, config.default),
#                  пересоздаётся при обновлении zapret2.
#   ZATOR_ROOT   — zator-контент (z2r_lib, lua, webui, extra_strats, lists, files/fake),
#                  НЕ затрагивается обновлением zapret2.
# Оба переопределяемы через env (как URL-переменные выше).
ZAPRET2_ROOT="${ZAPRET2_ROOT:-/opt/zapret2}"
ZATOR_ROOT="${ZATOR_ROOT:-/opt/zator}"

z2r_mirror_url() {
  printf '%s/%s?h=%s' "$Z2R_PROJECT_MIRROR_BASE" "$1" "$Z2R_BRANCH"
}

z2r_fetch_url_to_file() {
  local dest="$1"
  local url="$2"
  local attempt

  # До 3 попыток с таймаутом на соединение
  for attempt in 1 2 3; do
    if command -v curl >/dev/null 2>&1; then
      if curl -fsSL --connect-timeout 10 -o "$dest" "$url"; then
        return 0
      fi
    elif command -v wget >/dev/null 2>&1; then
      if wget -q -T 10 -O "$dest" "$url"; then
        return 0
      fi
    else
      return 127
    fi
    rm -f "$dest"
    if [ "$attempt" -lt 3 ]; then
      sleep 2
    fi
  done
  return 1
}

z2r_download_project_file() {
  local dest="$1"
  local rel="$2"
  local tmp="${dest}.tmp.$$"
  local primary="${Z2R_PROJECT_RAW_BASE}/${rel}"

  if [ -n "${Z2R_PROJECT_DIR:-}" ]; then
    case "$rel" in
      /*|../*|*/../*|*/..) return 1 ;;
    esac
    if [ -f "$Z2R_PROJECT_DIR/$rel" ]; then
      mkdir -p "$(dirname "$dest")"
      cp -f "$Z2R_PROJECT_DIR/$rel" "$tmp" || return 1
      mv -f "$tmp" "$dest"
      return 0
    fi
    if [ "${Z2R_OFFLINE:-0}" = "1" ]; then
      echo -e "${red}В архиве отсутствует файл проекта: $rel${plain}" >&2
      return 1
    fi
  fi

  # Локальный payload из tar-развёртывания (config.default, keenetic-policy,
  # blockcheck-инпуты) — офлайн-источник перед сетью.
  if [ -n "${DEPLOY_PAYLOAD_DIR:-}" ] && [ -f "$DEPLOY_PAYLOAD_DIR/$rel" ]; then
    mkdir -p "$(dirname "$dest")"
    cp -f "$DEPLOY_PAYLOAD_DIR/$rel" "$tmp" || return 1
    mv -f "$tmp" "$dest"
    return 0
  fi

  # Офлайн-сборка с tar-деплоем: установленное дерево уже актуально,
  # локальный файл — источник, сеть не трогаем.
  if [ "${Z2R_OFFLINE:-0}" = "1" ] && [ -f "$dest" ]; then
    return 0
  fi

  mkdir -p "$(dirname "$dest")"
  rm -f "$tmp"
  if z2r_fetch_url_to_file "$tmp" "$primary"; then
    mv -f "$tmp" "$dest"
    return 0
  fi
  if [ -n "${Z2R_PROJECT_MIRROR_BASE:-}" ]; then
    echo -e "${yellow}GitHub недоступен для $rel. Пробую зеркало ${Z2R_PROJECT_MIRROR_BASE}.${plain}" >&2
    rm -f "$tmp"
    if z2r_fetch_url_to_file "$tmp" "$(z2r_mirror_url "$rel")"; then
      mv -f "$tmp" "$dest"
      return 0
    fi
  fi
  rm -f "$tmp"
  return 1
}

z2r_upstream_mirror_url() {
  printf '%s/%s?h=master' "$ZAPRET2_UPSTREAM_MIRROR_BASE" "$1"
}

z2r_download_upstream_file() {
  local dest="$1"
  local rel="$2"
  local tmp="${dest}.tmp.$$"
  local primary="${ZAPRET2_UPSTREAM_RAW_BASE}/${rel}"

  if [ "${Z2R_OFFLINE:-0}" = "1" ]; then
    echo -e "${red}В установленном zapret2 отсутствует upstream-файл: $rel${plain}" >&2
    return 1
  fi

  mkdir -p "$(dirname "$dest")"
  rm -f "$tmp"
  if z2r_fetch_url_to_file "$tmp" "$primary"; then
    mv -f "$tmp" "$dest"
    return 0
  fi
  if [ -n "${ZAPRET2_UPSTREAM_MIRROR_BASE:-}" ]; then
    echo -e "${yellow}GitHub недоступен для zapret2/$rel. Пробую зеркало ${ZAPRET2_UPSTREAM_MIRROR_BASE}.${plain}" >&2
    rm -f "$tmp"
    if z2r_fetch_url_to_file "$tmp" "$(z2r_upstream_mirror_url "$rel")"; then
      mv -f "$tmp" "$dest"
      return 0
    fi
  fi
  rm -f "$tmp"
  return 1
}

z2r_yandex_public_for_release() {
  local tarfile="$2"

  case "$tarfile" in
    *-openwrt-embedded.tar.gz)
      printf '%s' "$ZAPRET2_YANDEX_0952_OPENWRT"
      ;;
    *.tar.gz)
      printf '%s' "$ZAPRET2_YANDEX_0952"
      ;;
  esac
}

z2r_download_yandex_public_file() {
  local dest="$1"
  local public_url="$2"
  local api_tmp="/tmp/z2r_yadisk_$$.json"
  local href

  rm -f "$api_tmp" "$dest"
  if ! z2r_fetch_url_to_file "$api_tmp" "https://cloud-api.yandex.net/v1/disk/public/resources/download?public_key=$public_url"; then
    rm -f "$api_tmp"
    return 1
  fi
  href="$(sed -n 's/.*"href":"\([^"]*\)".*/\1/p' "$api_tmp" | sed 's/\\u0026/\&/g; s#\\/#/#g' | head -n1)"
  rm -f "$api_tmp"
  [ -n "$href" ] || return 1

  z2r_fetch_url_to_file "$dest" "$href"
}

z2r_download_zapret2_release() {
  local dest="$1"
  local ver="$2"
  local tarfile="$3"
  local primary="${ZAPRET2_RELEASE_BASE}/v${ver}/${tarfile}"
  local mirror=""
  local yadisk=""

  rm -f "$dest"

  if [ "$(zapret2_flavor_load)" = fork ]; then
    primary="${ZAPRET2_FORK_RELEASE_BASE}/v${ver}/${tarfile}"
    z2r_fetch_url_to_file "$dest" "$primary" && return 0
    rm -f "$dest"
    if [ -n "${ZAPRET2_RELEASE_MIRROR_BASE:-}" ]; then
      mirror="${ZAPRET2_RELEASE_MIRROR_BASE%/}/v${ver}/${tarfile}"
      echo -e "${yellow}GitHub недоступен для $tarfile. Пробую зеркало zapret2 release.${plain}" >&2
      z2r_fetch_url_to_file "$dest" "$mirror" && return 0
      rm -f "$dest"
    fi
    return 1
  fi

  if z2r_fetch_url_to_file "$dest" "$primary"; then
    return 0
  fi
  rm -f "$dest"

  if [ -n "$ZAPRET2_RELEASE_MIRROR_BASE" ]; then
    mirror="${ZAPRET2_RELEASE_MIRROR_BASE%/}/v${ver}/${tarfile}"
    echo -e "${yellow}GitHub недоступен для $tarfile. Пробую зеркало zapret2 release.${plain}" >&2
    if z2r_fetch_url_to_file "$dest" "$mirror"; then
      return 0
    fi
    rm -f "$dest"
  fi

  yadisk="$(z2r_yandex_public_for_release "$ver" "$tarfile")"
  if [ -n "$yadisk" ]; then
    echo -e "${yellow}Пробую Яндекс.Диск для $tarfile.${plain}" >&2
    if z2r_download_yandex_public_file "$dest" "$yadisk"; then
      return 0
    fi
    rm -f "$dest"
  fi

  return 1
}

z2r_exec_external_installer() {
  local tmp="/tmp/z2r_installer_$$"

  if [ "${Z2R_OFFLINE:-0}" = "1" ]; then
    echo "Ошибка: в архиве отсутствуют дочерние библиотеки z2r."
    exit 1
  fi

  if z2r_fetch_url_to_file "$tmp" "$Z2R_INSTALLER_URL"; then
    exec sh "$tmp" "$@"
  fi
  if [ -n "${Z2R_PROJECT_MIRROR_BASE:-}" ]      && z2r_fetch_url_to_file "$tmp" "$(z2r_mirror_url "z2r")"; then
    exec sh "$tmp" "$@"
  fi
  rm -f "$tmp"
  echo "Ошибка: не удалось загрузить внешний z2r."
  exit 1
}

#___Проверка на наличие необходимых библиотек___#

#Определяем путь скрипта, подгружаем функции
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
# Абсолютный путь к самому скрипту — для самоперезапуска (z2r_relaunch).
Z2R_SELF="$SCRIPT_DIR/$(basename -- "$0")"

# --- Миграция zator-контента из $ZAPRET2_ROOT в $ZATOR_ROOT ---
# Исторически весь zator-контент (z2r_lib, lua, webui, extra_strats, lists, files/fake)
# жил внутри /opt/zapret2 и уничтожался при каждом обновлении zapret2 (rm -rf).
# Теперь он переносится в отдельный каталог $ZATOR_ROOT и более не трогается
# при обновлении zapret2. Функция не имеет зависимостей от lib/ и безопасна
# при set -e. Идемпотентна: при повторном запуске no-op.
z2r_migrate_to_zator() {
  mkdir -p "$ZATOR_ROOT" 2>/dev/null || return 0
  local sub src dst f

  for sub in z2r_lib webui; do
    src="$ZAPRET2_ROOT/$sub"
    dst="$ZATOR_ROOT/$sub"
    [ -e "$src" ] || continue
    if [ ! -e "$dst" ]; then
      mv "$src" "$dst" 2>/dev/null || true
    else
      rm -rf "$src" 2>/dev/null || true
    fi
  done

  # Данные пользователя: если новый каталог уже создан (лаунчером/обновлением),
  # содержимое старого переносим поверх (кэш оркестра с локами), затем удаляем.
  for sub in extra_strats lists; do
    src="$ZAPRET2_ROOT/$sub"
    dst="$ZATOR_ROOT/$sub"
    [ -e "$src" ] || continue
    if [ ! -e "$dst" ]; then
      mv "$src" "$dst" 2>/dev/null || true
    else
      cp -a "$src/." "$dst/" 2>/dev/null || true
      rm -rf "$src" 2>/dev/null || true
    fi
  done

  # /opt/zapret2/lua — СМЕШАННЫЙ каталог: вместе с нашими модулями там лежат
  # lua-библиотеки самого zapret2 (zapret-lib.lua, zapret-antidpi.lua,
  # zapret-auto.lua), на которые ссылается конфиг. Переносим только наши файлы,
  # каталог и чужие файлы не трогаем.
  for f in locked.lua sni-pool.lua rst-guard.lua strategy-lock-manager.lua combined-detector.lua silent-drop-detector.lua dns-clone.lua wssize-ramp.lua strategy-validator.sh; do
    src="$ZAPRET2_ROOT/lua/$f"
    [ -f "$src" ] || continue
    if [ ! -e "$ZATOR_ROOT/lua/$f" ]; then
      mkdir -p "$ZATOR_ROOT/lua" 2>/dev/null
      mv "$src" "$ZATOR_ROOT/lua/$f" 2>/dev/null || true
    else
      rm -f "$src" 2>/dev/null || true
    fi
  done

  # Fake-файлы: переносим только files/fake, остальное в files/ — zapret2.
  src="$ZAPRET2_ROOT/files/fake"
  if [ -e "$src" ] && [ ! -e "$ZATOR_ROOT/files/fake" ]; then
    mkdir -p "$ZATOR_ROOT/files" 2>/dev/null
    mv "$src" "$ZATOR_ROOT/files/fake" 2>/dev/null || true
  fi

  # Пути в живом config/config.default: заменяем ТОЛЬКО ссылки на наши файлы
  # и поддеревья. Ссылки вида /opt/zapret2/lua/zapret-*.lua (файлы самого
  # zapret2) не трогаем. Без grep-предфильтра: BRE-альтернация "\|" не
  # поддерживается BusyBox grep; sed с отсутствующими совпадениями безопасен.
  local cfg
  for cfg in "$ZAPRET2_ROOT/config" "$ZAPRET2_ROOT/config.default"; do
    [ -f "$cfg" ] || continue
    sed -i \
      -e 's#/opt/zapret2/lua/locked.lua#/opt/zator/lua/locked.lua#g' \
      -e 's#/opt/zapret2/lua/rst-guard.lua#/opt/zator/lua/rst-guard.lua#g' \
      -e 's#/opt/zapret2/lua/strategy-lock-manager.lua#/opt/zator/lua/strategy-lock-manager.lua#g' \
      -e 's#/opt/zapret2/lua/combined-detector.lua#/opt/zator/lua/combined-detector.lua#g' \
      -e 's#/opt/zapret2/lua/silent-drop-detector.lua#/opt/zator/lua/silent-drop-detector.lua#g' \
      -e 's#/opt/zapret2/lua/dns-clone.lua#/opt/zator/lua/dns-clone.lua#g' \
      -e 's#/opt/zapret2/lua/sni-pool.lua#/opt/zator/lua/sni-pool.lua#g' \
      -e 's#/opt/zapret2/lua/wssize-ramp.lua#/opt/zator/lua/wssize-ramp.lua#g' \
      -e 's#/opt/zapret2/lua/strategy-validator.sh#/opt/zator/lua/strategy-validator.sh#g' \
      -e 's#/opt/zapret2/files/fake#/opt/zator/files/fake#g' \
      -e 's#/opt/zapret2/extra_strats#/opt/zator/extra_strats#g' \
      -e 's#/opt/zapret2/lists#/opt/zator/lists#g' \
      "$cfg" 2>/dev/null || true
  done
  return 0
}

# Классический bootstrap по-прежнему переносит старую раскладку.
if [ "$Z2R_TUI_MODE" = 0 ]; then z2r_migrate_to_zator; fi

# Проверяем наличие всех нужных lib-файлов, иначе запускаем внешний скрипт
missing_libs=0
# Предпочитаем $ZATOR_ROOT/z2r_lib (новое расположение), fallback на
# $ZAPRET2_ROOT/z2r_lib (legacy/сразу после первой установки внешним лаунчером).
if [ -f "$ZATOR_ROOT/z2r_lib/orchestra_state.sh" ]; then
  LIB_DIR="$ZATOR_ROOT/z2r_lib"
else
  LIB_DIR="$ZAPRET2_ROOT/z2r_lib"
fi
for lib in $Z2R_LIB_FILES; do
  if [ ! -f "$LIB_DIR/$lib" ]; then
    # Старый bootstrap не знает необязательные media-модули: CLI должен открыть fallback.
    case "$lib" in youtube_media.sh|quic_media.sh|tui.sh) continue ;; esac
    missing_libs=1
    break
  fi
done

if [ "$Z2R_TUI_MODE" = 1 ]; then
  if [ "$missing_libs" -ne 0 ] || [ ! -r "$LIB_DIR/tui.sh" ] || [ ! -f "$ZAPRET2_ROOT/config" ]; then
    printf '%s\n' 'TUI: нужна установленная версия Zator с lib/tui.sh. Установите или обновите Zator командой z2r.' >&2
    exit 1
  fi
  source "$LIB_DIR/tui.sh"
  if ! tui_ensure_stty; then
    printf '%s\n' 'TUI: не удалось установить stty. Классический интерфейс: z2r.' >&2
    exit 1
  fi
  if ! tui_can_start; then
    printf '%s\n' 'TUI: не удалось настроить терминал. Классический интерфейс: z2r.' >&2
    exit 1
  fi
  if ! tui_lock; then
    printf '%s\n' 'TUI: другая сессия уже открыта или каталог Zator недоступен для записи.' >&2
    exit 1
  fi
fi

if [ "$missing_libs" -ne 0 ]; then
  echo "Не найдены нужные файлы в $LIB_DIR. Запускаю внешний z2r..."
  z2r_exec_external_installer "$@"
fi

#___Сначала идут анонсы функций____

# UI helpers (пауза/печать пунктов меню/совместимость старого кода)
# Функции: pause_enter, submenu_item, exit_to_menu
source "$LIB_DIR/ui.sh"

# Определение провайдера/города + ручная установка/сброс кэша
# Функции: provider_init_once, provider_force_redetect, provider_set_manual_menu
# (внутр.: _detect_api_simple)
source "$LIB_DIR/provider.sh"

# Телеметрия (вкл/выкл один раз + отправка анонимной статистики)
# Функции: init_telemetry, send_stats
source "$LIB_DIR/telemetry.sh"

# Общий API для чтения и правки $ZAPRET2_ROOT/config
source "$LIB_DIR/config.sh"

# Общий API ручных локов стратегий
source "$LIB_DIR/orchestra_state.sh"

# Кастомные пользовательские стратегии (п.1 -> 14): после orchestra_state —
# нужен ORCH_DIR/ORCH_LOCK_FILE; сама либа опциональна для подменю (guard по type).
source "$LIB_DIR/custom_strategies.sh"

# Пользовательские блобы (панель: «Свои блобы») — после custom_strategies:
# нужны _CS_SOH и custom_strategies_blob_names/rename_blob.
source "$LIB_DIR/custom_blobs.sh"

# База подсказок по стратегиям (скачивание + вывод подсказки по провайдеру)
# Функции: update_recommendations, show_hint
source "$LIB_DIR/recommendations.sh"
source "$LIB_DIR/googlevideo_ips.sh"

# Проверка доступности ресурсов/сети (TLS 1.2/1.3) + получение домена кластера youtube (googlevideo)
# Функции: get_yt_cluster_domain, check_access, check_access_list
source "$LIB_DIR/netcheck.sh"

# “Premium” пункты 777/999 и их вспомогательные эффекты (рандом, спиннер, титулы)
# Функции: rand_from_list, spinner_for_seconds, premium_get_or_set_title, zefeer_premium_777, zefeer_space_999
source "$LIB_DIR/premium.sh"

# Логика стратегий: статус, lock-файлы, быстрый подбор
# Функции: get_current_strategies_info, orch_profile_try, Strats_Tryer
source "$LIB_DIR/strategies.sh"

# Суперавтопрогон: параллельный подбор стратегий профилей 1/2/4 + карта
# покрытий доменов РКН, прогресс в /tmp/z2r-supersweep (для CLI и Web-панели)
# Функции: supersweep_run, supersweep_menu, supersweep_cancel_running
source "$LIB_DIR/supersweep.sh"
source "$LIB_DIR/supersweep_probe.sh"

# QUIC-медиапроверка профиля 5: детект/установка h3-curl, перебор UDP-стратегий
# с проверкой видео по HTTP/3. Не обязательный модуль (как youtube_media.sh):
# старый bootstrap может его не доставить, пункт A подбора профиля 5 деградирует.
if [ -f "$LIB_DIR/quic_media.sh" ]; then
  source "$LIB_DIR/quic_media.sh"
fi

# Подменю (UI-обвязка стратегий + доп. меню управления: FLOWOFFLOAD, TCP443, провайдер)
# Функции: strategies_submenu, flowoffload_submenu, fwtype_submenu, tcp443_submenu, provider_submenu, beginner_guide_menu
source "$LIB_DIR/submenus.sh"

# Действия меню (бэкапы/сбросы/переключатели)
# Функции: backup_strats, menu_action_update_config_reset,
#          fwtype_apply, menu_action_toggle_udp_range, menu_action_set_tls_blob
source "$LIB_DIR/actions.sh"

# Развёртывание из tar-релизов и подменю обновлений (п.5). Не обязательный
# модуль: на старых установках его нет, меню п.5 деградирует до прежнего
# поведения. Лаунчер z2r вызывает его и standalone.
# Функции: deploy_from_tar, deploy_check_latest, deploy_update_menu
if [ -f "$LIB_DIR/deploy.sh" ]; then
  source "$LIB_DIR/deploy.sh"
fi

# Разовая миграция: legacy profile.lock (/opt/etc/z2r) сливается в lock-файлы
# (существующий лок побеждает), файл и каталог удаляются. Идемпотентна.
if type orch_profile_lock_migrate >/dev/null 2>&1; then
  orch_profile_lock_migrate || true
fi

# Дефолтный SNI-пул (1/2 -> @google): создаём только когда файла нет вовсе —
# «убрать пул» из меню оставляет файл (пусть пустой) и дефолт не возвращается.
if [ ! -f "$ORCH_DIR/sni_pool.tsv" ]; then
  if mkdir -p "$ORCH_DIR" && printf '1\t@google\n2\t@google\n' > "$ORCH_DIR/sni_pool.tsv"; then
    :
  else
    echo -e "${yellow}Не удалось создать дефолтный SNI-пул: $ORCH_DIR/sni_pool.tsv${plain}" >&2
  fi
fi

# Самолечение кастомных доменов: домены, дожившие в locked.tsv, но потерянные
# из TCP_Custom.txt (старые обновления затирали список), возвращаются в список.
if type custom_rkn_restore_from_locks >/dev/null 2>&1; then
  restored_domains="$(custom_rkn_restore_from_locks || true)"
  if [ -n "$restored_domains" ] && [ "$restored_domains" -gt 0 ] 2>/dev/null; then
    echo -e "${yellow}В TCP_Custom восстановлено доменов из locked.tsv: ${restored_domains}.${plain}"
  fi
fi

keenetic_policy_ndmc_is_supported() {
  local output
  [ "$hardware" = "keenetic" ] || return 1
  command -v ndmc >/dev/null 2>&1 || return 1
  output="$(ndmc -c "show ip policy" 2>/dev/null)" || return 1
  [ -n "$output" ] || return 1
  case "$output" in
    *"ndmc: system failed ["*|*"Cli::Main: failed to initialize."*) return 1 ;;
  esac
}

detect_os() {
  if ! z2r_detect_platform; then
    echo "Не удалось определить ОС. Прекращение работы скрипта." >&2
    exit 1
  fi

  #По просьбе наших слушателей) Теперь netcraze официально детектится скриптом не как keenetic, а отдельно)
  if grep -q "netcraze" "/bin/ndmc" 2>/dev/null; then
    echo "OS: $release Netcraze"
  else
    echo "OS: $release $hardware"
  fi

  if [ -z "$OSystem" ]; then
    read -re -p $'\033[31mДля этой ОС нет подходящей функции. Или ОС определение выполнено некорректно.\033[33m Рекомендуется обратиться в чат поддержки
Enter - выход
1 - Плюнуть и продолжить как OpenWRT
2 - Плюнуть и продолжить как entware
3 - Плюнуть и продолжить как VPS\033[0m\n' os_answer || os_answer=""
    case "$os_answer" in
    "1")
      OSystem="WRT"
    ;;
    "2")
      OSystem="entware"
    ;;
    "3")
      OSystem="VPS"
    ;;
    *)
      echo "Выбран выход"
      exit 0
    ;;
    esac
  fi
}


set_zapret2_init() {
  if [ "$OSystem" = "WRT" ] && [ -f "$ZAPRET2_ROOT/init.d/openwrt/zapret2" ]; then
    ZAPRET2_INIT="$ZAPRET2_ROOT/init.d/openwrt/zapret2"
  else
    ZAPRET2_INIT="$ZAPRET2_ROOT/init.d/sysv/zapret2"
  fi
  export ZAPRET2_INIT
}

z2r_archive_preflight() {
  local required_archive

  [ "${Z2R_OFFLINE:-0}" = "1" ] || return 0
  [ -n "${ZAPRET2_ARCHIVE_DIR:-}" ] && [ -d "$ZAPRET2_ARCHIVE_DIR" ] || {
    echo -e "${red}Не найден каталог vendor из установочного архива.${plain}"
    return 1
  }
  if [ "$OSystem" = "WRT" ]; then
    required_archive="$ZAPRET2_ARCHIVE_DIR/zapret2-v$ZAPRET2_VERSION-openwrt-embedded.tar.gz"
  else
    required_archive="$ZAPRET2_ARCHIVE_DIR/zapret2-v$ZAPRET2_VERSION.tar.gz"
  fi
  [ -f "$required_archive" ] || {
    echo -e "${red}Для этой платформы в bundle отсутствует $(basename "$required_archive").${plain}"
    return 1
  }
  if ! z2r_validate_tar_archive "$required_archive"; then
    echo -e "${red}Архив $(basename "$required_archive") повреждён или содержит небезопасные пути.${plain}"
    z2r_archive_download_diagnose "$required_archive"
    echo -e "${yellow}Перекачайте установочный архив zator и повторите установку.${plain}"
    return 1
  fi
  grep -Fx "zapret2-v$ZAPRET2_VERSION/install_bin.sh" < <(tar -tzf "$required_archive") >/dev/null || {
    echo -e "${red}В $(basename "$required_archive") отсутствует install_bin.sh.${plain}"
    return 1
  }
  grep -Fx "zapret2-v$ZAPRET2_VERSION/install_easy.sh" < <(tar -tzf "$required_archive") >/dev/null || {
    echo -e "${red}В $(basename "$required_archive") отсутствует install_easy.sh.${plain}"
    return 1
  }
}

cleanup_zapret2_init_dirs() {
  local init_dir="$ZAPRET2_ROOT/init.d"

  [ -d "$init_dir" ] || return 0

  if [ "$OSystem" = "WRT" ]; then
    rm -rf "$init_dir/sysv"
  else
    rm -rf "$init_dir/openwrt"
  fi
}

ORCH_DIR="$ZATOR_ROOT/extra_strats/cache/orchestra"
ORCH_LUA_LOCKED="$ZATOR_ROOT/lua/locked.lua"
SNI_POOL_LUA="$ZATOR_ROOT/lua/sni-pool.lua"
RST_GUARD_LUA="$ZATOR_ROOT/lua/rst-guard.lua"
CIRCULAR_DETECTOR_LUA="$ZATOR_ROOT/lua/combined-detector.lua"
SILENT_DROP_DETECTOR_LUA="$ZATOR_ROOT/lua/silent-drop-detector.lua"
DNS_CLONE_LUA="$ZATOR_ROOT/lua/dns-clone.lua"
RAND_DESYNC_LUA="$ZATOR_ROOT/lua/rand-desync.lua"
RAND_QUIC_LUA="$ZATOR_ROOT/lua/rand-quic.lua"
WSSIZE_RAMP_LUA="$ZATOR_ROOT/lua/wssize-ramp.lua"
STRATEGY_LOCK_MANAGER_LUA="$ZATOR_ROOT/lua/strategy-lock-manager.lua"
STRATEGY_VALIDATOR_WORKER="$ZATOR_ROOT/lua/strategy-validator.sh"
STRATEGY_VALIDATOR_OPENWRT_INIT="/etc/init.d/z2r-strategy-validator"
STRATEGY_VALIDATOR_ENTWARE_INIT="/opt/etc/init.d/S93z2r-strategy-validator"
STRATEGY_VALIDATOR_SYSTEMD_UNIT="/etc/systemd/system/z2r-strategy-validator.service"

locked_lua_update_from_repo() {
  local tmp="${ORCH_LUA_LOCKED}.tmp"

  mkdir -p "$ORCH_DIR" "$(dirname "$ORCH_LUA_LOCKED")"
  if ! z2r_download_project_file "$tmp" "orchestra/locked.lua"; then
    echo -e "${red}Не удалось скачать locked.lua.${plain}"
    return 1
  fi

  mv "$tmp" "$ORCH_LUA_LOCKED"
  echo -e "${green}locked.lua обновлен из репозитория.${plain}"
}

rst_guard_lua_update_from_repo() {
  local tmp="${RST_GUARD_LUA}.tmp"

  mkdir -p "$(dirname "$RST_GUARD_LUA")"
  if ! z2r_download_project_file "$tmp" "lua/rst-guard.lua"; then
    echo -e "${red}Не удалось скачать rst-guard.lua.${plain}"
    return 1
  fi

  mv "$tmp" "$RST_GUARD_LUA"
  echo -e "${green}rst-guard.lua обновлен из репозитория.${plain}"
}

circular_runtime_update_from_repo() {
  mkdir -p "$ZATOR_ROOT/lua"
  z2r_download_project_file "$CIRCULAR_DETECTOR_LUA" "lua/combined-detector.lua" || return 1
  z2r_download_project_file "$SILENT_DROP_DETECTOR_LUA" "lua/silent-drop-detector.lua" || return 1
  z2r_download_project_file "$DNS_CLONE_LUA" "lua/dns-clone.lua" || return 1
  z2r_download_project_file "$SNI_POOL_LUA" "lua/sni-pool.lua" || return 1
  # ранд-модули ветки exp/rand-tls-quic (стратегии tpl 45-53 и P5 33-38):
  # config.default подключает их через --lua-init, без файлов демона не старт
  z2r_download_project_file "$RAND_DESYNC_LUA" "lua/rand-desync.lua" || return 1
  z2r_download_project_file "$RAND_QUIC_LUA" "lua/rand-quic.lua" || return 1
  # SNI-наборы: sni_zator.txt — проектный (обновляем как есть: google, rkn,
  # будущие секции), sni_user.txt — пользовательский, существующий не
  # перезаписываем (как netrogat.txt); свои секции пользователь ведёт там.
  z2r_download_project_file "$ZATOR_ROOT/extra_strats/sni_zator.txt" \
    "extra_strats/sni_zator.txt" || true
  if [ ! -f "$ZATOR_ROOT/extra_strats/sni_user.txt" ]; then
    z2r_download_project_file "$ZATOR_ROOT/extra_strats/sni_user.txt" \
      "extra_strats/sni_user.txt" || true
  fi
  z2r_download_project_file "$WSSIZE_RAMP_LUA" "lua/wssize-ramp.lua" || return 1
  if [ -n "$WSSIZE_RAMP_FIREWALL" ] && [ -d "$(dirname "$WSSIZE_RAMP_FIREWALL")/.." ]; then
    mkdir -p "$(dirname "$WSSIZE_RAMP_FIREWALL")"
    z2r_download_project_file "$WSSIZE_RAMP_FIREWALL" "tools/wssize-ramp-firewall.sh" || return 1
    chmod +x "$WSSIZE_RAMP_FIREWALL"
  fi
  if googlevideo_local_collection_supported "$OSystem"; then
    if mkdir -p "$ZATOR_ROOT/tools" \
      && z2r_download_project_file "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" "tools/googlevideo-dns-listener.sh"; then
      chmod +x "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" || echo -e "${yellow}Не удалось выставить права на Googlevideo listener.${plain}" >&2
    else
      echo -e "${yellow}Не удалось обновить Googlevideo listener; будет использоваться центральный список.${plain}" >&2
    fi
  fi
  z2r_download_project_file "$STRATEGY_LOCK_MANAGER_LUA" "lua/strategy-lock-manager.lua" || return 1
  z2r_download_project_file "$STRATEGY_VALIDATOR_WORKER" "lua/strategy-validator.sh" || return 1
  chmod +x "$STRATEGY_VALIDATOR_WORKER"
  # ndm-хук Keenetic обновляем только уже установленный и атомарно, без записи
  # на флеш при том же содержимом (z2r_download_project_file перезаписывает
  # всегда): источник качаем в /tmp, заменяет config_keenetic_hook_sync.
  if [ "${hardware:-}" = keenetic ] && type config_keenetic_hook_sync >/dev/null 2>&1 &&
     [ -f "${Z2R_KEENETIC_HOOK:-/opt/etc/ndm/netfilter.d/000-zapret2.sh}" ]; then
    local hook_src="/tmp/z2r-ndm-hook.$$.sh"
    if ! z2r_download_project_file "$hook_src" "Entware/000-zapret2.sh" ||
       ! config_keenetic_hook_sync "$hook_src"; then
      echo -e "${yellow}ndm-хук Keenetic не обновлён, доедет при следующем обновлении из меню.${plain}" >&2
    fi
    rm -f "$hook_src"
  fi
}

# client-scope-config.lua is a persistent generated state file. Download the
# default only for a fresh install; updates must not overwrite user settings.
client_scope_lua_config_install_default() {
  local dest="$ZATOR_ROOT/lua/client-scope-config.lua"
  [ -f "$dest" ] || z2r_download_project_file "$dest" "lua/client-scope-config.lua" || return 1
}

strategy_validator_install_service() {
  local validator_path="/opt/bin:/opt/sbin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  if ! PATH="$validator_path" command -v curl >/dev/null 2>&1; then
    echo -e "${red}Для strategy-validator нужен curl.${plain}"
    return 1
  fi

  case "$OSystem" in
    WRT)
      z2r_download_project_file "$STRATEGY_VALIDATOR_OPENWRT_INIT" "init.d/openwrt/z2r-strategy-validator" || return 1
      chmod +x "$STRATEGY_VALIDATOR_OPENWRT_INIT"
      "$STRATEGY_VALIDATOR_OPENWRT_INIT" enable 2>/dev/null || true
      "$STRATEGY_VALIDATOR_OPENWRT_INIT" restart 2>/dev/null || "$STRATEGY_VALIDATOR_OPENWRT_INIT" start 2>/dev/null || return 1
      ;;
    entware)
      z2r_download_project_file "$STRATEGY_VALIDATOR_ENTWARE_INIT" "Entware/z2r-strategy-validator" || return 1
      chmod +x "$STRATEGY_VALIDATOR_ENTWARE_INIT"
      "$STRATEGY_VALIDATOR_ENTWARE_INIT" restart 2>/dev/null || "$STRATEGY_VALIDATOR_ENTWARE_INIT" start 2>/dev/null || return 1
      ;;
    VPS)
      if ! command -v systemctl >/dev/null 2>&1 || [ ! -d /etc/systemd/system ]; then
        echo -e "${red}Для strategy-validator на этой VPS нужен systemd.${plain}"
        return 1
      fi
      cat > "$STRATEGY_VALIDATOR_SYSTEMD_UNIT" <<'EOF'
[Unit]
Description=z2r strategy validation worker
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=/bin/sh -c 'mkdir -p /tmp/z2r-strategy-validation && user=$(/bin/sed -n "s/^WS_USER=//p" @ZAPRET2_ROOT@/config | /usr/bin/head -n1); [ -n "$user" ] || user=nobody; /bin/chown "$user" /tmp/z2r-strategy-validation && /bin/chmod 700 /tmp/z2r-strategy-validation'
ExecStart=@ZATOR_ROOT@/lua/strategy-validator.sh --daemon
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
      sed -i \
        -e "s#@ZAPRET2_ROOT@#$ZAPRET2_ROOT#g" \
        -e "s#@ZATOR_ROOT@#$ZATOR_ROOT#g" \
        "$STRATEGY_VALIDATOR_SYSTEMD_UNIT"
      systemctl daemon-reload
      systemctl enable z2r-strategy-validator.service
      systemctl restart z2r-strategy-validator.service
      ;;
  esac
}

strategy_validator_remove_service() {
  case "$OSystem" in
    WRT)
      [ -f "$STRATEGY_VALIDATOR_OPENWRT_INIT" ] || return 0
      "$STRATEGY_VALIDATOR_OPENWRT_INIT" stop 2>/dev/null || true
      "$STRATEGY_VALIDATOR_OPENWRT_INIT" disable 2>/dev/null || true
      rm -f "$STRATEGY_VALIDATOR_OPENWRT_INIT"
      ;;
    entware)
      [ -f "$STRATEGY_VALIDATOR_ENTWARE_INIT" ] || return 0
      "$STRATEGY_VALIDATOR_ENTWARE_INIT" stop 2>/dev/null || true
      rm -f "$STRATEGY_VALIDATOR_ENTWARE_INIT"
      ;;
    VPS)
      if command -v systemctl >/dev/null 2>&1 && [ -f "$STRATEGY_VALIDATOR_SYSTEMD_UNIT" ]; then
        systemctl disable --now z2r-strategy-validator.service >/dev/null 2>&1 || true
        rm -f "$STRATEGY_VALIDATOR_SYSTEMD_UNIT"
        systemctl daemon-reload >/dev/null 2>&1 || true
      fi
      ;;
  esac
}

# Классический запуск также восстанавливает недостающие Lua-файлы.
# TUI показывает установленное состояние без сетевого ремонта при входе.
if [ "$Z2R_TUI_MODE" = 0 ] && [ -f "$ZAPRET2_ROOT/config" ]; then
  if [ ! -s "$ORCH_LUA_LOCKED" ]; then
    echo "Не найден locked.lua. Пытаюсь скачать из репозитория..."
    locked_lua_update_from_repo || true
  fi
  if [ ! -s "$RST_GUARD_LUA" ]; then
    echo "Не найден rst-guard.lua. Пытаюсь скачать из репозитория..."
    rst_guard_lua_update_from_repo || true
  fi
  if [ ! -s "$CIRCULAR_DETECTOR_LUA" ] || [ ! -s "$SILENT_DROP_DETECTOR_LUA" ] || \
     [ ! -s "$DNS_CLONE_LUA" ] || [ ! -s "$SNI_POOL_LUA" ] || \
     [ ! -s "$RAND_DESYNC_LUA" ] || [ ! -s "$RAND_QUIC_LUA" ] || \
     [ ! -s "$STRATEGY_LOCK_MANAGER_LUA" ] || [ ! -s "$STRATEGY_VALIDATOR_WORKER" ]; then
    echo "Не найдены Lua-модули circular. Пытаюсь скачать из репозитория..."
    circular_runtime_update_from_repo || true
  fi
fi

_fallback_strategy_text() {
  local profile="$1" proto="$2"
  local file="$ORCH_DIR/locked.manual.tsv"
  if [ -f "$file" ]; then
    local val
    val="$(awk -F '\t' -v p="$profile" -v pr="$proto" '$1==p && $2==pr && $3 ~ /^[0-9]+$/ {print $3; exit}' "$file")"
    if [ -n "$val" ]; then
      echo "$val"
      return
    fi
  fi
  echo "не задана"
}

fallback_strategy_text() {
  _fallback_strategy_text "8" "tls"
}

fallback_http_strategy_text() {
  _fallback_strategy_text "9" "http"
}

_fallback_profile_try() {
  local profile="$1" title="$2" proto="$3" test_url="$4"
  local prev_lock_file="${ORCH_LOCK_FILE:-$ORCH_DIR/locked.tsv}"
  ORCH_LOCK_FILE="$ORCH_DIR/locked.manual.tsv"
  orch_profile_try "$profile" "$title" "$proto" "$test_url"
  ORCH_LOCK_FILE="$prev_lock_file"
}

fallback_profile_try() {
  _fallback_profile_try "8" "Профиль 8: fallback (безразборный блок)" "tls" ""
}

fallback_http_profile_try() {
  _fallback_profile_try "9" "Профиль 9: fallback HTTP (безразборный блок)" "http" "http://deb.torproject.org/torproject.org"
}

change_user() {
   if "$ZAPRET2_ROOT/nfq2/nfqws2" --dry-run --user="nobody" 2>&1 | grep -q "queue"; then
    echo "WS_USER=nobody"
	sed -i 's/^#\(WS_USER=nobody\)/\1/' "$ZAPRET2_ROOT/config.default"
   elif "$ZAPRET2_ROOT/nfq2/nfqws2" --dry-run --user="$(head -n1 /etc/passwd | cut -d: -f1)" 2>&1 | grep -q "queue"; then
    echo "WS_USER=$(head -n1 /etc/passwd | cut -d: -f1)"
    sed -i "s/^#WS_USER=nobody$/WS_USER=$(head -n1 /etc/passwd | cut -d: -f1)/" "$ZAPRET2_ROOT/config.default"
   else
    echo -e "${yellow}WS_USER не подошёл. Скорее всего будут проблемы. Если что - пишите в саппорт${plain}"
   fi
}

ensure_nfqws2_stopped() {
  z2r_service_action stop || echo -e "${red}Команда остановки zapret2 вернула ошибку — проверьте состояние (п.2).${plain}"
  sleep 1
  local pid
  for pid in $(pidof nfqws2 2>/dev/null); do
    if [ -r "/proc/$pid/cmdline" ] \
       && grep -aq 'qnum=65535' "/proc/$pid/cmdline" 2>/dev/null; then
      continue
    fi
    kill -9 "$pid" 2>/dev/null || true
  done
  sleep 1
}

blockcheck2_run_summary() {
  local blockcheck_path="$ZAPRET2_ROOT/blockcheck2.sh"
  local test_name="z4r"
  local default_target="static.rutracker.cc/templates/v1/min/4e695e8ea9cf5a1dcc7aed231b887c51.lib.min.js"
  local test_target="${Z2R_BLOCKCHECK2_DOMAINS:-$default_target}"
  if [ -z "$Z2R_BLOCKCHECK2_DOMAINS" ]; then
    local custom_domain=""
    read -re -p $'\033[36mСвой сайт вместо стандартного (Enter - '$'\033[0m'"rutracker): " custom_domain || true
    custom_domain="$(echo "$custom_domain" | tr -d '\r\n')"
    custom_domain="${custom_domain#http://}"
    custom_domain="${custom_domain#https://}"
    custom_domain="${custom_domain%/*}"
    [ -n "$custom_domain" ] && test_target="$custom_domain"
  fi
  local log_dir="/tmp/zapret2/cache/blockcheck2"
  local provider_file="$ZATOR_ROOT/extra_strats/cache/provider.txt"
  local provider_label="" provider_sanitized="" ts=""
  local log_file="" summary_file="" summary_public=""
  local uuid_suffix=""
  local was_running=0 rc=0
  local pid=0 start_ts=0
  local progress_file="/tmp/blockcheck2_progress_$$"

  if [ ! -x "$blockcheck_path" ]; then
    echo -e "${red}blockcheck2.sh не найден или не исполняемый: $blockcheck_path${plain}"
    return 1
  fi

  blockcheck2_prepare_z4r_test || return 1

  if pidof nfqws2 >/dev/null; then
    was_running=1
    ensure_nfqws2_stopped
    echo -e "${green}Выполнена команда остановки zapret2${plain}"
  fi

  mkdir -p "$log_dir"
  ts="$(date +%Y%m%d_%H%M%S)"
  if [ -s "$provider_file" ]; then
    provider_label="$(cat "$provider_file")"
  else
    provider_label="Unknown"
  fi
  provider_sanitized="$(echo "$provider_label" | tr -cd 'a-zA-Z0-9 ._-' | tr ' ' '_' | cut -c1-60)"
  [ -z "$provider_sanitized" ] && provider_sanitized="Unknown"

  uuid_suffix="$(blockcheck2_get_uuid)"
  log_file="$log_dir/blockcheck2_${provider_sanitized}_${ts}_${uuid_suffix}.log"
  summary_file="$log_dir/blockcheck2_${provider_sanitized}_${ts}_${uuid_suffix}.summary"
  summary_public="$ZAPRET2_ROOT/blockcheck2_summary.txt"

  echo -e "${yellow}Запускаю blockcheck2 TEST=$test_name для $test_target...${plain}"
  start_ts="$(date +%s)"
  CURL_HTTPS_GET=1 BATCH=1 TEST="$test_name" DOMAINS="$test_target" ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 BC2_PROGRESS_FILE="$progress_file" ZAPRET_BASE="$ZAPRET2_ROOT" "$blockcheck_path" >"$log_file" 2>&1 &
  pid=$!
  if [ "$pid" -gt 0 ]; then
    local spin='|/-\' idx=0 pct=0 elapsed=0 elapsed_fmt="" overrun_notice=0
    local done=0 total=0 eta=0 eta_fmt=""
    while kill -0 "$pid" >/dev/null 2>&1; do
      elapsed=$(( $(date +%s) - start_ts ))
      if [ -s "$progress_file" ]; then
        read -r done total <"$progress_file" 2>/dev/null || { done=0; total=0; }
        if [ -n "$total" ] && [ "$total" -gt 0 ]; then
          pct=$(( (done * 100) / total ))
          if [ "$done" -gt 0 ]; then
            eta=$(( (elapsed * (total - done)) / done ))
            eta_fmt="$(blockcheck2_format_elapsed "$eta")"
          else
            eta_fmt="?"
          fi
        else
          pct="$(blockcheck2_progress_percent "$elapsed")"
          eta_fmt="?"
        fi
      else
        pct="$(blockcheck2_progress_percent "$elapsed")"
        eta_fmt="?"
      fi
      elapsed_fmt="$(blockcheck2_format_elapsed "$elapsed")"
      printf "\r${yellow}blockcheck2: %3s%% %s elapsed %s ETA %s${plain}" "$pct" "${spin:$idx:1}" "$elapsed_fmt" "$eta_fmt"
      if [ "$pct" -ge 100 ] && [ "$overrun_notice" -eq 0 ]; then
        echo -e "\n${yellow}Скрипт выполняется дольше обычного. Это ожидаемо. Дождитесь завершения работы скрипта.${plain}"
        echo -e "\n${yellow}И вообще 146% - не предел${plain}"
        overrun_notice=1
      fi
      idx=$(( (idx + 1) % 4 ))
      sleep 1
    done
    wait "$pid" || rc=$?
    rm -f "$progress_file" 2>/dev/null || true
    elapsed_fmt="$(blockcheck2_format_elapsed "$(( $(date +%s) - start_ts ))")"
    printf "\r${yellow}blockcheck2: 100%% done (elapsed %s)${plain}\n" "$elapsed_fmt"
  else
    echo -e "${red}Не удалось запустить blockcheck2.${plain}"
    rc=1
  fi

  # Extract SUMMARY block only
  awk '
    /^\* SUMMARY/ {in_summary=1}
    in_summary {
      if (/^\* COMMON/ || /^Please note this SUMMARY/ || /^Understanding how strategies work/) exit
      print
    }
  ' "$log_file" > "$summary_file"

  if [ ! -s "$summary_file" ]; then
    echo -e "${red}SUMMARY не найден. Лог сохранен: $log_file${plain}"
  else
    cp "$summary_file" "$summary_public"
    echo -e "${green}SUMMARY сохранен для просмотра: $summary_public${plain}"
    echo -e "${yellow}Пожалуйста, отправьте этот файл в чат z4r: $summary_public${plain}"
    echo -e "${yellow}Нажмите Enter чтобы продолжить${plain}"
    read -r || true
  fi

  if [ "$was_running" -eq 1 ]; then
    z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
    echo -e "${green}zapret2 восстановлен (restart)${plain}"
  fi

  return $rc
}

blockcheck2_prepare_z4r_test() {
  local test_dir="$ZAPRET2_ROOT/blockcheck2.d/z4r"
  local src_dir="$SCRIPT_DIR/blockcheck2.d/z4r"
  local file dest

  mkdir -p "$test_dir" || return 1
  for file in 10-list.sh list_https_tls12.txt list_https_tls13.txt; do
    dest="$test_dir/$file"
    if [ -f "$src_dir/$file" ]; then
      cp -f "$src_dir/$file" "$dest" || return 1
    elif ! z2r_download_project_file "$dest" "blockcheck2.d/z4r/$file" && [ ! -s "$dest" ]; then
      echo -e "${red}Не удалось установить blockcheck2.d/z4r/$file${plain}"
      return 1
    fi
  done
  chmod +x "$test_dir/10-list.sh" 2>/dev/null || true
  return 0
}

blockcheck2_progress_percent() {
  local elapsed="$1"
  local total=$((2 * 60 * 60))
  if [ "$elapsed" -le 0 ]; then
    echo 0
    return
  fi
  echo $(( (elapsed * 100) / total ))
}

blockcheck2_format_elapsed() {
  local total="$1" hours=0 mins=0 secs=0
  if [ "$total" -ge 3600 ]; then
    hours=$(( total / 3600 ))
    mins=$(( (total % 3600) / 60 ))
    secs=$(( total % 60 ))
    printf "%dh%02dm%02ds" "$hours" "$mins" "$secs"
  elif [ "$total" -ge 60 ]; then
    mins=$(( total / 60 ))
    secs=$(( total % 60 ))
    printf "%dm%02ds" "$mins" "$secs"
  else
    printf "%ss" "$total"
  fi
}

blockcheck2_get_uuid() {
  local tel_uuid=""
  if [ -n "$TELEMETRY_CFG" ] && [ -f "$TELEMETRY_CFG" ]; then
    source "$TELEMETRY_CFG"
  fi
  if [ -z "$tel_uuid" ]; then
    if [ -f /proc/sys/kernel/random/uuid ]; then
      tel_uuid="$(cut -c1-8 /proc/sys/kernel/random/uuid)"
    else
      tel_uuid="$(date +%s%N | md5sum | head -c 8)"
    fi
    if [ -n "$TELEMETRY_CFG" ]; then
      mkdir -p "$(dirname "$TELEMETRY_CFG")"
      echo "tel_enabled=${tel_enabled:-0}" > "$TELEMETRY_CFG"
      echo "tel_uuid=$tel_uuid" >> "$TELEMETRY_CFG"
    fi
  fi
  echo "$tel_uuid"
}

#Создаём папки и забираем файлы папок lists, fake, extra_strats, копируем конфиг
z2r_install_runtime_libs_from_archive() {
  local lib

  [ "${Z2R_OFFLINE:-0}" = "1" ] || return 0
  mkdir -p "$ZATOR_ROOT/z2r_lib"
  for lib in $Z2R_LIB_FILES; do
    z2r_download_project_file "$ZATOR_ROOT/z2r_lib/$lib" "lib/$lib" || return 1
  done
  if mkdir -p "$ZATOR_ROOT/tools" \
    && z2r_download_project_file "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" "tools/googlevideo-dns-listener.sh"; then
    chmod +x "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" || echo -e "${yellow}Не удалось выставить права на Googlevideo listener.${plain}" >&2
  else
    echo -e "${yellow}Не удалось установить Googlevideo listener; будет использоваться центральный список.${plain}" >&2
  fi
  z2r_install_googlevideo_sniffer || echo -e "${yellow}Не удалось установить Googlevideo sniffer; локальный сбор будет недоступен.${plain}" >&2
}

# Обёртка загрузки для get_repo: при повторной установке zapret2 (меню 2/5->6,
# Z2R_GET_REPO_SKIP_EXISTING=1) существующий непустой zator-контент не
# перекачиваем — он не зависит от версии запрета. Файлы в свежесозданный
# $ZAPRET2_ROOT (config.default, иниты запрета) под заграждение не попадают:
# их там просто нет. Обновление контента — отдельный путь (меню 5 -> 7 / 5 -> 2).
z2r_repo_get() {
  # Пропуск действует ТОЛЬКО на zator-контент ($ZATOR_ROOT): файлы в
  # $ZAPRET2_ROOT обязаны обновляться всегда — архив zapret2 распаковывает
  # туда СВОИ config.default/иниты, которые затор должен перезаписать
  # (иначе остаются апстримовские настройки и парсер стратегий даёт 0).
  case "$1" in
    "$ZATOR_ROOT"/*)
      if [ "${Z2R_GET_REPO_SKIP_EXISTING:-0}" = "1" ] && [ -s "$1" ]; then
        return 0
      fi
      ;;
  esac
  z2r_download_project_file "$1" "$2"
}


get_repo() {
  local fake_archive="/tmp/z2r_fake_files_$$.tar.gz"

  # zator-контент разворачивается в $ZATOR_ROOT (не затрагивается обновлением zapret2).
  mkdir -p "$ZATOR_ROOT/lists" "$ZATOR_ROOT/extra_strats" "$ZATOR_ROOT/extra_strats/cache" "$ZATOR_ROOT/files/fake"
  mkdir -p "$ORCH_DIR"
  z2r_install_runtime_libs_from_archive || return 1
  client_scope_lua_config_install_default || return 1
  chmod 777 "$ORCH_DIR" 2>/dev/null || true
  # При повторной установке lua-модули и сервисы валидаторов уже на месте:
  # не качаем и не переустанавливаем (полный прогон — только если что-то
  # отсутствует или это первая установка).
  if [ "${Z2R_GET_REPO_SKIP_EXISTING:-0}" = "1" ] && [ -s "$ORCH_LUA_LOCKED" ]; then
    :
  else
    locked_lua_update_from_repo || true
  fi
  if [ "${Z2R_GET_REPO_SKIP_EXISTING:-0}" = "1" ] && [ -s "$RST_GUARD_LUA" ]; then
    :
  else
    rst_guard_lua_update_from_repo || true
  fi
  if [ "${Z2R_GET_REPO_SKIP_EXISTING:-0}" = "1" ] && [ -s "$CIRCULAR_DETECTOR_LUA" ] && [ -s "$SILENT_DROP_DETECTOR_LUA" ] && [ -s "$DNS_CLONE_LUA" ] && [ -s "$SNI_POOL_LUA" ] && [ -s "$RAND_DESYNC_LUA" ] && [ -s "$RAND_QUIC_LUA" ] && [ -s "$STRATEGY_LOCK_MANAGER_LUA" ]; then
    :
  else
    circular_runtime_update_from_repo || return 1
  fi
  if googlevideo_local_collection_supported "$OSystem"; then
    if [ ! -x "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" ]; then
      if mkdir -p "$ZATOR_ROOT/tools" \
        && z2r_download_project_file "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" "tools/googlevideo-dns-listener.sh"; then
        chmod +x "$ZATOR_ROOT/tools/googlevideo-dns-listener.sh" || echo -e "${yellow}Не удалось выставить права на Googlevideo listener.${plain}" >&2
      else
        echo -e "${yellow}Не удалось установить Googlevideo listener; будет использоваться центральный список.${plain}" >&2
      fi
    fi
    z2r_install_googlevideo_sniffer || echo -e "${yellow}Не удалось обновить Googlevideo sniffer; локальный сбор останется недоступен до следующей попытки.${plain}" >&2
    # Reinstall-skip above bypasses circular_runtime_update_from_repo(), where
    # the SysV/OpenWrt callback is normally deployed. Without this hook the
    # collector assets exist, but nothing starts the listener with zapret2.
    if [ -n "$WSSIZE_RAMP_FIREWALL" ] && [ -d "$(dirname "$WSSIZE_RAMP_FIREWALL")/.." ] \
      && [ ! -x "$WSSIZE_RAMP_FIREWALL" ]; then
      mkdir -p "$(dirname "$WSSIZE_RAMP_FIREWALL")"
      z2r_download_project_file "$WSSIZE_RAMP_FIREWALL" "tools/wssize-ramp-firewall.sh" || return 1
      chmod +x "$WSSIZE_RAMP_FIREWALL"
    fi
  fi
  if [ "${Z2R_GET_REPO_SKIP_EXISTING:-0}" = "1" ] && { [ -x "$STRATEGY_VALIDATOR_ENTWARE_INIT" ] || [ -x "$STRATEGY_VALIDATOR_OPENWRT_INIT" ] || [ -f "$STRATEGY_VALIDATOR_SYSTEMD_UNIT" ]; }; then
    :
  else
    strategy_validator_install_service || return 1
  fi
  # netrogat.txt — пользовательский список исключений: существующий файл не
  # перезаписываем (иначе обновления затирают добавленные домены). Остальные
  # списки в цикле — проектные, обновляем их как есть.
  for listfile in cloudflare-ipset.txt cloudflare-ipset_v6.txt russia-discord.txt russia-youtube-rtmps.txt russia-youtube.txt russia-youtubeQ.txt tg_cidr.txt; do
    z2r_repo_get "$ZATOR_ROOT/lists/$listfile" "lists/$listfile" || return 1
  done
  if [ ! -f "$ZATOR_ROOT/lists/netrogat.txt" ]; then
    z2r_download_project_file "$ZATOR_ROOT/lists/netrogat.txt" "lists/netrogat.txt" || touch "$ZATOR_ROOT/lists/netrogat.txt"
  fi
  # fake-архив нужен только когда блобы ещё не распакованы (при повторной
  # установке files/fake уже на месте: tar качать и распаковывать незачем)
  local need_fake=1
  if [ "${Z2R_GET_REPO_SKIP_EXISTING:-0}" = "1" ] && [ -s "$ZATOR_ROOT/files/fake/stun.bin" ]; then
    need_fake=0
  fi
  if [ "$need_fake" = 1 ]; then
    z2r_repo_get "$fake_archive" "fake_files.tar.gz" || return 1
    tar -xzf "$fake_archive" -C "$ZATOR_ROOT/files/fake" || {
      rm -f "$fake_archive"
      return 1
    }
    rm -f "$fake_archive"
  fi
  z2r_repo_get "$ZATOR_ROOT/extra_strats/UDP_YT_list.txt" "extra_strats/UDP/YT/List.txt" || return 1
  z2r_repo_get "$ZATOR_ROOT/extra_strats/TCP_RKN_list.txt" "extra_strats/TCP/RKN/List.txt" || return 1
  # TCP_Custom.txt — пользовательский список: существующий файл не трогаем.
  # Старое безусловное скачивание затирало домены пустым Custom.txt из репо
  # при каждом обновлении, при этом локи в locked.tsv переживали.
  if [ ! -f "$ZATOR_ROOT/extra_strats/TCP_Custom.txt" ]; then
    z2r_download_project_file "$ZATOR_ROOT/extra_strats/TCP_Custom.txt" "extra_strats/TCP/RKN/Custom.txt" || touch "$ZATOR_ROOT/extra_strats/TCP_Custom.txt"
  fi
  z2r_repo_get "$ZATOR_ROOT/extra_strats/TCP_YT_list.txt" "extra_strats/TCP/YT/List.txt" || return 1
  z2r_repo_get "$ZATOR_ROOT/extra_strats/TCP_Discord.txt" "extra_strats/TCP/RKN/Discord.txt" || return 1
  blockcheck2_prepare_z4r_test || return 1
  if [ ! -f "$ZATOR_ROOT/files/fake/custom_tls.bin" ]; then
    mkdir -p "$ZATOR_ROOT/files/fake"
    if ! z2r_download_project_file "$ZATOR_ROOT/files/fake/custom_tls.bin" "fake/custom_tls.bin"; then
      echo -e "${yellow}Не удалось скачать custom_tls.bin: нет curl/wget.${plain}"
    fi
  fi
  touch "$ZATOR_ROOT/lists/autohostlist.txt"
  if [ -d /opt/extra_strats ]; then
    rm -rf "$ZATOR_ROOT/extra_strats"
    mv /opt/extra_strats "$ZATOR_ROOT/"
    echo "Востановление настроек подбора из резерва выполнено."
  fi
  if [ ! -f "$ZATOR_ROOT/extra_strats/TCP_Custom.txt" ]; then
    mkdir -p "$ZATOR_ROOT/extra_strats"
    z2r_download_project_file "$ZATOR_ROOT/extra_strats/TCP_Custom.txt" "extra_strats/TCP/RKN/Custom.txt" || touch "$ZATOR_ROOT/extra_strats/TCP_Custom.txt"
  fi
  if [ ! -f "$ZATOR_ROOT/extra_strats/TCP_RKN_domains_by_substring.txt" ]; then
    mkdir -p "$ZATOR_ROOT/extra_strats"
    z2r_download_project_file "$ZATOR_ROOT/extra_strats/TCP_RKN_domains_by_substring.txt" "extra_strats/TCP/RKN/Domains_By_Substring.txt" || touch "$ZATOR_ROOT/extra_strats/TCP_RKN_domains_by_substring.txt"
  fi
  if [ ! -f "$ZATOR_ROOT/lists/netrogat_substrings.txt" ]; then
    z2r_download_project_file "$ZATOR_ROOT/lists/netrogat_substrings.txt" "lists/netrogat_substrings.txt" || touch "$ZATOR_ROOT/lists/netrogat_substrings.txt"
  fi
  mkdir -p "$ZATOR_ROOT/data/providers"
  if z2r_repo_get "$ZATOR_ROOT/data/providers/asn.txt" "data/providers/asn.txt"; then
    grep -qE '^[0-9]+:' "$ZATOR_ROOT/data/providers/asn.txt" 2>/dev/null || rm -f "$ZATOR_ROOT/data/providers/asn.txt"
  fi
  if [ -f "/opt/netrogat.txt" ]; then
    mv -f /opt/netrogat.txt "$ZATOR_ROOT/lists/netrogat.txt"
    echo "Востановление листа исключений выполнено."
  fi
  # config.default и keenetic-policy.sh — zapret2-native, остаются в $ZAPRET2_ROOT.
 z2r_download_project_file "$ZAPRET2_ROOT/config.default" "config.default" || return 1
  # Add new optional settings without breaking an older deployed template.
  config_client_scope_ensure "$ZAPRET2_ROOT/config.default" || return 1
  mkdir -p "$ZATOR_ROOT/firewall"
  z2r_repo_get "$ZATOR_ROOT/firewall/client-scope-iptables.sh" "firewall/client-scope-iptables.sh" || return 1
  z2r_repo_get "$ZATOR_ROOT/firewall/client-scope-nft.sh" "firewall/client-scope-nft.sh" || return 1
  chmod +x "$ZATOR_ROOT/firewall/client-scope-iptables.sh" "$ZATOR_ROOT/firewall/client-scope-nft.sh"
  if [ "$hardware" = "keenetic" ]; then
    z2r_download_project_file "$ZAPRET2_ROOT/init.d/sysv/keenetic-policy.sh" "Entware/keenetic-policy.sh" || return 1
    chmod +x "$ZAPRET2_ROOT/init.d/sysv/keenetic-policy.sh"
  fi
  config_fwtype_apply_default "$ZAPRET2_ROOT/config.default" || return 1
# cache
mkdir -p "$ZATOR_ROOT/extra_strats/cache"

if type z2r_media_offer_jq >/dev/null 2>&1; then
  z2r_media_offer_jq
fi

}

# Client-scope config snapshot survives the destructive zapret2 reinstall.
CLIENT_SCOPE_CONFIG_SNAPSHOT="/tmp/z2r_client_scope_config.$$"
client_scope_config_snapshot() {
  rm -f "$CLIENT_SCOPE_CONFIG_SNAPSHOT"
  [ -f "$ZAPRET2_ROOT/config" ] || return 0
  cp -f "$ZAPRET2_ROOT/config" "$CLIENT_SCOPE_CONFIG_SNAPSHOT"
}

client_scope_config_restore() {
  [ -f "$CLIENT_SCOPE_CONFIG_SNAPSHOT" ] || return 0
  [ -f "$ZAPRET2_ROOT/config" ] || { rm -f "$CLIENT_SCOPE_CONFIG_SNAPSHOT"; return 0; }
  config_client_scope_apply "$CLIENT_SCOPE_CONFIG_SNAPSHOT" "$ZAPRET2_ROOT/config" || true
  config_client_scope_ensure "$ZAPRET2_ROOT/config" || true
  client_scope_lua_config_sync "$ZAPRET2_ROOT/config" || true
  rm -f "$CLIENT_SCOPE_CONFIG_SNAPSHOT"
}

client_scope_firewall_apply_active_config() {
 [ -f "$ZAPRET2_ROOT/config" ] || return 0
 client_scope_firewall_reconcile || true
}

remove_zapret() {
 # Cleanup is independent of the feature flag. Prefer the active config's
 # backend; when config is already absent, clean both isolated backends.
 if [ -f "$ZAPRET2_ROOT/config" ]; then
  client_scope_firewall_action cleanup || true
 else
  CLIENT_SCOPE_FIREWALL_BACKEND=nftables client_scope_firewall_action cleanup || true
  CLIENT_SCOPE_FIREWALL_BACKEND=iptables client_scope_firewall_action cleanup || true
 fi
 if [ -f "$ZAPRET2_INIT" ] && [ -f "$ZAPRET2_ROOT/config" ]; then
 	z2r_service_action stop || echo -e "${yellow}Не удалось остановить zapret2 перед удалением — продолжаю.${plain}"
 fi
 if [ -f "$ZAPRET2_ROOT/config" ] && [ -f "$ZAPRET2_ROOT/uninstall_easy.sh" ]; then
     echo "Выполняем zapret2/uninstall_easy.sh"
     sh "$ZAPRET2_ROOT/uninstall_easy.sh"
     echo "Скрипт uninstall_easy.sh выполнен."
 else
     echo "zapret2 не инсталлирован в систему. Переходим к следующему шагу."
 fi
 # Удаляем ТОЛЬКО zapret2-native ($ZAPRET2_ROOT). zator-контент ($ZATOR_ROOT)
 # НЕ трогается — он переживает обновление/переустановку zapret2.
 if [ -d "$ZAPRET2_ROOT" ]; then
     echo "Удаляем папку zapret2"
     webui_stop_service >/dev/null 2>&1 || true
     strategy_validator_remove_service
     rm -rf "$ZAPRET2_ROOT"
 else
     echo "Папка zapret2 не существует."
 fi
 if [[ "$OSystem" == "entware" ]]; then
 	if [ -f /opt/etc/ndm/netfilter.d/000-zapret.sh ] \
 	   && grep -q 'zapret2' /opt/etc/ndm/netfilter.d/000-zapret.sh 2>/dev/null; then
 		rm -fv /opt/etc/ndm/netfilter.d/000-zapret.sh
 	fi
 	rm -fv /opt/etc/init.d/S90-zapret /opt/etc/init.d/S90-zapret2 /opt/etc/ndm/netfilter.d/000-zapret2.sh /opt/etc/init.d/S00fix
 fi
}

# Полное удаление zator-контента ($ZATOR_ROOT): Web-панель, lua, листы,
# фиксы стратегий, кэш оркестра. Бэкапы НЕ трогаем — они в /opt/zator_backup.
# Точки отказа обработаны: функция не роняет вызывающий код под set -e.
zator_remove() {
  if [ ! -d "$ZATOR_ROOT" ]; then
    echo -e "${yellow}Каталог zator не существует: $ZATOR_ROOT${plain}"
    return 0
  fi
  strategy_validator_remove_service || true
  webui_remove || true
  # До эпохи единого locked.tsv состояние профилей жило в /opt/etc/z2r —
  # убираем, чтобы после полного удаления не оставалось «призраков».
  rm -rf /opt/etc/z2r 2>/dev/null || true
  if ! rm -rf "$ZATOR_ROOT" 2>/dev/null; then
    echo -e "${red}Не удалось полностью удалить $ZATOR_ROOT${plain}"
    return 1
  fi
  echo -e "${green}Каталог zator удалён: $ZATOR_ROOT${plain}"
}

# ---------------------------------------------------------- выбор сборки zapret2
# official: релизы bol-van (GitHub + зеркала + Яндекс.Диск).
# fork: релизы форка MarkinAlexander/zapret2 — официальный код плюс патч
# десинка TLS reasm для платформ с аппаратным fastpath (MT7621/FASTNAT,
# KN-1011) с автодетектом; живут только на GitHub форка.
zapret2_flavor_file() {
  printf '%s/extra_strats/cache/zapret2_flavor' "${ZATOR_ROOT:-/opt/zator}"
}

zapret2_flavor_load() {
  local v
  v="$(head -n1 "$(zapret2_flavor_file)" 2>/dev/null | tr -d ' \r\n')"
  case "$v" in
    fork) echo fork ;;
    *)    echo official ;;
  esac
}

zapret2_flavor_save() { # zapret2_flavor_save fork|official
  [ "$1" = fork ] || [ "$1" = official ] || return 1
  local file
  file="$(zapret2_flavor_file)"
  mkdir -p "$(dirname "$file")" 2>/dev/null || true
  printf '%s\n' "$1" > "$file" 2>/dev/null || true
}

# Валидация версии zapret2 для текущего flavor: официальный формат
# 1.0.5.1, у форка допустим суффикс сборки (1.0.5.1-reasm-fix).
z2r_version_valid() {
  local v="$1"
  [ ${#v} -le 40 ] || return 1
  if [ "$(zapret2_flavor_load)" = fork ]; then
    printf '%s' "$v" | grep -Eq '^[0-9]+(\.[0-9]+)*(-[A-Za-z0-9._-]+)?$'
    return $?
  fi
  printf '%s' "$v" | grep -Eq '^[0-9]+(\.[0-9]+)*$'
}

zapret2_flavor_prompt() {
  local cur def num file
  [ "${Z2R_OFFLINE:-0}" = "1" ] && return 0
  file="$(zapret2_flavor_file)"
  # форк по умолчанию на всех платформах (официальный код + патч reasm,
  # больше тестеров); явный сохранённый выбор official уважается.
  # Важно: пустой преф load возвращает как official, поэтому наличие
  # файла выбора проверяем отдельно.
  def=2
  if [ -s "$file" ] && [ "$(zapret2_flavor_load)" = official ]; then
    def=1
  fi
  echo -e "${cyan}Сборка zapret2:${plain}"
  echo -e "  1) официальная bol-van"
  echo -e "  2) форк: официальный код + патч TLS reasm для hardware fastpath"
  if [ "${hardware:-}" = "keenetic" ]; then
    echo -e "${green}На Keenetic рекомендуется вариант 2: патч чинит десинк TLS reasm${plain}"
    echo -e "${green}на платформах с аппаратным fastpath (MT7621/FASTNAT, KN-1011).${plain}"
  fi
  while true; do
    read -re -p "Выбор сборки [${def}]: " num || num=""
    [ -z "$num" ] && num="$def"
    case "$num" in
      1) zapret2_flavor_save official
         echo -e "${green}Выбрано: официальная сборка bol-van${plain}"
         return 0 ;;
      2) zapret2_flavor_save fork
         echo -e "${green}Выбрано: форк с патчем TLS reasm${plain}"
         return 0 ;;
      *) echo "Введите 1 или 2 (Enter = ${def})." ;;
    esac
  done
}

#Запрос желаемой версии zapret2
version_select() {
   if [ -n "${ZAPRET2_VERSION:-}" ]; then
    if ! z2r_version_valid "$ZAPRET2_VERSION"; then
      echo -e "${red}Некорректная версия zapret2 из архива: $ZAPRET2_VERSION${plain}"
      return 1
    fi
    VER="$ZAPRET2_VERSION"
    echo -e "${green}Из архива выбрана версия zapret2: $VER${plain}"
    return 0
   fi
   while true; do
	read -re -p $'\033[0;32mВведите желаемую версию zapret2 (Enter для новейшей версии): \033[0m' VER || VER=""
    # Если пустой ввод — берем значение по умолчанию
	if [ -z "$VER" ]; then
		if [ "$(zapret2_flavor_load)" = fork ]; then
			lastest_release="https://api.github.com/repos/MarkinAlexander/zapret2/releases/latest"
		else
			lastest_release="https://api.github.com/repos/bol-van/zapret2/releases/latest"
		fi
	    # проверяем результаты по порядку
		echo -e "${yellow}Поиск последней версии...${plain}"
    	VER1=$(curl -sL $lastest_release | grep '"tag_name":' | sed -E 's/.*"v([^"]+)".*/\1/')
		if [ ${#VER1} -ge 2 ]; then
			VER="$VER1"
			echo -e "${green}Выбрано: $VER (метод: sed -E)${plain}"
		else
			VER2=$(curl -sL $lastest_release | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4 | sed 's/^v//')
			if [ ${#VER2} -ge 2 ]; then
				VER="$VER2"
				echo -e "${green}Выбрано: $VER (метод: grep+cut)${plain}"
			else
				VER3=$(curl -sL $lastest_release | grep '"tag_name":' | sed -r 's/.*"v([^"]+)".*/\1/')
				if [ ${#VER3} -ge 2 ]; then
					VER="$VER3"
					echo -e "${green}Выбрано: $VER (метод: sed -r)${plain}"
				else
					VER4=$(curl -sL $lastest_release | grep '"tag_name":' | awk -F'"' '{print $4}' | sed 's/^v//')
					if [ ${#VER4} -ge 2 ]; then
						VER="$VER4"
						echo -e "${green}Выбрано: $VER (метод: awk)${plain}"
					else
						echo -e "${yellow}Не удалось получить информацию о последней версии с GitHub. Будет использоваться версия $DEFAULT_VER.${plain}"
						VER="$DEFAULT_VER"
					fi
				fi
			fi
    	fi
    	break
	fi
    #Валидация формата (для форка допустим суффикс сборки)
    if ! z2r_version_valid "$VER"; then
      if [ "$(zapret2_flavor_load)" = fork ]; then
        echo "Некорректный формат версии. Пример: 1.0.5.1 или 1.0.5.1-reasm-fix"
      else
        echo "Некорректный формат версии. Пример: 0.8.2"
      fi
      continue
    fi
    echo "Будет использоваться версия: $VER"
    break
done
}

z2r_validate_tar_archive() {
 local archive="$1"
 local entry tar

 tar="$(z2r_pick_tar)"
 if ! "$tar" -tzf "$archive" >/dev/null 2>&1; then
  return 1
 fi
 while IFS= read -r entry; do
  case "$entry" in
   /*|../*|*/../*|*/..) return 1 ;;
  esac
 done < <("$tar" -tzf "$archive")
 return 0
}

z2r_ensure_gnu_tar() {
 local t
 t="$(z2r_pick_tar)"
 [ "$t" != "tar" ] && return 0
 if command -v opkg >/dev/null 2>&1; then
  echo -e "${yellow}tar системы не читает длинные имена архива — ставлю GNU tar через opkg...${plain}"
  opkg install tar >/dev/null 2>&1 || {
   opkg update >/dev/null 2>&1
   opkg install tar >/dev/null 2>&1
  }
 elif command -v apk >/dev/null 2>&1; then
  echo -e "${yellow}tar системы не читает длинные имена архива — ставлю GNU tar через apk...${plain}"
  apk update >/dev/null 2>&1 || true
  apk add tar >/dev/null 2>&1 || true
 else
  return 1
 fi
 t="$(z2r_pick_tar)"
 [ "$t" != "tar" ] && return 0
 echo -e "${yellow}GNU tar поставить не удалось.${plain}"
 return 1
}

z2r_archive_download_diagnose() {
 local archive="$1"
 local size tar_err tmp_hdr free_kb bad_entry

 if [ ! -s "$archive" ]; then
  echo -e "${yellow}Файл пустой или отсутствует: скачать не удалось, хотя инструмент ошибки не вернул.${plain}"
  return 0
 fi
 size="$(wc -c < "$archive" 2>/dev/null | tr -d ' ' || true)"
 echo -e "${yellow}Размер скачанного файла: ${size:-?} байт.${plain}"

 tmp_hdr="/tmp/z2r_magic_$$"
 printf '\037\213' > "$tmp_hdr" 2>/dev/null
 if head -c 2 "$archive" 2>/dev/null | cmp -s - "$tmp_hdr"; then
  echo -e "${yellow}gzip-сигнатура в начале есть: файл обрезан или побит в середине передачи.${plain}"
 else
  echo -e "${yellow}Это НЕ gzip: вместо архива по каналу пришёл другой ответ (перехват/портал/прокси).${plain}"
 fi
 rm -f "$tmp_hdr"

 if "$(z2r_pick_tar)" -tzf "$archive" >/dev/null 2>&1; then
  bad_entry="$("$(z2r_pick_tar)" -tzf "$archive" 2>/dev/null | grep -m 3 -E '^/|(^|/)\.\.(/|$)' || true)"
  [ -n "$bad_entry" ] && echo -e "${yellow}Небезопасные пути внутри архива: ${bad_entry}${plain}"
 else
  tar_err="$("$(z2r_pick_tar)" -tzf "$archive" 2>&1 >/dev/null | head -n 3 || true)"
  [ -n "$tar_err" ] && echo -e "${yellow}Ошибка tar: ${tar_err}${plain}"
 fi

 free_kb="$(df -k /tmp 2>/dev/null | awk 'NR==2 {print $4}' || true)"
 [ -n "$free_kb" ] && echo -e "${yellow}Свободно в /tmp: ${free_kb} КБ.${plain}"
 return 0
}

#Скачивание, распаковка архива zapret2, очистка от ненуных бинарей
zapret_get() {
 local archive
 local extract_dir
 local workdir
 local zipmode=0
 if [[ "$OSystem" == "WRT" ]]; then
     tarfile="zapret2-v$VER-openwrt-embedded.tar.gz"
 else
     tarfile="zapret2-v$VER.tar.gz"
 fi

 archive="/tmp/z2r_${tarfile}_$$"
 if [ -n "${ZAPRET2_ARCHIVE_DIR:-}" ]; then
     local bundled_archive="$ZAPRET2_ARCHIVE_DIR/$tarfile"
     if [ ! -f "$bundled_archive" ]; then
         echo -e "${red}В установочном архиве нет подходящей зависимости: $tarfile.${plain}"
         echo -e "${yellow}Для этой платформы требуется файл $bundled_archive${plain}"
         return 1
     fi
     cp -f "$bundled_archive" "$archive" || return 1
 elif ! z2r_download_zapret2_release "$archive" "$VER" "$tarfile"; then
     echo -e "${red}Не удалось скачать архив zapret2 $tarfile.${plain}"
     echo -e "${yellow}Если есть зеркало release-архивов, задайте ZAPRET2_RELEASE_MIRROR_BASE с базовым URL вида https://mirror/path.${plain}"
     rm -f "$archive"
     return 1
 fi
 if ! z2r_validate_tar_archive "$archive"; then
     echo -e "${red}Архив zapret2 повреждён или содержит небезопасные пути: $tarfile.${plain}"
     z2r_archive_download_diagnose "$archive"
     rm -f "$archive"
     z2r_ensure_gnu_tar || true
     if [ -n "${ZAPRET2_ARCHIVE_DIR:-}" ]; then
         if cp -f "$bundled_archive" "$archive" 2>/dev/null \
            && z2r_validate_tar_archive "$archive"; then
             echo -e "${green}После установки GNU tar архив прошёл проверку — продолжаю.${plain}"
         else
             rm -f "$archive"
             echo -e "${yellow}Локальный архив не читается: opkg update && opkg install tar — и повторите установку.${plain}"
             return 1
         fi
     elif z2r_download_zapret2_release "$archive" "$VER" "$tarfile" \
        && z2r_validate_tar_archive "$archive"; then
         echo -e "${green}Повторная загрузка прошла проверку — продолжаю.${plain}"
     elif command -v unzip >/dev/null 2>&1 \
        && z2r_download_zapret2_release "$archive" "$VER" "${tarfile%.tar.gz}.zip" \
        && unzip -t "$archive" >/dev/null 2>&1; then
         zipmode=1
         echo -e "${green}Взял zip-версию релиза: tar этого роутера не читает длинные имена GNU-архива.${plain}"
     else
         rm -f "$archive"
         echo -e "${yellow}Чаще всего это битая доставка с github.com (канал/перехват): повторите позже или скачайте через VPN.${plain}"
         echo -e "${yellow}Если не поможет: opkg update && opkg install tar — и повторите установку.${plain}"
         return 1
     fi
 fi
 workdir="/tmp/z2r_zapret2_$$"
 rm -rf "$workdir"
 mkdir -p "$workdir"
 if [ "$zipmode" = 1 ]; then
     if ! unzip -q "$archive" -d "$workdir"; then
         echo -e "${red}Архив zapret2 не распаковывается: ${tarfile%.tar.gz}.zip.${plain}"
         rm -f "$archive"
         rm -rf "$workdir"
         return 1
     fi
 elif ! "$(z2r_pick_tar)" -xzf "$archive" -C "$workdir"; then
     echo -e "${red}Архив zapret2 повреждён или не является tar.gz: $tarfile.${plain}"
     rm -f "$archive"
     rm -rf "$workdir"
     return 1
 fi
 rm -f "$archive"

 if [ -d "$workdir/zapret2-v$VER" ]; then
     extract_dir="$workdir/zapret2-v$VER"
 else
     extract_dir="$(find "$workdir" -maxdepth 1 -type d -name 'zapret2-v*' | head -n1)"
 fi
 if [ -z "$extract_dir" ] || [ ! -d "$extract_dir" ]; then
     echo -e "${red}После распаковки не найден каталог zapret2-v*.${plain}"
     rm -rf "$workdir"
     return 1
 fi
 if [ "$(basename "$extract_dir")" != "zapret2-v$VER" ]; then
     echo -e "${yellow}Используется архив zapret2 из Яндекс.Диска: $(basename "$extract_dir") вместо выбранной версии $VER.${plain}"
 fi
 mv "$extract_dir" "$workdir/zapret2"
 if [ ! -f "$workdir/zapret2/install_bin.sh" ] || [ ! -f "$workdir/zapret2/install_easy.sh" ]; then
     echo -e "${red}Архив zapret2 распакован некорректно: нет install_bin.sh или install_easy.sh.${plain}"
     rm -rf "$workdir"
     return 1
 fi
 sh "$workdir/zapret2/install_bin.sh"
 if [ -d "$workdir/zapret2/binaries" ] && [ -e "$workdir/zapret2/nfq2/nfqws2" ]; then
   find "$workdir/zapret2/binaries"/* -maxdepth 0 -type d ! -name "$(basename "$(dirname "$(readlink "$workdir/zapret2/nfq2/nfqws2")")")" -exec rm -rf {} + || true
 fi
 z2r_prune_staged_binaries "$workdir/zapret2"
 z2r_prune_staged_sources "$workdir/zapret2"
 rm -rf "$workdir/zapret2/docs"
 rm -f "$workdir/zapret2/files/fake"/*
 # Заменяем только zapret2-native; zator-контент в $ZATOR_ROOT не затрагивается.
 rm -rf "$ZAPRET2_ROOT"
 mv "$workdir/zapret2" "$ZAPRET2_ROOT"
 rm -rf "$workdir"
 if [ ! -f "$ZAPRET2_ROOT/install_easy.sh" ]; then
     echo -e "${red}zapret2 установлен некорректно: нет $ZAPRET2_ROOT/install_easy.sh.${plain}"
     return 1
 fi
 set_zapret2_init
}

z2r_prune_staged_binaries() {
 local base="$1"
 local link target src keep_file
 local keep_list=""
 local arch_dir=""
 local file

 for link in "$base/nfq2/nfqws2" "$base/ip2net/ip2net" "$base/mdig/mdig"; do
  [ -L "$link" ] || continue
  target="$(readlink "$link")" || continue
  case "$target" in
   /*) src="$target" ;;
   *) src="$(dirname "$link")/$target" ;;
  esac
  [ -f "$src" ] || continue
  arch_dir="$(dirname "$src")"
  keep_file="$(basename "$src")"
  case " $keep_list " in
   *" $keep_file "*) ;;
   *) keep_list="$keep_list $keep_file" ;;
  esac
 done

 [ -n "$arch_dir" ] || return 0
 [ -d "$arch_dir" ] || return 0

 for file in "$arch_dir"/*; do
  [ -f "$file" ] || continue
  case " $keep_list " in
   *" $(basename "$file") "*) ;;
   *) rm -f "$file" ;;
  esac
 done

 echo -e "${green}В $ZAPRET2_ROOT/binaries будет оставлен только выбранный набор:$(printf '%s' "$keep_list").${plain}"
}

z2r_prune_staged_sources() {
 local base="$1"

 find "$base/nfq2" -mindepth 1 ! -name nfqws2 -exec rm -rf {} + 2>/dev/null || true
 find "$base/ip2net" -mindepth 1 ! -name ip2net -exec rm -rf {} + 2>/dev/null || true
 find "$base/mdig" -mindepth 1 ! -name mdig -exec rm -rf {} + 2>/dev/null || true
 rm -f "$base/Makefile"
}

#skip патчи вопросов и валидации конфига
patch_installer_zapret() {
	echo "Патчим installer_easy.sh для skip вопросов и валидации конфига. И installer.sh для пропуска press enter"
	sed -i -E '/^[[:space:]]*(select_fwtype|select_ipv6|ask_config|ask_config_tmpdir|ask_config_offload)[[:space:]]*$/ s/^([[:space:]]*)/\1# /' "$ZAPRET2_ROOT/install_easy.sh"
	sed -i -E '/^[[:space:]]*exitp[[:space:]]+30[[:space:]]*$/ s/^([[:space:]]*)/\1# /' "$ZAPRET2_ROOT/common/installer.sh"
	echo "Пропатчено"
}

unpatch_installer_zapret() {
	echo "Всё хорошо. Откатываем патч installer_easy.sh и installer.sh"
	sed -i -E 's/^([[:space:]]*)#[[:space:]]*(select_fwtype|select_ipv6|ask_config|ask_config_tmpdir|ask_config_offload)[[:space:]]*$/\1\2/' "$ZAPRET2_ROOT/install_easy.sh"
	sed -i -E 's/^([[:space:]]*)#[[:space:]]*exitp[[:space:]]+30[[:space:]]*$/\1exitp 30/' "$ZAPRET2_ROOT/common/installer.sh"
	echo "Откат патча выполнен"
}

#Запуск установочных скриптов и перезагрузка
install_zapret_reboot() {
 sh -i "$ZAPRET2_ROOT/install_easy.sh" || echo -e "${red}install_easy.sh завершился с ошибкой (rc=$?). Продолжаю.${plain}"
 cleanup_zapret2_init_dirs
 # install_easy may refresh platform init files; restore the Googlevideo
 # listener assets after that step so the service restart below sees them.
 if googlevideo_local_collection_supported "$OSystem"; then
  z2r_install_googlevideo_sniffer || echo -e "${yellow}Не удалось обновить Googlevideo sniffer; listener останется недоступен до следующей попытки.${plain}" >&2
  googlevideo_listener_hook_install || echo -e "${yellow}Не удалось восстановить hook запуска Googlevideo listener.${plain}" >&2
 fi
 client_scope_firewall_apply_active_config
 z2r_service_action restart || echo -e "${yellow}Рестарт zapret2 не удался — запустите вручную (п.2).${plain}"
 if pidof nfqws2 >/dev/null; then
  check_access_list
  echo -e "${green}zapret2 перезапущен и полностью установлен\n${yellow}Открываю меню управления. Если меню закрылось или что-то пошло не так — просто напишите 'z2r' в терминале. Саппорт: tg: zee4r${plain}"
 else
  echo -e "${yellow}zapret2 полностью установлен, но не обнаружен после запуска в исполняемых задачах через pidof\nСаппорт: tg: zee4r${plain}"
 fi
 # После переустановки предлагаем восстановление из бэкапа, созданного
 # перед операцией (как в п.5 обновления): конфиг только что развёрнут
 # заново, умный перенос/списки возвращают пользовательские настройки.
 # В ветке неудачи это ещё и путь отката.
 if type backup_update_offer_restore >/dev/null 2>&1; then
   backup_update_offer_restore || true
 fi
 if ! pidof nfqws2 >/dev/null; then
  pause_enter
 fi
}

#Для Entware Keenetic + merlin
entware_fixes() {
 if [ "$hardware" = "keenetic" ]; then
  # Нативный init форка с меткой Z2R_INIT_API самодостаточен для zator
  # (bind-fix, модули ядра, start-fw4/6) — оверлей не ставим, иначе копия
  # устаревает с каждым релизом форка. Official и старый форк метки не несут.
  if type config_keenetic_init_native_ok >/dev/null 2>&1 && config_keenetic_init_native_ok "$ZAPRET2_ROOT/init.d/sysv/zapret2"; then
    echo -e "${green}init Keenetic самодостаточен (Z2R_INIT_API), оверлей не требуется.${plain}"
  else
    z2r_download_project_file "$ZAPRET2_ROOT/init.d/sysv/zapret2" "Entware/zapret" || return 1
    chmod +x "$ZAPRET2_ROOT/init.d/sysv/zapret2"
    echo "Права выданы $ZAPRET2_ROOT/init.d/sysv/zapret2"
  fi
  if [ -f /opt/etc/ndm/netfilter.d/000-zapret.sh ] \
     && grep -q 'zapret2' /opt/etc/ndm/netfilter.d/000-zapret.sh 2>/dev/null; then
    rm -fv /opt/etc/ndm/netfilter.d/000-zapret.sh
  fi
  z2r_download_project_file /opt/etc/ndm/netfilter.d/000-zapret2.sh "Entware/000-zapret2.sh" || return 1
  chmod +x /opt/etc/ndm/netfilter.d/000-zapret2.sh
  echo "Права выданы /opt/etc/ndm/netfilter.d/000-zapret2.sh"
  z2r_download_project_file /opt/etc/init.d/S00fix "Entware/S00fix" || return 1
  chmod +x /opt/etc/init.d/S00fix
  echo "Права выданы /opt/etc/init.d/S00fix"
  if [ -f "$ZAPRET2_ROOT/init.d/custom.d.examples.linux/10-keenetic-udp-fix" ]; then
    cp -a "$ZAPRET2_ROOT/init.d/custom.d.examples.linux/10-keenetic-udp-fix" "$ZAPRET2_ROOT/init.d/sysv/custom.d/10-keenetic-udp-fix"
  else
    z2r_download_upstream_file "$ZAPRET2_ROOT/init.d/sysv/custom.d/10-keenetic-udp-fix" "init.d/custom.d.examples.linux/10-keenetic-udp-fix" || return 1
  fi
  echo "10-keenetic-udp-fix скопирован"
 elif [ "$hardware" = "merlin" ]; then
  if sed -n '167p' "$ZAPRET2_ROOT/install_easy.sh" | grep -q '^nfqws_opt_validat'; then
	sed -i '172s/return 1/return 0/' "$ZAPRET2_ROOT/install_easy.sh"
  fi
	grep -qxF "$ZAPRET2_INIT restart-fw" /jffs/scripts/firewall-start || echo "$ZAPRET2_INIT restart-fw" >> /jffs/scripts/firewall-start
	chmod +x /jffs/scripts/firewall-start
 fi

 sh "$ZAPRET2_ROOT/install_bin.sh"

 # #Раскомменчивание юзера под keenetic или merlin
 change_user
 #Патчинг на некоторых merlin $ZAPRET2_ROOT/common/linux_fw.sh
 if command -v sysctl >/dev/null 2>&1; then
  echo "sysctl доступен. Патч linux_fw.sh не требуется"
 else
  echo "sysctl отсутствует. MerlinWRT? Патчим $ZAPRET2_ROOT/common/linux_fw.sh"
  sed -i 's|sysctl -w net.netfilter.nf_conntrack_tcp_be_liberal=\$1|echo \$1 > /proc/sys/net/netfilter/nf_conntrack_tcp_be_liberal|' "$ZAPRET2_ROOT/common/linux_fw.sh"
  sed -i 's|sysctl -q -w net.ipv4.conf.\$1.route_localnet="\$enable"|echo "\$enable" > /proc/sys/net/ipv4/conf/\$1/route_localnet|' "$ZAPRET2_ROOT/common/linux_iphelper.sh"
 fi
 #sed для пропуска запроса на прочтение readme, т.к. система entware. Дабы скрипт отрабатывал далее на Enter
 sed -i 's/if \[ -n "\$1" \] || ask_yes_no N "do you want to continue";/if true;/' "$ZAPRET2_ROOT/common/installer.sh"
 ln -fs "$ZAPRET2_INIT" /opt/etc/init.d/S90-zapret2
 echo "Добавлено в автозагрузку: /opt/etc/init.d/S90-zapret2 > $ZAPRET2_INIT"
}

#Патчи апстримного procd-инициализатора под OpenWRT (см. AGENTS.md, High-Risk Areas)
wrt_fixes() {
 local f="$ZAPRET2_ROOT/init.d/openwrt/zapret2"
 [ -f "$f" ] || { echo -e "${yellow}init.d/openwrt/zapret2 не найден — патчи OpenWRT пропущены.${plain}"; return 0; }
 cp -a "$f" "$f.z2r_bak" || return 1
 if ! grep -q 'procd_set_param stderr 1' "$f"; then
  sed -i '/procd_set_param pidfile/a\	procd_set_param stderr 1' "$f" || true
 fi
 if ! grep -q '^contains()' "$f"; then
  sed -i '/^\. "\$ZAPRET_BASE\/init\.d\/openwrt\/functions"/a\contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }' "$f" || true
 fi
 if ! sh -n "$f"; then
  echo -e "${red}Патч OpenWRT сломал синтаксис init-скрипта — откат.${plain}"
  mv -f "$f.z2r_bak" "$f"
  return 1
 fi
 rm -f "$f.z2r_bak"
 echo "Патчи OpenWRT применены (stderr->syslog, линейный contains)."
}

#Запрос на установку 3x-ui или аналогов
get_panel() {
 local answer_panel clean_answer
 local skip_file="$ZATOR_ROOT/.skip-tunnel-install-prompt"
 [ ! -f "$skip_file" ] || return 0

 read -re -p $'\033[33mУстановить ПО для туннелирования?\033[0m \033[32m(3xui, marzban, wg, 3proxy; Enter — пропустить, 9 — нет и больше не спрашивать): \033[0m' answer_panel || answer_panel=""
 # Удаляем лишние символы и пробелы, приводим к верхнему регистру
 clean_answer=$(echo "$answer_panel" | tr '[:lower:]' '[:upper:]')
 if [[ -z "$clean_answer" ]]; then
     echo "Пропуск установки ПО туннелирования."
 elif [[ "$clean_answer" == "9" ]]; then
     if mkdir -p "$ZATOR_ROOT" && touch "$skip_file"; then
         echo "Предложение установить ПО для туннелирования отключено."
     else
         echo -e "${yellow}Не удалось сохранить отказ от установки ПО для туннелирования.${plain}" >&2
     fi
 elif [[ "$clean_answer" == "3XUI" ]]; then
     echo "Установка 3x-ui панели."
     bash <(curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh)
 elif [[ "$clean_answer" == "WG" ]]; then
     echo "Установка WG (by angristan)"
     bash <(curl -Ls https://raw.githubusercontent.com/angristan/wireguard-install/refs/heads/master/wireguard-install.sh)
 elif [[ "$clean_answer" == "3PROXY" ]]; then
     echo "Установка 3proxy (by SnoyIatk). Доустановка с apt build-essential для сборки (debian/ubuntu)"
	 apt update && apt install build-essential || echo "apt недоступен — продолжаю без build-essential"
     bash <(curl -Ls https://raw.githubusercontent.com/SnoyIatk/3proxy/master/3proxyinstall.sh)
     z2r_download_project_file /etc/3proxy/.proxyauth "del.proxyauth" || true
     z2r_download_project_file /etc/3proxy/3proxy.cfg "3proxy.cfg" || true
 elif [[ "$clean_answer" == "MARZBAN" ]]; then
     echo "Установка Marzban"
     bash -c "$(curl -sL https://github.com/Gozargah/Marzban-scripts/raw/master/marzban.sh)" @ install
 else
     echo "Пропуск установки ПО туннелирования."
 fi
}

#Меню, проверка состояний и вывод с чтением ответа
WEBUI_PORT="17682"
WEBUI_ROOT="$ZATOR_ROOT/webui"
WEBUI_WWW="$WEBUI_ROOT/www"
WEBUI_CGI="$WEBUI_ROOT/cgi-bin"
WEBUI_RUNNER="$WEBUI_ROOT/run-webui.sh"
WEBUI_STATUS_CACHE="$ZATOR_ROOT/extra_strats/cache/webui"
WEBUI_PATH="/opt/bin:/opt/sbin:/usr/sbin:/usr/bin:/sbin:/bin"

webui_repo_fetch() {
  local rel="$1"
  local dest="$2"
  local local_src="$SCRIPT_DIR/webui/$rel"

  mkdir -p "$(dirname "$dest")"
  if [ -f "$local_src" ]; then
    cp -f "$local_src" "$dest"
    return 0
  fi
  z2r_download_project_file "$dest" "webui/$rel" && return 0
  echo -e "${red}Нет curl или wget для загрузки web UI.${plain}"
  return 1
}

webui_has_busybox_httpd() {
  PATH="$WEBUI_PATH" command -v busybox >/dev/null 2>&1 || return 1
  if ! PATH="$WEBUI_PATH" busybox --list 2>/dev/null | grep -qx 'httpd'; then
    return 1
  fi
}

webui_server_type() {
  # На Keenetic при наличии обоих серверов предпочтителен родной uhttpd_kn
  # (Entware-uhttpd рядом с компонентами прошивки конфликтует — кейс из
  # телеграма: панель ломилась в uhttpd, лечилось только выносом DDNS).
  if PATH="$WEBUI_PATH" command -v uhttpd_kn >/dev/null 2>&1 || [ -x /opt/sbin/uhttpd_kn ]; then
    echo "uhttpd_kn"
    return
  fi
  if PATH="$WEBUI_PATH" command -v uhttpd >/dev/null 2>&1; then
    echo "uhttpd"
    return
  fi
  if PATH="$WEBUI_PATH" command -v httpd >/dev/null 2>&1; then
    echo "httpd"
    return
  fi
  if webui_has_busybox_httpd; then
    echo "busybox"
    return
  fi
  echo "none"
}

webui_heal_hint() {
  if command -v apk >/dev/null 2>&1; then
    echo "apk update && apk add uhttpd coreutils-nohup"
  elif command -v opkg >/dev/null 2>&1; then
    if [ "$OSystem" = "entware" ]; then
      echo "opkg update && opkg install uhttpd_kn coreutils-nohup"
    else
      echo "opkg update && opkg install uhttpd coreutils-nohup"
    fi
  elif command -v apt-get >/dev/null 2>&1; then
    echo "apt update && apt install -y busybox"
  else
    echo "установите uhttpd (или busybox httpd) и nohup пакетным менеджером системы"
  fi
}

webui_ensure_server_binary() {
  if [ "$(webui_server_type)" != "none" ]; then
    return 0
  fi

  if command -v apk >/dev/null 2>&1; then
    apk update 2>/dev/null || true
    apk add uhttpd busybox 2>/dev/null || apk add busybox 2>/dev/null || true
  elif command -v opkg >/dev/null 2>&1; then
    PATH="$WEBUI_PATH" opkg install uhttpd 2>/dev/null || true
    [ "$(webui_server_type)" != "none" ] || PATH="$WEBUI_PATH" opkg install uhttpd_kn 2>/dev/null || true
    [ "$(webui_server_type)" != "none" ] || PATH="$WEBUI_PATH" opkg install uhttpd-kn 2>/dev/null || true
    [ "$(webui_server_type)" != "none" ] || PATH="$WEBUI_PATH" opkg install busybox-httpd 2>/dev/null || true
    [ "$(webui_server_type)" != "none" ] || PATH="$WEBUI_PATH" opkg install busybox 2>/dev/null || true
  elif command -v apt-get >/dev/null 2>&1; then
    apt-get update 2>/dev/null || true
    apt-get install -y busybox-static 2>/dev/null || apt-get install -y busybox 2>/dev/null || true
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm busybox 2>/dev/null || true
  fi

  if [ "$(webui_server_type)" = "none" ]; then
    echo -e "${red}Не удалось найти или установить uhttpd/busybox httpd для web UI.${plain}"
    return 1
  fi
  return 0
}

webui_ensure_runtime_deps() {
  if PATH="$WEBUI_PATH" command -v nohup >/dev/null 2>&1; then
    return 0
  fi
  if PATH="$WEBUI_PATH" command -v busybox >/dev/null 2>&1 && PATH="$WEBUI_PATH" busybox --list 2>/dev/null | grep -qx 'nohup'; then
    return 0
  fi

  if command -v apk >/dev/null 2>&1; then
    apk update 2>/dev/null || true
    apk add coreutils-nohup 2>/dev/null || apk add coreutils 2>/dev/null || true
  elif command -v opkg >/dev/null 2>&1; then
    PATH="$WEBUI_PATH" opkg update 2>/dev/null || true
    PATH="$WEBUI_PATH" opkg install coreutils-nohup 2>/dev/null || true
  elif command -v apt-get >/dev/null 2>&1; then
    apt-get update 2>/dev/null || true
    apt-get install -y coreutils 2>/dev/null || true
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm coreutils 2>/dev/null || true
  fi

  if ! PATH="$WEBUI_PATH" command -v nohup >/dev/null 2>&1; then
    if PATH="$WEBUI_PATH" command -v busybox >/dev/null 2>&1 && PATH="$WEBUI_PATH" busybox --list 2>/dev/null | grep -qx 'nohup'; then
      return 0
    fi
    # nohup недоступен и не установился (например, фиды opkg легли) — это
    # НЕ приговор: run-webui.sh умеет стартовать без nohup (setsid или
    # trap-игнор + фоновый запуск с редиректом). Предупреждаем и продолжаем.
    echo -e "${yellow}nohup не найден и не установился (пакетные фиды недоступны?).${plain}"
    echo -e "${yellow}Панель запустится без него (setsid/фон с редиректом) — на работу не влияет.${plain}"
  fi

  return 0
}

webui_install_files() {
  mkdir -p "$WEBUI_ROOT" "$WEBUI_WWW" "$WEBUI_CGI" "$WEBUI_STATUS_CACHE"

  webui_repo_fetch "index.html" "$WEBUI_WWW/index.html" || return 1
  webui_repo_fetch "styles.css" "$WEBUI_WWW/styles.css" || return 1
  webui_repo_fetch "app.js" "$WEBUI_WWW/app.js" || return 1
  webui_repo_fetch "favicon.svg" "$WEBUI_WWW/favicon.svg" || return 1
  webui_repo_fetch "run-webui.sh" "$WEBUI_RUNNER" || return 1
  webui_repo_fetch "cgi-bin/_lib.sh" "$WEBUI_CGI/_lib.sh" || return 1
  webui_repo_fetch "cgi-bin/status.cgi" "$WEBUI_CGI/status.cgi" || return 1
  webui_repo_fetch "cgi-bin/state.cgi" "$WEBUI_CGI/state.cgi" || return 1
  webui_repo_fetch "cgi-bin/set-lock.cgi" "$WEBUI_CGI/set-lock.cgi" || return 1
  webui_repo_fetch "cgi-bin/clear-lock.cgi" "$WEBUI_CGI/clear-lock.cgi" || return 1
  webui_repo_fetch "cgi-bin/service.cgi" "$WEBUI_CGI/service.cgi" || return 1
  webui_repo_fetch "cgi-bin/check.cgi" "$WEBUI_CGI/check.cgi" || return 1
  webui_repo_fetch "cgi-bin/scopes.cgi" "$WEBUI_CGI/scopes.cgi" || return 1
  webui_repo_fetch "cgi-bin/domains.cgi" "$WEBUI_CGI/domains.cgi" || return 1
  webui_repo_fetch "cgi-bin/settings.cgi" "$WEBUI_CGI/settings.cgi" || return 1
  webui_repo_fetch "cgi-bin/backups.cgi" "$WEBUI_CGI/backups.cgi" || return 1
  webui_repo_fetch "cgi-bin/custom.cgi" "$WEBUI_CGI/custom.cgi" || return 1
  webui_repo_fetch "cgi-bin/blobs.cgi" "$WEBUI_CGI/blobs.cgi" || return 1

  chmod +x "$WEBUI_RUNNER" "$WEBUI_CGI"/*.sh "$WEBUI_CGI"/*.cgi
  webui_fix_interpreters
  ln -sfn ../cgi-bin "$WEBUI_WWW/cgi-bin"
}

webui_fix_interpreters() {
  local bash_bin="" f

  [ -x /opt/bin/bash ] && bash_bin="/opt/bin/bash"
  [ -n "$bash_bin" ] || return 0

  for f in "$WEBUI_RUNNER" "$WEBUI_CGI"/*.sh "$WEBUI_CGI"/*.cgi; do
    [ -f "$f" ] || continue
    sed -i "1s|^#!.*bash$|#!$bash_bin|" "$f" 2>/dev/null || true
    chmod +x "$f" 2>/dev/null || true
  done
}

webui_install_service() {
  mkdir -p "$WEBUI_STATUS_CACHE"

  case "$OSystem" in
    "WRT")
      cat > /etc/init.d/z2r-webui <<'EOF'
#!/bin/sh /etc/rc.common
START=95
STOP=10
USE_PROCD=1
PATH=/opt/bin:/opt/sbin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

start_service() {
  procd_open_instance
  procd_set_param command bash @ZATOR_ROOT@/webui/run-webui.sh run
  procd_set_param stdout 1
  procd_set_param stderr 1
  procd_close_instance
}

stop_service() {
  bash @ZATOR_ROOT@/webui/run-webui.sh stop >/dev/null 2>&1 || true
}
EOF
      sed -i "s#@ZATOR_ROOT@#$ZATOR_ROOT#g" /etc/init.d/z2r-webui
      chmod +x /etc/init.d/z2r-webui
      /etc/init.d/z2r-webui enable 2>/dev/null || true
      ;;
    "entware")
      cat > /opt/etc/init.d/S92z2r-webui <<'EOF'
#!/bin/sh
PATH=/opt/bin:/opt/sbin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
case "$1" in
  start)   sh @ZATOR_ROOT@/webui/run-webui.sh start >/dev/null 2>&1 & ;;
  stop)    sh @ZATOR_ROOT@/webui/run-webui.sh stop ;;
  restart) sh @ZATOR_ROOT@/webui/run-webui.sh restart ;;
  status)  sh @ZATOR_ROOT@/webui/run-webui.sh status ;;
  *) echo "usage: $0 {start|stop|restart|status}"; exit 1 ;;
esac
EOF
      sed -i "s#@ZATOR_ROOT@#$ZATOR_ROOT#g" /opt/etc/init.d/S92z2r-webui
      chmod +x /opt/etc/init.d/S92z2r-webui
      ;;
    *)
      if command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; then
        cat > /etc/systemd/system/z2r-webui.service <<'EOF'
[Unit]
Description=z2r Web UI
After=network.target

[Service]
Type=simple
Environment=PATH=/opt/bin:/opt/sbin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=bash @ZATOR_ROOT@/webui/run-webui.sh run
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
        sed -i "s#@ZATOR_ROOT@#$ZATOR_ROOT#g" /etc/systemd/system/z2r-webui.service
        systemctl daemon-reload 2>/dev/null || true
        systemctl enable z2r-webui.service 2>/dev/null || true
      else
        cat > "$WEBUI_ROOT/run.sh" <<'EOF'
#!/bin/sh
PATH=/opt/bin:/opt/sbin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
bash @ZATOR_ROOT@/webui/run-webui.sh start
EOF
        sed -i "s#@ZATOR_ROOT@#$ZATOR_ROOT#g" "$WEBUI_ROOT/run.sh"
        chmod +x "$WEBUI_ROOT/run.sh"
      fi
      ;;
  esac
}

webui_start_service() {
  local attempt
  for attempt in 1 2; do
    case "$OSystem" in
      "WRT")
        /etc/init.d/z2r-webui start
        ;;
      "entware")
        /opt/etc/init.d/S92z2r-webui start
        ;;
      *)
        if command -v systemctl >/dev/null 2>&1 && [ -f /etc/systemd/system/z2r-webui.service ]; then
          systemctl restart z2r-webui.service
        else
          bash "$WEBUI_RUNNER" restart >/dev/null 2>&1 || bash "$WEBUI_RUNNER" start >/dev/null 2>&1
        fi
        ;;
    esac
    case "$(webui_status_text)" in
      running:*) return 0 ;;
    esac
    sleep 1
    case "$(webui_status_text)" in
      running:*) return 0 ;;
    esac
    # Первая попытка не удалась: порт мог ещё держать умирающий uhttpd —
    # короткая пауза и второй заход перед тем, как признавать неудачу.
    if [ "$attempt" = "1" ]; then
      sleep 2
    fi
  done
  echo -e "${yellow}Web UI не поднялся после запуска (статус: $(webui_status_text)) — запустите «Диагностику Web UI» в этом подменю.${plain}"
  return 1
}

webui_stop_service() {
  case "$OSystem" in
    "WRT")
      [ -f /etc/init.d/z2r-webui ] && /etc/init.d/z2r-webui stop >/dev/null 2>&1 || true
      ;;
    "entware")
      [ -f /opt/etc/init.d/S92z2r-webui ] && /opt/etc/init.d/S92z2r-webui stop >/dev/null 2>&1 || true
      ;;
    *)
      if command -v systemctl >/dev/null 2>&1 && [ -f /etc/systemd/system/z2r-webui.service ]; then
        systemctl stop z2r-webui.service >/dev/null 2>&1 || true
      fi
      [ -x "$WEBUI_RUNNER" ] && "$WEBUI_RUNNER" stop >/dev/null 2>&1 || true
      ;;
  esac
  # Даём порту освободиться: старт сразу после стопа ловит ещё умирающий
  # uhttpd (кейс с Keenetic: панель поднималась только со второго запуска).
  local i
  if command -v netstat >/dev/null 2>&1; then
    for i in 1 2 3 4; do
      netstat -ltn 2>/dev/null | grep -q "[:.]${WEBUI_PORT:-17682}[[:space:]]" || return 0
      sleep 1
    done
  fi
  return 0
}

webui_restart() {
  webui_stop_service || true
  if ! webui_start_service; then
    echo -e "${red}Не удалось запустить Web UI после перезапуска.${plain}"
    return 1
  fi
  echo -e "${green}Web UI перезапущен.${plain}"
}

webui_status_text() {
  if [ -x "$WEBUI_RUNNER" ]; then
    "$WEBUI_RUNNER" status 2>/dev/null || echo "stopped:none:${WEBUI_PORT}"
  else
    echo "stopped:no-runner:${WEBUI_PORT}"
  fi
}

webui_status_human() {
  local status="${1:-}" state server
  [ -n "$status" ] || status="$(webui_status_text)"
  state="${status%%:*}"
  server="$(printf '%s' "$status" | cut -d: -f2)"
  case "$state" in
    running)
      echo -e "${green}Запущена (сервер: ${server}).${plain}"
      ;;
    stopped)
      case "$server" in
        none)
          echo -e "${red}Остановлена: не найден веб-сервер (uhttpd). Лечение: $(webui_heal_hint), затем п.1${plain}"
          ;;
        no-runner)
          echo -e "${red}Файлы панели не установлены либо повреждены (нет run-webui.sh) — установите панель (п.1).${plain}"
          ;;
        *)
          if [ "$OSystem" = "WRT" ] && command -v logread >/dev/null 2>&1; then
            echo -e "${red}Остановлена: сервер есть (${server}), запуск не удался — см. диагностику (ошибки procd в «logread | grep -i uhttpd»).${plain}"
          else
            echo -e "${red}Остановлена: сервер есть (${server}), запуск не удался — см. диагностику (лог ${WEBUI_ROOT}/run/webui.log).${plain}"
          fi
          ;;
      esac
      ;;
  esac
  return 0
}

webui_print_urls() {
  if [ -x "$WEBUI_RUNNER" ]; then
    "$WEBUI_RUNNER" urls 2>/dev/null || true
  else
    echo "http://$(hostname 2>/dev/null || echo 127.0.0.1):${WEBUI_PORT}"
  fi
}

webui_diagnostics() {
  local pid srv f init_script="" http_code
  local pidfile="$WEBUI_ROOT/run/webui.pid"
  local logfile="$WEBUI_ROOT/run/webui.log"
  echo -e "${Fcyan}--- Диагностика Web UI ---${plain}"

  echo -e "${yellow}Раннер:${plain}"
  if [ -f "$WEBUI_RUNNER" ]; then
    if [ -x "$WEBUI_RUNNER" ]; then
      echo -e "  ${green}есть, исполняемый: $WEBUI_RUNNER${plain}"
    else
      echo -e "  ${red}есть, НЕ исполняемый (нужен chmod +x): $WEBUI_RUNNER${plain}"
    fi
    printf '  shebang: '
    head -n 1 "$WEBUI_RUNNER" 2>/dev/null || echo "(не читается)"
  else
    echo -e "  ${red}отсутствует: $WEBUI_RUNNER${plain}"
  fi

  echo -e "${yellow}Веб-сервер:${plain}"
  echo "  webui_server_type: $(webui_server_type 2>/dev/null || echo '?')"
  for srv in uhttpd uhttpd_kn httpd; do
    # uhttpd_kn дополнительно ищем файлом: встречается установленный пакет
    # с бинарём вне PATH (кейс: диагностике «нет», а opkg показывает пакет).
    if PATH="$WEBUI_PATH" command -v "$srv" >/dev/null 2>&1; then
      echo -e "  ${srv}: ${green}$(PATH="$WEBUI_PATH" command -v "$srv")${plain}"
    elif [ "$srv" = "uhttpd_kn" ] && [ -x /opt/sbin/uhttpd_kn ]; then
      echo -e "  ${srv}: ${green}/opt/sbin/uhttpd_kn (вне PATH)${plain}"
    else
      echo "  ${srv}: нет"
    fi
  done
  if PATH="$WEBUI_PATH" command -v busybox >/dev/null 2>&1; then
    if PATH="$WEBUI_PATH" busybox --list 2>/dev/null | grep -qx httpd; then
      echo "  busybox httpd applet: есть"
    else
      echo "  busybox httpd applet: нет (норма для Entware)"
    fi
  fi

  echo -e "${yellow}nohup:${plain}"
  if PATH="$WEBUI_PATH" command -v nohup >/dev/null 2>&1; then
    echo -e "  ${green}$(PATH="$WEBUI_PATH" command -v nohup)${plain}"
  else
    echo -e "  ${red}нет — $(webui_heal_hint)${plain}"
  fi

  echo -e "${yellow}Автозапуск:${plain}"
  case "$OSystem" in
    WRT) init_script="/etc/init.d/z2r-webui" ;;
    entware) init_script="/opt/etc/init.d/S92z2r-webui" ;;
    *) init_script="/etc/systemd/system/z2r-webui.service" ;;
  esac
  if [ -f "$init_script" ]; then
    echo -e "  ${green}$init_script${plain}"
  else
    echo -e "  ${red}$init_script отсутствует${plain}"
  fi

  echo -e "${yellow}Процесс и порт:${plain}"
  if [ -f "$pidfile" ]; then
    pid="$(cat "$pidfile" 2>/dev/null)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      echo -e "  ${green}pid $pid жив${plain}"
    else
      echo -e "  ${red}pid-файл есть, процесс не отвечает: $pidfile${plain}"
    fi
  else
    echo "  pid-файла нет: $pidfile"
  fi
  if command -v ss >/dev/null 2>&1; then
    if ss -ltn 2>/dev/null | grep -q "[\:\.]${WEBUI_PORT}[[:space:]]"; then
      echo -e "  порт ${WEBUI_PORT}: ${green}слушается${plain}"
    else
      echo -e "  порт ${WEBUI_PORT}: ${red}никто не слушает${plain}"
    fi
  elif command -v netstat >/dev/null 2>&1; then
    if netstat -ltn 2>/dev/null | grep -q "[\:\.]${WEBUI_PORT}[[:space:]]"; then
      echo -e "  порт ${WEBUI_PORT}: ${green}слушается (netstat)${plain}"
    else
      echo -e "  порт ${WEBUI_PORT}: ${red}никто не слушает (netstat)${plain}"
    fi
  else
    echo "  ss/netstat недоступны"
  fi

  echo -e "${yellow}Лог (последние строки ${logfile}):${plain}"
  if [ -f "$logfile" ]; then
    tail -n 20 "$logfile" 2>/dev/null || echo "  (лог не читается)"
  else
    echo "  лога нет"
  fi
  # На OpenWrt панель стартует через procd: stdout/stderr демона идут в
  # syslog, webui.log не создаётся — показываем syslog-хвост сразу.
  if [ "$OSystem" = "WRT" ] && command -v logread >/dev/null 2>&1; then
    echo -e "${yellow}Syslog (uhttpd/webui, OpenWrt/procd):${plain}"
    logread 2>/dev/null | grep -iE "uhttpd|webui|run-webui" | tail -n 15 || echo "  (совпадений нет)"
  fi

  echo -e "${yellow}Файлы панели:${plain}"
  for f in index.html app.js styles.css; do
    if [ -f "$WEBUI_WWW/$f" ]; then
      echo -e "  www/$f: ${green}есть${plain}"
    else
      echo -e "  www/$f: ${red}нет${plain}"
    fi
  done
  if [ -L "$WEBUI_WWW/cgi-bin" ]; then
    echo -e "  www/cgi-bin: ${green}symlink -> $(readlink "$WEBUI_WWW/cgi-bin" 2>/dev/null)${plain}"
  elif [ -d "$WEBUI_WWW/cgi-bin" ]; then
    echo "  www/cgi-bin: каталог (не symlink)"
  else
    echo -e "  www/cgi-bin: ${red}нет${plain}"
  fi

  echo -e "${yellow}Локальный HTTP-запрос:${plain}"
  if command -v curl >/dev/null 2>&1; then
    http_code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${WEBUI_PORT}/" 2>/dev/null || true)"
    if [ -n "$http_code" ] && [ "$http_code" != "000" ]; then
      echo -e "  ${green}HTTP ${http_code} — панель отвечает${plain}"
    else
      echo -e "  ${red}нет ответа: http://127.0.0.1:${WEBUI_PORT}/${plain}"
    fi
  else
    echo "  curl недоступен"
  fi

  echo -e "${yellow}Место:${plain}"
  df -h "$(dirname "$WEBUI_ROOT")" 2>/dev/null || true

  if command -v opkg >/dev/null 2>&1; then
    echo -e "${yellow}Пакеты (opkg):${plain}"
    opkg list-installed 2>/dev/null | grep -Ei 'uhttpd|nohup|busybox' || echo "  (совпадений нет)"
  fi

  echo ""
  webui_show_status
  return 0
}

webui_show_status() {
  local status_line
  status_line="$(webui_status_text)"
  echo -e "${yellow}Web UI: ${plain}${status_line}"
  webui_status_human "$status_line"
  echo -e "${yellow}URL примеры:${plain}"
  webui_print_urls
}

webui_install() {
  webui_ensure_runtime_deps || return 1
  webui_ensure_server_binary || return 1
  webui_install_files || return 1
  webui_install_service || return 1
  webui_start_service || return 1
  echo -e "${green}Web UI установлен.${plain}"
  webui_show_status
}

webui_remove() {
  webui_stop_service
  case "$OSystem" in
    "WRT")
      if [ -f /etc/init.d/z2r-webui ]; then
        /etc/init.d/z2r-webui disable >/dev/null 2>&1 || true
        rm -f /etc/init.d/z2r-webui
      fi
      rm -f /etc/rc.d/S95z2r-webui /etc/rc.d/K10z2r-webui 2>/dev/null || true
      ;;
    "entware")
      [ -f /opt/etc/init.d/S92z2r-webui ] && rm -f /opt/etc/init.d/S92z2r-webui
      ;;
    *)
      if command -v systemctl >/dev/null 2>&1 && [ -f /etc/systemd/system/z2r-webui.service ]; then
        systemctl disable z2r-webui.service >/dev/null 2>&1 || true
        rm -f /etc/systemd/system/z2r-webui.service
        systemctl daemon-reload >/dev/null 2>&1 || true
      fi
      ;;
  esac
  rm -rf "$WEBUI_ROOT" 2>/dev/null || echo -e "${red}Не удалось полностью удалить $WEBUI_ROOT${plain}"
  echo -e "${green}Web UI удалён.${plain}"
}

_webui_submenu_draw() {
  echo -e "${cyan}--- Web UI ---${plain}"
  echo -e "${yellow}Состояние: ${plain}${status_line}"
  webui_status_human "$status_line"
  echo ""
  submenu_item "1" "Установить/переустановить Web UI"
  submenu_item "2" "Показать статус и URL"
  if [ "$webui_running" = "1" ]; then
    submenu_item "3" "Перезапустить Web UI"
    submenu_item "4" "Удалить Web UI"
    submenu_item "5" "Диагностика Web UI"
  else
    submenu_item "3" "Удалить Web UI"
    submenu_item "4" "Диагностика Web UI"
  fi
  submenu_item "0" "Назад"
  echo ""
}

webui_submenu() {
  local status_line webui_running
  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    status_line="$(webui_status_text)"
    webui_running=0
    case "$status_line" in
      running:*) webui_running=1 ;;
    esac
    ui_menu_read "Web UI" _webui_submenu_draw "${webui_answer:-}" '' '0'
    webui_answer=$MENU_ANSWER
    case "$webui_answer" in
      "1")
        # Обновление существующей панели — из релизного архива webui (сверка
        # sha, рестарт); установка с нуля — webui_install (зависимости и
        # службу archive не ставит, поэтому ниже — восстановление остановленной панели).
        if [ -d "$WEBUI_WWW" ] && type deploy_from_tar >/dev/null 2>&1; then
          if deploy_from_tar "$(deploy_releases_base)/latest/zator-webui.tar.gz" webui latest; then
            case "$(webui_status_text)" in
              stopped:*)
                echo -e "${yellow}Web UI остановлен — проверяю пакеты, восстанавливаю службу и запускаю панель.${plain}"
                if webui_ensure_server_binary && webui_ensure_runtime_deps && webui_install_service && webui_start_service; then
                  echo -e "${green}Панель восстановлена.${plain}"
                else
                  echo -e "${red}Автовосстановление не удалось — запустите «Диагностика Web UI».${plain}"
                fi
                webui_show_status
                ;;
            esac
          else
            webui_install \
              || echo -e "${red}Обновление Web UI не удалось.${plain}"
          fi
        else
          webui_install || echo -e "${red}Установка/запуск Web UI не удался.${plain}"
        fi
        pause_enter
        ;;
      "2")
        webui_show_status
        pause_enter
        ;;
      "3")
        if [ "$webui_running" = "1" ]; then
          webui_restart || echo -e "${red}Перезапуск Web UI не удался.${plain}"
          webui_show_status || true
        else
          webui_remove || true
        fi
        pause_enter
        ;;
      "4")
        if [ "$webui_running" = "1" ]; then
          webui_remove || true
        else
          webui_diagnostics
        fi
        pause_enter
        ;;
      "5")
        if [ "$webui_running" = "1" ]; then
          webui_diagnostics
          pause_enter
        else
          echo -e "${yellow}Неверный ввод.${plain}"
          sleep 1
        fi
        ;;
      "0"|"")
        return
        ;;
      *)
        echo -e "${yellow}Неверный ввод.${plain}"
        sleep 1
        ;;
    esac
  done
}

# Фильтр журнала ошибок nfqws2: выкидываем безвредные строки — seccomp-заметки,
# мимолётные сбои rawsend (нет маршрута при переключении WAN/IPv6, MTU) и
# "conntrack is missing but required" (соединения, начавшиеся ДО старта nfqws2:
# демон не видел их SYN, пакеты уходят напрямую — штатно после рестартов, lua
# дедуплицирует до строки в 10 сек). Скрываем полностью, как seccomp/rawsend.
# На Entware также скрываем rawsend sendto EINVAL только при показе журнала.
z2r_err_journal() {
  local ignored='^rawsend: sendto.*(network.*unreachable|operation not permitted|message too large)|conntrack is missing but required'
  if [ "${OSystem:-}" = entware ]; then
    ignored="$ignored|(^|[[:space:]])rawsend: sendto \([0-9]+\): Invalid argument[[:space:]]*$"
  fi
  grep -v '^seccomp:' "${1:--}" 2>/dev/null | grep -viE "$ignored"
}

z2r_show_error_journal() {
  echo "--- Ошибки nfqws2 (последний запуск) ---"
  if [ -s /tmp/nfqws2_1.err ] && z2r_err_journal /tmp/nfqws2_1.err | grep -q .; then
    z2r_err_journal /tmp/nfqws2_1.err
  elif command -v logread >/dev/null 2>&1 \
    && logread 2>/dev/null | grep -i 'nfqws2' | grep -v 'seccomp:' | grep -viE 'rawsend: sendto.*(network.*unreachable|message too large)' | z2r_err_journal | grep -q .; then
    logread 2>/dev/null | grep -i 'nfqws2' | grep -v 'seccomp:' | grep -viE 'rawsend: sendto.*(network.*unreachable|message too large)' | z2r_err_journal | tail -20
    echo ""
    echo -e "${yellow}Источник: syslog (logread), последние 20 строк.${plain}"
  else
    echo -e "${green}Ошибок нет: конфиг обработан без замечаний.${plain}"
    command -v logread >/dev/null 2>&1 && echo -e "${yellow}Если проблемы точно есть, а здесь пусто — обновите zapret2 ещё раз (wrt_fixes включает журнал ошибок).${plain}"
  fi
  # Лог watchdog лежит в root-owned /opt/zator (не в world-writable /tmp):
  # локальный пользователь не может подложить туда симлинк
  if [ -s "$ZATOR_ROOT/z2r_lib/zapret2-watchdog.log" ] && grep -aqE '^[0-9]{4}-' "$ZATOR_ROOT/z2r_lib/zapret2-watchdog.log" 2>/dev/null; then
    echo ""
    echo "--- События watchdog (падения/перезапуски zapret2) ---"
    grep -aE '^[0-9]{4}-' "$ZATOR_ROOT/z2r_lib/zapret2-watchdog.log" | tail -15
    echo ""
    echo -e "${yellow}Источник: $ZATOR_ROOT/z2r_lib/zapret2-watchdog.log, последние 15 событий. Если пусто — watchdog не установлен или ещё ничего не ловил.${plain}"
  fi
  # Журнал ndm-хука (только Keenetic): хук восстанавливает правила zapret2
  # после пересборок firewall, которые ndm делает каждые 30 минут. В журнал
  # попадают только restore и fail ; здесь показываются одни сбои — строки
  # restore штатны и в меню ошибок не нужны.
  if [ "${hardware:-}" = keenetic ] && grep -q ' fail ' /tmp/z2r-hook.log 2>/dev/null; then
    echo ""
    echo "--- Хук firewall не смог восстановить правила zapret2 ---"
    grep ' fail ' /tmp/z2r-hook.log | tail -10
    echo ""
    echo -e "${yellow}После пересборки firewall Keenetic правила не восстановились за три попытки : в эти моменты обход мог лежать. Что именно не вставало — после «last:». Пришлите /tmp/z2r-hook.log и /tmp/z2r-hook.log.restore в поддержку.${plain}"
  fi
}

# Самоперезапуск меню после обновления файлов zator (просьба владельца): bash
# один раз загружает z2r.sh и z2r_lib/*.sh, поэтому после деплоя релиза из п.5
# меню продолжает работать со старыми функциями, пока пользователь не выйдет и
# не зайдёт снова, а подсказку «перезапустите меню» мало кто читает. Процесс
# заменяет сам себя (exec): тот же сценарий, тот же интерпретатор и те же
# аргументы запуска — ровно как выход и повторный вход. EXIT-ловушка при exec
# не срабатывает, поэтому терминал TUI и его блокировку возвращаем вручную.
# Новый z2r.sh и библиотеки проверяем синтаксисом: битый релиз не должен
# выкидывать пользователя в shell — тогда меню продолжает работать на старом
# коде, как и раньше. В сабшелле exec заменил бы только его — там только
# подсказка. Маркер ставит deploy_from_tar (deploy_post_apply).
Z2R_RELAUNCH_HINT='Файлы zator обновлены — выйдите из меню и запустите z2r заново, чтобы они применились.'
z2r_relaunch() {
    local self="${Z2R_SELF:-}" f broken=""
    if [ "$BASHPID" != "${Z2R_MAIN_PID:-}" ] || [ -z "$self" ] || [ ! -f "$self" ]; then
        echo -e "${yellow}${Z2R_RELAUNCH_HINT}${plain}"
        return 0
    fi
    [ -z "${LIB_DIR:-}" ] || for f in "$LIB_DIR"/*.sh; do
        [ -f "$f" ] || continue
        "$BASH" -n "$f" 2>/dev/null || broken="$broken ${f##*/}"
    done
    if ! "$BASH" -n "$self" 2>/dev/null; then
        broken="$broken ${self##*/}"
    fi
    if [ -n "$broken" ]; then
        echo -e "${red}Меню не перезапущено: обновлённые файлы не проходят проверку синтаксиса —${broken}${plain}"
        echo -e "${yellow}${Z2R_RELAUNCH_HINT}${plain}"
        return 0
    fi
    if type tui_restore >/dev/null 2>&1; then tui_restore || true; fi
    if type tui_unlock >/dev/null 2>&1; then tui_unlock || true; fi
    echo -e "${yellow}Файлы zator обновлены — перезапускаю меню, чтобы они применились.${plain}"
    sleep 2
    exec "$BASH" "$self" "${Z2R_SCRIPT_ARGV[@]}"
}

get_menu() {
    local main_intro main_items main_title tui_main_last='' tui_summary tui_platform='' tui_mascot tui_release
    local strategies_status='' fallback_tls fallback_http menu_service_state menu_service_color
    local _cfg_file stamp stamp_at=-5 menu_file menu_bin menu_path_bin='' menu_path_at=-5
    local group meta refresh
    local -A menu_stamp=() menu_previous=()
    local tui_main_stats_at=-5 stats_epoch=''
    local -a menu_files=()
    local tui_confirm_all='Вы действительно хотите удалить zator и zapret2?'
    local tui_confirm_one='Вы действительно хотите удалить zapret2?'
    # Старый ui.sh может оставаться на месте при запуске новой версии скрипта.
    if declare -F ui_new_year >/dev/null; then ui_new_year; fi
    if [ "$Z2R_TUI_MODE" = 1 ]; then
      provider_init_once local
    else
      provider_init_once
      init_telemetry
    fi
    # Подсказки загружаются лениво при подборе стратегии, не тормозят главное меню.
  while true; do
    if [[ "$Z2R_TUI_MODE" == 1 ]]; then
      # Один stat на снимок отображения: inode + ctime/mtime (включая доли
      # секунды, если доступны). При отсутствии stat перестраиваем снимок.
      menu_files=()
      menu_bin="$ZAPRET2_ROOT/nfq2/nfqws2"
      if [[ ! -x $menu_bin ]]; then
        if (( SECONDS - menu_path_at >= 5 )) || [[ ${tui_console_epoch:-0} != "$stats_epoch" ]]; then
          menu_path_bin=$(command -v nfqws2) || menu_path_bin=''
          menu_path_at=$SECONDS
        fi
        menu_bin=$menu_path_bin
      fi
      for menu_file in "$ZAPRET2_ROOT/config" "$ZAPRET2_ROOT/config.default" "$menu_bin" \
          "$ORCH_LOCK_FILE" "$ORCH_DIR/locked.manual.tsv" /tmp/nfqws2_1.err \
          "${DEPLOY_VERSION_FILE:-}" "${DEPLOY_LATEST_FILE:-}" "${DEPLOY_CACHE_DIR:-}/sources.env" \
          "$(z2r_media_cookies_file 2>/dev/null)" \
          "$ZATOR_ROOT/webui/run-webui.sh"; do
        [[ ! -e $menu_file ]] || menu_files+=("$menu_file")
      done
      stamp=''
      if (( ${#menu_files[@]} )); then
        stamp=$(stat -L -c '%n|%d:%i:%s:%y:%z' -- "${menu_files[@]}" 2>/dev/null) || stamp=''
      fi
    fi
    refresh=0
    # TTL страхует ФС/stat без дробных меток, а epoch — возврат из legacy.
    if [[ -z ${stamp:-} || ${tui_console_epoch:-0} != "$stats_epoch" ]] || (( SECONDS - stamp_at >= 5 )); then
      refresh=1; stamp_at=$SECONDS
    fi
    menu_stamp=()
    while IFS='|' read -r menu_file meta; do
      [[ -n $meta ]] || continue
      case $menu_file in
        "$ZAPRET2_ROOT/config") group=config ;;
        "$ZAPRET2_ROOT/config.default") group=default ;;
        "$ORCH_LOCK_FILE"|"$ORCH_DIR/locked.manual.tsv") group=locks ;;
        "$menu_bin") group=bin ;;
        /tmp/nfqws2_1.err) group=err ;;
        "$(z2r_media_cookies_file 2>/dev/null)") group=ytcookie ;;
        *) group=deploy ;;
      esac
      menu_stamp[$group]+="$menu_file|$meta"$'\n'
    done <<< "${stamp:-}"
    if (( refresh )) || [[ ${menu_stamp[locks]:-} != "${menu_previous[locks]:-}" ]]; then
      get_orchestra_locks_info strategies_status
      fallback_tls=$(fallback_strategy_text)
      fallback_http=$(fallback_http_strategy_text)
    fi
    if (( refresh )) || [[ ${menu_stamp[config]:-} != "${menu_previous[config]:-}" || ${menu_stamp[default]:-} != "${menu_previous[default]:-}" ]]; then
      _cfg_file="$(config_get_file 2>/dev/null)" || _cfg_file=""
      menu_config_snapshot "$_cfg_file"
      MENU_WAN_LINE=""
      if [[ -n $MENU_WAN_VAL ]]; then
        MENU_WAN_LINE="WAN-порт: ${plain}${MENU_WAN_VAL}${yellow}
"
      fi
    fi
    if type platform_summary_text >/dev/null 2>&1; then
      # Модель и прошивка не меняются при переходах по меню. Остальные
      # данные по-прежнему перечитываем после действий и обновлений.
      if [[ "$Z2R_TUI_MODE" == 1 && -n $tui_platform ]]; then
        MENU_PLATFORM=$tui_platform
      else
        MENU_PLATFORM="$(platform_summary_text)" || MENU_PLATFORM="неизвестно"
        tui_platform=$MENU_PLATFORM
      fi
    else
      MENU_PLATFORM="неизвестно"
    fi
    if (( refresh )) || [[ ${menu_stamp[config]:-} != "${menu_previous[config]:-}" || ${menu_stamp[default]:-} != "${menu_previous[default]:-}" || ${menu_stamp[deploy]:-} != "${menu_previous[deploy]:-}" ]]; then
      MENU_ZATOR_DATE="неизвестно"
      MENU_WEBUI_DATE="неизвестно"
      MENU_DEPLOY_NOTICE=""
      if type deploy_menu_header >/dev/null 2>&1; then deploy_menu_header; fi
    fi
    if (( refresh )) || [[ ${menu_stamp[bin]:-} != "${menu_previous[bin]:-}" ]]; then
      MENU_ZAPRET2_LINE=""
      if [[ "$Z2R_TUI_MODE" == 1 ]]; then
        MENU_ZAPRET2_VER="$(zapret2_version_short "$menu_bin")" || MENU_ZAPRET2_VER=""
      else
        MENU_ZAPRET2_VER="$(zapret2_version_short)" || MENU_ZAPRET2_VER=""
      fi
      if [ -n "$MENU_ZAPRET2_VER" ]; then
        MENU_ZAPRET2_LINE="zapret2 (nfqws2): ${plain}${MENU_ZAPRET2_VER}${yellow}
"
      fi
    fi
    if (( refresh )) || [[ ${menu_stamp[err]:-} != "${menu_previous[err]:-}" ]]; then
      MENU_ERR_LINE=""
      MENU_ERR_STATE=""
      if [ -s /tmp/nfqws2_1.err ] && MENU_ERR_N="$(z2r_err_journal /tmp/nfqws2_1.err | grep -c .)"; then
        MENU_ERR_LINE="${red}Ошибки nfqws2: ${MENU_ERR_N} — посмотрите п.666 меню${yellow}
"
        MENU_ERR_STATE="${red} (ошибок: ${MENU_ERR_N})${yellow}"
      fi
    fi
    if (( refresh )) || [[ ${menu_stamp[ytcookie]:-} != "${menu_previous[ytcookie]:-}" ]]; then
      MENU_YT_COOKIES="нет"
      if type z2r_media_cookies_menu_text >/dev/null 2>&1; then
        MENU_YT_COOKIES="$(z2r_media_cookies_menu_text)" || MENU_YT_COOKIES="нет"
      fi
    fi
    for group in config default locks bin err deploy ytcookie; do menu_previous[$group]=${menu_stamp[$group]:-}; done
    if [[ "$Z2R_TUI_MODE" == 0 || ${tui_console_epoch:-0} != "$stats_epoch" ]] || (( SECONDS - tui_main_stats_at >= 5 )); then
      stats_epoch=${tui_console_epoch:-0}; tui_main_stats_at=$SECONDS
      MENU_UPTIME="$(platform_uptime_text)" || MENU_UPTIME="неизвестно"
      MENU_RAM="$(platform_ram_text)" || MENU_RAM="неизвестно"
      if pidof nfqws2 >/dev/null; then menu_service_state=запущен; else menu_service_state=остановлен; fi
    fi
    if [[ $menu_service_state == запущен ]]; then
      menu_service_color="${green}Запущен"
    else
      menu_service_color="${red}Остановлен"
    fi
    TITLE_MENU_LINE="" main_title=""
    if [[ -s "$PREMIUM_TITLE_FILE" ]]; then
      IFS= read -r main_title < "$PREMIUM_TITLE_FILE" || true
      TITLE_MENU_LINE="\n${pink}Титул:${plain} ${main_title}${yellow}\n"
    fi
    if [ "$Z2R_TUI_MODE" = 0 ]; then
      clear -x
      echo -e "${cyan}========================================${plain}"
      echo -e "${Fcyan}            zeefeer4rocket             ${plain}"
      echo -e "${Fgreen}         z2r - zapret2 Manager          ${plain}"
      echo -e "${cyan}========================================${plain}"
      echo ""
    fi
    tui_mascot="
${Fcyan}+-----------------------------------------------------------------+
${Fyellow}     _____     ____ │  ${Fgreen}1 MB / 10 GB${Fyellow}        ${Fpink}⏳${Fyellow}  ETA: КТТС         │
${Fyellow}    /      \  |  o |│  [====>          ]                         │
${Fyellow}   |        |/ ___\|│     ${Fpink}(_o_)${Fyellow} ---->  ${Fcyan}z a t o r${Fyellow}  <---- ${Fpink}(_o_)${Fyellow}    │
${Fyellow}   |_________/      │                                            │
${Fyellow}   |_|_| |_|_|      │  ${Fgreen}speed: 0.0001 Mb/s${Fyellow}   stability: возможно  │
${Fcyan}+-----------------------------------------------------------------+"
    main_intro="$tui_mascot
${plain}
${green}Я черепашка Дейв. И я медленный.${yellow}
${green}Прямо как твой интернет.${yellow}
Город/провайдер: ${plain}${PROVIDER_MENU}${yellow}
Платформа: ${plain}${MENU_PLATFORM}${yellow}
${MENU_WAN_LINE}Аптайм: ${plain}${MENU_UPTIME}${yellow}
RAM: ${plain}${MENU_RAM}${yellow}
Версия config файла от: ${plain}${MENU_CONFIG_DATE}${yellow}
zator${MENU_ZATOR_VER} от: ${plain}${MENU_ZATOR_DATE}${yellow}${MENU_WEBUI_PART}
${MENU_ZAPRET2_LINE}${MENU_DEPLOY_NOTICE}${MENU_ERR_LINE}${TITLE_MENU_LINE}
${green}Выберите необходимое действие:${yellow}"
    main_items="${Fcyan}0.${yellow} Выход
${Fcyan}01.${yellow} Проверить доступность сервисов (Тест не точен)
${Fcyan}1.${yellow} Фиксация стратегии профиля/безразборного блока. Текущие: ${plain}[ ${strategies_status} ]${yellow} (fallback TLS: ${plain}[$fallback_tls]${yellow}, HTTP: ${plain}[$fallback_http]${yellow})
${Fcyan}2.${yellow} Стоп/старт zapret2, ${Fcyan}22${yellow} - рестарт (сейчас: ${menu_service_color}${yellow})
${Fcyan}3.${yellow} Запуск blockcheck2 и сохранение SUMMARY
${Fcyan}4.${yellow} Удаление zator и zapret2, ${Fcyan} 44.${yellow} Удаление zapret2
${Fcyan}5.${yellow} Обновление zator и zapret2 (релизы, стратегии, листы)
${Fcyan}6.${yellow} Управление доменами
${Fcyan}7.${yellow} Открыть в редакторе config (Установит nano редактор ~250kb)
${Fcyan}8.${yellow} Антиспуф DNS (UDP:53): защита от подмены DNS-ответов провайдером. Сейчас: ${plain}[${MENU_DNS_DESINC}]${yellow}
${Fcyan}9.${yellow} Переключатель zapret2 на nftables/iptables. Актуально для OpenWRT 21+. Может помочь с войсами. Сейчас: ${plain}[${MENU_FWTYPE}]${yellow}
${Fcyan}10.${yellow} (Де)активировать обход UDP на 1026-65531 портах (BF6, Fifa и т.п.). Сейчас: ${plain}[${MENU_UDP_GAMES}]${yellow}
${Fcyan}11.${yellow} Управление аппаратным ускорением zapret2. Может увеличить скорость на роутере. Сейчас: ${plain}[${MENU_FLOWOFFLOAD}]${yellow}
${Fcyan}12.${yellow} Режим фильтра hostlist/autohostlist. Сейчас: ${plain}[${MENU_HOSTLIST}]${yellow}
${Fcyan}13.${yellow} Безразборный режим (fallback). Сейчас: ${plain}[${MENU_FALLBACK}]${yellow}
${Fcyan}14.${yellow} Web-панель управления (установка/переустановка; обновление - п.5)
${Fcyan}15.${yellow} Провайдер
${Fcyan}16.${yellow} Блобы, клоны и SNI профилей (--blob=maxru / clone / пулы SNI). Сейчас: ${plain}[${MENU_TLS_BLOB}]${yellow}
${Fcyan}18.${yellow} Защита от RST-инъекций. (BETA) Сейчас: ${plain}[${MENU_RST_GUARD}]${yellow}
${Fcyan}19.${yellow} Доп. настройки (reasm, WG, QUIC-fakes, keenetic)
${Fcyan}20.${yellow} Управление портами NFQWS2 (TCP/UDP). Сейчас: ${plain}[${MENU_PORTS}]${yellow}
${Fcyan}21.${yellow} Управление бэкапами (создание/восстановление/удаление архивов)
${Fcyan}23.${yellow} Client scopes (Beta): разные стратегии разным устройствам по IP. Сейчас: ${plain}[${MENU_CLIENT_SCOPE}]${yellow}
${Fcyan}24.${yellow} Куки YouTube (авторизация медиа-проверок Googlevideo). Сейчас: ${plain}[${MENU_YT_COOKIES}]${yellow}
${Fcyan}666.${yellow} Ошибки nfqws2 — журнал последнего запуска${MENU_ERR_STATE}
${Fcyan}777.${yellow} Активировать zeefeer premium (Нажимать только Valery ProD, avg97, Xoz, GeGunT, blagodarenya, mikhyan, Xoz, andric62, Whoze, Necronicle, Andrei_5288515371, Nomand, Dina_turat, Nergalss, Александру, АлександруП, vecheromholodno, ЕвгениюГ, Dyadyabo, skuwakin, izzzgoy, Grigaraz, Reconnaissance, comandante1928, umad, rudnev2028, rutakote, railwayfx, vtokarev1604, Grigaraz, a40letbezurojaya и subzeero452 и остальным поддержавшим проект. Но если очень хочется - можно нажать и другим)${plain}"
    main_items+=$'\n'"${Bred}${Fplain}17. Не знаешь, с чего начать? Есть проблемы? Жми сюда!${plain}"
    if [[ -f "$PREMIUM_FLAG" ]]; then
      main_items+=$'\n'"${red}999. Секретный пункт. Нажимать на свой страх и риск${plain}"
    fi
    if [ "$Z2R_TUI_MODE" = 1 ]; then
      tui_release=${MENU_ZATOR_VERSION:-}
      case $tui_release in ''|unknown|branch) tui_release=$MENU_ZATOR_DATE ;; esac
      tui_summary="zapret2: $menu_service_state | ${MENU_PLATFORM}
Версия zator: ${tui_release}
Версия config: ${MENU_CONFIG_DATE}
Аптайм: ${MENU_UPTIME}
RAM: ${MENU_RAM}
CPU: -
Движок: ${MENU_ZAPRET2_VER:-нет данных}
Авторотация: ${MENU_AUTO_MODE}
Профили: ${strategies_status}"
      printf -v tui_summary '%b\n%s\n%s\n%s\n%b' "$tui_summary" "Город/провайдер: $PROVIDER_MENU" \
        "${MENU_WAN_VAL:+WAN-порт: $MENU_WAN_VAL}" "${main_title:+Титул: $main_title}" "$MENU_DEPLOY_NOTICE$MENU_ERR_LINE"
      printf -v tui_mascot '%b' "$tui_mascot"
      tui_select 'Главное меню' "$(printf '%b' "$main_items")" "$tui_summary" "$tui_main_last" '22 44' '' "$tui_mascot" '1 5 6 9 11 14 15 16 17 19 20 21 666' || exit 1
      answer_menu=$TUI_ANSWER
      tui_main_last=$answer_menu
    else
      echo -e "$main_intro"$'\n'"$main_items"
      read -re -p "" answer_menu || answer_menu=0
    fi
    case "$answer_menu" in
  "0")
    echo "Выход выполнен"
    exit 0
    ;;

  "01")
    check_access_list
    pause_enter
    ;;

  "1")
    strategies_submenu
    ;;

  "2")
    if pidof nfqws2 >/dev/null; then
      ensure_nfqws2_stopped
      echo -e "${green}Выполнена команда остановки zapret2${plain}"
    else
      z2r_service_action start || echo -e "${red}Запуск zapret2 не удался — смотрите /tmp/nfqws2_1.err.${plain}"
      echo -e "${green}Выполнена команда запуска zapret2${plain}"
    fi
    pause_enter
    ;;

  "22")
    ensure_nfqws2_stopped
    z2r_service_action start || echo -e "${red}Запуск zapret2 не удался — смотрите /tmp/nfqws2_1.err.${plain}"
    echo -e "${green}Выполнена быстрая перезагрузка zapret2 (остановка + запуск)${plain}"
    pause_enter
    ;;

  "23")
    toggle_client_scope_mode || true
    pause_enter
    ;;

  "24")
    cookies_youtube_submenu
    ;;

  "3")
    blockcheck2_run_summary || true
    pause_enter
    ;;

  "4")
    echo -e "${yellow}Внимание! Это приведёт к полному удалению zator и zapret2.${plain}"
    ui_delete_confirm "$tui_confirm_all"
    case "$del_confirm" in
      "5")
        backup_helper_ask_and_create
        # zapret2 уходит насовсем — watchdog больше нечего сторожить.
        watchdog_uninstall || echo -e "${red}Остановка/удаление watchdog завершились с ошибкой.${plain}"
        remove_zapret || echo -e "${red}Удаление zapret2 завершилось с ошибкой.${plain}"
        zator_remove || echo -e "${red}Удаление zator завершилось с ошибкой.${plain}"
        echo -e "${yellow}Удаление zator и zapret2 завершено${plain}"
        ;;
      *)
        echo -e "${green}Удаление отменено.${plain}"
        ;;
    esac
    pause_enter
    ;;

  "44")
    echo -e "${yellow}Внимание! Это удалит только zapret2 (каталог zator и его данные, включая Web-панель, останутся).${plain}"
    ui_delete_confirm "$tui_confirm_one"
    case "$del_confirm" in
      "5")
        backup_helper_ask_and_create
        # zapret2 уходит без переустановки — watchdog больше нечего сторожить.
        watchdog_uninstall || echo -e "${red}Остановка/удаление watchdog завершились с ошибкой.${plain}"
        WEBUI_WAS_RUNNING=0
        webui_status_text 2>/dev/null | grep -q '^running' && WEBUI_WAS_RUNNING=1
        remove_zapret || echo -e "${red}Удаление zapret2 завершилось с ошибкой.${plain}"
        if [ "$WEBUI_WAS_RUNNING" = "1" ]; then
          webui_start_service >/dev/null 2>&1 || true
        fi
        echo -e "${yellow}zapret2 удалён${plain}"
        ;;
      *)
        echo -e "${green}Удаление отменено.${plain}"
        ;;
    esac
    pause_enter
    ;;

  "5")
    if type deploy_update_menu >/dev/null 2>&1; then
      deploy_update_menu
    else
      if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then tui_restore; fi
      echo -e "${yellow}Обновление из релизов недоступно: нет lib/deploy.sh (обновитесь через лаунчер z2r). Прежнее поведение:${plain}"
      backup_helper_ask_and_create
      # Сетевые сбои не должны ронять меню (set -e): модули не критичны,
      # прежние версии продолжают работать.
      locked_lua_update_from_repo || echo -e "${yellow}locked.lua не обновлён (сеть недоступна).${plain}"
      circular_runtime_update_from_repo || echo -e "${yellow}Lua-модули circular не обновлены (сеть недоступна).${plain}"
      strategy_validator_install_service || true
      mkdir -p "$ORCH_DIR"
      chmod 777 "$ORCH_DIR" 2>/dev/null || true
      menu_action_update_config_reset || true
      backup_update_offer_restore || true
      pause_enter
    fi
    # «Обновить/переустановить zapret2» из подменю: тот же путь, что Enter.
    if [ "$DEPLOY_WANT_REINSTALL" = "1" ]; then
      DEPLOY_WANT_REINSTALL=0
      return 0
    fi
    ;;

  "6")
    domains_submenu   # сабменю само в цикле и выходит через return
    ;;

  "7")
    if [[ "$OSystem" == "VPS" ]]; then
      apt install nano || echo -e "${yellow}Не удалось установить nano, пробую системный редактор.${plain}"
    else
      opkg remove nano 2>/dev/null || apk del nano 2>/dev/null || true
      opkg install nano-full 2>/dev/null || apk add nano-full 2>/dev/null \
        || echo -e "${yellow}Не удалось установить nano-full (репозиторий Entware недоступен?). Открою имеющийся редактор.${plain}"
    fi
    nano "$ZAPRET2_ROOT/config" || { echo -e "${red}nano недоступен. Установите его вручную: opkg install nano-full${plain}"; pause_enter; }
    # после выхода из nano
    ;;

  "8")
    menu_action_toggle_dns_desync || true
    pause_enter
    ;;

  "9")
    fwtype_submenu
    ;;

  "10")
    menu_action_toggle_udp_range || true
    pause_enter
    ;;

  "11")
    flowoffload_submenu   # сабменю само в цикле и выходит через return
    ;;

  "12")
    toggle_hostlist_mode
    if pidof nfqws2 >/dev/null; then
      z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
      echo -e "${green}zapret2 перезапущен для применения режима${plain}"
    fi
    pause_enter
    ;;

  "13")
    toggle_fallback_mode
    if pidof nfqws2 >/dev/null; then
      z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
      echo -e "${green}zapret2 перезапущен для применения режима${plain}"
    fi
    pause_enter
    ;;

  "14")
    webui_submenu
    ;;

  "15")
    provider_submenu      # сабменю само в цикле и выходит через return
    ;;

  "16")
    tls_blob_submenu
    ;;
	
  "17")
    beginner_guide_menu
    ;;

  "18")
    if toggle_rst_guard_mode && pidof nfqws2 >/dev/null; then
      z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
      echo -e "${green}zapret2 перезапущен для применения RST-защиты${plain}"
    fi
    echo -e "${green}RST-защита: $(config_mode_text rst_guard).${plain}"
    pause_enter
    ;;

  "19")
    advanced_settings_submenu
    ;;

  "20")
    ports_submenu
    ;;

  "21")
    backup_submenu
    ;;

  "666")
    if [ "$Z2R_TUI_MODE" = 1 ]; then
      tui_select 'Ошибки nfqws2 — журнал последнего запуска' '' '' '' '' z2r_show_error_journal '' '0' || true
    else
      z2r_show_error_journal
      pause_enter
    fi
    ;;

  "777")
   echo -e "${green}Специальный zeefeer premium для Valery ProD, avg97, Xoz, GeGunT, blagodarenya, mikhyan, andric62, Whoze, Necronicle, Andrei_5288515371, Nomand, Dina_turat, Nergalss, Александра, АлександраП, vecheromholodno, ЕвгенияГ, Dyadyabo, skuwakin, izzzgoy, Grigaraz, Reconnaissance, comandante1928, rudnev2028, umad, rutakote, railwayfx, vtokarev1604, Grigaraz, a40letbezurojaya и subzeero452 активирован. Наверное. Так же благодарю поддержавших проект hey_enote, VssA, vladdrazz, Alexey_Tob, Bor1sBr1tva, Azamatstd, iMLT, Qu3Bee, SasayKudasay1, alexander_novikoff, MarsKVV, porfenon123, bobrishe_dazzle, kotov38, Levonkas, DA00001, trin4ik, geodomin, I_ZNA_I, CMyTHblN PacKoJlbHNK и анонимов${plain}"
   zefeer_premium_777
   exit_to_menu
   ;;
  "999")
    zefeer_space_999
    pause_enter
    ;;

  *)
    echo -e "${yellow}Неверный ввод.${plain}"
    sleep 1
    ;;
esac

  done
}

#___Само выполнение скрипта начинается тут____

detect_os
if [ "$hardware" = "keenetic" ]; then
  config_keenetic_init_sync || echo -e "${yellow}Не удалось обновить init-скрипт Keenetic из локального payload.${plain}" >&2
fi
set_zapret2_init
case "$OSystem" in
  WRT) WSSIZE_RAMP_FIREWALL="$ZAPRET2_ROOT/init.d/openwrt/custom.d/90-z2r-wssize-ramp.sh" ;;
  entware|VPS) WSSIZE_RAMP_FIREWALL="$ZAPRET2_ROOT/init.d/sysv/custom.d/90-z2r-wssize-ramp.sh" ;;
  *) WSSIZE_RAMP_FIREWALL="" ;;
esac
# TUI использует установленное состояние. Возврат из главного меню, как и
# в классическом режиме, означает запрос переустановки из пункта 5.
if [ "$Z2R_TUI_MODE" = 1 ]; then
  get_menu
  tui_restore
fi
# Tar updates may not restart zapret2 when its config is unchanged. The
# launcher runs this freshly deployed z2r.sh immediately after extraction, so
# start the enabled collector here without restarting nfqws2.
if googlevideo_local_collection_supported "$OSystem"; then
  googlevideo_listener="${ZATOR_ROOT}/tools/googlevideo-dns-listener.sh"
  if googlevideo_sniffer_ensure_installed; then
    sniffer_ready=1
  else
    sniffer_ready=0
    echo -e "${yellow}Googlevideo sniffer отсутствует или не подходит архитектуре; listener не запущен. Подробности: /tmp/z2r-googlevideo/collector.log${plain}" >&2
  fi
  if [ "$sniffer_ready" = 1 ] && [ -x "$googlevideo_listener" ]; then
    "$googlevideo_listener" start || echo -e "${yellow}Не удалось запустить Googlevideo DNS listener.${plain}" >&2
  fi
fi
z2r_archive_preflight

#Инфа о времени обновления скрпта
if [ "${Z2R_OFFLINE:-0}" = "1" ]; then
    echo -e "${yellow}zator запущен из локального установочного архива.${plain}"
else
 commit_date="$(z2r_github_commit_date z2r.sh 30)"
 if [[ -z "$commit_date" ]]; then
    echo -e "${red}Не был получен доступ к api.github.com (таймаут 30 сек). Возможны проблемы при установке.${plain}"
	if [ "$hardware" = "keenetic" ]; then
		_gh_ip="$(nslookup api.github.com 1.1.1.1 2>/dev/null | sed -n 's/^Address[ 0-9]*: \([0-9][0-9.]*\.[0-9][0-9.]*\).*/\1/p' | tail -n1)"
		_gh_ip_local="$(nslookup api.github.com 2>/dev/null | sed -n 's/^Address[ 0-9]*: \([0-9][0-9.]*\.[0-9][0-9.]*\).*/\1/p' | tail -n1)"
		if [ -n "$_gh_ip" ] && [ "$_gh_ip" != "$_gh_ip_local" ]; then
			echo "Локальный DNS (${_gh_ip_local:-нет ответа}) расходится с DNS 1.1.1.1 ($_gh_ip) — прописываю ip host api.github.com"
			if ndmc -c "ip host api.github.com $_gh_ip" 2>/dev/null; then
				echo -e "${yellow}zeefeer обновлен (UTC +0): $(z2r_github_commit_date z2r.sh) ${plain}"
			else
				echo -e "${yellow}ndmc не принял ip host — продолжаю без него.${plain}"
			fi
		else
			echo -e "${yellow}IP api.github.com по локальному DNS и 1.1.1.1 совпадают (или 1.1.1.1 не ответил) — ip host не требуется.${plain}"
		fi
	fi
else
    echo -e "${yellow}zeefeer обновлен (UTC +0): $commit_date ${plain}"
 fi
 # raw-установки без version.env: заполняем датой коммита ветки,
 # чтобы шапка меню и панель не показывали пустые версии.
 if type deploy_version_bootstrap >/dev/null 2>&1; then
   deploy_version_bootstrap "$commit_date" || true
 fi
fi

#Выполнение общего для всех ОС кода с ответвлениями под ОС
#Запрос на установку 3x-ui или аналогов для VPS
if [[ "$OSystem" == "VPS" ]] && [ "$Z2R_TUI_MODE" = 0 ] && [ ! $1 ]; then
 get_panel
fi

#Меню и быстрый запуск подбора стратегии
 if [ "$Z2R_TUI_MODE" = 0 ] && [ -d "$ZATOR_ROOT/extra_strats" ] && [ -f "$ZAPRET2_ROOT/config" ]; then
	if [ -z "${1:-}" ] && type z2r_media_offer_jq >/dev/null 2>&1; then
		z2r_media_offer_jq
	fi
	if [ $1 ]; then
		Strats_Tryer $1
	fi
    get_menu
 fi
 
while true; do
 #entware keenetic and merlin preinstal env.
 #Финальный || echo обязателен: при сбое opkg (например, bin.entware.net
 #недоступен) и отсутствии apk цепочка вернёт ненулевой код, и set -e молча
 #убьёт скрипт прямо на этом месте.
 if [ "$hardware" = "keenetic" ]; then
  opkg install coreutils-sort coreutils-nohup grep gzip ipset iptables xtables-addons_legacy 2>/dev/null || apk add coreutils grep gzip ipset iptables xtables-addons_legacy 2>/dev/null || echo -e "${red}Не удалось доустановить Entware-пакеты (coreutils/grep/ipset/iptables): проверьте доступность bin.entware.net или выполните вручную 'opkg install coreutils-sort coreutils-nohup grep gzip ipset iptables xtables-addons_legacy'. Продолжаю установку.${plain}"
  opkg install kmod_ndms 2>/dev/null || apk add kmod_ndms 2>/dev/null || echo -e "${red}Не удалось установить kmod_ndms. Если у вас не keenetic - игнорируйте.${plain}"
  insmod /lib/modules/$(uname -r)/ip_set_bitmap_port.ko || true
 elif [ "$hardware" = "merlin" ]; then
  opkg install coreutils-sort coreutils-nohup grep gzip ipset iptables xtables-addons_legacy 2>/dev/null || apk add coreutils grep gzip ipset iptables xtables-addons_legacy 2>/dev/null || echo -e "${red}Не удалось доустановить пакеты (coreutils/grep/ipset/iptables): проверьте доступность репозитория Entware. Продолжаю установку.${plain}"
 fi
 
 #Проверка наличия каталога opt и его создание при необходиомости (для некоторых роутеров), переход в tmp
 mkdir -p /opt
 cd /tmp
 
 if [ -f "$ZAPRET2_ROOT/config" ]; then
   backup_helper_ask_and_create
 fi
 WEBUI_WAS_RUNNING=0
 webui_status_text 2>/dev/null | grep -q '^running' && WEBUI_WAS_RUNNING=1
 client_scope_config_snapshot

 # Watchdog не трогаем: это переустановка (поднимем в конце — watchdog_ensure_running).
 remove_zapret
 
 #Запрос желаемой версии zapret2
 if [ "${Z2R_OFFLINE:-0}" = "1" ]; then
  echo -e "${yellow}Конфиг будет установлен из локального архива.${plain}"
 else
  echo -e "${yellow}Конфиг обновлен (UTC +0): $(z2r_github_commit_date config.default) ${plain}"
 fi
 zapret2_flavor_prompt
 version_select
 
 #Скачивание, распаковка архива zapret2 и его удаление
 zapret_get || echo -e "${red}Не удалось скачать или распаковать zapret2 (сеть?). Продолжаю; поставить zapret2 можно позже из меню (п.5 -> п.6).${plain}"
 
 # Создаём папки и забираем файлы папок lists, fake, extra_strats, копируем конфиг, скрипты для войсов DS, WA, TG
  # Повторная установка (смена версии zapret2): zator-контент уже развёрнут и
  # от версии запрета не зависит — существующие файлы не перекачиваем
  # (добирается только отсутствующее, напр. config.default в свежем
  # $ZAPRET2_ROOT). Обновление контента — отдельный путь: меню 5 -> 7.
  if [ -d "$ZATOR_ROOT/lua" ] && [ -d "$ZATOR_ROOT/extra_strats" ]; then
    Z2R_GET_REPO_SKIP_EXISTING=1
  else
    Z2R_GET_REPO_SKIP_EXISTING=0
  fi
  get_repo || echo -e "${red}Часть файлов zator не скачана (сеть?). Продолжаю с имеющимися; недостающее доберётся при обновлении (п.5).${plain}"
  unset Z2R_GET_REPO_SKIP_EXISTING
  client_scope_config_restore
  if [ ! -s "$ORCH_LUA_LOCKED" ]; then
   echo "Повторная попытка загрузки locked.lua..."
   if locked_lua_update_from_repo; then
     echo -e "${green}Повторная загрузка locked.lua успешна.${plain}"
   else
     echo -e "${red}Повторная загрузка locked.lua не удалась.${plain}"
   fi
 fi
 
 # Web-панель: при наличии — обновление, при отсутствии — установка
 if [ -d "$WEBUI_ROOT" ]; then
   read -re -p $'\033[33mWeb-панель управления уже установлена. Обновить её файлы из репозитория? 1 - Да, Enter - нет\033[0m\n' webui_answer || webui_answer=""
   case "$webui_answer" in
     "1")
       webui_install || echo -e "${yellow}Обновление Web-панели не удалось — продолжаю со старыми файлами.${plain}"
     ;;
     *)
       echo "Пропуск обновления Web-панели (текущие файлы не тронуты)"
     ;;
   esac
 else
   read -re -p $'\033[33mУстановить Web-панель управления (~3МБ места)? 1 - Да, Enter - нет\033[0m\n' webui_answer || webui_answer=""
   case "$webui_answer" in
     "1")
       webui_install || echo -e "${yellow}Установка Web-панели не удалась — продолжаю без неё.${plain}"
     ;;
     *)
       echo "Пропуск установки Web-панели"
     ;;
   esac
 fi
 
 if [ "$WEBUI_WAS_RUNNING" = "1" ]; then
   webui_start_service >/dev/null 2>&1 || true
 fi
 
 #Для Keenetic и merlin
 if [[ "$OSystem" == "entware" ]]; then
  entware_fixes || echo -e "${yellow}entware_fixes: часть вспомогательных файлов не скачана (сеть?) — продолжаю.${plain}"
  # На Keenetic прописываем IFACE_WAN по default route до запуска install_easy.sh.
  config_keenetic_set_wan_iface_all
 fi

 if [[ "$OSystem" == "WRT" ]]; then
  wrt_fixes || true
 fi
 
 profile_apply_all "$ZAPRET2_ROOT/config.default" || echo -e "${yellow}Не удалось применить сохранённые локи профилей — продолжаю.${plain}"

 # Кастомные пользовательские стратегии переживают установку/обновление:
 # свежий config.default не несёт их, инжектим из TSV до создания живого config.
 if type custom_strategies_apply_file >/dev/null 2>&1; then
  custom_strategies_apply_file "$ZAPRET2_ROOT/config.default" \
    || echo -e "${yellow}Кастомные стратегии не применились — продолжаю без них.${plain}"
 fi
 # Пользовательские блобы (custom_blobs.tsv + файлы custom_blob/) — тоже переживают.
 if type custom_blobs_apply_file >/dev/null 2>&1; then
  custom_blobs_apply_file "$ZAPRET2_ROOT/config.default" \
    || echo -e "${yellow}Пользовательские блобы не применились — продолжаю без них.${plain}"
 fi
 # Выбор блобов (maxru + слоты z2r_prof_N) из blob_files.tsv — тоже переживает.
 if type blob_files_apply >/dev/null 2>&1; then
  blob_files_apply "$ZAPRET2_ROOT/config.default" || true
 fi
 if type blob_vers_apply_file >/dev/null 2>&1; then
   blob_vers_apply_file "$ZAPRET2_ROOT/config.default" || true
 fi

 #Для x-wrt
 if [[ "$release" == "x-wrt" ]]; then
 	sed -i 's/kmod-nft-nat kmod-nft-offload/kmod-nft-nat/' "$ZAPRET2_ROOT/common/installer.sh" 2>/dev/null || true
 fi

 #Запуск установочных скриптов и перезагрузка
 if [ "$hardware" = "keenetic" ]; then
 	 ensure_keenetic_policy_config "$ZAPRET2_ROOT/config.default" || true
 fi
 patch_installer_zapret
 install_zapret_reboot
 unpatch_installer_zapret
 # Обновление = переустановка: watchdog пережил её (см. remove_zapret выше);
 # если демон самоостановился в паузу без init-скрипта — поднимаем.
 watchdog_ensure_running || true
 get_menu
done
