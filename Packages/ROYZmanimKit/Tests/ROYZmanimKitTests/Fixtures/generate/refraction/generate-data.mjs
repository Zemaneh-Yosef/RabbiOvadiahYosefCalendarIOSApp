// Golden data for the Swift data layer (Sources/ROYZmanimKit/Data): runs the WEBSITE's own loadRefraction
// (assets/js/astro/refraction-data.js, the source of truth) over recorded responses with a frozen clock, and writes
// what it produced - the provider's specs for every sunrise / sunset, the horizon, the normals, the haze, the notes and
// the URLs it asked for - as JSON the Swift tests compare field by field.
//
//   cd Tests/ROYZmanimKitTests/Fixtures/generate/refraction && npm install
//   node generate-data.mjs                 replay only (fails on a URL not recorded)
//   node generate-data.mjs --record        also fetch (live) what the recordings lack, and save it
//   node generate-data.mjs --record --now  the same for a new day: the places' clocks are set to now first (delete recorded/ before)
//   node generate-data.mjs Jerusalem       only places whose slug starts with these
//
// Recordings: Fixtures/recorded/<place>/<sha1 of URL>.json ({ url, status, headers, body }), fetched once, at the place's
// frozen clock. Requests to our own server name themselves, as it answers known callers only.
//
// Each place runs in its own process (the site's modules keep per-page state: IndexedDB handle, quotas, memos):
//   scenario "first":  empty storage, as an app's first visit (quick: the days' directions, then the whole horizon)
//   scenario "second": the storage "first" left (fake-indexeddb), clock + 30 min: the stored forecast is current, so
//                      no forecast is downloaded (fromCache)
// plus, per place in Fixtures/refraction-places.json (`scenarios`), extra option sets from empty storage (e.g. { haze: false }, or
// humidity + sea surface), and `fail`: URL patterns that fail like a dead connection in that scenario:
//   ourcopy   our server's ready-made air fails: the forecasts from its copy of the models
//   hosted    our copy of the forecasts is out of reach altogether: Open-Meteo's own service
//   pathdown  every path forecast is out of reach: a one-temperature forecast (NWS in the US)
//   keptpath  the same with a path forecast stored (`after`: the scenario whose storage it starts from)
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { homedir } from 'node:os';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIXTURES = resolve(HERE, '../..');
const RECORDED = join(FIXTURES, 'recorded');
const GOLDEN = join(FIXTURES, 'golden');
const WEBSITE = process.env.WEBSITE ?? join(homedir(), 'projects/royzmanimwebsite');
const PLACES = JSON.parse(readFileSync(join(FIXTURES, 'refraction-places.json'), 'utf8'));
/** Our server answers the site and the apps by name; NWS asks every caller for one */
const USER_AGENT = 'ROYZmanimKit-tests';

const args = process.argv.slice(2);
const record = args.includes('--record');
const child = args.find(a => a.startsWith('--child='))?.slice(8);
const run = args.find(a => a.startsWith('--run='))?.slice(6) ?? 'default';
const only = args.filter(a => !a.startsWith('--'));

if (!child) {
	// parent: one process per place
	if (args.includes('--now')) {
		for (const p of PLACES) if (!only.length || only.some(o => p.slug.startsWith(o.toLowerCase()))) p.clock = Date.now();
		writeFileSync(join(FIXTURES, 'refraction-places.json'), JSON.stringify(PLACES, null, 1) + '\n');
	}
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
	if (!existsSync(mine)) {
		if (!record) throw new TypeError(`not recorded: ${url.slice(0, 160)}`);
		const headers = { ...(init.headers ?? {}) };
		if (/weather\.gov|hanetz\.royzmanim\.com/.test(url)) headers['User-Agent'] = USER_AGENT;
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

/** A profile as its size and sums (null: none): every number of it counts. @param {any[] | undefined} entries */
function profileSummary(entries) {
	if (!entries?.length) return null;
	const sum = (/** @type {(e: any) => number} */ f) => +entries.reduce((s, e) => s + f(e), 0).toFixed(6);
	const pairs = (/** @type {string} */ k) => sum(e => (e[k] ?? []).reduce((/** @type {number} */ s, /** @type {number[]} */ c) => s + 1000 + c[0] + c[1], 0));
	return [entries.length, sum(e => e.azimuthDeg), sum(e => e.distanceKm ?? 0), sum(e => e.heightM ?? 0), sum(e => e.floorM ?? 1e5), pairs('alternates'), pairs('baseCandidates')];
}

/** @param {any} h @param {boolean} contents its points too (once a place) */
function horizonSummary(h, contents) {
	if (!h) return null;
	const pts = h.points ?? [];
	return {
		mode: h.mode, points: pts.length, id: h.id ?? null, window: h.window ?? null, needed: !!h.needed, hasBase: !!h.hasBase, baseLeftOut: !!h.baseLeftOut,
		...(contents ? { profiles: pts.map((/** @type {any} */ p) => [profileSummary(p.sunrise), profileSummary(p.sunset)]),
			lowest: pts.map((/** @type {any} */ p) => p.lowest ?? null), wins: pts.map((/** @type {any} */ p) => p.wins ?? null) } : {}), area: h.area ? { id: h.area.id, name: h.area.name, bbox: h.area.bbox, polygons: h.area.polygons?.length ?? 0 } : null,
		terrain: h.terrain ?? null, moon: !!h.moon,
		first: pts[0] ? { lat: pts[0].lat, lon: pts[0].lon, ground: pts[0].ground, height: pts[0].height, n: pts[0].horizon?.length ?? null } : null,
	};
}

async function scenario(/** @type {string} */ name, /** @type {any} */ options) {
	asked = [];
	const t0 = Date.now();
	// as the apps ask: the calendar's elevation (the place's own base level), and the first visit's part of the horizon first
	const data = await loadRefraction(place.lat, place.lon, { quick: true, heightM: place.elevation, ...options });
	const part = data.loadRest ? data.horizon : null;
	const whole = data.loadRest ? await data.loadRest() : data.horizon;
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
		netzFetchedAt: data.netzFetchedAt ?? null,
		part: horizonSummary(part, name === 'first'),
		horizon: horizonSummary(whole, name === 'first'),
		own: whole?.own ? { asked: whole.own.asked, lat: whole.own.lat, lon: whole.own.lon, height: whole.own.height, ground: whole.own.ground, base: whole.own.base,
			sunrise: profileSummary(whole.own.sunrise), sunset: profileSummary(whole.own.sunset) } : null,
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
		const { fail = [], after, ...options } = place.scenarios[run];
		if (after) {
			// from what that scenario stored, half an hour on
			await loadRefraction(place.lat, place.lon, { quick: true, heightM: place.elevation }).then(d => d.loadRest?.());
			await settle();
			frozen += 30 * 60 * 1000;
		}
		failing = fail.map((/** @type {string} */ f) => new RegExp(f));
		await scenario(run, options);
	}
} catch (e) {
	console.error(`${place.slug}: ${e?.stack ?? e}`);
	process.exit(1);
}
process.exit(0);
