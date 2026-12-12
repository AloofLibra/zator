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


def run(repo, work, diff, label):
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
    tui.write_text(code)
    tui_pty.ROOT = src
    print('All times in ms; latency/render/full/open/back show P50/P95.')
    def check(pid, fd, slave):
        frames = measure(pid, fd, slave)
        if label == 'after':
            assert frames == 1, frames

    for locale in ('C', 'C.UTF-8'):
        for cols, rows in ((80, 24), (160, 45)):
            print(f'{label} {locale:8} {cols}x{rows}:', end=' ', flush=True)
            with tempfile.TemporaryDirectory(dir=work) as fixture:
                tui_pty.installed_menu(pathlib.Path(fixture), cols=cols, rows=rows, locale=locale, benchmark=check)
    tui_pty.shutil.rmtree(src)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=pathlib.Path, help='Use HEAD plus this patch for the baseline (empty patch = HEAD).')
    args = parser.parse_args()
    repo = tui_pty.ROOT
    with tempfile.TemporaryDirectory() as work:
        work = pathlib.Path(work)
        current = work / 'current.patch'
        current.write_bytes(subprocess.check_output(['git', 'diff', '--binary', 'HEAD', '--', 'lib', 'z2r.sh'], cwd=repo))
        if args.baseline is not None:
            run(repo, work, args.baseline.resolve() if args.baseline.stat().st_size else None, 'before')
        run(repo, work, current if current.stat().st_size else None, 'after')
