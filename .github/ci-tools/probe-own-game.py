"""One isolated portrait comparison. The selected test uses only the bundled fixture."""
from pathlib import Path
import os
import re
import subprocess
import sys
import threading

device, plan = sys.argv[1:]
assert plan in ("APPA", "PAAP", "AP", "PA")
out = Path("TestResults") / plan
out.mkdir(parents=True, exist_ok=False)
log_filter = ('subsystem == "com.honganhkhoa.Surround" AND '
              '(category == "MainThreadWatchdog" OR category == "GameControlCycle")')
derived = subprocess.check_output(
    ['.github/ci-tools/run-ipad-ui-tests.sh', 'derived-data-path', device], text=True
).strip()
command = [
    'xcodebuild', 'test-without-building', '-project', 'Surround.xcodeproj',
    '-scheme', 'Surround', '-configuration', 'Debug',
    '-destination', 'platform=iOS Simulator,id=' + device, '-derivedDataPath', derived,
    '-enableCodeCoverage', 'NO', '-parallel-testing-enabled', 'NO',
    '-test-timeouts-enabled', 'YES', '-default-test-execution-time-allowance', '900',
    '-maximum-test-execution-time-allowance', '1200', '-resultBundlePath', str(out/'Query.xcresult'),
    '-only-testing:SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive'
]
env = dict(os.environ, TEST_RUNNER_SURROUND_UI_MAIN_THREAD_WATCHDOG='1',
           TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES=str(4*len(plan)),
           TEST_RUNNER_SURROUND_UI_GAME_CONTROL_CYCLE='on-disappear',
           TEST_RUNNER_SURROUND_UI_PROBE_CLOCK=plan)


def sample_fixture(number):
    """Collect only a stack of the current simulator's own-game fixture on a slow first read."""
    try:
        path = subprocess.check_output(
            ['xcrun', 'simctl', 'get_app_container', device, 'com.honganhkhoa.Surround', 'app'],
            text=True, timeout=8).strip()
        if device not in path or not path.endswith('/Surround.app'):
            return
        for line in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines():
            fields = line.split(maxsplit=1)
            if len(fields) != 2 or fields[1] != path + '/Surround':
                continue
            pid = fields[0]
            args = subprocess.check_output(['ps', '-p', pid, '-o', 'command='], text=True)
            if '--probe-clock-plan ' + plan not in args or '--surround-main-thread-watchdog' not in args:
                continue
            print(f'First read {number} still pending at six seconds, sampling the test app.', flush=True)
            subprocess.run(['/usr/bin/sample', pid, '2', '5', '-file', str(out/f'first-{number}.sample.txt')],
                           timeout=20)
            return
    except (OSError, subprocess.SubprocessError) as exc:
        print('Could not collect the slow sample:', type(exc).__name__, flush=True)


timers = []
pending = None
with (out/'watchdog.log').open('w') as stream, (out/'console.log').open('w') as console:
    watcher = subprocess.Popen(['xcrun', 'simctl', 'spawn', device, 'log', 'stream',
                                '--style', 'compact', '--predicate', log_filter],
                               stdout=stream, stderr=subprocess.STDOUT)
    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                   env=env, text=True, errors='replace')
        for line in process.stdout:
            console.write(line)
            print(line, end='', flush=True)
            start = re.search(r'\[FirstDetail\] begin open=(\d+)', line)
            if start:
                pending = threading.Timer(6, sample_fixture, args=(start[1],))
                timers.append(pending)
                pending.start()
            if pending and '[FirstDetail] end ' in line:
                pending.cancel()
                pending = None
        process.wait()
    finally:
        if pending:
            pending.cancel()
        if watcher.poll() is None:
            watcher.terminate()
            try:
                watcher.wait(timeout=5)
            except subprocess.TimeoutExpired:
                watcher.kill()
                watcher.wait()
        for timer in timers:
            timer.join()
trace = (out/'watchdog.log').read_text(errors='replace')
for line in trace.splitlines():
    if any(tag in line for tag in ('CLOCK-PROBE', 'CLOCK-CHECK', 'MAIN-HANG', 'MAIN-WATCHDOG')):
        print(line)
logs = (out/'console.log').read_text()
if process.returncode:
    sys.exit(process.returncode)
if logs.count('[FirstDetail] end ') != 4*len(plan) or not re.search(r'Test Case .* passed \(', logs):
    sys.exit('Incomplete first-read measurements.')
for number, letter in enumerate(plan, 1):
    speed = 0 if letter == 'P' else 1
    confirmation = f'CLOCK-PROBE visit={number} pause={str(letter=="P").lower()} count=1 '
    if not any(confirmation in line and f'speed={speed}.0 ' in line for line in trace.splitlines()):
        sys.exit(f'Unconfirmed indicator state at outage {number}.')
