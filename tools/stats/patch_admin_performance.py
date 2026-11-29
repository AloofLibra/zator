#!/usr/bin/env python3
"""Apply the tab-loading and Redis batching fixes to the live Z4R dashboard."""
import argparse
from datetime import datetime, timezone
from pathlib import Path
import shutil


def replace_once(path, old, new, marker=None):
    text = path.read_text(encoding="utf-8")
    if marker and marker in text:
        return False
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"expected one patch anchor in {path}, found {count}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")
    return True


def replace_or_insert_once(path, old, anchor, new, marker):
    text = path.read_text(encoding="utf-8")
    if marker in text:
        return False
    if old in text:
        return replace_once(path, old, new, marker)
    return replace_once(path, anchor, new + anchor, marker)


def patch(root):
    files = {
        "redis": root / "opt/z4r-stats/server_redis.py",
        "dashboard": root / "opt/z4r-dashboard/dashboard.py",
        "app": root / "opt/z4r-dashboard/app.js",
        "html": root / "opt/z4r-dashboard/index.html",
    }
    for path in files.values():
        if not path.is_file():
            raise FileNotFoundError(path)

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    for path in files.values():
        shutil.copy2(path, path.with_name(path.name + ".bak-adminperf-" + stamp))

    replace_once(files["redis"], '''def load_supersweep_runs(limit=50):
    runs = []
    for run_id in rdb.lrange(SUPERSWEEP_RUNS_KEY, 0, limit - 1):
        data = rdb.hgetall(SUPERSWEEP_RUN_PREFIX + run_id)
        if not data:
            continue
        try:
            summary = json.loads(data.get("summary", "{}"))
        except ValueError:
            summary = {}
        data["summary"] = summary
        runs.append(data)
    return runs
''', '''def load_supersweep_runs(limit=50):
    run_ids = rdb.lrange(SUPERSWEEP_RUNS_KEY, 0, limit - 1)
    if not run_ids:
        return []
    pipe = rdb.pipeline(transaction=False)
    for run_id in run_ids:
        pipe.hgetall(SUPERSWEEP_RUN_PREFIX + run_id)
    runs = []
    for data in pipe.execute():
        if not data:
            continue
        try:
            summary = json.loads(data.get("summary", "{}"))
        except ValueError:
            summary = {}
        data["summary"] = summary
        runs.append(data)
    return runs
''', marker="    pipe = rdb.pipeline(transaction=False)\n    for run_id in run_ids:")

    replace_once(files["dashboard"], "googlevideo_module = None\n", "googlevideo_module = None\ngooglevideo_cache_lock = threading.Lock()\ngooglevideo_cache = {'at': 0, 'data': None}\n", marker="googlevideo_cache_lock = threading.Lock()")
    replace_once(files["dashboard"], '''def googlevideo_data():
    if googlevideo_module is None:
        return {"generated_at": int(time.time()), "max_age": 0, "domain_count": 0, "ip_count": 0, "domains": [], "cidrs": []}
    try:
        return googlevideo_module.domain_summary(legacy.rdb)
    except Exception:
        logging.exception('googlevideo dashboard data unavailable')
        return {"generated_at": int(time.time()), "max_age": 0, "domain_count": 0, "ip_count": 0, "domains": [], "cidrs": []}
''', '''def googlevideo_data():
    if googlevideo_module is None:
        return {"generated_at": int(time.time()), "max_age": 0, "domain_count": 0, "ip_count": 0, "domains": [], "cidrs": []}
    with googlevideo_cache_lock:
        now = time.time()
        if googlevideo_cache['data'] is not None and now - googlevideo_cache['at'] < 60:
            return googlevideo_cache['data']
        try:
            data = googlevideo_module.domain_summary(legacy.rdb)
        except Exception:
            logging.exception('googlevideo dashboard data unavailable')
            data = {"generated_at": int(now), "max_age": 0, "domain_count": 0, "ip_count": 0, "domains": [], "cidrs": []}
        googlevideo_cache.update(at=now, data=data)
        return data
''', marker="now - googlevideo_cache['at'] < 60")
    replace_once(files["dashboard"], "'googlevideo':googlevideo_data(),'records':current", "'googlevideo':googlevideo_data() if params.get('tab', 'all') == 'all' else None,'records':current", marker="'googlevideo':googlevideo_data() if params.get('tab', 'all') == 'all' else None")

    replace_once(files["dashboard"], "import io\n", "import io\nimport ipaddress\n", marker="import ipaddress\n")
    replace_once(files["dashboard"], "def csv_safe(value):\n", '''def project_tab_data(data, tab):
    fields = {
        'overview': ('summary', 'attention'),
        'strategies': ('summary', 'strategies', 'matrix', 'heatmap'),
        'platforms': ('summary', 'platforms', 'versions', 'features'),
        'runs': ('summary', 'runs'),
        'quality': ('summary', 'quality', 'records'),
    }[tab]
    result = {'tab': tab}
    for key in ('generated_at', 'filters', 'options', 'notes', *fields):
        if key in data:
            result[key] = data[key]
    if tab == 'overview':
        result['series'] = {key: data['series'][key] for key in ('runs', 'telemetry', 'services')}
    elif tab == 'platforms':
        result['series'] = {'snapshots': data['series']['snapshots']}
    return result


def csv_safe(value):
''', marker="def project_tab_data(data, tab):")

    replace_once(files["dashboard"], """        if path in ('/zator/admin/api','/zator/admin/export.csv'):
            records,runs = sources()
            first_day,last_day,_,_ = bounds(params,int(time.time()))
            history = load_snapshots(HISTORY,first_day,last_day,params) if path.endswith('/api') else []
            data = build_data(records,runs,params,history)
            data['summary']['snapshot_started_at'] = history_started_at(HISTORY)
            if snapshot_error: data['notes'].append(snapshot_error)
            if path.endswith('/api'):
                self.send(200,data)
                return
""", """        if path in ('/zator/admin/api','/zator/admin/export.csv'):
            tab = params.get('tab', 'all') if path.endswith('/api') else 'all'
            if tab not in ('all', 'overview', 'strategies', 'platforms', 'runs', 'quality', 'googlevideo'):
                raise ValueError('Неизвестная вкладка')
            if tab == 'googlevideo':
                self.send(200,{'tab':tab,'generated_at':int(time.time()),'googlevideo':googlevideo_data()})
                return
            records,runs = sources()
            first_day,last_day,_,_ = bounds(params,int(time.time()))
            history = load_snapshots(HISTORY,first_day,last_day,params) if path.endswith('/api') and tab in ('all','platforms') else []
            data = build_data(records,runs,params,history)
            if tab in ('all','platforms'):
                data['summary']['snapshot_started_at'] = history_started_at(HISTORY)
            if snapshot_error: data['notes'].append(snapshot_error)
            if path.endswith('/api'):
                self.send(200,data if tab == 'all' else project_tab_data(data,tab))
                return
""", marker="tab = params.get('tab', 'all') if path.endswith('/api') else 'all'")

    replace_once(files["app"], "function endpoint(path, extra = {}) { return `/zator/admin/${path}?${params({ ...(path === 'export.csv' ? state.applied || {} : {}), ...extra })}`; }", "function endpoint(path, extra = {}) { return `/zator/admin/${path}?${params({ ...(path === 'api' ? { tab: state.tab } : {}), ...(path === 'export.csv' ? state.applied || {} : {}), ...extra })}`; }", marker="path === 'api' ? { tab: state.tab }")
    replace_once(files["app"], """      if (!data || !data.summary || !data.series || !Array.isArray(data.runs)) throw new Error('Ответ API не соответствует контракту.');
      state.data = data;
      state.applied = { ...requestedFilters, ...data.filters };
      state.selected = state.selected.filter(value => data.runs.some(run => run.id === value));
      options(data); render();
""", """      if (!data || data.tab !== state.tab || (state.tab !== 'googlevideo' && (!data.summary || !data.options)) || (state.tab === 'overview' && !data.series) || (state.tab === 'platforms' && !data.series)) throw new Error('Ответ API не соответствует контракту вкладки.');
      state.data = data;
      state.applied = { ...requestedFilters, ...data.filters };
      if (Array.isArray(data.runs)) state.selected = state.selected.filter(value => data.runs.some(run => run.id === value));
      if (data.options) options(data);
      render();
""", marker="Ответ API не соответствует контракту вкладки")
    replace_once(files["app"], "content.innerHTML = ({ overview, strategies, platforms, runs, quality }[state.tab])();", "content.innerHTML = ({ overview, strategies, platforms, runs, quality, googlevideo }[state.tab])();", marker="quality, googlevideo }[state.tab]")
    replace_once(files["app"], "    html += googlevideoPanel(d.googlevideo);\n", "", marker="function googlevideo() {")
    replace_once(files["app"], "  function overview() {\n", "  function googlevideo() { return '<div class=\"grid\">' + googlevideoPanel(state.data.googlevideo) + '</div>'; }\n  function overview() {\n", marker="function googlevideo() { return")
    replace_once(files["app"], "if (target.dataset.tab) { state.tab = target.dataset.tab; persist(); render(); }", "if (target.dataset.tab) { state.tab = target.dataset.tab; persist(); load(); }", marker="if (target.dataset.tab) { state.tab = target.dataset.tab; persist(); load(); }")
    replace_once(files["app"], "state.tab = tabs[next].dataset.tab; persist(); render(); tabs[next].focus();", "state.tab = tabs[next].dataset.tab; persist(); load(); tabs[next].focus();", marker="state.tab = tabs[next].dataset.tab; persist(); load();")

    replace_once(files["html"], '<button role="tab" aria-selected="true" aria-controls="content" id="tab-overview" data-tab="overview">Обзор</button>', '<button role="tab" aria-selected="true" aria-controls="content" id="tab-overview" data-tab="overview">Обзор</button><button role="tab" aria-selected="false" aria-controls="content" id="tab-googlevideo" data-tab="googlevideo">Googlevideo</button>', marker='id="tab-googlevideo"')

    replace_once(files["dashboard"], """            if tab == 'googlevideo':
                self.send(200,{'tab':tab,'generated_at':int(time.time()),'googlevideo':googlevideo_data()})
                return
""", """            if tab == 'googlevideo':
                full = googlevideo_data()
                compact = {key:full.get(key) for key in ('generated_at','max_age','domain_count','ip_count','local_ip_count')}
                compact['domains'] = full.get('domains', [])[:10]
                self.send(200,{'tab':tab,'googlevideo':compact})
                return
""", marker="compact['domains'] = full.get('domains', [])[:10]")
    replace_once(files["dashboard"], "        if path in ('/zator/admin/run','/zator/admin/archive'):\n", """        if path == '/zator/admin/googlevideo-export.txt':
            data = googlevideo_data()
            ips = set()
            for row in data.get('domains', []):
                for raw_ip in row.get('ips', []):
                    try:
                        address = ipaddress.IPv4Address(raw_ip)
                    except ipaddress.AddressValueError:
                        continue
                    if address.is_global:
                        ips.add(str(address))
            for row in data.get('local_ips', []):
                try:
                    address = ipaddress.IPv4Address(row.get('ip', ''))
                except ipaddress.AddressValueError:
                    continue
                if address.is_global:
                    ips.add(str(address))
            stamp = dt.datetime.fromtimestamp(int(data.get('generated_at') or time.time()), UTC).strftime('%Y-%m-%dT%H:%M:%SZ')
            lines = [f"# Unique public Googlevideo IPv4 addresses; generated={stamp}; observation_window_seconds={int(data.get('max_age') or 0)}"]
            lines.extend(sorted(ips, key=lambda value: int(ipaddress.IPv4Address(value))))
            self.send(200, '\\n'.join(lines) + '\\n', 'text/plain; charset=us-ascii',
                      {'Content-Disposition':'attachment; filename="googlevideo-ipv4-all-retained.txt"'})
            return
        if path in ('/zator/admin/run','/zator/admin/archive'):
""", marker="if path == '/zator/admin/googlevideo-export.txt':")
    month_old = """        if path == '/zator/admin/googlevideo-ipv4-month.txt':
            body = googlevideo_module.render_ipset(legacy.rdb, max_age=googlevideo_module.OBSERVATION_TTL)
            self.send(200,body,'text/plain; charset=us-ascii',
                      {'Content-Disposition':'attachment; filename=\"googlevideo-ipv4-last-30-days.txt\"'})
            return
"""
    month_new = """        if path == '/zator/admin/googlevideo-ipv4-month.txt':
            month_data = googlevideo_data()
            ips = set()
            for row in month_data.get('domains', []):
                for raw_ip in row.get('ips', []):
                    try:
                        address = ipaddress.IPv4Address(raw_ip)
                    except ipaddress.AddressValueError:
                        continue
                    if address.is_global:
                        ips.add(str(address))
            for row in month_data.get('local_ips', []):
                try:
                    address = ipaddress.IPv4Address(row.get('ip', ''))
                except ipaddress.AddressValueError:
                    continue
                if address.is_global:
                    ips.add(str(address))
            stamp = dt.datetime.fromtimestamp(int(month_data.get('generated_at') or time.time()), UTC).strftime('%Y-%m-%dT%H:%M:%SZ')
            lines = [f"# Unique public Googlevideo IPv4 addresses; generated={stamp}; observation_window_seconds={int(month_data.get('max_age') or 0)}"]
            lines.extend(sorted(ips, key=lambda value: int(ipaddress.IPv4Address(value))))
            body = '\\n'.join(lines) + '\\n'
            self.send(200,body,'text/plain; charset=us-ascii',
                      {'Content-Disposition':'attachment; filename=\"googlevideo-ipv4-last-30-days.txt\"'})
            return
"""
    replace_or_insert_once(files["dashboard"], month_old, """        if not self.authorized():
            self.send(403,{'error':'Откройте /zator/admin с тем же параметром token, что и текущая страница статистики.'})
            return
""", month_new, "month_data = googlevideo_data()")
    replace_once(files["app"], """  function googlevideoPanel(data) {
    const rows = Array.isArray(data?.domains) ? data.domains : [];
    const cidrs = Array.isArray(data?.cidrs) ? data.cidrs : [];
    if (!rows.length) return panel('Googlevideo · домены и IP', 'DNS-наблюдения только для googlevideo.com', empty('Пока нет свежих DNS-наблюдений. Обновление базы выполняется сервером.'), true);
    const hostTable = '<div class="table-scroll"><table><thead><tr><th>Hostname</th><th>IP · время наблюдения · resolver</th><th>Всего IP</th></tr></thead><tbody>' + rows.map(row => `<tr><td class="mono">${e(row.host)}</td><td>${(row.addresses || []).map(a => `<div class="mono">${e(a.ip)} <span class="muted">${e(dateTime(a.last_seen))} · ${e((a.resolvers || []).join(', '))}</span></div>`).join('')}</td><td>${fmt((row.ips || []).length)}</td></tr>`).join('') + '</tbody></table></div>';
    const cidrTable = cidrs.length ? '<div class="table-scroll"><table><thead><tr><th>CIDR</th><th>IP</th><th>Домены</th></tr></thead><tbody>' + cidrs.map(row => `<tr><td class="mono">${e(row.cidr)}</td><td>${fmt(row.ip_count)}</td><td>${(row.domains || []).map(e).join(', ')}${row.more_domains ? ` и ещё ${fmt(row.more_domains)}` : ''}</td></tr>`).join('') + '</tbody></table></div>' : empty();
    const age = Math.round((Number(data.max_age) || 0) / 86400);
    return panel('Googlevideo · hostname → IP', `${fmt(data.domain_count)} доменов · ${fmt(data.ip_count)} адресов · наблюдения за ${age} дн.`, hostTable, true) + panel('Googlevideo · сгруппированные сети', 'Смежные адреса объединены в минимальные CIDR; списки доменов ограничены первыми 8 для читаемости.', cidrTable, true);
  }
""", """  function googlevideoPanel(data) {
    const rows = Array.isArray(data?.domains) ? data.domains : [];
    const age = Math.round((Number(data?.max_age) || 0) / 86400);
    const hostTable = rows.length ? '<div class="table-scroll"><table><thead><tr><th>Hostname</th><th>IP · время наблюдения · resolver</th><th>IP домена</th></tr></thead><tbody>' + rows.map(row => `<tr><td class="mono">${e(row.host)}</td><td>${(row.addresses || []).map(a => `<div class="mono">${e(a.ip)} <span class="muted">${e(dateTime(a.last_seen))} · ${e((a.resolvers || []).join(', '))}</span></div>`).join('')}</td><td>${fmt((row.ips || []).length)}</td></tr>`).join('') + '</tbody></table></div>' : empty('Пока нет свежих DNS-наблюдений.');
    const summary = `${fmt(data?.domain_count)} доменов · ${fmt(data?.ip_count)} уникальных IP · локальных IP: ${fmt(data?.local_ip_count)} · наблюдения за ${age} дн. Показаны последние ${fmt(rows.length)} записей.`;
    const download = '<a class="badge" href="/zator/admin/googlevideo-export.txt" download>Скачать весь список уникальных IP · TXT ↓</a>';
    return panel('Googlevideo · последние наблюдения', summary, hostTable, true, download);
  }
""", marker="Скачать весь список уникальных IP · TXT")
    print("Applied dashboard tab loading and Redis pipeline; backups use suffix .bak-adminperf-" + stamp)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path("/"), help="filesystem root containing opt/z4r-dashboard and opt/z4r-stats")
    args = parser.parse_args()
    patch(args.root)
