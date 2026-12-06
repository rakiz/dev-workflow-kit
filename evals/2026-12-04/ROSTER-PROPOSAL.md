# ROSTER-PROPOSAL — campagne 2026-12-04 (APPLIQUÉ le 05/12, accord owner)

> **STATUT : APPLIQUÉ** — sièges 0-12 approuvés par le owner (rang 4 = hy4, hy4 remplace haiku
> sur le volume). Déployé : `roster/models.json` + artifacts générés (build.sh --check OK) +
> `~/.config/opencode/agent/*.md` (16 agents réinjectés, zéro référence deepseek/1017 restante) +
> `opencode.jsonc` (small_model + explore → hy4). **Restart opencode requis** pour charger les
> agents. Medians IR intégrées (3e scorer minimax) : inkling-small 4.0 · hy4 3.5 · hydrogen 3.5 ·
> ember 3.0 · mai-flash 2.0. Grok complété (O 8/8, DR2 7 — étagère, ne domine aucun siège).
> Nemotron ×2 : provider down 3 essais — étagère définitive.
> Benchmarks : I2-RG4 /14 (impl), D /11 (design authoring), IR /5 (impl review), O /8 (orchestration), DR2 /14 (design review).
> Règles famille (owner, 2 axes) : (1) on n'escalade JAMAIS vers la même famille ; (2) on ne review jamais une tâche avec la famille du producteur ; collision escalade+review même famille = tolérée (les rungs strong/alternative lèvent).
> Prix haiku = prix constaté production ($0.078/MTok effectif, $0.726/msg >100K — 95 % de la facture), PAS le prix d'appel.

## 1. ÉTAT ACTUEL (avant changements — le roster d'hier)

| Siège | Modèle | Mesures (bench pertinent) | $/tâche | ⏱ |
|---|---|---|---|---|
| cheap-code (impl volume) | **haiku-5.5** default | I2 **11.75** · IR 3.83 · O 7.25 | $0.02-0.03 eval — **$0.078/MTok réel (×8, falaise >100K)** | rapide |
| explore + cheap-mech | ❌ **deepseek-v4.1-flash** | I2 **13** (q52) · IR **4.5** · D 1.2 | $0.03 | n/a |
| small_model (opencode) | ❌ deepseek-v4.1-flash | — | — | — |
| strong-code | minimax-m3p1 @xhigh | I2 **2.0** (maxfill — **collapse unanime**) | $0.047 | lent (19-29 min) |
| strong-review | sonnet-5.5 medium | IR **4.75** (5;5;4;5) | $0.09-0.10 | rapide |
| strong-review-alternative | ❌ **1017 @high** | IR 3.62 · I2 5.75-8 | $0.12 | 271 s |
| strong-design | ❌ **1017 @high** | **D 9.81** · max : D 9.0, I2 12, IR 4.0 | $0.05-0.12 | 271-1121 s |
| strong-design-alternative | sonnet @high | D 8.4 | $0.40-1.26 | — |
| strong-design-review | minimax @xhigh | DR2 7.5 (maxfill, 1 FP) | $0.047 | — |
| cheap-review | minimax @xhigh | IR 4.0 (maxfill, 1 FP) | $0.047 | — |
| cheap-design / cheap-design-review | haiku medium / minimax medium | D 8.08 / DR2 5.5 | $0.02-0.04 | — |
| strong-design-review-alternative | gemini-4-argon @high | DR2 ? (non mesuré récent) | — | — |
| deep (+ alternative2 code/design) | **opus-5.5** | (référence tier deep) | élevé | — |

**À enlever ce soir : deepseek (3 sièges + small_model) et 1017 (2 sièges).**

## 2. GRILLE DES NOUVEAUX MODÈLES (mesures du jour, panel spec)

