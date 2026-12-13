'use strict';

// The launcher owns the app and loopback fixture. Each probe owns a private
// agent-device session and a separate directory of native evidence.
const {spawn} = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const DEVICE = 'agent-device';
const APP = 'com.lyngview.app';
const HOST = '127.0.0.1';

const LABELS = {
    en: {information: 'Information', presets: 'Presets', settings: 'Settings', close: 'Close',
        appearance: 'Playback appearance', modes: 'Playback mode', connection: 'Connection',
        diagnostics: 'Diagnostics', done: 'Done', back: 'Back', cancel: 'Cancel', connect: 'Connect',
        connectionHeading: 'Amplifier connection', normal: 'No repeat', reconnect: 'Reconnect',
        edit: 'Edit address',
        partialDetail: 'Player data is available. Amplifier status is unavailable.',
        connectionFailure: 'Cannot retrieve data from the amplifier right now.',
        disconnected: 'Not connected to the amplifier.', emptyPresets: 'No saved presets on the amplifier.',
        rootFocus: ['Resume', 'Previous', 'Next', 'Playback position']},
    pl: {information: 'Informacje', presets: 'Presety', settings: 'Ustawienia', close: 'Zamknij',
        appearance: 'Wygląd odtwarzania', modes: 'Tryb odtwarzania', connection: 'Połączenie',
        diagnostics: 'Diagnostyka', done: 'Gotowe', back: 'Wróć', cancel: 'Anuluj', connect: 'Połącz',
        connectionHeading: 'Połączenie ze wzmacniaczem', normal: 'Bez powtarzania', reconnect: 'Połącz ponownie',
        edit: 'Zmień adres',
        partialDetail: 'Dane odtwarzacza są dostępne. Nie można odczytać stanu wzmacniacza.',
        connectionFailure: 'Nie można teraz pobrać danych ze wzmacniacza.',
        disconnected: 'Brak połączenia ze wzmacniaczem.', emptyPresets: 'Brak zapisanych presetów we wzmacniaczu.',
        rootFocus: ['Wznów', 'Poprzedni', 'Następny', 'Pozycja odtwarzania']}
};

function argumentsFrom(argv) {
    const values = {};
    for (let i = 0; i < argv.length; i += 2) {
        const flag = argv[i];
        if (!['--simulator', '--language', '--output', '--layout', '--up-tries', '--down-tries', '--exit-tries', '--noseek', '--keep-artifacts', '--run-id'].includes(flag) || !argv[i + 1] || argv[i + 1].startsWith('--') || values[flag]) {
            throw new Error('Expected named probe options with values');
        }
        values[flag] = argv[i + 1];
    }
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(values['--simulator'] || '') ||
        !LABELS[values['--language']] || !values['--output']) {
        throw new Error('A simulator UDID, language en|pl and output directory are required');
    }
    const layout = values['--layout'] || 'artwork';
    if (!['artwork', 'cinematic', 'typography'].includes(layout)) throw new Error('Invalid layout');
    const count = (flag, fallback) => {
        const value = values[flag] ?? String(fallback);
        if (!/^\d+$/.test(value) || Number(value) > 100) throw new Error(`Invalid ${flag}`);
        return Number(value);
    };
    if (values['--noseek'] && !['true', 'false'].includes(values['--noseek'])) throw new Error('Invalid --noseek');
    if (values['--keep-artifacts'] && !['true', 'false'].includes(values['--keep-artifacts'])) throw new Error('Invalid --keep-artifacts');
    return {simulator: values['--simulator'], language: values['--language'], output: path.resolve(values['--output']),
        layout, upTries: count('--up-tries', 10), downTries: count('--down-tries', 5),
        exitTries: count('--exit-tries', 5), noseek: values['--noseek'] === 'true',
        keepArtifacts: values['--keep-artifacts'] === 'true', runId: values['--run-id'] || null};
}

let activeChild = null;
let interrupted = null;
process.on('SIGINT', () => interrupt('SIGINT'));
process.on('SIGTERM', () => interrupt('SIGTERM'));
function interrupt(signal) {
    if (!interrupted) interrupted = signal;
    if (activeChild) {
        const child = activeChild;
        child.kill('SIGTERM');
        const killTimer = setTimeout(() => { if (activeChild === child) child.kill('SIGKILL'); }, 2000);
        killTimer.unref();
    }
}
function ensureRunning() {
    if (interrupted) throw new Error(`Interrupted by ${interrupted}`);
}
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

