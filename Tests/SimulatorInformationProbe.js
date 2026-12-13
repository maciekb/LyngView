#!/usr/bin/env node
// Native, loopback-only Information navigation acceptance probe.
// The launcher owns the fixture and app. Drive the UI via the agent-device Siri
// Remote and simulate a read outage only on the loopback fixture.
'use strict';

const {start, HOST, fail, requireThat, infrastructure, run, fixtureRequest} = require('./SimulatorProbe');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const TITLE = 'A long fixture track title for testing the listening surface across multiple lines';
const ARTIST = 'A long fixture artist name for testing readable metadata';
const ALBUM = 'A long fixture album name for testing available space';
const WARNING = 'Fixture warning: The playback command could not be confirmed because the source returned ' +
    'incomplete information. Check the current playback position before trying again. End of fixture warning.';
function finiteRect(node, description) {
    const rect = node && node.rect;
    requireThat(rect && ['x', 'y', 'width', 'height'].every(key => Number.isFinite(rect[key])) && rect.width > 0 && rect.height > 0,
        `${description} has no usable native frame`);
    return rect;
}

// Read sips' uncompressed 32-bit BMP. A white stroke around all four sides of
// the actual AX scroll frame is the visual focus affordance; a node's mere
// presence, an absent focused flag, or a selected layout is not focus evidence.
async function outlineEvidence(png, scrollRect, appRect, expected = true) {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'lyngview-information-outline-'));
    const bmp = path.join(directory, 'frame.bmp');
    try {
        const conversion = await run('/usr/bin/sips', ['-s', 'format', 'bmp', png, '--out', bmp], 30000);
        if (conversion.code !== 0) throw infrastructure(`Cannot decode focus screenshot with sips: ${conversion.stderr.trim()}`);
        const image = fs.readFileSync(bmp);
        if (!(image.length >= 70 && image.toString('ascii', 0, 2) === 'BM')) throw infrastructure('Focus screenshot is not a BMP');
        const offset = image.readUInt32LE(10), header = image.readUInt32LE(14);
        const width = image.readInt32LE(18), signedHeight = image.readInt32LE(22);
        const height = Math.abs(signedHeight), bits = image.readUInt16LE(28), compression = image.readUInt32LE(30);
        if (!(header >= 40 && width > 0 && height > 0 && bits === 32 && (compression === 0 || compression === 3) &&
            offset + width * height * 4 <= image.length)) throw infrastructure('Unsupported focus screenshot bitmap format');
        if (compression === 3) {
            if (!(header >= 56 && image.readUInt32LE(54) === 0xff0000 && image.readUInt32LE(58) === 0xff00 &&
                image.readUInt32LE(62) === 0xff)) throw infrastructure('Unsupported focus screenshot color masks');
        }
        const sx = width / appRect.width, sy = height / appRect.height;
        const left = (scrollRect.x - appRect.x) * sx, top = (scrollRect.y - appRect.y) * sy;
        const right = (scrollRect.x + scrollRect.width - appRect.x) * sx - 1;
        const bottom = (scrollRect.y + scrollRect.height - appRect.y) * sy - 1;
        requireThat(left >= 10 && top >= 10 && right < width - 10 && bottom < height - 10 && right - left > 100 && bottom - top > 100,
            'Reading area frame cannot be checked against screenshot bounds');
        function intensity(x, y) {
            x = Math.round(x); y = Math.round(y);
            const row = signedHeight < 0 ? y : height - 1 - y;
            const p = offset + (row * width + x) * 4;
            return Math.min(image[p], image[p + 1], image[p + 2]);
        }
        function edge(horizontal, fixed, from, to, inward) {
            let matched = 0;
            const count = 64;
            for (let i = 0; i < count; i++) {
                const along = from + (to - from) * (0.08 + 0.84 * i / (count - 1));
                const at = (across) => horizontal ? intensity(along, across) : intensity(across, along);
                let bright = 0;
                for (let delta = -4; delta <= 4; delta++) bright = Math.max(bright, at(fixed + delta));
                const background = Math.max(at(fixed + inward * 10), at(fixed - inward * 10));
                if (bright >= 175 && bright - background >= 45) matched++;
            }
            return matched / count;
        }
        const coverage = {
            top: edge(true, top, left, right, 1), bottom: edge(true, bottom, left, right, -1),
            left: edge(false, left, top, bottom, 1), right: edge(false, right, top, bottom, -1)
        };
        requireThat(expected ? Object.values(coverage).every(value => value >= 0.7) :
            Object.values(coverage).every(value => value < 0.5),
        `Reading focus outline ${expected ? 'is not visible on all four edges' : 'remains visible without reading focus'}: ${JSON.stringify(coverage)}`);
        return coverage;
    } finally {
        fs.rmSync(directory, {recursive: true, force: true});
    }
}

