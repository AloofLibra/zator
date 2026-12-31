# API-контракт WebUI (CGI)

Документ снят напрямую с кода `webui/cgi-bin/_lib.sh` и `*.cgi`.
Это «источник правды» для фейк-сервера `fake_router_server.py`: он обязан
воспроизводить ровно эти поля, коды ошибок и edge-case'ы.

Все эндпоинты живут под `/cgi-bin/`. CGI-скрипты — тонкие обёртки, вся логика
в функциях `api_*` из [`_lib.sh`](../cgi-bin/_lib.sh:1). Тело ответа — всегда
JSON, `Content-Type: application/json; charset=utf-8`.

Параметры разбираются функцией `parse_params()` ([`_lib.sh`](../cgi-bin/_lib.sh:68)):
для `GET` — из `QUERY_STRING`, для `POST` — из тела (`Content-Length`,
`application/x-www-form-urlencoded`). Распознаются ключи `profile`,
`strategy`, `action`, `setting`, `value`, `list`, `domain`, `name`, `city`,
`proto`, `scope`. Значения URL-декодируются (`%xx` → символ, `+` → пробел).

Client scope: `scope` необязателен и по умолчанию равен `default`; допустимы только `default` и `mark:<decimal>`. Эндпоинт `GET /cgi-bin/scopes.cgi` возвращает `{enabled, warning, scopes}`. Поля профиля `scope` и `lock_source` показывают effective layer: `scoped`, `default`, `auto` или `conflict`.

---

## Жёстко зашитые пути и переменные окружения

| Где | Значение | Источник |
| --- | --- | --- |
| `WEBUI_ROOT` | `/opt/zapret2/webui` | [`_lib.sh:8`](../cgi-bin/_lib.sh:8) |
| `ZAPRET_ROOT` | `/opt/zapret2` | [`_lib.sh:9`](../cgi-bin/_lib.sh:9) |
| `CONFIG_FILE` | `/opt/zapret2/config` | [`_lib.sh:10`](../cgi-bin/_lib.sh:10) |
| `ORCH_DIR` | `/opt/zapret2/extra_strats/cache/orchestra` | [`_lib.sh:11`](../cgi-bin/_lib.sh:11) |
| `ORCH_LOCK_FILE` | `$ORCH_DIR/locked.tsv` (default) | [`orchestra_state.sh:4`](../../lib/orchestra_state.sh:4) |
| `locked.manual.tsv` | `$ORCH_DIR/locked.manual.tsv` | используется профилями 8/9 в `config.sh` |
| `PROFILE_STATE_FILE` | `/opt/etc/z2r/profile.lock` (default) | [`orchestra_state.sh:5`](../../lib/orchestra_state.sh:5) (env `Z2R_PROFILE_STATE_FILE`) |
| Порт WebUI | `17682` (env `WEBUI_PORT`) | [`run-webui.sh:13`](../run-webui.sh:13) |
| Поиск runtime-либ | `$ZAPRET_ROOT/z2r_lib`, `../../z2r_lib`, `../../lib`, `../lib` | [`_lib.sh:14`](../cgi-bin/_lib.sh:14) |

> Фейк-сервер **никогда** не лезет в эти пути: всё переопределяется во
> временную директорию (см. `fake_router_server.py`).

---

## Внешние команды и файлы, которые трогают эндпоинты

| Эндпоинт | Что реально вызывает |
| --- | --- |
| `status` | `pidof nfqws2` (через [`zapret2_running()`](../../lib/orchestra_state.sh:54)); чтение `CONFIG_FILE` (`config_mode_text`, `config_profile_max_strategy`); чтение `locked.tsv`, `locked.manual.tsv`, `profile.lock` (`strategy_locks_status_text`, `profile_state_display`) |
| `set-lock` | валидация по `config_profile_max_strategy`/`config_profile_proto_list`; запись `profile.lock` + `locked.tsv` (`profile_state_set_and_apply`); для профиля 6 — правка `NFQWS2_PORTS_UDP` в конфиге + `service_zapret2 restart`; `curl` к проверочным целям (`profile_check_json`); `send_stats` (telemetry, если есть) |
| `clear-lock` | запись `profile.lock` + `locked.tsv` в режим `auto`; для профиля 6 — правка портов + restart; telemetry |
| `service` | вызов init-скрипта `/opt/zapret2/init.d/{openwrt,sysv}/zapret2 {start,stop,restart}` |
| `check` | движок `z2r_tls_*` из `lib/netcheck.sh`: последовательная проверка 4 целей (внутри цели TLS 1.2/1.3 параллельно), HEAD-пробы `-L -k` + докачка до 64КБ при 2xx/3xx; `get_yt_cluster_domain` делает `curl` к `redirector.xn--ngstr-lra8j.com` (двойной запрос, fallback `rr2---sn-4g5ednly.googlevideo.com`) |
| `domains` | списки/локи через `lib/strategies.sh`; для `custom_rkn` действия `add`/`set_strategy`/`check` дополнительно прогоняют домен через тот же движок `z2r_tls_*` и возвращают `"check"` |

---

## 1. `GET /cgi-bin/status.cgi` → `api_status`

Параметры: нет.

```jsonc
{
  "zapret2_running": true,                 // bool: pidof nfqws2
  "strategy_locks_status": "Есть",         // "Есть" | "Нет"
  "hostlist_mode": "по листам",            // config_mode_text hostlist
  "fwtype": "iptables",                    // config_get_var FWTYPE
  "flowoffload": "donttouch",              // config_get_var FLOWOFFLOAD
  "tls_blob_mode": "default",              // config_mode_text tls_blob_menu
  "wireguard": "выключено",                // "включено" | "выключено" | "недоступно" (_wg_state_get)
  "auto_mode": "выключен",                 // config_mode_text auto_mode
  "rst_guard": "выключен",                 // config_mode_text rst_guard
  "reasm": "выключено",                    // config_mode_text reasm_disable
  "quic443": "выключены",                  // _quic443_state_text (backup_smart_quic443_state)
  "provider": "MTS - Moscow",              // _provider_cache_text (cache/provider.txt)
  "profiles": [
    {"profile":1,"label":"YouTube TCP","description":"Основной TCP профиль для YouTube","current_lock":"auto","max_strategy":43},
    {"profile":2,"label":"Googlevideo","description":"Видео-домены YouTube","current_lock":"auto","max_strategy":43},
    {"profile":3,"label":"RKN Лист","description":"Основные блокировки сайтов","current_lock":"auto","max_strategy":43},
    {"profile":4,"label":"Discord TCP","description":"TCP профиль Discord","current_lock":"auto","max_strategy":28},
    {"profile":5,"label":"YouTube QUIC","description":"UDP 443 для YouTube","current_lock":"auto","max_strategy":32},
    {"profile":6,"label":"Voice UDP","description":"Discord/STUN и голосовые сервисы","current_lock":"auto","max_strategy":32},
    {"profile":7,"label":"UDP Games","description":"Игровой UDP (порты 1026-65531)","current_lock":"auto","max_strategy":20,"is_udp_games":true,"udp_games_enabled":false},
    {"profile":8,"label":"Fallback TLS","description":"Безразборный режим TLS (profile 8)","current_lock":"auto","max_strategy":43,"is_fallback":true,"fallback_enabled":false},
    {"profile":9,"label":"Fallback HTTP","description":"Безразборный режим HTTP (profile 9)","current_lock":"auto","max_strategy":8,"is_fallback":true,"fallback_enabled":false},
    {"profile":10,"label":"DNS Антиспуф","description":"Защита UDP:53 от подмены DNS-ответов (клон с малым TTL)","current_lock":"auto","max_strategy":20,"is_dns_desync":true,"dns_desync_enabled":true}
  ]
}
```

Поле `current_lock` — результат `profile_state_display(profile, proto)`:
сначала читается `profile.lock` (`profile_state_stored_get`), при `auto` —
`locked.tsv` (`orch_locked_state_get`, default `auto`). Значения: `"auto"`,
`"0"` (выключен), либо номер стратегии строкой.

