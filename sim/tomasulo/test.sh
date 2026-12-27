#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
prefix=${RISCV_PREFIX:-riscv64-unknown-elf-}
log_dir=$work
if [[ -n "${TOMASULO_LOG_DIR:-}" ]]; then
  log_dir=$(realpath -m "$TOMASULO_LOG_DIR")
  mkdir -p "$log_dir"
fi
cd "$work"
ghdl -i --std=08 --work=neorv32 "$root"/rtl/core/*.vhd
ghdl -i --std=08 "$root/sim/tomasulo/"*_tb.vhd
for unit in rob rename rs; do
  ghdl -m --std=08 "${unit}_tb"
  ghdl -r --std=08 "${unit}_tb" --assert-level=error --stop-time=10us > "$log_dir/$unit.log" || {
    cat "$log_dir/$unit.log"
    exit 1
  }
  rg --no-line-number --no-filename -o "${unit^^} PASS" "$log_dir/$unit.log"
done
ghdl -m --std=08 mvp_tb
"${prefix}gcc" -march=rv32i_zicsr -mabi=ilp32 -nostdlib -nostartfiles \
  -Wl,-Ttext=0,--no-relax -o mvp.elf "$root/sim/tomasulo/mvp.S"
"${prefix}objcopy" -O binary -j .text mvp.elf mvp.bin
od -An -v -tx4 -w4 mvp.bin > mvp.hex
RANDOM=${TOMASULO_SEED:-2026}
delays=(0 1 2 3 16)
# Sample eight disjoint ranges above the directed short delays; skip the directed 16.
for ((i = 0; i < 8; i++)); do
  delay=$((4 + 4 * i + RANDOM % 4))
  if ((delay >= 16)); then delay=$((delay + 1)); fi
  delays+=("$delay")
done
for delay in "${delays[@]}"; do
  for fault in false true; do
    stem="$log_dir/delay-${delay}_fault-${fault}"
    for tomasulo in false true; do
      run="$stem.tomasulo-$tomasulo"
      ghdl -r --std=08 mvp_tb -gload_delay="$delay" -gfault="$fault" -gtomasulo="$tomasulo" \
        --ieee-asserts=disable --assert-level=error > "$run.log" || { tail -25 "$run.log"; exit 1; }
      rg --no-line-number --no-filename -o 'RET .*|STORE .*' "$run.log" > "$run.trace"
      printf 'tomasulo=%s delay=%s fault=%s ' "$tomasulo" "$delay" "$fault"
      rg --no-line-number --no-filename -o 'MVP PASS.*' "$run.log"
    done
    diff -u "$stem.tomasulo-false.trace" "$stem.tomasulo-true.trace"
  done
done

# Use the same program and trap handler, changing only the first LW displacement.
"${prefix}gcc" -march=rv32i_zicsr -mabi=ilp32 -nostdlib -nostartfiles \
  -Wa,--defsym,MISALIGNED=1 -Wl,-Ttext=0,--no-relax -o mvp.elf "$root/sim/tomasulo/mvp.S"
"${prefix}objcopy" -O binary -j .text mvp.elf mvp.bin
od -An -v -tx4 -w4 mvp.bin > mvp.hex
stem="$log_dir/misaligned"
for tomasulo in false true; do
  run="$stem.tomasulo-$tomasulo"
  ghdl -r --std=08 mvp_tb -gmisaligned=true -gtomasulo="$tomasulo" \
    --ieee-asserts=disable --assert-level=error > "$run.log" || { tail -25 "$run.log"; exit 1; }
  rg --no-line-number --no-filename -o 'RET .*|STORE .*' "$run.log" > "$run.trace"
  printf 'tomasulo=%s misaligned=true ' "$tomasulo"
  rg --no-line-number --no-filename -o 'MVP PASS.*' "$run.log"
done
diff -u "$stem.tomasulo-false.trace" "$stem.tomasulo-true.trace"

# IRQ and halt can occur at different PCs in the two backends. Each scoreboard
# checks its own precise entry/return boundary and final architectural state.
for scenario in irq debug; do
  "${prefix}gcc" -march=rv32i_zicsr -mabi=ilp32 -nostdlib -nostartfiles \
    -Wl,-Ttext=0,--no-relax,-e,_start -o "$scenario.elf" "$root/sim/tomasulo/$scenario.S"
  "${prefix}objcopy" -O binary -j .text "$scenario.elf" "$scenario.bin"
  od -An -v -tx4 -w4 "$scenario.bin" > "$scenario.hex"
  ghdl -m --std=08 "${scenario}_tb"
  for tomasulo in false true; do
    log="$log_dir/$scenario.tomasulo-$tomasulo.log"
    if ! ghdl -r --std=08 "${scenario}_tb" -gtomasulo="$tomasulo" \
      --ieee-asserts=disable --assert-level=error --stop-time=12us > "$log" 2>&1; then
      tail -n 30 "$log"
      exit 1
    fi
    printf 'tomasulo=%s ' "$tomasulo"
    rg --no-line-number --no-filename -o "${scenario^^} PASS .*" "$log" || { tail -n 30 "$log"; exit 1; }
  done
done