#!/usr/bin/env python3
"""context-profile.py — implied INPUT price per million tokens, by context size.

Reads the opencode session store (read-only) and the opencode model catalog
(read-only), and writes evals/context-profile.tsv, the committed numbers behind
the "Context price" section of LEADERBOARD.html. The TSV is a POINT-IN-TIME SNAPSHOT
of a live store: its first line identifies the snapshot (generation date, total
message count, newest message time, messages above 1M context) and verify-charts
reports the store's drift against it.

Sources
- session store: ~/.local/share/opencode/opencode.db (override OPENCODE_DB), table
  `message`, `data` JSON of assistant messages: tokens.{input, output, reasoning,
  cache.{read, write}}, cost, modelID, providerID.
- catalog: ~/.cache/opencode/models.json (override OPENCODE_CATALOG), the models.dev
  snapshot whose prices produced the recorded `cost`: providers[pid].models[mid].cost
  {input, output, cache_read, cache_write, tiers[{tier:{type:'context',size}, ...}]}.

Definitions
- ctx per message     = input + cache.read + cache.write. Used for BUCKETS and for TIER
  selection only.
- out tokens          = output + reasoning (reasoning bills at the output rate; verified).
- out / cache-write price = catalog prices for the message's context tier (the tier with
  the largest size <= ctx, else the base price).
- implied input (primary, $ per million input-side tokens) =
      (cost - out_tokens x out_price - cache_write x cache_write_price)
      / (input + cache_read) x 1e6
  The numerator removes every charge that is not input-side (output, cache-write); the
  denominator keeps exactly the tokens those charges do not cover (input, cache-read).
  Cache-write tokens are out of the denominator: keeping them there would dilute the
  value with tokens that carry no numerator charge (-9% bias at small context).
- implied input (owner formula, comparison column) = (cost - out_tokens x out_price)
  / ctx x 1e6, stored as implied_incl_cachewrite_usd_per_mtok.
- curve value = MEDIAN of the primary implied input over the bucket's messages. Messages
  with recorded cost 0, or with no input-side tokens, are not used.
- buckets     = ctx in [0-50K), [50-100K), [100-200K), [200-400K), [400-800K), [800K-1M].
  Messages above 1M are counted (all providers) and reported, not bucketed.
- qualifying  = at least 3 buckets with >= 100 messages (the curve rule).
- bucket floor = a bucket with fewer than MIN_BUCKET_N messages is not drawn (n.v.).
- GATE (per model) = catalog prices reproduce the recorded cost: median
  |predicted - recorded| / recorded <= 1% over its messages.

Status and exclusion reasons (one per model; the section footnote groups the excluded ones):
- catalog        the provider's own catalog entry reproduces the recorded cost (GATE).
- ADMITTED       status admitted-alias: no catalog entry under this provider, but another
                 provider's entry (same model id) fits the model's messages at a constant
                 multiple: >= 95% of messages within 1% of the multiple and median error
                 <= 1%. The model gets a curve, with the alias and multiple in its TSV note.
- ZERO           no price recorded: cost $0 on every message with tokens (N is printed).
- NOCAT_UNK      no catalog entry under this provider and no alias meets the admission rule:
                 coherence not established.
- DRIFT          the catalog fails the gate but one constant multiple fits >= 90% of messages
                 (no model in the current store).
- MIXED          the catalog fails the gate and no single multiple fits >= 90% (the catalog
                 multiple changes between messages: mixed price regimes).
- VOLUME         fewer than 3 buckets with 100+ messages.
This list is the shipped set of reasons; it is not claimed to be exhaustive for other stores.

Concentration rows: for claude-haiku-5.5 each session is classed by its PEAK ctx; the share
of sessions and of haiku recorded cost per class (cost-based, not the price metric).

Usage: python3 evals/context-profile.py   (regenerates evals/context-profile.tsv)
"""
import csv
import datetime as dt
import json
import os
import sqlite3
import statistics
import sys
from collections import defaultdict

_HERE = os.path.dirname(os.path.abspath(__file__))
TSV = os.path.join(_HERE, "context-profile.tsv")
DB = os.environ.get("OPENCODE_DB") or os.path.expanduser("~/.local/share/opencode/opencode.db")
CATALOG = os.environ.get("OPENCODE_CATALOG") or os.path.expanduser("~/.cache/opencode/models.json")

