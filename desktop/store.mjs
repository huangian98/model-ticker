import fs from 'node:fs';
import path from 'node:path';
import { decodeCatalog, decodePricedVideos, defaultMix, gateways, hasEndpointDiscount, maximumGap } from './ui/pricing.mjs';

const historyRetention = 31 * 86_400_000;
const appleEpoch = Date.UTC(2001, 0, 1);

export function newStore() {
    return {
        snapshots: {},
        history: {},
        favourites: {},
        mix: { ...defaultMix },
        hideFree: false,
        selectedType: 'text',
        tab: { side: 'right', height: 0.5 }
    };
}

export function loadStore(filename, nativeFile) {
    try {
        return { ...newStore(), ...JSON.parse(fs.readFileSync(filename, 'utf8')) };
    } catch (error) {
        if (error.code !== 'ENOENT') {
            const backup = filename + '.backup-' + Date.now();
            fs.renameSync(filename, backup);
        }
    }

    if (nativeFile && fs.existsSync(nativeFile)) {
        try {
            return importNative(JSON.parse(fs.readFileSync(nativeFile, 'utf8')));
        } catch {
            // A broken native store is left untouched.
        }
    }
    return newStore();
}

export function saveStore(filename, data) {
    fs.mkdirSync(path.dirname(filename), { recursive: true });
    const temporary = filename + '.new';
    fs.writeFileSync(temporary, JSON.stringify(data));
    fs.renameSync(temporary, filename);
}

export function importNative(data) {
    const store = newStore();
    const importGateways = value => {
        const values = Array.isArray(value)
            ? Object.fromEntries(Array.from({ length: value.length / 2 }, (_, i) => value.slice(i * 2, i * 2 + 2)))
            : value ?? {};
        return Object.entries({ openRouter: values.OpenRouter, nous: values.Nous })
            .filter(([, entry]) => entry !== undefined);
    };
    const date = seconds => appleEpoch + seconds * 1000;

    for (const [gateway, snapshot] of importGateways(data.snapshots)) {
        const models = Object.fromEntries(Object.entries(snapshot.models).map(([id, model]) => [
            id, {
                id, name: model.name, rates: model.rates ?? null, outputTypes: model.outputTypes ?? ['text'],
                pricedTypes: model.pricedTypes, discountedTypes: model.discountedTypes
            }
        ]));
        store.snapshots[gateway] = { fetchedAt: date(snapshot.fetchedAt), models };
    }

    for (const [gateway, entries] of importGateways(data.history)) {
        store.history[gateway] = Object.fromEntries(Object.entries(entries).map(([id, runs]) => [
            id, runs.map(run => ({
                ...run,
                start: date(run.start),
                end: date(run.end),
                seriesStart: date(run.seriesStart)
            }))
        ]));
    }

    store.favourites = data.favourites ?? store.favourites;
    store.mix = data.mix ?? store.mix;
    store.hideFree = data.hideFree ?? store.hideFree;
    store.selectedType = data.selectedType ?? store.selectedType;
    return store;
}

export async function fetchSnapshot(gateway) {
    const videoPrices = gateway === 'openRouter'
        ? fetchJSON('https://openrouter.ai/api/v1/videos/models').then(decodePricedVideos).catch(() => new Set())
        : undefined;
    const [payload, videos] = await Promise.all([fetchJSON(gateways[gateway].endpoint), videoPrices]);
    return { fetchedAt: Date.now(), models: decodeCatalog(payload, videos) };
}

export async function fetchOpenRouterDiscount(id) {
    const model = id.split('/').map(encodeURIComponent).join('/');
    return hasEndpointDiscount(await fetchJSON('https://openrouter.ai/api/v1/models/' + model + '/endpoints'));
}

async function fetchJSON(url) {
    const response = await fetch(url, {
        headers: { Accept: 'application/json' },
        signal: AbortSignal.timeout(20_000)
    });
    if (!response.ok) throw new Error('HTTP ' + response.status);
    return response.json();
}

export function recordSnapshot(store, gateway, snapshot) {
    const previous = store.snapshots[gateway];
    const continuous = previous && snapshot.fetchedAt - previous.fetchedAt <= maximumGap;
    const history = store.history[gateway] ?? {};
    const cutoff = snapshot.fetchedAt - historyRetention;

    for (const id of new Set([...Object.keys(history), ...Object.keys(snapshot.models)])) {
        const runs = (history[id] ?? []).filter(run => run.end >= cutoff);
        const rates = snapshot.models[id]?.rates;
        if (rates) {
            const last = continuous && previous.models[id]?.rates && runs.at(-1);
            if (last && last.rates.input === rates.input && last.rates.output === rates.output) {
                last.end = snapshot.fetchedAt;
            } else {
                runs.push({
                    start: snapshot.fetchedAt,
                    end: snapshot.fetchedAt,
                    seriesStart: last ? last.seriesStart : snapshot.fetchedAt,
                    rates
                });
            }
        }
        if (runs.length) history[id] = runs;
        else delete history[id];
    }
    store.history[gateway] = history;
    store.snapshots[gateway] = snapshot;
}
