# This repository, including its original source code and implementation, is licensed under GNU GPL v3.0; see LICENSE for the full terms. Redistribution, modification, and reuse must comply with that license and preserve applicable copyright and license notices. Unauthorized copying, including verbatim code copying or presenting this repository implementation or operating logic as your own, may be reported to the relevant hosting platforms.
# submenus.sh
# Единый стиль: loop + return на 0/Enter

# Путь к живому config (для чтения max-стратегий профилей).
client_scopes_cfg() {
  printf '%s\n' "${ZAPRET2_ROOT:-/opt/zapret2}/config"
}

# --- Client scopes: вывод состояния (общий для меню и будущих вызовов) ---

client_scopes_print_header() {
  local mode
  echo -e "${cyan}--- Client scopes ---${plain}"
  mode="$(client_scope_mode_text)"
  if [ "$mode" = "включен" ]; then
    echo -e "Режим: ${green}включен${plain}"
  else
    echo -e "Режим: ${red}выключен${plain}"
  fi
}

# Ширина строки при выводе локов (перенос длинных списков; ориентир — 80-колоночный терминал).
CLIENT_SCOPES_WRAP_WIDTH=76

# Короткие имена профилей для компактного вывода локов (полные — config_profile_title).
_client_scopes_profile_label() {
  case "$1" in
    1) echo "YouTube" ;;
    2) echo "Googlevideo" ;;
    3) echo "RKN" ;;
    4) echo "Discord" ;;
    5) echo "QUIC" ;;
    6) echo "UDP Voice" ;;
    7) echo "UDP Games" ;;
    8) echo "Fallback TLS" ;;
    9) echo "Fallback HTTP" ;;
    *) echo "профиль $1" ;;
  esac
}

# Одна запись лока в человекочитаемом виде: "YouTube/tls=28", "домен/tls=выкл".
# 0 — не номер стратегии, а «выключено»: диссинк для цели не применяется (VERDICT_PASS).
_client_scopes_lock_entry() {
  local target="$1" proto="$2" strat="$3" label
  case "$target" in
    [1-9]) label="$(_client_scopes_profile_label "$target")" ;;
    *) label="$target" ;;
  esac
  if [ "$strat" = 0 ]; then
    strat="выкл"
  fi
  printf '%s/%s=%s\n' "$label" "$proto" "$strat"
}

# Перенос записей (по одной в строке на входе) в строки не шире $1.
# $2 — префикс первой строки (например, "домены (23): ").
_client_scopes_wrap_entries() {
  local width="${1:-76}" prefix="${2:-}" line="" entry first=1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    if [ "$first" = 1 ]; then
      entry="${prefix}${entry}"
      first=0
    fi
    if [ -z "$line" ]; then
      line="$entry"
    elif [ "$(( ${#line} + ${#entry} + 2 ))" -le "$width" ]; then
      line="$line, $entry"
    else
      printf '%s\n' "$line"
      line="$entry"
    fi
  done
  if [ -n "$line" ]; then
    printf '%s\n' "$line"
  fi
  return 0
}

# Однострочная сводка локов scope с именами профилей и «выкл» вместо 0.
_client_scopes_lock_line() {
  local scope="$1" tab target proto strat out=""
  tab="$(printf '\t')"
  while IFS="$tab" read -r target proto strat; do
    if [ -n "$target" ]; then
      if [ -n "$out" ]; then
        out="$out, "
      fi
      out="$out$(_client_scopes_lock_entry "$target" "$proto" "$strat")"
    fi
  done <<< "$(client_scope_scope_locks "$scope" 2>/dev/null)"
  printf '%s\n' "$out"
}

# Блок локов одного scope: сперва профили (по номеру), затем домены (по алфавиту).
# У default доменных локов может быть много — список переносится по ширине.
_client_scopes_print_locks() {
  local scope="$1" tab target proto strat proles="" domains="" dcount
  tab="$(printf '\t')"
  while IFS="$tab" read -r target proto strat; do
    [ -n "$target" ] || continue
    case "$target" in
      [1-9]) proles="${proles}${target}${tab}${proto}${tab}${strat}
" ;;
      *) domains="${domains}${target}${tab}${proto}${tab}${strat}
" ;;
    esac
  done <<< "$(client_scope_scope_locks "$scope" 2>/dev/null)"
  [ -n "${proles}${domains}" ] || return 0
  echo ""
  echo -e "  ${cyan}Локи (${scope}):${plain}"
  if [ -n "$proles" ]; then
    printf '%s' "$proles" | LC_ALL=C sort | while IFS="$tab" read -r target proto strat; do
      if [ -n "$target" ]; then
        _client_scopes_lock_entry "$target" "$proto" "$strat"
      fi
    done | _client_scopes_wrap_entries "$CLIENT_SCOPES_WRAP_WIDTH" | sed 's/^/    /'
  fi
  if [ -n "$domains" ]; then
    dcount="$(printf '%s' "$domains" | grep -c .)"
    printf '%s' "$domains" | LC_ALL=C sort | while IFS="$tab" read -r target proto strat; do
      if [ -n "$target" ]; then
        _client_scopes_lock_entry "$target" "$proto" "$strat"
      fi
    done | _client_scopes_wrap_entries "$CLIENT_SCOPES_WRAP_WIDTH" "домены ($dcount): " | sed 's/^/    /'
  fi
  return 0
}

# Таблица: scope / IP. Локи — блоками под таблицей: у default это все локи
# оркестра (профили + домены), в одну строку они не помещаются.
# Данные — из client_scope_table / client_scope_scope_locks (orchestra_state.sh).
client_scopes_print_table() {
  local scope ips
  echo ""
  printf '  %-10s %s\n' "Scope" "IP"
  # Нормализация в ровно 2 колонки: read с IFS=таб схлопывает пустое поле,
  # и при IP="" локи попадали бы в колонку IP.
  while IFS="$(printf '\t')" read -r scope ips; do
    [ -n "$scope" ] || continue
    if [ "$scope" = default ]; then
      ips="все клиенты"
    elif [ -z "$ips" ]; then
      ips="—"
    fi
    printf '  %-10s %s\n' "$scope" "$ips"
  done <<< "$(client_scope_table | awk -F '\t' '{ print $1 "\t" $2 }')"
  while read -r scope; do
    if [ -n "$scope" ]; then
      _client_scopes_print_locks "$scope"
    fi
  done <<< "$(client_scope_table | cut -f1)"
  return 0
}

# Значение scoped-лока или пусто, если записи нет. В отличие от
# orch_scoped_locked_get, не подменяет «нет записи» на 0 — для сброса
# нужен именно факт отсутствия записи.
_client_scopes_scoped_value() {
  local scope="$1" profile="$2" proto="$3" file
  if [ "$scope" != default ]; then
    file="$(_orch_scope_lock_file "$scope")" || return 0
    [ -f "$file" ] || return 0
    awk -F '\t' -v pr="$profile" -v po="$proto" '$1==pr && $2==po {print $3; exit}' "$file"
  else
    [ -f "$ORCH_LOCK_FILE" ] || return 0
    awk -F '\t' -v pr="$profile" -v po="$proto" '
      $1==pr && $2==po && NF==3 {print $3; exit}
      $1==pr && po=="tls" && NF==2 {print $2; exit}
    ' "$ORCH_LOCK_FILE"
  fi
}

# Краткая подсказка «tls=28», «http=выкл», «udp=2 от default» (наследованный
# лок показывается со source-пометкой, 0 — как «выкл»).
_client_scopes_lock_hint() {
  local scope="$1" profile="$2" proto="$3" v src=""
  v="$(_client_scopes_scoped_value "$scope" "$profile" "$proto")"
  if [ -z "$v" ] && [ "$scope" != default ]; then
    v="$(_client_scopes_scoped_value default "$profile" "$proto")"
    src=" от default"
  fi
  if [ -z "$v" ]; then
    printf '%s=—' "$proto"
  else
    if [ "$v" = 0 ]; then
      v="выкл"
    fi
    printf '%s=%s%s' "$proto" "$v" "$src"
  fi
}

# Выбор scope из таблицы. Результат — $CLIENT_SCOPE_ASK_RESULT.
# $1 — опциональный preset (вопрос пропускается). 1 — отмена.
client_scopes_ask_scope() {
  local preset="${1:-}" ans list count scope
  if [ -n "$preset" ]; then
    CLIENT_SCOPE_ASK_RESULT="$preset"
    return 0
  fi
  list="$(client_scope_table | cut -f1)"
  count=0
  while IFS= read -r scope; do
    [ -n "$scope" ] || continue
    count=$((count + 1))
    if [ "$scope" = "default" ]; then
      submenu_item "$count" "default — все клиенты"
    else
      submenu_item "$count" "$scope"
    fi
  done <<< "$list"
  while true; do
    read -re -p "Выберите scope (1..$count, или mark:N, 0 — назад): " ans || return 1
    case "$ans" in
      0) return 1 ;;
      default) CLIENT_SCOPE_ASK_RESULT="default"; return 0 ;;
      mark:*)
        if client_scope_mark_validate "$ans" && printf '%s\n' "$list" | grep -Fqx "$ans"; then
          CLIENT_SCOPE_ASK_RESULT="$ans"
          return 0
        fi
        echo -e "${red}Такой клиент не найден.${plain}" ;;
      *)
        if ui_is_number_in_range "$ans" 1 "$count"; then
          CLIENT_SCOPE_ASK_RESULT="$(sed -n "${ans}p" <<< "$list")"
          return 0
        fi
        echo -e "${red}Неверный ввод.${plain}" ;;
    esac
  done
}

# LAN-мосты, из ARP-таблицы которых берём список устройств:
# Keenetic — br0 (и дополнительные brN), OpenWRT — br-lan.
client_scopes_lan_ifaces() {
  local b
  for b in br0 br-lan br1 br2; do
    if [ -d "/sys/class/net/$b" ]; then
      printf '%s\n' "$b"
    fi
  done
}

# IP устройств из ARP-таблицы LAN-мостов. Неполные записи (нулевой MAC)
# и уже привязанные к mark IP пропускаются.
client_scopes_lan_ip_list() {
  local iface ip
  for iface in $(client_scopes_lan_ifaces); do
    awk -v dev="$iface" '$6 == dev && $4 != "00:00:00:00:00:00" {print $1}' /proc/net/arp 2>/dev/null
  done | sort -u | while IFS= read -r ip; do
      if [ -n "$ip" ] && [ -z "$(client_scope_ip_get "$ip" 2>/dev/null)" ]; then
        printf '%s\n' "$ip"
      fi
    done
  return 0
}

# Ввод IP клиента: вручную или выбором из найденных устройств (ARP).
# Результат — $CLIENT_SCOPE_ASK_IP. 1 — отмена.
_client_scopes_arp_draw() {
  local ip n=0
  echo "Найденные устройства (ARP):"
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    n=$((n + 1))
    submenu_item "$n" "$ip"
  done <<< "$list"
}

client_scopes_ask_ip() {
  local ip ans list count
  while true; do
    read -re -p "IP клиента (Enter — выбрать из найденных устройств, 0 — отмена): " ip || return 1
    case "$ip" in
      0) return 1 ;;
      "")
        list="$(client_scopes_lan_ip_list)"
        count=$(printf '%s\n' "$list" | awk 'NF {n++} END {print n+0}')
        if [ "$count" -eq 0 ]; then
          echo -e "${yellow}В ARP-таблице подходящих устройств не найдено — введите IP вручную.${plain}"
          continue
        fi
        ui_menu_read 'Выберите устройство' _client_scopes_arp_draw 0 "Выберите устройство (1..$count, 0 — ввести вручную): "
        ans=$MENU_ANSWER
        [ -n "$ans" ] || return 1
        case "$ans" in
          0) continue ;;
          *)
            if ui_is_number_in_range "$ans" 1 "$count"; then
              CLIENT_SCOPE_ASK_IP="$(sed -n "${ans}p" <<< "$list")"
              return 0
            fi
            echo -e "${red}Неверный ввод.${plain}" ;;
        esac
        continue
        ;;
      *)
        if client_scope_ip_validate "$ip"; then
          CLIENT_SCOPE_ASK_IP="$ip"
          return 0
        fi
        echo -e "${red}Некорректный IP-адрес.${plain}" ;;
    esac
  done
}

# Выбор mark: нумерованный список существующих групп (с их IP), «Новая группа»
# (авто — следующий свободный со 2-го: mark:1 зарезервирован под роутер)
# или ручной номер. Результат — $CLIENT_SCOPE_ASK_MARK. 1 — отмена.
client_scopes_ask_mark() {
  local next list count extra ans n ips scope
  if ! next="$(client_scope_next_mark)"; then
    next=""
    echo -e "${yellow}Свободных mark нет — можно добавить только в существующую группу.${plain}"
  fi
  while true; do
    list="$(client_scope_table | awk -F '\t' '$1 ~ /^mark:/ {print $1}')"
    count=0
    echo "Группы клиентов:"
    while IFS= read -r scope; do
      [ -n "$scope" ] || continue
      count=$((count + 1))
      ips="$(awk -F '\t' -v sc="$scope" '$1==sc { printf "%s%s", sep, $2; sep="," }' "$(client_scope_map_file)" 2>/dev/null)"
      if [ -n "$ips" ]; then
        submenu_item "$count" "$scope ($ips)"
      else
        submenu_item "$count" "$scope"
      fi
    done <<< "$list"
    if [ -n "$next" ]; then
      extra=$((count + 1))
      submenu_item "$extra" "Новая группа ($next)"
      read -re -p "Выберите группу (1..$count, Enter - новая $next, mark:N - вручную, 0 — отмена): " ans || return 1
      [ -n "$ans" ] || ans="$extra"
    else
      extra=0
      read -re -p "Выберите группу (1..$count, mark:N - вручную, 0 — отмена): " ans || return 1
      if [ -z "$ans" ]; then
        echo -e "${yellow}Свободных mark нет — выберите существующую группу или введите mark:N вручную.${plain}"
        continue
      fi
    fi
    case "$ans" in
      0) return 1 ;;
    esac
    if [ "$extra" != 0 ] && [ "$ans" = "$extra" ]; then
      CLIENT_SCOPE_ASK_MARK="$next"
      return 0
    fi
    if ui_is_number_in_range "$ans" 1 "$count"; then
      CLIENT_SCOPE_ASK_MARK="$(sed -n "${ans}p" <<< "$list")"
      return 0
    fi
    # Ручной ввод: mark:N или число — существующая группа или новая с номером.
    case "$ans" in
      mark:*) ;;
      [0-9]*) ans="mark:$ans" ;;
      *)
        echo -e "${red}Неверный ввод.${plain}"
        continue
        ;;
    esac
    n="${ans#mark:}"
    if [ "$n" = "1" ]; then
      echo -e "${yellow}mark:1 зарезервирован для собственного трафика роутера — выберите другой номер.${plain}"
      continue
    fi
    if ! client_scope_mark_validate "$ans"; then
      echo -e "${red}Некорректный mark (ожидается mark:N).${plain}"
      continue
    fi
    CLIENT_SCOPE_ASK_MARK="$ans"
    return 0
  done
}

# Выбор scope для меню стратегий: существующий (default/mark:N) или создание
# нового клиента IP → mark. Результат — $CLIENT_SCOPE_ASK_RESULT. 1 — отмена.
_client_scopes_strategy_scope_draw() {
  client_scopes_print_header
  echo ""
  local scope count=0
  while IFS= read -r scope; do
    [ -n "$scope" ] || continue
    count=$((count + 1))
    if [ "$scope" = "default" ]; then
      submenu_item "$count" "default — все клиенты"
    else
      submenu_item "$count" "$scope"
    fi
  done <<< "$list"
  extra=$((count + 1))
  del=$((count + 2))
  submenu_item "$extra" "Новый клиент (IP → mark)"
  submenu_item "$del" "Удалить клиента"
}

client_scopes_ask_scope_for_strategies() {
  local list count extra del ans scope ip
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    list="$(client_scope_table | cut -f1)"
    count=$(printf '%s\n' "$list" | awk 'NF {n++} END {print n+0}')
    extra=$((count + 1)); del=$((count + 2))
    ui_menu_read "Стратегии для клиента" _client_scopes_strategy_scope_draw 0 "Стратегии для клиента (1..$del, 0 — назад): "
    ans=$MENU_ANSWER
    case "$ans" in
      0) return 1 ;;
      "$del")
        client_scopes_wizard_remove
        continue
        ;;
      "$extra")
        if ! client_scopes_ask_ip; then
          continue
        fi
        ip="$CLIENT_SCOPE_ASK_IP"
        if ! client_scopes_ask_mark; then
          continue
        fi
        if client_scope_ip_add "$ip" "$CLIENT_SCOPE_ASK_MARK"; then
          echo -e "${green}Сохранено: $ip → $CLIENT_SCOPE_ASK_MARK.${plain}"
          CLIENT_SCOPE_ASK_RESULT="$CLIENT_SCOPE_ASK_MARK"
          return 0
        fi
        echo -e "${red}Не удалось сохранить маппинг (проверьте IP и firewall backend).${plain}"
        continue
        ;;
      *)
        if ui_is_number_in_range "$ans" 1 "$count"; then
          CLIENT_SCOPE_ASK_RESULT="$(sed -n "${ans}p" <<< "$list")"
          return 0
        fi
        echo -e "${red}Неверный ввод.${plain}" ;;
    esac
  done
}

# Короткая строка «mark:82 (192.168.0.82)» для заголовка меню стратегий.
client_scopes_scope_label() {
  local scope="${1:-default}" ips
  if [ "$scope" = default ]; then
    printf '%s\n' "default (все клиенты)"
    return 0
  fi
  ips="$(client_scope_table | awk -F '\t' -v sc="$scope" '$1==sc {print $2; exit}')"
  if [ -n "$ips" ]; then
    printf '%s (%s)\n' "$scope" "$ips"
  else
    printf '%s\n' "$scope"
  fi
}

# Выбор профиля (1..7 — основные профили со стратегиями), с текущими локами.
# $1 — scope, для которого показываем локи. Результат — $CLIENT_SCOPE_ASK_PROFILE.
# 1 — отмена.
_client_scopes_profile_draw() {
  for p in 1 2 3 4 5 6 7; do
    max="$(config_profile_max_strategy "$p" "$cfg" 2>/dev/null || echo 0)"
    hint="$(_client_scopes_locks_hint "$profile_scope" "$p")"
    if [ -n "$hint" ]; then
      submenu_item "$p" "$(config_profile_title "$p") [$max] — $hint"
    else
      submenu_item "$p" "$(config_profile_title "$p") [$max]"
    fi
  done
}

client_scopes_ask_profile() {
  local p max ans cfg hint
  cfg="$(client_scopes_cfg)"
  local profile_scope="${1:-default}"
  if [[ ${Z2R_TUI_MODE:-0} != 1 ]]; then _client_scopes_profile_draw; fi
  while true; do
    if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
      ui_menu_read 'Выберите профиль' _client_scopes_profile_draw; ans=$MENU_ANSWER
    else
      read -re -p "Выберите профиль (1..7, 0 — назад): " ans || return 1
    fi
    if ui_is_number_in_range "$ans" 1 7; then
      CLIENT_SCOPE_ASK_PROFILE="$ans"
      return 0
    fi
    case "$ans" in 0) return 1 ;; esac
    echo -e "${red}Неверный ввод.${plain}"
  done
}

# Текущие локи профиля одной строкой: "tls=выкл, http=28 от default".
_client_scopes_locks_hint() {
  local scope="$1" profile="$2" proto hint=""
  for proto in $(config_profile_proto_list "$profile"); do
    if [ -n "$hint" ]; then
      hint="$hint, "
    fi
    hint="$hint$(_client_scopes_lock_hint "$scope" "$profile" "$proto")"
  done
  printf '%s\n' "$hint"
}

# Выбор протокола. Если у профиля их несколько — можно оба сразу.
# Результат — $CLIENT_SCOPE_ASK_PROTO (один протокол или список через пробел).
# 1 — отмена.
_client_scopes_proto_draw() {
  i=1
  for proto in $list; do
    submenu_item "$i" "$proto"
    i=$((i + 1))
  done
  submenu_item "$((n + 1))" "оба протокола"
}

client_scopes_ask_proto() {
  local list="$1" proto ans n=0 i=1
  for proto in $list; do n=$((n + 1)); done
  if [ "$n" -eq 1 ]; then
    CLIENT_SCOPE_ASK_PROTO="$list"
    return 0
  fi
  if [[ ${Z2R_TUI_MODE:-0} != 1 ]]; then _client_scopes_proto_draw; fi
  while true; do
    if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
      ui_menu_read 'Протокол' _client_scopes_proto_draw "$((n + 1))"; ans=$MENU_ANSWER
    else
      read -re -p "Протокол (1..$((n + 1)), Enter - оба, 0 — назад): " ans || return 1
    fi
    if [ -z "$ans" ] || [ "$ans" = "$((n + 1))" ]; then
      CLIENT_SCOPE_ASK_PROTO="$list"
      return 0
    fi
    if ui_is_number_in_range "$ans" 1 "$n"; then
      i=1
      for proto in $list; do
        if [ "$i" -eq "$ans" ]; then
          CLIENT_SCOPE_ASK_PROTO="$proto"
          return 0
        fi
        i=$((i + 1))
      done
    fi
    case "$ans" in 0) return 1 ;; esac
    echo -e "${red}Неверный ввод.${plain}"
  done
}