// Capture both exit status and JSON result: several agent-device operations can
// report a structured error independently of the subprocess exit status.
function run(program, args, timeoutMs, cleanup = false) {
    if (!cleanup) ensureRunning();
    return new Promise((resolve, reject) => {
        const env = {...process.env};
        for (const key of ['HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy']) delete env[key];
        let child;
        try { child = spawn(program, args, {stdio: ['ignore', 'pipe', 'pipe'], env}); }
        catch (error) { reject(error); return; }
        activeChild = child;
        let stdout = '', stderr = '', timedOut = false;
        child.stdout.setEncoding('utf8');
        child.stderr.setEncoding('utf8');
        child.stdout.on('data', chunk => { stdout += chunk; });
        child.stderr.on('data', chunk => { stderr += chunk; });
        const timer = setTimeout(() => { timedOut = true; child.kill('SIGTERM'); }, timeoutMs);
        let killTimer;
        child.on('error', error => {
            clearTimeout(timer);
            clearTimeout(killTimer);
            if (activeChild === child) activeChild = null;
            reject(error);
        });
        child.on('close', (code, signal) => {
            clearTimeout(timer);
            clearTimeout(killTimer);
            if (activeChild === child) activeChild = null;
            if (timedOut) { reject(infrastructure(`${path.basename(program)} timed out after ${timeoutMs} ms`)); return; }
            if (!cleanup && interrupted) { reject(new Error(`Interrupted by ${interrupted}`)); return; }
            resolve({code, signal, stdout, stderr});
        });
        // A command that ignores TERM must not hold the probe forever.
        child.on('spawn', () => {
            killTimer = setTimeout(() => { if (timedOut) child.kill('SIGKILL'); }, timeoutMs + 2000);
        });
    });
}

