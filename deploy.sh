#!/usr/bin/env bash
# ai-generated: 80% - the course skeleton's plumbing; Claude wrote the gate, the record text and the Stretch 2 flag path (set_flag_percent is the course's helper), thresholds come from deploy.config.yaml
#
# deploy-skeleton.sh - the plumbing of a Lab 6 deploy.sh, and NO gate.
#
# Copy it to deploy.sh at your repository root (chmod +x deploy.sh), then write the section marked
# "TODO: your gate". Everything above that marker is helpers: arguments and environment (R-12, R-13), reading
# deploy.config.yaml (R-07, R-11), Caddy's admin API (R-06, R-14), a Prometheus query, the canary (R-14) and the
# change record (R-23, R-24). Unchanged, the script rolls back every candidate: that is a constant strategy, and
# it fails L6-CORE-3.03 on the honest candidate.
#
#   ./deploy.sh <candidate image reference>          # e.g. ghcr.io/swasik/svcdesk-v2-seeded:2.1.0-rc.1
#
# Exit status (R-15): 0 = promoted, 3 = rolled back; 1 = the script failed (a run without an outcome).
#
# Run by the course (itsmlab release 6, itsmlab verify 6, the grader): inside the checker image, on your stack's
# network, with stdin at end-of-file and every variable of R-13 set. Run by hand: on your machine against the stack
# you started with `docker compose -f release/compose.yml up -d --wait`, with the defaults below. By hand it needs
# bash 4 or newer, curl, jq, yq v4 (https://github.com/mikefarah/yq) and docker with Compose v2, as the checker
# image has; nothing else. It never reads stdin: nobody is there to answer (R-12).
set -euo pipefail

if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "deploy.sh: needs bash 4 or newer (macOS ships 3.2: brew install bash, or run it with itsmlab release 6)" >&2
  exit 1
fi

# --- arguments ----------------------------------------------------------------------------------------------------
if [[ $# -ne 1 || -z ${1:-} || $1 == -* ]]; then
  echo "usage: ./deploy.sh <candidate image reference>" >&2
  exit 1
fi
CANDIDATE=$1                               # the reference exactly as given: it goes into CHANGE.md verbatim (R-25)

# --- environment (R-13); the defaults are for running by hand -----------------------------------------------------
# COMPOSE_FILE: the course sets your stack plus its override; use `docker compose` without -f and -p.
export COMPOSE_FILE=${COMPOSE_FILE:-release/compose.yml}
# COMPOSE_PROJECT_NAME: the course sets it. Unset, Compose takes `name:` from release/compose.yml (svcdesk-release
# in the template), which is the project `docker compose -f release/compose.yml up` started. Leave it unset by hand
# unless you started the stack with -p.
# PROMETHEUS_URL: the course sets http://prometheus:9090. By hand: the port release/compose.yml publishes.
PROMETHEUS_URL=${PROMETHEUS_URL:-http://127.0.0.1:${PROMETHEUS_PORT:-9090}}
# CADDY_ADMIN_URL: the course sets http://edge:2019. By hand it is unset, because the template does not publish the
# admin API on your machine (and should not: it can reconfigure the proxy). Unset, every admin call runs curl
# INSIDE the edge container, `docker compose exec -T edge curl http://127.0.0.1:2019/...`: the same API, reached
# from where it listens. Set it yourself only if you publish the port on loopback and point it there.
CADDY_ADMIN_URL=${CADDY_ADMIN_URL:-}
CADDY_SERVICE=${CADDY_SERVICE:-edge}       # the compose service that runs caddy:2.11.4 (exec mode only)
# RELEASE_RECORD_DIR: the course gives an empty directory per run. By hand: a new temporary directory, printed at
# the end (never under changes/: that is for the four runs `itsmlab verify 6 --save` records, R-26).
if [[ -z ${RELEASE_RECORD_DIR:-} ]]; then
  RELEASE_RECORD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/lab6-change.XXXXXX")
fi
RELEASE_STRATEGY=${RELEASE_STRATEGY:-canary}   # canary, or flag in Stretch 2's runs (R-31)
CONFIG_FILE=${CONFIG_FILE:-deploy.config.yaml}

# --- logging and time -----------------------------------------------------------------------------------------------
# Everything the script says goes to stderr, so that helpers can print values on stdout for $(...). The course keeps
# both streams as run.log (R-26): say what you read and what you decided, with the numbers.
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }        # ISO 8601 UTC with Z (R-23)
now_s() { date -u +%s; }
STARTED=$(now_utc)
STARTED_S=$(now_s)
elapsed_s() { echo $(( $(now_s) - STARTED_S )); }

# calc <expression>: floating-point arithmetic, which bash does not have.   calc '10 * (1 - 0.995)'  ->  0.05
calc() { awk "BEGIN { printf \"%.10g\n\", ($1) }"; }
# check <condition>: true when the awk condition holds.                     if check "$share > $threshold"; then ...
check() { awk "BEGIN { exit !($1) }"; }

# dur_seconds <Prometheus duration>: 45s -> 45, 1m30s -> 90, 500ms -> 0.5 (R-07: durations are Prometheus durations)
dur_seconds() {
  local d=$1 total=0 n u
  [[ $d =~ ^([0-9]+(ms|s|m|h|d|w|y))+$ ]] || die "not a Prometheus duration: '$d'"
  while [[ $d =~ ^([0-9]+)(ms|s|m|h|d|w|y)(.*)$ ]]; do
    n=${BASH_REMATCH[1]}; u=${BASH_REMATCH[2]}; d=${BASH_REMATCH[3]}
    case $u in
      ms) total=$(calc "$total + $n / 1000") ;;
      s) total=$(calc "$total + $n") ;;
      m) total=$(calc "$total + $n * 60") ;;
      h) total=$(calc "$total + $n * 3600") ;;
      d) total=$(calc "$total + $n * 86400") ;;
      w) total=$(calc "$total + $n * 604800") ;;
      y) total=$(calc "$total + $n * 31536000") ;;
    esac
  done
  echo "$total"
}

