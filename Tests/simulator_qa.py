#!/usr/bin/env python3
"""Run the built tvOS app against an owned, loopback-only simulator fixture."""
import argparse
import http.client
import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid

# Do not leave Python cache files in the test source directory.
sys.dont_write_bytecode = True
import serve_simulator


ROOT = Path(__file__).resolve().parent.parent
APP_ID = 'com.lyngview.app'
DEFAULT_APP = ROOT / '.build/Build/Products/Debug-appletvsimulator/LyngView.app'


class QaError(Exception):
    def __init__(self, message, code=1, category='infrastructure'):
        super().__init__(message)
        self.code = code
        self.category = category


class Interrupted(QaError):
    def __init__(self, signum):
        super().__init__(f'Interrupted by signal {signum}', 128 + signum, 'interrupted')
        self.signum = signum


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--simulator', required=True, help='UDID of an available tvOS simulator')
    parser.add_argument('--scenario', choices=serve_simulator.SCENARIOS,
                        help='Fixture scenario (defaults: track, Information: long-metadata-feedback, seek: seek-applied)')
    parser.add_argument('--language', choices=('en', 'pl'), default='en')
    parser.add_argument('--hold-preset-confirmation', action='store_true',
                        help='Hold confirmed preset results until released through the owned fixture')
    parser.add_argument('--layout', choices=('artwork', 'cinematic', 'typography'), default='artwork')
    parser.add_argument('--probe', choices=('information', 'focus', 'seek'))
    parser.add_argument('--up-tries', type=int, default=10, help='Focus entries from rotating transport controls')
    parser.add_argument('--down-tries', type=int, default=5, help='Focus entries from the header')
    parser.add_argument('--exit-tries', type=int, default=5, help='Focus exits in each direction')
    parser.add_argument('--noseek', action='store_true', help='Focus probe without seek capability')
    parser.add_argument('--output', type=Path, help='New or empty directory for this run\'s artifacts')
    parser.add_argument('--keep-artifacts', action='store_true',
                        help='Keep all probe observations, screenshots and fixture logs')
    parser.add_argument('--app', type=Path, default=DEFAULT_APP, help='Already-built simulator .app')
    args = parser.parse_args()

    try:
        simulator = uuid.UUID(args.simulator)
    except (ValueError, AttributeError):
        parser.error('--simulator must be a full simulator UDID')
    if str(simulator).upper() != args.simulator.upper():
        parser.error('--simulator must be a canonical simulator UDID')
    args.simulator = str(simulator).upper()
    args.scenario = args.scenario or {'information': 'long-metadata-feedback', 'seek': 'seek-applied'}.get(args.probe, 'track')
    if args.probe == 'information' and args.scenario not in ('long-metadata', 'long-metadata-feedback'):
        parser.error('--probe information requires --scenario long-metadata or long-metadata-feedback for scrolling')
    if args.probe == 'seek' and args.scenario != 'seek-applied':
        parser.error('--probe seek requires --scenario seek-applied')
    if any(value < 0 or value > 100 for value in (args.up_tries, args.down_tries, args.exit_tries)):
        parser.error('Focus try counts must be between 0 and 100')
    if args.noseek and args.probe != 'focus':
        parser.error('--noseek requires --probe focus')
    if args.probe == 'focus' and not (args.up_tries or args.down_tries or (not args.noseek and args.exit_tries)):
        parser.error('Focus probe requires at least one navigation attempt')

    args.app = args.app.expanduser().resolve()
    if not args.app.is_dir() or args.app.suffix != '.app':
        parser.error(f'--app must be an existing built .app directory: {args.app}')
    try:
        with (args.app / 'Info.plist').open('rb') as info:
            bundle_id = plistlib.load(info).get('CFBundleIdentifier')
    except (OSError, plistlib.InvalidFileException, ValueError, TypeError, AttributeError) as error:
        parser.error(f'Cannot read the built app Info.plist: {error}')
    if bundle_id != APP_ID:
        parser.error(f'--app must have bundle identifier {APP_ID}')

    if args.output is not None:
        args.output = args.output.expanduser().resolve()
        try:
            if args.output.exists() and (not args.output.is_dir() or any(args.output.iterdir())):
                parser.error('--output must be a new or empty directory; existing evidence is not overwritten')
        except OSError as error:
            parser.error(f'Cannot inspect --output: {error}')
    return args


def output_directory(path):
    if path is not None:
        path.mkdir(parents=True, exist_ok=True)
        # Recheck after mkdir so a concurrent producer's evidence is never overwritten.
        if any(path.iterdir()):
            raise QaError(f'Output directory is not empty: {path}')
        return path
    parent = ROOT / '.build/simulator-qa'
    parent.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix='run-', dir=parent))


