// Draws the app icon (no dependencies): two manga pages and a "continue" arrow.
import { deflateSync } from 'node:zlib';
import { mkdirSync, writeFileSync } from 'node:fs';
const cream = [255, 250, 244];
const variants = {
  AppIcon: { a: [255, 94, 98], b: [92, 37, 141], page: cream, ink: [44, 18, 66] },
  AppIconInk: { a: [58, 58, 62], b: [10, 10, 12], page: [255, 255, 255], ink: [14, 14, 16] },
  AppIconOcean: { a: [62, 198, 224], b: [22, 52, 140], page: [246, 252, 255], ink: [12, 34, 84] },
  AppIconMatcha: { a: [176, 206, 98], b: [24, 88, 68], page: [252, 253, 242], ink: [16, 54, 42] },
};
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const mix = (p, q, t) => p.map((v, i) => v + (q[i] - v) * t);
function box(x, y, cx, cy, hw, hh, r, deg) {
  const t = (deg * Math.PI) / 180, c = Math.cos(t), s = Math.sin(t);
  const dx = x - cx, dy = y - cy;
  const px = Math.abs(dx * c + dy * s) - hw + r, py = Math.abs(-dx * s + dy * c) - hh + r;
  return Math.hypot(Math.max(px, 0), Math.max(py, 0)) + Math.min(Math.max(px, py), 0) - r;
}
function segment(x, y, ax, ay, bx, by, w) {
  const h = clamp(((x - ax) * (bx - ax) + (y - ay) * (by - ay)) / ((bx - ax) ** 2 + (by - ay) ** 2));
  return Math.hypot(x - ax - h * (bx - ax), y - ay - h * (by - ay)) - w;
}
const cov = (d) => clamp(0.5 - d);
function crc(buf) {
  let c = ~0;
  for (const v of buf) { c ^= v; for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xedb88320 & -(c & 1)); }
  return ~c >>> 0;
}
function chunk(type, data) {
  const out = Buffer.alloc(12 + data.length);
  out.writeUInt32BE(data.length, 0); out.write(type, 4, 'latin1'); data.copy(out, 8);
  out.writeUInt32BE(crc(out.subarray(4, 8 + data.length)), 8 + data.length);
  return out;
}
const SIZE = 1024;
function render(v, S) {
  const raw = Buffer.alloc((S * 3 + 1) * S);
  for (let py = 0; py < S; py++) for (let px = 0; px < S; px++) {
    const x = (px * SIZE) / S, y = (py * SIZE) / S;
    let col = mix(v.a, v.b, clamp((x * 0.45 + y) / (SIZE * 1.35)));
    // Halftone dots fading in toward the bottom-left corner.
    const g = 44, ox = (Math.floor(y / g) % 2) * g / 2;
    const gx = ((x + ox) % g) - g / 2, gy = (y % g) - g / 2;
    const fade = clamp((y - x * 0.6) / SIZE);
    col = mix(col, [255, 255, 255], cov(Math.hypot(gx, gy) - 17 * fade) * 0.16);
    col = mix(col, v.ink, cov((box(x, y, 540, 548, 236, 312, 44, 9)) / 26) * 0.28);
    col = mix(col, mix(v.page, v.a, 0.38), cov(box(x, y, 566, 500, 232, 308, 44, 9)));
    col = mix(col, v.page, cov(box(x, y, 474, 520, 232, 308, 44, -5)));
    const arrow = Math.min(
      segment(x, y, 352, 528, 588, 508, 27), segment(x, y, 588, 508, 500, 420, 27), segment(x, y, 588, 508, 516, 608, 27));
    col = mix(col, v.ink, cov(arrow));
    const o = py * (S * 3 + 1) + 1 + px * 3;
    raw[o] = col[0]; raw[o + 1] = col[1]; raw[o + 2] = col[2];
  }
  const head = Buffer.alloc(13); head.writeUInt32BE(S, 0); head.writeUInt32BE(S, 4); head[8] = 8; head[9] = 2;
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0))]);
}
const info = { author: 'xcode', version: 1 };
const assets = 'App/Resources/Assets.xcassets';
for (const [name, v] of Object.entries(variants)) {
  const save = (dir, png, images) => {
    mkdirSync(`${assets}/${dir}`, { recursive: true });
    writeFileSync(`${assets}/${dir}/icon.png`, png);
    writeFileSync(`${assets}/${dir}/Contents.json`, JSON.stringify({ images, info }, null, 2));
  };
  save(`${name}.appiconset`, render(v, SIZE), [{ filename: 'icon.png', idiom: 'universal', platform: 'ios', size: '1024x1024' }]);
  save(`${name}Preview.imageset`, render(v, 264), [{ filename: 'icon.png', idiom: 'universal', scale: '3x' }]);
}
