# How long a garbage collection holds the runners' jobs back. That it waits for them is
# github-runner-gc's to check. As there, no runner is started: the test runs a runner's real
# hooks in the unit's sandbox.
#
# What it checks:
#   - jobs start again when the paths are deleted, while the pass over the hard links still
#     runs, and the store takes new paths meanwhile;
#   - it stops after `maxHold`, with the links' pass done all the same;
#   - it stops once `maxFreed` is free;
#   - the calendar starts nothing.
{ inputs }:
{ pkgs, ... }:
let
  gate = "/run/github-runners-gc";
  # Files in the store's link directory that no store path has any more.
  fill = pkgs.writers.writePython3Bin "fill-links" { } ''
    import os
    import subprocess
    import sys

    # It is mounted read-only, and Nix remounts it for itself in the same way.
    subprocess.run(["mount", "-o", "remount,rw,bind", "/nix/store"], check=True)
    os.makedirs("/nix/store/.links", exist_ok=True)
    os.chdir("/nix/store/.links")
    for i in range(int(sys.argv[1])):
        os.close(os.open(f"unused-{i}", os.O_CREAT | os.O_WRONLY, 0o444))
  '';
in
{
  name = "github-runner-gc-hold";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        inputs.nixos-common.inputs.determinate.nixosModules.default
        ../modules/github-repo-runners.nix
      ];

      services.githubRepoRunners = {
        enable = true;
        owner = "Avunu";
        tokenFile = "/etc/fake-runner-token";
        runners.bench.repo = "bench";
        dockerSocket = false;
        gc.maxFreed = 1;
      };
      systemd.services.github-runner-bench.wantedBy = lib.mkForce [ ];
      environment.systemPackages = [ fill ];

      # Room for the files: in memory there are too few inodes.
      virtualisation.writableStoreUseTmpfs = false;
      virtualisation.diskSize = 10240;
    };

  testScript = ''
    import re

    machine.wait_for_unit("multi-user.target")

    env = machine.succeed("systemctl show -p Environment github-runner-bench.service")
    started = re.findall(r"ACTIONS_RUNNER_HOOK_JOB_STARTED=(\S+)", env)[0]
    completed = re.findall(r"ACTIONS_RUNNER_HOOK_JOB_COMPLETED=(\S+)", env)[0]

    def hook(path):
        """As the runner runs a hook: bash -e, as its user, in its sandbox."""
        return (
            "systemd-run --wait --pipe --collect -p User=github-runner"
            " -p ProtectSystem=strict -p ReadWritePaths=${gate}"
            f" /run/current-system/sw/bin/bash -e {path}"
        )

    def garbage(name):
        """A path nothing refers to."""
        return machine.succeed(
            f"echo {name} > /tmp/{name} && nix-store --add /tmp/{name} && rm /tmp/{name}"
        ).strip()

    def gc_state():
        return machine.succeed("systemctl show -p ActiveState --value nix-gc.service").strip()

    def links(count):
        """Files in the store's link directory that no store path has any more."""
        machine.succeed(f"unshare -m fill-links {count}")

    def links_left():
        return int(machine.succeed("find /nix/store/.links -name 'unused-*' | wc -l"))

    # What the image came with and nothing uses is more than maxFreed.
    machine.succeed("nix-store --gc")

    with subtest("the links are gone through with jobs running"):
        path = garbage("links")
        links(400000)
        machine.succeed("systemctl start --no-block nix-gc.service")
        machine.wait_until_succeeds(f"! nix-store --check-validity {path}", timeout=60)
        # All of it while the pass runs: a job starts, and adds to the store.
        machine.succeed(
            "for _ in $(seq 200); do flock -n -s ${gate}/lock true && break; sleep 0.05; done; flock -n -s ${gate}/lock true"
        )
        machine.succeed(hook(started))
        path = garbage("meanwhile")
        assert gc_state() == "activating", gc_state()
        assert links_left() > 0
        machine.succeed(hook(completed))
        machine.wait_until_succeeds("systemctl show -p ActiveState --value nix-gc.service | grep -qx inactive", timeout=120)
        assert links_left() == 0
        machine.succeed(f"nix-store --check-validity {path}")
        said = machine.succeed("journalctl -u nix-gc.service -b -o cat --no-pager")
        assert "store paths deleted. Jobs may start again." in said, said
        assert "deleting '/nix/store" not in said, said

    with subtest("it stops after maxHold, and still goes through the links"):
        path = garbage("held")
        links(1000)
        machine.succeed("systemctl set-environment GC_MAX_HOLD_SECONDS=0")
        machine.succeed("systemctl start nix-gc.service")
        machine.succeed("systemctl unset-environment GC_MAX_HOLD_SECONDS")
        machine.succeed("journalctl -u nix-gc.service -b --no-pager | grep -q 'The next collection goes on from here'")
        machine.succeed("flock -n -s ${gate}/lock true")
        assert links_left() == 0
        machine.succeed("systemctl start nix-gc.service")
        machine.fail(f"nix-store --check-validity {path}")

    with subtest("it stops once maxFreed is free"):
        machine.succeed("mkdir /tmp/big && for i in 1 2 3; do head -c 700M /dev/zero > /tmp/big/$i; nix-store --add /tmp/big/$i; rm /tmp/big/$i; done > /tmp/paths")
        machine.succeed("systemctl start nix-gc.service")
        left = machine.succeed("for p in $(cat /tmp/paths); do nix-store --check-validity $p 2>/dev/null && echo $p; done; true").split()
        assert len(left) == 1, left
        machine.succeed("systemctl start nix-gc.service")

    with subtest("the calendar starts nothing"):
        machine.fail("systemctl list-timers --all | grep nix-gc")
  '';
}
