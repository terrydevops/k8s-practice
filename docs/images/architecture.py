#!/usr/bin/env python3
"""Draws docs/images/architecture.svg (k8s-practice as of 2026-11-23).

Hand-placed layout, in the style of eth-practice's architecture.png: one
band per layer, teal = built and running, dashed grey = planned, protocol
labels in monospace, the monitoring plane on the right.

    python3 docs/images/architecture.py      # writes architecture.svg
    # PNG, if one is needed: headless Chrome
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new \
      --hide-scrollbars --window-size=1640,1320 --screenshot=architecture.png \
      "file://$PWD/docs/images/architecture.svg"

Edit the layout here, not the SVG: the SVG is generated.
"""
from html import escape
from pathlib import Path

W, H = 1640, 1320
MAIN_X0, MAIN_X1 = 190, 1240          # node and service area
MON_X0, MON_X1 = 1270, 1620           # monitoring plane
TEAL, TEAL_DARK, TEAL_LINE = "#5bbccc", "#1f5f6b", "#2b7a87"
INK, GREY = "#1d2b30", "#7a8a8f"

out = []


def text(x, y, s, size=13, weight="normal", fill=INK, anchor="middle", family="sans", style="normal"):
    fam = "Menlo, 'SF Mono', monospace" if family == "mono" else "'Helvetica Neue', Helvetica, Arial, sans-serif"
    out.append(f'<text x="{x}" y="{y}" font-family="{fam}" font-size="{size}" font-weight="{weight}" '
               f'font-style="{style}" fill="{fill}" text-anchor="{anchor}">{escape(s)}</text>')


def box(x, y, w, h, title, lines=(), kind="built", title_size=15):
    if kind == "built":
        out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="8" fill="{TEAL}" stroke="{TEAL_DARK}" stroke-width="1.6"/>')
        tfill, lfill = INK, INK
    elif kind == "group":
        out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="10" fill="#ffffff" stroke="{TEAL_DARK}" stroke-width="1.6"/>')
        tfill, lfill = TEAL_DARK, INK
    else:  # planned
        out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="8" fill="#f3f4f4" stroke="{GREY}" stroke-width="1.4" stroke-dasharray="6 4"/>')
        tfill, lfill = "#3c4a4f", "#4f5d62"
    if kind == "group":
        text(x + w / 2, y + 20, title, 14, "bold", tfill)
        return
    n = len(lines)
    top = y + h / 2 - (n * 15) / 2 + (4 if n else 5)
    text(x + w / 2, top, title, title_size, "bold", tfill)
    for i, line in enumerate(lines):
        text(x + w / 2, top + 17 + i * 15, line, 11.5, fill=lfill)


def arrow(points, label=None, at=None, dashed=False, both=False, color=INK, label_anchor="middle"):
    d = "M " + " L ".join(f"{px} {py}" for px, py in points)
    dash = ' stroke-dasharray="6 4"' if dashed else ""
    start = ' marker-start="url(#ah-start)"' if both else ""
    out.append(f'<path d="{d}" fill="none" stroke="{color}" stroke-width="1.5"{dash}{start} marker-end="url(#ah)"/>')
    if label:
        lx, ly = at if at else ((points[0][0] + points[-1][0]) / 2, (points[0][1] + points[-1][1]) / 2)
        for i, part in enumerate(label.split("\n")):
            text(lx, ly + i * 13, part, 11, family="mono", fill="#33444a", anchor=label_anchor)


def band(y0, y1, title, status):
    out.append(f'<line x1="{MAIN_X0 - 170}" y1="{y1}" x2="{MAIN_X1}" y2="{y1}" stroke="#c9d3d5" stroke-dasharray="5 5"/>')
    parts = title.split("\n")
    for i, p in enumerate(parts):
        text(30, y0 + 30 + i * 20, p, 17, "bold", TEAL_DARK, anchor="start")
    text(30, y0 + 30 + len(parts) * 20, f"({status})", 13, fill="#5a6b70", anchor="start")


# ---------------------------------------------------------------- frame
out.append(f'<rect width="{W}" height="{H}" fill="#ffffff"/>')
out.append('<defs>'
           f'<marker id="ah" markerWidth="10" markerHeight="8" refX="9" refY="4" orient="auto"><path d="M0,0 L10,4 L0,8 z" fill="{INK}"/></marker>'
           f'<marker id="ah-start" markerWidth="10" markerHeight="8" refX="1" refY="4" orient="auto"><path d="M10,0 L0,4 L10,8 z" fill="{INK}"/></marker>'
           '</defs>')
