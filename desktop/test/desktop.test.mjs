import { strict as assert } from 'node:assert';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { defaultMix, decodeCatalog, decodePricedVideos, estimate, hasEndpointDiscount, hasListedPrice, isFree, rankModels } from '../ui/pricing.mjs';
import { fetchSnapshot, loadStore, newStore, recordSnapshot, saveStore } from '../store.mjs';

function quote(id, input, output, type = 'text') {
    return { id, name: id, rates: { input, output }, outputTypes: [type] };
}

function snapshot(fetchedAt, quotes) {
    return { fetchedAt, models: Object.fromEntries(quotes.map(model => [model.id, model])) };
}

test('keeps specialized models without assuming zero text rates mean free media', () => {
    const models = decodeCatalog({ data: [
        { id: 'x/text', architecture: { input_modalities: ['text'], output_modalities: ['text'] },
            pricing: { prompt: '0.000002', completion: '0.000001', original: { prompt: '0.000004' } } },
        { id: 'x/image', architecture: { input_modalities: ['text'], output_modalities: ['image'] },
            pricing: { prompt: '0', completion: '0', image_output: '0.01' } },
        { id: 'x/embedding', architecture: { input_modalities: ['text'], output_modalities: ['embeddings'] },
            pricing: { prompt: '0.000001' } },
        { id: 'x/placeholder', architecture: { input_modalities: ['text'], output_modalities: ['video'] },
            pricing: { prompt: '0', completion: '0' } },
        { id: 'x/video', architecture: { input_modalities: ['text'], output_modalities: ['text', 'video'] },
            pricing: { prompt: '0', completion: '0' } }
    ] }, decodePricedVideos({ data: [{ id: 'x/video', pricing_skus: { duration_seconds: '0.04' } }] }));
    assert.equal(estimate(models['x/text'].rates, defaultMix, 'text'), 2.5);
    assert.equal(models['x/image'].rates, null);
    assert.equal(isFree(models['x/image'], 'image'), false);
    assert.equal(estimate(models['x/embedding'].rates, defaultMix, 'embeddings'), 1);
    assert.equal(models['x/placeholder'], undefined);
    assert.equal(hasListedPrice(models['x/video'], 'video'), true);
    assert.equal(hasListedPrice(models['x/video'], 'text'), false);
    assert.deepEqual(models['x/text'].discountedTypes, ['text']);
});

test('marks provider promotions only when the endpoint reports a valid discount', () => {
    const payload = (...discounts) => ({ data: { endpoints: discounts.map(discount => ({ pricing: { discount } })) } });
    assert.ok(hasEndpointDiscount(payload(0, 0.25)));
    assert.ok(!hasEndpointDiscount(payload(0, -0.1, 2, null)));
});

test('ranks five or ten distinct paid models and excludes stale gateways', () => {
    const now = Date.now();
    const snapshots = {
        openRouter: snapshot(now, [quote('x/shared', 10, 1), quote('x/free', 0, 0),
            ...Array.from({ length: 10 }, (_, i) => quote('x/model-' + i, i + 2, 2))]),
        nous: snapshot(now, [quote('x/shared', 1, 1), quote('x/image', 0, 0, 'image')])
    };
    const options = { gatewayIds: ['openRouter', 'nous'], mix: defaultMix, type: 'text', failures: {}, hideFree: true, now };
    assert.equal(rankModels(snapshots, { ...options, limit: 5 }).length, 5);
    const expanded = rankModels(snapshots, { ...options, limit: 10 });
    assert.equal(expanded.length, 10);
    assert.equal(expanded[0].gateway, 'nous');
    assert.equal(expanded[0].model.id, 'x/shared');
    assert.equal(expanded.filter(item => item.model.id === 'x/shared').length, 1);
    assert.equal(rankModels(snapshots, { ...options, now: now + 1_000_000, limit: 10 }).length, 0);
});

test('preserves price changes and breaks history after a gateway gap', () => {
    const store = newStore();
    const start = Date.now();
    const id = 'x/model';
    for (const [offset, input] of [[0, 2], [300_000, 2], [600_000, 1], [1_800_000, 1]]) {
        recordSnapshot(store, 'nous', snapshot(start + offset, [quote(id, input, 1)]));
    }
    const runs = store.history.nous[id];
    assert.equal(runs.length, 3);
    assert.equal(runs[0].end, start + 300_000);
    assert.equal(runs[1].seriesStart, start);
    assert.equal(runs[2].seriesStart, start + 1_800_000);
});

test('imports legacy Mac data without changing it and persists desktop updates', () => {
    const directory = mkdtempSync(path.join(os.tmpdir(), 'model-ticker-test-'));
    try {
        const native = path.join(directory, 'native.json');
        const desktop = path.join(directory, 'desktop.json');
        const id = 'x/model';
        const rates = { input: 2, output: 1 };
        const snapshot = { fetchedAt: 50, models: { [id]: { modelID: id, name: 'Example', rates } } };
        const original = JSON.stringify({
            snapshots: ['OpenRouter', snapshot],
            history: ['OpenRouter', { [id]: [{ start: 40, end: 50, seriesStart: 40, rates }] }],
            favourites: { [id]: 'Example' },
            mix: { input: 1000, output: 500 },
            hideFree: true
        });
        writeFileSync(native, original);
        const store = loadStore(desktop, native);
        assert.equal(store.favourites[id], 'Example');
        assert.equal(store.mix.input, 1000);
        assert.equal(store.hideFree, true);
        assert.equal(store.snapshots.openRouter.fetchedAt, Date.UTC(2001, 0, 1) + 50_000);
        assert.deepEqual(store.snapshots.openRouter.models[id].outputTypes, ['text']);
        assert.equal(store.history.openRouter[id][0].start, Date.UTC(2001, 0, 1) + 40_000);
        store.selectedType = 'image';
        saveStore(desktop, store);
        assert.equal(loadStore(desktop, native).selectedType, 'image');
        assert.equal(readFileSync(native, 'utf8'), original);
    } finally {
        rmSync(directory, { recursive: true, force: true });
    }
});

test('checks both live feeds', { skip: process.env.MODEL_TICKER_LIVE_TEST !== '1' }, async () => {
    for (const gateway of ['openRouter', 'nous']) {
        const current = await fetchSnapshot(gateway);
        const models = Object.values(current.models);
        assert.ok(models.length > 5);
        assert.ok(models.some(model => model.outputTypes.includes('image')));
        assert.ok(models.some(model => model.outputTypes.includes('embeddings')));
        if (gateway === 'openRouter') assert.ok(models.filter(model => hasListedPrice(model, 'video')).length >= 10);
        console.log(gateway + ': ' + models.length + ' live models');
    }
});
