# Temporary compat shim: nix-bitcoin v0.0.139 references the pre-26.11 i2pd option
# tree (`services.i2pd.proto.*`) unconditionally, even though i2pd is unused here
# (services.bitcoind.i2p = false, netns-isolation disabled). nixpkgs 26.11 rewrote the
# i2pd module around `services.i2pd.settings`; re-expose the old paths as options and
# forward them, so the option-existence check passes.
{
  lib,
  config,
  ...
}: {
  options.services.i2pd.proto.sam = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };
    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 7656;
    };
  };

  config.services.i2pd.settings.sam = {
    enabled = lib.mkDefault config.services.i2pd.proto.sam.enable;
    inherit (config.services.i2pd.proto.sam) address port;
  };
}
