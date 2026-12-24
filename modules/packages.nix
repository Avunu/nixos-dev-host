{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.devHost;

in
{
  environment.systemPackages =
    (with pkgs; [
      corepack_22
      nixpkgs-fmt
      service-wrapper
    ])
    ++ cfg.extraPackages;

  # environment.defaultPackages is deliberately left alone. It is perl, rsync
  # and strace here, and the sibling module's instinct to empty it does not
  # transfer: rsync and strace are things you reach for on a development host,
  # and the saving is small against the annoyance of finding them missing at
  # the moment you need them.

  programs = {
    git = {
      enable = true;
      config.safe.directory = [
        "/etc/nixos"
        "/home/${cfg.username}/"
      ];
    };

  };
}
