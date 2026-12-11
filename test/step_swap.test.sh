#!/bin/sh
# Snippets are single-quoted on purpose: they are expanded in the containers.
# shellcheck disable=SC2016

# Tests of the swap step. Containers fake a host of 256M of memory, and the
# tools of boot loaders and init systems (see test/data/swap/setup.sh). The step
# never changes the running kernel from a container: unit tests check these
# changes with mocks instead.

test_swap_sizes() {
    unit "$IMG_ALPINE" '
        unit_step swap
        assert_equal 131072 "$(_primer_step_swap_kib 0.5 262144)" "half"
        assert_equal 262144 "$(_primer_step_swap_kib 1 262144)" "integer fraction"
        assert_equal 524288 "$(_primer_step_swap_kib 2.0 262144)" "more than the memory"
        assert_equal 65536 "$(_primer_step_swap_kib .25 262144)" "no integer part"
        assert_equal 77824 "$(_primer_step_swap_kib 0.3 262144)" "rounded down to MiB"
        assert_equal 20480 "$(_primer_step_swap_kib 0.08 262144)" "leading zero, not octal"
        assert_equal 8388608 "$(_primer_step_swap_kib 8G 262144)" "gigabytes"
        assert_equal 524288 "$(_primer_step_swap_kib 512m 262144)" "megabytes"
        assert_equal 1073741824 "$(_primer_step_swap_kib 1T 262144)" "terabytes"
        assert_equal 2048 "$(_primer_step_swap_kib 2049K 262144)" "kilobytes"
        assert_false _primer_step_swap_kib 8X 262144
        assert_false _primer_step_swap_kib 1.5G 262144
        assert_false _primer_step_swap_kib 0.0001 262144
        assert_false _primer_step_swap_kib 0.5.1 262144
        assert_false _primer_step_swap_kib "" 262144
        assert_equal 1048576 "$(_primer_step_swap_kib 4 262144)" "largest fraction"
        assert_false _primer_step_swap_kib 4.5 262144
        assert_false _primer_step_swap_kib 8192 262144
        assert_false _primer_step_swap_kib 1234567890G 262144'
}

# Kernel arguments keep the quotes of the assignment, and what follows it.
test_swap_assign() {
    unit "$IMG_ALPINE" '
        unit_step swap
        f=/tmp/grub
        q=$(printf "\047")
        printf "%s\n" "A=${q}quiet zswap.enabled=0${q} # single" > "$f"
        _primer_step_swap_assign "$f" A "zswap.enabled=1"
        assert_equal "A=${q}quiet zswap.enabled=1${q} # single" "$(cat "$f")" "single quotes"
        printf "%s\n" "A=\"quiet\" # double" > "$f"
        _primer_step_swap_assign "$f" A "zswap.enabled=1"
        assert_equal "A=\"quiet zswap.enabled=1\" # double" "$(cat "$f")" "double quotes"
        printf "%s\n" "A=quiet # bare" > "$f"
        _primer_step_swap_assign "$f" A "zswap.enabled=1"
        assert_equal "A=\"quiet zswap.enabled=1\" # bare" "$(cat "$f")" "no quotes"'
}

# A lone unknown option at the end is skipped.
test_swap_unknown_option() {
    unit "$IMG_ALPINE" '
        unit_step swap
        primer_step_swap option --profile server --bogus
        assert_equal server "$PRIMER_STEP_SWAP_PROFILE"'
}

