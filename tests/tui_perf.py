#!/usr/bin/env python3
"""Opt-in Linux benchmark; instruments only a temporary copy. Pass --baseline with a Git diff to compare."""
import argparse
import math
import os
import pathlib
import re
import select
import signal
import statistics
import subprocess
import tempfile
import time

import tui_pty

MARK = re.compile(rb'\x1e(\d+\.\d+) (\d+\.\d+)\x1f')
PHASE = re.compile(rb'\x1d([a-z]+) (\d+\.\d+)\x1c')


def until(fd, marker):
    data = b''
    deadline = time.monotonic() + 4
    while not marker.search(data):
        left = deadline - time.monotonic()
        assert left > 0 and select.select([fd], [], [], left)[0], data[-500:]
        data += os.read(fd, 65536)
    return data


def frame_ms(data):
    begin, end = MARK.findall(data)[-1]
    return (float(end) - float(begin)) * 1000


def quantiles(samples):
    return f'{statistics.median(samples):.2f}/{sorted(samples)[math.ceil(.95 * len(samples)) - 1]:.2f}'


def switches(pid, fd, fixture, cols, rows, trace=None):
    main = 'Главное меню'
    scenarios = (
        ('domains', b'6\r', 'Управление доменами', b'q'),
        ('strategies', b'1\r', 'Управление стратегиями', b'\x1b'),
        ('blobs', b'16\r', 'Блобы, клоны и SNI профилей', b'q'),
        ('advanced', b'19\r', 'Дополнительные настройки', b'\x1b'),
        ('nested', b'5\r', 'Обновление zator и zapret2', b'q'),
    )
    until(fd, MARK)
    if trace:
        # strace запускается отдельно: его задержки не идут в замеры.
        children = pathlib.Path(f'/proc/{pid}/task/{pid}/children').read_text().split()
        pid = int(children[0])
    hz = os.sysconf('SC_CLK_TCK')  # ty: ignore[missing-attribute]  # Linux only

    def cpu():
        f = pathlib.Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
        return sum(map(int, f[11:15])) * 1000 / hz

    def step(key, title):
        start = time.time_ns() / 1e9
        os.write(fd, key)
        data = until(fd, re.compile(re.escape(title.encode()) + rb'[\s\S]*?' + MARK.pattern))
        stamps = {k.decode(): float(v) for k, v in PHASE.findall(data)}
        begin, end = map(float, MARK.findall(data)[-1])
        span = lambda a, b: (stamps[b] - stamps[a]) * 1000 if a in stamps and b in stamps else 0
        count = len(PHASE.sub(b'', MARK.sub(b'', data)))
        execs = []
        if trace:
            execs = [sum(start <= float(t) <= end for t in re.findall(
                r'^\d+\s+(\d+\.\d+) execve\(.* = 0$', trace.read_text(), re.M))]
        return ((time.time_ns() / 1e9 - start) * 1000,
                (stamps.get('input', start) - start) * 1000, span('input', 'done'),
                span('prep', 'items'), span('items', 'select'), span('select', 'parsed') - span('probe', 'probed'),
                span('parsed', 'tty') + span('probe', 'probed'), (end - begin) * 1000, (stamps.get('written', end) - end) * 1000,
                count, data.count(tui_pty.ENTER), *execs)

    def report(name, samples, consumed):
        cols = list(zip(*samples))
        if trace:
            stats = f'exec={quantiles(cols[-1])}'
        else:
            stats = ' '.join(f'{key}={quantiles(values)}' for key, values in zip(
                ('lat', 'input', 'leave', 'prep', 'items', 'parse', 'tty', 'frame', 'write', 'bytes', 'enters'), cols))
            stats += f' cpu={consumed / len(samples):.1f}'
        print(f'{name:17} {stats}', flush=True)

    for name, key, title, back in scenarios:
        forward, backward, inner, parent = [], [], [], []
        costs = dict.fromkeys(('open', 'back', 'inner', 'parent'), 0.0)
        for _ in range(4 if trace else 10):
            prev = cpu(); forward.append(step(key, title)); costs['open'] += cpu() - prev
            if name == 'nested':
                prev = cpu(); inner.append(step(b'6\r', 'Источник zapret2')); costs['inner'] += cpu() - prev
                prev = cpu(); parent.append(step(b'q', title)); costs['parent'] += cpu() - prev
            prev = cpu(); backward.append(step(back, main)); costs['back'] += cpu() - prev
        report(name + '/open', forward, costs['open'])
        if inner:
            report(name + '/inner', inner, costs['inner'])
            report(name + '/parent', parent, costs['parent'])
        report(name + '/back', backward, costs['back'])

    changed, clicked, legacy = [], [], []
    change_cpu = click_cpu = legacy_cpu = 0
    config = fixture / 'zapret2/config'
    for i in range(4 if trace else 10):
        step(b'6\r', 'Управление доменами')
        candidate = config.with_suffix('.next')
        candidate.write_text(re.sub(r'^IFACE_WAN=.*$', f'IFACE_WAN=pppoe-{i}', config.read_text(), flags=re.M))
        candidate.replace(config)
        prev = cpu(); changed.append(step(b'q', main)); change_cpu += cpu() - prev
        step(b'6\r', 'Управление доменами')
        prev = cpu()
        pos = f'{cols-8};{rows}'
        clicked.append(step(f'\x1b[<0;{pos}M\x1b[<0;{pos}m'.encode(), main))
        click_cpu += cpu() - prev
        os.write(fd, b'2\r')
        assert tui_pty.LEAVE in until(fd, re.compile('Enter для продолжения'.encode()))
        prev = cpu(); legacy.append(step(b'\r', main)); legacy_cpu += cpu() - prev
    report('changed/back', changed, change_cpu)
    report('mouse/back', clicked, click_cpu)
    report('legacy/back', legacy, legacy_cpu)
    rss = re.search(rb'^VmRSS:\s+(\d+)', pathlib.Path(f'/proc/{pid}/status').read_bytes(), re.M)
    assert rss is not None
    print(f'RSS={rss[1].decode()} KiB', flush=True)
    if trace:
        os.write(fd, b'q')


