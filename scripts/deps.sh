#!/usr/bin/env bash
# Dependency checks: nothing third-party gets in without a pin we can diff.
#
#  1. JavaScript: our scripts (duty exporter, RPC prober and health sidecar,
#     alert sink) run from ConfigMaps on a stock node image and import only
#     Node built-ins. Every import/require must be a "node:" specifier: a bare
#     name ("http", "lodash") is resolved through node_modules or a registry,
#     which is where dependency confusion and typosquatting land. Dynamic
#     import()/require() of a non-literal and createRequire fail too: they
#     cannot be checked. A package.json must sit next to a lockfile.
#  2. Terraform: `terraform init -backend=false -lockfile=readonly` in every
#     env that has a .terraform.lock.hcl. A provider version that does not
#     match the lock, a provider missing from it, or a download whose hash is
#     not in it fails, so a provider can only change through a lockfile diff
#     in a reviewed PR. Terraform is a pinned release, sha256 checked (the
#     SHA256SUMS file was verified against HashiCorp's PGP key when pinned).
#  3. Negative fixtures in tests/deps: each case must make its check fail.
#
# Needs python3, curl, unzip; network for the Terraform registry.
set -euo pipefail
cd "$(dirname "$0")/.."

TERRAFORM_VERSION=1.17.3 # keep in step with .tool-versions
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  platform=linux_amd64  sha=c020da3e2b9e6ab1484119034bfe4233aa2b1669fc10e2455edded020ccd0510 ;;
  Linux-aarch64) platform=linux_arm64  sha=f776c79bfd8ab9c2ddef36a2a2c27b8b44f9cd0ab56f7e6ce1e39e5884a985db ;;
  Darwin-arm64)  platform=darwin_arm64 sha=1ec818694f4905a016f34daf131ea6e8a058d1c8fb031eca3b63a19d1f22d184 ;;
  Darwin-x86_64) platform=darwin_amd64 sha=f5dc415ff9368b0856f3c97c90191bf4715f9f9cfcbd6e9c9926515cd1f9f2c4 ;;
  *) echo "no pinned terraform build for $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

mkdir -p .local
work=$(mktemp -d "$PWD/.local/deps.XXXXXX")
trap 'rm -rf "$work"' EXIT
failed=""

# js_check <dir> [path to skip]...: non-zero if any script imports a non-node: module
js_check() {
  python3 - "$@" <<'PY'
import os, re, sys
root, skip = sys.argv[1], [os.path.normpath(p) for p in sys.argv[2:]]
EXT = (".js", ".mjs", ".cjs", ".ts", ".mts", ".cts")
LOCKS = ("package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml")
static = [
    re.compile(r"""\bimport\s+(?:[\w$*{}\s,]+?\s+from\s+)?['"]([^'"]+)['"]"""),  # import x from 'm' / import 'm'
    re.compile(r"""\bexport\s+[\w$*{}\s,]+?\s+from\s+['"]([^'"]+)['"]"""),       # export ... from 'm'
    re.compile(r"""\bimport\s*\(\s*['"]([^'"]+)['"]\s*\)"""),                    # import('m')
    re.compile(r"""\brequire\s*\(\s*['"]([^'"]+)['"]\s*\)"""),                   # require('m')
]
unverifiable = [
    (re.compile(r"""\bimport\s*\(\s*[^'"\s)]"""), "dynamic import() of a non-literal"),
    (re.compile(r"""\brequire\s*\(\s*[^'"\s)]"""), "require() of a non-literal"),
    (re.compile(r"""\bcreateRequire\b"""), "createRequire"),
]
bad, files = [], 0
for d, dirs, names in os.walk(root):
    dirs[:] = [x for x in dirs if x not in (".git", ".local", "node_modules", ".terraform")
               and os.path.normpath(os.path.join(d, x)) not in skip]
    if "package.json" in names and not any(l in names for l in LOCKS):
        bad.append(f"{os.path.join(d, 'package.json')}: no lockfile next to it ({', '.join(LOCKS)})")
    for n in names:
        if not n.endswith(EXT):
            continue
        p = os.path.join(d, n); files += 1
        src = open(p, encoding="utf-8", errors="replace").read()
        line = lambda m: src.count("\n", 0, m.start()) + 1
        for rx in static:
            for m in rx.finditer(src):
                if not m.group(1).startswith("node:"):
                    bad.append(f"{p}:{line(m)}: imports '{m.group(1)}' (only node: built-ins are allowed)")
        for rx, what in unverifiable:
            for m in rx.finditer(src):
                bad.append(f"{p}:{line(m)}: {what} (cannot be checked)")
print(f"{files} script(s) under {root}")
for b in bad:
    print("  " + b)
sys.exit(1 if bad else 0)
PY
}

