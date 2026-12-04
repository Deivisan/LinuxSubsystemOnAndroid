# Compatibility matrix

This is a result ledger for LSA. A backend being present in source or selected by
the framework does not prove that an application can use the device. Each cell
records the strongest evidence actually obtained on the named device.

- **Implemented** means a registered provider/backend pair is in canonical source.
- **Probe/lifecycle** means the framework could select and run it.
- **Witnessed** means a real Linux-facing data path was exercised.
- A pass on one phone is never a portable support claim for every Android device.

## 1.4.1.31SEWUP#CoreCompatPreview — release-specific status

This is an **unstable preview**. The device rows below are retained as
historical evidence from earlier LSA work; they do not certify this exact
preview build.

| Module | Current preview result | Scope |
|---|---|---|
| Sensors | **CONFIRMED NON-WORKING** | The only confirmed functional result for this preview so far. Root cause and recovery validation remain open. |
| All other modules | **NOT YET VALIDATED** | In-depth N6000 and challenger qualification has not been completed for this release. Earlier PASS/FAIL rows below remain historical witnesses only. |

Do not deploy this preview as a stable replacement. Capture fresh
application-level evidence before promoting any module result into this
release-specific table.

## Blackview N6000 — Android 13 / API 33 / arm64

| Module | Provider -> backend | Evidence | Result | Still needed |
|---|---|---|---|---|
| Audio | `android.halaudio` -> `audio.aaudio-halaudio` | Linux Pulse `AndroidSink` tone reached the phone speaker | **PASS** | Route-change and clean-restart tests |
| Audio | `android.opensles` -> `audio.opensles` | Selected and running; normal Linux `AndroidSink` tone via the normal Linux-user client | **FAIL** — no speaker output | Diagnose OpenSL route/playback |
| Audio | `android.sox` -> `audio.sox` | Selected and running; normal Linux `AndroidSink` tone | **PASS** | Route-change and clean-restart tests |
| Audio | `android.pulse-proxy` -> `audio.pulse-proxy` | Selected and running; normal Linux `AndroidSink` tone | **FAIL** — no speaker output | Diagnose proxy route/playback |
| Audio | `android.termux-api-audio` -> `audio.termux-api` | Selected and running; normal Linux tone completed through the buffered Android media-player backend | **FAIL** — no speaker output | Diagnose media-player route/playback |
| Audio AEC | `AndroidSource` + `AndroidSink` -> PulseAudio `module-echo-cancel` (WebRTC) | `LSAAecSource` and `LSAAecSink` were created, selected as Pulse defaults, and an AEC-routed 880 Hz tone completed | **IMPLEMENTED** | Voice-call echo result on real speaker/microphone acoustics |
| Camera | `android.capture` -> `camera.v4l2-mjpeg` | A standard Linux `ffmpeg` V4L2 client captured three distinct 960x1280 MJPEG frames (source PTS 0.000, 2.343, 5.369); `camera-record` wrote decodable 960x1280 VFR H.264 | **PASS** | Native continuous Camera2 capture and wider graphical camera-app testing |
| Camera | `android.capture` -> `camera.android-mjpeg` | Forced fallback returned a 6.6 MB JPEG snapshot and a decodable bounded H.264 MP4 | **PASS** | Restart, route, and broader application tests |
| Location | `android.capture` -> `location.android-gpsd` | Linux GPSD returned a mode-3 TPV while active; an inactive `WATCH` now receives a valid no-fix `TPV` mode 1 instead of silence | **PASS** | Navigation-client and reconnect tests |
| Sensors | `android.sensorbus` -> `sensors.fuse-iio` | Linux IIO devices exposed; accelerometer buffer delivered bytes; the `iio-sensor-proxy` compatibility launcher resolves the installed LSA implementation | **PASS** | Real-device sensor breadth and application tests |
| Display | `android.termux-x11` -> `display.termux-x11` | Linux `xdpyinfo` connected and LSA Shell completed its configured desktop-user handoff (`myuser` on this reference device) on physical Termux:X11 `:0`. A live capture confirmed its 536x52 status bar, 536x930 home surface, and 536x86 navigator at y=982 on the 536x1068 phone display. The shell now recreates itself when Termux:X11 settles on a new size. A fresh VNC `:1` server started LXDE, Openbox, and its panel, then accepted an X11 client. | **PASS** | Cold-start and wider desktop-application tests |
| GPU | `android.gpubridge` -> `gpu.virgl` | Linux `glxgears` completed 401 frames in five seconds through the Android ANGLE/Mali-backed VirGL path | **PASS, OpenGL** | Broader OpenGL application coverage |
| GPU | `android.gpubridge` -> `gpu.venus` | The experimental Venus VTEST server reaches a VirtIO ring watchdog (`stuck in ring seqno wait`) on this phone | **NOT IMPLEMENTED** | Fix the server/client protocol path before exposing Vulkan |
| GPU application compatibility | Dolphin Emulator wrapper | Dolphin's VirGL OpenGL path needs `GL_EXT_clip_cull_distance`, which the phone bridge does not expose. The wrapper deliberately selects the Mesa fallback instead of crashing. | **PARTIAL** | A working VirGL extension path or a separate Vulkan solution |
| Video encode | `vendor.mediatek.venc` + `device.blackview.n6000.lsa-video` -> `video.encode.lsa` | 1920x1080 DMA-BUF produced 12,390 H.264 bytes | **PASS, device-specific** | Repeatability, app integration, H.265 scope |
| Wireless | `android.wireless-host` -> `wireless.host-interface` | Linux-visible host interface and controlled temporary interface qualification | **PARTIAL** | AP/P2P owner, peer tests, and any monitor-mode work |
| Wireless | `android.termux` -> `wireless.termux-uplink` | Implemented ultimate sockets fallback | **NOT YET WITNESSED** | Force-select plus socket/restart test |
| Storage | `android.rootfs` -> `storage.android-shared` | Normal shared-storage path selected; Android-rejected `MEOW` NTFS USB (`public:8,49`) mounted read-write only in Debian at `/media/debian/MEOW-50561161561148DC`. Android-owned public-volume export is implemented but not yet witnessed with a mounted removable filesystem. | **PASS** | Android-mounted removable-media and eject/reconnect matrix |
| Desktop account | LSADeploy -> `LSA_DESKTOP_USER` | On the N6000 rootfs, the provisioner preserved `myuser`, created and removed a disposable normal account through its real `groupadd`/`useradd` path, set its Debian password through `chpasswd`, and restored the root-owned session policy. | **IMPLEMENTED** | Witness a completely fresh Debian bootstrap and first session |
| Device namespace | `android.rootfs` -> `device.private-dev` | Private `/dev`, FUSE, and public `/dev/pts` mounted; the configured desktop account (`myuser` on this reference device) allocated and reopened `/dev/pts/48` | **PASS** | USB ownership scenarios |
| D-Bus | Linux chroot -> `dbus.system` | The desktop rootfs remains `nosuid`. LSA started the system bus in its own private `suid` rootfs clone; `ListNames` worked and `StartServiceByName(org.freedesktop.PackageKit)` returned `uint32 1`, with the service claiming its name. | **PASS** | Broader service and restart coverage |
| FUSE | `android.fuse` -> `fuse.userspace` | FUSE lifecycle supports the sensor IIO mount | **PASS** | Independent mount and recovery test |

