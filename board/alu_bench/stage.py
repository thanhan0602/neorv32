"""Prepare three independent Vivado build directories using the same firmware."""
from pathlib import Path
import shutil
import sys

root = Path(__file__).resolve().parents[2]
image = root / 'sw/example/alu_bench/neorv32_imem_image.vhd'
if not image.exists():
    sys.exit('Run make -C sw/example/alu_bench image first')
for name, shift, mul in [('base', False, False), ('shift4', True, False), ('dsp', True, True)]:
    dest = Path(sys.argv[1]) / name
    dest.mkdir(parents=True)  # refuse to reuse stale project products
    shutil.copytree(root / 'rtl/core', dest / 'rtl/core')
    shutil.copyfile(image, dest / 'rtl/core' / image.name)
    board = dest / 'board'
    board.mkdir()
    for pattern in ('*.vhd', '*.sv', '*.xdc', 'create_project.tcl'):
        for file in (root / 'board').glob(pattern):
            shutil.copy(file, board)
    (board / 'ebaz_alu_config.vhd').write_text(
        'package ebaz_alu_config is\n'
        f'  constant shift4_en : boolean := {str(shift).lower()};\n'
        f'  constant fast_mul_en : boolean := {str(mul).lower()};\n'
        'end package;\n')
    shutil.copy(Path(__file__).with_name('build.tcl'), dest)