test_swap_profiles() {
    unit "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        unit_step swap
        # Compute the profile with the settings passed as arguments, and print
        # disk swap:pool:zram:zram KiB.
        profile() {
            (
                for setting in "$@"; do export "$setting"; done
                _primer_step_swap_profile
                echo "$_swap_disk:$_swap_pool:$_swap_zram:$_swap_zram_kib"
            )
        }
        assert_equal "262144:20::" "$(profile PRIMER_STEP_SWAP_PROFILE=desktop)" "desktop"
        assert_equal "131072:20::" "$(profile PRIMER_STEP_SWAP_PROFILE=lean)" "lean"
        assert_equal "65536:10::" "$(profile PRIMER_STEP_SWAP_PROFILE=server)" "server"
        assert_equal ":::" "$(profile PRIMER_STEP_SWAP_PROFILE=none)" "none"
        assert_equal "::0.5:131072" "$(profile PRIMER_STEP_SWAP_PROFILE=zram PRIMER_STEP_SWAP_OOMD=earlyoom)" "zram"
        assert_equal "1048576:30::" "$(profile PRIMER_STEP_SWAP_SIZE=1G PRIMER_STEP_SWAP_POOL=30)" "size and pool"
        assert_equal "102400:20::" "$(profile PRIMER_STEP_SWAP_MAX=100M)" "max"

        err=$(profile PRIMER_STEP_SWAP_PROFILE=desktop PRIMER_STEP_SWAP_MAX=128M 2>&1)
        assert_contains "hibernation will fail" "$err"
        err=$(profile PRIMER_STEP_SWAP_PROFILE=desktop 2>&1)
        assert_not_contains "hibernation" "$err"
        printf "MemTotal:         262500 kB\n" > /tmp/meminfo
        err=$(profile PRIMER_STEP_SWAP_PROFILE=desktop 2>&1)
        assert_not_contains "hibernation" "$err" "memory not in MiB"
        printf "MemTotal:         262144 kB\n" > /tmp/meminfo

        assert_false profile PRIMER_STEP_SWAP_PROFILE=huge
        assert_false profile PRIMER_STEP_SWAP_POOL=0
        assert_false profile PRIMER_STEP_SWAP_POOL=101
        assert_false profile "PRIMER_STEP_SWAP_ALGORITHM=zstd;rm"
        assert_false profile PRIMER_STEP_SWAP_OOMD=oomd
        assert_false profile PRIMER_STEP_SWAP_PROFILE=zram PRIMER_STEP_SWAP_OOMD=systemd-oomd
        assert_false profile PRIMER_STEP_SWAP_FILE=swapfile
        assert_false profile "PRIMER_STEP_SWAP_FILE=/swap file"
        assert_false profile "PRIMER_STEP_SWAP_FILE=/swap'"'"';reboot;'"'"'"
        assert_false profile "PRIMER_STEP_SWAP_FILE=/swap#file"
        assert_false profile PRIMER_STEP_SWAP_PROFILE=zram
        assert_false profile PRIMER_STEP_SWAP_PROFILE=none PRIMER_STEP_SWAP_FILE=swapfile
        assert_false profile PRIMER_STEP_SWAP_PROFILE=zram PRIMER_STEP_SWAP_OOMD=earlyoom PRIMER_STEP_SWAP_FILE=swapfile'
}

# A /tmp tmpfs that, with zram, can claim all the memory is reported.
test_swap_tmpfs() {
    unit "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        unit_step swap
        mock -o 131072 _primer_step_swap_tmpfs_kib
        err=$(PRIMER_STEP_SWAP_PROFILE=zram PRIMER_STEP_SWAP_OOMD=earlyoom _primer_step_swap_profile 2>&1)
        assert_contains "/tmp is a tmpfs of 128M" "$err"
        err=$(PRIMER_STEP_SWAP_PROFILE=zram PRIMER_STEP_SWAP_OOMD=earlyoom PRIMER_STEP_SWAP_SIZE=0.25 _primer_step_swap_profile 2>&1)
        assert_not_contains "tmpfs" "$err"'
}

# Install the lean profile, check the swap file, fstab and kernel arguments in
# the boot loader configuration, and that a second run changes nothing. $1 is
# the image, $2 the function faking the boot loader, $3 its configuration file,
# $4 the arguments found there before and $5 the tool regenerating it.
_swap_lean() {
    in_container "$1" '
        . test/data/swap/setup.sh
        '"$2"'
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_equal 134217728 "$(stat -c %s /primer.swap)" "half of the memory"
        assert_equal 600 "$(stat -c %a /primer.swap)" "only for root"
        assert_equal SWAPSPACE2 "$(swap_signature /primer.swap)"
        assert_true grep -qxF "/primer.swap none swap defaults 0 0" /etc/fstab
        assert_contains "'"$4"' $(swap_zswap_args 20)\"" "$(cat '"$3"')"
        assert_contains "'"$5"'" "$(mock_calls)" "boot loader updated"

        # Second run: nothing changes, but the mode of the swap file.
        mock_reset
        chmod 644 /primer.swap
        fstab=$(cat /etc/fstab)
        boot=$(cat '"$3"')
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "second install status"
        assert_contains "already set up" "$PRIMER_ERR"
        assert_equal 600 "$(stat -c %a /primer.swap)" "mode restored"
        assert_equal "$fstab" "$(cat /etc/fstab)" "fstab after second run"
        assert_equal "$boot" "$(cat '"$3"')" "boot loader after second run"
        assert_equal "" "$(mock_calls)" "boot loader not updated again"'
}

