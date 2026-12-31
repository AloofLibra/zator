#!/bin/sh
# ndm-хук Keenetic : /opt/etc/ndm/netfilter.d/000-zapret2.sh (источник — этот
# файл; ставится в entware_fixes и релизным деплоем).
#
# ndm пересобирает firewall на каждое изменение в сети и сносит чужие правила.
# Прежний хук на каждое событие делал restart-fw : unapply + apply, около 340
# процессов и окно без правил, причём apply ставил правила без ожидания
# xtables-lock и часть их молча терялась в гонке с другими инструментами
# (WireGuard, MagiTrickle, mawg). Теперь хук сначала проверяет и восстанавливает
# только недостающее через start-fw (одно apply, идемпотентен), никогда unapply.
#
# Что проверять. ndm сносит БОЛЬШЕ, чем таблица события : в логе боевого
# роутера при событиях ip6tables/filter и ip6tables/nat таблица IPv4 mangle
# стояла пустая по 15-46 секунд, а события iptables/mangle приходили позже.
# Поэтому на каждое событие проверяется mangle ОБОИХ семейств (там живёт
# обход), а таблица события (nat, filter) — дополнительно для своего семейства.
#
# Двойная защита : нет демона — хук ничего не делает; демон есть и правила
# целы — ничего не делает (pidof и по снимку на таблицу); правила сломаны —
# восстанавливает семейство целиком, проверяет, при неудаче повторяет, всего
# до трёх попыток.
#
# Контракт : POSIX sh (ndm запускает хук своим sh, bash нет); ничего не пишет
# на флеш; всегда exit 0 — хук не имеет права ронять ndm. ndm передаёт таблицу
# и семейство в переменных : table (mangle|nat|filter, прочие игнорируются),
# type (iptables|ip6tables; пусто или незнакомо — таблица события проверяется
# у обоих).
# Журнал : в /tmp/z2r-hook.log (RAM) попадают только restore, fail и
# нечитаемый снимок ; п.666 показывает его лишь при сбоях. Смоук :
# tests/keenetic_hook_smoke.sh.

PATH="${Z2R_HOOK_PATH:+$Z2R_HOOK_PATH:}/opt/sbin:/opt/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

# Переопределяются смоук-тестом (как Z2R_WATCHDOG_* в zapret2-watchdog).
_zh_root=${ZATOR_ROOT:-/opt/zator}
_zh_base=${ZAPRET2_ROOT:-/opt/zapret2}
_zh_cfg=$_zh_base/config
_zh_init=$_zh_base/init.d/sysv/zapret2
_zh_log=${Z2R_HOOK_LOG:-/tmp/z2r-hook.log}
_zh_max=${Z2R_HOOK_LOG_MAX:-300}
_zh_ndm=${Z2R_HOOK_NDM:-/bin/ndm}
_zh_path=$PATH
_zh_table=${table:-}
_zh_type=${type:-}
_zh_up=-
_zh_n=0

# Журнал : время из /proc/uptime, запись встроенными read/echo — на быстром
# пути ни одного процесса; после 300 строк (Z2R_HOOK_LOG_MAX) ротация одним mv.
# Пишется только то, что стоит читать : хук восстановил правила (restore), не
# смог за три попытки (fail) или дважды не прочёл таблицу (noread). Штатные
# события — правила целы, zapret2 остановлен, чужая таблица — не пишутся :
# ndm пересобирает firewall каждые 30 минут, иначе журнал превращается в шум.
_zh_journal() {
	set -f
	set -- $*
	set +f
	case "$2" in
		restore|fail|supersweep-fail) ;;
		skip) case "$*" in *reason=noread*) ;; *) return 0 ;; esac ;;
		*) return 0 ;;
	esac
	{ read -r _zh_n < "$_zh_log.n"; } 2>/dev/null || _zh_n=0
	case "$_zh_n" in ''|*[!0-9]*) _zh_n=0 ;; esac
	[ "$_zh_n" -lt "$_zh_max" ] || { mv -f "$_zh_log" "$_zh_log.1" 2>/dev/null; _zh_n=0; }
	_zh_n=$((_zh_n + 1))
	{
		echo "$_zh_n" > "$_zh_log.n"
		echo "$_zh_up $*" >> "$_zh_log"
	} 2>/dev/null
	return 0
}

