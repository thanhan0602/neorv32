#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
ghdl -i --std=08 --work=neorv32 "$root"/rtl/core/*.vhd
ghdl -i --std=08 "$root/sim/btfnt/btfnt_tb.vhd"
ghdl -m --std=08 btfnt_tb
prefix=${RISCV_PREFIX:-riscv64-unknown-elf-}
for march in rv32i rv32ic; do
  compressed=false
  if [[ "$march" == rv32ic ]]; then compressed=true; fi
  "${prefix}gcc" -march="$march"_zifencei -mabi=ilp32 -nostdlib -nostartfiles -Wl,-Ttext=0,--no-relax \
    -o branches.elf "$root/sim/btfnt/branches.S"
  "${prefix}objcopy" -O binary -j .text branches.elf branches.bin
  od -An -v -tx4 -w4 branches.bin > branches.hex
  for wait_cycles in 0 3; do
    for constant_time in false true; do
      for predict in false true; do
        ghdl -r --std=08 btfnt_tb -gpredict="$predict" -gcompressed="$compressed" \
          -gconstant_time="$constant_time" -gbus_wait="$wait_cycles" --assert-level=error > "$predict.log" || {
            tail -20 "$predict.log"
            exit 1
          }
        rg -o 'RET .*' "$predict.log" > "$predict.trace"
        printf '%s wait=%s constant_time=%s predict=%s ' "$march" "$wait_cycles" "$constant_time" "$predict"
        rg -o 'BTFNT PASS.*' "$predict.log"
      done
      diff -u false.trace true.trace
    done
  done
done
