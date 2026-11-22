# Drill: slashing database move to CloudNativePG, then primary failover

Date: 2026-11-22 (times UTC). Cluster: local kind, k8s-practice. Keys: interop
validators 48-63, signing through web3signer ×2.

## Why

The slashing-protection database was a single PostgreSQL pod: no standby, so
losing it stopped signing, and restoring it from a backup could make web3signer
forget recent signatures. Target: CloudNativePG, one primary and two
synchronous standbys ("any 1"), `dataDurability: required`, `failoverQuorum`.

## Part 1: the move (no history may be lost)

| Time | Step | Evidence |
|---|---|---|
| 10:56:31 | Stop all signing: web3signer to 0 replicas (git) | 0 web3signer pods |
| 10:57 | Snapshot of the old database | 16 validators, 386 attestations, 181 blocks, max target epoch 77, max slot 2466, 16 low watermarks |
| 10:58-11:00 | CloudNativePG cluster bootstrapped by importing the old database | `Cluster in healthy state`, 3 instances |
| 11:01 | Compare | all six figures identical; `synchronous_standby_names = ANY 1 (...)`, both standbys `quorum` |
| 11:02:59 | web3signer back (2 replicas) on `slashing-pg-rw` | new records written to CNPG |
| 11:03:19 | Signing resumed | 0 prevented signings |

Cost: about 7 minutes without signing for 16 validators (17 attestations,
5 blocks, 13 aggregates missed), all inside the planned stop.

## Part 2: primary failover

| Time | Event |
|---|---|
| 11:03:35 | Records on primary `slashing-pg-1`: 388 attestations, epoch 78, 182 blocks, slot 2506. Pod force-deleted (crash) |
| 11:03:55 | `slashing-pg-2` promoted and accepting writes (20 s) |
| 11:03:55 | Records on the new primary: 388 / 78 / 182 / 2506, identical |
| 11:04:06 | Cluster healthy; old primary back as a synchronous standby |

- Lost records: none.
- Prevented (refused) signatures: 0.
- Missed duties caused by the failover: 1 block proposal.
- web3signer: connection-pool warnings only (dead connections replaced).
- Sync-committee signatures went on through the gap: they are not slashable,
  so web3signer records nothing for them and does not need the database.
  Blocks and attestations are slashable and failed closed until a primary was
  back.

## What changed afterwards

- Alerts for the database in terms of signing (`slashing-pg.yaml`): no
  writable primary (page), no synchronous standby left (page), one standby
  missing (ticket), each with a unit test in `tests/rules`.
- While writing them, the first version of the no-primary alert used
  `count(... == 0) == 0`, which is empty rather than 0 when nothing matches,
  so it could never fire. Fixed with `or vector(0)`; the test fails on the
  first version.
- The old single-instance database is still running, unreferenced, as the
  rollback path. Retiring it (and its volume) is a separate, confirmed step.

## What a production run would add

- Export and import the EIP-3076 interchange as a second, client-level copy of
  the history.
- Backups of the CNPG cluster to object storage, and a restore drill that
  checks a restored database is never older than what was signed.
- Instances spread across three zones (here: two workers, so two instances
  share one).
