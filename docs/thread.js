// The thread from the app's welcome screen (OnboardingUI.swift ThreadsView), ported.
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
const smooth = (x) => { const v = clamp(x); return v * v * v * (v * (v * 6 - 15) + 10); };
const easeInOut = (x) => { const v = clamp(x); return v < 0.5 ? 4 * v * v * v : 1 - Math.pow(-2 * v + 2, 3) / 2; };
const SAMPLES = 3200, AMP = 1.7; // AMP: the app's loop sizes are for an 820 pt window; this is 1080p
function road(q, pull, w, h) {
  const base = [[270, -60], [172, 36], [86, 130], [18, 250], [48, 380], [210, 520], [520, 600], [w + 70, h - 60]];
  const a = -q * Math.PI / 2, c = Math.cos(a), s = Math.sin(a), k = 1 - 0.22 * pull;
  return base.map(([px, py], i) => {
    // the app's points are in an 820x640 window; the last one is already in window units
    const nx = i === 7 ? (w + 70) / w : px / 820, ny = i === 7 ? (h - 60) / h : py / 640;
    const x = (nx - 0.5) * k, y = (ny - 0.5) * k;
    return [(x * c - y * s + 0.5) * w, (x * s + y * c + 0.5) * h];
  });
}
function evenly(pts, samples) {
  const dense = [];
  for (let i = 0; i < pts.length - 1; i++) {
    const p0 = pts[Math.max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[Math.min(i + 2, pts.length - 1)];
    for (let k = 0; k < 120; k++) {
      const t = k / 120, t2 = t * t, t3 = t2 * t;
      const f = (a, b, c, d) => 0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3);
      dense.push([f(p0[0], p1[0], p2[0], p3[0]), f(p0[1], p1[1], p2[1], p3[1])]);
    }
  }
  dense.push(pts[pts.length - 1]);
  const len = [0];
  for (let i = 1; i < dense.length; i++) len.push(len[i - 1] + Math.hypot(dense[i][0] - dense[i - 1][0], dense[i][1] - dense[i - 1][1]));
  const total = len[len.length - 1], out = [];
  let j = 1;
  for (let k = 0; k < samples; k++) {
    const want = total * k / (samples - 1);
    while (j < dense.length - 1 && len[j] < want) j++;
    const span = Math.max(len[j] - len[j - 1], 1e-4), f = (want - len[j - 1]) / span;
    out.push([dense[j - 1][0] + (dense[j][0] - dense[j - 1][0]) * f, dense[j - 1][1] + (dense[j][1] - dense[j - 1][1]) * f]);
  }
  return out;
}
// Points of the thread, y-up in a w x h box (flip when drawing).
function threadPoints(q, { sway = 0, spin = 0, pull = 0, flow = 0, w = 1920, h = 1080 } = {}) {
  const ctl = road(q, pull, w, h), rd = evenly(ctl, SAMPLES), n = rd.length;
  const nearest = (p) => { let best = 0, d = 1e18; for (let i = 0; i < n; i++) { const e = Math.hypot(rd[i][0] - p[0], rd[i][1] - p[1]); if (e < d) { d = e; best = i; } } return best; };
  const dir = (i) => { const a = rd[Math.max(i - 6, 0)], b = rd[Math.min(i + 6, n - 1)]; const l = Math.max(Math.hypot(b[0] - a[0], b[1] - a[1]), 1e-4); return [(b[0] - a[0]) / l, (b[1] - a[1]) / l]; };
  const i0 = nearest(ctl[1]), i1 = nearest(ctl[3]);
  let turned = [], sum = 0; const span = Math.max(1, i1 - i0);
  for (let k = 0; k <= span; k++) {
    const u = k / span, ramp = smooth(u / 0.12) * smooth((1 - u) / 0.12), dip = 1 - 0.4 * Math.exp(-(((u - 0.5) / 0.2) ** 2));
    sum += ramp * dip; turned.push(sum);
  }
  if (sum > 0) turned = turned.map((v) => v / sum);
  const even = (i) => (i <= i0 ? 0 : i >= i1 ? 1 : turned[i - i0]);
  const base = 1.15, tilt = -Math.PI / 6 - q * Math.PI / 2, tc = Math.cos(tilt), ts = Math.sin(tilt);
  const along = (d) => { const x = d[0] * tc + d[1] * ts, y = -d[0] * ts + d[1] * tc; return Math.atan2(-x / base, y * base); };
  const a0 = along(dir(i0)); let a1 = along(dir(i1));
  while (a1 < a0 + 2 * Math.PI * 3.2) a1 += 2 * Math.PI;
  const out = new Array(n);
  for (let i = 0; i < n; i++) {
    const r = rd[i], u = (i - i0) / Math.max(1, i1 - i0), uu = clamp(u);
    const a = a0 + (a1 - a0) * even(i) + spin;
    const loopy = smooth(u * 3) * (1 - smooth((u - 0.66) * 3));
    const radius = AMP * 56 * (1 + loopy * (0.32 * Math.sin(uu * 9 + 1) + 0.14 * Math.sin(uu * 23)));
    const stretch = base + loopy * 0.2 * Math.sin(uu * 7.3);
    const ex = radius * stretch * Math.cos(a), ey = radius / stretch * Math.sin(a);
    const calm = 1 - smooth(u * 4) * (1 - smooth((u - 0.75) * 4));
    const wave = AMP * (13 + 4 * sway) * Math.sin(i / SAMPLES * 2 * Math.PI * 8.3 + sway * 1.3 - flow) * calm; // flow: the wave runs along the thread
    const d = dir(i);
    out[i] = [r[0] + ex * tc - ey * ts + AMP * 14 * Math.sin(uu * 3.1) * loopy - d[1] * wave,
              r[1] + ex * ts + ey * tc + AMP * 24 * Math.sin(uu * 3.7 + 2) * loopy + d[0] * wave];
  }
  return out;
}

