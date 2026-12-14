{ unpackerr }:
unpackerr.overrideAttrs (old: {
  # Patch xtractr after buildGoModule installs the verified vendor tree.
  # Apply minimum permissions while creating members, never chmod downloads.
  postConfigure = (old.postConfigure or "") + ''
    chmod -R u+w vendor/golift.io/xtractr
    patch --fuzz=0 --directory=vendor/golift.io/xtractr -p1 < ${./shared-modes.patch}
  '';
})
