#!/usr/bin/env bash
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
ghdl -i --std=08 --work=neorv32 "$root"/rtl/core/*.vhd
ghdl -i --std=08 "$root"/board/alu_bench/alu_tb.vhd
ghdl -m --std=08 alu_tb
for mode in 'false false' 'true false' 'true true'; do
  read -r shift4 fast_mul <<< "$mode"
  ghdl -r --std=08 alu_tb -gshift4="$shift4" -gfast_mul="$fast_mul" --assert-level=error
done