terraform_bin() {
  local dir=.local/tools/terraform-$TERRAFORM_VERSION
  if [ ! -x "$dir/terraform" ]; then
    mkdir -p "$dir"
    local zip=$dir/terraform.zip
    curl -sSfL -o "$zip" \
      "https://releases.hashicorp.com/terraform/$TERRAFORM_VERSION/terraform_${TERRAFORM_VERSION}_$platform.zip"
    if [ "$(sha256 "$zip")" != "$sha" ]; then
      echo "terraform $TERRAFORM_VERSION $platform: checksum mismatch" >&2; rm -f "$zip"; exit 1
    fi
    unzip -q -o "$zip" terraform -d "$dir"
    rm -f "$zip"
  fi
  echo "$dir/terraform"
}

# tf_check <dir>: init against the committed lockfile, never writing it.
# .terraform goes under .local (TF_DATA_DIR), not into the env directory.
tf_check() {
  local d=$1 data
  data="$work/tf-$(echo "$d" | tr / _)"
  TF_DATA_DIR=$data TF_IN_AUTOMATION=1 "$tf" -chdir="$d" init \
    -backend=false -lockfile=readonly -input=false -no-color >"$data.log" 2>&1 || { cat "$data.log"; return 1; }
  echo "$d: providers match .terraform.lock.hcl"
}

echo "## 1. JavaScript imports only node: built-ins"
js_check . tests/deps || failed="$failed js"

echo "## 2. Terraform providers match the lockfile"
tf=$(terraform_bin)
"$tf" version | head -1
export TF_PLUGIN_CACHE_DIR=$PWD/.local/tools/terraform-plugin-cache
mkdir -p "$TF_PLUGIN_CACHE_DIR"
for lock in $(find envs -name .terraform.lock.hcl | sort); do
  tf_check "$(dirname "$lock")" || failed="$failed $(dirname "$lock")"
done
# every env with Terraform code has a lockfile
for d in $(find envs -name '*.tf' -exec dirname {} \; | sort -u); do
  [ -f "$d/.terraform.lock.hcl" ] || { echo "$d: no .terraform.lock.hcl"; failed="$failed $d"; }
done

echo "## 3. negative fixtures fail"
for c in tests/deps/js-*; do
  if js_check "$c" >"$work/out" 2>&1; then
    echo "FAIL $c: passed"; cat "$work/out"; failed="$failed $c"
  else
    echo "ok   $c: rejected"; sed 's/^/    /' "$work/out"
  fi
done
# the fixture lockfiles must not be rewritten by the check, even on failure
for c in tests/deps/tf-*; do
  before=$(sha256 "$c/.terraform.lock.hcl" 2>/dev/null || echo none)
  # outside the plugin cache: a cached provider would hide a hash mismatch
  if TF_PLUGIN_CACHE_DIR= tf_check "$c" >"$work/out" 2>&1; then
    echo "FAIL $c: passed"; cat "$work/out"; failed="$failed $c"
  else
    echo "ok   $c: rejected"; grep -E 'Error|locked|lock file|checksum|hash' "$work/out" | sed 's/^/    /' | head -6
  fi
  [ "$before" = "$(sha256 "$c/.terraform.lock.hcl" 2>/dev/null || echo none)" ] \
    || { echo "FAIL $c: lockfile was changed"; failed="$failed $c"; }
done

if [ -n "$failed" ]; then echo "FAILED:$failed"; exit 1; fi
echo "all dependency checks passed"
