# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# UI helpers

# --- Человекочитаемые числа (общие для CLI и WebUI-текстов) ------------------
# awk-based, без bc; пустой/мусорный вход -> исходная строка как есть.
# Числа с разрядами: 2097152 -> «2 097 152».
ui_num_group() {
  printf '%s' "${1:-}" | awk '
    { n = $0
      if (n !~ /^-?[0-9]+$/) { print n; exit }
      sign = (n ~ /^-/) ? "-" : ""; sub(/^-/, "", n)
      out = ""
      while (length(n) > 3) { out = " " substr(n, length(n) - 2, 3) out; n = substr(n, 1, length(n) - 3) }
      print sign n out }'
}

# Байты: <1024 -> «N байт»; <1МБ -> «N КБ»; дальше одна десятичная («2 МБ»).
ui_bytes_human() {
  awk -v n="${1:-0}" 'BEGIN {
    if (n !~ /^[0-9]+$/) { print (n == "" ? "0 байт" : n " байт"); exit }
    if (n < 1024) printf "%d байт", n
    else if (n < 1048576) { v = n / 1024; s = sprintf("%.1f", v); sub(/\.0$/, "", s); printf "%s КБ", s }
    else if (n < 1073741824) { v = n / 1048576; s = sprintf("%.1f", v); sub(/\.0$/, "", s); printf "%s МБ", s }
    else { v = n / 1073741824; s = sprintf("%.1f", v); sub(/\.0$/, "", s); printf "%s ГБ", s } }'
}

# Секунды: <10 -> одна десятичная; дальше целые; минуты/часы крупнее.
ui_seconds_human() {
  awk -v n="${1:-0}" 'BEGIN {
    if (n !~ /^[0-9]+(\.[0-9]+)?$/) { print n " с"; exit }
    if (n < 10) { s = sprintf("%.1f", n); sub(/\.0$/, "", s); printf "%s с", s }
    else if (n < 60) printf "%d с", n
    else if (n < 3600) printf "%.1f мин", n / 60
    else printf "%.1f ч", n / 3600 }'
}

# Битрейт: 90534 -> «90.5 кбит/с», 18120078 -> «18.1 Мбит/с».
ui_bitrate_human() {
  awk -v n="${1:-0}" 'BEGIN {
    if (n !~ /^[0-9]+(\.[0-9]+)?$/) { print n " бит/с"; exit }
    if (n < 1000) printf "%d бит/с", n
    else if (n < 1000000) { v = n / 1000; s = sprintf("%.1f", v); sub(/\.0$/, "", s); printf "%s кбит/с", s }
    else { v = n / 1000000; s = sprintf("%.1f", v); sub(/\.0$/, "", s); printf "%s Мбит/с", s } }'
}

pause_enter() {
  read -re -p "Enter для продолжения" _ || true
}

# Новогодняя диагностика — только заставка, она не трогает nfqws2 и конфиг.
ui_new_year() {
  [[ ${Z2R_NEW_YEAR_SHOWN:-0} == 0 ]] || return 0
  Z2R_NEW_YEAR_SHOWN=1
  [[ -t 0 && -t 1 && -n ${TERM:-} && $TERM != dumb ]] || return 0
  case $(date +%F) in
    2026-12-31|2027-01-0[1-7]) ;;
    *) return 0 ;;
  esac

  local size rows cols roll scene=tree i early_enter=0
  size=$(stty size 2>/dev/null) || return 0
  read -r rows cols <<< "$size"
  (( rows >= 20 && cols >= 35 )) || return 0
  if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
    tui_session_resume || return 0
  fi
  printf '\e[H\e[2J'

  # 32700 кратно 100: без смещения от остатка RANDOM % 100.
  while :; do
    roll=$RANDOM
    (( roll < 32700 )) && break
  done
  case $((roll % 100)) in
    0) scene=ricardo ;;
    1) scene=skeleton ;;
  esac

  # Bash read поддерживает доли секунды независимо от сборки BusyBox sleep.
  printf 'Проверка состояния nfqws2… '
  if _ui_new_year_wait_enter 0.22; then early_enter=1; fi
  printf '\e[32mOK\e[0m\nПроверка новогоднего настроения… '
  if (( ! early_enter )) && _ui_new_year_wait_enter 0.28; then early_enter=1; fi
  printf '\e[31mFAILED\e[0m\nОбнаружено критическое отсутствие праздника.\n'
  if (( ! early_enter )) && _ui_new_year_wait_enter 0.22; then early_enter=1; fi
  printf 'Применение стратегии обхода…\n'
  if (( ! early_enter )) && _ui_new_year_wait_enter 0.22; then early_enter=1; fi
  printf '\n\e[36m%s\e[0m\n\n\e[1;33m🎄 С Новым 2027 годом!\e[0m\n' '--lua-desync=dedmoroz:repeats=2027'
  printf 'Enter — в главное меню\n'
  if (( ! early_enter )) && { [[ $scene == tree ]] || ! _ui_new_year_clip "$scene" "$rows" "$cols"; }; then
    printf '\n'
    for ((i=0; ; i++)); do
      (( i == 0 )) || printf '\e[9A'
      _ui_new_year_tree_frame "$((i % 16))"
      if _ui_new_year_wait_enter; then break; fi
    done
  fi
  # TUI уже открыл свой экран и восстановит терминал штатными ловушками.
  if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then printf '\e[H\e[2J'; fi
}

