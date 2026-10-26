# 1.4.1.9#CoreCompat

`1.4.1.9#CoreCompat` is a fresh-install and configured-user hotfix for the
Core Compatibility release line.

## Desktop-account provisioning

LSA no longer assumes that `myuser` already exists after `debootstrap`.

`LSA_DESKTOP_USER` is now the one normal account used by the graphical Linux
session. It defaults to `myuser`, but it can be set to another ordinary Debian
user before deployment.

During a full install, LSADeploy now:

1. resolves `LSA_DESKTOP_USER` from ModChroot configuration;
2. creates the account, matching primary group, `/home/<user>`, and
   `/bin/bash` when it is absent from a fresh rootfs;
3. preserves an existing account's shell and home instead of replacing it;
4. rejects root, system accounts, invalid names, and unsafe homes before the
   runtime is started;
5. writes a root-owned rootfs policy consumed by the desktop-session handoff.

The graphical session, X11 authority handoff, storage shortcuts, and unsafe
sudo compatibility service now use the configured user rather than treating
`myuser` as a mandatory account.

`UNSAFE_SUDO_USER` and `LSA_STORAGE_DEBIAN_USER` remain independent ownership
settings. They default to `LSA_DESKTOP_USER`, but an existing deployment can
deliberately set them to another valid account.

An explicit `LSA_DESKTOP_USER=alex ./deploy.sh` is saved in root-owned
ModChroot state after a successful deployment. This prevents a selected custom
desktop account from silently reverting to the release default after restart
or payload replacement.

New accounts retain the normal locked password state from `useradd`. LSA does
not create, transmit, or log a password. Android root starts the configured
desktop account directly; password login and the acknowledged unsafe-sudo path
remain owner-managed choices.

## Validation

The provisioner has passed a clean local rootfs fixture test for creation,
existing-user preservation, missing-home repair, generated policy, and invalid
username rejection.

On the Blackview N6000 reference rootfs, it also created and removed a
disposable account through the same `groupadd`/`useradd` path, ran `/bin/bash`
as that account, and then restored the existing `myuser` policy. This proves
the account-management and normal shell-handoff mechanisms on the reference
device. A complete first-time Debian deployment remains the final fresh-device
witness and is not claimed here yet.
