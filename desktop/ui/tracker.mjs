import { estimate, gateways, hasListedPrice, hasRanking, isFree, maximumGap, rankModels, types } from './pricing.mjs';

const ticker = window.ticker;
const content = document.querySelector('#content');
const select = document.querySelector('#model-type');
const queryInput = document.querySelector('#query');
const hideFree = document.querySelector('#hide-free');
const refreshButton = document.querySelector('#refresh');
const resetButton = document.querySelector('#reset-tab');
const mixButton = document.querySelector('#change-mix');
const dialog = document.querySelector('#mix-dialog');
const settingsForm = document.querySelector('#mix-form');
const input = document.querySelector('#mix-input');
const output = document.querySelector('#mix-output');
const stateMessage = document.querySelector('#announcement');
const dollars = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 10 });
const ranges = { '24h': 86_400_000, '7d': 7 * 86_400_000, '30d': 30 * 86_400_000 };

let state;
let gatewayFilter = 'all';
const expandedTypes = new Set();
let selection;
let range = '7d';
let redrawChart;

const promotionObserver = new IntersectionObserver(entries => {
    for (const { target, isIntersecting } of entries) {
        if (!isIntersecting) continue;
        promotionObserver.unobserve(target);
        const badge = target.querySelector('.discount-badge');
        if (!badge) continue;
        ticker.openRouterDiscount(target.dataset.modelId).then(discounted => {
            if (discounted && badge.isConnected) {
                badge.hidden = false;
                badge.title = badge.title ? 'Discounted on OpenRouter or Nous' : 'Discounted on OpenRouter';
            }
        }).catch(() => {});
    }
}, { root: content });

function element(tag, text, className) {
    const node = document.createElement(tag);
    if (text !== undefined) node.textContent = text;
    if (className) node.className = className;
    return node;
}

function button(text, className, onClick, label) {
    const node = element('button', text, className);
    if (label) {
        node.setAttribute('aria-label', label);
        node.title = label;
    }
    node.addEventListener('click', onClick);
    return node;
}

for (const [type, label] of Object.entries(types)) select.add(new Option(label, type));
select.addEventListener('change', () => ticker.settings('selectedType', select.value));
queryInput.addEventListener('input', () => render(false));
hideFree.addEventListener('change', () => ticker.settings('hideFree', hideFree.checked));
refreshButton.onclick = () => ticker.refresh();
resetButton.onclick = () => ticker.resetTab();
document.querySelector('#hide').onclick = () => ticker.hide();

document.querySelector('#gateways').addEventListener('click', event => {
    const id = event.target.dataset.gateway;
    if (!id) return;
    gatewayFilter = id;
    render(false);
});

mixButton.onclick = () => {
    input.value = state.mix.input;
    output.value = state.mix.output;
    document.querySelector('#output-label').hidden = state.selectedType === 'embeddings';
    document.querySelector('#mix-error').textContent = '';
    dialog.showModal();
};
document.querySelector('#cancel-mix').onclick = () => dialog.close();
settingsForm.addEventListener('submit', async event => {
    event.preventDefault();
    const mix = { input: Number(input.value), output: Number(output.value) };
    if (mix.input === 0 && (mix.output === 0 || state.selectedType === 'embeddings')) {
        document.querySelector('#mix-error').textContent = 'Enter a positive token count.';
        return;
    }
    await ticker.settings('mix', mix);
    dialog.close();
});

document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && state?.sidebar && !dialog.open) ticker.hide();
});
window.addEventListener('resize', () => redrawChart?.());

function applyState(next) {
    if (!next) return;
    state = next;
    render();
}

ticker.onState(applyState);
ticker.state().then(applyState);

function render(restoreScroll = true) {
    if (!state) return;
    const offset = restoreScroll ? content.scrollTop : 0;
    const type = state.selectedType;
    const active = document.activeElement?.dataset.focusKey;
    redrawChart = undefined;
    select.value = type;
    hideFree.checked = state.hideFree;
    refreshButton.disabled = state.refreshing;
    resetButton.hidden = state.onWayland;
    mixButton.hidden = !hasRanking(type);
    mixButton.textContent = tokenLabel(type);
    document.querySelector('#controls').hidden = Boolean(selection);
    for (const filter of document.querySelectorAll('#gateways button')) {
        filter.setAttribute('aria-pressed', String(filter.dataset.gateway === gatewayFilter));
    }
    promotionObserver.disconnect();
    content.replaceChildren();
    if (selection) renderDetail();
    else renderCatalog();
    content.scrollTop = offset;
    if (active) [...content.querySelectorAll('[data-focus-key]')]
        .find(node => node.dataset.focusKey === active)?.focus({ preventScroll: true });
    renderStatus();
}

