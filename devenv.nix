# =============================================================================
# ADI ADSP (SC5xx / SC8xx; Cortex-A55 and Cortex-A5) development environment
# =============================================================================
#
# What this provides:
#   * Five FHS sandboxes (see "FHS sandboxes" below) for building projects
#     whose build systems expect a conventional /usr, /lib layout:
#       - buildroot-fhs  : Buildroot (host toolchain, hardening disabled)
#       - arm64-fhs      : U-Boot and Linux kernel for 64-bit ARM (Cortex-A55,
#                          e.g. SC598), plus the ADI `ldr` boot-stream tool
#       - arm32-fhs      : U-Boot and Linux kernel for 32-bit ARM (Cortex-A5,
#                          e.g. SC57x / SC58x), plus `ldr`
#       - arm-fhs        : both ARM cross toolchains and both `ldr` tools in
#                          one sandbox, for projects that build for both
#                          (run `arm64` or `arm32` in it to select a target)
#       - yocto-fhs      : Yocto / BitBake host tools (Yocto builds its own
#                          cross toolchain)
#   * Editor/dev tooling (ccls, clang-tools, cmake), board tooling (dtc,
#     mkimage, sshuttle), and neomutt with an OAuth2 helper (mutt_oauth2).
#   * Secrets (via secretspec, see secretspec.toml) exported as env vars.
#
# Usage:
#   $ direnv allow        # or: devenv shell
#   $ arm64-fhs           # drops you into a bash shell inside the sandbox
#   $ make ...            # build as usual; `exit` to leave the sandbox
#
# Requirements: Nix, devenv, (optionally) direnv. Secrets must be provisioned
# before entering the shell, run `secretspec check` to see what is missing.
#
# GnuPG is NOT provided here: gpg, gpg-agent and a pinentry program must come
# from the host system (e.g. NixOS `programs.gnupg.agent`), and GPG_TTY should
# be exported by your login shell. `mutt_oauth2` checks for this and fails
# with an error if it is missing.
# =============================================================================
{ pkgs, lib, config, inputs, secretspec, ... }:
let
  # ---------------------------------------------------------------------------
  # Cross toolchain
  # ---------------------------------------------------------------------------
  # nixpkgs' aarch64 cross set, for Cortex-A55 targets. `buildPackages.gcc`
  # / `.binutils` are the x86_64-hosted tools that target aarch64 and are
  # exposed as `aarch64-unknown-linux-gnu-*` (matches CROSS_COMPILE below).
  crossPkgsArm64 = pkgs.pkgsCross.aarch64-multiplatform;
  crossPrefixArm64 = "aarch64-unknown-linux-gnu-";

  # nixpkgs' 32-bit ARMv7-A hard-float cross set, for Cortex-A5 targets.
  # Generic armv7-a/VFPv3-D16 defaults, which the Cortex-A5 supports; U-Boot
  # and the kernel pass their own -mcpu/-march flags anyway.
  crossPkgsArm32 = pkgs.pkgsCross.armv7l-hf-multiplatform;
  crossPrefixArm32 = "armv7l-unknown-linux-gnueabihf-";

  # ---------------------------------------------------------------------------
  # adsp-ldr: ADI tool that turns U-Boot SPL/ELF images into boot streams
  # (.ldr) for ADSP processors. Not in nixpkgs; packaged in nix/adsp-ldr.nix
  # and installed as `<cross prefix>ldr` so U-Boot's `$(CROSS_COMPILE)ldr`
  # finds it; one build per toolchain prefix.
  # ---------------------------------------------------------------------------
  adsp-ldr-arm64 = import ./nix/adsp-ldr.nix {
    inherit pkgs lib;
    crossPrefix = crossPrefixArm64;
  };
  adsp-ldr-arm32 = import ./nix/adsp-ldr.nix {
    inherit pkgs lib;
    crossPrefix = crossPrefixArm32;
  };

  owfs = import ./nix/owfs.nix {
    inherit pkgs lib;
  };

  # ---------------------------------------------------------------------------
  # FHS sandboxes
  # ---------------------------------------------------------------------------
  # buildFHSEnv creates a bubblewrap sandbox with a classic filesystem layout,
  # which Buildroot / U-Boot / kernel build scripts generally assume.

  # Base userland every sandbox needs (roughly Buildroot's "mandatory
  # packages" list).
  commonFhsPkgs = pkgs: with pkgs; [
    gnumake bash patch gzip bzip2 findutils wget which
    gawk gnused file perl unzip rsync gcc bc ncurses
    ncurses.dev
  ];

  # Extra tools shared by the U-Boot and kernel builds: the given cross
  # toolchain, Kconfig deps (bison/flex), host libs for signing/FIT/DT tools.
  crossBuildPkgs = cross: pkgs: with pkgs; [
    cross.buildPackages.gcc
    cross.buildPackages.binutils
    bison flex python3 python3Packages.setuptools swig
    openssl openssl.dev dtc libuuid gnutls pkg-config
  ];

  # Buildroot builds its own cross toolchain, so it only needs host tools.
  # Nix's compiler-wrapper hardening flags break some Buildroot host
  # packages, so disable them inside the sandbox.
  buildroot_fhs = pkgs.buildFHSEnv {
    name = "buildroot-fhs";
    hardeningDisable = [ "all" ];
    targetPkgs = pkgs: (with pkgs; [
      binutils libusb1 libusb1.dev ninja libxcrypt
    ]) ++ commonFhsPkgs pkgs;
    runScript = "bash";
    profile = ''
      unset NIX_HARDENING_ENABLE
    '';
  };

  # U-Boot and Linux kernel sandboxes, one per ARM architecture. Each serves
  # both: the kernel needs ARCH, and U-Boot's config.mk resets ARCH from
  # CONFIG_SYS_ARCH ("arm" for both), so the setting is harmless there.
  # Both include adsp-ldr for generating .ldr boot streams.
  mkArmFhs = { name, arch, cross, crossPrefix, ldr }: pkgs.buildFHSEnv {
    inherit name;
    targetPkgs = pkgs: [ ldr ] ++ crossBuildPkgs cross pkgs ++ commonFhsPkgs pkgs;
    runScript = "bash";
    profile = ''
      export ARCH=${arch}
      export CROSS_COMPILE=${crossPrefix}
    '';
  };

  # 64-bit ARM (Cortex-A55, e.g. SC598).
  arm64_fhs = mkArmFhs {
    name = "arm64-fhs";
    arch = "arm64";
    cross = crossPkgsArm64;
    crossPrefix = crossPrefixArm64;
    ldr = adsp-ldr-arm64;
  };

  # 32-bit ARM (Cortex-A5, e.g. SC57x / SC58x).
  arm32_fhs = mkArmFhs {
    name = "arm32-fhs";
    arch = "arm";
    cross = crossPkgsArm32;
    crossPrefix = crossPrefixArm32;
    ldr = adsp-ldr-arm32;
  };

  # Both ARM architectures in one sandbox. The two toolchains and the two
  # `ldr` tools have different prefixes, so they do not collide. ARCH and
  # CROSS_COMPILE can only hold one value, so they are not set on entry:
  # run `arm64` or `arm32` to select a target, or pass them to `make`.
  arm_fhs = pkgs.buildFHSEnv {
    name = "arm-fhs";
    targetPkgs = pkgs:
      [ adsp-ldr-arm64 adsp-ldr-arm32 ]
      ++ crossBuildPkgs crossPkgsArm64 pkgs
      ++ crossBuildPkgs crossPkgsArm32 pkgs
      ++ commonFhsPkgs pkgs;
    runScript = "bash";
    profile = ''
      arm64() { export ARCH=arm64 CROSS_COMPILE=${crossPrefixArm64}; }
      arm32() { export ARCH=arm CROSS_COMPILE=${crossPrefixArm32}; }
      export -f arm64 arm32
    '';
  };

  # Yocto / OpenEmbedded (BitBake). Yocto builds its own cross toolchain and
  # most native tools, so this only provides the host tools it requires:
  #   * everything in poky's HOSTTOOLS (meta/conf/bitbake.conf; BitBake
  #     aborts if any is missing) and the useful HOSTTOOLS_NONFATAL ones,
  #   * the Yocto Project "Required Packages for the Build Host" list
  #     (python3 modules, texinfo, socat, locales, ...),
  #   * `repo` for fetching the ADI layer manifests.
  # Locales: BitBake clears the environment and switches to en_US.UTF-8, so
  # LOCALE_ARCHIVE (needed by Nix's glibc to find glibcLocales) must be on
  # BitBake's passthrough list or the sanity check fails.
  #
  # Host gcc for -native recipes. Pinned to GCC 14: Scarthgap's supported
  # hosts ship GCC 11-14, and newer GCCs (stricter C23 defaults) break older
  # -native sources.
  # Poky ASSUME_PROVIDEs some host libraries (virtual/crypt-native, i.e.
  # libcrypt + crypt.h; iconv/intl come with glibc). buildFHSEnv normally
  # makes gcc search /usr/include and /usr/lib through NIX_CFLAGS_COMPILE /
  # NIX_LDFLAGS, but BitBake strips those from task environments, so the
  # paths are baked into the wrapper instead. Store paths (not /usr/lib) so
  # the linker wrapper also adds an RPATH and the result runs.
  yoctoHostCC = pkgs.wrapCCWith {
    cc = pkgs.gcc14.cc;
    extraBuildCommands = ''
      echo "-idirafter ${lib.getDev pkgs.libxcrypt}/include" >> $out/nix-support/cc-cflags
      echo "-L${lib.getLib pkgs.libxcrypt}/lib" >> $out/nix-support/cc-ldflags
    '';
  };

  yocto_fhs = pkgs.buildFHSEnv {
    name = "yocto-fhs";
    targetPkgs = pkgs: with pkgs; [
      # Compilers and binutils for -native recipes (gcc provides cpp, g++)
      yoctoHostCC binutils gnumake
      # glibc headers in /usr/include: perl's Errno_pm.PL only works if
      # /usr/include/errno.h exists (its fallback needs cpp line markers,
      # which Yocto's `gcc -E -P` cppstdin suppresses).
      glibc.dev
      # Core userland
      coreutils bash findutils gnugrep gnused gawk which file
      diffutils patch util-linux   # util-linux: flock, getopt
      getconf hostname glibc.bin   # glibc.bin: ldd, iconv
      # Archives / compression
      gnutar gzip pigz bzip2 xz zstd lz4 unzip cpio
      # HOSTTOOLS still requires the legacy `lz4c` name, which nixpkgs' lz4
      # no longer installs; plain `lz4` accepts the same options.
      (writeShellScriptBin "lz4c" ''exec ${lib.getBin lz4}/bin/lz4 "$@"'')
      # Yocto-specific host tools
      chrpath diffstat texinfo perl acl
      # rpcgen: nixpkgs patches it to fall back to $RPCGEN_CPP / $CPP when
      # /lib/cpp is missing. Yocto exports CPP as the full target command
      # ("arm-...-gcc -E --sysroot=... -mcpu=..."), which rpcgen then tries
      # to exec as a single program name (e.g. nfs-utils fails with "cannot
      # find C preprocessor"). Drop both so it uses the host cpp, like the
      # upstream rpcgen that supported distros ship.
      (writeShellScriptBin "rpcgen" ''
        unset CPP RPCGEN_CPP
        exec ${lib.getBin rpcsvc-proto}/bin/rpcgen "$@"
      '')
      # Fetchers
      git git-lfs git-repo wget openssh
      # testimage / runtime testing, misc. NONFATAL tools
      iproute2 iputils procps socat netcat
      # Optional: faster rebuilds, devshell / menuconfig
      ccache tmux ncurses
      (python3.withPackages (ps: with ps; [
        gitpython jinja2 pexpect subunit pip
      ]))
    ];
    runScript = "bash";
    profile = ''
      export LANG=en_US.UTF-8
      export BB_ENV_PASSTHROUGH_ADDITIONS="LOCALE_ARCHIVE''${BB_ENV_PASSTHROUGH_ADDITIONS:+ $BB_ENV_PASSTHROUGH_ADDITIONS}"
    '';
  };
