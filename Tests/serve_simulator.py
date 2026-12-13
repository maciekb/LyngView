#!/usr/bin/env python3
"""Serve repository fixtures on loopback for native simulator acceptance only."""
import argparse
import importlib.util
from http.server import ThreadingHTTPServer
from pathlib import Path
import sys

SCENARIOS = ('track', 'long-feedback', 'long-metadata', 'long-metadata-feedback',
             'seek-stationary', 'seek-applied')

spec = importlib.util.spec_from_file_location('fixtures', Path(__file__).with_name('run.py'))
fixtures = importlib.util.module_from_spec(spec)
previous_dont_write_bytecode = sys.dont_write_bytecode
try:
    sys.dont_write_bytecode = True
    spec.loader.exec_module(fixtures)
finally:
    sys.dont_write_bytecode = previous_dont_write_bytecode


def create_server(scenario='track', *, seekable=True):
    """Return a bound loopback fixture server; the caller owns its lifetime."""
    if scenario not in SCENARIOS:
        raise ValueError(f'Unknown simulator fixture scenario: {scenario}')
    server = ThreadingHTTPServer(('127.0.0.1', 8080), fixtures.Handler)
    try:
        with fixtures.LOCK:
            fixtures.reset()
            fixtures.STATE['paused'] = True
            fixtures.STATE['player']['state'] = 'paused'
            fixtures.STATE['player']['controls']['seekTime'] = seekable
            fixtures.STATE['player']['trackRoles'].pop('icon', None)
            fixtures.STATE['playerEvents'] = True
            if scenario in ('seek-stationary', 'seek-applied'):
                fixtures.STATE['position'] = 2000
                fixtures.STATE['seekBehavior'] = 'ignore' if scenario == 'seek-stationary' else 'apply'
            if scenario in ('long-feedback', 'long-metadata-feedback'):
                fixtures.STATE['player']['error'] = (
                    'Fixture warning: The playback command could not be confirmed because the source returned '
                    'incomplete information. Check the current playback position before trying again. '
                    'End of fixture warning.')
            if scenario == 'long-metadata':
                fixtures.STATE['player']['controls']['playMode'] = {'shuffleRepeatAll': True}
            if scenario in ('long-metadata', 'long-metadata-feedback'):
                fixtures.STATE['presets'] = {
                    '1': {'title': 'Fixture Radio', 'path': 'fixture:station-a'},
                    '2': {'title': 'An unusually long radio station name with a regional edition', 'path': 'fixture:station-b'},
                    '3': {'title': 'Classical', 'path': 'fixture:station-c'},
                    '4': {'title': 'Jazz', 'path': 'fixture:station-d'},
                }
                roles = fixtures.STATE['player']['trackRoles']
                roles['title'] = 'A long fixture track title for testing the listening surface across multiple lines'
                roles['mediaData']['metaData']['artist'] = 'A long fixture artist name for testing readable metadata'
                roles['mediaData']['metaData']['album'] = 'A long fixture album name for testing available space'
                # The compact Information view fits a normal album on one screen.
                # Exercise scrolling with a long, distinct playlist description.
                roles['mediaData']['metaData']['playbackSource'] = (
                    'Symphonic works and concert recordings from the European summer festivals: '
                    'Vienna, Berlin, Salzburg, Lucerne and Edinburgh — historical performances, '
                    'remastered editions, alternate takes and previously unreleased encores '
                    'selected from the complete radio archive of the twentieth century.')
    except BaseException:
        server.server_close()
        raise
    return server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scenario', choices=SCENARIOS, default='track')
    args = parser.parse_args()
    with create_server(args.scenario) as server:
        print(f'Simulator fixture: 127.0.0.1:8080, scenario={args.scenario}; TCP unavailable', flush=True)
        server.serve_forever()


if __name__ == '__main__':
    main()
