---
lab6_change:
  id: CHG-20261209T200517Z
  candidate: "itsmlab.local/lab6-candidate:58f15bbf62c6"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "weights back to 100/0 in one call to Caddy admin API; svcdesk 2.0.0 is never restarted and keeps serving throughout"
  started: 2026-12-09T20:05:17Z
  finished: 2026-12-09T20:07:08Z
  outcome: promoted
  reason: "every step passed: both SLIs within their thresholds over at least 150 canary searches per step"
  actions:
    - {at: 2026-12-09T20:05:20Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-12-09T20:05:20Z, action: "set weights 95/5 (canary at 5 %)", autonomy: closed-loop}
    - {at: 2026-12-09T20:05:35Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 17 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:05:41Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 27 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:05:46Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:05:52Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:05:57Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:03Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:08Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:14Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:19Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:25Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:31Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:36Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:42Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:47Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:06:47Z, action: "set weights 50/50 (canary at 50 %)", autonomy: closed-loop}
    - {at: 2026-12-09T20:07:03Z, action: "read the canary's SLIs from Prometheus (step 2, 50 %: 238 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:07:08Z, action: "read the canary's SLIs from Prometheus (step 2, 50 %: 358 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-09T20:07:08Z, action: "set weights 0/100 (promote: every step passed)", autonomy: closed-loop}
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

While a candidate is being judged, users can lose requests only through the share of traffic it receives. At weight 10
the canary gets about 4 of the 40 searches a second, so a candidate that fails 30 to 60 percent of them costs
about 1 to 2.4 failures a second until the gate acts. The gate reads Prometheus every few seconds over a window of
10 to 20 seconds, so it reacts within about 15 seconds, which is roughly 20 to 40 failures, far below the ceiling of
150. A candidate that stops answering is caught because its searches stop arriving in Prometheus although the stable
build keeps receiving traffic. The rollback is one admin call that moves the weights from 90/10 to 100/0 without a
moment at 0/0, and the stable build is never restarted.