# Таймаут задаёт темп кадров; обычные клавиши не закрывают заставку.
_ui_new_year_wait_enter() {
  local key
  if IFS= read -rsn 1 -t "${1:-0.09}" key; then
    [[ -z $key || $key == $'\r' ]]
  else
    # EOF при отключении терминала — не оставляем бесконечный цикл без ввода.
    [[ $? == 1 ]]
  fi
}

_ui_new_year_tree_frame() {
  local frame="$1" row left right line art
  local gold=$'\e[93m' green=$'\e[32m' reset=$'\e[0m'
  local pink=$'\e[95m' blue=$'\e[96m' output=''
  local -a sprite=('       ^       ' '      /#\      ' '     /o+@\     ' '    /+o+@+\    ' '   /_@_o_+_\   '
                   '    /o+@+o\    ' '   /+o+@+o+\   ' '  /_@_o_+_@_\  ' '      |#|      ')
  (( frame / 2 % 2 == 0 )) || { pink=$'\e[96m'; blue=$'\e[95m'; }
  for ((row=0; row<9; row++)); do
    line=${sprite[row]}
    line=${line//^/${gold}*${green}}
    line=${line//o/${pink}o${green}}
    line=${line//@/${blue}o${green}}
    line=${line//#/${gold}#${green}}
    printf -v art '\r\e[2K\e[11G%s%s%s' "$green" "$line" "$reset"
    # Координаты снежинок сдвигаются вниз от кадра к кадру.
    left=$(((row - frame + 18) % 9)); right=$(((row - frame / 2 + 9) % 9))
    if (( left % 2 == 0 )); then
      printf -v art '%s\e[%dG\e[37m*\e[0m' "$art" "$((2 + (left * 3 + frame / 3) % 8))"
    fi
    if (( right % 2 == 1 )); then
      printf -v art '%s\e[%dG\e[36m.\e[0m' "$art" "$((26 + (right * 3 + frame / 4) % 8))"
    fi
    output+="$art"$'\r\n'
  done
  printf '%s' "$output"
}

# Короткие фрагменты уже переведены в кадры: SSH не скачивает и не декодирует видео.
_ui_new_year_clip() {
  local asset="${BASH_SOURCE[0]%/*}/new_year_clips.sh"
  local LC_ALL=C scene="$1" rows=13 cols=48 glyph frame i y x offset key last output
  local loop_start=0
  local alphabet=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/
  local -a palette clip rendered=()
  local -A inks=()
  [ -r "$asset" ] && source "$asset" && _ui_new_year_clip_data "$scene" || return 1
  if (( $2 < 24 || $3 < 50 )); then rows=9; cols=32; fi
  for ((i=0; i<64; i++)); do
    printf -v glyph '\e[38;5;%d;48;5;%dm' "${palette[i / 8]}" "${palette[i % 8]}"
    inks[${alphabet:i:1}]=$glyph
  done
  case $scene in
    ricardo) printf '    Рикардо Милос вышел на танцпол!\n' ;;
    skeleton) printf '    Скелет вышел на танцпол!\n' ;;
  esac
  i=0
  for frame in "${clip[@]}"; do
    output=''
    if (( i++ > 0 )); then printf -v output '\e[%dA' "$rows"; fi
    for ((y=0; y<rows; y++)); do
      output+=$'\r\e[2K\e[2G'
      last=''
      for ((x=0; x<cols; x++)); do
        offset=$((y * 13 / rows * 48 + x * 48 / cols))
        key=${frame:offset:1}
        if [[ $key != "$last" ]]; then output+=${inks[$key]}; last=$key; fi
        output+='▀'
      done
      output+=$'\e[0m\r\n'
    done
    printf '%s' "$output"
    # Вступление рисуем один раз; в кэш попадают только кадры цикла.
    if (( i > loop_start )); then rendered+=("${output#*$'\r'}"); fi
    if _ui_new_year_wait_enter; then return 0; fi
  done
  # Повторно используем готовый ANSI, не декодируя каждый цикл на роутере.
  while :; do
    for output in "${rendered[@]}"; do
      printf '\e[%dA\r%s' "$rows" "$output"
      if _ui_new_year_wait_enter; then return 0; fi
    done
  done
}

submenu_item() {
  local key="$1"
  local state="${4:-auto}"
  local suffix="${3:-}"
  local indent=""
  local clean_key="${key//$'\t'/}"
  clean_key="${clean_key//\\t/}"
  [ "${SUBMENU_ITEM_INDENT:-0}" = 1 ] && indent=$'\t'
  local key_display="${indent}${clean_key}."
  if [ "$clean_key" = "0" ]; then
    echo -e "${Fyellow}${key_display}${plain} ${Fyellow}$2${plain} ${suffix}"
  elif [ "$state" = "0" ]; then
    echo -e "${Fcyan}${key_display}${plain} ${red}$2${plain} ${red}${suffix}${plain}"
  else
    echo -e "${Fcyan}${key_display}${plain} ${green}$2${plain} ${suffix}"
  fi
}

# В классике — тот же запрос; TUI показывает две кнопки и безопасный фокус.
ui_delete_confirm() {
  local question="$1"
  if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
    # Ответ уже получен в модальном окне главного меню.
    del_confirm=${TUI_DELETE_CHOICE:-0}
    TUI_DELETE_CHOICE=''
  else
    read -re -p $'\033[33m'"$question"$' Введите 5 - подтвердить удаление, 0 - отмена: \033[0m' del_confirm || del_confirm=""
  fi
}

# Один и тот же вывод пунктов и один dispatcher для двух интерфейсов.
# Функция отрисовки только читает вычисленное вызывающим меню состояние.
ui_menu_read() {
  local menu_title="$1" menu_render="$2" previous="${3:-}"
  if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
    tui_select "$menu_title" "$("$menu_render")" '' "$previous" '' '' '' "${5:-}" || TUI_ANSWER=0
    MENU_ANSWER=$TUI_ANSWER
  else
    "$menu_render"
    read -re -p "${4-Ваш выбор: }" MENU_ANSWER || MENU_ANSWER=''
  fi
}

# Пункт подменю с нейтральным текстом и значением «Сейчас:» цветом статуса:
# $1=ключ, $2=текст пункта, $3=значение (пусто — пункт без статуса), $4=статус
# (green|red|yellow).
submenu_status_item() {
  local key="$1" text="$2" value="$3" status="${4:-yellow}"
  local color="$yellow"
  case "$status" in
    green) color="$green" ;;
    red) color="$red" ;;
  esac
  if [ "$key" = "0" ]; then
    echo -e "${Fyellow}${key}.${plain} ${Fyellow}${text}${plain} ${value}"
  elif [ -z "$value" ]; then
    echo -e "${Fcyan}${key}.${plain} ${text}"
  else
    echo -e "${Fcyan}${key}.${plain} ${text} ${yellow}Сейчас: ${color}${value}${plain}"
  fi
}

