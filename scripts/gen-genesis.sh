#!/usr/bin/env bash
# Generate the local chain's genesis into the local overlay.
# A new genesis is a new chain: commit it, then wipe the node and validator
# volumes (delete the PVCs) so the clients start from it.
#
# Inputs: chain/cl-config.yaml and chain/genesis.base.json (copied from
# eth-practice networks/devnet: mainnet preset, all forks up to electra at genesis).
set -euo pipefail
cd "$(dirname "$0")/.."
PRYSMCTL_IMAGE=gcr.io/offchainlabs/prysm/cmd/prysmctl:v7.1.7@sha256:3abe6ad0921ad71cebf1a8bc90298e94da96638b719459cccbba6abf03c192fd
OUT=gitops/apps/ethereum/overlays/local/genesis
# under the repo, not /var/folders: colima shares only the home directory with
# its VM, so a system temp dir would arrive in the container empty
mkdir -p .local
work=$(mktemp -d "$PWD/.local/genesis.XXXXXX")
trap 'rm -rf "$work"' EXIT

cp chain/cl-config.yaml "$work/cl-config.yaml"
cp chain/genesis.base.json "$work/genesis.json"
docker run --rm --user "$(id -u):$(id -g)" -v "$work:/w" "$PRYSMCTL_IMAGE" \
  testnet generate-genesis \
  --fork=electra \
  --num-validators=64 \
  --genesis-time-delay=300 \
  --chain-config-file=/w/cl-config.yaml \
  --geth-genesis-json-in=/w/genesis.json \
  --geth-genesis-json-out=/w/genesis.json \
  --output-ssz=/w/genesis.ssz

mkdir -p "$OUT"
cp "$work/cl-config.yaml" "$OUT/config.yaml"
# 2.7 MB raw, mostly zeros: gzipped to fit a ConfigMap (1 MB limit).
# -n keeps the output byte-identical across runs of the same state.
gzip -9 -n -c "$work/genesis.ssz" > "$OUT/genesis.ssz.gz"
# geth reads prysmctl's EL genesis as it is (the archive pair runs geth)
cp "$work/genesis.json" "$OUT/geth-genesis.json"
# besu flavour of the EL genesis, same derivation as eth-practice
python3 - "$work/genesis.json" "$OUT/besu-genesis.json" <<'PY'
import json, sys
g = json.load(open(sys.argv[1]))
g['config'].pop('blobSchedule', None)
g['config'].pop('terminalTotalDifficultyPassed', None)
g.pop('slotNumber', None)
g['config']['ethash'] = {}
g['config']['withdrawalRequestContractAddress'] = '0x00000961Ef480Eb55e80D19ad83579A64c007002'
g['config']['consolidationRequestContractAddress'] = '0x0000BBdDc7CE488642fb579F8B00f3a590007251'
json.dump(g, open(sys.argv[2], 'w'), indent=2)
PY
echo "genesis written to $OUT ($(wc -c < "$OUT/genesis.ssz.gz" | tr -d ' ') bytes gzipped beacon state)"
