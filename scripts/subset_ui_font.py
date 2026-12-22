#!/usr/bin/env python3
"""Subset the official MapleMonoNL-CN v7.9 archive for fixed UI text."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SHA256 = 'fd5a5c9a0dcc04b356b5ada97b922669cec09d47f32c7886abe3cb2da9b43643'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    args = parser.parse_args()
    if hashlib.sha256(args.archive.read_bytes()).hexdigest() != SHA256:
        parser.error('Expected the official v7.9 MapleMonoNL-CN.zip')
    # Include non-ASCII source characters too, so fixed labels outside ARB survive.
    chars = set()
    for path in (ROOT / 'app/lib').rglob('*'):
        if path.suffix in {'.dart', '.arb'}:
            chars.update(c for c in path.read_text() if ord(c) > 127)
    assert chars, 'No UI characters found'
    output = ROOT / 'app/assets/fonts/maple_mono/MapleMonoNL-UI.ttf'
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        with zipfile.ZipFile(args.archive) as archive:
            source = directory / 'source.ttf'
            source.write_bytes(archive.read('MapleMonoNL-CN-Regular.ttf'))
        text = directory / 'text.txt'
        text.write_text(''.join(sorted(chars)), encoding='utf-8')
        subprocess.run(['pyftsubset', str(source), f'--text-file={text}',
                        f'--output-file={output}', '--name-IDs=*',
                        '--name-languages=*'], check=True)
        assert output.stat().st_size < source.stat().st_size
    print(f'{len(chars)} requested UI characters; {output.stat().st_size} bytes')


if __name__ == '__main__':
    main()
