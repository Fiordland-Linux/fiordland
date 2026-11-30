const fs = require("fs");
const path = require("path");
const vm = require("vm");
const assert = require("assert");

const source = fs.readFileSync(path.join(__dirname, "../packages/fiordland-dashboard/files/fiordland.js"), "utf8");

function page(answers) {
  const nodes = {};
  const node = id => (nodes[id] ||= { id, hidden: false, textContent: "", value: "", checked: false, firstChild: {}, replaceChildren() {} });
  const calls = [];
  const context = {
    document: { querySelector: s => node(s), querySelectorAll: () => [], createElement: () => ({ append() {} }) },
    cockpit: {
      spawn(args) {
        calls.push(args.join(" "));
        const key = args.join(" ");
        const answer = key in answers ? answers[key] : "";
        return answer instanceof Error ? Promise.reject(answer) : Promise.resolve(answer);
      }
    },
    confirm: () => true,
    alert: () => {},
    Node: class {},
    JSON, Object, String, Promise
  };
  vm.createContext(context);
  vm.runInContext(source, context);
  return { node, calls, settle: () => new Promise(r => setTimeout(r, 20)) };
}

(async () => {
  const ready = page({
    "fiordland-reinstall status": "ready: the next boot starts the Fiordland Server installer (2026-11-29 10:00)",
    "fiordland-reinstall claim": "ABCD-EFGH-JKLM\n"
  });
  await ready.settle();
  assert.strictEqual(ready.node("#rcode").textContent, "ABCD-EFGH-JKLM");
  assert.strictEqual(ready.node("#rclaim").hidden, false);
  assert.strictEqual(ready.node("#rboot").hidden, false);

  const idle = page({ "fiordland-reinstall status": "not prepared", "fiordland-reinstall claim": "STALE-CODE-0000" });
  await idle.settle();
  assert.strictEqual(idle.node("#rcode").textContent, "");
  assert.strictEqual(idle.node("#rclaim").hidden, true);
  assert.ok(!idle.calls.includes("fiordland-reinstall claim"));

  const legacy = page({
    "fiordland-reinstall status": "ready: the next boot starts the Fiordland Server installer (old)",
    "fiordland-reinstall claim": new Error("no claim code yet")
  });
  await legacy.settle();
  assert.strictEqual(legacy.node("#rclaim").hidden, true);
  assert.match(legacy.node("#rstate").textContent, /prepare again/);
  console.log("ok");
})().catch(e => { console.error(e); process.exit(1); });