def write_json(path, value, *, exclusive=False):
    with path.open('x' if exclusive else 'w', encoding='utf-8') as output:
        output.write(json.dumps(value, indent=2, ensure_ascii=False) + '\n')


def fixture_state():
    # HTTPConnection bypasses proxy environment variables and never follows redirects.
    connection = http.client.HTTPConnection('127.0.0.1', 8080, timeout=2)
    try:
        connection.request('GET', '/__test/state')
        response = connection.getresponse()
        if response.status != 200:
            raise QaError(f'Owned fixture state returned HTTP {response.status}')
        state = json.loads(response.read())
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise QaError(f'Cannot read owned fixture on 127.0.0.1 port 8080: {error}') from error
    finally:
        connection.close()
    if not isinstance(state, dict) or not isinstance(state.get('writes'), list):
        raise QaError('Owned fixture returned an invalid state or writes list')
    return state


class Run:
    def __init__(self, args, output):
        self.args = args
        self.output = output
        self.server = None
        self.server_thread = None
        self.app_launched = False
        self.interrupted = None
        self.process_errors = []
        self.result = {
            'status': 'running', 'simulator': args.simulator, 'scenario': args.scenario,
            'language': args.language, 'layout': args.layout, 'app': str(args.app), 'probe': args.probe,
            'fixtureWrites': None, 'fixtureReads': None,
            'fixtureWritesFile': 'fixture-writes.json' if args.keep_artifacts else None,
            'probeResult': None, 'probeResultFile': f'{args.probe}-result.json' if args.probe and args.keep_artifacts else None,
            'commands': [], 'error': None, 'failureCategory': None,
            'disk': {'freeBytesBefore': shutil.disk_usage(output).free},
        }

    def on_signal(self, signum, _frame):
        if self.interrupted is None:
            self.interrupted = signum

    def check(self):
        if self.interrupted is not None:
            raise Interrupted(self.interrupted)
        if self.server_thread is not None and not self.server_thread.is_alive():
            raise QaError('Owned fixture server stopped unexpectedly')

    @staticmethod
    def stop_process(process, grace):
        # Each command has a private process group, including its probe descendants.
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            process.communicate(timeout=grace)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.communicate(timeout=2)
        # The direct process may have exited while leaving descendants behind.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass

    def command(self, command, timeout, *, capture=True, cleanup=False, allow_absent=False):
        if not cleanup:
            self.check()
        print('+ ' + shlex.join(command), flush=True)
        record = {'command': command, 'returncode': None}
        self.result['commands'].append(record)
        try:
            environment = {key: value for key, value in os.environ.items()
                           if key.lower() not in ('http_proxy', 'https_proxy', 'all_proxy')}
            process = subprocess.Popen(command, cwd=ROOT, start_new_session=True, env=environment,
                                       stdout=subprocess.PIPE if capture else None,
                                       stderr=subprocess.PIPE if capture else None,
                                       text=True)
        except OSError as error:
            raise QaError(f'Cannot start {command[0]}: {error}') from error
        deadline = time.monotonic() + timeout
        completed = False
        try:
            while True:
                if not cleanup:
                    self.check()
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise QaError(f'Command timed out after {timeout}s: {shlex.join(command)}')
                try:
                    stdout, stderr = process.communicate(timeout=min(0.2, remaining))
                    completed = True
                    break
                except subprocess.TimeoutExpired:
                    continue
        finally:
            if not completed:
                try:
                    self.stop_process(process, grace=25 if not capture else 2)
                except (OSError, subprocess.SubprocessError) as error:
                    self.process_errors.append(f'Could not stop command {shlex.join(command)}: {error}')
        record['returncode'] = process.returncode
        if capture:
            record['stdout'] = stdout if self.args.keep_artifacts else stdout[-8192:]
            record['stderr'] = stderr if self.args.keep_artifacts else stderr[-8192:]
        if process.returncode:
            text = (stdout or '') + '\n' + (stderr or '') if capture else ''
            absent = ('no such process' in text.lower() or 'found nothing to terminate' in text.lower())
            if not (allow_absent and absent):
                detail = text.strip() if self.args.keep_artifacts else text.strip()[-8192:]
                code = process.returncode if process.returncode > 0 else 128 - process.returncode
                raise QaError(f'Command failed ({process.returncode}): {shlex.join(command)}'
                              + (f'\n{detail}' if detail else ''), code)
        return stdout

    def simulator(self):
        data = self.command(['xcrun', 'simctl', 'list', 'devices', 'available', '--json'], 30)
        try:
            devices = json.loads(data)['devices']
            matches = [device for runtime, entries in devices.items()
                       if runtime.startswith('com.apple.CoreSimulator.SimRuntime.tvOS-')
                       for device in entries
                       if device.get('udid', '').upper() == self.args.simulator
                       and device.get('isAvailable') is True]
        except (ValueError, KeyError, TypeError, AttributeError) as error:
            raise QaError(f'Invalid simctl device list: {error}') from error
        if len(matches) != 1:
            raise QaError(f'{self.args.simulator} is not an available tvOS simulator')
        state = matches[0].get('state')
        if state not in ('Booted', 'Shutdown', 'Booting'):
            raise QaError(f'Simulator has unsupported state: {state!r}')
        return state

    def execute(self):
        try:
            self.server = serve_simulator.create_server(self.args.scenario, seekable=not self.args.noseek)
        except OSError as error:
            raise QaError(f'Cannot bind owned fixture to 127.0.0.1 port 8080: {error}') from error
        self.server_thread = threading.Thread(target=self.server.serve_forever,
                                              kwargs={'poll_interval': 0.1}, daemon=True)
        self.server_thread.start()
        self.check()
        state = fixture_state()
        if state.get('paused') is not True or state['writes']:
            raise QaError('Owned fixture is not paused with an empty writes list')
        print(f'Owned fixture ready: 127.0.0.1:8080; scenario={self.args.scenario}; TCP unavailable', flush=True)

        state = self.simulator()
        simctl = ['xcrun', 'simctl']
        udid = self.args.simulator
        if state == 'Shutdown':
            self.command(simctl + ['boot', udid], 60)
        self.command(simctl + ['bootstatus', udid, '-b'], 180)
        self.command(simctl + ['install', udid, str(self.args.app)], 90)
        self.command(simctl + ['terminate', udid, APP_ID], 30, allow_absent=True)
        # Treat a launch attempt as potentially successful even if interrupted or timed out.
        self.app_launched = True
        locale = 'pl_PL' if self.args.language == 'pl' else 'en_US'
        launch = simctl + ['launch', udid, APP_ID, '-amplifierHost', '127.0.0.1',
                           '-playbackLayout', self.args.layout, '-AppleLanguages', f'({self.args.language})',
                           '-AppleLocale', locale]
        if self.args.hold_preset_confirmation:
            launch.append('-qaPresetHold')
        self.command(launch, 30)
        if self.args.probe:
            scripts = {'information': 'SimulatorInformationProbe.js', 'focus': 'SimulatorFocusProbe.js',
                       'seek': 'SimulatorSeekProbe.js'}
            command = ['node', str(ROOT / 'Tests' / scripts[self.args.probe]),
                       '--simulator', udid, '--language', self.args.language, '--layout', self.args.layout,
                       '--output', str(self.output)]
            probe_run_id = uuid.uuid4().hex
            command += ['--run-id', probe_run_id]
            command += ['--keep-artifacts', str(self.args.keep_artifacts).lower()]
            if self.args.probe == 'focus':
                command += ['--up-tries', str(self.args.up_tries), '--down-tries', str(self.args.down_tries),
                            '--exit-tries', str(self.args.exit_tries), '--noseek', str(self.args.noseek).lower()]
            probe_error = None
            try:
                self.command(command, 7200, capture=False)
            except QaError as error:
                probe_error = error
            probe_path = self.output / f'{self.args.probe}-result.json'
            try:
                probe_result = json.loads(probe_path.read_text(encoding='utf-8'))
            except (OSError, ValueError) as error:
                if probe_error:
                    raise probe_error from error
                raise QaError(f'Cannot read completed {self.args.probe} probe result: {error}') from error
            if not isinstance(probe_result, dict) or probe_result.get('runId') != probe_run_id:
                raise QaError(f'{self.args.probe} probe returned an invalid or unowned result')
            self.result['probeResult'] = probe_result
            if not self.args.keep_artifacts:
                probe_path.unlink()
            if probe_error:
                if isinstance(probe_error, Interrupted):
                    raise probe_error
                category = probe_result.get('failureCategory') or probe_error.category
                raise QaError(str(probe_error), probe_error.code, category) from probe_error
            if probe_result.get('verdict') != 'PASS':
                raise QaError(f'{self.args.probe} probe did not record a passing result',
                              category=probe_result.get('failureCategory') or 'infrastructure')
        else:
            print('Simulator QA is running; press Ctrl-C to stop the app and fixture.', flush=True)
            while True:
                self.check()
                time.sleep(0.2)

    def cleanup(self):
        errors = []
        if self.app_launched:
            try:
                self.command(['xcrun', 'simctl', 'terminate', self.args.simulator, APP_ID],
                             30, cleanup=True, allow_absent=True)
            except (QaError, OSError, subprocess.SubprocessError) as error:
                errors.append(f'Could not terminate the launched app: {error}')
        errors.extend(self.process_errors)
        if self.server is not None:
            try:
                if self.server_thread is not None and self.server_thread.is_alive():
                    state = fixture_state()
                    writes = state['writes']
                    reads = state.get('positionReads')
                    self.result['fixtureWriteCount'] = len(writes)
                    self.result['fixtureReadCount'] = len(reads) if isinstance(reads, list) else None
                    self.result['fixtureWrites'] = writes if self.args.keep_artifacts else writes[-20:]
                    self.result['fixtureReads'] = reads if self.args.keep_artifacts or not isinstance(reads, list) else reads[-20:]
                    if self.args.probe in ('information', 'focus') and self.result['fixtureWrites']:
                        errors.append(f'{self.args.probe} navigation produced fixture writes')
                else:
                    errors.append('Fixture stopped before its writes could be collected')
            except QaError as error:
                errors.append(str(error))
            finally:
                if self.server_thread is not None and self.server_thread.is_alive():
                    self.server.shutdown()
                    self.server_thread.join(timeout=2)
                    if self.server_thread.is_alive():
                        errors.append('Fixture server thread did not stop')
                self.server.server_close()
        if self.args.keep_artifacts:
            try:
                write_json(self.output / 'fixture-writes.json', self.result['fixtureWrites'])
            except OSError as error:
                errors.append(f'Could not save fixture writes: {error}')
        return errors


