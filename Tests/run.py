#!/usr/bin/env python3
"""Local-only regression server; never contacts or changes the amplifier."""
import argparse
import base64
import hashlib
import copy
import os
import json
from pathlib import Path
import re
import shutil
import select
import socketserver
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

ROOT = Path(__file__).resolve().parent.parent
BASE = json.loads((ROOT / 'Tests/Fixtures/active.json').read_text())
LOCK = threading.Lock()
STATE = {}
PRESET_RELEASE = threading.Event()
SLOT_RELEASE = threading.Event()

def reset():
    STATE.clear()
    PRESET_RELEASE.clear()
    SLOT_RELEASE.clear()
    STATE.update(player=copy.deepcopy(BASE), position=10000, mode='normal', writes=[], queues={}, counter=0,
                 presetPath='fixture:station-a', silent=False, delay=0, failAfterWrite=False, liePaused=False,
                 paused=False, malformed=False, writeBody=None, presetPollFailures=0, activePolls={}, maxPolls={},
                 seekBehavior='apply', positionReads=[], seekStates=[], seekReadCount=0)
    STATE.update(presets=None, radioOnPreset=False, clearStopped=False, inputID=22,
                 presetBehavior='normal', presetReads=[], presetSnapshots=0,
                 pendingPreset=None, presetFailPlayer=False, presetReadDelay=0, presetHoldWaiting=False,
                 presetHoldReleased=False, presetHoldIdentity=None, tracePresetReads=False,
                 tcpOmitSource=False, tcpQueries=[], presetSlotReads=[], presetSlotDelay={},
                 presetQueueSnapshots={}, presetSlotFailures=0, presetPageReads=0, presetPageDelay=0)

