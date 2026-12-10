---
lab6_change:
  id: CHG-20261210T160754Z
  candidate: "itsmlab.local/lab6-candidate:b11486594839"
  stable: "ghcr.io/swasik/svcdesk-v2-seeded:2.0.0"
  strategy: canary
  change_type: standard
  risk: low
  rollback_plan: "weights back to 100/0 in one call to Caddy admin API; svcdesk 2.0.0 is never restarted and keeps serving throughout"
  started: 2026-12-10T16:07:54Z
  finished: 2026-12-10T16:09:41Z
  outcome: promoted
  reason: "every step passed: both SLIs within their thresholds over at least 150 canary searches per step"
  actions:
    - {at: 2026-12-10T16:07:57Z, action: "start svcdesk-canary with the candidate at weight 0", autonomy: closed-loop}
    - {at: 2026-12-10T16:07:57Z, action: "set weights 95/5 (canary at 5 %)", autonomy: closed-loop}
    - {at: 2026-12-10T16:08:13Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 16 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:18Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 28 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:24Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:29Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:35Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:40Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:46Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:52Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:08:57Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:03Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:08Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:14Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:19Z, action: "read the canary's SLIs from Prometheus (step 1, 5 %: 40 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:20Z, action: "set weights 50/50 (canary at 50 %)", autonomy: closed-loop}
    - {at: 2026-12-10T16:09:35Z, action: "read the canary's SLIs from Prometheus (step 2, 50 %: 240 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:41Z, action: "read the canary's SLIs from Prometheus (step 2, 50 %: 340 searches, 0 5xx, 0 slow)", autonomy: read-only}
    - {at: 2026-12-10T16:09:41Z, action: "set weights 0/100 (promote: every step passed)", autonomy: closed-loop}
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
