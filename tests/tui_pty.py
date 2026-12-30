#!/usr/bin/env python3
"""Opt-in Linux PTY regression: python3 tests/tui_pty.py (no router writes)."""
import errno
import fcntl
import os
import pathlib
import pty
import select
import signal
import shutil
import struct
import subprocess
import termios
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
HEADER = ('ZATOR 1.4', 'Конфиг: 2026-11-20', 'Титул: Тест Дейва', 'WAN-порт: pppoe-wan',
          'Город/провайдер: Fixture', 'Доступно обновление: zator 1.5', 'Есть новый конфиг от 2026-11-21')
ENTER, LEAVE = b'\x1b[?1049h', b'\x1b[?1049l'


def screen(master, seconds=0.25):
    out = bytearray()
    end = time.monotonic() + seconds
    while time.monotonic() < end and select.select([master], [], [], max(0, end - time.monotonic()))[0]:
        try:
            out.extend(os.read(master, 65536))
        except OSError as exc:
            if exc.errno != errno.EIO:
                raise
            break
    return bytes(out)


def resize(fd, cols, rows):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))


def scenario(exit_key=None, sig=None, ascii_mode=False):
    master, slave = pty.openpty()
    resize(slave, 80, 24)
    original = termios.tcgetattr(slave)
    env = dict(os.environ, TERM='xterm-256color', LC_ALL='C' if ascii_mode else 'C.UTF-8',
               Z2R_TUI_ASCII=str(int(ascii_mode)), Z2R_TUI_ESC_TIMEOUT='0.16' if ascii_mode else '0.04')
    # exec keeps the PTY child PID useful for direct signal delivery and /proc checks.
    proc = subprocess.Popen(['bash', '-c', r'''
        source lib/tui.sh || exit
        tui_select 'Zator' $'0. Выход\n1. Стратегии\n2. Сервис\n3. Проверка\n6. Домены' $'Linux PTY\e]0;UNSAFE\a' || exit
        [[ $TUI_ANSWER == 6 ]] || exit 1
        read -r -p 'LEGACY> ' _
        tui_select 'Zator' $'0. Выход\n6. Домены'
    '''], cwd=ROOT, stdin=slave, stdout=slave, stderr=slave, env=env)
    try:
        first = screen(master, 1)
        assert ENTER in first and b'Zator' in first, first[-500:]
        assert b'\x1b]0;UNSAFE' not in first
        assert (b'------' if ascii_mode else '──────'.encode()) in first
        assert b'\x1b[7m' not in first
        assert not screen(master, 0.2), 'idle unexpectedly redrew'
        if ascii_mode:
            os.write(master, b'\x1b')
            time.sleep(0.06)  # Adjustable initial timeout on slow SSH.
            os.write(master, b'[')
        else:
            os.write(master, b'\x1b[')
        time.sleep(0.06)
        os.write(master, b'B')
        nav = screen(master)
        assert b'\x1b[2J' not in nav and nav, nav
        if exit_key is not None:
            # A queued wheel burst should not transmit every intermediate frame.
            os.write(master, (b'\x1b[<65;8;5M\x1b[<64;8;5M') * 10 + b'\x1b[B')
            burst = screen(master)
            assert 0 < len(burst) <= 3 * len(nav), (len(burst), len(nav))
            os.write(master, b'\x1b[A')
            screen(master)
            # Navigate to Domains and transfer the terminal to a legacy prompt.
            assert b'\x1b[?1000h\x1b[?1006h' in first
            os.write(master, b'\x1b[<65;8;5M\x1b[<0;8;')
            time.sleep(0.06)
            os.write(master, b'8M\x1b[<0;8;8m')
            handoff = screen(master, 0.6)
            assert b'\x1b[?1006l\x1b[?1000l' in handoff
            assert LEAVE in handoff and b'LEGACY>' in handoff, handoff[-500:]
            assert termios.tcgetattr(slave) == original
            os.write(master, b'\n')
            assert ENTER in screen(master, 0.6)
            resize(slave, 34, 10)
            os.kill(proc.pid, signal.SIGWINCH)
            assert b'40 x 12' in screen(master, 1.3)
            resize(slave, 120, 32)
            os.kill(proc.pid, signal.SIGWINCH)
            assert b'Zator' in screen(master, 1.3)
            os.write(master, exit_key)
        else:
            os.kill(proc.pid, sig)
        last = screen(master, 1.3)
        rc = proc.wait(timeout=3)
        assert rc == (0 if sig is None else 128 + sig), rc
        assert LEAVE in last and b'\x1b[?25h' in last, last
        assert termios.tcgetattr(slave) == original
        return len(first), len(nav)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(slave)
        os.close(master)