# Выбор стратегии по конвенции проекта: 0 - выкл диссинка, Enter - без
# изменений. C — сброс лока (удалить запись, наследовать default).
# $1 — профиль, $2 — список протоколов, $3 — scope.
# Результат — $CLIENT_SCOPE_ASK_STRATEGY (число 1..max, 0 или "clear").
# 1 — отмена (ничего не сохраняется).
client_scopes_ask_strategy() {
  local profile="$1" proto_list="$2" scope="$3"
  local max ans cfg proto hint_line
  cfg="$(client_scopes_cfg)"
  max="$(config_profile_max_strategy "$profile" "$cfg" 2>/dev/null || echo 0)"
  hint_line=""
  for proto in $proto_list; do
    if [ -n "$hint_line" ]; then
      hint_line="$hint_line, "
    fi
    hint_line="$hint_line$(_client_scopes_lock_hint "$scope" "$profile" "$proto")"
  done
  echo "Сейчас: $hint_line"
  while true; do
    read -re -p "Номер стратегии 1..$max (0 - выкл диссинка, C - сброс, Enter - без изменений): " ans || return 1
    [ -n "$ans" ] || return 1
    case "$ans" in
      0)
        CLIENT_SCOPE_ASK_STRATEGY="0"
        return 0 ;;
      c|C|с|С)
        CLIENT_SCOPE_ASK_STRATEGY="clear"
        return 0 ;;
    esac
    if ui_is_number_in_range "$ans" 1 "$max"; then
      CLIENT_SCOPE_ASK_STRATEGY="$ans"
      return 0
    fi
    echo -e "${red}Неверный ввод.${plain}"
  done
}

# Мастер: добавить клиента (IP → mark) с автоназначением mark.
client_scopes_wizard_add() {
  local ip scope ans
  if ! client_scopes_ask_ip; then
    return 1
  fi
  ip="$CLIENT_SCOPE_ASK_IP"
  scope="$(client_scope_ip_get "$ip")"
  if [ -n "$scope" ]; then
    echo "У IP уже есть scope $scope."
    read -re -p "Изменить? (y/N): " ans || return 0
    case "$ans" in
      y|Y|да|Д|д) ;;
      *) return 0 ;;
    esac
  fi
  if ! client_scopes_ask_mark; then
    return 1
  fi
  scope="$CLIENT_SCOPE_ASK_MARK"
  if ! client_scope_ip_add "$ip" "$scope"; then
    echo -e "${red}Не удалось сохранить маппинг (проверьте IP, scope и firewall backend).${plain}"
    return 1
  fi
  echo -e "${green}Сохранено: $ip → $scope.${plain}"
  if [ "$(client_scope_mode_text)" != "включен" ]; then
    read -re -p "Включить Client scopes? (y/N): " ans || return 0
    case "$ans" in
      y|Y|да|Д|д)
        if client_scope_mode_set 1; then
          echo -e "${green}Client scopes включены.${plain}"
        else
          echo -e "${red}Не удалось включить режим.${plain}"
        fi
        ;;
    esac
  fi
  read -re -p "Настроить lock для этого клиента? (y/N): " ans || return 0
  case "$ans" in
    y|Y|да|Д|д) client_scopes_wizard_lock "$scope" ;;
  esac
}

# Мастер: настроить lock (scope → профиль → протокол(ы) → стратегия).
# $1 — опциональный preset scope (таблица не печатается, scope не спрашивается).
client_scopes_wizard_lock() {
  local scope profile proto_list proto strategy saved
  if [ -z "${1:-}" ]; then
    client_scopes_print_table
    if ! client_scopes_ask_scope; then
      return 0
    fi
  else
    client_scopes_ask_scope "$1" || return 0
  fi
  scope="$CLIENT_SCOPE_ASK_RESULT"
  if ! client_scopes_ask_profile "$scope"; then
    return 0
  fi
  profile="$CLIENT_SCOPE_ASK_PROFILE"
  if ! client_scopes_ask_proto "$(config_profile_proto_list "$profile")"; then
    echo -e "${red}Не удалось определить протоколы профиля $profile.${plain}"
    return 1
  fi
  proto_list="$CLIENT_SCOPE_ASK_PROTO"
  if ! client_scopes_ask_strategy "$profile" "$proto_list" "$scope"; then
    return 0
  fi
  strategy="$CLIENT_SCOPE_ASK_STRATEGY"
  for proto in $proto_list; do
    if [ "$strategy" = clear ]; then
      if ! orch_scoped_locked_clear "$scope" "$profile" "$proto"; then
        echo -e "${red}Не удалось сбросить lock ($proto).${plain}"
        return 1
      fi
    elif ! orch_scoped_locked_set "$scope" "$profile" "$proto" "$strategy"; then
      echo -e "${red}Не удалось сохранить lock ($proto): некорректные параметры или конфликт.${plain}"
      return 1
    fi
  done
  if [ "$strategy" = clear ]; then
    if [ "$scope" = default ]; then
      echo -e "${green}Lock сброшен: профиль $profile ($(config_profile_title "$profile")) вернётся к авторотации оркестра.${plain}"
    else
      echo -e "${green}Lock сброшен: $scope / профиль $profile ($(config_profile_title "$profile")) наследует default.${plain}"
    fi
  else
    saved="$strategy"
    if [ "$strategy" = 0 ]; then
      saved="выкл (диссинк не применяется)"
    fi
    echo -e "${green}Lock сохранён: $scope / профиль $profile ($(config_profile_title "$profile")) / $proto_list → $saved.${plain}"
  fi
  echo "Lock'и scope: $(_client_scopes_lock_line "$scope")"
}

# Мастер: удалить клиента (все IP scope + опционально его lock'и).
# Удалить все локи scope (per-mark файл целиком / default-строки не трогаем).
client_scopes_clear_scope_locks() {
  local scope="$1" prof pproto rc=0
  while IFS="$(printf '\t')" read -r prof pproto _; do
    [ -n "$prof" ] || continue
    orch_scoped_locked_clear "$scope" "$prof" "$pproto" || rc=1
  done <<< "$(client_scope_scope_locks "$scope")"
  return "$rc"
}

_client_scopes_remove_ip_draw() {
  echo "В группе $scope несколько IP:"
  local count=0 ip
  for ip in $ips; do
    count=$((count + 1))
    submenu_item "$count" "$ip"
  done
  submenu_item "$((count + 1))" "Удалить всю группу (все IP и локи)"
  submenu_item "$((count + 2))" "Сбросить локи группы (IP останутся)"
}

client_scopes_wizard_remove() {
  local scope ans ip was_enabled was_running=0 rc ips count choice rest
  client_scopes_print_table
  if [ -z "$(client_scope_table | cut -f1 | grep '^mark:')" ]; then
    echo -e "${yellow}Нет клиентов для удаления.${plain}"
    return 0
  fi
  if ! client_scopes_ask_scope; then
    return 0
  fi
  scope="$CLIENT_SCOPE_ASK_RESULT"
  case "$scope" in
    default)
      echo -e "${yellow}default — это все клиенты, удалять нечего. Выберите mark:N.${plain}"
      return 0 ;;
  esac
  # В группе несколько IP — можно удалить один, не трогая остальных.
  ips="$(awk -F '\t' -v sc="$scope" '$1==sc {print $2}' "$(client_scope_map_file)" 2>/dev/null)"
  count=0
  for ip in $ips; do
    count=$((count + 1))
  done
  if [ "$count" -gt 1 ]; then
    ui_menu_read "Удаление клиента: $scope" _client_scopes_remove_ip_draw 0 "Выберите действие (1..$((count + 2)), 0 — отмена): "
    choice=$MENU_ANSWER
    [ -n "$choice" ] || return 0
    case "$choice" in
      0) return 0 ;;
      "$((count + 2))")
        # Отдельный сброс локов: клиент остаётся, стратегии возвращаются
        # к default (наследованию).
        if [ -z "$(client_scope_scope_locks "$scope")" ]; then
          echo -e "${yellow}У группы $scope нет локов.${plain}"
          return 0
        fi
        read -re -p "Сбросить все локи $scope (стратегии вернутся к default)? (y/N): " ans || return 0
        case "$ans" in
          y|Y|да|Д|д)
            client_scopes_clear_scope_locks "$scope"
            echo -e "${green}Локи группы $scope сброшены — стратегии наследуются от default.${plain}"
            ;;
        esac
        return 0
        ;;
      "$((count + 1))") ;;   # вся группа — обычный путь ниже
      *)
        if ui_is_number_in_range "$choice" 1 "$count"; then
          ip="$(printf '%s\n' "$ips" | sed -n "${choice}p")"
          if client_scope_ip_remove "$ip"; then
            rest="$(awk -F '\t' -v sc="$scope" '$1==sc { printf "%s%s", sep, $2; sep="," }' "$(client_scope_map_file)" 2>/dev/null)"
            echo -e "${green}IP $ip удалён из группы $scope. Осталось: $rest${plain}"
          else
            echo -e "${red}Не удалось удалить $ip.${plain}"
            return 1
          fi
          return 0
        fi
        echo -e "${red}Неверный ввод.${plain}"
        return 0
        ;;
    esac
  fi
  # Очистка — самостоятельное действие: подтверждённое «да» применяется сразу,
  # даже если следующим вопросом отменить удаление IP/группы.
  if [ -n "$(client_scope_scope_locks "$scope")" ]; then
    read -re -p "Удалить lock'и этого клиента? (y/N): " ans || return 0
    case "$ans" in
      y|Y|да|Д|д)
        if client_scopes_clear_scope_locks "$scope"; then
          echo -e "${green}Lock'и клиента удалены — стратегии наследуются от default.${plain}"
        else
          echo -e "${red}Не удалось полностью удалить lock'и клиента.${plain}"
          return 1
        fi
        ;;
    esac
  fi
  read -re -p "Удалить $scope и все его IP? (y/N): " ans || return 0
  case "$ans" in
    y|Y|да|Д|д) ;;
    *) return 0 ;;
  esac
  was_enabled="$(client_scope_mode_text)"
  if [ -n "${ZAPRET2_INIT:-}" ] && zapret2_running; then
    was_running=1
  fi
  for ip in $(awk -F '\t' -v sc="$scope" '$1==sc {print $2}' "$(client_scope_map_file)"); do
    if ! client_scope_ip_remove "$ip"; then
      echo -e "${red}Не удалось удалить $ip.${plain}"
      return 1
    fi
  done
  echo -e "${green}Клиент $scope удалён.${plain}"
  # Последний клиент — не повод молча гасить режим: часто это часть
  # переформирования группы. Спрашиваем, дефолт — оставить включённым
  # (новый клиент подхватит правила автоматически).
  if [ "$was_enabled" = "включен" ] && [ -z "$(client_scope_ip_list)" ]; then
    read -re -p "Это был последний клиент — выключить режим Client scopes? (y/N): " ans || return 0
    case "$ans" in
      y|Y|да|Д|д)
        if client_scope_mode_set 0; then
          echo -e "${yellow}Режим Client scopes выключен.${plain}"
        else
          rc=$?
          [ "$was_running" = 1 ] && client_scope_daemon_reload 1 || true
          echo -e "${red}Не удалось выключить режим (сбой перезапуска nfqws2).${plain}"
          return "$rc"
        fi
        ;;
      *)
        echo -e "${yellow}Режим оставлен включённым: добавьте нового клиента — правила появятся автоматически.${plain}"
        ;;
    esac
  fi
}

# Пункт 11: сводка состояния + мастера.
_client_scopes_submenu_draw() {
  client_scopes_print_header
  client_scopes_print_table
  submenu_item "1" "Добавить клиента (IP → mark)" ""
  submenu_item "2" "Настроить клиента (lock)" ""
  submenu_item "3" "Удалить клиента" ""
  submenu_item "4" "Включить/выключить режим" ""
  submenu_item "0" "Назад" ""
}

client_scopes_submenu() {
  while true; do
    if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
      tui_select "Client scopes (Beta)" "$(_client_scopes_submenu_draw)" '' "${ans:-}" || TUI_ANSWER=0
      ans=$TUI_ANSWER
    else
      clear -x
      _client_scopes_submenu_draw
      read -re -p "Ваш выбор: " ans || return || return=""
    fi
    case "$ans" in
      1) client_scopes_wizard_add || true; pause_enter ;;
      2) client_scopes_wizard_lock || true; pause_enter ;;
      3) client_scopes_wizard_remove || true; pause_enter ;;
      4) client_scopes_toggle_mode || true; pause_enter ;;
      0|"") return ;;
      *) ui_invalid_input ;;
    esac
  done
}

client_scope_mode_text() {
  local cfg="${ZAPRET2_ROOT:-/opt/zapret2}/config"
  [ "$(config_get_var "$cfg" CLIENT_SCOPE_ENABLE 2>/dev/null || printf 0)" = 1 ] && printf 'включен' || printf 'выключен'
}

# Пункт 22: тонкая обёртка над централизованным setter'ом (config.sh).
toggle_client_scope_mode() {
  if [ "$(client_scope_mode_text)" = "включен" ]; then
    client_scope_mode_set 0 || return 1
    echo -e "${yellow}Client scopes (Beta) выключены.${plain}"
  else
    # Онбординг: включать нечего — добавляем первого клиента здесь же.
    # Иначе тупик: меню 1 показывает выбор клиента только при включённом
    # режиме, а включение требует хотя бы одного маппинга.
    if [ -z "$(client_scope_ip_list)" ]; then
      local ans
      echo -e "${yellow}Клиентов ещё нет — сначала добавим первого, затем включим режим.${plain}"
      read -re -p "Добавить клиента сейчас? (Y/n): " ans || return 1
      case "$ans" in
        n|N|нет|Н|н)
          echo "Включение отменено: добавьте IP-маппинг (пункт 23 или меню 1 после включения)."
          return 1
          ;;
      esac
      if ! client_scopes_ask_ip; then
        echo "Включение отменено."
        return 1
      fi
      if ! client_scopes_ask_mark; then
        echo "Включение отменено."
        return 1
      fi
      if ! client_scope_ip_add "$CLIENT_SCOPE_ASK_IP" "$CLIENT_SCOPE_ASK_MARK"; then
        echo -e "${red}Не удалось сохранить маппинг (проверьте IP и firewall backend).${plain}"
        return 1
      fi
      echo -e "${green}Сохранено: $CLIENT_SCOPE_ASK_IP → $CLIENT_SCOPE_ASK_MARK.${plain}"
    fi
    client_scope_mode_set 1 || { echo -e "${red}Не удалось включить Client scopes (Beta).${plain}"; return 1; }
    echo -e "${green}Client scopes (Beta) включены. Настройка стратегий — меню 1.${plain}"
  fi
}

# Пункт 4 внутри 11: переключение режима с подтверждением.
client_scopes_toggle_mode() {
  local current
  current="$(client_scope_mode_text)"
  if [ "$current" = "включен" ]; then
    read -re -p "Выключить Client scopes? (y/N): " ans || return 0
    case "$ans" in
      y|Y|да|Д|д)
        if client_scope_mode_set 0; then
          echo -e "${yellow}Client scopes выключены.${plain}"
        else
          echo -e "${red}Не удалось выключить режим.${plain}"
        fi
        ;;
    esac
  else
    read -re -p "Включить Client scopes? (y/N): " ans || return 0
    case "$ans" in
      y|Y|да|Д|д)
        if client_scope_mode_set 1; then
          echo -e "${green}Client scopes включены.${plain}"
        else
          echo -e "${red}Не удалось включить режим (нужен хотя бы один IP-маппинг).${plain}"
        fi
        ;;
    esac
  fi
}

#функция меню "1. Сменить стратегии"
_strategies_submenu_draw() {
  echo -e "${cyan}--- Управление стратегиями ---${plain}"
  if [ "$(client_scope_mode_text)" = "включен" ]; then
    echo -e "${yellow}Клиент: $(client_scopes_scope_label "$ORCH_ACTIVE_SCOPE")${plain}"
  fi
  echo -e "${yellow}Выбор стратегии профиля (0 или Enter для выхода)${plain}"
  echo -e "  Текущие стратегии [${strategies_status}]"
  echo ""

  if [ "$auto_enabled" = "1" ]; then
    echo -e "${Fcyan}	1-4.${plain} ${red}Ручной выбор TCP-стратегий недоступен при авторотации${plain}"
  else
    submenu_item "1" "Профиль 1: TCP 443 (YouTube) [${MENU_PROFILE_MAX_1:-0}]" "tls" "$STRATEGY_STATE_YT_TLS"
    submenu_item "2" "Профиль 2: TCP 443 (Googlevideo) [${MENU_PROFILE_MAX_2:-0}]" "tls" "$STRATEGY_STATE_GV_TLS"
    submenu_item "3" "Профиль 3: TCP 443 (RKN) [${MENU_PROFILE_MAX_3:-0}]" "tls" "$STRATEGY_STATE_RKN_TLS"
    submenu_item "4" "Профиль 4: TCP 443 (Discord) [${MENU_PROFILE_MAX_4:-0}]" "tls" "$STRATEGY_STATE_DS_TLS"
  fi
  submenu_item "5" "Профиль 5: UDP 443 (QUIC) [${MENU_PROFILE_MAX_5:-0}]" "udp" "$STRATEGY_STATE_YT_QUIC_UDP"
  submenu_item "6" "Профиль 6: UDP Voice (Discord/STUN) [${MENU_PROFILE_MAX_6:-0}]" "udp" "$STRATEGY_STATE_VOICE_UDP"
  if [ "$games_disabled" = "1" ]; then
    echo -e "${Fcyan}	7.${plain} ${red}Профиль 7: UDP Games (1026-65531) [${MENU_PROFILE_MAX_7:-0}]${plain} ${red}[выключен — включите обход UDP, п.10]${plain}"
  else
    submenu_item "7" "Профиль 7: UDP Games (1026-65531) [${MENU_PROFILE_MAX_7:-0}]" "udp" "$STRATEGY_STATE_GAMES_UDP"
  fi
  if [ "$auto_enabled" = "1" ]; then
    echo -e "${Fcyan}	8-9.${plain} ${red}Ручной выбор fallback недоступен при авторотации${plain}"
  elif [ "$fb_disabled" = "1" ]; then
    echo -e "${Fcyan}	8.${plain} ${red}Fallback TLS (безразборный блок)${plain} ${red}[выключен — включите безразборный режим, п.13]${plain}"
    echo -e "${Fcyan}	9.${plain} ${red}Fallback HTTP (безразборный блок) [${MENU_PROFILE_MAX_9:-0}]${plain} ${red}[выключен — включите безразборный режим, п.13]${plain}"
  else
    submenu_item "8" "Fallback TLS (безразборный блок)" "" "$STRATEGY_STATE_FB_TLS"
    submenu_item "9" "Fallback HTTP (безразборный блок) [${MENU_PROFILE_MAX_9:-0}]" "" "$STRATEGY_STATE_FB_HTTP"
  fi
  if [ "$dns_disabled" = "1" ]; then
    echo -e "${Fcyan}	10.${plain} ${red}Профиль 10: DNS антиспуф UDP:53 [${MENU_PROFILE_MAX_10:-0}]${plain} ${red}[выключен — включите антиспуф DNS, п.8]${plain}"
  else
    submenu_item "10" "Профиль 10: DNS антиспуф UDP:53 [${MENU_PROFILE_MAX_10:-0}]" "udp" "$STRATEGY_STATE_DNS_UDP"
  fi
  submenu_item "11" "Авторотация TCP/HTTP [${auto_state}]"
  submenu_item "12" "Суперавтопрогон: запуск / остановка"
  submenu_item "13" "Суперавтопрогон: прогресс и последний результат"
  submenu_item "14" "Кастомные стратегии пользователя"
  submenu_item "0" "Назад"
  echo ""
}

