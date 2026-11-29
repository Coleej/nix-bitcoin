# Edit this configuration file to define what should be installed on
# your system. Help is available in the configuration.nix(5) man page, on
# https://search.nixos.org/options and in the NixOS manual (`nixos-help`).
{
  config,
  lib,
  pkgs,
  ...
}: let
  # Sudoers cannot express "this systemctl subcommand with any following
  # arguments" — it matches argument lists, so a rule for `systemctl is-active`
  # permits exactly that one argument and denies `systemctl is-active bitcoind`.
  # The allowlist therefore lives inside a wrapper that sudoers can name.
  agentsystemctl = pkgs.callPackage ./agentsystemctl.nix {};
in {
  imports = [
    # Include the results of the hardware scan.
    ./hardware-configuration.nix
  ];

  # Enable flakes and nix command
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  # Allow cody to push store paths to this machine (remote deployments)
  nix.settings.trusted-users = ["cody"];

  # Use the GRUB 2 boot loader.
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
    device = "nodev";
  };
  # boot.loader.efi.efiSysMountPoint = "/boot/efi";
  # Define on which hard drive you want to install Grub.

  networking.hostName = "nixbit"; # Define your hostname.

  # Configure network connections interactively with nmcli or nmtui.
  networking.networkmanager.enable = true;

  # Set your time zone.
  time.timeZone = "America/Chicago";

  # Configure network proxy if necessary
  # networking.proxy.default = "http://user:password@proxy:port/";
  # networking.proxy.noProxy = "127.0.0.1,localhost,internal.domain";

  # Select internationalisation properties.
  # i18n.defaultLocale = "en_US.UTF-8";
  # console = {
  #   font = "Lat2-Terminus16";
  #   keyMap = "us";
  #   useXkbConfig = true; # use xkb.options in tty.
  # };

  # Enable the X11 windowing system.
  # services.xserver.enable = true;

  # Configure keymap in X11
  # services.xserver.xkb.layout = "us";
  # services.xserver.xkb.options = "eurosign:e,caps:escape";

  # Enable CUPS to print documents.
  # services.printing.enable = true;

  # Enable sound.
  # services.pulseaudio.enable = true;
  # OR
  # services.pipewire = {
  #   enable = true;
  #   pulse.enable = true;
  # };

  # Enable touchpad support (enabled default in most desktopManager).
  # services.libinput.enable = true;

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.users.cody = {
    isNormalUser = true;
    extraGroups = ["wheel"]; # Enable 'sudo' for the user.
    packages = with pkgs; [
      tree
      neovim
      opencode
      git
      jq
    ];
  };

  # programs.firefox.enable = true;

  # List packages installed in system profile.
  # You can use https://search.nixos.org/ to find more packages (and options).
  environment.systemPackages = with pkgs; [
    vim
    wget
    tailscale
  ];

  # Enable the tailscaled daemon for persistent Tailscale connectivity.
  services.tailscale.enable = true;

  # Some programs need SUID wrappers, can be configured further or are
  # started in user sessions.
  # programs.mtr.enable = true;
  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };

  # List services that you want to enable:

  # Enable the OpenSSH daemon.
  # Key-only SSH. Password auth was enabled while the node still bound web
  # services to every interface; with the firewall now closed down it is
  # unnecessary exposure, so it matches the sibling ../nixos-hermes host.
  # Verified working before changing: key-only login to cody@nixbit succeeds,
  # and ~/.ssh/authorized_keys holds 5 keys including this workstation's
  # SHA256:GEQe4I9BuKnLliO//+6QKoR8evr3MhsI+wJKmXi37Us.
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      # Also refuse keyboard-interactive, which is a separate PAM path that can
      # still offer a password prompt even with PasswordAuthentication off.
      KbdInteractiveAuthentication = false;
    };
  };

  # ---------------------------------------------------------------------------
  # Passwordless sudo for agents
  # ---------------------------------------------------------------------------
  # Lets an automated agent deploy to this node without an interactive password.
  # Declared here rather than hand-edited into /etc/sudoers.d so the grant is
  # part of the closure, survives rebuilds, and is revoked by removing this block.
  #
  # SECURITY — BLAST RADIUS, read before changing:
  # This is a blanket passwordless root grant for every member of `wheel`, which
  # on this node is exactly one account: `cody`. Anyone who authenticates as
  # cody can run ANY command as ANY user with no password. This matches the
  # sibling ../nixos-hermes (hosts/hermes/configuration.nix:39), which is how
  # both machines are deployed remotely.
  #
  # It is not a new ceiling. `cody` was already root-equivalent under the
  # narrower allowlist that stood here before: `nix.settings.trusted-users`
  # contains cody, so it can build a closure containing anything, and the
  # `switch-to-configuration` grant let it activate that closure as root. What
  # changed is the ceiling is no longer "a NixOS closure" — it is "anything",
  # including edits to /etc that bypass Nix entirely.
  #
  # Why the narrow allowlist could not be kept: remote activation cannot be
  # scoped at all. `nixos-rebuild --target-host` runs the privileged step as
  # `sudo /bin/sh -c 'exec env -i … "$@"' sh <command>` (nixos-rebuild-ng,
  # process.py:144-165), so sudo is asked to authorize `/bin/sh` and never sees
  # the real command — a rule for `nix-env`, `systemd-run` or
  # `switch-to-configuration` is never consulted. Any rule permitting that
  # wrapper permits an arbitrary root shell: sudoers wildcards match the
  # caller-controlled `-c` script text, so a "scoped" pattern such as
  # `/bin/sh -c * sh nix-env …` matches `sudo /bin/sh -c 'anything at all' …`.
  # There is no scoped formulation. Hence blanket, matching hermes.
  #
  # What actually protects this node instead:
  #   - SSH is key-only (PasswordAuthentication and KbdInteractiveAuthentication
  #     are both false, PermitRootLogin is no), so reaching root requires one of
  #     the 5 private keys in /home/cody/.ssh/authorized_keys.
  #   - sshd binds 0.0.0.0:22, and the firewall opens 22 on every interface, so
  #     the network boundary is the LAN (192.168.86.0/24) plus the tailnet
  #     (100.64.0.0/10). There is no global IPv6 address on this host (the only
  #     scope-global one is Tailscale's fd7a: ULA) and no public IPv4; it is
  #     NAT'd. Whether the router forwards external 22 to 192.168.86.16 is NOT
  #     verifiable from the node — check there if this grant ever feels too
  #     broad.
  #   - Note the tailnet is not only these owner's devices: `pixel-8` is on a
  #     different tailnet account (johnsonfam4404@) and default Tailscale ACLs
  #     let tailnet devices reach each other. A family device is inside this
  #     boundary.
  security.sudo.wheelNeedsPassword = false;

  # NOTE: the explicit NOPASSWD list below is now REDUNDANT for cody, which is
  # in wheel and covered by wheelNeedsPassword = false above. It is kept only so
  # the narrow grants stay visible in one place and remain correct if
  # wheelNeedsPassword is ever set back to true. It is no longer a security
  # boundary — do not read it as one.
  #
  # Written with the structured `extraRules` form rather than raw
  # `extraConfig` text so a typo is a type error at eval time instead of a
  # silently broken sudoers file.
  #
  # Sudoers argument matching, verified on this node with `sudo -n`: a rule
  # with NO argument specifier matches the command with ANY arguments, while a
  # trailing `""` means NO arguments are allowed. `""` is therefore deliberately
  # absent here — using it would make each rule usable only with zero arguments.
  #
  # Sudoers matches argument LISTS, not subcommands. A rule written as
  # `systemctl is-active` permits exactly that one argument and denies
  # `systemctl is-active bitcoind`, because sudo sees the arguments as
  # "is-active bitcoind". There is no sudoers syntax for "this subcommand with
  # any following arguments", so systemctl is reached through the
  # agentsystemctl wrapper above, which enforces the subcommand allowlist.
  #
  # Note: this targets classic sudo (`security.sudo`, enabled by default). If
  # you ever switch this node to `security.sudo-rs`, re-check the rule — sudo-rs
  # implements only a subset of sudoers and has different wildcard handling.
  security.sudo.extraRules = [
    {
      users = [
        "cody"
      ];
      runAs = "root";
      commands = [
        {
          # Bare command, no argument specifier: sudoers then permits it with
          # ANY arguments. See the argument-matching note above.
          command = ''/run/current-system/sw/bin/nixos-rebuild'';
          options = [
            "NOPASSWD"
          ];
        }
        {
          # Wildcard path. This is what lets an agent activate a closure, which
          # is why the whole grant is effectively root — see the security note.
          command = "/nix/store/*/bin/switch-to-configuration";
          options = [
            "NOPASSWD"
          ];
        }
        {
          # systemctl access goes through the wrapper, because sudoers cannot
          # scope a subcommand. The wrapper checks the subcommand allowlist.
          command = "${agentsystemctl}";
          options = [
            "NOPASSWD"
          ];
        }
        {
          command = ''/run/current-system/sw/bin/journalctl'';
          options = [
            "NOPASSWD"
          ];
        }
        {
          command = "/run/current-system/sw/bin/nixos-version";
          options = [
            "NOPASSWD"
          ];
        }
        {
          command = "/run/current-system/sw/bin/nix-collect-garbage";
          options = [
            "NOPASSWD"
          ];
        }
      ];
    }
  ];

  # Open ports in the firewall.
  # Audited against `ss -tln` on 2026-10-08: every entry below has a matching
  # socket bound to a routable address. Ports that sound relevant but are
  # absent are accounted for under 'Deliberately not opened'.
  networking.firewall.allowedTCPPorts = [
    22 # SSH
    8080 # mempool explorer (nginx)
    3000 # RTL (Ride The Lightning)
    8081 # LND REST API — kept open deliberately. RTL uses this on
    # loopback (its lnServerUrl is https://127.0.0.1:8081), and the rule
    # is the half you would still need if LND REST is ever opened to
    # incoming connections. Note it is inert while
    # services.lnd.restAddress stays 127.0.0.1: changing restAddress is
    # the part that actually exposes the port.
    8082 # Alby Hub
    # # Liquid sidechain (disabled)
    # 7041 # Liquid RPC
    # 7042 # Liquid P2P
  ];
  # Bitcoin Core RPC — Tailscale interface only (for Sparrow on desktop).
  # NOTE: this rule has no effect as configured. `rpcbind` is a scalar option and
  # the first value in bitcoin.conf wins, so the `rpcbind=127.0.0.1` written by
  # nix-bitcoin overrides any rpcbind set via services.bitcoind.extraConfig.
  # bitcoind currently listens on 127.0.0.1:8332 only. To actually expose it,
  # set services.bitcoind.rpc.address in flake.nix instead of extraConfig.
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [8332];

  # Deliberately not opened:
  #   9735 — LND's clearnet P2P port binds 127.0.0.1 because
  #          services.lnd.tor.proxy is true; inbound peers arrive over Tor via
  #          nix-bitcoin.onionServices.lnd.public. Re-open this if tor.proxy is
  #          ever turned off.
  # networking.firewall.allowedUDPPorts = [ ... ];
  # Or disable the firewall altogether.
  # networking.firewall.enable = false;

  # Copy the NixOS configuration file and link it from the resulting system
  # (/run/current-system/configuration.nix). This is useful in case you
  # accidentally delete configuration.nix.
  # system.copySystemConfiguration = true;

  # This option defines the first version of NixOS you have installed on this particular machine,
  # and is used to maintain compatibility with application data (e.g. databases) created on older NixOS versions.
  #
  # Most users should NEVER change this value after the initial install, for any reason,
  # even if you've upgraded your system to a new NixOS release.
  #
  # This value does NOT affect the Nixpkgs version your packages and OS are pulled from,
  # so changing it will NOT upgrade your system - see https://nixos.org/manual/nixos/stable/#sec-upgrading for how
  # to actually do that.
  #
  # This value being lower than the current NixOS release does NOT mean your system is
  # out of date, out of support, or vulnerable.
  #
  # Do NOT change this value unless you have manually inspected all the changes it would make to your configuration,
  # and migrated your data accordingly.
  #
  # For more information, see `man configuration.nix` or https://nixos.org/manual/nixos/stable/options#opt-system.stateVersion .
  system.stateVersion = "25.11"; # Did you read the comment?

  # Add swap for memory pressure
  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 4096;
    }
  ];
}
