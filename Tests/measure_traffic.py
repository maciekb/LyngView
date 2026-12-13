#!/usr/bin/env python3
"""Measure the existing client traffic in an explicitly selected tvOS simulator."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import threading
import time
import uuid

sys.dont_write_bytecode = True
import serve_simulator

ROOT = Path(__file__).resolve().parent.parent
APP_ID = 'com.lyngview.app'
APP = ROOT / '.build/Build/Products/Debug-appletvsimulator/LyngView.app'
OPERATIONS = ('pause', 'stop', 'next', 'previous')


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--simulator', required=True, help='Full tvOS simulator UDID')
    parser.add_argument('--duration', type=int, default=180, help='Observation seconds (default: 180)')
    parser.add_argument('--startup', type=int, default=30, help='Startup window seconds (default: 30)')
    parser.add_argument('--mode', choices=('fixture', 'live-readonly', 'live-control'), default='fixture')
    parser.add_argument('--host', help='Explicit host for live modes; never used in fixture mode')
    parser.add_argument('--allow', action='append', choices=OPERATIONS, default=[],
                        help='Authorize one player operation in live-control mode; repeat as needed')
    parser.add_argument('--app', type=Path, default=APP, help='Already-built simulator app')
    parser.add_argument('--output', type=Path, required=True, help='New report file, never overwritten')
    args = parser.parse_args(argv)
    try:
        if str(uuid.UUID(args.simulator)).upper() != args.simulator.upper():
            raise ValueError()
    except ValueError:
        parser.error('--simulator must be a canonical UDID')
    if args.duration < 1 or not 0 < args.startup < args.duration:
        parser.error('--duration must exceed the positive --startup window')
    if args.mode == 'fixture':
        if args.host or args.allow:
            parser.error('fixture mode does not accept --host or --allow')
        args.host = '127.0.0.1'
    else:
        if not args.host or not re.fullmatch(r'[A-Za-z0-9.-]+', args.host):
            parser.error('live modes require an explicit hostname or IPv4 address without a port')
        if args.mode == 'live-readonly' and args.allow:
            parser.error('--allow requires live-control')
        if args.mode == 'live-control' and not args.allow:
            parser.error('live-control requires at least one explicit --allow')
    try:
        with (args.app / 'Info.plist').open('rb') as f:
            if plistlib.load(f).get('CFBundleIdentifier') != APP_ID:
                raise ValueError('wrong bundle identifier')
    except (OSError, ValueError, plistlib.InvalidFileException, AttributeError) as error:
        parser.error(f'Invalid built app: {error}')
    return args


def summarize(lines, startup, duration):
    events = []
    for line in lines:
        timestamp, kind = line.rstrip('\n').split('\t', 1)
        events.append((float(timestamp), kind))
    if not events or events[0][1] != 'start':
        raise ValueError('No measurement start marker; use an app built with traffic instrumentation')
    origin = events[0][0]
    result = {}
    for name, lower, upper in (('startup', 0, startup), ('steady', startup, duration)):
        counts = Counter()
        for timestamp, kind in events:
            if not lower <= timestamp - origin < upper or kind == 'start':
                continue
            if kind.startswith('tcp:'):
                counts['tcp:commands'] += int(kind.split(':', 1)[1])
            else:
                counts[kind] += 1
        result[name] = {'seconds': upper - lower, 'http': {}, 'tcp_commands': counts['tcp:commands'],
                        'websocket_rx_messages': counts['websocket:rx'], 'websocket_tx_messages': 0,
                        'reconnects': counts['reconnect'] + counts['reconnect:websocket'],
                        'errors': sum(value for key, value in counts.items() if key.startswith('error:')),
                        'track_changes': counts['track-change'], 'source_changes': counts['source-change'],
                        'blocked_writes': counts['blocked:setData']}
        result[name]['http'] = {key[5:]: value for key, value in sorted(counts.items()) if key.startswith('http:')}
    return result


def main(argv=None):
    args = arguments(argv)
    server = None
    thread = None
    launched = False
    output = None
    trace = None
    completed = False
    simctl = ['xcrun', 'simctl']
    env = {k: v for k, v in os.environ.items() if k.lower() not in ('http_proxy', 'https_proxy', 'all_proxy')
           and not k.startswith('SIMCTL_CHILD_LYNGVIEW_TRAFFIC_')}

    def command(*parts, check=True, **kwargs):
        return subprocess.run([*simctl, *parts], env=env, check=check, text=True, **kwargs)

    try:
        output = args.output.open('x', encoding='utf-8')
        if args.mode == 'fixture':
            server = serve_simulator.create_server()
            thread = threading.Thread(target=server.serve_forever, kwargs={'poll_interval': 0.1}, daemon=True)
            thread.start()
        devices = json.loads(command('list', 'devices', 'available', '--json', capture_output=True).stdout)['devices']
        matches = [device for runtime, entries in devices.items() if runtime.startswith('com.apple.CoreSimulator.SimRuntime.tvOS-')
                   for device in entries if device.get('udid', '').upper() == args.simulator.upper()
                   and device.get('isAvailable') is True]
        if len(matches) != 1:
            raise ValueError('Selected simulator is not an available tvOS simulator')
        if matches[0]['state'] == 'Shutdown':
            command('boot', args.simulator)
        command('bootstatus', args.simulator, '-b')
        subprocess.run(['agent-device', 'install', APP_ID, str(args.app.resolve()), '--platform', 'ios',
                        '--target', 'tv', '--udid', args.simulator, '--session', f'traffic-{os.getpid()}'],
                       check=True, timeout=130)
        command('terminate', args.simulator, APP_ID, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        container = Path(command('get_app_container', args.simulator, APP_ID, 'data', capture_output=True).stdout.strip())
        trace = container / 'tmp' / f'lyngview-traffic-{uuid.uuid4()}.tsv'
        env.update(SIMCTL_CHILD_LYNGVIEW_TRAFFIC_MODE=args.mode,
                   SIMCTL_CHILD_LYNGVIEW_TRAFFIC_HOST=args.host,
                   SIMCTL_CHILD_LYNGVIEW_TRAFFIC_ALLOW=','.join(args.allow),
                   SIMCTL_CHILD_LYNGVIEW_TRAFFIC_FILE=str(trace))
        launched = True
        # Older and Release apps ignore the guarded environment. Never give them a live destination.
        command('launch', args.simulator, APP_ID, '-amplifierHost', '127.0.0.1')
        deadline = time.monotonic() + 15
        while not trace.exists() or not trace.stat().st_size:
            if time.monotonic() >= deadline:
                raise ValueError('No measurement start marker; rebuild the Debug simulator app')
            time.sleep(0.1)
        time.sleep(args.duration)
        command('terminate', args.simulator, APP_ID)
        launched = False
        with trace.open(encoding='utf-8') as f:
            summary = summarize(f, args.startup, args.duration)
        report = {'mode': args.mode, 'host': args.host, 'duration_seconds': args.duration,
                  'allowed_operations': args.allow, 'windows': summary}
        if server:
            with serve_simulator.fixtures.LOCK:
                report['fixture_writes'] = list(serve_simulator.fixtures.STATE['writes'])
        json.dump(report, output, indent=2)
        output.write('\n')
        output.flush()
        completed = True
        print(f'Traffic report: {args.output}')
        return 0
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f'Traffic measurement failed: {error}', file=sys.stderr)
        return 1
    finally:
        if launched:
            command('terminate', args.simulator, APP_ID, check=False)
        if trace is not None:
            trace.unlink(missing_ok=True)
        if server:
            if thread and thread.is_alive():
                server.shutdown()
                thread.join()
            server.server_close()
        if output:
            output.close()
            if not completed:
                args.output.unlink(missing_ok=True)


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    sys.exit(main())
