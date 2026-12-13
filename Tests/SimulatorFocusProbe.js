'use strict';

const {start, fixtureRequest} = require('./SimulatorProbe');

start('focus', async ({options, labels, current, press, focused, requireThat, check, result, fixtureState, observe, nodes, sleep}) => {
    const [primary, previous, next, progress] = labels.rootFocus;
    const transports = [primary, previous, next];
    const header = [labels.presets, labels.information];
    const focus = () => focused(current.data)?.label || null;
    const category = () => transports.includes(focus()) ? 'transport' : header.includes(focus()) ? 'header' :
        focus() === progress ? 'seek' : 'unknown';
    let step = 0;
    const move = async button => { current = await press(button, `focus-${++step}`); };
    async function reach(target) {
        for (let i = 0; i < 5 && category() !== target; i++) {
            requireThat(category() !== 'unknown', `Cannot navigate from native focus ${JSON.stringify(focus())}`);
            await move(target === 'transport' ? 'down' : 'up');
        }
        requireThat(category() === target, `Could not reach ${target} from ${JSON.stringify(focus())}`);
    }
    async function reachPrimary() {
        await reach('transport');
        if (focus() === previous) await move('right');
        else if (focus() === next) await move('left');
        requireThat(focus() === primary, `Expected primary transport, found ${JSON.stringify(focus())}`);
    }
    const tally = () => ({hits: 0, tries: 0, misses: []});
    const counts = {mode: options.noseek ? 'noseek' : 'seek', up: tally(), down: tally(),
        exitUp: tally(), exitDown: tally(), exitSkipped: []};
    result.counts = counts;
    function count(bucket, ok, detail) {
        bucket.tries++;
        if (ok) bucket.hits++;
        else bucket.misses.push(detail);
    }
    for (let i = 0; i < options.upTries; i++) {
        await reachPrimary();
        const start = transports[i % transports.length];
        if (start === previous) await move('left');
        if (start === next) await move('right');
        requireThat(focus() === start, `Expected starting transport ${start}, found ${focus()}`);
        await move('up');
        count(counts.up, category() === (options.noseek ? 'header' : 'seek'), `${start}->${focus()}`);
    }
    for (let i = 0; i < options.downTries; i++) {
        await reach('header');
        const start = focus();
        await move('down');
        count(counts.down, category() === (options.noseek ? 'transport' : 'seek'), `${start}->${focus()}`);
    }
    for (let i = 0; !options.noseek && i < options.exitTries * 2 &&
            (counts.exitUp.tries < options.exitTries || counts.exitDown.tries < options.exitTries); i++) {
        if (counts.exitUp.tries < options.exitTries) {
            await reach('transport');
            await move('up');
            if (category() !== 'seek') counts.exitSkipped.push(`up-entry->${focus()}`);
            else {
                await move('up');
                count(counts.exitUp, focus() === labels.presets, `->${focus()}`);
            }
        }
        if (counts.exitDown.tries < options.exitTries) {
            await reach('header');
            await move('down');
            if (category() !== 'seek') counts.exitSkipped.push(`down-entry->${focus()}`);
            else {
                await move('down');
                count(counts.exitDown, category() === 'transport', `->${focus()}`);
            }
        }
    }
    requireThat(!counts.exitSkipped.length && ['up', 'down', 'exitUp', 'exitDown'].every(key => counts[key].hits === counts[key].tries) &&
        (options.noseek || (counts.exitUp.tries === options.exitTries && counts.exitDown.tries === options.exitTries)),
    `Focus navigation missed targets: ${JSON.stringify(counts)}`);
    check('Focus navigation counts', counts);
    if (step === 0) return; // A zero-attempt run only captures the initial surface.

    await reachPrimary();
    const {player} = await fixtureState();
    async function transition(state, content, ready) {
        const config = {player: {...content, state}, paused: state !== 'playing'};
        await fixtureRequest('/__test/config?value=' + encodeURIComponent(JSON.stringify(config)));
        if (state === 'playing') await sleep(8100);
        for (let attempt = 0; attempt < 8; attempt++) {
            current = await observe(`${state}-${attempt}`);
            if (ready(current.data)) return;
            await sleep(400);
        }
        requireThat(false, `Focus did not settle after ${state}: ${JSON.stringify(focus())}`);
    }
    const polish = options.language === 'pl';
    await transition('playing', player, data => nodes(data, 'Button', polish ? 'Pokaż sterowanie' : 'Show controls').length === 1);
    await transition('paused', player, data => nodes(data, 'Button', primary).length === 1);
    await transition('stopped', {trackRoles: {}, mediaRoles: {}, controls: {}, playId: {...player.playId, timestamp: 550}},
        data => nodes(data, 'StaticText', polish ? 'Odtwarzanie zatrzymane' : 'Playback stopped').length === 1);
    // Some tvOS snapshots drop the focused bit after quiet. Verify the actual destination.
    await move('right');
    await move('select');
    requireThat(nodes(current.data, 'Button', labels.close).length === 1 &&
        nodes(current.data, 'Button', labels.settings).length === 1, 'Right → Select from stopped did not open Information');
    await move('back');
    requireThat(nodes(current.data, 'Button', labels.presets).length === 1, 'Back did not restore stopped playback');
    check('Quiet → pause → stop restores Presets and Right opens Information');
});
