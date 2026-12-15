{
  description = "nix-bitcoin node — nixbit VM";

  # nix-bitcoin is ARCHIVED and unmaintained as of 2026-08-13; v0.0.139 is its
  # final release and no further updates or security fixes will come from it.
  # Pin the tag rather than the `release` branch: both resolve to commit
  # 37931e52881956c7d6ace2f56415f54b012000a1 today, but the tag cannot be
  # moved or deleted out from under us.
  inputs.nix-bitcoin.url = "github:fort-nix/nix-bitcoin/v0.0.139";

  # nixpkgs deliberately does NOT follow nix-bitcoin. nix-bitcoin is archived
  # and its nixpkgs pin is frozen at a 2026-08-09 revision, which meant this
  # node stopped receiving security backports for the whole base system.
  # nix-bitcoin's overlay inherits most bitcoin-stack packages (bitcoin,
  # bitcoind, electrs, clightning, elementsd) from our pkgs (pkgs/pinned.nix);
  # only lnd, fulcrum, clboss, lightning-loop and bitcoind-knots come from its
  # own frozen nixpkgs-unstable. Tracking the supported stable branch keeps
  # getting kernel, nginx, tor, tailscale, mariadb and openssl fixes. Bumped
  # from nixos-26.05 (EOL 2026-12-31) to nixos-26.11 (cut early Dec 2026);
  # bump to nixos-26.11's successor when the next stable branch is cut.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = {
    self,
    nixpkgs,
    nix-bitcoin,
    ...
  }: let
    nixpkgsPkgs = nixpkgs.legacyPackages.x86_64-linux;

    # albyhub 1.23.0 fails to build on 26.11 for two independent reasons:
    #   - Go 1.27.4 rejects Rust static archives with LTO sections in
    #     `#cgo LDFLAGS` (golang/go#83126, FixPending) and breaks
    #     `http2.TrailerPrefix` in grpc. 26.11 ships go_1_26; use that.
    #   - `bark-ffi-go-0.2.3` is missing `sqlite` in its buildInputs after
    #     nixpkgs removed implicit sqlite linkage from vendored Rust crates
    #     (tracking issue #570940). Inject sqlite via the wrapped callPackage.
    # Shrink this override once nixpkgs fixes bark-ffi-go and albyhub builds
    # with Go 1.27 (or ships updated grpc/bark).
    albyhub = nixpkgsPkgs.albyhub.override {
      buildGoModule = nixpkgsPkgs.buildGoModule.override {
        go = nixpkgsPkgs.go_1_26;
      };
      callPackage = path: args: let
        pkg = nixpkgsPkgs.callPackage path args;
      in
        if builtins.match ".*bark-ffi-go.*" (toString path) != null
        then pkg.overrideAttrs (o: {buildInputs = (o.buildInputs or []) ++ [nixpkgsPkgs.sqlite];})
        else pkg;
    };
  in {
    # `nix fmt` / `nix fmt --check` (AGENTS.md documents this command).
    formatter.x86_64-linux = nixpkgsPkgs.alejandra;

    nixosConfigurations.nixbit = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      specialArgs = {
        inherit albyhub;
        lnd = nixpkgsPkgs.lnd;
        rtl = nixpkgsPkgs.rtl;
      };
      modules = [
        # nix-bitcoin service definitions and secret management
        nix-bitcoin.nixosModules.default

        # Optional: uncomment to apply the secure-node preset (tor, hardened SSH, etc.)
        # (nix-bitcoin + "/modules/presets/secure-node.nix")

        # Hardware + base system (unchanged from the running VM)
        ./hardware-configuration.nix
        ./i2pd-compat.nix
        ./configuration.nix

        # nix-bitcoin overlay — kept in a separate inline module so it is
        # clearly separated from the general system config. `albyhub`, `lnd`
        # and `rtl` arrive via specialArgs; 26.11 provides all three (albyhub
        # carries the Go 1.26 + sqlite override above).
        (
          {
            albyhub,
            lnd,
            rtl,
            config,
            lib,
            ...
          }: {
            # ---------------------------------------------------------------------------
            # nix-bitcoin secrets
            # ---------------------------------------------------------------------------
            # Auto-generate all secrets required by enabled services.
            # Secrets land in /etc/nix-bitcoin-secrets (root:root, mode 0400).
            nix-bitcoin.generateSecrets = true;

            # ---------------------------------------------------------------------------
            # Bitcoin services
            # ---------------------------------------------------------------------------
            services.bitcoind = {
              enable = true;
              # Store chain data on the dedicated disk mounted in hardware-configuration.nix
              dataDir = "/mnt/bitcoind-chain";
              # Was outbound-only (listen=false is the nix-bitcoin default) —
              # accept inbound peer connections too, announced via the Tor
              # onion service below.
              listen = true;
              # Without an outbound Tor proxy, bitcoind marks the onion
              # network as unreachable and refuses to register our onion
              # externalip as a local address (getnetworkinfo shows
              # "onion": {"reachable": false} and empty "localaddresses").
              tor.proxy = true;
              extraConfig = ''
                dbcache=450
                maxmempool=300
                maxconnections=40
                # Also bind RPC on the Tailscale interface so desktop wallets
                # (Sparrow) can connect over the encrypted tailnet. The
                # nix-bitcoin default rpcbind=127.0.0.1 stays in place;
                # rpcbind is additive. rpcallowip restricts RPC clients to
                # the Tailscale CGNAT range.
                rpcbind=100.94.170.33
                rpcallowip=100.64.0.0/10
                # electrs 0.12 (carried by 26.11) reads blocks over bitcoind's
                # REST API (bindex) instead of P2P; without rest=1 it cannot
                # index. Needs Bitcoin Core >= 31 (we run 32.1).
                rest=1
              '';
            };

            # bitcoind binds RPC to the Tailscale IP, so make sure the
            # tailnet interface is up before bitcoind starts.
            systemd.services.bitcoind = {
              after = ["tailscaled.service"];
              wants = ["tailscaled.service"];
            };

            services.clightning = {
              enable = false;
              dataDir = "/mnt/data/clightning";
            };

            # ---------------------------------------------------------------------------
            # LND — Lightning Network Daemon
            # Must be enabled before charge-lnd can work
            # Changed port to avoid conflict with clightning
            # Changed REST port to avoid conflict with mempool
            # ---------------------------------------------------------------------------
            services.lnd = {
              enable = true;
              dataDir = "/mnt/data/lnd";
              port = 9735;
              restPort = 8081;
              # LND 0.21.8-beta carried by 26.11 (mitigates CVE-2026-98432,
              # the MPTCP use-after-free, by disabling Go's default MPTCP
              # listeners). nix-bitcoin is archived and its own frozen
              # nixpkgs-unstable pin is stuck at 0.21.1-beta, so
              # `services.lnd.package` stays the supported override point
              # (ExecStart and lncli both come from it). No database
              # migrations in this release.
              package = lnd;
              # Needed to dial out to peers that only have an onion address
              # (roughly half the Lightning network). Inbound connections
              # over our own onion service work regardless of this setting.
              tor.proxy = true;
            };

            # ---------------------------------------------------------------------------
            # Tor — gives bitcoind and LND a stable external address to
            # announce to peers. The node sits behind NAT on a dynamic
            # residential IP, so onion services (rather than clearnet
            # port-forwarding) are the addresses nix-bitcoin can maintain
            # without router changes. Traffic arrives over Tor via loopback,
            # so both daemons stay bound to 127.0.0.1 (their defaults).
            # ---------------------------------------------------------------------------
            services.tor = {
              enable = true;
              client.enable = true;
            };
            nix-bitcoin.onionServices = {
              bitcoind.public = true;
              lnd.public = true;
            };

            # ---------------------------------------------------------------------------
            # Electrum indexer — required by mempool explorer
            # ---------------------------------------------------------------------------
            services.electrs = {
              enable = true;
              dataDir = "/mnt/data/electrs";
            };

            # electrs 0.12.1 (carried by 26.11; nix-bitcoin's pkgs/pinned.nix
            # inherits electrs from our nixpkgs) replaced P2P block fetching
            # with bindex over bitcoind's REST API and removed the
            # `--daemon-p2p-addr` flag that nix-bitcoin's hardcoded ExecStart
            # still passes, so the unit exits at startup. nix-bitcoin's
            # electrs module has no package/extraArgs option for the full
            # command, hence a targeted mkForce on ExecStart (same mechanism
            # as RTL below); bitcoind's `rest=1` is above. The 0.12 index
            # format differs (RocksDB/bindex), so the first start triggers a
            # full mainnet reindex (`--no-auto-reindex` is what disables it).
            systemd.services.electrs.serviceConfig.ExecStart = lib.mkForce ''
              ${config.nix-bitcoin.pkgs.electrs}/bin/electrs \
              --log-filters=INFO \
              --network=${config.services.bitcoind.makeNetworkName "bitcoin" "regtest"} \
              --db-dir='${config.services.electrs.dataDir}' \
              --daemon-dir='${config.services.bitcoind.dataDir}' \
              --electrum-rpc-addr=${config.services.electrs.address}:${toString config.services.electrs.port} \
              --monitoring-addr=${config.services.electrs.address}:${toString config.services.electrs.monitoringPort} \
              --daemon-rpc-addr=${config.nix-bitcoin.lib.addressWithPort config.services.bitcoind.rpc.address config.services.bitcoind.rpc.port} \
              ${config.services.electrs.extraArgs}
            '';

            # ---------------------------------------------------------------------------
            # Web explorers and management interfaces
            # ---------------------------------------------------------------------------
            services.mempool = {
              enable = true;
              electrumServer = "electrs";
              address = "0.0.0.0";
              frontend = {
                enable = true;
                address = "0.0.0.0";
                port = 8080;
              };
            };

            # Increase memory b/c mempool was crashing OOM cache restore after reboot
            systemd.services.mempool.environment = {
              NODE_OPTIONS = "--max-old-space-size=4096";
            };

            services.mysql.dataDir = "/mnt/data/mysql";

            services.rtl = {
              enable = true;
              dataDir = "/mnt/data/rtl";
              nodes.lnd = {
                enable = true;
                # Block/tx explorer. RTL defaults to https://mempool.space when
                # this is unset, which sends every fee-rate lookup and tx
                # detail fetch to a third party. mempool runs on this same
                # host (port 8080), so point it there instead.
                #
                # Merged into the node's `Settings` block by nix-bitcoin
                # (modules/rtl.nix:118-139); RTL rewrites `Settings` to
                # `settings` when it loads the file, and reads it from there
                # (backend/utils/config.js:298).
                #
                # Loopback is correct for RTL's own outbound calls — the
                # recommended-fee and /api/tx endpoints it fetches server-side
                # (backend/controllers/shared/RTLConf.js:71,94). The clickable
                # explorer links in the UI are opened by the browser
                # (window.open), so they resolve against the CLIENT's machine,
                # not this node. Switch this to the Tailscale address
                # (http://100.94.170.33:8080) if those links should open.
                #
                # Two limits on what this buys, verified against 0.15.16:
                #   - RTL still calls mempool.space whenever the configured
                #     explorer errors: the fallback URL is hardcoded, not
                #     derived from this setting (RTLConf.js:77-78,100-101).
                #     So this stops routine lookups leaking, not all of them.
                #   - config.js:298 lets an env var BLOCK_EXPLORER_URL override
                #     this value outright. nix-bitcoin's unit does not set it,
                #     so the Nix value wins today; do not add one later.
                extraConfig.Settings.blockExplorerUrl = "http://127.0.0.1:8080";

                # Theme. Set here in Nix because nix-bitcoin regenerates
                # RTL-Config.json from scratch on every service start
                # (ExecStartPre=rtl-setup-config), so anything chosen in RTL's
                # own settings UI is reverted on the next restart. That is also
                # why nix-bitcoin's `nightTheme` option is not used: it writes
                # the uppercase id "NIGHT" (modules/rtl.nix:125), which does
                # not match any CSS rule.
                #
                # These must be LOWERCASE. RTL passes the value straight
                # through — backend/utils/config.js:261-262 applies no
                # validation — and the frontend appends it verbatim as a class
                # on #rtl-container (ngClass bound to
                # selNode.settings.themeColor / themeMode). The stylesheet
                # only defines lowercase selectors, e.g.
                # `.rtl-container.blue.night`, and HTML class matching is
                # case-sensitive, so "BLUE"/"NIGHT" would silently style
                # nothing. Verified against the stylesheet shipped by 0.15.16:
                # `.rtl-container.blue.day` and `.rtl-container.blue.night` are
                # both present, with zero uppercase occurrences of either value.
                #
                # "blue" is a real theme but is NOT in RTL's settings UI
                # picker, which offers only PURPLE/TEAL/INDIGO/PINK/YELLOW
                # (frontend themes list; still true in 0.15.16, as is a
                # `green` theme with full CSS that the picker also omits). The
                # CSS is complete for blue, it is just not offered as a
                # button. Consequence: the theme applies, but the colour swatch
                # in RTL's settings dialog shows nothing selected.
                #
                # Unlike blockExplorerUrl above, themeColor/themeMode ARE
                # writable from the UI (they are on RTLConf.js:27's allowlist),
                # so picking a colour there overwrites this until the next
                # service restart regenerates RTL-Config.json.
                extraConfig.Settings = {
                  themeColor = "blue";
                  themeMode = "night";
                };
              };
              address = "0.0.0.0";
              port = 3000;
            };

            # RTL 0.15.17 is carried by 26.11 itself now. nix-bitcoin's rtl
            # module still hardcodes its own frozen package in ExecStart and
            # offers no package option, so a targeted mkForce on ExecStart is
            # the override mechanism. It beats nix-bitcoin's definition of
            # that single key while leaving the rest of its unit intact
            # (hardening, ExecStartPre macaroon installs, User,
            # WorkingDirectory).
            systemd.services.rtl.serviceConfig.ExecStart = lib.mkForce "${rtl}/bin/rtl";

            # ---------------------------------------------------------------------------
            # Liquid sidechain (disabled - saves ~2-4GB RAM)
            # ---------------------------------------------------------------------------
            # services.liquidd = {
            #   enable = true;
            #   dataDir = "/mnt/data/liquidd";
            # };

            # ---------------------------------------------------------------------------
            # Alby Hub — Nostr Wallet Connect server.
            # No upstream NixOS module exists (nix-bitcoin PR #794 "albyhub: add
            # module" was closed unmerged, and nix-bitcoin is now archived), so
            # this unit stays hand-rolled. It runs as `cody` rather than a system
            # user because the LND macaroon it reads lives in the user's data dir.
            # The binary is taken from 26.11 (1.23.0), via the override at the
            # top of flake.nix (Go 1.26 + sqlite on bark-ffi-go) until
            # nixpkgs fixes it.
            # ---------------------------------------------------------------------------
            systemd.services.albyhub = {
              description = "Alby Hub — Nostr Wallet Connect server for LND";
              wantedBy = ["multi-user.target"];
              after = ["lnd.service"];
              environment = {
                LN_BACKEND_TYPE = "LND";
                LND_ADDRESS = "127.0.0.1:10009";
                LND_CERT_FILE = "/etc/nix-bitcoin-secrets/lnd-cert";
                LND_MACAROON_FILE = "/mnt/data/lnd/chain/bitcoin/mainnet/admin.macaroon";
                PORT = "8082";
                WORK_DIR = "/mnt/data/albyhub";
                XDG_DATA_HOME = "/mnt/data/albyhub";
              };
              serviceConfig = {
                ExecStart = "${lib.getExe albyhub}";
                User = "cody";
                WorkingDirectory = "/mnt/data/albyhub";
                # Required because ProtectSystem=strict below remounts the whole
                # hierarchy read-only. nix-bitcoin pairs these the same way
                # (modules/lnd.nix:263, modules/rtl.nix:222).
                ReadWritePaths = ["/mnt/data/albyhub"];
                Restart = "on-failure";
                RestartSec = "10";
                # Mirrors nix-bitcoin's defaultHardening profile (pkgs/lib.nix),
                # minus the directives that would block outbound network access.
                # ProtectHome is safe: the macaroon is under /mnt/data, not $HOME.
                PrivateTmp = true;
                ProtectSystem = "strict";
                ProtectHome = true;
                NoNewPrivileges = true;
                ProtectKernelTunables = true;
                ProtectKernelModules = true;
                ProtectKernelLogs = true;
                ProtectControlGroups = true;
                ProtectClock = true;
                ProtectProc = "invisible";
                ProcSubset = "pid";
                LockPersonality = true;
                RemoveIPC = true;
                RestrictSUIDSGID = true;
                RestrictRealtime = true;
                SystemCallArchitectures = "native";
              };
            };

            systemd.tmpfiles.rules = [
              "d /mnt/data/albyhub 0755 cody users"
            ];

            # ---------------------------------------------------------------------------
            # Operator — gives `cody` access to bitcoin-cli, lightning-cli, etc.
            # without needing sudo.
            # ---------------------------------------------------------------------------
            nix-bitcoin.operator = {
              enable = true;
              name = "cody";
            };

            # ---------------------------------------------------------------------------
            # Tools for bitcoing
            # ---------------------------------------------------------------------------
            nix-bitcoin.nodeinfo.enable = true;

            # ---------------------------------------------------------------------------
            # Backups
            # ---------------------------------------------------------------------------
            services.backups = {
              enable = true;
              destination = "file:///mnt/data/backups";
              frequency = "daily";
              # with-bulk-data = true;  # uncomment to include blockchain data
            };
          }
        )
      ];
    };
  };
}
