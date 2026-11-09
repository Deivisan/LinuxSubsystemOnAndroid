# 1.4.1.31SEWUP#CoreCompatPreview

`1.4.1.31SEWUP#CoreCompatPreview` is an unstable development preview of LSA's
capability-driven compatibility and security work. It is intended for rooted
Android/Termux developers who can recover a test device through ADB. It is not
a claim that every optional hardware transport is complete on every phone.

The accompanying deployment artifact is named
`LSADeploy-1.4.1.31SEWUP#CoreCompatPreview` for the release channel.

## Preview status

This preview is intentionally not a general-availability build. **Sensors are
confirmed non-working in the current preview.** In-depth device testing has
not yet been completed for the remaining modules, so no historical PASS,
selected, or installed result should be interpreted as a validation of this
specific release. The compatibility matrix retains those earlier device
witnesses as evidence and adds a separate preview-status section.

## Compatibility framework

- Module selection uses stable backend identities, per-module A-Z tiers,
  capability contracts, support state, runtime state, and persistent user
  rejection policy. A rejected backend remains visible as `AVAILABLE /
  REJECTED`; it is not misreported as unsupported.
- Architecture selection is no longer based on the phone model. Android ABI,
  kernel, Termux userspace, Debian rootfs, and shipped ELF architecture are
  distinct reported axes. `arm64`, `armv7`, `x86`, and `x86_64` are normalized
  where a shipped component exists; unsupported binary assets decline without
  stopping unrelated modules.
- Generic Android providers remain the default. MediaTek/N6000-specific paths
  remain isolated to the proven H.264 implementation rather than becoming the
  platform compatibility policy.

## Wireless baseline

- Wireless is a baseline module with a Linux-facing Tier A host-interface
  backend and a truthful Tier Z Termux uplink fallback. Linux clients use the
  visible interface, sockets, routes, and standard counters rather than an
  `androidctl` data API.
- LSA provisions standard `iw` and its required `libnl` runtime into a
  root-owned location, then keeps the original Termux package ownership with
  the Termux application user. A small source-available generic helper is
  included only for arbitrary `NL80211_CMD_FRAME` transmit testing that `iw`
  cannot express.
- First-run qualification is deliberately aggressive by default, is cached
  per radio-relevant environment, and records advertised, probed, and
  operationally verified evidence separately. It can be disabled or rerun
  with `lsectl wireless qualification ...` and `lsectl wireless qualify`.
- On the N6000 reference radio, temporary managed and IBSS interface creation,
  two temporary managed interfaces, remain-on-channel, and management-frame
  registration were verified. Mesh and monitor creation returned
  `EOPNOTSUPP`; IBSS join returned `EINVAL`; raw frame submission and RX lack
  the required two-peer operational evidence. Those are retained as exact
  `UNSUPPORTED` or `ERROR` outcomes, not promoted to a raw peer transport.
- AP, P2P group lifecycle, NAN data paths, monitor capture, 802.11s peer data,
  IBSS peer data, and raw-frame/TUN transport remain incomplete. No fake tier
  or device-specific workaround is shipped for them.

## Root namespace and security hardening

- RootStart no longer switches SELinux to Permissive. A pre-start private
  mount-namespace launcher now calls `unshare(CLONE_NEWNS)` and recursively
  makes the copied mount tree private before any LSA mount. This prevents a
  private chroot `/dev` from propagating into Android and hiding Binder
  devices. The launcher is source-available and shipped for `arm64`, `armv7`,
  `x86`, and `x86_64`.
- On the N6000, the isolated namespace was validated while the parent Android
  namespace retained `/dev/binder`, `/dev/hwbinder`, `/dev/vndbinder`, and a
  working `cmd package` service. LSA's private namespace retained its own
  `/dev/fuse`, `/proc`, `/sys`, GPUBridge and HAL mounts.
- HALAgent state/secret modes are `0711`, `0700`, and `0600`. Secrets are
  device-local, excluded from release payloads, compared safely, and not
  written into pre-authentication logs. Requests are size-bounded and
  unauthenticated clients are bounded and timed out.
- Privileged launchers establish fixed paths, clear inherited linker/Python
  overrides, and use a restrictive umask. Release validation rejects packaged
  runtime state, secrets, sockets, PID files, bytecode, archive traversal,
  automatic `setenforce 0`, insecure HAL secrets, and raw pre-auth logs.

## SELinux status

Global SELinux `Enforcing` startup and core runtime validation were performed
on the N6000 without LSA changing the host mode. Chroot execution, shared
storage create/read/delete, D-Bus round trip, FUSE visibility, GPUBridge
socket visibility, and Tier A Wireless selection succeeded in the isolated
namespace.

This is not yet a blanket SELinux PASS. The rooted N6000's Magisk domain
records some AVCs with `permissive=1` even while global mode is Enforcing.
LSA does not add a broad policy rule or a domain-wide permissive setting to
hide that limitation. The audio Pulse data-plane check returned `Connection
refused`; sensors were selected but not started in that daemon qualification
run. Those remain explicit follow-up items, along with an AVC inventory and
minimal policy strategy that is portable across rooting implementations.

## Packaging and legal material

- The release package is built from canonical `LSALIVE` source, preserves any
  prior package copy under `Terp/tmp/backups`, performs clean extraction and
  checksum validation, and includes architecture metadata.
- `LSADeploy` includes Apache-2.0 and GPL-3.0 notices, third-party notices,
  source-availability information, source manifest, the exact bundled
  Termux:API APK, and the recorded-source LSA-X11 APK.
- `lsa-x11` is GPL-3.0-only material based on Termux:X11 and has an available
  corresponding source location. LSA-owned material remains Apache-2.0 as
  documented in the included licensing files.

## Known operational notes

- The generic Termux bootstrap is nonfatal when the phone has no reachable
  Termux package mirror. Existing prerequisites remain usable, but a fresh
  device still needs a working configured Termux repository for automatic
  package installation.
- The public README is intentionally unchanged in this release. A separate
  documentation pass will replace it with release-oriented onboarding.
