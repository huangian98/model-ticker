export const gateways = {
    openRouter: {
        label: 'OpenRouter',
        endpoint: 'https://openrouter.ai/api/v1/models?output_modalities=all'
    },
    nous: {
        label: 'Nous',
        endpoint: 'https://inference-api.nousresearch.com/v1/models'
    }
};

export const types = {
    all: 'All types',
    text: 'Text',
    image: 'Image',
    audio: 'Audio',
    speech: 'Speech',
    transcription: 'Transcription',
    video: 'Video',
    embeddings: 'Embeddings',
    rerank: 'Reranking',
    decisions: 'Decisions'
};

export const defaultMix = { input: 1_000_000, output: 500_000 };
export const refreshInterval = 5 * 60_000;
export const maximumGap = 12.5 * 60_000;
const ratesScale = 1_000_000;

export function hasRanking(type) {
    return type === 'text' || type === 'embeddings';
}

export function matchesType(model, type) {
    return type === 'all' || model.outputTypes.includes(type);
}

export function isFree(model, type) {
    if (type === 'text') return model.rates?.input === 0 && model.rates?.output === 0;
    if (type === 'embeddings') return model.rates?.input === 0;
    return model.id.endsWith(':free');
}

export function estimate(rates, mix, type) {
    return (rates.input * mix.input + (type === 'embeddings' ? 0 : rates.output * mix.output)) / ratesScale;
}

export function validModelId(id) {
    return typeof id === 'string' && /^[a-z0-9_~.:+-]+\/[a-z0-9_.:+-]+$/i.test(id) && id.length <= 300;
}

export function decodeCatalog(payload) {
    if (!Array.isArray(payload.data)) throw new Error('Invalid catalog response');
    const models = Object.create(null);
    for (const entry of payload.data) {
        const outputTypes = entry.architecture?.output_modalities?.filter(type =>
            type !== 'all' && Object.hasOwn(types, type));
        if (!validModelId(entry.id) || !outputTypes?.length) continue;

        let rates = null;
        const input = parseRate(entry.pricing?.prompt);
        if (input !== null && entry.architecture?.input_modalities?.includes('text')) {
            if (outputTypes.includes('text')) {
                const output = parseRate(entry.pricing?.completion);
                if (output !== null) rates = { input, output };
            } else if (outputTypes.includes('embeddings')) {
                rates = { input, output: 0 };
            }
        }
        if (!rates && outputTypes.length === 1 && outputTypes[0] === 'text') continue;
        models[entry.id] = {
            id: entry.id,
            name: typeof entry.name === 'string' ? entry.name : entry.id,
            outputTypes,
            rates
        };
    }
    if (!Object.keys(models).length) throw new Error('No supported models returned');
    return models;
}

function parseRate(value) {
    if (typeof value !== 'number' && (typeof value !== 'string' || !value.trim())) return null;
    const amount = Number(value) * ratesScale;
    return Number.isFinite(amount) && amount >= 0 ? amount : null;
}

export function rankModels(snapshots, { gatewayIds, mix, type, hideFree, limit, failures, now = Date.now() }) {
    if (!hasRanking(type)) return [];
    const cheapest = new Map();
    for (const gateway of gatewayIds) {
        const snapshot = snapshots[gateway];
        if (!snapshot || failures[gateway] || now - snapshot.fetchedAt > maximumGap) continue;
        for (const model of Object.values(snapshot.models)) {
            if (!model.rates || !matchesType(model, type) || (hideFree && isFree(model, type))) continue;
            const cost = estimate(model.rates, mix, type);
            const previous = cheapest.get(model.id);
            if (!previous || previous.cost > cost) cheapest.set(model.id, { gateway, model, cost });
        }
    }
    return [...cheapest.values()]
        .sort((a, b) => a.cost - b.cost || a.model.id.localeCompare(b.model.id))
        .slice(0, limit);
}