def preset(index):
    if STATE['presets'] is not None:
        return STATE['presets'].get(str(index), {'title':'','path':'','mediaData':''})
    return {'title':'Fixture Radio','path':STATE['presetPath']} if index==1 and STATE['presetPath'] else {'title':'','path':'','mediaData':''}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        url = urlparse(self.path)
        params = {k:v[0] for k,v in parse_qs(url.query, keep_blank_values=True).items()}
        if url.path == '/__test/hold-confirmed':
            with LOCK: STATE['presetHoldWaiting'] = True
            released = PRESET_RELEASE.wait(60)
            with LOCK: STATE['presetHoldWaiting'] = False
            self.send_response(200 if released else 408)
            self.end_headers()
            return
        if url.path == '/__test/release-confirmed':
            with LOCK:
                released = STATE['presetHoldWaiting'] and not STATE['presetHoldReleased']
                if released:
                    STATE['presetHoldReleased'] = True
                    PRESET_RELEASE.set()
            self.send_response(200 if released else 409)
            self.end_headers()
            return
        if url.path == '/__test/ack-confirmed':
            with LOCK:
                valid = STATE['presetHoldReleased'] and params.get('current') in ('true', 'false')
                if valid: STATE['presetHoldIdentity'] = params['current'] == 'true'
            self.send_response(200 if valid else 409)
            self.end_headers()
            return
        status = 200
        hold_slot = False
        with LOCK:
            if url.path == '/__test/reset': reset(); value = {}
            elif url.path == '/__test/config':
                STATE.update(json.loads(params.get('value', '{}'))); value = {}
            elif url.path == '/__test/state':
                value = copy.deepcopy({k:v for k,v in STATE.items() if k != 'queues'})
                value['queueSizes'] = {k:len(v) for k,v in STATE['queues'].items()}
                value['queuePaths'] = {k:sorted(v) for k,v in STATE['queues'].items()}
            elif url.path == '/api/getRows':
                if params != {'from':'0', 'to':'19', 'roles':'@all', 'path':'presets:/data', 'type':'structure'}:
                    status=400; value={}
                elif STATE.get('failReads'):
                    status=503; value={}
                else:
                    STATE['presetPageReads'] += 1
                    value={'rowsCount':20, 'rows':[copy.deepcopy(preset(i)) if preset(i).get('path') else {} for i in range(20)]}
            elif url.path.endswith('/getData'):
                if STATE.get('failReads') or (STATE['failAfterWrite'] and STATE['writes']): status=503; value={}
                elif params.get('roles') != 'value': status=400; value={}
                else:
                    path = params['path']
                    if path == 'player:player/data':
                        if STATE['tracePresetReads'] and STATE['writes']:
                            if STATE['pendingPreset'] is not None and STATE['presetSnapshots'] >= 1:
                                STATE['player']['mediaRoles'] = STATE['pendingPreset']
                                STATE['player']['state'] = 'playing'
                                STATE['pendingPreset'] = None
                            status = 503 if STATE['presetFailPlayer'] else 200
                            STATE['presetReads'].append({'path':path, 'status':status,
                                                         'state':STATE['player']['state'],
                                                         'media':copy.deepcopy(STATE['player'].get('mediaRoles')),
                                                         'playId':copy.deepcopy(STATE['player'].get('playId'))})
                            STATE['presetSnapshots'] += 1
                        value = [copy.deepcopy(STATE['player'])]
                        if STATE['malformed']: value[0]['controls']['pause'] = 'wrong-type'
                        if STATE['seekStates']: value[0]['state'] = STATE['seekStates'].pop(0)
                    elif path == 'player:player/data/playTime':
                        if STATE['seekBehavior'] == 'missing' and not STATE['writes']:
                            status=503; value={}
                        else:
                            if STATE['seekBehavior']=='progress' and STATE['writes']:
                                STATE['seekReadCount'] += 1
                                if STATE['seekReadCount'] == 2: STATE['position'] += 2000
                            STATE['positionReads'].append(STATE['position'])
                            value=[{'type':'i64_', 'i64_':STATE['position']}]
                            if 'playerAfterPosition' in STATE:
                                STATE['player'] = STATE.pop('playerAfterPosition')
                    elif path == 'settings:/mediaPlayer/playMode':
                        value=[{'type':'playerPlayMode','playerPlayMode':STATE['mode']}]
                    elif path.startswith('settings:/presets/presets/'):
                        index=int(path.rsplit('/',1)[1])
                        STATE['presetSlotReads'].append(index)
                        if STATE['presetSlotFailures']:
                            STATE['presetSlotFailures'] -= 1
                            status=503; value={}
                        else:
                            value=[copy.deepcopy(preset(index))]
                    else: status=404; value={}
            elif url.path.endswith('/modifyQueue'):
                queue=params.get('queueId') or f"queue-{STATE['counter']}"
                STATE['counter']+=1
                subscriptions=json.loads(params['subscribe']); unsubscribe=json.loads(params['unsubscribe'])
                paths=STATE['queues'].setdefault(queue,set())
                paths.update(x['path'] for x in subscriptions)
                paths.difference_update(x['path'] for x in unsubscribe)
                if any(x['path'].startswith('settings:/presets/presets/') for x in subscriptions):
                    STATE['presetQueueSnapshots'][queue] = [copy.deepcopy(preset(i)) for i in range(10)]
                if 'settings:/presets/presets/1' not in paths:
                    STATE['presetQueueSnapshots'].pop(queue, None)
                value=queue
            elif url.path.endswith('/pollQueue'):
                value=[]
                key=params['queueId']
                STATE['lastPollTimeout'] = int(params['timeout'])
                # A cancelled idle request may outlive this fixture's reset.
                pollCounts = STATE['activePolls']
                if key not in STATE['activePolls'] and STATE.get('historicalFirstBatch'):
                    STATE['position'] = 32000
                    STATE['presetPath'] = 'fixture:turnover'
                    value = [{'itemType':'update', 'path':'player:player/data/playTime',
                              'itemValue':{'type':'i64_', 'i64_':500}}]
                STATE['activePolls'][key]=STATE['activePolls'].get(key,0)+1
                STATE['maxPolls'][key]=max(STATE['maxPolls'].get(key,0),STATE['activePolls'][key])
                paths=STATE['queues'].get(key,set())
                if 'settings:/presets/presets/1' in paths and STATE['presetPollFailures'] > 0:
                    STATE['presetPollFailures'] -= 1
                    status = 503
                if not STATE['silent']:
                    if not STATE['paused']: STATE['position']+=100
                    if 'player:player/data/playTime' in paths:
                        value=[{'itemType':'update','path':'player:player/data/playTime','itemValue':{'type':'i64_','i64_':STATE['position']}}]
                    if 'settings:/presets/presets/1' in paths and status == 200:
                        previous=STATE['presetQueueSnapshots'][key]
                        current=[copy.deepcopy(preset(i)) for i in range(10)]
                        value.extend({'itemType':'update','path':f'settings:/presets/presets/{i}','itemValue':{'type':'audio'}}
                                     for i in range(10) if previous[i] != current[i])
                        STATE['presetQueueSnapshots'][key]=current
                        if previous != current and STATE.pop('holdSlotUntilWrite', False):
                            hold_slot = True
                            STATE['slotEventHeld'] = True
                            SLOT_RELEASE.clear()
                    if 'player:player/data' in paths and STATE.get('playerEvents', False):
                        value.append({'itemType':'update','path':'player:player/data','itemValue':copy.deepcopy(STATE['player'])})
            elif url.path.endswith('/setData'):
                payload=json.loads(params['value'])
                STATE['writes'].append({'path':params.get('path'),'roles':params.get('roles'),'value':payload})
                if STATE.pop('slotEventHeld', False):
                    SLOT_RELEASE.set()
                if params.get('roles') != 'activate':status=400
                control=payload.get('control')
                if control=='pause':
                    STATE['paused']=not STATE['paused']
                    STATE['player']['state']='playing' if STATE['liePaused'] or not STATE['paused'] else 'paused'
                elif control=='stop':
                    STATE['player']['state']='stopped';STATE['paused']=True
                    if STATE['clearStopped']:
                        STATE['player']['trackRoles']={};STATE['player']['mediaRoles']={};STATE['player'].pop('controls',None)
                elif control=='next': STATE['player']['playId']['timestamp']+=1;STATE['position']=0
                elif control=='previous': STATE['position']=0
                elif control=='seekTime':
                    if STATE['seekBehavior'] in ('apply', 'missing'): STATE['position']=payload['time']
                    elif STATE['seekBehavior']=='natural-step': STATE['position']+=1208
                    elif STATE['seekBehavior'] in ('state-change', 'state-bracket'):
                        STATE['position']+=1000
                        STATE['seekStates'] = (['playing', 'playing', 'paused', 'paused']
                                               if STATE['seekBehavior']=='state-change'
                                               else ['playing', 'paused', 'paused', 'paused'])
                    elif STATE['seekBehavior']=='track':
                        STATE['player']['playId']['timestamp']+=1
                        STATE['position']=payload['time']
                elif control=='changePlayMode':STATE['mode']=payload['playMode']
                elif params.get('path')=='presets:/playPreset':
                    selected=preset(payload['i32_'])
                    STATE['presetReads'] = []
                    if 'controlAfterPreset' in STATE:
                        STATE['controlFrames'] = STATE.pop('controlAfterPreset')
                    STATE['presetSnapshots'] = 0
                    behavior = STATE['presetBehavior']
                    if behavior != 'no-effect' and STATE['writeBody'] is not False:
                        STATE['player']['playId']['timestamp']+=1
                        media = {'title':selected['title'],'path':selected['path']}
                        if behavior == 'wrong-path': media['path'] = 'fixture:other'
                        if behavior == 'delayed':
                            STATE['pendingPreset'] = media
                        else:
                            STATE['player']['mediaRoles'] = media
                            STATE['player']['state'] = 'paused' if behavior == 'paused' else 'playing'
                        if STATE['radioOnPreset']:
                            STATE['player']['trackRoles']={'title':'Artist - Song','mediaData':{'metaData':{'serviceID':'airableRadios','radioStation':True}}}
                            STATE['player']['controls']={'next_':False,'previous':False,'seekTime':False}
                            STATE['player'].pop('status',None)
                        STATE['paused'] = behavior == 'paused'
                value=STATE['writeBody']
                if value is None and params.get('path')=='presets:/playPreset': value=True
            else: status=404;value={}
            delay=STATE['delay'] if url.path.endswith('/getData') else (0.06 if url.path.endswith('/pollQueue') else 0)
            if url.path.endswith('/getRows'):
                delay = STATE['delay'] + STATE['presetPageDelay']
            if url.path.endswith('/pollQueue') and params['timeout'] == '15':
                delay += STATE.get('idleDelay', 0)
            if url.path.endswith('/getData') and params.get('path') == 'player:player/data' and STATE['writes']:
                delay += STATE['presetReadDelay']
            if url.path.endswith('/getData') and params.get('path', '').startswith('settings:/presets/presets/'):
                delay += STATE['presetSlotDelay'].get(params['path'].rsplit('/', 1)[1], 0)
        if hold_slot:
            SLOT_RELEASE.wait(5)
        time.sleep(delay)
        if url.path.endswith('/pollQueue'):
            with LOCK:
                pollCounts[params['queueId']] -= 1
        body=json.dumps(value).encode()
        try:
            self.send_response(status);self.send_header('Content-Type','application/json')
            self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):pass