# Как submenu_status_item, но value раскрашивает вызывающий (составные
# строки: каждая часть своим цветом — блоб по переопределению, SNI-часть
# по пину/пулу, теги-ярлыки). text тоже можно красить (напр. [tag] зелёным).
submenu_status_item_raw() {
  local key="$1" text="$2" value="$3"
  if [ -z "$value" ]; then
    echo -e "${Fcyan}${key}.${plain} ${text}"
  else
    echo -e "${Fcyan}${key}.${plain} ${text} ${yellow}Сейчас: ${value}${plain}"
  fi
}

# Совместимость со старым кодом меню
exit_to_menu() {
  pause_enter
}

# Печать стандартного сообщения о неверном вводе меню + короткая пауза.
ui_invalid_input() {
  echo -e "${yellow}Неверный ввод.${plain}"
  sleep 1
}

# Проверка: $1 — целое число в диапазоне [$2..$3]. Возвращает 0 (да) / 1 (нет).
# Заменяет связку «grep -Eq '^[0-9]+$' + сравнение -ge/-le» во всех меню.
ui_is_number_in_range() {
  printf '%s' "$1" | grep -Eq '^[0-9]+$' || return 1
  [ "$1" -ge "$2" ] 2>/dev/null && [ "$1" -le "$3" ] 2>/dev/null
}
