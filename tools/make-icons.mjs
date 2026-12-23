// Turns the Lucide icons the app uses into Swift. Run it after adding one to the list:
//   node tools/make-icons.mjs path/to/node_modules/lucide-react
import fs from 'node:fs';
const ICONS = { move: 'move-3d', rotate: 'rotate-3d', scale: 'scaling', layFlat: 'arrow-down-to-line', undo: 'undo-2', redo: 'redo-2', open: 'folder-open', add: 'plus', trash: 'trash-2', copy: 'copy', center: 'crosshair',
    arrange: 'layout-grid', linked: 'link-2', unlinked: 'link-2-off', reset: 'rotate-ccw', turn: 'rotate-cw', close: 'x', sun: 'sun', moon: 'moon', auto: 'monitor', ai: 'sparkles', printer: 'printer', box: 'box', warning: 'triangle-alert', check: 'check',
    left: 'chevron-left', right: 'chevron-right', mirror: 'flip-horizontal-2', stop: 'octagon-x', models: 'boxes', clipboard: 'clipboard-copy', play: 'play', info: 'info',
    layers: 'layers', layer: 'layers-2', walls: 'square', infill: 'grid-3x3', supports: 'columns-3', adhesion: 'panel-bottom', material: 'droplet', heat: 'thermometer', fan: 'fan', speed: 'gauge', travel: 'route', fit: 'ruler', special: 'wand-sparkles', accel: 'activity',
    sidebar: 'panel-left', search: 'search', save: 'save', export: 'download', external: 'external-link', time: 'clock', weight: 'weight', cost: 'coins', down: 'chevron-down', eye: 'eye', eyeOff: 'eye-off', slice: 'slice', edit: 'pencil', more: 'ellipsis', checks: 'list-checks', strong: 'dumbbell', fast: 'zap', looks: 'gem', balanced: 'scale', block: 'shield-off', pause: 'circle-pause', filament: 'palette', merge: 'combine', split: 'ungroup', replace: 'replace', simplify: 'triangle', recent: 'history', ranges: 'fold-vertical' };
const root = process.argv[2];
const r = v => String(+v.toFixed(3));

/** an arc as curves (the method from the SVG specification, appendix B.2.4) */
function arc(x1, y1, rx, ry, turn, large, sweep, x2, y2) {
    if (!rx || !ry) return [['L', x2, y2]];
    const p = turn * Math.PI / 180, c = Math.cos(p), s = Math.sin(p), dx = (x1 - x2) / 2, dy = (y1 - y2) / 2;
    const a = c * dx + s * dy, b = -s * dx + c * dy;
    rx = Math.abs(rx); ry = Math.abs(ry);
    const l = a * a / rx / rx + b * b / ry / ry;
    if (l > 1) { rx *= Math.sqrt(l); ry *= Math.sqrt(l); }
    const k = (large === sweep ? -1 : 1) * Math.sqrt(Math.max(0, (rx * rx * ry * ry - rx * rx * b * b - ry * ry * a * a) / (rx * rx * b * b + ry * ry * a * a)));
    const u = k * rx * b / ry, v = -k * ry * a / rx, cx = c * u - s * v + (x1 + x2) / 2, cy = s * u + c * v + (y1 + y2) / 2;
    const from = Math.atan2((b - v) / ry, (a - u) / rx);
    let by = Math.atan2((-b - v) / ry, (-a - u) / rx) - from;
    if (!sweep && by > 0) by -= 2 * Math.PI; else if (sweep && by < 0) by += 2 * Math.PI;
    const n = Math.ceil(Math.abs(by) / (Math.PI / 2) - 1e-9), d = by / n, t = 4 / 3 * Math.tan(d / 4), out = [];
    const at = (px, py) => [c * rx * px - s * ry * py + cx, s * rx * px + c * ry * py + cy];
    for (let i = 0; i < n; i++) {
        const e = from + i * d, f = e + d;
        out.push(['C', ...at(Math.cos(e) - t * Math.sin(e), Math.sin(e) + t * Math.cos(e)), ...at(Math.cos(f) + t * Math.sin(f), Math.sin(f) - t * Math.cos(f)), ...at(Math.cos(f), Math.sin(f))]);
    }
    return out;
}

