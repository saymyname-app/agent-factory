#!/usr/bin/env bash
#
# O06 / C01 T06: escalation-door is the one door for every escalation
# (replaces bin/campaign-pointer escalate). Proves: `benjamin` refuses an
# incomprehensible request without writing anything (missing field, a line
# over 140 characters, an option with no consequence, two "Recommandé",
# a recommendation with no reason, a language other than the Operator
# Language); a complete request is written with its fields, timestamp and
# blocking flag and still shows up on `list`; `repondre` writes the chosen
# option, clears NEEDS BENJAMIN and wakes the Mayor, and refuses an unknown
# option; a request without a motif of ADR-0036's closed list goes to the
# Mayor, never to Benjamin, and an agent's answer is a recorded delegated
# decision (J3, af-q55qqx.1); the sweep reminds the Mayor once after 2h
# unresolved (fake clock) and never promotes to Benjamin; every escalation
# fails loudly (no `>/dev/null || true`).

set -Eeuo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
SCRIPT="$ROOT/bin/escalation-door"
FIXTURE="$ROOT/tests/fixtures/escalation-door/gc"
TEST_TMP=$(mktemp -d)
trap 'rm -rf -- "$TEST_TMP"' EXIT
TESTS_RUN=0

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

reset_beads() {
  rm -rf "$TEST_TMP/beads" "$TEST_TMP/calls.log"
  mkdir -p "$TEST_TMP/beads"
  : >"$TEST_TMP/calls.log"
}

seed() {  # id json
  printf '%s' "$2" >"$TEST_TMP/beads/$1.json"
}

bead() { jq -c '.' "$TEST_TMP/beads/$1.json"; }

# No ambient identity: who answers comes from each test (af-zkdvur).
unset BEADS_ACTOR GC_SESSION_NAME GC_AGENT
door() {
  GC_BIN="$FIXTURE" ED_BEAD_DIR="$TEST_TMP/beads" ED_CALL_LOG="$TEST_TMP/calls.log" \
    ESCALATION_DOOR_LOCK_FILE="$TEST_TMP/lock" "$SCRIPT" "$@"
}

# A complete request Benjamin can understand without opening an agent
# session: quoi / pourquoi / que faire (each option with its consequence, at
# most one Recommandé with its reason) / langue.
COMPLETE_REQUEST='{
  "quoi": "Le graphe du chantier T09 est en attente d'\''approbation",
  "pourquoi": "Aucun agent ne peut approuver un graphe : c'\''est ta décision",
  "que_faire": [
    {"option": "Approuver le graphe", "consequence": "La livraison démarre.", "recommande": true, "raison": "Le graphe respecte la Spec approuvée."},
    {"option": "Rejeter le graphe", "consequence": "Retour à la carte de planification."}
  ],
  "langue": "fr",
  "motif": "intention-produit"
}'

# --- benjamin refuses an incomplete or malformed request --------------------
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'

TESTS_RUN=$((TESTS_RUN + 1))
missing_field=$(jq 'del(.pourquoi)' <<<"$COMPLETE_REQUEST")
if door benjamin af-blocker "$missing_field" >/dev/null 2>&1; then
  fail "benjamin with a missing field must refuse"
fi
[[ $(jq -c '.' "$TEST_TMP/beads/af-blocker.json") == '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}' ]] \
  || fail "benjamin must leave the bead untouched when it refuses a missing field"

TESTS_RUN=$((TESTS_RUN + 1))
long_line=$(jq --arg q "$(printf 'x%.0s' {1..141})" '.quoi = $q' <<<"$COMPLETE_REQUEST")
if door benjamin af-blocker "$long_line" >/dev/null 2>&1; then
  fail "benjamin with a line over 140 characters must refuse"
fi

TESTS_RUN=$((TESTS_RUN + 1))
no_consequence=$(jq '.que_faire[0] |= del(.consequence)' <<<"$COMPLETE_REQUEST")
if door benjamin af-blocker "$no_consequence" >/dev/null 2>&1; then
  fail "benjamin with an option lacking a consequence must refuse"
fi

TESTS_RUN=$((TESTS_RUN + 1))
two_recommended=$(jq '.que_faire[1].recommande = true | .que_faire[1].raison = "aussi valable"' <<<"$COMPLETE_REQUEST")
if door benjamin af-blocker "$two_recommended" >/dev/null 2>&1; then
  fail "benjamin with two Recommandé options must refuse"
fi

TESTS_RUN=$((TESTS_RUN + 1))
unreasoned_recommendation=$(jq '.que_faire[0] |= del(.raison)' <<<"$COMPLETE_REQUEST")
if door benjamin af-blocker "$unreasoned_recommendation" >/dev/null 2>&1; then
  fail "benjamin with a Recommandé option lacking its raison must refuse"
fi

TESTS_RUN=$((TESTS_RUN + 1))
other_language=$(jq '.langue = "en"' <<<"$COMPLETE_REQUEST")
if door benjamin af-blocker "$other_language" >/dev/null 2>&1; then
  fail "benjamin with a request not in the Operator Language must refuse"
fi

[[ $(jq -c '.' "$TEST_TMP/beads/af-blocker.json") == '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}' ]] \
  || fail "every refused benjamin call must leave the bead intact"

TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
if ED_MAIL_FAIL=human GC_BIN="$FIXTURE" ED_BEAD_DIR="$TEST_TMP/beads" ED_CALL_LOG="$TEST_TMP/calls.log" \
    ESCALATION_DOOR_LOCK_FILE="$TEST_TMP/lock" "$SCRIPT" benjamin af-blocker "$COMPLETE_REQUEST" >/dev/null 2>&1; then
  fail "benjamin must refuse (non-zero, visible) when the mail cannot be sent"
fi

# --- benjamin writes a complete request with its timestamp and flag --------
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
blocking_request=$(jq '.bloquant = true' <<<"$COMPLETE_REQUEST")
door benjamin af-blocker "$blocking_request" >/dev/null || fail "a complete request should be accepted"
written=$(bead af-blocker)
[[ $(jq -r '.metadata["gc.needs_benjamin"]' <<<"$written") == *"graphe du chantier T09"* ]] \
  || fail "benjamin did not write the quoi field onto gc.needs_benjamin"
[[ $(jq -r '.metadata["gc.escalation_pourquoi"]' <<<"$written") == *"c'est ta décision"* ]] \
  || fail "benjamin did not write the pourquoi field"
[[ $(jq -r '.metadata["gc.escalation_bloquant"]' <<<"$written") == "true" ]] \
  || fail "benjamin did not write the blocking flag"
[[ -n $(jq -r '.metadata["gc.escalation_horodatage"]' <<<"$written") ]] \
  || fail "benjamin did not stamp a timestamp"
