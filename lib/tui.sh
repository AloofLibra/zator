# GPL-3.0; см. LICENSE. Нативное представление существующих меню Zator.

# Один интерактивный писатель TUI на установку. Существующие блокировки
# Orchestra по-прежнему защищают TSV от CLI, CGI и фоновых операций.
tui_lock() {
  local lock="$ZATOR_ROOT/.tui-lock" owner pid
  if ! mkdir "$lock" 2>/dev/null; then
    for owner in "$lock"/owner.*; do
      [[ -f $owner ]] || continue
      pid=${owner##*.}
      if [[ $pid =~ ^[1-9][0-9]*$ && ! -d /proc/$pid ]] && rm "$owner" 2>/dev/null; then
        rmdir "$lock" 2>/dev/null || true
      fi
    done
    mkdir "$lock" 2>/dev/null || return 1
  fi
  TUI_SESSION_LOCK=$lock
  TUI_SESSION_PID=$BASHPID
  trap 'tui_unlock' EXIT
  : > "$lock/owner.$$"
}

tui_unlock() {
  [[ -n ${TUI_SESSION_LOCK:-} && ${TUI_SESSION_PID:-} == "$BASHPID" ]] || return 0
  rm -f -- "$TUI_SESSION_LOCK/owner.$$"
  rmdir "$TUI_SESSION_LOCK" 2>/dev/null || true
  TUI_SESSION_LOCK=''
}

tui_ensure_stty() {
  command -v stty >/dev/null 2>&1 && return 0
  printf '%s\n' 'TUI: stty не найден. Пытаюсь установить пакет.' >&2
  if command -v apk >/dev/null 2>&1; then
    apk -U add coreutils-stty >&2 || return 1
  elif command -v opkg >/dev/null 2>&1; then
    opkg install coreutils-stty >/dev/null 2>&1 || {
      opkg update >&2 && opkg install coreutils-stty >&2
    } || return 1
  elif command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update >&2 || return 1
    DEBIAN_FRONTEND=noninteractive apt-get install -y coreutils >&2 || return 1
  else
    printf '%s\n' 'TUI: не найден пакетный менеджер apk/opkg/apt-get; установите stty вручную.' >&2
    return 1
  fi
  command -v stty >/dev/null 2>&1 || {
    printf '%s\n' 'TUI: после установки команда stty не найдена в PATH.' >&2
    return 1
  }
}

tui_can_start() {
  [[ -t 0 && -t 1 && -n ${TERM:-} && $TERM != dumb ]] &&
    command -v stty >/dev/null 2>&1
}

tui_size() {
  local size
  size=$(stty size 2>/dev/null) || return 1
  read -r tui_rows tui_cols <<< "$size"
  [[ $tui_rows =~ ^[1-9][0-9]{0,3}$ && $tui_cols =~ ^[1-9][0-9]{0,3}$ ]]
}

tui_mouse_mode() {
  if [[ ${TUI_MOUSE:-${Z2R_TUI_MOUSE:-1}} != 0 ]]; then
    printf '\e[?1000h\e[?1006h'
  else
    printf '\e[?1006l\e[?1000l'
  fi
}

tui_restore() {
  [[ ${tui_active:-0} == 1 ]] || return 0
  tui_active=0
  tui_console_epoch=$((${tui_console_epoch:-0}+1))
  printf '\e[?1006l\e[?1000l\e[0m\e[?7h\e[?25h\e[?1049l'
  stty "$tui_saved" 2>/dev/null || true
  trap - INT TERM HUP WINCH
}

tui_session_signal() {
  if [[ ${tui_selecting:-0} == 1 ]]; then tui_signal=$1; else exit "$1"; fi
}

tui_session_resume() {
  [[ ${tui_active:-0} == 0 ]] || return 0
  tui_can_start || return 1
  tui_saved=$(stty -g 2>/dev/null) && tui_size || return 1
  tui_signal=0 tui_resize=0
  trap 'tui_restore; tui_unlock' EXIT
  # Во время read сначала даём Bash восстановить состояние ввода.
  trap 'tui_session_signal 130' INT
  trap 'tui_session_signal 143' TERM
  trap 'tui_session_signal 129' HUP
  trap 'tui_resize=1' WINCH
  tui_active=1
  stty -echo -icanon min 1 time 0 2>/dev/null || { tui_restore; return 1; }
  tui_previous=()
  printf '\e[?1049h\e[?25l\e[?7l\e[2J'
  tui_mouse_mode
}

# Терминальные строки не являются разметкой. Разрешены ASCII и кириллица
# шириной в одну ячейку, даже если на роутере нет UTF-8 locale.
tui_clean() {
  local LC_ALL=C tui_src="$1" tui_match
  local tui_csi=$'\e''\[[0-?]*[ -/]*[@-~]'
  local tui_pair=$'^[\320\321][\200-\277]'
  local tui_plain=$'^([ -~]|[\320\321][\200-\277])*$'
  tui_src=${tui_src//—/-}; tui_src=${tui_src//–/-}; tui_src=${tui_src//…/...}
  tui_src=${tui_src//→/->}; tui_src=${tui_src//⬆/!}; tui_src=${tui_src//·/|}
  tui_src=${tui_src//«/\"}; tui_src=${tui_src//»/\"}
  while [[ $tui_src =~ $tui_csi ]]; do
    tui_match=${BASH_REMATCH[0]}
    tui_src=${tui_src/"$tui_match"/}
  done
  if [[ $tui_src =~ $tui_plain ]]; then tui_cleaned=$tui_src; return; fi
  tui_cleaned=''
  while [[ -n $tui_src ]]; do
    if [[ $tui_src =~ ^[\ -~]+ ]]; then
      tui_match=${BASH_REMATCH[0]}
      tui_cleaned+=$tui_match
      tui_src=${tui_src:${#tui_match}}
    elif [[ $tui_src =~ $tui_pair ]]; then
      tui_cleaned+=${tui_src:0:2}
      tui_src=${tui_src:2}
    else
      case ${tui_src:0:1} in $'\t') tui_cleaned+=' ' ;; *) tui_cleaned+='?' ;; esac
      tui_src=${tui_src:1}
    fi
  done
}

tui_cell() {
  local s="$1" width="$2" n=0 padding
  tui_cell_rest=''
  if [[ ${#tui_utf8} == 1 ]]; then
    n=${#s}
    if (( n > width )); then
      tui_cell_rest=${s:width}
      s=${s:0:width}
      n=$width
    fi
  else
    local LC_ALL=C lead=${s//[^$'\320\321']/} i=0
    n=$((${#s} - ${#lead}))
    if (( n > width )); then
      n=0
      while (( n < width )); do
        case ${s:i:1} in $'\320'|$'\321') i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        n=$((n + 1))
      done
      tui_cell_rest=${s:i}
      s=${s:0:i}
    fi
  fi
  printf -v padding '%*s' "$((width - n))" ''
  tui_cell_text=$s$padding
}

tui_hitbox() {
  tui_hits+=("$1 $2 $3 $4 $5") # x1 y1 x2 y2 действие (индекс или back)
}

# Общая тема для меню, диалогов и просмотрщиков. На 16 цветах оставляем
# фон терминала: жирный номер и маркер работают и на светлой теме.
tui_theme() {
  [[ -z ${NO_COLOR+x} ]] || return 0
  tui_accent=$'\e[1;34m' tui_muted=$'\e[2m' tui_border=$'\e[2m'
  tui_good=$'\e[32m' tui_warn=$'\e[33m' tui_bad=$'\e[31m'
  case ${COLORTERM:-}:$TERM in
    truecolor:*|24bit:*)
      tui_accent=$'\e[1;38;2;159;142;229m' tui_border=$'\e[38;2;100;103;125m'
      tui_selected=$'\e[38;2;244;239;255;48;2;54;46;85m' ;;
    *:*256color*)
      tui_accent=$'\e[1;38;5;141m' tui_border=$'\e[38;5;243m'
      tui_selected=$'\e[38;5;255;48;5;60m' ;;
  esac
}

tui_tone() {
  case ${1,,} in
    *неизвест*|*Неизвест*|*'не включ'*|*отключ*|*Отключ*|*выключ*|*Выключ*|*недоступ*|*Недоступ*) tui_ink=$tui_muted ;;
    *'ошиб'*|*'удалить'*|*'удаление'*) tui_ink=$tui_bad ;;
    *'останов'*|*'обновление'*) tui_ink=$tui_warn ;;
    *включ*|*Включ*|*запущ*|*Запущ*) tui_ink=$tui_good ;;
    *) tui_ink=$tui_muted ;;
  esac
}

# Убираем из строки демо/подсказки, но держим оригинал для i и поиска.
_TUI_MENU_ROW_RE='^[[:space:]]*([0-9]+)([.)][[:space:]]+|[[:space:]]+-[[:space:]]+)'

tui_item_parts() {
  local idx=$1 id=${tui_ids[$1]} text=${tui_labels[$1]}
  if [[ ${tui_parts_source[idx]+x} && ${tui_parts_source[idx]} == "$text" ]]; then
    tui_item=${tui_parts_item[idx]} tui_chip=${tui_parts_chip[idx]} tui_arrow=${tui_parts_arrow[idx]}
    return
  fi
  tui_parse_item "$id" "$text"
  tui_parts_source[idx]=$text tui_parts_item[idx]=$tui_item tui_parts_chip[idx]=$tui_chip tui_parts_arrow[idx]=$tui_arrow
}

tui_parse_item() {
  local id=$1 text=$2
  tui_item='' tui_chip='' tui_arrow=''
  [[ -n $id && -z $tui_reader ]] || { tui_item=$text; return; }
  if [[ $text =~ $_TUI_MENU_ROW_RE ]]; then
    text=${text:${#BASH_REMATCH[0]}}
  fi
  tui_item=$text
  if [[ $text == *'Сейчас: '* ]]; then
    tui_item=${text%%Сейчас: *}; tui_chip=${text##*Сейчас: }
    tui_chip=${tui_chip#[}; tui_chip=${tui_chip%]}
  fi
  # В главном меню только исключения из общего правила, без копии меню.
  if (( tui_dashboard )); then
    case $id in
      1) tui_item=${text%%. Текущие:*} ;;
      2|4) tui_item=${text%%,*} ;;
      8|23) tui_item=${tui_item%%: *} ;;
      9|11) tui_item=${tui_item%%. *} ;;
      666) tui_item=${text%% \(ошибок:*}; tui_chip=${text#"$tui_item"}; tui_chip=${tui_chip# \(}; tui_chip=${tui_chip%\)} ;;
      777|999) tui_item=${tui_item%% \(*}; tui_item=${tui_item%%. *} ;;
    esac
    case $id in
      1|5|6|9|11|14|15|16|19|20|21) tui_arrow=$tui_chevron ;;
      *) tui_arrow='' ;;
    esac
  fi
  if (( tui_dashboard )); then
    tui_item=${tui_item%% \(*}
    if (( tui_cols < 60 )); then
      case $id in
        1) tui_item='Стратегии профилей' ;;
        3) tui_item='blockcheck2 и отчёт SUMMARY' ;;
        9) tui_item='Firewall: nftables / iptables' ;;
        10) tui_item='Обход UDP 1026-65531' ;;
        11) tui_item='Аппаратное ускорение zapret2' ;;
        666) tui_item='Журнал ошибок nfqws2' ;;
      esac
    fi
  fi
  if [[ $tui_concept == domains ]]; then
    case $id in
      3|4|5|6|7|8)
        tui_item=${tui_item%% \(*}
        if [[ $id == 5 || $id == 6 ]]; then tui_item=${tui_item% TCP_RKN_domains_by_substring}; fi
        ;;
    esac
  fi
  tui_item=${tui_item% }; tui_item=${tui_item%.}
}