strategies_submenu() {
  local SUBMENU_ITEM_INDENT=1
  # Client scopes (Beta): при включённом режиме сначала выбираем/создаём
  # клиента (mark), под которого настраиваем стратегии, и проваливаемся
  # в привычное меню уже в его контексте. При выключенном режиме меню
  # открывается сразу, как раньше, без вопросов. Сменить клиента внутри —
  # пункт 12.
  ORCH_ACTIVE_SCOPE="default"
  if [ "$(client_scope_mode_text)" = "включен" ]; then
    if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then tui_restore; fi
    if client_scopes_ask_scope_for_strategies; then
      ORCH_ACTIVE_SCOPE="$CLIENT_SCOPE_ASK_RESULT"
    else
      return 0
    fi
  fi
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    local strategies_status cfg
    get_orchestra_locks_info strategies_status
    cfg="$(config_get_file 2>/dev/null)" || cfg=""
    menu_config_snapshot "$cfg"
    # Состояние безразборного режима (fallback): если выключен,
    # пункты 8/9 (Fallback TLS/HTTP) становятся недоступными.
    local fb_state fb_disabled auto_state auto_enabled
    fb_state="$MENU_FALLBACK"
    [ "$fb_state" = "выключен" ] && fb_disabled=1 || fb_disabled=0
    auto_state="$MENU_AUTO_MODE"
    [ "$auto_state" = "включен" ] && auto_enabled=1 || auto_enabled=0
    # Состояние обхода UDP на 1026-65531 (пункт 10): если выключен,
    # пункт 7 (UDP Games) становится недоступным.
    local games_state games_disabled
    games_state="$MENU_UDP_GAMES"
    [ "$games_state" = "Выключен" ] && games_disabled=1 || games_disabled=0
    # Состояние антиспуфа DNS (пункт 8 главного меню): если выключен,
    # пункт 10 (профиль 10 DNS) становится недоступным.
    local dns_state dns_disabled
    dns_state="$MENU_DNS_DESINC"
    [ "$dns_state" = "Выключен" ] && dns_disabled=1 || dns_disabled=0

    ui_menu_read "Управление стратегиями" _strategies_submenu_draw "${ans:-}" '' '0 13 14'
    ans=$MENU_ANSWER

    if [ "$auto_enabled" = "1" ]; then
      case "$ans" in
        1|2|3|4|8|9)
          echo -e "${yellow}Ручной выбор TCP-стратегий недоступен при авторотации.${plain}"
          pause_enter
          continue
          ;;
      esac
    fi

    case "$ans" in
      "1")
        orch_profile_try "1" "Профиль 1: TCP 443 (YouTube)" "tls http" "https://www.youtube.com/"
        ;;
      "2")
        orch_profile_try "2" "Профиль 2: TCP 443 (Googlevideo)" "tls" "https://$(get_yt_cluster_domain)"
        ;;
      "3")
        if rkn_trial_domain_pick; then
          orch_profile_try "3" "Профиль 3: TCP 443 (RKN)" "tls" "$RKN_TRIAL_URL"
        fi
        ;;
      "4")
        orch_profile_try "4" "Профиль 4: TCP 443 (Discord)" "tls" "https://discord.com/"
        ;;
      "5")
        if type z2r_quic_media_run >/dev/null 2>&1; then
          echo -e "${cyan}Проверка видео по QUIC: A - автопрогон, проверяется и ручной выбор стратегии.${plain}"
          if ! z2r_quic_curl_detect >/dev/null 2>&1; then
            # Спросить про установку сразу (фидбэк: оффер в конце «слишком поздно»).
            z2r_quic_offer_install \
              || echo -e "${yellow}Без h3-curl проверка видео недоступна, подбор продолжится без неё.${plain}"
            Z2R_QUIC_OFFER_DONE=1
          fi
        fi
        echo -e "${yellow}Проверьте работоспособность в браузере.${plain}"
        orch_profile_try "5" "Профиль 5: UDP 443 (QUIC)" "udp" ""
        ;;
      "6")
        echo -e "${yellow}Проверьте работоспособность в приложении.${plain}"
        orch_profile_try "6" "Профиль 6: UDP Voice (Discord/STUN)" "udp" ""
        ;;
      "7")
        if [ "$games_disabled" = "1" ]; then
          echo -e "${red}Обход UDP на 1026-65531 выключен.${plain}"
          echo -e "${yellow}Сначала включите обход UDP на 1026-65531 портах в главном меню, пункт 10.${plain}"
          pause_enter
        else
          echo -e "${yellow}Проверьте работоспособность в игре.${plain}"
          orch_profile_try "7" "Профиль 7: UDP Games (1026-65531)" "udp" ""
        fi
        ;;
      "8")
        if [ "$fb_disabled" = "1" ]; then
          echo -e "${red}Безразборный режим выключен.${plain}"
          echo -e "${yellow}Сначала включите безразборный режим (fallback) в главном меню, пункт 13.${plain}"
          pause_enter
        else
          fallback_profile_try
        fi
        ;;
      "9")
        if [ "$fb_disabled" = "1" ]; then
          echo -e "${red}Безразборный режим выключен.${plain}"
          echo -e "${yellow}Сначала включите безразборный режим (fallback) в главном меню, пункт 13.${plain}"
          pause_enter
        else
          fallback_http_profile_try
        fi
        ;;
      "10")
        if [ "$dns_disabled" = "1" ]; then
          echo -e "${red}Антиспуф DNS выключен.${plain}"
          echo -e "${yellow}Сначала включите антиспуф DNS в главном меню, пункт 8.${plain}"
          pause_enter
        else
          echo -e "${yellow}Каждая стратегия проверяется резолвом ${Z2R_DNS_CHECK_DOMAIN} @ ${Z2R_DNS_CHECK_SERVER} (эталон: адреса torproject).${plain}"
          orch_profile_try "10" "Профиль 10: DNS антиспуф UDP:53" "udp" ""
        fi
        ;;
      "11")
        toggle_auto_mode || true
        pause_enter
        ;;
      "12")
        if [ "$auto_enabled" = "1" ]; then
          echo -e "${yellow}Суперавтопрогон недоступен при авторотации TCP/HTTP.${plain}"
          pause_enter
        else
          supersweep_menu
        fi
        ;;
      "13")
        supersweep_status_menu
        ;;
      "14")
        if type custom_strategies_submenu >/dev/null 2>&1; then
          custom_strategies_submenu
        else
          if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then tui_restore; fi
          echo -e "${yellow}Модуль кастомных стратегий недоступен (обновите zator: п.5).${plain}"
          pause_enter
        fi
        ;;
      "0"|"")
        ORCH_ACTIVE_SCOPE="default"
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# Подменю управления доменами (пункт 6 главного меню).
# Объединяет работу с листом исключений netrogat.txt и кастомными доменами TCP_Custom.
_domains_submenu_draw() {
  echo -e "${cyan}--- Управление доменами ---${plain}"
  echo ""
  echo -e "${yellow}Исключения (netrogat.txt):${plain}"
  submenu_item "1" "Добавить домен в исключения"
  submenu_item "2" "Просмотр/удаление доменов"
  echo ""
  echo -e "${yellow}TCP_Custom (RKN-обработка):${plain}"
  submenu_item "3" "Добавить домен в TCP_Custom (с/без подбора стратегии)"
  submenu_item "4" "Просмотр/удаление доменов TCP_Custom (с номерами стратегий)"
  echo ""
  echo -e "${yellow}TCP_RKN_domains_by_substring (строки):${plain}"
  submenu_item "5" "Добавить строку в TCP_RKN_domains_by_substring"
  submenu_item "6" "Просмотр/удаление строк TCP_RKN_domains_by_substring"
  echo ""
  echo -e "${yellow}Исключения по подстрокам (netrogat_substrings.txt):${plain}"
  submenu_item "7" "Добавить подстроку в netrogat_substrings"
  submenu_item "8" "Просмотр/удаление подстрок netrogat_substrings"
  submenu_item "0" "Назад"
  echo ""
}

domains_submenu() {
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Управление доменами" _domains_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER

    case "$ans" in
      "1")
        netrogat_add_domain
        ;;
      "2")
        manage_netrogat_list
        ;;
      "3")
        manage_custom_rkn_domain
        ;;
      "4")
        manage_custom_rkn_list
        ;;
      "5")
        rkn_substring_add_line || true
        ;;
      "6")
        rkn_substring_manage_lines || true
        ;;
      "7")
        netrogat_substring_add_line
        ;;
      "8")
        netrogat_substring_manage_lines
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# Подменю управления портами (пункт 20 главного меню).
# Пользовательские порты добавляются в начало NFQWS2_PORTS_TCP/UDP.
# TCP-порты дополнительно попадают в стратегию RKN; UDP-стратегии не меняются.
_ports_submenu_draw() {
  echo -e "${cyan}--- Управление портами ---${plain}"
  echo ""
  echo -e "${yellow}TCP:${plain} ${green}$(config_get_var "$cfg" NFQWS2_PORTS_TCP)${plain}"
  echo -e "${yellow}UDP:${plain} ${green}$(config_get_var "$cfg" NFQWS2_PORTS_UDP)${plain}"
  echo ""
  echo -e "${yellow}TCP (добавляются в NFQWS2_PORTS_TCP и в стратегию RKN):${plain}"
  submenu_item "1" "Добавить TCP порт(ы)"
  submenu_item "2" "Просмотр/удаление TCP портов"
  echo ""
  echo -e "${yellow}UDP (добавляются только в NFQWS2_PORTS_UDP):${plain}"
  submenu_item "3" "Добавить UDP порт(ы)"
  submenu_item "4" "Просмотр/удаление UDP портов"
  submenu_item "0" "Назад"
  echo ""
}

ports_submenu() {
  local cfg="/opt/zapret2/config"
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Управление портами" _ports_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER

    case "$ans" in
      "1")
        ports_add tcp
        ;;
      "2")
        ports_manage tcp
        ;;
      "3")
        ports_add udp
        ;;
      "4")
        ports_manage udp
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

_flowoffload_submenu_draw() {
  echo -e "${cyan}--- FLOWOFFLOAD ---${plain}"
  echo "Текущее состояние: $(config_get_var /opt/zapret2/config FLOWOFFLOAD 2>/dev/null)"
  echo ""

  submenu_item "1" "software (программное ускорение)"
  submenu_item "2" "hardware (аппаратное NAT)"
  submenu_item "3" "none (отключено)"
  submenu_item "4" "donttouch (дефолт)"
  submenu_item "0" "Назад"
  echo ""
}

flowoffload_submenu() {
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "FLOWOFFLOAD" _flowoffload_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER

    case "$ans" in
      "1"|"2"|"3"|"4")
        case "$ans" in
          1) val="software" ;;
          2) val="hardware" ;;
          3) val="none" ;;
          4) val="donttouch" ;;
        esac
        config_set_var /opt/zapret2/config FLOWOFFLOAD "$val" || echo -e "${red}Не удалось записать FLOWOFFLOAD в config.${plain}"
        /opt/zapret2/install_prereq.sh || echo -e "${yellow}install_prereq.sh вернул ошибку (сеть/пакетчик) — продолжаю.${plain}"
        z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
        echo -e "${green}FLOWOFFLOAD=$val применён.${plain}"
        pause_enter
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

_fwtype_submenu_draw() {
  echo -e "${cyan}--- Firewall (nftables/iptables) ---${plain}"
  echo "Текущий режим: $cur"
  echo ""

  echo -e "nftables: $nft_state"
  echo -e "iptables: $ipt_state"
  echo ""


  if [ -n "$target" ]; then
    submenu_item "1" "Переключить на $target"
  fi
  submenu_item "0" "Назад"
  echo ""
}

fwtype_submenu() {
  local cfg cur target nft_state ipt_state
  if ! cfg="$(get_config_file)"; then
    echo -e "${red}Не найден config/config.default — сначала установите zapret2 (п.5).${plain}"
    return 0
  fi

  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    cur="$(config_get_var "$cfg" FWTYPE)"
    if fwtype_nft_available; then
      nft_state="${green}доступен${plain}"
    else
      nft_state="${yellow}недоступен ($(fwtype_unavailable_reason nftables))${plain}"
    fi
    if fwtype_iptables_available; then
      ipt_state="${green}доступен${plain}"
    else
      ipt_state="${yellow}недоступен ($(fwtype_unavailable_reason iptables))${plain}"
    fi
    target=""
    if [ "$cur" != "nftables" ] && fwtype_nft_available; then
      target="nftables"
    elif [ "$cur" != "iptables" ] && fwtype_iptables_available; then
      target="iptables"
    fi
    ui_menu_read "Firewall (nftables/iptables)" _fwtype_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER

    case "$ans" in
      "1")
        if [ -n "$target" ]; then
          fwtype_apply "$target" || true
          pause_enter
        else
          ui_invalid_input
        fi
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

tcp443_submenu() {
  local cfg selected_count
  cfg="/opt/zapret2/config"

  while true; do
  clear -x
  selected_count="$(config_tcp443_current_strategy "$cfg")"
  echo -e "${yellow}Безразборный режим по стратегии: ${plain}$selected_count"
  echo -e "\033[33mС каким номером применить стратегию? (1-19, 0 - отключение безразборного режима, Enter - выход):${plain}"
  read -re -p " " answer_bezr || answer_bezr=""
  
  case "$answer_bezr" in
    "" )
      return
      ;;
    *)
      if echo "$answer_bezr" | grep -Eq '^[0-9]+$' && [ "$answer_bezr" -ge 0 ] && [ "$answer_bezr" -le 19 ]; then
        if [ "$answer_bezr" -ge 1 ] && [ "$answer_bezr" -le 19 ]; then
          if ! config_tcp443_set_strategy "$answer_bezr" "$cfg"; then
            rm -f "${cfg}.tmp"
            echo -e "${yellow}Не удалось найти TCP443-блок с маркерами #Z2R_TCP443_BEGIN/#Z2R_TCP443_END.${plain}"
            pause_enter
            continue
          fi
          z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
          echo -e "${green}Выполнена команда перезапуска zapret. ${yellow}Безразборный режим активирован на $answer_bezr стратегии для TCP-443. Проверка доступа к meduza.io${plain}"
          check_access_list
        else
          config_tcp443_set_strategy 0 "$cfg" || true
          z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
          echo -e "${green}Выполнена команда перезапуска zapret${plain}"
          echo "Безразборный режим отключен"
        fi
        read -n 1 -s -r -p "Нажмите любую клавишу для продолжения..."
      else
        ui_invalid_input
        pause_enter
      fi
      ;;
  esac
done
}

_provider_submenu_draw() {
  echo -e "${cyan}--- Провайдер / подсказки ---${plain}"
  echo -e "Текущий провайдер: ${green}${PROVIDER_MENU}${plain}"
  echo ""

  submenu_item "1" "Указать провайдера вручную"
  submenu_item "2" "Определить провайдера заново (сбросить кэш)"
  submenu_item "3" "Обновить подсказки по статистике провайдера"
  submenu_item "0" "Назад"
  echo ""
}

provider_submenu() {
  provider_init_once

  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Провайдер / подсказки" _provider_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER

    case "$ans" in
      "1")
        provider_set_manual_menu
        sleep 1
        pause_enter
        ;;
      "2")
        provider_force_redetect
        sleep 1
        pause_enter
        ;;
      "3")
        echo "Обновляем подсказки с сервера статистики..."
        # Явное обновление обходит TTL, но не удаляет рабочий кеш при сбое.
        rm -f "${RECS_FILE}.request"
        recommendations_load
        case "$RECS_STATUS" in
          ready|insufficient) echo -e "${green}Статистика обновлена.${plain}" ;;
          *) echo -e "${yellow}Не удалось обновить статистику; сохранённые данные не удалены.${plain}" ;;
        esac
        show_hint 1
        sleep 1
        pause_enter
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# Подменю настроек WireGuard (вызывается из пункта 19 "Дополнительные настройки").
# Проверяет наличие блока стратегий WireGuard и объявления blob fakewgblob в конфиге.
# Если их нет — предлагает обновить конфиг через пункт 5 главного меню.
_wireguard_submenu_draw() {
  echo -e "${cyan}--- Настройки WireGuard ---${plain}"
  echo ""
  if [ "$has_wg_block" -eq 0 ]; then
    echo -e "${red}В конфиге не найден блок стратегий WireGuard или объявление blob fakewgblob.${plain}"
    echo -e "${yellow}Обновите конфиг через пункт 5 главного меню, чтобы появились настройки WireGuard.${plain}"
    echo ""
  else
    echo -e "${yellow}Стратегия WireGuard обнаружена в конфиге.${plain}"
    echo -e "${yellow}Количество повторов (repeats): ${plain}${current_repeats:-не определено}"
    echo -e "${yellow}Файл blob: ${plain}${current_blob:-не найден}"
    echo ""
    submenu_item "1" "Изменить количество повторов (repeats)"
    submenu_item "2" "Сменить blob для WireGuard"
  fi
  submenu_item "0" "Назад"
  echo ""
}

wireguard_submenu() {
  while true; do
    local cfg="/opt/zapret2/config"
    local has_wg_block=0
    local current_repeats=""
    local current_blob=""
    local wg_block=""

    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    [ ! -f "$cfg" ] && cfg="/opt/zapret2/config.default"

    if [ -f "$cfg" ]; then
      wg_block="$(sed -n '/#Z2R_WG_BEGIN/,/#Z2R_WG_END/p' "$cfg")"
      if printf "%s\n" "$wg_block" | grep -q -- '--filter-l7=wireguard' &&
         printf "%s\n" "$wg_block" | grep -q 'blob=fakewgblob:repeats=' &&
         grep -qE -- '--blob=fakewgblob:@/opt/(zapret2|zator)/files/fake/wg_initial_fake_' "$cfg"; then
        has_wg_block=1
      fi
      current_repeats="$(sed -n -E 's#.*blob=fakewgblob:repeats=([0-9]+).*#\1#p' "$cfg" | head -n1)"
      current_blob="$(sed -n -E 's#.*--blob=fakewgblob:@/opt/(zapret2|zator)/files/fake/([^[:space:]]+).*#\2#p' "$cfg" | head -n1)"
    fi

    ui_menu_read "Настройки WireGuard" _wireguard_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER
    if [ "$has_wg_block" -eq 0 ] && [ -n "$ans" ] && [ "$ans" != 0 ]; then
      ui_invalid_input
      continue
    fi
    case "$ans" in
      "1")
        menu_action_wg_repeats || true
        ;;
      "2")
        menu_action_set_wg_blob || true
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# --- Blob профилей: глобальный TLS выбор + переопределения по профилям (пункт 16) ---
# Переопределение подменяет blob=/fake_blob= у стратегий профиля: TLS-профили —
# значения maxru|fake_default_tls (зеркало глобального sed'а п.16), профиль 5 —
# именованные QUIC/UDP-блобы стратегий. Вкл/выкл/сброс — без рестарта (TTL-кэш
# locked.lua), смена файла слота z2r_prof_N — с рестартом, как у глобального выбора.

_tls_blob_list_files() {
  # Кандидаты по профилю: TLS — тот же фильтр, что у WebUI (tls_*.bin +
  # custom_tls.bin); QUIC (профиль 5) — UDP-полезные нагрузки из каталога
  # фейков. Плюс ваши блобы из custom_blob/ («Свои блобы») со значениями
  # custom_blob/<файл> — у них basename-паттерны не применяются (см.
  # blob_override_file_valid); зеркалим его же — держать синхронно с ним
  # и с api_quic_blobs_json/api_state WebUI.
  local profile="${1:-}" f
  local names_quic=(-name 'quic_*.bin' -o -name 'QUIC_*.bin' -o -name 'fake_quic_*.bin' -o -name 'discord_udp_*.bin' -o -name 'wg_initial_fake_*.bin' -o -name 'stun*.bin')
  local names_tls=(-name 'tls_*.bin' -o -name 'custom_tls.bin')
  if [ "$profile" = "5" ]; then
    if sort -z </dev/null >/dev/null 2>&1; then
      while IFS= read -r -d '' f; do basename "$f"; done \
        < <(find "$Z2R_BLOB_FAKE_DIR" -maxdepth 1 -type f \( "${names_quic[@]}" \) -print0 | sort -z)
    else
      find "$Z2R_BLOB_FAKE_DIR" -maxdepth 1 -type f \( "${names_quic[@]}" \) | sort \
        | while IFS= read -r f; do basename "$f"; done
    fi
  else
    if sort -z </dev/null >/dev/null 2>&1; then
      while IFS= read -r -d '' f; do basename "$f"; done \
        < <(find "$Z2R_BLOB_FAKE_DIR" -maxdepth 1 -type f \( "${names_tls[@]}" \) -print0 | sort -z)
    else
      find "$Z2R_BLOB_FAKE_DIR" -maxdepth 1 -type f \( "${names_tls[@]}" \) | sort \
        | while IFS= read -r f; do basename "$f"; done
    fi
  fi
  # «Свои блобы»: значения custom_blob/<файл>, любые имена (валидация при
  # выборе — через blob_override_file_valid)
  if sort -z </dev/null >/dev/null 2>&1; then
    while IFS= read -r -d '' f; do printf 'custom_blob/%s\n' "$(basename "$f")"; done \
      < <(find "$Z2R_BLOB_FAKE_DIR/custom_blob" -maxdepth 1 -type f -print0 2>/dev/null | sort -z)
  else
    find "$Z2R_BLOB_FAKE_DIR/custom_blob" -maxdepth 1 -type f 2>/dev/null | sort \
      | while IFS= read -r f; do printf 'custom_blob/%s\n' "$(basename "$f")"; done
  fi
}

