#!/usr/bin/env bash
# Vault operations for the lab (gitops/addons/vault.yaml).
#
#   scripts/vault.sh init       once: initialise, save unseal keys + root token
#   scripts/vault.sh unseal     after every vault-0 start (pod restart, kind restart)
#   scripts/vault.sh setup      kv engine, kubernetes auth, web3signer policy + role
#   scripts/vault.sh put-keys   write the remote-signer keys (interop 48-63)
#   scripts/vault.sh reload-signers   after an unseal: web3signer loads keys only at
#                               start (or on POST /reload); a replica that started
#                               while Vault was sealed stays keyless until then
#   scripts/vault.sh status
#
# The init output never leaves this machine and is never printed: it goes to
# $VAULT_INIT_FILE (mode 600, outside git). Production differs: unseal key
# shares held by different people or auto-unseal through a cloud KMS, and the
# root token revoked after setup.
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/k8s-practice.yaml}"
VAULT_INIT_FILE="${VAULT_INIT_FILE:-$HOME/.config/k8s-practice/vault-init.json}"
NS=vault
POD=vault-0
APP_NS=ethereum-local-app

v() { kubectl -n "$NS" exec -i "$POD" -- "$@"; }
# runs a vault command with the root token, passed through stdin, not argv
vroot() {
  jq -r .root_token "$VAULT_INIT_FILE" |
    kubectl -n "$NS" exec -i "$POD" -- sh -c 'read -r VAULT_TOKEN; export VAULT_TOKEN; exec "$@"' sh "$@"
}

case "${1:-}" in
  init)
    if [ -e "$VAULT_INIT_FILE" ]; then echo "refusing: $VAULT_INIT_FILE exists" >&2; exit 1; fi
    mkdir -p "$(dirname "$VAULT_INIT_FILE")"
    umask 077
    v vault operator init -key-shares=3 -key-threshold=2 -format=json > "$VAULT_INIT_FILE"
    chmod 600 "$VAULT_INIT_FILE"
    echo "initialised; keys saved to $VAULT_INIT_FILE"
    ;;
  unseal)
    for i in 0 1; do
      jq -r ".unseal_keys_b64[$i]" "$VAULT_INIT_FILE" |
        kubectl -n "$NS" exec -i "$POD" -- sh -c 'read -r k; vault operator unseal "$k" >/dev/null'
    done
    v vault status | grep -E '^(Sealed|HA Mode)'
    echo "next, for any web3signer that started while sealed: $0 reload-signers"
    ;;
  setup)
    vroot vault secrets list | grep -q '^secret/' || vroot vault secrets enable -path=secret kv-v2
    vroot vault auth list | grep -q '^kubernetes/' || vroot vault auth enable kubernetes
    # in-cluster: Vault checks tokens with its own service account and CA
    vroot vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc
    # web3signer may read its keys and nothing else. Its login token is a
    # projected service-account token with audience "vault" (remote-signer.yaml):
    # a token stolen from Vault's side is useless against the API server, and
    # the API server's own tokens are refused here.
    { jq -r .root_token "$VAULT_INIT_FILE"
      printf 'path "secret/data/web3signer/*" {\n  capabilities = ["read"]\n}\n'; } |
      kubectl -n "$NS" exec -i "$POD" -- sh -c \
        'read -r VAULT_TOKEN; export VAULT_TOKEN; vault policy write web3signer -'
    vroot vault write auth/kubernetes/role/web3signer \
      bound_service_account_names=web3signer \
      bound_service_account_namespaces="$APP_NS" \
      audience=vault \
      token_policies=web3signer \
      token_ttl=15m token_max_ttl=1h
    echo "setup done"
    ;;
  put-keys)
    # interop key i = sha256(i as 32-byte little-endian) mod the BLS curve order,
    # the same keys the init container used to write; computed here and piped
    # straight into Vault (value=- reads stdin), never printed or written to disk
    for i in $(seq 48 63); do
      python3 -c '
import hashlib, sys
i = int(sys.argv[1])
ORDER = 52435875175126190479447740508185965837690552500527637822603658699938581184513
k = int.from_bytes(hashlib.sha256(i.to_bytes(32, "little")).digest(), "little") % ORDER
sys.stdout.write("0x%064x" % k)' "$i" |
        { jq -r .root_token "$VAULT_INIT_FILE"; cat; echo; } |
        kubectl -n "$NS" exec -i "$POD" -- sh -c \
          'read -r VAULT_TOKEN; export VAULT_TOKEN; read -r key; printf %s "$key" | vault kv put -mount=secret "web3signer/interop-$1" value=- >/dev/null' sh "$i"
    done
    echo "wrote secret/web3signer/interop-48 .. interop-63"
    ;;
  reload-signers)
    # port-forward, not the Service: the web3signer NetworkPolicy admits only
    # the remote VC on 9000
    port=19000
    for p in $(kubectl -n "$APP_NS" get pods -l app.kubernetes.io/name=web3signer -o name); do
      kubectl -n "$APP_NS" port-forward "$p" "$port:9000" >/dev/null 2>&1 & pf=$!
      sleep 2
      curl -s -o /dev/null -w "$p reload: HTTP %{http_code}\n" -X POST "localhost:$port/reload" || true
      sleep 10
      curl -s "localhost:$port/healthcheck" | jq -r '"  keys loaded: \(.checks[] | select(.id=="keys-check") | .checks[0].data["keys-loaded"]), outcome \(.outcome)"' || true
      kill "$pf" 2>/dev/null || true
      port=$((port+1))
    done
    ;;
  status)
    v vault status || true
    ;;
  *)
    sed -n '2,10p' "$0"; exit 1
    ;;
esac
