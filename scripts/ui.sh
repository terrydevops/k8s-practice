#!/usr/bin/env bash
# Open the local UIs through kubectl port-forward (background, logs in .local/).
#   scripts/ui.sh        start the forwards
#   scripts/ui.sh stop   stop them
# Ports avoid the ones eth-practice uses (3001, 9091, 9093).
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/k8s-practice.yaml}"
mkdir -p .local
PIDS=.local/ui.pids

stop() {
  [ -f "$PIDS" ] || return 0
  while read -r pid; do kill "$pid" 2>/dev/null || true; done < "$PIDS"
  rm -f "$PIDS"
}

if [ "${1:-}" = stop ]; then stop; echo "stopped"; exit 0; fi
stop

forward() { # name namespace target local:remote
  kubectl -n "$2" port-forward "$3" "$4" > ".local/ui-$1.log" 2>&1 &
  echo $! >> "$PIDS"
  printf '  %-12s http://localhost:%s\n' "$1" "${4%%:*}"
}
echo "forwarding:"
forward argocd       argocd     svc/argo-cd-argocd-server                     8080:80
forward grafana      monitoring svc/kube-prometheus-stack-grafana             3002:80
forward prometheus   monitoring svc/kube-prometheus-stack-prometheus          9092:9090
forward alertmanager monitoring svc/kube-prometheus-stack-alertmanager        9094:9093
forward pyrra        pyrra      svc/pyrra                                     9444:9099
forward chaos-mesh   chaos-mesh svc/chaos-dashboard                           2333:2333
forward vault        vault      svc/vault-ui                                  8200:8200
# Dependency-Track: the UI runs in the browser and calls the API on its own
# forward (API_BASE_URL in its overlay's frontend/config.json)
forward dtrack       dependency-track-local-app svc/frontend                 8085:8080
forward dtrack-api   dependency-track-local-app svc/apiserver                8086:8080

cat <<'EOF'
logins (printed by these commands, not stored anywhere):
  argocd   admin / kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
  grafana  admin / kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
  dtrack   admin / admin, the built-in default: Dependency-Track makes you change it at the first login
  vault    token  / jq -r .root_token ~/.config/k8s-practice/vault-init.json | pbcopy   (then paste; sealed after a restart: scripts/vault.sh unseal)
EOF
