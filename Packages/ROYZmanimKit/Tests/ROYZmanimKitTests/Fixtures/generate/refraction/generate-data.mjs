// Golden data for the Swift data layer (Sources/ROYZmanimKit/Data): runs the WEBSITE's own loadRefraction
// (assets/js/astro/refraction-data.js, the source of truth) over recorded responses with a frozen clock, and writes
// what it produced - the provider's specs for every sunrise / sunset, the horizon, the normals, the haze, the notes and
// the URLs it asked for - as JSON the Swift tests compare field by field.
//
//   cd Tests/ROYZmanimKitTests/Fixtures/generate/refraction && npm install
//   node generate-data.mjs                 replay only (fails on a URL not recorded)
//   node generate-data.mjs --record        also fetch (live) what the recordings lack, and save it
//   node generate-data.mjs Jerusalem       only places whose slug starts with these
//
// Recordings: Fixtures/recorded/<place>/<sha1 of URL>.json ({ url, status, headers, body }, the format of the website's
// tools/permutations/common.mjs). They start from that harness's `node fetch.mjs <places>` (its cache/, read from
// $PERMUTATIONS_CACHE or the website checkout, $WEBSITE or ~/projects/royzmanimwebsite); only the files loadRefraction reads are copied here. --record adds
// what loadRefraction asks for beyond that harness (light pollution, haze, model-run records, the horizon with its
// outline, ...), fetched once, at the place's frozen clock.
//
// Each place runs in its own process (the site's modules keep per-page state: IndexedDB handle, quotas, memos):
//   scenario "first":  empty storage, clock = when the harness fetched the place (its manifest's fetchedAt)
//   scenario "second": the storage "first" left (fake-indexeddb), clock + 30 min: the stored forecast is current, so
//                      no forecast is downloaded (fromCache)
// plus, per place in Fixtures/refraction-places.json (`scenarios`), extra option sets from empty storage (e.g. { haze: false }, or humidity
// + sea surface), and `fail`: URL patterns that fail like a dead connection in that scenario (the path forecast down,
// so the US place falls back to NWS).
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync, existsSync, copyFileSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { homedir } from 'node:os';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIXTURES = resolve(HERE, '../..');
const RECORDED = join(FIXTURES, 'recorded');
const GOLDEN = join(FIXTURES, 'golden');
const WEBSITE = process.env.WEBSITE ?? join(homedir(), 'projects/royzmanimwebsite');
const HARNESS_CACHE = process.env.PERMUTATIONS_CACHE ?? join(WEBSITE, 'tools/permutations/cache');
const PLACES = JSON.parse(readFileSync(join(FIXTURES, 'refraction-places.json'), 'utf8'));
const USER_AGENT = 'royzmanim-permutation-test';

const args = process.argv.slice(2);
const record = args.includes('--record');
const child = args.find(a => a.startsWith('--child='))?.slice(8);
const run = args.find(a => a.startsWith('--run='))?.slice(6) ?? 'default';
const only = args.filter(a => !a.startsWith('--'));

if (!child) {
	// parent: one process per place
	mkdirSync(GOLDEN, { recursive: true });
	let failed = 0;
	for (const p of PLACES) {
		if (only.length && !only.some(o => p.slug.startsWith(o.toLowerCase()))) continue;
		for (const run of ['default', ...Object.keys(p.scenarios ?? {})]) {
			const r = spawnSync(process.execPath, [fileURLToPath(import.meta.url), `--child=${p.slug}`, `--run=${run}`, ...(record ? ['--record'] : [])],
				{ stdio: 'inherit' });
			if (r.status !== 0) failed++;
		}
	}
	process.exit(failed ? 1 : 0);
}

// ── child: one place ──
const place = PLACES.find(p => p.slug === child);
const keyOf = (/** @type {string} */ url) => createHash('sha1').update(url).digest('hex');

// Clock
const RealDate = Date;
let frozen = /** @type {number} */ (place.clock);
class FrozenDate extends RealDate {
	constructor(...a) { if (a.length === 0) super(frozen); else super(...a); }
	static now() { return frozen; }
}
globalThis.Date = /** @type {any} */ (FrozenDate);
await import('temporal-polyfill/global');
// Temporal.Now (not used by the site's loading code, but keep it on the frozen clock too)
Temporal.Now.instant = () => Temporal.Instant.fromEpochMilliseconds(frozen);

