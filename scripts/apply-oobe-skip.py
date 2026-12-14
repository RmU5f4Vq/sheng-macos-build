#!/usr/bin/env python3
"""Turn on the macOS OOBE bypass in a sheng device repository.

`sheng` on macOS boots into Setup Assistant by default. The official way to skip
it is the Data seed the payload ships, made by scripts/make-macos-data-seed.py
with --skip-setup (see board.toml [payload.runtime] skip_setup and the
data_seed_tool it names). Two keys control it, and the stock board has both set
the wrong way for an unattended image:

  1. ["os_overrides"."macos-27.3-26C5035r"."payload"."runtime"] skip_setup
     is false; it must be true.
  2. ["os_overrides"."macos-27.3-26C5035r"] remove lists
     "payload.skip_setup_tool", which deletes the very tool the flag needs;
     that entry must go.

The script edits board.toml in place, keeps a .bak copy, and re-reads the result
to prove both keys are what the build needs. Run it from the repository root:

    python3 scripts/apply-oobe-skip.py [DEVICE_DIR]
"""
import shutil
import sys
import tomllib
from pathlib import Path

OVERRIDE = 'macos-27.3-26C5035r'
SKIP_KEY = 'payload.skip_setup_tool'


def load(board):
    return tomllib.loads(board.read_text())


def check(board, source):
    """Both keys as the build needs them, or a message naming what is wrong."""
    data = tomllib.loads(source)
    overrides = data.get('os_overrides', {})
    entry = overrides.get(OVERRIDE)
    if entry is None:
        return f'board.toml has no [os_overrides."{OVERRIDE}"]'
    runtime = entry.get('payload', {}).get('runtime', {})
    if runtime.get('skip_setup') is not True:
        return f'[os_overrides."{OVERRIDE}".payload.runtime] skip_setup is not true'
    if SKIP_KEY in entry.get('remove', []):
        return f'[os_overrides."{OVERRIDE}"] remove still lists {SKIP_KEY}'
    tool = data.get('payload', {}).get('skip_setup_tool')
    if not tool:
        return 'board.toml names no skip_setup_tool'
    # payload.py runs `python3 ctx.tree / tool_path`: the tool is resolved in the
    # assembled tree, which merges the core checkout and the device repository,
    # so it may legitimately live in either -- and in CI both are separate
    # checkouts that this script never sees. Report only when a core checkout is
    # reachable and the tool is in neither tree.
    candidates = [board.parent, *core_dirs(board)]
    present = [c for c in candidates if c.is_dir()]
    if present and not any((c / tool).is_file() for c in present):
        if any((c / 'scripts/unixnu').is_dir() for c in present):
            return f'skip_setup_tool {tool} is in neither the device repository nor the core checkout'
    return None


def core_dirs(board):
    """Candidate core checkouts beside the device repository (board.toml [package] unixnu)."""
    data = tomllib.loads(board.read_text())
    unixnu = data.get('package', {}).get('unixnu')
    if not unixnu:
        return ()
    path = Path(unixnu)
    return (path if path.is_absolute() else (board.parent / path).resolve(),)


def main():
    device = Path(sys.argv[1] if len(sys.argv) > 1 else '.').resolve()
    board = device / 'board.toml'
    if not board.is_file():
        sys.exit(f'{board} not found; pass the device repository directory')

    original = board.read_text()
    data = tomllib.loads(original)
    if OVERRIDE not in data.get('os_overrides', {}):
        sys.exit(f'board.toml has no [os_overrides."{OVERRIDE}"]')

    lines = original.splitlines(keepends=True)
    in_override = False
    in_runtime = False
    changed = []

    for index, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith('['):
            in_override = stripped == f'["os_overrides"."{OVERRIDE}"]'
            in_runtime = stripped == f'["os_overrides"."{OVERRIDE}"."payload"."runtime"]'
            continue

        if in_runtime and stripped.startswith('"skip_setup"'):
            if stripped != '"skip_setup" = true':
                lines[index] = line[:len(line) - len(line.lstrip())] + '"skip_setup" = true\n'
                changed.append('skip_setup -> true')
            in_runtime = False
            continue

        if in_override and stripped.startswith('"remove"'):
            indent = line[:len(line) - len(line.lstrip())]
            values = data['os_overrides'][OVERRIDE]['remove']
            kept = [value for value in values if value != SKIP_KEY]
            if len(kept) != len(values):
                rendered = ', '.join(f'"{value}"' for value in kept)
                lines[index] = f'{indent}"remove" = [{rendered}]\n'
                changed.append(f'remove: dropped {SKIP_KEY}')
            in_override = False

    if not changed:
        problem = check(board, original)
        if problem:
            sys.exit(f'nothing to change, but the board is still wrong: {problem}')
        print('board.toml already skips OOBE; no change')
        return

    shutil.copyfile(board, board.with_suffix('.toml.bak'))
    board.write_text(''.join(lines))

    problem = check(board, board.read_text())
    if problem:
        shutil.copyfile(board.with_suffix('.toml.bak'), board)
        sys.exit(f'the edit did not verify ({problem}); board.toml restored')

    for item in changed:
        print('changed:', item)
    print(f'{board}: OOBE bypass enabled, backup at {board.with_suffix(".toml.bak").name}')


if __name__ == '__main__':
    main()
