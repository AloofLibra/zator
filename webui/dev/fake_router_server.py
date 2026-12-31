#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Фейковый dev-сервер, имитирующий роутер с zapret2 WebUI.

Назначение
----------
Позволяет разрабатывать и гонять фронтенд `webui/` (index.html, app.js,
styles.css) локально, без реального устройства и без `/opt/zapret2`.

Что делает
----------
* Отдаёт настоящие статические файлы из `webui/` как есть.
* Реализует те же CGI-эндпоинты, что и `webui/cgi-bin/*.cgi`, воспроизводя
  JSON-контракт из `webui/dev/API_CONTRACT.md` максимально точно (те же поля,
  те же коды ошибок, те же edge-case'ы).
* Держит фейковое состояние «роутера» во временной директории (НИКОГДА не в
  `/opt/zapret2` и не в самом репозитории):
    - копия `config.default` (читается и правится sed-логикой как lib/config.sh);
    - фейковые `locked.tsv` / `locked.manual.tsv` / `profile.lock`;
    - флаг «nfqws2 running».
* Логирует каждый запрос и то, каким фейковым состоянием он обработан.

Ограничения
-----------
Только стандартная библиотека Python (http.server/json/argparse/re/tempfile).
Никаких pip-зависимостей — в духе dependency-light WebUI этого репозитория.

Парсинг конфига и lock-файлов — честный Python-порт функций из
`lib/config.sh` и `lib/orchestra_state.sh` (awk/sed-логика перенесена 1:1,
сверяйтесь с комментариями-ссылками).
"""

import argparse
import io
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs


# ===========================================================================
# Константы контракта (взяты из webui/cgi-bin/_lib.sh)
# ===========================================================================

# all_profiles_json() — _lib.sh:109
PROFILES = [
    (1, "YouTube TCP", "Основной TCP профиль для YouTube"),
    (2, "Googlevideo", "Видео-домены YouTube"),
    (3, "Blocked Sites", "Основные блокировки сайтов"),
    (4, "Discord TCP", "TCP профиль Discord"),
    (5, "YouTube QUIC", "UDP 443 для YouTube"),
    (6, "Voice UDP", "Discord/STUN и голосовые сервисы"),
    (7, "UDP Games", "Игровой UDP (порты 1026-65531)"),
    (8, "Fallback TLS", "Безразборный режим TLS (profile 8)"),
    (9, "Fallback HTTP", "Безразборный режим HTTP (profile 9)"),
    (10, "DNS Антиспуф", "Защита UDP:53 от подмены DNS-ответов (клон с малым TTL)"),
]

# Fallback profiles (is_fallback=True)
FALLBACK_PROFILES = {8, 9}

# UDP Games profile (is_udp_games=True) — гейтинг как у fallback, но по
# состоянию config_mode_text udp_games (наличие 1026-65531 в NFQWS2_PORTS_UDP).
UDP_GAMES_PROFILE = 7

# DNS antispoof profile (is_dns_desync=True) — гейтинг по состоянию
# config_mode_text dns_desync (блок #Z2R_DNS_* активен + порт 53 в NFQWS2_PORTS_UDP).
DNS_DESYNC_PROFILE = 10

# config_profile_proto_list() — lib/config.sh:359
_PROTO_LIST = {
    1: "tls http",
    2: "tls", 3: "tls", 4: "tls", 8: "tls",
    5: "udp", 6: "udp", 7: "udp", 10: "udp",
    9: "http",
}


def proto_list(profile):
    """config_profile_proto_list() — lib/config.sh:359."""
    return _PROTO_LIST.get(int(profile), "")


def profile_proto(profile):
    """profile_proto() — _lib.sh:94: первое слово из proto_list."""
    pl = proto_list(profile)
    return pl.split()[0] if pl else ""


# config_profile_voice_ports() — lib/config.sh:434
VOICE_PORTS = "50000-50099,1400,3478-3481,5349,19294-19344"

# get_yt_cluster_domain() fallback — _lib.sh:154
YT_CLUSTER_FALLBACK = "rr2---sn-4g5ednly.googlevideo.com"

# api_check() — _lib.sh:254: (label, target|None)  None → подставить YT-кластер
CHECK_TARGETS = [
    ("YouTube", "https://www.youtube.com/"),
    ("Googlevideo", None),
    ("Blocked Sites", "https://meduza.io"),
    ("Instagram", "https://www.instagram.com/"),
    ("Discord", "https://discord.com/"),
]

# profile_check_json() — _lib.sh:180
PROFILE_CHECK = {
    1: [("YouTube", "https://www.youtube.com/")],
    2: [("Googlevideo", None)],
    3: [("Blocked Sites", "https://meduza.io")],
    4: [("Discord", "https://discord.com/")],
}
UDP_CHECK_MESSAGE = ("Для UDP-профиля быстрая TLS-проверка неприменима. "
                     "Проверьте работу в браузере или приложении.")

# z2r_dns_* — lib/netcheck.sh (профиль 10, антиспуф DNS)
DNS_CHECK_DOMAIN = "deb.torproject.org"
DNS_CHECK_SERVER = "8.8.8.8"
DNS_KNOWN_ADDRS = (
    "204.8.99.144", "204.8.99.146", "95.216.163.36",
    "116.202.120.165", "116.202.120.166",
    "2620:7:6002:0:466:39ff:fe7f:1826", "2620:7:6002:0:466:39ff:fe32:e3dd",
    "2a01:4f8:fff0:4f:266:37ff:feae:3bbc", "2a01:4f8:fff0:4f:266:37ff:fe2c:5d19",
    "2a01:4f9:c010:19eb::1",
)

# Сообщения об ошибках — дословно из _lib.sh (send_error)
ERR_BAD_PROFILE = "Некорректный профиль"
ERR_BAD_STRATEGY = "Некорректная стратегия"
ERR_STRATEGY_RANGE = "Стратегия вне диапазона"
ERR_NO_PROTO = "Не удалось определить протокол профиля"
ERR_SAVE_STATE = "Не удалось сохранить состояние профиля"
ERR_RESET_STATE = "Не удалось сбросить состояние профиля"
ERR_BAD_ACTION = "Некорректное действие"
ERR_SERVICE = "Не удалось выполнить команду zapret2"

AUTO_MODE_GATED_PROFILES = (1, 2, 3, 4)

# Допустимые эндпоинты для --simulate-error
SIMULATABLE = {"status", "scopes", "service", "check", "set-lock", "clear-lock", "settings", "domains", "backups"}

RST_GUARD_KEYS = ("1", "2", "3", "4", "8", "9")


# ===========================================================================
# Порт lib/config.sh — чтение/правка конфига
# ===========================================================================

_STRATEGY_RE = re.compile(r"strategy=[0-9]+")


def _read_text(path):
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        return fh.read()


def config_get_var(cfg_text, var):
    """config_get_var() — lib/config.sh:30: sed -n 's/^\\s*VAR=//p' | head -1."""
    for line in cfg_text.splitlines():
        m = re.match(r"^\s*" + re.escape(var) + r"=(.*)$", line)
        if m:
            return m.group(1)
    return None


def _scan_strategies(line, in_template, tpl, tplmax, active, prof, pid, maxval):
    """scan_strategies() из awk в config_profile_max_strategy — lib/config.sh:281."""
    for m in _STRATEGY_RE.finditer(line):
        # substr(line, RSTART+9, RLENGTH-9): пропускаем "strategy=" (9 символов)
        num = int(m.group(0)[9:])
        if in_template:
            if num > tplmax.get(tpl, 0):
                tplmax[tpl] = num
        else:
            if active and prof == pid and num > maxval:
                maxval = num
    return maxval


def _fallback_max_strategy(profile, cfg_text):
    """Часть для профилей 8/9 — lib/config.sh:235 (блоки #Z2R_FALLBACK_*)."""
    if profile == 9:
        begin, end = "#Z2R_FALLBACK_HTTP_BEGIN", "#Z2R_FALLBACK_HTTP_END"
    else:
        begin, end = "#Z2R_FALLBACK_BEGIN", "#Z2R_FALLBACK_END"
    inblk = False
    in_template = False
    tpl = ""
    tplmax = {}
    maxval = 0
    for line in cfg_text.splitlines():
        if begin in line:
            inblk = True
            continue
        if end in line:
            break
        if not inblk:
            continue
        if re.match(r"^--template=", line):
            in_template = True
            tpl = re.sub(r"^--template=", "", line)
            tpl = re.sub(r"\s.*$", "", tpl)
        else:
            in_template = False
        if re.match(r"^--import([=\s]|$)", line):
            imp = re.sub(r"^--import[=\s]+", "", line)
            imp = re.sub(r"\s.*$", "", imp)
            if tplmax.get(imp, 0) > maxval:
                maxval = tplmax[imp]
        maxval = _scan_strategies(line, in_template, tpl, tplmax,
                                  True, 0, profile, maxval)
    return maxval


def _keyed_max_strategy(profile, cfg_text):
    """Стадия 1 shell-версии (lib/config.sh): стратегии в блоках
    с --lua-desync=(circular_locked|circular_quality|rst_guard_locked):key=N.
    Порядок блоков не важен — профиль задаётся логическим key=N."""
    pid = int(profile)
    key_re = re.compile(
        r"--lua-desync=(circular_locked|circular_quality|rst_guard_locked):key="
        + str(pid) + r"([^0-9]|$)")
    inopt = False
    in_template = False
    active = False
    tpl = ""
    tplmax = {}
    maxval = 0
    for line in cfg_text.splitlines():
        if re.match(r'^NFQWS2_OPT="', line):
            inopt = True
        if not inopt:
            continue
        if re.match(r"^--template=", line):
            in_template = True
            active = False
            tpl = re.sub(r"^--template=", "", line)
            tpl = re.sub(r"\s.*$", "", tpl)
        elif re.match(r"^\s*--new\s*$", line):
            in_template = False
            active = False
            tpl = ""
        elif not in_template and key_re.search(line):
            active = True
        if (not in_template and active
                and re.match(r"^--import([=\s]|$)", line)):
            imp = re.sub(r"^--import[=\s]+", "", line)
            imp = re.sub(r"\s.*$", "", imp)
            if tplmax.get(imp, 0) > maxval:
                maxval = tplmax[imp]
        # scan_strategies(keyed): активный блок вне шаблона копит max
        for m in _STRATEGY_RE.finditer(line):
            num = int(m.group(0)[9:])
            if in_template:
                if num > tplmax.get(tpl, 0):
                    tplmax[tpl] = num
            elif active and num > maxval:
                maxval = num
        if re.match(r'^"$', line):
            break
    return maxval


def config_profile_max_strategy(profile, cfg_text):
    """config_profile_max_strategy() — lib/config.sh:230 (порт awk 1:1):
    сначала keyed-разбор по key=N, затем маркеры #Z2R_FALLBACK_* для 8/9,
    затем позиционный разбор старых конфигов без key=N."""
    pid = int(profile)

    keyed = _keyed_max_strategy(pid, cfg_text)
    if keyed and keyed > 0:
        return keyed

    # Профили 8/9 — отдельный fallback-разбор; при успехе возвращаем сразу.
    if pid in (8, 9):
        fb = _fallback_max_strategy(pid, cfg_text)
        if fb and fb > 0:
            return fb

    inopt = False
    prof = 0
    active = False
    in_template = False
    tpl = ""
    tplmax = {}
    maxval = 0

    for line in cfg_text.splitlines():
        if re.match(r'^NFQWS2_OPT="', line):
            inopt = True
        if not inopt:
            continue

        if re.match(r"^--template=", line):
            in_template = True
            tpl = re.sub(r"^--template=", "", line)
            tpl = re.sub(r"\s.*$", "", tpl)
        else:
            # start_profile_if_needed() — lib/config.sh:289
            if (not in_template and not active
                    and re.match(r"^--", line)
                    and not re.match(r"^--new", line)
                    and not re.match(r"^--lua-init", line)
                    and not re.match(r"^--blob=", line)
                    and not re.match(r"^--reasm-disable", line)):
                prof += 1
                active = True

        # import внутри активного профиля подтягивает tplmax шаблона
        if (not in_template and active and prof == pid
                and re.match(r"^--import([=\s]|$)", line)):
            imp = re.sub(r"^--import[=\s]+", "", line)
            imp = re.sub(r"\s.*$", "", imp)
            if tplmax.get(imp, 0) > maxval:
                maxval = tplmax[imp]

        maxval = _scan_strategies(line, in_template, tpl, tplmax,
                                  active, prof, pid, maxval)

        if re.match(r"^--new", line):
            active = False
            in_template = False
            tpl = ""
        if re.match(r'^"$', line):
            break

    return maxval


def config_tls_blob_mode_value(cfg_text):
    """config_tls_blob_mode_value() — lib/config.sh:115."""
    has_maxru = False
    has_default = False
    for line in cfg_text.splitlines():
        if "--lua-desync=" not in line:
            continue
        if "blob=maxru" in line and "strategy=26" not in line:
            has_maxru = True
        if "blob=fake_default_tls" in line and "strategy=26" not in line:
            has_default = True
    if has_maxru and not has_default:
        return "maxru"
    if has_default and not has_maxru:
        return "fake_default_tls"
    if has_default and has_maxru:
        return "mixed"
    return "не определён"


def config_tls_blob_menu_value(cfg_text):
    """config_tls_blob_menu_value() — lib/config.sh:182 (path-agnostic)."""
    mode = config_tls_blob_mode_value(cfg_text)
    if mode == "fake_default_tls":
        return "default"
    if mode == "mixed":
        return "mixed"
    m = re.search(r"--blob=maxru:@/opt/(?:zapret2|zator)/files/fake/(\S+)", cfg_text)
    if m:
        return m.group(1)
    return "неизвестно"


def config_mode_text(mode, cfg_text):
    """config_mode_text() — lib/config.sh:157 (порты, нужные WebUI)."""
    if mode == "flowoffload":
        return config_get_var(cfg_text, "FLOWOFFLOAD") or "неизвестно"
    if mode == "fwtype":
        return config_get_var(cfg_text, "FWTYPE") or "неизвестно"
    if mode == "hostlist":
        for line in cfg_text.splitlines():
            if re.match(r"^MODE_FILTER=autohostlist", line):
                return "авто"
        for line in cfg_text.splitlines():
            if re.match(r"^MODE_FILTER=hostlist", line):
                return "по листам"
        return "неизвестно"
    if mode == "tls_blob_mode":
        return config_tls_blob_mode_value(cfg_text)
    if mode == "tls_blob_menu":
        return config_tls_blob_menu_value(cfg_text)
    if mode == "udp_games":
        # config_mode_text udp_games — lib/config.sh:209.
        # Состояние определяется по наличию 1026-65531 в NFQWS2_PORTS_UDP.
        ports = config_get_var(cfg_text, "NFQWS2_PORTS_UDP") or ""
        if re.search(r"(^|,)1026-65531(,|$)", ports):
            return "Включен"
        if ports:
            return "Выключен"
        return "Неизвестно"
    if mode == "dns_desync":
        # config_mode_text dns_desync — lib/config.sh.
        # Блок #Z2R_DNS_* без --skip + порт 53 в NFQWS2_PORTS_UDP.
        block = _dns_block_lines(cfg_text)
        if not block:
            return "Неизвестно"
        active = any(re.match(r"^\s*--filter-udp=53\s*$", l) for l in block)
        skipped = any(re.match(r"^\s*--skip\s+--filter-udp=53\s*$", l) for l in block)
        ports = config_get_var(cfg_text, "NFQWS2_PORTS_UDP") or ""
        if active and not skipped and re.search(r"(^|,)53(,|$)", ports):
            return "Включен"
        return "Выключен"
    if mode == "auto_mode":
        # config_mode_text auto_mode — lib/config.sh:248.
        has_on = any(re.match(r"^#Z2R_AUTO_MODE=1$", l) for l in cfg_text.splitlines())
        has_off = any(re.match(r"^#Z2R_AUTO_MODE=0$", l) for l in cfg_text.splitlines())
        if has_on:
            return "включен"
        if has_off:
            return "выключен"
        return "неизвестно"
    if mode == "rst_guard":
        # config_mode_text rst_guard — lib/config.sh:257.
        if "--lua-desync=rst_guard_locked:key=" in cfg_text:
            return "включен"
        return "выключен"
    if mode == "reasm_disable":
        # config_mode_text reasm_disable — lib/config.sh:264.
        inopt = False
        for line in cfg_text.splitlines():
            if re.match(r'^NFQWS2_OPT="', line):
                inopt = True
            elif inopt and re.match(r'^"$', line):
                break
            if inopt and re.match(r"^\s*--reasm-disable", line):
                return "включено"
        return "выключено"
    if mode == "fallback":
        # config_mode_text fallback — lib/config.sh:232.
        if config_mode_text("auto_mode", cfg_text) == "включен":
            return "недоступен"
        blocks = _fallback_block_lines(cfg_text)
        if any(re.match(r"^\s*--skip\s", l) for l in blocks):
            return "выключен"
        if any(re.match(r"^\s*--filter-tcp=", l) for l in blocks):
            return "включен"
        return "неизвестно"
    return "неизвестно"


def _fallback_block_lines(cfg_text):
    """Строки блоков #Z2R_FALLBACK_* (TLS + HTTP) между маркерами."""
    lines = []
    inblk = False
    for line in cfg_text.splitlines():
        if re.match(r"^\s*#Z2R_FALLBACK(_HTTP)?_BEGIN\s*$", line):
            inblk = True
            continue
        if re.match(r"^\s*#Z2R_FALLBACK(_HTTP)?_END\s*$", line):
            inblk = False
            continue
        if inblk:
            lines.append(line)
    return lines


def _dns_block_lines(cfg_text):
    """Строки блока #Z2R_DNS_* между маркерами."""
    lines = []
    inblk = False
    for line in cfg_text.splitlines():
        if re.match(r"^\s*#Z2R_DNS_BEGIN\s*$", line):
            inblk = True
            continue
        if re.match(r"^\s*#Z2R_DNS_END\s*$", line):
            inblk = False
            continue
        if inblk:
            lines.append(line)
    return lines


def dns_check_target(domain=None, server=None):
    """z2r_dns_check_target() — lib/netcheck.sh (порт): "state|reason|v4|v6|hits"."""
    domain = domain or DNS_CHECK_DOMAIN
    server = server or DNS_CHECK_SERVER
    tool = os.environ.get("Z2R_DNS_TOOL", "auto")
    try:
        if tool == "nslookup" or (tool == "auto" and not shutil.which("dig")):
            proc = subprocess.run(["nslookup", domain, server],
                                  capture_output=True, text=True,
                                  encoding="utf-8", errors="replace", timeout=10)
        else:
            proc = subprocess.run(["dig", "+short", "+time=2", "+tries=1", domain, "@" + server],
                                  capture_output=True, text=True,
                                  encoding="utf-8", errors="replace", timeout=10)
        text, rc = proc.stdout + proc.stderr, proc.returncode
    except Exception:
        return "fail|noanswer|||"
    v4, v6, seen = [], [], set()
    for tok in re.split(r"[\s,;()]+", text):
        tok = re.sub(r"#.*$", "", tok).rstrip(":")
        if not tok or tok == server or tok in seen:
            continue
        if re.fullmatch(r"(\d{1,3}\.){3}\d{1,3}", tok) \
                and all(0 <= int(p) <= 255 for p in tok.split(".")):
            seen.add(tok)
            v4.append(tok)
        elif ":" in tok and re.fullmatch(r"[0-9A-Fa-f:]+", tok):
            seen.add(tok)
            v6.append(tok)
    if v4:
        hits = [a for a in v4 + v6 if a in DNS_KNOWN_ADDRS]
        if hits:
            return "ok|match|%s|%s|%s" % (" ".join(v4), " ".join(v6), " ".join(hits))
        return "warn|rotate|%s|%s|" % (" ".join(v4), " ".join(v6))
    low = text.lower()
    if any(s in low for s in ("nxdomain", "not found", "can't find", "non-existent", "no answer")):
        return "fail|nxdomain|||"
    if any(s in low for s in ("timed out", "timeout", "no servers", "refused",
                              "unreachable", "servfail", "connection", "failure")):
        return "fail|noanswer|||"
    if rc != 0:
        return "fail|noanswer|||"
    return "fail|empty|||"


def dns_check_series(domain=None, server=None, tries=None, interval=None):
    """z2r_dns_check_series() — lib/netcheck.sh (порт): серия проб, агрегат
    "state|reason|v4|v6|hits|ok|warn|fail". Одного ok достаточно: стратегия
    пропускает настоящий резолв. Интервал — целые секунды (BusyBox sleep)."""
    import time
    domain = domain or DNS_CHECK_DOMAIN
    server = server or DNS_CHECK_SERVER
    tries = tries if tries is not None else int(os.environ.get("Z2R_DNS_TRIES", "3"))
    interval = interval if interval is not None else int(os.environ.get("Z2R_DNS_INTERVAL", "1"))
    n_ok = n_warn = n_fail = 0
    best = None
    first_fail_reason = ""
    for i in range(tries):
        if i > 0 and interval > 0:
            time.sleep(interval)
        res = dns_check_target(domain, server)
        parts = res.split("|")
        state, reason = parts[0], parts[1]
        if state == "ok":
            n_ok += 1
            if best is None:
                best = res
        elif state == "warn":
            n_warn += 1
            if best is None:
                best = res
        else:
            n_fail += 1
            if not first_fail_reason:
                first_fail_reason = reason
    if n_ok > 0:
        return "%s|%s|%s|%s|%s|%s" % (best, n_ok, n_warn, n_fail)
    if n_warn > 0:
        return "%s|%s|%s|%s" % (best, n_ok, n_warn, n_fail)
    return "fail|%s||||%s|%s|%s" % (first_fail_reason or "empty", n_ok, n_warn, n_fail)


def dns_series_text(res):
    """z2r_dns_series_text() — lib/netcheck.sh (порт)."""
    parts = res.split("|")
    state, reason = parts[0], parts[1]
    v4, hits = parts[2], parts[4]
    n_ok, n_warn, n_fail = (int(x) for x in parts[5:8])
    total = n_ok + n_warn + n_fail
    if state == "ok":
        return "резолв настоящий в %s из %s проверок (адреса: %s, эталон torproject:%s)" \
            % (n_ok, total, v4, " " + hits if hits else "")
    if state == "warn":
        return ("адреса приходят (%s из %s проверок), но не из эталонного набора torproject - "
                "возможно, набор сменился. Сверьте вручную: dig +tcp %s @ %s"
                % (n_warn, total, DNS_CHECK_DOMAIN, DNS_CHECK_SERVER))
    if reason == "nxdomain":
        return "подмена DNS во всех %s проверках: NXDOMAIN/без адресов от %s @ %s" \
            % (total, DNS_CHECK_DOMAIN, DNS_CHECK_SERVER)
    if reason == "noanswer":
        return "DNS не отвечает ни в одной из %s проверок (%s @ %s) - вероятно, дропается оригинал запроса" \
            % (total, DNS_CHECK_DOMAIN, DNS_CHECK_SERVER)
    return "ответ DNS без IPv4-адресов во всех %s проверках (%s @ %s)" \
        % (total, DNS_CHECK_DOMAIN, DNS_CHECK_SERVER)


# --- csv-хелперы для голосовых портов (lib/config.sh:369 / 438) ------------

def _csv_contains(csv, token):
    return token in (csv.split(",") if csv else [])


def csv_add_tokens(csv, tokens):
    """csv_add_tokens() — lib/config.sh:384."""
    out = csv or ""
    for tok in tokens.split(","):
        tok = tok.strip()
        if not tok:
            continue
        if not _csv_contains(out, tok):
            out = tok if not out else out + "," + tok
    return out


def csv_remove_tokens(csv, tokens):
    """csv_remove_tokens() — lib/config.sh:406."""
    remove = [t.strip() for t in tokens.split(",") if t.strip()]
    keep = [c for c in (csv or "").split(",") if c and c not in remove]
    return ",".join(keep)


def config_set_var(cfg_text, var, val):
    """config_set_var() — lib/config.sh:38 (in-memory, возвращает новый текст)."""
    lines = cfg_text.splitlines()
    pattern = re.compile(r"^\s*" + re.escape(var) + r"=.*$")
    replaced = False
    for i, line in enumerate(lines):
        if pattern.match(line):
            lines[i] = "{0}={1}".format(var, val)
            replaced = True
            break
    if not replaced:
        lines.append("{0}={1}".format(var, val))
    return "\n".join(lines) + "\n"


def config_scope_number(value, default=0):
    """Parse client-mark numbers exactly like the shell/config contract."""
    try:
        text = str(value or "").strip()
        if not text:
            return default
        return int(text, 16) if text.lower().startswith("0x") else int(text, 10)
    except (TypeError, ValueError):
        return default


def config_client_scope_state(cfg_text):
    """Safe client-mark settings, mirroring config_client_scope_ensure()."""
    vals = {name: config_get_var(cfg_text, name) for name in (
        "CLIENT_SCOPE_ENABLE", "CLIENT_SCOPE_MARK_MASK",
        "CLIENT_SCOPE_MARK_SHIFT", "CLIENT_SCOPE_MARK_MAX")}
    defaults = {"CLIENT_SCOPE_ENABLE": "0", "CLIENT_SCOPE_MARK_MASK": "",
                "CLIENT_SCOPE_MARK_SHIFT": "0", "CLIENT_SCOPE_MARK_MAX": "255"}
    for name, default in defaults.items():
        if vals[name] is None:
            vals[name] = default
    mask = vals["CLIENT_SCOPE_MARK_MASK"] or ""
    empty_noop = vals["CLIENT_SCOPE_ENABLE"] == "0" and not mask
    valid = (empty_noop or (vals["CLIENT_SCOPE_ENABLE"] in ("0", "1") and
             vals["CLIENT_SCOPE_MARK_SHIFT"].isdigit() and
             vals["CLIENT_SCOPE_MARK_MAX"].isdigit() and
             int(vals["CLIENT_SCOPE_MARK_SHIFT"]) <= 31 and
             int(vals["CLIENT_SCOPE_MARK_MAX"]) <= 255 and
             (bool(mask) and re.match(r"^(?:0[xX][0-9a-fA-F]+|[0-9]+)$", mask) is not None)))
    mask_conflict = False
    if valid and mask:
        mask_value = config_scope_number(mask)
        desync_mark = config_get_var(cfg_text, "DESYNC_MARK") or "0"
        desync_postnat = config_get_var(cfg_text, "DESYNC_MARK_POSTNAT") or "0"
        def parse_num(value):
            try:
                return int(value, 0) if value.lower().startswith("0x") else int(value, 10)
            except (AttributeError, ValueError):
                return 0
        mask_conflict = ((mask_value & parse_num(desync_mark)) != 0 or
                         (mask_value & parse_num(desync_postnat)) != 0)
        valid = not mask_conflict
    enabled = vals["CLIENT_SCOPE_ENABLE"] == "1" and valid
    if not valid:
        enabled = False
    vals["enabled"] = enabled
    vals["valid"] = valid
    vals["mask_conflict"] = mask_conflict
    return vals



def config_profile_voice_ports_apply(cfg_text, state):
    """config_profile_voice_ports_apply() — lib/config.sh:438."""
    cur = config_get_var(cfg_text, "NFQWS2_PORTS_UDP") or ""
    if state == "0":
        new_ports = csv_remove_tokens(cur, VOICE_PORTS)
        if not new_ports:
            new_ports = "443"
    else:  # auto или номер стратегии — порты добавляются
        new_ports = csv_add_tokens(cur, VOICE_PORTS)
    if cur != new_ports:
        cfg_text = config_set_var(cfg_text, "NFQWS2_PORTS_UDP", new_ports)
    return cfg_text


# ===========================================================================
# Порт lib/orchestra_state.sh — lock-файлы и состояние профиля
# ===========================================================================

def _read_lines(path):
    if not os.path.exists(path):
        return []
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        return fh.read().splitlines()


def profile_state_normalize(s):
    """profile_state_normalize() — orchestra_state.sh:62. None = некорректно."""
    if s in ("", "auto"):
        return "auto"
    if s in ("0", "skip"):
        return "0"
    if re.match(r"^[1-9][0-9]*$", s):
        return s
    return None


def orch_locked_read(lock_file, profile, proto, default):
    """_orch_locked_read() — orchestra_state.sh:9 (TSV: profile\\tproto\\tstrat)."""
    prof = str(profile)
    for line in _read_lines(lock_file):
        if not line:
            continue
        f = line.split("\t")
        if len(f) >= 3 and f[0] == prof and f[1] == proto:
            return f[2]
        # legacy 2-поле: profile\tstrategy — трактуется как tls
        if len(f) == 2 and f[0] == prof and proto == "tls":
            return f[1]
    return default


def orch_locked_state_get(lock_file, profile, proto):
    return orch_locked_read(lock_file, profile, proto, "auto")


def profile_state_stored_get(profile_lock, profile, proto):
    """profile_state_stored_get() — orchestra_state.sh:80 (FS='[ \\t]+')."""
    prof = str(profile)
    for line in _read_lines(profile_lock):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        f = re.split(r"[ \t]+", line.strip())
        if len(f) >= 3 and f[0] == prof and f[1] == proto:
            return f[2]
        if len(f) == 2 and f[0] == prof and proto == "tls":
            return f[1]
    return "auto"


def profile_state_get(profile_lock, lock_file, profile, proto):
    """profile_state_get() / profile_state_display() — orchestra_state.sh:96."""
    stored = profile_state_stored_get(profile_lock, profile, proto)
    if stored != "auto":
        n = profile_state_normalize(stored)
        return n if n is not None else "auto"
    n = profile_state_normalize(orch_locked_state_get(lock_file, profile, proto))
    return n if n is not None else "auto"


def _write_tsv(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        for r in rows:
            fh.write("\t".join(str(x) for x in r) + "\n")
    os.replace(tmp, path)


def orch_scoped_set(lock_file, scope, profile, proto, strategy):
    """Scoped four-column equivalent of orch_scoped_locked_set()."""
    if not re.match(r"^(default|mark:[0-9]+)$", str(scope)):
        raise ValueError("Некорректный scope")
    rows = [line.split("\t") for line in _read_lines(lock_file) if line]
    key = [str(scope), str(profile), proto]
    if scope == "default":
        key = [str(profile), proto]
    rows = [r for r in rows if not ((len(r) >= 4 and r[:3] == key) or (scope == "default" and len(r) >= 2 and r[:2] == key))]
    rows.append(key + [str(strategy)])
    _write_tsv(lock_file, rows)


def orch_scoped_clear(lock_file, scope, profile, proto):
    rows = [line.split("\t") for line in _read_lines(lock_file) if line]
    rows = [r for r in rows if not ((scope != "default" and len(r) >= 4 and r[:3] == [scope, str(profile), proto]) or (scope == "default" and ((len(r) >= 3 and r[:2] == [str(profile), proto]) or (len(r) == 2 and r[0] == str(profile) and proto == "tls"))))]
    _write_tsv(lock_file, rows)


def orch_scoped_source(lock_file, scope, profile, proto):
    rows = [r for r in (line.split("\t") for line in _read_lines(lock_file) if line) if r]
    exact = [r for r in rows if len(r) >= 4 and r[:3] == [scope, str(profile), proto]]
    if len(exact) > 1: return "conflict"
    if exact: return "scoped"
    default = [r for r in rows if (len(r) >= 3 and r[:2] == [str(profile), proto]) or (len(r) == 2 and r[0] == str(profile) and proto == "tls")]
    if len(default) > 1: return "conflict"
    return "default" if default else "auto"


def orch_scoped_effective(lock_file, scope, profile, proto):
    """Return current_lock for a selected scope, matching _lib.sh."""
    source = orch_scoped_source(lock_file, scope, profile, proto)
    rows = [r for r in (line.split("\t") for line in _read_lines(lock_file) if line) if r]
    if source == "scoped":
        for row in rows:
            if len(row) >= 4 and row[:3] == [scope, str(profile), proto]:
                return row[3]
    if source == "default":
        for row in rows:
            if (len(row) >= 3 and row[:2] == [str(profile), proto]) or (len(row) == 2 and row[0] == str(profile) and proto == "tls"):
                return row[-1]
    return "conflict" if source == "conflict" else "auto"



def orch_locked_set(lock_file, profile, proto, strategy):
    """orch_locked_set() — orchestra_state.sh:28."""
    prof, p, s = str(profile), proto, str(strategy)
    rows = [line.split("\t") for line in _read_lines(lock_file) if line]
    found = False
    for r in rows:
        if r and r[0] == prof and ((len(r) > 1 and r[1] == p) or (len(r) == 2 and p == "tls")):
            r[:] = [prof, p, s]
            found = True
    if not found:
        rows.append([prof, p, s])
    _write_tsv(lock_file, rows)


def orch_locked_clear(lock_file, profile, proto):
    """orch_locked_clear() — orchestra_state.sh:43."""
    prof, p = str(profile), proto
    rows = [line.split("\t") for line in _read_lines(lock_file) if line]
    keep = [r for r in rows
            if not (r and r[0] == prof and ((len(r) > 1 and r[1] == p) or (len(r) == 2 and p == "tls")))]
    _write_tsv(lock_file, keep)


def orch_locked_rename(lock_file, old, new):
    """orch_scoped_locked_rename() — orchestra_state.sh: замена первого поля
    (old -> new) с сохранением позиции строки."""
    rows = [line.split("\t") for line in _read_lines(lock_file) if line]
    for r in rows:
        if r and r[0] == old:
            r[0] = new
    _write_tsv(lock_file, rows)


def orch_locked_domain_names(lock_file):
    """Доменоподобные профили из лока — порт custom_rkn_restore_from_locks()
    (lib/strategies.sh): $1 не число (профили 1..N), не mark:* и не IP,
    содержит букву; порядок файла сохраняется, дубликаты схлопываются."""
    out = []
    for line in _read_lines(lock_file):
        if not line:
            continue
        f = line.split("\t")
        if len(f) < 2:
            continue
        name = f[0].lower()
        if (name.startswith("mark:") or name.isdigit() or re.match(r"^[0-9.]+$", name)
                or not re.search(r"[a-z]", name)):
            continue
        if name not in out:
            out.append(name)
    return out


def z2r_normalize_domain(value):
    """z2r_normalize_domain() — z2r.sh:239. Возвращает нормализованный домен или None."""
    d = value.strip()
    if not d:
        return None
    d = d.lower()
    # убрать схему (http://, https://, ...)
    if "://" in d:
        d = d.split("://", 1)[1]
    # убрать userinfo (всё до последнего @)
    if "@" in d:
        d = d.rsplit("@", 1)[1]
    # убрать путь
    d = d.split("/", 1)[0]
    # убрать порт
    d = d.split(":", 1)[0]
    # убрать крайние точки
    d = d.strip(".")
    if not d:
        return None
    # только допустимые символы: a-z 0-9 . -
    if not re.match(r"^[a-z0-9.-]+$", d):
        return None
    # должен быть хотя бы один буквенно-цифровой символ
    if not re.search(r"[a-z0-9]", d):
        return None
    return d


def profile_state_set(profile_lock, profile, proto, state):
    """profile_state_set() — orchestra_state.sh:157 (с предудалением + дописыванием)."""
    prof = str(profile)
    normalized = profile_state_normalize(state)
    if normalized is None:
        return False
    if normalized == "auto":
        profile_state_clear(profile_lock, profile, proto)
        return True
    rows = [re.split(r"[ \t]+", line.strip())
            for line in _read_lines(profile_lock)
            if line.strip() and not line.lstrip().startswith("#")]
    keep = [r for r in rows
            if not (r and r[0] == prof and ((len(r) > 1 and r[1] == proto) or (len(r) == 2 and proto == "tls")))]
    keep.append([prof, proto, normalized])
    _write_tsv(profile_lock, keep)
    return True


def profile_state_clear(profile_lock, profile, proto):
    """profile_state_clear() — orchestra_state.sh:171."""
    prof = str(profile)
    rows = [re.split(r"[ \t]+", line.strip())
            for line in _read_lines(profile_lock)
            if line.strip() and not line.lstrip().startswith("#")]
    keep = [r for r in rows
            if not (r and r[0] == prof and ((len(r) > 1 and r[1] == proto) or (len(r) == 2 and proto == "tls")))]
    _write_tsv(profile_lock, keep)


def profile_state_set_and_apply(state_obj, profile, proto_list_str, state):
    """profile_state_set_and_apply() + profile_config_apply_state() —
    lib/config.sh:535 / 490. Пишет и profile.lock, и orchestra-lock.

    Профили 8/9 (fallback) пишут orchestra-lock в locked.manual.tsv
    (см. profile_config_orch_set — lib/config.sh:461), остальные — в locked.tsv.
    Runtime-выбор стратегии для 8/9 делает circular_locked:key=N, читая manual-лок.
    """
    pl = proto_list_str.split()
    normalized = profile_state_normalize(state)
    if normalized is None:
        return False
    orch_file = (state_obj.lock_manual_file
                 if int(profile) in FALLBACK_PROFILES else state_obj.lock_file)
    for proto in pl:
        if normalized == "auto":
            profile_state_clear(state_obj.profile_lock, profile, proto)
            orch_locked_clear(orch_file, profile, proto)
        else:
            profile_state_set(state_obj.profile_lock, profile, proto, normalized)
            orch_locked_set(orch_file, profile, proto, normalized)
    # Профиль 6: правка голосовых портов в конфиге (config_profile_voice_ports_apply)
    if int(profile) == 6:
        state_obj.cfg_text = config_profile_voice_ports_apply(state_obj.cfg_text, normalized)
        state_obj._save_config()
    return True


# ===========================================================================
# Порт функций для TLS-блоба (lib/actions.sh + webui/cgi-bin/_lib.sh)
# ===========================================================================

def _custom_blob_base_ok(base):
    """_blob_custom_base_ok() — lib/orchestra_state.sh: имя файла в custom_blob/.

    Без '/' и '..', не скрытый, начинается с буквы/цифры, только
    [A-Za-z0-9._-].
    """
    if not base or "/" in base or base.startswith("."):
        return False
    if re.search(r"[^A-Za-z0-9._-]", base):
        return False
    return re.match(r"^[A-Za-z0-9]", base) is not None


def _scan_custom_blobs(fake_dir):
    """«Свои блобы» (custom_blob/<файл>): blob_override_file_valid — без
    basename-паттернов, только формат имени и существование."""
    blobs = []
    cdir = os.path.join(fake_dir, "custom_blob")
    if not os.path.isdir(cdir):
        return blobs
    for fname in sorted(os.listdir(cdir)):
        if os.path.isfile(os.path.join(cdir, fname)) and _custom_blob_base_ok(fname):
            blobs.append("custom_blob/" + fname)
    return blobs


def _scan_fake_blobs(fake_dir):
    """Сканирует директорию fake для tls_*.bin / custom_tls.bin (api_tls_blob_get)
    плюс «Свои блобы» (custom_blob/…)."""
    blobs = []
    if not os.path.isdir(fake_dir):
        return blobs
    for fname in sorted(os.listdir(fake_dir)):
        if fname.startswith("tls_") and fname.endswith(".bin"):
            blobs.append(fname)
        elif fname == "custom_tls.bin":
            blobs.append(fname)
    blobs.extend(_scan_custom_blobs(fake_dir))
    return blobs


def _scan_quic_blobs(fake_dir):
    """Кандидаты QUIC-блобов профиля 5 (api_quic_blobs_json, _lib.sh).

    Фильтр зеркалит blob_override_file_valid 5 / _tls_blob_list_files 5 CLI,
    плюс «Свои блобы» (custom_blob/…, без паттернов).
    """
    blobs = []
    if not os.path.isdir(fake_dir):
        return blobs
    for fname in sorted(os.listdir(fake_dir)):
        if not fname.endswith(".bin"):
            continue
        if fname.startswith(("quic_", "QUIC_", "fake_quic_", "discord_udp_",
                             "wg_initial_fake_", "stun")):
            blobs.append(fname)
    blobs.extend(_scan_custom_blobs(fake_dir))
    return blobs


def config_tls_blob_current(cfg_text):
    """Возвращает текущий blob-файл из --blob=maxru declaration (zapret2|zator)."""
    m = re.search(r"--blob=maxru:@/opt/(?:zapret2|zator)/files/fake/(\S+)", cfg_text)
    return m.group(1) if m else ""


# Режимы/SNI/размеры клонов — только TLS-профили (Z2R_MODE_PROFILES и др.).
BLOB_PROFILE_IDS = ("1", "2", "3", "4", "8")
# Переопределения блобов — включая профиль 5 QUIC (Z2R_BLOB_PROFILES).
BLOB_OVERRIDE_PROFILE_IDS = ("1", "2", "3", "4", "5", "8")

# Таблица блоков кастомных стратегий (custom_strategies_blocks() — lib/custom_strategies.sh).
CUSTOM_BLOCKS = [
    {"block": "tpl", "label": "TCP TLS (профили 1/2/3/8 — общий набор)", "profiles": "1 2 3 8", "transport": "tcp"},
    {"block": "p4", "label": "Discord TCP (профиль 4)", "profiles": "4", "transport": "tcp"},
    {"block": "p5", "label": "QUIC (профиль 5, UDP 443)", "profiles": "5", "transport": "udp"},
    {"block": "p6", "label": "Голосовой UDP (профиль 6)", "profiles": "6", "transport": "udp"},
    {"block": "p7", "label": "Игровой UDP (профиль 7)", "profiles": "7", "transport": "udp"},
]


def config_tls_blob_slot_file(cfg_text, profile):
    """Файл из декларации слота z2r_prof_N (blob_override_get, lib/orchestra_state.sh)."""
    m = re.search(
        r"--blob=z2r_prof_{0}:@/opt/(?:zapret2|zator)/files/fake/(\S+)".format(profile),
        cfg_text)
    return m.group(1) if m else ""


def _apply_tls_blob_slot(cfg_text, profile, blob):
    """tls_blob_profile_apply_file() — lib/actions.sh: переписывает путь слота."""
    return re.sub(
        r"--blob=z2r_prof_{0}:@/opt/(?:zapret2|zator)/files/fake/\S+".format(profile),
        "--blob=z2r_prof_{0}:@/opt/zator/files/fake/{1}".format(profile, blob),
        cfg_text)


def _apply_tls_blob_default(cfg_text):
    """Переход на встроенный блоб (api_tls_blob_set, value=fake_default_tls):
    в ссылках стратегий blob=maxru -> blob=fake_default_tls (кроме strategy=26).
    Декларация --blob=maxru:@... сохраняется для обратного переключения."""
    lines = []
    for line in cfg_text.splitlines():
        if ("--lua-desync=" in line and "blob=maxru" in line and
                "strategy=26" not in line):
            line = re.sub(r"(blob=)maxru", r"\1fake_default_tls", line)
        lines.append(line)
    return "\n".join(lines) + "\n"


def _apply_tls_blob(cfg_text, blob):
    """Применяет внешний blob-файл (api_tls_blob_set), возвращает новый текст.

    Как в реальном _lib.sh: fake_default_tls -> maxru в ссылках стратегий
    (кроме strategy=26), затем декларация заменяется целиком на канонический
    префикс /opt/zator/files/fake/ (path-agnostic матч старого корня).
    """
    lines = []
    for line in cfg_text.splitlines():
        if ("--lua-desync=" in line and "blob=fake_default_tls" in line and
                "strategy=26" not in line):
            line = re.sub(r"(blob=)fake_default_tls", r"\1maxru", line)
        lines.append(line)
    cfg_text = "\n".join(lines) + "\n"
    return re.sub(r"--blob=maxru:@/opt/(?:zapret2|zator)/files/fake/\S+",
                  "--blob=maxru:@/opt/zator/files/fake/" + blob, cfg_text)


# --- Порт функций для WireGuard-блоба (lib/actions.sh: menu_action_set_wg_blob
#     и menu_action_wg_repeats + webui/cgi-bin/_lib.sh: api_wg_blob_*) --------

def _scan_wg_blobs(fake_dir):
    """Сканирует директорию fake для wg_initial_fake_* (menu_action_set_wg_blob)
    плюс «Свои блобы» (custom_blob/…)."""
    blobs = []
    if not os.path.isdir(fake_dir):
        return blobs
    for fname in sorted(os.listdir(fake_dir)):
        if fname.startswith("wg_initial_fake_"):
            blobs.append(fname)
    blobs.extend(_scan_custom_blobs(fake_dir))
    return blobs


def config_wg_blob_current(cfg_text):
    """Возвращает текущий WG blob-файл из объявления --blob=fakewgblob:@... (zapret2|zator)."""
    m = re.search(r"--blob=fakewgblob:@/opt/(?:zapret2|zator)/files/fake/(\S+)", cfg_text)
    return m.group(1) if m else ""


def config_wg_repeats_current(cfg_text):
    """Возвращает текущее значение repeats из blob=fakewgblob:repeats=N."""
    m = re.search(r"blob=fakewgblob:repeats=([0-9]+)", cfg_text)
    return m.group(1) if m else ""


def _apply_wg_blob(cfg_text, blob):
    """Применяет новый WG blob-файл, возвращает новый текст конфига.

    Эквивалент sed из api_wg_blob_set: декларация заменяется целиком на
    канонический префикс /opt/zator/files/fake/ (path-agnostic матч старого корня).
    """
    return re.sub(r"--blob=fakewgblob:@/opt/(?:zapret2|zator)/files/fake/\S+",
                  lambda m: "--blob=fakewgblob:@/opt/zator/files/fake/" + blob, cfg_text)


def _apply_wg_repeats(cfg_text, repeats):
    """Применяет новое значение repeats, возвращает новый текст конфига.

    Эквивалент sed из menu_action_wg_repeats:
      s#(blob=fakewgblob:repeats=)[0-9]+#\\1<repeats>#g

    ВАЖНО: \\g<1> вместо \\1 — иначе '\\1'+'25'=='\\125' (восьмеричный escape).
    """
    return re.sub(r"(blob=fakewgblob:repeats=)[0-9]+",
                  r"\g<1>" + str(repeats), cfg_text)


def config_wg_state(cfg_text):
    """backup_smart_wg_state() — lib/actions.sh:1287 / _wg_state_get() — _lib.sh.

    Детектор состояния WireGuard в блоке #Z2R_WG_*:
    '1' = включено, '0' = выключено, '' = блока нет.
    """
    inblk = False
    for line in cfg_text.splitlines():
        if re.match(r"^\s*#Z2R_WG_BEGIN\s*$", line):
            inblk = True
            continue
        if re.match(r"^\s*#Z2R_WG_END\s*$", line):
            break
        if not inblk:
            continue
        if re.match(r"^\s*--skip\s+--filter-l7=wireguard\s*$", line):
            return "0"
        if "--filter-l7=wireguard" in line:
            return "1"
    return ""


def _apply_wg_state(cfg_text, want_on):
    """backup_smart_set_wireguard() — lib/actions.sh:1242 / _wg_state_set() — _lib.sh.

    Точечная замена в блоке #Z2R_WG_*: добавляет/убирает --skip перед
    --filter-l7=wireguard. Эквивалент sed:
      вкл: s/^[[:space:]]*--skip[[:space:]]+--filter-l7=wireguard/--filter-l7=wireguard/
      выкл: s/^[[:space:]]*--filter-l7=wireguard/--skip --filter-l7=wireguard/
    """
    lines = cfg_text.splitlines()
    result = []
    inblk = False
    for line in lines:
        if re.match(r"^\s*#Z2R_WG_BEGIN\s*$", line):
            inblk = True
        elif re.match(r"^\s*#Z2R_WG_END\s*$", line):
            inblk = False
        if inblk:
            if want_on:
                line = re.sub(r"^\s*--skip\s+--filter-l7=wireguard",
                              "--filter-l7=wireguard", line)
            else:
                line = re.sub(r"^\s*--filter-l7=wireguard",
                              "--skip --filter-l7=wireguard", line)
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


# ===========================================================================
# Fallback (безразборный режим) — порт из webui/cgi-bin/_lib.sh
# ===========================================================================

def _fallback_current_strategy(profile, cfg_text):
    """_fallback_current_strategy() — _lib.sh: Получить текущую стратегию для fallback-блока."""
    if profile == 9:
        begin, end = "#Z2R_FALLBACK_HTTP_BEGIN", "#Z2R_FALLBACK_HTTP_END"
    else:
        begin, end = "#Z2R_FALLBACK_BEGIN", "#Z2R_FALLBACK_END"
    inblk = False
    n = 0
    for line in cfg_text.splitlines():
        if re.match(r"^\s*" + re.escape(begin) + r"\s*$", line):
            inblk = True
            continue
        if re.match(r"^\s*" + re.escape(end) + r"\s*$", line):
            break
        if not inblk:
            continue
        if re.match(r"^--filter-tcp=", line):
            n += 1
            if re.match(r"^--skip\s", line):
                continue
            if "--hostlist-domains= --" in line or line.rstrip().endswith("--hostlist-domains="):
                return n
    return 0


def _fallback_set_strategy(profile, strategy, cfg_text):
    """_fallback_set_strategy() — _lib.sh: Установить стратегию для fallback-блока."""
    if profile == 9:
        begin, end = "#Z2R_FALLBACK_HTTP_BEGIN", "#Z2R_FALLBACK_HTTP_END"
    else:
        begin, end = "#Z2R_FALLBACK_BEGIN", "#Z2R_FALLBACK_END"
    lines = cfg_text.splitlines()
    result = []
    inblk = False
    count = 0
    changed = False
    for line in lines:
        if re.match(r"^\s*" + re.escape(begin) + r"\s*$", line):
            inblk = True
            result.append(line)
            continue
        if re.match(r"^\s*" + re.escape(end) + r"\s*$", line):
            inblk = False
            result.append(line)
            continue
        if inblk and re.match(r"^--filter-tcp=", line):
            count += 1
            # Убираем --skip если есть
            line = re.sub(r"^\s*--skip\s+", "", line)
            # Сбрасываем все строки на none.dom
            line = line.replace("--hostlist-domains= --", "--hostlist-domains=none.dom --")
            if line.rstrip().endswith("--hostlist-domains="):
                line = line.rstrip()[:-len("--hostlist-domains=")] + "--hostlist-domains=none.dom"
            # Если это целевая стратегия и target > 0 — активируем
            if strategy > 0 and count == strategy:
                line = line.replace("--hostlist-domains=none.dom --", "--hostlist-domains= --")
                if line.rstrip().endswith("--hostlist-domains=none.dom"):
                    line = line.rstrip()[:-len("--hostlist-domains=none.dom")] + "--hostlist-domains="
                changed = True
            # Если target == 0 — добавляем --skip ко всем строкам
            if strategy == 0:
                line = "--skip " + line
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


def _fallback_state(cfg_text):
    """_fallback_state() — _lib.sh: config_mode_text fallback (с guard авторотации)."""
    return config_mode_text("fallback", cfg_text)


def _fallback_set_state(cfg_text, want_on):
    """backup_smart_set_fallback() — lib/actions.sh: добавляет/убирает --skip
    в блоках #Z2R_FALLBACK* (no-op при включённой авторотации)."""
    if config_mode_text("auto_mode", cfg_text) == "включен":
        return cfg_text
    lines = cfg_text.splitlines()
    result = []
    inblk = False
    for line in lines:
        if re.match(r"^\s*#Z2R_FALLBACK(_HTTP)?_BEGIN\s*$", line):
            inblk = True
        elif re.match(r"^\s*#Z2R_FALLBACK(_HTTP)?_END\s*$", line):
            inblk = False
        if inblk:
            line = re.sub(r"^\s*--skip\s+", "", line)
            if not want_on and re.match(r"^--.*filter-tcp=", line):
                line = "--skip " + line
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


def _udp_games_set_skip(cfg_text, want_on):
    """_udp_games_set_skip() — локальная копия backup_smart_set_udp_games
    (lib/actions.sh:1264). Точечная замена в блоке «#Стратегии для игрового UDP»:
    добавляет/убирает --skip перед --filter-udp=1026. Диапазон до ближайшего --new.
    """
    lines = cfg_text.splitlines()
    result = []
    inblk = False
    for line in lines:
        if "#Стратегии для игрового UDP" in line:
            inblk = True
        elif inblk and re.match(r"^\s*--new\s*$", line):
            inblk = False

        if inblk:
            if want_on:
                line = re.sub(r"^--skip\s+--filter-udp=1026", "--filter-udp=1026", line)
            else:
                line = re.sub(r"^--filter-udp=1026", "--skip --filter-udp=1026", line)
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


def _dns_desync_set_skip(cfg_text, want_on):
    """backup_smart_set_dns_desync() — lib/actions.sh: добавляет/убирает --skip
    перед --filter-udp=53 в блоке #Z2R_DNS_* (профиль 10)."""
    lines = cfg_text.splitlines()
    result = []
    inblk = False
    for line in lines:
        if re.match(r"^\s*#Z2R_DNS_BEGIN\s*$", line):
            inblk = True
        elif re.match(r"^\s*#Z2R_DNS_END\s*$", line):
            inblk = False

        if inblk:
            if want_on:
                line = re.sub(r"^--skip\s+--filter-udp=53\s*$", "--filter-udp=53", line)
            else:
                line = re.sub(r"^--filter-udp=53\s*$", "--skip --filter-udp=53", line)
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


# ===========================================================================
# Порт сеттеров lib/actions.sh: RST guard, reasm, QUIC443, hostlist, авторотация
# ===========================================================================

def _apply_rst_guard(cfg_text, want_on):
    """backup_smart_set_rst_guard() — lib/actions.sh."""
    src, dst = ("circular_locked", "rst_guard_locked") if want_on else ("rst_guard_locked", "circular_locked")
    result = []
    in_fb = False
    for line in cfg_text.splitlines():
        if re.match(r"^\s*#Z2R_FALLBACK_BEGIN\s*$", line):
            in_fb = True
        elif re.match(r"^\s*#Z2R_FALLBACK_END\s*$", line):
            in_fb = False
        if in_fb:
            if want_on:
                if re.match(r"^--filter-tcp=443 --filter-l7=tls$", line):
                    line = "--filter-tcp=443"
                elif re.match(r"^--skip --filter-tcp=443 --filter-l7=tls$", line):
                    line = "--skip --filter-tcp=443"
                line = line.replace(
                    "--payload=tls_client_hello,http_req,http_reply,unknown,tls_server_hello",
                    "--payload=tls_client_hello,http_req,http_reply,unknown,tls_server_hello,empty")
            else:
                if re.match(r"^--filter-tcp=443$", line):
                    line = "--filter-tcp=443 --filter-l7=tls"
                elif re.match(r"^--skip --filter-tcp=443$", line):
                    line = "--skip --filter-tcp=443 --filter-l7=tls"
                line = line.replace(
                    "--payload=tls_client_hello,http_req,http_reply,unknown,tls_server_hello,empty",
                    "--payload=tls_client_hello,http_req,http_reply,unknown,tls_server_hello")
        for key in RST_GUARD_KEYS:
            line = line.replace("--lua-desync={0}:key={1}".format(src, key),
                                "--lua-desync={0}:key={1}".format(dst, key))
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


def _apply_reasm(cfg_text, want_on):
    """backup_smart_set_reasm() — lib/actions.sh: --reasm-disable после NFQWS2_OPT="."""
    lines = cfg_text.splitlines()
    if want_on:
        if any(re.match(r"^\s*--reasm-disable\s*$", l) for l in lines):
            return cfg_text
        result = []
        inserted = False
        for line in lines:
            result.append(line)
            if not inserted and re.match(r'^NFQWS2_OPT="', line):
                result.append("--reasm-disable")
                inserted = True
        return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")
    keep = [l for l in lines if not re.match(r"^\s*--reasm-disable\s*$", l)]
    if len(keep) == len(lines):
        return cfg_text
    return "\n".join(keep) + ("\n" if cfg_text.endswith("\n") else "")


def config_quic443_state(cfg_text):
    """backup_smart_quic443_state() — lib/actions.sh: '1'/'0'/'' (блока нет)."""
    inblk = False
    for line in cfg_text.splitlines():
        if re.match(r"^\s*#Z2R_QUIC443_BEGIN\s*$", line):
            inblk = True
            continue
        if re.match(r"^\s*#Z2R_QUIC443_END\s*$", line):
            break
        if not inblk:
            continue
        if re.match(r"^\s*--filter-udp=443\s*$", line):
            return "1"
        if re.match(r"^\s*--skip\s+--filter-udp=443\s*$", line):
            return "0"
    return ""


def config_quic443_state_text(cfg_text):
    """_quic443_state_text() — _lib.sh."""
    return {"1": "включены", "0": "выключены"}.get(config_quic443_state(cfg_text), "неизвестно")


def _apply_quic443(cfg_text, want_on):
    """backup_smart_set_quic443() — lib/actions.sh: --skip перед --filter-udp=443."""
    lines = cfg_text.splitlines()
    result = []
    inblk = False
    for line in lines:
        if re.match(r"^\s*#Z2R_QUIC443_BEGIN\s*$", line):
            inblk = True
        elif re.match(r"^\s*#Z2R_QUIC443_END\s*$", line):
            inblk = False
        if inblk:
            if want_on:
                line = re.sub(r"^\s*--skip\s+--filter-udp=443\s*$", "--filter-udp=443", line)
            else:
                line = re.sub(r"^\s*--filter-udp=443\s*$", "--skip --filter-udp=443", line)
        result.append(line)
    return "\n".join(result) + ("\n" if cfg_text.endswith("\n") else "")


def _apply_hostlist(cfg_text, want_auto):
    """backup_smart_set_hostlist() — lib/actions.sh: MODE_FILTER + <HOSTLIST>."""
    if want_auto:
        cfg_text = re.sub(r"^MODE_FILTER=hostlist", "MODE_FILTER=autohostlist", cfg_text, flags=re.M)
        cfg_text = re.sub(r"(--hostlist=/opt/(?:zapret2|zator)/extra_strats/TCP_RKN_list\.txt)",
                          r"\1 <HOSTLIST>", cfg_text)
    else:
        cfg_text = re.sub(r"^MODE_FILTER=autohostlist", "MODE_FILTER=hostlist", cfg_text, flags=re.M)
        cfg_text = re.sub(r"(--hostlist=/opt/(?:zapret2|zator)/extra_strats/TCP_RKN_list\.txt) <HOSTLIST>",
                          r"\1", cfg_text)
    return cfg_text


def _auto_pair_ids(cfg_text, mode="paired"):
    """config_auto_pair_ids() — lib/config.sh:62. None = невалидная раскладка."""
    lines = cfg_text.splitlines()
    for marker in ("#Z2R_AUTO_STANDARD_BEGIN", "#Z2R_AUTO_STANDARD_END",
                   "#Z2R_AUTO_BEGIN", "#Z2R_AUTO_END"):
        if lines.count(marker) != 1:
            return None
    result = []
    for m in re.finditer(r"^#Z2R_AUTO_STANDARD_(\w+)_BEGIN$", cfg_text, re.M):
        uid = m.group(1)
        if lines.count("#Z2R_AUTO_STANDARD_{0}_BEGIN".format(uid)) != 1:
            return None
        if lines.count("#Z2R_AUTO_STANDARD_{0}_END".format(uid)) != 1:
            return None
        if mode != "standard":
            ab = lines.count("#Z2R_AUTO_{0}_BEGIN".format(uid))
            ae = lines.count("#Z2R_AUTO_{0}_END".format(uid))
            if ab == 0 and ae == 0:
                continue
            if not (ab == 1 and ae == 1):
                return None
        result.append(uid)
    return result or None


def _auto_layout_valid(cfg_text):
    """config_auto_layout_valid() — lib/config.sh:88."""
    standard = _auto_pair_ids(cfg_text, "standard")
    auto = _auto_pair_ids(cfg_text)
    if standard is None or auto is None:
        return False
    if standard != ["1", "2", "3", "4", "8", "3S", "9"]:
        return False
    if auto != ["3", "4", "9"]:
        return False
    return len(re.findall(r"^#Z2R_AUTO_FALLBACK_WAS=[01]$", cfg_text, re.M)) == 1


def _set_auto_mode(cfg_text, enable):
    """config_set_auto_mode() — lib/actions.sh. None = не удалось применить."""
    if enable not in (0, 1) or not _auto_layout_valid(cfg_text):
        return None
    lines = cfg_text.splitlines()
    standard_ids = _auto_pair_ids(cfg_text, "standard")
    auto_ids = _auto_pair_ids(cfg_text)
    is_on = "#Z2R_AUTO_MODE=1" in lines
    is_off = "#Z2R_AUTO_MODE=0" in lines
    if (enable == 1 and is_on) or (enable == 0 and is_off):
        return cfg_text

    def block_sub(prefix, sub_fn):
        inblk = False
        for i, line in enumerate(lines):
            if line == "#{0}_BEGIN".format(prefix):
                inblk = True
                continue
            if line == "#{0}_END".format(prefix):
                inblk = False
                continue
            if inblk:
                lines[i] = sub_fn(line)

    def unskip(line):
        return re.sub(r"^--skip\s+", "", line)

    def skip_tcp(line):
        if re.match(r"^--.*filter-tcp=", line):
            return "--skip " + line
        return line

    if enable == 1:
        fallback_on = 1 if config_mode_text("fallback", cfg_text) == "включен" else 0
        lines = [re.sub(r"^#Z2R_AUTO_FALLBACK_WAS=[01]$",
                        "#Z2R_AUTO_FALLBACK_WAS={0}".format(fallback_on), l) for l in lines]
        for uid in auto_ids:
            block_sub("Z2R_AUTO_{0}".format(uid), unskip)
        for uid in standard_ids:
            block_sub("Z2R_AUTO_STANDARD_{0}".format(uid), lambda l: skip_tcp(unskip(l)))
        lines = [re.sub(r"^#Z2R_AUTO_MODE=0$", "#Z2R_AUTO_MODE=1", l) for l in lines]
    else:
        fallback_was_m = re.search(r"^#Z2R_AUTO_FALLBACK_WAS=([01])$", cfg_text, re.M)
        fallback_was = fallback_was_m.group(1) if fallback_was_m else "0"
        for uid in auto_ids:
            block_sub("Z2R_AUTO_{0}".format(uid), lambda l: skip_tcp(unskip(l)))
        for uid in standard_ids:
            def std_sub(line, uid=uid):
                line = unskip(line)
                if uid in ("8", "9") and fallback_was == "0":
                    line = skip_tcp(line)
                return line
            block_sub("Z2R_AUTO_STANDARD_{0}".format(uid), std_sub)
        lines = [re.sub(r"^#Z2R_AUTO_MODE=1$", "#Z2R_AUTO_MODE=0", l) for l in lines]
    return "\n".join(lines) + ("\n" if cfg_text.endswith("\n") else "")


# ===========================================================================
# Порт портов NFQWS2 (lib/actions.sh: ports_*)
# ===========================================================================

def ports_split(line, anchor):
    """ports_split() — lib/actions.sh: (user, base) по якорю 80/443."""
    user, base = [], []
    started = False
    for t in (line.split(",") if line else []):
        if not started and t == anchor:
            started = True
        if not started:
            if t:
                user.append(t)
        else:
            if t:
                base.append(t)
    if not started:
        return "", line or ""
    return ",".join(user), ",".join(base)


def ports_join(a, b):
    """ports_join() — lib/actions.sh."""
    if a and b:
        return a + "," + b
    return a or b


def ports_validate(token):
    """ports_validate() — lib/actions.sh: порт или диапазон 1-65535."""
    m = re.match(r"^(\d+)(?:-(\d+))?$", token)
    if not m:
        return False
    start = int(m.group(1))
    end = int(m.group(2)) if m.group(2) else start
    if start < 1 or end > 65535 or start > end:
        return False
    return True


def _ports_set_rkn_filter(cfg_text, user):
    """ports_set_rkn_filter() — lib/actions.sh: --filter-tcp блока RKN."""
    tcp_line = config_get_var(cfg_text, "NFQWS2_PORTS_TCP") or ""
    _user, base = ports_split(tcp_line, "80")
    rkn_ports = ports_join(user, base)
    lines = cfg_text.splitlines()
    inblk = False
    for i, line in enumerate(lines):
        m = re.match(r"^#(Z2R_AUTO_STANDARD_3|Z2R_AUTO_3)_(BEGIN|END)$", line)
        if m:
            inblk = m.group(2) == "BEGIN"
            continue
        if inblk:
            line = re.sub(r"^--filter-tcp=.*--filter-l7=tls\s*$",
                          "--filter-tcp={0} --filter-l7=tls".format(rkn_ports), line)
            line = re.sub(r"^--skip --filter-tcp=.*--filter-l7=tls\s*$",
                          "--skip --filter-tcp={0} --filter-l7=tls".format(rkn_ports), line)
            lines[i] = line
    return "\n".join(lines) + ("\n" if cfg_text.endswith("\n") else "")


def ports_apply_add(cfg_text, proto, raw):
    """ports_apply_add() — lib/actions.sh. Возвращает (cfg, added, skipped)."""
    var = "NFQWS2_PORTS_{0}".format(proto.upper())
    anchor = "80" if proto == "tcp" else "443"
    line = config_get_var(cfg_text, var) or ""
    user, base = ports_split(line, anchor)
    raw = re.sub(r"\s+", "", raw or "")
    added, skipped = [], []
    for tok in raw.split(","):
        if not tok:
            continue
        if not ports_validate(tok) or tok in line.split(",") or tok in user.split(","):
            skipped.append(tok)
            continue
        user = ports_join(user, tok)
        added.append(tok)
    if not added:
        return cfg_text, added, skipped
    cfg_text = config_set_var(cfg_text, var, ports_join(user, base))
    if proto == "tcp":
        cfg_text = _ports_set_rkn_filter(cfg_text, user)
    return cfg_text, added, skipped


def ports_apply_remove(cfg_text, proto, token):
    """ports_apply_remove() — lib/actions.sh. None = порта нет в пользовательских."""
    var = "NFQWS2_PORTS_{0}".format(proto.upper())
    anchor = "80" if proto == "tcp" else "443"
    line = config_get_var(cfg_text, var) or ""
    user, base = ports_split(line, anchor)
    if token not in user.split(","):
        return None
    new_user = ",".join([t for t in user.split(",") if t and t != token])
    cfg_text = config_set_var(cfg_text, var, ports_join(new_user, base))
    if proto == "tcp":
        cfg_text = _ports_set_rkn_filter(cfg_text, new_user)
    return cfg_text


# ===========================================================================
# Фейковое состояние роутера
# ===========================================================================

class FakeRouterState:
    """Всё фейковое состояние живёт в self.tmpdir. Потокобезопасно через лок."""

    def __init__(self, config_default_path, service_state, lock_state,
                 check_result, simulate_error, provider, fake_dir, repo_root=None,
                 delay=3.0, status_delay=0.0):
        self.tmpdir = tempfile.mkdtemp(prefix="z2r_fake_")
        self.lock = threading.Lock()

        # Директория с fake-файлами
        self.fake_dir = fake_dir

        # Фейковый config — копия config.default
        self.config_path = os.path.join(self.tmpdir, "config")
        shutil.copyfile(config_default_path, self.config_path)
        self.cfg_text = _read_text(self.config_path)

        # Фейковая orchestra-директория
        self.orch_dir = os.path.join(self.tmpdir, "orchestra")
        os.makedirs(self.orch_dir, exist_ok=True)
        self.lock_file = os.path.join(self.orch_dir, "locked.tsv")
        self.lock_manual_file = os.path.join(self.orch_dir, "locked.manual.tsv")
        self.blob_override_file = os.path.join(self.orch_dir, "blob_override.tsv")
        # per-profile TLS blob: profile -> имя (z2r_prof_N | fake_default_tls)
        self.blob_overrides = {}
        # режим фейков (mode_override.tsv): profile -> clone|classic (нет = classic)
        self.mode_overrides = {}
        # SNI клона (sni_override.tsv): profile -> домен ("" = дефолт)
        self.sni_overrides = {}
        # лимит клонов (clonesize.tsv): profile -> байты ("" = без ограничения)
        self.clone_sizes = {}
        self.blob_vers = {}
        for f in (self.lock_file, self.lock_manual_file):
            open(f, "w", encoding="utf-8").close()

        # Фейковый profile.lock
        self.profile_lock = os.path.join(self.tmpdir, "profile.lock")
        open(self.profile_lock, "w", encoding="utf-8").close()

        # Списки доменов: netrogat.txt (копируем из репо), TCP_Custom.txt,
        # TCP_RKN_domains_by_substring.txt и netrogat_substrings.txt (пустые —
        # как в свежем deploy). Пути имитируют layout /opt/zator
        # (см. netrogat_file/custom_rkn_file в lib/strategies.sh).
        self.lists_dir = os.path.join(self.tmpdir, "lists")
        self.extra_strats_dir = os.path.join(self.tmpdir, "extra_strats")
        os.makedirs(self.lists_dir, exist_ok=True)
        os.makedirs(self.extra_strats_dir, exist_ok=True)
        self.netrogat_file = os.path.join(self.lists_dir, "netrogat.txt")
        self.netrogat_substring_file = os.path.join(self.lists_dir, "netrogat_substrings.txt")
        self.custom_rkn_file = os.path.join(self.extra_strats_dir, "TCP_Custom.txt")
        self.rkn_substring_file = os.path.join(self.extra_strats_dir, "TCP_RKN_domains_by_substring.txt")
        src_netrogat = os.path.join(repo_root, "lists", "netrogat.txt") if repo_root else ""
        if repo_root and os.path.isfile(src_netrogat):
            shutil.copyfile(src_netrogat, self.netrogat_file)
        else:
            open(self.netrogat_file, "w", encoding="utf-8").close()
        for f in (self.netrogat_substring_file, self.custom_rkn_file, self.rkn_substring_file):
            open(f, "w", encoding="utf-8").close()

        # Динамические флаги
        self.nfqws2_running = (service_state == "running")
        self.check_result = check_result  # ok | fail | mixed
        self.simulate_error = set(simulate_error or [])
        self.provider = provider
        self.recommendations_status = "ready"
        # api_h3_curl_get (settings.cgi?setting=h3_curl): только чтение, установка в CLI.
        self.h3_curl = {"found": True, "path": "/opt/zator/tools/bin/curl-h3-i686", "arch": "i686"}
        # Кастомные стратегии (custom.cgi): одна демо-запись для dev-просмотра.
        self.custom_strategies = [
            {"id": 1, "block": "p5",
             "spec": "fake:blob=fakewgblob:ipfrag:ipfrag_pos_udp=8:ipfrag_disorder:repeats=3:out_range=-d10",
             "enabled": True, "comment": "авторский QUIC", "assigned": ""},
        ]
        # Пользовательские блобы (blobs.cgi): файлы + декларации --blob=.
        self.custom_blob_files = []
        self.custom_blobs = []
        # SNI-блок вкладки «Блобы и SNI» (blobs.cgi): пины sni_override,
        # назначения/политики пула, наборы sni_user (zator-наборы read-only).
        self.sni_pins = {"1": "", "2": "", "3": "", "4": "", "8": ""}
        self.sni_pools = {"1": "@google", "2": "@google", "3": "", "4": "", "8": ""}
        self.sni_custom = {"1": "", "2": "", "3": "", "4": "", "8": ""}
        self.sni_policy = {"1": "rr", "2": "rr", "3": "rr", "4": "rr", "8": "rr"}
        self.sni_user_sets = {}  # name -> [domains]
        self.supersweep_report = {
            "available": False, "state": "idle", "active": False, "source": "none",
            "started": 0, "updated": 0, "scope": "default", "phase": "",
            "completed": 0, "total": 0, "workers": [], "applied": [], "domains": [],
        }
        self.rst_guard_lua = True
        self.backups = []

        # Искусственные задержки (сек) на «медленных» операциях — чтобы
        # тестировать спиннеры/«Обновление...»/«Сохранение и проверка...».
        # zapret2 на реальном устройстве стартует не мгновенно, проверки тоже
        # занимают время. Меняются в рантайме через dev-API.
        self.delays = {
            "service": float(delay),
            "check": float(delay),
            "set-lock": float(delay),
            "clear-lock": float(delay),
            "status": float(status_delay),
            "provider": 0.5,
        }

        # Применяем стартовый сценарий локов
        self._apply_lock_state(lock_state)

    # --- внутреннее -------------------------------------------------------

    def _save_config(self):
        with open(self.config_path, "w", encoding="utf-8") as fh:
            fh.write(self.cfg_text)

    def _apply_restart(self, restart=True):
        """_service_apply_restart() — _lib.sh: рестарт только когда nfqws2 запущен."""
        if not restart or not self.nfqws2_running:
            return False
        time.sleep(self.delays.get("service", 0.0) or 0.0)
        return True

    def _apply_lock_state(self, lock_state):
        """Разбор --lock-state: 'none' | 'profile=strat,...' (strat: N|0|auto)."""
        if not lock_state or lock_state == "none":
            return
        for token in lock_state.split(","):
            token = token.strip()
            if not token:
                continue
            if "=" not in token:
                continue
            prof_s, strat = token.split("=", 1)
            prof_s, strat = prof_s.strip(), strat.strip()
            if not re.match(r"^[1-9][0-9]*$", prof_s):
                continue
            prof = int(prof_s)
            pl = proto_list(prof)
            if not pl:
                continue
            # Записываем как сохранённое состояние (profile.lock + locked.tsv)
            profile_state_set_and_apply(self, prof, pl, strat)

    # --- чтение для api_status -------------------------------------------

    def strategy_locks_status_text(self):
        """strategy_locks_status_text() — _lib.sh:139."""
        for f in (self.lock_file, self.lock_manual_file, self.profile_lock):
            if os.path.exists(f) and os.path.getsize(f) > 0:
                return "Есть"
        return "Нет"

    def client_scope_diagnostics(self):
        cfg = config_client_scope_state(self.cfg_text)
        rows = _read_lines(self.lock_file) + _read_lines(self.lock_manual_file)
        scoped = [line.split("\t") for line in rows
                  if len(line.split("\t")) >= 4 and re.match(r"^mark:[0-9]+$", line.split("\t")[0])]
        keys = {}
        for fields in scoped:
            key = tuple(fields[:3])
            keys.setdefault(key, set()).add(fields[3])
        conflicts = sum(1 for strategies in keys.values() if len(strategies) > 1)
        if not cfg["enabled"]:
            if cfg["CLIENT_SCOPE_ENABLE"] != "1":
                reason = "disabled"
            elif not cfg["CLIENT_SCOPE_MARK_MASK"]:
                reason = "missing-mask"
            else:
                reason = "mask-conflict" if cfg.get("mask_conflict") else "invalid-mask"
        else:
            reason = "no-scoped-lock"
        return {
            "mode": "mark" if cfg["enabled"] else "disabled",
            "mask": config_scope_number(cfg["CLIENT_SCOPE_MARK_MASK"]),
            "shift": config_scope_number(cfg["CLIENT_SCOPE_MARK_SHIFT"]),
            "max_scope": config_scope_number(cfg["CLIENT_SCOPE_MARK_MAX"]),
            "scoped_lock_count": len(scoped),
            "conflicts": conflicts,
            "last_seen_scope": "unavailable",
            "fallback_reason": reason,
        }

    def profile_json(self, pid, label, desc, scope="default"):
        proto = profile_proto(pid)
        is_fallback = pid in FALLBACK_PROFILES
        is_udp_games = (pid == UDP_GAMES_PROFILE)
        is_dns_desync = (pid == DNS_DESYNC_PROFILE)
        # current_lock читаем из profile.lock + orchestra-lock — как реальный
        # profile_json. Для 8/9 orchestra-lock живёт в locked.manual.tsv
        # (profile_config_orch_set); config-блок не
        # хранит выбор стратегии (его делает runtime circular_locked:key=N).
        orch_file = self.lock_manual_file if is_fallback else self.lock_file
        if scope == "default":
            # Preserve profile.lock precedence for the legacy/default view.
            current = profile_state_get(self.profile_lock, orch_file, pid, proto)
        else:
            current = orch_scoped_effective(orch_file, scope, pid, proto)
        lock_source = orch_scoped_source(orch_file, scope, pid, proto)
        fallback_enabled = (_fallback_state(self.cfg_text) == "включен") if is_fallback else None
        udp_games_enabled = (config_mode_text("udp_games", self.cfg_text) == "Включен") if is_udp_games else None
        dns_desync_enabled = (config_mode_text("dns_desync", self.cfg_text) == "Включен") if is_dns_desync else None
        maxstrat = config_profile_max_strategy(pid, self.cfg_text)
        result = {
            "profile": pid,
            "label": label,
            "description": desc,
            "current_lock": current,
            "scope": scope,
            "lock_source": lock_source,
            "max_strategy": maxstrat,
        }
        if is_fallback:
            result["is_fallback"] = True
            result["fallback_enabled"] = fallback_enabled
        if is_udp_games:
            result["is_udp_games"] = True
            result["udp_games_enabled"] = udp_games_enabled
        if is_dns_desync:
            result["is_dns_desync"] = True
            result["dns_desync_enabled"] = dns_desync_enabled
        return result

    def all_profiles_json(self, scope="default"):
        return [self.profile_json(p, l, d, scope) for (p, l, d) in PROFILES]

    def build_status(self, scope="default"):
        wg_raw = config_wg_state(self.cfg_text)
        if wg_raw == "1":
            wg_state = "включено"
        elif wg_raw == "0":
            wg_state = "выключено"
        else:
            wg_state = "недоступно"
        return {
            "zapret2_running": bool(self.nfqws2_running),
            "strategy_locks_status": self.strategy_locks_status_text(),
            "hostlist_mode": config_mode_text("hostlist", self.cfg_text),
            "fwtype": config_mode_text("fwtype", self.cfg_text),
            "flowoffload": config_mode_text("flowoffload", self.cfg_text),
            "tls_blob_mode": config_mode_text("tls_blob_menu", self.cfg_text),
            "wireguard": wg_state,
            "auto_mode": config_mode_text("auto_mode", self.cfg_text),
            "rst_guard": config_mode_text("rst_guard", self.cfg_text),
            "reasm": config_mode_text("reasm_disable", self.cfg_text),
            "quic443": config_quic443_state_text(self.cfg_text),
            "provider": self.provider,
            "client_scope": self.client_scope_diagnostics(),
            "profiles": self.all_profiles_json(scope),
        }

    # --- генерация результатов проверок ----------------------------------

    def _pair(self, idx):
        """tls12/tls13 по режиму check_result (random — случайно на каждый запрос)."""
        if self.check_result == "random":
            return (1 if random.random() < 0.7 else 0,
                    1 if random.random() < 0.7 else 0)
        if self.check_result == "ok":
            return 1, 1
        if self.check_result == "fail":
            return 0, 0
        # mixed: чередуем, чтобы в UI были и OK, и FAIL
        return (idx % 2), (1 - idx % 2)

    def _domains_check(self, domain):
        return {"results": [self._check_item(domain, "https://{0}/".format(domain), 0)]}

    def _version_detail(self, ok, ver, fam=""):
        if ver == "1.2":
            why = "важно для ТВ и т.п."
        else:
            why = "важно в основном для всего современного"
        ip = "2001:db8::1" if fam else "203.0.113.1"
        label = "{0} (IPv6)".format(ver) if fam else ver
        if ok:
            return {
                "code": 200,
                "proto": "HTTP/2",
                "time": "0.8",
                "ip": ip,
                "state": "ok",
                "text": "Есть ответ по TLS {0} ({1}): HTTP/2 200 за 0.8 с".format(label, why),
            }
        text = ("Нет ответа по TLS {0} ({1}) Таймаут 5сек. "
                "Проверьте доступность вручную. Возможно ошибка теста.").format(label, why)
        return {"code": 0, "proto": "-", "time": "-", "ip": "-",
                "state": "timeout", "text": text}

    def _download_detail(self):
        return {
            "code": 206,
            "size": 65536,
            "time": "1.2",
            "state": "ok",
            "text": "Данные: получено 65536 байт за 1.2 с (код 206)",
        }

    def _download_zero_detail(self):
        return {
            "code": 200,
            "size": 0,
            "time": "0.5",
            "state": "zero",
            "text": ("Данные: 0 байт — TLS работает, но тело ответа не приходит. "
                     "Проверьте доступность вручную. Возможно ошибка теста."),
        }

    def _download_cut_detail(self):
        return {
            "code": 200,
            "size": 4300,
            "time": "12.0",
            "state": "cut",
            "text": ("Данные оборвались: получено 4300 байт и поток остановился. "
                     "Проверьте доступность вручную. Возможно ошибка теста."),
        }

    def _check_item(self, label, target, idx):
        t12, t13 = self._pair(idx)
        d12 = self._version_detail(t12, "1.2")
        d13 = self._version_detail(t13, "1.3")
        download = None
        if t12 or t13:
            download = self._download_detail()
            if self.check_result == "random":
                r = random.random()
                if r < 0.15:
                    download = self._download_zero_detail()
                elif r < 0.25:
                    download = self._download_cut_detail()
        if not t12 and not t13:
            verdict = "fail"
            text = ("Нет ответа: нет ответа от сервера (таймаут). "
                    "Стратегия, скорее всего, не работает. "
                    "Проверьте доступность вручную. Возможно ошибка теста.")
        elif download is not None and download["state"] == "zero":
            verdict = "fail"
            text = ("TLS работает, но данные не приходят — страница не скачивается. "
                    "Проверьте доступность вручную. Возможно ошибка теста.")
        elif download is not None and download["state"] == "cut":
            verdict = "fail"
            text = ("TLS работает, но поток данных срезается после {0} байт — "
                    "похоже на блокировку по содержимому. "
                    "Проверьте доступность вручную. Возможно ошибка теста.").format(download["size"])
        elif t13:
            verdict = "ok"
            text = "Сайт доступен: TLS работает, данные идут."
        else:
            verdict = "warn"
            text = ("Сайт отвечает только по TLS 1.2 — TLS 1.3 недоступен, "
                    "современные браузеры могут не открыться. Проверьте вручную.")
        v6 = {
            "tls12": t12,
            "tls13": t13,
            "verdict": verdict,
            "text": text,
            "tls12_detail": self._version_detail(t12, "1.2", fam="IPv6"),
            "tls13_detail": self._version_detail(t13, "1.3", fam="IPv6"),
            "download": download,
        }
        return {
            "label": label,
            "target": target,
            "tls12": t12,
            "tls13": t13,
            "verdict": verdict,
            "text": text,
            "tls12_detail": d12,
            "tls13_detail": d13,
            "download": download,
            "v6": v6,
        }

    def build_check(self):
        results = []
        for i, (label, target) in enumerate(CHECK_TARGETS):
            if target is None:
                target = "https://{0}/".format(YT_CLUSTER_FALLBACK)
            results.append(self._check_item(label, target, i))
        return {"results": results}

    def profile_check_json(self, profile):
        """profile_check_json() — _lib.sh:180."""
        pid = int(profile)
        if pid in (5, 6):
            return {"results": [], "message": UDP_CHECK_MESSAGE}
        if pid == DNS_DESYNC_PROFILE:
            return {"results": [self._dns_check_item()]}
        targets = PROFILE_CHECK.get(pid, [])
        if not targets:
            return {"results": []}
        results = []
        for i, (label, target) in enumerate(targets):
            if target is None:
                target = "https://{0}/".format(YT_CLUSTER_FALLBACK)
            results.append(self._check_item(label, target, i))
        return {"results": results}

    def _dns_check_item(self):
        """check_one_dns_json() — _lib.sh."""
        res = dns_check_series()
        state = res.split("|")[0]
        return {
            "label": "DNS антиспуф",
            "target": "nslookup {0} @ {1}".format(DNS_CHECK_DOMAIN, DNS_CHECK_SERVER),
            "verdict": state,
            "text": dns_series_text(res),
        }

    # --- TLS blob -----------------------------------------------------------

    def build_tls_blob_settings(self):
        """api_tls_blob_get() — _lib.sh."""
        current_blob = config_tls_blob_current(self.cfg_text)
        current_mode = config_tls_blob_mode_value(self.cfg_text)
        available_blobs = _scan_fake_blobs(self.fake_dir)
        return {
            "current_mode": current_mode,
            "current_blob": current_blob,
            "available_blobs": available_blobs,
            "quic_blobs": _scan_quic_blobs(self.fake_dir),
            "profile_blobs": self.build_tls_blob_profile_blobs(),
            "profile_modes": self.build_fake_mode_modes(),
            "profile_snis": self.build_fake_mode_snis(),
            "profile_sizes": self.build_clone_size_sizes(),
            "profile_vers": self.build_blob_vers(),
        }

    def build_tls_blob_profile_blobs(self):
        """blob_override_get() — profile_blobs для GET-ответов ("" = глобальный)."""
        out = {}
        for p in BLOB_OVERRIDE_PROFILE_IDS:
            name = self.blob_overrides.get(p, "")
            if name.startswith("z2r_prof_"):
                out[p] = config_tls_blob_slot_file(self.cfg_text, p) or name
            else:
                out[p] = name
        return out

    def build_fake_mode_modes(self):
        """mode_override_get() — profile_modes для GET-ответов (нет строки = classic)."""
        return {p: self.mode_overrides.get(p, "classic") for p in BLOB_PROFILE_IDS}

    def build_fake_mode_snis(self):
        """sni_override_get() — profile_snis для GET-ответов ("" = дефолт www.google.com)."""
        return {p: self.sni_overrides.get(p, "") for p in BLOB_PROFILE_IDS}

    def build_clone_size_sizes(self):
        """clone_size_get() — profile_sizes для GET-ответов ("" = без ограничения)."""
        return {p: self.clone_sizes.get(p, "") for p in BLOB_PROFILE_IDS}

    def build_blob_vers(self):
        return {p: self.blob_vers.get(p, "") for p in BLOB_PROFILE_IDS}

    def apply_tls_blob_ver(self, profile, value):
        if profile == "all":
            if value in ("", "global"):
                self.blob_vers = {}
            elif value in ("01", "02", "03", "alt", "orig"):
                for p in BLOB_PROFILE_IDS:
                    self.blob_vers[p] = value
            else:
                raise ValueError("Некорректная версия: 01|02|03|alt|orig")
            return {"ok": True, "restarted": True, "restart_required": True}
        if profile not in BLOB_PROFILE_IDS:
            raise ValueError("Некорректный профиль: {0}".format(profile))
        if value in ("", "global"):
            self.blob_vers.pop(profile, None)
            return {"ok": True, "restarted": True, "restart_required": True}
        if value not in ("01", "02", "03", "alt", "orig"):
            raise ValueError("Некорректная версия: 01|02|03|alt|orig")
        self.blob_vers[profile] = value
        return {"ok": True, "restarted": True, "restart_required": True}

    def apply_clone_size(self, profile, value):
        """api_clone_size_set() — _lib.sh. Рестарта нет: рантайм-переключение."""
        if profile not in BLOB_PROFILE_IDS:
            raise ValueError("Некорректный профиль: {0}".format(profile))
        if value in ("", "global"):
            self.clone_sizes.pop(profile, None)
            return {"ok": True, "restarted": False, "restart_required": False}
        if not re.match(r"^[0-9]+$", str(value)) or not 64 <= int(value) <= 1200:
            raise ValueError("Некорректный размер: целое число 64..1200")
        self.clone_sizes[profile] = str(int(value))
        return {"ok": True, "restarted": False, "restart_required": False}

    def apply_fake_mode(self, profile, value):
        """api_fake_mode_set() — _lib.sh. Рестарта нет: рантайм-переключение."""
        if profile not in BLOB_PROFILE_IDS:
            raise ValueError("Некорректный профиль: {0}".format(profile))
        if value == "classic":
            self.mode_overrides.pop(profile, None)
            return {"ok": True, "restarted": False, "restart_required": False}
        if value == "clone":
            self.mode_overrides[profile] = "clone"
            return {"ok": True, "restarted": False, "restart_required": False}
        raise ValueError("Некорректное значение режима: {0}".format(value))

    def apply_tls_blob_profile(self, profile, value):
        """api_tls_blob_profile_set() — _lib.sh. Профиль 5 — QUIC: UDP-блобы."""
        if profile not in BLOB_OVERRIDE_PROFILE_IDS:
            raise ValueError("Некорректный профиль: {0}".format(profile))
        if value in ("", "global"):
            self.blob_overrides.pop(profile, None)
            return {"ok": True, "restarted": False, "restart_required": False}
        if value == "fake_default_tls":
            if profile == "5":
                raise ValueError("fake_default_tls неприменим к QUIC-профилю (только TLS-профили)")
            self.blob_overrides[profile] = value
            return {"ok": True, "restarted": False, "restart_required": False}
        if value.startswith("custom_blob/"):
            # «Свои блобы»: basename-паттерны не применяются (как в
            # blob_override_file_valid / api_tls_blob_profile_set)
            if not _custom_blob_base_ok(value.split("/", 1)[1]):
                raise ValueError("Некорректное значение блоба: {0}".format(value))
        elif profile == "5":
            # Кандидаты QUIC: тот же фильтр, что blob_override_file_valid 5.
            if not (value.endswith(".bin") and value.startswith(
                    ("quic_", "QUIC_", "fake_quic_", "discord_udp_", "wg_initial_fake_", "stun"))):
                raise ValueError("Некорректное значение блоба: {0}".format(value))
        elif not (value.startswith("tls_") and value.endswith(".bin")) and value != "custom_tls.bin":
            raise ValueError("Некорректное значение блоба: {0}".format(value))
        if not os.path.isfile(os.path.join(self.fake_dir, value)):
            raise ValueError("Файл блоба не существует: {0}".format(value))
        slot = "z2r_prof_{0}".format(profile)
        if not re.search(r"--blob={0}:@/opt/(zapret2|zator)/files/fake/".format(slot), self.cfg_text):
            raise ValueError(
                "Декларация --blob={0} не найдена в конфиге (примените новый config.default)".format(slot))
        self.cfg_text = _apply_tls_blob_slot(self.cfg_text, profile, value)
        self._save_config()
        self.blob_overrides[profile] = slot
        return {"ok": True, "restarted": self._apply_restart(), "restart_required": True}

    def apply_tls_blob(self, blob):
        """api_tls_blob_set() — _lib.sh."""
        if blob == "fake_default_tls":
            self.cfg_text = _apply_tls_blob_default(self.cfg_text)
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart()}
        if blob.startswith("custom_blob/"):
            # «Свои блобы»: без basename-паттернов (как в api_tls_blob_set)
            if not _custom_blob_base_ok(blob.split("/", 1)[1]):
                raise ValueError("Некорректное значение блоба: {0}".format(blob))
        elif not (blob.startswith("tls_") and blob.endswith(".bin")) and blob != "custom_tls.bin":
            raise ValueError("Некорректное значение блоба: {0}".format(blob))
        if not os.path.isfile(os.path.join(self.fake_dir, blob)):
            raise ValueError("Файл блоба не существует: {0}".format(blob))
        if not re.search(r"--blob=maxru:@/opt/(zapret2|zator)/files/fake/", self.cfg_text):
            raise ValueError("Строка --blob=maxru не найдена в конфиге")
        self.cfg_text = _apply_tls_blob(self.cfg_text, blob)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart()}

    # --- WireGuard blob / repeats -----------------------------------------

    def build_wg_blob_settings(self):
        """api_wg_blob_get() — _lib.sh."""
        current_blob = config_wg_blob_current(self.cfg_text)
        current_repeats = config_wg_repeats_current(self.cfg_text)
        available_blobs = _scan_wg_blobs(self.fake_dir)
        return {
            "current_blob": current_blob,
            "current_repeats": current_repeats,
            "available_blobs": available_blobs,
        }

    def apply_wg_blob(self, blob, restart=True):
        """api_wg_blob_set() — _lib.sh."""
        # Валидация: wg_initial_fake_* либо «Свой блоб» custom_blob/<файл>
        if blob.startswith("custom_blob/"):
            if not _custom_blob_base_ok(blob.split("/", 1)[1]):
                raise ValueError("Некорректное значение блоба")
        elif not blob.startswith("wg_initial_fake_"):
            raise ValueError("Некорректное значение блоба")
        if not os.path.isfile(os.path.join(self.fake_dir, blob)):
            raise ValueError("Файл блоба не существует")
        if not re.search(r"--blob=fakewgblob:@/opt/(?:zapret2|zator)/files/fake/", self.cfg_text):
            raise ValueError("Стратегия WireGuard не найдена в конфиге (нет --blob=fakewgblob:@...)")
        self.cfg_text = _apply_wg_blob(self.cfg_text, blob)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart(restart)}

    def apply_wg_repeats(self, repeats, restart=True):
        """api_wg_repeats_set() — _lib.sh."""
        # Валидация: целое число 2..99 (как в menu_action_wg_repeats)
        if not re.match(r"^[0-9]+$", str(repeats)):
            raise ValueError("Некорректное значение repeats")
        val = int(repeats)
        if val < 2 or val > 99:
            raise ValueError("Значение repeats должно быть от 2 до 99")
        if "blob=fakewgblob:repeats=" not in self.cfg_text:
            raise ValueError("Стратегия WireGuard не найдена в конфиге (нет blob=fakewgblob:repeats=)")
        self.cfg_text = _apply_wg_repeats(self.cfg_text, val)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart(restart)}

    def build_wg_state_settings(self):
        """api_wg_state_get() — _lib.sh.

        Состояние определяется по наличию --skip перед --filter-l7=wireguard
        в блоке #Z2R_WG_* — единый источник правды с CLI (backup_smart_wg_state).
        """
        state = config_wg_state(self.cfg_text)
        return {
            "state": state,
            "enabled": state == "1",
        }

    def apply_wg_state(self, enabled, restart=True):
        """api_wg_state_set() — _lib.sh.

        Повторяет menu_action_toggle_wireguard_fake (lib/actions.sh:340):
        точечно добавляет/убирает --skip перед --filter-l7=wireguard в блоке
        #Z2R_WG_* (backup_smart_set_wireguard).
        """
        want_on = enabled in (1, "1", True)
        if config_wg_state(self.cfg_text) == "":
            raise ValueError("Стратегия WireGuard не найдена в конфиге (нет блока #Z2R_WG_*)")
        self.cfg_text = _apply_wg_state(self.cfg_text, want_on)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart(restart)}

    # --- Fallback (безразборный режим) ------------------------------------

    def build_fallback_settings(self):
        """api_fallback_get() — _lib.sh.

        Стратегии TLS (8) и HTTP (9) читаются из profile.lock + locked.manual.tsv
        (profile_state_display), а не из config-блоков: источник правды для
        fallback — orchestra-lock, который читает runtime circular_locked.
        """
        state = _fallback_state(self.cfg_text)
        tls_strat = profile_state_get(self.profile_lock, self.lock_manual_file, 8, "tls")
        http_strat = profile_state_get(self.profile_lock, self.lock_manual_file, 9, "http")
        tls_max = config_profile_max_strategy(8, self.cfg_text)
        http_max = config_profile_max_strategy(9, self.cfg_text)
        return {
            "state": state,
            "tls_strategy": tls_strat,
            "http_strategy": http_strat,
            "tls_max": tls_max,
            "http_max": http_max,
        }

    def apply_fallback_state(self, enabled):
        """api_fallback_state_set() — _lib.sh (guard авторотации + общий сеттер)."""
        want_on = enabled in (1, "1", True)
        if config_mode_text("auto_mode", self.cfg_text) == "включен":
            raise ConflictError("Безразборный режим недоступен при включённой авторотации TCP/HTTP. "
                                "Сначала выключите авторотацию.")
        self.cfg_text = _fallback_set_state(self.cfg_text, want_on)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart()}

    def build_udp_games_settings(self):
        """api_udp_games_get() — _lib.sh.

        Состояние определяется через config_mode_text udp_games (наличие
        1026-65531 в NFQWS2_PORTS_UDP) — единый источник правды с CLI.
        """
        state = config_mode_text("udp_games", self.cfg_text)
        ports = config_get_var(self.cfg_text, "NFQWS2_PORTS_UDP") or ""
        return {
            "state": state,
            "enabled": state == "Включен",
            "ports": ports,
        }

    def apply_udp_games_state(self, enabled):
        """api_udp_games_set() — _lib.sh.

        Повторяет menu_action_toggle_udp_range (lib/actions.sh:175):
        меняет ОБА механизма — NFQWS2_PORTS_UDP (добавление/удаление
        1026-65531) и --skip в блоке игрового UDP (_udp_games_set_skip).
        """
        want_on = enabled in (1, "1", True)
        current_ports = config_get_var(self.cfg_text, "NFQWS2_PORTS_UDP") or ""
        if want_on:
            new_ports = csv_add_tokens(current_ports or "443", "1026-65531")
            self.cfg_text = config_set_var(self.cfg_text, "NFQWS2_PORTS_UDP", new_ports)
            self.cfg_text = _udp_games_set_skip(self.cfg_text, True)
        else:
            new_ports = csv_remove_tokens(current_ports, "1026-65531") or "443"
            self.cfg_text = config_set_var(self.cfg_text, "NFQWS2_PORTS_UDP", new_ports)
            self.cfg_text = _udp_games_set_skip(self.cfg_text, False)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart()}

    def apply_fallback_strategy(self, profile, strategy):
        """api_fallback_strategy_set() — _lib.sh.

        Фиксация стратегии fallback (8/9) — через orchestra-lock
        (profile_state_set_and_apply → profile.lock + locked.manual.tsv), единый
        механизм с set-lock.cgi. Runtime-выбор делает circular_locked:key=N.
        """
        profile = int(profile)
        if profile not in (8, 9):
            raise ValueError("Некорректный профиль")
        if not re.match(r"^[0-9]+$", str(strategy)):
            raise ValueError("Некорректная стратегия")
        strat = int(strategy)
        max_strat = config_profile_max_strategy(profile, self.cfg_text)
        if strat != 0 and strat > max_strat:
            raise ValueError("Стратегия вне диапазона (макс: {0})".format(max_strat))
        pl = proto_list(profile)
        if not pl:
            raise ValueError("Не удалось определить протокол профиля")
        if not profile_state_set_and_apply(self, profile, pl, str(strat)):
            raise ValueError("Не удалось сохранить стратегию")
        return {"ok": True}

    # --- Режимы (авторотация, hostlist, RST guard, reasm, QUIC443) -------

    def build_mode_settings(self, setting):
        """api_*_get() — _lib.sh."""
        if setting == "client_scope":
            return config_client_scope_state(self.cfg_text)
        if setting == "auto_mode":
            s = config_mode_text("auto_mode", self.cfg_text)
            return {"state": s, "enabled": s == "включен"}
        if setting == "hostlist":
            s = config_mode_text("hostlist", self.cfg_text)
            return {"state": s, "auto": s == "авто"}
        if setting == "rst_guard":
            s = config_mode_text("rst_guard", self.cfg_text)
            return {"state": s, "enabled": s == "включен", "lua_available": bool(self.rst_guard_lua)}
        if setting == "reasm":
            s = config_mode_text("reasm_disable", self.cfg_text)
            return {"state": s, "enabled": s == "включено"}
        if setting == "quic443":
            return {"state": config_quic443_state_text(self.cfg_text),
                    "enabled": config_quic443_state(self.cfg_text) == "1"}
        if setting == "dns_desync":
            s = config_mode_text("dns_desync", self.cfg_text)
            return {"state": s, "enabled": s == "Включен"}
        raise ValueError("Неизвестная настройка")

    def build_wssize_ramp_settings(self):
        try:
            scale = int(config_get_var(self.cfg_text, "Z2R_WSSIZE_RAMP_SCALE") or "1")
        except ValueError:
            scale = 1
        return {
            "enabled": config_get_var(self.cfg_text, "Z2R_WSSIZE_RAMP_ENABLE") == "1",
            "mode": config_get_var(self.cfg_text, "Z2R_WSSIZE_RAMP_MODE") or "full",
            "probe": config_get_var(self.cfg_text, "Z2R_WSSIZE_RAMP_PROBE") or "data",
            "scale": scale if 0 <= scale <= 14 else 1,
            "googlevideo_ips": 0,
            "googlevideo_local_collection": "unsupported",
        }

    def apply_wssize_ramp(self, enabled, mode, scale, probe="data"):
        if enabled not in ("0", "1"):
            raise ValueError("Некорректный флаг включения")
        if mode not in ("full", "lite", "wssize_not"):
            raise ValueError("Некорректный режим wssize_ramp")
        if probe not in ("data", "any"):
            raise ValueError("Probe должен быть data или any")
        if not re.match(r"^[0-9]+$", scale) or int(scale) > 14:
            raise ValueError("Scale должен быть целым числом от 0 до 14")
        if enabled == "1" and "--lua-desync=wssize_ramp" not in self.cfg_text:
            raise ValueError("Профиль wssize_ramp отсутствует в config")
        for name, value in (("Z2R_WSSIZE_RAMP_ENABLE", enabled),
                            ("Z2R_WSSIZE_RAMP_MODE", mode),
                            ("Z2R_WSSIZE_RAMP_PROBE", probe),
                            ("Z2R_WSSIZE_RAMP_SCALE", scale)):
            self.cfg_text = config_set_var(self.cfg_text, name, value)
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart(), **self.build_wssize_ramp_settings()}

    def apply_client_scope(self, params):
        """Apply client scope values; invalid masks are a safe disabled no-op."""
        for name in ("CLIENT_SCOPE_ENABLE", "CLIENT_SCOPE_MARK_MASK",
                     "CLIENT_SCOPE_MARK_SHIFT", "CLIENT_SCOPE_MARK_MAX"):
            key = name.lower()
            if key in params:
                self.cfg_text = config_set_var(self.cfg_text, name, params[key])
        state = config_client_scope_state(self.cfg_text)
        if not state["valid"]:
            self.cfg_text = config_set_var(self.cfg_text, "CLIENT_SCOPE_ENABLE", "0")
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart(),
                **config_client_scope_state(self.cfg_text)}

    def apply_mode_setting(self, setting, value):
        """api_*_set() — _lib.sh: переиспользуют сеттеры lib/actions.sh."""
        if value not in ("0", "1"):
            raise ValueError("Некорректное значение: {0}".format(value))
        want_on = value == "1"

        if setting == "auto_mode":
            if want_on and _fallback_state(self.cfg_text) == "включен":
                raise ConflictError("Авторотация недоступна при включённом безразборном режиме. "
                                    "Сначала выключите безразборный режим.")
            if not _auto_layout_valid(self.cfg_text):
                raise ValueError("В config не найдены маркеры авторежима. "
                                 "Обновите конфиг через CLI (пункт 5 главного меню).")
            new = _set_auto_mode(self.cfg_text, int(value))
            if new is None:
                raise ValueError("Не удалось переключить авторотацию")
            self.cfg_text = new
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart(),
                    "state": config_mode_text("auto_mode", self.cfg_text)}

        if setting == "hostlist":
            self.cfg_text = _apply_hostlist(self.cfg_text, want_on)
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart(),
                    "state": config_mode_text("hostlist", self.cfg_text)}

        if setting == "rst_guard":
            if want_on and not self.rst_guard_lua:
                raise ValueError("Файл rst-guard.lua отсутствует на устройстве. "
                                 "Включите защиту один раз через CLI (пункт 18).")
            self.cfg_text = _apply_rst_guard(self.cfg_text, want_on)
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart(),
                    "state": config_mode_text("rst_guard", self.cfg_text)}

        if setting == "reasm":
            self.cfg_text = _apply_reasm(self.cfg_text, want_on)
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart(),
                    "state": config_mode_text("reasm_disable", self.cfg_text)}

        if setting == "quic443":
            if not config_quic443_state(self.cfg_text):
                raise ValueError("Блок QUIC (UDP443) не найден в конфиге. "
                                 "Обновите конфиг через CLI (пункт 5 главного меню).")
            self.cfg_text = _apply_quic443(self.cfg_text, want_on)
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart(),
                    "state": config_quic443_state_text(self.cfg_text)}

        if setting == "dns_desync":
            # api_dns_desync_set() — _lib.sh: как menu_action_toggle_dns_desync
            # (lib/actions.sh), меняет ОБА механизма — --skip в блоке #Z2R_DNS_*
            # и порт 53 в NFQWS2_PORTS_UDP.
            if config_mode_text("dns_desync", self.cfg_text) == "Неизвестно":
                raise ValueError("Блок DNS (UDP:53) не найден в конфиге. "
                                 "Обновите конфиг через CLI (пункт 5 главного меню).")
            ports = config_get_var(self.cfg_text, "NFQWS2_PORTS_UDP") or ""
            if want_on:
                new_ports = csv_add_tokens(ports, "53")
            else:
                new_ports = csv_remove_tokens(ports, "53") or "443"
            self.cfg_text = config_set_var(self.cfg_text, "NFQWS2_PORTS_UDP", new_ports)
            self.cfg_text = _dns_desync_set_skip(self.cfg_text, want_on)
            self._save_config()
            return {"ok": True, "restarted": self._apply_restart(),
                    "state": config_mode_text("dns_desync", self.cfg_text)}

        raise ValueError("Неизвестная настройка")

    # --- Порты NFQWS2 ------------------------------------------------------

    def build_ports_settings(self):
        """api_ports_get() — _lib.sh."""
        def proto_json(proto):
            line = config_get_var(self.cfg_text, "NFQWS2_PORTS_{0}".format(proto.upper())) or ""
            user, base = ports_split(line, "80" if proto == "tcp" else "443")
            return {"full": line, "user": [t for t in user.split(",") if t], "base": base}
        return {"tcp": proto_json("tcp"), "udp": proto_json("udp")}

    def apply_ports_add(self, proto, value):
        """api_ports_add() — _lib.sh."""
        if proto not in ("tcp", "udp"):
            raise ValueError("Некорректный протокол: {0}".format(proto))
        self.cfg_text, added, skipped = ports_apply_add(self.cfg_text, proto, value or "")
        self._save_config()
        if not added:
            raise ValueError("Ничего не добавлено (некорректные значения или дубликаты): {0}".format(",".join(skipped)))
        return {"ok": True, "added": ",".join(added), "skipped": ",".join(skipped),
                "restarted": self._apply_restart()}

    def apply_ports_remove(self, proto, value):
        """api_ports_remove() — _lib.sh."""
        if proto not in ("tcp", "udp"):
            raise ValueError("Некорректный протокол: {0}".format(proto))
        if proto == "udp" and value == "1026-65531":
            raise ValueError("Диапазон 1026-65531 управляется переключателем игрового UDP "
                             "на вкладке Настройки")
        new = ports_apply_remove(self.cfg_text, proto, value or "")
        if new is None:
            raise ValueError("Порт не найден среди добавленных: {0}".format(value))
        self.cfg_text = new
        self._save_config()
        return {"ok": True, "restarted": self._apply_restart()}

    # --- Провайдер ----------------------------------------------------------

    def build_recommendations(self):
        """Детерминированная симуляция UI; никаких запросов к живой статистике."""
        status = self.recommendations_status
        samples = 6 if status == "insufficient" else 24 if status in ("ready", "stale") else 0
        profiles = {}
        for profile in range(1, 5):
            top = [{"strategy": strategy, "success_pct": pct, "samples": count, "mode": mode}
                   for strategy, pct, count, mode in ((7, 92, 12, "clone"), (3, 80, 10, "classic"), (12, 75, 8, "mixed"))]
            profiles[str(profile)] = {
                "samples": samples, "top": top if status in ("ready", "stale") else [],
                "clone_recommended": status in ("ready", "stale") and profile in (1, 4),
                "classic_pct": 60 if samples >= 10 else None,
                "clone_pct": 90 if samples >= 10 else None,
            }
        return {"provider": self.provider + " · симуляция dev", "samples": samples,
                "minimum": 10, "generated_at": int(time.time()) - (86400 if status == "stale" else 0),
                "status": status, "profiles": profiles}

    def build_provider_settings(self):
        """api_provider_get() — _lib.sh."""
        return {"provider": self.provider}

    def apply_provider_set(self, name, city):
        """api_provider_set() — _lib.sh: provider_set_manual."""
        name = (name or "").replace("\n", "").replace("|", "")
        city = (city or "").replace("\n", "").replace("|", "")
        if not name.strip():
            raise ValueError("Укажите название провайдера")
        self.provider = "{0} - {1}".format(name, city) if city.strip() else name
        return {"ok": True, "provider": self.provider}

    def apply_provider_redetect(self):
        """api_provider_redetect() — _lib.sh: provider_force_redetect (эмуляция ASN-детекта)."""
        self.provider = "Ufanet - Podolsk"
        return {"ok": True, "provider": self.provider}

    # --- Бэкапы --------------------------------------------------------------

    def build_backups_list(self):
        """api_backups_list() — _lib.sh."""
        return {"items": list(self.backups)}

    def apply_backup_create(self):
        """api_backups_create() — _lib.sh: backup_create_core (эмуляция архива)."""
        name = "z2r_backup_{0}.tar".format(time.strftime("%Y%m%d_%H%M%S"))
        self.backups.insert(0, {
            "name": name,
            "size": 16384 + 512 * len(self.backups),
            "date": time.strftime("%Y-%m-%d %H:%M:%S"),
        })
        return {"ok": True, "name": name}

    def apply_backup_delete(self, name):
        """api_backups_delete() — _lib.sh: backup_delete_core."""
        for i, item in enumerate(self.backups):
            if item["name"] == name:
                del self.backups[i]
                return {"ok": True, "name": name}
        return None

    def apply_backup_import(self, orig, size):
        """api_backups_upload() — _lib.sh: backup_import_core (эмуляция архива)."""
        names = [b["name"] for b in self.backups]
        if re.match(r"^z2r_backup_\d{8}_\d{6}\.tar$", orig) and orig not in names:
            name = orig
        else:
            ts = time.strftime("%Y%m%d_%H%M%S")
            name = "z2r_backup_{0}.tar".format(ts)
            n = 0
            while name in names:
                n += 1
                name = "z2r_backup_{0}_{1}.tar".format(ts, n)
        self.backups.insert(0, {
            "name": name,
            "size": size,
            "date": time.strftime("%Y-%m-%d %H:%M:%S"),
        })
        return {"ok": True, "name": name}

    # --- Управление доменами ----------------------------------------------
    # Порт webui/cgi-bin/_lib.sh: api_domains_list / api_domains_action.
    # Эмулирует четыре списка (см. lib/strategies.sh):
    #   netrogat.txt, netrogat_substrings.txt, TCP_Custom.txt (+ locked.tsv
    #   стратегий), TCP_RKN_domains_by_substring.txt.

    def _domains_resolve(self, name):
        """Маппинг имени списка -> (path, kind, title, description). ValueError если неизвестно."""
        if name == "netrogat":
            return (self.netrogat_file, "domain",
                    "Исключения (netrogat.txt)",
                    "Домены, исключаемые из обработки zapret2 (--hostlist-exclude).")
        if name == "custom_rkn":
            return (self.custom_rkn_file, "domain",
                    "TCP_Custom (RKN-домены)",
                    "Кастомные домены под RKN-стратегию. Для каждого можно зафиксировать номер стратегии.")
        if name == "substring":
            return (self.rkn_substring_file, "substring",
                    "Подстроки (TCP_RKN_domains_by_substring)",
                    "Подстроки имени домена для RKN. Без нормализации — как есть.\n"
                    "Добавьте часть имени домена, и все домены с таким текстом будут обрабатываться стратегией РКН.\n"
                    "Например, если добавить cdn, стратегия РКН будет применяться к:\n"
                    "cdn-1.mysite.com, mycdn.com и другим доменам, в названии которых есть cdn.\n"
                    "Примеры корректного ввода: cdn, media, static, assets")
        if name == "netrogat_substring":
            return (self.netrogat_substring_file, "substring",
                    "Подстроки исключений (netrogat_substrings)",
                    "Подстроки-исключения (netrogat_substrings.txt). Без нормализации — как есть.\n"
                    "Добавьте часть имени домена, и все домены с таким текстом будут исключены из обработки —\n"
                    "аналог netrogat.txt, но по части имени.\n"
                    "Например, если добавить bank, исключены будут sber-bank.ru, banki.ru\n"
                    "и другие домены, в названии которых есть bank.")
        raise ValueError("Неизвестный список")

    def build_domains_list(self, name):
        """api_domains_list() — _lib.sh."""
        path, kind, title, desc = self._domains_resolve(name)
        is_custom_rkn = (name == "custom_rkn")
        if is_custom_rkn:
            # Самолечение из _lib.sh: домены из лока, пропавшие из списка,
            # возвращаются перед чтением.
            existing = set(_read_lines(path))
            for domain in orch_locked_domain_names(self.lock_file):
                if domain in existing:
                    continue
                with open(path, "a", encoding="utf-8") as fh:
                    fh.write(domain + "\n")
                existing.add(domain)
            max_strat = config_profile_max_strategy(3, self.cfg_text)
            if not isinstance(max_strat, int) or max_strat <= 0:
                max_strat = 19
        else:
            max_strat = 0

        items = []
        for line in _read_lines(path):
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if is_custom_rkn:
                raw = orch_locked_read(self.lock_file, line, "tls", "0")
                strat = int(raw) if re.match(r"^[0-9]+$", str(raw)) else 0
                items.append({"value": line, "strategy": strat})
            else:
                items.append({"value": line})

        return {
            "list": name,
            "title": title,
            "description": desc,
            "kind": kind,
            "is_custom_rkn": is_custom_rkn,
            "max_strategy": max_strat,
            "items": items,
        }

    def _domain_list_add(self, path, domain):
        """_domain_list_add() — _lib.sh (с дедупликацией grep -Fixq)."""
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if not os.path.exists(path):
            open(path, "w", encoding="utf-8").close()
        existing = set(_read_lines(path))
        if domain in existing:
            return False  # дубликат
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(domain + "\n")
        return True

    def _domain_list_remove(self, path, domain):
        """_domain_list_remove() — _lib.sh (grep -Fxv → tmp → mv)."""
        if not os.path.exists(path):
            return
        keep = [ln for ln in _read_lines(path) if ln != domain]
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            for ln in keep:
                fh.write(ln + "\n")
        os.replace(tmp, path)

    def _custom_rkn_remove_domain(self, domain):
        """_custom_rkn_remove_domain() — _lib.sh: удалить домен + чистка locked.tsv (tls/http/udp)."""
        self._domain_list_remove(self.custom_rkn_file, domain)
        orch_locked_clear(self.lock_file, domain, "tls")
        orch_locked_clear(self.lock_file, domain, "http")
        orch_locked_clear(self.lock_file, domain, "udp")

    def _domain_list_rename(self, path, old, new):
        """domain_list_rename() — lib/strategies.sh: замена строки на месте
        (позиция сохраняется). True если запись найдена."""
        lines = _read_lines(path)
        if old not in lines:
            return False
        with open(path, "w", encoding="utf-8") as fh:
            for ln in lines:
                fh.write((new if ln == old else ln) + "\n")
        return True

    # --- Кастомные стратегии пользователя (custom.cgi) ------------------------

    def build_custom_list(self, block=""):
        """api_custom_list() — _lib.sh: таблица блоков + записи (фильтр блока)."""
        rows = [s for s in self.custom_strategies if not block or s["block"] == block]
        return {
            "blocks": [dict(b) for b in CUSTOM_BLOCKS],
            "strategies": [dict(s) for s in rows],
        }

    @staticmethod
    def _custom_block_info(block):
        for b in CUSTOM_BLOCKS:
            if b["block"] == block:
                return b
        raise ValueError("Некорректный блок: {0}".format(block))

    @staticmethod
    def _custom_normalize(spec):
        """custom_strategies_normalize() — срезает --lua-desync= и хвост :strategy=N.
        Строки SUMMARY blockcheck2 / команды nfqws2: берётся только часть после
        «: nfqws2», прочие --токены демона (--blob/--payload/--lua-init) вырезаются."""
        spec = spec.strip()
        if ": nfqws2 " in spec:
            spec = spec.split(": nfqws2 ", 1)[1]
        elif spec.startswith("nfqws2 "):
            spec = spec[len("nfqws2 "):]
        spec = " ".join(t for t in spec.split()
                        if t.startswith("--lua-desync="))
        spec = spec.strip()
        if spec.startswith("--lua-desync="):
            spec = spec[len("--lua-desync="):]
        groups = [g.strip() for g in re.split(r" --lua-desync=", spec)]
        out = []
        for g in groups:
            g = re.sub(r"(:strategy=\d+)+$", "", g)
            if not g or "strategy=" in g:
                raise ValueError("«strategy=» допустим только в конце групп")
            out.append(g)
        if not out:
            raise ValueError("Пустая стратегия")
        return " --lua-desync=".join(out)

    def _custom_find(self, id_str):
        if not re.match(r"^[0-9]+$", str(id_str)):
            raise ValueError("Некорректный ID")
        for s in self.custom_strategies:
            if s["id"] == int(id_str):
                return s
        raise ValueError("Нет записи {0}".format(id_str))

    def apply_custom_action(self, action, params):
        """api_custom_action() — _lib.sh. ValueError → 400 в handler."""
        block = params.get("block", "")

        if action == "add" or action == "edit":
            self._custom_block_info(block)
            spec = self._custom_normalize(params.get("value", ""))
            comment = params.get("comment", "").replace("\t", " ")[:64]
            if action == "add":
                new_id = max((s["id"] for s in self.custom_strategies), default=0) + 1
                self.custom_strategies.append({"id": new_id, "block": block, "spec": spec,
                                               "enabled": True, "comment": comment, "assigned": ""})
                return {"ok": True, "id": new_id, "apply_required": True}
            row = self._custom_find(params.get("id", ""))
            row["block"] = block
            row["spec"] = spec
            row["comment"] = comment
            row["assigned"] = ""
            return {"ok": True, "apply_required": True}

        if action == "enable":
            row = self._custom_find(params.get("id", ""))
            if params.get("value", "") not in ("0", "1"):
                raise ValueError("enabled = 0 или 1")
            row["enabled"] = params["value"] == "1"
            return {"ok": True, "apply_required": True}

        if action == "delete":
            row = self._custom_find(params.get("id", ""))
            self.custom_strategies.remove(row)
            for i, s in enumerate(self.custom_strategies, start=1):
                s["id"] = i
            return {"ok": True, "apply_required": True}

        if action == "import":
            self._custom_block_info(block)
            added, dups, skipped, errors = 0, 0, 0, []
            seen = set()
            existing = {s["spec"] for s in self.custom_strategies if s["block"] == block}
            for i, line in enumerate(params.get("text", "").splitlines()):
                line = line.strip()
                if not line or line.startswith("#"):
                    skipped += 1
                    continue
                if i >= 256:
                    skipped += 1
                    continue
                try:
                    spec = self._custom_normalize(line)
                except ValueError as e:
                    errors.append({"line": line, "reason": str(e)})
                    skipped += 1
                    continue
                if spec in seen or spec in existing:
                    dups += 1
                    continue
                seen.add(spec)
                new_id = max((s["id"] for s in self.custom_strategies), default=0) + 1
                self.custom_strategies.append({"id": new_id, "block": block, "spec": spec,
                                               "enabled": True, "comment": "импорт", "assigned": ""})
                added += 1
            return {"ok": True, "added": added, "dups": dups, "skipped": skipped,
                    "errors": errors, "apply_required": True}

        if action == "apply":
            num = 0
            for s in self.custom_strategies:
                if s["enabled"]:
                    num += 1
                    s["assigned"] = str(100 + num)
            return {"ok": True, "restarted": self._apply_restart(), "restart_required": True}

        raise ValueError("Неизвестное действие: {0}".format(action))

    def apply_domains_action(self, name, action, domain, strategy, new_domain=""):
        """api_domains_action() — _lib.sh. ValueError → 400 в handler."""
        path, kind, _title, _desc = self._domains_resolve(name)

        if name in ("custom_rkn", "substring") and action in ("add", "import"):
            if config_mode_text("hostlist", self.cfg_text) == "авто":
                raise ConflictError("Автосбор списков включён: домены RKN zapret2 определяет автоматически. "
                                    "Выключите автосбор в настройках, чтобы пополнять список вручную.")

        if action == "add":
            if not domain:
                raise ValueError("Не указан домен")
            if kind == "domain":
                norm = z2r_normalize_domain(domain)
                if norm is None:
                    raise ValueError("Некорректный домен: {0}".format(domain))
            else:
                norm = domain.strip()
                if not norm:
                    raise ValueError("Пустая подстрока")
            added = self._domain_list_add(path, norm)
            resp = {"ok": True, "duplicate": not added}
            if name == "custom_rkn":
                resp["check"] = self._domains_check(norm)
            return resp

        if action == "remove":
            if not domain:
                raise ValueError("Не указан домен")
            if name == "custom_rkn":
                self._custom_rkn_remove_domain(domain)
            else:
                self._domain_list_remove(path, domain)
            return {"ok": True}

        if action == "rename":
            if not domain:
                raise ValueError("Не указан домен")
            if kind == "domain":
                norm = z2r_normalize_domain(new_domain or "")
                if norm is None:
                    raise ValueError("Некорректный домен: {0}".format(new_domain))
            else:
                norm = (new_domain or "").strip()
                if not norm:
                    raise ValueError("Пустая подстрока")
            if norm == domain:
                return {"ok": True, "domain": norm}
            if norm in set(_read_lines(path)):
                raise ConflictError("Запись {0} уже есть в списке".format(norm))
            if not self._domain_list_rename(path, domain, norm):
                raise ValueError("Записи нет в списке")
            if name == "custom_rkn":
                orch_locked_rename(self.lock_file, domain, norm)
            return {"ok": True, "domain": norm}

        if action == "import":
            if not domain:
                raise ValueError("Пустой импорт")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if not os.path.exists(path):
                open(path, "w", encoding="utf-8").close()
            existing = set(_read_lines(path))
            added = duplicates = skipped = 0
            for raw_line in domain.split("\n"):
                line = raw_line.strip()
                if not line or line.startswith("#"):
                    skipped += 1
                    continue
                if kind == "domain":
                    norm = z2r_normalize_domain(line)
                    if norm is None:
                        skipped += 1
                        continue
                else:
                    norm = line
                if norm in existing:
                    duplicates += 1
                    continue
                with open(path, "a", encoding="utf-8") as fh:
                    fh.write(norm + "\n")
                existing.add(norm)
                added += 1
            return {"ok": True, "added": added, "duplicates": duplicates, "skipped": skipped}

        if action == "clear":
            cleared = 0
            if name == "custom_rkn":
                for line in _read_lines(path):
                    if not line.strip() or line.lstrip().startswith("#"):
                        continue
                    orch_locked_clear(self.lock_file, line, "tls")
                    orch_locked_clear(self.lock_file, line, "http")
                    orch_locked_clear(self.lock_file, line, "udp")
                    cleared += 1
            open(path, "w", encoding="utf-8").close()
            return {"ok": True, "cleared": cleared}

        if action == "set_strategy":
            if name != "custom_rkn":
                raise ValueError("Стратегия применяется только к TCP_Custom")
            if not domain:
                raise ValueError("Не указан домен")
            existing = set(_read_lines(path))
            if domain not in existing:
                raise ValueError("Домена нет в списке")
            if not re.match(r"^[0-9]+$", str(strategy)):
                raise ValueError("Некорректная стратегия")
            strat = int(strategy)
            max_strat = config_profile_max_strategy(3, self.cfg_text)
            if not isinstance(max_strat, int) or max_strat <= 0:
                max_strat = 19
            if strat < 1 or strat > max_strat:
                raise ValueError("Стратегия вне диапазона (1..{0})".format(max_strat))
            orch_locked_set(self.lock_file, domain, "tls", strat)
            return {"ok": True, "strategy": strat, "check": self._domains_check(domain)}

        if action == "clear_strategy":
            if name != "custom_rkn":
                raise ValueError("Стратегия применяется только к TCP_Custom")
            if not domain:
                raise ValueError("Не указан домен")
            orch_locked_clear(self.lock_file, domain, "tls")
            return {"ok": True}

        if action == "check":
            if name != "custom_rkn":
                raise ValueError("Проверка применяется только к TCP_Custom")
            if not domain:
                raise ValueError("Не указан домен")
            return {"ok": True, "check": self._domains_check(domain)}

        raise ValueError("Неизвестное действие: {0}".format(action))

    # --- dev-снимок -------------------------------------------------------

    def dev_snapshot(self):
        locks = {}
        for pid, _, _ in PROFILES:
            proto = profile_proto(pid)
            orch_file = self.lock_manual_file if pid in FALLBACK_PROFILES else self.lock_file
            locks[str(pid)] = profile_state_get(self.profile_lock, orch_file, pid, proto)
        return {
            "nfqws2_running": bool(self.nfqws2_running),
            "check_result": self.check_result,
            "recommendations_status": self.recommendations_status,
            "simulate_error": sorted(self.simulate_error),
            "provider": self.provider,
            "rst_guard_lua": bool(self.rst_guard_lua),
            "locks": locks,
            "wireguard": config_wg_state(self.cfg_text),
            "auto_mode": config_mode_text("auto_mode", self.cfg_text),
            "fallback": config_mode_text("fallback", self.cfg_text),
            "backups": len(self.backups),
            "delays": dict(self.delays),
            "tmpdir": self.tmpdir,
            "config_path": self.config_path,
            "orch_dir": self.orch_dir,
        }