in
{
  # ---------------------------------------------------------------------------
  # Packages available directly in the devenv shell
  # ---------------------------------------------------------------------------
  packages = [
    # FHS sandbox launchers (run by name: buildroot-fhs, arm64-fhs,
    # arm32-fhs, arm-fhs, yocto-fhs)
    buildroot_fhs
    arm64_fhs
    arm32_fhs
    arm_fhs
    yocto_fhs

    # C/C++ development
    pkgs.ccls              # C/C++ language server
    pkgs.cmake
    pkgs.clang-tools       # clang-format, clang-tidy, etc. (does not provide cc)
    pkgs.bear

    # Board / boot tooling
    pkgs.ubootTools        # mkimage, dumpimage, fw_printenv...
    pkgs.dtc               # device-tree compiler
    pkgs.inetutils         # telnet (OpenOCD), ftp, etc.
    pkgs.sshuttle          # VPN-over-SSH into the lab network
    owfs                   # 1-Wire: owserver, owhttpd, owfs, owread/owwrite...

    # General utilities
    pkgs.jq
    pkgs.bat
    pkgs.pi-coding-agent
    pkgs.wget
    pkgs.htop
    pkgs.elf-info
    pkgs.gh
    pkgs.ruff
    pkgs.ty
    pkgs.srecord
    pkgs.xxd

    # CI/CD
    pkgs.act

    # pkgs.python3Packages.python-lsp-server

    # Mail: neomutt with GPG-encrypted OAuth2 tokens (Microsoft 365)
    pkgs.neomutt
    # Wrapper for neomutt's bundled OAuth2 helper so it can be used as
    # `mutt_oauth2` from neomuttrc without a separate copy of the script.
    # The token file is GPG-encrypted, so first verify the *host's* GnuPG
    # setup (gpg on PATH + a usable pinentry for gpg-agent) and fail loudly
    # instead of hanging or erroring obscurely inside the Python script.
    (pkgs.writeShellScriptBin "mutt_oauth2" ''
      die() { echo "mutt_oauth2: error: $*" >&2; exit 1; }

      command -v gpg >/dev/null && command -v gpgconf >/dev/null \
        || die "gpg/gpgconf not found on PATH; install GnuPG on the host (e.g. programs.gnupg.agent.enable)"

      # gpgconf does not report pinentry-program, so read the agent configs
      # directly. The per-user file overrides the system-wide one.
      conf_pinentry() {
        [ -r "$1" ] && sed -n 's/^[[:space:]]*pinentry-program[[:space:]]\{1,\}//p' "$1" | tail -n1
      }
      pinentry="$(conf_pinentry "$(gpgconf --list-dirs homedir)/gpg-agent.conf")"
      [ -n "$pinentry" ] || pinentry="$(conf_pinentry "$(gpgconf --list-dirs sysconfdir)/gpg-agent.conf")"
      [ -n "$pinentry" ] || pinentry="$(command -v pinentry || true)"

      [ -n "$pinentry" ] \
        || die "no pinentry configured for gpg-agent (set programs.gnupg.agent.pinentryPackage)"
      [ -x "$pinentry" ] \
        || die "configured pinentry '$pinentry' is not executable (stale ~/.gnupg/gpg-agent.conf?)"

      exec ${pkgs.python3}/bin/python3 "${pkgs.neomutt}/share/neomutt/oauth2/mutt_oauth2.py" "$@"
    '')

    # Provides libstdc++.so.6 for prebuilt (non-Nix) binaries; see enterShell.
    pkgs.stdenv.cc.cc.lib
  ];
  # ---------------------------------------------------------------------------
  # Secrets
  # ---------------------------------------------------------------------------
  # Declared in secretspec.toml, resolved by secretspec from the provider
  # configured in devenv.yaml.
  #   PORTKEY_API_KEY : API key for the Portkey AI gateway (used by pi)
  #   LG_COORDINATOR  : LabGrid coordinator address (used by labgrid-client)
  env.LG_COORDINATOR = secretspec.secrets.LG_COORDINATOR;
  env.PORTKEY_API_KEY = secretspec.secrets.PORTKEY_API_KEY;

  # ---------------------------------------------------------------------------
  # Shell initialisation
  # ---------------------------------------------------------------------------
  enterShell = ''
    # Let prebuilt binaries (e.g. vendor tools) find libstdc++.
    export LD_LIBRARY_PATH="${pkgs.stdenv.cc.cc.lib}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export DOCKER_HOST="unix:///run/user/$(id -u)/podman/podman.sock"

    echo "###############################################################################"
    echo "# Run 'buildroot-fhs' to enter the FHS sandbox before running Buildroot make."
    echo "# Run 'arm64-fhs' for 64-bit ARM (Cortex-A55) U-Boot / kernel builds."
    echo "# Run 'arm32-fhs' for 32-bit ARM (Cortex-A5) U-Boot / kernel builds."
    echo "# Run 'arm-fhs' for both; 'arm64' or 'arm32' in it selects the target."
    echo "# Run 'yocto-fhs' before sourcing setup-environment / running bitbake."
    echo "###############################################################################"
  '';
}
