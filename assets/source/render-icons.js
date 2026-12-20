#!/usr/bin/env node
/**
 * Renders the app icon and splash artwork from the SVG drawn below into assets/.
 *
 * The artwork: a map pin holding a car, with a breadcrumb trail of fading dots leading
 * to it (the trip that ended at the parking spot). Brand colour is systemIndigo.
 *
 * Needs @resvg/resvg-js, which is not a project dependency:
 *   npm i --no-save @resvg/resvg-js@2 && node assets/source/render-icons.js
 */
const fs = require('fs');
const path = require('path');

let Resvg;
try {
  ({ Resvg } = require('@resvg/resvg-js'));
} catch {
  console.error('Missing @resvg/resvg-js. Run: npm i --no-save @resvg/resvg-js@2');
  process.exit(1);
}

const OUT = path.join(__dirname, '..');

/** Drawn around (488, 567); artwork() centres and scales the group. */

/** Breadcrumb dots, oldest (faintest) first. */
const TRAIL = [
  [205, 560, 18, 0.35],
  [222, 668, 20, 0.47],
  [268, 765, 22, 0.6],
  [345, 840, 24, 0.75],
  [445, 878, 26, 0.9],
];

const PIN = 'M600 790 C540 700 410 580 410 420 A190 190 0 1 1 790 420 C790 580 660 700 600 790 Z';

/** Front view of a car, centred in the pin head. */
function car(body, cutout) {
  return `
  <path d="M512 405 L540 336 Q546 322 562 322 L638 322 Q654 322 660 336 L688 405 Z" fill="${body}"/>
  <path d="M540 398 L559 350 Q562 342 571 342 L629 342 Q638 342 641 350 L660 398 Z" fill="${cutout}"/>
  <rect x="488" y="395" width="224" height="82" rx="30" fill="${body}"/>
  <rect x="502" y="460" width="46" height="44" rx="12" fill="${body}"/>
  <rect x="652" y="460" width="46" height="44" rx="12" fill="${body}"/>
  <circle cx="530" cy="434" r="17" fill="${cutout}"/>
  <circle cx="670" cy="434" r="17" fill="${cutout}"/>
  <rect x="574" y="427" width="52" height="15" rx="7.5" fill="${cutout}"/>`;
}

/**
 * @param {object} o
 * @param {string|null} o.bg       background fill, or null for transparent
 * @param {string} o.pin           pin colour
 * @param {string} o.carBody       car colour (drawn on the pin)
 * @param {string} o.carCutout     windows/lights; usually the pin colour
 * @param {string} o.trail         dot colour
 * @param {boolean} o.shadow       soft shadow under the pin tip
 */
function artwork(o) {
  const defs = o.bg === 'gradient'
    ? `<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
         <stop offset="0" stop-color="#7472F2"/><stop offset="1" stop-color="#3E3CB5"/>
       </linearGradient></defs>`
    : '';
  const bg = o.bg === 'gradient'
    ? '<rect width="1024" height="1024" fill="url(#bg)"/>'
    : o.bg ? `<rect width="1024" height="1024" fill="${o.bg}"/>` : '';
  const dots = TRAIL.map(([x, y, r, a]) => `<circle cx="${x}" cy="${y}" r="${r}" fill="${o.trail}" fill-opacity="${a}"/>`).join('');
  const shadow = o.shadow ? '<ellipse cx="600" cy="800" rx="62" ry="14" fill="#000" fill-opacity="0.18"/>' : '';
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  ${defs}${bg}
  <g transform="translate(512 512) scale(1.05) translate(-488 -567)">
  ${dots}${shadow}
  <path d="${PIN}" fill="${o.pin}"/>
  ${car(o.carBody, o.carCutout)}
  </g>
</svg>`;
}

const INDIGO = '#5856D6';
const INDIGO_DARK = '#5E5CE6'; // systemIndigo in dark mode

const variants = {
  // App Store / home screen icon: opaque, iOS applies the rounded mask.
  'icon.png': artwork({ bg: 'gradient', pin: '#FFFFFF', carBody: INDIGO, carCutout: '#FFFFFF', trail: '#FFFFFF', shadow: true }),
  // iOS 18 dark icon: transparent, the system draws the dark backdrop.
  'icon-dark.png': artwork({ bg: null, pin: INDIGO_DARK, carBody: '#FFFFFF', carCutout: INDIGO_DARK, trail: INDIGO_DARK, shadow: false }),
  // iOS 18 tinted icon: grayscale, the system applies the user's tint.
  'icon-tinted.png': artwork({ bg: null, pin: '#FFFFFF', carBody: '#000000', carCutout: '#FFFFFF', trail: '#FFFFFF', shadow: false }),
  // Launch screen, light and dark backgrounds come from app.json.
  'splash-icon.png': artwork({ bg: null, pin: INDIGO, carBody: '#FFFFFF', carCutout: INDIGO, trail: INDIGO, shadow: false }),
  'splash-icon-dark.png': artwork({ bg: null, pin: INDIGO_DARK, carBody: '#FFFFFF', carCutout: INDIGO_DARK, trail: INDIGO_DARK, shadow: false }),
};

for (const [file, svg] of Object.entries(variants)) {
  const png = new Resvg(svg, { fitTo: { mode: 'width', value: 1024 } }).render().asPng();
  fs.writeFileSync(path.join(OUT, file), png);
  console.log('wrote assets/' + file);
}