_tls_blob_profile_pick_draw() {
  cur="$(blob_override_get "$profile" "$cfg")"
  if [ "$is_quic" = "1" ]; then
    echo -e "${cyan}--- Профиль $profile ($title): QUIC Initial blob ---${plain}"
  else
    echo -e "${cyan}--- Профиль $profile ($title): TLS blob ---${plain}"
  fi
  echo ""
  if [ -z "$cur" ]; then
    if [ "$is_quic" = "1" ]; then
      cur_display="из стратегий конфига (quic/stun/discord-блобы)"
    else
      cur_display="глобальный ($(config_tls_blob_menu_value "$cfg"))"
    fi
  else
    cur_display="$cur"
  fi
  echo -e "${yellow}Сейчас: ${green}${cur_display}${plain}"
  echo ""
  submenu_item "1" "Как в стратегиях конфига (сброс переопределения)"
  if [ "$is_quic" = "0" ]; then
    submenu_item "2" "fake_default_tls (встроенный)"
  fi
  i="$first_file"
  for f in "${files[@]}"; do
    submenu_item "$i" "$f"
    i=$((i+1))
  done
  submenu_item "0" "Назад"
  echo ""
}

tls_blob_profile_pick() {
  local profile="$1" title="$2" cfg="$3"
  local slot cur cur_display choice i f file first_file last_file ans
  local files=()
  local is_quic=0 builtin_idx=0
  [ "$profile" = "5" ] && is_quic=1
  slot="$(blob_override_slot "$profile")"
  while IFS= read -r f; do files+=("$f"); done < <(_tls_blob_list_files "$profile")

  if [[ $is_quic == 1 ]]; then first_file=2; else first_file=3; builtin_idx=2; fi
  last_file=$(( first_file + ${#files[@]} - 1 ))

  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    ui_menu_read "Блоб / $title" _tls_blob_profile_pick_draw "${choice:-}"
    choice=$MENU_ANSWER
    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
      return
    elif [ "$choice" = "1" ]; then
      if blob_override_clear "$profile"; then
        echo -e "${green}Сброшено: профиль $profile вернулся к блобам из стратегий конфига.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось сбросить переопределение.${plain}"
      fi
      pause_enter
    elif [ "$builtin_idx" != "0" ] && [ "$choice" = "$builtin_idx" ]; then
      if blob_override_set "$profile" fake_default_tls; then
        echo -e "${green}Профиль $profile будет использовать встроенный fake_default_tls.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось сохранить переопределение.${plain}"
      fi
      pause_enter
    elif ui_is_number_in_range "$choice" "$first_file" "$last_file"; then
      file="${files[$((choice - first_file))]}"
      if ! grep -qE -- "--blob=${slot}:@/opt/(zapret2|zator)/files/fake/" "$cfg"; then
        echo -e "${red}В конфиге нет декларации --blob=${slot} (старый конфиг).${plain}"
        echo -e "${yellow}Примените новый config.default: п.5 -> п.7, затем повторите.${plain}"
        pause_enter
        continue
      fi
      # «Свои блобы»: basename-паттерны для них не проверяются, поэтому при
      # QUIC (профиль 5) явно спросим, если файл не похож на UDP-полезную
      # нагрузку (зеркалит дух запрета fake_default_tls для QUIC).
      if [ "$is_quic" = "1" ]; then
        case "$file" in
          custom_blob/*)
            case "${file##*/}" in
              quic_*.bin|QUIC_*.bin|fake_quic_*.bin|discord_udp_*.bin|wg_initial_fake_*.bin|stun*.bin) ;;
              *)
                echo -e "${yellow}«${file##*/}» не похож на QUIC/UDP-полезную нагрузку (quic_*/discord_udp_*/wg_initial_fake_*/stun*).${plain}"
                read -re -p "Всё равно назначить его профилю 5? [y/N]: " ans || ans=""
                case "$ans" in
                  y|Y|д|Д) ;;
                  *) echo "Отменено."; pause_enter; continue ;;
                esac
                ;;
            esac
            ;;
        esac
      fi
      if tls_blob_profile_apply_file "$cfg" "$profile" "$file" &&
         blob_override_set "$profile" "$slot"; then
        echo -e "${green}Файл слота ${slot} обновлён: ${file}${plain}"
        echo -e "${yellow}Перезапустите zapret2 (пункт 2 меню), чтобы загрузить новый блоб.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось прописать файл слота в конфиг.${plain}"
      fi
      pause_enter
    else
      ui_invalid_input
    fi
  done
}

_tls_blob_submenu_draw() {
  echo -e "${cyan}--- Блобы, клоны и SNI профилей ---${plain}"
  echo ""
  echo -e "${green}[blob]${plain}${yellow} — штатные блобы конфига · ${plain}${green}[clone-solo]${plain}${yellow} — клон CH с одним SNI · ${plain}${green}[clone-pool]${plain}${yellow} — клон с пулом (автосмена)${plain}"
  echo ""
  submenu_status_item "1" "Глобальный TLS блоб — все профили" "$(config_tls_blob_menu_value "$cfg")" green
  echo ""
  echo -e "${yellow}Профили (TLS: blob=maxru|fake_default_tls; профиль 5 QUIC: quic/stun/discord-блобы):${plain}"
  i=2
  for idx in "${!profiles[@]}"; do
    p="$(blob_override_get "${profiles[$idx]}" "$cfg")"
    tag="$(fake_mode_profile_tag "${profiles[$idx]}")"
    # каждая часть своим цветом: тег-ярлык зелёный, блоб зелёный только
    # при переопределении (глобальный — жёлтый), SNI-часть зелёная при
    # пине/пуле (дефолт — жёлтый). Цвет блоба не тянется на SNI-хвост.
    if [ -n "$p" ]; then
      v="${green}${p}${plain}"
    else
      v="${yellow}глобальный${plain}"
    fi
    # профиль 5 (QUIC) — без SNI-части (клоны/SNI не про UDP); у классики
    # сводка пуста, пока не задан ни пин, ни пул; сводка приходит уже
    # раскрашенной (слова жёлтым, значение зелёным)
    if [ "${profiles[$idx]}" != "5" ]; then
      t="$(fake_mode_sni_summary_colored "${profiles[$idx]}")"
      [ -n "$t" ] && v="${v}${yellow} · ${plain}${t}"
    fi
    submenu_status_item_raw "$i" "${green}${tag}${plain} Профиль ${profiles[$idx]} — ${titles[$idx]}" "$v"
    i=$((i+1))
  done
  submenu_item "$sni_item" "SNI клон-стратегий — по профилям"
  submenu_item "$sni_pool_item" "SNI-пул — наборы невинных имён с автосменой"
  submenu_item "$mode_item" "Режим фейков — классика/клоны по профилям"
  submenu_item "$size_item" "Размер клонов — максимальный размер по профилям"
  submenu_item "$vers_item" "TLS-сигнатура фейков — байт по профилям"
  submenu_item "$blobs_item" "Свои блобы — декларации --blob= (custom_blob)"
  echo ""
  submenu_item "0" "Назад"
  echo ""
}

tls_blob_submenu() {
  local cfg="/opt/zapret2/config"
  [ ! -f "$cfg" ] && cfg="/opt/zapret2/config.default"
  local p t ans i idx tag v vcol
  local profiles=() titles=()
  while read -r p; do
    profiles+=("$p")
    titles+=("$(config_profile_title "$p")")
  done < <(blob_override_supported_profiles)

  while true; do
    sni_pool_cache_reset
    sni_pool_cache_warm
    local sni_item=$((2 + ${#profiles[@]}))
    local sni_pool_item=$((sni_item + 1)) mode_item=$((sni_item + 2))
    local size_item=$((sni_item + 3)) vers_item=$((sni_item + 4))
    local blobs_item=$((sni_item + 5))
    if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
      tui_select "Блобы, клоны и SNI профилей" "$(_tls_blob_submenu_draw)" '' "${ans:-}" '' '' '' "0 $sni_item $sni_pool_item $mode_item $size_item $vers_item $blobs_item" || TUI_ANSWER=0
      ans=$TUI_ANSWER
    else
      clear -x
      _tls_blob_submenu_draw
      read -re -p "Ваш выбор: " ans || ans=""
    fi
    case "$ans" in
      "0"|"")
        return
        ;;
      "1")
        menu_action_set_tls_blob || true
        ;;
      "$sni_item")
        sni_submenu
        ;;
      "$sni_pool_item")
        sni_pool_submenu
        ;;
      "$mode_item")
        fake_mode_submenu
        ;;
      "$size_item")
        clone_size_submenu
        ;;
      "$vers_item")
        tls_blob_vers_submenu
        ;;
      "$blobs_item")
        custom_blobs_submenu
        ;;
      *)
        if ui_is_number_in_range "$ans" 2 "$(( ${#profiles[@]} + 1 ))"; then
          idx=$((ans-2))
          tls_blob_profile_pick "${profiles[$idx]}" "${titles[$idx]}" "$cfg"
        else
          ui_invalid_input
        fi
        ;;
    esac
  done
}

# --- SNI клон-стратегий: невинное имя по профилю (sni_override.tsv) ---
# Подменяет sni_first у клон-стратегий перед исполнением (locked.lua, ~2с,
# без рестарта). Пусто = SNI из конфига стратегии.

sni_preset_list() {
  printf '%s\n' 300.ya.ru www.google.com max.ru hcaptcha.com
}

_sni_profile_pick_draw() {
  echo -e "${cyan}--- Профиль $profile ($title): SNI клон-стратегий ---${plain}"
  echo ""
  if [ -n "$cur" ]; then
    echo -e "${yellow}Сейчас: ${green}${cur}${plain}"
  else
    echo -e "${yellow}Сейчас: ${plain}${green}из конфига стратегии${plain}"
  fi
  echo ""
  i=1
  for preset in "${presets[@]}"; do
    submenu_item "$i" "$preset"
    i=$((i+1))
  done
  submenu_item "$reset_idx" "Из конфига стратегии (сброс переопределения)"
  submenu_item "$custom_idx" "Свой домен..."
  submenu_item "0" "Назад"
  echo ""
}

sni_profile_pick() {
  local profile="$1" title="$2" choice cur preset domain i
  local presets=()
  while IFS= read -r preset; do presets+=("$preset"); done < <(sni_preset_list)
  local reset_idx=$(( ${#presets[@]} + 1 ))
  local custom_idx=$(( ${#presets[@]} + 2 ))

  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    cur="$(sni_override_get "$profile")"
    ui_menu_read "SNI / $title" _sni_profile_pick_draw "${choice:-}"
    choice=$MENU_ANSWER
    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
      return
    elif [ "$choice" = "$reset_idx" ]; then
      if sni_override_clear "$profile"; then
        echo -e "${green}Сброшено: профиль $profile берёт SNI из конфига стратегии.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось сбросить переопределение.${plain}"
      fi
      pause_enter
    elif ui_is_number_in_range "$choice" 1 "${#presets[@]}"; then
      preset="${presets[$((choice-1))]}"
      if sni_override_set "$profile" "$preset"; then
        echo -e "${green}Профиль $profile: клон-стратегии используют SNI ${preset}.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось сохранить.${plain}"
      fi
      pause_enter
    elif [ "$choice" = "$custom_idx" ]; then
      read -re -p "Домен или ссылка (например, www.example.com или https://site.ru/x), 0 - отмена: " domain || domain=""
      if [ "$domain" = "0" ]; then
        :
      elif [ -n "$domain" ]; then
        # хитрый ввод (схема/порт/путь/регистр/крайние точки) приводится к домену
        domain="$(z2r_normalize_domain "$domain" 2>/dev/null)" || domain=""
        if [ -z "$domain" ]; then
          echo -e "${red}Не удалось распознать домен. Пример: www.example.com или https://site.ru/path${plain}"
        elif sni_override_set "$profile" "$domain"; then
          echo -e "${green}Профиль $profile: клон-стратегии используют SNI ${domain}.${plain}"
          echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
          telemetry_notify
        else
          echo -e "${red}Некорректный домен: строчные буквы/цифры/точки/дефисы, до 254 символов.${plain}"
        fi
      fi
      pause_enter
    else
      ui_invalid_input
    fi
  done
}

_sni_submenu_draw() {
  echo -e "${cyan}--- SNI клон-стратегий (невинные имена) ---${plain}"
  echo ""
  echo -e "${yellow}Подменяется sni_first у клон-стратегий профиля; пусто = из конфига.${plain}"
  echo -e "${yellow}Меняется на лету, рестарт zapret2 не нужен.${plain}"
  echo ""
  i=1
  for idx in "${!profiles[@]}"; do
    v="$(sni_override_get "${profiles[$idx]}")"
    if [ -n "$v" ]; then
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "$v" green
    else
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "из конфига" yellow
    fi
    i=$((i+1))
  done
  submenu_item "0" "Назад"
  echo ""
}

sni_submenu() {
  local p ans i idx v
  local profiles=() titles=()
  while read -r p; do
    profiles+=("$p")
    titles+=("$(config_profile_title "$p")")
  done < <(sni_override_supported_profiles)

  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "SNI клон-стратегий (невинные имена)" _sni_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER
    if [ "$ans" = "0" ] || [ -z "$ans" ]; then
      return
    elif ui_is_number_in_range "$ans" 1 "$(( ${#profiles[@]} ))"; then
      idx=$((ans-1))
      sni_profile_pick "${profiles[$idx]}" "${titles[$idx]}"
    else
      ui_invalid_input
    fi
  done
}

# --- SNI-пул: наборы невинных имён с автосменой (sni_pool.tsv + sni_zator/user) ---
# На каждое НОВОЕ соединение клон берёт следующий SNI набора (lua/sni-pool.lua,
# ~2с, без рестарта); внутри соединения имя не меняется. Наборы — секции
# «# set: имя» в sni_zator.txt (проектные: google, rkn, …) и sni_user.txt
# (пользовательские, в бэкапах; одноимённый перекрывает проектный). Назначение
# — строка «profile<TAB>@имя» в sni_pool.tsv. Пин одного SNI (меню «SNI
# клон-стратегий» выше) побеждает пул.

_sni_pool_profile_pick_draw() {
  echo -e "${cyan}--- Профиль $profile ($title): SNI-пул (автосмена) ---${plain}"
  echo ""
  echo -e "${yellow}Сейчас: ${plain}${green}$(sni_pool_display "$profile")${plain}"
  if [ -n "$(sni_override_get "$profile")" ]; then
    echo -e "${yellow}Задан один SNI: ${plain}${green}$(sni_override_get "$profile")${plain}${yellow} — он побеждает пул (сброс в меню «SNI клон-стратегий»).${plain}"
  fi
  echo -e "${yellow}Каждое новое соединение берёт следующий SNI набора; в соединении имя не меняется.${plain}"
  echo -e "${yellow}Свои наборы создаются в «Наборы SNI» из списка профилей.${plain}"
  echo ""
  cur=()
  while IFS= read -r name; do
    [ -n "$name" ] && cur+=("$name")
  done < <(sni_pool_effective "$profile")
  if [ "${#cur[@]}" -gt 0 ]; then
    echo -e "${cyan}Список (порядок = порядок ротации):${plain}"
    i=1
    for name in "${cur[@]}"; do
      echo -e "  ${i}) ${name}"
      i=$((i+1))
    done
    echo ""
  fi
  i=1
  for name in "${sets[@]}"; do
    n="$(sni_pool_set_read "$name" | grep -c . || true)"
    [ -n "$n" ] || n=0
    if [ "$(sni_pool_set_origin "$name")" = "user" ]; then
      submenu_item "$i" "Набор: $name ($n имён) — ваш"
    else
      submenu_item "$i" "Набор: $name ($n имён) — zator"
    fi
    i=$((i+1))
  done
  submenu_item "$custom_idx" "Свой список… (ввод построчно)"
  submenu_item "$clear_idx" "Убрать пул профиля (один SNI — меню SNI/дефолт)"
  submenu_item "$policy_idx" "Чередование: $(sni_pool_policy_label "$(sni_pool_policy_get "$profile")") — сменить"
  submenu_item "0" "Назад"
  echo ""
}

_sni_pool_policy_draw() {
  echo -e "${yellow}Чередование профиля $profile: сейчас — $(sni_pool_policy_label "$pol").${plain}"
  echo -e "${yellow}1 - по кругу (следующее имя набора на каждое соединение),${plain}"
  echo -e "${yellow}2 - случайно, без двух одинаковых подряд (осмысленно при >3 имён),${plain}"
}

sni_pool_profile_pick() {
  local profile="$1" title="$2" choice name i n origin
  local -a sets=() cur=() items=()

  while true; do
    sni_pool_cache_reset
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    sets=()
    while IFS= read -r name; do
      [ -n "$name" ] && sets+=("$name")
    done < <(sni_pool_sets_list)

    local sets_cnt="${#sets[@]}"
    local custom_idx=$(( sets_cnt + 1 ))
    local clear_idx=$(( sets_cnt + 2 ))
    local policy_idx=$(( sets_cnt + 3 ))

    ui_menu_read "SNI-пул / $title" _sni_pool_profile_pick_draw "${choice:-}"
    choice=$MENU_ANSWER
    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
      return
    elif ui_is_number_in_range "$choice" 1 "$sets_cnt"; then
      name="${sets[$((choice-1))]}"
      if sni_pool_assign_set "$profile" "$name"; then
        echo -e "${green}Профиль $profile: пул = набор ${name}.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось назначить набор ${name}.${plain}"
      fi
      pause_enter
    elif [ "$choice" = "$custom_idx" ]; then
      items=()
      echo -e "${yellow}Вводите домены по одному, Enter после каждого. Пустая строка — закончить, 0 — отмена.${plain}"
      while true; do
        read -re -p "Домен: " domain || domain=""
        [ -z "$domain" ] && break
        [ "$domain" = "0" ] && { items=(); break; }
        domain="$(z2r_normalize_domain "$domain" 2>/dev/null)" || domain=""
        if [ -z "$domain" ]; then
          echo -e "${red}Не удалось распознать домен. Пример: www.example.com${plain}"
        elif ! sni_override_valid "$domain"; then
          echo -e "${red}Некорректный домен: строчные буквы/цифры/точки/дефисы, до 254 символов.${plain}"
        else
          items+=("$domain")
        fi
      done
      if [ "${#items[@]}" -eq 0 ]; then
        echo -e "${yellow}Список пуст — ничего не изменено.${plain}"
      elif sni_pool_set_list "$profile" "${items[@]}"; then
        echo -e "${green}Профиль $profile: свой список (${#items[@]} имён) сохранён.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось сохранить пул (проверьте количество — до ${Z2R_SNI_POOL_MAX} имён).${plain}"
      fi
      pause_enter
    elif [ "$choice" = "$clear_idx" ]; then
      if sni_pool_clear "$profile"; then
        echo -e "${green}Пул профиля $profile убран; профиль берёт один SNI (меню «SNI клон-стратегий» или дефолт).${plain}"
      else
        echo -e "${red}Не удалось убрать пул.${plain}"
      fi
      pause_enter
    elif [ "$choice" = "$policy_idx" ]; then
      local pol pol_choice
      pol="$(sni_pool_policy_get "$profile")"
      [ -n "$pol" ] || pol="rr"
      ui_menu_read "Чередование профиля $profile" _sni_pool_policy_draw 0 "Ваш выбор (0 - отмена): "
      pol_choice=$MENU_ANSWER
      case "$pol_choice" in
        1) pol="rr" ;;
        2) pol="rand" ;;
        *) pol="" ;;
      esac
      if [ -n "$pol" ]; then
        if sni_pool_policy_set "$profile" "$pol"; then
          echo -e "${green}Профиль $profile: чередование — $(sni_pool_policy_label "$pol").${plain}"
          echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
          telemetry_notify
        else
          echo -e "${red}Не удалось сохранить политику чередования.${plain}"
        fi
      fi
      pause_enter
    else
      ui_invalid_input
    fi
  done
}

# Контракт orch_ask_*: stdout — ТОЛЬКО домены (по строке), весь рендер — в
# stderr: вызывающий захватывает вывод $(...) и подсказки не должны попадать
# в список (живой кейс: «Не удалось сохранить набор» из-за слов подсказки).
# Пустая строка — закончить ввод и СОХРАНИТЬ, 0 — отмена без сохранения.
sni_pool_domains_dialog() {
  local prompt_prefix="$1" domain
  local -a items=()
  echo -e "${yellow}${prompt_prefix}${plain}" >&2
  echo -e "${yellow}Вводите домены по одному, Enter после каждого. Пустая строка — закончить и сохранить, 0 — отмена.${plain}" >&2
  while true; do
    read -re -p "Домен: " domain || domain=""
    [ -z "$domain" ] && break
    [ "$domain" = "0" ] && { items=(); break; }
    domain="$(z2r_normalize_domain "$domain" 2>/dev/null)" || domain=""
    if [ -z "$domain" ]; then
      echo -e "${red}Не удалось распознать домен. Пример: www.example.com${plain}" >&2
    elif ! sni_override_valid "$domain"; then
      echo -e "${red}Некорректный домен: строчные буквы/цифры/точки/дефисы, до 254 символов.${plain}" >&2
    else
      items+=("$domain")
    fi
  done
  if [ "${#items[@]}" -eq 0 ]; then
    return 1
  fi
  printf '%s\n' "${items[@]}"
}

_sni_pool_edit_mode_draw() {
  if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
    submenu_item 1 'Добавить домены к текущим'
    submenu_item 2 'Заменить список целиком'
    submenu_item 0 'Отмена'
  else
    echo -e "${yellow}1 - добавить домены к текущим · 2 - заменить список целиком · 0 - отмена.${plain}"
  fi
}

sni_pool_sets_edit() {
  local name="$1" origin mode choice d
  local -a cur=() items=()
  origin="$(sni_pool_set_origin "$name")"
  while IFS= read -r d; do
    [ -n "$d" ] && cur+=("$d")
  done < <(sni_pool_set_read "$name")
  echo -e "${yellow}Набор «${name}», текущие имена:${plain}"
  [ "${#cur[@]}" -gt 0 ] && printf '  %s\n' "${cur[@]}"
  echo ""
  if [ "$origin" = "zator" ]; then
    echo -e "${yellow}Это проектный набор (sni_zator.txt): ваш вариант станет его перекрытием в sni_user.txt.${plain}"
  fi
  if [ "${#cur[@]}" -gt 0 ]; then
    # правка существующего набора: затирать молча нельзя — спрашиваем режим
    ui_menu_read "Редактирование набора SNI" _sni_pool_edit_mode_draw 0 "Ваш выбор: "
    choice=$MENU_ANSWER
    case "$choice" in
      1) mode="append" ;;
      2) mode="replace" ;;
      *) return 0 ;;
    esac
  else
    mode="replace"
  fi
  if [ "$mode" = "append" ]; then
    if items=($(sni_pool_domains_dialog "Домены для ДОБАВЛЕНИЯ к «${name}»:")); then :; else
      echo -e "${yellow}Список пуст — набор не изменён.${plain}"
      pause_enter
      return
    fi
    # sni_pool_set_write сам дедупнит и ограничит лимит
    items=("${cur[@]}" "${items[@]}")
  else
    if items=($(sni_pool_domains_dialog "Новые имена набора «${name}» (текущий список будет ЗАМЕНЁН):")); then :; else
      echo -e "${yellow}Список пуст — набор не изменён.${plain}"
      pause_enter
      return
    fi
  fi
  if sni_pool_set_write "$name" "${items[@]}"; then
    if [ "$mode" = "append" ]; then
      echo -e "${green}Набор «${name}» дополнен (имен: ${#items[@]}) в sni_user.txt.${plain}"
    else
      echo -e "${green}Набор «${name}» сохранён (имен: ${#items[@]}) в sni_user.txt.${plain}"
    fi
    echo -e "${yellow}Профили с этим набором подхватят изменения в течение ~2 секунд.${plain}"
    telemetry_notify
  else
    echo -e "${red}Не удалось сохранить набор «${name}» (до ${Z2R_SNI_POOL_MAX} имён).${plain}"
  fi
  pause_enter
}