# Оборачиваем по пробелам, а длинные неразрывные фрагменты режем по ячейкам.
tui_wrap() {
  local text="$1" width=$2 chunk word
  tui_lines=()
  while [[ -n $text ]]; do
    tui_cell "$text" "$width"
    chunk=$tui_cell_text
    if [[ -n $tui_cell_rest && $tui_cell_rest != ' '* && $chunk == *' '* && $chunk != *' ' ]]; then
      word=${chunk##* }; chunk=${chunk% *}; tui_cell_rest="$word$tui_cell_rest"
    fi
    tui_lines+=("$chunk")
    text=${tui_cell_rest# }
  done
}

tui_bar() {
  local used=$(( $1 * 8 / 100 )) a b
  (( used <= 8 )) || used=8
  printf -v a '%*s' "$used" ''
  printf -v b '%*s' "$((8 - used))" ''
  tui_bar_text="${a// /$tui_fill}${b// /$tui_h}"
}

# Четыре экрана пилота. Геометрия элементов и hitbox используют одну сетку.
tui_mocha() {
  [[ ! ${NO_COLOR+x} ]] || return 0
  case ${COLORTERM:-}:$TERM in
    truecolor:*|24bit:*)
      tui_base=$'\e[38;2;205;214;244;48;2;17;17;27m'
      tui_panel=$'\e[38;2;205;214;244;48;2;24;24;37m'
      tui_surface=$'\e[48;2;49;50;68m' tui_selected=$'\e[48;2;54;48;79m'
      tui_border=$'\e[38;2;69;71;90m' tui_accent=$'\e[38;2;203;166;247m'
      tui_accent_bg=$'\e[48;2;203;166;247m' tui_dark=$'\e[38;2;17;17;27m'
      tui_muted=$'\e[38;2;147;153;178m' tui_good=$'\e[38;2;166;227;161m'
      tui_warn=$'\e[38;2;249;226;175m' tui_bad=$'\e[38;2;243;139;168m' tui_info_ink=$'\e[38;2;137;180;250m' ;;
    *:*256color*)
      tui_base=$'\e[38;5;189;48;5;233m' tui_panel=$'\e[38;5;189;48;5;234m'
      tui_surface=$'\e[48;5;236m' tui_selected=$'\e[48;5;237m'
      tui_border=$'\e[38;5;239m' tui_accent=$'\e[38;5;183m'
      tui_accent_bg=$'\e[48;5;183m' tui_dark=$'\e[38;5;233m' tui_muted=$'\e[38;5;246m'
      tui_good=$'\e[38;5;151m' tui_warn=$'\e[38;5;223m' tui_bad=$'\e[38;5;211m' tui_info_ink=$'\e[38;5;111m' ;;
  esac
}

# Добавить участок строки поверх уже нарисованной основы.
tui_place() {
  local position
  printf -v position '\e[%dG' "$2"
  frame[$1]+=$position$3
}

tui_box() {
  local x=$1 y=$2 w=$3 h=$4 title=$5 fill=$6 rail=$tui_border rule label dash n
  [[ -z ${7:-} ]] || rail=$7
  if [[ -z $title ]]; then label=''; else tui_cell " $title " "$((w-3))"; label=${tui_cell_text%"${tui_cell_text##*[! ]}"}; label+=' '; fi
  # Заголовок может быть UTF-8 даже в C locale. Отступ остаётся фиксированным.
  if [[ -n $label ]]; then
    local LC_ALL=C lead=${label//[^$'\320\321']/}
    n=$((${#label}-${#lead}))
  else n=0; fi
  printf -v rule '%*s' "$((w-2))" ''
  printf -v dash '%*s' "$((w-2-n))" ''
  tui_place "$y" "$x" "${tui_reset}${tui_panel}${fill}${rail}${tui_tl}${tui_accent}${label}${rail}${dash// /$tui_h}${tui_tr}"
  for ((n=y+1; n<y+h-1; n++)); do
    tui_place "$n" "$x" "${tui_reset}${tui_panel}${fill}${rail}${tui_v}${rule}${tui_v}"
  done
  tui_place "$((y+h-1))" "$x" "${tui_reset}${tui_panel}${fill}${rail}${tui_bl}${rule// /$tui_h}${tui_br}"
}

tui_label() {
  tui_cell "$4" "$3"
  tui_place "$1" "$2" "${tui_reset}${tui_panel}${5:-}${6:-}${tui_cell_text}"
}

tui_scroll_to_index() {
  (( tui_index >= tui_offset )) || tui_offset=$tui_index
  (( tui_index < tui_offset+tui_window )) || tui_offset=$((tui_index-tui_window+1))
  (( tui_offset <= tui_count-tui_window )) || tui_offset=$((tui_count-tui_window))
  (( tui_offset >= 0 )) || tui_offset=0
}

# Макет доменов: одна панель, спокойные разделители, без второй колонки.
# Номера и обработчики берём из того же списка, что и в классическом меню.
tui_domains_view() {
  local w=$((tui_cols-3)) bottom=$((tui_rows-1)) row=5 idx id label ink bg mark rule extra=0
  local tui_item tui_chip tui_arrow title='Главное меню / Управление доменами' dot='·' arrows='↑↓'
  if (( w < 44 )); then title='Управление доменами'; fi
  if [[ $tui_pointer == '>' ]]; then dot='/'; arrows='^v'; fi
  printf -v rule '%*s' "$((w-2))" ''
  rule=${rule// /$tui_h}
  tui_label 2 2 7 ' ZATOR ' "$tui_accent_bg" "${tui_accent_bg:+$tui_dark}$tui_bold"
  tui_place 2 10 "${tui_reset}${tui_base}"
  tui_cell "$title" "$((w-8))"; tui_place 2 10 "$tui_cell_text"
  tui_place 3 2 "${tui_reset}${tui_base}${tui_border}${tui_h}${rule}${tui_h}"
  # На 80×24 все группы и «Назад» помещаются вместе с разделителями.
  if (( tui_count + 5 <= bottom - 5 )); then extra=1; fi
  tui_window=$((bottom-5))
  tui_scroll_to_index
  if (( extra )); then bottom=$((tui_count+10)); fi
  tui_box 2 4 "$w" "$((bottom-3))" '' '' "$tui_accent"
  for ((idx=tui_offset; idx<tui_count && row<bottom; idx++)); do
    id=${tui_ids[idx]}
    label=${tui_labels[idx]}
    if [[ -z $id || $id == 0 ]] && (( extra && idx > 0 )); then
      tui_place "$row" 3 "${tui_reset}${tui_panel}${tui_border}${rule}"
      row=$((row+1))
    fi
    if [[ -z $id ]]; then
      case $label in
        'Исключения (netrogat.txt):') label='Исключения' ;;
        'TCP_Custom (RKN-обработка):') label="TCP_Custom $dot RKN-обработка" ;;
        'TCP_RKN_domains_by_substring (строки):') label="TCP_Custom $dot Подстроки" ;;
        'Исключения по подстрокам (netrogat_substrings.txt):') label='Исключения по подстрокам' ;;
      esac
      tui_label "$row" 4 "$((w-4))" "$label" '' "$tui_bold$tui_accent"
      if (( extra )) && [[ $label == Исключения ]]; then
        row=$((row+1)); tui_label "$row" 4 "$((w-4))" netrogat.txt '' "$tui_muted"
      fi
    else
      tui_item_parts "$idx"
      case $id in
        2|4) tui_item='Просмотр / удаление доменов' ;;
        5) tui_item='Добавить строку' ;;
        6) tui_item='Просмотр / удаление строк' ;;
        7) tui_item='Добавить подстроку в исключения' ;;
        8) tui_item='Просмотр / удаление подстрок' ;;
      esac
      bg=''; mark=' '; ink=$tui_accent
      if (( idx == tui_index )); then bg=$tui_selected; mark=$tui_pointer; fi
      if [[ $id == 0 ]]; then ink=$tui_muted; fi
      tui_label "$row" 4 "$((w-4))" "$mark $id  $tui_item" "$bg" ""
      tui_place "$row" 4 "${tui_reset}${tui_panel}${bg}${ink}$mark $id"
      tui_hitbox 4 "$row" "$((w-1))" "$row" "$idx"
    fi
    row=$((row+1))
  done
  if (( tui_search )) || [[ -n $tui_digits ]]; then
    label="Номер: $tui_digits"; if (( tui_search )); then label="/  $tui_query"; fi
    tui_label "$tui_rows" 2 "$w" " $label" "$tui_surface" "$tui_accent"
  else
    tui_label "$tui_rows" 2 "$w" '' "$tui_surface"
    tui_place "$tui_rows" 3 "${tui_reset}${tui_panel}${tui_surface}${tui_muted}${arrows} Выбор"
    tui_label "$tui_rows" "$((w/4+4))" 13 'Enter Открыть' "$tui_surface"
    if (( w >= 56 )); then tui_label "$tui_rows" "$((w*2/3))" 8 '/ Поиск' "$tui_surface"; fi
    tui_label "$tui_rows" "$((w-7))" 9 'Esc Назад' "$tui_surface" "$tui_muted"
    tui_hitbox "$((w-7))" "$tui_rows" "$((w+1))" "$tui_rows" back
  fi
}

