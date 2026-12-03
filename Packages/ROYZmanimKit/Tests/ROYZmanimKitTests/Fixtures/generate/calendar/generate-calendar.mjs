// Golden zmanim for the Swift calendar (Sources/ROYZmanimKit/Calendar): runs the WEBSITE's own loadRefraction and
// ZemanFunctions (assets/js/core/ROYZmanim.js, the source of truth) for the six recorded places with the frozen clock
// of Fixtures/generate/refraction, and writes every getter's time for a set of days and settings as JSON.
//
//   cd Tests/ROYZmanimKitTests/Fixtures/generate/calendar && npm ci
//   node generate-calendar.mjs                 all places
//   node generate-calendar.mjs Jerusalem       only places whose slug starts with these
//
// Website: $WEBSITE or ~/projects/royzmanimwebsite (pinned in the output as `website`).
//
// The settings follow the iOS app, with the maintainers' deviation from the website: the base level is ON
// (website: useBaseLevel() => false) and the elevation rule is
//   userOn / userOff: the user's choice (off = sea level, no base level, even in Israel);
//   unset: on where the horizon set has base candidates, else in Israel on, outside off.
// Variants per place:
//   ohr       Ohr HaChaim (seasonal minutes, website fixedMil), Rabbenu Tam seasonal only (rtKulah false)
//   ah        Amudeh Hora'ah (degrees), Rabbenu Tam the earlier of the two (rtKulah true)
//   ohr-off   (Israel) Ohr HaChaim with elevation explicitly off
//   ah-on     (outside Israel) Amudeh Hora'ah with elevation explicitly on
//   nodata-*  no refraction data at all (the three data switches off): the website's standard-air values
import { createHash } from 'node:crypto';
import { spawnSync, execSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { homedir } from 'node:os';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIXTURES = resolve(HERE, '../..');
const RECORDED = join(FIXTURES, 'recorded');
const OUT = join(FIXTURES, 'golden', 'calendar');
const WEBSITE = process.env.WEBSITE ?? join(homedir(), 'projects/royzmanimwebsite');
const PLACES = JSON.parse(readFileSync(join(FIXTURES, 'refraction-places.json'), 'utf8'));

/** What the refraction fixtures don't carry: the person's height above sea level (KosherJava takes none below 0) and zone */
const EXTRA = {
	'jerusalem-jaffa-rd': { elevation: 780, tz: 'Asia/Jerusalem' },
	'bnei-brak': { elevation: 30, tz: 'Asia/Jerusalem' },
	'dead-sea-ein-bokek': { elevation: 0, tz: 'Asia/Jerusalem' },
	'lakewood-nj': { elevation: 20, tz: 'America/New_York' },
	'london-stamford-hill': { elevation: 40, tz: 'Europe/London' },
	'moscow': { elevation: 150, tz: 'Europe/Moscow' },
};

/** Forecast days (the recordings were made 2026-12-02), the server's climatology (late December) and the normals (seasons;
 * 2027-04-21 is Erev Pesach) */
const DAYS = ['2026-12-02', '2026-12-03', '2026-12-05', '2026-12-08', '2026-12-11', '2026-12-15',
	'2026-12-24', '2026-12-30', '2027-03-20', '2027-04-21', '2027-06-21', '2027-09-22'];
const NODATA_DAYS = ['2026-12-02', '2027-03-20', '2027-04-21', '2027-06-21', '2027-09-22'];

const GETTERS = ['getAlotHashahar', 'getMisheyakir', 'getEarlyMisheyakir', 'getNetz', 'getSofZemanShemaMGA', 'getSofZemanShemaGRA',
	'getSofZemanBerakhothShema', 'getSofZemanAhilathHametz', 'getSofZemanBiurHametz', 'getHatzoth', 'getMinhaGedolah',
	'getMinhaGedolahIkar', 'getMinchaKetana', 'getPlagHaminhaHalachaBrurah', 'getPlagHaminhaYalkutYosef',
	'getPlagHaminhaMaamarMordechi', 'getCandleLighting', 'getShkiya', 'getElevatedSunrise', 'getTzet', 'getTzetHumra',
	'getTzetMelakha', 'getTzetRT', 'getSolarMidnight', 'testSunriseHBWorking', 'getAsiTzet', 'getSofZemanSeuda',
	'getSofZemanMelakha', 'customDawn'];

const args = process.argv.slice(2);
const child = args.find(a => a.startsWith('--child='))?.slice(8);
const only = args.filter(a => !a.startsWith('--'));

if (!child) {
	mkdirSync(OUT, { recursive: true });
	let failed = 0;
	for (const p of PLACES) {
		if (only.length && !only.some(o => p.slug.startsWith(o.toLowerCase()))) continue;
		const r = spawnSync(process.execPath, [fileURLToPath(import.meta.url), `--child=${p.slug}`], { stdio: 'inherit' });
		if (r.status !== 0) failed++;
	}
	process.exit(failed ? 1 : 0);
}

// ── child: one place ──
const place = PLACES.find(p => p.slug === child);
const extra = EXTRA[place.slug];
const keyOf = (/** @type {string} */ url) => createHash('sha1').update(url).digest('hex');

// the clock of the refraction goldens' "first" scenario
const RealDate = Date;
const frozen = /** @type {number} */ (place.clock);
class FrozenDate extends RealDate {
	constructor(...a) { if (a.length === 0) super(frozen); else super(...a); }
	static now() { return frozen; }
}
globalThis.Date = /** @type {any} */ (FrozenDate);
await import('temporal-polyfill/full/global'); // the Hebrew calendar (tekufot)
Temporal.Now.instant = () => Temporal.Instant.fromEpochMilliseconds(frozen);

// network: the recordings only
globalThis.fetch = /** @type {any} */ (async (input) => {
	const url = String(input);
	const file = join(RECORDED, place.slug, keyOf(url) + '.json');
	if (!existsSync(file)) throw new TypeError(`not recorded: ${url.slice(0, 160)}`);
	const { status, headers, body, error } = JSON.parse(readFileSync(file, 'utf8'));
	if (error !== undefined) throw new TypeError(`failed when fetched: ${error}`);
	return new Response(body, { status, headers });
});
await import('fake-indexeddb/auto');
globalThis.requestIdleCallback = undefined;
console.warn = () => { };
console.info = () => { };

const site = (/** @type {string} */ p) => import(pathToFileURL(join(WEBSITE, p)).href);
const KosherZmanim = await site('assets/libraries/kosherZmanim/kosher-zmanim.js');
const { loadRefraction } = await site('assets/js/astro/refraction-data.js');
const { ZemanFunctions, zDTFromFunc } = await site('assets/js/core/ROYZmanim.js');
const { buildZemanimConfig, zemanimSettings, settingSourceFrom } = await site('assets/js/core/zmanimCore.js');

const geo = new KosherZmanim.GeoLocation(place.name, place.lat, place.lon, extra.elevation, extra.tz);
const data = await loadRefraction(place.lat, place.lon, {});
const refraction = { atmosphereProvider: data.provider, horizon: data.horizon, haze: data.haze };
const NONE = { atmosphereProvider: null, horizon: null, haze: null };

/** the horizon set carries base candidates somewhere (the place has a base level) */
const hasBaseCandidates = (/** @type {any} */ h) => !!h?.points?.some((/** @type {any} */ p) =>
	['sunrise', 'sunset'].some(ev => (p[ev] ?? []).some((/** @type {any} */ q) => Array.isArray(q.baseCandidates))));

/**
 * The website's config for a variant: buildZemanimConfig from the stored-settings form, then the maintainers' deviations
 * @param {{ fixedMil: boolean, rtKulah: boolean, elevationChoice: 'userOn'|'userOff'|'unset' }} v
 * @param {any} refr
 */
function configFor(v, refr) {
	const values = { rtKulah: String(v.rtKulah), forceSunSeasonal: String(v.fixedMil) };
	if (v.elevationChoice !== 'unset') values.useElevation = String(v.elevationChoice === 'userOn');
	const { config, inIsrael } = buildZemanimConfig(geo, zemanimSettings(settingSourceFrom(values)), refr);
	config.fixedMil = v.fixedMil; // Amudeh Hora'ah in Israel too, as the app allows
	const baseAvailable = hasBaseCandidates(config.horizon);
	config.baseLevel = v.elevationChoice !== 'userOff';
	config.elevation = v.elevationChoice === 'unset' ? (baseAvailable || inIsrael) : v.elevationChoice === 'userOn';
	return { config, inIsrael, baseAvailable };
}

const ms = (/** @type {any} */ z) => z == null ? null : Number(z.epochNanoseconds) / 1e6;

/** @param {any} zc */
function dumpDay(zc) {
	/** @type {Record<string, any>} */
	const out = {};
	for (const g of GETTERS) {
		try {
			const r = zc[g]();
			const z = r == null ? null : zDTFromFunc(r);
			out[g] = ms(z);
			if (g === 'getNetz') out.netzIsVisual = !!(r && !(r instanceof Temporal.ZonedDateTime));
			if (g === 'getTzetMelakha' && r && !(r instanceof Temporal.ZonedDateTime))
				out.tzetMelakhaInfo = { minutes: r.minutes ?? null, degree: r.degree ?? null, hazeDelayMs: r.hazeDelay ? r.hazeDelay.total('milliseconds') : null };
		} catch (e) {
			out[g] = { error: String(e?.message ?? e) };
		}
	}
	// the Amudeh Hora'ah flyer's two entries (the "PRETTY" path)
	const flyer = [{ minutes: 27, degree: 6.75 }, { minutes: 30, degree: 7.165 }];
	out.getTzetMelakhaFlyer = ms(zDTFromFunc(zc.getTzetMelakha(flyer.map(o => ({ ...o })))));
	out.getTzetMelakhaLenient = ms(zDTFromFunc(zc.getTzetMelakha(flyer.map(o => ({ ...o })), 'LENIENT')));
	out.getTzetMelakhaStringent = ms(zDTFromFunc(zc.getTzetMelakha(flyer.map(o => ({ ...o })), 'STRINGENT')));
	const c = zc.timeRange.current, eq = zc.timeRange.equinox;
	out.range = {
		listedSunrise: ms(c.listedSunrise), listedSunset: ms(c.listedSunset), hoursSunrise: ms(c.sunrise), hoursSunset: ms(c.sunset),
		dawn: ms(c.dawn), nightfall: ms(c.nightfall), tzethakokhavim: ms(c.tzethakokhavim), hatzoth: ms(c.hatzoth), base: c.base,
		seaLevelSunrise: ms(zc.coreZC.getSeaLevelSunrise()), seaLevelSunset: ms(zc.coreZC.getSeaLevelSunset()),
		equinoxNs: Object.fromEntries(Object.entries(eq).map(([k, d]) => [k, d.total('nanoseconds')])),
	};
	const hd = zc.getHazeDelay();
	out.hazeDelayMs = hd ? hd.total('milliseconds') : null;
	out.hazeDelayStatus = zc.getHazeDelayStatus();
	return out;
}

const variants = [
	{ name: 'ohr', fixedMil: true, rtKulah: false, elevationChoice: 'unset', data: true },
	{ name: 'ah', fixedMil: false, rtKulah: true, elevationChoice: 'unset', data: true },
	{ name: 'nodata-ohr', fixedMil: true, rtKulah: false, elevationChoice: 'unset', data: false },
	{ name: 'nodata-ah', fixedMil: false, rtKulah: true, elevationChoice: 'unset', data: false },
];
const inIsraelHere = buildZemanimConfig(geo, zemanimSettings(settingSourceFrom({})), NONE).inIsrael;
if (inIsraelHere) variants.push({ name: 'ohr-off', fixedMil: true, rtKulah: false, elevationChoice: 'userOff', data: true });
else variants.push({ name: 'ah-on', fixedMil: false, rtKulah: true, elevationChoice: 'userOn', data: true });

const out = {
	website: execSync('git rev-parse --short HEAD', { cwd: WEBSITE }).toString().trim(),
	place: place.slug, name: place.name, lat: place.lat, lon: place.lon, elevation: extra.elevation, tz: extra.tz,
	clock: frozen, inIsrael: inIsraelHere, notes: data.notes, hasHorizon: !!data.horizon, hasHaze: !!data.haze,
	variants: /** @type {any[]} */ ([]),
};
const t0 = RealDate.now();
for (const v of variants) {
	const { config, inIsrael, baseAvailable } = configFor(v, v.data ? refraction : NONE);
	const days = {};
	for (const d of v.data ? DAYS : NODATA_DAYS) {
		// a calculator per day, as the calendar page's chainDate() makes them: the equinox hours are found in that
		// day's year (an instance moved with setDate keeps the year it was made in; see the port's notes)
		const zc = new ZemanFunctions(geo, config, Temporal.PlainDate.from(d));
		days[d] = dumpDay(zc);
	}
	out.variants.push({
		name: v.name, elevationChoice: v.elevationChoice, data: v.data, inIsrael, baseAvailable,
		config: {
			elevation: config.elevation, baseLevel: config.baseLevel, fixedMil: config.fixedMil, rtKulah: config.rtKulah,
			candleLighting: config.candleLighting, melakha: config.melakha, humidity: config.humidity,
			seaSurfaceLayer: config.seaSurfaceLayer, hazeTzet: config.hazeTzet, hazeMaxDelayMinutes: config.hazeMaxDelayMinutes,
		},
		days,
	});
}
writeFileSync(join(OUT, `${place.slug}.json`), JSON.stringify(out, null, 1));
console.log(`${place.slug}: ${out.variants.length} variants, base level ${out.variants[0].baseAvailable}, ${((RealDate.now() - t0) / 1000).toFixed(1)} s`);
process.exit(0);
