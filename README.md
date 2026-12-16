# EgisTec EH575 fingerprint reader on Debian 13

Builds and packages an experimental libfprint driver for the EgisTec EH575
(`1c7a:0575`, revision 1072), so GNOME accepts a password **or** a fingerprint
for login and screen unlock. `sudo` stays password-only.

> **Experimental.** False-accept rate is unknown and there is no spoof
> protection. Keep your password. Enrolled finger images are stored
> unencrypted in `/var/lib/fprint` (root only).

## Tested on

| | |
| --- | --- |
| Laptop | Acer Swift 3 SF314-42 (AMD Ryzen 5 4500U) |
| Reader | EgisTec EH575, `1c7a:0575`, revision 1072 |
| System | Debian 13 (trixie) amd64, kernel 6.12, GNOME 48 on Wayland |

Other laptops are untested. Run `./eh575.sh check` to see if your reader matches.

## Build

Needs `git`, `bubblewrap` 0.11+, `acl` and about 1 GB of disk space. The toolchain is
unpacked into `build/`; nothing is installed system-wide.

```sh
git clone https://github.com/zhesin/egistec-eh575-fingerprint-debian.git
cd egistec-eh575-fingerprint-debian
./eh575.sh check     # OS and reader revision
./eh575.sh deps      # download the toolchain
./eh575.sh build
./eh575.sh selftest  # no hardware needed
./eh575.sh deb       # creates eh575-driver.deb
```

## Test before installing

Optional. Does not touch fprintd or login.

```sh
./eh575.sh allow            # temporary USB access (sudo)
./eh575.sh enroll           # 15 touches
./eh575.sh series other 30  # expect only NO MATCH
./eh575.sh series own 10    # expect mostly MATCH
./eh575.sh clean            # delete the test enrollment
./eh575.sh deny             # revoke USB access
```

Lift your finger between attempts and wait for `Reader calibrated`.
If another finger ever gives `MATCH`, do not install.

## Install

```sh
sudo apt install --no-install-recommends ./eh575-driver.deb
```

Then, in a **local** terminal (not SSH) and **without sudo**:

```sh
fprintd-enroll -f right-index-finger
fprintd-verify -f right-index-finger  # try other fingers too
./eh575.sh status
```

Lock the screen with Super+L, wait a second, then touch the reader.

Do not enable "Fingerprint authentication" in `pam-auth-update`: that would
also enable it for `sudo`.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `PermissionDenied` on enroll | Use a local terminal, not SSH |
| Verify works, lock screen does not | Enrolled with `sudo`, so for root: `sudo fprintd-delete root`, then enroll again without it |
| `remove-and-retry` | Lift for a second, touch again |
| `No access` in tests | The USB node changed: run `./eh575.sh allow` again |

## Uninstall

```sh
fprintd-delete "$USER"
sudo apt purge libfprint-eh575-experimental libpam-fprintd fprintd
```

## Source and license

`driver/` is an unmodified copy of
[ivanov-gv/libfprint-egistec-eh575](https://github.com/ivanov-gv/libfprint-egistec-eh575)
at the commit in `UPSTREAM`. `git rev-parse HEAD:driver` must equal `tree` there.

LGPL-2.1-or-later, see `driver/COPYING`. Parts of the driver are derived from
MIT code, see `driver/libfprint/drivers/egis0575-*-MIT.txt`.