function failFixtureReads(failReads) {
    return fixtureRequest('/__test/config?value=' + encodeURIComponent(JSON.stringify({failReads})));
}
function validateFixture(state, check) {
    const player = state.player, roles = player?.trackRoles, metadata = roles?.mediaData?.metaData;
    requireThat(roles?.title === TITLE && metadata?.artist === ARTIST && metadata?.album === ALBUM,
        'The probe requires the long-metadata or long-metadata-feedback fixture scenario');
    requireThat(player.error == null || player.error === WARNING, 'The fixture has an unexpected warning');
    const warning = player.error === WARNING;
    check('paused stress fixture has no writes', {title: TITLE, warning, writes: 0});
    return warning ? 'long-metadata-feedback' : 'long-metadata';
}

start('information', async ({labels, current, press, observe, screenshot, focused, nodes, check, sleep}) => {
    function unique(data, type, label) {
        const matches = nodes(data, type, label);
        requireThat(matches.length === 1, `Expected one ${type} ${JSON.stringify(label)}, found ${matches.length}`);
        return matches[0];
    }
    function focusedButton(data, label) {
        const node = unique(data, 'Button', label);
        return node.focused === true && focused(data) === node;
    }
    function requireFocus(data, label) {
        requireThat(focusedButton(data, label), `Expected native focus on ${JSON.stringify(label)}; actual ${JSON.stringify(focused(data)?.label || null)}`);
    }
    function settingsScreen(data) {
        unique(data, 'StaticText', labels.settings);
        for (const label of [labels.appearance, labels.modes, labels.connection, labels.diagnostics, labels.back]) unique(data, 'Button', label);
    }
    function infoGeometry(data) {
        const scroll = unique(data, 'ScrollView', labels.information);
        const header = unique(data, 'StaticText', labels.information);
        const app = data.nodes.find(node => node.type === 'Application');
        const scrollRect = finiteRect(scroll, 'Information reading area');
        const headerRect = finiteRect(header, 'Information heading');
        const appRect = finiteRect(app, 'Application');
        unique(data, 'Button', labels.settings);
        unique(data, 'Button', labels.close);
        requireThat(nodes(data, 'StaticText', TITLE).length >= 1, 'Full fixture title is missing from Information');
        return {scroll: scrollRect, header: headerRect, app: appRect};
    }
    async function atTop(observation, previousTop = null) {
        const geometry = infoGeometry(observation.data);
        requireThat(geometry.header.y >= geometry.scroll.y - 1 &&
            geometry.header.y + geometry.header.height <= geometry.scroll.y + geometry.scroll.height &&
            geometry.header.y - geometry.scroll.y <= Math.max(80, geometry.scroll.height * 0.15),
        `Information did not start at its top: ${JSON.stringify(geometry)}`);
        requireThat(!focused(observation.data), 'A button or text field, not the reading area, has initial focus');
        if (previousTop !== null) requireThat(Math.abs(geometry.header.y - previousTop) <= 3,
            `Reentry did not restore the original top position (${previousTop} -> ${geometry.header.y})`);
        const outline = await outlineEvidence(await screenshot(observation), geometry.scroll, geometry.app);
        return {geometry, outline};
    }
    async function settleInformation(name, previousY, wantedFocus) {
        for (let attempt = 0; attempt < 4; attempt++) {
            const observation = await observe(`${name}-${attempt + 1}`);
            const geometry = infoGeometry(observation.data);
            if (Math.abs(geometry.header.y - previousY) <= 3 && focusedButton(observation.data, wantedFocus)) return {observation, geometry};
            await sleep(400);
        }
        fail(`Information did not restore ${JSON.stringify(wantedFocus)} and its previous scroll position ${previousY}`);
    }

        for (let attempt = 0; attempt < 5 && !focusedButton(current.data, labels.information); attempt++) {
            const focus = focused(current.data)?.label;
            if (focus === labels.presets) current = await press('right', 'header-right');
            else if (labels.rootFocus.includes(focus)) current = await press('up', 'header-up');
            else fail(`Cannot safely navigate from listening focus ${JSON.stringify(focus || null)}`);
        }
        requireFocus(current.data, labels.information);
        check('Information opener has native focus', {focus: labels.information});
        current = await press('left', 'preset-opener');
        requireFocus(current.data, labels.presets);
        current = await press('select', 'presets');
        requireFocus(current.data, '1 • Fixture Radio');
        current = await press('right', 'preset-long-title');
        requireFocus(current.data, '2 • An unusually long radio station name with a regional edition');
        current = await press('down', 'preset-next-row');
        requireFocus(current.data, '4 • Jazz');
        current = await press('back', 'preset-return');
        requireFocus(current.data, labels.presets);
        check('Two-column preset navigation returns to its opener without activating a station');
        current = await press('right', 'information-opener');
        requireFocus(current.data, labels.information);

        current = await press('select', 'information-top');
        const initial = await atTop(current);
        check('Information starts at the top with visible reading focus', {headerY: initial.geometry.header.y, outline: initial.outline});
        const initialY = initial.geometry.header.y;
        current = await press('down', 'information-scroll');
        let geometry = infoGeometry(current.data);
        requireThat(!focused(current.data), 'Down left the reading area before scrolling');
        requireThat(geometry.header.y < initialY - 10, `Down did not scroll the reading area (${initialY} -> ${geometry.header.y})`);
        check('Down scrolls the focused reading area', {fromY: initialY, toY: geometry.header.y});

        for (let attempt = 0; attempt < 7 && !focusedButton(current.data, labels.settings); attempt++) {
            requireThat(!focused(current.data), `Unexpected focus while scrolling: ${JSON.stringify(focused(current.data)?.label)}`);
            const lastY = geometry.header.y;
            current = await press('down', 'information-down');
            geometry = infoGeometry(current.data);
            requireThat(geometry.header.y <= lastY + 3, 'Down moved Information content in the wrong direction');
        }
        requireFocus(current.data, labels.settings);
        requireThat(geometry.header.y < initialY - 10, 'Settings was reached without a scrolled Information position');
        const bottomY = geometry.header.y;
        const noOutline = await outlineEvidence(await screenshot(current), geometry.scroll, geometry.app, false);
        check('Down reaches Settings after scrolling', {headerY: bottomY, focus: labels.settings, readerOutlineAbsent: noOutline});

        current = await press('select', 'settings-entry');
        settingsScreen(current.data);
        requireFocus(current.data, labels.appearance);
        check('Settings initially focuses Playback appearance', {focus: labels.appearance});

        current = await press('select', 'appearance-entry');
        unique(current.data, 'StaticText', labels.appearance);
        unique(current.data, 'Button', labels.done);
        for (let attempt = 0; attempt < 5 && !focusedButton(current.data, labels.done); attempt++) {
            requireThat(['Button', 'Switch'].includes(focused(current.data)?.type),
                'Appearance focus is unavailable; refusing to select a layout or toggle a preference');
            current = await press('down', 'appearance-down');
            unique(current.data, 'StaticText', labels.appearance);
            unique(current.data, 'Button', labels.done);
        }
        requireFocus(current.data, labels.done);
        current = await press('select', 'appearance-done');
        settingsScreen(current.data);
        requireFocus(current.data, labels.appearance);
        check('Appearance Done returns one level and restores its opener', {focus: labels.appearance});

        current = await press('down', 'settings-mode-focus');
        settingsScreen(current.data);
        requireFocus(current.data, labels.modes);
        current = await press('select', 'modes-entry');
        unique(current.data, 'StaticText', labels.modes);
        unique(current.data, 'Button', labels.back);
        requireThat(nodes(current.data, 'Button', labels.normal).length === 1, 'Playback mode choices are missing');
        current = await press('back', 'modes-back');
        settingsScreen(current.data);
        requireFocus(current.data, labels.modes);
        check('Modes Back returns one level and restores its opener', {focus: labels.modes});

        current = await press('down', 'settings-connection-focus');
        settingsScreen(current.data);
        requireFocus(current.data, labels.connection);
        current = await press('select', 'connection-entry');
        requireFocus(current.data, labels.diagnostics);
        unique(current.data, 'StaticText', labels.partialDetail);
        current = await press('select', 'connection-diagnostics');
        unique(current.data, 'StaticText', labels.diagnostics);
        current = await press('back', 'connection-diagnostics-return');
        requireFocus(current.data, labels.diagnostics);
        current = await press('right', 'connection-edit-focus');
        requireFocus(current.data, labels.edit);
        current = await press('select', 'edit-address');
        unique(current.data, 'StaticText', labels.connectionHeading);
        unique(current.data, 'Button', labels.connect);
        unique(current.data, 'Button', labels.cancel);
        const fields = current.data.nodes.filter(node => node.type === 'TextField');
        requireThat(fields.length === 1 && (fields[0].value === HOST || fields[0].label === HOST),
            'Connection did not show the process-only loopback host');
        if (!focusedButton(current.data, labels.cancel)) {
            current = await press('down', 'connection-down');
            unique(current.data, 'StaticText', labels.connectionHeading);
            if (!focusedButton(current.data, labels.cancel)) {
                requireFocus(current.data, labels.connect);
                current = await press('right', 'connection-cancel-focus');
            }
        }
        requireFocus(current.data, labels.cancel);
        current = await press('select', 'connection-cancel');
        requireFocus(current.data, labels.edit);
        current = await press('back', 'connection-summary-back');
        settingsScreen(current.data);
        requireFocus(current.data, labels.connection);
        check('Partial connection explains missing status and restores Diagnostics, Edit and Connection focus', {focus: labels.connection, host: HOST});

        current = await press('down', 'settings-diagnostics-focus');
        settingsScreen(current.data);
        requireFocus(current.data, labels.diagnostics);
        current = await press('select', 'diagnostics');
        unique(current.data, 'StaticText', labels.diagnostics);
        current = await press('back', 'diagnostics-back');
        requireFocus(current.data, labels.diagnostics);
        current = await press('down', 'settings-back-focus');
        settingsScreen(current.data);
        requireFocus(current.data, labels.back);
        current = await press('select', 'settings-back');
        let restored = infoGeometry(current.data);
        if (Math.abs(restored.header.y - bottomY) > 3 || !focusedButton(current.data, labels.settings)) {
            const settled = await settleInformation('settings-return-settle', bottomY, labels.settings);
            current = settled.observation;
            restored = settled.geometry;
        }
        requireFocus(current.data, labels.settings);
        requireThat(Math.abs(restored.header.y - bottomY) <= 3,
            `Settings return changed the reading position (${bottomY} -> ${restored.header.y})`);
        check('Settings Back restores Information scroll and Settings focus', {beforeY: bottomY, afterY: restored.header.y, focus: labels.settings});

        current = await press('right', 'information-close-focus');
        requireFocus(current.data, labels.close);
        current = await press('select', 'information-close');
        requireFocus(current.data, labels.information);
        requireThat(nodes(current.data, 'StaticText', TITLE).length === 1, 'Information Close did not return to the listening surface');
        check('Information Close returns to the listening opener', {focus: labels.information});
        current = await press('select', 'information-reentry');
        const reentry = await atTop(current, initialY);
        check('Information reentry starts at the top with reading focus', {headerY: reentry.geometry.header.y, outline: reentry.outline});

        current = await press('back', 'return-before-disconnect');
        requireFocus(current.data, labels.information);
        current = await press('right', 'settings-shortcut');
        requireFocus(current.data, labels.settings);
        current = await press('select', 'direct-settings');
        settingsScreen(current.data);
        current = await press('back', 'direct-settings-return');
        requireFocus(current.data, labels.settings);
        check('Direct Settings returns to the gear without opening Information', {focus: labels.settings});
        current = await press('left', 'information-before-loss');
        requireFocus(current.data, labels.information);
        current = await press('left', 'presets-before-loss');
        requireFocus(current.data, labels.presets);
        current = await press('select', 'presets-connected');
        requireFocus(current.data, '1 • Fixture Radio');
        try {
            await failFixtureReads(true);
            for (let attempt = 0; attempt < 10; attempt++) {
                current = await observe('presets-connection-lost');
                if (focused(current.data)?.label === labels.close) break;
                await sleep(500);
            }
            requireFocus(current.data, labels.close);
            unique(current.data, 'StaticText', labels.disconnected);
            requireThat(!nodes(current.data, 'StaticText', labels.emptyPresets).length,
                'Connection loss was reported as an empty preset list');
            current = await press('back', 'presets-offline-return');
            for (let attempt = 0; attempt < 10; attempt++) {
                current = await observe('connection-lost');
                if (focused(current.data)?.label === labels.reconnect) break;
                await sleep(500);
            }
            requireFocus(current.data, labels.reconnect);
            current = await press('up', 'reconnect-up');
            requireFocus(current.data, labels.information);
            current = await press('down', 'offline-header-down');
            requireFocus(current.data, labels.reconnect);
            check('Offline Up and Down link Reconnect and Information', {focus: labels.reconnect});

            current = await press('right', 'connection-right');
            requireFocus(current.data, labels.connection);
            current = await press('up', 'connection-up');
            requireFocus(current.data, labels.information);
            current = await press('select', 'offline-information');
            unique(current.data, 'StaticText', labels.information);
            unique(current.data, 'Button', labels.settings);
            current = await press('back', 'offline-information-back');
            requireFocus(current.data, labels.information);
            unique(current.data, 'Button', labels.reconnect);
            check('Offline Connection reaches Information and Back restores its opener', {focus: labels.information});
            current = await press('right', 'offline-settings-opener');
            requireFocus(current.data, labels.settings);
            current = await press('select', 'offline-settings');
            requireFocus(current.data, labels.diagnostics);
            current = await press('up', 'offline-connection-opener');
            requireFocus(current.data, labels.connection);
            current = await press('select', 'offline-summary');
            requireFocus(current.data, labels.reconnect);
            unique(current.data, 'StaticText', labels.connectionFailure);
            requireThat(!current.data.nodes.some(node => node.label?.includes('getData')),
                'Connection summary exposed an API endpoint');
            current = await press('right', 'offline-edit-focus');
            requireFocus(current.data, labels.edit);
            current = await press('back', 'offline-summary-return');
            requireFocus(current.data, labels.connection);
            check('HTTP failure offers Reconnect before address editing and restores Connection focus');
        } finally {
            await failFixtureReads(false);
        }
}, validateFixture);
