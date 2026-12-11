# swap

`swap` configures swap from a single profile name.

## Description

Each profile is a ready-made combination of [zswap], [zram] and disk swap.
Sizes are fractions of the total memory of the host (`MemTotal` in
`/proc/meminfo`), written `R` below, so the same configuration works on hosts
of any size.

| Profile   | zswap        | Disk swap  | zram       |
| --------- | ------------ | ---------- | ---------- |
| `none`    | –            | –          | –          |
| `desktop` | on, pool 20% | `1 × R`    | –          |
| `lean`    | on, pool 20% | `0.5 × R`  | –          |
| `server`  | on, pool 10% | `0.25 × R` | –          |
| `zram`    | off          | –          | `0.5 × R`  |

- `none` is for hosts that must not swap, where an immediate OOM kill is
  preferred over slowing down. It removes what the step set up. It is
  discouraged: even a small swap lets the kernel move cold pages out and keep
  the page cache for the working set.
- `desktop` is for workstations and laptops on SSD: recent pages stay
  compressed, cold pages go to disk, and hibernation works.
- `lean`, the default, is for general-purpose machines.
- `server` is for database and batch servers: a small, predictable compressed
  pool, and most of the memory left to the workload.
- `zram` is for diskless hosts, SD or eMMC storage, or hosts that must keep
  secrets off disk. It needs a userspace OOM killer, see
  [`--oomd`](#--oomd): a full zram never moves its pages elsewhere, and the
  host can hang in reclaim for minutes. Never use it on servers: zram is not
  charged to any cgroup.

zswap profiles use a swap file behind zswap, a compressed cache that moves cold
pages to disk as pressure rises. They turn off any zram swap, including the one
that Fedora sets up with `zram-generator`, which they mask with an empty
`/etc/systemd/zram-generator.conf`: zram in front of disk swap fills up with
the first, usually cold, pages swapped out, and sends the working set to disk.
For the same reason, the `zram` profile disables zswap and removes the swap
file.

The swap file is filled with `fallocate` on ext4 and xfs, and with `dd`
elsewhere, after turning copy-on-write off on btrfs. It is added to
`/etc/fstab`, replacing any previous entry for the same file, after a marker
comment that lets the step find it again. The step fails
when the file exists but is not a swap area, or when its file system has not
enough free space. A swap file of the requested size is kept as it is.

zswap settings are applied at once, through
`/sys/module/zswap/parameters`, and at boot, on the kernel command line:
`zswap.enabled=1`, `zswap.compressor`, `zswap.max_pool_percent`,
`zswap.shrinker_enabled=1`, so cold pages move to disk before the pool fills
up, and `zswap.zpool=zsmalloc`, unless the running kernel has no such
parameter, as on recent kernels. The `zram` profile sets `zswap.enabled=0`
instead. The step replaces all `zswap.*` arguments in the configuration of the
first boot loader it finds:

1. `grubby`, as on Fedora.
2. `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`, then `update-grub`,
   `grub-mkconfig` or `grub2-mkconfig`. When `/etc/default/grub.d` exists, the
   arguments are appended in `/etc/default/grub.d/99-primer-swap.cfg`
   instead, so the files there, e.g. those of cloud images, cannot reset
   them.
3. `default_kernel_opts` in `/etc/update-extlinux.conf`, then
   `update-extlinux`, as on Alpine.
4. The `cmdline` of all the entries of `limine.conf`, in `/boot/limine`,
   `/boot` or `/boot/EFI/BOOT`, as on Alpine cloud images.
5. `/boot/firmware/cmdline.txt` or `/boot/cmdline.txt`, as on Raspberry Pi.

Without any of them, zswap settings only last until reboot, with a warning.

zswap starts before the kernel can load modules: when the compressor is a
module, as `zstd` on Debian, it falls back to the default one, usually `lzo`.
The step sets the compressor again once the system is up, which loads the
module. Under systemd, it writes
`/etc/tmpfiles.d/90-primer-swap.conf`. Under OpenRC, it writes the script
`/etc/local.d/primer-zswap.start` and enables the `local` service.

The `zram` profile sets up `zram0`. Under systemd, it installs
`zram-generator` when missing and writes a drop-in to
`/etc/systemd/zram-generator.conf.d/primer-swap.conf`. A `zram-generator` that
the step installed is removed with its zram swap, as its default configuration
would set up zram again. Under OpenRC, it writes
the script `/etc/local.d/primer-swap.start` and enables the `local` service.
Elsewhere, zram swap only lasts until reboot. It also sets `vm.page-cluster` to
`0` in `/etc/sysctl.d/90-primer-swap.conf`: reading 8 pages at a time is a disk
optimisation that only pollutes the cache with zram.

The step warns when `/tmp` is a tmpfs that, with zram, can claim all the
memory, and when hibernation cannot work with the `desktop` profile: with a
disk swap smaller than the memory because of [`--max`](#--max), or with
[`--encrypt`](#--encrypt).

The step never changes the running kernel from a container, as swap, sysfs and
sysctl are those of the host: it only writes the configuration.

Running `install` again, with another profile or another
[`--file`](#--file), converges to the requested profile without leaving the
previous one behind. `clean` turns off and removes
the swap file when it is a swap area or one of its entries points to it, its
entries in `/etc/fstab` and `/etc/crypttab`, the files
the step wrote (they start with a marker comment), the `zram-generator` it
installed and all the `zswap.*` kernel arguments. Userspace OOM killers are left
in place.

## Options

### `--profile`

Profile, one of `none`, `desktop`, `lean`, `server` or `zram`. Defaults to
`lean`.

### `--size`

Size of the main tier of the profile, the disk swap or zram, overriding the one
of the profile: a fraction of the memory, e.g. `0.3`, or an absolute size with
a `K`, `M`, `G` or `T` suffix, e.g. `8G`. Fractions go up to `4`, and
absolute sizes have at most 9 digits, so a bare `8192` is an error rather than
8192 times the memory. Sizes are rounded down to MiB.

### `--max`

Upper bound for the size of the disk swap, in the same format as
[`--size`](#--size), e.g. `32G`, so that `1 × R` stays reasonable on hosts
with a lot of memory.

### `--file`

Absolute path of the swap file, made of letters, digits, `.`, `_`, `-` and
`/` only, as it ends up in shell scripts and system tables. Defaults to
`/swapfile`.

### `--algorithm`

Compression algorithm for zswap or zram. Defaults to `zstd`, use `lz4` for
lower latency.

### `--pool`

Maximum size of the zswap pool, in percent of the memory, overriding the one of
the profile.

### `--encrypt`

The value of this option should be a boolean (`yes`/`no`, `true`/`false`,
`on`/`off`, an integer). When it is true, the swap file is encrypted with a
random key at every boot, so secrets swapped out do not survive on disk. This
breaks hibernation. Both use `/dev/mapper/primerswap` as swap. Under systemd,
the file is added to `/etc/crypttab` as `primerswap`, with
`/dev/mapper/primerswap` in `/etc/fstab`, and `systemd-cryptsetup` is
installed on Debian and Ubuntu when missing. Under OpenRC, `cryptsetup` is
installed, and the script `/etc/local.d/primer-cryptswap.start` sets up the
encrypted swap at the end of the boot: the `dmcrypt` service runs while the
root file system is still read-only, and cannot make a swap area in a file
there. The step fails on other init systems.

### `--oomd`

Userspace OOM killer to install and enable: `systemd-oomd`, `earlyoom`, or
empty for none. Required by the `zram` profile, optional otherwise.
`systemd-oomd` needs systemd. With `systemd-oomd`, the step also writes
`/etc/systemd/system/-.slice.d/90-primer-swap.conf` with
`ManagedOOMSwap=kill`, so that it kills when swap is almost full: Debian and
Ubuntu only enable kills on memory pressure, and only in user sessions. The
file is removed when `--oomd` changes, and by `clean`.

## Environment Variables

### `PRIMER_STEP_SWAP_PROFILE`

This environment variable is the same as the [`--profile`](#--profile) option.

### `PRIMER_STEP_SWAP_SIZE`

This environment variable is the same as the [`--size`](#--size) option.

### `PRIMER_STEP_SWAP_MAX`

This environment variable is the same as the [`--max`](#--max) option.

### `PRIMER_STEP_SWAP_FILE`

This environment variable is the same as the [`--file`](#--file) option.

### `PRIMER_STEP_SWAP_ALGORITHM`

This environment variable is the same as the [`--algorithm`](#--algorithm)
option.

### `PRIMER_STEP_SWAP_POOL`

This environment variable is the same as the [`--pool`](#--pool) option.

### `PRIMER_STEP_SWAP_ENCRYPT`

This environment variable is the same as the [`--encrypt`](#--encrypt) option.

### `PRIMER_STEP_SWAP_OOMD`

This environment variable is the same as the [`--oomd`](#--oomd) option.

### `PRIMER_STEP_SWAP_MEMINFO`

File to read the total memory from, defaults to `/proc/meminfo`.

## See Also

[disk], and [Debunking zswap and zram myths][down], which most choices of the
profiles follow.

  [zswap]: https://docs.kernel.org/admin-guide/mm/zswap.html
  [zram]: https://docs.kernel.org/admin-guide/blockdev/zram.html
  [disk]: ./disk.md
  [down]: https://chrisdown.name/2026/03/24/zswap-vs-zram-when-to-use-what.html