Audio was returned to `audio.aaudio-halaudio` after the fallback tests. The
temporary backend rejections were cleared, so normal automatic selection again
chooses Tier A.

Audio AEC defaults to the Debian PulseAudio WebRTC fallback. Android-native
AEC remains unavailable until the Android capture provider owns an
`AudioRecord` session to which `AcousticEchoCanceler` can attach. The policy is
set in `config/config.sh` as `LSA_AUDIO_AEC_BACKEND`: `auto`, `pulseaudio`,
`android`, or `off`. Explicit `android` currently leaves the raw endpoints in
place rather than claiming an effect that does not exist.

## Samsung SM-J337P (`j3topeltespr`) — Android 9 / API 28 / armv7

This is a generic fresh-install challenger. It has a 32-bit ARM Termux
userspace, maps to Debian `armhf`, runs SELinux Enforcing, and provides Android
root. The rows below intentionally report deployment evidence only: no LSA
module is called working on this fresh attempt until a complete rootfs starts.

| Area | Provider -> backend | Evidence | Result | Still needed |
|---|---|---|---|---|
| Deployment baseline | Generic LSADeploy | Android root, Termux identity/group handoff, architecture normalization, and rootfs storage preflight completed without a model-specific provider. | **PASS / PROBED** | Complete a fresh generic rootfs and normal first startup |
| Deploy archive launch | Generic LSADeploy ZIP | A verified ZIP extraction did not retain `deploy.sh`'s execute bit, so direct `./deploy.sh` failed before installation. | **PARTIAL** | Use the documented `chmod +x` or Termux-Bash invocation; no rootfs involved |
| Rootfs bootstrap | Termux `debootstrap` -> one-stage Proot | A deployment left a superficially populated Debian rootfs, but package-owned `groupadd` and `useradd` were one-byte files. The integrity gate rejected it before desktop-user provisioning. | **FAIL** — generic bootstrap integrity | Replace the corrupt path; retained as local failure `1.4.1.11_proot-second-stage-corruption` |
| Rootfs bootstrap | Termux `debootstrap --foreign` -> native chroot second stage | The extracted Debian shell and account binaries were valid, but the copied second-stage script used a Termux-only shebang and failed before execution inside chroot. | **FAIL** — generic launch contract | Witness the corrected Debian-shell invocation; retained as local failure `1.4.1.12_native-second-stage-exec-failure` |
| Rootfs bootstrap | Proot-backed foreign first stage -> native second stage | After the shebang fix, Termux's absolute hard-link conversion broke Debian's `perl` link inside chroot. `pkgdetails` could not run. | **FAIL** — generic rootfs link layout | Witness exact-rootfs symlink rebasing before the native stage; retained as local failure `1.4.1.13_native-link2symlink-perl` |
| Rootfs post-stage integrity | Cached Debian package payload repair | The completed native stage retained a valid package database and exact cached `coreutils`, `dpkg`, and `passwd` archives, but Debian minbase lacked `tar`, so its own `dpkg-deb -x` could not repair payloads. | **FAIL** — repair-tool dependency | Use Termux's root-owned archive extractor; local failure `1.4.1.21_rootfs-repair-missing-tar` |
| Rootfs post-stage integrity | Cached Debian payload repair via Termux `dpkg-deb` | Re-extracted the mismatched installed package payloads from the rootfs's own cache, passed the complete checksum scan, and passed the strict `dpkg-query`/`groupadd`/`useradd`/`chpasswd` verifier. | **PASS / PROBED** | Complete the post-start health check and Linux data-path qualification |
| Desktop account | LSADeploy -> default `user` | Fresh rootfs automatically created the default account and a real Debian `su - user` session reported `uid=1000(user)`. | **PASS / PROBED** | Interactive X11 desktop and application-session check |
| Termux:API baseline | Android `com.termux.api` -> Termux client | On October 29, `termux-battery-status` returned a real Android battery report. Android logged `com.termux.api/.TermuxApiReceiver` starting and `TermuxAPIApplication AppInit`; no current Termux:API error was observed. | **PASS / WITNESSED** | Exercise the camera and location providers through the running LSA stack |