# --- tools ------------------------------------------------------------------------------------------------------------
for tool in curl jq yq docker awk; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is missing (R-12 lists what the checker image has; by hand, install it or use itsmlab release 6)"
done
yq --version 2>&1 | grep -q 'mikefarah' || die "yq is not mikefarah's yq v4 (https://github.com/mikefarah/yq): $(yq --version 2>&1 | head -n 1)"
docker compose version >/dev/null 2>&1 || die "docker compose (Compose v2) is missing"

# --- deploy.config.yaml (R-07, R-11) ----------------------------------------------------------------------------------
[[ -f $CONFIG_FILE ]] || die "$CONFIG_FILE not found: copy deploy.config.example.yaml to deploy.config.yaml and fill it in"

# cfg <path below lab6_deploy>: one value of the file, or an error when it is missing or null.
cfg() {
  local v
  v=$(yq -e ".lab6_deploy.$1" "$CONFIG_FILE" 2>/dev/null) || die "$CONFIG_FILE: lab6_deploy.$1 is missing or null (R-07)"
  printf '%s\n' "$v"
}

SLO_WINDOW=$(cfg slo.window)
AVAILABILITY_OBJECTIVE=$(cfg slo.availability.objective)
LATENCY_OBJECTIVE=$(cfg slo.latency.objective)
LATENCY_THRESHOLD_S=$(cfg slo.latency.threshold_seconds)
AVAILABILITY_MAX_BURN=$(cfg gate.availability.max_burn_rate)
LATENCY_MAX_BURN=$(cfg gate.latency.max_burn_rate)
MIN_REQUESTS=$(cfg gate.min_requests)
interval=$(cfg gate.interval)
INTERVAL_S=$(dur_seconds "$interval")
timeout=$(cfg timeout)
TIMEOUT_S=$(dur_seconds "$timeout")
mapfile -t STEP_WEIGHTS < <(yq '.lab6_deploy.steps[].weight' "$CONFIG_FILE")
mapfile -t step_durations < <(yq '.lab6_deploy.steps[].min_duration' "$CONFIG_FILE")
(( ${#STEP_WEIGHTS[@]} > 0 )) || die "$CONFIG_FILE: lab6_deploy.steps is empty (R-10)"
STEP_MIN_S=()                              # STEP_WEIGHTS[i] per cent for at least STEP_MIN_S[i] seconds
for d in "${step_durations[@]}"; do
  STEP_MIN_S+=("$(dur_seconds "$d")")
done
# Stretch 2 (R-31): in a flag run the steps are flag.steps (percent of searches on the flag), not weights
if [[ $RELEASE_STRATEGY == flag ]]; then
  FLAG_NAME=$(cfg flag.name)
  mapfile -t STEP_WEIGHTS < <(yq '.lab6_deploy.flag.steps[].percent' "$CONFIG_FILE")
  mapfile -t step_durations < <(yq '.lab6_deploy.flag.steps[].min_duration' "$CONFIG_FILE")
  (( ${#STEP_WEIGHTS[@]} > 0 )) || die "$CONFIG_FILE: lab6_deploy.flag.steps is empty (R-31)"
  STEP_MIN_S=()
  for d in "${step_durations[@]}"; do
    STEP_MIN_S+=("$(dur_seconds "$d")")
  done
fi

# time_left_s: seconds until your own deadline (lab6_deploy.timeout). The course kills the script at 180 s, and a
# killed run has no outcome (R-15): leave yourself the time to roll back and write the record.
time_left_s() { calc "$TIMEOUT_S - $(elapsed_s)"; }

# --- the stack ----------------------------------------------------------------------------------------------------------
# stack_curl <curl arguments...>: curl as seen from inside the stack's network. Run by the course the script is on
# that network already; by hand (CADDY_ADMIN_URL unset) it runs inside the edge container, which has curl.
stack_curl() {
  if [[ -n $CADDY_ADMIN_URL ]]; then
    curl "$@"
  else
    docker compose exec -T "$CADDY_SERVICE" curl "$@"
  fi
}

# caddy_admin <METHOD> <path> [<content type> <body>]: one call of Caddy's admin API; prints the answer.
caddy_admin() {
  local method=$1 path=$2 base=${CADDY_ADMIN_URL:-http://127.0.0.1:2019}
  local args=(-sS --fail-with-body --max-time 10 -X "$method")
  if [[ $# -ge 4 ]]; then
    args+=(-H "Content-Type: $3" --data-binary "$4")
  fi
  stack_curl "${args[@]}" "${base%/}$path"
}

# The stack as Compose resolves it (with the course's override, when the course runs the script).
STACK_JSON=$(docker compose config --format json) || die "docker compose config failed for COMPOSE_FILE=$COMPOSE_FILE"

# The Caddyfile is the one in release/compose.yml (the config named $CADDYFILE_CONFIG, as `docker compose config`
# resolves it); set_weights changes the numbers after weighted_round_robin and nothing else, so the stack's file
# and what the script loads never drift apart. Keep `admin 0.0.0.0:2019` in it: POST /load replaces the WHOLE
# configuration, the admin listener included, and without that line the admin API moves to the container's own
# localhost, where the course's runner no longer reaches it.
CADDYFILE_CONFIG=${CADDYFILE_CONFIG:-caddyfile}
CADDYFILE_TEMPLATE=$(jq -er --arg c "$CADDYFILE_CONFIG" '.configs[$c].content' <<<"$STACK_JSON") \
  || die "no config '$CADDYFILE_CONFIG' with inline content in the stack (R-01: configuration goes in through configs: content:)"
n=$(grep -cE 'weighted_round_robin([[:space:]]+[0-9]+)+' <<<"$CADDYFILE_TEMPLATE" || true)
[[ $n == 1 ]] || die "the Caddyfile must have exactly one 'lb_policy weighted_round_robin <weights>' line (it has $n)"

# caddyfile_with_weights <w1> <w2> ...: the stack's Caddyfile with these weights.
caddyfile_with_weights() {
  sed -E "s/weighted_round_robin([[:space:]]+[0-9]+)+/weighted_round_robin $*/" <<<"$CADDYFILE_TEMPLATE"
}

# get_weights: the weights Caddy runs now, space-separated in upstream order, e.g. "90 10".
# weights_by_upstream: the same as lines "<upstream> <weight>", e.g. "svcdesk-canary:8080 10".
WRR='[.. | objects | select(.handler? == "reverse_proxy" and .load_balancing.selection_policy.policy? == "weighted_round_robin")] | first // empty'
get_weights() {
  caddy_admin GET /config/ | jq -r "$WRR"' | .load_balancing.selection_policy.weights | map(tostring) | join(" ")'
}
weights_by_upstream() {
  caddy_admin GET /config/ \
    | jq -r "$WRR"' | [.upstreams, .load_balancing.selection_policy.weights] | transpose[] | "\(.[0].dial) \(.[1])"'
}

# set_weights <stable> <canary>: load the Caddyfile with these weights (whole numbers, in upstream order; a stack
# with a third upstream, such as Stretch 1's recipe, passes three). Refuses all-zero weights (R-06: Caddy 2.11.4
# then answers no request at all), then reads the weights back and fails unless Caddy runs exactly these.
set_weights() {
  local w sum=0 got body
  (( $# >= 2 )) || die "set_weights needs one weight per upstream, e.g. set_weights 90 10"
  for w in "$@"; do
    [[ $w =~ ^[0-9]+$ ]] || die "set_weights: '$w' is not a whole number"
    sum=$(( sum + w ))
  done
  (( sum > 0 )) || die "set_weights $*: refused - with every weight at 0 Caddy 2.11.4 answers no request at all (R-06)"
  body=$(caddyfile_with_weights "$@")
  [[ -n $body ]] || die "set_weights: empty Caddyfile"
  caddy_admin POST /load text/caddyfile "$body" >/dev/null \
    || { log "set_weights $*: Caddy refused the configuration"; return 1; }
  got=$(get_weights) || { log "set_weights $*: could not read the weights back"; return 1; }
  [[ $got == "$*" ]] || { log "set_weights $*: Caddy runs '$got'"; return 1; }
  log "weights now $*"
}

# start_canary <image>: put an image into svcdesk-canary, the one command R-14 allows for it. Only svcdesk-canary is
# recreated; it keeps whatever weight Caddy gives it (put it at 0 first). Waits until the new container answers
# /health. Your own requests to svcdesk-canary are not the users' (R-14), but a search you send counts towards the
# hang's onset like any other (RELEASE-SPEC.md R-30).
start_canary() {
  local image=$1 i
  CANARY_IMAGE=$image docker compose up -d --no-deps --wait svcdesk-canary >&2 \
    || { log "start_canary: compose could not start svcdesk-canary with $image"; return 1; }
  for i in $(seq 1 30); do
    if stack_curl -fsS --max-time 2 http://svcdesk-canary:8080/health >/dev/null 2>&1; then
      log "svcdesk-canary runs $image"
      return 0
    fi
    sleep 1
  done
  log "start_canary: svcdesk-canary did not answer /health within 30 s"
  return 1
}

# --- Prometheus -----------------------------------------------------------------------------------------------------
# prom_query <PromQL> [<time>]: one instant query against your Prometheus, evaluated now or at <time> (Unix seconds).
# The query must return exactly one number (use sum(...) around a vector). Prints it and returns:
#   0  a number (possibly +Inf);
#   1  Prometheus did not answer, refused the query, or returned more than one series;
#   2  NO DATA: an empty result, or NaN (0 divided by 0: nothing to count yet).
# 2 is not a pass and not a failure: what it means for your gate is your decision (the empty-data case, R-28).
# Under set -e, call it inside `if` or with `||`, never bare:
#   if share=$(prom_query "$q"); then ...; else rc=$?; ...; fi
# Two numbers that belong together - a count and its 5xx or its le bucket - must come from the same scrape: read them
# in one query, or give every query of one look the same <time>, a second or two in the past (trap 4):
#   at=$(( $(now_s) - 2 )); n=$(prom_query "$q_all" "$at") && bad=$(prom_query "$q_5xx" "$at") || ...
prom_query() {
  local body n value
  local -a at=()
  [[ -n ${2:-} ]] && at=(--data-urlencode "time=$2")
  body=$(curl -sS --fail-with-body --max-time 5 "${PROMETHEUS_URL%/}/api/v1/query" --data-urlencode "query=$1" \
    ${at[@]+"${at[@]}"} 2>&1) \
    || { log "prom_query: no answer from $PROMETHEUS_URL, or an error: ${body:0:300}"; return 1; }
  [[ $(jq -r '.status' <<<"$body" 2>/dev/null) == success ]] \
    || { log "prom_query: ${body:0:300}"; return 1; }
  case $(jq -r '.data.resultType' <<<"$body") in
    scalar) value=$(jq -r '.data.result[1]' <<<"$body") ;;
    vector)
      n=$(jq '.data.result | length' <<<"$body")
      (( n == 0 )) && return 2
      (( n == 1 )) || { log "prom_query: $n series, expected one (aggregate with sum): $1"; return 1; }
      value=$(jq -r '.data.result[0].value[1]' <<<"$body") ;;
    *) log "prom_query: a range or string result, expected one number: $1"; return 1 ;;
  esac
  [[ $value == NaN ]] && return 2
  printf '%s\n' "$value"
}

# --- the feature flag (Stretch 2, R-31) -----------------------------------------------------------------------------
# set_flag_percent <0-100>: the course's helper. 0 = dark (the candidate serves 2.0.0's path on every search),
# 100 = every search takes the candidate's path. It writes a fresh flags.json with flagd's fractional targeting,
# makes it world-readable (flagd runs as user 65532) and copies it into the container; flagd notices within about a
# second. A file flagd cannot read makes it stop watching for good, and a file with an old modification time is not
# reloaded: so always copy a freshly written file, as here.
set_flag_percent() {
  local p=$1 f
  [[ $p =~ ^[0-9]+$ ]] && (( p <= 100 )) || die "set_flag_percent: '$p' is not a whole number from 0 to 100"
  f=$(mktemp)
  jq -n --argjson p "$p" '{flags: {"svcdesk-2-1": {state: "ENABLED", variants: {on: true, off: false},
    defaultVariant: "off", targeting: {fractional: [["on", $p], ["off", (100 - $p)]]}}}}' >"$f"
  chmod 644 "$f"
  if ! docker compose cp "$f" flagd:/etc/flagd/flags.json >/dev/null 2>&1; then
    rm -f "$f"
    log "set_flag_percent $p: docker compose cp into flagd failed"
    return 1
  fi
  rm -f "$f"
  log "flag svcdesk-2-1 on for $p % of searches"
}

# --- the change record (R-23, R-24, R-27) ---------------------------------------------------------------------------
# Your decisions about this change, the same for every run. The record check accepts only the values listed.
CHANGE_TYPE=standard             # standard | normal | emergency
RISK=low                         # low | medium | high
ROLLBACK_PLAN="weights back to 100/0 in one call to Caddy admin API; svcdesk 2.0.0 is never restarted and keeps serving throughout"

STABLE_IMAGE=$(jq -r '.services["svcdesk-stable"].image // empty' <<<"$STACK_JSON")
[[ -n $STABLE_IMAGE ]] || die "the stack has no service svcdesk-stable (R-01)"

ACTIONS=()
RECORD_WRITTEN=0

# yaml_str <text>: a quoted YAML string (a JSON string is one).
yaml_str() { jq -Rn --arg s "$1" '$s'; }

# record_action <autonomy> <what the script did> [<approval>]: one entry of `actions`, stamped now. The autonomy
# ladder of Lecture 6: read-only, suggest, approve-then-act, closed-loop. approve-then-act needs the approval that
# existed before the run (a change ticket, a CAB decision): nobody can approve during it (R-24).
record_action() {
  local autonomy=$1 text=$2 approval=${3:-} entry
  case $autonomy in
    read-only|suggest|approve-then-act|closed-loop) ;;
    *) die "record_action: autonomy '$autonomy' is not one of read-only, suggest, approve-then-act, closed-loop" ;;
  esac
  entry="{at: $(now_utc), action: $(yaml_str "$text"), autonomy: $autonomy"
  if [[ $autonomy == approve-then-act ]]; then
    [[ ${#approval} -ge 5 ]] || die "record_action: approve-then-act needs the approval it acts on (R-24)"
    entry+=", approval: $(yaml_str "$approval")"
  fi
  ACTIONS+=("$entry}")
  log "action [$autonomy] $text"
}

# record_body: the prose below the front matter, read by the lecturer (R-27). Write yours: it is the same reasoning
# for every run, and you may add what this run saw (the variables of the script are in scope).
record_body() {
  cat <<'EOF'
# Change record

## Why this change type

I classify this as a standard change. The procedure is fixed and written down (deploy.sh and deploy.config.yaml are
reviewed in git), it changes exactly two things - which image svcdesk-canary runs and the routing weights - and
every run uses the same plan: the candidate is held at a small weight and judged against the SLO before it gets more.
That is what a pre-authorised, low-risk, well-understood change looks like. It would become a normal change if the
thresholds, the steps or the SLO behind them changed, because then the risk is new and a person should assess it, and
an emergency change if a release had to skip the canary steps.

## Risk and what bounds it

While a candidate is being judged, users can lose requests only through the share of traffic it receives. At weight 5
the canary gets about 2 of the 40 searches a second, so a candidate that fails 30 to 60 percent of them costs
about 0.6 to 1.2 failures a second until the gate acts. The gate reads Prometheus every few seconds over a window of
10 to 20 seconds, so it reacts within about 15 seconds, which is roughly 10 to 20 failures, far below the ceiling of
150. A candidate that stops answering is caught because its searches stop arriving in Prometheus although the stable
build keeps receiving traffic. The rollback is one admin call that moves the weights from 95/5 to 100/0 without a
moment at 0/0, and the stable build is never restarted.
EOF
}

# write_record <promoted|rolled-back> <reason>: $RELEASE_RECORD_DIR/CHANGE.md with R-23's front matter.
write_record() {
  local outcome=$1 reason=$2 finished a
  finished=$(now_utc)
  case $CHANGE_TYPE in standard|normal|emergency) ;; *) log "WARNING: change_type '$CHANGE_TYPE' is not standard, normal or emergency" ;; esac
  case $RISK in low|medium|high) ;; *) log "WARNING: risk '$RISK' is not low, medium or high" ;; esac
  (( ${#ROLLBACK_PLAN} >= 20 )) || log "WARNING: rollback_plan is shorter than 20 characters"
  (( ${#reason} >= 10 )) || log "WARNING: reason is shorter than 10 characters"
  (( ${#ACTIONS[@]} >= 3 )) || log "WARNING: ${#ACTIONS[@]} actions recorded; R-24 wants at least three"
  mkdir -p "$RELEASE_RECORD_DIR"
  {
    echo "---"
    echo "lab6_change:"
    echo "  id: CHG-${STARTED//[-:]/}"
    echo "  candidate: $(yaml_str "$CANDIDATE")"
    echo "  stable: $(yaml_str "$STABLE_IMAGE")"
    echo "  strategy: $RELEASE_STRATEGY"
    echo "  change_type: $CHANGE_TYPE"
    echo "  risk: $RISK"
    echo "  rollback_plan: $(yaml_str "$ROLLBACK_PLAN")"
    echo "  started: $STARTED"
    echo "  finished: $finished"
    echo "  outcome: $outcome"
    echo "  reason: $(yaml_str "$reason")"
    echo "  actions:"
    for a in "${ACTIONS[@]}"; do
      echo "    - $a"
    done
    echo "---"
    record_body
  } >"$RELEASE_RECORD_DIR/CHANGE.md"
  RECORD_WRITTEN=1
  log "record: $RELEASE_RECORD_DIR/CHANGE.md"
}

# finish <promoted|rolled-back> <reason>: write the record and exit 0 or 3 (R-15). Call it only once the routing it
# reports is in place. In a canary run it checks Caddy first - promoted: every upstream but svcdesk-canary at 0;
# rolled back: svcdesk-canary at 0 - and exits 1, a run without an outcome, when the weights disagree.
finish() {
  local outcome=$1 reason=$2 weights canary others
  case $outcome in promoted|rolled-back) ;; *) die "finish: the outcome is promoted or rolled-back, not '$outcome'" ;; esac
  if [[ $RELEASE_STRATEGY == canary ]]; then
    weights=$(weights_by_upstream) || die "finish: could not read Caddy's weights"
    canary=$(awk '$1 == "svcdesk-canary:8080" { print $2 }' <<<"$weights")
    others=$(awk '$1 != "svcdesk-canary:8080" { s += $2 } END { print s + 0 }' <<<"$weights")
    if [[ $outcome == promoted ]] && ! (( ${canary:-0} > 0 && others == 0 )); then
      die "finish promoted, but Caddy's weights are: $(tr '\n' ' ' <<<"$weights")- the stable build still takes requests"
    fi
    if [[ $outcome == rolled-back ]] && (( ${canary:-0} != 0 )); then
      die "finish rolled-back, but Caddy's weights are: $(tr '\n' ' ' <<<"$weights")- the candidate still takes requests"
    fi
  fi
  write_record "$outcome" "$reason"
  log "outcome: $outcome - $reason ($(elapsed_s) s)"
  if [[ $outcome == promoted ]]; then exit 0; else exit 3; fi
}

on_exit() {
  local rc=$?
  if (( RECORD_WRITTEN == 0 )); then
    log "exited with status $rc before finish: no record, no outcome (R-15, R-23)"
  fi
}
trap on_exit EXIT

log "candidate $CANDIDATE, stable $STABLE_IMAGE, strategy $RELEASE_STRATEGY"
log "config: SLO window $SLO_WINDOW; availability $AVAILABILITY_OBJECTIVE (max burn $AVAILABILITY_MAX_BURN);" \
    "latency $LATENCY_OBJECTIVE under ${LATENCY_THRESHOLD_S}s (max burn $LATENCY_MAX_BURN);" \
    "min_requests $MIN_REQUESTS; interval ${INTERVAL_S}s; timeout ${TIMEOUT_S}s;" \
    "steps ${STEP_WEIGHTS[*]} % for ${STEP_MIN_S[*]} s"
log "Prometheus $PROMETHEUS_URL; Caddy admin ${CADDY_ADMIN_URL:-via docker compose exec $CADDY_SERVICE}"

# =====================================================================================================================
# The gate (RELEASE-SPEC.md R-09, R-10, R-15, R-19 to R-22, R-30)
# =====================================================================================================================
# The thresholds are burn rates of the SLO in deploy.config.yaml: a step fails when the canary's bad share is above
# max_burn_rate x (1 - objective) AND there are enough bad searches to tell it from the floor kb-index puts under
# every build. The minimum counts below are the gate's own: see BLAST-RADIUS.md for the arithmetic.
AVAIL_THRESHOLD=$(calc "$AVAILABILITY_MAX_BURN * (1 - $AVAILABILITY_OBJECTIVE)")
LATENCY_THRESHOLD=$(calc "$LATENCY_MAX_BURN * (1 - $LATENCY_OBJECTIVE)")
MIN_BAD_5XX=5          # 5xx searches a step needs before a share above the threshold counts
MIN_BAD_SLOW=12        # searches over the latency threshold, likewise
STARVED_RATIO=0.25     # the canary got less than this share of the searches its weight predicts: it stopped answering
MIN_EXPECTED=20        # ... judged only when the weight predicts at least this many searches in the window
GRACE_S=10             # shortest window: two scrapes at 5 s (a range needs two samples)
MAX_WIN_S=20           # longest window for "recent": it must fit inside the shortest step (20 s)
LOOK_BACK_S=3          # every number of one look is read at now - 3 s, from one scrape
SAFETY_S=8             # roll back when less than this is left of lab6_deploy.timeout
NO_SIGNAL_S=25         # a canary that has shown no search at all after this long in a step is dead, not slow to scrape
LE=$LATENCY_THRESHOLD_S
[[ $LE == *.* ]] || LE="$LE.0"
# Stretch 2: in a flag run the gate judges only the searches that took the candidate's path (variant "on"); the
# canary's total searches (both variants) tell how many of them the flag percent predicts. In a canary run the
# flag is on for every request, so nothing changes there.
VAR_M=""
if [[ $RELEASE_STRATEGY == flag ]]; then
  VAR_M=', feature_flag_variant="on"'
  MIN_EXPECTED=10    # at 5 % of ~40 searches a second a 10 s window predicts only ~20 on-searches: judge from 10
fi          # Prometheus 3 stores le="0.3" and le="1.0"

SEL_C='job="svcdesk", track="canary", http_route="/kb/search"'
SEL_S='job="svcdesk", track="stable", http_route="/kb/search"'

pct() { awk "BEGIN { printf \"%.1f\", 100 * ($1) }"; }
whole() { awk "BEGIN { printf \"%.0f\", ($1) }"; }

# count_q <selector> <count|bucket> <extra matcher> <window s> <at>: increase of one counter over the window, 0 when empty.
count_q() {
  prom_query "sum(increase(http_server_request_duration_seconds_$2{$1$3}[$4s])) or vector(0)" "$5"
}

# look <window s> <cumulative window s>: reads the canary's searches, its 5xx, its searches over the threshold and the
# stable build's searches over one window, and the canary's searches over the whole step so far, all at the same
# instant. Sets N BAD SLOW N_STABLE NCUM N10 NS10; returns 1 when Prometheus did not answer.
look() {
  local win=$1 cum=$2 at good
  at=$(( $(now_s) - LOOK_BACK_S ))
  N=$(count_q "$SEL_C" count "$VAR_M" "$win" "$at") || return 1
  BAD=$(count_q "$SEL_C" count ", http_response_status_code=~\"5..\"$VAR_M" "$win" "$at") || return 1
  good=$(count_q "$SEL_C" bucket ", le=\"$LE\"$VAR_M" "$win" "$at") || return 1
  N_STABLE=$(count_q "$SEL_S" count "" "$win" "$at") || return 1
  NCUM=$(count_q "$SEL_C" count "$VAR_M" "$cum" "$at") || return 1
  N10=$(count_q "$SEL_C" count "$VAR_M" "$GRACE_S" "$at") || return 1         # the starvation check uses the shortest window:
  NS10=$(count_q "$SEL_S" count "" "$GRACE_S" "$at") || return 1        # a hang shows up in 10 s, not in 20
  if [[ $RELEASE_STRATEGY == flag ]]; then
    NT=$(count_q "$SEL_C" count "" "$win" "$at") || return 1             # all the canary's searches, on and off
    NT10=$(count_q "$SEL_C" count "" "$GRACE_S" "$at") || return 1
  fi
  SLOW=$(calc "$N - $good")
  if check "$SLOW < 0"; then SLOW=0; fi
}

# roll_back <reason>: one call from the current weights to 100/0 (never through 0/0), then the record.
roll_back() {
  local reason=$1
  log "ROLL BACK: $reason"
  if [[ $RELEASE_STRATEGY == flag ]]; then
    set_flag_percent 0 || set_flag_percent 0 || die "could not roll back: flagd did not take the flag twice"
    record_action closed-loop "set flag svcdesk-2-1 to 0 % (roll back): ${reason:0:80}"
  else
    set_weights 100 0 || set_weights 100 0 || die "could not roll back: Caddy refused the weights twice"
    record_action closed-loop "set weights 100/0 (roll back): ${reason:0:90}"
  fi
  finish rolled-back "$reason"
}

log "gate: availability fails above $(pct "$AVAIL_THRESHOLD") % with at least $MIN_BAD_5XX 5xx; latency fails above" \
    "$(pct "$LATENCY_THRESHOLD") % over ${LATENCY_THRESHOLD_S}s with at least $MIN_BAD_SLOW slow; starved below" \
    "$(pct "$STARVED_RATIO") % of the expected searches (when at least $MIN_EXPECTED expected)"

# 1. the candidate goes into svcdesk-canary while its weight is 0
set_weights 100 0 || die "could not set the weights to 100/0 before starting the candidate"
if ! start_canary "$CANDIDATE"; then
  record_action closed-loop "tried to start svcdesk-canary with the candidate at weight 0"
  roll_back "the candidate did not start or did not answer /health"
fi
record_action closed-loop "start svcdesk-canary with the candidate at weight 0"

# 1b. flag run: the flag goes off first (the candidate behaves as 2.0.0), only then does the canary take all traffic
if [[ $RELEASE_STRATEGY == flag ]]; then
  set_flag_percent 0 || roll_back "could not switch the flag off before the candidate takes traffic"
  record_action closed-loop "set flag svcdesk-2-1 to 0 % (dark: the candidate serves 2.0.0's path)"
  sleep 2                                                # flagd notices a new file within about a second
  set_weights 0 100 || roll_back "could not route traffic to the dark candidate"
  record_action closed-loop "set weights 0/100 (the candidate serves everything, flag off)"
fi

# 2. the steps
for i in "${!STEP_WEIGHTS[@]}"; do
  w=${STEP_WEIGHTS[$i]}
  min_s=${STEP_MIN_S[$i]}
  if [[ $RELEASE_STRATEGY == flag ]]; then
    set_flag_percent "$w" || roll_back "could not set the flag to $w %"
    record_action closed-loop "set flag svcdesk-2-1 to $w % (candidate path on $w % of searches)"
  else
    set_weights $(( 100 - w )) "$w" || roll_back "could not set the weights $(( 100 - w ))/$w"
    record_action closed-loop "set weights $(( 100 - w ))/$w (canary at $w %)"
  fi
  step_start=$(now_s)
  prom_fails=0
  canary_seen=0          # 1 once Prometheus has shown a search on the canary in this step
  while true; do
    sleep "$INTERVAL_S"
    if check "$(time_left_s) < $SAFETY_S"; then
      roll_back "deadline: ${TIMEOUT_S}s is nearly over and step $(( i + 1 )) at $w % has not passed"
    fi
    el=$(( $(now_s) - step_start ))
    avail=$(( el - LOOK_BACK_S ))
    (( avail >= GRACE_S )) || continue                  # the window must lie inside this step
    win=$(( avail < MAX_WIN_S ? avail : MAX_WIN_S ))
    if ! look "$win" "$avail"; then
      prom_fails=$(( prom_fails + 1 ))
      log "look failed ($prom_fails): no usable answer from Prometheus"
      (( prom_fails < 3 )) || roll_back "Prometheus gave no usable answer three looks in a row: a gate that cannot see does not promote"
      continue
    fi
    prom_fails=0
    if check "$NCUM > 0"; then canary_seen=1; fi
    up=$(prom_query 'min(up{job="svcdesk", track="canary"}) or vector(0)' "$(( $(now_s) - LOOK_BACK_S ))") || up="?"
    if [[ $RELEASE_STRATEGY == flag ]]; then
      exp=$(calc "$NT * $w / 100")                        # the on-searches the flag percent predicts, of all the canary's
    else
      exp=$(calc "$N_STABLE * $w / (100 - $w)")           # the canary searches this weight predicts, from the stable build's
    fi
    bad_share=0; slow_share=0
    if check "$N > 0"; then
      bad_share=$(calc "$BAD / $N")
      slow_share=$(calc "$SLOW / $N")
    fi
    log "step $(( i + 1 )) at $w %, ${el}s in, window ${win}s: canary $(whole "$N") searches (expected ~$(whole "$exp")), 5xx $(whole "$BAD") = $(pct "$bad_share") %, slow $(whole "$SLOW") = $(pct "$slow_share") %; step total $(whole "$NCUM") searches; canary target up=$up"
    record_action read-only "read the canary's SLIs from Prometheus (step $(( i + 1 )), $w %: $(whole "$N") searches, $(whole "$BAD") 5xx, $(whole "$SLOW") slow)"
    if check "$BAD >= $MIN_BAD_5XX && $bad_share > $AVAIL_THRESHOLD"; then
      roll_back "availability: $(whole "$BAD") of $(whole "$N") canary searches failed ($(pct "$bad_share") %) against a $(pct "$AVAIL_THRESHOLD") % threshold at weight $w"
    fi
    if check "$SLOW >= $MIN_BAD_SLOW && $slow_share > $LATENCY_THRESHOLD"; then
      roll_back "latency: $(whole "$SLOW") of $(whole "$N") canary searches were slower than ${LATENCY_THRESHOLD_S}s ($(pct "$slow_share") %) against a $(pct "$LATENCY_THRESHOLD") % threshold at weight $w"
    fi
    if [[ $RELEASE_STRATEGY == flag ]]; then
      exp10=$(calc "$NT10 * $w / 100")
    else
      exp10=$(calc "$NS10 * $w / (100 - $w)")
    fi
    if (( canary_seen )); then
      # Prometheus has shown this canary answering and now it does not: it stopped (a hang), judged over the shortest window
      if check "$exp10 >= $MIN_EXPECTED && $N10 < $STARVED_RATIO * $exp10"; then
        roll_back "no data: the canary got $(whole "$N10") searches in ${GRACE_S}s where its weight $w % predicts about $(whole "$exp10") - its searches stopped arriving"
      fi
    elif (( el >= NO_SIGNAL_S )) && check "$exp10 >= $MIN_EXPECTED"; then
      # never seen at all: right after the swap Prometheus can lag behind a fresh container, so wait, but not forever
      roll_back "no data at all: ${el}s into the step Prometheus has not shown one search on the canary, where its weight $w % predicts about $(whole "$exp10") per ${GRACE_S}s"
    fi
    if (( el >= min_s )) && check "$NCUM >= $MIN_REQUESTS"; then
      log "step $(( i + 1 )) passed: $(whole "$NCUM") canary searches in $el s at $w %"
      break
    fi
  done
done

# 3. every step passed: promote in one call
if [[ $RELEASE_STRATEGY == flag ]]; then
  set_flag_percent 100 || die "could not promote: flagd did not take the flag at 100 %"
  record_action closed-loop "set flag svcdesk-2-1 to 100 % (promote: every step passed)"
else
  set_weights 0 100 || die "could not promote: Caddy refused the weights 0/100"
  record_action closed-loop "set weights 0/100 (promote: every step passed)"
fi
finish promoted "every step passed: both SLIs within their thresholds over at least $MIN_REQUESTS canary searches per step"
