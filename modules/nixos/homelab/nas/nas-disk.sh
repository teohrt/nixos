# nas-disk: every step that formats or reconnects a NAS data disk. When to use
# which command is in docs/beta.md.
# Packaged by ./storage.nix, which sets KEY_FILE, OWNER and DISK_UUIDS
# ("disk1=<luks-uuid> ..." from homelab.nas.disks).

POOL=tank

die() {
  echo "nas-disk: $*" >&2
  exit 1
}

usage() {
  cat >&2 <<'USAGE'
Usage:
  nas-disk init <by-id>            encrypt the first disk, create the pool
  nas-disk attach <by-id>          encrypt a disk, mirror it onto the first
  nas-disk replace <diskN> <by-id> encrypt a disk, swap it for a failed one
  nas-disk reopen <diskN>          bring a disk back after a USB dropout
<by-id> is a whole disk under /dev/disk/by-id/.
USAGE
  exit 2
}

pool_imported() { zpool list "$POOL" >/dev/null 2>&1; }

# Every diskN the pool knows, including missing ones ("was /dev/mapper/...").
pool_disks() {
  zpool status -P "$POOL" | grep -oE '/dev/mapper/nas-disk[0-9]+' | sed 's|.*/nas-||' | sort -u
}

configured_uuid() {
  local entry
  for entry in $DISK_UUIDS; do
    [ "${entry%%=*}" = "$1" ] && echo "${entry#*=}" && return 0
  done
  return 1
}

free_name() {
  local n=1
  while [ -e "/dev/mapper/nas-disk$n" ] || { pool_imported && pool_disks | grep -qx "disk$n"; }; do
    n=$((n + 1))
  done
  echo "disk$n"
}