function tokenLabel(type) {
    if (type === 'embeddings') return state.mix.input.toLocaleString() + ' input tokens';
    return state.mix.input.toLocaleString() + ' in / ' + state.mix.output.toLocaleString() + ' out';
}

function renderCatalog() {
    const type = state.selectedType;
    const term = queryInput.value.trim().toLowerCase();
    const gatewayIds = gatewayFilter === 'all' ? Object.keys(gateways) : [gatewayFilter];
    const limit = expandedTypes.has(type) ? 10 : 5;

    if (hasRanking(type) && !term) {
        const ranked = rankModels(state.snapshots, {
            gatewayIds, type, mix: state.mix, hideFree: state.hideFree, failures: state.failures, limit: 10
        });
        const section = addSection('Cheapest');
        addModelListControls(section, type, ranked.length, 'Est. cost / ' + (type === 'embeddings' ? 'input' : 'request'));
        if (!ranked.length) section.append(element('p', state.refreshing ? 'Fetching prices…' : 'No current prices for this filter.', 'muted'));
        for (const { gateway, model, cost } of ranked.slice(0, limit)) {
            section.append(modelRow(model, gateways[gateway].label + ' · ' + ratesLabel(model.rates, type), dollars.format(cost)));
        }
    } else {
        const section = addSection(term ? 'Search results' : (type === 'all' ? 'All models' : types[type] + ' models'));
        const models = new Map();
        for (const gateway of gatewayIds) {
            for (const model of Object.values(state.snapshots[gateway]?.models ?? {})) {
                if (!hasListedPrice(model, type) || (state.hideFree && isFree(model, type))) continue;
                if (!model.name.toLowerCase().includes(term) && !model.id.toLowerCase().includes(term)) continue;
                if (!models.has(model.id)) models.set(model.id, model);
            }
        }
        const ordered = [...models.values()].sort((a, b) => a.id.localeCompare(b.id));
        if (!term) addModelListControls(section, type, ordered.length, 'By model ID');
        for (const model of term ? ordered : ordered.slice(0, limit)) {
            section.append(modelRow(model, comparison(model.id)));
        }
        if (!models.size) section.append(element('p', 'No matching models with published pricing.', 'muted'));
    }

    if (!term) {
        const section = addSection('Favourites');
        const pinned = Object.entries(state.favourites)
            .filter(([id]) => modelListings(id).some(([, model]) => hasListedPrice(model, type)))
            .sort((a, b) => a[1].localeCompare(b[1]));
        for (const [id, name] of pinned) {
            section.append(modelRow({ id, name }, comparison(id)));
        }
        if (!pinned.length) section.append(element('p', Object.keys(state.favourites).length
            ? 'No favourites with published pricing for this type.' : 'Star a model to keep its prices here.', 'muted'));
    }
}

function addModelListControls(section, type, count, detail) {
    const header = section.firstElementChild;
    const expanded = expandedTypes.has(type);
    if (count > 5) {
        const toggle = button(expanded ? 'Show top 5' : 'Show top 10', 'secondary', () => {
            if (expanded) expandedTypes.delete(type);
            else expandedTypes.add(type);
            render();
        });
        toggle.dataset.focusKey = 'expand-model-list';
        toggle.setAttribute('aria-expanded', String(expanded));
        header.append(toggle);
    }
    header.append(element('small', detail));
}

function addSection(title) {
    const section = element('section');
    const header = element('div', undefined, 'section-title');
    header.append(element('h2', title));
    section.append(header);
    content.append(section);
    return section;
}

function modelListings(id) {
    return Object.keys(gateways)
        .flatMap(gateway => state.snapshots[gateway]?.models[id] ? [[gateway, state.snapshots[gateway].models[id]]] : []);
}