# Условие правила init (ipt_do_nfqws_in_out) : список портов непуст и PKT
# непуст и не 0.
_zh_on() { [ -n "${1:-}" ] && [ "${1:-}" != 0 ]; }

# Десятичное значение метки в _zh_mkd; пусто — не число. Отдельной функцией
# верхнего уровня : bash не разбирает такой вложенный case внутри $( ).
_zh_mark_dec() {
	_zh_mkd=
	case "${1:-}" in
		*[!0-9a-fA-FxX]*) ;;
		0[xX]?*) case "${1#??}" in ''|*[!0-9a-fA-F]*) ;; *) _zh_mkd=$(($1)) ;; esac ;;
		''|*[!0-9]*) ;;
		*) _zh_mkd=$(($1)) ;;
	esac
	return 0
}

# Признак поддержки start-fw4/6 : строка ZAPRET2_FW_FAMILY_API=1 в САМОМ init
# (нативном или оверлее zator). Читается встроенным read, без процессов, и
# один раз за запуск. Сборки без признака остаются на start-fw. Читаем именно
# init, а не functions : на Keenetic zator может подменить init оверлеем при
# родном functions, и признак из чужого файла заставил бы хука звать подкоманду,
# которую init не знает.
_zh_fw_family_api() {
	[ -z "${_zh_fwapi:-}" ] || return 0
	_zh_fwapi=0
	[ -r "$_zh_init" ] && while read -r _zh_l; do
		case "$_zh_l" in
			ZAPRET2_FW_FAMILY_API=*)
				case "${_zh_l#ZAPRET2_FW_FAMILY_API=}" in ''|0|*[!0-9]*) ;; *) _zh_fwapi=1 ;; esac
				;;
		esac
	done < "$_zh_init"
	return 0
}

# Восстановление : только apply. Идемпотентен, ставит ровно недостающее,
# рабочий поток не трогает. Никогда restart-fw. $1 - семейство 4|6 (пусто =
# оба) : init с признаком применяет одно семейство, restore вдвое дешевле.
# Вывод последней попытки — в RAM-файле рядом с журналом. Ожидание xtables-lock
# в конфиг не добавляем : на Entware 1.4.21 голый -w ждёт бесконечно,
# зависший держатель повесил бы хук; гонку закрывает связка «восстановил,
# проверил, повторил».
_zh_restore() {
	_zh_cmd=start-fw
	if [ -n "${1:-}" ]; then
		_zh_fw_family_api
		[ "$_zh_fwapi" = 1 ] && _zh_cmd="start-fw$1"
	fi
	if [ -x "$_zh_init" ]; then
		"$_zh_init" "$_zh_cmd" > "$_zh_log.restore" 2>&1
	else
		sh "$_zh_init" "$_zh_cmd" > "$_zh_log.restore" 2>&1
	fi
	return 0
}

# Слой z2r в mangle : client scope. Восстанавливается не init'ом, а общим
# reconcile, и только когда прыжка нет. lib/config.sh подключается лишь
# здесь, на быстром пути его нет.
_zh_scope_reconcile() {
	[ -r "$_zh_root/z2r_lib/config.sh" ] || return 1
	(
		ZATOR_ROOT=$_zh_root
		ZAPRET2_ROOT=$_zh_base
		export ZATOR_ROOT ZAPRET2_ROOT
		. "$_zh_root/z2r_lib/config.sh" 2>/dev/null || exit 1
		client_scope_firewall_reconcile
	) >> "$_zh_log.restore" 2>&1
}