sni_pool_sets_view() {
  local name="$1"
  echo -e "${yellow}Проектный набор «${name}» (sni_zator.txt, обновляется zator):${plain}"
  sni_pool_set_read "$name" | sed 's/^/  /'
  echo ""
  echo -e "${yellow}Изменить нельзя; свой вариант с тем же именем создайте в «Создать/заменить набор…».${plain}"
  pause_enter
}

_sni_pool_sets_submenu_draw() {
  echo -e "${cyan}--- Наборы SNI (секции «# set: имя» в файлах) ---${plain}"
  echo ""
  echo -e "${yellow}Проектные живут в sni_zator.txt (только просмотр), ваши — в${plain}"
  echo -e "${yellow}sni_user.txt: создаются/правятся здесь, едут в бэкапах, обновления${plain}"
  echo -e "${yellow}не трогают; одноимённый ваш набор перекрывает проектный.${plain}"
  echo ""
  i=1
  for name in "${sets[@]}"; do
    n="$(sni_pool_set_read "$name" | grep -c . || true)"
    [ -n "$n" ] || n=0
    if [ "$(sni_pool_set_origin "$name")" = "user" ]; then
      submenu_status_item "$i" "Набор ${name}" "${n} имён, ваш" green
    else
      submenu_status_item "$i" "Набор ${name}" "${n} имён, zator" yellow
    fi
    i=$((i+1))
  done
  submenu_item "$create_idx" "Создать/заменить набор… (в sni_user.txt)"
  submenu_item "$delete_idx" "Удалить свой набор…"
  submenu_item "0" "Назад"
  echo ""
}

sni_pool_sets_submenu() {
  local ans i idx name n origin
  local -a sets=()
  while true; do
    sni_pool_cache_reset
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    sets=()
    while IFS= read -r name; do
      [ -n "$name" ] && sets+=("$name")
    done < <(sni_pool_sets_list)

    local sets_cnt="${#sets[@]}"
    local create_idx=$(( sets_cnt + 1 ))
    local delete_idx=$(( sets_cnt + 2 ))

    ui_menu_read "Наборы SNI" _sni_pool_sets_submenu_draw "${ans:-}"
    ans=$MENU_ANSWER
    if [ "$ans" = "0" ] || [ -z "$ans" ]; then
      return
    elif ui_is_number_in_range "$ans" 1 "$sets_cnt"; then
      idx=$((ans-1))
      name="${sets[$idx]}"
      if [ "$(sni_pool_set_origin "$name")" = "user" ]; then
        sni_pool_sets_edit "$name"
      else
        sni_pool_sets_view "$name"
      fi
    elif [ "$ans" = "$create_idx" ]; then
      read -re -p "Имя набора (латиница/цифры/подчёркивание, 0 - отмена): " name || name=""
      if [ "$name" = "0" ] || [ -z "$name" ]; then
        :
      elif ! sni_pool_set_name_valid "$name"; then
        echo -e "${red}Некорректное имя: строчные латиница/цифры/подчёркивание, 1..32 символа.${plain}"
        pause_enter
      else
        sni_pool_sets_edit "$name"
      fi
    elif [ "$ans" = "$delete_idx" ]; then
      read -re -p "Имя своего набора для удаления (0 - отмена): " name || name=""
      if [ "$name" = "0" ] || [ -z "$name" ]; then
        :
      elif ! sni_pool_set_name_valid "$name"; then
        echo -e "${red}Некорректное имя набора.${plain}"
        pause_enter
      else
        sni_pool_set_delete "$name"
        case $? in
          0) echo -e "${green}Набор «${name}» удалён из sni_user.txt.${plain}" ;;
          3) echo -e "${yellow}Нельзя: набор занят в sni_pool.tsv или не является вашим.${plain}" ;;
          *) echo -e "${red}Не удалось удалить набор «${name}».${plain}" ;;
        esac
        pause_enter
      fi
    else
      ui_invalid_input
    fi
  done
}

_sni_pool_submenu_draw() {
  echo -e "${cyan}--- SNI-пул: наборы невинных имён с автосменой ---${plain}"
  echo ""
  echo -e "${yellow}Клон профиля берёт следующий SNI набора на каждое новое соединение.${plain}"
  echo -e "${yellow}Пул игнорируется, если в меню «SNI клон-стратегий» задан один домен.${plain}"
  echo -e "${yellow}Меняется на лету, рестарт zapret2 не нужен.${plain}"
  echo ""
  i=1
  for idx in "${!profiles[@]}"; do
    v="$(sni_pool_display "${profiles[$idx]}")"
    pin="$(sni_override_get "${profiles[$idx]}")"
    if [ -n "$pin" ]; then
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "пин: $pin" yellow
    else
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "$v" green
    fi
    i=$((i+1))
  done
  submenu_item "$sets_idx" "Наборы SNI — создание/правка/удаление"
  submenu_item "0" "Назад"
  echo ""
}

sni_pool_submenu() {
  local p ans i idx v pin
  local profiles=() titles=()
  while read -r p; do
    profiles+=("$p")
    titles+=("$(config_profile_title "$p")")
  done < <(sni_pool_supported_profiles)
  local sets_idx=$(( ${#profiles[@]} + 1 ))

  while true; do
    sni_pool_cache_reset
    sni_pool_cache_warm
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "SNI-пул: наборы невинных имён с автосменой" _sni_pool_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER
    if [ "$ans" = "0" ] || [ -z "$ans" ]; then
      return
    elif ui_is_number_in_range "$ans" 1 "$(( ${#profiles[@]} ))"; then
      idx=$((ans-1))
      sni_pool_profile_pick "${profiles[$idx]}" "${titles[$idx]}"
    elif [ "$ans" = "$sets_idx" ]; then
      sni_pool_sets_submenu
    else
      ui_invalid_input
    fi
  done
}

# --- Режим фейков: классика / клоны по профилям (mode_override.tsv) ---
# clone — блоб стратегии (maxru|fake_default_tls) строится в рантайме из
# ClientHello пользователя, SNI клона — из меню SNI, SNI-пула или невинный
# дефолт; classic — штатные блобы конфига (текущее поведение). Меняется на лету.

# Ярлык режима профиля для списков меню: [blob] — штатные блобы конфига
# (классика; профиль 5 QUIC — всегда он, клоны/SNI не про UDP),
# [clone-solo] — клон ClientHello с одним SNI (пин sni_override или дефолт
# www.google.com), [clone-pool] — клон с пулом (автосмена набора).
fake_mode_profile_tag() {
  local profile="$1" mode pin rows
  sni_pool_mode_of "$profile" mode
  if [ "$mode" != "clone" ]; then
    printf '[blob]'
    return 0
  fi
  sni_pool_pin_of "$profile" pin
  sni_pool_list "$profile" rows
  if [ -n "$pin" ] || [ -z "$rows" ]; then
    printf '[clone-solo]'
  else
    printf '[clone-pool]'
  fi
}

# Короткая SNI-сводка профиля для строки «Сейчас:» списков меню. У классики
# ([blob]) без пина/пула SNI не участвует — пусто, чтобы не шуметь; дефолт
# показываем только в режиме clone.
fake_mode_sni_summary() {
  local profile="$1" pin
  pin="$(sni_override_get "$profile")"
  if [ -n "$pin" ]; then
    printf 'SNI: %s (пин)' "$pin"
    return 0
  fi
  if [ -n "$(sni_pool_list "$profile")" ]; then
    printf 'SNI: %s' "$(sni_pool_display "$profile")"
    return 0
  fi
  if [ "$(mode_override_get "$profile")" = "clone" ]; then
    printf 'SNI: www.google.com (дефолт)'
  fi
  return 0
}

# Раскрашенная SNI-сводка для «Сейчас:» п.16: служебные слова («SNI:»,
# «набор», детали в скобках) — жёлтым, само значение (имя набора / домен
# пина / «свой список») — зелёным.
fake_mode_sni_summary_colored() {
  local profile="$1" pin d name rest rows mode pre base extra
  sni_pool_pin_of "$profile" pin
  if [ -n "$pin" ]; then
    echo -e "${yellow}SNI: ${plain}${green}${pin}${plain}${yellow} (пин)${plain}"
    return 0
  fi
  sni_pool_list "$profile" rows
  if [ -n "$rows" ]; then
    d="$(sni_pool_display "$profile")"
    case "$d" in
      "набор "*"("*")")
        pre="${d%% (*}"        # «набор google» | «набор google + свои»
        rest="(${d##*(}"       # «(9 имён, по кругу, автосмена)»
        name="${pre#набор }"
        case "$name" in
          *" "*) base="${name%% *}"; extra=" ${name#* }" ;;
          *) base="$name"; extra="" ;;
        esac
        echo -e "${yellow}SNI: набор ${plain}${green}${base}${plain}${yellow}${extra} ${rest}${plain}"
        ;;
      "свой список "*"("*")")
        rest="(${d##*(}"
        echo -e "${yellow}SNI: ${plain}${green}свой список${plain}${yellow} ${rest}${plain}"
        ;;
      *)
        echo -e "${yellow}SNI: ${d}${plain}"
        ;;
    esac
    return 0
  fi
  sni_pool_mode_of "$profile" mode
  if [ "$mode" = "clone" ]; then
    echo -e "${yellow}SNI: www.google.com (дефолт)${plain}"
  fi
  return 0
}

fake_mode_sni_display() {
  local sni
  sni="$(sni_override_get "$1")"
  if [ -n "$sni" ]; then
    echo "$sni"
  elif [ -n "$(sni_pool_effective "$1")" ]; then
    sni_pool_display "$1"
  else
    echo "www.google.com (дефолт)"
  fi
}

_fake_mode_profile_pick_draw() {
  echo -e "${cyan}--- Профиль $profile ($title): режим фейков ---${plain}"
  echo ""
  if [ "$cur" = "clone" ]; then
    echo -e "${yellow}Сейчас: ${green}клоны (ClientHello пользователя)${plain}"
  else
    echo -e "${yellow}Сейчас: ${green}классика (штатные блобы конфига)${plain}"
  fi
  echo -e "${yellow}SNI клона: ${plain}${green}$(fake_mode_sni_display "$profile")${plain}${yellow} — меняется в меню SNI / SNI-пул${plain}"
  echo -e "${yellow}Лимит клона: ${plain}${green}$(clone_size_display "$profile")${plain}${yellow} — меняется в меню «Размер клонов»${plain}"
  echo ""
  submenu_item "1" "Классика — штатные блобы конфига (сброс режима)"
  submenu_item "2" "Клоны — ClientHello пользователя с невинным SNI"
  submenu_item "0" "Назад"
  echo ""
}

fake_mode_profile_pick() {
  local profile="$1" title="$2" choice cur dsc

  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    cur="$(mode_override_get "$profile")"
    ui_menu_read "Режим фейков / $title" _fake_mode_profile_pick_draw "${choice:-}"
    choice=$MENU_ANSWER
    case "$choice" in
      "0"|"")
        return
        ;;
      "1")
        if mode_override_clear "$profile"; then
          echo -e "${green}Сброшено: профиль $profile вернулся к классике.${plain}"
          echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
          telemetry_notify
        else
          echo -e "${red}Не удалось сбросить режим.${plain}"
        fi
        pause_enter
        ;;
      "2")
        # ВРЕМЕННЫЙ ГЕЙТ (просьба владельца): Discord — только с явного
        # согласия; отказ = no-op для профиля (см. массовый гейт ниже).
        if [ "$profile" = 4 ] && [ "$(mode_override_get 4)" != "clone" ]; then
          echo ""
          echo -e "${yellow}Внимание: клоны не корректно работают с Discord.${plain}"
          dsc=""
          read -re -p "Включить клоны для Discord? 1 - да, Enter - нет: " dsc || dsc=""
          if [ "$dsc" != "1" ]; then
            echo -e "${yellow}Отменено: профиль 4 остаётся на классике.${plain}"
            pause_enter
            continue
          fi
        fi
        if mode_override_set "$profile" clone; then
          echo -e "${green}Профиль $profile: клоны ClientHello пользователя с невинным SNI.${plain}"
          echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
          telemetry_notify
        else
          echo -e "${red}Не удалось сохранить режим.${plain}"
        fi
        pause_enter
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

_fake_mode_submenu_draw() {
  echo -e "${cyan}--- Режим фейков: классика / клоны ---${plain}"
  echo ""
  echo -e "${yellow}Клоны: блоб стратегии (maxru|fake_default_tls) строится из${plain}"
  echo -e "${yellow}ClientHello пользователя, SNI — невинный (меню SNI рядом).${plain}"
  echo -e "${yellow}Классика: штатные блобы конфига, как прописано.${plain}"
  echo -e "${yellow}Меняется на лету, рестарт zapret2 не нужен.${plain}"
  echo ""
  i=1
  for idx in "${!profiles[@]}"; do
    v="$(mode_override_get "${profiles[$idx]}")"
    if [ "$v" = "clone" ]; then
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "клоны" green
    else
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "классика" yellow
    fi
    i=$((i+1))
  done
  submenu_item "$all_clone" "Клоны — включить для всех профилей"
  submenu_item "$all_classic" "Классика — включить для всех профилей"
  submenu_item "0" "Назад"
  echo ""
}

