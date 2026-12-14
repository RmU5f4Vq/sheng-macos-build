#!/usr/bin/env bash
# Prove a Linux host can build the sheng macOS kernel before CI spends an hour
# on it. Mirrors what linux-kernel.yml checks, so a failure here is the same
# failure there.
#
#   scripts/verify-linux-host.sh [CORE_DIR] [DEVICE_DIR]
#
# CORE_DIR defaults to ./UniXNU, DEVICE_DIR to ./device or ./UniXNU-sheng.
set -euo pipefail

CORE=${1:-${UNIXNU_CORE:-UniXNU}}
DEVICE=${2:-${UNIXNU_DEVICE:-}}

fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
ok()   { printf 'ok    %s\n' "$*"; }

[ "$(uname -s)" = Linux ] || fail "not Linux: $(uname -s)"
[ "$(uname -m)" = aarch64 ] || printf 'note  %s: the toolchain builds AArch64 only\n' "$(uname -m)"

# setup-toolchain.py refuses non-glibc hosts; the XNU SETUP tools need setmode.
ldd --version 2>&1 | head -1 | grep -qi 'glibc\|GNU libc' || fail "not a glibc host"

[ -f "$CORE/scripts/linux/setup-toolchain.py" ] || fail "no $CORE/scripts/linux/setup-toolchain.py: wrong core checkout?"
[ -d "$CORE/scripts/unixnu" ] || fail "no $CORE/scripts/unixnu: wrong core checkout?"
ok "core checkout at $CORE"

if [ -z "$DEVICE" ]; then
  for candidate in device UniXNU-sheng; do
    [ -f "$candidate/board.toml" ] && { DEVICE=$candidate; break; }
  done
fi
[ -n "$DEVICE" ] && [ -f "$DEVICE/board.toml" ] || fail "no device repository with board.toml found"
ok "device checkout at $DEVICE"

# The official dependency probe: it reports every missing host tool and library.
if python3 "$CORE/scripts/linux/setup-toolchain.py" --check >/tmp/verify-host-check.log 2>&1; then
  ok "host dependencies: $(tail -1 /tmp/verify-host-check.log)"
else
  printf 'FAIL  host dependencies\n' >&2
  grep -E 'missing|llvm-config' /tmp/verify-host-check.log >&2 || tail -5 /tmp/verify-host-check.log >&2
  exit 1
fi

# The board must carry the macOS profile and the defconfig the workflow builds.
python3 - "$DEVICE" <<'PY' || exit 1
import sys, tomllib
from pathlib import Path
device = Path(sys.argv[1])
board = tomllib.loads((device / 'board.toml').read_text())
profiles = list(board.get('os_overrides', {}))
macos = [name for name in profiles if name.startswith('macos-')]
if not macos:
    sys.exit('FAIL  board.toml has no macOS os_override')
print('ok    macOS profile:', macos[0])
if not (device / 'configs/sheng_macos_defconfig').is_file():
    sys.exit('FAIL  configs/sheng_macos_defconfig is missing')
print('ok    defconfig: configs/sheng_macos_defconfig')
seed = board.get('payload', {}).get('skip_setup_tool')
if seed:
    found = [p for p in (device, *(Path(device).parent / 'UniXNU',)) if (p / seed).is_file()]
    print('ok    skip_setup_tool:', seed, '(found in', found[0].name if found else 'neither tree', ')')
PY

# cctools ld64 is what makes the kernel link at the kernelcache base; ld64.lld
# silently uses __TEXT 0x0.
prefix=${UNIXNU_TOOLCHAIN:-/opt/unixnu-linux}
if [ -x "$prefix/CommandLineTools/usr/bin/ld" ]; then
  version=$("$prefix/CommandLineTools/usr/bin/ld" -v 2>&1 | head -1)
  case "$version" in
    *ld64*) ok "ld64: $version" ;;
    *) fail "the linker is not cctools ld64: $version" ;;
  esac
  [ -x "$prefix/XcodeDefault.xctoolchain/usr/bin/iig" ] && ok "iig present" \
    || fail "no iig in $prefix/XcodeDefault.xctoolchain/usr/bin"
  [ -x "$prefix/llvm/bin/clang" ] && ok "toolchain clang present" \
    || fail "no clang in $prefix/llvm/bin"
else
  printf 'note  toolchain not installed yet: run sudo python3 %s/scripts/linux/setup-toolchain.py %s\n' "$CORE" "$prefix"
fi

printf '\nhost is ready for linux-kernel.yml\n'