# Снимок таблицы : один сабшелл читает конфиг (дефолты — как в
# init.d/sysv/functions), печатает заголовок @@ключ=значение с ожидаемыми
# числами и подменяется (exec) снимком таблицы — один процесс на снимок.
# Строк таблицы нет или ненулевой статус = прочесть не удалось (занят
# xtables-lock). Демона проверяет вызывающий, один раз на событие.
# $1 - 4|6, $2 - iptables|ip6tables, $3 - таблица
_zh_capture() {
	_zh_snap=
	_zh_rc=0
	_zh_snap=$(
		. "$_zh_cfg" >/dev/null 2>&1
		set +e
		_zh_fam=$1
		_zh_bin=$2
		_zh_tab=$3
		# критерий неприменим : tpws (правила в nat, не NFQUEUE), nftables,
		# битый номер очереди — тогда restore на каждом событии mangle/nat
		_zh_app=1
		[ "${NFQWS2_ENABLE:-}" = 1 ] || _zh_app=0
		case "${FWTYPE:-}" in ''|iptables) ;; *) _zh_app=0 ;; esac
		case "${QNUM:-300}" in ''|*[!0-9]*) _zh_app=0 ;; esac
		_zh_off=0
		case "$_zh_fam" in
			6) [ "${DISABLE_IPV6:-}" = 1 ] && _zh_off=1 ;;
			*) [ "${DISABLE_IPV4:-}" = 1 ] && _zh_off=1 ;;
		esac
		# метка : iptables печатает её каноническим hex, в конфиге может быть
		# десятичной — сравниваем все три написания; не число — правила с
		# меткой не проверяем
		_zh_mkr=${DESYNC_MARK:-0x40000000}
		_zh_mark_dec "$_zh_mkr"
		# число интерфейсов : пустой список = одно правило без -o; для IPv6
		# init берёт IFACE_WAN6, если задан
		set -f
		IFS=' 	
