# API availability watchdog

Production, both data hosts. Application versions unchanged. This service supplements
Patroni and the ownership guard. It cannot start the standby application, elect a
writer, promote PostgreSQL directly, or change DNS. No client build or migration.

Both hosts independently read the current leader and timeline, then check its
private Caddy API origin /ready including PostgreSQL and Valkey. This measures
the common application path. Public DNS, TLS, an isolated ingress outage or a
VPN tunnel failure are separate incidents. Keep external monitoring enabled.

The standby sends observations to the writer only over wg-ha (connected UDP 18096,
fixed peer, matching leader, timeline and image, age at most nine seconds). No
remote command listener. Loss of the second witness inhibits intervention.
The journal transition on the writer must show peer_reporting=true.

- Arm after 30 healthy seconds per leader epoch. A new leader has to prove
  readiness before it can initiate any further transfer. No preferred failback.
- After 15 seconds of failures, shorten the interval between checks from 3 s to
  1 s. A healthy check breaks the continuous sequence; a sample gap over 12 s
  discards accumulated evidence as well. A new epoch or 30 continuously healthy
  seconds resets rolling evidence and recovery state.
- On both production hosts (source a0e3c86d), in addition to the continuous rule, count fully observed
  overlapping failed seconds in the past 90 s. Each witness sends a bounded
  bitmap of complete one-second buckets, with conservative edge allowance,
  fresh epoch and matching image; discard rolling evidence on image change,
  maintenance pause, or a local clock step over one second. Only intersection counts, not independent
  totals. Missing/stale/legacy votes cannot trigger rolling actions. Both current
  probes must still be failing. At 30 overlapping seconds the same single restart
  is eligible; at 60 overlapping seconds after restart, with at least 15 s
  recovery allowance and the unchanged synchronous standby/ownership gates, one
  named Patroni switchover is eligible. Timing quantization, probe gaps and
  freshness may delay action. Both hosts need the matching implementation to
  enable the rolling path; no standby or leader checks are relaxed.
  Verify clock synchronization and test burst, stale vote, disjoint outage,
  restart recovery, and unsafe standby cases before any production deployment.
- At 30 seconds of overlapping failure, recheck ownership and readiness and
  restart just the API container once. Keep the workers under the existing guard.
- At 60 seconds of overlapping failure, require the stopped matching application
  on the peer, a fresh standby guard, healthy cache replication, synchronous
  streaming on the same timeline with zero lag and fresh DCS evidence.
  Recheck ownership and request one named Patroni switchover. Never retry
  an ambiguous response blindly. Check Patroni history and role before intervening.
  Thresholds exclude probe, replication, election and startup latency.
- The existing Patroni election still handles loss of the primary host.
  A pause, missing evidence, invalid deployment, or loss of quorum requires
  operator attention. A new outage after 30 healthy seconds is a new incident.

## Operations

Use api-watchdog.yml with the verified two-host inventory, ha_phase=production
and api_watchdog_pair=true. Requires Python 3.13, PyYAML, Linux and Docker.
Monitor journalctl for prettylisavpn-api-watchdog@ha-primary on Timeweb and
prettylisavpn-api-watchdog@ha-replica on Netcup. Names identify machines only.
Check guard-status.json, Patroni /cluster and /history, /ready on both public
entries and a fresh monitoring snapshot. Verify a single application writer
and the former leader streaming synchronously again.

For maintenance create /opt/prettylisavpn-ha/api-watchdog.pause on both hosts
before stopping an application. Resume only after both probes are healthy.
For rollback disable and stop both watchdog units. Do not stop the ownership
guard, promote a replica manually, or reverse a completed role change as part
of rollback. Record the tested SHA, run/attempt and live drill evidence in the PR.