test_swap_lean_alpine() {
    _swap_lean "$IMG_ALPINE" swap_extlinux /etc/update-extlinux.conf "quiet rootfstype=ext4" update-extlinux
}

test_swap_lean_debian() {
    _swap_lean "$IMG_TRIXIE" swap_grub /etc/default/grub "quiet" update-grub
}

# With /etc/default/grub.d, as on cloud images, the arguments go in a drop-in
# read last, and none are left in /etc/default/grub.
test_swap_grub_d() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_grub
        sed -i "s/\"quiet\"/\"quiet zswap.enabled=0\"/" /etc/default/grub
        mkdir -p /etc/default/grub.d
        echo "GRUB_CMDLINE_LINUX_DEFAULT=\"console=ttyS0\"" > /etc/default/grub.d/50-cloudimg-settings.cfg
        # Print the arguments that GRUB would read.
        grub_args() {
            (
                . /etc/default/grub
                for cfg in /etc/default/grub.d/*.cfg; do . "$cfg"; done
                echo "$GRUB_CMDLINE_LINUX_DEFAULT"
            )
        }
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_equal "console=ttyS0 $(swap_zswap_args 20)" "$(grub_args)"
        assert_true grep -qxF "GRUB_CMDLINE_LINUX_DEFAULT=\"quiet\"" /etc/default/grub
        assert_contains "update-grub" "$(mock_calls)" "boot loader updated"

        mock_reset
        primer_run -s swap install
        assert_equal "" "$(mock_calls)" "boot loader not updated again"

        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e /etc/default/grub.d/99-primer-swap.cfg ]
        assert_equal "console=ttyS0" "$(grub_args)"'
}

# Raspberry Pi: a single line in cmdline.txt.
test_swap_cmdline_txt() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        mkdir -p /boot/firmware
        echo "console=tty1 root=/dev/mmcblk0p2 zswap.enabled=0" > /boot/firmware/cmdline.txt
        primer_run -s swap --swap:profile server --swap:algorithm lz4 install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_equal "console=tty1 root=/dev/mmcblk0p2 $(swap_zswap_args 10 lz4)" "$(cat /boot/firmware/cmdline.txt)"
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_equal "console=tty1 root=/dev/mmcblk0p2" "$(cat /boot/firmware/cmdline.txt)"'
}

# Limine, as on Alpine cloud images: the cmdline of every entry.
test_swap_limine() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        mkdir -p /boot/limine
        conf=/boot/limine/limine.conf
        printf "%s\n" "timeout: 10" "" "/Alpine Linux" "    protocol: linux" \
            "    cmdline: root=LABEL=/ modules=sd-mod zswap.enabled=0 x=[Aa]*" \
            "/Other" "    kernel_cmdline: quiet" > "$conf"
        before=$(cat "$conf")
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_true grep -qxF "    cmdline: root=LABEL=/ modules=sd-mod x=[Aa]* $(swap_zswap_args 20)" "$conf"
        assert_true grep -qxF "    kernel_cmdline: quiet $(swap_zswap_args 20)" "$conf"
        assert_true grep -qxF "    protocol: linux" "$conf"
        assert_not_contains "No known boot loader" "$PRIMER_ERR"
        primer_run -s swap install
        assert_not_contains "Set kernel arguments" "$PRIMER_ERR" "unchanged on second run"
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_equal "$(printf "%s\n" "$before" | sed "s/ zswap.enabled=0//")" "$(cat "$conf")"'
}

# grubby takes precedence over the configuration of GRUB.
test_swap_grubby() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        swap_grub
        swap_stub grubby
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        calls=$(mock_calls)
        assert_contains "grubby --update-kernel=ALL --remove-args=zswap.enabled zswap.compressor zswap.max_pool_percent zswap.shrinker_enabled zswap.zpool" "$calls"
        assert_contains "grubby --update-kernel=ALL --args=$(swap_zswap_args 20)" "$calls"
        assert_not_contains "zswap" "$(cat /etc/default/grub)"'
}

# Switching profiles resizes the swap file and changes the zswap pool.
test_swap_switch_profile() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        swap_extlinux
        echo "/dev/sda2 none swap defaults 0 0" > /etc/fstab
        primer_run -s swap --swap:profile desktop install
        assert_equal 0 "$PRIMER_RC" "desktop status"
        assert_equal 268435456 "$(stat -c %s /primer.swap)" "as much as the memory"
        primer_run -s swap --swap:profile server install
        assert_equal 0 "$PRIMER_RC" "server status"
        assert_equal 67108864 "$(stat -c %s /primer.swap)" "a quarter of the memory"
        assert_equal SWAPSPACE2 "$(swap_signature /primer.swap)"
        assert_equal 1 "$(grep -c "^/primer.swap " /etc/fstab)" "fstab entries"
        assert_true grep -qxF "/dev/sda2 none swap defaults 0 0" /etc/fstab
        conf=$(cat /etc/update-extlinux.conf)
        assert_contains "zswap.max_pool_percent=10" "$conf"
        assert_not_contains "zswap.max_pool_percent=20" "$conf"'
}

# Changing the swap file removes the previous one, plain or encrypted.
test_swap_move_file() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_stub systemctl
        echo "/dev/sda2 none swap defaults 0 0" > /etc/fstab
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        primer_run -s swap --swap:file /swap2 install
        assert_equal 0 "$PRIMER_RC" "moved status"
        assert_false [ -e /primer.swap ]
        assert_false grep -q "^/primer.swap " /etc/fstab
        assert_true grep -qxF "/swap2 none swap defaults 0 0" /etc/fstab
        assert_true grep -qxF "/dev/sda2 none swap defaults 0 0" /etc/fstab

        primer_run -s swap --swap:file /swap3 --swap:encrypt 1 install
        assert_equal 0 "$PRIMER_RC" "encrypted status"
        assert_false [ -e /swap2 ]
        primer_run -s swap --swap:file /swap4 --swap:encrypt 1 install
        assert_equal 0 "$PRIMER_RC" "moved encrypted status"
        assert_false [ -e /swap3 ]
        assert_true grep -q "^primerswap /swap4 " /etc/crypttab

        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e /swap4 ]
        assert_equal "/dev/sda2 none swap defaults 0 0" "$(cat /etc/fstab)"
        assert_equal "" "$(cat /etc/crypttab)"'
}

# A file that is not a swap area is never replaced, nor removed.
test_swap_foreign_file() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        echo "precious" > /primer.swap
        primer_run -s swap install
        assert_false [ "$PRIMER_RC" = 0 ]
        assert_contains "not a swap file, not touching it" "$PRIMER_ERR"
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_contains "Keeping /primer.swap" "$PRIMER_ERR"
        assert_equal precious "$(cat /primer.swap)"'
}

# Entries of /etc/fstab that are not swap do not make a file ours.
test_swap_foreign_fstab() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        echo "image" > /disk.img
        echo "/disk.img /mnt auto loop 0 0" > /etc/fstab
        primer_run -s swap --swap:file /disk.img install
        assert_false [ "$PRIMER_RC" = 0 ]
        primer_run -s swap --swap:file /disk.img clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_equal image "$(cat /disk.img)"
        assert_equal "/disk.img /mnt auto loop 0 0" "$(cat /etc/fstab)"'
}

# Clean removes the swap file, its entry and the kernel arguments, and keeps
# other swap areas.
test_swap_clean() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_grub
        echo "/dev/sda2 none swap defaults 0 0" > /etc/fstab
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e /primer.swap ]
        assert_equal "/dev/sda2 none swap defaults 0 0" "$(cat /etc/fstab)"
        assert_true grep -qxF "GRUB_CMDLINE_LINUX_DEFAULT=\"quiet\"" /etc/default/grub
        primer_run -s swap --swap:profile none install
        assert_equal 0 "$PRIMER_RC" "none status"
        assert_contains "discouraged" "$PRIMER_ERR"'
}

# Encryption under systemd: crypttab, its generator, and fstab on the mapped
# device. Back to a plain swap file afterwards.
test_swap_encrypt_debian() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_stub systemctl
        primer_run -s swap --swap:encrypt 1 install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_equal 134217728 "$(stat -c %s /primer.swap)"
        assert_true grep -qxF "primerswap /primer.swap /dev/urandom swap,cipher=aes-xts-plain64,size=512" /etc/crypttab
        assert_true grep -qxF "/dev/mapper/primerswap none swap defaults 0 0" /etc/fstab
        assert_false grep -q "^/primer.swap " /etc/fstab
        assert_true [ -x /usr/lib/systemd/system-generators/systemd-cryptsetup-generator ]
        assert_false [ "$(swap_signature /primer.swap)" = SWAPSPACE2 ]
        primer_run -s swap --swap:encrypt 1 install
        assert_contains "already set up" "$PRIMER_ERR"

        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "plain status"
        assert_equal SWAPSPACE2 "$(swap_signature /primer.swap)"
        assert_false grep -q primerswap /etc/crypttab
        assert_false grep -q primerswap /etc/fstab
        assert_true grep -qxF "/primer.swap none swap defaults 0 0" /etc/fstab'
}

# Encryption under OpenRC: a local script, run once the root file system is
# writable, and no entry in /etc/fstab, as the swap service runs earlier.
test_swap_encrypt_alpine() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        swap_stub rc-update
        script=/etc/local.d/primer-cryptswap.start
        primer_run -s swap --swap:encrypt 1 install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_true command -v cryptsetup
        assert_equal 755 "$(stat -c %a "$script")"
        assert_true grep -qxF "src='"'"'/primer.swap'"'"'" "$script"
        assert_contains "cryptsetup open --type plain --cipher aes-xts-plain64 --key-size 512 --key-file /dev/urandom" "$(cat "$script")"
        assert_true sh -n "$script"
        assert_false grep -q swap /etc/fstab
        primer_run -s swap --swap:encrypt 1 install
        assert_contains "already set up" "$PRIMER_ERR"

        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "plain status"
        assert_false [ -e "$script" ]
        assert_true grep -qxF "/primer.swap none swap defaults 0 0" /etc/fstab
        primer_run -s swap --swap:encrypt 1 --swap:file /swap2 install
        assert_equal 0 "$PRIMER_RC" "moved status"
        assert_false [ -e /primer.swap ]
        assert_false grep -q swap /etc/fstab
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e "$script" ]
        assert_false [ -e /swap2 ]'
}

# The script of the step only claims the file it points to.
test_swap_encrypt_alpine_foreign() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        swap_stub rc-update
        primer_run -s swap --swap:encrypt 1 install
        assert_equal 0 "$PRIMER_RC" "install status"
        echo "precious" > /precious
        primer_run -s swap --swap:encrypt 1 --swap:file /precious install
        assert_false [ "$PRIMER_RC" = 0 ]
        assert_equal precious "$(cat /precious)" "after install"
        primer_run -s swap --swap:file /precious clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_equal precious "$(cat /precious)" "after clean"'
}

# zram under OpenRC: a local script, sysctl and a real earlyoom. zswap is
# disabled and the earlier swap file removed.
test_swap_zram_alpine() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        swap_extlinux
        swap_stub rc-update
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "lean status"
        primer_run -s swap --swap:profile zram install
        assert_false [ "$PRIMER_RC" = 0 ]
        assert_contains "zram needs a userspace OOM killer" "$PRIMER_ERR"
        assert_true [ -e /primer.swap ]

        primer_run -s swap --swap:profile zram --swap:oomd earlyoom install
        assert_equal 0 "$PRIMER_RC" "zram status"
        assert_false [ -e /primer.swap ]
        assert_false grep -q primer.swap /etc/fstab
        script=/etc/local.d/primer-swap.start
        assert_equal 755 "$(stat -c %a "$script")"
        assert_contains "echo zstd > /sys/block/zram0/comp_algorithm" "$(cat "$script")"
        assert_contains "echo 131072K > /sys/block/zram0/disksize" "$(cat "$script")"
        assert_true sh -n "$script"
        assert_true grep -qxF "vm.page-cluster = 0" /etc/sysctl.d/90-primer-swap.conf
        assert_contains "default_kernel_opts=\"quiet rootfstype=ext4 zswap.enabled=0\"" "$(cat /etc/update-extlinux.conf)"
        assert_true command -v earlyoom

        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e "$script" ]
        assert_false [ -e /etc/sysctl.d/90-primer-swap.conf ]
        assert_contains "default_kernel_opts=\"quiet rootfstype=ext4\"" "$(cat /etc/update-extlinux.conf)"'
}

# zram under systemd: a drop-in for zram-generator. zswap profiles mask the
# zram swap of the distribution, as Fedora sets up.
test_swap_zram_debian() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_stub systemctl earlyoom
        mkdir -p /usr/lib/systemd/system-generators
        stub_bin zram-generator "exit 0"
        cp "$STUB_DIR/zram-generator" /usr/lib/systemd/system-generators/
        printf "[zram0]\nzram-size = min(ram, 8192)\n" > /usr/lib/systemd/zram-generator.conf

        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "lean status"
        assert_equal "# Managed by primer, swap step" "$(cat /etc/systemd/zram-generator.conf)" "masked"

        primer_run -s swap --swap:profile zram --swap:oomd earlyoom --swap:algorithm lz4 install
        assert_equal 0 "$PRIMER_RC" "zram status"
        assert_false [ -e /etc/systemd/zram-generator.conf ]
        conf=$(cat /etc/systemd/zram-generator.conf.d/primer-swap.conf)
        assert_contains "zram-size = ram * 0.5" "$conf"
        assert_contains "compression-algorithm = lz4" "$conf"
        assert_false [ -e /primer.swap ]

        primer_run -s swap --swap:profile zram --swap:oomd earlyoom --swap:size 64M install
        assert_contains "zram-size = 64" "$(cat /etc/systemd/zram-generator.conf.d/primer-swap.conf)"

        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e /etc/systemd/zram-generator.conf.d/primer-swap.conf ]
        assert_false [ -e /etc/sysctl.d/90-primer-swap.conf ]
        assert_true [ -x /usr/lib/systemd/system-generators/zram-generator ]'
}

# The zswap compressor is set again at boot, as it may be a module: through
# systemd-tmpfiles under systemd, a local script under OpenRC.
test_swap_compressor_debian() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_stub systemctl earlyoom
        conf=/etc/tmpfiles.d/90-primer-swap.conf
        primer_run -s swap --swap:algorithm lz4 install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_true grep -qxF "w- /sys/module/zswap/parameters/compressor - - - - lz4" "$conf"
        primer_run -s swap --swap:profile zram --swap:oomd earlyoom install
        assert_equal 0 "$PRIMER_RC" "zram status"
        assert_false [ -e "$conf" ]
        primer_run -s swap install
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e "$conf" ]'
}

test_swap_compressor_alpine() {
    in_container "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        swap_stub rc-update
        script=/etc/local.d/primer-zswap.start
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_equal 755 "$(stat -c %a "$script")"
        assert_contains "echo zstd > /sys/module/zswap/parameters/compressor" "$(cat "$script")"
        assert_true sh -n "$script"
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e "$script" ]'
}

# A zram-generator that the step installed goes with its zram swap, while one
# that was there before stays (see test_swap_zram_debian).
test_swap_zramgen_debian() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_stub systemctl earlyoom
        conf=/etc/systemd/zram-generator.conf.d/primer-swap.conf
        primer_run -s swap --swap:profile zram --swap:oomd earlyoom install
        assert_equal 0 "$PRIMER_RC" "zram status"
        assert_true [ -x /usr/lib/systemd/system-generators/zram-generator ]
        assert_true grep -qxF "# Package: systemd-zram-generator" "$conf"
        primer_run -s swap --swap:profile zram --swap:oomd earlyoom --swap:size 64M install
        assert_true grep -qxF "# Package: systemd-zram-generator" "$conf" "kept on later runs"

        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "lean status"
        assert_false [ -e /usr/lib/systemd/system-generators/zram-generator ]
        assert_false [ -e /etc/systemd/zram-generator.conf ]

        primer_run -s swap --swap:profile zram --swap:oomd earlyoom install
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e /usr/lib/systemd/system-generators/zram-generator ]'
}

# systemd-oomd also kills on swap use, through a drop-in removed when another
# OOM killer, or none, is chosen.
test_swap_oomd_debian() {
    in_container "$IMG_TRIXIE" '
        . test/data/swap/setup.sh
        swap_stub systemctl oomctl
        slice=/etc/systemd/system/-.slice.d/90-primer-swap.conf
        primer_run -s swap --swap:oomd systemd-oomd install
        assert_equal 0 "$PRIMER_RC" "install status"
        assert_true grep -qxF "ManagedOOMSwap=kill" "$slice"
        primer_run -s swap install
        assert_equal 0 "$PRIMER_RC" "no OOM killer status"
        assert_false [ -e "$slice" ]
        primer_run -s swap --swap:oomd systemd-oomd install
        primer_run -s swap clean
        assert_equal 0 "$PRIMER_RC" "clean status"
        assert_false [ -e "$slice" ]'
}

# Devices of the device mapper appear after their target in /proc/swaps.
test_swap_active() {
    unit "$IMG_ALPINE" '
        unit_step swap
        _PRIMER_STEP_SWAP_SWAPS=/tmp/swaps
        printf "Filename Type Size Used Priority\n/dev/dm-7 partition 1024 0 -2\n" > /tmp/swaps
        mkdir -p /tmp/mapper
        ln -s /dev/dm-7 /tmp/mapper/primerswap
        assert_true _primer_step_swap_active /tmp/mapper/primerswap
        assert_true _primer_step_swap_active /dev/dm-7
        assert_false _primer_step_swap_active /primer.swap'
}

# zswap.zpool is left out on kernels without it, as zsmalloc is their only pool.
test_swap_zpool() {
    unit "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        unit_step swap
        mock -r 1 primer_os_in_container
        mock _primer_step_swap_cmdline _primer_step_swap_compressor
        _primer_step_swap_profile
        _PRIMER_STEP_SWAP_ZSWAPDIR=/tmp/zswap
        mkdir -p /tmp/zswap
        for p in enabled compressor max_pool_percent shrinker_enabled zpool; do : > "/tmp/zswap/$p"; done
        _primer_step_swap_zswap 1
        assert_contains "zswap.zpool=zsmalloc" "$(mock_calls)" "with zpool"
        assert_equal zsmalloc "$(cat /tmp/zswap/zpool)"
        mock_reset
        rm /tmp/zswap/zpool
        _primer_step_swap_zswap 1
        assert_contains "zswap.shrinker_enabled=1" "$(mock_calls)"
        assert_not_contains "zswap.zpool" "$(mock_calls)" "without zpool"'
}

# Outside containers, swap is turned on and off at once.
test_swap_runtime() {
    unit "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        unit_step swap
        mock -r 1 primer_os_in_container
        mock swapon swapoff
        mock -r 1 _primer_step_swap_active
        _primer_step_swap_profile
        _primer_step_swap_file_install
        assert_contains "swapon /primer.swap" "$(mock_calls)"
        mock_reset
        mock _primer_step_swap_active
        _primer_step_swap_file_remove
        assert_contains "swapoff /primer.swap" "$(mock_calls)"
        assert_false [ -e /primer.swap ]'
}

# The encrypted device is closed by its unit under systemd, as the cryptsetup
# command may be missing, and with cryptsetup elsewhere.
test_swap_runtime_close() {
    unit "$IMG_ALPINE" '
        . test/data/swap/setup.sh
        unit_step swap
        mock -r 1 primer_os_in_container
        mock swapoff systemctl cryptsetup _primer_step_swap_active
        mkdir -p /dev/mapper
        : > /dev/mapper/primerswap
        mock -o systemd _primer_step_swap_init
        _primer_step_swap_file_drop /primer.swap
        assert_contains "swapoff /dev/mapper/primerswap" "$(mock_calls)"
        assert_contains "systemctl stop systemd-cryptsetup@primerswap.service" "$(mock_calls)"
        assert_not_contains "cryptsetup close" "$(mock_calls)"
        mock_reset
        mock -o openrc _primer_step_swap_init
        _primer_step_swap_file_drop /primer.swap
        assert_contains "cryptsetup close primerswap" "$(mock_calls)"'
}