/** any path as M, L, C and Z with absolute numbers */
function simple(d) {
    const out = []; let x = 0, y = 0, sx = 0, sy = 0, px = 0, py = 0, last = '';
    for (const [, cmd, rest] of d.matchAll(/([a-zA-Z])([^a-zA-Z]*)/g)) {
        const A = cmd.toUpperCase(), rel = cmd !== A, size = { M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, A: 7, Z: 0 }[A], n = [];
        if (size === undefined) throw new Error(`no ${cmd}`);
        // the two flags of an arc may be glued to the next number
        let s = rest.trim();
        while (s) { const m = (A === 'A' && [3, 4].includes(n.length % 7) ? /^[\s,]*([01])/ : /^[\s,]*([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)/i).exec(s); if (!m) break; n.push(+m[1]); s = s.slice(m[0].length); }
        if (A === 'Z') { out.push(['Z']); x = sx; y = sy; continue; }
        for (let i = 0; i < n.length; i += size) {
            const v = n.slice(i, i + size), X = j => v[j] + (rel ? x : 0), Y = j => v[j] + (rel ? y : 0);
            if (A === 'M') { const c = i ? 'L' : 'M', a = X(0), b = Y(1); out.push([c, a, b]); x = a; y = b; if (!i) { sx = x; sy = y; } }
            else if (A === 'L') { const a = X(0), b = Y(1); out.push(['L', a, b]); x = a; y = b; }
            else if (A === 'H') { x = X(0); out.push(['L', x, y]); } else if (A === 'V') { y = Y(0); out.push(['L', x, y]); }
            else if (A === 'C' || A === 'S') {
                const o = A === 'C' ? 2 : 0, c1 = A === 'C' ? [X(0), Y(1)] : 'CS'.includes(last) && last ? [2 * x - px, 2 * y - py] : [x, y];
                const c2 = [X(o), Y(o + 1)], e = [X(o + 2), Y(o + 3)];
                out.push(['C', ...c1, ...c2, ...e]); [px, py] = c2; [x, y] = e;
            } else if (A === 'Q') { const q = [X(0), Y(1)], e = [X(2), Y(3)]; out.push(['C', x + 2 / 3 * (q[0] - x), y + 2 / 3 * (q[1] - y), e[0] + 2 / 3 * (q[0] - e[0]), e[1] + 2 / 3 * (q[1] - e[1]), ...e]); [x, y] = e; }
            else { const e = [X(5), Y(6)]; out.push(...arc(x, y, v[0], v[1], v[2], v[3], v[4], ...e)); [x, y] = e; }
            last = A;
        }
    }
    return out.map(([c, ...n]) => c + n.map(r).join(' ')).join('');
}
const shape = (tag, a) => {
    const n = k => +(a[k] ?? 0);
    if (tag === 'path') return a.d;
    if (tag === 'line') return `M${n('x1')} ${n('y1')}L${n('x2')} ${n('y2')}`;
    if (tag === 'circle') return `M${n('cx') - n('r')} ${n('cy')}a${n('r')} ${n('r')} 0 1 0 ${2 * n('r')} 0a${n('r')} ${n('r')} 0 1 0 ${-2 * n('r')} 0z`;
    if (tag === 'rect') { const q = n('rx') || n('ry'), w = n('width'), h = n('height'), c = (x, y) => `a${q} ${q} 0 0 1 ${x} ${y}`;
        return `M${n('x') + q} ${n('y')}h${w - 2 * q}${c(q, q)}v${h - 2 * q}${c(-q, q)}h${2 * q - w}${c(-q, -q)}v${2 * q - h}${c(q, -q)}z`; }
    if (tag === 'polyline' || tag === 'polygon') return 'M' + a.points + (tag === 'polygon' ? 'z' : '');
    throw new Error(tag);
};

let swift = `// Made by tools/make-icons.mjs from Lucide ${JSON.parse(fs.readFileSync(`${root}/package.json`)).version} (lucide.dev), ISC License, © Lucide Contributors. Don't edit.

enum Icon: String, CaseIterable {
`;
for (const [name, file] of Object.entries(ICONS)) {
    const read = f => fs.readFileSync(`${root}/dist/esm/icons/${f}.mjs`, 'utf8');
    let text = read(file);
    const alias = /from '\.\/(.*)\.mjs'/.exec(text)?.[1];                  // renamed icons point to the new name
    if (alias) text = read(alias);
    const parts = new Function(`return (${/__iconData = (\{[\s\S]*?\n\});/.exec(text)[1]})`)().node;
    swift += `    case ${name} = "${parts.map(([t, a]) => simple(shape(t, a))).join('')}"\n`;
}
fs.writeFileSync(new URL('../app/Sources/Strata/Design/Icons.swift', import.meta.url), swift + '}\n');
console.log(`${Object.keys(ICONS).length} icons`);
