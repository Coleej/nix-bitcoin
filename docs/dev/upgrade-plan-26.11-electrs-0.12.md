# Implementation plan — NixOS 26.11 + electrs 0.12 migration

- **Status:** ready to execute (albyhub/electrs/i2pd fixes verified in throwaway worktrees and local builds)
- **Written:** 2026-12-14
- **Deadline:** **2026-12-31** — `nixos-26.05` EOL (`endoflife.date`); after that `release-26.05` stops receiving security backports.
- **Repo:** `/home/cody/Projects/Nix/nix-bitcoin` (`main`, remote `git@github.com:Coleej/nix-bitcoin.git`)
- **Target host:** `nixbit` (VM, `cody` is a nix trusted-user, closures pushed over ssh)

---

## 1. Context

1. `nix-bitcoin` is archived (2026-08-13) and pinned at its final release `v0.0.139`
   (`flake.nix:9`). Nothing it hardcodes will ever be fixed upstream.
2. `inputs.nixpkgs` is on `nixos-26.05`, currently pinned at `ac588ef1c914`
   (2026-11-08). **26.05 reaches end of life on 2026-12-31.** `release-26.11` and
   `nixos-26.11` both exist upstream (~cut start of Dec 2026); 26.11 is the supported path.
3. We currently carry a second input, `nixpkgs-unstable`, solely for `albyhub`, `lnd`
   and `rtl`. **26.11 carries all three** (`albyhub` 1.23.0, `lnd` 0.21.8-beta,
   `rtl` 0.15.17), so the unstable input can be deleted entirely — leaving one nixpkgs
   input and one nix-bitcoin input.
4. Bumping to 26.11 drags `electrs` from 0.11.0 to 0.12.1 (nix-bitcoin's `pinned.nix`
   inherits `electrs` from *our* nixpkgs, see §8). electrs 0.12 needs a different
   bitcoind config and a full mainnet reindex. That reindex is the long pole of this
   migration; the rest is config + a local build.

### What a partial update would buy (hedge if the migration slips)

Updating only the `nixpkgs` input while staying on 26.05 (`nix flake update nixpkgs`)
was **built successfully** against 26.05 HEAD `d80303f` (2026-12-11):

| Package | Locked 2026-11-08 | 26.05 HEAD 2026-12-11 |
|---|---|---|
| kernel | 6.18.62 | 6.18.67 |
| nginx | 1.30.6 | 1.30.9 |
| tor | 0.4.9.16 | 0.4.9.18 |
| openssh | 10.6p1 | 10.6p2 |

Everything else (lnd, rtl, albyhub) stays on the 2026-11-06 `nixpkgs-unstable` pin and
substitutes from cache. Do **not** update `nixpkgs-unstable` itself: its current HEAD
breaks albyhub (see §3.2). This partial update is optional if 26.11 ships before Dec 31.

---

## 2. Verified version deltas (26.11 vs locked state)

| Package | Running now | 26.11 (rev `ff8c166`, 2026-12-12) | Source after migration |
|---|---|---|---|
| kernel | 6.18.62 | 6.18.67 | nixpkgs |
| nginx | 1.30.6 | 1.30.9 | nixpkgs |
| tor | 0.4.9.16 | 0.4.9.18 | nixpkgs |
| openssh | 10.6p1 | 10.6p2 | nixpkgs |
| systemd | 260.5 | 262.2 | nixpkgs |
| tailscale | 1.104.5 | 1.106.3 | nixpkgs |
| mariadb | 11.4.13 | 11.4.13 (same) | nixpkgs |
| lnd | 0.21.6-beta | **0.21.8-beta** | nixpkgs (`services.lnd.package`) |
| rtl | 0.15.16 | **0.15.17** | nixpkgs (`ExecStart` override) |
| albyhub | 1.23.0 | **1.23.0** | nixpkgs (see §3.2 override) |
| electrs | 0.11.0 | **0.12.1** | nixpkgs (see §3.3) |
| bitcoind | 32.1 | 32.1 (same) | nixpkgs (via nix-bitcoin `pinned.nix`) |
| mempool | 3.2.1 | 3.2.1 (same) | nix-bitcoin's own derivation (not in nixpkgs) |

