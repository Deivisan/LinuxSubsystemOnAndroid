# Portable deployment artifact

`D:\db\Software\Codex\Terp\LSALIVE` is the only canonical LSA source tree.
Build a deployment release from it with:

```powershell
powershell -ExecutionPolicy Bypass -File D:\db\Software\Codex\Terp\LSALIVE\tools\build_deploy_package.ps1
```

The builder writes the current release to `D:\db\Software\Codex\Terp\LSADeploy`.
It first rebuilds the two payload archives from `source/`, retains any previous
payload and release under `D:\db\Software\Codex\Terp\tmp\backups`, and leaves
its clean-extraction evidence under `D:\db\Software\Codex\Terp\tmp\package-builds`.
It never relies on an adjacent source checkout at deployment time.

The release contains exact, checksum-pinned Android application assets:

- Termux:API `com.termux.api`, version `0.53.0` / code `1002`
- LSA X11 `com.phsphorus.lsa.x11`, version `1.03.01-0fff278-07.09.26` / code `15`

The LSA X11 artifact is rebuilt from the recorded designated workspace and
retains the prior APK signing certificate. Its checksum, workspace revision,
and source-workspace state are bound in `manifest/LSA-X11-BUILD.tsv`. The
Termux:API artifact was acquired from the known-good target into the temporary
approved-artifact area, verified against its installed package hash, and then
admitted as an explicitly versioned release asset. Neither release asset
contains an LSA device secret.

## Phone operation

Copy or extract `LSADeploy` anywhere reachable by the phone, become Android
root, and invoke its own script:

```sh
cd /any/location/LSADeploy
./deploy.sh
```

`deploy.sh` resolves its own directory before reading payloads, manifests, or
APKs. It is not dependent on the caller's directory.

`./deploy.sh framework-only` performs the initial framework installation and
report only. `./deploy.sh resume-rootfs` requests full deployment while making
an interrupted debootstrap second stage explicit. A normal `./deploy.sh` is
the full path.

The deployment stages are:

1. Validate root, supported Termux identity, dynamic Termux UID/GID, free
   storage, existing payload/rootfs/session state, and all architecture axes.
2. Install RootStart and NonRootStart framework payloads after preserving an
   inactive prior installation. Active RootStart or NonRootStart sessions are
   rejected rather than overwritten.
3. Install generic Termux prerequisites as the actual Termux UID, never as
   Android root.
4. Hash-validate the bundled Android apps and only install/replace when the
   installed package differs. Signature failures remain explicit; the deployer
   does not uninstall an application to bypass Android signature protection.
5. Create a detected-architecture Debian rootfs, retaining state and logs.
   `NOT_PRESENT`, `BOOTSTRAPPING`, `FAILED`, and `COMPLETE` are distinct; an
   incomplete rootfs is never treated as bootable.
6. Prompt for the normal Linux username and password, then resolve and persist
   `LSA_DESKTOP_USER`. Leaving both fields blank creates `user` with password
   `user`. A fresh rootfs receives that normal Linux account; an existing
   account is validated and preserved. Deployment stops if the selected
   account cannot own a safe `/home/<user>` directory.
7. Regenerate the local HALAgent secret and runtime directories, then restore
   the persistent backend-rejection ledger if a prior installation had one.
8. Produce a framework report before and after rootfs/startup, start
   NonRootStart first, and run lightweight actual health checks.

The deployer maps the active Termux userspace only: `arm64 -> arm64`, `armv7
-> armhf`, `x86_64 -> amd64`, and `x86 -> i386`. Android ABI, kernel, Termux,
rootfs, and individual shipped ELF architecture remain independent recorded
axes. Device model data is diagnostic-only and never installs a provider or
selects a backend.

The release preserves `lsectl reject` policy in the root-owned rejection ledger
and never silently clears it. If a bundled binary cannot run on the detected
axis, the normal framework report records it as `UNSUPPORTED` with its reason;
unrelated modules continue probing and falling back.

## Linux desktop account

The normal graphical session runs as `LSA_DESKTOP_USER`. Every full or
rootfs-resume deployment asks for that username and its password. Password
input is hidden when the shell has a terminal.

Leaving both prompts blank creates the documented development default:

```sh
username: user
password: user
```

Enter another username and password at the prompts to select another account.
After a successful deployment, the username selection is stored root-owned at
`/data/local/RootStart/Services/ModChroot/state/desktop-user.conf`. ModChroot
loads it before deriving the sudo and storage defaults, so the chosen account
survives service restart and payload replacement. Re-run the deployer and
choose a different username to change it. Package authors can instead change
the default in `config/config.sh` before building a release.

On a fresh Debian rootfs, LSADeploy creates the account with a matching primary
group, `/home/<user>`, and `/bin/bash`. On an existing rootfs, it preserves the
account's shell and home directory and only creates a missing home directory
when the account otherwise validates. Root, system accounts, invalid names,
and homes outside `/home` are rejected before the stack starts.

The password is supplied to Debian `chpasswd` through standard input; it is not
placed in command arguments, LSA state, or logs. Debian stores only its normal
password hash. `user` / `user` is therefore a known development default, not a
safe credential for an exposed or personal device.

`UNSAFE_SUDO_USER` and `LSA_STORAGE_DEBIAN_USER` are separate settings. Both
default to `LSA_DESKTOP_USER`, but they can be changed independently for an
existing deployment when that ownership model is intended.