function modelRow(model, subtitle, price) {
    const row = element('div', undefined, 'model-row');
    const open = button(undefined, 'model-link', () => {
        selection = model.id;
        render(false);
        content.focus();
    });
    const name = element('span');
    const title = element('span', undefined, 'model-title');
    const badge = element('span', 'Discounted', 'discount-badge');
    const type = state.selectedType;
    const nous = modelListings(model.id).find(([gateway]) => gateway === 'nous')?.[1];
    const discounts = nous?.discountedTypes ?? [];
    badge.hidden = gatewayFilter === 'openRouter' || !hasListedPrice(nous, type) ||
        isStale('nous') || !(type === 'all' ? discounts.length : discounts.includes(type));
    if (!badge.hidden) badge.title = 'Discounted on Nous';
    title.append(element('span', model.name, 'model-name'), badge);
    name.append(title, element('span', subtitle, 'model-caption'));
    const openRouter = state.snapshots.openRouter?.models[model.id];
    if (gatewayFilter !== 'nous' && !isStale('openRouter') && hasListedPrice(openRouter, type)) {
        row.dataset.modelId = model.id;
        promotionObserver.observe(row);
    }
    open.append(name);
    if (price) open.append(element('span', price, 'model-price'));
    const favourite = Object.hasOwn(state.favourites, model.id);
    row.append(open, copyButton(model.id), button(favourite ? '★' : '☆',
        favourite ? 'icon-button favourite' : 'icon-button', () => ticker.favourite(model.id),
        favourite ? 'Remove ' + model.name + ' from favourites' : 'Favourite ' + model.name));
    return row;
}

function copyButton(id) {
    const copy = button('⧉', 'icon-button', async () => {
        await ticker.copy(id);
        stateMessage.textContent = 'Copied model ID ' + id;
        copy.textContent = '✓';
        setTimeout(() => { copy.textContent = '⧉'; }, 1300);
    }, 'Copy model ID ' + id);
    return copy;
}

function priceType(id) {
    if (hasRanking(state.selectedType)) return state.selectedType;
    if (state.selectedType === 'all') {
        return ['text', 'embeddings'].find(type => modelListings(id)
            .some(([, model]) => model.rates && hasListedPrice(model, type)));
    }
}

function comparison(id) {
    const type = priceType(id);
    const listings = modelListings(id).filter(([, model]) => hasListedPrice(model, state.selectedType));
    return listings.map(([gateway, model]) => {
        const value = type && model.rates && hasListedPrice(model, type)
            ? ' ' + dollars.format(estimate(model.rates, state.mix, type)) : '';
        return gateways[gateway].label + value + (isStale(gateway) ? ' (stale)' : '');
    }).join(' · ') || 'No current listing';
}

function ratesLabel(rates, type) {
    const inputRate = dollars.format(rates.input) + ' in';
    return type === 'embeddings' ? inputRate : inputRate + ' / ' + dollars.format(rates.output) + ' out';
}

function renderDetail() {
    const id = selection;
    const type = priceType(id);
    const listings = modelListings(id);
    const title = element('div', undefined, 'detail-title');
    const titleText = element('div');
    titleText.append(element('h3', listings[0]?.[1].name ?? state.favourites[id] ?? id), element('code', id));
    title.append(titleText, copyButton(id));
    content.append(button('‹ All models', 'secondary', () => {
        selection = undefined;
        render(false);
    }), title);

    const cards = element('div', undefined, 'cards');
    for (const [gateway, provider] of Object.entries(gateways)) {
        const card = element('div', undefined, 'price-card');
        card.append(element('strong', provider.label));
        const listing = listings.find(([key, model]) => key === gateway && hasListedPrice(model, state.selectedType))?.[1];
        const rates = type && hasListedPrice(listing, type) ? listing.rates : state.history[gateway]?.[id]?.at(-1)?.rates;
        if (type && rates) {
            card.append(element('span', dollars.format(estimate(rates, state.mix, type)), 'card-cost'),
                element('small', ratesLabel(rates, type) + ' / 1M tokens'));
            if (!listing?.rates || isStale(gateway)) card.append(element('small', 'Last observed'));
        }
        if (listing) card.append(button('Published pricing ↗', '', () => ticker.listing(gateway, id),
            'Published prices on ' + provider.label));
        else card.append(element('small', 'No published price'));
        cards.append(card);
    }
    content.append(cards);
    if (!type) return;

    const heading = element('div', undefined, 'chart-heading');
    const choices = element('div', undefined, 'segment');
    for (const key of Object.keys(ranges)) {
        const control = button(key, '', () => {
            range = key;
            render();
        });
        control.dataset.focusKey = 'chart-' + key;
        control.setAttribute('aria-pressed', String(key === range));
        choices.append(control);
    }
    heading.append(element('h2', 'Price history'), choices);
    content.append(heading, element('small', 'USD per ' + tokenLabel(type)));
    const chart = element('canvas');
    chart.setAttribute('role', 'img');
    chart.setAttribute('aria-label', 'Historical estimated request price by gateway');
    const legend = element('div', undefined, 'legend');
    legend.append(element('span', '● OpenRouter', 'oras'), element('span', '● Nous', 'nas'));
    content.append(chart, legend);
    redrawChart = () => drawChart(chart, id, type);
    requestAnimationFrame(() => redrawChart?.());
}