All 26.11 evaluations used `nixos-26.11` rev `ff8c1669a92f2e940794464130164ea73ed8c9a6`.

---

## 3. Blockers found and fixes (all verified)

### 3.1 `services.i2pd.proto.*` does not exist in 26.11 (hard eval failure)

26.11 rewrote the i2pd module around `services.i2pd.settings` (freeform) and removed
the old `proto.*` tree. nix-bitcoin v0.0.139 references it unconditionally, so
evaluation fails even though i2pd is unused on this node:

- `modules/netns-isolation.nix:113,116` — `services.i2pd.proto.sam.address` / `.port`
- `modules/bitcoind.nix:292,380` — `config.services.i2pd.proto.sam` and
  `services.i2pd = mkIf (cfg.i2p != false) { ... proto.sam.enable = true; }`

On this node `services.bitcoind.i2p = false` and `nix-bitcoin.netns-isolation.enable
= false`, so i2pd is disabled. The shim only needs to make the option paths resolve and
map them onto 26.11's `services.i2pd.settings` shape.

**Fix:** new file `i2pd-compat.nix`, imported in `flake.nix` before `configuration.nix`:

```nix
# Temporary compat shim: nix-bitcoin v0.0.139 references the pre-26.11 i2pd option
# tree (`services.i2pd.proto.*`) unconditionally, even though i2pd is unused here
# (services.bitcoind.i2p = false, netns-isolation disabled). nixpkgs 26.11 rewrote the
# i2pd module around `services.i2pd.settings`; re-expose the old paths as options and
# forward them, so the option-existence check passes.
{ lib, config, ... }:
{
  options.services.i2pd.proto.sam = {
    enable = lib.mkOption { type = lib.types.bool; default = false; };
    address = lib.mkOption { type = lib.types.str; default = "127.0.0.1"; };
    port = lib.mkOption { type = lib.types.port; default = 7656; };
  };

  config.services.i2pd.settings.sam = {
    enabled = lib.mkDefault config.services.i2pd.proto.sam.enable;
    inherit (config.services.i2pd.proto.sam) address port;
  };
}
```

Verified: 26.11 evaluates with this shim; no other option-existence errors.
The ini shape matches the old module (`[sam] enabled/address/port`).

### 3.2 albyhub 1.23.0 fails to build on 26.11 for three independent reasons

1. **Missing sqlite link for `bark-ffi-go-0.2.3`.** nixpkgs' "vendored copies of sqlite
   in Rust crates" cleanup (tracking issue #570940, closed 2026-12-10) removed implicit
   sqlite linkage and patched the affected packages (`bws`, `viddy`, `tabularis`,
   `raffi`, `starlark-rust`) — `bark-ffi-go` was missed. Failure: `ld: cannot find
   -lsqlite3` while linking `ark-lib`. Fix: add `sqlite` to `bark-ffi-go`'s
   `buildInputs`.
