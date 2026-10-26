# 1.4.1.10#CoreCompat

`1.4.1.10#CoreCompat` changes first-run desktop-account setup from a fixed
account assumption into an interactive deployment step.

Full and rootfs-resume deployment now asks for a normal Debian username and a
hidden password. The selected account is created when absent or preserved when
it already exists; its password is then set through Debian `chpasswd`.

Leaving both fields blank deliberately creates the documented development
credential:

```text
username: user
password: user
```

The password is sent over standard input to `chpasswd`. It is not placed in an
argv value, LSA policy file, deployment evidence, or normal logs; Debian stores
only the password hash. `user` / `user` is a known default and must be replaced
on any device that is not a disposable development environment.

The selected username remains root-owned ModChroot policy and therefore still
survives normal restart and payload replacement. The separate storage and
unsafe-sudo ownership defaults continue to follow that selected account.

Validation includes a local fixture and an N6000 disposable-account test that
created the account, ran Bash as it, set a non-empty shadow password through
the real `chpasswd` path, and removed it again.