out.append(f'<rect x="10" y="10" width="{MAIN_X1 - 0}" height="{H - 20}" rx="12" fill="none" stroke="#dfe6e7"/>')
text(MAIN_X0 + 10, 42, "k8s-practice: Ethereum validators and archive RPC on Kubernetes", 20, "bold", INK, anchor="start")
text(MAIN_X0 + 10, 64, "kind (3 nodes) · Terraform · ArgoCD · Vault · as of 2026-11-23", 13, fill="#5a6b70", anchor="start")

# legend
lx, ly = MAIN_X1 - 300, 24
out.append(f'<rect x="{lx}" y="{ly}" width="290" height="52" rx="8" fill="#fff" stroke="#c9d3d5"/>')
out.append(f'<rect x="{lx + 12}" y="{ly + 12}" width="26" height="16" rx="3" fill="{TEAL}" stroke="{TEAL_DARK}"/>')
text(lx + 46, ly + 25, "built and running", 12, anchor="start")
out.append(f'<rect x="{lx + 150}" y="{ly + 12}" width="26" height="16" rx="3" fill="#f3f4f4" stroke="{GREY}" stroke-dasharray="4 3"/>')
text(lx + 184, ly + 25, "planned", 12, anchor="start")
text(lx + 12, ly + 44, "labels on lines: protocol / purpose", 11, family="mono", fill="#5a6b70", anchor="start")

# ---------------------------------------------------------------- bands
B = {  # y ranges
    "plat": (84, 214), "edge": (214, 284), "gw": (284, 404), "vc": (404, 584),
    "node": (584, 814), "sign": (814, 1104), "data": (1104, 1310),
}
band(*B["plat"], "PLATFORM\nGITOPS", "BUILT")
band(*B["edge"], "EDGE", "PLANNED")
band(*B["gw"], "RPC GATEWAY", "BUILT")
band(*B["vc"], "VALIDATOR\nCLIENTS", "BUILT")
band(*B["node"], "NODE PAIRS", "BUILT")
band(*B["sign"], "REMOTE\nSIGNING", "BUILT")
band(*B["data"], "DATA\nLIFECYCLE", "PLANNED")

L0, L1 = 210, 700          # left column: the teku side
R0, R1 = 740, 1230         # right column: the lighthouse side
mid = (L1 + R0) / 2

# ---------------------------------------------------------------- platform
y = B["plat"][0] + 20
box(210, y, 250, 92, "Terraform", ["kind cluster, ArgoCD (Helm),", "Secrets: Grafana, slashing DB,", "gateway tenant keys"])
box(510, y, 210, 92, "local git daemon", ["k8s-practice.git", "what ArgoCD reads"])
box(770, y, 300, 92, "ArgoCD", ["ApplicationSets: addons, apps", "automated sync, prune, self-heal", "app of apps from gitops/bootstrap"])
arrow([(460, y + 46), (510, y + 46)], "push", at=(485, y + 40))
arrow([(720, y + 46), (770, y + 46)], "pull", at=(745, y + 40))
text(1155, y + 40, "every workload", 11, family="mono", fill="#33444a")
text(1155, y + 54, "and addon below", 11, family="mono", fill="#33444a")
arrow([(1070, y + 70), (1220, y + 70)])

# ---------------------------------------------------------------- edge (planned)
ey = B["edge"][0] + 12
box(R0 + 70, ey, 350, 46, "ELB / TLS / WAF", ["per-tenant edge limits, DDoS protection"], kind="planned", title_size=14)

# ---------------------------------------------------------------- gateway
gy = B["gw"][0] + 14
box(L0, gy, 230, 90, "rpc-prober", ["synthetic SLIs, point + trace", "correctness: block hash below", "both heads, genesis balance"])
box(L0 + 250, gy, 230, 90, "health-sidecar", ["geth lag vs besu", "(vs the clock if besu is down)", "-> haproxy agent-check weight"])
box(R0 + 40, gy, 300, 90, "haproxy gateway :8548", ["tenant by x-api-key, rate limits", "point pool / heavy pool (debug_, trace_)", "admin_, personal_ refused"])
arrow([(R0 + 190, ey + 46), (R0 + 190, gy)], dashed=True)
arrow([(L0 + 230, gy + 30), (L0 + 250, gy + 30)])
arrow([(L0 + 480, gy + 45), (R0 + 40, gy + 45)], "weight", at=(L0 + 515, gy + 39))
out.append(f'<path d="M {L0 + 115} {gy} L {L0 + 115} {gy - 14} L {R0 + 120} {gy - 14} L {R0 + 120} {gy}" fill="none" stroke="{INK}" stroke-width="1.5" marker-end="url(#ah)"/>')
text(L0 + 400, gy - 18, "probes", 11, family="mono", fill="#33444a")
text(R1 - 32, ey + 18, "consumers:", 11, family="mono", fill="#33444a")
text(R1 - 32, ey + 32, "compliance,", 11, family="mono", fill="#33444a")
text(R1 - 32, ey + 46, "forensics", 11, family="mono", fill="#33444a")