fake_mode_submenu() {
  local p ans i idx v dsc dsc_skip
  local profiles=() titles=()
  while read -r p; do
    profiles+=("$p")
    titles+=("$(config_profile_title "$p")")
  done < <(mode_override_supported_profiles)
  local all_clone=$(( ${#profiles[@]} + 1 ))
  local all_classic=$(( ${#profiles[@]} + 2 ))

  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Режим фейков: классика / клоны" _fake_mode_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER
    if [ "$ans" = "0" ] || [ -z "$ans" ]; then
      return
    elif ui_is_number_in_range "$ans" 1 "$(( ${#profiles[@]} ))"; then
      idx=$((ans-1))
      fake_mode_profile_pick "${profiles[$idx]}" "${titles[$idx]}"
    elif [ "$ans" = "$all_clone" ]; then
      # ВРЕМЕННЫЙ ГЕЙТ (просьба владельца, 2026-10): Discord не включаем
      # молча — клоны некорректно работают с Discord (см. fake_mode_profile_pick).
      # Отказ = клоны всем, кроме Discord; согласие = как раньше, всем.
      dsc_skip=0
      if [ "$(mode_override_get 4)" != "clone" ]; then
        echo ""
        echo -e "${yellow}Внимание: клоны не корректно работают с Discord.${plain}"
        dsc=""
        read -re -p "Включить клоны и для Discord? 1 - да, Enter - нет (остальным включим): " dsc || dsc=""
        [ "$dsc" = "1" ] || dsc_skip=1
      fi
      for p in "${profiles[@]}"; do
        if [ "$dsc_skip" = 1 ] && [ "$p" = "4" ]; then continue; fi
        mode_override_set "$p" clone || echo -e "${red}Не удалось включить клоны для профиля $p.${plain}"
      done
      if [ "$dsc_skip" = 1 ]; then
        echo -e "${green}Клоны включены для всех профилей, кроме Discord (4) — там осталась классика.${plain}"
      else
        echo -e "${green}Клоны включены для всех профилей.${plain}"
      fi
      echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
      telemetry_notify
      pause_enter
    elif [ "$ans" = "$all_classic" ]; then
      for p in "${profiles[@]}"; do
        mode_override_clear "$p" || echo -e "${red}Не удалось сбросить режим профиля $p.${plain}"
      done
      echo -e "${green}Классика включена для всех профилей.${plain}"
      echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
      telemetry_notify
      pause_enter
    else
      ui_invalid_input
    fi
  done
}

# --- Размер клон-пакетов по профилям (clonesize.tsv) ---
# Максимальный размер клон-пакета в режиме клонов; нет строки = без
# пользовательского ограничения. Верхняя граница ТСПУ 1200 Б держится
# системой всегда (режется любой TLS-фейк). Резка согласованная — контракт
# «не больше лимита», точный размер недостижим (резка идёт группами
# расширений). Меняется на лету, рестарт не нужен.

clone_size_display() {
  local v
  v="$(clone_size_get "$1")"
  if [ -n "$v" ]; then
    echo "${v} Б"
  else
    echo "без ограничения"
  fi
}

clone_size_small_warn() {
  if [ "$1" -lt 300 ] 2>/dev/null; then
    echo -e "${yellow}Внимание: при лимите ниже ~300 Б большие ClientHello${plain}"
    echo -e "${yellow}не влезут даже после резки — клоны таких потоков откатятся на штатный блоб.${plain}"
  fi
  echo -e "${yellow}Подсказка: на стратегиях, где фейк шлётся кусками вместе с реальным${plain}"
  echo -e "${yellow}CH (multisplit/fakeddisorder с блобом), резаный клон большого потока${plain}"
  echo -e "${yellow}может валить поток — для клонов лучше цельно-фейковые стратегии${plain}"
  echo -e "${yellow}(fake + repeats, сплит реального без блоба).${plain}"
}

_clone_size_profile_pick_draw() {
  echo -e "${cyan}--- Профиль $profile ($title): максимальный размер клон-пакетов ---${plain}"
  echo ""
  if [ -n "$cur" ]; then
    echo -e "${yellow}Сейчас: ${green}${cur} Б${plain}"
  else
    echo -e "${yellow}Сейчас: ${plain}${green}без ограничения${plain}"
  fi
  echo ""
  submenu_item "1" "Без ограничения (сброс; границу ТСПУ 1200 Б держит система)"
  i=2
  for preset in "${presets[@]}"; do
    submenu_item "$i" "Клоны не больше ${preset} Б"
    i=$((i+1))
  done
  submenu_item "$custom_idx" "Свой размер (64..1200 Б)..."
  submenu_item "0" "Назад"
  echo ""
}

clone_size_profile_pick() {
  local profile="$1" title="$2" choice cur preset size i
  local presets=()
  while IFS= read -r preset; do presets+=("$preset"); done < <(clone_size_presets)
  local custom_idx=$(( ${#presets[@]} + 2 ))

  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x
    cur="$(clone_size_get "$profile")"
    ui_menu_read "Размер клонов / $title" _clone_size_profile_pick_draw "${choice:-}"
    choice=$MENU_ANSWER
    if [ "$choice" = "0" ] || [ -z "$choice" ]; then
      return
    elif [ "$choice" = "1" ]; then
      if clone_size_clear "$profile"; then
        echo -e "${green}Сброшено: клоны профиля $profile без пользовательского ограничения.${plain}"
        echo -e "${yellow}Граница ТСПУ 1200 Б держится всегда. Применится сам в течение ~2 секунд.${plain}"
        telemetry_notify
      else
        echo -e "${red}Не удалось сбросить ограничение.${plain}"
      fi
      pause_enter
    elif ui_is_number_in_range "$choice" 2 "$(( custom_idx - 1 ))"; then
      preset="${presets[$((choice-2))]}"
      if clone_size_set "$profile" "$preset"; then
        echo -e "${green}Профиль $profile: клон-пакеты не больше ${preset} Б.${plain}"
        echo -e "${yellow}Клоны больше лимита режутся согласованно (без post-quantum key_share);${plain}"
        echo -e "${yellow}не влезло — штатный блоб конфига.${plain}"
        echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
        clone_size_small_warn "$preset"
        telemetry_notify
      else
        echo -e "${red}Не удалось сохранить ограничение.${plain}"
      fi
      pause_enter
    elif [ "$choice" = "$custom_idx" ]; then
      read -re -p "Размер в байтах (64..1200), 0 - отмена: " size || size=""
      if [ "$size" = "0" ]; then
        :
      elif [ -n "$size" ] && clone_size_valid "$size"; then
        if clone_size_set "$profile" "$size"; then
          echo -e "${green}Профиль $profile: клон-пакеты не больше ${size} Б.${plain}"
          echo -e "${yellow}Клоны больше лимита режутся согласованно (без post-quantum key_share);${plain}"
        echo -e "${yellow}не влезло — штатный блоб конфига.${plain}"
          echo -e "${yellow}Применится сам в течение ~2 секунд, рестарт не нужен.${plain}"
          clone_size_small_warn "$size"
          telemetry_notify
        else
          echo -e "${red}Не удалось сохранить ограничение.${plain}"
        fi
      else
        echo -e "${red}Некорректный размер: целое число 64..1200 (байты).${plain}"
      fi
      pause_enter
    else
      ui_invalid_input
    fi
  done
}

tls_blob_vers_submenu() {
  local cfg="/opt/zapret2/config"
  [ ! -f "$cfg" ] && cfg="/opt/zapret2/config.default"
  local p ans i idx v
  local profiles=() titles=()
  while read -r p; do
    profiles+=("$p")
    titles+=("$(config_profile_title "$p")")
  done < <(blob_vers_supported_profiles)

  while true; do
    clear -x
    echo -e "${cyan}--- TLS-сигнатура фейков (3-й байт, по профилям) ---${plain}"
    echo ""
    echo -e "${yellow}Android/Linux обычно шлют сигнатуру с байтом 03, Windows — с 01.${plain}"
    echo -e "${yellow}Смена 3-го байта у фейков профиля (файловых блобов и клонов CH)${plain}"
    echo -e "${yellow}иногда помогает обойти ТСПУ. Штука экспериментальная.${plain}"
        echo -e "${yellow}«Не задано» — байты файла блоба как есть. Смена требует рестарта (п.2).${plain}"
    echo ""
    i=1
    for idx in "${!profiles[@]}"; do
      v="$(blob_vers_get "${profiles[$idx]}")"
      if [ -n "$v" ]; then
        [ "$v" = "orig" ] && v="исходный пакет" || v="16 03 $v"
        submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "$v" green
      else
        submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "не задано" yellow
      fi
      i=$((i+1))
    done
    submenu_item "$i" "Для всех профилей — задать сигнатуру сразу всем"
    local all_item=$i
    echo ""
    submenu_item "0" "Назад"
    echo ""

    read -re -p "Ваш выбор: " ans || ans=""
    if [ "$ans" = "0" ] || [ -z "$ans" ]; then
      return
    elif [ "$ans" = "$all_item" ]; then
      tls_blob_vers_all_pick "$cfg"
    elif ui_is_number_in_range "$ans" 1 "$(( ${#profiles[@]} ))"; then
      idx=$((ans-1))
      tls_blob_vers_profile_pick "${profiles[$idx]}" "${titles[$idx]}" "$cfg"
    else
      ui_invalid_input
    fi
  done
}

tls_blob_vers_all_pick() {
  local cfg="$1" choice v
  while true; do
    clear -x
    echo -e "${cyan}--- TLS-сигнатура фейков: все профили сразу ---${plain}"
    echo ""
    echo -e "${yellow}Задаёт одну сигнатуру всем TLS-профилям (1/2/3/4/8),${plain}"
    echo -e "${yellow}перезаписывая индивидуальные настройки. Рестарт (п.2).${plain}"
    echo ""
    submenu_item "1" "01 — сигнатура 16 03 01 (так шлёт Windows)"
    submenu_item "2" "02 — сигнатура 16 03 02"
    submenu_item "3" "03 — сигнатура 16 03 03 (так шлют Android/Linux)"
    submenu_item "4" "Чередование 02/03 — динамическая"
    submenu_item "5" "Не задано — очистить у всех"
    submenu_item "0" "Назад"
    echo ""

    read -re -p "Ваш выбор: " choice || choice=""
    case "$choice" in
      "0"|"")
        return
        ;;
      [1-5])
        case "$choice" in
          1) v="01" ;;
          2) v="02" ;;
          3) v="03" ;;
          4) v="alt" ;;
          5) v="" ;;
        esac
        local p
        for p in $(blob_vers_supported_profiles); do
          if [ -n "$v" ]; then blob_vers_set "$p" "$v" || true; else blob_vers_clear "$p"; fi
        done
        blob_vers_apply_file "$cfg"
        echo -e "${green}Сигнатура ${v:-не задано} применена ко всем профилям.${plain}"
        echo -e "${yellow}Перезапустите zapret2 (пункт 2 меню), чтобы блоб перезагрузился.${plain}"
        telemetry_notify
        pause_enter
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

tls_blob_vers_profile_pick() {
  local profile="$1" title="$2" cfg="$3" cur choice v
  while true; do
    clear -x
    cur="$(blob_vers_get "$profile")"
    echo -e "${cyan}--- Профиль $profile ($title): TLS-сигнатура фейков ---${plain}"
    echo ""
    case "$cur" in
      "") echo -e "${yellow}Сейчас: не задано (как сейчас)${plain}" ;;
      orig) echo -e "${green}Сейчас: исходный пакет (байты не меняются)${plain}" ;;
      alt) echo -e "${green}Сейчас: чередование 02/03${plain}" ;;
      *) echo -e "${green}Сейчас: 16 03 ${cur}${plain}" ;;
    esac
    echo ""
    submenu_item "1" "01 — сигнатура 16 03 01 (так шлёт Windows)"
    submenu_item "2" "02 — сигнатура 16 03 02"
    submenu_item "3" "03 — сигнатура 16 03 03 (так шлют Android/Linux)"
    submenu_item "4" "Чередование 02/03 — динамическая"
    submenu_item "5" "Не задано — как сейчас"
    submenu_item "0" "Назад"
    echo ""

    read -re -p "Ваш выбор: " choice || choice=""
    case "$choice" in
      "0"|"")
        return
        ;;
      [1-5])
        case "$choice" in
          1) v="01" ;;
          2) v="02" ;;
          3) v="03" ;;
          4) v="alt" ;;
          5) v="" ;;
        esac
        if [ -n "$v" ]; then
          blob_vers_set "$profile" "$v" || { echo -e "${red}Не удалось сохранить.${plain}"; pause_enter; continue; }
        else
          blob_vers_clear "$profile"
        fi
        if blob_vers_apply_file "$cfg"; then
          echo -e "${green}Профиль $profile: сигнатура ${v:-не задано}.${plain}"
          echo -e "${yellow}Перезапустите zapret2 (пункт 2 меню), чтобы блоб перезагрузился.${plain}"
          telemetry_notify
        else
          echo -e "${red}Не удалось применить к конфигу.${plain}"
        fi
        pause_enter
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

# --- Draw для clone_size_submenu (ui_menu_read/TUI) ---
_clone_size_submenu_draw() {
  echo -e "${cyan}--- Размер клон-пакетов (лимит байт по профилям) ---${plain}"
  echo ""
  echo -e "${yellow}Действует в режиме клонов: клон отправляется только целым${plain}"
  echo -e "${yellow}в пределах лимита; клоны больше лимита не шлются — штатный блоб.${plain}"
  echo -e "${yellow}Нет строки = граница ТСПУ 1200 Б. Меняется на лету, рестарт не нужен.${plain}"
  echo ""
  i=1
  for idx in "${!profiles[@]}"; do
    v="$(clone_size_get "${profiles[$idx]}")"
    if [ -n "$v" ]; then
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "${v} Б" green
    else
      submenu_status_item "$i" "Профиль ${profiles[$idx]} — ${titles[$idx]}" "без ограничения" yellow
    fi
    i=$((i+1))
  done
  submenu_item "0" "Назад"
  echo ""
}

clone_size_submenu() {
  local p ans i idx v
  local profiles=() titles=()
  while read -r p; do
    profiles+=("$p")
    titles+=("$(config_profile_title "$p")")
  done < <(clone_size_supported_profiles)

  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Размер клон-пакетов (лимит байт по профилям)" _clone_size_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER
    if [ "$ans" = "0" ] || [ -z "$ans" ]; then
      return
    elif ui_is_number_in_range "$ans" 1 "$(( ${#profiles[@]} ))"; then
      idx=$((ans-1))
      clone_size_profile_pick "${profiles[$idx]}" "${titles[$idx]}"
    else
      ui_invalid_input
    fi
  done
}

# --- Watchdog zapret2: включение/выключение (пункт 19-6) ---
# Файлы докачиваются из репозитория при отсутствии (z2r_download_project_file),
# поэтому в ветке они живут как исходники, а на роутере появляются по требованию.

watchdog_entware_script() { printf '%s\n' "${ZATOR_ROOT:-/opt/zator}/z2r_lib/zapret2-watchdog"; }
# Пути автозапуска переопределяются через env (тесты подставляют временные файлы).
watchdog_entware_init() { printf '%s\n' "${Z2R_ENTWARE_INIT:-/opt/etc/init.d/S91zapret2-watchdog}"; }
watchdog_wrt_init() { printf '%s\n' "${Z2R_WRT_INIT:-/etc/init.d/zapret2-watchdog}"; }

watchdog_supported() { [ "${OSystem:-}" = "entware" ] || [ "${OSystem:-}" = "WRT" ]; }

# Проверка, что pid действительно принадлежит нашему демону watchdog: pid мог
# переиспользоваться посторонним процессом после смерти демона — такому
# сигналить (TERM/KILL) нельзя. Сверяются строго ПЕРВЫЕ аргументы cmdline с
# каноническим путём нашего скрипта: либо сам скрипт как argv[0] (прямой
# запуск), либо «sh наш-скрипт …» — при shebang-запуске ядро подставляет
# интерпретатор первым аргументом. Упоминание пути в дальних аргументах
# чужого процесса и тот же basename из другого каталога «нашими» не
# считаются — fail-closed безопаснее ложного kill. /proc/pid/exe здесь не
# помощник: для скриптов он указывает на busybox, как и у любого процесса.
wd_pid_is_ours() {
  local script cmdl line1 line2
  script="$(watchdog_entware_script)"
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$1/cmdline" ] || return 1
  cmdl="$(tr '\0' '\n' <"/proc/$1/cmdline" 2>/dev/null)"
  line1="$(printf '%s\n' "$cmdl" | sed -n 1p)"
  line2="$(printf '%s\n' "$cmdl" | sed -n 2p)"
  [ -n "$line1" ] || return 1
  if [ "$line1" = "$script" ]; then
    return 0
  fi
  case "$line1" in
    sh | */sh) [ "$line2" = "$script" ] && return 0 ;;
  esac
  return 1
}

# Статус для меню: работает / выключен / не установлен / недоступно.
watchdog_status_text() {
  local target
  if ! watchdog_supported; then
    printf '%s\n' "недоступно"
    return 0
  fi
  if [ "${OSystem:-}" = "WRT" ]; then
    target="$(watchdog_wrt_init)"
  else
    target="$(watchdog_entware_script)"
  fi
  if [ ! -x "$target" ]; then
    printf '%s\n' "не установлен"
  elif "$target" status >/dev/null 2>&1; then
    printf '%s\n' "работает"
  else
    printf '%s\n' "выключен"
  fi
}

# Переключатель: не установлен/выключен → скачать (если нужно) + включить
# в автозагрузку + запустить; работает → остановить и убрать из автозагрузки.
# Каждый небыстрый шаг печатается ДО его выполнения: остановка идёт до ~35
# секунд (демон выходит только после текущего цикла проверки), молчание в
# это время выглядит как зависание меню.
# Все шаги проверяются на ошибку: частично применённое состояние — это
# ненулевой код возврата и откат там, где возможно; вызывающий код использует
# «watchdog_toggle || true», поэтому рассчитывать на set -e нельзя.
watchdog_toggle() {
  local script init
  if ! watchdog_supported; then
    echo -e "${yellow}Watchdog доступен на Keenetic/Entware и OpenWRT.${plain}"
    return 1
  fi
  if [ "${OSystem:-}" = "WRT" ]; then
    init="$(watchdog_wrt_init)"
    if [ -x "$init" ] && "$init" status >/dev/null 2>&1; then
      echo -e "${cyan}Останавливаю watchdog и убираю из автозагрузки (procd)...${plain}"
      echo -e "${yellow}Подождите: остановка занимает до ~35 секунд (демон завершается после текущего цикла проверки) — это не зависание.${plain}"
      if ! "$init" stop >/dev/null 2>&1; then
        echo -e "${red}Не удалось остановить watchdog.${plain}"
        return 1
      fi
      if ! "$init" disable >/dev/null 2>&1; then
        echo -e "${red}Watchdog остановлен, но убрать его из автозагрузки не удалось.${plain}"
        return 1
      fi
      echo -e "${yellow}Watchdog остановлен и убран из автозагрузки.${plain}"
      return 0
    fi
    if [ ! -x "$init" ]; then
      echo -e "${cyan}Скачиваю watchdog с репозитория (init.d/openwrt/zapret2-watchdog)...${plain}"
      if ! z2r_download_project_file "$init" "init.d/openwrt/zapret2-watchdog"; then
        echo -e "${red}Не удалось скачать watchdog с репозитория.${plain}"
        return 1
      fi
      if ! chmod +x "$init"; then
        echo -e "${red}Не удалось сделать init-скрипт watchdog исполняемым.${plain}"
        return 1
      fi
    fi
    echo -e "${cyan}Включаю автозапуск и запускаю watchdog (procd)...${plain}"
    if ! "$init" enable >/dev/null 2>&1; then
      echo -e "${red}Не удалось включить автозапуск watchdog.${plain}"
      return 1
    fi
    if ! "$init" start; then
      echo -e "${red}Watchdog не удалось запустить — посмотрите лог: /opt/zator/z2r_lib/zapret2-watchdog.log${plain}"
      # откат: не оставляем в автозагрузке то, что не запустилось
      "$init" disable >/dev/null 2>&1
      return 1
    fi
    echo -e "${green}Watchdog установлен и включён (автозапуск).${plain}"
    return 0
  fi
  script="$(watchdog_entware_script)"
  init="$(watchdog_entware_init)"
  if [ -x "$script" ] && "$script" status >/dev/null 2>&1; then
    echo -e "${cyan}Останавливаю watchdog и убираю из автозагрузки...${plain}"
    echo -e "${yellow}Подождите: остановка занимает до ~35 секунд (демон доигрывает текущий 30-секундный цикл проверки и выходит) — это не зависание.${plain}"
    if ! "$script" stop; then
      echo -e "${red}Не удалось остановить watchdog.${plain}"
      return 1
    fi
    if ! rm -f "$init" || [ -e "$init" ]; then
      echo -e "${red}Watchdog остановлен, но убрать обёртку автозапуска ($init) не удалось.${plain}"
      return 1
    fi
    echo -e "${yellow}Watchdog остановлен и убран из автозагрузки.${plain}"
    return 0
  fi
  if [ ! -x "$script" ]; then
    echo -e "${cyan}Скачиваю watchdog с репозитория (Entware/zapret2-watchdog)...${plain}"
    if ! z2r_download_project_file "$script" "Entware/zapret2-watchdog"; then
      echo -e "${red}Не удалось скачать watchdog с репозитория.${plain}"
      return 1
    fi
    if ! chmod +x "$script"; then
      echo -e "${red}Не удалось сделать скрипт watchdog исполняемым.${plain}"
      return 1
    fi
  fi
  echo -e "${cyan}Настраиваю автозапуск и запускаю watchdog...${plain}"
  if ! mkdir -p "$(dirname "$init")"; then
    echo -e "${red}Не удалось создать каталог автозапуска ($(dirname "$init")).${plain}"
    return 1
  fi
  cat > "$init" <<WRAPPER || { echo -e "${red}Не удалось создать обёртку автозапуска ($init).${plain}"; rm -f "$init"; return 1; }
#!/bin/sh
# Автозапуск watchdog zapret2 (создан z2r, пункт 19-6). Сам watchdog: $script
case "\$1" in
  start|stop|restart|status) exec "$script" "\$1" ;;
  *) echo "usage: \$0 {start|stop|restart|status}" >&2; exit 1 ;;
esac
WRAPPER
  if ! chmod +x "$init"; then
    echo -e "${red}Не удалось сделать обёртку автозапуска исполняемой ($init).${plain}"
    rm -f "$init"
    return 1
  fi
  if "$script" start; then
    echo -e "${green}Watchdog установлен и включён (автозапуск $init).${plain}"
  else
    echo -e "${red}Watchdog не удалось запустить — посмотрите лог: /opt/zator/z2r_lib/zapret2-watchdog.log${plain}"
    # откат: не оставляем автозапуск того, что не запустилось
    rm -f "$init"
    return 1
  fi
}

# Полное снятие watchdog при удалении zapret2/zator (пункты меню 4 и 44):
# остановить демона и убрать его файлы (скрипт, конфиг, обёртку автозапуска,
# лог). При обновлении/переустановке zapret2 НЕ вызывается — там watchdog
# сознательно переживает обновление: init-скрипт zapret2 вернётся на место.
# Каждый шаг проверяется по факту: неполная зачистка — это ненулевой код
# возврата и явное предупреждение (вызывающий код печатает свою ошибку через
# «|| echo», и он должен реально срабатывать).
watchdog_uninstall() {
  local script init conf pidfile pid i killed=0 removed=0 errors=0
  conf="${ZATOR_ROOT:-/opt/zator}/z2r_lib/zapret2-watchdog.conf"
  if ! watchdog_supported; then
    return 0
  fi
  if [ "${OSystem:-}" = "WRT" ]; then
    init="$(watchdog_wrt_init)"
    if [ -e "$init" ]; then
      removed=1
      if [ -x "$init" ]; then
        if ! "$init" stop >/dev/null 2>&1; then
          errors=$((errors + 1))
        fi
        if ! "$init" disable >/dev/null 2>&1; then
          errors=$((errors + 1))
        fi
      fi
      rm -f "$init"
      if [ -e "$init" ]; then
        errors=$((errors + 1))
      fi
    fi
  else
    script="$(watchdog_entware_script)"
    init="$(watchdog_entware_init)"
    pidfile="${Z2R_WATCHDOG_PIDFILE:-/opt/var/run/zapret2-watchdog.pid}"
    # pidfile и живого демона зачищаем ВСЕГДА, даже если файлы установки уже
    # частично удалены: иначе демон останется висеть сиротой без файлов.
    pid=""
    [ -r "$pidfile" ] && pid=$(cat "$pidfile" 2>/dev/null)
    if wd_pid_is_ours "$pid"; then
      killed=1
      # Быстрая остановка: TERM, 3 секунды, KILL. Штатный stop ждёт до ~35
      # секунд (демон выходит после текущего sleep) — для удаления долго, а
      # оставлять живым процесс, файл скрипта которого сейчас снесём, нельзя.
      kill "$pid" 2>/dev/null
      i=0
      while [ "$i" -lt 3 ] && wd_pid_is_ours "$pid"; do
        sleep 1
        i=$((i + 1))
      done
      # повторная сверка перед KILL: pid мог переиспользоваться посторонним
      if wd_pid_is_ours "$pid"; then
        kill -9 "$pid" 2>/dev/null
        sleep 1
        if wd_pid_is_ours "$pid"; then
          errors=$((errors + 1))
        fi
      fi
    fi
    rm -f "$pidfile"
    if [ -e "$pidfile" ]; then
      errors=$((errors + 1))
    fi
    if [ -e "$script" ] || [ -e "$init" ]; then
      removed=1
    fi
    rm -f "$init" "$script"
    if [ -e "$init" ] || [ -e "$script" ]; then
      errors=$((errors + 1))
    fi
  fi
  # Конфиг общий для WRT и Entware и мог осиротеть раньше скрипта —
  # чистим его вне платформенных веток
  if [ -e "$conf" ]; then
    removed=1
  fi
  rm -f "$conf"
  if [ -e "$conf" ]; then
    errors=$((errors + 1))
  fi
  # лог: новая локация в root-owned /opt/zator/z2r_lib + старая в /tmp
  # (осталась от прежних версий watchdog); зачистка лога best-effort
  rm -f /tmp/zapret2-watchdog.log 2>/dev/null || :
  rm -f "${ZATOR_ROOT:-/opt/zator}/z2r_lib/zapret2-watchdog.log" 2>/dev/null || :
  if [ "$errors" -gt 0 ]; then
    echo -e "${red}Watchdog удалён не полностью: часть шагов завершилась с ошибкой — процесс или файлы могли остаться.${plain}"
    return 1
  fi
  if [ "$removed" = 1 ] || [ "$killed" = 1 ]; then
    echo -e "${yellow}Watchdog остановлен и удалён (демон, автозапуск, файлы).${plain}"
  fi
  return 0
}

