"use strict";
// The tiled mosaic (UN-084, CFG-1206) as pure geometry — no DOM, no state. The DEV pasted Jetpack's "Tiled Mosaic" spec and
// asked for it on the widgets: full-width rows, each 2–4 asymmetric clusters side by side — a single hero (the row's
// height), a vertical stack of 2–3 (R = 1/Σ(1/r)), or a nested split (a stack with one slot a side-by-side pair,
// R_pair = r_a + r_b); clusters accumulate until the row's Σ R reaches 1.8–3.2 (1.1–1.8 under 500 px); H = W / R_total;
// exact integer pixels for every child, the rounding remainder on the last one; never the same cluster pattern on
// consecutive rows; ratios clamped to 0.45–2.5 (the widget clips inside, never distorts).
//
// Height versus width: Jetpack packs rows for a page that scrolls; a desk does not. The rows here are chosen so that
// their natural heights (W / R_total each) add up to the desk's height as closely as possible — a search over the row
// partitions and cluster patterns, scored by how far each row is from H / n_rows plus the Jetpack range and the
// no-repeat rule as penalties — and then scaled by the one remaining factor (reported as `scale`) so they fill the
// height exactly. On an ultrawide desk one row must be able to hold the whole desk, so the range's upper bound grows
// to W / H there. "Cap or merge the last row" falls out of the same search: a straggler either joins the row before it
// or forms a short row that the height fit keeps from blowing up. Loaded as a classic script (global `Mosaic`) and
// required by node for tests/mosaic.test.mjs.
//
// Size caps (CFG-1221, the DEV Q-MOSAIC-ENT: "it makes no sense to blow up content above the order of magnitude of the largest
// icons in the typical widgets. so to the benefit of central content, a cap should exist"): pack(items, W, H, caps) takes
// per-widget maximum cell sizes { w, h } in px. With caps the chat is the elastic centre: every other widget keeps its own
// shape at its row's height (no common squeeze), a capped one at most its cap — a capped slot of a stack gives its height
// to its stack partners, a width cap narrows the cluster — and the hero takes all the width its row leaves; the search
// prefers patterns where caps can hold (a cap that cannot hold, or a neighbour pulled out of shape, costs). Only when the
// chat's row cannot take the desk's height does the common scale come back. Without caps the as-built path runs unchanged.
const Mosaic = (() => {
  const RATIO = [0.45, 2.5];
  // the DEV, Q-073T-MOSAICSHAPE; a website widget (CFG-1230) starts landscape, 4 : 3, as a browser window is; a Drop area (CFG-1273)
  // a little wider than tall: its chips flow in rows
  // a pane (a chat tab dragged out, CFG-1373) a chat's shape
  const KIND_RATIO = { people: 0.7, chat: 0.7, next: 0.7, projects: 1, topics: 1, board: 1.8, month: 1.8, stage: 1.8, web: 1.33, drop: 1.2, pane: 0.7,
    lab: 1.33 };   // a lab's brain and wiring (CFG-1313): pictures, shaped like a website
  const TYPES = { H: 1, S2: 2, S3: 3, N3a: 3, N3b: 3 };   // hero; stack of 2, of 3; nested: a pair above a single, a single above a pair
  const CLUSTERS = [2, 4], ROW_ITEMS = 9, MIN_HANDLE = 60, HANDLE = 12;
  // weights of the search: the height fit first (a stretched desk is the worst outcome), then the no-repeat rule, then
  // the Jetpack range and small cells, then a nudge away from rows made only of heroes; with caps: a cap that cannot hold
  // (per log of the excess), a widget a neighbour's cap squashes below its shape (it loses room) or stretches above it
  const PEN = { fit: 3.0, range: 1.5, repeat: 2.0, heroes: 0.15, small: 0.5, over: 4.0, squash: 3.0, warp: 1.0 };
  const num = (v) => (typeof v === "number" && Number.isFinite(v) ? v : NaN);
  const sum = (xs) => xs.reduce((a, b) => a + b, 0);
  const clampRatio = (r) => { const x = num(r); return Number.isNaN(x) ? 1 : Math.min(RATIO[1], Math.max(RATIO[0], x)); };
  const kindRatio = (key) => KIND_RATIO[key] ?? 1;
  const rowRange = (W, H) => (W < 500 ? [1.1, 1.8] : [1.8, Math.max(3.2, W / H)]);
  const vertical = (edge) => edge === "left" || edge === "right";
  const inv = (xs) => 1 / xs.reduce((n, r) => n + 1 / r, 0);

  // the DEV (Q-084-ORDER, "Chat in the middle"): the chat is the hero of the middle row, the others in today's order around it
  function initialOrder(cols) {
    return [...(cols.left || []), ...(cols.center || []).filter((k) => k !== "chat"), "chat", ...(cols.right || [])];
  }

  function slots(type, its) {   // a cluster's slots, top to bottom; a slot of two is a side-by-side pair
    if (type === "N3a") return [[its[0], its[1]], [its[2]]];
    if (type === "N3b") return [[its[0]], [its[1], its[2]]];
    return its.map((it) => [it]);
  }
  const slotRatio = (slot) => slot.reduce((n, it) => n + it.ratio, 0);
  const clusterRatio = (type, sl) => (type === "H" ? sl[0][0].ratio : inv(sl.map(slotRatio)));

  // The desk's columns (CFG-1373, UN-138; the DEV: "there should be a parent container around project, people and entertainment in
  // my mixed desktop"): groups = [{ id, rows: [[key, …], …] }] the desktop keeps. A group's members always form ONE cluster,
  // stacked in its rows (a row of two side by side), and the packer places it as a whole; widgets in no group are clustered
  // freely as before. A group's shape carries the name of the free cluster of that shape (H, S2, S3, N3a, N3b), so a group made
  // from the packer's own cluster costs exactly what that cluster cost and the pack does not move a pixel; other shapes are
  // "G" + their row sizes. pack() reports every cluster as a column: its group's id (null while free), its box, its slots.
  const SHAPES = { 1: "H", 11: "S2", 111: "S3", 21: "N3a", 12: "N3b" };
  const FREE = Object.fromEntries(Object.keys(TYPES).map((t) => [t, { t, size: TYPES[t] }]));
  function grouped(items, groups) {   // the items with every group's present members together, in its rows' order, at its first member's place
    const at = new Map();
    (groups || []).forEach((g, gi) => (g.rows || []).forEach((r, ri) => r.forEach((k, ci) => { if (!at.has(k)) at.set(k, { gi, ri, ci }); })));
    const by = new Map(items.map((it) => [it.key, it])), done = new Set(), out = [];
    for (const it of items) {
      if (done.has(it.key)) continue;
      const a = at.get(it.key);
      if (!a) { out.push(it); done.add(it.key); continue; }
      const g = groups[a.gi], rows = g.rows.map((r) => r.filter((k) => by.has(k) && at.get(k).gi === a.gi && !done.has(k))).filter((r) => r.length);
      const members = rows.flat().map((k) => by.get(k)), shape = rows.map((r) => r.length).join("");
      let n = 0;
      const idx = rows.map((r) => r.map(() => n++));
      const part = { t: SHAPES[shape] || "G" + shape, size: members.length, rows: idx, gid: g.id };
      members.forEach((m, j) => { out.push(j === 0 ? { ...m, grp: part, g: a.gi } : { ...m, g: a.gi }); done.add(m.key); });
    }
    return out;
  }

  function option(items, i, j, parts) {   // one way to fill a row with items i..j-1
    let k = i;
    const clusters = parts.map((p) => { const its = items.slice(k, k + p.size); k += its.length;
      const sl = p.rows ? p.rows.map((r) => r.map((x) => its[x])) : slots(p.t, its);
      return { type: p.t, its, sl, gid: p.gid ?? null, R: clusterRatio(p.t, sl), slotR: sl.map(slotRatio) }; });
    const types = parts.map((p) => p.t);
    return { types, sig: types.join(","), n: j - i, R: clusters.reduce((s, c) => s + c.R, 0), clusters };
  }
  const fits = (items, j, t) => items.slice(j, j + TYPES[t]).every((x) => x.g == null) &&
    (t === "H" || items.slice(j, j + TYPES[t]).every((x) => !x.hero));   // a hero is always alone; a group's members only in it
  // every row that can start at item i: 2–4 clusters, at most ROW_ITEMS items, R not hopeless; relaxed (a group the strict
  // rules cannot place): 1–4 clusters, any number of items, any R (the costs still rank them)
  function rowOptions(items, i, [lo, hi], relaxed) {
    const out = [], n = items.length, minC = relaxed ? 1 : CLUSTERS[0], most = relaxed ? Infinity : ROW_ITEMS;
    const walk = (j, parts) => {
      if (parts.length >= minC) { const o = option(items, i, j, parts); if (relaxed || (o.R > lo * 0.5 && o.R < hi * 1.6)) out.push(o); }
      if (parts.length === CLUSTERS[1] || j >= n || j - i >= most) return;
      const g = items[j].grp;
      if (g) { const k = j + g.size; if (k <= n && k - i <= most) walk(k, [...parts, g]); return; }
      for (const t in TYPES) { const k = j + TYPES[t]; if (k <= n && k - i <= most && fits(items, j, t)) walk(k, [...parts, FREE[t]]); }
    };
    walk(i, []);
    return out;
  }

  // how far this row is from the desk's share, plus the rules as penalties; Rfit: the ratio the row fills the desk with
  // (its own, or with caps the chat's row's, which fits any height up to where the chat is just its own shape)
  function rowCost(o, W, H, Ht, [lo, hi], prev, Rfit = o.R) {
    const h = W / Rfit, minW = Math.min(160, W / 6), minH = Math.min(100, H / 8);
    let c = PEN.fit * Math.abs(Math.log(h / Ht));
    if (o.R < lo) c += PEN.range * Math.log(lo / o.R); else if (o.R > hi) c += PEN.range * Math.log(o.R / hi);
    if (o.sig === prev) c += PEN.repeat;   // never the same pattern on consecutive rows
    if (o.types.every((t) => t === "H")) c += PEN.heroes;   // asymmetry over a plain row of heroes
    c += PEN.small * o.clusters.filter((cl) => cl.type !== "H" && (cl.R * h < minW || cl.slotR.some((s) => (cl.R * h) / s < minH))).length;
    return c;
  }

  // the row partition and cluster types whose natural heights fill the desk best; with groups the strict rules may find none
  // (a column of ten, a desk of two columns): then the relaxed ones, a row of one cluster and any number of items allowed
  const planAny = (items, W, H, range, cost) => plan(items, W, H, range, cost) || plan(items, W, H, range, cost, true);
  function plan(items, W, H, range, cost = rowCost, relaxed = false) {
    const n = items.length, opts = Array.from({ length: n }, (_, i) => rowOptions(items, i, range, relaxed));
    const sigs = new Map();
    const sid = (s) => { if (!sigs.has(s)) sigs.set(s, sigs.size + 1); return sigs.get(s); };
    let best = null;
    const per = relaxed ? 1 : 2;
    for (let rows = relaxed ? 1 : Math.max(1, Math.ceil(n / ROW_ITEMS)); rows <= Math.ceil(n / per); rows++) {
      const Ht = H / rows, memo = new Map();
      const go = (i, left, prev) => {   // the least cost for items i.. in `left` rows, after a row with pattern `prev`
        if (i === n) return left === 0 ? { cost: 0, rows: [] } : null;
        if (left === 0 || n - i < per * left) return null;   // every row needs two items (relaxed: one)
        const key = (i * 64 + left) * 4096 + sid(prev);
        if (memo.has(key)) return memo.get(key);
        let b = null;
        for (const o of opts[i]) {
          const rest = go(i + o.n, left - 1, o.sig);
          if (!rest) continue;
          const c = cost(o, W, H, Ht, range, prev) + rest.cost;
          if (!b || c < b.cost) b = { cost: c, rows: [o, ...rest.rows] };
        }
        memo.set(key, b);
        return b;
      };
      const r = go(0, rows, "");
      if (r && (!best || r.cost < best.cost)) best = r;
    }
    return best;
  }

  function cumulative(parts, total) {   // integer spans proportional to parts: edges rounded, the last takes the remainder
    const sum = parts.reduce((a, b) => a + b, 0);
    let acc = 0, prev = 0;
    return parts.map((p, i) => { acc += p; const edge = i === parts.length - 1 ? total : Math.round((total * acc) / sum);
      const out = { at: prev, size: edge - prev }; prev = edge; return out; });
  }
  function layoutCluster(c, x, y, w, h) {
    const sl = c.sl, ys = cumulative(sl.map((s) => 1 / slotRatio(s)), h);
    return sl.flatMap((s, j) => { const xs = cumulative(s.map((it) => it.ratio), w);
      return s.map((it, k) => ({ key: it.key, x: x + xs[k].at, y: y + ys[j].at, w: xs[k].size, h: ys[j].size })); });
  }
  // a cluster as a column (CFG-1373): its group's id (null while free), its box, its members by slot
  const colOf = (c, x, y, w, h) => ({ id: c.gid, x, y, w, h, keys: c.its.map((it) => it.key), slots: c.sl.map((s) => s.map((it) => it.key)) });
  function layoutRow(o, W, y, h) {
    const xs = cumulative(o.clusters.map((c) => c.R), W);
    const cells = o.clusters.flatMap((c, k) => layoutCluster(c, xs[k].at, y, xs[k].size, h));
    return { y, h, R: o.R, sig: o.sig, clusters: o.clusters.length, cells, cols: o.clusters.map((c, k) => colOf(c, xs[k].at, y, xs[k].size, h)) };
  }

  // ---------- size caps (CFG-1221): the chat is the elastic centre ----------
  const capNum = (v) => { const x = num(v); return Number.isNaN(x) ? Infinity : Math.max(1, Math.floor(x)); };
  const isHero = (c) => c.type === "H" && c.its[0].hero;
  // spread `total` over parts starting at `base`, each growing by `weight` until its `lim`; what none can take is shared by all
  function waterfill(base, lim, total, weight) {
    const v = [...base];
    let rest = total - sum(v);
    for (let n = 0; n <= v.length && rest > 1e-9; n++) {
      const open = v.map((_, j) => j).filter((j) => v[j] < lim[j] - 1e-9), tot = sum(open.map((j) => weight[j]));
      if (!open.length || !tot) break;
      open.forEach((j) => { v[j] += Math.min(lim[j] - v[j], (rest * weight[j]) / tot); });
      rest = total - sum(v);
    }
    if (Math.abs(rest) <= 1e-9) return v;
    const s = sum(v);
    return v.map((x) => x + (rest * x) / s);
  }
  function clusterWidth(c, h) {   // a cluster's width at row height h: its shape, narrowed only by its members' width caps
    const lim = c.sl.flatMap((s) => s.map((it) => (it.cap.w * slotRatio(s)) / it.ratio));
    return Math.min(c.R * h, ...lim);
  }
  function slotHeights(sl, w, h, k) {   // capped slots at most their cap; the others keep their shape (× k) and take what is left
    const cap = sl.map((s) => Math.min(...s.map((it) => it.cap.h))), shape = sl.map((s) => (k * w) / slotRatio(s));
    return waterfill(shape.map((x, j) => Math.min(x, cap[j])), cap, h, shape);
  }
  const heroR = (o) => sum(o.clusters.filter(isHero).map((c) => c.R));
  const needed = (o, h) => sum(o.clusters.map((c) => (isHero(c) ? c.R * h : clusterWidth(c, h))));   // the chat just its shape
  function rowWidths(o, W, h) {   // the chat's row: every other cluster at its (capped) shape, the heroes share what is left
    const rest = W - sum(o.clusters.map((c) => (isHero(c) ? 0 : clusterWidth(c, h)))), hr = heroR(o);
    return o.clusters.map((c) => (isHero(c) ? Math.max(0, (rest * c.R) / hr) : clusterWidth(c, h)));
  }
  function fixedWidths(o, W) {   // a row without the chat: widths by ratio; a width cap gives its width to the others
    const want = o.clusters.map((c) => (W * c.R) / o.R), lim = o.clusters.map((c) => clusterWidth(c, Infinity));
    return waterfill(want.map((x, j) => Math.min(x, lim[j])), lim, W, want);
  }
  function heroHeight(o, W) {   // the height at which the chat's row is full with the chat at just its own shape
    let lo = 0, hi = W / heroR(o);
    for (let n = 0; n < 60; n++) { const m = (lo + hi) / 2; if (needed(o, m) < W) lo = m; else hi = m; }
    return (lo + hi) / 2;
  }
  // a cap that cannot hold; a widget squashed below the height it wants (its shape, or its cap if that is less) — room
  // its content could use — or stretched above its shape
  function cellPenalty(it, w, h) {
    const over = Math.max(0, Math.log(w / it.cap.w)) + Math.max(0, Math.log(h / it.cap.h));
    const d = Math.log(h / Math.min(w / it.ratio, it.cap.h));
    return PEN.over * over + (d < 0 ? -PEN.squash * d : PEN.warp * Math.min(d, Math.max(0, Math.log(it.cap.h / (w / it.ratio)))));
  }
  function capPenalty(o, ws, h) {
    return sum(o.clusters.map((c, j) => {
      if (isHero(c)) return 0;
      const sl = c.sl, hs = slotHeights(sl, ws[j], h, 1);
      return sum(sl.flatMap((s, q) => s.map((it) => cellPenalty(it, (ws[j] * it.ratio) / slotRatio(s), hs[q]))));
    }));
  }
  // the row as the caps leave it; the chat's row fits any height up to its full one. All but the no-repeat rule depends
  // only on the row and the target height, so it is worked out once per row and height (the search asks many times).
  function capCost(o, W, H, Ht, range, prev) {
    const memo = (o.capCost ||= new Map());
    if (!memo.has(Ht)) memo.set(Ht, !o.clusters.some(isHero) ? rowCost(o, W, H, Ht, range, "") + capPenalty(o, fixedWidths(o, W), W / o.R)
      : rowCost(o, W, H, Ht, range, "", Math.max(W, needed(o, Ht)) / Ht) + capPenalty(o, rowWidths(o, W, Ht), Ht));
    return memo.get(Ht) + (o.sig === prev ? PEN.repeat : 0);
  }
  function layoutCapCluster(c, x, y, w, h, k) {   // as layoutCluster, the slot heights honouring the caps
    const sl = c.sl, ys = cumulative(slotHeights(sl, w, h, k), h);
    return sl.flatMap((s, j) => { const xs = cumulative(s.map((it) => it.ratio), w);
      return s.map((it, q) => ({ key: it.key, x: x + xs[q].at, y: y + ys[j].at, w: xs[q].size, h: ys[j].size })); });
  }
  function layoutCapRow(o, W, y, h, ref, k) {   // ref: the height whose shapes the chat's row shows, k: the common scale
    const xs = cumulative(o.clusters.some(isHero) ? rowWidths(o, W, ref) : fixedWidths(o, W), W);
    const cells = o.clusters.flatMap((c, j) => layoutCapCluster(c, xs[j].at, y, xs[j].size, h, k));
    return { y, h, R: o.R, sig: o.sig, clusters: o.clusters.length, cells, cols: o.clusters.map((c, j) => colOf(c, xs[j].at, y, xs[j].size, h)) };
  }
  // the rows' heights: without the chat a row is its natural height; the chat's row takes the rest of the desk, up to the
  // height where the chat is just its own shape — else (or when it would be starved) all rows share one scale as without caps
  function packCapped(items, W, H, range) {
    const rows = planAny(items, W, H, range, capCost).rows, hero = rows.map((o) => o.clusters.some(isHero));
    const nat = rows.map((o, r) => (hero[r] ? heroHeight(o, W) : W / o.R));
    const fixed = sum(nat.filter((_, r) => !hero[r])), star = sum(nat.filter((_, r) => hero[r])), F = H - fixed;
    const elastic = star > 0 && F <= star + 1e-6 && F >= 0.5 * (H / rows.length) * hero.filter(Boolean).length;
    const k = elastic ? 1 : H / (fixed + star);
    const ys = cumulative(rows.map((o, r) => (elastic ? (hero[r] ? (F * nat[r]) / star : nat[r]) : k * nat[r])), H);
    const out = rows.map((o, r) => layoutCapRow(o, W, ys[r].at, ys[r].size, hero[r] && elastic ? ys[r].size : nat[r], k));
    return { rows: out, cells: out.flatMap((r) => r.cells), cols: out.flatMap((r) => r.cols), scale: k, W, H, range };
  }

  // → { rows: [{ y, h, R, sig, clusters, cells: [{ key, x, y, w, h }], cols }], cells, cols: [{ id, x, y, w, h, keys, slots }],
  // scale, W, H, range }; caps: { key: { w, h } }; groups: the desk's columns [{ id, rows }] (CFG-1373)
  function pack(items0, W, H, caps, groups) {
    const cap = (k, hero) => (hero ? { w: Infinity, h: Infinity } : { w: capNum(caps?.[k]?.w), h: capNum(caps?.[k]?.h) });   // the chat is never capped
    const items = grouped(items0.map((x) => ({ key: x.key, ratio: clampRatio(x.ratio), hero: !!x.hero, cap: cap(x.key, !!x.hero) })), groups);
    const range = rowRange(W, H);
    if (!items.length) return { rows: [], cells: [], cols: [], scale: 1, W, H, range };
    if (items.length === 1) {   // one widget: the whole desk (the cap in its purest form)
      const cells = [{ key: items[0].key, x: 0, y: 0, w: W, h: H }], it = items[0];
      const cols = [{ id: it.grp ? it.grp.gid : null, x: 0, y: 0, w: W, h: H, keys: [it.key], slots: [[it.key]] }];
      return { rows: [{ y: 0, h: H, R: W / H, sig: "H", clusters: 1, cells, cols }], cells, cols, scale: (W / H) / it.ratio, W, H, range };
    }
    if (caps) return packCapped(items, W, H, range);
    const p = planAny(items, W, H, range), natural = p.rows.map((o) => W / o.R), ys = cumulative(natural, H);
    const rows = p.rows.map((o, r) => layoutRow(o, W, ys[r].at, ys[r].size));
    return { rows, cells: rows.flatMap((r) => r.cells), cols: rows.flatMap((r) => r.cols), scale: H / natural.reduce((a, b) => a + b, 0), W, H, range };
  }

  // Hover panels (Q-084-HOVER): a slim labelled handle on the edge nearest the widget's last place; its position along
  // that edge and its length follow the widget's last position and ratio; hovering slides the widget out at its last size.
  function hoverHandle(cell, W, H) {   // → { edge, pos, len, w, h }, all but edge as fractions of the desk
    const cx = cell.x + cell.w / 2, cy = cell.y + cell.h / 2, d = { left: cx, right: W - cx, top: cy, bottom: H - cy };
    const edge = Object.keys(d).reduce((a, b) => (d[b] < d[a] ? b : a));
    return { edge, pos: vertical(edge) ? cy / H : cx / W, len: vertical(edge) ? cell.h / H : cell.w / W, w: cell.w / W, h: cell.h / H };
  }
  function handleRect(hd, W, H) {   // the handle on the desk edge, at least MIN_HANDLE long, kept inside the desk
    const L = vertical(hd.edge) ? H : W, len = Math.min(L, Math.max(MIN_HANDLE, Math.round(hd.len * L)));
    const at = Math.round(Math.min(L - len, Math.max(0, hd.pos * L - len / 2)));
    if (vertical(hd.edge)) return { x: hd.edge === "left" ? 0 : W - HANDLE, y: at, w: HANDLE, h: len };
    return { x: at, y: hd.edge === "top" ? 0 : H - HANDLE, w: len, h: HANDLE };
  }
  function hoverPanelRect(hd, W, H) {   // the widget slid out at its last size, hugging its edge, centred on the handle, inside the desk
    const w = Math.min(W, Math.round(hd.w * W)), h = Math.min(H, Math.round(hd.h * H));
    const y = vertical(hd.edge) ? Math.round(Math.min(H - h, Math.max(0, hd.pos * H - h / 2))) : hd.edge === "top" ? 0 : H - h;
    const x = vertical(hd.edge) ? (hd.edge === "left" ? 0 : W - w) : Math.round(Math.min(W - w, Math.max(0, hd.pos * W - w / 2)));
    return { x, y, w, h };
  }

  return { RATIO, KIND_RATIO, MIN_HANDLE, pack, kindRatio, clampRatio, rowRange, initialOrder, hoverHandle, handleRect, hoverPanelRect };
})();
if (typeof module !== "undefined") module.exports = Mosaic;