function infrastructure(message) {
    const error = new Error(message);
    error.category = 'infrastructure';
    return error;
}
function fail(message) { throw new Error(message); }
function requireThat(condition, message) { if (!condition) fail(message); }
function jsonFile(file, value, exclusive = false) {
    fs.writeFileSync(file, JSON.stringify(value, null, 2) + '\n', {flag: exclusive ? 'wx' : 'w'});
}
async function fixtureRequest(path) {
    const agent = new http.Agent({proxyEnv: {}, keepAlive: false});
    let body;
    try {
        body = await new Promise((resolve, reject) => {
            const request = http.get({hostname: HOST, port: 8080, path, agent}, response => {
                if (response.statusCode !== 200) {
                    response.resume();
                    reject(infrastructure(`Loopback fixture ${path} returned HTTP ${response.statusCode}`));
                    return;
                }
                let text = '';
                response.setEncoding('utf8');
                response.on('data', chunk => { text += chunk; });
                response.once('end', () => resolve(text));
                response.once('error', reject);
                response.once('aborted', () => reject(new Error('Loopback fixture response was aborted')));
            });
            const timer = setTimeout(() => request.destroy(new Error('Loopback fixture request timed out after 5000 ms')), 5000);
            request.once('close', () => clearTimeout(timer));
            request.once('error', reject);
        });
    } catch (error) {
        throw infrastructure(`Loopback fixture request failed: ${error.message}`);
    } finally {
        agent.destroy();
    }
    try { return JSON.parse(body); }
    catch (error) { throw infrastructure(`Invalid loopback fixture response: ${error.message}`); }
}
async function fixtureState() {
    const state = await fixtureRequest('/__test/state');
    if (!state || typeof state !== 'object' || !Array.isArray(state.writes)) throw infrastructure('Loopback fixture state has no writes list');
    return state;
}
async function main(options, scenario, probe, validateFixture) {
    const labels = LABELS[options.language];
    const session = `${scenario}-probe-${process.pid}`;
    const common = ['--platform', 'ios', '--target', 'tv', '--udid', options.simulator, '--session', session, '--json'];
    const resultPath = path.join(options.output, `${scenario}-result.json`);
    const result = {verdict: 'RUNNING', simulator: options.simulator, language: options.language, layout: options.layout,
        host: HOST, runId: options.runId, fixture: null, startedAt: new Date().toISOString(), checks: [], steps: [], errors: [], failureCategory: null};
    fs.mkdirSync(options.output, {recursive: true});
    jsonFile(resultPath, result, true);
    const saveResult = () => jsonFile(resultPath, result);
    let sessionMayExist = false, stepNumber = 0, before = null, lastObservation = null;
    const evidence = [];
    function ownEvidence(file) {
        evidence.push(file);
        if (!options.keepArtifacts && evidence.length > 6) fs.rmSync(evidence.shift(), {force: true});
    }
    const check = (name, evidence) => { result.checks.push({name, passed: true, evidence}); saveResult(); };
    async function cli(args, timeoutMs = 60000, cleanup = false) {
        let completed;
        try { completed = await run(DEVICE, [...args, ...common], timeoutMs, cleanup); }
        catch (error) {
            if (interrupted && !cleanup) throw error;
            throw infrastructure(`agent-device ${args.join(' ')}: ${error.message}`);
        }
        let response;
        try { response = JSON.parse(completed.stdout); }
        catch { throw infrastructure(`agent-device ${args.join(' ')} returned invalid JSON (exit ${completed.code}): ${completed.stderr.trim() || completed.stdout.slice(0, 500)}`); }
        if (!(completed.code === 0 && response?.success === true && response.data && typeof response.data === 'object' &&
            !response.error && !response.data.error && !response.data.snapshotError)) {
            throw infrastructure(`agent-device ${args.join(' ')} failed: ${JSON.stringify(response.error || response.data?.error || response.data?.snapshotError || response)}${completed.stderr ? `; ${completed.stderr.trim()}` : ''}`);
        }
        return response.data;
    }
    async function snapshot() {
        const data = await cli(['snapshot', '--raw', '--force-full']);
        if (!(Array.isArray(data.nodes) && data.nodes.length > 0 && data.truncated === false))
            throw infrastructure('Raw accessibility snapshot is missing or truncated');
        if (data.appBundleId !== APP) throw infrastructure(`Snapshot belongs to ${data.appBundleId || 'an unknown app'}, not ${APP}`);
        if (data.snapshotQuality && data.snapshotQuality.state !== 'healthy')
            throw infrastructure(`Raw accessibility snapshot is not healthy: ${JSON.stringify(data.snapshotQuality)}`);
        if (data.visibility?.partial) throw infrastructure('Raw accessibility snapshot has partial visibility');
        return data;
    }
    async function observe(name, action = null) {
        const data = await snapshot();
        const stem = `${scenario}-${String(++stepNumber).padStart(2, '0')}-${name}`;
        const jsonPath = path.join(options.output, `${stem}.json`), pngPath = path.join(options.output, `${stem}.png`);
        if (fs.existsSync(jsonPath) || fs.existsSync(pngPath)) throw infrastructure(`Refusing to overwrite existing step ${stem}`);
        jsonFile(jsonPath, {name, action, capturedAt: new Date().toISOString(), snapshot: data}, true);
        ownEvidence(jsonPath);
        const entry = {name, action, snapshot: path.basename(jsonPath),
            focused: data.nodes.filter(node => node.focused === true).map(node => ({type: node.type, label: node.label || null}))};
        result.steps.push(entry);
        if (!options.keepArtifacts && result.steps.length > 3) result.steps.shift();
        saveResult();
        const observation = {data, screenshot: null, entry, screenshotPath: pngPath};
        lastObservation = observation;
        if (options.keepArtifacts) await screenshot(observation);
        return observation;
    }
    async function screenshot(observation) {
        if (observation.screenshot) return observation.screenshot;
        const pngPath = observation.screenshotPath;
        if (fs.existsSync(pngPath)) throw infrastructure(`Refusing to overwrite existing screenshot ${pngPath}`);
        // Register before invoking the child: a failed capture can leave a partial file.
        ownEvidence(pngPath);
        const shot = await cli(['screenshot', pngPath]);
        if (!(typeof shot.path === 'string' && path.resolve(shot.path) === pngPath && fs.existsSync(pngPath) && fs.statSync(pngPath).size > 0))
            throw infrastructure(`Screenshot was not saved at ${pngPath}`);
        observation.screenshot = pngPath;
        observation.entry.screenshot = path.basename(pngPath);
        return pngPath;
    }
    async function press(button, name) {
        const data = await cli(['tv-remote', 'press', button]);
        if (!(data.action === 'tv-remote' && data.button === button)) throw infrastructure(`Siri Remote did not confirm dispatch of ${button}`);
        await sleep(700);
        ensureRunning();
        return observe(name, button);
    }
    function nodes(data, type, label) {
        return data.nodes.filter(node => node.type === type && node.label === label);
    }
    function focused(data) {
        const matches = data.nodes.filter(node => node.focused === true && ['Button', 'TextField', 'Switch'].includes(node.type));
        requireThat(matches.length <= 1, `Ambiguous native focus: ${matches.map(node => node.label).join(', ')}`);
        return matches[0] || null;
    }
    try {
        before = await fixtureState();
        if (!(before.paused === true && before.player?.state === 'paused')) throw infrastructure('The loopback fixture must be paused');
        if (before.writes.length !== 0) throw infrastructure('The loopback fixture already contains writes');
        if (validateFixture) {
            try { result.fixture = validateFixture(before, check); }
            catch (error) { throw infrastructure(`Invalid fixture: ${error.message}`); }
        } else {
            if (before.player?.controls?.seekTime !== !options.noseek) throw infrastructure('Unexpected fixture seek capability');
            result.fixture = before.player.trackRoles?.title;
        }
        if (options.keepArtifacts) jsonFile(path.join(options.output, `${scenario}-fixture-before.json`), before, true);

        // An open may activate or launch the app, so the loopback and process-only
        // layout/language overrides are always supplied even when already running.
        const locale = options.language === 'pl' ? 'pl_PL' : 'en_US';
        const launchArgs = ['-amplifierHost', HOST, '-playbackLayout', options.layout, '-AppleLanguages', `(${options.language})`, '-AppleLocale', locale];
        sessionMayExist = true;
        const opened = await cli(['open', APP, ...launchArgs.map(arg => `--launch-args=${arg}`)], 180000);
        if (opened.session !== session) throw infrastructure('agent-device did not open the requested private session');
        if (opened.appBundleId && opened.appBundleId !== APP) throw infrastructure('agent-device opened the wrong application');

        let current;
        for (let attempt = 0; attempt < 8; attempt++) {
            current = await observe(`listening-${attempt + 1}`);
            if (nodes(current.data, 'Button', labels.information).length === 1 && nodes(current.data, 'StaticText', before.player.trackRoles.title).length === 1) break;
            if (attempt === 7) fail('The listening surface did not load the loopback fixture');
            await sleep(500);
        }
        await probe({options, labels, current, press, observe, screenshot, focused, nodes, requireThat, fixtureState, check, result, sleep});
    } catch (error) {
        result.errors.push(error.message);
        result.failureCategory = interrupted ? 'interrupted' : error.category || 'app';
        if (!options.keepArtifacts && result.failureCategory === 'app' && lastObservation) {
            try { await screenshot(lastObservation); }
            catch (evidenceError) { result.errors.push(`Failure screenshot unavailable: ${evidenceError.message}`); }
        }
    } finally {
        if (sessionMayExist) {
            try { await cli(['close', APP], 15000, true); }
            catch (error) {
                result.errors.push(`Session cleanup failed: ${error.message}`);
                if (!result.failureCategory) result.failureCategory = 'infrastructure';
            }
        }
        try {
            const after = await fixtureState();
            if (options.keepArtifacts) jsonFile(path.join(options.output, `${scenario}-fixture-after.json`), after, true);
            if (scenario !== 'seek') {
                if (after.writes.length !== 0) {
                    result.errors.push(`Fixture recorded ${after.writes.length} write(s): ${JSON.stringify(after.writes.slice(-20))}`);
                    if (!result.failureCategory) result.failureCategory = 'app';
                }
                else if (before) check('No fixture writes during navigation', {writes: 0});
            } else if (after.writes.length !== 2) {
                result.errors.push(`Expected exactly two seek writes, found ${after.writes.length}`);
                if (!result.failureCategory) result.failureCategory = 'app';
            }
        } catch (error) {
            result.errors.push(`Final fixture verification failed: ${error.message}`);
            if (!result.failureCategory) result.failureCategory = 'infrastructure';
        }
        if (interrupted) {
            if (!result.errors.some(message => message.includes(`Interrupted by ${interrupted}`))) result.errors.push(`Interrupted by ${interrupted}`);
            result.failureCategory = 'interrupted';
        }
        result.finishedAt = new Date().toISOString();
        result.verdict = result.errors.length === 0 ? 'PASS' : 'FAIL';
        if (!options.keepArtifacts && result.verdict === 'PASS') {
            for (const file of evidence) fs.rmSync(file, {force: true});
            for (const step of result.steps) { delete step.snapshot; delete step.screenshot; }
        }
        saveResult();
    }
    console.log(JSON.stringify({verdict: result.verdict, result: resultPath, checks: result.checks.length, errors: result.errors}));
    if (result.verdict !== 'PASS') process.exitCode = interrupted ? (interrupted === 'SIGINT' ? 130 : 143) : 1;
}

function start(scenario, probe, validateFixture) {
    let options;
    try { options = argumentsFrom(process.argv.slice(2)); }
    catch (error) { console.error(error.message); process.exitCode = 2; }
    if (options) main(options, scenario, probe, validateFixture).catch(error => { console.error(error.message); process.exitCode = 1; });
}

module.exports = {start, HOST, fail, requireThat, infrastructure, run, fixtureRequest};