# После обновления/переустановки zapret2: демон мог самоостановиться, пока
# init-скрипт zapret2 отсутствовал (удаление и новая установка идут минуты).
# Если watchdog был включён — поднимаем его обратно. Неудачный запуск — это
# предупреждение и ненулевой код возврата: установщик продолжит работу через
# «|| true», но пользователь увидит, что watchdog остался выключен.
watchdog_ensure_running() {
  local target init
  watchdog_supported || return 0
  if [ "${OSystem:-}" = "WRT" ]; then
    target="$(watchdog_wrt_init)"
    [ -x "$target" ] && "$target" enabled >/dev/null 2>&1 || return 0
  else
    target="$(watchdog_entware_script)"
    init="$(watchdog_entware_init)"
    # Обёртка автозапуска = признак «был включён»: нет её — не поднимаем.
    [ -x "$target" ] && [ -x "$init" ] || return 0
  fi
  "$target" status >/dev/null 2>&1 && return 0
  if ! "$target" start >/dev/null 2>&1; then
    echo -e "${red}Watchdog zapret2 НЕ смог запуститься после обновления — включите его вручную (пункт 19-6), лог: /opt/zator/z2r_lib/zapret2-watchdog.log${plain}"
    return 1
  fi
  echo -e "${green}Watchdog zapret2 снова запущен (пережил обновление).${plain}"
}

_advanced_settings_submenu_draw() {
  echo -e "${cyan}--- Дополнительные настройки ---${plain}"
  echo ""
  echo "Параметр --reasm-disable отключает склейку больших пакетов для анализа средствами NFQWS2."
  echo "Он нужен только если на роутере не удается отключить аппаратное ускорение: NFQWS2 задерживает первый пакет, роутер отправляет второй напрямую, и соединение ломается."
  echo -e "Проверка: откройте в новом инкогнито-окне ${cyan}https://img.reg.ru/news/showcase-main-page__hero-slider_image_domains.webp${plain}"
  echo "Если картинка открывается, параметр обычно не нужен. Проблема чаще актуальна на Keenetic/Netcraze."
  echo ""

  submenu_status_item "1" "Параметр --reasm-disable." "$current_value" "$current_color"
  submenu_status_item "2" "Включить/выключить стратегию WireGuard." "$wg_value" "$wg_color"
  submenu_status_item "3" "Настройки WireGuard (повторы и blob)"
  submenu_status_item "4" "Фейки для всех QUIC-initial на 443 порту." "$quic_value" "$quic_color"
  if keenetic_policy_ndmc_is_supported; then
    keenetic_status="$(get_keenetic_policy_status)"
    case "$keenetic_status" in
      "Не задана"|"") keenetic_color="yellow" ;;
      *) keenetic_color="green" ;;
    esac
    submenu_status_item "5" "Настройка Keenetic-политики для nfqws2." "$keenetic_status" "$keenetic_color"
  fi
  wd_status="$(watchdog_status_text)"
  case "$wd_status" in
    работает) wd_color="green" ;;
    выключен) wd_color="red" ;;
    *) wd_color="yellow" ;;
  esac
  submenu_status_item "6" "Watchdog zapret2: перезапуск при падении/OOM." "$wd_status" "$wd_color"
  if [ "$(config_get_var /opt/zapret2/config Z2R_WSSIZE_RAMP_ENABLE)" = 1 ]; then
    wssize_value="включен"; wssize_color="green"
  else
    wssize_value="выключен"; wssize_color="red"
  fi
  submenu_status_item "7" "Экспериментальный wssize_ramp (список Googlevideo)." "$wssize_value" "$wssize_color"
  submenu_item "8" "Обновить центральный список IPv4 Googlevideo. Сейчас: $(googlevideo_ips_count)"
  if googlevideo_local_collection_supported "${OSystem:-}"; then
    case "$(googlevideo_openwrt_dnsmasq_state)" in
      enabled) googlevideo_collect_value="listener запущен" ;;
      disabled) googlevideo_collect_value="listener не запущен" ;;
      *) googlevideo_collect_value="недоступен; используется центральный список" ;;
    esac
    case "${OSystem:-}" in
      WRT) googlevideo_collect_label="OpenWrt: локальный сбор через UBus." ;;
      entware) googlevideo_collect_label="Entware: пассивный локальный сбор DNS." ;;
      *) googlevideo_collect_label="VPS: пассивный захват DNS через AF_PACKET." ;;
    esac
    submenu_status_item "9" "$googlevideo_collect_label" "$googlevideo_collect_value" "cyan"
    submenu_status_item "" "Последний захваченный DNS-ответ." "$(googlevideo_local_last_observation)" "gray"
    submenu_status_item "" "Локально обнаружено адресов." "$(googlevideo_local_kernel_ips | wc -l | tr -d ' ')" "gray"
    submenu_item "10" "Принудительно отправить новые локальные IP на сервер"
  fi
  submenu_item "0" "Назад"
  echo ""
}

advanced_settings_submenu() {
  while true; do
    local current_state current_value current_color
    local wg_block wg_value wg_color
    local quic_block quic_value quic_color
    local keenetic_status keenetic_color
    local wd_status wd_color
    local wssize_value wssize_color googlevideo_collect_value
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    current_state="$(config_mode_text reasm_disable /opt/zapret2/config)"
    if [ "$current_state" = "включено" ]; then
      current_value="активирован"; current_color="red"
    elif [ "$current_state" = "выключено" ]; then
      current_value="отсутствует"; current_color="green"
    else
      current_value="недоступно"; current_color="yellow"
    fi

    wg_block="$(sed -n '/#Z2R_WG_BEGIN/,/#Z2R_WG_END/p' /opt/zapret2/config 2>/dev/null)" || wg_block=""
    if printf "%s\n" "$wg_block" | grep -Eq '^[[:space:]]*--skip[[:space:]]+--filter-l7=wireguard[[:space:]]*$'; then
      wg_value="выключено"; wg_color="red"
    elif printf "%s\n" "$wg_block" | grep -q -- '--filter-l7=wireguard'; then
      wg_value="включено"; wg_color="green"
    else
      wg_value="недоступно"; wg_color="yellow"
    fi

    quic_block="$(sed -n '/#Z2R_QUIC443_BEGIN/,/#Z2R_QUIC443_END/p' /opt/zapret2/config 2>/dev/null)" || quic_block=""
    if printf "%s\n" "$quic_block" | grep -Eq '^[[:space:]]*--filter-udp=443[[:space:]]*$'; then
      quic_value="включено"; quic_color="green"
    elif printf "%s\n" "$quic_block" | grep -Eq '^[[:space:]]*--skip[[:space:]]+--filter-udp=443[[:space:]]*$'; then
      quic_value="выключено"; quic_color="red"
    else
      quic_value="недоступно"; quic_color="yellow"
    fi

    ui_menu_read "Дополнительные настройки" _advanced_settings_submenu_draw "${ans:-}" '' '0 3'
    ans=$MENU_ANSWER
    case "$ans" in
      "1")
        if menu_action_toggle_reasm_disable; then
          if pidof nfqws2 >/dev/null; then
            z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
            echo -e "${green}zapret2 перезапущен для применения изменений.${plain}"
          fi
        fi
        pause_enter
        ;;
      "2")
        menu_action_toggle_wireguard_fake || true
        ;;
      "3")
        wireguard_submenu || true
        ;;
      "4")
        menu_action_toggle_quic443_fake || true
        ;;
      "5")
        if keenetic_policy_ndmc_is_supported; then
          keenetic_policy_submenu
        fi
        ;;
      "6")
        watchdog_toggle || true
        pause_enter
        ;;
      "7")
        wssize_ramp_submenu
        ;;
      "8")
        if googlevideo_ips_update force; then
          echo -e "${green}Googlevideo IP список обновлён: $(googlevideo_ips_count) адресов.${plain}"
        else
          echo -e "${yellow}Не удалось обновить список; сохранённый файл не затронут.${plain}"
        fi
        pause_enter
        ;;
      "10")
        googlevideo_upload_local_manual || true
        pause_enter
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

googlevideo_upload_local_manual() {
  local tel_enabled=0 tel_uuid="" TELEMETRY_CFG="${Z2R_GV_TELEMETRY_CFG:-${TELEMETRY_CFG:-${ZATOR_ROOT:-/opt/zator}/z2r_lib/telemetry.config}}"
  if [ ! -r "$TELEMETRY_CFG" ]; then
    echo -e "${yellow}Настройки телеметрии не найдены; отправка отменена.${plain}"
    return 1
  fi
  . "$TELEMETRY_CFG"
  if [ "$tel_enabled" != 1 ]; then
    echo -e "${yellow}Телеметрия выключена; включите её, чтобы отправлять локальные наблюдения.${plain}"
    return 1
  fi
  if ! googlevideo_local_spool_has_pending; then
    echo -e "${green}Очередь локальных наблюдений пуста.${plain}"
    return 0
  fi
  if ! googlevideo_ips_update force; then
    echo -e "${yellow}Не удалось обновить центральный список; отправка не выполнена.${plain}"
    return 1
  fi
  if ! googlevideo_queue_local_observations; then
    echo -e "${yellow}Не удалось подготовить локальные наблюдения к отправке.${plain}"
    return 1
  fi
  if ! googlevideo_local_spool_has_pending; then
    echo -e "${green}Новых адресов относительно центрального списка нет.${plain}"
    return 0
  fi
  if googlevideo_upload_local_batch "$tel_uuid" force; then
    case "$GOOGLEVIDEO_UPLOAD_LAST_STATUS" in
      uploaded) echo -e "${green}Отправлено новых IP: ${GOOGLEVIDEO_UPLOAD_LAST_COUNT}.${plain}" ;;
      no-new) echo -e "${green}Новых IP относительно центрального списка нет.${plain}" ;;
      *) echo -e "${green}Новых адресов для отправки нет.${plain}" ;;
    esac
    return 0
  fi
  echo -e "${yellow}Не удалось отправить наблюдения; очередь сохранена для повтора.${plain}"
  return 1
}

_wssize_ramp_submenu_draw() {
  echo -e "${cyan}--- Экспериментальный wssize_ramp (Googlevideo) ---${plain}"
  echo ""
  echo -e "${yellow}Зажимает приёмное окно TCP на рукопожатиях к googlevideo: сервер${plain}"
  echo -e "${yellow}первые секунды шлёт мелкие TLS-записи, которые DPI не может собрать${plain}"
  echo -e "${yellow}в узнаваемый поток. Работает по списку IP (сейчас: ${plain}${green}${count}${yellow}).${plain}"
  echo ""
  if [ "$enabled" = 1 ]; then
    submenu_status_item "1" "Включить/выключить" "включен" green
  else
    submenu_status_item "1" "Включить/выключить" "выключен" red
  fi
  if [ "$mode" = wssize_not ]; then
    echo -e "${yellow}Zero Window Probe может задержать соединение или привести к таймауту.${plain}"
    echo -e "${yellow}При проблемах вернитесь к Full или Lite.${plain}"
  fi
  submenu_status_item "2" "Режим Ramp" "$mode" green
  [ "$mode" = wssize_not ] || submenu_status_item "3" "Scale — насколько зажимать окно (0-14)" "$scale" green
  [ "$mode" != wssize_not ] || submenu_status_item "4" "Zero Window Probe: условие открытия" "$probe" green
  echo ""
  submenu_item "0" "Назад"
  echo ""
}

wssize_ramp_submenu() {
  local cfg=/opt/zapret2/config enabled mode probe scale count ans
  local new_enabled new_mode new_probe new_scale
  [ -f "$cfg" ] || { echo -e "${red}Config не найден${plain}"; pause_enter; return 1; }
  while true; do
    enabled="$(config_get_var "$cfg" Z2R_WSSIZE_RAMP_ENABLE)" || enabled=""
    [ "$enabled" = 1 ] || enabled=0
    mode="$(config_get_var "$cfg" Z2R_WSSIZE_RAMP_MODE)" || mode=""
    [ -n "$mode" ] || mode=full
    probe="$(config_get_var "$cfg" Z2R_WSSIZE_RAMP_PROBE)" || probe=data
    [ "$probe" = any ] || probe=data
    scale="$(config_get_var "$cfg" Z2R_WSSIZE_RAMP_SCALE)" || scale=""
    [ -n "$scale" ] || scale=1
    count="$(googlevideo_ips_count 2>/dev/null || echo 0)"
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Экспериментальный wssize_ramp (Googlevideo)" _wssize_ramp_submenu_draw "${ans:-}"
    ans=$MENU_ANSWER
    new_enabled="$enabled"; new_mode="$mode"; new_probe="$probe"; new_scale="$scale"
    case "$ans" in
      "1") [ "$enabled" = 1 ] && new_enabled=0 || new_enabled=1 ;;
      "2") new_mode="$(_wssize_ramp_ask_mode "$mode")" || new_mode="" ;;
      "3") new_scale="$(_wssize_ramp_ask_scale "$scale")" || new_scale="" ;;
      "4") [ "$mode" = wssize_not ] && new_probe="$(_wssize_ramp_ask_probe "$probe")" || new_probe="" ;;
      "0"|"") return ;;
      *) ui_invalid_input; continue ;;
    esac
    [ -n "$new_mode" ] || { new_mode="$mode"; continue; }
    [ -n "$new_scale" ] || { new_scale="$scale"; continue; }
    [ -n "$new_probe" ] || { new_probe="$probe"; [ "$ans" != 4 ] || continue; }
    if [ "$new_enabled" = 1 ] && [ ! -s /opt/zator/lua/wssize-ramp.lua ]; then
      echo -e "${red}Нет /opt/zator/lua/wssize-ramp.lua; обновите zator через меню 5.${plain}"; pause_enter; continue
    fi
    if [ "$new_enabled" = 1 ]; then googlevideo_ips_update || true; fi
    if backup_smart_set_wssize_ramp "$cfg" "$new_enabled" "$new_mode" "$new_scale" "$new_probe"; then
      z2r_service_action restart || echo -e "${red}Не удалось перезапустить zapret2 — смотрите /tmp/nfqws2_1.err (п.666).${plain}"
      echo -e "${green}Настройки wssize_ramp применены.${plain}"
    else
      echo -e "${red}Проверьте режим full/lite и scale 0-14. Конфигурация не применена.${plain}"
    fi
    pause_enter
  done
}

# Выбор режима: 1 = Full, 2 = Lite, 0 = отмена. stdout — new mode или "" (отмена).
__wssize_ramp_ask_mode_draw() {
  echo -e "${cyan}--- wssize_ramp: режим работы ---${plain}"
  echo ""
  submenu_status_item "" "Текущий режим" "$cur" green
  echo ""
  submenu_item "1" "Full — после расхождения окно TCP возвращается к норме"
  submenu_item "2" "Lite — после расхождения поток вообще не трогается"
  submenu_item "3" "Zero Window Probe (Experimental)"
  submenu_item "0" "Отмена"
  echo ""
  echo -e "${yellow}Full: скорость полностью восстанавливается — зажим действует только${plain}"
  echo -e "${yellow}в начале соединения (до получения open байт от сервера). Рекомендуется.${plain}"
  echo -e "${yellow}Lite: окно остаётся зажатым до конца соединения — вмешательство${plain}"
  echo -e "${yellow}минимально, но скорость загрузки видео остаётся заниженной.${plain}"
  echo ""
}

_wssize_ramp_ask_mode() {
  local cur="$1" choice
  while true; do
    [ "${Z2R_TUI_MODE:-0}" = 1 ] || clear -x >&2
    ui_menu_read "wssize_ramp: режим работы" __wssize_ramp_ask_mode_draw "${choice:-}" >&2
    choice=$MENU_ANSWER
    case "$choice" in
      "1") echo full; return 0 ;;
      "2") echo lite; return 0 ;;
      "3") echo wssize_not; return 0 ;;
      "0"|"") return 0 ;;
      *) ui_invalid_input ;;
    esac
  done
}

_wssize_ramp_ask_probe() {
  local cur="$1" choice
  while true; do
    clear -x >&2
    echo -e "${cyan}--- Zero Window Probe: тип probe ---${plain}" >&2
    submenu_status_item "" "Текущий тип" "$cur" green >&2
    submenu_item "1" "Data — новые данные размером 1–7 байт" >&2
    submenu_item "2" "Any — также пустой probe со старым SEQ" >&2
    submenu_item "0" "Отмена" >&2
    read -re -p "Ваш выбор: " choice || choice=""
    case "$choice" in 1) echo data; return 0 ;; 2) echo any; return 0 ;; 0|"") return 0 ;; *) ui_invalid_input >&2 ;; esac
  done
}

# Ввод scale 0-14 с валидацией. stdout — новое значение или "" (отмена).
_wssize_ramp_ask_scale() {
  local cur="$1" val
  while true; do
    clear -x >&2
    echo -e "${cyan}--- wssize_ramp: scale ---${plain}" >&2
    echo "" >&2
    submenu_status_item "" "Текущий scale" "$cur" green >&2
    echo "" >&2
    echo -e "${yellow}Scale задаёт, до какого значения подменяется window scale в SYN:${plain}" >&2
    echo -e "${yellow}эффективное окно делится на 2^(штатный scale клиента - выбранный).${plain}" >&2
    echo -e "${yellow}Меньше значение — сильнее зажим: записи сервера мельче, DPI труднее${plain}" >&2
    echo -e "${yellow}собрать поток, но соединение дольше разгоняется. Больше — мягче.${plain}" >&2
    echo -e "${yellow}Эффект не выше заявленного самим клиентом scale (обычно 7).${plain}" >&2
    echo "" >&2
    read -re -p "Новый scale 0-14 (Enter - отмена): " val || val=""
    case "$val" in
      "") return 0 ;;
    esac
    if ui_is_number_in_range "$val" 0 14; then
      echo "$val"
      return 0
    fi
    ui_invalid_input >&2
  done
}

_keenetic_policy_submenu_draw() {
  echo -e "${cyan}--- Keenetic Policy ---${plain}"
  echo -e "Текущее состояние: ${green}$(get_keenetic_policy_status)${plain}"
  echo ""
  submenu_item "1" "Задать или очистить имя политики"
  submenu_item "2" "$( [ "$(get_keenetic_policy_mode_label)" = "Все, кроме устройств из политики" ] && echo 'Переключить режим на "Только устройства из политики"' || echo 'Переключить режим на "Все, кроме устройств из политики"' )"
  submenu_item "0" "Назад"
  echo ""
}

keenetic_policy_submenu() {
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Keenetic Policy" _keenetic_policy_submenu_draw "${ans:-}"
    ans=$MENU_ANSWER
    case "$ans" in
      "1") menu_action_set_keenetic_policy_name || true; pause_enter ;;
      "2") menu_action_toggle_keenetic_policy_mode || true; pause_enter ;;
      "0"|"") return ;;
      *) ui_invalid_input ;;
    esac
  done
}

_backup_submenu_draw() {
  count="$(backup_count_archives)"
  echo -e "${cyan}--- Управление бэкапами ---${plain}"
  echo -e "${yellow}Каталог: ${plain}${green}/opt/zator_backup${plain}"
  echo -e "${yellow}Архивов: ${plain}${green}${count}${plain}"
  if [ "$block_full" = "1" ]; then
    echo -e "${yellow}Режим: контекст обновления (полное восстановление заблокировано).${plain}"
  fi
  echo ""
  submenu_item "1" "Создать новый бэкап"
  submenu_item "2" "Восстановить из бэкапа"
  submenu_item "3" "Удалить старые бэкапы"
  submenu_item "0" "Назад"
  echo ""
}

backup_submenu() {
  # $1 (block_full) — 1 = контекст обновления: в восстановлении скрывается режим
  # «Полное» (защита обновлённого config). По умолчанию 0 (все режимы доступны).
  local block_full="${1:-0}"
  local count
  while true; do
    [[ ${Z2R_TUI_MODE:-0} == 1 ]] || clear -x
    ui_menu_read "Управление бэкапами" _backup_submenu_draw "${ans:-}" '' '0'
    ans=$MENU_ANSWER

    case "$ans" in
      "1")
        menu_action_backup_create || true
        ;;
      "2")
        menu_action_backup_restore "" "$block_full" || true
        pause_enter
        ;;
      "3")
        menu_action_backup_delete || true
        ;;
      "0"|"")
        return
        ;;
      *)
        ui_invalid_input
        ;;
    esac
  done
}

