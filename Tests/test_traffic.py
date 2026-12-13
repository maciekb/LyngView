#!/usr/bin/env python3
import contextlib
import io
import plistlib
import tempfile
import unittest
from pathlib import Path

import measure_traffic


class TrafficTests(unittest.TestCase):
    def test_windows_count_real_events_and_exclude_boundary_end(self):
        report = measure_traffic.summarize([
            '100\tstart\n', '101\thttp:player\n', '129.9\ttcp:3\n',
            '130\twebsocket:rx\n', '131\terror:websocket\n',
            '132\treconnect:websocket\n', '133\ttrack-change\n',
            '134\tsource-change\n', '280\thttp:position\n',
        ], 30, 180)
        self.assertEqual(report['startup']['http'], {'player': 1})
        self.assertEqual(report['startup']['tcp_commands'], 3)
        self.assertEqual(report['steady']['websocket_rx_messages'], 1)
        self.assertEqual(report['steady']['websocket_tx_messages'], 0)
        self.assertEqual(report['steady']['reconnects'], 1)
        self.assertEqual(report['steady']['errors'], 1)
        self.assertEqual(report['steady']['track_changes'], 1)
        self.assertEqual(report['steady']['source_changes'], 1)
        self.assertEqual(report['steady']['http'], {})

    def test_modes_require_explicit_authorization(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / 'LyngView.app'
            app.mkdir()
            with (app / 'Info.plist').open('wb') as f:
                plistlib.dump({'CFBundleIdentifier': measure_traffic.APP_ID}, f)
            base = ['--simulator', '00000000-0000-0000-0000-000000000001',
                    '--app', str(app), '--output', str(Path(directory) / 'report.json')]
            self.assertEqual(measure_traffic.arguments(base).host, '127.0.0.1')
            for extra in (['--host', 'example.local'], ['--mode', 'live-readonly'],
                          ['--mode', 'live-readonly', '--host', 'example.local', '--allow', 'next'],
                          ['--mode', 'live-control', '--host', 'example.local'],
                          ['--mode', 'live-control', '--host', 'example.local', '--allow', 'volume']):
                with self.subTest(extra=extra), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    measure_traffic.arguments(base + extra)
            args = measure_traffic.arguments(base + ['--mode', 'live-control', '--host', 'example.local', '--allow', 'next'])
            self.assertEqual(args.allow, ['next'])


if __name__ == '__main__':
    unittest.main()