que_faire=$(jq -r '.metadata["gc.escalation_que_faire"]' <<<"$written")
[[ $(jq -r '.[0].lettre' <<<"$que_faire") == a ]] || fail "benjamin did not letter the first option 'a'"
[[ $(jq -r '.[1].lettre' <<<"$que_faire") == b ]] || fail "benjamin did not letter the second option 'b'"
[[ $(jq -r '.notes' <<<"$written") == *"NEEDS BENJAMIN"* ]] \
  || fail "benjamin did not append the cause to the bead's notes"
grep -Fq 'mail send human' "$TEST_TMP/calls.log" || fail "benjamin did not mail the escalation recipient"

TESTS_RUN=$((TESTS_RUN + 1))
out=$(door list) || fail "list should succeed"
grep -Fq "graphe du chantier T09" <<<"$out" \
  || { echo "$out" >&2; fail "list did not display the complete request as before"; }

# --- J3: only ADR-0036's closed list reaches Benjamin -----------------------
for unlisted in '' '"motif": "budget",' '"motif": "tdd-step",'; do
  reset_beads
  seed af-tool '{"id":"af-tool","status":"open","metadata":{},"notes":"","labels":[]}'
  TESTS_RUN=$((TESTS_RUN + 1))
  request=$(jq 'del(.motif)' <<<"$COMPLETE_REQUEST" | sed "s/\"langue\": \"fr\"/$unlisted \"langue\": \"fr\"/")
  out=$(door benjamin af-tool "$request") || fail "a request outside the closed list must be rerouted, not refused ($unlisted)"
  [[ $out == "REROUTED (mayor"* ]] || { echo "$out" >&2; fail "a request outside the closed list must print REROUTED"; }
  written=$(bead af-tool)
  [[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' <<<"$written") == none ]] \
    || fail "a request outside the closed list must not set gc.needs_benjamin ($unlisted)"
  [[ $(jq -r '.metadata["gc.escalation_route"]' <<<"$written") == mayor ]] \
    || fail "a rerouted request must record gc.escalation_route=mayor"
  [[ $(jq -r '.metadata["gc.escalation_mayor_paged_at"]' <<<"$written") != none ]] \
    || fail "a rerouted request must start the Mayor page"
  [[ $(jq -r '.metadata["gc.escalation_que_faire"]' <<<"$written") == *"Approuver le graphe"* ]] \
    || fail "a rerouted request must keep its options so the Mayor can answer"
  grep -Fq 'mail send human' "$TEST_TMP/calls.log" && fail "a rerouted request must not mail Benjamin"
  grep -Fq 'mail send mayor' "$TEST_TMP/calls.log" || fail "a rerouted request must mail the Mayor"
done

TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-own '{"id":"af-own","status":"open","metadata":{},"notes":"","labels":[]}'
out=$(door benjamin af-own "$(jq '.motif = "exposition"' <<<"$COMPLETE_REQUEST")") || fail "a listed motif must be accepted"
[[ $out == "ESCALATED (benjamin, exposition)"* ]] || { echo "$out" >&2; fail "a listed motif must go to Benjamin"; }
[[ $(jq -r '.metadata["gc.escalation_motif"]' <<<"$(bead af-own)") == exposition ]] \
  || fail "the motif must be recorded on the bead"
grep -Fq 'mail send human' "$TEST_TMP/calls.log" || fail "a listed motif must mail Benjamin"

# The frozen D01 machinery (ADR-0037) keeps its route until its extinction.
TESTS_RUN=$((TESTS_RUN + 1))
seed af-d01 '{"id":"af-d01","status":"open","metadata":{},"notes":"","labels":[]}'
out=$(door benjamin af-d01 "$(jq '.motif = "d01"' <<<"$COMPLETE_REQUEST")") || fail "d01 must be accepted"
[[ $out == "ESCALATED (benjamin, d01)"* ]] || { echo "$out" >&2; fail "d01 must keep the route to Benjamin"; }

TESTS_RUN=$((TESTS_RUN + 1))
if door benjamin af-own "$(jq '.motif = "deux mots"' <<<"$COMPLETE_REQUEST")" >/dev/null 2>&1; then
  fail "a motif of more than one word must be refused"
fi

# The Mayor answers a rerouted request: a delegated decision, recorded.
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-tool '{"id":"af-tool","status":"open","metadata":{},"notes":"","labels":[]}'
door benjamin af-tool "$(jq 'del(.motif)' <<<"$COMPLETE_REQUEST")" >/dev/null || fail "reroute should succeed"
door repondre af-tool a --actor mayor >/dev/null || fail "the Mayor must be able to answer a rerouted request"
written=$(bead af-tool)
[[ $(jq -r '.metadata["gc.decided_by"]' <<<"$written") == mayor ]] \
  || fail "an agent's answer must record gc.decided_by"
[[ $(jq -r '.metadata["gc.escalation_mayor_paged_at"]' <<<"$written") == none ]] \
  || fail "the answer must settle the Mayor page"
grep -Fq 'bd comments add af-tool' "$TEST_TMP/calls.log" \
  || fail "an agent's answer must try the « Décision déléguée (ADR-0036) » comment"

# --- J3: gc.escalation_first_at is written once, and mesure reads it -------
reset_beads
seed af-first '{"id":"af-first","status":"open","metadata":{},"notes":"","labels":[]}'
T_FIRST=1794900000
TESTS_RUN=$((TESTS_RUN + 1))
ESCALATION_DOOR_NOW=$T_FIRST door benjamin af-first "$COMPLETE_REQUEST" >/dev/null || fail "first request should succeed"
first=$(jq -r '.metadata["gc.escalation_first_at"]' <<<"$(bead af-first)")
[[ $first == "$(date -u -d "@$T_FIRST" +%Y-%m-%dT%H:%M:%SZ)" ]] || fail "the first request must stamp gc.escalation_first_at ($first)"
ESCALATION_DOOR_NOW=$((T_FIRST + 600)) door benjamin af-first "$COMPLETE_REQUEST" >/dev/null || fail "a repeat should succeed"
[[ $(jq -r '.metadata["gc.escalation_first_at"]' <<<"$(bead af-first)") == "$first" ]] \
  || fail "a repeat request must never rewrite gc.escalation_first_at"
TESTS_RUN=$((TESTS_RUN + 1))
seed af-tool2 '{"id":"af-tool2","status":"open","metadata":{},"notes":"","labels":[]}'
ESCALATION_DOOR_NOW=$T_FIRST door benjamin af-tool2 "$(jq 'del(.motif)' <<<"$COMPLETE_REQUEST")" >/dev/null || fail "reroute should succeed"
[[ $(jq -r '.metadata["gc.escalation_first_at"] // "none"' <<<"$(bead af-tool2)") == none ]] \
  || fail "a request rerouted to the Mayor never reached the operator: no first_at"
ESCALATION_DOOR_NOW=$((T_FIRST + 5400)) door repondre af-first a --actor benjamin --ref session:test-session-01 >/dev/null || fail "answer should succeed"
seed af-old "$(jq -nc '{id: "af-old", status: "open", notes: "", labels: [],
  metadata: {"gc.escalation_first_at": "2026-11-17T00:00:00Z", "gc.needs_benjamin": "vieille demande"}}')"
TESTS_RUN=$((TESTS_RUN + 1))
m=$(ESCALATION_DOOR_NOW=$((T_FIRST + 7200)) door mesure) || fail "mesure should succeed"
[[ $(jq -r '.demandes' <<<"$m") == 2 ]] || { echo "$m" >&2; fail "mesure must count the requests that reached the operator"; }
[[ $(jq -r '.hors_liste' <<<"$m") == 1 ]] || { echo "$m" >&2; fail "mesure must count a request with no listed motif as hors liste"; }
[[ $(jq -r '.renvoyees_au_mayor' <<<"$m") == 1 ]] || { echo "$m" >&2; fail "mesure must count the reroutes"; }
[[ $(jq -r '.latence_mediane_min' <<<"$m") == 90 ]] || { echo "$m" >&2; fail "mesure must give the median latency from first_at"; }
[[ $(jq -r '.max_par_jour' <<<"$m") == 2 ]] || { echo "$m" >&2; fail "mesure must count per Paris day"; }
TESTS_RUN=$((TESTS_RUN + 1))
m=$(ESCALATION_DOOR_NOW=$((T_FIRST + 30 * 86400)) door mesure --jours 7) || fail "mesure should succeed"
[[ $(jq -r '.demandes' <<<"$m") == 0 ]] || { echo "$m" >&2; fail "mesure must leave out requests older than its window"; }
door mesure --jours x >/dev/null 2>&1 && fail "mesure must refuse a bad window"
# The live tracker's lists exceed the argument limit (18/11): files, not args.
TESTS_RUN=$((TESTS_RUN + 1))
pad=$(head -c 300000 /dev/zero | tr '\0' x)
for n in 1 2 3 4 5 6 7 8; do
  seed "af-big$n" "$(jq -nc --arg id "af-big$n" --arg pad "$pad" '{id: $id, status: "closed", notes: $pad, labels: [],
    metadata: {"gc.escalation_first_at": "2026-01-01T00:00:00Z", "gc.escalation_route": "benjamin"}}')"
