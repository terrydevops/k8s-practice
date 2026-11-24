// Upcoming validator duties per signer group, as Prometheus gauges on
// :9601/metrics. For picking a maintenance window: when does a group next
// propose, and where is its longest gap without a proposal?
//
// Source: the standard Beacon API (not client specific):
//   GET  /eth/v1/validator/duties/proposer/{epoch}
//   POST /eth/v1/validator/duties/attester/{epoch}
//   POST /eth/v1/validator/duties/sync/{epoch}
//
// How far ahead this can see: the rest of the current epoch plus the next
// one (33 to 64 slots, 6.6 to 12.8 minutes). Attester duties are fixed for
// both. Before Fulu the next epoch's proposers can still change at the epoch
// boundary (effective balances), and a reorg can change either, so the
// schedule is re-read every poll and the next epoch is a forecast.
//
// A metric says what is scheduled, not what is safe. Stopping a validator
// client still follows the restart rule (no earlier than stop epoch + 2).
import http from 'node:http'

const BEACON = process.env.BEACON_URL ?? 'http://node-0.node:5051'
// "name:first-last,..." validator index ranges, one per signer group
const GROUPS = (process.env.GROUPS ?? 'prysm:0-47,remote-vc:48-63').split(',').map((g) => {
  const [name, range] = g.split(':')
  const [first, last] = range.split('-').map(Number)
  return { name, first, last }
})
const POLL_MS = 6000
const PORT = 9601

const groupOf = (i) => GROUPS.find((g) => i >= g.first && i <= g.last)?.name
const indices = GROUPS.flatMap((g) => Array.from({ length: g.last - g.first + 1 }, (_, k) => String(g.first + k)))

async function api(path, body) {
  const res = await fetch(BEACON + path, {
    method: body ? 'POST' : 'GET',
    headers: body ? { 'content-type': 'application/json' } : {},
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(5000),
  })
  if (!res.ok) throw new Error(`${path}: HTTP ${res.status}`)
  return (await res.json()).data
}

let chain   // genesis time and slot timing, read once
let lines = ['duty_exporter_up 0']
let errors = 0

async function poll() {
  chain ??= {
    genesis: Number((await api('/eth/v1/beacon/genesis')).genesis_time),
    ...(({ SECONDS_PER_SLOT, SLOTS_PER_EPOCH }) => ({ sps: Number(SECONDS_PER_SLOT), spe: Number(SLOTS_PER_EPOCH) }))(
      await api('/eth/v1/config/spec')),
  }
  const { genesis, sps, spe } = chain
  const now = Math.floor((Date.now() / 1000 - genesis) / sps)   // wall-clock slot
  if (now < 0) throw new Error('before genesis')
  const epoch = Math.floor(now / spe)
  const end = (epoch + 2) * spe                                  // first slot not covered
  const span = end - now

  const [p0, p1, a0, a1, sync] = await Promise.all([
    api(`/eth/v1/validator/duties/proposer/${epoch}`),
    api(`/eth/v1/validator/duties/proposer/${epoch + 1}`),
    api(`/eth/v1/validator/duties/attester/${epoch}`, indices),
    api(`/eth/v1/validator/duties/attester/${epoch + 1}`, indices),
    api(`/eth/v1/validator/duties/sync/${epoch}`, indices),
  ])

  const out = []
  const g = (name, labels, v) => out.push(`${name}{${Object.entries(labels).map(([k, x]) => `${k}="${x}"`).join(',')}} ${v}`)
  const pad = (n) => String(n).padStart(2, '0')                  // offsets sort as text in Grafana

  for (const { name } of GROUPS) {
    const proposals = [...p0, ...p1]
      .map((d) => ({ slot: Number(d.slot), index: Number(d.validator_index) }))
      .filter((d) => d.slot >= now && groupOf(d.index) === name)
      .sort((x, y) => x.slot - y.slot)
    const attest = [...a0, ...a1].map((d) => ({ slot: Number(d.slot), index: Number(d.validator_index) }))
      .filter((d) => d.slot >= now && groupOf(d.index) === name)

    const proposing = new Set(proposals.map((d) => d.slot))
    for (let s = now; s < end; s++) {
      g('duty_proposer_upcoming', { group: name, offset: pad(s - now) }, proposing.has(s) ? 1 : 0)
      g('duty_attester_upcoming', { group: name, offset: pad(s - now) }, attest.filter((d) => d.slot === s).length)
    }
    for (const d of proposals) {
      g('duty_proposal_time_seconds', { group: name, validator_index: d.index, slot: d.slot, epoch: Math.floor(d.slot / spe) === epoch ? 'current' : 'next' },
        genesis + d.slot * sps)
    }
    // longest run of slots with no proposal by this group, inside what is visible
    let best = { len: 0, start: 0 }
    let run = 0
    for (let s = now; s <= end; s++) {
      if (s < end && !proposing.has(s)) { run++; continue }
      if (run > best.len) best = { len: run, start: s - run - now }
      run = 0
    }
    g('duty_slots_until_next_proposal', { group: name }, proposals.length ? proposals[0].slot - now : span)
    g('duty_proposals_visible', { group: name }, proposals.length)
    g('duty_longest_proposal_free_window_slots', { group: name }, best.len)
    g('duty_longest_proposal_free_window_starts_in_slots', { group: name }, best.start)
    g('duty_sync_committee_validators', { group: name }, sync.filter((d) => groupOf(Number(d.validator_index)) === name).length)
    g('duty_group_validators', { group: name }, GROUPS.find((x) => x.name === name).last - GROUPS.find((x) => x.name === name).first + 1)
  }
  out.push(`duty_current_slot ${now}`, `duty_visible_slots ${span}`, `duty_seconds_per_slot ${sps}`, 'duty_exporter_up 1')
  lines = out
}

async function loop() {
  try { await poll() } catch (e) {
    errors++
    lines = ['duty_exporter_up 0']   // stale duties are worse than none
    console.error(new Date().toISOString(), 'poll failed:', e.message)
  }
  setTimeout(loop, POLL_MS)
}
loop()

http.createServer((req, res) => {
  if (req.url !== '/metrics') { res.writeHead(404).end(); return }
  res.writeHead(200, { 'content-type': 'text/plain; version=0.0.4' })
  res.end(lines.join('\n') + `\nduty_exporter_poll_errors_total ${errors}\n`)
}).listen(PORT, () => console.log(`duty exporter on :${PORT}, beacon ${BEACON}, groups ${JSON.stringify(GROUPS)}`))