tui_submenu_view() {
  local w=$((tui_cols-3)) bottom=$((tui_rows-2)) row idx id label bg mark ink title
  local tui_item tui_chip tui_arrow
  title="Главное меню / $tui_title"
  if (( tui_cols < 60 )); then title=$tui_title; fi
  tui_label 2 2 7 ' ZATOR ' "$tui_accent_bg" "${tui_accent_bg:+$tui_dark}$tui_bold"
  tui_cell "$title" "$((w-8))"; tui_place 2 10 "${tui_reset}${tui_base}$tui_cell_text"
  tui_window=$((bottom-4))
  tui_scroll_to_index
  (( bottom < tui_count+4 )) || bottom=$((tui_count+4))
  tui_box 2 3 "$w" "$((bottom-2))" '' '' "$tui_accent"
  for ((row=4,idx=tui_offset; row<bottom && idx<tui_count; row++,idx++)); do
    id=${tui_ids[idx]}; label=${tui_labels[idx]}
    if [[ -z $id || -n $tui_reader ]]; then
      if [[ -n $tui_reader ]]; then
        mark="  "; if (( idx == tui_index && ! tui_follow )); then mark="$tui_pointer "; fi
        tui_label "$row" 4 "$((w-4))" "$mark$label"
        tui_hitbox 4 "$row" "$((w-1))" "$row" "$idx"
      else
        ink=$tui_muted
        if [[ $label == *: ]]; then ink=$tui_accent$tui_bold; fi
        tui_label "$row" 4 "$((w-4))" "$label" '' "$ink"
      fi
      continue
    fi
    tui_item_parts "$idx"; bg=''; mark=' '; ink=$tui_accent
    if (( idx == tui_index )); then bg=$tui_selected; mark=$tui_pointer; fi
    if [[ $id == 0 ]]; then ink=$tui_muted; fi
    if [[ -n $tui_chip ]]; then tui_item+="  [$tui_chip]"; fi
    tui_label "$row" 4 "$((w-4))" "$mark $id  $tui_item" "$bg"
    tui_place "$row" 4 "${tui_reset}${tui_panel}${bg}${ink}$mark $id"
    tui_hitbox 4 "$row" "$((w-1))" "$row" "$idx"
  done
  label='Enter Открыть   / Поиск   i Детали'; [[ -z $tui_reader ]] || label='Стрелки Прокрутка   / Поиск   i Детали'
  if (( tui_search )); then label="/  $tui_query";
  elif [[ -n $tui_digits ]]; then label="Номер: $tui_digits"; fi
  tui_label "$tui_rows" 2 "$w" '' "$tui_surface"
  tui_label "$tui_rows" 4 "$((w-13))" "$label" "$tui_surface" "$tui_muted"
  tui_label "$tui_rows" "$((w-7))" 9 'Esc Назад' "$tui_surface" "$tui_muted"
  tui_hitbox "$((w-7))" "$tui_rows" "$((w+1))" "$tui_rows" back
}

