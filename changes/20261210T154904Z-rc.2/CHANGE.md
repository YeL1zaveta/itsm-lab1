---
lab6_change:
  id: CHG-20261210T154904Z
  candidate: "itsmlab.local/lab6-candidate:94724efe1d4e"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: flag
  change_type: standard
  risk: low
  rollback_plan: "weights back to 100/0 in one call to Caddy admin API; svcdesk 2.0.0 is never restarted and keeps serving throughout"
  started: 2026-12-10T15:49:04Z
  finished: 2026-12-10T15:50:54Z
  outcome: promoted
  reason: "every step passed: both SLIs within their thresholds over at least 150 canary searches per step"
  actions:
    - {at: 2026-12-10T15:49:07Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-12-10T15:49:07Z, action: "set flag svcdesk-2-1 to 0 % (dark: the candidate serves 2.0.0's path)", autonomy: closed-loop}
    - {at: 2026-12-10T15:49:09Z, action: "set weights 0/100 (the candidate serves everything, flag off)", autonomy: closed-loop}
    - {at: 2026-12-10T15:49:10Z, action: "set flag svcdesk-2-1 to 5 % (candidate path on 5 % of searches)", autonomy: closed-loop}
    - {at: 2026-12-10T15:49:25Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 21 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:49:31Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 28 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:49:36Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 33 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:49:42Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 24 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:49:48Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 29 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:49:53Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 29 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:49:59Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 41 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:04Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 44 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:10Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 44 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:16Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 43 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:21Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 47 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:27Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 47 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:33Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 52 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:33Z, action: "set flag svcdesk-2-1 to 50 % (candidate path on 50 % of searches)", autonomy: closed-loop}
    - {at: 2026-12-10T15:50:48Z, action: "read the canary's SLIs from Prometheus (step 2, 50 %: 209 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:54Z, action: "read the canary's SLIs from Prometheus (step 2, 50 %: 320 searches, 2 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T15:50:54Z, action: "set flag svcdesk-2-1 to 100 % (promote: every step passed)", autonomy: closed-loop}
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