def scroll_click():
    master, slave = pty.openpty()  # ty: ignore[missing-attribute]  # Linux only
    resize(slave, 80, 24)
    proc = subprocess.Popen(['bash', '-c', r'''
        source lib/tui.sh || exit
        for i in {1..36}; do printf -v line '%s. Строка %s\n' "$i" "$i"; items+=$line; done
        tui_select 'Прокрутка' "$items" || exit
        printf 'CHOICE=%s\n' "$TUI_ANSWER"
    '''], cwd=ROOT, stdin=slave, stdout=slave, stderr=slave,
        env=dict(os.environ, TERM='xterm-256color', LC_ALL='C.UTF-8', Z2R_TUI_MOUSE='1'))
    try:
        assert ENTER in screen(master, 0.6)
        # End first scrolls to the last page. Two wheel-up events move the
        # selection within it, not the page. A click must use that geometry.
        os.write(master, b'\x1b[F' + b'\x1b[<64;8;5M' * 2 + b'\x1b[<0;8;4M\x1b[<0;8;4m')
        result = screen(master, 0.6)
        assert b'CHOICE=19' in result, result[-600:]
        assert proc.wait(timeout=2) == 0
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(slave)
        os.close(master)


def measure(pid, master, first):
    proc_dir = pathlib.Path(f'/proc/{pid}')
    children = proc_dir / 'task' / str(pid) / 'children'
    hz = os.sysconf('SC_CLK_TCK')
    stamp = os.environ.get('Z2R_TUI_CAPTURE')
    if stamp:
        pathlib.Path(stamp).write_bytes(first)

    def cpu():
        fields = (proc_dir / 'stat').read_text().rsplit(')', 1)[1].split()
        return (int(fields[11]) + int(fields[12])) / hz

    rss = next(line for line in (proc_dir / 'status').read_text().splitlines() if line.startswith('VmRSS:'))
    start = cpu()
    idle = len(screen(master, 4))
    idle_cpu = cpu() - start
    start, clock = cpu(), time.monotonic()
    nav = 0
    seen = set()
    for key in (b'\x1b[B', b'\x1b[A') * 50:
        os.write(master, key)
        nav += len(screen(master, 0.015))
        seen.update(children.read_text().split())
    elapsed = time.monotonic() - clock
    print(f'{rss}, idle={idle_cpu:.3f}s CPU / 4s, {idle} bytes; '
          f'100 keys={cpu() - start:.3f}s CPU / {elapsed:.3f}s, {nav} bytes; '
          f'child PIDs sampled during navigation: {len(seen)}')


def gallery_frames(proc, master, slave, first, folder, name, marker):
    folder.mkdir(parents=True, exist_ok=True)
    sizes = ((80, 24), (120, 35), (160, 45))
    if name == 'menu':
        sizes += ((44, 18),)
    for cols, rows in sizes:
        if (cols, rows) == (80, 24):
            data = first
        else:
            resize(slave, cols, rows)
            os.kill(proc.pid, signal.SIGWINCH)
            data = screen(master, 1.3)
        assert marker.encode() in data, (name, cols, rows)
        if name == 'menu':
            assert ('Система'.encode() in data) == (cols >= 108)
            for text in HEADER:
                assert text.encode() in data, (cols, rows, text)
            assert (b'|_________/' in data) == (cols >= 72)
            label = 'Фиксация стратегии профиля' if cols >= 60 else 'Стратегии профилей'
            assert label.encode() in data, (cols, rows)
        (folder / f'{name}-{cols}x{rows}.ansi').write_bytes(data)
    resize(slave, 80, 24)
    os.kill(proc.pid, signal.SIGWINCH)
    screen(master, 1.3)


