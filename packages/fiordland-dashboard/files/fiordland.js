const $ = s => document.querySelector(s);
const root = { superuser: "require", err: "out" };

function run(args, opts) {
  return cockpit.spawn(args, Object.assign({ err: "message" }, opts || {}));
}

function stream(args, pre, done) {
  pre.hidden = false;
  pre.textContent = "";
  const p = cockpit.spawn(args, root);
  p.stream(d => { pre.textContent += d; pre.scrollTop = pre.scrollHeight; });
  p.then(() => done(true)).catch(e => { pre.textContent += "\n" + (e.message || e) + "\n"; done(false); });
  return p;
}

function busy(on) {
  for (const b of document.querySelectorAll("button, select, input")) b.disabled = on;
}

async function overview() {
  const ver = await run(["fiordland", "version"]).catch(() => "");
  $("#version").textContent = ver.trim().split("\n").join(" · ");
  $("#channel").value = (await run(["fiordland-channel"]).catch(() => "stable")).trim();
  const st = await run(["fiordland-autoupdate", "status"]).catch(() => "");
  $("#auto").checked = /automatic updates: on/.test(st);
  const last = st.match(/last update: (.*)/);
  $("#last").textContent = last ? last[1] : "-";
  $("#reboot").hidden = !/reboot to use it/.test(st);
  $("#kernel").textContent = (await run(["uname", "-r"]).catch(() => "")).trim();
}

async function snapshots() {
  let rows = [];
  try {
    const j = JSON.parse(await run(["snapper", "--jsonout", "-c", "root", "list"], root));
    rows = (j.root || []).filter(s => s.number !== 0).reverse().slice(0, 25);
  } catch (e) {
    $("#snaps").replaceChildren(tr(["", "", "", "Couldn't list snapshots: " + (e.message || e), ""]));
    return;
  }
  $("#snaps").replaceChildren(...rows.map(s => {
    const b = document.createElement("button");
    b.className = "btn ghost sm";
    b.textContent = "Roll back";
    b.onclick = () => rollback(s);
    return tr([s.number, s.date, s.type, s.description || "", b]);
  }));
}

function tr(cells) {
  const r = document.createElement("tr");
  for (const c of cells) {
    const d = document.createElement("td");
    if (c instanceof Node) d.append(c); else d.textContent = c;
    r.append(d);
  }
  return r;
}

async function rollback(s) {
  if (!confirm(`Make snapshot ${s.number} (${s.date}) the system from the next reboot? The current system is kept as a backup.`)) return;
  busy(true);
  try {
    await run(["fiordland-rollback", "-y", String(s.number)], root);
    $("#reboot").hidden = false;
    $("#reboot").firstChild.textContent = `Snapshot ${s.number} becomes the system after a reboot. `;
  } catch (e) {
    alert(e.message || e);
  }
  busy(false);
}

async function reinstallState() {
  const s = (await run(["fiordland-reinstall", "status"]).catch(() => "not prepared")).trim();
  const ready = s.startsWith("ready");
  $("#rstate").textContent = ready ? "Ready. The next boot starts the installer." : s === "not prepared" ? "" : "The ISO is downloaded but the installer isn't set to boot.";
  $("#rboot").hidden = !ready;
  $("#rcancel").hidden = s === "not prepared";
  $("#rprep").hidden = ready;
  let code = "";
  if (ready) code = (await run(["fiordland-reinstall", "claim"], root).catch(() => "")).trim();
  $("#rcode").textContent = code;
  $("#rclaim").hidden = !code;
  if (ready && !code) $("#rstate").textContent += " It has no claim code yet, press Cancel reinstall and prepare again.";
}

$("#channel").onchange = async e => {
  busy(true);
  try { await run(["fiordland-channel", e.target.value], root); } catch (err) { alert(err.message || err); }
  busy(false);
  overview();
};

$("#auto").onchange = async e => {
  busy(true);
  try { await run(["fiordland-autoupdate", e.target.checked ? "on" : "off"], root); } catch (err) { alert(err.message || err); }
  busy(false);
  overview();
};

$("#check").onclick = () => {
  busy(true);
  const pre = $("#uplog");
  stream(["sh", "-c", "checkupdates 2>/dev/null; echo; echo \"$(checkupdates 2>/dev/null | wc -l) updates available\""], pre, () => busy(false));
};

$("#update").onclick = () => {
  if (!confirm("Update now? A snapshot is taken first.")) return;
  busy(true);
  stream(["fiordland-autoupdate", "run"], $("#uplog"), () => { busy(false); overview(); snapshots(); });
};

$("#snap").onclick = async () => {
  busy(true);
  try { await run(["snapper", "-c", "root", "create", "-c", "number", "-d", "from the dashboard"], root); } catch (e) { alert(e.message || e); }
  busy(false);
  snapshots();
};

$("#rprep").onclick = () => {
  if (!confirm("Download the Fiordland Server installer (about 1 GB) and boot into it on the next restart?")) return;
  busy(true);
  stream(["fiordland-reinstall", "prepare"], $("#rlog"), () => { busy(false); reinstallState(); });
};

$("#rcancel").onclick = async () => {
  busy(true);
  try { await run(["fiordland-reinstall", "cancel"], root); } catch (e) { alert(e.message || e); }
  busy(false);
  $("#rlog").hidden = true;
  reinstallState();
};

for (const b of document.querySelectorAll("[data-reboot]")) {
  b.onclick = () => {
    if (!confirm("Reboot now?")) return;
    run(["systemctl", "reboot"], root).catch(e => alert(e.message || e));
  };
}

overview();
snapshots();
reinstallState();
