(() => {
  const race = document.querySelector(".race");
  if (!race) return;
  const scale = +race.dataset.scale;
  const clock = race.querySelector(".race-clock b");
  const lanes = [...race.querySelectorAll(".lane")].map(l => ({ l, s: +l.dataset.s, bar: l.querySelector(".bar"), t: l.querySelector(".time") }));
  const end = Math.max(...lanes.map(x => x.s));
  let raf = 0;
  const paint = now => {
    for (const x of lanes) {
      const v = Math.min(now, x.s);
      x.bar.style.setProperty("--w", (v / scale) * 100 + "%");
      x.t.textContent = v.toFixed(2) + " s";
      x.l.classList.toggle("run", now > 0 && now < x.s);
      x.l.classList.toggle("done", now >= x.s);
    }
    clock.textContent = Math.min(now, end).toFixed(2);
  };
  const run = () => {
    cancelAnimationFrame(raf);
    race.classList.add("live");
    let t0 = 0;
    const step = ts => {
      if (!t0) t0 = ts;
      const now = (ts - t0) / 1000;
      paint(Math.min(now, end));
      if (now < end) raf = requestAnimationFrame(step);
      else race.classList.remove("live");
    };
    paint(0);
    raf = requestAnimationFrame(step);
  };
  race.querySelector(".replay").addEventListener("click", run);
  if (matchMedia("(prefers-reduced-motion: reduce)").matches || !("IntersectionObserver" in window)) return;
  paint(0);
  const io = new IntersectionObserver(es => {
    if (es.some(e => e.isIntersecting)) { io.disconnect(); setTimeout(run, 250); }
  }, { threshold: 0.45 });
  io.observe(race);
})();