class ControlHandler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args): pass

    def do_GET(self):
        if self.path != '/' or self.headers.get('Sec-WebSocket-Protocol') != 'control':
            self.send_error(400)
            return
        key = self.headers['Sec-WebSocket-Key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
        self.send_response(101)
        self.send_header('Connection', 'Upgrade')
        self.send_header('Upgrade', 'websocket')
        self.send_header('Sec-WebSocket-Protocol', 'control')
        self.send_header('Sec-WebSocket-Accept', base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        self.close_connection = True
        try:
            while True:
                with LOCK:
                    frames = STATE.pop('controlFrames', [])
                for frame in frames:
                    data = json.dumps(frame).encode()
                    size = bytes([len(data)]) if len(data) < 126 else b'\x7e' + len(data).to_bytes(2, 'big')
                    self.wfile.write(b'\x81' + size + data)
                if select.select([self.connection], [], [], 0.02)[0]:
                    message = self.connection.recv(512)
                    if message and message[0] & 15 != 8:
                        with LOCK: STATE['clientSentData'] = True
                    return
        except ConnectionError:
            return


class TCPHandler(socketserver.BaseRequestHandler):
    def handle(self):
        queries = self.request.recv(4096).decode().split('\r')
        queries = [query[1:-1] for query in queries if query.startswith('!') and query.endswith('?')]
        with LOCK:
            input_id = STATE['inputID']
            omit_source = STATE['tcpOmitSource']
            STATE['tcpQueries'].append(queries)
        replies = {
            'DEVICE': '!DEVICE(TDAI-2210)', 'SWVER': '!SWVER(1.1.8)',
            'VOL': '!VOL(-419)', 'MUTE': '!MUTE(OFF)',
            'SRCNAME': f'!SRCNAME({input_id},"Fixture, Input")',
            'AUDIOSTATUS': '!AUDIOSTATUS("PCM 16,44.1 kHz")',
            'RPNAME': '!RPNAME(9,"Global")', 'VOINAME': '!VOINAME(2,"Muzyka")',
        }
        data = '\r\n'.join(replies[query] for query in queries
                           if query in replies and not (query == 'SRCNAME' and omit_source))
        if data:
            data = (data + '\r\n').encode()
            try:
                middle = len(data) // 2
                self.request.sendall(data[:middle])
                self.request.sendall(data[middle:])
            except OSError: pass

def validate_localizations():
    tables = {}
    for language in ('en', 'pl'):
        path = ROOT/'LyngView'/f'{language}.lproj'/'Localizable.strings'
        tables[language] = json.loads(subprocess.check_output(
            ['plutil', '-convert', 'json', '-o', '-', str(path)], text=True))
    if tables['en'].keys() != tables['pl'].keys():
        raise RuntimeError('English and Polish localization keys differ')
    for key, english in tables['en'].items():
        polish = tables['pl'][key]
        if not english or not polish or english.count('%@') != polish.count('%@'):
            raise RuntimeError(f'Missing translation or mismatched format arguments: {key}')
    for source in (ROOT/'LyngView').glob('*.swift'):
        for key in re.findall(r'L10n\.(?:text|format)\("([^"\n]+)"', source.read_text()):
            if key not in tables['en']:
                raise RuntimeError(f'Missing localization resource in {source.name}: {key}')
    print(f'PASS: {len(tables["en"])} bilingual text resources', flush=True)

if __name__=='__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--seek-case', choices=['stationary', 'unchanged target', 'paused jump', 'playing jump',
                                              'natural progress', 'natural step', 'track change', 'state change',
                                              'state bracket', 'missing baseline'])
    args = parser.parse_args()
    # Run tooling checks before the regression server owns port 8080.
    subprocess.run([sys.executable, '-B', '-m', 'unittest', 'discover', '-s', str(ROOT/'Tests'),
                    '-p', 'test_*.py', '-v'], cwd=ROOT, check=True)
    validate_localizations()
    build=ROOT/'.build/regressions';build.mkdir(parents=True,exist_ok=True)
    binary=build/'RegressionTests'
    modules = [str(ROOT/'LyngView'/f'{name}.swift') for name in
               ('NetworkPolicy', 'AmplifierControl', 'PlaybackObserver', 'PresetRepository', 'CommandCoordinator', 'Artwork')]
    subprocess.run(['xcrun','swiftc','-D','TRAFFIC_TESTS','-swift-version','5',str(ROOT/'LyngView/Playback.swift'),str(ROOT/'LyngView/ListeningPresentation.swift'),
                    str(ROOT/'LyngView/ListeningRemote.swift'),
                    *modules,
                    str(ROOT/'LyngView/AmplifierStatus.swift'),str(ROOT/'LyngView/Localization.swift'),str(ROOT/'Tests/RegressionTests.swift'),'-o',str(binary)],check=True)
    for language in ('en', 'pl'):
        shutil.copytree(ROOT/'LyngView'/f'{language}.lproj', build/f'{language}.lproj', dirs_exist_ok=True)
    localization_binary=build/'LocalizationTests'
    subprocess.run(['xcrun','swiftc','-swift-version','5',str(ROOT/'LyngView/Localization.swift'),
                    str(ROOT/'LyngView/Playback.swift'),str(ROOT/'LyngView/ListeningPresentation.swift'),str(ROOT/'LyngView/AmplifierStatus.swift'),
                    *modules,
                    str(ROOT/'Tests/LocalizationTests.swift'),'-o',str(localization_binary)],check=True)
    for languages, expected in [('(pl-PL)', 'pl'), ('(en-GB)', 'en'), ('(de-DE, pl-PL)', 'en')]:
        subprocess.run([str(localization_binary), '-AppleLanguages', languages,
                        '-AppleLocale', 'pl_PL', expected], cwd=ROOT, check=True)
    # Bind explicitly to loopback, fail if occupied instead of contacting an unrelated service.
    reset()
    with (ThreadingHTTPServer(('127.0.0.1',8080), Handler) as http,
          socketserver.TCPServer(('127.0.0.1',18484), TCPHandler) as tcp,
          ThreadingHTTPServer(('127.0.0.1',0), ControlHandler) as control):
        threading.Thread(target=control.serve_forever,daemon=True).start()
        threading.Thread(target=http.serve_forever,daemon=True).start()
        threading.Thread(target=tcp.serve_forever,daemon=True).start()
        environment = os.environ.copy()
        for key in list(environment):
            if key.startswith('LYNGVIEW_TRAFFIC_'):
                del environment[key]
        for mode in ('live-readonly', 'live-control'):
            subprocess.run([str(binary), '--traffic-check'], cwd=ROOT, check=True,
                           env=dict(environment, LYNGVIEW_TRAFFIC_HOST='127.0.0.1',
                                    LYNGVIEW_TRAFFIC_MODE=mode, LYNGVIEW_TRAFFIC_ALLOW='next'))
        reset()
        environment['LYNG_CONTROL_PORT'] = str(control.server_port)
        environment.pop('LYNG_SEEK_CASE', None)
        if args.seek_case is not None: environment['LYNG_SEEK_CASE'] = args.seek_case
        result=subprocess.run([str(binary), '-AppleLanguages', '(pl)'],cwd=ROOT,env=environment)
        http.shutdown();tcp.shutdown();control.shutdown()
    raise SystemExit(result.returncode)
