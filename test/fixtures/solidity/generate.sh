#!/usr/bin/env bash
# Regenerates the golden vectors in test/fixtures/pool from Uniswap v3-core
# v1.0.0 and v4-core v4.0.0. Needs git and Foundry (forge).
#
#   test/fixtures/solidity/generate.sh
#
# forge installs the pinned compilers (solc 0.7.6 and 0.8.26) itself. To use
# local binaries instead, set SOLC_V3 and SOLC_V4 to their paths.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../pool"

clone() {
  local dir="$1" url="$2" tag="$3"
  if [ ! -d "$dir/.git" ]; then
    git clone --quiet --depth 1 --branch "$tag" "$url" "$dir"
  fi
  local actual
  actual="$(git -C "$dir" describe --tags --exact-match)"
  if [ "$actual" != "$tag" ]; then
    echo "$dir is at $actual, expected $tag" >&2
    exit 1
  fi
}

clone "$here/v3/lib/v3-core" https://github.com/Uniswap/v3-core.git v1.0.0
clone "$here/v4/lib/v4-core" https://github.com/Uniswap/v4-core.git v4.0.0
# The V3 harness borrows v4-core's forge-std.
git -C "$here/v4/lib/v4-core" submodule update --quiet --init lib/forge-std lib/solmate

run() {
  local project="$1" contracts="$2" solc="$3"
  (
    cd "$here/$project"
    mkdir -p vectors
    if [ -n "$solc" ]; then export FOUNDRY_SOLC="$solc"; fi
    FOUNDRY_DISABLE_NIGHTLY_WARNING=1 forge test --match-contract "$contracts"
  )
}

run v3 'V3MathVectors|V3PoolVectors' "${SOLC_V3:-}"
run v4 'V4MathVectors|V4PoolVectors' "${SOLC_V4:-}"

cp "$here"/v3/vectors/v3_math.json "$here"/v3/vectors/v3_pool.json "$out"/
cp "$here"/v4/vectors/v4_math.json "$here"/v4/vectors/v4_pool.json "$out"/
echo "Wrote $(cd "$out" && pwd)/{v3,v4}_{math,pool}.json"