// Network: the recordings, else (with --record) the live network once
/** @type {string[]} */
let asked = [];
/** @type {RegExp[]} */
let failing = [];
mkdirSync(join(RECORDED, place.slug), { recursive: true });
const realFetch = globalThis.fetch;
globalThis.fetch = /** @type {any} */ (async (input, init = {}) => {
	const url = String(input);
	asked.push(url);
	// a scenario's `fail` patterns: those requests fail like a dead connection (e.g. the path forecast down)
	if (failing.some(re => re.test(url))) throw new TypeError(`failed (scenario): ${url.slice(0, 80)}`);
	const mine = join(RECORDED, place.slug, keyOf(url) + '.json');
	const theirs = join(HARNESS_CACHE, place.slug, keyOf(url) + '.json');
	if (!existsSync(mine) && existsSync(theirs)) copyFileSync(theirs, mine);
	if (!existsSync(mine)) {
		if (!record) throw new TypeError(`not recorded: ${url.slice(0, 160)}`);
		const headers = { ...(init.headers ?? {}) };
		if (url.includes('weather.gov')) headers['User-Agent'] = USER_AGENT;
		let r;
		try { r = await realFetch(url, { headers }); }
		catch (e) {
			writeFileSync(mine, JSON.stringify({ url, error: String(e?.cause?.message ?? e?.message ?? e) }));
			throw e;
		}
		const body = await r.text();
		const h = {};
		for (const k of ['content-type', 'retry-after']) { const v = r.headers.get(k); if (v != null) h[k] = v; }
		if (r.status === 429) throw new Error(`Open-Meteo limit reached while recording ${url}`);
		writeFileSync(mine, JSON.stringify({ url, status: r.status, headers: h, body }));
		console.log(`  recorded ${r.status} ${url.slice(0, 120)}`);
	}
	const { status, headers, body, error } = JSON.parse(readFileSync(mine, 'utf8'));
	if (error !== undefined) throw new TypeError(`failed when fetched: ${error}`);
	return new Response(body, { status, headers });
});

// Storage: an in-memory IndexedDB, so the second load finds what the first stored
await import('fake-indexeddb/auto');
// whenIdle in refraction-data.js runs the snapshot write after 50 ms
globalThis.requestIdleCallback = undefined;

const mod = await import(pathToFileURL(join(WEBSITE, 'assets/js/astro/refraction-data.js')).href);
const { loadRefraction, yesterdayAt, snapshotProvider, refractionRecheckMs } = mod;
const { atmosphereSourceOf } = await import(pathToFileURL(join(WEBSITE, 'assets/js/core/refraction-snapshot.js')).href);
console.warn = () => { };
console.info = () => { };

const DAYS = 33;
const settle = () => new Promise(r => setTimeout(r, 400));

/** A haze series as its summary (the whole archive is ~30,000 values). @param {any} s */
function seriesSummary(s) {
	if (!s) return null;
	const vals = s.aod ?? [];
	let sum = 0, n = 0;
	for (const v of vals) if (v != null) { sum += v; n++; }
	const sample = {};
	for (let i = 0; i < vals.length; i += Math.max(1, Math.floor(vals.length / 40))) sample[i] = vals[i];
	sample[vals.length - 1] = vals[vals.length - 1];
	return { lat: s.lat, lon: s.lon, t0: s.t0, step: s.step, count: vals.length, nonNull: n, sum: +sum.toFixed(6), sample };
}

/** @param {any} h */
function horizonSummary(h) {
	if (!h) return null;
	const pts = h.points ?? [];
	return {
		mode: h.mode, points: pts.length, area: h.area ? { id: h.area.id, name: h.area.name, bbox: h.area.bbox, polygons: h.area.polygons?.length ?? 0 } : null,
		terrain: h.terrain ?? null, moon: !!h.moon,
		first: pts[0] ? { lat: pts[0].lat, lon: pts[0].lon, ground: pts[0].ground, height: pts[0].height, n: pts[0].horizon?.length ?? null } : null,
		sha1: createHash('sha1').update(JSON.stringify(h)).digest('hex'),
	};
}

async function scenario(/** @type {string} */ name, /** @type {any} */ options) {
	asked = [];
	const t0 = Date.now();
	const data = await loadRefraction(place.lat, place.lon, options);
	await settle();                                     // let the stored snapshot be written (whenIdle)
	const from = yesterdayAt(place.lon);
	const table = snapshotProvider(data.provider, null, from, DAYS);
	const sources = {};
	for (const [k, spec] of Object.entries(table)) sources[k] = atmosphereSourceOf(spec);
	const out = {
		place: place.slug, scenario: name, clock: t0, options,
		from: from.toString(), days: DAYS,
		urls: [...new Set(asked)].sort(),
		forecastFetchedAt: data.forecastFetchedAt, fromCache: data.fromCache,
		nextCheckAt: data.nextCheckAt ?? null, retryAt: data.retryAt ?? null, horizonRetryS: data.horizonRetryS ?? null,
		recheckMs: refractionRecheckMs(data),
		notes: data.notes,
		normals: data.normals,
		horizon: horizonSummary(data.horizon),
		haze: data.haze ? {
			normals: seriesSummary(data.haze.normals), normalsRange: data.haze.normalsRange, source: data.haze.source,
			blpCdM2: data.haze.blpCdM2, forecast: seriesSummary(data.haze.forecast), forecastFetchedAt: data.haze.forecastFetchedAt,
			forecastSource: data.haze.forecastSource ?? null, aodScale: data.haze.aodScale ?? null,
		} : null,
		sources,
		specs: table,
	};
	writeFileSync(join(GOLDEN, `${place.slug}.${name}.json`), JSON.stringify(out));
	console.log(`${place.slug} ${name}: ${Object.keys(table).length} specs, ${out.urls.length} URLs, notes: ${data.notes.join(' | ') || '-'}`);
	return out;
}

try {
	if (run === 'default') {
		await scenario('first', {});
		frozen += 30 * 60 * 1000;
		await scenario('second', {});
	} else {
		// its own process: empty storage
		const { fail = [], ...options } = place.scenarios[run];
		failing = fail.map((/** @type {string} */ f) => new RegExp(f));
		await scenario(run, options);
	}
} catch (e) {
	console.error(`${place.slug}: ${e?.stack ?? e}`);
	process.exit(1);
}
process.exit(0);
