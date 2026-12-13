Negative fixtures for `scripts/deps.sh`. Each directory must make its check
fail; none of this code is run or deployed.

- `js-*`: imports that are not `node:` built-ins, and a `package.json` with no
  lockfile.
- `tf-*`: a provider missing from the lockfile, a version that does not match
  it, and a lockfile whose hashes do not match what the registry serves (what
  a swapped provider package looks like).