| Modèle (effort) | I2 /14 | D /11 | IR /5 | O /8 | DR2 /14 | $/tâche (I2/D/IR) | ⏱ médian | Famille |
|---|---|---|---|---|---|---|---|---|
| **hy4-flash** default | **11** | 5.0ᴼ | 3.75 (0.5) | **6** | **9** (0) | **0.017 / 0.011 / 0.003** | 173/227/**34 s** | hy4 |
| hy4-flash high | — | **8.0**ᴼ | 3.75 | — | — | — | 296 s | |
| **inkling-2-small** default | **13** | — | 2.75ᴰ/4.0ᴼ **divergent** | 7.5 (1) | 8.5 (1) | 0.082 / — / 0.016 | 542/86 s | inkling |
| inkling-2-small high | — | **6.75** (0.5) | — | — | — | — | — | |
| inkling-2-small max | — | **6.75** (0.5) | — | — | — | — | — | |
| inkling-2-mini default | **12** | — | 4.0 (0) | 7.5 (1) | **9** (0) | 0.052 / — / 0.021 | 92/31 s | inkling |
| **ultramarine-1** default | **10** | — | **4.25** (0.5) — **3/3 défets** | 7 (0) | 4.5 (1) | 0.077 / — / 0.014 | 139/34 s | ultramarine |
| ultramarine high | — | **7.25** (0.5) | — | — | — | — | — | |
| qwen4-max default | 8 (divergent 8/10) | — | — | — | — | 0.32 | 225 s | qwen |
| qwen4-max high | — | **8.0**ᴼ (0) | 4.0 (0) | **8** (0) | **9** (0) | 0.18 / 0.10 | 195/37 s | qwen |
| qwen4-max max | — | 5.0-7.5 **divergent** (FP « vérifié » faux) | 3.5 | — | — | 0.36 | 471 s | |
| **qwen3p8-max** high | — | **8.0**ᴼ · (pré-spec 9.25 !) | 3.5 (0) | 7.5 (1) | **9.5** (0.5) + preuve exécutée | 0.31 / **1.25** / 0.09 | 568 s | qwen |
| qwen3p8-max max | — | 7.5-8.0 (0.5) | 3.75 (0.5) | — | — | 1.71 | 765 s | |
| muse-spark-open max | — | 6.5-7.0 (0.5) | **4.75** (0.5) — **3/3 défets** | 6 (2, halluc. contestée) | **10** (0) — **10/10 catégories** | 0.25 / 0.07 | ~300 s | muse |
| muse-spark-open high | — | 1.5-5.0 **divergent** (FP « normalise .. ») | **4.75** (0.5) — **3/3** | — | — | — | — | |
| kimi-k3p1-pro high | — | 5.0-7.5 (2) | 3.5 (1) | 7.5 (1) | 6 (2) | 0.62 / 0.09 | 621 s | kimi |
| kimi-k3 high | — | 5.0-6.0 (1) | 3.75 (0.5) | 5.5 (1) | 8 (2) | 0.39 / 0.13 | 295-792 s | kimi |
| ember-1 high | — | 2.5-5.5 **divergent** (FP) | 1.5-3.0 **divergent** (FP) | 5 (0) | 5 (4) | 0.26 / 0.06 | 83 s ⚡ | ember |
| ember-1 max | — | 5.75 (0.5) | 2.25 (0.5) | — | — | 0.31 | 219 s | |
| minimax-m3 (non-flash) high | — | **3.25** (0.5) | 3.5 (0) | 6 (0) | 4 (2) | 0.05 | — | minimax |
| minimax-m3 max | — | **DNF** | 3.25 (0.5) | — | — | — | — | |
| **ergo** default | **13** unanime | **DNF** (timeout benchmark) | 3.0 (0) | 6 | **8** (2) | **0.80** / — / 0.09 | — | ergo |
| hydrogen high | **13** unanime | **6.75** (0.5) | 2.25ᴳ/3.5ᴼ **divergent** (FP) | 6 (0) | 4.5 (3) | 0.21 / 0.31 / 0.08 | — | gemini ⚠︎ |
| grok-4.7 | 8 (b raté) | **7.25** (0.5) | **4.75** (0.5) — **3/3 défets** | **DNF** (panne provider) | **DNF** (panne) | 0.21 / 0.08 / 0.11 | — | grok |
| terra | 12.5 (1) | 5.25 (1.5) | 3.5 (1) | 7ᴳ (1) | 6.5 (1) | 0.08 / 0.08 / 0.06 | — | terra |
| mai-code-2 high | 9 (2, divergent) | 5.0 (0) | 3.25 (0.5) | **DNF** (0/DNF) | 6 (2) | 0.03 / 0.03 / 0.01 | — | mai |
| mai-code-2-flash default | 10 (2, divergent) | — | 1.0-2.0 **divergent** (FP) | 6 (0) | 6 (0) | 0.006 / — / 0.001 | 186/8 s | mai |
| nemotron lightning / ultra | **provider down** (fireworks, 2 essais) | — | — | — | — | — | — | nemotron |

ᴼ = lot A scoré opus seul (gemini a échoué 2× sur ce lot — score provisoire). ᴳ/ᴼ = divergence FP à arbitrer (médiane 3e scorer).
Bench saturé : I2-RG4 gate 1 (≤11) dépassé par inkling-small/ergo/hydrogen (13) — re-freeze à discuter.

## 3. ROSTER PROPOSÉ (rotation familles sur les 2 axes)

| Niveau | Siège | AVANT (score · $) | → APRÈS (score · $) | Δ |
|---|---|---|---|---|
| 1. volume impl | cheap-code + cheap-mech + explore + small_model | haiku (I2 11.75 · $0.02-0.03 **mais $0.078/MTok réel, falaise >100K**) / deepseek (I2 13 · $0.03) | **hy4-flash default** (I2 11 · $0.017 · 173 s · courbe à mesurer) | deepseek délogé ; haiku délogé du volume (sa falaise coûte 8× en réel) ; hy4 reste sous haiku au bench (−0.75) mais 173 s et plate supposée |
| 2. 2e œil (review cheap) | cheap-review | minimax @xhigh (IR 4.0 · $0.047) | **ultramarine-1 default** (IR 4.25 · 3/3 défets · **$0.014** · 34 s) | famille distincte de hy4 (producteur) ✓ ; moins cher, meilleur, 5× plus rapide que l'incumbent |
| 3. escalade impl | strong-code | minimax @xhigh (I2 **2.0** collapse) | **inkling-2-small** (I2 **13** · $0.082) | la marche forte passe de la pire à la meilleure mesure I2 du kit ; famille ≠ hy4 ✓ ; minimax libéré |
| 4. review strong | strong-review | sonnet medium (IR 4.75 · $0.10) | **inchangé** | toujours le meilleur IR du kit |
| 5. review strong alt | strong-review-alternative | ❌ 1017 @high (IR 3.62 · $0.12) | **muse-spark-open @max** (IR 4.75 · **3/3 défets** · $0.07 · DR2 10/10 !) | meilleur pour 1/6 du prix ; famille muse ≠ claude ✓ |
| 6. design strong | strong-design | ❌ 1017 @high (D 9.81 · $0.12) | **minimax-m3p1 @max** (D 8.5 · $0.15 · lent 19-29 min) | progressive : primaire moins bon (−1.3) mais 8× moins cher, le rung est rare |
| 7. design escalade | strong-design-alternative | sonnet @high (D 8.4) | **qwen3p8-max @high** (D 8.0-9.25 · $1.25 · 568 s · preuves 3/3) | l'escalade qui passe où minimax passe pas ; famille qwen ≠ minimax ✓ ; ≠ famille review muse ✓ |
| 8. design review | cheap-design-review / strong-design-review | minimax medium / minimax @xhigh | **à arbitrer** : minimax reste producteur strong-design (axe 2 : il ne peut pas reviewer ses propres designs) → candidats à DR2 mesuré : **muse-spark (10/10 !)** ou inkling (9) — mais muse = reviewer strong déjà → **inkling-2-small ou ultramarine en DR2** (mesures 8.5/4.5 — à arbitrer avec la médiane) | le trou de la rotation |
| 9. deep | deep (+ alternative2) | opus-5.5 partout | **opus inchangé** ; qwen3p8-max couvre déjà le grade design à $1.25 ; ergo (I2 13, D DNF) = deep-code *invalide* en l'état ; fable/astra/carbon à l'étagère budget | pas de changement ce soir |

## 4. CONFORMITÉ AUX 2 AXES
- Axe 1 (escalade ≠ famille) : impl hy4→inkling ✓ · design minimax→qwen3p8 ✓ · review sonnet→muse ✓
- Axe 2 (review ≠ famille producteur) : hy4/ultramarine ✓ · hy4/inkling ✓ · minimax/muse ✓ · minimax/qwen3p8 ✓ · haiku(cheap-design)/ultramarine ✓ — **le seul conflit : cheap-design-review (si minimax y reste) reviewerait minimax (strong-design)** → résolu au rang 8.

## 5. BUDGET CAMPAGNE (journée du 04/12)
hy4 $0.05 · qwen4-max $1.07 · kimi-k3p1 $2.09 · bulk $0.29 · depth $3.32 · complete-grid $2.16 · panels scorers ~$2-3 ⇒ **≈ $11-12 total**, ~115 runs, 17 modèles × 5 benches.

## 6. ARBITRAGES (résolus ou restants)
1. ~~Rang 8 (design-review)~~ : **RÉSOLU** — muse → strong-design-review (10/10), inkling-small → alternative (8.5), hy4 → cheap-design-review (9)
2. ~~Cellules divergentes~~ : **RÉSOLU** — médianes 3e scorer intégrées (5 cellules, ci-dessus)
3. **Restant** : la courbe hy4/inkling en production (le context-profile.tsv la mesurera aux prochains jours — c'est le pari « plat » du choix hy4)
4. **Restant** : I2-RG4 saturé (13 > gate 11) — re-freeze des gates à la prochaine campagne
5. **Étagère** : nemotron ×2 (provider down ×3), grok (ne domine aucun siège : I2 8, D 7.25, IR 4.75, O 8/8, DR2 7 — couteau suisse ~$0.40), fable/astra (budget), carbon (deep gemini si un jour débloqué)