# Refuse anything that isn't a blank whole disk, then have the user confirm.
check_blank() {
  local disk=$1 serial answer
  [[ $disk == /dev/disk/by-id/* ]] || die "use a /dev/disk/by-id/ path, not $disk"
  [ -b "$disk" ] || die "$disk is not a block device"
  [ "$(lsblk -dno TYPE "$disk")" = disk ] || die "$disk is not a whole disk"
  [ "$(lsblk -no NAME "$disk" | wc -l)" = 1 ] || die "$disk has partitions or is in use"
  [ -z "$(wipefs --no-act "$disk")" ] || die "$disk already has data on it; refusing"
  serial=$(lsblk -dno SERIAL "$disk")
  [ -n "$serial" ] || die "$disk reports no serial number"

  lsblk -do MODEL,SERIAL,SIZE,TRAN "$disk"
  read -rp "Everything on this disk will be erased. Type its serial to continue: " answer
  [ "$answer" = "$serial" ] || die "serial doesn't match; nothing changed"
}

# encrypt <disk> <name>: partition, encrypt and open as /dev/mapper/nas-<name>.
encrypt() {
  local disk=$1 name=$2 part="$1-part1" pass again
  read -rsp "Choose a recovery passphrase (save it in 1Password): " pass && echo
  read -rsp "Again: " again && echo
  [ -n "$pass" ] && [ "$pass" = "$again" ] || die "passphrases don't match; nothing changed"

  UUID=$(uuidgen)
  # Leave 1 GiB free so a slightly smaller replacement still fits.
  # --align-end: LUKS needs the size to be a multiple of its 4K sectors.
  sgdisk --align-end --new=1:0:-1G --typecode=1:8309 "$disk" >/dev/null
  udevadm settle
  cryptsetup luksFormat --batch-mode --type luks2 --sector-size 4096 \
    --uuid "$UUID" --key-file "$KEY_FILE" "$part"
  cryptsetup luksAddKey --key-file "$KEY_FILE" "$part" <(printf %s "$pass")
  cryptsetup open --key-file "$KEY_FILE" "$part" "nas-$name"
  udevadm settle
}

print_config() {
  echo
  echo "Add to homelab.nas.disks in hosts/homelab/beta/default.nix, then deploy:"
  echo "  $1 = \"$UUID\";"
}

cmd_init() {
  local name=disk1 dir ds
  pool_imported && die "pool $POOL already exists"
  [ -z "$(zpool import -d /dev/mapper 2>/dev/null)" ] || die "an unimported pool exists; refusing"
  [ ! -e /dev/mapper/nas-disk1 ] || die "nas-disk1 is already open"
  check_blank "$1"
  encrypt "$1" "$name"
  zpool create -o ashift=12 -O compression=lz4 -O atime=off -O xattr=sa \
    -O acltype=posixacl -O mountpoint=none "$POOL" "/dev/mapper/nas-$name"
  dir=$(mktemp -d)
  for ds in personal photos media backups; do
    zfs create -o mountpoint=legacy "$POOL/$ds"
    [ "$ds" = backups ] && continue # owned by the backup server
    mount -t zfs "$POOL/$ds" "$dir"
    chown "$OWNER" "$dir"
    umount "$dir"
  done
  rmdir "$dir"
  zpool status "$POOL"
  print_config "$name"
}

cmd_attach() {
  local name existing
  pool_imported || die "pool $POOL isn't imported"
  existing=$(pool_disks)
  [ "$(wc -l <<<"$existing")" = 1 ] || die "the pool already has more than one disk"
  check_blank "$1"
  name=$(free_name)
  encrypt "$1" "$name"
  # attach mirrors. Never `zpool add`: that stripes, and can lose the pool.
  zpool attach "$POOL" "/dev/mapper/nas-$existing" "/dev/mapper/nas-$name"
  zpool status "$POOL" | grep -q mirror-0 || die "the pool is NOT a mirror; check zpool status"
  zpool status "$POOL"
  print_config "$name"
}

cmd_replace() {
  local old=$1 name
  pool_imported || die "pool $POOL isn't imported"
  pool_disks | grep -qx "$old" || die "$old isn't in the pool"
  check_blank "$2"
  name=$(free_name)
  encrypt "$2" "$name"
  zpool replace "$POOL" "/dev/mapper/nas-$old" "/dev/mapper/nas-$name"
  zpool status "$POOL"
  print_config "$name"
  echo "Remove the $old line. Wait for the resilver (zpool status) before deploying."
}

# After a dropout the disk returns under a new kernel name, but the open
# mapping still points at the old one and ZFS holds it. Repoint it in place,
# which also works when it is the pool's only disk.
cmd_reopen() {
  local name=$1 uuid part map table
  uuid=$(configured_uuid "$name") || die "$name isn't in homelab.nas.disks"
  part=/dev/disk/by-uuid/$uuid
  map=nas-$name
  [ -b "$part" ] || die "$name isn't connected"

  if [ -e "/dev/mapper/$map" ]; then
    # The kernel dropped the old mapping's key with the disk, so open the disk
    # under a temporary name and move that mapping, key included, to $map.
    cryptsetup open --disable-keyring --key-file "$KEY_FILE" "$part" nas-reopen
    table=$(dmsetup table --showkeys nas-reopen)
    cryptsetup close nas-reopen
    dmsetup suspend --noflush --nolockfs "$map"
    # On stdin, so the key never shows up in the process list.
    dmsetup load "$map" <<<"$table" || {
      dmsetup resume "$map"
      die "couldn't repoint $map"
    }
    dmsetup resume "$map"
  else
    cryptsetup open --key-file "$KEY_FILE" "$part" "$map"
  fi
  # systemd marked its unlock unit failed when the disk vanished. Starting it
  # again finds the mapping open and only corrects the status.
  systemctl start "systemd-cryptsetup@nas\\x2d$name.service"

  if pool_imported; then
    zpool clear "$POOL"
    zpool online "$POOL" "/dev/mapper/$map"
  else
    systemctl restart "zfs-import-$POOL.service"
    systemctl start srv-tank-{personal,photos,media,backups}.mount
  fi
  zpool status "$POOL"
}

[ "$(id -u)" = 0 ] || die "run as root"
[ -r "$KEY_FILE" ] || die "can't read the array key at $KEY_FILE"
case "${1:-}:$#" in
  init:2) cmd_init "$2" ;;
  attach:2) cmd_attach "$2" ;;
  replace:3) cmd_replace "$2" "$3" ;;
  reopen:2) cmd_reopen "$2" ;;
  *) usage ;;
esac

# smartd (drive health alerts) only scans for drives when it starts, so restart
# it to pick up the one just added or reconnected.
systemctl restart smartd.service
