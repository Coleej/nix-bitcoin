# Implementation plan — modernize `nixbit` after the nix-bitcoin archive

- **Status:** Phases 1-3 **shipped and deployed** (2026-10-08). Phase 6 mostly
  done. Phase 5 is **partly done**: items 5.1 (RTL), 5.3 (albyhub) and 5.7
  (lnd) shipped 2026-11-08/09; 5.5/5.6 are accepted-frozen. Phase 4 (exposure
  reduction) still outstanding. See "Execution log" below.
- **Written:** 2026-10-07
- **Repo:** `/home/cody/Projects/Nix/nix-bitcoin` (branch `main`, remote `git@github.com:Coleej/nix-bitcoin.git`)
- **Target host:** `nixbit` (VM; user `cody` is a nix trusted-user, so closures can be pushed without root)

---

## 1. Context

`nix-bitcoin` — the project this configuration is built on — is **archived and unmaintained**.

From the top of `master/README.md` (<https://github.com/fort-nix/nix-bitcoin>):

> [!WARNING]
> **Archived and unmaintained as of August 13, 2026.**
> v0.0.139 is the final release; there will be no further updates or security fixes.

Important detail: the GitHub REST API still reports `"archived": false` for `fort-nix/nix-bitcoin`
(the *Archive* button was never pressed). **Do not rely on the API flag** — the README warning is
the authoritative signal. A scripted check should grep the README for `Archived and unmaintained`.

Consequences for this flake:

1. The `release` branch and tag `v0.0.139` both point at commit
   `37931e52881956c7d6ace2f56415f54b012000a1` (NixOS 26.05 based). Nothing after it will ever ship.
2. Our lock is **not** at the final release: `flake.lock` pins nix-bitcoin
   `360e30fee5ba32f9fecc89bc35628195d9d2dbbe` (the old `nixos-25.11` branch head).
3. Because `flake.nix` sets `inputs.nixpkgs.follows = "nix-bitcoin/nixpkgs"`, the **entire OS
   package set** is pinned to nix-bitcoin's frozen nixpkgs revision
   (`b6018f87da91d19d0ab4cf979885689b469cdd41`, dated **2026-06-30**). No security backports have
   reached this node in over three months.

All three were fixed by Phases 1-2 (see the status line above). This list is the **pre-plan
starting state**, kept because it explains why the plan exists — do not read it as current.

### What `nix-bitcoin` still gives us (do not lose this)

`generateSecrets` (macaroons/certs in `/etc/nix-bitcoin-secrets`), `onionServices` (wires `.onion`
addresses into bitcoind/lnd configs), `services.bitcoind.tor.proxy`, `nix-bitcoin.operator`,
`nix-bitcoin.nodeinfo`, `services.backups`, and the systemd hardening profile
(`pkgs/lib.nix → defaultHardening`) applied to every service.

Nixpkgs has **no** modules for lnd, mempool, RTL or electrs (only `services.bitcoind` and
`services.blockbook-frontend`). Migrating off nix-bitcoin would mean hand-writing four systemd
units plus manual secret management — explicitly out of scope. The plan keeps nix-bitcoin and
unfreezes everything it does not need to own.

---

## 2. Verified version deltas

All numbers below were produced by evaluating the actual `nixosSystem` (not by reading package
definitions). Reproduce with the probes in Appendix A.

### 2.1 Bitcoin-stack packages (served from `config.nix-bitcoin.pkgs`)

| Package | Current lock | nb `v0.0.139` + `follows` | nb `v0.0.139` + own nixpkgs | Upstream latest | Status as of 2026-11-09 |
|---|---|---|---|---|---|
| bitcoind (`bitcoin`) | 31.0 | **31.1** | 31.1 | 32.1 | **32.1 live** (tracks our nixpkgs) |
| lnd | 0.21.1-beta | 0.21.1-beta | 0.21.1-beta | 0.21.6-beta | **0.21.6-beta live** — `services.lnd.package = lndUnstable` (5.7) |
| clightning (disabled) | 26.04.1 | 26.04.1 | 26.04.1 | 26.04.1 ✅ | unchanged |
| electrs | 0.11.0 | 0.11.0 | 0.11.0 | 0.12.0 (2026-09-13) | **deliberately frozen** — see 5.6 |
| mempool | 3.2.1 (2025-04) | 3.2.1 | 3.2.1 | 3.3.1 (2026-04-21) | **accepted frozen** — see 5.5 |
| rtl | 0.15.8 (2026-02) | 0.15.8 | 0.15.8 | 0.15.16 | **0.15.16 live** (5.1) — no longer vendored |
| albyhub (plain nixpkgs pkg) | 1.20.0 | **1.22.2** | 1.22.2 | 1.24.1 (2026-10-06) | **1.23.0 live** via `nixpkgs-unstable` input (5.3) |

The first four columns are the 2026-10-07 measurement and are left as recorded;
the **Status** column is what the flake actually ships now.

Note: services use `config.nix-bitcoin.pkgs.*`, **not** `pkgs.*` (see `modules/lnd.nix:105-108`).
`nix-bitcoin.pkgs` is built from our `pkgs` for the pinned set and from
`pkgs/nixpkgs-pinned.nix` (nix-bitcoin's own frozen `nixpkgs-unstable`) for lnd/btcpayserver/fulcrum.

### 2.2 Base OS packages (served from `pkgs`)

| Package | Current lock (2026-06-30) | Plan (nixos-26.05, 2026-10-07) |
|---|---|---|
| kernel | 6.12.93 | **6.18.55** |
| glibc | 2.40 | 2.42 |
| openssl | 3.6.2 | 3.6.5 |
| systemd | 258.7 | 260.5 |
| curl | 8.20.0 | 8.22.0 |
| sudo | 1.9.17p2 | 1.9.17p2 |
| nginx | 1.28.3 | **1.30.5** |
| tor | 0.4.9.11 | **0.4.9.13** |
| mariadb | 11.4.8 | 11.4.12 |
| tailscale | 1.90.9 | 1.98.10 (latest upstream 1.104.1) |
| albyhub | 1.20.0 | 1.22.2 |
| nodejs | 22.22.2 | 24.x |

### 2.3 Concrete security findings

**nginx 1.28.3 (current) is knowingly vulnerable.** From <https://nginx.org/en/security_advisories.html>,
vulnerable in 1.28.3 and fixed by 1.30.3/1.30.4:

| CVE | Severity | Issue |
|---|---|---|
| CVE-2026-42533 | **major** | Buffer overflow when using `map` and regex |
| CVE-2026-60005 | medium | Memory disclosure in `ngx_http_slice_module` |
| CVE-2026-56434 | medium | Use-after-free in `ngx_http_ssi_module` |
| CVE-2026-42055 | medium | Buffer overflow in `ngx_http_proxy_v2_module` / `ngx_http_grpc_module` |
| CVE-2026-48142 | low | Buffer overread in `ngx_http_charset_module` |
| CVE-2026-42926 | medium | HTTP/2 request injection in `ngx_http_proxy_module` |
| CVE-2026-42945 / 42946 / 42934 | medium/medium/low | rewrite buffer overflow, scgi/uwsgi overread, charset overread |
| CVE-2026-40460 | medium | HTTP/3 address spoofing |
| CVE-2026-40701 | medium | Resolver use-after-free in OCSP |

CVE-2026-90439 (medium, HTTP/3 buffer overflow) additionally requires **1.30.5** — only the
Phase 2 configuration gets it. nix-bitcoin's generated mempool nginx config does not enable
HTTP/3, so practical exposure is low, but the code would be unpatched.

This matters because the mempool frontend serves nginx on `0.0.0.0:8080` and port 8080 is open on
every interface today.

**Kernel 6.12.93 → 6.18.55.** kernel.org lists **6.12.112** (2026-10-03) as the current 6.12.y
stable, i.e. ~19 stable releases of fixes are missing on the frozen rev.

**RTL 0.15.8 misses a published advisory.** RTL 0.15.12 (2026-09-08) release notes:

> "Every state-changing route now carries the authentication guard, enforced by a test that walks
> the route tree (#1688); this closes [GHSA-wj92-jhwh-85j5], an unauthenticated circular-rebalance
> call on Eclair nodes"

and it also allowlisted the application-settings save so an authenticated caller can no longer
re-point macaroon / rune / config paths or provision an unknown node. The named advisory is
Eclair-only (we run LND), but the auth-guard sweep is broader and we did not audit the full diff.
At the time of writing, RTL was bound to `0.0.0.0:3000` with port 3000 open on every interface,
and nix-bitcoin's generated RTL config (`modules/rtl.nix:149-157`) contains only `multiPass`,
`host`, `port`, `SSO`, `nodes` — no `auth` block.

**Resolved 2026-11-08/09 (5.1).** The node now runs RTL **0.15.16** from `nixpkgs-unstable`, so
the advisory above no longer applies. The history is kept only as a warning: the fix first arrived
by vendoring `pkgs/rtl.nix` at 0.15.13, and that vendored build was deleted one day later once
`nixpkgs-unstable` shipped 0.15.16 — see the execution log. Prefer the upstream package over a
vendored copy whenever it is new enough. RTL is still bound to `0.0.0.0:3000`, so the exposure
question in Phase 4 item 3 remains open.

**No other frozen package has a published advisory.** Tailscale's newest GHSA is from 2023,
lnd's are 2022/2024 (both long fixed), and bitcoin/mempool/electrs/albyhub/nginx publish none
(release notes for mempool 3.3.0 contain only an `[auth] better handling of 'disabled' users`
change). `albyhub` 1.23.0+ release bodies were not retrievable (GitHub rate limit) — unverified,
not "clean".

---

## 3. Pre-flight checklist

- [ ] Confirm a rollback path: this is a VM, so also snapshot the disk or note how to re-attach
      a console if the firewall change in Phase 4 locks you out.
- [ ] Confirm `cody` can reach `nixbit` **over Tailscale** (needed for Phase 4).
- [ ] Back up before Phase 1:
      - `systemctl stop albyhub; tar czf ~/albyhub-backup.tgz -C /mnt/data albyhub`
      - `mariadb-dump -u root mempool > ~/mempool.sql` (or the credentials Alby uses)
      - `lncli chanbackup export --all` / copy `/mnt/data/lnd/data/chain/bitcoin/mainnet/channel.backup`
      - `bitcoin-cli -rpcuser=... -rpcpassword=... wallet backupwallet /mnt/data/…/wallet.bak`
- [ ] Read `AGENTS.md` deploy section: prefer build-locally + `nix copy` + `switch-to-configuration`
      over `nixos-rebuild switch` (no root needed for the copy).

---

## 4. Phase 1 — pin the final nix-bitcoin release and bump the lock

**Goal:** move off the dead 25.11-based rev onto the final 26.05-based rev, and pin it immutably.

### Steps

1. Edit `flake.nix:4-6`:

   ```nix
   # nix-bitcoin is ARCHIVED and unmaintained as of 2026-08-13 (see its README
   # warning). v0.0.139 is the final release — no further updates or security
   # fixes will come from this project. Pin the tag, not the branch, so the
   # lock cannot be broken if the branch is ever deleted.
   inputs.nix-bitcoin.url = "github:fort-nix/nix-bitcoin/v0.0.139";
   ```

2. Leave `inputs.nixpkgs.follows` as-is for this phase only (Phase 2 changes it). Bump with:

   ```bash
   nix flake update nix-bitcoin
   ```

3. Sanity-check the resulting lock:

   ```bash
   nix flake metadata | jq -r '.locks.nodes["nix-bitcoin"].locked'
   # expect rev 37931e52881956c7d6ace2f56415f54b012000a1
   ```

### Verify

```bash
nix eval --json .#nixosConfigurations.nixbit.pkgs.bitcoin.version   # 31.1
nix eval --impure --json --expr '
let c = builtins.getFlake (toString ./.);
    nbp = c.nixosConfigurations.nixbit.config.nix-bitcoin.pkgs;
in { lnd = nbp.lnd.version; bitcoin = nbp.bitcoin.version; rtl = nbp.rtl.version;
     mempool = nbp.mempool-backend.version; clightning = nbp.clightning.version; }'
```

Expected: `bitcoin 31.1`, `lnd 0.21.1-beta` (unchanged — it was already coming from
nix-bitcoin's pinned unstable), `rtl 0.15.8`, `mempool 3.2.1`.

No module option-surface changes exist between the two revisions for every module we use
(`bitcoind`, `lnd`, `mempool`, `rtl`, `electrs`, `onion-services`, `secrets`, `operator`,
`nodeinfo`, `backups`) — zero added/removed options, so config compatibility risk is low.

### Deploy

```bash
sudo nixos-rebuild dry-activate --flake .#nixbit          # if run on nixbit itself
# or, preferred (from this machine):
Toplevel=$(nix build --no-link --print-out-paths \
  .#nixosConfigurations.nixbit.config.system.build.toplevel)
nix copy --to ssh://cody@nixbit "$Toplevel"
ssh -t cody@nixbit "sudo $Toplevel/bin/switch-to-configuration switch"
```

After switching: `systemctl --failed`, `bitcoin-cli getblockchaininfo`, `lncli getinfo`,
`systemctl status mempool rtl albyhub`, `curl -s localhost:8080/api/blocks/tip/height`.

### Rollback

`git checkout HEAD~1 -- flake.nix flake.lock && rebuild`. Data formats are unchanged in this phase
(lnd stays 0.21.1; bitcoind 31.0→31.1 needs no migration; mariadb 11.4.8→11.4.12 is in-place
compatible).

---

## 5. Phase 2 — unfreeze the base OS package set

**Goal:** stop inheriting nix-bitcoin's dead nixpkgs revision, so the OS keeps getting security
backports. **This is the single highest-value security change in the plan.**

### Steps

`flake.nix:7-8`:

```nix
inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
# nixpkgs intentionally does NOT follow nix-bitcoin: nix-bitcoin is archived and
# its nixpkgs pin is frozen at a 2026-06-30 revision. nix-bitcoin's overlay still
# pins the bitcoin-stack packages it owns (see nix-bitcoin/pkgs/pinned.nix), so
# unpinning here only affects the rest of the system (kernel, tor, nginx,
# tailscale, mariadb, …). Tracking the supported stable branch keeps getting
# security backports; bump to nixos-26.11 once that branch is cut.
```

- Remove `inputs.nixpkgs-unstable.follows = "nix-bitcoin/nixpkgs-unstable";` — nothing in
  `outputs` reads `nixpkgs-unstable`; the transitive input is locked by nix-bitcoin's own lockfile.
- `nix flake update`

### Why this is safe

nix-bitcoin's `overlay.nix` is `self: super: import ./pkgs { pkgs = super; }`, so nix-bitcoin's
`pinned` packages (`bitcoin`, `bitcoind`, `electrs`, `clightning`, …) are taken from **our** pkgs,
while `pkgsUnstable` (lnd, btcpayserver, fulcrum) still comes from `pkgs/nixpkgs-pinned.nix`
inside nix-bitcoin. Verified: a `nixosSystem` with nix-bitcoin `v0.0.139` + `nixos-26.05`
evaluates cleanly and yields `lnd 0.21.1-beta`, `bitcoin 31.1`, `tor 0.4.9.13`,
`tailscale 1.98.10`, `mariadb 11.4.12`, `nginx 1.30.5` (see Appendix A.2).

`system.stateVersion` **stays** `"25.11"` (`configuration.nix:159`) — do not bump it as part of a
package upgrade; that is a separate, deliberate migration.

### Verify

```bash
nix eval --json .#nixosConfigurations.nixbit.config.boot.kernelPackages.kernel.version  # 6.18.55
nix eval --json .#nixosConfigurations.nixbit.pkgs.nginx.version        # 1.30.5
nix eval --json .#nixosConfigurations.nixbit.pkgs.tor.version          # 0.4.9.13
nix eval --json .#nixosConfigurations.nixbit.pkgs.glibc.version        # 2.42
```

Then deploy as in Phase 1 and confirm the new kernel booted (`uname -r`), nginx/mempool respond,
tailscale reconnects, and mariadb comes up with the existing `/mnt/data/mysql` data.

### Rollback

Same as Phase 1. The kernel jump (6.12 → 6.18) is the only item worth smoke-testing early;
`nixos-rebuild` keeps the previous generation in the boot loader.

---

## 6. Phase 3 — clean up the hand-written Alby Hub unit

**Why:** no upstream module will ever exist — nix-bitcoin PR #794 ("albyhub: add module") was
closed unmerged, and upstream is dead. The current unit uses a `script` with `export` lines and
misaligned indentation (`flake.nix:164-182`).

### Target shape (replace `flake.nix:161-186`)

```nix
            # ---------------------------------------------------------------------------
            # Alby Hub — Nostr Wallet Connect server.
            # No upstream NixOS module exists (nix-bitcoin PR #794 was closed
            # unmerged and the project is archived), so this unit is hand-rolled
            # against `pkgs.albyhub`. Runs as `cody` because the LND macaroon it
            # reads lives in the user's own data dir.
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
                ExecStart = "${lib.getExe pkgs.albyhub}";
                User = "cody";
                WorkingDirectory = "/mnt/data/albyhub";
                Restart = "on-failure";
                RestartSec = "10";
                # Match the hardening profile nix-bitcoin applies to its own services
                PrivateTmp = true;
                ProtectSystem = "strict";
                ProtectHome = true;
                NoNewPrivileges = true;
                ProtectKernelTunables = true;
                ProtectKernelModules = true;
                ProtectControlGroups = true;
                RestrictSUIDSGID = true;
                LockPersonality = true;
                SystemCallArchitectures = "native";
              };
            };

            systemd.tmpfiles.rules = [
              "d /mnt/data/albyhub 0755 cody users"
            ];
```

Notes:
- The inline module currently takes `{pkgs, ...}` (`flake.nix:31`) — add `lib` to that argument
  list if `lib.getExe` is used.
- `ProtectHome = true` is safe here: the macaroon is under `/mnt/data`, not `$HOME`.
- Do **not** add `RestrictAddressFamilies = "AF_UNIX"`-only or `IPAddressDeny = "any"` without an
  allow-list; Alby Hub needs outbound network access.
- Alby Hub runs its own SQLite migrations on startup; from 1.20.0 → 1.22.2 the pre-Phase-1 backup
  in §3 is the safety net.

### Verify

```bash
systemctl status albyhub --no-pager
journalctl -u albyhub -n 50 --no-pager
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8082/api/v1/health
```

---

## 7. Phase 4 (next phase) — exposure reduction and hardening

**Deploy separately from Phases 1-3.** 🔴 **Lockout risk:** item 1 and item 2 change SSH/firewall
reachability. Verify Tailscale connectivity to `nixbit` (and keep VM console access) *before*
switching. If you administer over the LAN rather than Tailscale, scope the firewall rules to your
LAN interface instead of `tailscale0`.

Current state (`configuration.nix:120-133`): ports 22, 8080, 3000, 8081, 8082, 9735 are open on
**every** interface, all over plain HTTP.

### Steps

1. **Move the app surface to `tailscale0`.**

   ```nix
   networking.firewall.allowedTCPPorts = [ 22 ]; # SSH only
   networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
     8080 # mempool explorer
     8081 # LND REST API
     8082 # Alby Hub
     3000 # RTL
     8332 # Bitcoin Core RPC (Sparrow)
   ];
   ```

   Drop 9735 only after confirming the node does not rely on clearnet inbound Lightning —
   inbound currently comes from the `lnd.public` onion service (`flake.nix:111-113`), and
   `services.lnd.tor.proxy = true`. If channels/funnels show clearnet inbound, keep 9735 on
   `tailscale0` too, or leave it open and note why.

2. **SSH hardening** (`configuration.nix:111-117`):

   ```nix
   services.openssh.settings = {
     PermitRootLogin = "no";
     PasswordAuthentication = false;   # only after confirming key-based login works
     KbdInteractiveAuthentication = false;
   };
   ```

   Test `ssh cody@nixbit` from a second session *before* dropping password auth; keep the console
   available as the recovery path.

3. **RTL: bind to loopback and reach it over Tailscale.**

   ```nix
   services.rtl = {
     enable = true;
     dataDir = "/mnt/data/rtl";
     nodes.lnd.enable = true;
     address = "127.0.0.1";   # was 0.0.0.0
     port = 3000;
   };
   ```

   Access via `tailscale serve --bg http://127.0.0.1:3000` on the node, or an SSH tunnel
   (`ssh -L 3000:127.0.0.1:3000 cody@nixbit`). This matches nix-bitcoin's documented guidance
   (`docs/services.md`, RTL section). Note that RTL is **no longer frozen at 0.15.8** — it ships
   0.15.16 (5.1, done) — so this item is now defence-in-depth against the *UI being reachable at
   all*, not mitigation for a known RTL advisory.

   Note: `networking.firewall.interfaces.tailscale0` rules become irrelevant for a loopback-bound
   service; keep or drop the 3000 entry to match.

4. **Alby Hub macaroon scoping (optional, manual).** Alby Hub currently reads LND's **admin**
   macaroon (`flake.nix:171` region), i.e. full node control. Investigate a restricted
   invoice/payments macaroon instead: create it with `lncli` (`macaroon add` with limited
   permissions) and point `LND_MACAROON_FILE` at it. This requires rotating the credential Alby
   has stored, so treat it as its own change with its own rollback.

### Verify

```bash
# from a LAN host (should now be refused)
curl -sS -m 5 http://<nixbit-lan-ip>:3000/ ; echo "expect timeout/refused"
curl -sS -m 5 http://<nixbit-lan-ip>:8080/ ; echo "expect timeout/refused"
# over tailscale (should succeed)
curl -sS -m 5 http://100.94.170.33:8080/api/blocks/tip/height
ssh -o BatchMode=yes cody@nixbit true && echo "key auth ok"
```

---

## 8. Phase 5 (next phase) — remediating the frozen packages

nix-bitcoin is dead, so these cannot be fixed by upstream. Ordered by value.

| # | Item | Action | Risk |
|---|---|---|---|
| 5.1 | ~~RTL 0.15.13~~ **RTL 0.15.16 — DONE** | What shipped is *not* the vendored build this row originally proposed. `nixpkgs-unstable` reached 0.15.16, so the override is a one-liner: `systemd.services.rtl.serviceConfig.ExecStart = lib.mkForce "${rtlUnstable}/bin/rtl";`. The vendored `pkgs/rtl.nix`, `pkgs/fetch-node-modules.nix` and `pkgs/standalone-rtl.nix` (built for 0.15.13) were deleted — see the gotcha below | Done. Lesson: check `nixpkgs-unstable` before vendoring |
| 5.2 | Drop RTL instead of 5.1 | Disable `services.rtl`; use mempool + `nix-bitcoin.nodeinfo` (+ Alby Hub for payments) | Obsolete — 5.1 landed |
| 5.3 | ~~albyhub 1.22.2 → 1.23.0+~~ **DONE** | `nixpkgs-unstable` input feeds `specialArgs.albyhubUnstable`, and the hand-rolled unit uses `lib.getExe albyhubUnstable`. `pkgs.albyhub` (stable, 1.22.2) is now unused | Done |
| 5.4 | tailscale → 1.104.x | No longer needs an override: our own `nixpkgs` input already ships 1.104.5 (was 1.98.10 when this plan was written) | Done via Phase 2 |
| 5.5 | mempool 3.2.1 → 3.3.1 | **Not realistically vendorable** (NAPI + rust-gbt backend build). Accept 3.2.1; Phase 4 makes it tailnet-only; no advisories | Accepted |
| 5.6 | ~~electrs 0.11.0 → 0.12.0~~ **electrs 0.12.1 — DONE** | Unfrozen by the 26.11 bump (`pkgs/pinned.nix` inherits electrs from our nixpkgs, so it was never frozen by nix-bitcoin — the 0.11.0 pin was our 26.05 branch). 0.12 uses bindex over bitcoind REST (`rest=1`) and dropped `--daemon-p2p-addr`, so `ExecStart` is `lib.mkForce`d; the new index format forced a full mainnet reindex. See `docs/dev/upgrade-plan-26.11-electrs-0.12.md` | Done |
| 5.7 | ~~lnd 0.21.1 → 0.21.4~~ **lnd 0.21.6-beta — DONE** | `services.lnd.package = lndUnstable` (0.21.6-beta, from `nixpkgs-unstable`). 0.21.6 mitigates **CVE-2026-98432** (MPTCP listener use-after-free). No DB migrations | Done |
| 5.8 | Community fork | `ostermayer/nix-bitcoin` has weekly pin bumps + hardening work, but it is a 0-star personal fork — a supply-chain decision, not a technical one. `bitcoin-nix/nix-bitcoin` and others are unmodified forks | Avoid unless the owner opts in |

### Gotcha: overriding a package that a nix-bitcoin module hardcodes

`services.lnd.package`, `services.bitcoind.package` and `services.mempool.package` are **public**
options defaulting to `config.nix-bitcoin.pkgs.*`, so those are easy to override. RTL and electrs
have **no** `package` option — their units hardcode the package path
(`modules/rtl.nix:216` uses `${nbPkgs.rtl}/bin/rtl` in a plain (non-`mkDefault`) assignment;
`modules/electrs.nix:79-81` does the same for electrs). For those, the override that works is
`lib.mkForce` on the single key:

```nix
systemd.services.rtl.serviceConfig.ExecStart = lib.mkForce "${rtlUnstable}/bin/rtl";
```

This is what the RTL 0.15.16 change actually uses. `mkForce` beats nix-bitcoin's plain definition
of that one key and leaves the rest of its `serviceConfig` — `defaultHardening`, the
`rtl-setup-config` `ExecStartPre`, the macaroon copy, `User`, `WorkingDirectory`,
`ReadWritePaths` — untouched.

**Corrections to what this section used to say** (both were wrong, found by doing it):

- `systemd.services.<name>.overrideConfig` **does not exist** in current nixpkgs; it was removed.
  The old advice here to use it was unactionable.
- The old advice "do **not** set `serviceConfig.ExecStart` directly" was backwards. A *plain*
  re-assignment does collide with the module's definition, but `lib.mkForce` is exactly the
  conflict-resolution tool for that, and it is the only option once `overrideConfig` is gone.

Always verify the override landed by reading the generated unit, not by trusting the eval of the
option you set (they are different failure modes):

```bash
nix eval --raw .#nixosConfigurations.nixbit.config.systemd.services.rtl.serviceConfig.ExecStart
```

### Gotcha: overriding `services.lnd.package` on an existing node

`lndinit` (from `config.nix-bitcoin.pkgs.lndinit`, itself pinned at `0.1.3-beta`) is only invoked
to create a seed/wallet when they do not exist (`modules/lnd.nix:242-252`). This node already has a
wallet and macaroons, so changing `services.lnd.package` does not regenerate credentials. Still,
test on a copy of `/mnt/data/lnd` first if you go down this path.

---

## 9. Phase 6 — documentation

Update `AGENTS.md`:

1. Add a "nix-bitcoin is archived" note: archived 2026-08-13, pinned to `v0.0.139`, and that
   `inputs.nixpkgs` intentionally does **not** follow nix-bitcoin (rewrite the comment now at
   `flake.nix:4-5` which states the opposite).
2. Replace every `nixosConfigurations.mynode` example with `nixbit` (current file uses both names).
3. Remove the `nixel` section (upstream is gone and it is not in nixpkgs).
4. Remove `services.joinmarket.enable` from "Common services": JoinMarket is archived upstream and
   was removed from nix-bitcoin master (issue #839, PR #850, 2026-10-07).
5. Add an Alby Hub section documenting the hand-rolled unit, why no module exists, and how to reach
   it over Tailscale.
6. Document the exposure model (Tailscale-only web UI, loopback RTL) in the security notes.
7. Add a "re-verify upstream versions" snippet (Appendix A.3) so a future agent can tell what has
   drifted without trusting this document.

---

## 10. Open decisions (resolve before starting Phase 4/5)

**Q1 is answered** (see execution log): SSH arrives over Tailscale from peer `x1`,
so restricting port 22 to `tailscale0` would *not* lock the operator out. The
operator has nevertheless chosen **not** to move the web ports to `tailscale0` —
the node is behind home NAT with no global IPv6, so the exposure is LAN-only.
- [x] **Q2** — RTL: resolved by doing neither of the three options as written. `nixpkgs-unstable`
      shipped 0.15.16, so RTL is unfrozen from upstream (5.1) rather than vendored or dropped.
- [ ] **Q3** — Include the Alby Hub admin-macaroon → restricted-macaroon rotation (Phase 4 item 4)?
- [x] **Q4** — answered for albyhub (1.23.0 from `nixpkgs-unstable`, 5.3) and tailscale (our own
      `nixos-26.05` pin now carries 1.104.5). **Resolved 2026-12-15:** moved to `nixos-26.11`
      (`docs/dev/upgrade-plan-26.11-electrs-0.12.md`), which carries albyhub 1.23.0, lnd
      0.21.8-beta and rtl 0.15.17; the `nixpkgs-unstable` input was deleted. Albyhub needed a
      Go 1.26 + `sqlite`-on-`bark-ffi-go` override until nixpkgs fixes its build.

---

## Appendix A — verification probes

### A.1 Current config (locked state)

> Historical. For lnd, RTL and albyhub this probe is now **wrong by design**: it reads
> `nix-bitcoin.pkgs` and `pkgs`, and both are bypassed by the overrides. Use **A.5** for those.

```bash
nix eval --impure --json --expr '
let c = builtins.getFlake (toString ./.);
    cfg = c.nixosConfigurations.nixbit.config;
    nbp = cfg.nix-bitcoin.pkgs;
    p = c.nixosConfigurations.nixbit.pkgs;
in { lnd = nbp.lnd.version; bitcoin = nbp.bitcoin.version; electrs = nbp.electrs.version;
     rtl = nbp.rtl.version; mempool = nbp.mempool-backend.version;
     albyhub = p.albyhub.version; tor = p.tor.version; tailscale = p.tailscale.version;
     nginx = p.nginx.version; mariadb = p.mariadb.version;
     kernel = cfg.boot.kernelPackages.kernel.version; glibc = p.glibc.version; }'
```

`services.*` modules read `config.nix-bitcoin.pkgs.*` for bitcoind/lnd/electrs/rtl/mempool and
plain `pkgs.*` for everything else (including `pkgs.albyhub` and `pkgs.mysql`).

### A.2 Decoupling proof (does not touch the repo)

```bash
nix eval --impure --json --expr '
let
  nb = builtins.getFlake "github:fort-nix/nix-bitcoin/v0.0.139";
  np = builtins.getFlake "github:NixOS/nixpkgs/nixos-26.05";
  sys = np.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [ nb.nixosModules.default ({ ... }: {
      nixpkgs.pkgs = np.legacyPackages.x86_64-linux;
      nix-bitcoin.generateSecrets = true;
      services.bitcoind.enable = true; services.lnd.enable = true;
      services.electrs.enable = true; services.rtl.enable = true;
      services.mempool.enable = true;
      system.stateVersion = "25.11";
    }) ];
  };
  nbp = sys.config.nix-bitcoin.pkgs;
in { lnd = nbp.lnd.version; bitcoin = nbp.bitcoin.version; tor = sys.pkgs.tor.version;
     tailscale = sys.pkgs.tailscale.version; nginx = sys.pkgs.nginx.version; }'
```

### A.3 Detect a future upstream archive/maintenance change

```bash
curl -sS https://raw.githubusercontent.com/fort-nix/nix-bitcoin/master/README.md \
  | head -5
# WARNING line appears at the top once archived
```

Do **not** use `api.github.com/repos/fort-nix/nix-bitcoin` → `archived` field; it is `false`
despite the archive.

### A.4 Check what a package's latest upstream version is

```bash
curl -sS "https://api.github.com/repos/<owner>/<repo>/releases?per_page=5" \
  | jq -r '.[].tag_name'
```

Rate limits apply unauthenticated (GitHub returned 403s during this investigation for some
endpoints; `<owner>/<repo>/security-advisories` and per-release fetches worked
intermittently). nginx advisories live at <https://nginx.org/en/security_advisories.html>, not in
the GitHub API.

### A.5 What the node actually runs (post-override)

A.1 answers "what is pinned". After the lnd/RTL/albyhub overrides that is a different question, so
probe the units themselves:

```bash
nix eval --impure --json --expr '
let f = builtins.getFlake (toString ./.);
    c = f.nixosConfigurations.nixbit.config;
    p = f.nixosConfigurations.nixbit.pkgs;
in {
  lnd     = c.services.lnd.package.version;              # 0.21.6-beta
  rtl     = c.systemd.services.rtl.serviceConfig.ExecStart;   # …/rtl-0.15.16/bin/rtl
  albyhub = c.systemd.services.albyhub.serviceConfig.ExecStart;
  bitcoin = c.services.bitcoind.package.version;         # 32.1
  bypinned = p.albyhub.version;                          # 1.22.2 — NOT what runs
}'
```

`rtl` and `albyhub` return store paths on purpose: they name the derivation the unit executes, so
a stale `nix-bitcoin.pkgs` pin cannot mask a failed override. `bypinned` is included as a
deliberate example of the trap — it is 1.22.2 while the service runs 1.23.0.

## Execution log (2026-10-08)

### Shipped

| Commit | Phase | Change |
|---|---|---|
| `b3ca8c9` | 1 | `inputs.nix-bitcoin.url` -> `github:fort-nix/nix-bitcoin/v0.0.139`; lock off the 25.11 rev |
| `e1b6403` | 2 | `inputs.nixpkgs.url` -> `github:NixOS/nixpkgs/nixos-26.05`; dropped unused `nixpkgs-unstable` |
| `a2cb9be` | 3 | Alby Hub unit rewritten declaratively + hardened |
| `7c73399` | — | `.gitignore` + deploy flow no longer uses `./result` |

Deployed to `nixbit`, rebooted, 0 failed units, 0 error-priority journal lines
across bitcoind/lnd/mempool/electrs/rtl/mysql/tor. Verified from the live units:

```
bitcoind 31.1.0   lnd 0.21.1-beta   electrs 0.11.0   rtl 0.15.8
mempool-backend 3.2.1   albyhub 1.22.2   nginx 1.30.5   tor 0.4.9.14
mariadb 11.4.12   tailscale 1.98.10   kernel 6.18.55   nixos 26.05.20261008.7c8764b
```

Closure: `/nix/store/2zdm6bq24mxp8mqvdpwsqpmfv02mgjww-nixos-system-nixbit-26.05.20261008.7c8764b`
(930 paths, 0 missing refs on the node). Rollback generation:
`/nix/var/nix/profiles/system-38-link` (the old 25.11 system). Keep it until
satisfied, then `nix-collect-garbage`.

Backup: `/mnt/data/pre-upgrade-20261008-073731` (297M — secrets, albyhub DB,
mariadb datadir, lnd channel backup, state snapshots).

### Wave 2 — unfreezing lnd and RTL (2026-11-08/09)

| Commit | Item | Change |
|---|---|---|
| `3bea453` | — | `flake.lock`: bump both nixpkgs inputs to 2026-11-08 |
| `b24c045` | 5.1 (first attempt) | Vendor RTL **0.15.13** (`pkgs/rtl.nix` + `fetch-node-modules.nix` + `standalone-rtl.nix`) to close GHSA-wj92-jhwh-85j5 |
| `9340a4e` | 5.3 | albyhub **1.23.0** via a second, deliberately narrow `nixpkgs-unstable` input |
| `020b64d` | 5.1 + 5.7 | **Delete `pkgs/`** and take RTL **0.15.16** + lnd **0.21.6-beta** from `nixpkgs-unstable` instead |

The vendored RTL build lived for one commit. `nixpkgs-unstable` shipped 0.15.16 before the vendored
0.15.13 was even old, so the whole `fetchNodeModules` machinery became dead weight and was removed.
Both overrides now come from the same input, and `services.lnd.package` does the lnd half (see the
gotcha in section 8).

Measured on the evaluated configuration, 2026-11-09 (not copied from release notes):

```
bitcoind 32.1        lnd 0.21.6-beta   electrs 0.11.0   rtl 0.15.16
mempool-backend 3.2.1   albyhub 1.23.0   nginx 1.30.6   tor 0.4.9.16
mariadb 11.4.13      tailscale 1.104.5   kernel 6.18.62   nixos 26.05.20261108.ac588ef
```

Two measurement traps worth knowing, because both produce a **wrong but plausible** answer:

- **`pkgs.albyhub` is 1.22.2 and is not what runs.** The unit uses `lib.getExe albyhubUnstable`
  (1.23.0). Probing `pkgs.albyhub` reports the stable pin and looks like the upgrade silently
  failed.
- **`config.nix-bitcoin.pkgs.lnd` is still 0.21.1-beta and is not what runs** either — same reason.
  `services.lnd.package` is 0.21.6-beta.

The probes in Appendix A.1 read `nix-bitcoin.pkgs.*`, so they are now blind to both overrides. Use
A.5 (in Appendix A above) when the question is "what does this node actually run".

### Corrections to this plan

Things here that turned out to be wrong or incomplete once executed:

- **`lncli chanbackup export` is wrong** — LND 0.21 exposes it as
  `lncli exportchanbackup --all`. It is also usable as `cody` thanks to
  `nix-bitcoin.operator`.
- **Phase 3 needed `ReadWritePaths`.** `ProtectSystem = "strict"` remounts the
  whole hierarchy read-only, so the Alby Hub unit would have failed to write its
  SQLite DB. nix-bitcoin always pairs the two (`modules/lnd.nix:263`,
  `modules/rtl.nix:222`).
- **`uptime -p` is not supported** on this node's procps; `uptime -p` in a
  verification script fails. Cosmetic.
- **`test -d /mnt/data/pre-upgrade-*` does not glob**, so the backup-presence
  check in the activate script printed a false `NO`. `test` needs an unquoted
  glob expanded by the shell or a `compgen`/loop.
- **`chown cody:cody` fails** — there is no `cody` group; `cody` is in `users`.
  Use `$(id -gn)`.
- **`nix build /nix/store/<path>` does not work** (fails with *dont know how to
  build these paths*). Build the flake attribute with `--print-out-paths`
  instead. This invalidated the first version of the documented deploy flow.
- **Bare `nix fmt` passes no files** in this repo and alejandra then reads empty
  stdin, failing with *unexpected end of file*. Use explicit paths
  (`nix fmt flake.nix configuration.nix`) or `nix run nixpkgs#alejandra -- --check …`.
  `flake.formatter` has been added so `nix fmt <paths>` works.
- **`nix fmt` will rewrite `hardware-configuration.nix`**, which is
  auto-generated. Pass only the files you edited, or revert that file.
- **Port 9735 is also dead in the firewall**, not just 8081. With
  `services.lnd.tor.proxy = true`, LND binds `127.0.0.1:9735`; inbound peers
  arrive over the onion service.

### New finding: the Tailscale Bitcoin Core RPC never worked

Commit `0bda8a0` added this to `services.bitcoind.extraConfig`:

```nix
rpcbind=100.94.170.33
rpcallowip=100.64.0.0/10
```

nix-bitcoin writes `rpcbind=127.0.0.1` and `rpcallowip=127.0.0.1` into the same
`bitcoin.conf`, and **`rpcbind` is a scalar option where the first value wins**.
From bitcoind's own log:

```
Config file arg: rpcallowip="127.0.0.1"
Config file arg: rpcallowip="100.64.0.0/10"   <- both applied (list option)
Config file arg: rpcbind="127.0.0.1"           <- only the first applied
```

So `rpcbind=100.94.170.33` is silently dropped, bitcoind listens only on
`127.0.0.1:8332`, and port 8332 is therefore unreachable over Tailscale
(confirmed refused from a tailnet peer). The fix is the module option, not the
config file:

```nix
services.bitcoind.rpc.address = "100.94.170.33";   # modules/bitcoind.nix:87
```

with the redundant `rpcbind` line removed from `extraConfig`. `rpcallowip` must
stay (nix-bitcoin only writes `127.0.0.1`). **Not yet applied** — it changes the
RPC exposure of a live service.

### Network facts (measured 2026-10-09)

- Node is `192.168.86.16/24` behind a home router (`192.168.86.1`) — plain NAT.
- **No global IPv6** (only `fe80::` link-local and the Tailscale ULA), so there is
  no hidden IPv6 exposure.
- SSH connections arrive on `100.94.170.33` (tailscale0) from peer `x1`.
- Live firewall ports: 22, 8080 (mempool/nginx), 3000 (rtl), 8082 (albyhub).
- Loopback-only, so no firewall rule needed: 8081 (LND REST), 9735 (LND P2P),
  8332 (bitcoind RPC, see above).

## Appendix B — reference links

- Archive notice: <https://github.com/fort-nix/nix-bitcoin#readme>
- Final release `v0.0.139` = commit `37931e52881956c7d6ace2f56415f54b012000a1`
- RTL advisory: <https://github.com/Ride-The-Lightning/RTL/security/advisories/GHSA-wj92-jhwh-85j5>
- nginx advisories: <https://nginx.org/en/security_advisories.html>
- nix-bitcoin pin semantics: `pkgs/pinned.nix`, `pkgs/nixpkgs-pinned.nix`, `overlay.nix`,
  `modules/nix-bitcoin.nix` (option `nix-bitcoin.pkgs`)
- Bitcoind upstream: <https://github.com/bitcoin/bitcoin/releases> (v31.1, 2026-07-08, current)