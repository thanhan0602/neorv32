#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Optional path for the successful long-stall waveform, outside the scratch directory.
wave=()
if [[ -n "${OOO_WAVE:-}" ]]; then wave=("--wave=$(realpath -m "$OOO_WAVE")"); fi
prefix=${RISCV_PREFIX:-riscv64-unknown-elf-}
# Keep artifacts for every configuration when explicitly requested.
log_dir=$work
if [[ -n "${OOO_LOG_DIR:-}" ]]; then
  log_dir=$(realpath -m "$OOO_LOG_DIR")
  mkdir -p "$log_dir"
  {
    ghdl --version
    "${prefix}gcc" --version
    "${prefix}objcopy" --version
  } > "$log_dir/tools.txt"
fi
cd "$work"
ghdl -i --std=08 --work=neorv32 "$root"/rtl/core/*.vhd
ghdl -i --std=08 "$root/sim/ooo/ooo_tb.vhd"
ghdl -m --std=08 ooo_tb
for compressed in false true; do
  flags=(-march=rv32im_zicsr)
  if [[ "$compressed" == true ]]; then flags=(-march=rv32imc_zicsr -Wa,--defsym,COMPRESSED=1); fi
  "${prefix}gcc" "${flags[@]}" -mabi=ilp32 -nostdlib -nostartfiles -Wl,-Ttext=0,--no-relax -o window.elf "$root/sim/ooo/window.S"
  "${prefix}objcopy" -O binary -j .text window.elf window.bin
  od -An -v -tx4 -w4 window.bin > window.hex
  for config in '0 false 0' '1 false 0' '2 false 0' '3 false 0' '16 false 0' '16 false 1' '16 false 2' '16 false 3' '16 true 0'; do
    read -r delay fault rf <<< "$config"
    stem="$log_dir/c-${compressed}_delay-${delay}_fault-${fault}_rf-${rf}"
    for ooo in false true; do
      opts=()
      if [[ "$config,$ooo,$compressed" == '16 false 0,true,false' ]]; then opts=("${wave[@]}"); fi
      log="$stem.ooo-$ooo.log"
      ghdl -r --std=08 ooo_tb -gooo="$ooo" -gload_delay="$delay" -gfault="$fault" -grf_style="$rf" -gcompressed="$compressed" "${opts[@]}" --ieee-asserts=disable --assert-level=error > "$log" || { tail -25 "$log"; exit 1; }
      rg -o 'RET .*' "$log" > "$stem.ooo-$ooo.trace"
      printf 'ooo=%s compressed=%s delay=%s fault=%s rf=%s ' "$ooo" "$compressed" "$delay" "$fault" "$rf"
      rg -o 'OoO PASS.*' "$log"
    done
    diff -u "$stem.ooo-false.trace" "$stem.ooo-true.trace"
  done
done