def installed_menu(root, *, cols=80, rows=24, locale='C.UTF-8', benchmark=None, launcher=None, prefix=()):
    zator = root / 'zator'
    zapret = root / 'zapret2'
    libs = zator / 'z2r_lib'
    cache = zator / 'extra_strats/cache'
    bin_dir = root / 'bin'
    init = zapret / 'init.d/sysv/zapret2'
    for directory in (libs, cache, init.parent, bin_dir):
        directory.mkdir(parents=True, exist_ok=True)
    for path in (ROOT / 'lib').glob('*.sh'):
        text = path.read_text(encoding='utf-8').replace('/opt/zator/', f'{zator}/').replace('/opt/zapret2/', f'{zapret}/')
        (libs / path.name).write_text(text, encoding='utf-8')
    (cache / 'provider.txt').write_text('Fixture\n')
    (libs / 'telemetry.config').write_text('tel_enabled=0\n')
    (cache / 'deploy').mkdir()
    (cache / 'deploy/version.env').write_text('ZATOR_VERSION="1.4"\nZATOR_SHA="old"\n')
    (cache / 'deploy/latest.env').write_text('LATEST_RELEASE="1.5"\nLATEST_ZATOR_SHA="new"\nLATEST_ZATOR_DATE="2026-11-21"\n')
    (cache / 'premium.title').write_text('Тест Дейва\n', encoding='utf-8')
    config = (ROOT / 'config.default').read_text(encoding='utf-8')
    config = '\n'.join(line for line in config.splitlines() if not line.startswith('# Last modified:'))
    (zapret / 'config').write_text(f'# Last modified: 2026-11-20 12:00:00\n{config}\nIFACE_WAN=pppoe-wan\n', encoding='utf-8')
    (zapret / 'config.default').write_text('# Last modified: 2026-11-21 12:00:00\n', encoding='utf-8')
    fake = zator / 'files/fake'
    fake.mkdir(parents=True)
    (fake / 'fixture.bin').touch()
    for path, code in ((init, 'printf "%s\\n" "$1" > "$ZAPRET2_ROOT/service-call"'),
                       (bin_dir / 'pidof', 'exit 1'), (bin_dir / 'curl', 'exit 99')):
        path.write_text(f'#!/bin/sh\n{code}\n')
        path.chmod(0o755)
    orch = cache / 'orchestra'
    report = orch / 'supersweep'
    report.mkdir(parents=True)
    (report / 'last-report.tsv').write_text(
        'R\tdone\t0\t0\t0\tdefault\t-\t12\t20\tsaved\n'
        'W\tyt\tYouTube\t1\t12\t20\t8\t2\t2\t-\t-\t1,5,9\t-\t9\n'
    )
    env = dict(os.environ, TERM='xterm-256color', LC_ALL=locale, PATH=f'{bin_dir}:{os.environ["PATH"]}',
               ZATOR_ROOT=str(zator), ZAPRET2_ROOT=str(zapret), ORCH_DIR=str(orch),
               Z2R_SUPERSWEEP_DIR=str(root / 'no-active-sweep'), Z2R_SUPERSWEEP_ARCHIVE_DIR=str(report),
               Z2R_PROFILE_STATE_FILE=str(root / 'no-profile-lock'))
    if benchmark:
        env['Z2R_NEW_YEAR_SHOWN'] = '1'
    argv = ['bash', 'z2r.sh', '--tui']
    if launcher:
        env.update(Z2R_INSTALL_DIR=str(root), Z2R_BIN_PATH=str(bin_dir / 'z2r'))
        subprocess.run(['sh', 'zator'], cwd=ROOT, env=dict(env, Z2R_LAUNCHER_INSTALL_ONLY='1'), check=True)
        shutil.copyfile(ROOT / 'z2r.sh', root / 'z2r.sh')
        (cache / 'provider.txt').unlink()
        (libs / 'telemetry.config').write_text('tel_enabled=1\ntel_uuid=test\n')
        for name in ('curl', 'wget', 'nslookup'):
            path = bin_dir / name
            path.write_text('#!/bin/sh\n: > "$Z2R_INSTALL_DIR/network-attempt"\nexit 99\n')
            path.chmod(0o755)
        argv = [str(bin_dir / launcher), '--tui']
    master, slave = pty.openpty()
    resize(slave, cols, rows)
    original = termios.tcgetattr(slave)
    proc = subprocess.Popen([*prefix, *argv], cwd=ROOT, stdin=slave, stdout=slave, stderr=slave, env=env)
    try:
        if benchmark:
            benchmark(proc.pid, master, slave)
            if prefix:
                assert proc.wait(timeout=3) == 0
            return
        first = screen(master, 3)
        assert ENTER in first, first[-1000:]
        if 'Enter — в главное меню'.encode() in first:
            assert 'Главное меню'.encode() not in first
            os.write(master, b'\r')
            first = screen(master, 1)
        assert 'Главное меню'.encode() in first, first[-1000:]
        if launcher:
            assert 'Город/провайдер: Не определён'.encode() in first
            os.write(master, b'q')
            assert proc.wait(timeout=3) == 0
            assert not (root / 'network-attempt').exists(), launcher
            assert termios.tcgetattr(slave) == original  # ty: ignore[missing-attribute]
            return
        for text in HEADER:
            assert text.encode() in first, text
        assert b'|_________/' in first
        assert 'СИСТЕМА'.encode() not in first
        gallery = os.environ.get('Z2R_TUI_GALLERY')
        if gallery:
            gallery_frames(proc, master, slave, first, pathlib.Path(gallery), 'menu', 'Главное меню')
        if os.environ.get('Z2R_TUI_MEASURE'):
            measure(proc.pid, master, first)
        os.write(master, b'i')
        details = screen(master, 0.6)
        assert 'Подробности'.encode() in details
        assert 'Версия zator: 1.4'.encode() in details
        os.write(master, b'\x1b')
        screen(master, 0.5)
        os.write(master, b'17\r')
        guide = screen(master, 1)
        assert ENTER not in guide and LEAVE not in guide and 'Что делает проект'.encode() in guide
        os.write(master, b'q')
        assert 'Главное меню'.encode() in screen(master, 1)
        os.write(master, b'5\r')
        assert 'Обновление zator и zapret2'.encode() in screen(master, 1)
        os.write(master, b'6\r')
        source = screen(master, 1)
        assert ENTER not in source and LEAVE not in source and 'локальный архив из /tmp'.encode() in source
        os.write(master, b'0\r')
        assert 'Обновление zator и zapret2'.encode() in screen(master, 1)
        os.write(master, b'0\r')
        assert 'Главное меню'.encode() in screen(master, 1)
        os.write(master, b'16\r')
        assert 'Блобы, клоны и SNI профилей'.encode() in screen(master, 1.4)
        os.write(master, b'1\r')
        blobs = screen(master, 1)
        assert ENTER in blobs and 'TLS: глобальный блоб'.encode() in blobs and b'fixture.bin' in blobs
        os.write(master, b'\r')  # the destructive picker defaults to cancellation
        assert 'Отменено.'.encode() in screen(master, 1)
        os.write(master, b'\r')
        assert 'Блобы, клоны и SNI профилей'.encode() in screen(master, 1.4)
        os.write(master, b'0\r')
        assert 'Главное меню'.encode() in screen(master, 1)
        os.write(master, b'14\r')
        panel = screen(master, 1.4)
        assert ENTER not in panel and LEAVE not in panel and 'Главное меню / Web UI'.encode() in panel
        assert 'Показать статус и URL'.encode() in panel
        os.write(master, b'0\r')
        assert 'Главное меню'.encode() in screen(master, 1.4)
        os.write(master, b'6\r')
        sub = screen(master, 1)
        assert 'Главное меню / Управление доменами'.encode() in sub, sub[-500:]
        assert ENTER not in sub and LEAVE not in sub and b'\x1b[2J' not in sub, 'native transition reset the terminal'
        for text in ('netrogat.txt', 'TCP_Custom · RKN-обработка', 'TCP_Custom · Подстроки', '0  Назад'):
            assert text.encode() in sub, text
        assert 'Списки доменов'.encode() not in sub
        if gallery:
            gallery_frames(proc, master, slave, sub, pathlib.Path(gallery), 'domains', 'Управление доменами')
        # Replace config while another screen is open (external writer).
        replacement = zapret / 'config.new'
        replacement.write_text((zapret / 'config').read_text(encoding='utf-8').replace('pppoe-wan', 'pppoe-new'), encoding='utf-8')
        replacement.replace(zapret / 'config')
        os.write(master, b'\x1b[<0;8;22M\x1b[<0;8;22m')
        back = screen(master, 1)
        assert 'Главное меню'.encode() in back, back[-500:]
        assert ENTER not in back and LEAVE not in back, 'mouse return reset the terminal'
        assert b'pppoe-new' in back
        os.write(master, b'6\r')
        assert 'Управление доменами'.encode() in screen(master, 0.4)
        live = zapret / 'config'
        meta = live.stat()
        text = live.read_text(encoding='utf-8')
        for wan in ('pppoe-aa1', 'pppoe-aa2'):
            live.write_text(text.replace('pppoe-new', wan), encoding='utf-8')
            os.utime(live, ns=(meta.st_atime_ns, meta.st_mtime_ns))
        os.write(master, b'q')
        back = screen(master, 0.6)
        assert b'pppoe-aa2' in back and b'pppoe-aa1' not in back
        assert ENTER not in back and LEAVE not in back
        os.write(master, b'44\r')
        confirm = screen(master, 1)
        assert 'Подтвердить удаление'.encode() in confirm
        assert ENTER not in confirm and LEAVE not in confirm, 'confirmation replaced the terminal screen'
        # A menu row under the modal must not receive the click.
        os.write(master, b'\x1b[<0;5;9M\x1b[<0;5;9m')
        assert not screen(master, 0.3), 'click through modal'
        if gallery:
            gallery_frames(proc, master, slave, back + confirm, pathlib.Path(gallery), 'confirm', 'Подтверждение удаления')
        os.write(master, b'\r')
        assert 'Удаление отменено'.encode() in screen(master, 1)
        assert (zapret / 'config').is_file()
        os.write(master, b'\r')
        assert ENTER in screen(master, 1)
        os.write(master, b'4\r')
        assert 'Подтверждение удаления'.encode() in screen(master, 0.6)
        os.write(master, b'\x1b[<0;14;14M\x1b[<0;14;14m')
        assert 'Удаление отменено'.encode() in screen(master, 1)
        assert (zapret / 'config').is_file()
        os.write(master, b'\r')
        assert ENTER in screen(master, 1)
        os.write(master, b'2\r')
        assert 'команда запуска'.encode() in screen(master, 1)
        assert (zapret / 'service-call').read_text() == 'start\n'
        os.write(master, b'\r')
        assert ENTER in screen(master, 1)
        os.write(master, b'15\r')
        provider = screen(master, 1)
        assert 'Провайдер / подсказки'.encode() in provider
        if gallery:
            (pathlib.Path(gallery) / 'provider-80x24.ansi').write_bytes(provider)
        os.write(master, b'1\r')
        assert 'Провайдер (например'.encode() in screen(master, 0.6)
        os.write(master, b'PTY ISP\r')
        assert 'Город (можно пусто)'.encode() in screen(master, 0.6)
        os.write(master, b'PTY City\r')
        screen(master, 1.3)
        assert (cache / 'provider.txt').read_text() == 'PTY ISP - PTY City\n'
        os.write(master, b'\r')
        assert ENTER in screen(master, 1)
        os.write(master, b'q')
        main = screen(master, 1)
        assert 'Главное меню'.encode() in main and 'Город/провайдер: PTY ISP - PTY City'.encode() in main
        os.write(master, b'1\r')
        assert 'Управление стратегиями'.encode() in screen(master, 1.4)
        os.write(master, b'13\r')
        progress = screen(master, 1)
        assert '12/20 проверок'.encode() in progress and b'60%' in progress
        if gallery:
            gallery_frames(proc, master, slave, progress, pathlib.Path(gallery), 'progress', 'Сводка прогона')
        os.write(master, b'q')
        assert 'Управление стратегиями'.encode() in screen(master, 1.4)
        os.write(master, b'q')
        assert 'Главное меню'.encode() in screen(master, 1)
        os.write(master, b'q')
        assert proc.wait(timeout=3) == 0
        assert termios.tcgetattr(slave) == original
        assert not (zator / '.tui-lock').exists()
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(slave)
        os.close(master)


if __name__ == '__main__':
    out = subprocess.run(['bash', 'z2r.sh', '--tui'], cwd=ROOT, stdin=subprocess.DEVNULL,
                         capture_output=True, timeout=3)
    assert out.returncode != 0 and b'TUI' in out.stderr and b'\x1b' not in out.stdout + out.stderr, out
    print('PTY frame / navigation bytes:', scenario(exit_key=b'q'))
    scroll_click()
    for signo in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        scenario(sig=signo, ascii_mode=True)
    with tempfile.TemporaryDirectory() as tmp:
        installed_menu(pathlib.Path(tmp))
    for launcher in ('zator', 'z2r'):
        with tempfile.TemporaryDirectory() as tmp:
            installed_menu(pathlib.Path(tmp), launcher=launcher)
    print('tui PTY ok')