done
ESCALATION_DOOR_NOW=$((T_FIRST + 7200)) door mesure >/dev/null || fail "mesure must read a list larger than the argument limit"

# --- lien: the optional link of the dossier a request carries (T26) ---------
# A request may carry the link of the dossier Benjamin reads to decide (the
# « non conforme » request of a convoy carries its Evidence Pack). One line,
# longer than 140 characters if the path is; stored, mailed, and printed by
# `list` on the request's own line.
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
long_link="/tmp/$(printf 'dossier-%.0s' {1..30})/evidence-pack/index.html"
(( ${#long_link} > 140 )) || fail "the test link should be longer than a field's 140 characters"
linked_request=$(jq --arg lien "$long_link" '.lien = $lien' <<<"$COMPLETE_REQUEST")
door benjamin af-blocker "$linked_request" >/dev/null || fail "a request with a link should be accepted"
[[ $(jq -r '.metadata["gc.escalation_lien"]' <<<"$(bead af-blocker)") == "$long_link" ]] \
  || fail "benjamin did not write the link of the dossier"
grep -Fq "DOSSIER: $long_link" "$TEST_TMP/calls.log" || fail "the escalation mail does not carry the link of the dossier"
out=$(door list) || fail "list should succeed"
[[ $(grep -c "af-blocker" <<<"$out") == 1 ]] || { echo "$out" >&2; fail "list must print one line per request"; }
grep -Fq "en attente d'approbation — dossier : $long_link" <<<"$(grep -F "af-blocker" <<<"$out")" \
  || { echo "$out" >&2; fail "list did not print the link on the request's line"; }

TESTS_RUN=$((TESTS_RUN + 1))
before=$(bead af-blocker)
for bad in '"deux\nlignes"' '""' '12' '["/x"]'; do
  refused=$(jq --argjson lien "$bad" '.lien = $lien' <<<"$COMPLETE_REQUEST")
  if door benjamin af-blocker "$refused" >/dev/null 2>&1; then
    fail "benjamin must refuse a link that is not one non-empty line ($bad)"
  fi
  [[ $(bead af-blocker) == "$before" ]] || fail "a refused link ($bad) wrote onto the bead"
done

# A later request with no link, on the same bead, does not keep the old one.
TESTS_RUN=$((TESTS_RUN + 1))
door benjamin af-blocker "$COMPLETE_REQUEST" >/dev/null || fail "a request without a link should be accepted"
[[ $(jq -r '.metadata["gc.escalation_lien"]' <<<"$(bead af-blocker)") == none ]] \
  || fail "a request without a link kept the link of the request before"
out=$(door list) || fail "list should succeed"
grep -Fq "dossier :" <<<"$out" && { echo "$out" >&2; fail "list printed the link of a request that has none"; }

# A bead that never had a link gets no link field at all.
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
door benjamin af-blocker "$COMPLETE_REQUEST" >/dev/null || fail "a complete request should be accepted"
[[ $(jq -r '.metadata | has("gc.escalation_lien")' <<<"$(bead af-blocker)") == false ]] \
  || fail "a request without a link wrote a link field on a bead that had none"
grep -Fq "DOSSIER:" "$TEST_TMP/calls.log" && fail "the mail of a request without a link names a dossier"

# --- repondre writes the chosen option, clears, and wakes the Mayor --------
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
door repondre af-blocker a --actor benjamin --ref session:test-session-01 >/dev/null || fail "repondre should succeed for a known option"
written=$(bead af-blocker)
[[ $(jq -r '.metadata["gc.escalation_response_option"]' <<<"$written") == a ]] \
  || fail "repondre did not write the chosen option"
[[ -n $(jq -r '.metadata["gc.escalation_response_at"]' <<<"$written") ]] \
  || fail "repondre did not write when it happened"
[[ $(jq -r '.metadata["gc.escalation_response_actor"]' <<<"$written") == benjamin ]] \
  || fail "repondre did not write the actor given with --actor"
[[ $(jq -r '.metadata["gc.needs_benjamin"]' <<<"$written") == none ]] \
  || fail "repondre did not clear NEEDS BENJAMIN"
[[ $(jq -r '.notes' <<<"$written") == *"RÉPONSE"* ]] \
  || fail "repondre did not trace the response in the bead's notes"
grep -Fq 'mail send mayor' "$TEST_TMP/calls.log" || fail "repondre did not wake the Mayor"
grep -Fq "répondu a sur af-blocker" "$TEST_TMP/calls.log" \
  || fail "repondre's wake-up mail did not name the fixed phrase 'répondu <lettre> sur <bead>'"

TESTS_RUN=$((TESTS_RUN + 1))
if door repondre af-blocker z --actor test-session >/dev/null 2>&1; then
  fail "repondre with an option that was never offered must refuse"
fi

TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-no-options '{"id":"af-no-options","status":"open","metadata":{},"notes":"","labels":[]}'
if door repondre af-no-options a --actor test-session >/dev/null 2>&1; then
  fail "repondre on a bead with no recorded options must refuse"
fi

# af-zkdvur: an answer is Benjamin's only when he gave it. With no --actor
# the door takes the session's own identity (BEADS_ACTOR, the actor bd itself
# signs with, then Gas City's session name), and refuses rather than guess.
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
# A request off the closed list (J3): an agent may decide it.
door benjamin af-blocker "$(jq 'del(.motif)' <<<"$COMPLETE_REQUEST")" >/dev/null || fail "a complete request should be accepted"
before=$(bead af-blocker)
if door repondre af-blocker a >/dev/null 2>&1; then
  fail "repondre with no actor must refuse instead of signing for Benjamin"
fi
[[ $(bead af-blocker) == "$before" ]] || fail "a refused repondre (no actor) wrote onto the bead"

TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
BEADS_ACTOR=po-factory-vm door repondre af-blocker a >/dev/null \
  || fail "repondre should take the session's BEADS_ACTOR"
[[ $(jq -r '.metadata["gc.escalation_response_actor"]' <<<"$(bead af-blocker)") == po-factory-vm ]] \
  || fail "repondre did not record the session that answered"
grep -Fq "po-factory-vm a répondu a sur af-blocker" "$TEST_TMP/calls.log" \
  || fail "the wake-up mail did not name the session that answered"
grep -Fq "Benjamin" "$TEST_TMP/calls.log" && fail "the wake-up mail of a session's answer names Benjamin"

TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
door benjamin af-blocker "$(jq 'del(.motif)' <<<"$COMPLETE_REQUEST")" >/dev/null || fail "a complete request should be accepted"
GC_SESSION_NAME=worker-7 door repondre af-blocker a >/dev/null \
  || fail "repondre should fall back on the Gas City session name"
[[ $(jq -r '.metadata["gc.escalation_response_actor"]' <<<"$(bead af-blocker)") == worker-7 ]] \
  || fail "repondre did not record the Gas City session that answered"

# --- J3.4 (ADR-0036 point 5): a gesture in Benjamin's name cites where -----
reset_beads
seed af-own '{"id":"af-own","status":"open","metadata":{},"notes":"","labels":[]}'
door benjamin af-own "$COMPLETE_REQUEST" >/dev/null || fail "a listed request should be accepted"
before=$(bead af-own)
TESTS_RUN=$((TESTS_RUN + 1))
for actor in benjamin Benjamin benjamin-hurand; do
  door repondre af-own a --actor "$actor" >/dev/null 2>&1 && fail "--actor $actor without --ref must refuse"
done
door repondre af-own a --actor benjamin --ref "il l'a dit" >/dev/null 2>&1 && fail "an unreadable --ref must refuse"
door repondre af-own a --actor benjamin --ref session:abc >/dev/null 2>&1 && fail "a too short session id must refuse"
door repondre af-own a --actor benjamin --ref github:https://example.com/x >/dev/null 2>&1 && fail "a non-GitHub url must refuse"
[[ $(bead af-own) == "$before" ]] || fail "a refused gesture wrote onto the bead"
TESTS_RUN=$((TESTS_RUN + 1))
door repondre af-own a --actor mayor >/dev/null 2>&1 && fail "an agent must not answer a request on the closed list"
BEADS_ACTOR=po-factory-vm door repondre af-own a >/dev/null 2>&1 && fail "a session must not answer a request on the closed list"
[[ $(bead af-own) == "$before" ]] || fail "a refused agent answer wrote onto the bead"
TESTS_RUN=$((TESTS_RUN + 1))
REF="github:https://github.com/saymyname-app/agent-factory/pull/898#issuecomment-123456"
door repondre af-own a --ref "$REF" --actor benjamin-hurand >/dev/null || fail "a referenced gesture must be accepted, flags in any order"
written=$(bead af-own)
[[ $(jq -r '.metadata["gc.escalation_response_ref"]' <<<"$written") == "$REF" ]] || fail "the reference must be recorded"
[[ $(jq -r '.metadata["gc.escalation_response_actor"]' <<<"$written") == benjamin ]] || fail "his logins are recorded as benjamin"
[[ $(jq -r '.metadata["gc.decided_by"] // "none"' <<<"$written") == none ]] || fail "his answer is not a delegated decision"
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-own '{"id":"af-own","status":"open","metadata":{},"notes":"","labels":[]}'
door benjamin af-own "$COMPLETE_REQUEST" >/dev/null || fail "a listed request should be accepted"
door repondre af-own a --actor benjamin --ref cockpit:tailscale-verified >/dev/null || fail "the Cockpit's reference must be accepted"

# --- list (read-only CLI) ---------------------------------------------------
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{"gc.needs_benjamin":"Irreversible production change"},"notes":"","labels":[]}'
seed af-proposal-1 '{"id":"af-proposal-1","status":"open","metadata":{},"notes":"","labels":["proposal"]}'
seed af-proposal-2 '{"id":"af-proposal-2","status":"open","metadata":{},"notes":"","labels":["proposal"]}'
out=$(door list) || fail "list should succeed"
grep -Fq "af-blocker — Irreversible production change" <<<"$out" \
  || { echo "$out" >&2; fail "list did not print the escalated bead and its reason"; }
grep -Fq "Pending proposals: 2" <<<"$out" \
  || { echo "$out" >&2; fail "list did not print the pending-proposal count"; }

# af-1al0t1: a NEEDS BENJAMIN stays visible whatever the bead's status -- a
# parked (blocked) or deferred bead in the main list, a closed bead in its
# own section (the close did not answer the question). A cleared one never.
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-parked '{"id":"af-parked","status":"blocked","metadata":{"gc.needs_benjamin":"Choisir une variante"},"notes":"","labels":[]}'
seed af-later '{"id":"af-later","status":"deferred","metadata":{"gc.needs_benjamin":"Question reportée"},"notes":"","labels":[]}'
seed af-shut '{"id":"af-shut","status":"closed","metadata":{"gc.needs_benjamin":"Question jamais montrée","gc.work_outcome":"blocked"},"notes":"","labels":[]}'
seed af-done '{"id":"af-done","status":"closed","metadata":{"gc.needs_benjamin":"none"},"notes":"","labels":[]}'
out=$(door list) || fail "list should succeed"
grep -Fq "af-parked — Choisir une variante" <<<"$out" \
  || { echo "$out" >&2; fail "list did not show a NEEDS BENJAMIN on a parked (blocked) bead"; }
grep -Fq "af-later — Question reportée" <<<"$out" \
  || { echo "$out" >&2; fail "list did not show a NEEDS BENJAMIN on a deferred bead"; }
grep -Fq "af-shut — Question jamais montrée" <<<"$out" \
  || { echo "$out" >&2; fail "list did not show an active NEEDS BENJAMIN on a closed bead"; }
closed_section=$(sed -n '/sur un bead fermé/,$p' <<<"$out")
grep -Fq "af-shut" <<<"$closed_section" \
  || { echo "$out" >&2; fail "list did not put the closed bead in its own section"; }
grep -Fq "af-parked" <<<"$closed_section" \
  && { echo "$out" >&2; fail "list put an unclosed bead in the closed section"; }
grep -Fq "af-done" <<<"$out" && { echo "$out" >&2; fail "list showed a cleared (none) NEEDS BENJAMIN"; }

# --- repondre reopens work parked (or closed) as blocked --------------------
# af-1al0t1: an answered NEEDS BENJAMIN on a ticket deliver-close parked
# (status blocked, gc.work_outcome=blocked) -- or closed as blocked before
# that fix -- puts it back in the ready pool, so a worker resumes it and its
# dependents stay gated until it is delivered.
ANSWERABLE_QUE_FAIRE='[{"option":"Variante B","consequence":"T22 suit B.","lettre":"b"}]'
for status in blocked closed; do
  TESTS_RUN=$((TESTS_RUN + 1))
  reset_beads
  seed af-t21 "$(jq -nc --arg s "$status" --arg q "$ANSWERABLE_QUE_FAIRE" '
    {id: "af-t21", status: $s,
     metadata: {"gc.needs_benjamin": "Choisir une variante", "gc.escalation_que_faire": $q,
                "gc.outcome": (if $s == "closed" then "pass" else "blocked" end),
                "gc.work_outcome": "blocked", "gc.blocked_classification": "repair",
                "gc.routed_to": "factory-worker", "gc.session_id": "af-wisp-old",
                "gc.session_name": "factory-worker-af-wisp-old", "gc.work_branch": "do-work/af-t21"},
     notes: "", labels: []}')"
  door repondre af-t21 b --actor test-session >/dev/null || fail "repondre on a $status-blocked ticket should succeed"
  written=$(bead af-t21)
  [[ $(jq -r '.status' <<<"$written") == open ]] \
    || fail "repondre did not reopen a $status ticket with gc.work_outcome=blocked: $written"
  [[ $(jq -r '.metadata | has("gc.work_outcome") or has("gc.outcome") or has("gc.blocked_classification")' <<<"$written") == false ]] \
    || fail "repondre left a stale blocked outcome on the reopened $status ticket: $written"
  # af-asymry: reopened without its route and session, it waits to be
  # launched again -- the worker launched for af-fv8ca4 took af-8fk8nz so.
  [[ $(jq -r '.metadata | has("gc.routed_to") or has("gc.session_id") or has("gc.session_name")' <<<"$written") == false ]] \
    || fail "repondre left the reopened $status ticket routed to the pool or tied to its old session: $written"
  [[ $(jq -r '.metadata["gc.work_branch"]' <<<"$written") == do-work/af-t21 ]] \
    || fail "repondre touched the reopened ticket's work branch: $written"
  [[ $(jq -r '.metadata["gc.needs_benjamin"]' <<<"$written") == none ]] \
    || fail "repondre did not clear NEEDS BENJAMIN on the $status ticket"
  grep -Fq "rouvert" "$TEST_TMP/calls.log" \
    || fail "repondre's Mayor mail did not say the $status ticket was reopened"
done

# A bead that was not blocked keeps its status: repondre is not a reopen door.
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-shipped "$(jq -nc --arg q "$ANSWERABLE_QUE_FAIRE" '
  {id: "af-shipped", status: "closed",
   metadata: {"gc.needs_benjamin": "Vieille question", "gc.escalation_que_faire": $q,
              "gc.work_outcome": "shipped"}, notes: "", labels: []}')"
door repondre af-shipped b --actor test-session >/dev/null || fail "repondre on a shipped bead should succeed"
[[ $(jq -r '.status' "$TEST_TMP/beads/af-shipped.json") == closed ]] \
  || fail "repondre reopened a bead that was delivered, not blocked"
[[ $(jq -r '.metadata["gc.work_outcome"]' "$TEST_TMP/beads/af-shipped.json") == shipped ]] \
  || fail "repondre touched the outcome of a delivered bead"

TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
out=$(door list) || fail "list on an empty city should succeed"
grep -Fq "(none)" <<<"$out" || { echo "$out" >&2; fail "list did not report an empty NEEDS BENJAMIN list"; }
grep -Fq "Pending proposals: 0" <<<"$out" || { echo "$out" >&2; fail "list did not report zero pending proposals"; }

# --- mayor-first, then sweep after 2h (fake clock) --------------------------
reset_beads
seed af-order '{"id":"af-order","status":"open","metadata":{},"notes":"","labels":[]}'
T0=1790000000
TESTS_RUN=$((TESTS_RUN + 1))
ESCALATION_DOOR_NOW=$T0 door mayor af-order "on-order-failed: dolt-remotes-patrol failing repeatedly" >/dev/null \
  || fail "mayor-first escalation should succeed"
[[ $(jq -r '.metadata["gc.escalation_mayor_paged_at"]' "$TEST_TMP/beads/af-order.json") != "" ]] \
  || fail "mayor-first did not stamp gc.escalation_mayor_paged_at"
grep -Fq 'mail send mayor' "$TEST_TMP/calls.log" || fail "mayor-first did not mail mayor"
[[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' "$TEST_TMP/beads/af-order.json") == none ]] \
  || fail "mayor-first must not touch gc.needs_benjamin"

# Before 2h: sweep must not escalate to Benjamin.
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
ESCALATION_DOOR_NOW=$((T0 + 3600)) door sweep >/dev/null || fail "sweep should succeed"
[[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' "$TEST_TMP/beads/af-order.json") == none ]] \
  || fail "sweep escalated to Benjamin before the 2h grace period elapsed"
grep -Fq 'mail send human' "$TEST_TMP/calls.log" && fail "sweep mailed Benjamin before 2h"

# At/after 2h (J3, ADR-0036): sweep reminds the Mayor once, stamps the
# page overdue, and never promotes it to Benjamin.
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
out=$(ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep) || fail "sweep should succeed at the 2h boundary"
written=$(bead af-order)
[[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' <<<"$written") == none ]] \
  || fail "sweep must never promote a Mayor page to Benjamin"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' <<<"$written") != none ]] \
  || fail "sweep did not stamp the overdue page"
[[ $out == *"SWEPT: af-order overdue"* ]] || { echo "$out" >&2; fail "sweep did not report the overdue page"; }
grep -Fq 'mail send human' "$TEST_TMP/calls.log" && fail "sweep mailed Benjamin"
grep -Fq 'mail send mayor' "$TEST_TMP/calls.log" || fail "sweep did not remind the Mayor"

# A second sweep must not remind again: the page is stamped overdue.
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
ESCALATION_DOOR_NOW=$((T0 + 10800)) door sweep >/dev/null || fail "a later sweep should still succeed"
grep -Fq 'mail send' "$TEST_TMP/calls.log" && fail "sweep reminded the Mayor twice about one page"

# A new page on the same bead after an answer starts a new clock.
TESTS_RUN=$((TESTS_RUN + 1))
door clear af-order >/dev/null || fail "clear should succeed"
ESCALATION_DOOR_NOW=$((T0 + 20000)) door mayor af-order "stuck again" >/dev/null || fail "a new page should succeed"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"]' "$TEST_TMP/beads/af-order.json") == none ]] \
  || fail "a new page must reset the overdue stamp"

# A Mayor-first escalation resolved before 2h (cleared) must never reach Benjamin.
reset_beads
seed af-pr '{"id":"af-pr","status":"open","metadata":{},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
ESCALATION_DOOR_NOW=$T0 door mayor af-pr "stuck PR" >/dev/null || fail "mayor-first should succeed"
door clear af-pr >/dev/null || fail "clear should succeed"
: >"$TEST_TMP/calls.log"
ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep >/dev/null || fail "sweep should succeed"
[[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' "$TEST_TMP/beads/af-pr.json") == none ]] \
  || fail "a resolved Mayor-first escalation must not be swept to Benjamin"
grep -Fq 'mail send human' "$TEST_TMP/calls.log" && fail "sweep mailed Benjamin for a resolved escalation"

# The sweep's cost follows actionable escalations, not every bead that
# ever carried one (af-io8tb7, 2026-10-09: 25 settled beads, one `gc bd show`
# each, 32 s for nothing due on an idle host, over the order's 60 s on a
# loaded one). A settled escalation keeps its key at "none" for ever.
reset_beads
for n in 1 2 3 4 5; do
  seed "af-settled$n" "$(jq -nc --arg id "af-settled$n" '
    {id: $id, status: "closed",
     metadata: {"gc.escalation_mayor_paged_at": "none", "gc.escalation_mayor_reason": "none",
                "gc.needs_benjamin": "none"},
     notes: "", labels: []}')"
done
seed af-promoted '{"id":"af-promoted","status":"open","metadata":{"gc.escalation_mayor_paged_at":"2026-09-01T00:00:00Z","gc.escalation_mayor_reason":"stuck PR","gc.needs_benjamin":"Déjà chez Benjamin"},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
out=$(ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep) || fail "sweep should succeed with nothing pending"
[[ $out == "SWEPT: nothing due" ]] || { echo "$out" >&2; fail "sweep with nothing pending should report nothing due"; }
[[ $(wc -l <"$TEST_TMP/calls.log") -eq 1 ]] && grep -q '^bd list .*--limit 0 ' "$TEST_TMP/calls.log" \
  || { cat "$TEST_TMP/calls.log" >&2; fail "sweep with nothing pending must cost one unlimited list and nothing else"; }

# One not-yet-due page among the settled ones needs no extra tracker read: the
# full list row already carries the age and pending state.
seed af-pending "$(jq -nc --arg paged "$(date -u -d "@$T0" +%Y-%m-%dT%H:%M:%SZ)" '
  {id: "af-pending", status: "open",
   metadata: {"gc.escalation_mayor_paged_at": $paged, "gc.escalation_mayor_reason": "stuck PR"},
   notes: "", labels: []}')"
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
ESCALATION_DOOR_NOW=$((T0 + 3600)) door sweep >/dev/null || fail "sweep should succeed with one page pending"
if grep -q '^bd show ' "$TEST_TMP/calls.log"; then
  cat "$TEST_TMP/calls.log" >&2
  fail "sweep re-read a not-yet-due page already present in the full list"
fi
TESTS_RUN=$((TESTS_RUN + 1))
ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep >/dev/null || fail "sweep should succeed on the pending page at 2h"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-pending.json") != none ]] \
  || fail "the pending page among settled ones must still be reminded at 2h"

# The periodic sweep is retryable work. If another escalation owns the door,
# it defers with the repository's explicit NOT RUN exit instead of reporting a
# chronic order failure about ordinary serialization.
TESTS_RUN=$((TESTS_RUN + 1))
exec 8>"$TEST_TMP/lock"
flock -n 8 || fail "the lock-contention check could not hold the fixture lock"
set +e
lock_out=$(GC_BIN="$FIXTURE" ED_BEAD_DIR="$TEST_TMP/beads" ED_CALL_LOG="$TEST_TMP/calls.log" \
  ESCALATION_DOOR_LOCK_FILE="$TEST_TMP/lock" ESCALATION_DOOR_LOCK_WAIT_SECONDS=0 \
  "$SCRIPT" sweep 2>&1)
lock_status=$?
set -e
exec 8>&-
[[ $lock_status -eq 75 ]] \
  || { echo "$lock_out" >&2; fail "a sweep contending for the door must defer with exit 75"; }

# A tracker that drops the list under load (Dolt "i/o timeout", af-tw0c9i)
# defers the pass the same way: nothing was read, nothing is lost.
TESTS_RUN=$((TESTS_RUN + 1))
down_gc="$TEST_TMP/down-gc"
cat >"$down_gc" <<DOWN
#!/usr/bin/env bash
if [[ \${1:-} == bd && \${2:-} == list ]]; then
  echo 'Error: search count issues: invalid connection' >&2
  exit 1
fi
exec "$FIXTURE" "\$@"
DOWN
chmod +x "$down_gc"
set +e
down_out=$(GC_BIN="$down_gc" ED_BEAD_DIR="$TEST_TMP/beads" ED_CALL_LOG="$TEST_TMP/calls.log" \
  ESCALATION_DOOR_LOCK_FILE="$TEST_TMP/lock" "$SCRIPT" sweep 2>&1)
down_status=$?
set -e
[[ $down_status -eq 75 && $down_out == *"SWEPT: NOT RUN"* ]] \
  || { echo "$down_out" >&2; fail "a sweep whose list the tracker dropped must defer with exit 75"; }

# Exit 75 is a deferral only because the order counts it as a cut pass.
TESTS_RUN=$((TESTS_RUN + 1))
order_exec=$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["order"]["exec"])' \
  "$ROOT/orders/escalation-door-sweep.toml")
[[ $order_exec == *"/bin/bounded-pass escalation-door-sweep "*"--deferred-exit 75 -- "*"/bin/escalation-door sweep" ]] \
  || fail "the escalation-door-sweep order must run the sweep through bounded-pass --deferred-exit 75: $order_exec"

# A loaded tracker must not make one due promotion consume the order's whole
# deadline while another, not-yet-due page waits behind it. The fixture blocks
# any sixth tracker call beyond this scenario's deterministic operation budget:
# full list + one action-time revalidation + update + mail.
reset_beads
seed af-due "$(jq -nc --arg paged "$(date -u -d "@$T0" +%Y-%m-%dT%H:%M:%SZ)" '
  {id: "af-due", status: "open",
   metadata: {"gc.escalation_mayor_paged_at": $paged, "gc.escalation_mayor_reason": "stuck PR"},
   notes: "", labels: []}')"
seed af-later "$(jq -nc --arg paged "$(date -u -d "@$((T0 + 3600))" +%Y-%m-%dT%H:%M:%SZ)" '
  {id: "af-later", status: "open",
   metadata: {"gc.escalation_mayor_paged_at": $paged, "gc.escalation_mayor_reason": "stuck PR"},
   notes: "", labels: []}')"
TESTS_RUN=$((TESTS_RUN + 1))
printf '0\n' >"$TEST_TMP/call-count"
set +e
out=$(ED_CALL_BUDGET=5 ED_CALL_COUNT_FILE="$TEST_TMP/call-count" ED_CALL_BUDGET_BLOCK_SECONDS=20 \
  GC_BIN="$FIXTURE" ED_BEAD_DIR="$TEST_TMP/beads" ED_CALL_LOG="$TEST_TMP/calls.log" \
  ESCALATION_DOOR_LOCK_FILE="$TEST_TMP/lock" ESCALATION_DOOR_NOW=$((T0 + 7200)) \
  timeout 5s "$SCRIPT" sweep 2>&1)
timed_status=$?
set -e
[[ $timed_status -eq 0 ]] \
  || { echo "$out" >&2; cat "$TEST_TMP/calls.log" >&2; fail "one due promotion exceeded the sweep's operation budget"; }
grep -Fq "SWEPT: af-due overdue" <<<"$out" \
  || { echo "$out" >&2; fail "the deadline check did not exercise a due promotion"; }
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-later.json") == none ]] \
  || fail "the deadline check reminded the page that was not due"

# A spent time budget starts no page and exits 0: the page waits for the next
# pass instead of the order being killed past its timeout (af-kvi78c).
reset_beads
seed af-due "$(jq -nc --arg paged "$(date -u -d "@$T0" +%Y-%m-%dT%H:%M:%SZ)" '
  {id: "af-due", status: "open",
   metadata: {"gc.escalation_mayor_paged_at": $paged, "gc.escalation_mayor_reason": "stuck PR"},
   notes: "", labels: []}')"
TESTS_RUN=$((TESTS_RUN + 1))
out=$(ESCALATION_DOOR_SWEEP_BUDGET_SECONDS=0 ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep) \
  || fail "a sweep with its budget spent exited non-zero: $out"
[[ $out == *"time budget (0s) spent, af-due"* ]] || { echo "$out" >&2; fail "a spent budget was not reported"; }
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-due.json") == none ]] \
  || fail "a sweep with its budget spent still reminded a page"
grep -Fq 'mail send' "$TEST_TMP/calls.log" && fail "a sweep with its budget spent still mailed"

# A bead the list returns without its metadata is read, never skipped: a
# pending page must not be lost to a thinner list.
TESTS_RUN=$((TESTS_RUN + 1))
thin_gc="$TEST_TMP/thin-gc"
cat >"$thin_gc" <<THIN
#!/usr/bin/env bash
if [[ \${1:-} == bd && \${2:-} == list ]]; then
  printf '%q ' "\$@" >>"\$ED_CALL_LOG"; printf '\\n' >>"\$ED_CALL_LOG"
  printf '[{"id":"af-thin"}]\\n'
  exit 0
fi
exec "$FIXTURE" "\$@"
THIN
chmod +x "$thin_gc"
reset_beads
seed af-thin '{"id":"af-thin","status":"open","metadata":{"gc.escalation_mayor_paged_at":"2026-09-01T00:00:00Z","gc.escalation_mayor_reason":"stuck PR"},"notes":"","labels":[]}'
GC_BIN="$thin_gc" ED_BEAD_DIR="$TEST_TMP/beads" ED_CALL_LOG="$TEST_TMP/calls.log" \
  ESCALATION_DOOR_LOCK_FILE="$TEST_TMP/lock" ESCALATION_DOOR_NOW=$((T0 + 7200)) "$SCRIPT" sweep >/dev/null \
  || fail "sweep should succeed on a list without metadata"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-thin.json") != none ]] \
  || fail "a pending page listed without its metadata must still be reminded"

# A page about the bead's own PR is resolved by that PR's verified merge: the
# sweep clears it instead of promoting it (af-53v22s, 2026-10-01: PR #360
# merged at 00:16 Paris, its "rejected 3 times" page reached Benjamin at
# 01:22 on a ticket already delivered).
reset_beads
MERGED_REASON="PR #360 rejected 3 times: required check 'Tests' failed after one retry"
seed af-shipped "$(jq -nc --arg reason "$MERGED_REASON" '
  {id: "af-shipped", status: "closed",
   metadata: {"gc.escalation_mayor_paged_at": "2026-09-01T00:00:00Z",
              "gc.escalation_mayor_reason": $reason,
              "gc.delivery_status": "merged", "gc.pr_number": 360},
   notes: "", labels: []}')"
# Same page on a merged ticket, but about another PR: not resolved by this merge.
seed af-otherpr "$(jq -nc '
  {id: "af-otherpr", status: "closed",
   metadata: {"gc.escalation_mayor_paged_at": "2026-09-01T00:00:00Z",
              "gc.escalation_mayor_reason": "PR #361 rejected 3 times: conflict",
              "gc.delivery_status": "merged", "gc.pr_number": 360},
   notes: "", labels: []}')"
# Same page, PR still open: not resolved.
seed af-stillred "$(jq -nc --arg reason "$MERGED_REASON" '
  {id: "af-stillred", status: "open",
   metadata: {"gc.escalation_mayor_paged_at": "2026-09-01T00:00:00Z",
              "gc.escalation_mayor_reason": $reason, "gc.pr_number": 360},
   notes: "", labels: []}')"
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep >/dev/null || fail "sweep should succeed on a page resolved by a merge"
written=$(bead af-shipped)
[[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' <<<"$written") == none ]] \
  || fail "a page about a PR that merged must not be promoted to Benjamin"
[[ $(jq -r '.metadata["gc.escalation_mayor_paged_at"]' <<<"$written") == none ]] \
  || fail "a page resolved by its merged PR must be cleared, not left to be swept again"
[[ $(jq -r '.notes' <<<"$written") == *"MAYOR FIRST RESOLVED"* ]] \
  || fail "clearing a page resolved by a merge must be traced in the bead's notes"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-otherpr.json") != none ]] \
  || fail "a page about another PR than the merged one must still be reminded to the Mayor"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-stillred.json") != none ]] \
  || fail "a page about a PR that is not merged must still be reminded to the Mayor"

# A page about a failing order is resolved once its bead is closed: the order
# opens a new bead if it fails again (af-drwmqm, 2026-10-22: three closed
# "convoy-advance failing" beads reached Benjamin after the fix had merged).
reset_beads
seed af-orderfixed "$(jq -nc '
  {id: "af-orderfixed", status: "closed",
   metadata: {"gc.escalation_mayor_paged_at": "2026-09-01T00:00:00Z",
              "gc.escalation_mayor_reason": "on-order-failed: convoy-advance failed 5 times",
              "gc.order_subject": "convoy-advance"},
   notes: "", labels: []}')"
seed af-orderopen "$(jq -nc '
  {id: "af-orderopen", status: "open",
   metadata: {"gc.escalation_mayor_paged_at": "2026-09-01T00:00:00Z",
              "gc.escalation_mayor_reason": "on-order-failed: convoy-advance failed 5 times",
              "gc.order_subject": "convoy-advance"},
   notes: "", labels: []}')"
TESTS_RUN=$((TESTS_RUN + 1))
ESCALATION_DOOR_NOW=$((T0 + 7200)) door sweep >/dev/null || fail "sweep should succeed on a closed order failure"
written=$(bead af-orderfixed)
[[ $(jq -r '.metadata["gc.needs_benjamin"] // "none"' <<<"$written") == none ]]   || fail "a closed order-failure bead must not be promoted to Benjamin"
[[ $(jq -r '.metadata["gc.escalation_mayor_paged_at"]' <<<"$written") == none ]]   || fail "the page of a closed order-failure bead must be cleared"
[[ $(jq -r '.metadata["gc.escalation_mayor_overdue_at"] // "none"' "$TEST_TMP/beads/af-orderopen.json") != none ]]   || fail "an order-failure bead still open must still be reminded to the Mayor"

# --- clear -------------------------------------------------------------------
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{"gc.needs_benjamin":"Cause"},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
door clear af-blocker >/dev/null || fail "clear should succeed"
[[ $(jq -r '.metadata["gc.needs_benjamin"]' "$TEST_TMP/beads/af-blocker.json") == none ]] \
  || fail "clear did not clear gc.needs_benjamin"
[[ $(jq -r '.notes' "$TEST_TMP/beads/af-blocker.json") == *"DECISION CLEARED"* ]] \
  || fail "clear did not trace the clearance in the bead's notes"
# af-mjfvwx: the note carries no date of its own; the Cockpit journal dates
# a clearance from this stamp ("date inconnue" without it).
[[ $(jq -r '.metadata["gc.escalation_cleared_at"] // ""' "$TEST_TMP/beads/af-blocker.json") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] \
  || fail "clear did not date the clearance (gc.escalation_cleared_at)"

# af-1al0t1: clearing the question of parked-blocked work reopens it too --
# otherwise it would stay parked with nobody left to answer.
TESTS_RUN=$((TESTS_RUN + 1))
reset_beads
seed af-parked '{"id":"af-parked","status":"blocked","metadata":{"gc.needs_benjamin":"Cause","gc.outcome":"blocked","gc.work_outcome":"blocked","gc.blocked_classification":"repair"},"notes":"","labels":[]}'
door clear af-parked >/dev/null || fail "clear on a parked bead should succeed"
[[ $(jq -r '.status' "$TEST_TMP/beads/af-parked.json") == open ]] \
  || fail "clear did not reopen a parked-blocked bead"
[[ $(jq -r '.metadata | has("gc.work_outcome")' "$TEST_TMP/beads/af-parked.json") == false ]] \
  || fail "clear left gc.work_outcome=blocked on the reopened bead"

TESTS_RUN=$((TESTS_RUN + 1))
if door clear af-does-not-exist >/dev/null 2>&1; then
  fail "clear on an unknown bead must refuse"
fi
TESTS_RUN=$((TESTS_RUN + 1))
if door clear 'not an id' >/dev/null 2>&1; then
  fail "clear with a malformed id must refuse"
fi

# --- the escalation mail names the exact command that clears it ------------
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
: >"$TEST_TMP/calls.log"
door benjamin af-blocker "$COMPLETE_REQUEST" >/dev/null || fail "benjamin should succeed"
grep -Fq 'clear af-blocker' "$TEST_TMP/calls.log" \
  || fail "the escalation mail must name escalation-door clear <bead>"

# --- malformed / unknown bead ids are refused for every write command ------
TESTS_RUN=$((TESTS_RUN + 1))
if door benjamin 'prose, not an id' "$COMPLETE_REQUEST" >/dev/null 2>&1; then
  fail "benjamin must refuse prose in place of a bead id"
fi
TESTS_RUN=$((TESTS_RUN + 1))
if door benjamin af-does-not-exist "$COMPLETE_REQUEST" >/dev/null 2>&1; then
  fail "benjamin on an unknown bead must refuse"
fi

# --- a long-lived child of one call never blocks the next call (af-wnj692) --
# `gc mail send --notify` leaves a detached nudge poller behind. If it
# inherits the door's lock fd it holds the flock for as long as it lives and
# every later escalation fails with "Could not acquire the escalation-door
# lock." -- an escalation to the operator can be lost that way.
reset_beads
seed af-blocker '{"id":"af-blocker","status":"open","metadata":{},"notes":"","labels":[]}'
seed af-next '{"id":"af-next","status":"open","metadata":{},"notes":"","labels":[]}'
TESTS_RUN=$((TESTS_RUN + 1))
POLLER_PIDS="$TEST_TMP/poller.pids"
: >"$POLLER_PIDS"
kill_pollers() {
  local pid
  while read -r pid; do kill "$pid" 2>/dev/null || true; done <"$POLLER_PIDS"
}
trap 'kill_pollers; rm -rf -- "$TEST_TMP"' EXIT
ED_MAIL_POLLER_PID_FILE="$POLLER_PIDS" door benjamin af-blocker "$COMPLETE_REQUEST" >/dev/null \
  || fail "benjamin should succeed while its mail leaves a poller behind"
poller=$(head -n1 "$POLLER_PIDS")
[[ -n $poller ]] && kill -0 "$poller" 2>/dev/null \
  || fail "the fixture did not leave a long-lived child behind: this check would prove nothing"
for fd in /proc/"$poller"/fd/*; do
  [[ $(readlink "$fd" 2>/dev/null || true) != "$TEST_TMP/lock" ]] \
    || fail "the child left behind by benjamin inherited the door's lock fd (${fd##*/})"
done
second_err=$(door mayor af-next "second escalation" 2>&1 >/dev/null) \
  || fail "a second door call failed while the first call's child was still alive: $second_err"
kill -0 "$poller" 2>/dev/null \
  || fail "the long-lived child died before the second call: this check would prove nothing"
[[ -n $(jq -r '.metadata["gc.escalation_mayor_paged_at"] // empty' "$TEST_TMP/beads/af-next.json") ]] \
  || fail "the second door call did not record its Mayor-first page"
kill_pollers

printf 'PASS: %d deterministic escalation-door checks\n' "$TESTS_RUN"