K = 1000
EDGES = [0, 50 * K, 100 * K, 200 * K, 400 * K, 800 * K, 1_000_000]
LABELS = ["0-50K", "50-100K", "100-200K", "200-400K", "400-800K", "800K-1M"]
MIN_MSGS = 100
MIN_BUCKETS = 3
MIN_BUCKET_N = 30
GATE_TOL = 0.01
FIT_TOL = 0.01
ADMIT_SHARE = 0.95      # an alias is admitted when >= 95% of the model's messages fit
ADMIT_TOL = 0.01        # ... within 1% of the fitted multiple (median error <= 1%)
DRIFT_SHARE = 0.9       # a single constant multiple fitting >= 90% of messages is drift
CAP = 100 * K
HAIKU = ("github-copilot", "claude-haiku-5.5")
# session-store provider -> catalog provider key. Providers absent here have no catalog entry.
CATALOG_PROVIDER = {"github-copilot": "github-copilot", "fireworks-ai": "fireworks-ai"}

# exclusion reasons: the note strings written to the TSV (gen-charts groups them by prefix)
R_ZERO = "no price recorded (cost $0 on {n} messages with tokens)"
R_ADMIT = "admitted-alias: fits {alias} x {k:.3f} ({share:.1%} of messages within 1%); catalog lacks the provider entry; multiple stable across messages"
R_NOCAT_UNK = "no catalog entry for this provider (coherence not established)"
R_DRIFT = "price drift: one catalog multiple x {k:.3f} fits {share:.0%} of messages"
R_MIXED = "mixed price regimes (best single catalog multiple fits {share:.0%} of messages)"
R_VOLUME = "fewer than 3 buckets with 100+ messages"


def bucket_of(ctx):
    for i in range(len(LABELS)):
        lo, hi = EDGES[i], EDGES[i + 1]
        if (lo <= ctx < hi) or (i == len(LABELS) - 1 and lo <= ctx <= hi):
            return i
    return None


def catalog_cost(cat, prov, model):
    cp = CATALOG_PROVIDER.get(prov)
    if not cp:
        return None
    m = (cat.get(cp, {}).get("models") or {}).get(model)
    return m.get("cost") if m else None


def tier_for(cost, ctx):
    """The catalog price row for this context: the tier with the largest size <= ctx."""
    best = None
    for t in cost.get("tiers") or []:
        size = (t.get("tier") or {}).get("size")
        if size is not None and ctx >= size and (best is None or size > best[0]):
            best = (size, t)
    return best[1] if best else cost


def predict(cost, inp, out, cr, cw, ctx):
    t = tier_for(cost, ctx)
    return (inp * t.get("input", 0) + out * t.get("output", 0)
            + cr * t.get("cache_read", 0) + cw * t.get("cache_write", 0)) / 1e6


def fit(cost, rows):
    """(k, share, median_error): the best single multiple k of the catalog price over the
    rows, the share of messages within FIT_TOL of k, and the median |ratio/k - 1|."""
    rat = []
    for ctx, inp, out, cr, cw, c in rows:
        if c > 0:
            p = predict(cost, inp, out, cr, cw, ctx)
            if p > 0:
                rat.append(c / p)
    if not rat:
        return None
    k = statistics.median(rat)
    dev = [abs(r / k - 1) for r in rat]
    return k, sum(1 for d in dev if d <= FIT_TOL) / len(rat), statistics.median(dev)


def scale(cost, k):
    """The catalog price row with every price multiplied by k (tiers included)."""
    keys = ("input", "output", "cache_read", "cache_write")
    out = {key: cost[key] * k for key in keys if key in cost}
    if cost.get("tiers"):
        out["tiers"] = [dict(t, **{key: t[key] * k for key in keys if key in t}) for t in cost["tiers"]]
    return out


def best_alias(cat, model, rows):
    """The catalog entry under ANY provider with this model id that fits the rows best
    (ties: the provider name, so the choice is deterministic).
    Returns (name, cost, k, share, median_error) or None."""
    best = None
    for pid in sorted(cat):
        c = (cat[pid].get("models") or {}).get(model, {}).get("cost")
        if not c:
            continue
        f = fit(c, rows)
        if f and (best is None or f[1] > best[3]):
            best = (f"{pid}/{model}", c, f[0], f[1], f[2])
    return best