2. **Go 1.27.4 rejects Rust static archives with LTO sections in `#cgo LDFLAGS`.**
   Failure: `disallowed LTO section ".llvmbc" in #cgo LDFLAGS:
   .../libbark_ffi_go.a`. Upstream Go issue
   [golang/go#83126](https://github.com/golang/go/issues/83126) (1.27.4, FixPending); a
   Go change, not our patch.
3. **`http2.TrailerPrefix` undefined** in `google.golang.org/grpc/internal/transport`
   under Go 1.27.4 — another Go 1.27 API break (same ZHF batch that pinned Go 1.26 for
   other packages: `diun`, `terraform-providers`).

26.11 ships `go_1_26` (1.26.12) in addition to `go` 1.27.4, and `albyhub.override`
accepts both `buildGoModule` and `callPackage`. **Fix (verified: built
`/nix/store/yc64r26ma1b8rh97q3p5ns3rp29ncg54-albyhub-1.23.0`):**

```nix
albyhub = nixpkgs.legacyPackages.x86_64-linux.albyhub.override {
  buildGoModule = nixpkgs.legacyPackages.x86_64-linux.buildGoModule.override {
    go = nixpkgs.legacyPackages.x86_64-linux.go_1_26;
  };
  callPackage = path: args:
    let
      pkg = nixpkgs.legacyPackages.x86_64-linux.callPackage path args;
    in
      if builtins.match ".*bark-ffi-go.*" (toString path) != null
      then pkg.overrideAttrs (o: { buildInputs = (o.buildInputs or []) ++ [ nixpkgs.legacyPackages.x86_64-linux.sqlite ]; })
      else pkg;
};
```

(Eventually needs a nixpkgs fix: add `sqlite` to `bark-ffi-go`, and albyhub needs Go
1.26 or upstream grpc/bark bumps; when either lands the override can shrink.)

**Fallback** if the override regresses: keep `nixpkgs-unstable` pinned at rev
`4fe25e12eb9f` (2026-11-06) for albyhub only (its output substitutes from cache). Not
expected to be needed.

### 3.3 electrs 0.11.0 → 0.12.1 breaks nix-bitcoin's hardcoded unit

nix-bitcoin's `modules/electrs.nix` has no `package` option and hardcodes both the
binary and its CLI args. Verified against `electrs --help` on 0.12.1:

- `--daemon-p2p-addr` **no longer exists** (bindex replaced P2P block fetching) — the
  unit would exit at startup.
- 0.12 uses the bitcoind **REST** API: `rest=1` must be enabled on bitcoind
  (upgrading.md requires Bitcoin Core ≥ 31; we run 32.1).
- Index format changed (RocksDB / bindex) → **full mainnet reindex** (~980k blocks).
  Auto-reindex is the default (`--no-auto-reindex` disables it), **but an existing
  0.11 DB is not migrated**: 0.12 panics at startup with `Unsupported DB format
  (0 < 1) - please reindex!` (bindex db.rs:84). The old DB dirs
  (`/mnt/data/electrs/bitcoin` and `/mnt/data/electrs/electrs`) must be deleted
  by hand before 0.12 will start.
- `auth = "user:pass"` in `electrs.toml` is still supported, so nix-bitcoin's
  `ExecStartPre` (writes `electrs.toml` in `WorkingDirectory` = `dataDir`) keeps working.
- `--daemon-dir`, `--daemon-rpc-addr`, `--electrum-rpc-addr`, `--monitoring-addr`,
  `--db-dir`, `--log-filters`, `--network` all still exist in 0.12.1.

**Fixes:**

1. `services.bitcoind.extraConfig` add `rest=1`.
2. Override electrs' `ExecStart` (like the existing rtl override; `lib.mkForce` beats
   nix-bitcoin's `serviceConfig.ExecStart`), dropping `--daemon-p2p-addr`:

```nix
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
```

(Requires adding `config` to the inline module's argument list in `flake.nix`.)

---

## 4. Steps

> **Executed 2026-12-15 — see §9.** One finding not predicted in §3.3: electrs 0.12
> does **not** auto-reindex an existing 0.11 DB. It panics at startup with
> `Unsupported DB format (0 < 1) - please reindex!` (bindex db.rs:84), so both old
> DB directories had to be removed before it would start fresh.

### Phase 1 — repo edits (~1 h)

1. `flake.nix`
   - `inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";`
   - delete the `nixpkgs-unstable` input and its comment block.
   - in `outputs`, define `albyhub` with the §3.2 override; take `lnd` and `rtl`
     directly from `nixpkgs.legacyPackages.x86_64-linux`.
   - rename/remove `albyhubUnstable`/`lndUnstable`/`rtlUnstable` specialArgs to plain
     names (`albyhub`, `lnd`, `rtl`) and update comments (26.11 provides all three;
     albyhub needs the Go 1.26 + sqlite override until nixpkgs fixes it).
   - add `config` to the inline module's args (needed by the electrs override).
   - update the `nixpkgs` URL comment (26.05 → 26.11, EOL date, why not follow
     nix-bitcoin).
2. Add `i2pd-compat.nix` (§3.1) and import it in the `modules` list before
   `configuration.nix`.
3. `services.bitcoind.extraConfig`: add `rest=1` with a comment referencing electrs 0.12.
4. Add the electrs `ExecStart` override (§3.3).
5. Update `AGENTS.md` (and optionally
   `docs/dev/upgrade-plan-nix-bitcoin-archive.md`) per §8.
6. Format: `nix run nixpkgs#alejandra -- flake.nix configuration.nix i2pd-compat.nix`
   (never `hardware-configuration.nix`).
7. Lock: `nix flake update nixpkgs` (drops `nixpkgs-unstable` from `flake.lock`).
8. `git add i2pd-compat.nix` — **flakes only see git-tracked files.**

### Phase 2 — preflight build (local)

```bash
nix build --no-link --print-out-paths \
  .#nixosConfigurations.nixbit.config.system.build.toplevel
```

- First build compiles our overridden albyhub locally (~10 min: frontend yarn build +
  Go compile with `go_1_26`). The rest should substitute.
- Check versions (electrs and rtl have no `package` option; electrs comes from
  `nix-bitcoin.pkgs.electrs`, rtl via the `ExecStart` override):
  ```bash
  nix eval --impure --json --expr '
  let c = builtins.getFlake (toString ./.); cfg = c.nixosConfigurations.nixbit.config;
      get = x: x.version or "?";
  in { lnd = get cfg.services.lnd.package;
       electrs = get cfg.nix-bitcoin.pkgs.electrs;
       kernel = get cfg.system.build.kernel;
       systemd = get cfg.systemd.package;
       rtlExecStart = cfg.systemd.services.rtl.serviceConfig.ExecStart; }'
  ```

### Phase 3 — deploy (schedule the evening; reindex runs overnight)

One command builds locally, copies the closure to nixbit and activates it there
(see AGENTS.md "Remote deployment"):

```bash
nixos-rebuild switch --flake .#nixbit \
  --target-host cody@nixbit \
  --sudo
```

Why the flags and sudo work (AGENTS.md, commit `752d534`):

- `--target-host cody@nixbit` — `cody` is a nix trusted-user on nixbit, so the
  closure is copied without root, and activation runs on the target.
- `--sudo` — prefixes the remote activation with `sudo`.
  `security.sudo.wheelNeedsPassword = false` in `configuration.nix` supplies the
  passwordless sudo, matching hermes. That replaced the narrow sudoers allowlist:
  remote activation cannot be scoped to commands because nixos-rebuild-ng
  authorizes `/bin/sh -c '…'`, so any rule permitting that wrapper permits a root
  shell (AGENTS.md and `configuration.nix` explain the blast radius). `cody` is
  effectively root-equivalent on this node; do not widen it further.
- **Do not add `--build-host localhost`** — nixos-rebuild treats localhost as a
  remote build host and SSH fails (`Host key verification failed`).
- **The elevation flag depends on the flake's nixpkgs pin.** `--sudo` is the flag
  for the current 26.05 pin. After bumping to 26.11 the flake's own nixpkgs may
  expect `--elevate=sudo` (as nixos-unstable does — table in AGENTS.md), and
  nixos-rebuild re-execs itself to the flake's nixpkgs binary before parsing
  arguments. If the flag reads as "unrecognized" while `nixos-rebuild --help` lists
  it, use `--elevate=sudo` for that pin instead; `--use-remote-sudo` works on both
  with a deprecation warning.
- Optional pre-check: `nixos-rebuild dry-activate --flake .#nixbit --target-host
  cody@nixbit --sudo` (same flags; verify the flag on the 26.11 pin).
- Manual fallback (e.g. to inspect the store path, or copy without activating):
  ```bash
  Toplevel=$(nix build --no-link --print-out-paths \
    .#nixosConfigurations.nixbit.config.system.build.toplevel)
  nix copy --to ssh://cody@nixbit "$Toplevel"
  ssh -t cody@nixbit "sudo $Toplevel/bin/switch-to-configuration switch"
  ```

Before starting (optional): record the current index size and free space:

```bash
ssh cody@nixbit 'sudo du -sh /mnt/data/electrs; df -h /mnt/data'
```

Sequence:

1. Deploy with the one command above. electrs 0.12 starts and begins reindexing.
2. Reboot for systemd 262 + kernel 6.18.67:
   `ssh -t cody@nixbit 'sudo reboot'`
   electrs restarts and resumes indexing from the DB.
3. **After** the reboot, stop mempool to free ~2 GiB RAM for the reindex (mempool
   holds ~2 GiB RSS; the box has 7.9 GiB total with 1.8 GiB swap already in use):
   `ssh cody@nixbit 'sudo systemctl stop mempool'`
   Stopping it before the switch would be undone: the switch and the reboot start
   `wantedBy=multi-user.target` units (including mempool) again. Mempool briefly
   runs with the new config, which is fine.
4. Follow progress: `ssh cody@nixbit 'sudo journalctl -u electrs -f'` —
   `bindex::chain` lines every 1000 blocks.
5. If something other than electrs looks wrong immediately after the reboot,
   decide within the evening whether to roll back (§6) before leaving the reindex
   to run.

### Phase 4 — verify (next morning)

- [ ] `systemctl --failed` empty (`sudo agentsystemctl is-failed --all` / `--failed`)
- [ ] `nixos-version` shows 26.11; `uname -r` = 6.18.67
- [ ] `electrs` active and at chain tip (journal shows height ≈ `bitcoin-cli
      getblockcount`)
- [ ] `mempool` started again (`sudo agentsystemctl start mempool`); web UI on :8080
      loads a block/address/tx; `/api/v1/blocks/tip/height` matches bitcoind tip
- [ ] `lnd` active, `lncli getinfo` reports synced
- [ ] `albyhub` active and UI reachable on :8082 (uses the locally-built override binary)
- [ ] `rtl` active on :3000 (26.11 rtl via ExecStart override)
- [ ] `/mnt/data/electrs` contains only the new DB (`sudo du -sh /mnt/data/electrs`); if
      the old 0.11 index is still present (e.g. a leftover `mainnet/` dir), remove it
      with `sudo rm -rf`, then re-check `df -h /mnt/data`
- [ ] `df -h /mnt/bitcoind-chain` (at 97% / ~36 GiB free — separate follow-up: prune or
      grow the volume)
- [ ] `journalctl -p err -b` clean

### Cleanup

- Remove throwaway worktrees: `git worktree remove /tmp/opencode/nixbit-t1` and
  `/tmp/opencode/nixbit-upg`.
- Commit the plan/log and the code changes.

---

## 5. Time and disk budget

**Active work:** ~1 h config + ~15 min local build + deploy/reboot, plus verification next
morning. Total ~half a day of hands-on time.

**Reindex window:** upstream measured 0.12 first sync at ~2 h on 6 cores / 32 GiB RAM /
NVMe for 802 GiB blocks, and ~18 h on 8 cores @ 2 GHz / 2 GiB RAM / SSD. nixbit is 8 vCPU
QEMU, 7.9 GiB RAM (virtual disks report rotational) → estimate **6–18 h**, budget a day.
Mempool's address/tx views are degraded for the whole window; on-chain/Lightning
balances (LND, RTL, Alby) are unaffected. Note electrs 0.12's `Tracker::status()` no
longer reports "index not ready" cleanly, so mempool may briefly look synced while
indexing — ignore that. Known upstream issue to watch:
[electrs#1343 "reindex/sync is extremely slow with 0.12.0"](https://github.com/romanz/electrs/issues/1343)
still open.

**Disk (`/mnt/data`, 295 GiB total):**

| Item | Size |
|---|---|
| chain on disk (`size_on_disk`) | 839 GiB (900.97 GB), height 980,225 |
| electrs 0.12 final DB (~7% of blocks) | **~59 GiB** |
| electrs 0.12 peak before compaction (~14%) | **~118 GiB** |
| current `/mnt/data` used | 111 GiB (of which ~0.5 GiB is non-electrs: mysql 151M, albyhub 13M, lnd 1.5M, snapshots 250M; backups root-owned) |
| implied current 0.11 index | ~110 GiB (`sudo du -sh /mnt/data/electrs` to confirm) |
| `/mnt/data` free today | 170 GiB |

- After reindex + compaction (old index gone): **~60–65 GiB used, ~230 GiB free** —
  0.12's index is smaller than 0.11's, so ~50 GiB is reclaimed.
- Peak during reindex: if the old index is removed before the new DB grows, ~118 GiB
  used (~177 GiB free). If old and new coexist: 111 + 118 ≈ 229 GiB used (~66 GiB free)
  — still fits; delete the old index as soon as reindex finishes.
- Upstream requires ≥120 GiB free for mainnet reindex; 170 GiB meets it.

---

## 6. Rollback

- The previous generation stays bootable/selectable; `nixos-rebuild switch --rollback`
  is reachable via the passwordless `nixos-rebuild` sudo grant.
- **Rollback asymmetry:** once 0.12 has replaced/reindexed the DB, going back to 0.11
  forces another full reindex. If something unrelated (albyhub, lnd, nginx, mempool)
  looks wrong after reboot, decide within the evening and roll back *before* leaving the
  reindex to run.
- Keep the 26.05 closure path until 26.11 is verified for a day or two.

---

## 7. Open risks

- **albyhub override**: verified to build, startup test not run end-to-end on nixbit.
  Fallback = pinned `nixpkgs-unstable` 2026-11-06 for albyhub only.
- **systemd 262 runtime changes** are invisible at eval time; the post-reboot
  `systemctl --failed` check covers it. Kernel is same series (6.18.62 → 6.18.67).
- **nix-bitcoin + 26.11**: only option-existence and build were tested; runtime paths
  (secrets, onion services, backups, nginx snippets) are exercised in Phase 4.
- **i2pd shim**: only option resolution matters since i2pd is disabled; if i2p is ever
  enabled, re-check the ini mapping against the new module.

---

## 8. Documentation corrections (found while investigating)

These are wrong today and should be fixed in the same change:

1. **`AGENTS.md` "mempool … no `package` option"** — wrong: `services.mempool.package`
   exists (`modules/mempool.nix:134`). It just doesn't help: mempool is not packaged in
   nixpkgs at all (nix-bitcoin builds it from source in `pkgs/mempool/`).
2. **`AGENTS.md` / `docs/dev/upgrade-plan-nix-bitcoin-archive.md` §8: electrs "frozen by
   nix-bitcoin"** — wrong: nix-bitcoin's `pkgs/pinned.nix` inherits `bitcoin`, `bitcoind`,
   `electrs`, `clightning`, `elementsd` from **our** pkgs. Only `lnd`, `fulcrum`,
   `clboss`, `lightning-loop`, `bitcoind-knots` come from nix-bitcoin's frozen
   `pkgsUnstable`. electrs was frozen by our branch choice, and 26.11 unfreezes it.
3. **`flake.nix` comment lines 14–16** ("nix-bitcoin's overlay still pins them") — same
   imprecision as (2).
4. **`docs/dev/upgrade-plan-nix-bitcoin-archive.md` §10 Q4** ("track unreleased nixpkgs
   master for albyhub/tailscale, or wait for nixos-26.11?") — resolved: 26.11 exists;
   move to it, with the albyhub override for Go 1.26/sqlite.
5. **Version table in `AGENTS.md`** — update after the migration: lnd 0.21.8-beta, rtl
   0.15.17, electrs 0.12.1, albyhub 1.23.0, no `nixpkgs-unstable` input.
6. **Record the 26.05 EOL / 26.11 release date** in `AGENTS.md` so the next agent sees
   the branch bump cadence.
7. **Document the workarounds** in `AGENTS.md`: `i2pd-compat.nix` shim; albyhub
   `override` (Go 1.26 + `sqlite` on `bark-ffi-go`) until nixpkgs fixes it; electrs
   `ExecStart` override + `rest=1`; the rtl `ExecStart` `mkForce` (prefer
   `overrideConfig` if nix-bitcoin's unit supports it, otherwise keep `mkForce`).

---

## 9. Execution log

Executed 2026-12-15 (started ~08:15 CST).

- [x] Phase 1 — repo edits + lock update. Lock updated to `nixos-26.11` rev
      `58ac2f0e900fb9d4929b18f4e4c5864aeabeb978` (2026-12-14); `nixpkgs-unstable`
      removed. Verified versions: lnd 0.21.8-beta, electrs 0.12.1, rtl 0.15.17,
      kernel 6.18.67, systemd 262.2.
- [x] Phase 2 — local toplevel build
      `/nix/store/lihb90m451av6847a8w22f1xdqvj912m-nixos-system-nixbit-26.11.20261214.58ac2f0`
      (built albyhub override + mempool locally; other drvs substituted).
- [x] Phase 3 — pushed + deployed + rebooted. First `switch` activated but
      `electrs.service` exited 101: `Unsupported DB format (0 < 1) - please
      reindex!`. Stopped electrs and removed **both** old DB dirs:
      `/mnt/data/electrs/electrs` (35G) and `/mnt/data/electrs/bitcoin` (62G);
      `/mnt/data` dropped to 15G used / 266G free. Rebooted into 26.11
      (kernel 6.18.67); all services active, electrs started fresh indexing.
      Stopped `mempool` after reboot to free RAM (~7.0Gi available), left
      stopped for the reindex.
- [x] Phase 4 — verification completed 2026-12-16 morning (reindex finished
      overnight; electrs at 980424 = bitcoind tip)
  - [x] `nixos-version` 26.11.20261214.58ac2f0 (Zokor), `uname -r` 6.18.67
  - [x] `systemctl --failed` empty; bitcoind/lnd/electrs/mempool/rtl/albyhub/mysql/tor/nginx active
  - [x] electrs at chain tip (980424)
  - [x] mempool restarted post-reindex; frontend :8080 200; API catching up
  - [x] lnd synced (`lncli getinfo`: synced_to_chain/graph true, height 980424)
  - [x] albyhub HTTP 200 on :8082; rtl 302 on :3000
  - [x] `/mnt/data` 74G used / 208G free (new electrs DB only); `/mnt/bitcoind-chain`
        grown on pve 2026-12-16 from 1T to 1.3T (zvol `shelf/nixbit/vm-104-disk-0`
        +300G, `resize2fs` online): 922G used / 318G free (75%)
  - [x] `journalctl -p err -b` clean (only pre-existing dbus duplicate-name noise)
- [x] Docs/AGENTS corrections
- [x] Commit
- [x] Worktree cleanup (none present in `git worktree list`)

| When | What | Result |
|---|---|---|
| 2026-12-15 08:15 CST | Phase 1 edits + `nix flake update nixpkgs` | lock 26.11 rev 58ac2f0e, unstable removed |
| 2026-12-15 08:55 CST | `nix build` toplevel | success (albyhub compiled locally) |
| 2026-12-15 09:19 CST | `nixos-rebuild switch --target-host cody@nixbit --sudo` | activated 26.11, all units started except electrs (exit 101 DB format) |
| 2026-12-15 09:21 CST | removed old DB dirs, rebooted, stopped mempool | 26.11 + 6.18.67 up; electrs reindexing from 0 |
| 2026-12-16 08:20 CST | reindex complete, mempool started, Phase 4 checks | all green; lnd synced, albyhub/rtl reachable |
| 2026-12-16 08:40 CST | pve `qm disk resize 104 scsi1 +300G` + `resize2fs /dev/sdc` | `/mnt/bitcoind-chain` 1.3T, 318G free (75%) |
