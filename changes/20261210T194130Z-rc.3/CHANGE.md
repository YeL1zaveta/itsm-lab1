---
lab6_change:
  id: CHG-20261210T194130Z
  candidate: "itsmlab.local/lab6-candidate:f90f22278715"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "weights back to 100/0 in one call to Caddy admin API; svcdesk 2.0.0 is never restarted and keeps serving throughout"
  started: 2026-12-10T19:41:30Z
  finished: 2026-12-10T19:42:02Z
  outcome: rolled-back
  reason: "latency: 16 of 39 canary searches were slower than 0.3s (41.4 %) against a 10.0 % threshold at weight 5"
  actions:
    - {at: 2026-12-10T19:41:36Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-12-10T19:41:36Z, action: "set weights 95/5 (canary at 5 %)", autonomy: closed-loop}
    - {at: 2026-12-10T19:41:51Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 16 searches, 0 5xx, 9 slow)", autonomy: read-only}
    - {at: 2026-12-10T19:41:57Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 26 searches, 0 5xx, 10 slow)", autonomy: read-only}
    - {at: 2026-12-10T19:42:02Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 39 searches, 0 5xx, 16 slow)", autonomy: read-only}
    - {at: 2026-12-10T19:42:02Z, action: "set weights 100/0 (roll back): latency: 16 of 39 canary searches were slower than 0.3s (41.4 %) against a 10.0 % threshol", autonomy: closed-loop}
---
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
