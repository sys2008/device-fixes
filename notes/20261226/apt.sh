#!/bin/sh
# Debian bookworm arm64 chroot helper for Youdao X7 Pro
# Usage: /userdisk/apt.sh apt-get update
#        /userdisk/apt.sh apt-get install <pkg>
#        /userdisk/apt.sh bash
#
# Runs on the host (outside the chroot), mounts the resources the chroot
# needs on every invocation, then enters the chroot at /root.
CHROOT=/userdisk/debian

# Clean up the marker exported by the earlier version of this script.  Never
# trust an inherited environment flag to decide whether to unshare (commands
# started inside the chroot keep their environment, including through tools
# that later run in the host mount namespace).
unset APT_SH_PRIVATE_NS

# If this script is invoked from inside the Debian chroot (e.g. /root/apt.sh),
# / and the host's /userdisk/debian are the same directory.  Skip host-side
# preparation (mounts and host /etc/resolv.conf copy) and just run the command
# with the expected chroot environment.
if [ -f /etc/debian_version ] && [ / -ef /proc/1/root/userdisk/debian ]; then
	exec env -C /root \
		HOME=/root \
		PATH=/root/.opencode/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		TERM=xterm-256color \
		LANG=C.UTF-8 \
		LC_ALL=C.UTF-8 \
		SHELL=/bin/bash \
		"$@"
fi

# Run host-side preparation in a private mount namespace.  The chroot mounts
# are then visible only to this invocation and its chroot command, instead of
# propagating under /userdisk/debian in the host mount tree (recursive mount
# aliases there make the MTP scan of /userdisk loop indefinitely).
# Use an argument marker (not an environment variable) to avoid re-executing
# forever; shift it away before passing the caller's arguments to chroot.
if [ "${1:-}" = "--_apt_sh_private_mount_ns_" ]; then
	shift
elif [ -x /userdisk/ns-unshare ]; then
	exec /userdisk/ns-unshare /bin/sh /userdisk/apt.sh --_apt_sh_private_mount_ns_ "$@"
fi

chmod 666 /dev/null 2>/dev/null

# Mount a filesystem only if it is not already mounted.
# Usage: mount_once <mountpoint> <mount(8) arguments...>
mount_once() {
	mp=$1
	shift
	grep -q " $mp " /proc/mounts 2>/dev/null || mount "$@" "$mp" 2>/dev/null
}

mount_once "$CHROOT/proc" -t proc proc
mount_once "$CHROOT/sys" -t sysfs sysfs
mount_once "$CHROOT/dev" -o bind /dev
mount_once "$CHROOT/dev/pts" -t devpts devpts
mount_once "$CHROOT/dev/shm" -o bind /dev/shm
cp /etc/resolv.conf "$CHROOT/etc/resolv.conf"

# Expose the host root filesystem inside the chroot as /root/ydpen
# (plain bind mount, not rbind: /userdisk/debian lives under / and an
#  rbind would recurse into the chroot itself)
mkdir -p "$CHROOT/root/ydpen" 2>/dev/null
mount_once "$CHROOT/root/ydpen" -o bind /

# Expose the pen's writable data partitions inside the chroot, both at the
# chroot root (matching the host layout) and under /root/ydpen (the host
# root bind).  On the host /data is a symlink to /userdata; mirror it.
mkdir -p "$CHROOT/userdata" "$CHROOT/userdisk" 2>/dev/null
mkdir -p "$CHROOT/root/ydpen/userdata" "$CHROOT/root/ydpen/userdisk" 2>/dev/null
[ -e "$CHROOT/data" ] || [ -L "$CHROOT/data" ] || ln -s userdata "$CHROOT/data"
mount_once "$CHROOT/userdata" -o bind /userdata
mount_once "$CHROOT/userdisk" -o bind /userdisk
mount_once "$CHROOT/root/ydpen/userdata" -o bind /userdata
mount_once "$CHROOT/root/ydpen/userdisk" -o bind /userdisk

# Interactive-friendly environment:
#  - HOME=/root so bash reads /root/.bashrc and opencode finds ~/.config / ~/.local
#  - PATH includes /root/.opencode/bin so `opencode` works without full path
#  - TERM=xterm-256color for the TUI (terminfo present in the chroot)
#  - UTF-8 locale instead of LC_ALL=C
#  - cwd=/root instead of inheriting an invalid host cwd
# Any VAR=value the caller passes still wins, because env applies args left to right.
exec chroot "$CHROOT" env -C /root \
	HOME=/root \
	PATH=/root/.opencode/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
	TERM=xterm-256color \
	LANG=C.UTF-8 \
	LC_ALL=C.UTF-8 \
	SHELL=/bin/bash \
	"$@"