tui_dashboard_header() {
  local row=4 col=4 art_end=4 limit=$((bottom-6)) i label ink
  if (( side_w && limit > bottom-11 )); then limit=$((bottom-11)); fi
  # На обычном терминале Дейв и сводка занимают одни и те же строки.
  if (( tui_cols >= 72 && tui_rows >= 22 && ${#tui_art[@]} )); then
    tui_label 3 4 24 'Черепашка Дейв' '' "$tui_accent"
    for label in "${tui_art[@]}"; do
      tui_label "$art_end" 4 24 "$label" '' "$tui_accent"
      art_end=$((art_end+1))
    done
    col=30
  fi
  for i in 2 9 10 11; do
    label=${tui_info[i]:-}
    [[ -n $label ]] || continue
    (( row <= limit )) || break
    if (( i == 2 )); then label="Конфиг: ${label#Версия config: }"; fi
    tui_label "$row" "$col" "$((w-col+1))" "$label" '' "$tui_info_ink"
    row=$((row+1))
  done
  if (( col != 4 && row < art_end )); then
    label="${tui_summary%% | *}  |  ${tui_info[7]:-}"
    tui_label "$row" "$col" "$((w-col+1))" "$label" '' "$tui_muted"
    row=$art_end
  fi
  for ((i=12; i<${#tui_info[@]} && row<=limit; i++)); do
    label=${tui_info[i]}
    [[ -n $label ]] || continue
    case $label in *'Ошибки nfqws2:'*) ink=$tui_bad ;; *) ink=$tui_warn ;; esac
    tui_label "$row" 4 "$((w-3))" "$label" '' "$ink"
    row=$((row+1))
  done
  if (( col == 4 && row <= limit )); then
    label="${tui_summary%% | *}  |  ${tui_info[7]:-}"
    tui_label "$row" 4 "$((w-3))" "$label" '' "$tui_muted"
    row=$((row+1))
  fi
  y=$row
}

# Слои, не зависящие от выделения: рамки, заголовок, системная сводка.
tui_pilot_static() {
  local row col i status total rr badge_w label title brand
  brand=' ZATOR '
  if (( tui_dashboard )); then
    label=${tui_info[1]#Версия zator: }
    [[ ${label,,} == *неизвестно* || -z $label ]] || brand+="$label "
  fi
  title=$tui_title
  if [[ $tui_concept == progress ]]; then title='Стратегии / Суперавтопрогон'; fi
  tui_label 2 2 "$w" '' "$tui_surface"
  tui_label 2 2 "${#brand}" "$brand" "$tui_selected" "$tui_accent$tui_bold"
  # Оставляем несколько ячеек справа, чтобы счётчик не пересекал путь.
  tui_label 2 "$((4+${#brand}))" "$((w-${#brand}-12))" "$title" "$tui_surface" "$tui_bold"


  if (( tui_dashboard )); then
    tui_dashboard_header
  elif (( y == 7 )); then
        tui_box 2 4 "$w" 3 'Сводка прогона' ''
        status=''; total=''
        for label in "${tui_labels[@]}"; do
          case $label in
            'Суперавтопрогон: '*) status=${label#*: } ;;
            'Всего: '*) if [[ $label =~ ([0-9]{1,9})/([0-9]{1,9}) ]] && (( 10#${BASH_REMATCH[2]} > 0 )); then
                total="${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"; rr=$((100*10#${BASH_REMATCH[1]}/10#${BASH_REMATCH[2]}))
              fi ;;
          esac
        done
        if [[ -n $total ]]; then tui_bar "$rr"; status+="   $tui_bar_text  $total   $rr%"; fi
        tui_label 5 4 "$((w-4))" "$status" '' "$tui_info_ink"
  fi
  label='Меню действий'
  if [[ $tui_concept == progress ]]; then label='Журнал прогона'; fi
  rr=$((bottom-y+1))
  tui_box 2 "$y" "$menu_w" "$rr" "$label" ''
  if [[ -z $tui_reader ]]; then
    tui_label "$((y+1))" 4 "$inner" '     #    ДЕЙСТВИЕ' "$tui_surface" "$tui_muted"
    if (( tui_dashboard && inner >= 57 )); then tui_label "$((y+1))" "$((menu_w-19))" 17 'СОСТОЯНИЕ' "$tui_surface" "$tui_muted"; fi
  else
    tui_label "$((y+1))" 4 "$inner" ' РЕЗУЛЬТАТЫ ПРОВЕРОК' "$tui_surface" "$tui_muted"
  fi

  if (( side_w )); then
    tui_box "$sx" "$y" "$side_w" 11 'Система' ''
    col=$((sx+2)); badge_w=$((side_w-4)); row=$((y+1))
    for label in "${tui_summary#* | }" "${tui_info[3]:-}" "${tui_info[6]:-}" "${tui_info[8]:-}"; do
      [[ -n $label && ${label,,} != *неизвестно* && $label != *'нет данных' ]] || continue
      tui_wrap "$label" "$badge_w"
      for label in "${tui_lines[@]}"; do
        (( row < y+7 )) || break
        tui_label "$row" "$col" "$badge_w" "$label" '' "$tui_muted"; row=$((row+1))
      done
    done
    row=$((y+7))
    for i in 5 4; do
      label=${tui_info[i]:-}
      if [[ $label =~ ^CPU:\ ([0-9]{1,3})%$ ]]; then rr=${BASH_REMATCH[1]};
      elif [[ $label =~ ^RAM:\ ([0-9]+)\ МБ,\ свободно\ ([0-9]+)\ МБ$ ]] && (( BASH_REMATCH[1] > 0 && BASH_REMATCH[2] <= BASH_REMATCH[1] )); then
        rr=$((100*(BASH_REMATCH[1]-BASH_REMATCH[2])/BASH_REMATCH[1])); label="RAM: $rr%"
      else continue; fi
      tui_bar "$rr"; tui_label "$row" "$col" "$badge_w" "$label   $tui_bar_text" '' "$tui_info_ink"; row=$((row+1))
    done
  fi
}

tui_pilot_view() {
  local row col idx i mark label ink action rr bg slot prefix body chip tail
  local w=$((tui_cols-3)) menu_w side_w=0 sx y=7 bottom=$((tui_rows-2)) inner count=0 ordinal=0
  local item_w badge_w shelf='' padding
  local tui_item tui_chip tui_arrow tui_ink tui_bar_text
  local -a tui_lines=() keys=() captions=()
  if (( ${#tui_static[@]} )); then
    frame=("${tui_static[@]}")
  else
    printf -v padding '%*s' "$((tui_cols-1))" ''
    frame[0]='' # плотный массив: копирование сохраняет номера строк
    for ((row=1; row<=tui_rows; row++)); do frame[row]="${tui_reset}${tui_base}$padding"; done
  fi
  if [[ $tui_concept == domains ]]; then tui_domains_view; return; fi
  if [[ $tui_concept == submenu ]]; then tui_submenu_view; return; fi
  menu_w=$w
  if (( tui_cols >= 108 && tui_rows >= 26 )) && [[ $tui_concept != progress ]]; then
    side_w=$((tui_cols / 3)); (( side_w <= 49 )) || side_w=49
    menu_w=$((w-side_w-2))
  fi
  (( tui_rows >= 17 )) || y=4
  inner=$((menu_w-4)); sx=$((menu_w+4))
  if (( ${#tui_static[@]} )); then
    y=$tui_main_top
  else
    tui_pilot_static
    if (( tui_dashboard )); then tui_main_top=$y; tui_static=("${frame[@]}"); fi
  fi
  tui_window=$((bottom-y-2))
  tui_scroll_to_index
  for ((i=0; i<tui_count; i++)); do
    [[ -n ${tui_ids[i]} ]] || continue
    count=$((count+1)); (( i > tui_index )) || ordinal=$count
  done

  tui_label 2 "$((w-7))" 10 "$ordinal / $count" "$tui_surface" "$tui_muted"
  for ((i=0; i<tui_window; i++)); do
    idx=$((tui_offset+i)); (( idx < tui_count )) || break
    row=$((y+2+i)); label=${tui_labels[idx]}
    if [[ -n $tui_reader ]]; then
      tui_tone "$label"
      if (( idx == tui_index && ! tui_follow )); then mark="$tui_pointer "; else mark='  '; fi
      tui_label "$row" 4 "$inner" "$mark$label" '' "$tui_ink"
      tui_hitbox 4 "$row" "$((menu_w-1))" "$row" "$idx"
    elif [[ -z ${tui_ids[idx]} ]]; then
      tui_label "$row" 4 "$inner" "  $label" '' "$tui_accent"
    else
      # Левый контент строки не зависит от её вертикальной позиции.
      slot=$((2*idx + (idx == tui_index)))
      if [[ ${tui_row_source[slot]:-} != "$label" ]]; then
        tui_row_source[slot]=$label
        tui_item_parts "$idx"
        bg=''; mark=' '; ink=$tui_muted
        if (( idx == tui_index )); then bg=$tui_selected; mark=$tui_pointer; ink=$tui_accent; fi
        prefix=$tui_reset$tui_panel$bg
        printf -v body '\e[4G%s%s %s %3s   ' "$prefix" "$ink" "$mark" "${tui_ids[idx]}"
        item_w=$((inner-10)); chip='' tail=' '
        if (( tui_dashboard && inner >= 57 )); then
          item_w=$((item_w-20)); tui_tone "$tui_chip"
          tui_cell "$tui_chip" 17
          chip="$prefix  $tui_ink$tui_cell_text "
        fi
        ink=''; if (( tui_dashboard )) && [[ ${tui_ids[idx]} == 4 ]]; then ink=$tui_bad; fi
        tui_cell "$tui_item" "$item_w"
        if [[ -n $tui_arrow ]]; then tail=$tui_muted$tui_arrow; fi
        tui_row_body[slot]=$body$prefix$ink$tui_cell_text$chip$prefix$tail
      fi
      frame[row]+=${tui_row_body[slot]}
      tui_hitbox 4 "$row" "$((menu_w-1))" "$row" "$idx"
    fi
  done
  if (( side_w )); then
    col=$((sx+2)); badge_w=$((side_w-4))
    row=$((y+12))
    tui_wrap "${tui_labels[tui_index]}" "$badge_w"
    rr=${#tui_lines[@]}; (( rr <= bottom-row-1 )) || rr=$((bottom-row-1))
    if (( rr > 0 )); then
      tui_box "$sx" "$row" "$side_w" "$((rr+2))" 'Выбрано' ''
      for ((i=0; i<rr; i++)); do tui_label "$((row+1+i))" "$col" "$badge_w" "${tui_lines[i]}" '' "$tui_muted"; done
    fi
  fi
  if (( tui_dashboard )); then
    case ${tui_ids[tui_index]} in 2) shelf='[22] Перезапустить zapret2'; action=alias22 ;; 4) shelf='[44] Удалить только zapret2'; action=alias44 ;; esac
    if [[ -n $shelf ]]; then
      ink=$tui_accent; [[ $action != alias44 ]] || ink=$tui_bad
      tui_label "$((tui_rows-1))" 3 "$((w-2))" "$shelf" '' "$ink"; tui_hitbox 3 "$((tui_rows-1))" 29 "$((tui_rows-1))" "$action"
    fi
  fi
  if (( tui_search )); then tui_label "$((tui_rows-1))" 3 "$((w-2))" "/  $tui_query" '' "$tui_accent"
  elif [[ -n $tui_digits ]]; then tui_label "$((tui_rows-1))" 3 "$((w-2))" "Номер: $tui_digits" '' "$tui_accent"; fi
  if [[ -n $tui_reader ]]; then
    if (( tui_follow )); then label='Слежение: вкл'; else label='Слежение: выкл'; fi
    keys=(Esc f i); captions=(Назад "$label" Строка)
  elif (( tui_dashboard )); then keys=(Enter / i m); captions=(Выбрать Поиск Детали Мышь)
  else keys=(Esc Enter / i); captions=(Назад Выбрать Поиск Детали); fi
  tui_label "$tui_rows" 2 "$w" '' "$tui_surface"
  col=4
  for i in "${!keys[@]}"; do
    mark=" ${keys[i]} "; label=${captions[i]}
    (( col+${#mark}+12 < tui_cols )) || break
    tui_label "$tui_rows" "$col" "${#mark}" "$mark" "$tui_selected" "$tui_accent"
    tui_label "$tui_rows" "$((col+${#mark}+1))" "$((tui_cols-col-${#mark}-2 < 15 ? tui_cols-col-${#mark}-2 : 15))" "$label" "$tui_surface"
    case ${keys[i]} in
      Esc) tui_hitbox "$col" "$tui_rows" "$((col+10))" "$tui_rows" back ;;
      f) tui_hitbox "$col" "$tui_rows" "$((col+15))" "$tui_rows" f ;;
    esac
    local LC_ALL=C lead=${label//[^$'\320\321']/}
    col=$((col+${#mark}+${#label}-${#lead}+3))
  done
}

tui_delete_overlay() {
  local w=60 x y rr i col btn=21 label bg ink
  local -a tui_lines=()
  (( tui_cols >= 64 )) || w=$((tui_cols-4))
  x=$(((tui_cols-w)/2+1)); y=$(((tui_rows-10)/2+1))
  tui_hits=()
  tui_box "$x" "$y" "$w" 10 'Подтверждение удаления' "$tui_surface" "$tui_bad"
  tui_wrap "$tui_modal" "$((w-6))"
  for i in "${!tui_lines[@]}"; do
    (( i < 3 )) || break
    tui_label "$((y+2+i))" "$((x+3))" "$((w-6))" "${tui_lines[i]}" "$tui_surface"
  done
  (( w >= 48 )) || btn=$(((w-5)/2))
  rr=$((y+6)); col=$((x+2))
  for i in 0 5; do
    if [[ $i == 0 ]]; then label=' 0  Отмена'; ink=$tui_accent; else label=' 5  Подтвердить удаление'; ink=$tui_bad; fi
    [[ $i != 5 || $btn -ge 23 ]] || label=' 5  Удалить'
    bg=$tui_panel
    if [[ $i == "$tui_modal_focus" ]]; then bg=$tui_panel$tui_selected; label="${tui_pointer}${label:1}"; fi
    tui_label "$rr" "$col" "$btn" "$label" "$bg" "$ink"
    tui_hitbox "$col" "$rr" "$((col+btn-1))" "$rr" "modal$i"
    col=$((col+btn+1)); btn=$((x+w-col-2))
  done
  tui_label "$((y+8))" "$((x+3))" "$((w-6))" 'Esc Отмена   Enter Выбрать' "$tui_surface" "$tui_muted"
}

tui_render() {
  local row idx label item left right out='' seq mark i action status count=0 ordinal=0
  local usable=$((tui_cols - 1)) menu_w info_w=0 bottom col alias='' alias_label='' context ink
  local tui_item tui_chip tui_arrow tui_ink tui_bar_text
  local -a frame=() side=() tui_lines=()
  tui_pending=0 tui_stats_dirty=0
  tui_hits=()
  if (( tui_cols < 40 || tui_rows < 12 )); then
    frame[1]='Zator TUI'
    frame[2]='Минимум 40 x 12. Увеличьте окно.'
    tui_cell "${frame[1]}" "$usable"; frame[1]=$tui_cell_text
    tui_clean "${frame[2]}"; tui_cell "$tui_cleaned" "$usable"; frame[2]=$tui_cell_text
    tui_window=1
  elif [[ -n $tui_concept && $tui_detail == 0 ]]; then
    tui_pilot_view
    if [[ -n $tui_modal ]]; then tui_delete_overlay; fi
  else
    menu_w=$usable
    if (( tui_cols >= 108 && tui_dashboard )); then
      info_w=$((tui_cols / 3)); (( info_w <= 48 )) || info_w=48
      menu_w=$((usable - info_w - 3))
    fi
    bottom=$((tui_rows - 3))
    tui_window=$((bottom - 3))
    tui_scroll_to_index
    for ((i=0; i<tui_count; i++)); do
      [[ -n ${tui_ids[i]} ]] || continue
      count=$((count + 1)); (( i > tui_index )) || ordinal=$count
    done
    label=$tui_title
    [[ -z ${tui_dialog:-} ]] || label='Подтверждение'
    if [[ -n $tui_reader ]]; then status="Строка $ordinal/$count"; else status="$ordinal / $count"; fi
    printf -v mark '%s  ' "$status"
    tui_cell "  $label" "$((usable - ${#mark} - 10))"
    frame[1]="${tui_accent}  ZATOR   ${tui_reset}${tui_bold}${tui_cell_text}${tui_reset}${tui_muted}${mark}${tui_reset}"
    if (( tui_dashboard )); then
      status=${tui_summary%% | *}; tui_tone "$status"
      right=''
      for label in "${tui_info[1]:-}" "${tui_info[2]:-}"; do
        [[ ${label,,} != *неизвестно* && $label != *': ' && $label != *': -' ]] || continue
        case $label in
          'Версия zator: '*) label="Zator ${label#Версия zator: }" ;;
          'Версия config: '*) label=${label#Версия config: }; label="Конфиг ${label%% *}" ;;
        esac
        context="$right / $label"
        tui_cell "$context" "$((usable - 25))"
        [[ -z $tui_cell_rest ]] || break
        right=$context
      done
      tui_cell "$status" 21; left="$tui_cell_text"
      tui_cell "$right" "$((usable - 25))"
      frame[2]="  $tui_ink$tui_dot $left$tui_reset$tui_muted$tui_cell_text$tui_reset"
    elif [[ -n ${tui_dialog:-} ]]; then
      tui_cell '  Изменение требует подтверждения' "$usable"
      frame[2]=$tui_warn$tui_cell_text$tui_reset
    else
      case $tui_title in
        *Суперавтопрогон*) label='Ход выполнения' ;;
        *) if [[ -n $tui_reader ]]; then label='Просмотр'; else label='Действия'; fi ;;
      esac
      tui_cell "  $label" "$usable"; frame[2]=$tui_muted$tui_cell_text$tui_reset
    fi
    printf -v left '%*s' "$usable" ''
    frame[3]=${tui_border}${left// /$tui_h}${tui_reset}

    if (( tui_detail )); then
      tui_wrap "${tui_labels[tui_index]}" "$((usable - 4))"
      if (( tui_dashboard )); then
        local -a details=("${tui_lines[@]}" '')
        for label in "${tui_info[@]}"; do
          [[ -n $label ]] || continue
          tui_wrap "$label" "$((usable - 4))"
          details+=("${tui_lines[@]}")
        done
        if (( ${#tui_art[@]} )); then details+=('' 'Черепашка Дейв' "${tui_art[@]}"); fi
        tui_lines=("${details[@]}")
      fi
      (( tui_detail_offset < ${#tui_lines[@]} - tui_window + 1 )) || tui_detail_offset=$((${#tui_lines[@]} - tui_window))
      (( tui_detail_offset >= 0 )) || tui_detail_offset=0
      for ((i=0; i<tui_window && i+tui_detail_offset<${#tui_lines[@]}; i++)); do
        frame[4+i]="  ${tui_lines[i+tui_detail_offset]}"
      done
      frame[tui_rows-2]="${tui_accent}  Подробности${tui_reset}"
      frame[tui_rows]="${tui_muted}  [Esc] Назад   PgUp/PgDn Прокрутка${tui_reset}"
      tui_hitbox 3 "$tui_rows" 13 "$tui_rows" back
    else
      if [[ -n ${tui_dialog:-} ]]; then
        tui_wrap "$tui_title" "$((usable - 6))"
        for ((i=0; i<${#tui_lines[@]} && i<tui_window-3; i++)); do frame[4+i]="   ${tui_lines[i]}"; done
        row=$((5+i))
        for ((idx=0; idx<tui_count && row<=bottom; idx++,row++)); do
          label=${tui_labels[idx]}; seq=$tui_bold; mark='   '
          [[ ${tui_ids[idx]} != 5 ]] || seq=$tui_bad
          if (( idx == tui_index )); then seq=$tui_selected; mark=" $tui_pointer "; fi
          tui_cell "$mark$label" "$menu_w"; frame[row]=$seq$tui_cell_text$tui_reset
          tui_hitbox 2 "$row" "$menu_w" "$row" "$idx"
        done
      else
        if (( info_w )); then
          if (( tui_dashboard )); then
            side=('СИСТЕМА')
            tui_wrap "${tui_summary#* | }" "$info_w"; side+=("${tui_lines[@]}")
            for i in 3 6 7 8; do
              label=${tui_info[i]:-}
              [[ -n $label && ${label,,} != *неизвестно* && $label != *'нет данных' ]] || continue
              tui_wrap "$label" "$info_w"; side+=("${tui_lines[@]}")
            done
            for i in 5 4; do
              label=${tui_info[i]:-}
              if [[ $label =~ ^CPU:\ ([0-9]{1,3})%$ ]]; then
                status=${BASH_REMATCH[1]}
              elif [[ $label =~ ^RAM:\ ([0-9]+)\ МБ,\ свободно\ ([0-9]+)\ МБ$ ]] && (( BASH_REMATCH[1] > 0 && BASH_REMATCH[2] <= BASH_REMATCH[1] )); then
                status=$((100 * (BASH_REMATCH[1] - BASH_REMATCH[2]) / BASH_REMATCH[1])); label="RAM: $status%"
              else
                continue
              fi
              tui_bar "$status"; side+=("$label  $tui_bar_text")
            done
            for ((i=9; i<${#tui_info[@]} && ${#side[@]} < tui_window - 5; i++)); do
              [[ -n ${tui_info[i]} ]] || continue
              tui_wrap "${tui_info[i]}" "$info_w"; side+=("${tui_lines[@]}")
            done
            side+=('')
          fi
          side+=('ВЫБРАНО')
          tui_wrap "${tui_labels[tui_index]}" "$info_w"; side+=("${tui_lines[@]}")
        fi
        for ((i=0; i<tui_window; i++)); do
          row=$((4+i)); idx=$((tui_offset+i)); label=''; seq=''
          if (( idx < tui_count )); then
            label=${tui_labels[idx]}
            if [[ -z ${tui_ids[idx]} || -n $tui_reader ]]; then
              if [[ -n $tui_reader && $idx == "$tui_index" ]]; then seq=$tui_selected; else seq=$tui_muted; fi
              if [[ -n $tui_reader && $label =~ ^Всего:\ ([0-9]{1,9})/([0-9]{1,9})\ проверок$ ]] && (( 10#${BASH_REMATCH[2]} > 0 )); then
                status=$((100 * 10#${BASH_REMATCH[1]} / 10#${BASH_REMATCH[2]}))
                tui_bar "$status"; label+="  $tui_bar_text  $status%"; seq=$tui_accent
              fi
              tui_cell "  $label" "$menu_w"; frame[row]=$seq$tui_cell_text$tui_reset
              if [[ -n $tui_reader ]]; then tui_hitbox 2 "$row" "$menu_w" "$row" "$idx"; fi
            else
              tui_arrow=''; tui_item_parts "$idx"
              col=$menu_w; mark='  '; ink=$tui_accent; right=''
              if (( idx == tui_index )); then seq=$tui_selected; mark=" $tui_pointer"; ink=$seq; fi
              if (( tui_dashboard )); then
                right=" ${tui_arrow:- } "; col=$((col-3))
              fi
              if [[ -n $tui_chip && $col -ge 60 ]]; then
                tui_cell "$tui_chip" 16; col=$((col-19)); tui_tone "$tui_chip"
                [[ -z $seq ]] || tui_ink=$seq
                right="  $tui_ink$tui_cell_text$tui_reset$seq $right"
              fi
              printf -v label '%s %3s   ' "$mark" "${tui_ids[idx]}"
              tui_cell "$tui_item" "$((col-9))"
              [[ ${tui_ids[idx]} != 4 || $tui_dashboard == 0 || -n $seq ]] || seq=$tui_bad
              frame[row]="$ink$label$tui_reset$seq$tui_cell_text$right$tui_reset"
              tui_hitbox 2 "$row" "$menu_w" "$row" "$idx"
            fi
          fi
          if [[ -n ${side[i]:-} ]]; then
            if [[ -z ${frame[row]:-} ]]; then printf -v frame[row] '%*s' "$menu_w" ''; fi
            label=${side[i]}; tui_tone "$label"
            case $label in СИСТЕМА|ВЫБРАНО) tui_ink=$tui_accent ;; esac
            frame[row]+="   $tui_ink$label$tui_reset"
          fi
        done
      fi

      context=''
      if (( tui_search )); then
        context="/  $tui_query"
      elif [[ -n $tui_digits ]]; then
        context="Номер: $tui_digits"
      elif (( tui_dashboard )); then
        case ${tui_ids[tui_index]} in
          2) alias=22; alias_label='Перезапустить zapret2' ;;
          4) alias=44; alias_label='Удалить только zapret2' ;;
        esac
      fi
      if [[ -n $alias ]]; then
        tui_cell "  [$alias] $alias_label" "$usable"
        if [[ $alias == 44 ]]; then ink=$tui_bad; else ink=$tui_accent; fi
        frame[tui_rows-2]=$ink$tui_cell_text$tui_reset
        tui_hitbox 3 "$((tui_rows-2))" 31 "$((tui_rows-2))" "alias$alias"
      elif [[ -n $context ]]; then
        tui_cell "  $context" "$usable"; frame[tui_rows-2]=$tui_accent$tui_cell_text$tui_reset
      elif (( ! info_w )) && [[ -z $tui_reader && -z ${tui_dialog:-} ]]; then
        tui_arrow=''; tui_item_parts "$tui_index"
        label=${tui_labels[tui_index]}; label=${label#*"${tui_ids[tui_index]}. "}
        if [[ $label != "$tui_item" && $label != "$tui_item " ]]; then
          label=${label#"$tui_item"}; label=${label# }; label=${label#. }; label=${label#: }
          tui_cell "  $label" "$usable"; frame[tui_rows-2]=$tui_muted$tui_cell_text$tui_reset
        fi
      fi
      if (( tui_dashboard && ! info_w )); then
        label=${tui_info[7]:-}; [[ -z $label || ${label,,} == *неизвестно* ]] || label="${label}  /  "
        if [[ ${label,,} == *неизвестно* ]]; then label=''; fi
        for item in "${tui_info[5]:-}" "${tui_info[4]:-}"; do
          [[ -n $item && $item != 'CPU: -' && ${item,,} != *неизвестно* ]] || continue
          if [[ $item =~ ^RAM:\ ([0-9]+)\ МБ,\ свободно\ ([0-9]+)\ МБ$ ]] && (( BASH_REMATCH[1] > 0 && BASH_REMATCH[2] <= BASH_REMATCH[1] )); then
            item="RAM: $((100 * (BASH_REMATCH[1] - BASH_REMATCH[2]) / BASH_REMATCH[1]))%"
          fi
          tui_cell "  $label$item" "$usable"
          [[ -z $tui_cell_rest ]] || continue
          label+="$item  "
        done
        tui_cell "  $label" "$usable"; frame[tui_rows-1]=$tui_muted$tui_cell_text$tui_reset
      fi
      if [[ -n $tui_reader ]]; then
        if (( tui_follow )); then label='вкл'; else label='выкл'; fi
        label="[Esc] Назад  [f] Слежение: $label  [i] Строка"
        tui_hitbox 16 "$tui_rows" 33 "$tui_rows" f
      elif [[ -n ${tui_dialog:-} ]]; then
        label='[Esc] Отмена  [Enter] Выбрать'
      elif (( tui_dashboard )); then
        label='[Enter] Выбрать  [/] Найти  [i] Детали'
      else
        label='[Esc] Назад  [/] Найти  [i] Детали'
      fi
      if (( ! tui_dashboard )); then tui_hitbox 3 "$tui_rows" 13 "$tui_rows" back; fi
      if (( tui_cols >= 64 )) && [[ -z ${tui_dialog:-} ]]; then
        if [[ ${TUI_MOUSE:-0} == 0 ]]; then label+='  [m] Мышь: выкл'; else label+='  [m] Мышь: вкл'; fi
      fi
      tui_cell "  $label" "$usable"; frame[tui_rows]=$tui_muted$tui_cell_text$tui_reset
    fi
  fi
  for ((row=1; row<=tui_rows; row++)); do
    if [[ ${frame[row]:-} != "${tui_previous[row]:-}" ]]; then
      tui_previous[row]=${frame[row]:-}
      printf -v seq '\e[%d;1H\e[2K%s' "$row" "${tui_previous[row]}"
      out+=$seq
    fi
  done
  [[ -z $out ]] || printf '%s' "$out"
}

tui_read_key() {
  local c seq='' rc
  tui_key=''
  if IFS= read -rsn1 -t 1 c; then :; else
    rc=$?
    (( rc > 128 )) || tui_key=eof
    return 0
  fi
  case $c in
    '') tui_key=enter ;;
    $'\t') tui_key=down ;;
    $'\177'|$'\b') tui_key=backspace ;;
    $'\r') tui_key=enter ;;
    $'\e')
      if IFS= read -rsn1 -t "$tui_esc_wait" c; then :; else
        rc=$?
        if (( rc > 128 && ! tui_resize && ! tui_signal )); then tui_key=back; fi
        return 0
      fi
      case $c in '['|O) ;; *) return 0 ;; esac
      # Лимит защищает от управляющей последовательности без терминатора.
      while (( ${#seq} < 24 )) && IFS= read -rsn1 -t 0.2 c; do
        [[ -n $c ]] || return 0
        seq+=$c
        case $c in [@-~]) break ;; esac
      done
      case $seq in
        A|1\;*A|Z) tui_key=up ;; B|1\;*B) tui_key=down ;;
        C|D) if [[ -n $tui_modal ]]; then tui_key=tab; fi ;;
        H|1~|7~) tui_key=home ;; F|4~|8~) tui_key=end ;;
        5~) tui_key=pageup ;; 6~) tui_key=pagedown ;;
        '<'*) tui_key=$seq ;;
      esac ;;
    *) tui_key=$c ;;
  esac
}

tui_mouse_event() {
  local event="$1" b x y edge box x1 y1 x2 y2 action hit=''
  [[ ${TUI_MOUSE:-${Z2R_TUI_MOUSE:-1}} != 0 ]] || return 0
  [[ $event =~ ^\<([0-9]{1,3})\;([1-9][0-9]{0,3})\;([1-9][0-9]{0,3})([Mm])$ ]] || return 0
  b=$((10#${BASH_REMATCH[1]})); x=${BASH_REMATCH[2]}; y=${BASH_REMATCH[3]}; edge=${BASH_REMATCH[4]}
  (( x < tui_cols && y <= tui_rows )) || { tui_pressed=''; return 0; }
  case $b$edge in
    64M|65M)
      (( y >= 4 && y <= tui_rows - 3 )) || return 0
      if [[ $b == 64 ]]; then tui_key=up; else tui_key=down; fi
      return 0 ;;
    0M|0m) ;;
    *) return 0 ;;
  esac
  for box in "${tui_hits[@]}"; do
    read -r x1 y1 x2 y2 action <<< "$box"
    if (( x >= x1 && x <= x2 && y >= y1 && y <= y2 )); then hit=$action; break; fi
  done
  if [[ $edge == M ]]; then
    tui_pressed=$hit
  else
    if [[ -n $hit && $hit == "$tui_pressed" ]]; then
      case $hit in
        back|f|modal0|modal5) tui_key=$hit ;;
        alias*) tui_digits=${hit#alias}; tui_key=enter ;;
        *) tui_digits=''; tui_index=$hit
           if [[ -n $tui_reader ]]; then tui_follow=0; tui_key=focus; else tui_key=enter; fi ;;
      esac
    fi
    tui_pressed=''
  fi
}

tui_move() {
  local next=$((tui_index + $1)) direction=1
  (( $1 > 0 )) || direction=-1
  (( next >= 0 )) || next=0
  (( next < tui_count )) || next=$((tui_count - 1))
  while [[ -z ${tui_ids[next]} ]]; do
    next=$((next+direction))
    (( next >= 0 && next < tui_count )) || return 0
  done
  tui_index=$next
}

tui_load_rows() {
  local line first=-1 choice=$2
  if (( tui_dashboard )); then
    case $choice in 22) choice=2 ;; 44) choice=4 ;; '') choice=01 ;; esac
  fi
  tui_count=0; tui_index=0; tui_offset=0; tui_ids=(); tui_labels=()
  while IFS= read -r line; do
    tui_clean "${line:0:4096}"
    if [[ -z $tui_reader ]]; then
      case $tui_cleaned in ''|'--- '*|====*) continue ;; esac
    fi
    if [[ -n $tui_reader ]]; then
      tui_ids[tui_count]=0
      first=0
    elif [[ $tui_cleaned =~ $_TUI_MENU_ROW_RE ]]; then
      tui_ids[tui_count]=${BASH_REMATCH[1]}
      (( first >= 0 )) || first=$tui_count
      [[ ${tui_ids[tui_count]} != "$choice" ]] || tui_index=$tui_count
    else
      tui_ids[tui_count]=''
    fi
    tui_labels[tui_count]=$tui_cleaned
    tui_count=$((tui_count + 1))
  done <<< "$1"
  (( first >= 0 )) || return 1
  [[ -n ${tui_ids[tui_index]} ]] || tui_index=$first
}

tui_cpu_sample() {
  local cpu_tag u n s idle io irq soft steal rest total free
  if [[ -r /proc/stat ]] && read -r cpu_tag u n s idle io irq soft steal rest < /proc/stat && [[ $cpu_tag == cpu ]]; then
    total=$((u+n+s+idle+io+irq+soft+steal)); free=$((idle+io))
    if (( tui_cpu_total > 0 && total > tui_cpu_total && free >= tui_cpu_free )); then
      tui_new_cpu="CPU: $((100 * (total - tui_cpu_total - free + tui_cpu_free) / (total - tui_cpu_total)))%"
    fi
    tui_cpu_total=$total; tui_cpu_free=$free
  fi
}

# Только главный экран: RAM и состояние — те же источники, что в классике.
tui_dashboard_tick() {
  local state i
  if pidof nfqws2 >/dev/null 2>&1; then state='запущен'; else state='остановлен'; fi
  tui_new_summary="zapret2: $state | ${tui_summary#* | }"
  tui_cpu_sample
  tui_new_ram="RAM: $(platform_ram_text 2>/dev/null || echo неизвестно)"
  tui_clean "$tui_new_ram"; tui_new_ram=$tui_cleaned
  tui_new_uptime="Аптайм: $(platform_uptime_text 2>/dev/null || echo неизвестно)"
  if [[ -n ${tui_main_stats_at+x} ]]; then
    tui_main_stats_at=$SECONDS
    menu_service_state=$state
    MENU_UPTIME=${tui_new_uptime#Аптайм: }
    MENU_RAM=${tui_new_ram#RAM: }
  fi
  for ((i=0; i<tui_count; i++)); do
    [[ ${tui_ids[i]} == 2 ]] || continue
    if [[ $state == запущен ]]; then
      tui_labels[i]=${tui_labels[i]/Остановлен/Запущен}
    else
      tui_labels[i]=${tui_labels[i]/Запущен/Остановлен}
    fi
    break
  done
}

# $2 — те же строки, что в классическом меню. Строки без одиночного
# числового идентификатора (заголовки, сведения, диапазоны) не выбираются.
# $4 — предыдущий пункт для сохранения фокуса после операции.
# $7 — классический баннер главного меню (из него берём рисунок Дейва).
# $8 — действия, которые не выводят текст и не читают обычный tty.
tui_select() {
  local tui_title="$1" tui_aliases=" ${5:-} " tui_summary='' tui_selecting=1
  local tui_esc_wait=${Z2R_TUI_ESC_TIMEOUT:-0.04}
  [[ $tui_esc_wait =~ ^0\.[0-9]{1,3}$ && $tui_esc_wait =~ [1-9] ]] || tui_esc_wait=0.04
  local tui_dashboard=0 tui_detail=0 tui_detail_offset=0 tui_concept=''
  local tui_modal='' tui_modal_action='' tui_modal_focus=0
  local tui_base='' tui_panel='' tui_surface='' tui_info_ink='' tui_dark='' tui_accent_bg=''
  local tui_tl='+' tui_tr='+' tui_bl='+' tui_br='+' tui_v='|'
  local tui_window=1 tui_utf8='я'
  local tui_cleaned tui_cell_text tui_cell_rest tui_key tui_count=0 tui_index=0 tui_offset=0
  local tui_digits='' tui_search=0 tui_query='' tui_pressed='' old='' line i rc=0
  local tui_pending=0 tui_stats_dirty=0 tui_main_top=0
  local tui_reader="${6:-}" tui_follow=0 tui_tick=$SECONDS tui_snapshot="$2" refreshed
  local tui_cpu_total=0 tui_cpu_free=0 tui_new_cpu='CPU: -' tui_new_summary tui_new_ram tui_new_uptime
  local tui_reset=$'\e[0m' tui_bold=$'\e[1m' tui_selected=$'\e[1m'
  local tui_accent='' tui_muted='' tui_border='' tui_good='' tui_warn='' tui_bad=''
  local tui_h='-' tui_fill='#' tui_dot='*' tui_pointer='>' tui_chevron='>'
  local -a tui_ids=() tui_labels=() tui_hits=() tui_info=()
  local -a tui_parts_source=() tui_parts_item=() tui_parts_chip=() tui_parts_arrow=()
  local -a tui_static=() tui_row_source=() tui_row_body=() tui_art=()
  TUI_ANSWER=''
  # Подстановка команд не должна менять tty активной родительской сессии.
  [[ ${tui_active:-0} != 1 || ${TUI_SESSION_PID:-$BASHPID} == "$BASHPID" ]] || return 1
  if [[ ! -t 0 || ! -t 1 || -z ${TERM:-} || $TERM == dumb ]]; then
    printf '%s\n' 'TUI: терминал недоступен. Запустите z2r без --tui.' >&2
    return 1
  fi
  if [[ ! ${TUI_MOUSE+x} ]]; then
    case $TERM in linux|vt[0-9]*) TUI_MOUSE=${Z2R_TUI_MOUSE:-0} ;; *) TUI_MOUSE=${Z2R_TUI_MOUSE:-1} ;; esac
  fi
  [[ ${Z2R_TUI_ASCII:-0} == 1 || ${#tui_utf8} != 1 ]] || {
    tui_h='─' tui_fill='━' tui_dot='•' tui_pointer='▸' tui_chevron='›'
    tui_tl='╭' tui_tr='╮' tui_bl='╰' tui_br='╯' tui_v='│'
  }
  tui_theme
  [[ $tui_aliases != ' 22 44 ' ]] || tui_dashboard=1
  tui_clean "$tui_title"; tui_title=$tui_cleaned
  if (( tui_dashboard )); then tui_concept=main; TUI_DELETE_CHOICE=''
  elif [[ $tui_title == 'Управление доменами' ]]; then tui_concept=domains
  elif [[ $tui_reader == supersweep_report_cli ]]; then tui_concept=progress
  else tui_concept=submenu; fi
  if [[ -n $tui_concept ]]; then tui_mocha; fi
  if [[ -n $tui_reader ]]; then
    tui_snapshot=$("$tui_reader") || { tui_restore; return 1; }
    tui_follow=${tui_follow_initial:-1}
  fi
  tui_load_rows "$tui_snapshot" "${4:-}" || { tui_restore; return 1; }
  if (( tui_follow )); then tui_index=$((tui_count - 1)); fi
  while IFS= read -r line; do
    tui_clean "${line:0:4096}"; tui_info+=("$tui_cleaned")
  done <<< "${3:-}"
  tui_summary=${tui_info[0]}
  if (( tui_dashboard )); then
    while IFS= read -r line; do
      [[ $line == *'│'* ]] || continue
      tui_clean "${line%%│*}"
      tui_art+=("$tui_cleaned")
    done <<< "${7:-}"
    tui_cpu_sample
    tui_tick=$SECONDS
  fi

  if ! tui_session_resume; then
    printf '%s\n' 'TUI: не удалось настроить терминал. Классический интерфейс: z2r.' >&2
    rc=1
  else
    if (( tui_resize )); then
      tui_resize=0
      if tui_size; then tui_previous=(); printf '\e[2J'; fi
    fi
    tui_render
    while (( ! tui_signal )); do
      # Не ждём таймер: если очередь ввода пуста, показываем результат сразу.
      # При удержании клавиши/колеса ограничиваем размер пакета.
      if (( tui_pending >= 24 )) || { (( tui_pending || tui_stats_dirty )) && ! read -t 0; }; then tui_render; fi
      tui_read_key
      (( ! tui_signal )) || break
      if (( tui_resize )); then
        tui_resize=0; tui_pressed=''
        if tui_size; then
          tui_previous=()
          tui_parts_source=()
          tui_static=() tui_row_source=() tui_row_body=()
          printf '\e[2J'
          tui_render
        fi
        [[ $tui_key != '<'* ]] || continue
      fi
      if (( tui_dashboard && SECONDS - tui_tick >= 5 )); then
        tui_tick=$SECONDS
        tui_dashboard_tick
        if [[ $tui_new_summary != "$tui_summary" || $tui_new_uptime != "${tui_info[3]}" || \
              $tui_new_ram != "${tui_info[4]}" || $tui_new_cpu != "${tui_info[5]}" ]]; then
          tui_summary=$tui_new_summary; tui_info[0]=$tui_new_summary
          tui_info[3]=$tui_new_uptime; tui_info[4]=$tui_new_ram; tui_info[5]=$tui_new_cpu
          tui_static=()
          tui_stats_dirty=1
        fi
      fi
      if (( tui_follow && ! tui_search && SECONDS - tui_tick >= 4 )); then
        tui_tick=$SECONDS
        if refreshed=$("$tui_reader") && [[ $refreshed != "$tui_snapshot" ]]; then
          tui_snapshot=$refreshed
          tui_load_rows "$tui_snapshot" ''
          tui_index=$((tui_count - 1)); tui_pressed=''
          tui_render
          [[ $tui_key != '<'* ]] || continue
        fi
      fi
      [[ -n $tui_key ]] || continue
      old="$tui_index/$tui_digits/$tui_search/$tui_query/$tui_follow"
      if [[ $tui_key == '<'* ]]; then
        # Клик должен видеть актуальные hitbox, колесо от них не зависит.
        case $tui_key in
          '<0;'*) if (( tui_pending )); then tui_render; fi ;;
        esac
        tui_mouse_event "$tui_key"
      fi
      if [[ $tui_key == eof ]]; then rc=1; break; fi
      if (( tui_cols < 40 || tui_rows < 12 )); then
        case $tui_key in q|back) TUI_ANSWER=0; break ;; *) continue ;; esac
      fi
      if [[ -n $tui_modal ]]; then
        case $tui_key in
          back|q|modal0) TUI_DELETE_CHOICE=0 ;;
          modal5) TUI_DELETE_CHOICE=5 ;;
          enter|' ') TUI_DELETE_CHOICE=$tui_modal_focus ;;
          up|down|tab) tui_modal_focus=$((5-tui_modal_focus)); tui_render ;;
          0|5) tui_modal_focus=$tui_key; tui_render ;;
        esac
        if [[ -n ${TUI_DELETE_CHOICE:-} ]]; then TUI_ANSWER=$tui_modal_action; break; fi
        continue
      fi
      if (( tui_detail )); then
        case $tui_key in
          i|q|back|enter) tui_detail=0 ;;
          up) tui_detail_offset=$((tui_detail_offset - 1)) ;;
          down) tui_detail_offset=$((tui_detail_offset + 1)) ;;
          pageup) tui_detail_offset=$((tui_detail_offset - tui_window)) ;;
          pagedown) tui_detail_offset=$((tui_detail_offset + tui_window)) ;;
          *) continue ;;
        esac
        tui_render; continue
      fi
      if (( tui_search )); then
        case $tui_key in
          enter|back) tui_search=0; tui_digits=''; tui_render; continue ;;
          backspace) tui_query=${tui_query%?} ;;
          ?) if (( ${#tui_query} < 48 )); then
               tui_clean "$tui_key"; tui_query+=$tui_cleaned
             fi ;;
          *) continue ;;
        esac
        for ((i=0; i<tui_count; i++)); do
          if [[ -n ${tui_ids[i]} && ${tui_labels[i],,} == *"${tui_query,,}"* ]]; then tui_index=$i; break; fi
        done
      else
        case $tui_key in
          q|back) TUI_ANSWER=0; break ;;
          m) if [[ ${TUI_MOUSE:-${Z2R_TUI_MOUSE:-1}} == 0 ]]; then TUI_MOUSE=1; else TUI_MOUSE=0; fi
             tui_pressed=''; tui_mouse_mode; tui_render; continue ;;
          f) if [[ -n $tui_reader ]]; then
               tui_follow=$((1 - tui_follow)); tui_tick=$((SECONDS - 4))
               if (( tui_follow )); then tui_index=$((tui_count - 1)); fi
             fi ;;
          i) tui_detail=1; tui_detail_offset=0; tui_follow=0; tui_pressed=''; tui_render; continue ;;
          /) tui_search=1; tui_query=''; tui_digits=''; tui_follow=0 ;;
          [0-9]) if [[ -z $tui_reader ]] && (( ${#tui_digits} < 6 )); then tui_digits+=$tui_key; fi ;;
          backspace) tui_digits=${tui_digits%?} ;;
          up) tui_follow=0; tui_digits=''; tui_move -1 ;; down) tui_follow=0; tui_digits=''; tui_move 1 ;;
          pageup) tui_follow=0; tui_digits=''; tui_move "-$tui_window" ;; pagedown) tui_follow=0; tui_digits=''; tui_move "$tui_window" ;;
          home) tui_follow=0; tui_digits=''; tui_move "-$tui_count" ;; end) tui_follow=0; tui_digits=''; tui_move "$tui_count" ;;
          enter|' ')
            [[ -z $tui_reader ]] || continue
            if [[ -n $tui_digits ]]; then
              for ((i=0; i<tui_count; i++)); do
                [[ ${tui_ids[i]} != "$tui_digits" ]] || { tui_index=$i; TUI_ANSWER=$tui_digits; break; }
              done
              if [[ $tui_aliases == *" $tui_digits "* ]]; then TUI_ANSWER=$tui_digits; fi
              tui_digits=''
            else
              TUI_ANSWER=${tui_ids[tui_index]}
            fi
            if (( tui_dashboard )); then
              case $TUI_ANSWER in
                4) tui_modal=${tui_confirm_all:-} ;;
                44) tui_modal=${tui_confirm_one:-} ;;
              esac
            fi
            if [[ -n $tui_modal ]]; then
              tui_modal_action=$TUI_ANSWER; TUI_ANSWER=''; tui_pressed=''
              for ((i=0; i<tui_count; i++)); do
                [[ ${tui_ids[i]} != 4 ]] || { tui_index=$i; break; }
              done
              tui_clean "$tui_modal"; tui_modal=$tui_cleaned
              tui_render; continue
            fi
            [[ -z $TUI_ANSWER ]] || break ;;
        esac
      fi
      if [[ $old != "$tui_index/$tui_digits/$tui_search/$tui_query/$tui_follow" ]]; then
        # Откладываем только рисование, не изменения положения списка.
        tui_scroll_to_index
        tui_pending=$((tui_pending+1))
      fi
    done
  fi
  if (( rc || tui_signal )) || [[ " ${8:-} " != *" $TUI_ANSWER "* ]]; then tui_restore; fi
  (( ! tui_signal )) || exit "$tui_signal"
  return "$rc"
}
