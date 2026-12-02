// Golden fixtures for ROYZmanimKit's Astro port, computed by the ROYZmanim website's own modules.
//
//   npm install            (once: temporal-polyfill, as the site's tools/permutations use)
//   node generate-astro.mjs [website checkout]   (default: $ROYZMANIM_WEBSITE or ~/projects/royzmanimwebsite)
//   node generate-astro.mjs --fetch               also re-download the two horizon sets from the refraction server
//
// Writes astro-*.json next to this folder (Tests/ROYZmanimKitTests/Fixtures). The horizon sets the tests read are
// horizon-jerusalem-point.json (the Android app's test resource), horizon-jerusalem-vantage.json and
// horizon-telaviv-coast.json (fetched once from https://hanetz.royzmanim.com/selfhost/v1/horizon). NaN is written
// as null. Nothing here depends on today's date: the clock is not read by the modules used.
import 'temporal-polyfill/global';
import { writeFileSync, readFileSync, existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const OUT = join(HERE, '..');
const args = process.argv.slice(2);
const FETCH = args.includes('--fetch');
const SITE = args.find(a => !a.startsWith('--')) ?? process.env.ROYZMANIM_WEBSITE ?? join(homedir(), 'projects/royzmanimwebsite');
const mod = (/** @type {string} */ p) => import(pathToFileURL(join(SITE, p)).href);

const lib = await mod('assets/libraries/kosherZmanim/kosher-zmanim.js');
const spa = await mod('assets/js/astro/royzmanim-spa-corrections.js');
const { default: ROYSPACalculator, monthlyClimate, chainProviders, createAtmosphere, createPathAtmosphere, rayRefraction,
	seaHorizonAltitude, terrainElevation, geometricElevation, sweerHorizon, earthRadiusAtLatitude, standardPressure,
	vapourPressureMb, gravityAtLatitude } = spa;
const { nutation } = await mod('assets/js/astro/nutation.js');
const { deltaT, ut1MinusUtc } = await mod('assets/js/astro/delta-t.js');
const guard = await mod('assets/js/astro/atmosphere-guard.js');
const envelope = await mod('assets/js/astro/climate-envelope.js');
const stars = await mod('assets/js/astro/star-nightfall.js');
const sunsetAir = await mod('assets/js/astro/sunset-air.js');
const { GeoLocation } = lib;

const SERVER = 'https://hanetz.royzmanim.com/selfhost';
const HORIZONS = {
	'horizon-jerusalem-vantage.json': `${SERVER}/v1/horizon?lat=31.778000&lon=35.235000&radius_km=0.3`,
	'horizon-telaviv-coast.json': `${SERVER}/v1/horizon?lat=32.080000&lon=34.768000`,
};
for (const [file, url] of Object.entries(HORIZONS)) {
	if (!FETCH && existsSync(join(OUT, file))) continue;
	const r = await fetch(url);
	if (r.status !== 200) throw new Error(`${url}: HTTP ${r.status} (the server may still be computing it; retry later)`);
	writeFileSync(join(OUT, file), await r.text());
	console.log('fetched', file);
}
const readSet = (/** @type {string} */ f) => JSON.parse(readFileSync(join(OUT, f), 'utf8'));

/** JSON with NaN / Infinity as null (Swift decodes them as nil) */
const write = (/** @type {string} */ name, /** @type {any} */ data) => {
	writeFileSync(join(OUT, name), JSON.stringify(data, (_k, v) => (typeof v === 'number' && !Number.isFinite(v) ? null : v)));
	console.log('wrote', name);
};
const pd = (/** @type {string} */ s) => Temporal.PlainDate.from(s);

// ── Places, dates, air ──
const PLACES = [
	{ name: 'Jerusalem', lat: 31.778, lon: 35.235, elevation: 754, tz: 'Asia/Jerusalem' },
	{ name: 'New York', lat: 40.7128, lon: -74.006, elevation: 10, tz: 'America/New_York' },
	{ name: 'Denver', lat: 39.7392, lon: -104.9903, elevation: 1609, tz: 'America/Denver' },
	{ name: 'Tromso', lat: 69.6492, lon: 18.9553, elevation: 10, tz: 'Europe/Oslo' },
	{ name: 'Reykjavik', lat: 64.1466, lon: -21.9426, elevation: 30, tz: 'Atlantic/Reykjavik' },
	{ name: 'Dead Sea', lat: 31.2, lon: 35.36, elevation: 0, tz: 'Asia/Jerusalem' },
	{ name: 'Sydney', lat: -33.8688, lon: 151.2093, elevation: 40, tz: 'Australia/Sydney' },
	{ name: 'Apia', lat: -13.8333, lon: -171.7667, elevation: 2, tz: 'Pacific/Apia' },
];
const DATES = ['2026-01-15', '2026-03-20', '2026-06-21', '2026-09-23', '2026-12-21', '2027-07-04', '1995-05-10', '2031-11-02'];

/** hydrostatic levels for a temperature profile [h, t], from p0 at the first level */
function levelsOf(/** @type {[number, number][]} */ ht, p0 = 1013, extra = (/** @type {number} */ _i) => ({})) {
	const out = [];
	let p = p0;
	for (let i = 0; i < ht.length; i++) {
		const [h, t] = ht[i];
		if (i > 0) {
			const [h0, t0] = ht[i - 1];
			p = p * Math.exp(-9.80665 * (h - h0) / (287.05 * ((t + t0) / 2 + 273.15)));
		}
		out.push({ h, t, p: Math.round(p * 100) / 100, ...extra(i) });
	}
	return out;
}
// an inversion near the ground, a standard lapse above
const INVERSION = [[2, 4], [25, 6], [50, 8], [100, 9.5], [200, 10], [500, 8], [1000, 5], [1500, 1.5], [3000, -8], [5500, -24], [9000, -47], [12000, -55]];
const WARM = [[2, 30], [50, 28.5], [100, 28], [300, 26.5], [1000, 22], [2000, 15], [3000, 9], [5500, -6], [9000, -30], [12000, -50]];
const pathInversion = [
	{ distanceKm: 0, levels: levelsOf(INVERSION, 1018) },
	{ distanceKm: 40, levels: levelsOf(INVERSION.map(([h, t]) => [h, t + 1.5]), 1016) },
	{ distanceKm: 120, levels: levelsOf(INVERSION.map(([h, t]) => [h, t + 3]), 1014) },
];
const pathWarm = [
	{ distanceKm: 0, levels: levelsOf(WARM, 1008) },
	{ distanceKm: 60, levels: levelsOf(WARM.map(([h, t]) => [h, t - 1]), 1009) },
];
// over water warmer than the air (the sea surface layer's mirage) and with humidity
const pathSea = [
	{ distanceKm: 0, levels: levelsOf(WARM.map(([h, t]) => [h, t - 8]), 1015, i => (i < 4 ? { td: 12 - i } : { rh: 40 })) },
	{ distanceKm: 20, water: true, skinC: 26, levels: levelsOf(WARM.map(([h, t]) => [h, t - 8]), 1015, i => (i < 4 ? { td: 14 - i } : {})) },
	{ distanceKm: 80, water: true, skinC: 25, levels: levelsOf(WARM.map(([h, t]) => [h, t - 7]), 1014) },
];
const NORMALS_JERUSALEM = {
	minC: [6.4, 6.6, 8.6, 11.8, 15, 17.4, 19, 19.2, 18, 15.6, 11.8, 8.2],
	meanC: [9.6, 10.3, 12.9, 16.7, 20.3, 22.5, 23.9, 24.1, 23, 20.6, 15.8, 11.4],
	heightM: 760,
};
/** synthetic air: name -> spec (same object every call, as the site's providers) */
const SPECS = {
	standard: null,
	cold: { temperatureC: -20 },
	hot: { temperatureC: 40, pressureMb: 1000 },
	highPressure: { temperatureC: 10, pressureMb: 1040, heightM: 0 },
	atHeight: { temperatureC: 15, heightM: 800 },
	humid: { temperatureC: 28, dewPointC: 24, heightM: 0 },
	inversion: { path: pathInversion },
	warmPath: { path: pathWarm, key: 'warm-path' },
};
const providerFor = (/** @type {string} */ name) => {
	if (name === 'normals') return monthlyClimate(NORMALS_JERUSALEM);
	const spec = SPECS[/** @type {keyof typeof SPECS} */ (name)];
	return spec ? () => spec : null;
};

function calcFor(/** @type {any} */ geo, /** @type {string} */ air, /** @type {any} */ settings = {}) {
	const c = new ROYSPACalculator();
	c.configureForLocation(geo);
	c.setAtmosphereProvider(providerFor(air));
	if (settings.humidity) c.setHumidity(true);
	if (settings.seaSurfaceLayer) c.setSeaSurfaceLayer(true);
	if (settings.realHeights === false) c.setRefractionAtRealHeights(false);
	if (settings.inversionRamp === false) c.setInversionRamp(false);
	if (settings.terrainImages) c.setTerrainImageSearch(settings.terrainImages);
	if (settings.terrainRays === false) c.setTerrainRayTracing(false);
	return c;
}
const geoOf = (/** @type {any} */ p, elevation = p.elevation) => new GeoLocation(p.name, p.lat, p.lon, elevation, p.tz);

// ── 1. The Sun's place ──
{
	const c = /** @type {any} */ (new ROYSPACalculator());
	const cases = [];
	const jds = [];
	for (let k = 0; k < 60; k++) jds.push(2451545 + k * 397.3 + (k % 7) * 0.1375);       // 2000-2065
	for (let k = 0; k < 24; k++) jds.push(2461041.5 + k * 0.2083333);                     // hours of 2026-01-01..05
	jds.push(2449000.25, 2441000.5, 2470000.75, 2461200.4999, 2461200.5, 2461200.5001);
	for (const jd of jds) {
		const t = (jd - 2451545) / 36525;
		cases.push({
			jd, deltaT: deltaT(jd), ut1MinusUtc: ut1MinusUtc(jd), nutation: nutation(t),
			coords: c.solarCoords(jd), eot: c.equationOfTime(jd),
			topoJerusalem: c.topocentric(jd, 31.778, 35.235, 754), topoTromso: c.topocentric(jd, 69.6492, 18.9553, 10),
		});
	}
	// Delta-T override and off
	const o = /** @type {any} */ (new ROYSPACalculator());
	o.setDeltaTOverride(67);
	const off = /** @type {any} */ (new ROYSPACalculator());
	off.setApplyDeltaT(false);
	const settings = jds.slice(0, 10).map(jd => ({ jd, override67: o.solarCoords(jd), off: off.solarCoords(jd) }));
	// instants (epoch ms) through getSolarElevation / getSolarAzimuth
	const instants = [];
	for (let k = 0; k < 20; k++) {
		const ms = Date.UTC(2026, k % 12, 1 + k, (k * 5) % 24, (k * 17) % 60, (k * 23) % 60) + (k * 137) % 1000;
		const inst = Temporal.Instant.fromEpochMilliseconds(ms);
		const g = new GeoLocation('x', 31.778, 35.235, 754, 'UTC');
		instants.push({ ms, elevation: c.getSolarElevation(inst, g), azimuth: c.getSolarAzimuth(inst, g) });
	}
	write('astro-sun.json', { cases, settings, instants });
}

// ── 2. Primitives ──
{
	const heights = [-420, 0, 1.5, 10, 100, 754, 2000, 8000, 11000, 15000, 25000, 50000, 70000, 85000];
	const atmCases = [
		[15, 1013.25, 0, 0, NaN], [-20, 1030, 0, 0, 60], [35, 1005, 0, 0, 25], [10, 920, 754, 0, 31.778],
		[-60, 700, 3000, 0, 80], [25, 1010, 0, 20, 30], [5, 1000, -400, 6, 31.2], [-45, 1040, 0, 0.1, 70],
	].map(([t, p, h, e, lat]) => {
		const a = createAtmosphere(t, p, h, e, lat);
		const R = earthRadiusAtLatitude(Number.isFinite(lat) ? lat : 45) * 1000;
		return {
			args: [t, p, h, e, Number.isFinite(lat) ? lat : null], T0: a.T0, P0: a.P0,
			nm1: heights.map(z => a.nm1(z)), dndh: heights.map(z => a.dndh(z)),
			refraction: [[0, 0], [0, 0.5], [0, 5], [0, 45], [754, -0.5], [754, 0], [10, -0.05]].map(([ho, aa]) => rayRefraction(a, ho, aa, R)),
			refractionFloor: rayRefraction(a, -380, -0.2, R, 600, -420),
			seaHorizon: [0, 2, 100, 754, 3000].map(ho => seaHorizonAltitude(a, ho, R)),
			terrain: [[754, 900, 15000], [10, 0, 11000], [754, 1100, 60000]].map(([ho, tm, d]) => terrainElevation(a, ho, tm, d, R)),
			R,
		};
	});
	const sweer = [[0, 0], [2, 0], [100, 0], [754, 0], [1609, 0], [300, 754], [3000, 500]].map(([h, g]) => {
		const s = sweerHorizon(h, g, 6371000);
		return { h, g, dipDeg: s.dipDeg, refractionRatio: s.refractionRatio };
	});
	const radius = [0, 10, 31.778, 45, 69.6, 89.9, -33.9].map(lat => ({ lat, r90: earthRadiusAtLatitude(lat), r30: earthRadiusAtLatitude(lat, 30), r0: earthRadiusAtLatitude(lat, 0) }));
	const pressure = [-430, 0, 754, 1609, 5000].map(h => ({ h, p: standardPressure(h) }));
	const vapour = [[20, 10, null], [30, 35, null], [10, null, 60], [5, null, 120], [5, null, null]].map(([t, d, rh]) => ({ t, d, rh, e: vapourPressureMb(t, d, rh) }));
	const gravity = [0, 31.778, 45, 90].map(lat => ({ lat, g: gravityAtLatitude(lat) }));
	// path media
	const paths = [
		{ name: 'inversion', profiles: pathInversion, options: {} },
		{ name: 'inversion-lat', profiles: pathInversion, options: { latitudeDeg: 41.9, surfaceLayer: false } },
		{ name: 'warm', profiles: pathWarm, options: { surfaceLayer: false } },
		{ name: 'sea-layer', profiles: pathSea, options: { surfaceLayer: true } },
		{ name: 'sea-humid', profiles: pathSea, options: { surfaceLayer: true, humidity: true, latitudeDeg: 32 } },
		{ name: 'sea-plain', profiles: pathSea, options: { surfaceLayer: false, humidity: true } },
	].map(({ name, profiles, options }) => {
		const m = createPathAtmosphere(profiles, undefined, options);
		const R = 6371000 + 300;
		return {
			name, profiles, options,
			nm1: [0, 0.3, 1, 2, 10, 60, 400, 2999, 3001, 20000].map(z => m.nm1(z)),
			dndh: [0, 0.3, 1, 2, 10, 60, 400, 2999, 3001, 20000].map(z => m.dndh(z)),
			refraction: [[2, 0.2], [2, 1], [2, 10], [100, -0.2], [400, 0], [2, -0.01], [800, -0.6]].map(([ho, a]) => m.refraction(ho, a, R)),
			seaHorizon: [2, 10, 100, 800].map(ho => m.seaHorizon(ho, R)),
			heightAt: [[2, 0.1, 20000], [100, -0.05, 40000], [800, -0.4, 60000], [2, 0.5, 3000]].map(([ho, a, d]) => m.heightAt(ho, a, R, d)),
			terrain: [[2, 300, 40000], [100, 10, 15000], [800, 1200, 90000], [2, 0, 30000]].map(([ho, tm, d]) => terrainElevation(m, ho, tm, d, R)),
			terrainScan: [[2, 300, 40000], [2, 0, 30000]].map(([ho, tm, d]) => terrainElevation(m, ho, tm, d, R, 0, 'scan')),
			terrainAuto: [[2, 300, 40000], [2, 0, 30000]].map(([ho, tm, d]) => terrainElevation(m, ho, tm, d, R, 0, 'auto')),
			maxCurvature: m.maxCurvature(0, 400),
			trapLimit: [[2, 0], [2, 0.1], [100, -0.1]].map(([ho, a]) => m.trapLimit(ho, a, R)),
			R,
		};
	});
	const geometric = [[754, 900, 15000, 6371000], [0, 0, 11000, 6378000], [-400, 1000, 25000, 6372000]].map(a => geometricElevation(...a));
	write('astro-primitives.json', { heights, atmCases, sweer, radius, pressure, vapour, gravity, paths, geometric });
}

// ── 3. Sunrise / sunset ──
{
	const cases = [];
	const airs = ['standard', 'cold', 'hot', 'highPressure', 'atHeight', 'humid', 'inversion', 'warmPath', 'normals'];
	for (const p of PLACES) {
		for (const air of airs) {
			if (p.name !== 'Jerusalem' && p.name !== 'Denver' && !['standard', 'cold', 'hot', 'inversion'].includes(air)) continue;
			for (const settings of [{}, ...(air === 'humid' || air === 'warmPath' ? [{ humidity: true }] : []), ...(p.name === 'Denver' && air === 'standard' ? [{ realHeights: false }] : [])]) {
				const geo = geoOf(p);
				const calc = calcFor(geo, air, settings);
				for (const date of DATES) {
					const d = pd(date);
					const row = {
						place: p.name, air, settings, date,
						sunriseSea: calc.getUTCSunrise(d, geo, 90, false), sunriseElev: calc.getUTCSunrise(d, geo, 90, true),
						sunsetSea: calc.getUTCSunset(d, geo, 90, false), sunsetElev: calc.getUTCSunset(d, geo, 90, true),
						alos: calc.getUTCSunrise(d, geo, 106.1, false), tzet: calc.getUTCSunset(d, geo, 96, false),
						noon: calc.getUTCNoon(d, geo), midnight: calc.getUTCMidnight(d, geo),
						az90: calc.getTimeAtAzimuth(d, geo, 90),
						sunrises: calc.getSunrises(d, geo), sunsets: calc.getSunsets(d, geo),
					};
					// a raised base (item 13): the horizon elevation on the GeoLocation, the eye at its real height
					if (p.elevation > 100) {
						const g2 = geoOf(p);
						g2.setHorizonElevationAtSunrise(p.elevation * 0.4);
						g2.setHorizonElevationAtSunset(p.elevation * 0.9);
						row.baseSunrise = calc.getUTCSunrise(d, g2, 90, true);
						row.baseSunset = calc.getUTCSunset(d, g2, 90, true);
					}
					cases.push(row);
				}
			}
		}
	}
	// the 'kosherjava' elevation model and a custom refraction
	const kj = [];
	for (const p of PLACES.slice(0, 3)) {
		const geo = geoOf(p);
		const c = new ROYSPACalculator({ elevationModel: 'kosherjava', refractionArcmin: 35 });
		c.configureForLocation(geo);
		for (const date of DATES.slice(0, 4)) {
			const d = pd(date);
			kj.push({ place: p.name, date, sunriseElev: c.getUTCSunrise(d, geo, 90, true), sunsetElev: c.getUTCSunset(d, geo, 90, true) });
		}
	}
	// depressions
	const depression = (() => {
		const c = new ROYSPACalculator();
		c.configureForLocation(geoOf(PLACES[0]));
		return [0, 2, 100, 754, 1609, 3000].map(h => ({ h, std: c.getHorizonDepression(h), dip: c.getObservedDip(h) }));
	})();
	write('astro-riseset.json', { places: PLACES, cases, kosherjava: kj, depression });
}

// ── 4. Visible sunrise / sunset ──
{
	const point = readSet('horizon-jerusalem-point.json');
	const vantage = readSet('horizon-jerusalem-vantage.json');
	const coast = readSet('horizon-telaviv-coast.json');
	const jer = PLACES[0];
	const cases = [];
	const run = (/** @type {string} */ setName, /** @type {any} */ set, /** @type {any} */ p, /** @type {string} */ air, /** @type {string[]} */ dates,
		/** @type {any} */ options = {}, /** @type {any} */ settings = {}) => {
		const geo = geoOf(p);
		const calc = calcFor(geo, air, settings);
		for (const date of dates) {
			const d = pd(date);
			cases.push({
				set: setName, place: p.name, elevation: p.elevation, air, date, options, settings,
				sunrise: calc.getVisibleSunrise(d, geo, set, options), sunset: calc.getVisibleSunset(d, geo, set, options),
			});
		}
	};
	const D4 = ['2026-01-15', '2026-03-20', '2026-06-21', '2026-09-23'];
	run('point', point, jer, 'standard', D4);
	run('point', point, jer, 'normals', D4);
	run('point', point, jer, 'normals', ['2026-12-21', '2026-01-15'], { inversionCorrection: true });
	run('point', point, jer, 'normals', ['2026-12-21'], { inversionCorrection: true }, { inversionRamp: false });
	run('point', point, jer, 'standard', ['2026-03-20'], { limb: 'top' });
	run('point', point, jer, 'standard', ['2026-03-20'], { limb: 'full' });
	run('point', point, jer, 'standard', ['2026-03-20'], { limb: 'bottom', stepSeconds: 5, limbPoints: 12 });
	run('point', point, jer, 'inversion', ['2026-01-15', '2026-06-21'], { inversionCorrection: true });
	run('point', point, jer, 'cold', ['2026-01-15']);
	run('point', point, jer, 'standard', ['2026-03-20'], {}, { terrainRays: false });
	run('vantage', vantage, jer, 'standard', ['2026-03-20', '2026-12-21']);
	run('vantage', vantage, jer, 'normals', ['2026-06-21']);
	const tlv = { name: 'Tel Aviv', lat: 32.08, lon: 34.768, elevation: 10, tz: 'Asia/Jerusalem' };
	run('coast', coast, tlv, 'standard', D4);
	run('coast', coast, tlv, 'warmPath', ['2026-06-21']);
	run('coast', coast, tlv, 'inversion', ['2026-01-15']);
	// a plain profile: the Dead Sea shore below sea level (observerHeightM), DEM points and measured angles
	const deadSea = PLACES[5];
	const profile = [];
	for (let az = 50; az <= 130; az += 0.5) profile.push({ azimuthDeg: az, distanceKm: 18 + 4 * Math.sin(az * 0.1), heightM: 950 + 120 * Math.cos(az * 0.07), floorM: -415 });
	for (let az = 230; az <= 310; az += 0.5) profile.push({ azimuthDeg: az, distanceKm: 6 + Math.cos(az * 0.2), heightM: 200 + 80 * Math.sin(az * 0.05) });
	const observed = [];
	for (let az = 40; az <= 140; az += 1) observed.push({ azimuthDeg: az, elevationDeg: 0.4 + 0.3 * Math.sin(az * 0.15) });
	for (let az = 220; az <= 320; az += 1) observed.push({ azimuthDeg: az, elevationDeg: 0.1 + 0.2 * Math.cos(az * 0.1) });
	const plain = [];
	for (const [air, opts] of [['standard', { observerHeightM: -400 }], ['normals', { observerHeightM: -400, inversionCorrection: true }], ['standard', {}]]) {
		const geo = geoOf(deadSea);
		const calc = calcFor(geo, air);
		for (const date of ['2026-03-20', '2026-12-21']) {
			const d = pd(date);
			plain.push({ profile: 'deadsea', air, date, options: opts, sunrise: calc.getVisibleSunrise(d, geo, profile, opts), sunset: calc.getVisibleSunset(d, geo, profile, opts),
				thresholds: date === '2026-03-20' && air === 'standard' ? calc.getHorizonThresholds(d, geo, profile, 'sunrise', { heightM: opts.observerHeightM }) : null });
		}
	}
	{
		const geo = geoOf(jer);
		const calc = calcFor(geo, 'standard');
		for (const date of ['2026-03-20', '2026-06-21']) {
			const d = pd(date);
			plain.push({ profile: 'observed', air: 'standard', date, options: {}, sunrise: calc.getVisibleSunrise(d, geo, observed), sunset: calc.getVisibleSunset(d, geo, observed),
				thresholds: calc.getHorizonThresholds(d, geo, observed, 'sunset') });
		}
	}
	// the getVisibleEvents list of the vantage set
	const events = (() => {
		const geo = geoOf(jer);
		const calc = calcFor(geo, 'standard');
		return calc.getVisibleEvents(pd('2026-03-20'), geo, vantage, 'sunrise', {});
	})();
	// thresholds and the refraction view for the point set
	const view = (() => {
		const geo = geoOf(jer);
		const out = [];
		for (const air of ['standard', 'normals', 'inversion']) {
			const calc = calcFor(geo, air);
			const d = pd('2026-03-20');
			const r = calc.getRefractionFor(d, geo, 'sunrise');
			out.push({
				air, apparentOf: [-1, -0.5, 0, 0.3, 2, 7].map(t => r.apparentOf(t)), trueOf: [-0.6, -0.2, 0, 0.5, 3, 8].map(a => r.trueOf(a)),
				elevationOf: [[900, 15000], [700, 2000], [1100, 60000]].map(([h, dm]) => r.elevationOf(h, dm)),
				thresholds: calc.getHorizonThresholds(d, geo, point.points[0].sunrise, 'sunrise', { heightM: point.points[0].height, groundM: point.points[0].ground }),
			});
		}
		return out;
	})();
	write('astro-visible.json', { cases, plain, deadSeaProfile: profile, observedProfile: observed, events, view, tlv });
}

// ── 5. Base level ──
{
	const vantage = readSet('horizon-jerusalem-vantage.json');
	const coast = readSet('horizon-telaviv-coast.json');
	const jer = PLACES[0];
	const tlv = { name: 'Tel Aviv', lat: 32.08, lon: 34.768, elevation: 10, tz: 'Asia/Jerusalem' };
	const fromSet = [];
	const DATES5 = ['2026-01-15', '2026-03-20', '2026-06-21', '2026-09-23'];
	for (const [setName, set, p, elevations] of [['vantage', vantage, jer, [754, 800, 0]], ['coast', coast, tlv, [10, 60]]]) {
		for (const air of ['standard', 'normals', 'inversion']) {
			for (const elevation of elevations) {
				const geo = geoOf(p, elevation);
				const calc = calcFor(geo, air);
				for (const date of DATES5) {
					const d = pd(date);
					for (const event of ['sunrise', 'sunset']) {
						const s = event === 'sunrise' ? calc.getSunrises(d, geo).seaLevel : calc.getSunsets(d, geo).seaLevel;
						const az = calc.getSolarAzimuth(Temporal.Instant.fromEpochMilliseconds(Math.round(s)), geo);
						const b = calc.getBaseLevelFromSet(d, geo, set, event, az);
						const row = { set: setName, place: p.name, elevation, air, date, event, seaLevelMs: s, azimuth: az, base: b };
						if (b) {
							// what ROYZmanim.baseLevelDay then computes: the elevated time with the eye and the base given
							const lift = Math.max(0, -Math.min(b.eyeM, b.baseM));
							const g = new GeoLocation(p.name, p.lat, p.lon, b.eyeM + lift, p.tz);
							g.setHorizonElevationAtSunrise(Math.min(b.baseM, b.eyeM) + lift);
							g.setHorizonElevationAtSunset(Math.min(b.baseM, b.eyeM) + lift);
							row.listedUtc = event === 'sunrise' ? calc.getUTCSunrise(d, g, 90, true) : calc.getUTCSunset(d, g, 90, true);
						}
						fromSet.push(row);
					}
				}
			}
		}
	}
	// getBaseLevel on synthetic candidates, including an eye below sea level
	const direct = [];
	const cands = [[[2, 600], [5, 560], [9, 540], [14, 520], [30, 480], [60, 300]], [[1, 0], [3, 0], [8, 0], [20, 0]], [[3, 900], [10, 1000]], [[4, -380], [9, -395], [20, -405]]];
	for (const [i, c] of cands.entries()) {
		for (const [air, eye, ground] of [['standard', 754, 752], ['normals', 754, 752], ['inversion', 120, 118], ['standard', -390, -392]]) {
			const p = PLACES[0];
			const geo = geoOf(p, Math.max(0, eye));
			const calc = calcFor(geo, air);
			direct.push({ candidates: i, air, eye, ground, base: calc.getBaseLevel(pd('2026-03-20'), geo, c, 'sunrise', { heightM: eye, groundM: ground }) });
		}
	}
	write('astro-baselevel.json', { fromSet, candidates: cands, direct });
}

// ── 6. Haze and star nightfall ──
{
	const delays = [];
	for (const [lat, lon, elevationM] of [[31.778, 35.235, 754], [40.7128, -74.006, 10], [55.75, 37.62, 150]]) {
		for (const date of ['2026-03-20', '2026-06-21', '2026-12-21']) {
			for (const [aod, aodRef, blpCdM2] of [[0.1, 0.1, null], [0.4, 0.15, null], [0.05, 0.2, 0.002], [1.2, 0.2, 0.01], [0.25, 0.12, 0.0005], [3, 0.2, 0.05]]) {
				const d = pd(date);
				delays.push({ lat, lon, elevationM, date, aod, aodRef, blpCdM2, delay: stars.hazeDelay(d, lat, lon, { aod, aodRef, blpCdM2, elevationM }) });
			}
		}
	}
	const nightfall = [];
	for (const [lat, lon] of [[31.778, 35.235], [40.7128, -74.006], [64.1466, -21.9426]]) {
		for (const date of ['2026-03-20', '2026-06-21']) {
			for (const opts of [{ aod: 0.1 }, { aod: 0.3, blpCdM2: 0.001, stars: 'small' }, { aod: 0.2, skyAod: 0.1, marginMag: 0.5, elevationM: 800 }, { aod: 0.15, together: true, nearDeg: 15 }]) {
				nightfall.push({ lat, lon, date, options: opts, result: stars.starNightfall(pd(date), lat, lon, opts) });
			}
		}
	}
	const misc = {
		defaultAod: [0, 500, 1500, 3000].map(h => stars.defaultAod(h)),
		twilight: [[0, 0, -6], [10, 30, -9], [45, 100, -12], [80, 170, -3], [90, 0, -15], [5, 5, 2], [100, 190, -20]].map(a => stars.twilightLuminance(...a)),
		sunAltAz: [Date.UTC(2026, 2, 20, 16), Date.UTC(2026, 5, 21, 3, 30), Date.UTC(2026, 11, 21, 15, 12, 7)].map(ms => ({ ms, v: stars.sunAltAz(ms, 31.778, 35.235) })),
		evening: [-0.833, -7.165, -18].map(h => stars.eveningSunAt({ year: 2026, month: 3, day: 20 }, 31.778, 35.235, h)),
		morning: [-0.833, -16.1].map(h => stars.morningSunAt({ year: 2026, month: 3, day: 20 }, 31.778, 35.235, h)),
		starsAt: stars.starsAt(Date.UTC(2026, 2, 20, 17), 31.778, 35.235, { aod: 0.2 }).slice(0, 12),
	};
	// hazeOn over a synthetic year of hourly AOD (normals) and a forecast
	const t0 = Date.UTC(2025, 0, 1) / 1000, n = 366 * 24 + 48;
	const aod = Array.from({ length: n }, (_, i) => {
		if (i % 997 === 5) return null;                                  // gaps
		return Math.round((0.18 + 0.08 * Math.sin(2 * Math.PI * i / (24 * 365)) + 0.03 * Math.sin(2 * Math.PI * i / 24) + 0.02 * Math.sin(i * 0.37)) * 1e4) / 1e4;
	});
	const ft0 = Date.UTC(2026, 2, 18) / 1000;
	const faod = Array.from({ length: 24 * 6 }, (_, i) => Math.round((0.3 + 0.1 * Math.sin(i / 7)) * 1e4) / 1e4);
	const haze = {
		normals: { lat: 31.778, lon: 35.235, t0, step: 3600, aod },
		forecast: { lat: 31.778, lon: 35.235, t0: ft0, step: 3600, aod: faod },
		blpCdM2: 0.003, forecastFetchedAt: ft0 * 1000, normalsRange: ['2025-01-01', '2026-01-02'], source: 'cams', aodScale: 1.12,
	};
	const hazeOn = [];
	for (const date of ['2026-03-18', '2026-03-20', '2026-03-23', '2026-06-21', '2026-11-05']) {
		for (const moment of [{ depressionDeg: 7.165, rising: false }, { depressionDeg: 16.1, rising: true }, { depressionDeg: 4.65, rising: false }]) {
			hazeOn.push({ date, moment, result: stars.hazeOn(haze, pd(date), moment) });
		}
	}
	const hazeGefs = { ...haze, forecastSource: 'gefs', aodScale: 20 };
	hazeOn.push({ date: '2026-03-20', moment: { depressionDeg: 7.165, rising: false }, gefs: true, result: stars.hazeOn(hazeGefs, pd('2026-03-20'), { depressionDeg: 7.165, rising: false }) });
	const seriesAt = [ft0 * 1000 - 1, ft0 * 1000, ft0 * 1000 + 1800 * 1000, ft0 * 1000 + 100.25 * 3600000].map(ms => ({ ms, v: stars.hazeSeriesAt(haze.forecast, ms) }));
	write('astro-haze.json', { delays, nightfall, misc, haze, hazeOn, seriesAt });
}

// ── 7. Guard, envelope, providers, sunset air ──
{
	const surface = [
		{ temperatureC: 15 }, { temperatureC: -96 }, { temperatureC: 61 }, { temperatureC: 288 }, { temperatureC: 20, pressureMb: 1013, heightM: 0 },
		{ temperatureC: 20, pressureMb: 850, heightM: 0 }, { temperatureC: 10, pressureMb: 920, heightM: 760 }, { temperatureC: 10, pressureMb: 200 },
		{ temperatureC: 10, pressureMb: 300 }, { temperatureC: 10, heightM: 9500 }, { temperatureC: 10, dewPointC: 11 }, { temperatureC: 10, dewPointC: 10.4 },
		{ temperatureC: 10, relativeHumidity: 106 }, { temperatureC: 10, relativeHumidity: 100 }, { temperatureC: 10, pressureMb: -5 },
	];
	const badLevels = (/** @type {(l: any[]) => void} */ f) => { const l = levelsOf(INVERSION, 1018); f(l); return [{ distanceKm: 0, levels: l }]; };
	const paths = [
		pathInversion, pathWarm, pathSea, [],
		badLevels(l => { l[3].p = l[2].p + 1; }), badLevels(l => { l[4].h = l[3].h; }), badLevels(l => { l[0].t = 70; }),
		badLevels(l => { l[5].t = l[4].t - 40; }), badLevels(l => { l[2].p = l[2].p * 0.9; }), badLevels(l => { l[1].td = l[1].t + 2; }),
		badLevels(l => { l.length = 1; }), [{ distanceKm: 1200, levels: levelsOf(INVERSION) }], [{ distanceKm: 3, skinC: 80, water: true, levels: levelsOf(INVERSION) }],
	];
	const specs = [...surface, ...paths.map(p => ({ path: p }))].map(spec => ({ spec, problem: guard.specProblem(spec) }));
	const point = readSet('horizon-jerusalem-point.json');
	const coast = readSet('horizon-telaviv-coast.json');
	const far = JSON.parse(JSON.stringify(point)); far.points[0].lat += 0.1;
	const steep = JSON.parse(JSON.stringify(point)); steep.points[0].sunrise[3].heightM = 4000; steep.points[0].sunrise[3].distanceKm = 1.0;
	const inArea = { ...JSON.parse(JSON.stringify(point)), area: { id: 'x', name: 'Area', bbox: [31.7, 35.1, 31.85, 35.3] } };
	const outArea = { ...JSON.parse(JSON.stringify(point)), area: { id: 'y', name: 'Elsewhere', bbox: [32.7, 35.1, 32.85, 35.3] } };
	const horizons = [['point', point, 31.778, 35.235], ['coast', coast, 32.08, 34.768], ['far', far, 31.778, 35.235], ['steep', steep, 31.778, 35.235],
		['inArea', inArea, 31.778, 35.235], ['outArea', outArea, 31.778, 35.235], ['wrongPlace', point, 32.08, 34.768]]
		.map(([name, set, lat, lon]) => ({ name, problem: guard.horizonProblem(set, lat, lon) }));
	// the envelope check: anomalies with a normal, then with a loaded envelope
	const env = { cell: { south: 30, west: 35, res: 5 }, seaLevelC: { min: [2, 3, 5, 9, 13, 17, 19, 19, 17, 13, 8, 4], max: [20, 22, 27, 32, 36, 39, 40, 40, 38, 34, 28, 22] }, lapseKPerM: 0.0065 };
	const anomaliesNormal = [[{ temperatureC: 10 }, 12], [{ temperatureC: 60 }, 12], [{ temperatureC: -40 }, 8], [{ path: pathWarm }, -20]]
		.map(([spec, normal]) => ({ spec, normal, problem: guard.anomalyProblem(spec, { month: 3 }, new GeoLocation('x', 31.778, 35.235, 754, 'UTC'), normal) }));
	envelope.setClimateEnvelope(env);
	const anomaliesEnvelope = [[{ temperatureC: 10 }, 3], [{ temperatureC: -45, heightM: 0 }, 1], [{ temperatureC: 50 }, 7], [{ temperatureC: 75, heightM: 0 }, 7], [{ path: pathInversion }, 1], [{ temperatureC: -35, heightM: 3000 }, 1]]
		.map(([spec, month]) => ({ spec, month, problem: guard.anomalyProblem(spec, { month }, new GeoLocation('x', 31.778, 35.235, 754, 'UTC')) }));
	const envelopeAt = [[31.778, 35.235, 1, 0], [31.778, 35.235, 7, 754], [33, 39.9, 12, 100], [10, 10, 5, 0]].map(([lat, lon, m, h]) => ({ args: [lat, lon, m, h], range: envelope.envelopeAt(lat, lon, m, h) }));
	const cells = [[31.778, 35.235], [-89.9, -180], [89.99, 179.99], [0, 0], [-0.1, -0.1], [45, 190]].map(([lat, lon]) => ({ lat, lon, id: envelope.envelopeCellId(lat, lon) }));
	const series = [
		{ kind: 'temperature', values: [10, 11, 12, 30, 12.5, 13, 14] },
		{ kind: 'temperature', values: [10, 11, 99, 12, 13, 25, 25.5, 26] },
		{ kind: 'pressure', values: [1012, 1011, 1025, 1011.5, 1011, 200, 1010] },
		{ kind: 'dew', values: [5, 6, -130, 7, 8] },
	].map(({ kind, values }) => {
		const s = values.map((value, i) => ({ start: i * 3600, end: (i + 1) * 3600, value }));
		return { kind, values, kept: guard.cleanSeries(s, kind).map((/** @type {any} */ x) => x.value) };
	});
	const aods = [-0.1, 0, 0.3, 10, 10.5, NaN].map(v => ({ v, ok: guard.plausibleAod(v) }));
	const ground = [{ temperatureC: 12, heightM: 300 }, { path: pathWarm }, { path: [{ distanceKm: 30, levels: [{ h: 50, t: 3, p: 1000 }] }, { distanceKm: 10, levels: [{ h: 20, t: 4, p: 1002 }] }] }]
		.map(spec => ({ spec, t: guard.groundTemperature(spec), h: guard.groundHeight(spec, new GeoLocation('x', 31.778, 35.235, 754, 'UTC')) }));
	// providers
	const mc = monthlyClimate({ ...NORMALS_JERUSALEM, pressureMb: 925, sunriseDewC: [2, 2, 3, 5, 8, 11, 14, 15, 13, 10, 6, 3], sunsetDewC: [4, 4, 5, 6, 9, 12, 15, 16, 14, 11, 7, 5] });
	const monthly = ['2026-01-01', '2026-01-15', '2026-02-28', '2026-07-16', '2026-12-31', '2028-02-29', '2028-12-31'].flatMap(date =>
		['sunrise', 'sunset'].map(event => ({ date, event, spec: mc(pd(date), event) })));
	const geoJ = new GeoLocation('x', 31.778, 35.235, 754, 'Asia/Jerusalem');
	const bad = () => ({ temperatureC: 400 });
	const anomalous = () => ({ temperatureC: 58, source: 'forecast' });
	const nothing = () => null;
	const chains = [
		['forecast first', chainProviders(() => ({ temperatureC: 14, source: 'forecast' }), monthlyClimate(NORMALS_JERUSALEM))],
		['bad then normals', chainProviders(bad, monthlyClimate(NORMALS_JERUSALEM))],
		['anomalous then normals', chainProviders(nothing, anomalous, monthlyClimate(NORMALS_JERUSALEM))],
		['anomalous with envelope', chainProviders(anomalous)],
		['path then normals', chainProviders(() => ({ path: pathInversion }), monthlyClimate(NORMALS_JERUSALEM))],
		['all bad', chainProviders(bad, nothing)],
	].map(([name, p]) => ({ name, sunrise: p(pd('2026-03-20'), 'sunrise', geoJ), sunset: p(pd('2026-07-20'), 'sunset', geoJ) }));
	// sunset air
	const column = { distanceKm: 0, levels: levelsOf([[2, 18], [10, 19], [40, 21], [80, 22], [150, 22.5], [215, 22], [400, 20], [1000, 15]], 1012) };
	const shallow = { distanceKm: 5, levels: levelsOf([[2, 18], [50, 19], [150, 19]], 1012) };
	const sunsetAirCases = ['gfs', 'hrrr', 'gem', 'icon', 'none'].flatMap(model => [column, shallow, { ...column, water: true }].map((prof, i) => ({ model, i, profile: prof, out: sunsetAir.correctSunsetColumn(prof, model) })));
	write('astro-guard.json', { specs, horizons, envelope: env, anomaliesNormal, anomaliesEnvelope, envelopeAt, cells, series, aods, ground, monthly, chains, sunsetAir: sunsetAirCases, normals: NORMALS_JERUSALEM });
}
console.log('done');