def main():
    args = arguments()
    try:
        output = output_directory(args.output)
    except (OSError, QaError) as error:
        print(f'Simulator QA: {error}', file=sys.stderr)
        return 1
    run = Run(args, output)
    print(f'Simulator QA artifacts: {output}', flush=True)
    try:
        # Reserve names before binding or invoking the simulator.
        write_json(output / 'result.json', run.result, exclusive=True)
        if args.keep_artifacts:
            write_json(output / 'fixture-writes.json', None, exclusive=True)
    except OSError as error:
        print(f'Cannot initialize artifacts: {error}', file=sys.stderr)
        return 1

    for signum in (signal.SIGINT, signal.SIGTERM):
        signal.signal(signum, run.on_signal)
    code = 0
    try:
        run.execute()
        run.check()
    except QaError as error:
        code = error.code
        run.result['error'] = str(error)
        run.result['failureCategory'] = error.category
        print(f'Simulator QA: {error}', file=sys.stderr, flush=True)
    except KeyboardInterrupt:
        run.interrupted = signal.SIGINT
        code = 128 + signal.SIGINT
        run.result['error'] = 'Interrupted by signal 2'
        run.result['failureCategory'] = 'interrupted'
        print('Simulator QA: Interrupted by signal 2', file=sys.stderr, flush=True)
    except Exception as error:
        code = 1
        run.result['error'] = f'Unexpected {type(error).__name__}: {error}'
        run.result['failureCategory'] = 'infrastructure'
        print(f'Simulator QA: {run.result["error"]}', file=sys.stderr, flush=True)
    finally:
        # A second interrupt must not interrupt the cleanup that makes the run safe.
        for signum in (signal.SIGINT, signal.SIGTERM):
            signal.signal(signum, signal.SIG_IGN)
        if run.interrupted is not None and code == 0:
            code = 128 + run.interrupted
            run.result['error'] = f'Interrupted by signal {run.interrupted}'
            run.result['failureCategory'] = 'interrupted'
        errors = run.cleanup()
        if errors:
            for error in errors:
                print(f'Simulator QA cleanup: {error}', file=sys.stderr, flush=True)
            run.result['cleanupErrors'] = errors
            if code == 0:
                code = 1
                run.result['failureCategory'] = 'infrastructure'
        run.result['status'] = 'passed' if code == 0 else ('interrupted' if run.interrupted else 'failed')
        run.result['exitCode'] = code
        try:
            run.result['disk']['freeBytesAfter'] = shutil.disk_usage(output).free
        except OSError as error:
            run.result['disk']['measurementError'] = str(error)
        try:
            write_json(output / 'result.json', run.result)
        except OSError as error:
            print(f'Cannot save simulator QA result: {error}', file=sys.stderr, flush=True)
            code = code or 1
    return code


if __name__ == '__main__':
    raise SystemExit(main())