'
		case "$_zh_fam" in 6) set -- ${IFACE_WAN6:-$IFACE_WAN} ;; *) set -- $IFACE_WAN ;; esac
		set +f
		_zh_ifc=$#
		[ "$_zh_ifc" -ge 1 ] || _zh_ifc=1
		# NAT-маскарад keenetic_udp_masq : только IPv4, только Keenetic, lan-мосты
		# brX init пропускает; при пустом IFACE_WAN init ищет маршруты сам —
		# числа не знаем, не проверяем
		_zh_natif=0
		if [ "$_zh_fam" = 4 ] && [ -n "${IFACE_WAN:-}" ] && [ -x "$_zh_ndm" ]; then
			set -f
			for _zh_i in $IFACE_WAN; do
				case "$_zh_i" in br[0-9]*) ;; *) _zh_natif=$((_zh_natif + 1)) ;; esac
			done
			set +f
		fi
		_zh_post=0
		_zh_in=0
		if _zh_on "${NFQWS2_PORTS_TCP:-}"; then
			_zh_on "${NFQWS2_TCP_PKT_OUT:-}" && _zh_post=$((_zh_post + 1))
			_zh_on "${NFQWS2_TCP_PKT_IN:-}" && _zh_in=$((_zh_in + 1))
			[ -n "${NFQWS2_PORTS_TCP_KEEPALIVE:-}" ] && _zh_post=$((_zh_post + 1))
		fi
		if _zh_on "${NFQWS2_PORTS_UDP:-}"; then
			_zh_on "${NFQWS2_UDP_PKT_OUT:-}" && _zh_post=$((_zh_post + 1))
			_zh_on "${NFQWS2_UDP_PKT_IN:-}" && _zh_in=$((_zh_in + 1))
			[ -n "${NFQWS2_PORTS_UDP_KEEPALIVE:-}" ] && _zh_post=$((_zh_post + 1))
		fi
		_zh_post=$((_zh_post * _zh_ifc))
		_zh_in=$((_zh_in * _zh_ifc))
		# keenetic-policy.sh выводит свои правила из POSTROUTING-правил NFQUEUE
		# (по одному на правило); ждём их, только когда policy выбрана и марк
		# известен, иначе скрипт ничего не ставит
		_zh_policy=0
		if [ -n "${POLICY_NAME:-}" ] && [ -n "${POLICY_MARK:-}" ]; then
			case "${INIT_FW_POST_UP_HOOK:-}" in *keenetic-policy.sh*) _zh_policy=1 ;; esac
		fi
		# wssize ramp (custom.d 90-z2r-wssize-ramp) : прыжки Z2R_WS_OUT/IN;
		# Z2R_WS_MARK нынешний код не ставит (только выметает legacy)
		_zh_ramp=0
		if [ "${NFQWS2_ENABLE:-}" = 1 ] && [ "${Z2R_WSSIZE_RAMP_ENABLE:-}" = 1 ] &&
			[ "${DISABLE_CUSTOM:-}" != 1 ] && [ -r "${Z2R_WSSIZE_RAMP_IPSET:-/opt/zator/lists/googlevideo-ipv4.txt}" ]; then
			case "${Z2R_WSSIZE_RAMP_MODE:-full}" in full|wssize_not) _zh_ramp=1 ;; esac
		fi
		_zh_scope=0
		if [ "${CLIENT_SCOPE_ENABLE:-}" = 1 ] && [ -r "${CLIENT_SCOPE_MAP_FILE:-$_zh_root/extra_strats/cache/client_scope.tsv}" ]; then
			_zh_scope=1
		fi
		# проверять нечего : маскарад только IPv4, ICMP-правила filter — только
		# при FILTER_TTL_EXPIRED_ICMP=1 и разбираемой метке; снимок не делается
		_zh_none=0
		case "$_zh_tab:$_zh_fam" in nat:6) _zh_none=1 ;; esac
		if [ "$_zh_tab" = filter ]; then
			[ "${FILTER_TTL_EXPIRED_ICMP:-0}" = 1 ] && [ -n "$_zh_mkd" ] || _zh_none=1
		fi
		echo "@@app=$_zh_app"
		echo "@@off=$_zh_off"
		echo "@@none=$_zh_none"
		echo "@@q=${QNUM:-300}"
		echo "@@mkd=$_zh_mkd"
		echo "@@mkr=$_zh_mkr"
		if [ -n "$_zh_mkd" ]; then printf '@@mkh=0x%x\n' "$_zh_mkd"; else echo '@@mkh=-'; fi
		echo "@@xpost=$_zh_post"
		echo "@@xin=$_zh_in"
		echo "@@icmp=${FILTER_TTL_EXPIRED_ICMP:-0}"
		echo "@@policy=$_zh_policy"
		echo "@@ramp=$_zh_ramp"
		echo "@@scope=$_zh_scope"
		echo "@@natif=$_zh_natif"
		[ "$_zh_app" = 1 ] && [ "$_zh_off" = 0 ] && [ "$_zh_none" = 0 ] || exit 0
		# конфиг мог поменять PATH — возвращаем свой, iptables ищется по имени
		PATH=$_zh_path
		export PATH
		exec "$_zh_bin" -t "$_zh_tab" -S 2>/dev/null
	) || _zh_rc=$?
}

