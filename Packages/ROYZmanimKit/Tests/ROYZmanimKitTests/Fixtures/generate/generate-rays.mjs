// Reference values from the website's solver for rays a duct holds, the three-second rule of the visible sunrise, its fallback to
// average air, and vantage points left out (CALCULATION-INVARIANTS.md). Made-up air only: the website's _tests/refraction/duct-air.mjs.
//   node generate-rays.mjs [website checkout]   (default: $ROYZMANIM_WEBSITE or ~/projects/royzmanimwebsite)
import 'temporal-polyfill/global';
import { writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SITE = process.argv[2] ?? process.env.ROYZMANIM_WEBSITE ?? join(homedir(), 'projects/royzmanimwebsite');
const mod = (/** @type {string} */ p) => import(pathToFileURL(join(SITE, p)).href);
const { EARTH_M, module, ductPath, flat, date, place } = await mod('_tests/refraction/duct-air.mjs');
const { low, weight, sunriseRule } = await mod('assets/js/astro/sunrise-rule.js');
const { default: ROYSPACalculator, chainProviders, monthlyClimate, createPathAtmosphere } = module;
const num = (/** @type {number} */ v) => Number.isFinite(v) ? v : null;
const medium = (/** @type {any} */ path) => createPathAtmosphere(path, undefined, { surfaceLayer: false, latitudeDeg: 45 });

// ── rays ──
/** @type {any[]} */
const rays = [];
const ray = (/** @type {string} */ air, /** @type {any} */ path, /** @type {number[][]} */ asked) => {
	const m = medium(path);
	rays.push({ air, path, rays: asked.map(([eye, deg]) => ({ eye, deg, refraction: num(m.refraction(eye, deg, EARTH_M)) })) });
};
for (const rise of [0, 1, 2.7, 3, 5])
	ray(`duct ${rise}`, ductPath(rise), [[1.8, 0], [1.999, 0], [2, 0], [2.001, 0], [1.999, .043], [1.999, .0442], [1.999, .1215], [1.999, .1235], [40, -.1], [40, .02],
		[300, -.4], [1.8, .5], [2, 5], [1.8, 40], [3500, 88], [1.8, 89.95]]);
ray('duct that ends', [...ductPath(3, [0, 10, 25]), ...ductPath(-1, [50, 100, 400])], [[1.8, 0], [1.8, .03], [2, .03]]);
const m3 = medium(ductPath(3));
const along = [10, 50, 400].map(km => ({ km, height: m3.heightAt(2, 0, EARTH_M, km * 1000) }));

// ── visible times ──
const averages = { minC: Array(12).fill(-3), meanC: Array(12).fill(2) };
const calculator = (/** @type {any} */ provider) => { const c = new ROYSPACalculator(); c.configureForLocation(place(0)); c.setAtmosphereProvider(provider); return c; };
const forecast = (/** @type {number} */ rise) => () => ({ key: 'duct' + rise, path: ductPath(rise) });
/** @type {any[]} */
const plain = [];
const seen = (/** @type {number} */ rise, /** @type {number} */ angle, /** @type {any} */ options, /** @type {boolean} */ monthly = false) => {
	const c = calculator(monthly ? chainProviders(forecast(rise), monthlyClimate(averages)) : forecast(rise)), eye = options.observerHeightM ?? 1.8, geo = place(eye);
	plain.push({
		rise, angle, eye, monthly, options,
		sunrise: num(c.getVisibleSunrise(date, geo, flat(angle), options)),
		sharp: num(c.getVisibleSunrise(date, geo, flat(angle), { ...options, averageIfHeld: false })),
		average: num(c.getAverageSunrise(date, geo, flat(angle), options)),
		sunset: num(c.getVisibleSunset(date, geo, flat(angle, 215), options)),
	});
};
for (const rise of [0, 1, 2.4, 2.7, 2.98, 3.1, 5]) for (const angle of [0, .2]) seen(rise, angle, {});
for (const limb of ['full', 'top', 'bottom']) seen(3, 0, { limb });
for (const monthly of [false, true]) seen(3, 0, { inversionCorrection: true }, monthly);
for (const eye of [10, 50, 200, 500]) for (const angle of [-.15, 0, .5]) seen(2.7, angle, { observerHeightM: eye, eyeAboveGroundM: eye });
seen(2.7, -.15, { observerHeightM: 40 });

/** a ridge all round the sunrise, close enough together for a horizon set */
const ridge = (/** @type {number} */ elevationDeg) => Array.from({ length: 200 }, (_, i) => ({ azimuthDeg: 100 + i / 5, elevationDeg }));
const setOf = (/** @type {number} */ height, /** @type {number[]} */ elevations) => ({ mode: 'vantage', fullHorizons: true, points: elevations.map((e, i) => ({ lat: 45 + i / 1000, lon: 12, ground: 0, height, sunrise: ridge(e), sunset: [] })) });
const sets = [];
for (const [height, elevations] of [[1.8, [0, 0]], [1.8, [0, .2]], [50, [0, .2]]]) for (const rise of [1, 2.7, 3]) {
	const c = calculator(chainProviders(forecast(rise), monthlyClimate(averages))), set = setOf(/** @type {number} */ (height), /** @type {number[]} */ (elevations));
	sets.push({ height, elevations, rise, sunrise: num(c.getVisibleSunrise(date, place(1.8), set, { inversionCorrection: true })) });
}

// ── vantage points left out (the website's vantage-skip.test.mjs, the whole Sun too) ──
let seed = 1;
const random = () => (seed = seed * 48271 % 2147483647) / 2147483647;
const points = Array.from({ length: 8 }, () => {
	const ground = 5 + 60 * random(), lift = 60 * random();
	const horizon = (/** @type {number} */ from) => Array.from({ length: 350 }, (_, i) => {
		const distanceKm = 1.5 + 25 * random();
		return { azimuthDeg: from + i / 5, distanceKm, heightM: ground + lift + 40 * random(), floorM: 0, ...(i % 5 ? {} : { alternates: [[distanceKm + 20, ground + lift + 90 * random()]] }) };
	});
	return { lat: 40.79 + .02 * random(), lon: -73.71 + .02 * random(), ground, height: ground + 1.8, sunrise: horizon(55), sunset: horizon(235) };
});
const column = (/** @type {number} */ distanceKm, /** @type {number[]} */ temps) => ({ distanceKm, levels: [2, 25, 50, 100, 200, 500, 1000, 3000, 9000].map((h, i) => ({ h, t: temps[i], p: 1016 * Math.exp(-h / 8200) })) });
const airs = {
	standard: null,
	inversion: [column(0, [4, 6, 8, 9.5, 10, 8, 5, -8, -47]), column(60, [6, 8, 10, 11, 11.5, 9.5, 6, -7, -46])],
	hot: [column(0, [34, 32, 31, 30, 29, 26, 21, 5, -35]), column(60, [36, 33, 31.5, 30.5, 29, 26, 21, 5, -35])],
};
const { GeoLocation } = await mod('assets/libraries/kosherZmanim/kosher-zmanim.js');
const york = new GeoLocation('test', 40.8, -73.7, 0, 'America/New_York'), set = { mode: 'vantage', fullHorizons: true, points };
const vantage = [];
for (const [air, path] of Object.entries(airs)) for (const day of ['2027-01-15', '2027-06-21']) for (const limb of ['any', 'full']) {
	const c = new ROYSPACalculator();
	c.configureForLocation(york);
	c.setAtmosphereProvider(path ? () => ({ key: air, path }) : null);
	const d = Temporal.PlainDate.from(day), options = { inversionCorrection: true, limb };
	vantage.push({ air, day, limb, sunrise: num(c.getVisibleSunrise(d, york, set, options)), sharp: num(c.getVisibleSunrise(d, york, set, { ...options, averageIfHeld: false })),
		sunset: num(c.getVisibleSunset(d, york, set, options)) });
}

// ── the rule itself: what it asks for, and what it makes of the answers ──
const wet = ductPath(2.7);
wet[1].water = true;
for (const c of wet) c.levels = c.levels.map((/** @type {any} */ l, /** @type {number} */ i) => ({ ...l, rh: 60 + 3 * i }));
const rule = [];
for (const [name, path, high, script] of /** @type {[string, any, boolean, any[]][]} */ ([
	['ground', wet, false, [1000, 4000, null, 7000, 6500, 2000, 2500, 9000, 9100, 3000]],
	['raised', wet, true, [1000, 1500, 4000, null, 7000, 6500, 2000, 2500, 9000, 9100, 3000]],
	['held', ductPath(3), false, [null]], ['calm', ductPath(0), true, [1000]],
	['short', ductPath(3).map((/** @type {any} */ c) => ({ ...c, levels: c.levels.slice(0, 4) })), false, [1000, 4000, null, 7000]],
])) for (const [eye, angle] of high ? [[40, 0], [23.99999, 0], [24.00001, 0], [90, -.15], [2500, 0], [3, 0]] : [[1.8, 0]]) {
	const g = sunriseRule({ path, key: 'k' }, high), asked = [];
	let s = g.next(), n = 0;
	while (!s.done) {
		const ms = script[Math.min(n++, script.length - 1)], q = /** @type {any} */ (s.value);
		asked.push(q.average ? 'average' : q.spec ? { key: q.spec.key, columns: q.spec.path.map((/** @type {any} */ c) => c.levels) } : 'forecast');
		s = g.next(q.average ? { ms: 5000, eye, angle } : { ms: ms ?? NaN, held: ms === null, eye, angle });
	}
	// (all the columns of the first few, the count of levels after that)
	rule.push({ name, path, high, script, eye, angle, asked: asked.map((q, i) => typeof q === 'string' || i < 5 ? q : { key: q.key, counts: q.columns.map((/** @type {any} */ c) => c.length) }), answer: num(s.value) });
}
const heights = [1.8, 10, 50, 200, 500].flatMap(eye => [-.15, 0, .5].map(angle => ({ eye, angle, low: low(eye, angle) })));
const weights = [1.8, 2, 16, 30, 45, 100, 125, 200, 400, 1000, 2000, 3000].map(m => ({ m, weight: weight(m) }));

writeFileSync(join(HERE, '..', 'astro-rays.json'), JSON.stringify({ earthM: EARTH_M, averages, rays, along, plain, sets, points, airs, vantage, rule, heights, weights }) + '\n');
console.log('astro-rays.json', rays.length, plain.length, sets.length, vantage.length, rule.length);