def measure(pid, fd, slave):
    hz = os.sysconf('SC_CLK_TCK')  # ty: ignore[missing-attribute]  # Linux only

    def cpu():
        fields = pathlib.Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
        return sum(map(int, fields[11:15])) / hz

    assert 'Главное меню'.encode() in until(fd, MARK)
    # Separate complete cold-layout frames from the 100 paced key presses.
    full = []
    for _ in range(10):
        os.kill(pid, signal.SIGWINCH)  # ty: ignore[missing-attribute]
        os.write(fd, b'x')
        full.append(frame_ms(until(fd, MARK)))
    renders, latency = [], []
    start_cpu = cpu()
    for key in (b'\x1b[B', b'\x1b[A') * 50:
        start = time.perf_counter_ns()
        os.write(fd, key)
        data = until(fd, MARK)
        latency.append((time.perf_counter_ns() - start) / 1e6)
        renders.append(frame_ms(data))
    paced_cpu = (cpu() - start_cpu) * 1000
    wheel = (b'\x1b[<65;8;12M\x1b[<64;8;12M') * 50 + b'\x1b[<65;8;12M'
    start_cpu = cpu()
    os.write(fd, wheel)
    burst = bytearray()
    while select.select([fd], [], [], .12)[0]:
        burst.extend(os.read(fd, 65536))
    burst_cpu = (cpu() - start_cpu) * 1000
    assert MARK.search(burst)
    transitions = []
    for _ in range(10):
        for key, title in ((b'6\r', 'Управление доменами'), (b'0\r', 'Главное меню')):
            start = time.perf_counter_ns()
            os.write(fd, key)
            data = until(fd, MARK)
            assert title.encode() in data, data[-500:]
            transitions.append((time.perf_counter_ns() - start) / 1e6)
    os.write(fd, b'z')  # Instrumented key: a stat update and Down on the same iteration.
    coincident = len(MARK.findall(until(fd, MARK) + tui_pty.screen(fd, .12)))
    print(f'latency={quantiles(latency)} render={quantiles(renders)} full={quantiles(full)} '
          f'open={quantiles(transitions[::2])} back={quantiles(transitions[1::2])} '
          f'cpu100={paced_cpu:.0f} burst_cpu={burst_cpu:.0f} '
          f'burst_frames={len(MARK.findall(burst))} burst_bytes={len(MARK.sub(b"", burst))} '
          f'coincident_frames={coincident}', flush=True)
    return coincident


