// Golden fixture for the Netz countdown screen's non-UI parts (ROYZmanimKit/Netz), computed by the website's own code.
//
//   node generate-netz.mjs [website checkout]   (default: $ROYZMANIM_WEBSITE or ~/projects/royzmanimwebsite)
//
// The functions live in page modules that import Cesium (assets/js/horizon-3d/index.js) or fetch (assets/js/astro/
// ground-height.js), so they are cut out of the source text and evaluated on their own: the sky by the Sun's
// depression, the refraction formulas the Sun is drawn with, the standard-air elevation angle, the vantage spot that
// wins an azimuth, and the zoom-14 terrain tile and pixel of a point. Writes netz.json next to this folder.
import { writeFileSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const OUT = join(HERE, '..');
const SITE = process.argv[2] ?? process.env.ROYZMANIM_WEBSITE ?? join(homedir(), 'projects/royzmanimwebsite');
const src = (/** @type {string} */ p) => readFileSync(join(SITE, p), 'utf8');

/** The statement starting at `start`: a function to its closing brace, anything else to its first `;` outside brackets. */
function statementAt(/** @type {string} */ text, /** @type {number} */ start) {
	const isFunction = text.startsWith('function', start);
	let depth = 0, i = start;
	for (; i < text.length; i++) {
		const c = text[i];
		if (c === '{' || c === '[' || c === '(') depth++;
		else if (c === '}' || c === ']' || c === ')') {
			depth--;
			if (isFunction && c === '}' && depth === 0) return text.slice(start, i + 1);
		} else if (c === ';' && depth === 0 && !isFunction) return text.slice(start, i + 1);
	}
	throw new Error(`unterminated: ${text.slice(start, start + 40)}`);
}
function cut(/** @type {string} */ text, /** @type {string} */ head) {
	const at = text.indexOf(head);
	if (at < 0) throw new Error(`not found: ${head}`);
	return statementAt(text, at);
}

const index = src('assets/js/horizon-3d/index.js');
const pieces = [
	'const R_EARTH', 'const K_STANDARD', 'const D2R', 'const SUN_RADIUS = ',
	'function elevationAngle(', 'const refractionTrue', 'const refractionApparent',
	'function entryAt(', 'function entryAtAny(', 'function spotFor(',
	'const SKY_STOPS', 'const hex =', 'const mixHex', 'function skyAt(',
].map(h => cut(index, h));
const web = new Function(`${pieces.join('\n')}
	return { elevationAngle, refractionTrue, refractionApparent, entryAt, entryAtAny, spotFor, skyAt, SUN_RADIUS };`)();

// ground-height.js: the zoom-14 tile and the pixel index of a point
const gh = src('assets/js/astro/ground-height.js');
const from = gh.indexOf('const n = 2 ** ZOOM;');
const to = gh.indexOf('\n', gh.indexOf('const i = ', from));
const groundPixel = new Function('lat', 'lon', `const ZOOM = 14; ${gh.slice(from, to)} return { x, y, i };`);

const vantage = JSON.parse(readFileSync(join(OUT, 'horizon-jerusalem-vantage.json'), 'utf8'));
const point = JSON.parse(readFileSync(join(OUT, 'horizon-jerusalem-point.json'), 'utf8'));

const depressions = [-10, -6, -4.5, -3, 0, 0.7, 1.5, 3, 4.5, 6, 7.25, 9, 10, 12, 13.3, 15, 17, 18, 25];
const alts = [-1, -0.8, -0.5, -0.2, 0, 0.3, 1, 2.5, 5, 15];
const azimuths = [55, 60, 63.3, 66, 70.1, 75, 80.6, 84, 87, 90, 95, 100, 103, 106.6, 111, 114, 117.3, 121, 125, 140];

const out = {
	sunRadius: web.SUN_RADIUS,
	sky: depressions.map(d => ({ depression: d, ...web.skyAt(d) })),
	refraction: alts.map(h => ({ alt: h, true: web.refractionTrue(h), apparent: web.refractionApparent(h) })),
	elevation: [[744.5, 803.8, 1000], [752.1, 811.4, 1920], [9.6, 707.5, 49349], [100, 0, 38000], [0, 1500, 120000]]
		.map(([o, h, d]) => ({ observerM: o, heightM: h, distM: d, deg: web.elevationAngle(o, h, d) })),
	// the vantage spot (index into the set's points) that sees each sunrise azimuth, and the point set's entry there
	spots: azimuths.map(az => ({
		az,
		vantage: vantage.points.indexOf(web.spotFor(vantage, 'sunrise', az)),
		pointEntryAz: web.entryAtAny(point.points[0], az)?.azimuthDeg ?? null,
	})),
	groundPixels: [[31.778, 35.235], [40.7128, -74.006], [-33.8688, 151.2093], [0, 0], [64.1466, -21.9426], [31.2, 35.36], [89, 179.999]]
		.map(([lat, lon]) => ({ lat, lon, ...groundPixel(lat, lon) })),
};
writeFileSync(join(OUT, 'netz.json'), JSON.stringify(out));
console.log('wrote netz.json');