_beginner_guide_draw() {
  echo -e "${Bblue}${Fplain} Не знаешь, с чего начать? Есть проблемы? ${plain}"
  echo ""
  echo -e "${Fcyan}Что делает проект${plain}"
  echo -e "z2r устанавливает и настраивает zapret2 в ${yellow}/opt/zapret2${plain} (бинарники и ${yellow}config${plain}),"
  echo -e "а весь zator-контент (списки, fake payload'ы, стратегии, lua, webui) держит отдельно в ${yellow}/opt/zator${plain},"
  echo -e "чтобы обновление zapret2 не затрагивало настройки. Дальше меню помогает"
  echo -e "перезапускать zapret2, переключать режимы и подбирать рабочие стратегии под"
  echo -e "конкретного провайдера и устройство."
  echo ""

  echo -e "${Fcyan}Обязательные шаги перед подбором${plain}"
  echo -e "${Fyellow}1.${plain} Настрой DoH/DoT на роутере или устройствах."
  echo -e "   РКН подменяет адреса при использовании незащищённых DNS. После смены DNS перезапусти"
  echo -e "   браузер или устройство, чтобы старый DNS-кэш не мешал проверкам."
  echo -e "${Fyellow}2.${plain} На Windows включи TCP timestamps в командной строке (CMD) от имени администратора:"
  echo -e "   ${green}netsh interface tcp set global timestamps=enabled${plain}"
  echo -e "   После команды лучше перезагрузиться."
  echo -e "${Fyellow}3.${plain} Проверь, что время и дата на роутере и клиенте выставлены правильно."
  echo -e "   Неверное время ломает TLS и делает диагностику бессмысленной."
  echo -e "${Fyellow}4.${plain} Не смешивай много изменений сразу: поменял стратегию - проверь сервис вручную."
  echo ""

  echo -e "${Fcyan}Где подбирать стратегии${plain}"
  echo -e "Подбор спрятан в ${Fyellow}пункте 1${plain} главного меню:"
  echo -e "${green}Фиксация стратегии профиля/безразборного блока${plain}."
  echo -e "Внутри профили уже разделены по сервисам и протоколам."
  echo -e "Выбери тот который нужно настроить и запустится перебор стратегий."
  echo ""

  echo -e "${Fcyan}Порядок для YouTube${plain}"
  echo -e "${Fyellow}1.${plain} Сначала подбери профиль 1: ${green}TCP 80/443 (YouTube)${plain}."
  echo -e "Он отвечает за загрузку самого сайта Youtube.com."
  echo -e "${Fyellow}2.${plain} Потом профиль 2: ${green}TCP 80/443 (Googlevideo)${plain}."
  echo -e "Он отвечает за загрузку видео на большинстве устройств"
  echo -e "${Fyellow}3.${plain} Потом опционально профиль 5: ${green}UDP 443 (YouTube QUIC)${plain}."
  echo -e "   QUIC обычно нужен для мобильных устройств, но и браузер также будет его использовать, если он работает"
  echo -e "   Но если YouTube уже стабильно работает, то QUIC можно не трогать."
  echo ""

  echo -e "${Fcyan}Порядок для Discord${plain}"
  echo -e "${Fyellow}1.${plain} Сначала настрой профиль 4: ${green}TCP 80/443 (Discord)${plain}."
  echo -e "   Добейся, чтобы сайт или приложение открывались и логинились."
  echo -e "Как правило, этого достаточно для полноценной работоспособности Discord"
  echo -e "${Fyellow}2.${plain} Если не работает голосовая связь, то тебе поможет профиль 6: ${green}UDP Voice (Discord/STUN)${plain}."
  echo -e "   Это отдельная настройка для голосовой связи."
  echo ""

  echo -e "${Fcyan}Управление доменами (Пункт 6 главного меню)${plain}"
  echo -e "Раздел позволяет гибко настраивать обход или исключение для конкретных сайтов:"
  echo -e "${Fyellow}1.${plain} Исключения (${green}netrogat.txt${plain}) — белый список. Внеси сюда домены (например, Госуслуги, банки),"
  echo -e "   которые должны идти напрямую, мимо всех механизмов обхода zapret2."
  echo -e "${Fyellow}2.${plain} Обработка RKN (${green}TCP_Custom${plain}) — кастомный список сайтов. Нужен, если сайта нет в стандартных"
  echo -e "   списках, но доступ к нему заблокирован провайдером."
  echo -e "   При добавлении домена доступны два режима:"
  echo -e "   - ${yellow}Только добавить:${plain} сайт будет обрабатываться общей для RKN-профиля стратегией (Профиль 3)."
  echo -e "   - ${yellow}Добавить и подобрать стратегию:${plain} запустить индивидуальный перебор. Для этого конкретного"
  echo -e "     домена зафиксируется личная рабочая стратегия, даже если общая стратегия RKN для него не подходит."
  echo ""

  echo -e "${Fcyan}Обновления (Пункт 5 главного меню)${plain}"
  echo -e "${Fyellow}2.${plain} обновляет zator (код, листы, lua), ${Fyellow}3.${plain} — только Web-панель, ${Fyellow}4.${plain} ставит"
  echo -e "номерной релиз с закреплением версии, ${Fyellow}6.${plain} переустанавливает сам zapret2."
  echo -e "Пользовательские файлы (${green}netrogat.txt${plain}, ${green}TCP_Custom${plain}) и зафиксированные стратегии"
  echo -e "обновление не сбрасывает; к эталону их возвращает только явный сброс — ${Fyellow}п.8${plain} (выборочно)"
  echo -e "или ${Fyellow}п.7 -> п.3${plain} (полный). Перед сбросом меню предложит бэкап — соглашайся."
  echo -e "Красное ${red}«⬆ Есть новый конфиг от <дата>»${plain} в шапке меню: скачался новый config.default."
  echo -e "Примени его через ${Fyellow}п.5 -> п.7${plain} (п.1 — без скачивания): локи и client-scope сохранятся,"
  echo -e "zapret2 перезапустится сам. Нет доступа к GitHub — архив в /tmp и ${Fyellow}п.5 -> п.5${plain},"
  echo -e "зеркало (${Fyellow}п.5 -> п.10${plain}) или офлайн-сборка zator-offline-*.tar.gz (ставит и zator,"
  echo -e "и zapret2 полностью без сети)."
  echo ""

  echo -e "${Fcyan}Полезные ориентиры${plain}"
  echo -e "- Пункт 16 меняет TLS blob; пробуй его, если TLS-профили работают нестабильно или не работают вовсе."
  echo -e "- Fallback/безразборный режим помогает в случаях когда нужно получить доступ ко множеству сайтов которых нет в списке RKN"
  echo -e "  Начни с 26 стратегии для безразборного режима. Она самая универсальная."
  echo -e "${Fcyan}Пункт 19 — Дополнительные настройки${plain}"
  echo -e "- ${green}--reasm-disable${plain}: отключает склейку больших пакетов для анализа. Нужен только на роутерах"
  echo -e "  (Keenetic/Netcraze), где не удаётся выключить аппаратное ускорение и из-за этого ломаются соединения."
  echo -e "- ${green}WireGuard${plain}: ТСПУ/DPI умеют распознавать и блокировать рукопожатие WireGuard по характерной сигнатуре."
  echo -e "  Стратегия отправляет ДО настоящего начального пакета несколько фейковых (repeats = их количество),"
  echo -e "  чтобы сбить с толку ТСПУ и пропустить реальное рукопожатие. Здесь можно включить/выключить стратегию,"
  echo -e "  поменять количество фейков (repeats, 2-99) и выбрать другой blob-файл (wg_initial_fake_*)."
  echo -e "  ${Fyellow}Важно:${plain} UDP-порт WireGuard должен перехватываться nfqws2 — если его нет в диапазоне"
  echo -e "  NFQWS2_PORTS_UDP, добавь порт через пункт 20 (Управление портами NFQWS2)."
  echo -e "- ${green}Фейки для QUIC-initial на 443${plain}: подмена начальных QUIC-пакетов на 443 порту."
  echo -e "${Fyellow}Важно:${plain} после любых изменений конфигурации не забывай перезапускать zapret2"
  echo -e "  (пункт 22 главного меню), иначе правки не вступят в силу."
  echo -e "- Перед обновлениями и экспериментами делай бэкап (пункт 21): обновление пользовательские"
  echo -e "  файлы сохраняет, но копия рабочей схемы ускорит откат."
  echo -e "- Шапка меню (Город/провайдер, ${yellow}Платформа${plain}, ${yellow}Аптайм${plain}, ${yellow}RAM${plain}, версии config/zator/zapret2) —"
  echo -e "  экспресс-диагностика: обращаясь за помощью, копируй её целиком."
  echo ""
}

beginner_guide_menu() {
  if [[ ${Z2R_TUI_MODE:-0} == 1 ]]; then
    local tui_follow_initial=0
    tui_select 'Не знаешь, с чего начать?' '' '' '' '' _beginner_guide_draw '' '0'
  else
    clear -x
    _beginner_guide_draw
    pause_enter
  fi
}

# --- П.24: Куки YouTube (авторизация медиа-проверок) ---
# Куки поднимают запрос к innertube до «залогиненного»: бот-гейт YouTube
# (LOGIN_REQUIRED/auth_required в проверке профиля 2) пропускает такие чаще —
# тот же механизм, что cookies-from-browser у yt-dlp. Файл секретный:
# НЕ входит в z2r_backup_state_files, значения кук не печатаются никогда.

cookies_youtube_print_state() {
  local cf st mode size mtime
  cf=$(z2r_media_cookies_file)
  echo -e "Файл: ${plain}${cf}${plain}"
  if [ ! -s "$cf" ]; then
    echo -e "Состояние: ${red}не заданы${plain} (медиа-проверки идут без авторизации, бот-гейт может блокировать)"
    return 0
  fi
  st=$(z2r_media_cookies_parse "$cf") || st="none 0"
  mode=${st%% *}
  size=$(wc -c < "$cf" 2>/dev/null | tr -d ' ')
  mtime=$(ls -l "$cf" 2>/dev/null | awk '{print $6, $7, $8}')
  case "$mode" in
    netscape) mode="Netscape cookies.txt" ;;
    header)   mode="строка Cookie" ;;
    *)        mode="неопознанный формат" ;;
  esac
  case "${st#* }" in
    1) echo -e "Состояние: ${green}установлены${plain} (формат: $mode, SAPISID: ${green}найден${plain}, $size байт, изменены: $mtime)" ;;
    *) echo -e "Состояние: ${yellow}установлены частично${plain} (формат: $mode, SAPISID: ${yellow}не найден${plain} — заголовка авторизации не будет, гейт может не пустить)" ;;
  esac
}

cookies_youtube_help() {
  echo -e "${cyan}Как получить куки и что важно знать${plain}"
  echo '1. Зайдите на youtube.com в браузере под нужным Google-аккаунтом.'
  echo '2. F12 -> вкладка Network -> обновите страницу (F5).'
  echo '3. Кликните любой запрос к youtube.com -> Headers -> Request Headers.'
  echo '4. Найдите строку "Cookie:" и скопируйте её значение ЦЕЛИКОМ (то, что'
  echo '   после "Cookie: "). Альтернатива — расширение типа Cookie-Editor:'
  echo '   Export -> Header String или Netscape (файл cookies.txt).'
  echo '5. Вставьте скопированное в пункт 1 этого меню. Или сохраните файл'
  echo "   вручную: $(z2r_media_cookies_file), chmod 600."
  echo ''
  echo -e "${cyan}Зачем это нужно${plain}"
  echo 'Проверка профиля 2 (Googlevideo) обращается к API YouTube. Если YouTube'
  echo 'помечает ваш IP (CGNAT, VPN, «плохой» диапазон), API отвечает'
  echo 'LOGIN_REQUIRED и проверка показывает auth_required. Залогиненный запрос'
  echo '(с куками) такой фильтр проходит заметно чаще — это не гарантия, YouTube'
  echo 'может менять правила, но обычно куки решают.'
  echo ''
  echo -e "${red}Безопасность${plain}"
  echo '- Куки — это полный доступ к аккаунту, как пароль: любой, у кого окажется'
  echo '  файл или строка, войдёт в аккаунт без пароля и без 2FA.'
  echo -e "${red}- Используйте ОТДЕЛЬНЫЙ Google-аккаунт, не основной.${plain}"
  echo '- Не передавайте куки третьим лицам: не выкладывайте в чаты и на форумах,'
  echo '  не вставляйте в скриншоты и логи, не отдавайте «помогающим». Если куки'
  echo '  утекли — выйдите из всех сессий аккаунта (Google: Безопасность -> Ваши устройства).'
  echo ''
  echo -e "${cyan}Почему куки не попадают в бэкапы zator${plain}"
  echo 'Бэкапы копируются на другие устройства и хранилища, где файл может лежать'
  echo 'месяцами. Куки — секрет уровня пароля, поэтому zator осознанно не включает'
  echo 'их в список файлов бэкапа: после восстановления бэкапа на новом устройстве'
  echo 'куки устанавливаются заново этим же пунктом меню.'
}

cookies_youtube_install() (
  local cf tmpf body line st names firstline
  cf=$(z2r_media_cookies_file)
  echo -e "${yellow}Куки — полный доступ к аккаунту. Используйте отдельный Google-аккаунт;${plain}"
  echo -e "${yellow}чужие куки не вставляйте, значения никому не показывайте.${plain}"
  echo 'Вставьте СТРОКУ ЗАГОЛОВКА COOKIE целиком — длинную строку из пар'
  echo 'вида "SID=g...; HSID=...; SAPISID=...; __Secure-1PSID=..." (через "; "),'
  echo 'или содержимое файла cookies.txt, затем нажмите Enter (один раз).'
  # Первый read блокирующий (ждём вставку). Дальше дренируем входной буфер:
  # read -t 0 забирает только УЖЕ готовые строки — весь кусок вставки —
  # и ни секунды не ждёт. Финальный read завершает последнюю строку без
  # перевода строки (копия из DevTools его не несёт) или просто подтверждает
  # пустым Enter: итого вставка + один Enter.
  body=""
  line=""
  IFS= read -r line || true
  case "$line" in "") echo 'Пусто — отмена.'; return 0 ;; esac
  body+="${line%$'\r'}"$'\n'
  while read -t 0 -r line; do
    case "$line" in "") break ;; esac
    body+="${line%$'\r'}"$'\n'
  done
  line=""
  IFS= read -re -p "Enter — продолжить: " line || true
  case "$line" in "") ;; *) body+="${line%$'\r'}"$'\n' ;; esac
  case "$body" in "") echo 'Пусто — отмена.'; return 0 ;; esac
  # Терминал/источник может разбить длинную вставку на несколько строк:
  # Cookie-заголовок семантически одна строка — склеиваем всё обратно, иначе
  # хвост кук молча терялся (парсер header-режима читает только первую строку).
  # Netscape-файл (табы в первой строке) многострочный — не трогаем. Если
  # разрыв упал не на границу пары («; ») — предупреждаем: склейка могла
  # склеить два токена, итог покажет авто-проверка.
  firstline=${body%%$'\n'*}
  case "$firstline" in
    *$'\t'*) ;;
    *)
      case "$body" in
        *$'\n'*)
          wrapwarn=""
          while IFS= read -r line; do
            [ -n "$line" ] || continue
            case "$line" in *";"|*"; ") ;; *) wrapwarn=1 ;; esac
          done <<< "${body%$'\n'}"
          body=$(printf '%s' "$body" | tr -d '\n\r'); body+=$'\n'
          [ -z "$wrapwarn" ] || echo -e "${yellow}Вставка пришла в несколько строк и не все разрывы упали на границу пары («; ») — строка склеена; если после этого SAPISID не сработает, скопируйте Cookie целиком одним куском.${plain}"
          ;;
        esac
      ;;
  esac
  umask 077
  tmpf=$(mktemp 2>/dev/null) || return 0
  trap 'rm -f "$tmpf" 2>/dev/null' EXIT
  printf '%s' "$body" > "$tmpf"
  st=$(z2r_media_cookies_parse "$tmpf")
  case "${st%% *}" in
    netscape) names=$(awk -F'\t' 'NF>=7 && $6!="" {print $6}' "$tmpf" | sort -u | head -n 14 | tr '\n' ' ') ;;
    header)   names=$(tr ';,' '\n\n' < "$tmpf" | sed 's/^[[:space:]]*//;s/^Cookie: //;s/[[:space:]].*$//;s/=.*$//' | grep -E '^[A-Za-z0-9_.-]{1,64}$' | sort -u | head -n 14 | tr '\n' ' ') ;;
    *)        names="" ;;
  esac
  if [ -z "$names" ]; then
    echo ''
    echo -e "${red}В вставке не найдено ни одной пары имя=значение — записывать нечего.${plain}"
    echo 'Ожидалась строка заголовка Cookie ЦЕЛИКОМ: длинная строка из пар вида'
    echo '"SID=...; HSID=...; SAPISID=...; __Secure-1PSID=...", разделённых "; ".'
    echo 'Похоже, вставлен другой текст (например, только значение одной куки).'
    echo 'Как взять: youtube.com -> F12 -> Network -> обновить страницу (F5) ->'
    echo 'кликнуть любой запрос к youtube.com -> Headers -> Request Headers ->'
    echo 'скопировать значение строки "Cookie:" целиком (всё после "Cookie: ").'
    echo 'Подробно — пункт 2 этого меню.'
    return 0
  fi
  echo ''
  echo -e "Формат: ${plain}${st%% *}${plain}; SAPISID: $([ "${st#* }" = 1 ] && echo -e "${green}найден${plain}" || echo -e "${yellow}не найден${plain} — заголовка авторизации не будет")"
  echo -e "Имена кук (первые 14, только имена, значения не показываются): ${plain}${names:-нет}${plain}"
  read -re -p "Записать и сразу проверить? (Enter = да, n = нет) " yn
  case "$yn" in
    n|N|н|Н) echo 'Отменено.' ;;
    *)
      mkdir -p "${cf%/*}" 2>/dev/null
      if mv -f "$tmpf" "$cf" && chmod 600 "$cf"; then
        echo -e "${green}Куки записаны: ${cf}${plain}"
        tmpf=""
        echo ''
        cookies_youtube_check
      else
        echo -e "${red}Не удалось записать файл.${plain}"
      fi
      ;;
  esac
)

cookies_youtube_check() (
  local d vid st rr
  vid="${Z2R_MEDIA_VIDEO_ID:-$Z2R_MEDIA_DEFAULT_VIDEO_ID}"
  case "$vid" in
    https://*) echo 'Прямая ссылка в этой проверке не участвует; используйте п.01.'; return 0 ;;
  esac
  d=$(mktemp -d 2>/dev/null) || return 0
  trap 'rm -rf "$d" 2>/dev/null' EXIT
  echo "Проверка API YouTube (только резолвер, без загрузки видео: $vid)..."
  if z2r_media_resolve "$vid" "$d"; then
    echo -e "${green}API YouTube: OK — бот-гейт пройден, ссылки получены.${plain}"
  else
    st=""
    IFS= read -r st < "$d/status" || st=resolver_error
    st=${st%%|*}; [ -n "$st" ] || st=resolver_error
    echo -e "${yellow}API YouTube: $(z2r_media_state_hint "$st").${plain}"
    if [ -s "$d/status.reason" ]; then
      IFS= read -r rr < "$d/status.reason"
      echo -e "${yellow}  reason: ${rr}${plain}"
    fi
    [ "$st" = auth_required ] || return 0
    if [ -s "$(z2r_media_cookies_file)" ]; then
      echo -e "${yellow}Куки заданы, но гейт всё ещё закрывается — попробуйте обновить куки (перелогин и новые куки) или другой аккаунт.${plain}"
    else
      echo -e "${yellow}Куки не заданы — установите их в этом меню или попробуйте позже/другое видео.${plain}"
    fi
  fi
)

cookies_youtube_delete() {
  local cf
  cf=$(z2r_media_cookies_file)
  [ -e "$cf" ] || { echo 'Куки не установлены.'; return 0; }
  read -re -p "Удалить куки YouTube? (y/N) " yn
  case "$yn" in
    y|Y|д|Д) rm -f "$cf" && echo -e "${green}Куки удалены.${plain}" ;;
    *) echo 'Отменено.' ;;
  esac
}

cookies_youtube_submenu() {
  local choice
  while true; do
    echo -e "${cyan}--- YouTube-куки для медиа-проверок (обход бот-проверки) ---${plain}"
    cookies_youtube_print_state
    echo -e "${Fcyan}1.${yellow} Установить/заменить куки (вставить из браузера)"
    echo -e "${Fcyan}2.${yellow} Как получить куки и что важно знать (инструкция)"
    echo -e "${Fcyan}3.${yellow} Проверить доступ (только API YouTube, без загрузки)"
    echo -e "${Fcyan}4.${yellow} Удалить куки"
    echo -e "${Fcyan}0.${yellow} Назад"
    read -re -p "" choice || return 0
    case "$choice" in
      "0"|"") return 0 ;;
      "1") cookies_youtube_install ;;
      "2") cookies_youtube_help; pause_enter ;;
      "3") cookies_youtube_check; pause_enter ;;
      "4") cookies_youtube_delete ;;
      *) ui_invalid_input ;;
    esac
  done
}