function drawChart(canvas, id, type) {
    const end = Date.now();
    const start = end - ranges[range];
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    const pixelRatio = window.devicePixelRatio || 1;
    canvas.width = width * pixelRatio;
    canvas.height = height * pixelRatio;
    const ctx = canvas.getContext('2d');
    ctx.scale(pixelRatio, pixelRatio);
    ctx.font = '11px system-ui';
    const series = Object.entries(gateways).map(([key]) => (state.history[key]?.[id] ?? [])
        .flatMap((run, i, runs) => {
            const next = runs[i + 1];
            const sameSeries = next?.seriesStart === run.seriesStart;
            const through = sameSeries ? next.start : run.end;
            if (through < start || run.start > end) return [];
            return [{
                start: Math.max(start, run.start),
                end: Math.min(end, through),
                amount: estimate(run.rates, state.mix, type),
                connect: sameSeries
            }];
        }));
    const amounts = series.flatMap(runs => runs.map(run => run.amount));
    ctx.fillStyle = '#a7b7c7';
    if (!amounts.length) {
        ctx.fillText('No prices in this range', 10, height / 2);
        return;
    }
    const max = Math.max(...amounts) * 1.1 || 0.01;
    const left = Math.max(45, Math.ceil(ctx.measureText(dollars.format(max)).width) + 10);
    const bottom = height - 24;
    const y = amount => bottom - (bottom - 12) * amount / max;
    const x = date => left + (width - left - 8) * (date - start) / (end - start);

    for (let i = 0; i <= 4; i++) {
        const amount = max * i / 4;
        const level = y(amount);
        ctx.strokeStyle = '#314152';
        ctx.lineWidth = 1;
        ctx.beginPath();
        ctx.moveTo(left, level);
        ctx.lineTo(width - 8, level);
        ctx.stroke();
        ctx.fillText(dollars.format(amount), 0, level + 3);
    }
    ctx.fillText(new Date(start).toLocaleDateString(), left, height - 5);
    ctx.textAlign = 'right';
    ctx.fillText(new Date(end).toLocaleDateString(), width - 8, height - 5);
    series.forEach((runs, index) => {
        const color = index === 0 ? '#79e9b5' : '#c4a5fa';
        ctx.strokeStyle = color;
        ctx.fillStyle = color;
        ctx.lineWidth = 2;
        runs.forEach((run, i) => {
            const next = runs[i + 1];
            ctx.beginPath();
            ctx.moveTo(x(run.start), y(run.amount));
            ctx.lineTo(x(run.end), y(run.amount));
            if (run.connect && next) ctx.lineTo(x(run.end), y(next.amount));
            ctx.stroke();
            if (run.start === run.end) {
                ctx.beginPath();
                ctx.arc(x(run.start), y(run.amount), 2.5, 0, Math.PI * 2);
                ctx.fill();
            }
        });
    });
}

function isStale(gateway) {
    const snapshot = state.snapshots[gateway];
    return !snapshot || state.failures[gateway] || Date.now() - snapshot.fetchedAt > maximumGap;
}

function renderStatus() {
    const status = document.querySelector('#status');
    status.replaceChildren();
    for (const [key, gateway] of Object.entries(gateways)) {
        const stale = isStale(key);
        const snapshot = state.snapshots[key];
        const label = stale
            ? (snapshot ? 'stale' : (state.failures[key] ? 'unavailable' : 'waiting'))
            : new Date(snapshot.fetchedAt).toLocaleTimeString(undefined, { hour: 'numeric', minute: 'numeric' });
        const item = element('span', gateway.label + ' ' + label, stale ? 'stale' : 'ok');
        if (state.failures[key]) item.title = state.failures[key];
        status.append(item);
    }
    if (state.storageIssue) status.append(element('span', state.storageIssue));
}
