{
  # deploy-rs trusts predictable control filenames, so shared /tmp is unsafe.
  # Bootstrap this directory before first use; tmpfiles recreates it at boot.
  systemd.tmpfiles.rules = [ "d /run/deploy-rs 0700 root root -" ];
}