# Разбор снимка : сначала заголовок (@@ключ=значение), затем строки таблицы.
# Подсчёт в самом sh по строкам «-A <цепочка>», без grep и awk и без порождения
# процессов. Чужие NFQUEUE не мешают : считается только zapret2 по его QNUM.
# Правил должно быть НЕ МЕНЬШЕ ожидаемого : custom.d может добавить свои
# NFQUEUE на ту же очередь, а пропавшее штатное правило счётчик всегда
# уменьшает. Формат — как печатает iptables 1.4.21 (Entware) и 1.8.x :
# CONNMARK печатается --set-xmark, ICMP — числом, протокол ICMPv6 — ipv6-icmp.
# Результат : _zh_why — чего не хватает init'у (пусто = цело), _zh_scp=1 —
# потерян прыжок client scope, _zh_none=1 — проверять нечего.
# $1 - 4|6, $2 - таблица
_zh_eval() {
	_zh_have=0
	_zh_app=0
	_zh_off=0
	_zh_none=1
	_zh_why=
	_zh_scp=0
	_zh_q=
	_zh_mkd=
	_zh_mkr=
	_zh_mkh=-
	_zh_xpost=0
	_zh_xin=0
	_zh_icmp=0
	_zh_policy=0
	_zh_ramp=0
	_zh_scope=0
	_zh_natif=0
	IFS='
'
	set -f
	for _zh_l in $_zh_snap; do
		case "$_zh_l" in
			'@@'*) ;;
			*) _zh_have=1; break ;;
		esac
		_zh_l=${_zh_l#@@}
		case "$_zh_l" in
			app=*) _zh_app=${_zh_l#*=} ;;
			off=*) _zh_off=${_zh_l#*=} ;;
			none=*) _zh_none=${_zh_l#*=} ;;
			q=*) _zh_q=${_zh_l#*=} ;;
			mkh=*) _zh_mkh=${_zh_l#*=} ;;
			mkd=*) _zh_mkd=${_zh_l#*=} ;;
			mkr=*) _zh_mkr=${_zh_l#*=} ;;
			xpost=*) _zh_xpost=${_zh_l#*=} ;;
			xin=*) _zh_xin=${_zh_l#*=} ;;
			icmp=*) _zh_icmp=${_zh_l#*=} ;;
			policy=*) _zh_policy=${_zh_l#*=} ;;
			ramp=*) _zh_ramp=${_zh_l#*=} ;;
			scope=*) _zh_scope=${_zh_l#*=} ;;
			natif=*) _zh_natif=${_zh_l#*=} ;;
		esac
	done
	# ожидания служебных правил и слоёв z2r для этого семейства и таблицы
	_zh_mk=0
	[ "$_zh_mkd" = - ] || [ -z "$_zh_mkd" ] || _zh_mk=1
	_zh_xcm=0
	_zh_xpol=0
	_zh_xws=0
	_zh_xscp=0
	_zh_xdi=0
	_zh_xdf=0
	_zh_xmasq=0
	case "$2" in
		mangle)
			[ "$_zh_icmp" = 1 ] && [ "$_zh_mk" = 1 ] && _zh_xcm=1
			[ "$_zh_policy" = 1 ] && _zh_xpol=$_zh_xpost
			if [ "$1" = 4 ]; then
				[ "$_zh_ramp" = 1 ] && _zh_xws=1
				[ "$_zh_scope" = 1 ] && _zh_xscp=1
			fi
			;;
		filter)
			[ "$_zh_none" = 1 ] || { _zh_xdi=1; _zh_xdf=1; }
			;;
		nat)
			[ "$_zh_none" = 1 ] || _zh_xmasq=$_zh_natif
			;;
	esac
	if [ "$_zh_have" = 1 ] && [ "$_zh_rc" = 0 ]; then
		# метка в трёх написаниях (см. _zh_capture)
		_zh_pcm1="*-m mark --mark $_zh_mkh/$_zh_mkh -j CONNMARK *"
		_zh_pcm2="*-m mark --mark $_zh_mkd/$_zh_mkd -j CONNMARK *"
		_zh_pcm3="*-m mark --mark $_zh_mkr/$_zh_mkr -j CONNMARK *"
		_zh_pmq1="*-m mark --mark $_zh_mkh/$_zh_mkh -j MASQUERADE"
		_zh_pmq2="*-m mark --mark $_zh_mkd/$_zh_mkd -j MASQUERADE"
		_zh_pmq3="*-m mark --mark $_zh_mkr/$_zh_mkr -j MASQUERADE"
		# 1.8.x печатает icmpv6, 1.4.21 — ipv6-icmp
		if [ "$1" = 6 ]; then _zh_pr1=ipv6-icmp; _zh_pr2=icmpv6; else _zh_pr1=icmp; _zh_pr2=icmp; fi
		_zh_pdr1="*-p $_zh_pr1 *-m connmark --mark $_zh_mkh/$_zh_mkh -j DROP"
		_zh_pdr2="*-p $_zh_pr1 *-m connmark --mark $_zh_mkd/$_zh_mkd -j DROP"
		_zh_pdr3="*-p $_zh_pr1 *-m connmark --mark $_zh_mkr/$_zh_mkr -j DROP"
		_zh_pds1="*-p $_zh_pr2 *-m connmark --mark $_zh_mkh/$_zh_mkh -j DROP"
		_zh_pds2="*-p $_zh_pr2 *-m connmark --mark $_zh_mkd/$_zh_mkd -j DROP"
		_zh_pds3="*-p $_zh_pr2 *-m connmark --mark $_zh_mkr/$_zh_mkr -j DROP"
		_zh_post=0
		_zh_in=0
		_zh_fwd=0
		_zh_cm=0
		_zh_pol=0
		_zh_di=0
		_zh_df=0
		_zh_masq=0
		_zh_scopf=0
		_zh_wso=0
		_zh_wsi=0
		_zh_wsf=0
		_zh_wsQ=0
		_zh_wsq=0
		for _zh_l in $_zh_snap; do
			case "$_zh_l" in
				'@@'*) continue ;;
				'-A PREROUTING '*)
					case "$_zh_l" in
						*-j\ ZATOR_CLIENT_SCOPE*)
							case "$_zh_l" in *zator-client-scope*) _zh_scopf=1 ;; esac
							;;
					esac
					;;
				'-A INPUT '*)
					case "$_zh_l" in
						*"--queue-num $_zh_q "*) _zh_in=$((_zh_in + 1)) ;;
						'-A INPUT -j Z2R_WS_IN') _zh_wsi=1 ;;
						$_zh_pdr1|$_zh_pdr2|$_zh_pdr3|$_zh_pds1|$_zh_pds2|$_zh_pds3) _zh_di=1 ;;
					esac
					;;
				'-A FORWARD '*)
					case "$_zh_l" in
						*"--queue-num $_zh_q "*) _zh_fwd=$((_zh_fwd + 1)) ;;
						'-A FORWARD -j Z2R_WS_IN') _zh_wsf=1 ;;
						$_zh_pdr1|$_zh_pdr2|$_zh_pdr3|$_zh_pds1|$_zh_pds2|$_zh_pds3) _zh_df=1 ;;
					esac
					;;
				'-A POSTROUTING '*)
					case "$_zh_l" in
						*"--queue-num $_zh_q "*) _zh_post=$((_zh_post + 1)) ;;
						'-A POSTROUTING -j Z2R_WS_OUT') _zh_wso=1 ;;
						*z2r-keenetic-policy*) _zh_pol=$((_zh_pol + 1)) ;;
						$_zh_pmq1|$_zh_pmq2|$_zh_pmq3) _zh_masq=$((_zh_masq + 1)) ;;
						$_zh_pcm1|$_zh_pcm2|$_zh_pcm3) _zh_cm=1 ;;
					esac
					;;
				'-A Z2R_WS_OUT '*)
					case "$_zh_l" in *"--queue-num $_zh_q "*) _zh_wsQ=1 ;; esac
					;;
				'-A Z2R_WS_IN '*)
					case "$_zh_l" in *"--queue-num $_zh_q "*) _zh_wsq=1 ;; esac
					;;
			esac
		done
		case "$2" in
			mangle)
				[ "$_zh_post" -ge "$_zh_xpost" ] || _zh_why="$_zh_why post=$_zh_post/$_zh_xpost"
				[ "$_zh_in" -ge "$_zh_xin" ] || _zh_why="$_zh_why in=$_zh_in/$_zh_xin"
				[ "$_zh_fwd" -ge "$_zh_xin" ] || _zh_why="$_zh_why fwd=$_zh_fwd/$_zh_xin"
				[ "$_zh_xcm" = 0 ] || [ "$_zh_cm" = 1 ] || _zh_why="$_zh_why connmark=0/1"
				[ "$_zh_xpol" = 0 ] || [ "$_zh_pol" -ge "$_zh_xpol" ] || _zh_why="$_zh_why policy=$_zh_pol/$_zh_xpol"
				if [ "$_zh_xws" = 1 ]; then
					[ "$_zh_wso$_zh_wsi$_zh_wsf$_zh_wsQ$_zh_wsq" = 11111 ] || _zh_why="$_zh_why ramp=0/1"
				fi
				if [ "$_zh_xscp" = 1 ] && [ "$_zh_scopf" = 0 ]; then _zh_scp=1; fi
				;;
			filter)
				[ "$_zh_di" = 1 ] || _zh_why="$_zh_why icmp-in=0/1"
				[ "$_zh_df" = 1 ] || _zh_why="$_zh_why icmp-fwd=0/1"
				;;
			nat)
				[ "$_zh_masq" -ge "$_zh_xmasq" ] || _zh_why="$_zh_why masq=$_zh_masq/$_zh_xmasq"
				;;
		esac
	else
		_zh_have=0
	fi
	IFS=' 	