The failed rootfs copies were archived with hashes in the local challenger
evidence ledger and then deleted from the phone only after verifying that they
were not mounted or in use. They are diagnostic artifacts, not a support claim.

## Samsung SM-T580 (`gtaxlwifi`) — Android 8.1 / API 27 / armv7

This began as a Termux-only rooted challenger. It has a 32-bit ARM Termux
userspace, maps to Debian `armhf`, and runs SELinux Enforcing. The fresh
bootstrap history below is retained because it exposed generic deployment
assumptions. A later LSA 1.4.1.27 test deployment produced a Trixie rootfs and
the default Debian desktop user; current module results are listed separately
and do not turn the earlier failures into non-events.

| Area | Provider -> backend | Evidence | Result | Still needed |
|---|---|---|---|---|
| Deployment baseline | Generic LSADeploy | Root handoff and the Termux architecture/group baseline were observed. No model-specific adapter was introduced. | **PROBED** | Run the unmodified deployer, then collect framework and real data-path results |
| Root-shell bootstrap | Generic LSADeploy | This device's Android `su` did not preserve Termux PATH; early target discovery could not find `awk`. | **FAIL** — generic root environment | Re-run with early Termux PATH bootstrap; local failure `1.4.1.13_root-path-bootstrap` |
| Optional tool isolation | Generic LSADeploy | The fresh Termux mirror lacked `iw`. A single package request then prevented Python and the core stack from installing. | **FAIL** — generic dependency policy | Re-run with optional Wireless tooling isolated; local failure `1.4.1.14_optional-iw-blocked-bootstrap` |
| SSH-safe package setup | Generic LSADeploy | A request that explicitly upgraded an already-working Bash disrupted the SSH login wrapper while Python was being installed. | **FAIL** — generic deployment safety | Recover the tablet's local Termux shell, then re-run the missing-tool-only bootstrap; local failure `1.4.1.15_bash-self-upgrade-disrupted-ssh` |
| Rootfs and desktop account | Generic LSADeploy -> native Debian `armhf` | The 1.4.1.27 deployment has a complete Trixie rootfs and the generated desktop account `user` (UID 1000). | **PASS / PROBED** | Repeat from the current deployer without retaining an existing rootfs |
| Termux private-file labels | Generic LSADeploy -> Termux bootstrap | Root-context package/extraction work created files with bare `app_data_file:s0`, preventing the real Termux app from executing Python and Termux:API commands under Enforcing. Relabelling from Termux Bash's live MCS-qualified label restored them. | **WITNESSED RECOVERY** | Re-run a clean deployment with the generic reference-label repair now in source |
| Termux:API activation | Generic LSADeploy -> `com.termux.api` | The exact APK and camera permission existed, but API commands waited while Samsung policy restricted its stopped receiver. A launcher activation made battery status and camera enumeration return. | **WITNESSED RECOVERY** | Re-run with the new post-install launcher initialization |
| Core runtime | Generic CoreChroot / DeviceNamespace / FUSE / Storage | Current framework report in the active private mount namespace selects CoreChroot Tier A, DeviceNamespace Tier B, FUSE Tier D, and Storage Tier A as running. | **PROBE / LIFECYCLE** | Linux application data-path coverage beyond the sensor check |
| Audio and display | `android.halaudio` -> `audio.aaudio-halaudio`; `android.termux-x11` -> `display.termux-x11` | Both are selected and running in the current framework report. | **PROBE / LIFECYCLE** | Speaker, microphone, desktop-pixel, restart, and application tests |
| Sensors | `android.sensorbus` -> `sensors.fuse-iio` | The device has stream/state sensors but no event sensors. The empty-event broker kept all four brokers and both runtime sockets alive; a Debian IIO read returned live accelerometer raw values. | **PASS / WITNESSED** | More sensor classes and application-level IIO tests |
| Camera | `android.capture` -> camera MJPEG / V4L2 paths | The repaired armhf V4L2 shim compiles in the real Debian rootfs, and Termux:API enumerates both cameras, but `termux-camera-photo` timed out after 25 seconds without a JPEG. The timeout cleanup left zero CameraPhoto descendants. Camera status therefore remains stopped rather than claiming a false positive. | **FAIL — no delivered frame** | Diagnose Android 8 CameraPhoto completion, then retry snapshot, MJPEG, V4L2, and recording |
| Location | `android.capture` -> `location.android-gpsd` | Selected Tier C but stopped in the current framework report. | **NOT YET TESTED** | Permission/fix and GPSD data-path test |
| D-Bus | `dbus.system` | Selected Tier C and degraded in the current framework report. | **DEGRADED** | Inspect the privileged-activation boundary and normal bus round trip |
| DNS / GPU / Wireless / Video encode | Generic module backends | No backend selected in the current framework report. | **UNSUPPORTED ON THIS RUN** | Diagnose prerequisites before treating these as device capability failures |
| Display fallback (rodin) | `display.vnc-novnc` -> Xvnc + LXDE + websockify/noVNC | After `display.termux-x11` was proven unusable (`app_process` exits before `Calling main entry` on this ColorOS 17 build), the managed fallback started Xvnc `:3` with LXDE and an xterm as `deivi`; `xdpyinfo :3` connected, `lsectl health Display` returned PASS, and `http://127.0.0.1:6081/vnc.html` returned 200. A manual `:2`/`6080` session stayed untouched. | **PASS / PROBED** | On-device screencap through the noVNC page and boot persistence |

## Recording a new device

Use this sequence on a challenger device:

1. Install and run unmodified generic LSA.
2. Save the framework report, provider/backend diagnostics, and application-level evidence.
3. Record failures with the affected Linux interface and the reason in the logs.
4. Look for a generic adapter before adding a device patch.
5. If a local patch is needed to keep investigating, record it as device-specific rather than presenting it as the generic answer.

A test belongs in this matrix only after it has an observable result. “Installed,”
“selected,” and “running” are useful diagnostics, but they are not application
compatibility claims.
