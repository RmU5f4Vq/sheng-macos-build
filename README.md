# sheng macOS build split: Linux runner + macOS runner

Builds the macOS 27.3 boot image for the Xiaomi Pad 6S Pro 12.4 (`sheng`,
SM8550) with the work split by what each host can actually do. Nothing here
reimplements UniXNU: both workflows call the official `unixnu` CLI and the
device repository's own scripts.

## Why the split exists

The official `UniXNU/UniXNU-sheng` CI runs the whole build on `macos-26`,
because two things need macOS and everything else does not.

| Step | Host | Why |
| --- | --- | --- |
| dependency fetch, preflight, patches | either | plain Python |
| kernel (XNU + board archives + prelink) | **Linux** | `scripts/linux/setup-toolchain.py` builds clang with `__builtin_xnu_type_*`, cctools `ld64`, `mig` and `iig` from source; no Apple SDK is read |
| payload (FAT, kernel args, addon) | either | `mtools`, pure Python |
| boot image (Android header v0) | either | pure Python |
| Data seed (`make-macos-data-seed.py`) | **macOS only** | mounts the IPSW system volume with `hdiutil` and copies `/System/Library/Volumes/Data` templates with `ditto` so the owners (`root`, `_windowserver`) survive |
| root policies (`make-root-policies.py`) | **macOS only** | needs the same mounted windows to sign the policy bundles |

So: Linux does the kernel, macOS does the install media.

## Workflows

### `linux-kernel.yml` — ubuntu-24.04

Installs the official Linux toolchain (cached by the hash of
`setup-toolchain.py` and `llvm-xnu-builtin-type.patch`), configures the board
with `--os macos-27`, and builds the kernel through `build-kernel-cold.sh`,
which breaks the prelink <-> archive cycle the way CI does.

It then proves the artifact is a real kernel before uploading it:

- `file` must report Mach-O 64-bit
- `otool -l` must show `__TEXT` at `0xfffffff007004000`

That second check is the one that matters. `ld64.lld` silently links the kernel
to `__TEXT 0x0` because it has no `-image_base`; only cctools `ld64` gets the
kernelcache base right, and a wrong base fails prelink's ABI audit with
`Native IOPMGR/IOService entry differs at 2`.

### `macos-install.yml` — macos-26

Consumes the kernel artifact from `linux-kernel.yml` (`kernel_run_id`), runs
`prepare-macos-install.py` to make the Data seed and sign the root policies,
then builds the payload and boot image.

## Skipping OOBE (Setup Assistant)

`sheng` on macOS boots to Setup Assistant by default, which asks for a language,
a network and an Apple Account before it will show a desktop. The official way
to bypass it is `make-macos-data-seed.py --skip-setup`, which the device
repository drives through `board.toml`:

```toml
["os_overrides"."macos-27.3-26C5035r"."payload"."runtime"]
"skip_setup" = false   # <- must be true
```

and by keeping `payload.skip_setup_tool` out of the override's `remove` list,
which the stock board currently removes:

```toml
["os_overrides"."macos-27.3-26C5035r"]
"remove" = ["payload.skip_setup_tool", ...]   # <- drop the first entry
```

`scripts/apply-oobe-skip.py` in this repository makes both edits and verifies
them.

What `--skip-setup` actually writes, per `make-macos-data-seed.py`:

- `/private/var/db/.AppleSetupDone` — `loginwindow` shows its login window
  instead of Language Chooser and Setup Assistant
- a managed `SkipSetupItems`, so a new user's first login skips the per-user panes
- `.skipbuddy` in the seeded home — without it `MiniLauncherPlugin` starts
  MiniBuddy, which with every pane skipped never finishes, so `loginwindow`
  never starts the Dock and Finder

Combined with `--auto-login` (also passed by `prepare-macos-install.py`, using
`UNIXNU_LAB_PASSWORD`), the device comes up on the desktop without any input.

## Required repository secrets

| Secret | Used by | Meaning |
| --- | --- | --- |
| `UNIXNU_UNIQUE_CHIP_ID` | both | platform seed of the device, 8 hex digits; baked into the images, stored in no repository |
| `UNIXNU_LAB_PASSWORD` | macOS | password of the `unixnu` administrator account the seed creates |

Both are already set on the fork this repository targets.

## Running it

1. `linux-kernel.yml` → note the run id.
2. `macos-install.yml` with `kernel_run_id` set to it, `skip_setup: true`.
3. Flash `boot.img` and `payload.img` with the device repository's
   `scripts/build-flash-image.sh`.

## Setting the secrets (web UI)

`Settings → Secrets and variables → Actions → New repository secret`:

1. `UNIXNU_UNIQUE_CHIP_ID` — the 8 hex digit platform seed of the device. It is
   baked into `payload.img`/`boot.img` and must never be committed; `board.toml`
   only records `adt.unique_chip_id = "required"`.
2. `UNIXNU_LAB_PASSWORD` — the password of the `unixnu` administrator account
   `make-macos-data-seed.py` creates with `--user`. `prepare-macos-install.py`
   fails with `Set UNIXNU_LAB_PASSWORD to create the macOS administrator account`
   when it is missing.

Both are the same values already set on `RmU5f4Vq/UniXNU-sheng`. GitHub never
returns a secret's value, so they have to be entered again here.

Optional: `UNIXNU_DEVICE_TOKEN` — a PAT with `repo` on the device repository.
Without it the workflows use `github.token`, which is enough while the device
repository is `RmU5f4Vq/UniXNU-sheng` (same owner).