# ---------------------------------------------------------------- validator clients
vy = B["vc"][0] + 22
box(L0 + 60, vy, 300, 96, "teku VC  (remote-vc-0)", ["16 keys: validators 48-63, listed", "no private keys", "primary: teku · failover: lighthouse"])
box(R0 + 10, vy, 230, 96, "prysm  (validator-0)", ["48 keys: validators 0-47, listed", "no private keys", "only endpoint: beacon-lb"])
box(R0 + 290, vy, 190, 96, "beacon-lb  x2", ["haproxy, 500 ms checks", "lighthouse primary", "teku backup"])
arrow([(R0 + 240, vy + 48), (R0 + 290, vy + 48)], "REST", at=(R0 + 265, vy + 42))

# ---------------------------------------------------------------- node pairs
ny = B["node"][0] + 16
box(L0, ny, 490, 196, "Pod node-0  (StatefulSet, PVC)", kind="group")
box(R0, ny, 490, 196, "Pod archive-0  (StatefulSet, PVC)", kind="group")
box(L0 + 40, ny + 40, 410, 58, "teku  CL", ["beacon API :5051 · liveness tracking (doppelganger)"])
box(L0 + 40, ny + 128, 410, 58, "besu  EL", ["full node · JSON-RPC :8545"])
box(R0 + 40, ny + 40, 410, 58, "lighthouse  CL", ["beacon API :5052 · validator monitor"])
box(R0 + 40, ny + 128, 410, 58, "geth  EL", ["gcmode=archive · every historical state"])
arrow([(L0 + 245, ny + 98), (L0 + 245, ny + 128)], "Engine API, JWT (localhost)", both=True, at=(L0 + 255, ny + 117), label_anchor="start")
arrow([(R0 + 245, ny + 98), (R0 + 245, ny + 128)], "Engine API, JWT (localhost)", both=True, at=(R0 + 255, ny + 117), label_anchor="start")
arrow([(L0 + 450, ny + 69), (R0 + 40, ny + 69)], "libp2p", both=True, dashed=True, at=(L1 + 18, ny + 63), label_anchor="start")
arrow([(L0 + 450, ny + 157), (R0 + 40, ny + 157)], "devp2p", both=True, dashed=True, at=(L1 + 18, ny + 151), label_anchor="start")
text(30, B["node"][0] + 84, "the pairs dial each", 11, fill="#5a6b70", anchor="start")
text(30, B["node"][0] + 99, "other by DNS name", 11, fill="#5a6b70", anchor="start")

# VC -> beacon nodes
arrow([(L0 + 150, vy + 96), (L0 + 150, ny + 40)], "primary", at=(L0 + 158, vy + 116), label_anchor="start")
arrow([(L0 + 300, vy + 96), (L0 + 300, ny - 42), (R0 + 60, ny - 42), (R0 + 60, ny + 40)], "failover", dashed=True, at=(L0 + 470, ny - 47))
arrow([(R0 + 400, vy + 96), (R0 + 400, ny + 40)], "primary", at=(R0 + 408, vy + 116), label_anchor="start")
arrow([(R0 + 330, vy + 96), (R0 + 330, ny - 24), (L0 + 430, ny - 24), (L0 + 430, ny + 40)], "backup", dashed=True, at=(R0 + 200, ny - 10))
# gateway -> geth (down the right edge)
arrow([(R0 + 340, gy + 70), (R1 + 6, gy + 70), (R1 + 6, ny + 157), (R0 + 450, ny + 157)], "JSON-RPC", at=(R1 - 50, gy + 64))

# ---------------------------------------------------------------- remote signing
sy = B["sign"][0] + 24
box(L0, sy, 300, 92, "web3signer  x2", ["keys 48-63, for the teku VC", "own Vault role, NetworkPolicy", "all replicas active"])
box(R1 - 300, sy, 300, 92, "web3signer-prysm  x2", ["keys 0-47, for prysm", "own Vault role, NetworkPolicy", "all replicas active"])
box(mid - 150, sy + 4, 300, 84, "slashing-pg  (CloudNativePG)", ["3 instances, synchronous replication", "one database, both signer groups", "down = signing fails closed"])
arrow([(L0 + 300, sy + 46), (mid - 150, sy + 46)], "check,\nrecord", at=(L0 + 330, sy + 62))
arrow([(R1 - 300, sy + 46), (mid + 150, sy + 46)], "check,\nrecord", at=(R1 - 330, sy + 62))
vy2 = sy + 136
box(mid - 190, vy2, 380, 100, "Vault  (raft, ArgoCD addon)", ["secret/web3signer/interop-48..63", "secret/web3signer-prysm/*", "kubernetes auth: SA token with audience \"vault\",", "a read-only policy per signer group"])
arrow([(mid - 190, vy2 + 40), (L0 + 150, vy2 + 40), (L0 + 150, sy + 92)], "keys, at start", at=(L0 + 230, vy2 + 34))
arrow([(mid + 190, vy2 + 40), (R1 - 150, vy2 + 40), (R1 - 150, sy + 92)], "keys, at start", at=(R1 - 235, vy2 + 34))
# VC -> signers (down the outer edges)
arrow([(L0 + 60, vy + 70), (L0 - 4, vy + 70), (L0 - 4, sy + 30), (L0, sy + 30)], "sign", at=(L0 - 2, sy - 8))
arrow([(R0 + 10, vy + 80), (L1 + 10, vy + 80), (L1 + 10, sy - 12), (R1 - 220, sy - 12), (R1 - 220, sy)], "sign", at=(L1 + 34, sy - 18))

