# What each host can actually do

Every claim below is taken from the official sources, not inferred. The point of
this file is to keep the Linux/macOS split honest: if a step is listed as
macOS-only, the reason is a specific call that has no Linux equivalent.

## Kernel: Linux works

`scripts/linux/setup-toolchain.py` in the UniXNU core builds, from source:

| Component | Pinned by | Why it cannot come from the host |
| --- | --- | --- |
| clang | `LLVM_COMMIT = 58c46bae...` | XNU's `kalloc_type` signatures need `__builtin_xnu_type_summary` / `_signature` / `_types_compatible`; `llvm-xnu-builtin-type.patch` adds them. Upstream clang has no fallback. |
| cctools ld64 | `CCTOOLS_PORT_REF = 1030.6.3-ld64-956.6` | `ld64.lld` has no `-image_base`, `-segaddr`, `-segment_order`, `-alias_list`, `-version_load_command`. Without `-image_base` the kernel links to `__TEXT 0x0` and prelink's ABI audit fails at `Native IOPMGR/IOService entry differs at 2`. |
| mig | `bootstrap_cmds-138` | xnu's build runs `MIGCC` over `osfmk/mach/*.defs`. |
| iig | `IIG_PORT_COMMIT` | `iokit/DriverKit/*.iig` must be expanded to `X_Methods` and `.iig.cpp`; prelink binds those symbols. |
| lzfse | `LZFSE_COMMIT` | decodes the IPSW kernelcache where macOS uses `compression_tool`. |
| hostcompat + shims | in-repo | xnu's `SETUP/` host tools expect Mach-O byte-swap helpers and `setmode`/`getmode`; `compat/` supplies them so no Apple SDK is read. |

The upstream project has verified this on hardware: `docs/MACOS-27-ARM64E.md`
records a full `arm64e` macOS 27.3 (`26C5035r`, `xnu-12377.121.6`) kernel built
on Arch Linux with upstream `clang-23`, booting a real device (Xiaomi Pad 7,
SM7675) to a complete graphical desktop.

That document also records the one patch the macOS 27 `arm64e` kernel needs and
iOS does not: `patches/xnu-12377/linux-iokit-vtable-compare.patch`. Without
`__builtin_load_member_function_pointer`, `OSMetaClassBase::_ptmf2ptf` returns
the same virtual thunk for different objects, and under LTO the compiler folds
three IOKit vtable override checks to `false`, so
`IOMobileFramebufferLegacy` never receives a power-state change and the boot
progress bar stops at about 50%. This matters for sheng for the same reason: the
display hand-off depends on that callback.

## Where the sheng kernel stops on Linux

A full local run on Linux (ubuntu-24.04, the toolchain of
`scripts/linux/setup-toolchain.py`, profile `macos-27.3-26C5035r`) built 22 of
the 23 kernel archives and stopped inside `build-gop-legacy-display-27.py`.
Five defects had to be fixed before it got that far; the sixth is the boundary.

Fixed and verified locally:

- `__ptrauth(key, addr, disc, "authenticates-null-values")`. The macOS 27 XNU
  headers use Apple clang's four-argument form in `bsd/sys/ucred.h`,
  `osfmk/ipc/ipc_port.h` and elsewhere. Upstream clang stops at three
  (`ParseDecl.cpp`, `Attr.td`) even though `PointerAuthQualifier` already
  carries the `AuthenticatesNullValues` bit, so the fourth argument now maps
  onto it. An unknown flag string is still a diagnostic.
- `-march=armv8.4-a` in `CROSS_EXTRA_FLAGS`. `osfmk/arm64/cswitch.s` reads
  `DIT`, which the assembler rejects below ARMv8.4 even with
  `-D__ARM_ARCH_8_4__=1`. The same flags also restore
  `__ARM_ARCH_8_2__..8_5__`, which `os/atomic_private.h` needs to pick the CAS
  form of `os_atomic_rmw_loop()`; without it `sched_clutch.c` fails on
  "Expecting CAS implementation of os_atomic_rmw_loop()".
- `DARWIN_TRIPLE` follows the profile. It was pinned to `arm64-apple-ios17.0`,
  which made every archive recipe's `-mios-version-min=27.0` a
  `-Werror,-Woverriding-option`.
- `llvm-objcopy` must be the toolchain's own build. Ubuntu's 18.1.3 rejects
  `--remove-section` on Mach-O, and the storage and adreno recipes rely on it
  to drop `__DATA,__mod_init_func`.
- `brew --prefix llvm` is the only brew call in the recipes; a shim answering
  it with the toolchain's own LLVM prefix is enough.

The boundary: `build-sheng-source-drivers.py` compiles `ShengHidInput`, whose
`<IOHIDDevice.h>` pulls `<HIDDriverKit/IOHIDDevice.h>`. That header is generated
by `iig` from `refer/IOHIDFamily/HIDDriverKit/IOHIDDevice.iig`, and expanding it
walks into `<MacTypes.h>` (CoreServices) and the DriverKit framework headers.
Those ship with Xcode, not with the open-source trees the Linux toolchain
builds. `iig` itself runs on Linux, so the gap is SDK headers only. On macOS the
same step finds them and needs nothing extra.

That is why `macos-install.yml` builds the kernel on its own runner when the
Linux job has no artifact to hand over, and why Homebrew LLVM stays off PATH
there: the HID and display sources must see Xcode's clang.

## Data seed: macOS only

`scripts/make-macos-data-seed.py` is the tool `board.toml` names as
`data_seed_tool`, and `prepare-macos-install.py` calls it as root. It needs:

- `hdiutil attach` / `detach` / `info` to mount the IPSW system volume and to
  attach the seed read-write (`os_mount`, `copy_template`)
- `ditto` to copy `/System/Library/Templates/Data` preserving owners — the
  template's owners are significant on macOS (`root`, `_windowserver`), and a
  plain `cp -a` from Linux cannot carry them onto an APFS volume it cannot mount
- APFS volume creation and the `packed_ramdisk` DBRDISK1 container, which the
  kernel mounts as the Data volume

There is no Linux APFS writer in the tree, and `unixnu` says so itself:

```
unixnu: on Linux the kernel step uses the toolchain of scripts/linux/setup-toolchain.py;
--skip-setup and seed-data-grow need macOS hdiutil
```

`scripts/unixnu/userdata.py` does read disk images without macOS (`udif.py`
parses the UDIF container directly), which is why the *root* windows can be
prepared on Linux. The Data seed is the part that cannot.

## Root policies: macOS only

`prepare-macos-install.py` builds them from the same mounted windows
(`make-root-policies.py --window NAME=RAW:VOLUME`), so it shares the constraint.

## Payload and boot image: either host

`payload.py` writes the FAT payload with `mtools` (`mformat`/`mcopy`) and
`bootimg` writes the Android boot header v0 in pure Python. Both run on Linux.

## Consequence for CI

`linux-kernel.yml` does the long, parallel, cacheable work on `ubuntu-24.04`:
toolchain (cached by content hash), dependency fetch, preflight, patches, kernel,
prelink, and the `__TEXT` base assertion. `macos-install.yml` runs only the
parts that need `hdiutil`, and takes the kernel as an artifact.

The macOS runner is the scarce resource, so the split moves roughly an hour of
XNU compilation off it.
