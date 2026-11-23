# Plan: Web3Signer keys from Vault (after 2026-11-24)

Decided 2026-11-23; brought forward and **done the same day** (commits 86d793c to
the reload-signers change). Results: drill report section C. Open items below.

## Goal

Keys 48-63 move from the init container that derives them into a memory volume
(`remote-signer.yaml`) to Vault. Web3Signer loads them from Vault at start. The
production shape: private keys exist only in the secrets store and in Web3Signer's
memory, never in git, on disk, or on a validator client.

## Decisions

- **Vault in the kind cluster**, open-source, official Helm chart. Not HCP Vault
  Dedicated: no free tier (trial credits only, about USD 0.62 an hour for the
  smallest cluster), and its access token would have to be handled by hand.
- **Managed by ArgoCD**, like every other addon: an Application in
  `gitops/addons/` (chart version pinned), config in git.
- **Test keys only.** New keys generated for this devnet (EIP-2335 keystores or
  the existing interop keys). Never a key that holds funds or is live on another
  network.

## Steps (draft)

1. Vault addon: Helm chart via ArgoCD, integrated storage (raft), one replica
   to start. Init and unseal are manual once (unseal keys and root token stay
   out of git; write down where they are kept).
2. Kubernetes auth method; a policy for web3signer that can only read its key
   path; a role bound to web3signer's ServiceAccount. No static token in the
   cluster.
3. Write keys 48-63 into Vault (KV v2), generated in a throwaway pod, never
   printed.
4. Web3Signer key configs of type `hashicorp` pointing at those paths (check
   the field names in the Web3Signer docs for 26.10.x before writing them).
   Remove the `keys` init container.
5. Switch over stop-first: scale remote-vc to 0, roll web3signer, confirm it
   loaded 16 keys (`signing_signers_loaded_count`), then start remote-vc and
   wait out doppelganger detection (start at least one clean epoch after the
   stop: see the 2026-11-23 finding in the drill report).
6. Alerts: Vault sealed or unreachable (web3signer cannot load keys at its
   next restart); drill: restart web3signer with Vault down.

## Since

- 2026-11-23: all 64 keys moved to Web3Signer, two signer groups (drill report D).

## Open after the first version

- TLS on Vault's listener (cert-manager), web3signer pinning it.
- 3 raft voters; auto-unseal (needs a KMS: not available in kind).
- Revoke the root token after setup; admin access through a scoped auth method.
- Vault audit device (who read which key, when).