# ---------------------------------------------------------------- data lifecycle (planned)
dy = B["data"][0] + 26
box(L0, dy, 300, 78, "slashing DB backups", ["CNPG to object storage,", "restore drill"], kind="planned")
box(mid - 150, dy, 300, 78, "Vault: 3 voters, TLS, KMS unseal", ["raft snapshots, audit device"], kind="planned", title_size=14)
box(R1 - 300, dy, 300, 78, "archive replicas + snapshots", ["restore from snapshot,", "never resync from genesis"], kind="planned")
box(mid - 150, dy + 100, 300, 56, "MEV-boost / relays", [], kind="planned")

# ---------------------------------------------------------------- monitoring plane
out.append(f'<rect x="{MON_X0}" y="20" width="{MON_X1 - MON_X0}" height="{H - 40}" rx="14" fill="#f7fbfb" stroke="{TEAL_LINE}" stroke-width="2"/>')
text((MON_X0 + MON_X1) / 2, 54, "MONITORING PLANE", 19, "bold", TEAL_DARK)
mx, mw = MON_X0 + 25, MON_X1 - MON_X0 - 50
box(mx, 80, mw, 92, "Prometheus", ["kube-prometheus-stack", "ServiceMonitors for every component", "alert rules with promtool tests"])
box(mx, 190, mw / 2 - 8, 62, "Alertmanager", ["page / ticket"])
box(mx + mw / 2 + 8, 190, mw / 2 - 8, 62, "alert-sink", ["webhook, counters"])
box(mx, 270, mw, 76, "Pyrra", ["SLOs: RPC availability, latency,", "engine API, staking effectiveness"])
box(mx, 364, mw, 92, "Grafana", ["Clients, Clients/Lighthouse,", "Validators, Devnet, Logs,", "Machine, Kubernetes"])
box(mx, 474, mw / 2 - 8, 62, "Loki", ["logs"])
box(mx + mw / 2 + 8, 474, mw / 2 - 8, 62, "Alloy", ["pod logs"])
box(mx, 554, mw, 62, "node-exporter, kube-state-metrics", [], title_size=13)
box(mx, 634, mw, 76, "Chaos Mesh", ["pod kill, network partition:", "drills in docs/drills"])
box(mx, 728, mw, 56, "real pager (PagerDuty / Opsgenie)", [], kind="planned", title_size=13)
arrow([(mx + mw / 4, 172), (mx + mw / 4, 190)])
arrow([(mx + mw / 2 - 8, 221), (mx + mw / 2 + 8, 221)])
arrow([(mx + mw / 2 + 8, 505), (mx + mw / 2 - 8, 505)])
text((MON_X0 + MON_X1) / 2, 820, "what is watched", 13, "bold", TEAL_DARK)
for i, line in enumerate(["chain: heads, peers, finality, split", "validators: duties, inclusion, keys,", "  doppelganger gaps, slashing refusals",
                          "signers + Vault: keys loaded, sealed", "RPC: SLOs, correctness, gateway",
                          "beacon-lb: primary down, no backend", "host, pods, the monitoring itself"]):
    text(mx + 6, 846 + i * 18, line, 11.5, family="mono", fill="#33444a", anchor="start")
# metrics arrows from the main area
for yy in [B["gw"][0] + 30, B["vc"][0] + 30, B["sign"][0] + 200]:
    arrow([(MAIN_X1 + 12, yy), (MON_X0, yy)])
out.append(f'<text x="{MAIN_X1 + 20}" y="{B["node"][0] + 140}" font-family="Menlo, monospace" font-size="11" fill="#33444a" '
           f'text-anchor="middle" transform="rotate(-90 {MAIN_X1 + 20} {B["node"][0] + 140})">metrics (ServiceMonitors) · logs (Alloy)</text>')

svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">\n'
       + "\n".join(out) + "\n</svg>\n")
Path(__file__).with_name("architecture.svg").write_text(svg)
print("wrote", Path(__file__).with_name("architecture.svg"))