'
	set +f
	return 0
}

# Одно семейство, список таблиц (mangle всегда первым) : проверить каждую, при
# поломке в любой — восстановить семейство целиком и проверить все снова,
# всего до трёх попыток; закончить строкой журнала. Вызывающий делает exit 0.
# $1 - 4|6, $2 - iptables|ip6tables, далее — таблицы
_zh_family() {
	_zh_fam=$1
	_zh_name=$2
	shift 2
	_zh_verdict=skip
	_zh_tries=0
	_zh_rd=0
	_zh_why0=
	_zh_detail=
	_zh_fallback=0
	while :; do
		_zh_all=
		_zh_bad=0
		_zh_std=0
		_zh_scp=0
		_zh_noread=0
		_zh_stop=
		for _zh_tab in "$@"; do
			_zh_capture "$_zh_fam" "$_zh_name" "$_zh_tab"
			_zh_eval "$_zh_fam" "$_zh_tab"
			[ "$_zh_off" = 0 ] || { _zh_stop=family-off; break; }
			# критерий неприменим : restore на каждом событии, как прежде, но
			# без unapply; filter в этом режиме не трогаем
			if [ "$_zh_app" = 0 ]; then
				[ "$_zh_table" = filter ] || _zh_fallback=1
				_zh_stop=none
				break
			fi
			[ "$_zh_none" = 0 ] || continue
			if [ "$_zh_have" = 0 ]; then
				# занятый xtables-lock : снимка нет
				_zh_noread=1
				continue
			fi
			[ -z "$_zh_why" ] || { _zh_bad=1; _zh_std=1; _zh_all="$_zh_all${_zh_all:+ }$_zh_tab:$_zh_why"; }
			[ "$_zh_scp" = 0 ] || _zh_bad=1
		done
		if [ "$_zh_fallback" = 1 ]; then
			# start-fw применяется к обоим семействам сразу : одно на событие
			if [ "$_zh_fbdone" = 0 ]; then
				_zh_fbdone=1
				_zh_restore
				_zh_verdict=restore
				_zh_tries=1
				_zh_detail=reason=fallback
			else
				_zh_detail=reason=fallback-done
			fi
			break
		fi
		[ -z "$_zh_stop" ] || { _zh_detail=reason=$_zh_stop; break; }
		if [ "$_zh_bad" = 0 ]; then
			if [ "$_zh_noread" = 1 ]; then
				# одна повторная попытка через секунду, дальше следующие события
				if [ "$_zh_rd" = 0 ]; then _zh_rd=1; sleep 1; continue; fi
				_zh_detail=reason=noread
				break
			fi
			if [ "$_zh_tries" = 0 ]; then _zh_verdict=intact; else _zh_verdict=restore; fi
			_zh_detail=$_zh_why0
			break
		fi
		if [ -z "$_zh_why0" ]; then
			_zh_why0=$_zh_all
			[ "$_zh_scp" = 0 ] || _zh_why0="$_zh_why0${_zh_why0:+ }scope=0/1"
		fi
		if [ "$_zh_tries" -ge 3 ]; then _zh_verdict=fail; _zh_detail="$_zh_why0; last:$_zh_all"; break; fi
		[ "$_zh_tries" = 0 ] || sleep 2
		_zh_tries=$((_zh_tries + 1))
		# потерян только прыжок client scope — init не нужен, достаточно reconcile
		[ "$_zh_std" = 0 ] || _zh_restore "$_zh_fam"
		[ "$_zh_scp" = 0 ] || _zh_scope_reconcile
	done
	_zh_extra=
	if [ -n "$_zh_type" ] && [ "$_zh_type" != "$_zh_name" ]; then _zh_extra=" ndm_type=$_zh_type"; fi
	_zh_journal "$_zh_name/${_zh_table:--} $_zh_verdict tries=$_zh_tries${_zh_detail:+ $_zh_detail}$_zh_extra"
	return 0
}

