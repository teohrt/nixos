# APFS (macOS drives), read-only. The linux-apfs-rw driver already mounts
# read-only unless given `-o readwrite` (its write support is experimental).
# udisks2 (Thunar/gvfs automount) is pinned so it can never pass that option.
# uid/gid: macOS external drives store owner 99 ("unknown"); map files to the
# mounting user so drwx------ dirs are readable.
# A manual `sudo mount -o readwrite` still works; don't.
{
  boot.supportedFilesystems.apfs = true;

  services.udisks2.settings."mount_options.conf".defaults = {
    apfs_defaults = "ro,uid=$UID,gid=$GID";
    apfs_allow = "ro,uid=$UID,gid=$GID,nodev,nosuid,noexec,noatime";
  };
}
