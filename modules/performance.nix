{ config, lib, ... }:
with lib;
let
  cfg = config.devHost.performance;
  cores = cfg.isolatedCores;
in
{
  # What each one costs is in options.nix. The mount option of relaxedNixDisk is
  # with the disk, in storage.nix.
  assertions = [
    {
      assertion = cfg.relaxedNixDisk -> config.devHost.nixDiskDevice != null;
      message = "devHost.performance.relaxedNixDisk needs devHost.nixDiskDevice: without it /nix is on the system's own disk.";
    }
  ];

  boot.kernelParams =
    optional cfg.mitigationsOff "mitigations=off"
    ++ optional cfg.iommuPassthrough "iommu=pt"
    ++ optional cfg.watchdogsOff "nowatchdog"
    ++ optional (cfg.preemption != null) "preempt=${cfg.preemption}"
    ++ optional cfg.trustTsc "tsc=reliable"
    ++ optionals (cfg.maxIdleState != null) [
      "processor.max_cstate=${toString cfg.maxIdleState}"
      "intel_idle.max_cstate=${toString cfg.maxIdleState}"
    ]
    ++ optionals (cores != null) [
      "isolcpus=managed_irq,domain,${cores}"
      "nohz_full=${cores}"
      "rcu_nocbs=${cores}"
    ];

  # Above boot.nix's mkDefault, below a host's own value.
  boot.kernel.sysctl = mkIf cfg.lateWriteback (
    mapAttrs (_: mkOverride 900) {
      "vm.dirty_expire_centisecs" = 30000;
      "vm.dirty_background_ratio" = 20;
      "vm.dirty_ratio" = 40;
    }
  );

  nix.settings = mkIf cfg.relaxedNixDisk { fsync-metadata = false; };
}
