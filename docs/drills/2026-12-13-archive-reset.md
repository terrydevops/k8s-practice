# Drill: archive data reset, lighthouse back by checkpoint sync, 2026-12-13 (times UTC)

## Symptom

After the devnet was stopped for two weeks, `archive-0` (geth + lighthouse)
did not follow the chain:

```
lighthouse /eth/v1/node/syncing  {"is_syncing":true,"is_optimistic":false,"el_offline":false,"head_slot":"793","sync_distance":"108920"}
lighthouse peer_count            connected 1 (teku on node-0, score 0)
geth eth_blockNumber             0x2e9 (745)       besu: 0x73e (1854)
```

`BeaconLbOnBackup` and `RpcProberNeverWarm` firing since 08:18 (the
devnet start), with `SLOMetricAbsent` for the rpc SLOs.

## Diagnosis

The chain has no blocks from slot 794 to ~108550; blocks resume at ~108600.
Lighthouse was in `SyncingFinalized` 768 -> 109377 behind its one peer, at
~0% CPU: it was not working through the empty slots. Teku on node-0 was
healthy (`head_slot 109712`, `is_syncing false`, finalized epoch 3424).

## Decision

Reset all of archive-0's data (geth and lighthouse) and start lighthouse from
teku's finalized state. Nothing else: node-0, validators, signers,
slashing-pg, Vault and genesis untouched.

## Change (PR #13, squash-merged as `8ba31e6`)

`gitops/apps/ethereum/base/archive.yaml`, lighthouse:

- `--checkpoint-sync-url=http://node-0.node:5051`. Checked first: teku serves
  `/eth/v2/debug/beacon/states/finalized` (200, 2.8 MB SSZ) and
  `/eth/v2/beacon/blocks/finalized`. Lighthouse reads it only when its
  database is empty.
- `--genesis-backfill`: blocks all the way back to genesis.
- `--ignore-ws-check` kept: the check runs at every start; the next long stop
  would trip it again.
- No `--archive`: beacon states before the checkpoint are not served. The
  archive RPC is geth's and is unchanged (`--syncmode=full`,
  `--gcmode=archive`, every block executed from genesis).

CI: 6/6 required checks passed.

## Steps

| Time | Step | Evidence |
|---|---|---|
| 12:17:16 | Auto-sync off: `bootstrap` Application and `apps` ApplicationSet template (specs backed up first; `ethereum-local` lost it too) | `automated` absent on all three |
| 12:17:41 | `archive` scaled to 0 | pod gone 12:17:42 |
| 12:17:56 | PVC deleted: `data-archive-0` (the only PVC with `app.kubernetes.io/name=archive`, no pod using it) | PV `pvc-d346a1b7-...` (reclaim `Delete`) gone |
| 12:18:01 | `scripts/local-git.sh sync` | `published origin/main 8ba31e61d79d8c379cfdd94f874e0ff34440bdab (signed by web-flow 968479A1AFF927E37D1A566BB5690EEEBB952194)` |
| 12:18:31 | `ethereum-local` synced (StatefulSet `archive` only) | `successfully synced`, `archive 1/1`, new PVC `pvc-3a002f4d-...` |
| 12:19:06 | Auto-sync restored | `diff` of `jq -S .spec` against the backups: identical for all three |

## Result

geth-init took the first-run path:

```
INFO [12-13|12:18:36.669] Writing custom genesis block
INFO [12-13|12:18:36.672] Successfully wrote genesis state         database=chaindata hash=89f535..50f968
```

Lighthouse:

```
12:18:39.135 INFO  Starting checkpoint sync                      remote_url: http://node-0.node:5051/
12:18:39.135 INFO  Blocks will be downloaded all the way back to genesis
12:18:39.188 INFO  Loaded checkpoint block and state             block_slot: 109664, state_slot: 109664
12:18:39.844 INFO  Sync state updated                            old_state: Syncing Head Chain, new_state: Syncing Historical Blocks
```

Geth, from besu (its static peer), all 1805 blocks executed in under a second:

```
WARN [12-13|12:18:39.223] Fetching the unknown forkchoice head from network hash=f0742e..d03192
INFO [12-13|12:18:39.343] Syncing beacon headers                   downloaded=1804 left=0    eta=0s
INFO [12-13|12:18:40.175] Imported new chain segment               number=1805 hash=f0742e..d03192 blocks=1805
```

| Time | lighthouse | geth |
|---|---|---|
| 12:18:59 | head 109732, `is_syncing false`, `is_optimistic true` | 0x751, 1 peer, not syncing |
| 12:19:20 | head 109734, `is_syncing false`, `is_optimistic false`, `el_offline false` | 0x753, 1 peer |
| 12:26:33 | head 109770, sync distance 0 | 0x777; besu - geth = 1 |
| 12:27:12 | head 109773 `0xce224f45...`, same root as teku | |

From empty disk to following the head: about 40 s. No read-only filesystem
errors in any container.

Alerts: `BeaconLbOnBackup`, `RpcProberNeverWarm` and `SLOMetricAbsent`
resolved; `rpc_probe_warm` 1 for `point` and `trace`; gateway backend `geth1`
UP in both pools; `ArchiveNodeLagging` and `CLPeersZero` not active.

Validators throughout: attestation lag at most 1 slot over 20 minutes,
finalized epoch 3425 -> 3428, no empty slot from 109700 to 109776.

## Open points

- Backfill crosses the empty slots at about 0.26 epochs/s (lighthouse
  rate-limits backfill to set points in each slot): epoch 3285 at 12:28,
  so blocks 1-793 arrive about 3.5 hours later. `/lighthouse/syncing` shows
  `BackFillSyncing`; the head is not affected.
- `LighthouseGossipBlocksMissing` (ticket) went pending at 12:19:22. Lighthouse
  logged 39 "Valid block from HTTP API" and 3 "New block received" (gossip) in
  the first 9 minutes: prysm proposes through `beacon-lb`, whose primary is
  lighthouse again, and the remote VC (teku) lists both beacon nodes; so
  most blocks probably reach lighthouse over HTTP before gossip (not proven).
  The rule assumes teku proposes every slot. Not changed here; Prometheus keeps one week, so there
  is no earlier healthy period to compare against.