# ===========================================================================
# HTTP-обработчик
# ===========================================================================

# (status_code, reason) для send_error — соответствуют CGI Status-строкам
_HTTP_STATUS = {
    200: (200, "OK"),
    400: (400, "Bad Request"),
    409: (409, "Conflict"),
    500: (500, "Internal Server Error"),
}


class ConflictError(ValueError):
    """Конфликт состояния (409): например, fallback при включённой авторотации."""


class FakeRouterHandler(BaseHTTPRequestHandler):
    server_version = "z2r-fake-router/1.0"
    protocol_version = "HTTP/1.1"

    # --- helpers ----------------------------------------------------------

    @property
    def state(self):
        return self.server.router_state

    def _log(self, msg):
        print("[fake-router] {0}".format(msg), flush=True)

    def _sleep_for(self, category):
        """Искусственная задержка операции (симуляция медленного роутера).

        Вызывается ВНЕ state.lock, чтобы не блокировать параллельные запросы
        (например, одновременный опрос /status во время долгого service start).
        """
        d = self.state.delays.get(category, 0.0)
        if d and d > 0:
            time.sleep(d)

    @staticmethod
    def _valid_scope(scope):
        """Match the CGI scope validator for every scope-aware endpoint."""
        return scope == "default" or bool(re.match(r"^mark:[0-9]+$", scope))

    def _send_json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        reason = _HTTP_STATUS.get(code, (code, ""))[1]
        self.send_response(code, reason)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_error_json(self, code, message):
        self._send_json({"error": message}, code)

    def _read_params(self, body_raw=None):
        """parse_params() — _lib.sh:58: query (GET) или тело (POST).

        Тело POST уже прочитано в do_POST и передаётся через body_raw, чтобы
        не читать rfile повторно (повторный read блокируется до таймаута).
        """
        parsed = urlparse(self.path)
        params = {k: v[-1] for k, v in parse_qs(parsed.query, keep_blank_values=True).items()}
        if body_raw is not None:
            raw = body_raw.decode("utf-8", "replace")
            for k, v in parse_qs(raw, keep_blank_values=True).items():
                params[k] = v[-1]
        return parsed, params

    def _serve_static(self, relpath):
        """Отдаёт реальные файлы из webui/ как есть."""
        webui_root = self.server.webui_root
        # Нормализуем путь и не даём выйти за пределы webui/
        safe = os.path.normpath(os.path.join(webui_root, relpath))
        if not safe.startswith(os.path.abspath(webui_root)):
            self._send_json({"error": "forbidden"}, 403)
            return
        if not os.path.isfile(safe):
            self._send_json({"error": "not found: {0}".format(relpath)}, 404)
            return
        ext = os.path.splitext(safe)[1].lower()
        ctype = {
            ".html": "text/html; charset=utf-8",
            ".js": "application/javascript; charset=utf-8",
            ".css": "text/css; charset=utf-8",
            ".json": "application/json; charset=utf-8",
            ".svg": "image/svg+xml",
            ".png": "image/png",
            ".ico": "image/x-icon",
        }.get(ext, "application/octet-stream")
        with open(safe, "rb") as fh:
            body = fh.read()
        self.send_response(200, "OK")
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    # --- маршрутизация CGI ------------------------------------------------

    def _dispatch_cgi(self, endpoint, body_raw=None):
        """Общий диспетчер для /cgi-bin/*.cgi. endpoint: status|set-lock|..."""
        parsed, params = self._read_params(body_raw)
        with self.state.lock:
            snapshot = self.state.dev_snapshot()
            running = snapshot["nfqws2_running"]
            locks = snapshot["locks"]

        # --simulate-error: эндпоинт падает 500
        if endpoint in self.state.simulate_error:
            self._log("{0} {1} -> 500 (simulate-error)".format(
                self.command, parsed.path))
            self._send_error_json(500, "Симуляция ошибки эндпоинта '{0}'".format(endpoint))
            return

        if endpoint == "blobs":
            self._handle_blobs(parsed, params, body_raw)
            return

        if endpoint == "scopes":
            requested_scope = params.get("scope", "default") or "default"
            if not self._valid_scope(requested_scope):
                self._send_error_json(400, "Некорректный scope")
                return
            self._send_json(self._build_scopes())
            return

        if endpoint == "state":
            # api_state() из _lib.sh: агрегат для начальной инициализации webui
            self._sleep_for("status")
            requested_scope = params.get("scope", "default") or "default"
            if not self._valid_scope(requested_scope):
                self._send_error_json(400, "Некорректный scope")
                return
            self._log("GET {0} | state aggregate".format(parsed.path))
            with self.state.lock:
                self._send_json({
                    "status": self.state.build_status(requested_scope),
                    "version": {
                        "zapret2_version": "v1.0.5.1-reasm-fix",
                        "zator_version": "deploy-20260901-1200",
                        "zator_date": "2026-09-01 12:00",
                        "webui_version": "deploy-20260901-1200",
                        "webui_date": "2026-09-01 12:00",
                        "tracking": "latest",
                        "update_available": False,
                        "latest_release": "1.4",
                        "latest_zator_date": "",
                        "latest_webui_date": "",
                        "config_date": "2026-09-01 12:00:37 UTC",
                        "config_default_date": "2026-09-05 08:00:00 UTC",
                        "config_update_pending": True,
                    },
                    "scopes": self._build_scopes(),
                    "tls_blob": self.state.build_tls_blob_settings(),
                    "wg_blob": self.state.build_wg_blob_settings(),
                    "wg_state": self.state.build_wg_state_settings(),
                    "fallback": self.state.build_fallback_settings(),
                    "udp_games": self.state.build_udp_games_settings(),
                    "wssize_ramp": self.state.build_wssize_ramp_settings(),
                    "auto_mode": self.state.build_mode_settings("auto_mode"),
                    "hostlist": self.state.build_mode_settings("hostlist"),
                    "rst_guard": self.state.build_mode_settings("rst_guard"),
                    "reasm": self.state.build_mode_settings("reasm"),
                    "quic443": self.state.build_mode_settings("quic443"),
                    "dns_desync": self.state.build_mode_settings("dns_desync"),
                    "ports": self.state.build_ports_settings(),
                    "provider": self.state.build_provider_settings(),
                    "backups": self.state.build_backups_list(),
                })
            return

        if endpoint == "status":
            self._sleep_for("status")
            requested_scope = params.get("scope", "default") or "default"
            if not self._valid_scope(requested_scope):
                self._send_error_json(400, "Некорректный scope")
                return
            self._log("GET {0} | nfqws2={1} locks={2}".format(
                parsed.path, running, locks))
            with self.state.lock:
                payload = self.state.build_status(requested_scope)
                self._send_json(payload)
            return

        if endpoint == "check":
            self._sleep_for("check")
            profile = params.get("profile", "")
            if re.match(r"^[1-9][0-9]*$", profile):
                self._log("{0} {1} | profile check profile={2} check_result={3}".format(
                    self.command, parsed.path, profile, self.state.check_result))
                with self.state.lock:
                    self._send_json(self.state.profile_check_json(int(profile)))
                return
            self._log("{0} {1} | check_result={2}".format(
                self.command, parsed.path, self.state.check_result))
            with self.state.lock:
                self._send_json(self.state.build_check())
            return

        if endpoint == "service":
            self._handle_service(params, parsed)
            return

        if endpoint == "set-lock":
            self._handle_set_lock(params, parsed)
            return

        if endpoint == "clear-lock":
            self._handle_clear_lock(params, parsed)
            return

        if endpoint == "settings":
            self._handle_settings(params, parsed)
            return

        if endpoint == "domains":
            self._handle_domains(params, parsed)
            return

        if endpoint == "custom":
            self._handle_custom(params, parsed)
            return

        if endpoint == "backups":
            self._handle_backups(params, parsed, body_raw)
            return

        self._send_error_json(404, "Неизвестный эндпоинт: {0}".format(endpoint))

    # --- обработчики эндпоинтов ------------------------------------------

    def _build_scopes(self):
        """Сборка payload эндпоинта scopes (общая для scopes и state)."""
        scopes = {"default"}
        for line in (_read_lines(self.state.lock_file) +
                     _read_lines(self.state.lock_manual_file)):
            fields = line.split("\t")
            if fields and re.match(r"^mark:[0-9]+$", fields[0]): scopes.add(fields[0])
        diagnostics = self.state.client_scope_diagnostics()
        reason = diagnostics.get("fallback_reason", "")
        warning = ""
        if reason == "missing-mask":
            warning = "Client scope включён, но firewall mapping не задан."
        elif reason == "mask-conflict":
            warning = "Маска client scope пересекается со служебной mark-маской; включён безопасный fallback."
        elif reason == "invalid-mask":
            warning = "Маска client scope некорректна; включён безопасный fallback."
        return {"enabled": diagnostics.get("mode") == "mark",
                "warning": warning,
                "scopes": sorted(scopes),
                "diagnostics": diagnostics}

    def _handle_service(self, params, parsed):
        # api_service() — _lib.sh:244
        action = params.get("action", "")
        if action not in ("start", "stop", "restart"):
            self._log("{0} {1} | action='{2}' -> 400".format(
                self.command, parsed.path, action))
            self._send_error_json(400, ERR_BAD_ACTION)
            return
        # zapret2 стартует/останавливается не мгновенно — задержка вне блокировки
        self._sleep_for("service")
        with self.state.lock:
            # Эмулируем init-скрипт: меняем состояние nfqws2
            if action == "start":
                self.state.nfqws2_running = True
            elif action == "stop":
                self.state.nfqws2_running = False
            elif action == "restart":
                self.state.nfqws2_running = True
            self._log("{0} {1} | action={2} -> nfqws2={3}".format(
                self.command, parsed.path, action, self.state.nfqws2_running))
            self._send_json({"ok": True})

    def _handle_set_lock(self, params, parsed):
        # api_set_lock() — _lib.sh:214
        profile = params.get("profile", "")
        strategy = params.get("strategy", "")
        if not re.match(r"^[1-9][0-9]*$", profile):
            self._send_error_json(400, ERR_BAD_PROFILE)
            return
        if not re.match(r"^[0-9]+$", strategy):
            self._send_error_json(400, ERR_BAD_STRATEGY)
            return
        scope = params.get("scope", "default") or "default"
        if not self._valid_scope(scope):
            self._send_error_json(400, "Некорректный scope")
            return
        if int(profile) in AUTO_MODE_GATED_PROFILES and \
                config_mode_text("auto_mode", self.state.cfg_text) == "включен":
            self._log("{0} {1} | profile={2} -> 409 (auto mode)".format(
                self.command, parsed.path, profile))
            self._send_error_json(
                409, "Профиль {0} управляется авторотацией TCP/HTTP. "
                     "Сначала выключите авторотацию.".format(profile))
            return
        # Валидация диапазона (чтение cfg_text атомарно благодаря GIL — можно
        # вне блокировки); затем искусственная задержка apply+check.
        maxstrat = config_profile_max_strategy(int(profile), self.state.cfg_text)
        strat = int(strategy)
        if strat != 0 and not (1 <= strat <= (maxstrat or 0)):
            self._send_error_json(400, ERR_STRATEGY_RANGE)
            return
        pl = proto_list(int(profile))
        if not pl:
            self._send_error_json(400, ERR_NO_PROTO)
            return
        self._sleep_for("set-lock")
        with self.state.lock:
            if scope == "default":
                ok = profile_state_set_and_apply(self.state, int(profile), pl, strategy)
            else:
                orch_scoped_set(self.state.lock_file, scope, profile, profile_proto(int(profile)), strategy)
                ok = True
            if not ok:
                self._send_error_json(500, ERR_SAVE_STATE)
                return
            # Профиль 6: restart (эмуляция)
            if int(profile) == 6:
                self.state.nfqws2_running = True
            self._log("{0} {1} | profile={2} strategy={3} -> ok (max={4})".format(
                self.command, parsed.path, profile, strategy, maxstrat))
            self._send_json({"ok": True})

    def _handle_clear_lock(self, params, parsed):
        # api_clear_lock() — _lib.sh:232
        profile = params.get("profile", "")
        if not re.match(r"^[1-9][0-9]*$", profile):
            self._send_error_json(400, ERR_BAD_PROFILE)
            return
        scope = params.get("scope", "default") or "default"
        if not self._valid_scope(scope):
            self._send_error_json(400, "Некорректный scope")
            return
        if int(profile) in AUTO_MODE_GATED_PROFILES and \
                config_mode_text("auto_mode", self.state.cfg_text) == "включен":
            self._send_error_json(
                409, "Профиль {0} управляется авторотацией TCP/HTTP. "
                     "Сначала выключите авторотацию.".format(profile))
            return
        pl = proto_list(int(profile))
        if not pl:
            self._send_error_json(400, ERR_NO_PROTO)
            return
        self._sleep_for("clear-lock")
        with self.state.lock:
            if scope == "default":
                ok = profile_state_set_and_apply(self.state, int(profile), pl, "auto")
            else:
                orch_scoped_clear(self.state.lock_file, scope, profile, profile_proto(int(profile)))
                ok = True
            if not ok:
                self._send_error_json(500, ERR_RESET_STATE)
                return
            if int(profile) == 6:
                self.state.nfqws2_running = True
            self._log("{0} {1} | profile={2} -> cleared (auto)".format(
                self.command, parsed.path, profile))
            self._send_json({"ok": True})

    def _handle_settings(self, params, parsed):
        """Обработчик endpoint /cgi-bin/settings.cgi.

        GET  ?setting=wg_blob  -> настройки WireGuard (blob + repeats)
        GET  ?setting=wg_state -> состояние WireGuard (вкл/выкл)
        GET  (без параметра)   -> настройки TLS-блоба (обратная совместимость)
        POST setting=tls_blob  -> смена TLS-блоба
        POST setting=wg_blob   -> смена WG-блоба
        POST setting=wg_repeats-> смена WG repeats
        POST setting=wg_state  -> вкл/выкл стратегии WireGuard
        """
        setting = params.get("setting", "")

        if self.command == "GET":
            with self.state.lock:
                if setting == "recommendations":
                    self._send_json(self.state.build_recommendations())
                elif setting == "supersweep":
                    self._send_json(self.state.supersweep_report)
                elif setting == "h3_curl":
                    self._send_json(dict(self.state.h3_curl))
                elif setting == "wg_blob":
                    self._log("GET {0} | wg_blob settings".format(parsed.path))
                    self._send_json(self.state.build_wg_blob_settings())
                elif setting == "wg_state":
                    self._log("GET {0} | wg_state settings".format(parsed.path))
                    self._send_json(self.state.build_wg_state_settings())
                elif setting == "fallback":
                    self._log("GET {0} | fallback settings".format(parsed.path))
                    self._send_json(self.state.build_fallback_settings())
                elif setting == "udp-games":
                    self._log("GET {0} | udp-games settings".format(parsed.path))
                    self._send_json(self.state.build_udp_games_settings())
                elif setting == "wssize_ramp":
                    self._log("GET {0} | wssize_ramp settings".format(parsed.path))
                    self._send_json(self.state.build_wssize_ramp_settings())
                elif setting in ("client_scope", "auto_mode", "hostlist", "rst_guard",
                                 "reasm", "quic443", "dns_desync"):
                    self._log("GET {0} | mode settings {1}".format(parsed.path, setting))
                    self._send_json(self.state.build_mode_settings(setting))
                elif setting == "ports":
                    self._log("GET {0} | ports settings".format(parsed.path))
                    self._send_json(self.state.build_ports_settings())
                elif setting == "provider":
                    self._log("GET {0} | provider settings".format(parsed.path))
                    self._send_json(self.state.build_provider_settings())
                elif setting == "update_check":
                    self._log("GET {0} | update check".format(parsed.path))
                    self._send_json({
                        "update_available": False,
                        "release": "stable-fake",
                        "latest_zator_date": "",
                        "latest_webui_date": "",
                        "checked_at": "1970-01-01 00:00",
                        "error": "",
                    })
                else:
                    self._log("GET {0} | tls_blob settings".format(parsed.path))
                    self._send_json(self.state.build_tls_blob_settings())
            return

        if self.command == "POST":
            if setting == "wssize_ramp":
                try:
                    with self.state.lock:
                        result = self.state.apply_wssize_ramp(
                            params.get("value", ""), params.get("mode", ""), params.get("scale", ""),
                            params.get("probe", "data"))
                        self._log("POST {0} | wssize_ramp enabled={1} mode={2} scale={3} probe={4}".format(
                            parsed.path, params.get("value"),
                            params.get("mode"), params.get("scale"), params.get("probe")))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "tls_blob":
                blob = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_tls_blob(blob)
                        self._log("POST {0} | tls_blob={1}".format(parsed.path, blob))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "tls_blob_profile":
                profile = params.get("profile", "")
                blob = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_tls_blob_profile(profile, blob)
                        self._log("POST {0} | tls_blob_profile={1} value={2}".format(
                            parsed.path, profile, blob))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "fake_mode":
                profile = params.get("profile", "")
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_fake_mode(profile, value)
                        self._log("POST {0} | fake_mode={1} value={2}".format(
                            parsed.path, profile, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "tls_blob_ver":
                profile = params.get("profile", "")
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_tls_blob_ver(profile, value)
                        self._log("POST {0} | tls_blob_ver={1} value={2}".format(
                            parsed.path, profile, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "clone_size":
                profile = params.get("profile", "")
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_clone_size(profile, value)
                        self._log("POST {0} | clone_size={1} value={2}".format(
                            parsed.path, profile, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "wg_blob":
                blob = params.get("value", "")
                restart = params.get("restart", "1") != "0"
                try:
                    with self.state.lock:
                        result = self.state.apply_wg_blob(blob, restart)
                        self._log("POST {0} | wg_blob={1}".format(parsed.path, blob))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "wg_repeats":
                repeats = params.get("value", "")
                restart = params.get("restart", "1") != "0"
                try:
                    with self.state.lock:
                        result = self.state.apply_wg_repeats(repeats, restart)
                        self._log("POST {0} | wg_repeats={1}".format(parsed.path, repeats))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "wg_state":
                value = params.get("value", "")
                restart = params.get("restart", "1") != "0"
                try:
                    with self.state.lock:
                        result = self.state.apply_wg_state(value, restart)
                        self._log("POST {0} | wg_state={1}".format(parsed.path, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "fallback_state":
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_fallback_state(value)
                        self._log("POST {0} | fallback_state={1}".format(parsed.path, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(409 if isinstance(e, ConflictError) else 400, str(e))
                return
            if setting == "fallback_strategy":
                profile = params.get("profile", "")
                strategy = params.get("strategy", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_fallback_strategy(profile, strategy)
                        self._log("POST {0} | fallback_strategy profile={1} strategy={2}".format(
                            parsed.path, profile, strategy))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "udp_games_state":
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_udp_games_state(value)
                        self._log("POST {0} | udp_games_state={1}".format(parsed.path, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "client_scope":
                try:
                    with self.state.lock:
                        result = self.state.apply_client_scope(params)
                        self._log("POST {0} | client_scope".format(parsed.path))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting in ("auto_mode_state", "hostlist_state", "rst_guard_state",
                           "reasm_state", "quic443_state", "dns_desync_state"):
                value = params.get("value", "")
                mode = setting[:-len("_state")]
                try:
                    with self.state.lock:
                        result = self.state.apply_mode_setting(mode, value)
                        self._log("POST {0} | {1}={2}".format(parsed.path, setting, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(409 if isinstance(e, ConflictError) else 400, str(e))
                return
            if setting == "ports_add":
                proto = params.get("proto", "")
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_ports_add(proto, value)
                        self._log("POST {0} | ports_add proto={1} value={2}".format(
                            parsed.path, proto, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "ports_remove":
                proto = params.get("proto", "")
                value = params.get("value", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_ports_remove(proto, value)
                        self._log("POST {0} | ports_remove proto={1} value={2}".format(
                            parsed.path, proto, value))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "provider_set":
                name = params.get("name", "")
                city = params.get("city", "")
                try:
                    with self.state.lock:
                        result = self.state.apply_provider_set(name, city)
                        self._log("POST {0} | provider_set name={1!r} city={2!r}".format(
                            parsed.path, name, city))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            if setting == "provider_redetect":
                self._sleep_for("provider")
                try:
                    with self.state.lock:
                        result = self.state.apply_provider_redetect()
                        self._log("POST {0} | provider_redetect".format(parsed.path))
                        self._send_json(result)
                except ValueError as e:
                    self._send_error_json(400, str(e))
                return
            self._send_error_json(400, "Неизвестная настройка")
            return

        self._send_error_json(405, "Метод не поддерживается")

    def _handle_domains(self, params, parsed):
        """Обработчик endpoint /cgi-bin/domains.cgi (api_domains_* из _lib.sh).

        GET  ?list=netrogat|custom_rkn|substring            -> содержимое списка
        POST action=add|remove|rename|import|clear|set_strategy|clear_strategy
        """
        name = params.get("list", "")

        if self.command == "GET":
            try:
                with self.state.lock:
                    result = self.state.build_domains_list(name)
                    self._log("GET {0} | domains list={1}".format(parsed.path, name))
                    self._send_json(result)
            except ValueError as e:
                self._send_error_json(400, str(e))
            return

        if self.command == "POST":
            action = params.get("action", "")
            domain = params.get("domain", "")
            strategy = params.get("strategy", "")
            new_domain = params.get("new_domain", "")
            try:
                with self.state.lock:
                    result = self.state.apply_domains_action(name, action, domain, strategy, new_domain)
                    self._log("POST {0} | domains list={1} action={2}".format(
                        parsed.path, name, action))
                    self._send_json(result)
            except ValueError as e:
                self._send_error_json(409 if isinstance(e, ConflictError) else 400, str(e))
            return

        self._send_error_json(405, "Метод не поддерживается")

    def _handle_custom(self, params, parsed):
        """Обработчик endpoint /cgi-bin/custom.cgi (api_custom_* из _lib.sh).

        GET  ?block=p5  -> блоки + записи (фильтр необязателен)
        POST action=add|edit|enable|delete|import|apply
        """
        if self.command == "GET":
            with self.state.lock:
                result = self.state.build_custom_list(params.get("block", ""))
                self._log("GET {0} | custom list block={1}".format(
                    parsed.path, params.get("block", "")))
                self._send_json(result)
            return

        if self.command == "POST":
            action = params.get("action", "")
            try:
                with self.state.lock:
                    result = self.state.apply_custom_action(action, params)
                    self._log("POST {0} | custom action={1}".format(parsed.path, action))
                    self._send_json(result)
            except ValueError as e:
                self._send_error_json(400, str(e))
            return

        self._send_error_json(405, "Метод не поддерживается")

    # --- Пользовательские блобы (blobs.cgi) -----------------------------------
    _STOCK_BLOBS = [
        "maxru", "z2r_prof_1", "z2r_prof_2", "z2r_prof_3", "z2r_prof_4", "z2r_prof_5",
        "z2r_prof_8", "google_www", "tls4", "custom", "tls5", "quic_google", "quic5",
        "discord_fake", "stun_fake", "blob_rdp", "fakewgblob", "discord_udp_1",
        "discord_udp_2", "fake_default_tls", "fake_default_http",
        "clone_vk", "clone_hcaptcha", "clone_vk_fmd", "clone_hcaptcha_fms",
    ]

    def _handle_blobs(self, parsed, params, body_raw=None):
        """Обработчик endpoint /cgi-bin/blobs.cgi (пользовательские блобы).

        GET  -> {dir, blobs[{id,name,file,comment,refs}], files[], stock[]}
        POST action=upload&name=файл.bin — бинарное тело (octet-stream)
        POST action=add|edit|delete|apply
        """
        import re as _re
        st = self.state

        def blob_refs(name):
            """custom_strategies_blob_ref_rows(): сколько spec'ов ссылаются на имя."""
            pat = _re.compile(r"^(blob|fake_blob|fallback|pattern|seqovl_pattern)="
                              + _re.escape(name) + r"$")
            rows = 0
            with st.lock:
                for s in st.custom_strategies:
                    if not s.get("enabled", True):
                        continue
                    for group in s["spec"].split(" --lua-desync="):
                        for tok in group.split(":"):
                            if pat.match(tok):
                                rows += 1
                                break
            return rows

        def rename_blob_in_spec(spec, old, new):
            """custom_strategies_rename_blob(): токен-точная замена значения."""
            out_groups = []
            for group in spec.split(" --lua-desync="):
                toks = []
                for tok in group.split(":"):
                    if "=" in tok:
                        key, val = tok.split("=", 1)
                        if key in ("blob", "fake_blob", "fallback", "pattern",
                                   "seqovl_pattern") and val == old:
                            tok = key + "=" + new
                    toks.append(tok)
                out_groups.append(":".join(toks))
            return " --lua-desync=".join(out_groups)

        def sni_sets():
            """Наборы: zator (read-only, google/rkn) + пользовательские."""
            zator = [
                {"name": "google", "origin": "zator", "domains": [
                    "www.google.com", "developers.google.com",
                    "codelabs.developers.google.com", "www.gstatic.com",
                    "accounts.google.com", "fonts.gstatic.com", "google.com",
                    "lh3.google.com", "fonts.googleapis.com"]},
                {"name": "rkn", "origin": "zator", "domains": [
                    "300.ya.ru", "ya.ru", "max.ru", "vk.com", "mail.ru",
                    "hcaptcha.com"]},
            ]
            user = [{"name": n, "origin": "user", "domains": list(d)}
                    for n, d in sorted(st.sni_user_sets.items())]
            return user + zator

        def sni_state():
            """Поле sni payload blobs.cgi (как _blobs_sni_json в CGI)."""
            titles = {"1": "Профиль 1 — YouTube TCP", "2": "Профиль 2 — Googlevideo",
                      "3": "Профиль 3 — RKN", "4": "Профиль 4 — Discord (TCP)",
                      "8": "Профиль 8 — безразборный TLS"}
            profiles = []
            sets_map = {s["name"]: s["domains"] for s in sni_sets()}
            for pid in ("1", "2", "3", "4", "8"):
                pool = st.sni_pools.get(pid, "")
                custom = st.sni_custom.get(pid, "")
                if pool.startswith("@"):
                    name = pool[1:].lower()
                    effective = list(sets_map.get(name, [])) + custom.split()
                else:
                    effective = custom.split()
                label = ""
                if pool.startswith("@"):
                    kind = "набор %s" % pool[1:]
                elif effective:
                    kind = "свой список"
                else:
                    kind = ""
                if kind:
                    pol = "по кругу" if st.sni_policy.get(pid, "rr") == "rr" else "случайно"
                    label = "%s (%d имён, %s, автосмена)" % (kind, len(effective), pol)
                else:
                    label = "нет пула (один SNI)"
                profiles.append({
                    "id": pid, "title": titles[pid],
                    "pin": st.sni_pins.get(pid, ""),
                    "pool": label,
                    "set": pool[1:].lower() if pool.startswith("@") else "",
                    "policy": st.sni_policy.get(pid, "rr"),
                    "effective": effective,
                })
            return {"profiles": profiles, "sets": sni_sets()}

        if self.command == "GET":
            with st.lock:
                blobs = [{"id": b["id"], "name": b["name"], "file": b["file"],
                          "comment": b.get("comment", ""), "refs": blob_refs(b["name"])}
                         for b in st.custom_blobs]
                self._log("GET {0} | blobs list".format(parsed.path))
                self._send_json({
                    "dir": "/opt/zator/files/fake/custom_blob",
                    "blobs": blobs,
                    "files": list(st.custom_blob_files),
                    "stock": list(self._STOCK_BLOBS),
                    "sni": sni_state(),
                })
            return

        if self.command != "POST":
            self._send_error_json(405, "Метод не поддерживается")
            return

        action = params.get("action", "")
        try:
            with st.lock:
                if action == "upload":
                    name = params.get("name", "")
                    if (not name or "/" in name or ".." in name
                            or _re.search(r"[^A-Za-z0-9._-]", name) or len(name) > 64):
                        raise ValueError("Некорректное имя файла.")
                    size = len(body_raw or b"")
                    if size < 1 or size > 262144:
                        raise ValueError("Размер файла 1 Б…256 КиБ.")
                    if name not in st.custom_blob_files:
                        st.custom_blob_files.append(name)
                    created = None
                    bound = any(b["file"] == name for b in st.custom_blobs)
                    if not bound:
                        base = name.rsplit(".", 1)[0]
                        auto = _re.sub(r"[^A-Za-z0-9_]", "_", base) or "blob_1"
                        if auto[0].isdigit():
                            auto = "blob_" + auto
                        taken = {b["name"] for b in st.custom_blobs} | set(self._STOCK_BLOBS)
                        if auto not in taken:
                            new_id = max((b["id"] for b in st.custom_blobs), default=0) + 1
                            st.custom_blobs.append({"id": new_id, "name": auto, "file": name,
                                                    "comment": "загружен из панели"})
                            created = new_id
                    self._log("POST {0} | blobs upload {1} ({2} Б)".format(parsed.path, name, size))
                    self._send_json({"ok": True, "file": name, "created": created,
                                     "apply_required": True})
                    return

                if action == "add":
                    name = params.get("value", "")
                    file = params.get("file", "")
                    if not _re.match(r"^[A-Za-z_][A-Za-z0-9_]{0,31}$", name):
                        raise ValueError("Имя блоба: буква/подчёркивание, дальше буквы/цифры/подчёркивание.")
                    taken = {b["name"] for b in st.custom_blobs} | set(self._STOCK_BLOBS)
                    if name in taken:
                        raise ValueError("Имя «{0}» уже занято.".format(name))
                    if file not in st.custom_blob_files:
                        raise ValueError("Файла {0} нет в custom_blob.".format(file))
                    new_id = max((b["id"] for b in st.custom_blobs), default=0) + 1
                    st.custom_blobs.append({"id": new_id, "name": name, "file": file,
                                            "comment": params.get("comment", "")})
                    self._send_json({"ok": True, "id": new_id, "apply_required": True})
                    return

                if action == "edit":
                    try:
                        bid = int(params.get("id", ""))
                    except ValueError:
                        raise ValueError("Некорректный ID")
                    row = next((b for b in st.custom_blobs if b["id"] == bid), None)
                    if row is None:
                        raise ValueError("Нет записи {0}".format(bid))
                    name = params.get("value", "")
                    file = params.get("file", "")
                    if not _re.match(r"^[A-Za-z_][A-Za-z0-9_]{0,31}$", name):
                        raise ValueError("Имя блоба: буква/подчёркивание, дальше буквы/цифры/подчёркивание.")
                    taken = {b["name"] for b in st.custom_blobs if b["id"] != bid} | set(self._STOCK_BLOBS)
                    if name in taken:
                        raise ValueError("Имя «{0}» уже занято.".format(name))
                    if file not in st.custom_blob_files:
                        raise ValueError("Файла {0} нет в custom_blob.".format(file))
                    old = row["name"]
                    row["name"], row["file"] = name, file
                    row["comment"] = params.get("comment", row.get("comment", ""))
                    if old != name:
                        # смена имени — правим ссылки в пользовательских стратегиях
                        for s in st.custom_strategies:
                            s["spec"] = rename_blob_in_spec(s["spec"], old, name)
                    self._send_json({"ok": True, "renamed": True, "apply_required": True})
                    return

                if action == "delete":
                    try:
                        bid = int(params.get("id", ""))
                    except ValueError:
                        raise ValueError("Некорректный ID")
                    row = next((b for b in st.custom_blobs if b["id"] == bid), None)
                    if row is None:
                        raise ValueError("Нет записи {0}".format(bid))
                    refs = blob_refs(row["name"])
                    if refs:
                        raise ValueError("Блоб «{0}» используется в {1} стратеги(ях) — сначала уберите ссылки.".format(row["name"], refs))
                    st.custom_blobs = [b for b in st.custom_blobs if b["id"] != bid]
                    if row["file"] in st.custom_blob_files and not any(
                            b["file"] == row["file"] for b in st.custom_blobs):
                        st.custom_blob_files.remove(row["file"])
                    self._send_json({"ok": True, "apply_required": True})
                    return

                if action == "apply":
                    restarted = st._apply_restart()
                    self._log("POST {0} | blobs apply".format(parsed.path))
                    self._send_json({"ok": True, "restarted": restarted,
                                     "restart_required": True})
                    return

                # --- SNI-действия (те же, что в blobs.cgi на роутере) ----------
                domain_re = _re.compile(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?"
                                        r"(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?){0,4}$")
                setname_re = _re.compile(r"^[a-z0-9][a-z0-9_]{0,31}$")

                def sni_profile():
                    pid = params.get("profile", "")
                    if pid not in ("1", "2", "3", "4", "8"):
                        raise ValueError("Некорректный профиль: {0}".format(pid))
                    return pid

                def sni_ok():
                    self._send_json({"ok": True, "restarted": False,
                                     "restart_required": False})

                def sni_domains_list(raw):
                    items, seen = [], set()
                    for d in (raw or "").replace("\r", " ").replace("\n", " ").split():
                        d = d.lower()
                        if not domain_re.match(d) or len(d) > 254:
                            raise ValueError("Некорректный домен: {0}".format(d))
                        if d not in seen:
                            seen.add(d)
                            items.append(d)
                    if not 1 <= len(items) <= 32:
                        raise ValueError("Список: 1…32 домена.")
                    return items

                if action == "sni_pin":
                    pid = sni_profile()
                    value = params.get("value", "").strip().lower()
                    if value and (not domain_re.match(value) or len(value) > 254):
                        raise ValueError("Некорректный домен.")
                    st.sni_pins[pid] = value
                    sni_ok()
                    return

                if action == "sni_pool_assign":
                    pid = sni_profile()
                    name = params.get("value", "").lower()
                    if not setname_re.match(name) or name not in {
                            s["name"] for s in sni_sets()}:
                        raise ValueError("Набор «{0}» не найден.".format(name))
                    st.sni_pools[pid] = "@" + name
                    sni_ok()
                    return

                if action == "sni_pool_custom":
                    pid = sni_profile()
                    st.sni_custom[pid] = " ".join(sni_domains_list(params.get("list", "")))
                    st.sni_pools[pid] = ""
                    sni_ok()
                    return

                if action == "sni_pool_clear":
                    pid = sni_profile()
                    st.sni_pools[pid] = ""
                    st.sni_custom[pid] = ""
                    sni_ok()
                    return

                if action == "sni_pool_policy":
                    pid = sni_profile()
                    value = params.get("value", "")
                    if value not in ("rr", "rand"):
                        raise ValueError("Политика: rr или rand.")
                    st.sni_policy[pid] = value
                    sni_ok()
                    return

                if action == "sni_set_write":
                    name = params.get("name", "").lower()
                    if not setname_re.match(name):
                        raise ValueError("Имя набора: строчные латиница/цифры/_, 1..32.")
                    st.sni_user_sets[name] = sni_domains_list(params.get("list", ""))
                    sni_ok()
                    return

                if action == "sni_set_delete":
                    name = params.get("name", "").lower()
                    if name in ("google", "rkn"):
                        raise ValueError("Проектный набор удалить нельзя.")
                    if any(p.startswith("@" + name) for p in st.sni_pools.values()):
                        raise ValueError("Набор занят в пулах профилей.")
                    if name not in st.sni_user_sets:
                        raise ValueError("Набор «{0}» не найден.".format(name))
                    del st.sni_user_sets[name]
                    sni_ok()
                    return

                raise ValueError("Неизвестное действие: {0}".format(action))
        except ValueError as e:
            self._send_error_json(400, str(e))

    def _handle_backups(self, params, parsed, body_raw=None):
        """Обработчик endpoint /cgi-bin/backups.cgi (api_backups_* из _lib.sh).

        GET                  -> список архивов
        GET  action=download -> скачивание архива (бинарный tar)
        POST action=create   -> создание нового бэкапа
        POST action=delete   -> удаление архива
        POST ?action=upload  -> импорт архива (raw tar в теле)
        """
        if self.command == "GET":
            if params.get("action", "") == "download":
                self._backup_download(params, parsed)
                return
            with self.state.lock:
                self._log("GET {0} | backups list".format(parsed.path))
                self._send_json(self.state.build_backups_list())
            return

        if self.command == "POST":
            if "action=upload" in (parsed.query or ""):
                self._backup_upload(params, parsed, body_raw)
                return
            action = params.get("action", "")
            if action == "create":
                with self.state.lock:
                    result = self.state.apply_backup_create()
                    self._log("POST {0} | backups create -> {1}".format(parsed.path, result["name"]))
                    self._send_json(result)
                return
            if action == "delete":
                self._backup_delete(params, parsed)
                return
            self._send_error_json(400, "Неизвестное действие")
            return

        self._send_error_json(405, "Метод не поддерживается")

    def _backup_download(self, params, parsed):
        name = params.get("name", "")
        if not name:
            self._send_error_json(400, "Не указано имя файла")
            return
        with self.state.lock:
            item = next((b for b in self.state.backups if b["name"] == name), None)
        if item is None:
            self._send_error_json(404, "Бэкап не найден")
            return
        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w") as tf:
            data = b"# fake z2r config\n"
            info = tarfile.TarInfo("config")
            info.size = len(data)
            tf.addfile(info, io.BytesIO(data))
        body = buf.getvalue()
        self._log("GET {0} | backups download -> {1} ({2} bytes)".format(parsed.path, name, len(body)))
        self.send_response(200, "OK")
        self.send_header("Content-Type", "application/x-tar")
        self.send_header("Content-Disposition", "attachment; filename=\"{0}\"".format(name))
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _backup_delete(self, params, parsed):
        name = params.get("name", "")
        if not name:
            self._send_error_json(400, "Не указано имя файла")
            return
        with self.state.lock:
            result = self.state.apply_backup_delete(name)
            if result is None:
                self._send_error_json(404, "Бэкап не найден")
                return
            self._log("POST {0} | backups delete -> {1}".format(parsed.path, name))
            self._send_json(result)

    def _backup_upload(self, params, parsed, body_raw):
        body = body_raw or b""
        if not body:
            self._send_error_json(400, "Пустой файл")
            return
        if len(body) > 32 * 1024 * 1024:
            self._send_error_json(413, "Файл слишком большой (максимум 32 МБ)")
            return
        if len(body) < 512 or body[257:262] != b"ustar":
            self._send_error_json(400, "Файл не является архивом бэкапа")
            return
        with self.state.lock:
            result = self.state.apply_backup_import(params.get("name", ""), len(body))
            self._log("POST {0} | backups upload -> {1} ({2} bytes)".format(
                parsed.path, result["name"], len(body)))
            self._send_json(result)

    # --- dev-эндпоинт (управление фейк-состоянием в рантайме) ------------

    def _handle_dev(self, parsed, params, body_raw):
        if parsed.path == "/__dev/state" and self.command == "GET":
            with self.state.lock:
                self._send_json(self.state.dev_snapshot())
            return
        if parsed.path == "/__dev/state" and self.command == "POST":
            try:
                payload = json.loads(body_raw.decode("utf-8")) if body_raw else {}
            except (ValueError, UnicodeDecodeError):
                self._send_error_json(400, "Невалидный JSON")
                return
            with self.state.lock:
                if "recommendations_status" in payload:
                    if payload["recommendations_status"] not in ("ready", "insufficient", "stale", "unavailable", "unknown_provider"):
                        self._send_error_json(400, "Некорректный статус рекомендаций")
                        return
                    self.state.recommendations_status = payload["recommendations_status"]
                if "nfqws2_running" in payload:
                    self.state.nfqws2_running = bool(payload["nfqws2_running"])
                if "check_result" in payload:
                    self.state.check_result = payload["check_result"]
                if "provider" in payload:
                    self.state.provider = payload["provider"]
                if "rst_guard_lua" in payload:
                    self.state.rst_guard_lua = bool(payload["rst_guard_lua"])
                if "simulate_error" in payload:
                    self.state.simulate_error = set(payload["simulate_error"] or [])
                if "lock_state" in payload:
                    # сброс текущих локов и применение новых
                    open(self.state.profile_lock, "w", encoding="utf-8").close()
                    open(self.state.lock_file, "w", encoding="utf-8").close()
                    self.state._apply_lock_state(payload["lock_state"])
                # Задержки: "delay" (число) задаёт service/check/set-lock/clear-lock
                # разом; "status_delay" (число) — только status; "delays" (dict)
                # — точечный перебор по категориям.
                if "delay" in payload:
                    for k in ("service", "check", "set-lock", "clear-lock"):
                        self.state.delays[k] = float(payload["delay"])
                if "status_delay" in payload:
                    self.state.delays["status"] = float(payload["status_delay"])
                if "delays" in payload and isinstance(payload["delays"], dict):
                    for k, v in payload["delays"].items():
                        if k in self.state.delays:
                            self.state.delays[k] = float(v)
                self._log("POST /__dev/state | updated -> {0}".format(
                    self.state.dev_snapshot()))
                self._send_json(self.state.dev_snapshot())
            return
        self._send_error_json(404, "Неизвестный dev-эндпоинт")

    # --- HTTP entry points ------------------------------------------------

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        if path == "/__dev/state":
            self._handle_dev(parsed, {}, b"")
            return
        if path.startswith("/cgi-bin/") and path.endswith(".cgi"):
            endpoint = path[len("/cgi-bin/"):-len(".cgi")]
            self._dispatch_cgi(endpoint)
            return
        # Статика: '/' -> index.html
        relpath = path.lstrip("/")
        if relpath == "":
            relpath = "index.html"
        self._serve_static(relpath)

    def do_POST(self):
        parsed = urlparse(self.path)
        path = parsed.path
        length = int(self.headers.get("Content-Length", 0) or 0)
        body_raw = self.rfile.read(length) if length else b""
        if path == "/__dev/state":
            self._handle_dev(parsed, {}, body_raw)
            return
        if path.startswith("/cgi-bin/") and path.endswith(".cgi"):
            endpoint = path[len("/cgi-bin/"):-len(".cgi")]
            self._dispatch_cgi(endpoint, body_raw)
            return
        self._send_error_json(404, "Не найдено: {0}".format(path))

    def log_message(self, fmt, *args):
        # Подавляем дефолтный шум access-лога; свой лог пишем в хендлерах.
        pass


# ===========================================================================
# CLI / main
# ===========================================================================

def _default_webui_root():
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.abspath(os.path.join(here, os.pardir))


def _default_repo_root():
    return os.path.abspath(os.path.join(_default_webui_root(), os.pardir))


def _seed_provider_from_real_cache():
    """Дефолт --provider: реальный кэш CLI (lib/provider.sh пишет туда же,
    откуда читает _provider_cache.sh в _lib.sh). На машине без установленного
    zator файла нет — остаётся «Не определён»."""
    try:
        with open("/opt/zator/extra_strats/cache/provider.txt",
                  encoding="utf-8") as fh:
            value = fh.readline().strip()
        return value or "Не определён"
    except OSError:
        return "Не определён"


def _parse_args(argv):
    p = argparse.ArgumentParser(
        description="Фейковый dev-сервер zapret2 WebUI (имитация роутера). "
                    "Только stdlib. Не трогает /opt/zapret2.")
    p.add_argument("--port", type=int, default=8099,
                   help="Порт HTTP (по умолчанию 8099, НЕ 17682, чтобы не "
                        "конфликтовать с реальным WebUI на устройстве)")
    p.add_argument("--host", default="127.0.0.1", help="Адрес привязки")
    p.add_argument("--webui-root", default=None,
                   help="Каталог со статикой webui (по умолчанию ../ от скрипта)")
    p.add_argument("--config", default=None,
                   help="Путь к config.default (по умолчанию <repo>/config.default)")
    p.add_argument("--service-state", choices=["running", "stopped"],
                   default="running", help="Состояние nfqws2 при старте")
    p.add_argument("--lock-state", default="none",
                   help="Стартовые локи: 'none' или 'profile=strat,...' "
                        "(strat: N|0|auto), напр. '2=5,4=0,6=12'")
    p.add_argument("--check-result", choices=["ok", "fail", "mixed", "random"],
                   default="ok", help="Результаты TLS-проверок в /check, set-lock и "
                   "domains (custom_rkn); random — случайно на каждый запрос "
                   "(около 70% успеха), чтобы периодически ловить ошибки")
    p.add_argument("--simulate-error", default="",
                   help="Эндпоинты, отдающие 500 (через запятую): "
                        + ",".join(sorted(SIMULATABLE)))
    p.add_argument("--provider", default=None,
                   help="Строка провайдера (по умолчанию — реальный кэш "
                        "/opt/zator/extra_strats/cache/provider.txt, если "
                        "читается, иначе «Не определён»)")
    p.add_argument("--delay", type=float, default=3.0, metavar="SECONDS",
                   help="Искусственная задержка (сек) на медленных операциях "
                        "(service/check/set-lock/clear-lock) — чтобы тестировать "
                        "спиннеры. По умолчанию 3.0")
    p.add_argument("--status-delay", type=float, default=0.0, metavar="SECONDS",
                   help="Задержка (сек) для /status (по умолчанию 0 — статус "
                        "быстрый; задайте >0 для теста спиннера «Обновление...»)")
    return p.parse_args(argv)


def main(argv=None):
    args = _parse_args(argv or sys.argv[1:])

    # На Windows консоль часто cp866/cp1251: русский текст в логах не должен
    # ронять сервер кодировкой. Переводим stdout/stderr в UTF-8 (с заменой
    # непредставимых символов). Python 3.7+.
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if reconfigure is not None:
            try:
                reconfigure(encoding="utf-8", errors="replace")
            except (ValueError, OSError):
                pass

    webui_root = args.webui_root or _default_webui_root()
    config_path = args.config or os.path.join(_default_repo_root(), "config.default")
    fake_dir = os.path.join(_default_repo_root(), "fake")
    repo_root = _default_repo_root()

    if not os.path.isdir(webui_root):
        sys.exit("webui-root не найден: {0}".format(webui_root))
    if not os.path.isfile(os.path.join(webui_root, "index.html")):
        sys.exit("index.html не найден в webui-root: {0}".format(webui_root))
    if not os.path.isfile(config_path):
        sys.exit("config.default не найден: {0}".format(config_path))
    if not os.path.isdir(fake_dir):
        sys.exit("Директория fake не найден: {0}".format(fake_dir))

    sim_errors = [s.strip() for s in args.simulate_error.split(",") if s.strip()]
    bad = [s for s in sim_errors if s not in SIMULATABLE]
    if bad:
        sys.exit("Неизвестные --simulate-error: {0}. Допустимо: {1}".format(
            ",".join(bad), ",".join(sorted(SIMULATABLE))))

    state = FakeRouterState(
        config_default_path=config_path,
        service_state=args.service_state,
        lock_state=args.lock_state,
        check_result=args.check_result,
        simulate_error=sim_errors,
        provider=args.provider if args.provider is not None
                  else _seed_provider_from_real_cache(),
        fake_dir=fake_dir,
        repo_root=repo_root,
        delay=args.delay,
        status_delay=args.status_delay,
    )

    httpd = ThreadingHTTPServer((args.host, args.port), FakeRouterHandler)
    httpd.router_state = state
    httpd.webui_root = os.path.abspath(webui_root)

    print("=" * 64, flush=True)
    print("z2r fake-router WebUI dev-server", flush=True)
    print("  Фронтенд:      http://{0}:{1}/".format(args.host, args.port), flush=True)
    print("  webui-root:    {0}".format(httpd.webui_root), flush=True)
    print("  config:        {0}".format(config_path), flush=True)
    print("  tmp-состояние: {0}".format(state.tmpdir), flush=True)
    print("  Сценарий:      service={1} check={2} locks={3!r} errors={4}".format(
        args.port, args.service_state, args.check_result,
        args.lock_state, sim_errors or "нет"), flush=True)
    print("  Задержки:      delay={1}s (service/check/set-lock/clear-lock) "
          "status={2}s".format(args.port, args.delay, args.status_delay), flush=True)
    print("  dev-API:       GET/POST http://{0}:{1}/__dev/state".format(
        args.host, args.port), flush=True)
    print("  Остановить:    Ctrl+C", flush=True)
    print("=" * 64, flush=True)

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n[fake-router] остановлен пользователем", flush=True)
    finally:
        httpd.server_close()


if __name__ == "__main__":
    main()
