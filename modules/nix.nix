{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.devHost;

in
{
  # ── Determinate Nix ─────────────────────────────────────────
  # nixos-common imports Determinate's NixOS module, which does the
  # switch: nix.package becomes Determinate Nix, nix-daemon runs under
  # determinate-nixd, and the nix.conf NixOS generates from everything below
  # moves to /etc/nix/nix.custom.conf, which determinate-nixd's own nix.conf
  # includes. So this section is still plain nix.settings, with two things
  # worth knowing:
  #
  #  - determinate-nixd writes its extra-substituters, extra-trusted-public-keys
  #    and extra-experimental-features *after* that include, so the
  #    `substituters`, `trusted-public-keys` and `experimental-features` below
  #    add to what Determinate configures rather than replacing it. Checked in
  #    a VM against the real daemon: the effective substituters end with
  #    install.determinate.systems, which is also why upgrading Determinate
  #    Nix itself needs no cache configured here. determinate-nixd enables
  #    nix-command and flakes on its own; they stay in the list because it
  #    costs nothing and the list then reads the same on any Nix.
  #
  #  - everything on this machine that runs `nix` for itself uses
  #    config.nix.package rather than pkgs.nix, so the upgrade script and the
  #    timers evaluate with the Nix the daemon is running. pkgs.nix is
  #    nixpkgs' Nix, and would quietly keep the machine half on the old one.
  #
  # `nixosCommon.nix.determinate.enable = false` backs this out; nix.package then falls back to
  # pkgs.nix and nothing else here changes.

  # ── Resource guards ─────────────────────────────────────────
  # The failure this aims at is not "the machine ran out of memory". It is
  # the one where a large build drives the kernel to evict file-backed pages
  # — everybody's executables and the store itself — and then fault them
  # straight back in. The kernel counts that memory as reclaimable, so the
  # OOM killer never has grounds to fire and the machine simply thrashes.
  # Free memory and swap both read healthy right through it, which is why a
  # free-memory watchdog like earlyoom cannot see it and is not used here.
  #
  # The shape is the reverse of what a workstation wants. There, the build is
  # the intruder and gets throttled hard so the desktop stays responsive.
  # Here the build is the machine's job, so most of the effort goes into
  # protecting the things that must survive it — above all the SSH session
  # you would need in order to intervene.
  #
  # Each guard is attached by its own dotted path rather than through one
  # `systemd.services = { ... }` block, because this file also sets
  # nix-optimise above and system-upgrade below; a bare attrset here would be
  # a duplicate-attribute error at the language level, before the module
  # system ever gets a chance to merge them.

  # MemoryLow, not MemoryMin. MemoryLow marks this cgroup's pages as the ones
  # reclaim should take last; under real pressure the kernel will still dip
  # into it rather than OOM elsewhere. MemoryMin is a hard floor, which turns
  # a squeeze here into a kill somewhere else — and the somewhere else on
  # this box is a container someone is relying on.
  systemd.services.sshd.serviceConfig = mkIf cfg.features.buildGuards {
    MemoryLow = mkDefault "128M";
  };

  # Containers get the same protection as sshd, for the same reason: a build
  # should not be able to evict the workloads the machine is hosting.
  #
  # machine.slice is where podman puts *rootful* containers — the ones
  # oci-containers and quadlets produce. Rootless containers started by a
  # logged-in user live under user.slice instead and are not covered by this;
  # protecting user.slice wholesale would also protect whatever else that
  # user is running, which on a dev box could be the build itself.
  systemd.slices = mkIf (cfg.features.buildGuards && cfg.features.containers) {
    machine.sliceConfig.MemoryLow = mkDefault "256M";
  };

  # No TMPDIR override for nix-daemon. The sibling desktop module moves build
  # scratch to /var/tmp because it puts /tmp on a tmpfs and then has to undo
  # the consequence — tmpfs pages are charged to the allocating cgroup, so
  # build scratch counts against the memory ceiling and gets pushed into the
  # zswap pool. boot.tmp.useTmpfs is left false here, so /tmp is already on
  # the btrfs root and there is nothing to fix. Do not switch it on.

  # ── nixpkgs ─────────────────────────────────────────────────
  nixpkgs.config = {
    allowUnfree = mkDefault true;
    allowUnfreePredicate = _: true;
  };
}
