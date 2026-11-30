#!/usr/bin/env node
// dwk/usage-selftest.mjs — deterministic check of the child-context telemetry.
//
//   node dwk/usage-selftest.mjs      exits 0 when every check passes, 1 otherwise
//
// Feeds a synthetic opencode event stream through the real plugin hooks
// (plugin/dwk-usage.js) into a temp usage directory, then reads the JSONL back
// and runs dwk/stats.mjs --context over it. Covers: peak, compaction by the
// drop heuristic, compaction by the session.compacted event (no double count),
// threshold crossings, the hard-cap breaker (one abort, latch, failure path, root never), per-project config (valid, invalid JSON, absent), a call
// with no token data, root sessions (no ctx fields), the dispatch-threshold note.

import { existsSync, mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const PLUGIN = join(HERE, "..", "plugin", "dwk-usage.js");
const STATS = join(HERE, "stats.mjs");

const TMP = mkdtempSync(join(tmpdir(), "dwk-usage-selftest-"));
const DATA = join(TMP, "usage");
const PROJ_DEFAULT = join(TMP, "proj-default"); // no dev-workflow.json
const PROJ_CAP = join(TMP, "proj-cap"); // usage.child_context_cap = 50000
const PROJ_BROKEN = join(TMP, "proj-broken"); // malformed dev-workflow.json
const PROJ_DISPATCH = join(TMP, "proj-dispatch"); // usage.dispatch_threshold = 3 (cap left at default)
const PROJ_HARD = join(TMP, "proj-hard"); // usage.child_context_hard_cap = 50000, below the 100k soft cap
for (const d of [PROJ_DEFAULT, PROJ_CAP, PROJ_BROKEN, PROJ_DISPATCH, PROJ_HARD]) mkdirSync(d, { recursive: true });
writeFileSync(join(PROJ_DISPATCH, "dev-workflow.json"), JSON.stringify({ usage: { dispatch_threshold: 3 } }));
writeFileSync(join(PROJ_CAP, "dev-workflow.json"), JSON.stringify({ usage: { child_context_cap: 50000 } }));
writeFileSync(join(PROJ_BROKEN, "dev-workflow.json"), "{ not json");
writeFileSync(join(PROJ_HARD, "dev-workflow.json"), JSON.stringify({ usage: { child_context_hard_cap: 50000 } }));

// The plugin reads its directory at import time: set it before importing.
process.env.DWK_USAGE_DIR = DATA;
const { DwkUsage } = await import(pathToFileURL(PLUGIN).href);
// Fake SDK client: counts session.abort calls and records the options. mode:
// null = success ({ data }); "reject" = REJECTS (the real SDK failure path with
// throwOnError: true); "error" = RESOLVES { error } (belt: unreachable with the
// real client, which rejects under throwOnError); "throw" = throws synchronously (belt).
const abortCalls = [];
const abortOpts = [];
const fakeClient = { mode: null, session: { abort(opts) {
  abortCalls.push(opts.path.id);
  abortOpts.push(opts);
  if (fakeClient.mode === "throw") throw new Error("fake abort throw");
  if (fakeClient.mode === "reject") return Promise.reject(new Error("fake abort reject"));
  if (fakeClient.mode === "error") return Promise.resolve({ error: { name: "HttpError", status: 500 } });
  return Promise.resolve({ data: true });
} } };
const hooks = await DwkUsage({ client: fakeClient });

let n = 0;
const failures = [];
function check(name, cond, detail = "") {
  n++;
  if (cond) console.log(`ok   ${name}`);
  else { console.log(`FAIL ${name}${detail ? ` — ${detail}` : ""}`); failures.push(name); }
}

let seq = 0;
const tick = () => Date.now() + seq++ * 1000; // strictly increasing ms timestamps
const sess = (id, parentID, directory) => hooks.event({ event: { type: "session.created", properties: { info: { id, parentID, directory, title: id } } } });
const compacted = (sessionID) => hooks.event({ event: { type: "session.compacted", properties: { sessionID } } });
let mid = 0;
// One completed assistant call. tokens: {input, read, write} (cache ones optional).
function call(sessionID, tok, cost = 0, model = "m") {
  const t = tick();
  const info = {
    id: `msg-${++mid}`, role: "assistant", sessionID, time: { created: t - 500, completed: t },
    providerID: "p", modelID: model, agent: "build", finish: "stop", cost,
  };
  if (tok) info.tokens = { input: tok.input || 0, output: 500, reasoning: 0, cache: { read: tok.read || 0, write: tok.write || 0 } };
  return hooks.event({ event: { type: "message.updated", properties: { info } } });
}

// ---- synthetic stream --------------------------------------------------------
await sess("P", undefined, PROJ_DEFAULT);
// C1: heuristic only. ctx 60k, 120k (rise over 100k), 150k (peak), 40k (drop from 150k), 120k (rise again).
await sess("C1", "P", PROJ_DEFAULT);
await call("C1", { input: 20000, read: 40000 });
await call("C1", { input: 30000, read: 40000, write: 50000 });
await call("C1", { input: 25000, read: 125000 });
await call("C1", { input: 10000, read: 30000 });
await call("C1", { input: 20000, read: 100000 });
// C2: host event. ctx 130k (rise), event, then a drop that must not be counted twice.
await sess("C2", "P", PROJ_DEFAULT);
await call("C2", { input: 30000, read: 100000 });
await compacted("C2");
await call("C2", { input: 20000 });
// C3: a completed call with a cost but no token data: no ctx, no crash.
await sess("C3", "P", PROJ_DEFAULT);
await call("C3", null, 0.5);
// C4: project cap 50k. ctx 60k (rise over 50k), 20k (drop, 20k < 30k, previous 60k > 50k).
await sess("C4", "P", PROJ_CAP);
await call("C4", { input: 60000 });
await call("C4", { input: 20000 });
// C5: malformed config falls back to the 100k default: 60k never crosses, 20k never flagged.
await sess("C5", "P", PROJ_BROKEN);
await call("C5", { input: 60000 });
await call("C5", { input: 20000 });
// dispatch_threshold = 3 in PROJ_DISPATCH: PD has 3 children (fires), PE has 2 (does not).
// CD mirrors C1's stream: its counters must match C1's, the key must not change them.
await sess("PD", undefined, PROJ_DISPATCH);
for (let i = 0; i < 3; i++) { await sess(`D${i}`, "PD", PROJ_DISPATCH); await call(`D${i}`, { input: 1000 }); }
await sess("PE", undefined, PROJ_DISPATCH);
for (let i = 0; i < 2; i++) { await sess(`E${i}`, "PE", PROJ_DISPATCH); await call(`E${i}`, { input: 1000 }); }
await sess("CD", "PF", PROJ_DISPATCH);
await call("CD", { input: 20000, read: 40000 });
await call("CD", { input: 30000, read: 40000, write: 50000 });
await call("CD", { input: 25000, read: 125000 });
await call("CD", { input: 10000, read: 30000 });
await call("CD", { input: 20000, read: 100000 });

// Root session: a huge call, but roots get no ctx fields.
await sess("R", undefined, PROJ_DEFAULT);
await call("R", { input: 500000 });
// Dispatch threshold (default 10): a parent with 10 children in the window.
await sess("PX", undefined, PROJ_DEFAULT);
for (let i = 0; i < 10; i++) { await sess(`X${i}`, "PX", PROJ_DEFAULT); await call(`X${i}`, { input: 1000 }); }

// Breaker (model "hb" keeps these out of the p/m stats row). Default hard cap 200k.
// H1: 250k trips it (rising edge over 200k), 50k drops, 260k re-crosses: abort once only.
await sess("H1", "P", PROJ_DEFAULT);
await call("H1", { input: 250000 }, 0, "hb");
const abortsAfterH1 = abortCalls.filter((id) => id === "H1").length;
await call("H1", { input: 50000 }, 0, "hb");
await call("H1", { input: 260000 }, 0, "hb");
// HF: the abort RESOLVES { error } (real failure). The flag is still set, the failure is logged.
fakeClient.mode = "error";
await sess("HF", "P", PROJ_DEFAULT);
await call("HF", { input: 250000 }, 0, "hb");
await call("HF", { input: 30000 }, 0, "hb");
// HR: the abort REJECTS (real failure with throwOnError: true). Flag set, logged, not rethrown.
fakeClient.mode = "reject";
await sess("PB", undefined, PROJ_DEFAULT); // parent of HR/HT/K: keeps P at 8 children (under the dispatch threshold)
await sess("HR", "PB", PROJ_DEFAULT);
await call("HR", { input: 250000 }, 0, "hb");
fakeClient.mode = null;
// HT: the abort throws synchronously (belt). Same contract: flag set, logged, nothing thrown.
fakeClient.mode = "throw";
await sess("HT", "PB", PROJ_DEFAULT);
await call("HT", { input: 250000 }, 0, "hb");
fakeClient.mode = null;
// U: a session that never emitted session.created (e.g. the orchestrator's own session
// after a plugin reload). Crossing the hard cap must NOT abort it.
await call("U", { input: 250000 }, 0, "hb");
await call("U", { input: 260000 }, 0, "hb");
// HL: project hard cap 50k is below the 100k soft cap, so the effective hard cap is 100k:
// 90k must not trip it, 120k must.
await sess("HL", "P", PROJ_HARD);
await call("HL", { input: 90000 }, 0, "hb");
const abortsAfterHL90 = abortCalls.filter((id) => id === "HL").length;
await call("HL", { input: 120000 }, 0, "hb");
// K: unknown at the crossing (250k, then 260k, no session.created yet), known later.
// The rising edge was consumed while unknown, so the late-known child must NOT abort
// (documented exclusion). Its soft-cap evidence (ctx_peak) must still be recorded.
await call("K", { input: 250000 }, 0, "hb");
await sess("K", "PB", PROJ_DEFAULT);
await call("K", { input: 260000 }, 0, "hb");
// A root with a huge call never aborts (R above; re-checked here at the end).

// ---- read back ---------------------------------------------------------------
// The abort failure is logged from a promise callback: let it settle before reading.
await new Promise((r) => setTimeout(r, 20));
const recs = [];
for (const f of readdirSync(DATA)) {
  if (!/^\d{4}-\d{2}\.jsonl$/.test(f)) continue;
  for (const line of readFileSync(join(DATA, f), "utf8").split("\n")) if (line.trim()) recs.push(JSON.parse(line));
}
const msgsOf = (s) => recs.filter((r) => r.t === "msg" && r.session === s);
const last = (s) => msgsOf(s).at(-1);

const c1 = msgsOf("C1");
check("C1 ctx per call = input + cache.read + cache.write", c1.map((r) => r.ctx).join() === "60000,120000,150000,40000,120000", c1.map((r) => r.ctx).join());
check("C1 peak = 150000", last("C1").ctx_peak === 150000, String(last("C1").ctx_peak));
check("C1 compacted = 1 (drop heuristic, 150k -> 40k)", last("C1").ctx_compacted === 1, String(last("C1").ctx_compacted));
check("C1 crossings = 2 (rise over 100k twice)", last("C1").ctx_crossings === 2, String(last("C1").ctx_crossings));
check("C2 peak = 130000 (ctx of the rise)", last("C2").ctx_peak === 130000, String(last("C2").ctx_peak));
check("C2 compacted = 1 (host event; drop not double-counted)", last("C2").ctx_compacted === 1, String(last("C2").ctx_compacted));
check("C2 crossings = 1", last("C2").ctx_crossings === 1, String(last("C2").ctx_crossings));
check("C3 no token data: ctx null, no flags", msgsOf("C3").length === 1 && last("C3").ctx === null && last("C3").ctx_compacted === 0 && last("C3").ctx_crossings === 0);
check("C4 config cap 50k: 1 crossing, 1 compaction", last("C4").ctx_crossings === 1 && last("C4").ctx_compacted === 1, `${last("C4").ctx_crossings}/${last("C4").ctx_compacted}`);
check("CD dispatch key: peak/compacted/crossings = C1's (150000/1/2)", last("CD").ctx_peak === 150000 && last("CD").ctx_compacted === 1 && last("CD").ctx_crossings === 2, `${last("CD").ctx_peak}/${last("CD").ctx_compacted}/${last("CD").ctx_crossings}`);
check("C5 malformed config: default cap, no flags", last("C5").ctx_crossings === 0 && last("C5").ctx_compacted === 0, `${last("C5").ctx_crossings}/${last("C5").ctx_compacted}`);
check("root session: msg record has no ctx fields", msgsOf("R").length === 1 && !("ctx" in last("R")) && !("ctx_peak" in last("R")));
check("session records still written (parent link kept)", recs.some((r) => r.t === "session" && r.session === "C1" && r.parent_session === "P"));

// Breaker checks.
const h1 = msgsOf("H1");
check("breaker: child crossing hard cap aborts EXACTLY once", abortsAfterH1 === 1 && abortCalls.filter((id) => id === "H1").length === 1, `after first trip ${abortsAfterH1}, total ${abortCalls.filter((id) => id === "H1").length}`);
check("breaker: second crossing (260k after a drop) does not re-abort", abortCalls.filter((id) => id === "H1").length === 1);
check("breaker: ctx_breaker = 1 on every record from the trip on", h1.length === 3 && h1.every((r) => r.ctx_breaker === 1), h1.map((r) => r.ctx_breaker).join());
check("breaker: no ctx_breaker before any trip (C1)", msgsOf("C1").every((r) => !("ctx_breaker" in r)));
check("breaker: root sessions never aborted (only H* children)", abortCalls.length > 0 && abortCalls.every((id) => id.startsWith("H")), abortCalls.join());
check("breaker: abort failure still sets ctx_breaker on the session", msgsOf("HF").length === 2 && msgsOf("HF").every((r) => r.ctx_breaker === 1) && msgsOf("HT").every((r) => r.ctx_breaker === 1));
const errLog = existsSync(join(DATA, "errors.log")) ? readFileSync(join(DATA, "errors.log"), "utf8") : "";
check("breaker: resolved {error} abort (belt: unreachable with real client) is logged (HF)", abortCalls.filter((id) => id === "HF").length === 1 && errLog.includes("session HF") && errLog.includes("HttpError"));
check("breaker: REJECTED abort is logged (HR) and not rethrown (process survives)", abortCalls.filter((id) => id === "HR").length === 1 && errLog.includes("fake abort reject") && msgsOf("HR").every((r) => r.ctx_breaker === 1));
check("breaker: rising edge consumed while unknown (K known later): ZERO aborts", abortCalls.filter((id) => id === "K").length === 0);
check("breaker: K known later still records ctx_peak 260000 (soft-cap suspect rule)", msgsOf("K").length === 2 && last("K").ctx_peak === 260000 && last("K").ctx_crossings === 1, `${last("K").ctx_peak}/${last("K").ctx_crossings}`);
check("breaker: thrown abort (belt) is logged (HT), not rethrown", abortCalls.filter((id) => id === "HT").length === 1 && errLog.includes("fake abort throw"));
check("breaker: abort requests throwOnError: true (real failures surface)", abortOpts.length > 0 && abortOpts.every((o) => o.throwOnError === true));
check("breaker: unknown session (no session.created) crossing hard cap: ZERO aborts", abortCalls.filter((id) => id === "U").length === 0);
check("breaker: unknown session gets no ctx_breaker flag", msgsOf("U").length === 2 && msgsOf("U").every((r) => !("ctx_breaker" in r)));
check("breaker: project hard cap below soft cap -> effective 100k: 90k does not trip", abortsAfterHL90 === 0);
check("breaker: project effective hard cap 100k trips at 120k (one abort)", abortCalls.filter((id) => id === "HL").length === 1);
check("breaker: hard cap below soft cap is logged", errLog.includes("below child_context_cap"));

// Backward compat: a legacy msg record (no ctx keys) must still parse and render.
const legacy = { t: "msg", ts: new Date().toISOString(), msg_id: "legacy-1", session: "L", provider: "p", model: "m", tokens: { in: 1, out: 1, reasoning: 0, cache_read: 0, cache_write: 0 }, cost: null, finish: "stop" };
writeFileSync(join(DATA, `${new Date().toISOString().slice(0, 7)}.jsonl`), JSON.stringify(legacy) + "\n", { flag: "a" });

// ---- stats --------------------------------------------------------------------
const out = execFileSync(process.execPath, [STATS, "--data", DATA, "--context"], { encoding: "utf8" });
const groupRow = out.split("\n").find((l) => l.startsWith("p/m"));
const cols = groupRow ? groupRow.trim().split(/\s+/).slice(-4) : [];
// peak = max over children (150000); compact = sum of per-session totals (C1 1 + C2 1 + C4 1 + CD 1); cross = 2 + 1 + 1 + 2; break = 0 (no trips in p/m)
check("stats --context: group peak/compact/cross/break = 150000/4/6/0", cols.join("/") === "150000/4/6/0", cols.join("/"));
const hbRow = out.split("\n").find((l) => l.startsWith("p/hb"));
const hbCols = hbRow ? hbRow.trim().split(/\s+/).slice(-4) : [];
// Trips: H1, HF, HT, HR, HL = break 5. peak 260000 (H1). compact: H1 1 + HF 1 = 2.
// cross: H1 2 + HF 1 + HT 1 + HR 1 + HL 1 + U 1 + K 1 = 8 (U: 250k rise only; K: 250k rise only).
check("stats --context: breaker group p/hb = 260000/2/8/5", hbCols.join("/") === "260000/2/8/5", hbCols.join("/"));
check("stats --context: dispatch note for PX (10 children)", out.includes("parent session PX dispatched 10 child session(s)"));
check("stats --context: no dispatch note for P (8 children, under 10)", !out.includes("parent session P dispatched"));
check("stats --context: dispatch_threshold 3 fires for PD (3 children)", out.includes("parent session PD dispatched 3 child session(s)") && out.includes("usage.dispatch_threshold 3"));
check("stats --context: no note for PE (2 children, threshold 3)", !out.includes("parent session PE dispatched"));
const plain = execFileSync(process.execPath, [STATS, "--data", DATA], { encoding: "utf8" });
check("stats without --context: no ctx columns", !plain.includes("compact") && !plain.includes("peak"));

rmSync(TMP, { recursive: true, force: true });
console.log(`\n${n - failures.length}/${n} checks passed`);
process.exit(failures.length ? 1 : 0);