def resolve(cat, prov, model, rows):
    """(status, info, cost). status: 'catalog' (gate passes on the provider's own entry),
    'admitted-alias' (no provider entry; a fitted alias multiple is stable: info = the
    R_ADMIT text, cost = the alias prices scaled by the multiple), or 'excluded'
    (info = the exclusion reason, cost = None)."""
    if sum(r[5] for r in rows) <= 0:
        return "excluded", R_ZERO.format(n=len(rows)), None
    cost = catalog_cost(cat, prov, model)
    if cost is None:
        best = best_alias(cat, model, rows)
        if best and best[3] >= ADMIT_SHARE and best[4] <= ADMIT_TOL:
            name, acost, k, share, _med = best
            return "admitted-alias", R_ADMIT.format(alias=name, k=k, share=share), scale(acost, k)
        return "excluded", R_NOCAT_UNK, None
    errs = [abs(predict(cost, i, o, cr, cw, x) - c) / c
            for x, i, o, cr, cw, c in rows if c > 0]
    if not errs or statistics.median(errs) <= GATE_TOL:
        return "catalog", "", cost
    f = fit(cost, rows)
    if f and f[1] >= DRIFT_SHARE:
        return "excluded", R_DRIFT.format(k=f[0], share=f[1]), None
    return "excluded", R_MIXED.format(share=f[1] if f else 0.0), None


def scan(db_path):
    """One pass over the assistant messages, plus the store snapshot identity.
    Returns (msgs, sess, over_1m, snapshot) where msgs[(prov, model)] is a list of
    (ctx, input, out, cache_read, cache_write, cost)."""
    con = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    total, newest = con.execute("SELECT count(*), max(time_created) FROM message").fetchone()
    snapshot = {"messages_total": int(total), "max_time_created": int(newest or 0)}
    msgs = defaultdict(list)
    sess = defaultdict(lambda: {"peak": 0, "cost": 0.0, "n": 0})
    over_1m = 0
    for session_id, raw in con.execute(
            "SELECT session_id, data FROM message WHERE json_extract(data,'$.role')='assistant'"):
        d = json.loads(raw)
        prov, model = d.get("providerID") or "", d.get("modelID") or ""
        tok = d.get("tokens") or {}
        cache = tok.get("cache") or {}
        inp = int(tok.get("input") or 0)
        out = int(tok.get("output") or 0) + int(tok.get("reasoning") or 0)
        cr, cw = int(cache.get("read") or 0), int(cache.get("write") or 0)
        ctx = inp + cr + cw
        if ctx <= 0:
            continue
        if ctx > EDGES[-1]:
            over_1m += 1
        cost = float(d.get("cost") or 0.0)
        msgs[(prov, model)].append((ctx, inp, out, cr, cw, cost))
        if (prov, model) == HAIKU:
            s = sess[session_id]
            s["peak"] = max(s["peak"], ctx); s["cost"] += cost; s["n"] += 1
    con.close()
    return msgs, sess, over_1m, snapshot


def curves_from(cat, msgs):
    """Per curve-eligible model: bucket -> (n, median primary implied input, sum cost,
    sum ctx, median owner-formula value, median cache-read share), and the status note.
    Plus the excluded list (prov, model, n_messages, recorded_cost, reason)."""
    out, excluded = {}, []
    for (prov, model), rows in sorted(msgs.items()):
        status, info, cost = resolve(cat, prov, model, rows)
        total = sum(r[5] for r in rows)
        if status == "excluded":
            excluded.append((prov, model, len(rows), total, info))
            continue
        primary, owner, crs = defaultdict(list), defaultdict(list), defaultdict(list)
        sums = defaultdict(lambda: [0.0, 0])
        for ctx, inp, out_t, cr, cw, c in rows:
            b = bucket_of(ctx)
            if b is None or c <= 0 or inp + cr <= 0:
                continue
            t = tier_for(cost, ctx)
            out_cost = out_t * t.get("output", 0) / 1e6
            cw_cost = cw * t.get("cache_write", 0) / 1e6
            primary[b].append((c - out_cost - cw_cost) / (inp + cr) * 1e6)
            owner[b].append((c - out_cost) / ctx * 1e6)
            crs[b].append(cr / ctx)
            sums[b][0] += c; sums[b][1] += ctx
        curve = {}
        for b in range(len(LABELS)):
            vals = primary.get(b, [])
            curve[b] = (len(vals),
                        statistics.median(vals) if vals else None,
                        sums[b][0], sums[b][1],
                        statistics.median(owner[b]) if vals else None,
                        statistics.median(crs[b]) if vals else None)
        if sum(1 for b in curve if curve[b][0] >= MIN_MSGS) >= MIN_BUCKETS:
            out[(prov, model)] = (curve, info)
        else:
            excluded.append((prov, model, len(rows), total, R_VOLUME))
    return out, excluded


