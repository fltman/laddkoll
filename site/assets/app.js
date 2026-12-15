// Live demo for the Laddkoll site: a simulated Mac on a 60 W charger with bursty power draw,
// smoothed the way the real app does it (battery = 90 s average, charger = 30 s average,
// computer = what is left). An iPhone charges from one of the Mac's USB-C ports and an external
// drive runs from another; macOS reports those once a minute. Times on the axes are the visitor's own clock.
(() => {
  const CHARGER_MAX = 57;      // what a 60 W charger actually delivers
  const LOSS = 1.0;
  const CAPACITY_WH = 58;      // battery capacity
  const POWER_WINDOW = 600;    // seconds in the power chart
  const LEVEL_PAST = 2 * 3600; // seconds of battery level history

  const C = {
    grid: "rgba(255,255,255,.08)", label: "#95a198",
    wall: "#9aa39c", sys: "#ff9f43", bat: "#34d35e", usb: "#3d9bff", raw: "rgba(255,255,255,.38)",
  };

  // --- simulation -------------------------------------------------------------
  // Pseudo-random but repeatable noise.
  let seed = 7;
  const rand = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);

  function computerLoad(t) {
    const base = 15 + 3 * Math.sin(t / 37) + 2 * Math.sin(t / 11.3);
    const burst = (t % 12) < 3 ? 52 + 8 * Math.sin(t / 5) : 0;   // a busy spell every 12 s: more than the charger gives
    const heavy = (t % 240) > 200 ? 22 : 0;                       // a heavier stretch every 4 min
    return base + burst + heavy + rand() * 2;
  }

  // The phone takes a steady 12 W or so, the drive about 2 W; the readings only change once a minute.
  const PHONE_VOLTS = 5.195, DRIVE_VOLTS = 5.223;
  const phonePower = t => 12.2 + 0.5 * Math.sin(Math.floor(t / 60) / 2.3);
  const drivePower = t => 2.3 + 0.25 * Math.sin(Math.floor(t / 60) / 1.7 + 1);

  function rawSample(t, level) {
    const load = computerLoad(t);
    const phone = phonePower(t), drive = drivePower(t);
    const usb = phone + drive;
    const demand = level < 80 ? 34 : 34 * (1 - (level - 80) / 25); // charging slows past 80 %
    const wall = Math.min(load + usb + demand + LOSS, CHARGER_MAX);
    const battery = wall - load - usb - LOSS;
    // macOS snapshots are inconsistent: now and then "from charger" reads 0.
    const glitch = rand() < 0.12;
    return { t, wall: glitch ? 0 : wall, load, usb, phone, drive, battery, reportedBattery: battery + (rand() - .5) * 8 };
  }

  const raw = [];       // one per second
  const smooth = [];    // one per second: {t, wall, sys, bat}
  const levels = [];    // every 30 s: {t, level}
  let level;
  let simT;             // seconds, aligned to Date.now()/1000

  const mean = (arr, key) => arr.reduce((s, x) => s + x[key], 0) / Math.max(arr.length, 1);

  function step(t) {
    const r = rawSample(t, level);
    raw.push(r);
    while (raw.length && raw[0].t < t - POWER_WINDOW) raw.shift();
    level = Math.min(99.5, level + r.battery / 3600 / CAPACITY_WH * 100);
    r.level = level;

    const bat = mean(raw.filter(x => x.t > t - 90), "battery");
    const wall = mean(raw.filter(x => x.t > t - 30), "wall") || 0;
    // The real app averages the charger's readings; the zeros it sees are rebuilt from the parts here.
    const usb = r.usb;
    const wallFixed = Math.max(wall, mean(raw.filter(x => x.t > t - 30), "load") + usb + bat + LOSS);
    smooth.push({ t, wall: wallFixed, sys: Math.max(0, wallFixed - bat - usb - LOSS), bat, usb, phone: r.phone, drive: r.drive });
    while (smooth.length && smooth[0].t < t - POWER_WINDOW) smooth.shift();

    if (!levels.length || t - levels[levels.length - 1].t >= 30) levels.push({ t, level });
    while (levels.length && levels[0].t < t - LEVEL_PAST) levels.shift();
  }

  const START_LEVEL = 44;     // where the demo should be when the page opens
  const PREFILL = 90 * 60;    // history before the page opened

  function prefill(now, from) {
    seed = 7;
    raw.length = smooth.length = levels.length = 0;
    level = from;
    for (let t = now - PREFILL; t <= now; t++) step(t);
  }

  function reset() {
    const now = Math.floor(Date.now() / 1000);
    // Run once to see how much the history charges, then again from a start that lands on START_LEVEL.
    prefill(now, 0);
    prefill(now, Math.max(3, START_LEVEL - level));
    simT = now;
  }
  reset();

  function forecast() {
    const recent = smooth.filter(x => x.t > simT - 300);
    const w = mean(recent, "bat");
    if (w <= 0.5 || level >= 99) return null;
    const whPerPct = CAPACITY_WH / 100;
    const nowMs = simT * 1000;
    if (level < 80) {
      const h80 = (80 - level) * whPerPct / w;
      const hRest = 20 * whPerPct / (w * 0.5);
      return { at80: nowMs + h80 * 3.6e6, full: nowMs + (h80 + hRest) * 3.6e6 };
    }
    return { at80: null, full: nowMs + (100 - level) * whPerPct / (w * 0.7) * 3.6e6 };
  }

  // --- formatting --------------------------------------------------------------
  const clock = ms => new Date(ms).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  const watts = w => `${w.toFixed(1)} W`;
  const signed = w => { const r = Math.round(w); return r > 0 ? `+${r} W` : r < 0 ? `−${-r} W` : "0 W"; };
  const duration = h => { const m = Math.round(h * 60); return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`; };
  const $ = id => document.getElementById(id);

  function updateText() {
    const s = smooth[smooth.length - 1];
    $("mb-watts").textContent = signed(s.bat);
    $("mb-clock").textContent = clock(Date.now());
    $("p-percent").textContent = `${Math.round(level)} %`;
    $("r-wall").textContent = watts(s.wall);
    $("r-sys").textContent = watts(s.sys);
    $("r-bat").textContent = signed(s.bat);
    $("r-phone").textContent = watts(s.phone);
    $("r-drive").textContent = watts(s.drive);
    $("r-phone-detail").textContent =
      `iPhone: ${PHONE_VOLTS.toFixed(1)} V · ${(s.phone / PHONE_VOLTS).toFixed(2)} A · max 15 W · updated every minute`;
    $("r-drive-detail").textContent =
      `Backup: ${DRIVE_VOLTS.toFixed(1)} V · ${(s.drive / DRIVE_VOLTS).toFixed(2)} A · updated every minute`;
    const cap = Math.max(60, s.wall);
    $("seg-sys").style.width = `${s.sys / cap * 100}%`;
    $("seg-usb").style.width = `${s.usb / cap * 100}%`;
    $("seg-bat").style.width = `${Math.max(0, s.bat) / cap * 100}%`;
    $("seg-loss").style.width = `${LOSS / cap * 100}%`;
    const f = forecast();
    if (f) {
      $("r-eta").textContent = `${clock(f.full)} (in ${duration((f.full - simT * 1000) / 3.6e6)})`;
      $("lvl-eta").textContent = `full at ${clock(f.full)}`;
    }
  }

  // --- canvas drawing ----------------------------------------------------------
  function prep(canvas) {
    const dpr = window.devicePixelRatio || 1;
    const w = canvas.clientWidth, h = canvas.clientHeight || +canvas.getAttribute("height");
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
    }
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);
    return { ctx, w, h };
  }

  function axes(ctx, w, h, pad, yMin, yMax, ticks) {
    ctx.font = "10px -apple-system, system-ui, sans-serif";
    ctx.textAlign = "right";
    ctx.textBaseline = "middle";
    const y = v => pad.t + (1 - (v - yMin) / (yMax - yMin)) * (h - pad.t - pad.b);
    for (const v of ticks) {
      ctx.strokeStyle = C.grid; ctx.lineWidth = 1;
      ctx.beginPath(); ctx.moveTo(pad.l, y(v)); ctx.lineTo(w - pad.r, y(v)); ctx.stroke();
      ctx.fillStyle = C.label; ctx.fillText(String(v), pad.l - 6, y(v));
    }
    return y;
  }

  function line(ctx, pts, color, width = 1.8, dash = []) {
    if (pts.length < 2) return;
    ctx.strokeStyle = color; ctx.lineWidth = width; ctx.setLineDash(dash);
    ctx.lineJoin = "round"; ctx.lineCap = "round";
    ctx.beginPath();
    pts.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y)));
    ctx.stroke();
    ctx.setLineDash([]);
  }

  function drawPower(nowS) {
    const { ctx, w, h } = prep($("power-chart"));
    const pad = { l: 26, r: 4, t: 6, b: 6 };
    const y = axes(ctx, w, h, pad, 0, 60, [0, 20, 40, 60]);
    const x = t => pad.l + (t - (nowS - POWER_WINDOW)) / POWER_WINDOW * (w - pad.l - pad.r);
    ctx.save();
    ctx.beginPath(); ctx.rect(pad.l, 0, w - pad.l - pad.r, h); ctx.clip();
    line(ctx, smooth.map(s => [x(s.t), y(s.wall)]), C.wall, 1.6);
    line(ctx, smooth.map(s => [x(s.t), y(s.sys)]), C.sys);
    line(ctx, smooth.map(s => [x(s.t), y(s.usb)]), C.usb);
    line(ctx, smooth.map(s => [x(s.t), y(Math.max(0, s.bat))]), C.bat);
    ctx.restore();
  }

  function drawLevel(nowS) {
    const { ctx, w, h } = prep($("level-chart"));
    const pad = { l: 26, r: 4, t: 6, b: 6 };
    const f = forecast();
    const start = levels.length ? levels[0].t : nowS - 600;
    const end = f ? Math.max(f.full / 1000, nowS + 600) : nowS + 600;
    const y = axes(ctx, w, h, pad, 0, 100, [0, 20, 50, 80, 100]);
    const x = t => pad.l + (t - start) / (end - start) * (w - pad.l - pad.r);

    // Soft fill under the measured curve.
    const pts = levels.map(l => [x(l.t), y(l.level)]).concat([[x(nowS), y(level)]]);
    const grad = ctx.createLinearGradient(0, pad.t, 0, h);
    grad.addColorStop(0, "rgba(52,211,94,.25)"); grad.addColorStop(1, "rgba(52,211,94,0)");
    ctx.fillStyle = grad;
    ctx.beginPath();
    pts.forEach(([px, py], i) => (i ? ctx.lineTo(px, py) : ctx.moveTo(px, py)));
    ctx.lineTo(pts[pts.length - 1][0], y(0)); ctx.lineTo(pts[0][0], y(0)); ctx.closePath(); ctx.fill();
    line(ctx, pts, C.bat, 2);

    if (f) {
      const fp = [[x(nowS), y(level)]];
      if (f.at80) fp.push([x(f.at80 / 1000), y(80)]);
      fp.push([x(f.full / 1000), y(100)]);
      line(ctx, fp, "rgba(52,211,94,.65)", 2, [4, 3]);
    }
    ctx.strokeStyle = "rgba(255,255,255,.25)"; ctx.lineWidth = 1;
    ctx.beginPath(); ctx.moveTo(x(nowS), pad.t); ctx.lineTo(x(nowS), h - pad.b); ctx.stroke();
  }

  function drawHonest(nowS) {
    const canvas = $("honest-chart");
    if (!canvas) return;
    const { ctx, w, h } = prep(canvas);
    const span = 120;
    const pad = { l: 34, r: 6, t: 10, b: 10 };
    const y = axes(ctx, w, h, pad, -40, 50, [-40, -20, 0, 20, 40]);
    const x = t => pad.l + (t - (nowS - span)) / span * (w - pad.l - pad.r);
    ctx.save();
    ctx.beginPath(); ctx.rect(pad.l, 0, w - pad.l - pad.r, h); ctx.clip();
    ctx.strokeStyle = "rgba(255,255,255,.25)";
    ctx.beginPath(); ctx.moveTo(pad.l, y(0)); ctx.lineTo(w - pad.r, y(0)); ctx.stroke();
    // Raw snapshots as steps, the way they arrive.
    const recent = raw.filter(r => r.t > nowS - span - 2);
    const steps = [];
    recent.forEach(r => { steps.push([x(r.t), y(r.reportedBattery)]); steps.push([x(r.t + 1), y(r.reportedBattery)]); });
    line(ctx, steps, C.raw, 1.4);
    line(ctx, smooth.filter(s => s.t > nowS - span - 2).map(s => [x(s.t), y(s.bat)]), C.bat, 3);
    ctx.restore();
    ctx.fillStyle = C.label; ctx.textAlign = "left"; ctx.font = "11px -apple-system, system-ui, sans-serif";
    ctx.fillText("W into battery · last 2 minutes", pad.l + 6, pad.t + 8);
  }

  // --- loop --------------------------------------------------------------------
  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  function frame() {
    const nowMs = Date.now();
    while (simT < Math.floor(nowMs / 1000)) {
      step(++simT);
      if (level >= 79) reset();   // keep the demo in the interesting part of the curve
    }
    // Between samples the window glides on, so the charts scroll smoothly.
    const nowS = reduced ? simT : nowMs / 1000;
    drawPower(nowS);
    drawLevel(nowS);
    drawHonest(nowS);
  }

  let lastText = 0;
  function loop() {
    frame();
    if (Date.now() - lastText > 1000) { updateText(); lastText = Date.now(); }
    requestAnimationFrame(loop);
  }
  updateText();
  loop();
})();
