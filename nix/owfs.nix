# OWFS: 1-Wire tools (owserver, owhttpd, owftpd, owshell tools).
{ pkgs, lib }:

pkgs.stdenv.mkDerivation rec {
  pname = "owfs";
  version = "3.2p4";

  src = pkgs.fetchFromGitHub {
    owner = "owfs";
    repo = "owfs";
    rev = "v${version}";
    hash = "sha256-ejyWd+FUEPuqAG7lk4AkPx5/Fb+VMW1GvJD3dbIKljY=";
  };

  nativeBuildInputs = with pkgs; [
    autoreconfHook
    pkg-config
  ];

  # The `owfs` FUSE mount is disabled: it needs the FUSE 2 API, which has been
  # removed from nixpkgs (pkgs.fuse is FUSE 3). owserver, owhttpd, owftpd and
  # the owshell tools (owread, owwrite, owdir, ...) are still built.
  buildInputs = with pkgs; [
    libusb1
  ];

  configureFlags = [
    "--enable-owserver"
    "--enable-owhttpd"
    "--disable-owfs"
    "--enable-usb"
    "--disable-owperl"
    "--disable-owphp"
    "--disable-owtcl"
    "--disable-owpython"
    # Otherwise configure picks up systemd's (read-only) store path via pkg-config.
    "--with-systemdsystemunitdir=${placeholder "out"}/lib/systemd/system"
  ];

  meta = {
    description = "1-Wire filesystem and server";
    homepage = "https://github.com/owfs/owfs";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
  };
}