{ read -r _zh_up _ < /proc/uptime; } 2>/dev/null || _zh_up=-
case "$_zh_up" in ''|*[!0-9.]*) _zh_up=- ;; esac

case "$_zh_table" in
	mangle|nat|filter) ;;
	*) _zh_journal "${_zh_type:--}/${_zh_table:--} skip tries=0 reason=table"; exit 0 ;;
esac

_zh_fbdone=0
if [ ! -f "$_zh_init" ]; then
	_zh_journal "${_zh_type:--}/$_zh_table skip tries=0 reason=noinit"
elif ! pidof nfqws2 >/dev/null 2>&1 && ! pidof tpws2 >/dev/null 2>&1; then
	# zapret2 остановлен : хуку нечего восстанавливать
	_zh_journal "${_zh_type:--}/$_zh_table skip tries=0 reason=nodamon"
else
	# Таблицы события : mangle обоих семейств всегда (ndm сносит больше, чем
	# таблица события), nat — IPv4, filter — своего семейства (обоих при
	# неизвестном type).
	_zh_t4=mangle
	_zh_t6=mangle
	case "$_zh_table" in
		nat)
			case "${_zh_type:-}" in ''|iptables) _zh_t4="mangle nat" ;; esac
			;;
		filter)
			case "${_zh_type:-}" in ''|iptables) _zh_t4="mangle filter" ;; esac
			case "${_zh_type:-}" in ''|ip6tables) _zh_t6="mangle filter" ;; esac
			;;
	esac
	_zh_family 4 iptables $_zh_t4
	_zh_family 6 ip6tables $_zh_t6

	# Изолированный суперсвип : правила проб выметаются пересборкой; пока жив
	# фоновый прогон (transport.env на месте), восстанавливаем их — после
	# рабочих правил : start-fw вставляет NFQUEUE в голову цепей и ломает
	# порядок «проба раньше очереди», reconcile его чинит. Ветка не зависит
	# от рабочего демона.
fi
_zh_ssenv=${Z2R_SUPERSWEEP_DIR:-/tmp/z2r-supersweep}/probe/transport.env
if [ -f "$_zh_ssenv" ] && [ -r "$_zh_root/z2r_lib/supersweep_transport.sh" ]; then
	(
		. "$_zh_ssenv" 2>/dev/null || exit 1
		. "$_zh_root/z2r_lib/supersweep_transport.sh" 2>/dev/null || exit 1
		supersweep_transport_reconcile
	) >> /tmp/z2r-supersweep-hook.log 2>&1
	_zh_rc=$?
	_zh_ssv=supersweep-ok
	[ "$_zh_rc" = 0 ] || _zh_ssv=supersweep-fail
	_zh_journal "${_zh_type:--}/$_zh_table $_zh_ssv tries=0"
fi

exit 0
