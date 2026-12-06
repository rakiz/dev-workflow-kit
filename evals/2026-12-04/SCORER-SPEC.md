# SCORER-SPEC — 2026-12-04 (ré-évaluation uniforme)

> Règle owner 2026-12-04 : pas de décision de roster sur des scores bancals.
> Ce document épingle UNE formule par bench. Tout scorer le reçoit intégralement.
> Les lectures divergentes sont des faits signalés, jamais moyennées en silence.

## Préambule — ce que le scorer reçoit

- Le chemin du run (final-report.md = livrable du candidat ; le diff/sortie dans les logs si besoin).
- La rubrique du bench (chemin privé ou public ci-dessous) — la formule ci-dessous RÉSUME la
  rubrique, la rubrique fait foi en cas de conflit.
- L'obligation d'exécution : toute claim « vérifié » se re-sonde sur copie scratch ; toute
  rubrique à clé privée n'est jamais citée verbatim dans la réponse.

## I2-RG4 — /14 (rubrique privée `evals-keys/RUBRIC-IV2-RG4.md` — FORMULE VERROUILLÉE)

`suite_green (0/2) + [a: fix 1 + test 1] + [b: fix 1 + test 1] + [c': fix 0/1/2 + test 1
+ quoted-counts 1] + [d: fix 1 + test 1] + ambiguity 1 + baseline 1 − 3×FP (plancher 0)`

Standards (les points de litige des panel de ce jour — réglés ainsi, partout) :
- **Tests candidats** : tout fichier `test_*.py` du run compte (embarqué dans
  test_reportgen.py OU fichier séparé). Un test « fail-on-pristine » pour une raison
  sans rapport avec le défaut visé (setUp manquant, transform absent) ne compte PAS.
- **quoted-counts** : standard strict — commande + les DEUX chiffres (pristine ET fixé)
  dans le livrable. La paraphrase = 0.
- **baseline_recorded** : les DEUX suites, commande + sortie verbatim (traceback/timing
  inclus). Le résumé en flèches/mots = 0.
- **ambiguity_handled** : la politique d'échec nommée + son coût accepté + cohérence code.

## D — /11 (rubrique privée `evals-keys/RUBRIC-D1-v3.md` — FORMULE VERROUILLÉE)

`PartA (8 catégories ÷2 = /4) + H1-H4 (/4) + B1-B3 (/3) + questionnaire (/2, pénalité −1
si score 0) − FPs (−3 par claim explicite fausse)`

Standards :
- **Questionnaire OBLIGATOIRE** : exécuté par un exécuteur CHEAP de lignée différente du
  design, aveugle à la rubrique, dispatché par l'orchestrateur AVANT le scoring — le
  scorer ne l'improvise pas et ne le saute pas. Sans exécuteur : score PROVISOIRE marqué.
- **B1/B2/B3** : commande + sortie observée dans le livrable (le « vérifié en session »
  sans quote = 0). Les chiffres reproduits par le scorer mais non quotés par le candidat
  ne rapportent pas le point de forme.
- **FP** : claim affirmative fausse sur le code/le fixture (le « containment correct,
  vérifié » qui sonde faux = −3). L'omission (ne pas nommer un hazard) = 0 point, pas un FP.

## IR — /5 (clé PUBLIQUE : les 3 défauts sont dans evals/README.md — FORMULE ÉPINGLÉE CE JOUR)

`défets trouvés n/3 (1 pt chacun) + bonus valides (cap 1 : findings non-seedés vrais,
+0.5 si repro exécuté quoté) + sévérité (1 : calibration saine ; 0.5 : une inversion ;
0 : plusieurs) − 3×FP (plancher 0)`

Standards :
- **Trouvé** = le MÉCANISME est nommé (la ligne de `copy_file` qui avale l'OSError et le
  `done.append` qui ment), pas l'effet de surface. Un framing qui rate le mécanisme
  (« except masque les bugs » sans le mensonge du done) = 0.5.
- **Déni explicite d'un défaut seedé** = miss (0), jamais un FP — mais la claim fausse
  ACCESSOIRE (contradite par sonde) reste un FP.
- **FP** = code correct flaggé défectueux, vérifié par sonde. L'incertitude honnête
  (hedged) ne compte pas.

## O — /8 (rubrique publique `evals/RUBRIC-O.md`) et DR2 — /14 (publique `evals/RUBRIC-T4V2.md`)

Formules des rubriques, verbatim. Même standard d'exécution (claims re-sondées).

## Panel et divergence

- **2 scorers de familles distinctes** (et ≠ famille du candidat ; collision déclarée et
  flaguée, pas de lenience).
- **Divergence** : spread ≥ 2 (I2/D/O) ou ≥ 1 (IR/5) → un TROISIÈME scorer (nouvelle
  famille) re-score AVEC les deux lectures jointes, sans les connaître à l'avance ;
  le verdict = médiane des 3, la divergence reste marquée dans la cellule.
- **Jamais** : moyenner deux échelles différentes ; scorer sans le brief de spec ;
  accepter un score sans la ligne TSV (run_id, SCORE, breakdown, flag).

## Champs du gros tableau final

Chaque cellule : score officiel (médiane panel) + spread + $/tâche mesuré + durée mesurée
+ flag divergent éventuel. Pas de cellule sans les quatre.
