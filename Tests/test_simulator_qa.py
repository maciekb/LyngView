#!/usr/bin/env python3
"""Public CLI safety regressions; no simulator or amplifier is contacted."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parent.parent
NODE = shutil.which('node')


class SimulatorQaTests(unittest.TestCase):
    @unittest.skipUnless(NODE, 'Node is required for the native probe proxy regression')
    def test_probe_fixture_reads_bypass_environment_proxy(self):
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_GET(self):
                self.server.last_path = self.path
                # Invalid playback must stop the probe before native automation.
                body = json.dumps({'paused': False, 'writes': [], 'player': {}}).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        with tempfile.TemporaryDirectory() as directory, \
                ThreadingHTTPServer(('127.0.0.1', 8080), Handler) as fixture, \
                ThreadingHTTPServer(('127.0.0.1', 0), Handler) as proxy:
            temporary = Path(directory)
            marker = temporary / 'automation-was-started'
            device = temporary / 'agent-device'
            device.write_text('#!' + sys.executable + '\nfrom pathlib import Path\n'
                              + f'Path({str(marker)!r}).touch()\nraise SystemExit(99)\n')
            device.chmod(0o755)
            threads = []
            for server in (fixture, proxy):
                server.last_path = None
                thread = threading.Thread(target=server.serve_forever, daemon=True)
                thread.start()
                threads.append(thread)
            proxy_url = f'http://127.0.0.1:{proxy.server_port}'
            environment = {**os.environ, 'NODE_USE_ENV_PROXY': '1', 'NO_PROXY': '', 'no_proxy': '',
                           'PATH': str(temporary) + os.pathsep + os.environ['PATH']}
            for name in ('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy'):
                environment[name] = proxy_url
            try:
                for scenario in ('information', 'focus', 'seek'):
                    with self.subTest(scenario=scenario):
                        fixture.last_path = proxy.last_path = None
                        output = temporary / scenario
                        completed = subprocess.run(
                            [NODE, str(ROOT / f'Tests/Simulator{scenario.capitalize()}Probe.js'),
                             '--simulator', '00000000-0000-4000-8000-000000000001',
                             '--language', 'en', '--output', str(output)],
                            cwd=ROOT, env=environment, capture_output=True, text=True, timeout=20)
                        self.assertNotEqual(completed.returncode, 0, 'Invalid fixture must refuse native automation')
                        self.assertEqual(json.loads((output / f'{scenario}-result.json').read_text())['verdict'], 'FAIL')
                        self.assertEqual(fixture.last_path, '/__test/state', 'Read the actual loopback fixture')
                        self.assertIsNone(proxy.last_path, 'Fixture traffic escaped through the environment proxy')
                        self.assertFalse(marker.exists(), 'Invalid fixture must not start native automation')
            finally:
                for server, thread in zip((fixture, proxy), threads):
                    server.shutdown()
                    thread.join(timeout=2)

    @unittest.skipUnless(NODE, 'Node is required for native probe retention regressions')
    def test_probe_retention_and_failure_categories(self):
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_GET(self):
                state = {'paused': True, 'writes': [], 'player': {'state': 'paused',
                         'controls': {'seekTime': True}, 'trackRoles': {'title': 'Fixture'}}}
                body = json.dumps(state).encode()
                self.send_response(200)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        with tempfile.TemporaryDirectory() as directory, \
                ThreadingHTTPServer(('127.0.0.1', 8080), Handler) as fixture:
            temporary = Path(directory)
            device = temporary / 'agent-device'
            device.write_text('#!' + sys.executable + '''
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
command = args[0]
if command == 'open':
    data = {'session': args[args.index('--session') + 1], 'appBundleId': 'com.lyngview.app'}
elif command == 'snapshot':
    if os.environ.get('BAD_SNAPSHOT'):
        print(json.dumps({'success': False, 'error': 'automation unavailable'}))
        raise SystemExit(1)
    data = {'nodes': [{'type': 'Button', 'label': 'Information'},
                      {'type': 'StaticText', 'label': 'Fixture'}],
            'truncated': False, 'appBundleId': 'com.lyngview.app'}
elif command == 'screenshot':
    Path(args[1]).write_bytes(b'image')
    data = {'path': args[1]}
else:
    data = {}
print(json.dumps({'success': True, 'data': data}))
''')
            device.chmod(0o755)
            thread = threading.Thread(target=fixture.serve_forever, daemon=True)
            thread.start()
            try:
                for name, keep, tries, bad, category in (
                        ('pass', False, 0, False, None),
                        ('keep', True, 0, False, None),
                        ('app', False, 1, False, 'app'),
                        ('infrastructure', False, 0, True, 'infrastructure')):
                    with self.subTest(name=name):
                        output = temporary / name
                        environment = {**os.environ, 'PATH': str(temporary) + os.pathsep + os.environ['PATH']}
                        if bad:
                            environment['BAD_SNAPSHOT'] = '1'
                        completed = subprocess.run(
                            [NODE, str(ROOT / 'Tests/SimulatorFocusProbe.js'),
                             '--simulator', '00000000-0000-4000-8000-000000000001',
                             '--language', 'en', '--output', str(output),
                             '--up-tries', str(tries), '--down-tries', '0', '--exit-tries', '0',
                             '--keep-artifacts', str(keep).lower()],
                            cwd=ROOT, env=environment, capture_output=True, text=True, timeout=20)
                        result = json.loads((output / 'focus-result.json').read_text())
                        self.assertEqual(result['failureCategory'], category, completed.stderr)
                        self.assertEqual(completed.returncode == 0, category is None)
                        snapshots = list(output.glob('focus-*.json'))
                        screenshots = list(output.glob('focus-*.png'))
                        if keep:
                            self.assertTrue(screenshots)
                            self.assertGreater(len(snapshots), 1)
                        elif category == 'app':
                            self.assertGreater(len(snapshots), 1)
                            self.assertLessEqual(len(snapshots), 7)
                            self.assertEqual(len(screenshots), 1)
                        else:
                            self.assertEqual([path.name for path in snapshots], ['focus-result.json'])
                            self.assertFalse(screenshots)
            finally:
                fixture.shutdown()
                thread.join(timeout=2)

    def test_interruption_releases_fixture_and_stops_owned_command(self):
        with tempfile.TemporaryDirectory() as directory:
            temporary = Path(directory)
            app = temporary / 'LyngView.app'
            app.mkdir()
            (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.lyngview.app'}))
            marker = temporary / 'owned-command-pid'
            xcrun = temporary / 'xcrun'
            xcrun.write_text('#!' + sys.executable + '\nimport os, time\nfrom pathlib import Path\n'
                             + f'marker = Path({str(marker)!r})\n'
                             + 'pending = marker.with_suffix(".pending")\npending.write_text(str(os.getpid()))\n'
                             + 'pending.replace(marker)\ntime.sleep(120)\n')
            xcrun.chmod(0o755)
            launcher = subprocess.Popen(
                [sys.executable, str(ROOT / 'Tests/simulator_qa.py'),
                 '--simulator', '00000000-0000-4000-8000-000000000001', '--app', str(app),
                 '--output', str(temporary / 'evidence')],
                cwd=ROOT, env={**os.environ, 'PATH': str(temporary) + os.pathsep + os.environ['PATH']},
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            owned_pid = None
            try:
                deadline = time.monotonic() + 10
                while not marker.exists() and launcher.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(marker.exists(), 'The launcher must start its owned simulator command')
                owned_pid = int(marker.read_text())
                with urlopen('http://127.0.0.1:8080/__test/state', timeout=2) as response:
                    self.assertTrue(json.load(response)['paused'], 'The owned fixture must be ready')
                unrelated = temporary / 'evidence' / 'unrelated.txt'
                unrelated.write_text('leave me alone')
                launcher.send_signal(signal.SIGTERM)
                output, _ = launcher.communicate(timeout=10)
                self.assertNotEqual(launcher.returncode, 0, output)
                with self.assertRaises(ProcessLookupError, msg='Interrupted simulator command survived'):
                    os.kill(owned_pid, 0)
                with self.assertRaises(OSError, msg='Interrupted fixture is still listening'):
                    socket.create_connection(('127.0.0.1', 8080), timeout=1)
                self.assertEqual(unrelated.read_text(), 'leave me alone')
                summary = json.loads((temporary / 'evidence' / 'result.json').read_text())
                self.assertEqual(summary['failureCategory'], 'interrupted')
                self.assertIn('freeBytesBefore', summary['disk'])
                self.assertIn('freeBytesAfter', summary['disk'])
                self.assertFalse((temporary / 'evidence' / 'fixture-writes.json').exists())
            finally:
                if launcher.poll() is None:
                    launcher.kill()
                launcher.communicate(timeout=5)
                if owned_pid is not None:
                    try:
                        os.kill(owned_pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass

    def test_occupied_fixture_port_refuses_before_touching_simulator(self):
        with tempfile.TemporaryDirectory() as directory, socket.socket() as occupied:
            temporary = Path(directory)
            occupied.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            occupied.bind(('127.0.0.1', 8080))
            occupied.listen()
            app = temporary / 'LyngView.app'
            app.mkdir()
            (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.lyngview.app'}))
            marker = temporary / 'simulator-was-touched'
            xcrun = temporary / 'xcrun'
            xcrun.write_text('#!' + sys.executable + '\nfrom pathlib import Path\n'
                             + f'Path({str(marker)!r}).touch()\nraise SystemExit(99)\n')
            xcrun.chmod(0o755)
            result = subprocess.run(
                [sys.executable, str(ROOT / 'Tests/simulator_qa.py'),
                 '--simulator', '00000000-0000-4000-8000-000000000001', '--app', str(app),
                 '--output', str(temporary / 'evidence')],
                cwd=ROOT, env={**os.environ, 'PATH': str(temporary) + os.pathsep + os.environ['PATH']},
                capture_output=True, text=True, timeout=15)
            self.assertNotEqual(result.returncode, 0, 'An existing service must never be adopted')
            self.assertIn('port 8080', (result.stdout + result.stderr).lower())
            self.assertFalse(marker.exists(), 'Refuse the occupied fixture port before any simulator operation')
            self.assertEqual(occupied.getsockname(), ('127.0.0.1', 8080))
            with socket.create_connection(('127.0.0.1', 8080), timeout=1):
                pass  # The unrelated listener must remain alive.


if __name__ == '__main__':
    unittest.main()
