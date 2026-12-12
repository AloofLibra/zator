# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# UI helpers

pause_enter() {
  read -re -p "Enter для продолжения" _ || true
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
