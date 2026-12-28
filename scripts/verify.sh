#!/bin/sh
# 验证同步合并:Kani 证明 + 协议模型穷举。需要 cargo install --locked kani-verifier && cargo kani setup
set -eu
cd "$(dirname "$0")/../core"
mkdir -p ../build
cargo kani --lib > ../build/kani.log 2>&1 & kani=$!
bad=0
cargo test --release --test model --test store -- --include-ignored || bad=1
wait $kani || bad=1
grep -E '^(Complete|error)|VERIFICATION:- FAILED' ../build/kani.log || bad=1
exit $bad
