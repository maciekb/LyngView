'use strict';

const {start} = require('./SimulatorProbe');

start('seek', async ({labels, current, press, focused, requireThat, fixtureState, check, sleep}) => {
    const progress = labels.rootFocus[3];
    const transport = labels.rootFocus.slice(0, 3);
    const currentFocus = () => focused(current.data)?.label || null;
    requireThat(transport.includes(currentFocus()), `Expected transport focus, found ${JSON.stringify(currentFocus())}`);
    current = await press('up', 'enter-progress');
    requireThat(currentFocus() === progress, `Expected focused progress, found ${JSON.stringify(currentFocus())}`);
    for (let attempt = 0; attempt < 2; attempt++) {
        const initial = await fixtureState();
        requireThat(initial.paused === true && Number.isFinite(initial.position) &&
            initial.position + 10000 <= initial.player.status.duration, 'Paused fixture needs 10 seconds of seek room');
        requireThat(initial.writes.length === attempt, 'Unexpected fixture write before seek');
        requireThat(currentFocus() === progress, 'Progress must remain focused before seeking');
        current = await press('right', `seek-${attempt + 1}-draft`);
        requireThat(currentFocus() === progress, 'Progress lost focus while drafting seek');
        const draft = await fixtureState();
        requireThat(draft.writes.length === attempt, 'Drafting a seek must not write');
        current = await press('select', `seek-${attempt + 1}-commit`);
        let after;
        for (let poll = 0; poll < 20; poll++) {
            after = await fixtureState();
            if (after.writes.length > attempt && after.position === initial.position + 10000 &&
                after.positionReads.slice(initial.positionReads.length).includes(initial.position + 10000)) break;
            await sleep(250);
        }
        const writes = after.writes.slice(attempt);
        requireThat(writes.length === 1 && writes[0].roles === 'activate' &&
            writes[0].path === 'player:player/control' && writes[0].value?.control === 'seekTime' &&
            writes[0].value?.time === initial.position + 10000 && after.position === initial.position + 10000 &&
            after.positionReads.slice(initial.positionReads.length).includes(initial.position + 10000),
        `Expected exactly one +10000 seek and readback: ${JSON.stringify({before: initial.position, after: after.position, writes})}`);
        requireThat(currentFocus() === progress, 'Progress lost focus after seeking');
        check(attempt === 0 ? 'Seek from transport entry' : 'Repeat seek from focused progress',
            {before: initial.position, after: after.position, writes});
    }
});
