# What this host takes from nixos-common, and how it differs from the defaults there.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.devHost;
in
{
  nixosCommon = {
    # btop on tty1; see features.consoleMonitor.
    console.monitor = cfg.features.consoleMonitor;
    devTools = {
      enable = true;
      ccache = true;
      containers = true;
      node.package = pkgs.nodejs_24;
    };
    mdns = {
      enable = cfg.features.networkDiscovery;
      # local/deploy.sh reaches this machine as <hostname>.local.
      publish = true;
    };
    nix = {
      enable = true;
      keepBuildInputs = true;
      # Building is what this machine is for: leave room for sshd and the containers, no more.
      memoryHigh = lib.mkIf cfg.features.buildGuards "70%";
      pinNixpkgs = "github";
      nixpkgsRev = inputs.nixpkgs.rev or null;
      # Everyone in wheel is an administrator here already.
      trustedUsers = [
        cfg.username
        "@wheel"
      ];
    };
    upgrade = {
      enable = true;
      automatic = cfg.features.autoUpgrade;
      flake = cfg.upgradeFlake;
      # A switch restarts the runner units it changes, and kills their jobs.
      switchWrapper = [
        "${import ../pkgs/runners-gate.nix { inherit pkgs; }}/bin/github-runners-gate"
        "--"
      ];
    };
    # Cores are what this machine has plenty of, so the better ratio wins over lz4's speed.
    zswap.enable = cfg.swapSizeGiB > 0;
  };
}