def concentration(sess):
    """Haiku sessions by PEAK ctx: class -> (sessions, recorded cost)."""
    classes = {"peak<100K": lambda p: p < CAP, "peak>=100K": lambda p: p >= CAP,
               "peak>=400K": lambda p: p >= 400 * K}
    total_cost = sum(s["cost"] for s in sess.values())
    out = {}
    for name, pred_ in classes.items():
        ss = [s for s in sess.values() if pred_(s["peak"])]
        out[name] = (len(ss), sum(s["cost"] for s in ss))
    out["_total"] = (len(sess), total_cost)
    return out


def compute(db_path=None, cat_path=None):
    """(curves, excluded, conc, snapshot, over_1m). curves[key] = (bucket table, status note;
    the note is '' for a catalog model). Shared with verify-charts."""
    with open(cat_path or CATALOG, encoding="utf-8") as fh:
        cat = json.load(fh)
    msgs, sess, over_1m, snapshot = scan(db_path or DB)
    curves, excluded = curves_from(cat, msgs)
    return curves, excluded, concentration(sess), snapshot, over_1m


def snapshot_line(snapshot, over_1m, generated):
    newest = dt.datetime.fromtimestamp(snapshot["max_time_created"] / 1000, dt.timezone.utc).date().isoformat()
    return (f"#snapshot generated={generated} messages_total={snapshot['messages_total']} "
            f"max_time_created={snapshot['max_time_created']} newest={newest} over_1m_messages={over_1m}")


def main():
    if not os.path.exists(DB):
        print(f"FAIL: session store not found: {DB} (set OPENCODE_DB)", file=sys.stderr)
        return 1
    if not os.path.exists(CATALOG):
        print(f"FAIL: model catalog not found: {CATALOG} (set OPENCODE_CATALOG)", file=sys.stderr)
        return 1
    curves, excluded, conc, snapshot, over_1m = compute()
    rows = []
    for (prov, model), (curve, note) in sorted(curves.items()):
        for b, lab in enumerate(LABELS):
            n, med, cost, ctx, owner, crs = curve[b]
            ok = n >= MIN_BUCKET_N
            rows.append(["curve", prov, model, lab, n, f"{cost:.6f}", ctx,
                         f"{med:.4f}" if ok else "", f"{owner:.4f}" if ok else "",
                         f"{crs:.4f}" if ok else "", note])
    for prov, model, n, cost, reason in excluded:
        rows.append(["excluded", prov, model, "", n, f"{cost:.6f}", "", "", "", "", reason])
    for name, (n, cost) in conc.items():
        rows.append(["concentration", HAIKU[0], HAIKU[1], name, n, f"{cost:.6f}", "", "", "", "", ""])
    generated = dt.date.today().isoformat()
    with open(TSV, "w", newline="", encoding="utf-8") as fh:
        fh.write(snapshot_line(snapshot, over_1m, generated) + "\n")
        w = csv.writer(fh, delimiter="\t", lineterminator="\n")
        w.writerow(["kind", "provider", "model", "bucket", "n_messages", "cost_usd",
                    "ctx_tokens", "implied_input_usd_per_mtok",
                    "implied_incl_cachewrite_usd_per_mtok", "cache_read_share", "note"])
        w.writerows(rows)
    print(snapshot_line(snapshot, over_1m, generated))
    print(f"curves: {len(curves)}  excluded models: {len(excluded)}")
    for (prov, model), (curve, note) in sorted(curves.items()):
        cells = [f"{curve[b][1]:8.4f}(n={curve[b][0]})" if curve[b][0] >= MIN_BUCKET_N else "      n.v.   "
                 for b in range(len(LABELS))]
        print(f"{prov + '/' + model:<58} " + " ".join(cells))
    for (prov, model), (_c, note) in sorted(curves.items()):
        if note:
            print(f"ADMITTED {prov}/{model}: {note}")
    for prov, model, n, cost, reason in excluded:
        print(f"EXCLUDED {prov}/{model} n={n} cost=${cost:.2f}: {reason}")
    tn, tc = conc["_total"]
    for name in ("peak<100K", "peak>=100K", "peak>=400K"):
        n, cost = conc[name]
        print(f"haiku {name:<11} sessions {n}/{tn} = {n / tn:.1%}   cost ${cost:.2f}/${tc:.2f} = {cost / tc:.1%}")
    print(f"wrote {TSV} ({len(rows)} rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