Для fallback-профилей **8/9** дополнительно есть `"is_fallback":true` и
`"fallback_enabled":bool` (см. [§7](#7-fallback-безразборный-режим)). Их
`current_lock` читается из того же `profile.lock`, но orchestra-lock пишется в
`locked.manual.tsv` (см. [`profile_config_orch_set`](../../lib/config.sh:461)),
который читает runtime `circular_locked:key=8/9`.

`strategy_locks_status` = `"Есть"`, если непустой хотя бы один из
`locked.tsv`, `locked.manual.tsv`, `profile.lock`; иначе `"Нет"`
([`_lib.sh:139`](../cgi-bin/_lib.sh:139)).

Для профиля **10** (антиспуф DNS) дополнительно есть `"is_dns_desync":true` и
`"dns_desync_enabled":bool` (блок `#Z2R_DNS_*` активен и порт 53 в
`NFQWS2_PORTS_UDP`; `config_mode_text dns_desync`) — на свежем конфиге
апстрима `true` (включён по умолчанию). Управление — тумблер
«Антиспуф DNS» в настройках WebUI (`setting=dns_desync_state`, то же ядро, что
у пункта 8 главного меню z2r — `menu_action_toggle_dns_desync`), 20 стратегий по мотивам
UDP-дурения QUIC/Discord: клоны ttl 8/12/14/16, паддинг pad 8/16/32, badsum,
ipfrag (по клону), repeats, udplen (паддинг оригинала). ipfrag+drop исключена —
дропает оригинал и на живых стендах полностью ломала резолв.

`max_strategy` для `config.default`: **1→43, 2→43, 3→43, 4→28, 5→32, 6→32,
7→20, 8→43, 9→8, 10→20** (см. `config_profile_max_strategy`).
Профили 8/9 — это fallback-блоки `#Z2R_FALLBACK_*` (TLS/HTTP).

Ошибок через `send_error` нет (при отсутствии runtime-либ — `500` + `{"error":"missing z2r runtime libs"}`).

---

## 1a. `GET /cgi-bin/state.cgi` → `api_state`

Агрегат для начальной инициализации webui: **один** CGI-процесс вместо ~15
отдельных запросов (`status`, `scopes`, все `settings`, `backups`). Параметры:
необязательный `scope` (как у `status.cgi`; ошибки идентичны).

```jsonc
{
  "status":   { /* payload status.cgi целиком */ },
  "version":  { /* см. ниже */ },
  "scopes":   { /* payload scopes.cgi целиком (client_scopes_json) */ },
  "tls_blob": { /* settings.cgi без setting= */ },
  "wg_blob":  { /* settings.cgi?setting=wg_blob */ },
  "wg_state": { /* settings.cgi?setting=wg_state */ },
  "fallback": { /* settings.cgi?setting=fallback */ },
  "udp_games":{ /* settings.cgi?setting=udp-games */ },
  "wssize_ramp": {"enabled":false,"mode":"full","scale":1,"googlevideo_ips":0,"googlevideo_local_collection":"unsupported"},
  "auto_mode":{ /* settings.cgi?setting=auto_mode */ },
  "hostlist": { /* settings.cgi?setting=hostlist */ },
  "rst_guard":{ /* settings.cgi?setting=rst_guard */ },
  "reasm":    { /* settings.cgi?setting=reasm */ },
  "quic443":  { /* settings.cgi?setting=quic443 */ },
  "dns_desync":{/* settings.cgi?setting=dns_desync */ },
  "ports":    { /* settings.cgi?setting=ports */ },
  "provider": { /* settings.cgi?setting=provider */ },
  "backups":  { /* GET backups.cgi (список) */ }
}
```

Секция `version` — версия nfqws2 (парсится из `nfqws2 --version`
хелпером `zapret2_version_short` в `lib/config.sh`, короткий вид
`v1.0.5.1-reasm-fix`, хеш и lua_compat_ver отбрасываются), установленная
версия zator/Web-панели (из
`/opt/zator/extra_strats/cache/deploy/version.env`, пишется tar-развёртыванием)
и флаг наличия обновления (сравнение sha с `latest.env`, который обновляет
лаунчер `z2r` или п.5 меню при проверке). `zapret2_version` приходит всегда,
когда найден бинарник (пустая строка — бинарника нет). Без `lib/deploy.sh`
на устройстве секция приходит с `"zator_version":"unknown"` и
`"update_available":false`:

```jsonc
"version": {
  "zapret2_version": "v1.0.5.1-reasm-fix",  // из nfqws2 --version (github/self-built)
  "zator_version": "deploy-20260901-1200",
  "zator_date": "2026-09-01 12:00",
  "webui_version": "deploy-20260901-1200",
  "webui_date": "2026-09-01 12:00",
  "tracking": "latest",          // latest | <тег релиза> — пин автообновления лаунчера
  "update_available": false,
  "latest_release": "1.4",       // номер релиза, к которому привязан rolling-latest (поле release в latest.json; пусто — проверок не было или старый кэш)
  "latest_zator_date": "",       // даты доступного обновления (пусто — проверки не было)
  "latest_webui_date": "",
  "config_date": "2026-09-01 12:00:37 UTC",       // дата «# Last modified» живого config
  "config_default_date": "2026-09-05 08:00:00 UTC", // дата эталонного config.default
  "config_update_pending": true    // true — config.default новее живого config (применение: CLI п.5 -> п.7)
}
```

Если отдельная секция не может быть собрана, она приходит как
`{"_error":"<текст>"}` (остальные секции не затрагиваются).

Фронтенд использует `state.cgi` при старте и по кнопкам «Обновить»;
точечные `settings.cgi?setting=…` — только для перепроверки после изменения
одной настройки.

---

## 2. `POST /cgi-bin/set-lock.cgi` → `api_set_lock`

Параметры: `profile` (обяз.), `strategy` (обяз.).

Валидация (порядок важен, [`_lib.sh:214`](../cgi-bin/_lib.sh:214)):

| Условие | Код | Сообщение |
| --- | --- | --- |
| `profile` не `^[1-9][0-9]*$` | `400 Bad Request` | `Некорректный профиль` |
| `strategy` не `^[0-9]+$` | `400 Bad Request` | `Некорректная стратегия` |
| авторотация включена, `profile` 1–4 | `409 Conflict` | `Профиль <N> управляется авторотацией TCP/HTTP. Сначала выключите авторотацию.` |
| `strategy != 0` и вне `[1..max]` | `400 Bad Request` | `Стратегия вне диапазона` |
| пустой `proto_list` | `400 Bad Request` | `Не удалось определить протокол профиля` |
| `profile_state_set_and_apply` упала | `500 Internal Server Error` | `Не удалось сохранить состояние профиля` |

Успех (`200 OK`):

```jsonc
{
  "ok": true
}
```

`set-lock` отвечает **быстро** (только запись состояния, без проверки):
долгий CGI упирается в таймаут httpd («Bad Gateway») и оставляет процессы.
Инлайн-проверка после применения делается отдельным запросом
[`check.cgi?profile=N`](#5-post-cgi-bincheckcgi--api_check) с фронтенда.

Формат `check` (для справки, теперь возвращает `check.cgi?profile=N`):

```jsonc
{
  "results": [
      {"label":"YouTube","target":"https://www.youtube.com/","tls12":1,"tls13":1,
       "verdict":"ok","text":"Сайт доступен: TLS работает, данные идут.",
     "tls12_detail":{"code":200,"proto":"HTTP/2","time":"0.8","ip":"203.0.113.1","state":"ok","text":"Есть ответ по TLS 1.2 (важно для ТВ и т.п.): HTTP/2 200 за 0.8 с"},
     "tls13_detail":{"code":200,"proto":"HTTP/2","time":"0.7","ip":"203.0.113.1","state":"ok","text":"Есть ответ по TLS 1.3 (важно в основном для всего современного): HTTP/2 200 за 0.7 с"},
     "download":{"code":206,"size":65536,"time":"1.2","state":"ok","text":"Данные: получено 65536 байт за 1.2 с (код 206)"},
     "v6":null}
    ]
  }
}
```

Структура `check.results` зависит от профиля
([`_lib.sh:180`](../cgi-bin/_lib.sh:180)):

| profile | label / target |
| --- | --- |
| 1 | `YouTube` / `https://www.youtube.com/` |
| 2 | `Googlevideo` / `https://<yt-cluster-domain>` |
| 3 | `Blocked Sites` / `https://meduza.io` |
| 4 | `Discord` / `https://discord.com/` |
| 5, 6 | `results: []` + `message`: «Для UDP-профиля быстрая TLS-проверка неприменима. Проверьте работу в браузере или приложении.» |
| 10 | `DNS антиспуф` / `nslookup deb.torproject.org @ 8.8.8.8` — серия из 3 проб с интервалом 1 с (`z2r_dns_check_series`, `Z2R_DNS_TRIES`/`Z2R_DNS_INTERVAL`, интервал целыми секундами): `ok` (хотя бы одна проба с A-записями из эталона torproject), `warn` (адреса есть, но не из эталона — набор ротируется), `fail` (все пробы: NXDOMAIN/таймаут/нет IPv4); текст итога со счётчиком «N из 3». Эталон — `Z2R_DNS_KNOWN_ADDRS` в `lib/netcheck.sh` |
| прочее | `results: []` |

Каждый элемент результата — общий формат проверки цели (см. [§5](#5-post-cgi-bincheckcgi--api_check)).
`tls12`/`tls13` —legacy-булевы (транспорт ответил любым HTTP-кодом), `verdict` —
`ok|warn|fail`, `download: null` — этап данных пропущен (не было 2xx/3xx на HEAD).

> Для профиля 6 дополнительно выполняется `service_zapret2 restart` (результат
> игнорируется) и правка голосовых портов в конфиге.

---

## 3. `POST /cgi-bin/clear-lock.cgi` → `api_clear_lock`

Параметры: `profile` (обяз.).

| Условие | Код | Сообщение |
| --- | --- |
| `profile` не `^[1-9][0-9]*$` | `400 Bad Request` | `Некорректный профиль` |
| авторотация включена, `profile` 1–4 | `409 Conflict` | `Профиль <N> управляется авторотацией TCP/HTTP. Сначала выключите авторотацию.` |
| пустой `proto_list` | `400 Bad Request` | `Не удалось определить протокол профиля` |
| apply упала | `500 Internal Server Error` | `Не удалось сбросить состояние профиля` |

Успех (`200 OK`):

```json
{ "ok": true }
```

Сбрасывает профиль в `auto` (удаляет запись из `profile.lock` и `locked.tsv`).
Для профиля 6 — restart + правка портов.

---

## 4. `POST /cgi-bin/service.cgi` → `api_service`

Параметры: `action` (обяз.).

| Условие | Код | Сообщение |
| --- | --- | --- |
| `action` не `start\|stop\|restart` | `400 Bad Request` | `Некорректное действие` |
| `service_zapret2` упала (нет init-скрипта / ненулевой код) | `500 Internal Server Error` | `Не удалось выполнить команду zapret2` |

Успех (`200 OK`):

```json
{ "ok": true }
```

`service_zapret2` ([`_lib.sh:125`](../cgi-bin/_lib.sh:125)) выбирает
`init.d/openwrt/zapret2`, иначе `init.d/sysv/zapret2`; если файла нет —
возвращает ненулевой код → `500`.

---

## 5. `POST /cgi-bin/check.cgi` → `api_check`

Параметры: необязательный `profile` (`1..9`) — проверка одной цели профиля
(`profile_check_json`, используется фронтендом после `set-lock.cgi`);
без параметра — полная проверка 5 целей (YouTube, Googlevideo,
Blocked Sites/meduza, Instagram, Discord). (Метод для этого эндпоинта не важен.)

Проверка выполняется движком `z2r_tls_*` из `lib/netcheck.sh` (единый модуль
с CLI-меню; `_lib.sh` его source-ит): для каждой цели параллельно пробуются
TLS 1.2 (`--tlsv1.2 --tls-max 1.2`) и TLS 1.3 (`--tlsv1.3`) — HEAD-запрос
(`curl -4 -s -L -k -I`: следует за редиректами, без проверки сертификата —
в CGI-окружении uhttpd нет CA-бандла и curl падает с rc=77), без тела,
`--connect-timeout 3 --max-time 5`, одна попытка; если хоть одна версия дала
2xx/3xx — докачка `Range: bytes=0-65535` (запрос до 64КБ, `--max-time 10`,
`--speed-limit 2048 --speed-time 1` — срезанный поток прерывается через 1 сек
простоя вместо ожидания полного таймаута, тоже `-L -k`) для проверки, что
данные реально идут (покрывает 1КБ/32КБ блоки
анализа DPI; байты считаются фактические — сервер может игнорировать Range;
докачка выполняется двумя параллельными попытками — DPI режет поток
выборочно, и успех второй при провале первой различает «иногда срезает»
(warn) и «срезает всегда» (fail); зависшая HEAD-версия добивается на первом
тике опроса ~0.3с после успеха второй).
Коды 4xx/5xx — сервер ответил, TLS пробит: итог ok (googlevideo на корневом
пути отдаёт 404 — это норма). 4 цели проверяются **последовательно**, по одной
(внутри цели версии TLS 1.2/1.3 — два параллельных curl); `get_yt_cluster_domain`
запрашивает реальный кластер googlevideo с `-4 -k --max-time 4` (двойной запрос,
fallback `rr2---sn-4g5ednly.googlevideo.com`).

Успех (`200 OK`):

```jsonc
{
  "results": [
    {"label":"YouTube","target":"https://www.youtube.com/","tls12":1,"tls13":1,
     "verdict":"ok","text":"Сайт доступен: TLS работает, данные идут.",
     "tls12_detail":{"code":200,"proto":"HTTP/2","time":"0.8","ip":"203.0.113.1","state":"ok","text":"Есть ответ по TLS 1.2 (важно для ТВ и т.п.): HTTP/2 200 за 0.8 с"},
     "tls13_detail":{"code":200,"proto":"HTTP/2","time":"0.7","ip":"203.0.113.1","state":"ok","text":"Есть ответ по TLS 1.3 (важно в основном для всего современного): HTTP/2 200 за 0.7 с"},
     "download":{"code":206,"size":65536,"time":"1.2","state":"ok","text":"Данные: получено 65536 байт за 1.2 с (код 206)"},
     "v6":null},
    {"label":"Blocked Sites","target":"https://meduza.io","tls12":0,"tls13":1,
     "verdict":"ok","text":"Сайт доступен: TLS работает, данные идут.",
     "tls12_detail":{"code":0,"proto":"-","time":"-","ip":"-","state":"tls","text":"Нет ответа по TLS 1.2 (важно для ТВ и т.п.) Ошибка TLS-рукопожатия. Проверьте доступность вручную. Возможно ошибка теста."},
     "tls13_detail":{"code":200,"proto":"HTTP/2","time":"0.9","ip":"203.0.113.2","state":"ok","text":"Есть ответ по TLS 1.3 (важно в основном для всего современного): HTTP/2 200 за 0.9 с"},
     "download":{"code":206,"size":65536,"time":"1.4","state":"ok","text":"Данные: получено 65536 байт за 1.4 с (код 206)"},
     "v6":{"tls12":1,"tls13":1,"verdict":"ok","text":"Сайт доступен: TLS работает, данные идут.",
     "tls12_detail":{"code":200,"proto":"HTTP/2","time":"0.8","ip":"2001:db8::1","state":"ok","text":"Есть ответ по TLS 1.2 (IPv6) (важно для ТВ и т.п.): HTTP/2 200 за 0.8 с"},
     "tls13_detail":{"code":200,"proto":"HTTP/2","time":"0.7","ip":"2001:db8::1","state":"ok","text":"Есть ответ по TLS 1.3 (IPv6) (важно в основном для всего современного): HTTP/2 200 за 0.7 с"},
     "download":{"code":206,"size":65536,"time":"1.2","state":"ok","text":"Данные: получено 65536 байт за 1.2 с (код 206)"}}}
  ]
}
```

Поля элемента:

| поле | значение |
| --- | --- |
| `tls12`/`tls13` | legacy-булевы: транспорт ответил любым HTTP-кодом (включая 404/405) |
| `verdict` | `ok` — сервер ответил: 2xx/3xx с данными, либо любой HTTP-код (4xx/5xx — сервер ответил, TLS пробит; googlevideo на корневом пути отдаёт 404 — это норма); `warn` — сайт отвечает только по TLS 1.2, либо поток срезается не каждый раз (первая докачка оборвалась, повтор прошёл); `fail` — обе версии не ответили транспортом либо данные не приходят |
| `text` | сводный текст вердикта (тот же, что печатает CLI-меню) |
| `tls12_detail`/`tls13_detail` | `code` (число, `0` = ответа нет), `proto` (например `HTTP/2`), `time` (сек), `ip`, `state` (`ok/http/aborted/dns/timeout/tls/conn/unsupported/none`; `aborted` — проверка этой версии остановлена, т.к. сайт уже ответил по другой), `text` |
| `download` | `null`, если этап пропущен; иначе `code`, `size` (байт), `time`, `state` (`ok/zero/cut/fail`), `text` |
| `v6` | `null`, если IPv6 нет или у домена нет AAAA (проверка по v6 не выполнялась); иначе тот же набор, что у элемента без `label`/`target`: `tls12`, `tls13`, `verdict`, `text`, `tls12_detail`/`tls13_detail` (тексты с пометкой IPv6), `download`. Общий `verdict`/`text` элемента — комбинированный (зелёная любая семья; «Сайт доступен только по IPv6 …» при красном v4) |

`get_yt_cluster_domain` делает `curl` к
`redirector.xn--ngstr-lra8j.com` (двойной запрос, fallback
`rr2---sn-4g5ednly.googlevideo.com`) — теперь тоже из `lib/netcheck.sh`.

Ошибок через `send_error` нет.

---

## 6. `GET/POST /cgi-bin/settings.cgi` → `api_tls_blob_*` / `api_wg_blob_*`

Единый эндпоинт настроек. Выбор ветви — по параметру `setting`
(и в `QUERY_STRING` для GET, и в теле для POST; разбирается
[`parse_params()`](../cgi-bin/_lib.sh:58), которая теперь понимает ключи
`setting`, `value`, `ip`, `mode` и `scale`).

### GET — чтение настроек

| `setting` | Функция | Возвращает |
| --- | --- | --- |
| _(отсутствует)_ или иное | `api_tls_blob_get` | TLS-блоб |
| `wg_blob` | `api_wg_blob_get` | WG-блоб + repeats |
| `wg_state` | `api_wg_state_get` | состояние WG (вкл/выкл) |
| `fallback` | `api_fallback_get` | состояние fallback ([§7](#7-fallback-безразборный-режим)) |
| `udp-games` | `api_udp_games_get` | состояние игрового UDP (профиль 7) |
| `h3_curl` | `api_h3_curl_get` | статус h3-curl (read-only, установка в CLI) |
| `wssize_ramp` | `api_wssize_ramp_get` | состояние, размер центрального списка Googlevideo, локальный DNS-сбор (`enabled`, `disabled`, `unsupported`), Full/Lite и scale |
| `auto_mode` | `api_auto_mode_get` | авторотация TCP/HTTP |
| `hostlist` | `api_hostlist_get` | режим фильтрации по спискам |
| `rst_guard` | `api_rst_guard_get` | защита от RST-инъекций |
| `reasm` | `api_reasm_get` | `--reasm-disable` |
| `quic443` | `api_quic443_get` | фейки QUIC на UDP 443 |
| `dns_desync` | `api_dns_desync_get` | антиспуф DNS, профиль 10 (UDP:53) |
| `ports` | `api_ports_get` | пользовательские порты NFQWS2 |
| `provider` | `api_provider_get` | провайдер (cache/provider.txt) |

`POST setting=wssize_ramp` принимает `value=0|1`, `mode=full|lite|wssize_not`,
`probe=data|any` и `scale=0..14`; probe применяется только для wssize_not,
его значение сохраняется при возврате к Full/Lite. Запрос проверяет Lua-профиль и файл модуля при включении, сохраняет
параметры и перезапускает zapret2, если процесс запущен.

**TLS** (`GET /cgi-bin/settings.cgi`):

```jsonc
{
  "current_mode": "maxru",            // maxru | fake_default_tls | mixed | "не определён"
  "current_blob": "tls_clienthello_1.bin",
  "available_blobs": ["tls_clienthello_1.bin", "...", "custom_blob/my_fake.bin"],
  // ^ «Свои блобы» (custom_blob/<файл>) из /opt/zator/files/fake/custom_blob —
  //   любые имена (валидация при загрузке), basename-паттерны не применяются
  "quic_blobs": ["quic_google.bin", "discord_udp_1.bin", "...", "custom_blob/my_udp.bin"],
  // ^ кандидаты профиля 5 (UDP) + «Свои блобы»
  "profile_blobs": {                  // per-profile переопределения (blob_override.tsv, 1-5+8)
    "1": "",                          // "" = как глобальный
    "2": "tls_clienthello_5.bin",     // файл слота z2r_prof_2
    "3": "",
    "5": "quic_google.bin",           // QUIC (UDP-блобы; fake_default_tls запрещён)
    "8": "fake_default_tls"           // встроенный блоб
  },
  "profile_modes": {                  // per-profile режим фейков (mode_override.tsv)
    "1": "classic",                   // classic = штатные блобы конфига (нет строки)
    "4": "clone"                      // clone = блоб maxru|fake_default_tls строится
                                      //         из ClientHello пользователя (locked.lua)
  },
  "profile_snis": {                   // SNI клона по профилям (sni_override.tsv)
    "1": "",                          // "" = невинный дефолт www.google.com
    "3": "vk.ru"                      // меняется в CLI-меню (п.16 -> SNI)
  },
  "profile_sizes": {                  // лимит клонов по профилям (clonesize.tsv)
    "1": "",                          // "" = без ограничения (граница ТСПУ 1200 Б)
    "4": "964"                        // клоны профиля режутся до «не больше N Б»
  },
  "profile_vers": {                   // 3-й байт сигнатуры фейков (blob_vers.tsv)
    "1": "",                          // "" = не задано (блоб 16 03 03, клон 16 03 03)
    "2": "03",                        // 01|02|03 — явный байт (файловый блоб и клоны); 04 не поддерживается nfqws2
    "8": "orig"                       // orig = исходные байты (без изменения)
  }
}
```

**WireGuard** (`GET /cgi-bin/settings.cgi?setting=wg_blob`):

```jsonc
{
  "current_blob": "wg_initial_fake_1.bin",
  "current_repeats": "10",            // строка; "" если стратегии WG нет в конфиге
  "available_blobs": ["wg_initial_fake_1.bin", "wg_initial_fake_2.bin", "...", "custom_blob/my_wg.bin"]
}
```

`available_blobs` — файлы `wg_initial_fake_*` из `/opt/zapret2/files/fake`
плюс «Свои блобы» `custom_blob/<файл>`
(как в [`menu_action_set_wg_blob`](../../lib/actions.sh:424)).

**WireGuard state** (`GET /cgi-bin/settings.cgi?setting=wg_state`):

```jsonc
{
  "state": "0",        // "1" = вкл, "0" = выкл, "" = блока #Z2R_WG_* нет в конфиге
  "enabled": false     // bool: state == "1"
}
```

Состояние определяется по наличию `--skip` перед `--filter-l7=wireguard` в блоке
`#Z2R_WG_BEGIN`/`#Z2R_WG_END` ([`_wg_state_get`](../cgi-bin/_lib.sh) ↔
[`backup_smart_wg_state`](../../lib/actions.sh:1287)).

**Режимы** (`GET ?setting=auto_mode|hostlist|rst_guard|reasm|quic443`):

```jsonc
// auto_mode
{ "state": "выключен", "enabled": false }   // state: "включен" | "выключен" | "неизвестно"
// hostlist
{ "state": "по листам", "auto": false }     // state: "авто" | "по листам" | "неизвестно"
// rst_guard
{ "state": "выключен", "enabled": false, "lua_available": true }  // lua_available: есть ли /opt/zator/lua/rst-guard.lua
// reasm
{ "state": "выключено", "enabled": false }  // state: "включено" | "выключено"
// quic443
{ "state": "выключены", "enabled": false }  // state: "включены" | "выключены"
```

**Порты** (`GET ?setting=ports`):

```jsonc
{
  "tcp": { "full": "8080,80,443", "user": ["8080"], "base": "80,443" },
  "udp": { "full": "443,51820",   "user": ["51820"], "base": "443" }
}
```

`user` — порты слева от якоря (TCP 80 / UDP 443), именно ими управляет WebUI.
`1026-65531` в UDP управляется тумблером игрового UDP и не удаляется через
`ports_remove`.

**Провайдер** (`GET ?setting=provider`):

```jsonc
{ "provider": "MTS - Moscow" }   // "Не определён" при пустом кэше
```

**Проверка обновлений** (`GET ?setting=update_check`) — единственное сетевое
действие панели: одиночный короткий fetch `latest.json` (curl 3с/8с, wget
fallback, `-k` как в TLS-чеках), обновляет кэш `latest.env` и возвращает
свежий вердикт. Установка/обновление остаются в CLI (п.5/лаунчер):

```jsonc
{
  "update_available": false,      // сравнение SHA из version.env и latest.env
  "release": "stable-20260910-1450",
  "latest_zator_date": "2026-09-10 14:50",
  "latest_webui_date": "2026-09-10 14:50",
  "checked_at": "2026-09-10 15:00",
  "error": ""                     // "Не удалось связаться с сервером обновлений"
}                                 // при сетевом сбое (кэш не трогается)
```

### Рекомендации провайдера — отдельный GET

`GET /cgi-bin/settings.cgi?setting=recommendations` загружается только на странице
«Стратегии», не входит в `state.cgi` или `status.cgi` и не меняет локи/настройки.
После смены провайдера страница отменяет прежний запрос и читает данные заново.

```json
{
  "provider": "MTS",
  "samples": 24,
  "minimum": 10,
  "generated_at": 1791200000,
  "status": "ready",
  "profiles": {
    "1": {
      "samples": 24,
      "top": [{"strategy": 7, "success_pct": 92, "samples": 12, "mode": "clone"}],
      "clone_recommended": true,
      "classic_pct": 60,
      "clone_pct": 90
    },
    "2": {"samples": 0, "top": [], "clone_recommended": false, "classic_pct": null, "clone_pct": null},
    "3": {"samples": 0, "top": [], "clone_recommended": false, "classic_pct": null, "clone_pct": null},
    "4": {"samples": 0, "top": [], "clone_recommended": false, "classic_pct": null, "clone_pct": null}
  }
}
```

- `status`: `ready | insufficient | unavailable | unknown_provider | stale`.
- `generated_at`: Unix timestamp в секундах. `stale` сохраняет старые валидные
  данные: UI показывает их с датой и предупреждением о недоступности сервера.
- При `samples < 10`/`insufficient` стратегии и clone-подсказки скрыты.
- `top`: до 3 стратегий по блоку 1/2/3/4; `success_pct` — доля зелёных результатов
  среди проверок данной стратегии, `samples` строки — число разных UUID,
  проверивших её (для RKN один UUID проверяет несколько доменов).
  `mode`: `classic | clone | mixed`. Это опыт сообщества, не гарантия работы.
- Номер подставляется только в форму, без сохранения или автоматического set-lock.
  Номера вне текущего `max_strategy` не предлагаются; обычный гейтинг сохраняется.
- Clone-подсказка зависит только от `clone_recommended` сервера и скрывается,
  если профиль уже в режиме clone; ссылка ведёт в `/settings/tls-blob`, без переключения.
- Другие профили не имеют рекомендаций supersweep.

**Dev:** fake-router возвращает явно помеченную «симуляция dev» ready-выборку,
не читает живую статистику. `POST /__dev/state` с
`{"recommendations_status":"insufficient"}` (также `ready`, `stale`, `unavailable`,
`unknown_provider`) переключает сценарий; `simulate_error:["settings"]` даёт HTTP 500.
Проверки: `node scripts/check-recommendations.mjs` из `webui-src/` и
`python webui-src/scripts/check-recommendations.py` из корня.

### Суперавтопрогон — отдельный read-only GET

`GET /cgi-bin/settings.cgi?setting=supersweep` → `api_supersweep_get`.
Ответ `200 OK`, `Cache-Control: no-store`. Не входит в агрегированный `state.cgi`,
читается только панелью на странице стратегий. Не запускает/отменяет прогон,
не делает сетевых проб, не меняет конфиг, локи или службы.

Базовая форма ответа при отсутствии прогонов:

```json
{
  "available": false, "state": "idle", "active": false, "source": "none",
  "started": 0, "updated": 0, "scope": "default", "phase": "",
  "completed": 0, "total": 0, "workers": [], "applied": [], "domains": []
}
```

- `state`: `idle | starting | running | applying | done | cancelled | interrupted`.
  `active` означает живой процесс незавершённого прогона; оставшийся статус
  `running` без владельца показывается как `interrupted`, не как работающий.
- `source`: `none | live | saved`. `live` — runtime-файлы, включая завершённый
  прогон; `saved` — атомарный `last-report.tsv` после утраты runtime-каталога.
- `started`, `updated` — Unix seconds из статуса. `scope` — область **этого
  прогона**, не выбранный сейчас фильтр групп; endpoint показывает общий последний
  прогон. `phase` — `yt | gv | ds | rkn` или пустая строка.
- `completed/total` — число проверок, для РКН это стратегии × домены, не число
  раундов. Полностью записанные строки прогресса суммируются по воркерам.
- `workers[]`: `name`, `label`, `profile` (number), `completed`, `total`, `ok`,
  `warn`, `fail` (numbers), `current_strategy` (number|null), `current_target`
  (string), `greens`, `warns`, `applied` (строки номеров через пробел / пустая).
  Списки зелёных/жёлтых вариантов публикуются по завершении соответствующей фазы.
- `applied[]`: `{kind:"profile"|"domain", target:string, strategy:number}` — только
  реально зафиксированное применение в этом прогоне. Не вычисляется из `best`
  и не отражает последующих ручных изменений локов.
- `domains[]`: `{domain:string, best_strategy:number|null,
  verdict:"ok"|"warn"|"fail", applied:number|null}` — наблюдавшиеся домены РКН.
  Найденный кандидат и применённый победитель — разные поля; при отмене или
  жёлтом результате кандидат может быть найден, но не применён.
- Недоступная библиотека Core: `503`; ошибка чтения отчёта: `500`, стандартный
  `{error:...}`. Панель сохраняет предыдущие данные, явно помечая их устаревшими.

**Dev:** fake-router по умолчанию возвращает `idle`; объект
`FakeRouterState.supersweep_report` доступен для тестовых сценариев без запуска
настоящего nfqws2 или изменения файлов `/opt`.

### Статус h3-curl — отдельный read-only GET

`GET /cgi-bin/settings.cgi?setting=h3_curl` → `api_h3_curl_get`.
Ответ `200 OK`, `Cache-Control: no-store`. Только чтение: детект тестового
curl с HTTP/3 из `lib/quic_media.sh` (env `Z2R_QUIC_CURL` → `/opt/bin/curl` →
наш `tools/bin/curl-h3-<arch>` → PATH). Установка/удаление выполняются в CLI
(п.5 -> п.11), сетевые инсталляции из CGI не делаются по дизайну. Фронтенд
показывает статус строкой в карточке профиля 5 (страница стратегий).

```jsonc
{ "found": true,  "path": "/opt/zator/tools/bin/curl-h3-i686", "arch": "i686" }
{ "found": false, "path": "", "arch": "i686" }
```

- Быстрый путь CGI: источаются только `quic_media.sh` (+`youtube_media.sh`);
  модуль необязательный — без него `503` («обновите Core zator»), панель
  молча скрывает строку.

**Dev:** fake-router возвращает `FakeRouterState.h3_curl`
(по умолчанию `found: true`, `curl-h3-i686`).

### Кастомные стратегии пользователя — `custom.cgi`

Эквивалент CLI (п.1 -> 14): просмотр/добавление/редактирование/включение/
удаление/импорт собственных `--lua-desync=` стратегий и применение к конфигу.
Валидация и нормализация — строго на бэкенде (`lib/custom_strategies.sh`):
whitelist символов/примитивов/ключей по транспорту, блобы — только объявленные
в конфиге; `--lua-desync=` и хвостовые `:strategy=N` срезаются (номера назначает
инжектор). Хранение: `extra_strats/cache/orchestra/custom_strategies.tsv`.

`GET /cgi-bin/custom.cgi[?block=p5]` → `api_custom_list`:

```jsonc
{
  "blocks": [ { "block": "tpl", "label": "TCP TLS (профили 1/2/3/8 — общий набор)",
                "profiles": "1 2 3 8", "transport": "tcp" }, "..." ],
  "strategies": [ { "id": 1, "block": "p5", "spec": "fake:blob=fakewgblob:...",
                    "enabled": true, "comment": "авторский QUIC",
                    "assigned": "" } ]  // assigned: "" = ещё не применялась
}
```

`POST /cgi-bin/custom.cgi` (`action=…`):

| `action` | параметры | Что делает |
| --- | --- | --- |
| `add` | `block=<tpl\|p4\|p5\|p6\|p7>&value=<spec>&comment=` | добавить (валидация строгая; ошибки — `400` с текстом валидатора) |
| `edit` | `id=<N>&block=&value=&comment=` | заменить spec/блок/комментарий; `assigned` сбрасывается |
| `enable` | `id=<N>&value=0\|1` | вкл/выкл запись (выключенные не инжектятся, нумерация сжимается) |
| `delete` | `id=<N>` | удалить (ID уплотняются) |
| `import` | `block=&text=<многострочно>` | по строке на запись, ≤256 (строки сверх лимита НЕ обрабатываются и считаются в `total` — фронтенд предупреждает); каждая строка — готовая стратегия `--lua-desync=…`, строка SUMMARY blockcheck2 (`… : nfqws2 …`) или команда `nfqws2 …` целиком: лишнее демона (`--blob/--payload/--lua-init`, `:strategy=N`) вырезается, необъявленные блобы переезжают на объявленные (гугловский `tlsgoogle` → `maxru` из живого конфига, `clone_www2` → `clone_vk`) с отчётом в `notes[]`; дубликаты (в партии и против имеющихся записей блока) пропускаются; `added/dups/skipped/errors[{line,reason}]/notes[]/total/limit` |
| `apply` | — | инжект в config (номера после максимума блока) + ремап локов + авто-рестарт |

Успех: `{ "ok": true, "apply_required": true }` (apply: `+ "restarted": true|false,
"restart_required": true`). Изменения живут в TSV сразу, в конфиг попадают только
по `apply` — фронтенд показывает счётчик неприменённых записей.

**Dev:** fake-router держит `FakeRouterState.custom_strategies` (одна демо-запись
QUIC), `apply` назначает номера 101+ и вызывает штатный `_apply_restart`.

### Пользовательские блобы — `blobs.cgi`

Страница «Блобы и SNI»: файлы блобов загружаются через браузер в
`/opt/zator/files/fake/custom_blob/` (каталог и `extra_strats/cache/orchestra/custom_blobs.tsv`
едут в бэкапах), декларации `--blob=ИМЯ:@…` инжектятся в config между
`#Z2R_CUSTOM_BLOBS_BEGIN/END` (сразу после штатных деклараций). Валидация имён/файлов —
на бэкенде (`lib/custom_blobs.sh`); имя не должно совпадать со штатным; переименование
правит ссылки на имя в «Своих стратегиях» (только пользовательские записи). Здесь же
живут SNI-настройки клон-режима (пул с автосменой, пин одного SNI, наборы имён).

`GET /cgi-bin/blobs.cgi`:

```jsonc
{
  "dir": "/opt/zator/files/fake/custom_blob",
  "blobs": [ { "id": 1, "name": "my_fake", "file": "my_fake.bin",
               "comment": "загружен из панели", "refs": 2 } ],
  "files": [ "my_fake.bin" ],   // что уже лежит в custom_blob/
  "stock": [ "maxru", "…" ],    // занятые (штатные) имена
  "config_dirty": true,         // TSV != секция #Z2R_CUSTOM_BLOBS в config
  "sni": {                      // null на Core без lib-хелперов пула (503 для POST)
    "profiles": [ { "id": "1", "title": "Профиль 1 — YouTube TCP",
                    "pin": "",                       // пин sni_override.tsv (побеждает пул)
                    "pool": "набор google (9 имён, по кругу, автосмена)",
                    "set": "google",                 // текущая @ссылка ("" = свой список/нет пула)
                    "policy": "rr",                  // rr (по кругу) | rand (случайно, без двух подряд)
                    "effective": [ "www.google.com", "…" ] } ],
    "sets": [ { "name": "google", "origin": "zator",   // sni_zator.txt — только просмотр
                "domains": [ "www.google.com", "…" ] },
              { "name": "my", "origin": "user",        // sni_user.txt — правится, в бэкапах
                "domains": [ "example.com" ] } ]
  }
}
```

`POST /cgi-bin/blobs.cgi` (`action=…`):

| `action` | параметры | Что делает |
| --- | --- | --- |
| `upload` | query `name=<файл.bin>` + **бинарное тело** (octet-stream, 1 Б…256 КиБ) | сохранить файл в `custom_blob/` и авто-создать декларацию (имя = файл без расширения, если свободно); тело читается в цикле до `Content-Length` (частичные чтения stdin не теряются); `{"ok":true,"file":…,"created":id\|null}` |
| `add` | `value=<имя>&file=<файл>&comment=` | добавить декларацию (файл должен быть загружен; имя свободно) |
| `edit` | `id=<N>&value=&file=&comment=` | изменить; смена имени правит ссылки в `custom_strategies.tsv` |
| `delete` | `id=<N>` | удалить запись + файл; блоб, на который ссылаются стратегии, — 400 |
| `apply` | — | инжект деклараций в config (`#Z2R_CUSTOM_BLOBS`) + переинжект «Своих стратегий» + авто-рестарт |
| `sni_pin` | `profile=<1..8>&value=<домен\|"">` | пин одного SNI (`sni_override.tsv`): пусто — сброс (снова работает пул). Без рестарта |
| `sni_pool_assign` | `profile&value=<имя набора>` | назначить набор профилю (строка `@имя` в `sni_pool.tsv`); набор — любой из sni_zator/sni_user |
| `sni_pool_custom` | `profile&list=<домены через \n/пробел>` | свой список профиля (полная замена строк, до 32) |
| `sni_pool_clear` | `profile` | убрать пул профиля (один SNI: пин или дефолт) |
| `sni_pool_policy` | `profile&value=rr\|rand` | политика чередования (`sni_pool_policy.tsv`): по кругу / случайно без двух подряд |
| `sni_set_write` | `name=<имя>&list=<домены>` | создать/заменить СВОЮ секцию `# set: имя` в sni_user.txt (одноимённая перекрывает проектную) |
| `sni_set_delete` | `name=<имя>` | удалить свою секцию; занятая @ссылкой или проектная — 400 |

Успех: `{ "ok": true, "apply_required": true }` (apply: `+ "restarted": true|false,
"restart_required": true`); SNI-действия — `{ "ok": true, "restarted": false,
"restart_required": false }` (TTL-кэш lua/sni-pool.lua ~2с, рестарт не нужен).

**Dev:** fake-router держит `FakeRouterState.custom_blobs`/`custom_blob_files`
(по умолчанию пусто), `apply` вызывает штатный `_apply_restart`; SNI-стейт —
`sni_pins`/`sni_pools`/`sni_custom`/`sni_policy`/`sni_user_sets` (дефолт 1/2 →
`@google`), zator-наборы google/rkn — константы мока.

### POST — применение настроек

Тело: `setting=<...>&value=<...>` (для портов/провайдера — свои ключи, см. ниже).

| `setting` | параметры | Что делает |
| --- | --- | --- |
| `tls_blob` | `fake_default_tls` \| `tls_*.bin` \| `custom_tls.bin` \| `custom_blob/<файл>` | смена TLS-блоба: `fake_default_tls` — вернуться на встроенный (декларация `--blob=maxru:@...` сохраняется для обратного переключения); файл — активировать внешний (`fake_default_tls`→`maxru` в ссылках стратегий + замена пути, path-agnostic `zapret2\|zator`); `custom_blob/<файл>` — «Свой блоб» из `/opt/zator/files/fake/custom_blob` (basename-паттерны не применяются — валидация при загрузке) |
| `tls_blob_profile` | `profile=1\|2\|3\|4\|5\|8&value=""\|fake_default_tls\|<файл>\|custom_blob/<файл>` | per-profile блоб: `""` — сброс к глобальному, `fake_default_tls` — встроенный (оба без рестарта, TTL-кэш locked.lua ~2с), файл — прописывается в декларацию слота `--blob=z2r_prof_N:@...` + строка `blob_override.tsv` (авто-рестарт, как глобальная смена). Профиль 5 (QUIC): кандидаты — только UDP-блобы (`quic_*.bin\|discord_udp_*.bin\|wg_initial_fake_*.bin\|stun*.bin`), `fake_default_tls` — 400. `custom_blob/<файл>` — «Свой блоб», принимается для любого профиля (формат имени проверяется, паттерны — нет) |
| `fake_mode` | `profile=1\|2\|3\|4\|8&value=classic\|clone` | режим фейков профиля (mode_override.tsv): `classic` — сброс строки (штатные блобы конфига), `clone` — блоб `maxru\|fake_default_tls` строится в рантайме из ClientHello пользователя с невинным SNI (sni_override.tsv или www.google.com). Без рестарта, TTL-кэш locked.lua ~2с |
| `clone_size` | `profile=1\|2\|3\|4\|8&value=""\|global\|<64..1200>` | лимит клон-пакетов профиля (clonesize.tsv): `""`/`global` — сброс (без ограничения, границу ТСПУ 1200 Б держит locked.lua), число — клоны режутся до «не больше N Б» согласованными группами расширений; резать не смогли — штатный блоб конфига. Без рестарта, TTL-кэш locked.lua ~2с |
| `tls_blob_ver` | `profile=1|2|3|4|8|all&value=""|01|02|03|alt|orig` | 3-й байт сигнатуры фейков профиля (файловый блоб слота и клоны CH, включая SNI-пул): `""` — не задано (блоб 16 03 03, клон 16 03 03), `01|02|03|alt` — явный байт / чередование 02↔03, `orig` — исходные байты (без изменения), `all` — сразу всем TLS-профилям (перезаписывает индивидуальные); декларация слота переписывается на подготовленную копию `files/fake/zver/prof<N>_<файл>` + строка `blob_vers.tsv`, авто-рестарт |
| `wg_blob` | `value=<wg_initial_fake_*>` | замена `--blob=fakewgblob:@.../<файл>` |
| `wg_repeats` | `value=<2..99>` | замена `blob=fakewgblob:repeats=N` |
| `wg_state` | `value=0\|1` | вкл/выкл стратегии WG (`--skip` перед `--filter-l7=wireguard`) |
| `fallback_state` | `value=0\|1` | вкл/выкл безразборного режима ([§7](#7-fallback-безразборный-режим)) |
| `udp_games_state` | `value=0\|1` | вкл/выкл игрового UDP (порты + `--skip`) |
| `auto_mode_state` | `value=0\|1` | вкл/выкл авторотации (`config_set_auto_mode` для config+config.default; авто-рестарт, если nfqws2 запущен) |
| `hostlist_state` | `value=0\|1` | `1`=autohostlist, `0`=hostlist (`backup_smart_set_hostlist` для config+config.default) |
| `rst_guard_state` | `value=0\|1` | вкл/выкл RST-guard (`backup_smart_set_rst_guard`) |
| `reasm_state` | `value=0\|1` | вкл/выкл `--reasm-disable` (`backup_smart_set_reasm`) |
| `quic443_state` | `value=0\|1` | вкл/выкл фейков QUIC 443 (`backup_smart_set_quic443`) |
| `dns_desync_state` | `value=0\|1` | вкл/выкл антиспуфа DNS, профиль 10 (`backup_smart_set_dns_desync` + порт 53 в `NFQWS2_PORTS_UDP` через `config_profile_dns_ports_apply`) |
| `ports_add` | `proto=tcp\|udp&value=<порты>` | добавить пользовательские порты (`ports_apply_add`; TCP синхронизирует `--filter-tcp` RKN) |
| `ports_remove` | `proto=tcp\|udp&value=<порт>` | удалить пользовательский порт (`ports_apply_remove`) |
| `provider_set` | `name=<строка>&city=<строка>` | ручная установка провайдера (`provider_set_manual`) |
| `provider_redetect` | — | переопределить провайдера по IP (`provider_force_redetect`, до ~20 с) |
| `client_scope` | `client_scope_enable=0|1`, `client_scope_mark_mask=0x...|`, `client_scope_mark_shift=0..31`, `client_scope_mark_max=0..255` | настройка scoped client mark; пустая/конфликтующая маска безопасно отключает scope |

Успех (`200 OK`):

```jsonc
{ "ok": true, "restarted": true|false }   // авто-рестарт zapret2, если он был запущен (_service_apply_restart)
// auto_mode_state: { "ok": true, "restarted": true|false, "state": "включен|выключен" }
// ports_add:       { "ok": true, "added": "8080,9000-9100", "skipped": "", "restarted": true|false }
// provider_*:      { "ok": true, "provider": "MTS - Moscow" }
// hostlist/rst_guard/reasm/quic443/dns_desync также возвращают актуальное "state"
// wg_blob/wg_repeats/wg_state принимают restart=0 — отложить рестарт (форма WG
// меняет до трёх настроек одним сабмитом и рестартит один раз, последним запросом)
// fake_mode:       { "ok": true, "restarted": false, "restart_required": false } — рестарта нет
// clone_size:      { "ok": true, "restarted": false, "restart_required": false } — рестарта нет
// tls_blob_profile: { "ok": true, "restarted": true|false, "restart_required": true|false }
// — restart_required=false: применено через TTL-кэш locked.lua (~2с), рестарта нет;
// restart_required=true: сменён файл слота z2r_prof_N, выполнен авто-рестарт
// (restarted отражает, был ли zapret2 запущен)
```

Ошибки режимов и портов:

| Условие | Код | Сообщение |
| --- | --- | --- |
| `value` не `0\|1` | `400` | `Некорректное значение: <value>` |
| `auto_mode=1` при включённом безразборе | `409 Conflict` | `Авторотация недоступна при включённом безразборном режиме. Сначала выключите безразборный режим.` |
| `auto_mode`: маркеры авторежима не найдены | `500` | `В <cfg> не найдены маркеры авторежима. Обновите конфиг через CLI (пункт 5 главного меню).` |
| `rst_guard=1` без `/opt/zator/lua/rst-guard.lua` | `500` | `Файл rst-guard.lua отсутствует на устройстве. Включите защиту один раз через CLI (пункт 18)...` |
| `reasm`: нет `NFQWS2_OPT="` | `500` | `Не найден блок NFQWS2_OPT в конфиге. Обновите конфиг через CLI (пункт 5 главного меню).` |
| `quic443`: нет блока `#Z2R_QUIC443_*` | `500` | `Блок QUIC (UDP443) не найден в конфиге. Обновите конфиг через CLI (пункт 5 главного меню).` |
| `dns_desync`: нет блока `#Z2R_DNS_*` | `500` | `Блок DNS (UDP:53) не найден в конфиге. Обновите конфиг через CLI (пункт 5 главного меню).` |
| `ports_add`: `proto` не tcp/udp | `400` | `Некорректный протокол: <proto>` |
| `ports_add`: ничего не добавлено | `400` | `Ничего не добавлено (некорректные значения или дубликаты): <список>` |
| `ports_remove`: UDP `1026-65531` | `400` | `Диапазон 1026-65531 управляется переключателем игрового UDP на вкладке Настройки` |
| `ports_remove`: порта нет в пользовательских | `400` | `Порт не найден среди добавленных: <порт>` |
| `provider_set` без имени | `400` | `Укажите название провайдера` |
| неизвестный `setting` | `400` | `Неизвестная настройка` |

Ошибки WG и TLS-блоба (`400 Bad Request` / `500 Internal Server Error`):

| Условие | Код | Сообщение |
| --- | --- | --- |
| `wg_blob`: имя не `wg_initial_fake_*` | `400` | `Некорректное значение блоба: <name>` |
| `wg_blob`: файла нет в fake/ | `400` | `Файл блоба не существует: <name>` |
| `wg_blob`: нет `--blob=fakewgblob:@...` в конфиге | `500` | `Стратегия WireGuard не найдена в конфиге (нет --blob=fakewgblob:@...)` |
| `wg_repeats`: не число / вне `2..99` | `400` | `Некорректное значение repeats` / `Значение repeats должно быть от 2 до 99` |
| `wg_repeats`: нет `blob=fakewgblob:repeats=` в конфиге | `500` | `Стратегия WireGuard не найдена в конфиге (нет blob=fakewgblob:repeats=)` |
| `wg_state`: нет блока `#Z2R_WG_*` в конфиге | `500` | `Стратегия WireGuard не найдена в конфиге (нет блока #Z2R_WG_*)` |

> sed-замены 1:1 повторяют CLI-функции
> [`menu_action_set_wg_blob`](../../lib/actions.sh:424) и
> [`menu_action_wg_repeats`](../../lib/actions.sh:372) (пункт 19 меню).
> Вкл/выкл стратегии WG (`wg_state`) повторяет
> [`menu_action_toggle_wireguard_fake`](../../lib/actions.sh:340) ↔
> [`backup_smart_set_wireguard`](../../lib/actions.sh:1242) (пункт 19 меню).

---

---

## 7. Fallback (безразборный режим)

Безразборный режим (fallback) — профили **8 (TLS)** и **9 (HTTP)**, блоки
`#Z2R_FALLBACK_BEGIN`/`#Z2R_FALLBACK_END` и `#Z2R_FALLBACK_HTTP_BEGIN`/`#Z2R_FALLBACK_HTTP_END`
в `config.default`.

### Механизм фиксации стратегии (важно)

Выбор стратегии fallback **не хранится в config-блоке**. Config содержит набор
стратегий (`--lua-desync=...:strategy=N`) и runtime-переключатель
`--lua-desync=circular_locked:key=8` / `key=9`. Реальная активная стратегия
определяется в рантайме: `circular_locked` читает orchestra-lock из
**`locked.manual.tsv`** (см. [`profile_config_orch_set`](../../lib/config.sh:461),
который перенаправляет 8/9 с `locked.tsv` на `locked.manual.tsv`).

Поэтому фиксация стратегии 8/9 — **lock-file based**, как и у обычных профилей:

| Действие | Куда пишет |
| --- | --- |
| `set-lock.cgi` / `clear-lock.cgi` (карточки стратегий) | `profile.lock` + `locked.manual.tsv` (`profile_state_set_and_apply`) |

`current_lock` для 8/9 читается через `profile_state_display` (сначала
`profile.lock`, затем orchestra-lock). Фейк-сервер воспроизводит это 1:1:
профили 8/9 пишут/читают `locked.manual.tsv`.

> Включение/выключение режима (`--skip` в блоках) — отдельный механизм:
> `api_fallback_state_set` вызывает общий сеттер [`backup_smart_set_fallback`](../../lib/actions.sh)
> для config+config.default (паритет с CLI `toggle_fallback_mode`), с guard'ом
> авторотации. Он правит config, а не lock-файлы.

### GET `/cgi-bin/settings.cgi?setting=fallback` → `api_fallback_get`

```jsonc
{
  "state": "выключен",          // "включен" | "выключен" | "недоступен" (авторотация вкл) | "неизвестно"
  "enabled": false              // bool: state == "включен"
}
```

### POST `/cgi-bin/settings.cgi`

| `setting` | параметры | что делает |
| --- | --- | --- |
| `fallback_state` | `value=0\|1` | вкл/выкл режима (`--skip` в блоках, config+config.default) |

Стратегии профилей 8/9 фиксируются через общий `set-lock.cgi`
(`profile=8|9&strategy=N`), не через settings.cgi.

| Условие | Код | Сообщение |
| --- | --- | --- |
| `value` не `0\|1` | `400` | `Некорректное значение: <value>` |
| авторотация включена | `409 Conflict` | `Безразборный режим недоступен при включённой авторотации TCP/HTTP. Сначала выключите авторотацию.` |

Успех: `{"ok":true,"restarted":true|false}`.

Блокировка взаимная: включить `auto_mode_state=1` при включённом безразборе тоже
нельзя — `409 Conflict` (см. таблицу ошибок режимов в §6).

---

## 8. `GET/POST /cgi-bin/domains.cgi` → `api_domains_list` / `api_domains_action`

Управление четырьмя списками доменов (порт пункта 6 CLI-меню `z2r.sh` →
[`lib/strategies.sh`](../../lib/strategies.sh)). Все операции — локальные копии
CLI-логики в [`_lib.sh`](../cgi-bin/_lib.sh) (`netrogat_file`, `custom_rkn_file`,
`rkn_substring_file`, `netrogat_substring_file`, `z2r_normalize_domain`, `_domain_list_*`,
`_custom_rkn_remove_domain`), см. [High-Risk Areas](../../AGENTS.md) про синхронизацию
с CLI.

### Списки и их файлы

| `list` | файл | `kind` | назначение |
| --- | --- | --- | --- |
| `netrogat` | `/opt/zator/lists/netrogat.txt` | `domain` | исключения (`--hostlist-exclude`) |
| `custom_rkn` | `/opt/zator/extra_strats/TCP_Custom.txt` | `domain` | RKN-домены с per-domain стратегией |
| `substring` | `/opt/zator/extra_strats/TCP_RKN_domains_by_substring.txt` | `substring` | подстроки имени (без нормализации) |
| `netrogat_substring` | `/opt/zator/lists/netrogat_substrings.txt` | `substring` | подстроки-исключения (lua `exclude_substrings`, без нормализации) |

> Списки подхватываются nfqws2 runtime — **перезапуск сервиса не требуется**
> для add/remove/import/clear. Per-domain стратегия для `custom_rkn` пишется в
> `locked.tsv` (`orch_locked_set "$domain" "tls" "$N"`), как в CLI.

### GET `/cgi-bin/domains.cgi?list=<name>` → `api_domains_list`

Параметр `list` — один из `netrogat|custom_rkn|substring|netrogat_substring`. Неизвестное имя →
`400` `Неизвестный список`.

```jsonc
// netrogat / substring
{
  "list": "netrogat",
  "title": "Исключения (netrogat.txt)",
  "description": "Домены, исключаемые из обработки zapret2 (--hostlist-exclude).",
  "kind": "domain",
  "is_custom_rkn": false,
  "max_strategy": 0,
  "items": [{"value": "pinterest.com"}, {"value": "avito.ru"}]
}

// custom_rkn — каждому домену сопоставлена стратегия из locked.tsv (0 = авто)
{
  "list": "custom_rkn",
  "title": "TCP_Custom (RKN-домены)",
  "description": "...",
  "kind": "domain",
  "is_custom_rkn": true,
  "max_strategy": 30,                       // orch_max_strategy_for_profile 3 (fallback 19)
  "items": [{"value": "meduza.io", "strategy": 5}, {"value": "dw.com", "strategy": 0}]
}
```

> Самолечение (custom_rkn): перед чтением списка домены, дожившие в
> `locked.tsv`, но отсутствующие в `TCP_Custom.txt` (список мог быть затёрт
> старым обновлением), возвращаются в список — `custom_rkn_restore_from_locks()`
> из `lib/strategies.sh`. Доменные строки лока: первое поле не число и не
> `mark:*`, содержит букву.

### POST `/cgi-bin/domains.cgi`

| `action` | параметры | что делает | ответ |
| --- | --- | --- | --- |
| `add` | `list&domain` | нормализация (для `domain`), дедупликация | `{"ok":true,"duplicate":false\|true}`; для `custom_rkn` дополнительно `"check":{...}` |
| `remove` | `list&domain` | удаление; для `custom_rkn` — чистка `locked.tsv` tls/http/udp | `{"ok":true}` |
| `rename` | `list&domain&new_domain` | замена записи на месте (та же строка списка) во всех четырёх списках; для `kind=domain` нормализация `new_domain`, для подстрок — обрезка пробелов; для `custom_rkn` локи (default + per-mark) переименовываются | `{"ok":true,"domain":"<new>"}`; запись равна себе — no-op `{"ok":true,"domain":"<old>"}` |
| `import` | `list&domain=<многострочник>` | построчно: нормализация+дедуп | `{"ok":true,"added":N,"duplicates":N,"skipped":N}` |
| `clear` | `list` | `: > file`; для `custom_rkn` — очистка per-domain локов | `{"ok":true,"cleared":N}` |
| `set_strategy` | `list=custom_rkn&domain&strategy=N` | `orch_locked_set domain tls N` (1..max) + проверка домена | `{"ok":true,"strategy":N,"check":{...}}` |
| `clear_strategy` | `list=custom_rkn&domain` | `orch_locked_clear domain tls` (возврат к авто) | `{"ok":true}` |
| `check` | `list=custom_rkn&domain` | быстрая проверка `https://<domain>/` движком `z2r_tls_*` из `lib/netcheck.sh` (как в CLI при подборе стратегии) | `{"ok":true,"check":{...}}` |

`"check"` — тот же формат, что у [`check.cgi`](#5-post-cgi-bincheckcgi--api_check):
`{"results":[{...одна цель...}]}` с `verdict`/`text`/`tls12_detail`/`tls13_detail`/
`download` (label = домен). WebUI показывает его при добавлении домена, в панели
«Подобрать» после каждой применённой стратегии и по кнопке «Проверить» у строки —
тексты включают подсказку «Проверьте доступность вручную. Возможно ошибка теста.».

**Коды ошибок (400 Bad Request):**

| условие | сообщение |
| --- | --- |
| неизвестный `list` | `Неизвестный список` |
| `add` без `domain` | `Не указан домен` |
| `add` невалидный домен (`kind=domain`) | `Некорректный домен: <value>` |
| `add` пустая подстрока (`kind=substring`) | `Пустая подстрока` |
| `set_strategy` на не-custom_rkn | `Стратегия применяется только к TCP_Custom` |
| `set_strategy` домена нет в списке | `Домена нет в списке` |
| `set_strategy` вне диапазона | `Стратегия вне диапазона (1..<max>)` |
| `set_strategy` не число | `Некорректная стратегия` |
| `rename` без `domain` | `Не указан домен` |
| `rename` невалидный `new_domain` (`kind=domain`) | `Некорректный домен: <value>` |
| `rename` пустая подстрока (`kind=substring`) | `Пустая подстрока` |
| `rename` записи нет в списке | `Записи нет в списке` |
| `check` на не-custom_rkn | `Проверка применяется только к TCP_Custom` |
| `check` без `domain` | `Не указан домен` |
| неизвестный `action` | `Неизвестное действие: <action>` |

**409 Conflict** (взаимоисключение с автосбором списков):

| условие | сообщение |
| --- | --- |
| `add`/`import` в `custom_rkn` или `substring` при `hostlist=авто` | `Автосбор списков включён: домены RKN zapret2 определяет автоматически. Выключите автосбор в настройках, чтобы пополнять список вручную.` |
| `rename`, если `new_domain` уже есть в списке | `Запись <new_domain> уже есть в списке` |

Списки исключений (`netrogat`, `netrogat_substring`) ограничению не подлежат;
`remove`/`clear`/`set_strategy` доступны всегда.

Метод не из {GET,POST} → `405` `Метод не поддерживается`.

> Ответы доменных действий **не содержат** `restarted` (списки не требуют
> рестарта). В отличие от `set-lock.cgi`, `set_strategy` для домена меняет только
> `locked.tsv`, который читается Lua-стороной runtime.

---

## 9. `GET/POST /cgi-bin/backups.cgi` → `api_backups_*`

Бэкапы: список архивов, создание, скачивание, удаление и импорт. Восстановление —
только CLI (пункт 21 меню). Все операции используют общие ядра из
[`lib/actions.sh`](../../lib/actions.sh) (тот же код, что и CLI): архив `.tar` в
`/opt/zator_backup` с config, списками доменов и lock-файлами.

### GET → `api_backups_list`

```jsonc
{
  "items": [
    { "name": "z2r_backup_20260820_141857.tar", "size": 16896, "date": "2026-08-20 14:18:57" }
  ]
}
```

`date` разбирается из имени файла (`z2r_backup_YYYYmmdd_HHMMSS.tar`), `size` —
байты.

### GET `?action=download&name=<архив>` → `api_backups_download`

Бинарный ответ: `Content-Type: application/x-tar`,
`Content-Disposition: attachment; filename="<архив>"`, тело — байты tar-архива.
Фронтенд скачивает обычной навигацией по ссылке (без fetch).

| Условие | Код | Сообщение |
| --- | --- | --- |
| нет `name` | `400` | `Не указано имя файла` |
| архив не найден / имя мимо шаблона | `404` | `Бэкап не найден` |

### POST → `api_backups_create`

Тело: `action=create`.

| Условие | Код | Сообщение |
| --- | --- | --- |
| `action` не `create`/`delete` | `400` | `Неизвестное действие` |
| `backup_create_core` упала | `500` | `Не удалось создать бэкап` |

Успех: `{"ok":true,"name":"z2r_backup_<ts>.tar"}`.

### POST `action=delete&name=<архив>` → `api_backups_delete`

| Условие | Код | Сообщение |
| --- | --- | --- |
| нет `name` | `400` | `Не указано имя файла` |
| архив не найден / имя мимо шаблона | `404` | `Бэкап не найден` |

Успех: `{"ok":true,"name":"<архив>"}`. Имя валидируется ядром
`backup_resolve_archive` (шаблон `z2r_backup_*.tar` + присутствие в списке
каталога — path traversal исключён).

### POST `?action=upload&name=<оригинальное имя>` → `api_backups_upload`

Тело — сырые байты tar-архива (`Content-Type: application/x-tar`), не
url-encoded: `parse_params` в этом случае не вызывается. Лимит — 32 МБ.

| Условие | Код | Сообщение |
| --- | --- | --- |
| пустое тело / `CONTENT_LENGTH=0` | `400` | `Пустой файл` |
| тело больше 32 МБ | `413` | `Файл слишком большой (максимум 32 МБ)` |
| принято меньше байт, чем заявлено | `400` | `Файл получен не полностью` |
| не tar или без ожидаемых записей | `400` | `Файл не является архивом бэкапа` |

Успех: `{"ok":true,"name":"<итоговое имя>"}`. Итоговое имя выбирает ядро
`backup_import_core`: оригинальное, если оно строго
`z2r_backup_YYYYmmdd_HHMMSS.tar` и не занято, иначе `z2r_backup_<ts>.tar`
(при коллизии — суффикс `_N`). Архив обязан содержать `config` или файлы из
`lists/` / `extra_strats/`.

Метод не из {GET,POST} → `405` `Метод не поддерживается`.

---

## Что фронтенд реально вызывает (`app.js`)

| Вызов | Метод | Тело |
| --- | --- | --- |
| [`api('/cgi-bin/status.cgi')`](../app.js:292) | GET | — |
| [`api('/cgi-bin/set-lock.cgi', POST)`](../app.js:215) | POST | `profile=<id>&strategy=<n>` |
| [`api('/cgi-bin/clear-lock.cgi', POST)`](../app.js:232) | POST | `profile=<id>` |
| [`api('/cgi-bin/service.cgi', POST)`](../app.js:322) | POST | `action=<start\|stop\|restart>` |
| [`api('/cgi-bin/check.cgi', POST)`](../app.js:347) | POST | — |
| [`api('/cgi-bin/settings.cgi')`](../app.js:411) | GET | — (TLS-блоб) |
| [`api('/cgi-bin/settings.cgi?setting=wg_blob')`](../app.js:484) | GET | — (WG-блоб + repeats) |
| [`api('/cgi-bin/settings.cgi?setting=wg_state')`](../app.js) | GET | — (состояние WG вкл/выкл) |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js:421) | POST | `setting=tls_blob&value=<blob>` |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js:493) | POST | `setting=wg_blob&value=<wg_initial_fake_*>` |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js:500) | POST | `setting=wg_repeats&value=<2..99>` |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js) | POST | `setting=wg_state&value=<0\|1>` |
| [`api('/cgi-bin/settings.cgi?setting=fallback')`](../app.js) | GET | — (состояние fallback) |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js) | POST | `setting=fallback_state&value=<0\|1>` |
| [`api('/cgi-bin/settings.cgi?setting=auto_mode\|hostlist\|rst_guard\|reasm\|quic443', GET)`](../app.js) | GET | — (тумблеры «Режим работы») |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js) | POST | `setting=auto_mode_state\|hostlist_state\|rst_guard_state\|reasm_state\|quic443_state&value=<0\|1>` |
| [`api('/cgi-bin/settings.cgi?setting=ports')`](../app.js) | GET | — (порты NFQWS2) |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js) | POST | `setting=ports_add\|ports_remove&proto=tcp\|udp&value=<порты>` |
| [`api('/cgi-bin/settings.cgi?setting=provider')`](../app.js) | GET | — (провайдер) |
| [`api('/cgi-bin/settings.cgi', POST)`](../app.js) | POST | `setting=provider_set&name=<...>&city=<...>` / `setting=provider_redetect` |
| [`api('/cgi-bin/backups.cgi')`](../app.js) | GET | — (список бэкапов) |
| [`api('/cgi-bin/backups.cgi', POST)`](../app.js) | POST | `action=create` |
| `location /cgi-bin/backups.cgi?action=download&name=...` | GET | — (скачивание архива) |
| [`api('/cgi-bin/backups.cgi', POST)`](../app.js) | POST | `action=delete&name=<архив>` |
| [`api('/cgi-bin/backups.cgi?action=upload&name=...', POST)`](../app.js) | POST | raw tar (тело — `File`) |
| [`api('/cgi-bin/set-lock.cgi', POST)`](../app.js) | POST | `profile=<8\|9>&strategy=<n>` (карточки fallback) |
| [`api('/cgi-bin/clear-lock.cgi', POST)`](../app.js) | POST | `profile=<8\|9>` (сброс карточки fallback) |
| [`api('/cgi-bin/domains.cgi?list=...')`](../app.js:987) | GET | — (содержимое списка доменов) |
| [`api('/cgi-bin/domains.cgi', POST)`](../app.js:991) | POST | `list=<n>&action=add\|remove\|import\|clear\|set_strategy\|clear_strategy\|check&domain=<...>&strategy=<n>` |

Статика: `index.html`, `styles.css`, `app.js` (отдаются как есть).

> Провайдер теперь реально читается из `cache/provider.txt` (`_provider_cache_text`)
> и отображается в статусе и панели «Провайдер». Флаг `--provider` фейк-сервера
> задаёт стартовое значение; `provider_set`/`provider_redetect` меняют его.