def run(repo, work, diff, label, matrix, strace):
    src = work / 'source'
    src.mkdir()
    archive = work / 'source.tar'
    subprocess.run(['git', 'archive', '-o', str(archive), 'HEAD'], cwd=repo, check=True)
    subprocess.run(['tar', '-xf', str(archive), '-C', str(src)], check=True)
    if diff:
        subprocess.run(['git', 'apply', str(diff)], cwd=src, check=True)
    tui = src / 'lib/tui.sh'
    code = tui.read_text()
    start = 'tui_render() {\n'
    end = '  [[ -z $out ]] || printf \'%s\' "$out"\n}'
    assert code.count(start) == code.count(end) == 1
    code = code.replace(start, start + '  local bench_start=$EPOCHREALTIME\n')
    code = code.replace(end, '  local bench_end=$EPOCHREALTIME\n' + end[:-1]
                        + '  printf "\\036%s %s\\037" "$bench_start" "$bench_end"\n}')
    code = code.replace('      tui_read_key\n', '''      tui_read_key
      if [[ $tui_key == z ]]; then
        bench_tick=1; tui_key=down; tui_tick=$((SECONDS - 5))
      fi
''')
    code = code.replace('        tui_dashboard_tick\n', '''        tui_dashboard_tick
        if [[ ${bench_tick:-} ]]; then tui_new_cpu='CPU: 177%'; bench_tick=''; fi
''')
    if matrix:
        # stderr bypasses the menu renderer's stdout capture; nothing is
        # instrumented in the working tree or on the router.
        code = '''_bench_phase() { printf '\\035%s %s\\034' "$1" "$EPOCHREALTIME" >&2; }\n''' + code
        code = code.replace('tui_select() {\n', 'tui_select() {\n  _bench_phase select\n')
        code = code.replace('  if ! tui_can_start || ! tui_size', '  _bench_phase probe\n  if ! tui_can_start || ! tui_size')
        code = code.replace('  if [[ ! ${TUI_MOUSE+x} ]]; then', '  _bench_phase probed\n  if [[ ! ${TUI_MOUSE+x} ]]; then')
        code = code.replace('    tui_render\n    while ((', '    _bench_phase tty\n    tui_render\n    while ((')
        code = code.replace("  trap 'tui_restore; tui_unlock' EXIT\n  # Bash read", "  _bench_phase parsed\n  trap 'tui_restore; tui_unlock' EXIT\n  # Bash read")
        code = code.replace('  if ! tui_session_resume; then', '  _bench_phase parsed\n  if ! tui_session_resume; then')
        code = code.replace('  tui_restore\n  trap - EXIT INT TERM HUP WINCH', '  _bench_phase input\n  tui_restore\n  trap - EXIT INT TERM HUP WINCH')
        code = code.replace('  if (( rc || tui_signal ))', '  _bench_phase input\n  if (( rc || tui_signal ))')
        code = code.replace('  return "$rc"\n}', '  _bench_phase done\n  return "$rc"\n}')
        code = code.replace('  printf "\\036%s %s\\037"', '  _bench_phase written\n  printf "\\036%s %s\\037"')

        def menu_phases(file, name, items_marker):
            source = file.read_text()
            before, body = source.split(f'\n{name}() {{\n', 1)
            body = body.replace('while true; do\n', 'while true; do\n    _bench_phase prep\n', 1)
            assert items_marker in body, (name, items_marker)
            body = body.replace(items_marker, '    _bench_phase items\n' + items_marker, 1)
            file.write_text(before + f'\n{name}() {{\n' + body)

        z2r = src / 'z2r.sh'
        menu_phases(z2r, 'get_menu', '    tui_mascot="' if '    tui_mascot="' in z2r.read_text() else '    main_intro="')
        for name, title in (('domains_submenu', 'Управление доменами'), ('strategies_submenu', 'Управление стратегиями'),
                            ('tls_blob_submenu', 'Блобы, клоны и SNI профилей'), ('advanced_settings_submenu', 'Дополнительные настройки')):
            call = f'      tui_select "{title}"' if name == 'tls_blob_submenu' else f'    ui_menu_read "{title}"'
            menu_phases(src / 'lib/submenus.sh', name, call)
    tui.write_text(code)
    tui_pty.ROOT = src
    print('All times in ms; latency/render/full/open/back show P50/P95.')
    def check(pid, fd, slave):
        frames = measure(pid, fd, slave)
        if label == 'after':
            assert frames == 1, frames

    for locale in (('C.UTF-8',) if strace else ('C', 'C.UTF-8')):
        sizes = ((80, 24),) if strace else ((80, 24), (120, 35), (160, 45))
        for cols, rows in sizes:
            print(f'{label} {locale:8} {cols}x{rows}:', end=' ', flush=True)
            with tempfile.TemporaryDirectory(dir=work) as fixture:
                path = pathlib.Path(fixture)
                trace = path / 'exec.log' if strace else None
                prefix = (strace, '-f', '-ttt', '-qq', '-e', 'execve', '-o', str(trace)) if strace else ()
                callback = (lambda pid, fd, slave: switches(pid, fd, path, cols, rows, trace)) if matrix else check
                tui_pty.installed_menu(path, cols=cols, rows=rows, locale=locale, benchmark=callback, prefix=prefix)
    tui_pty.shutil.rmtree(src)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=pathlib.Path, help='Use HEAD plus this patch for the baseline (empty patch = HEAD).')
    parser.add_argument('--switches', action='store_true', help='Profile menu transitions and their phases.')
    parser.add_argument('--strace', help='Count execve calls in a separate run (80×24, C.UTF-8).')
    args = parser.parse_args()
    repo = tui_pty.ROOT
    with tempfile.TemporaryDirectory() as work:
        work = pathlib.Path(work)
        current = work / 'current.patch'
        current.write_bytes(subprocess.check_output(['git', 'diff', '--binary', 'HEAD', '--', 'lib', 'z2r.sh'], cwd=repo))
        if args.baseline is not None:
            run(repo, work, args.baseline.resolve() if args.baseline.stat().st_size else None, 'before', args.switches or args.strace, args.strace)
        run(repo, work, current if current.stat().st_size else None, 'after', args.switches or args.strace, args.strace)
