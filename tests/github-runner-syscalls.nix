# The runners' system call filter. nixpkgs' runner unit denies capset, and Chromium's renderer
# calls it: the kernel killed the renderer with SIGSYS and every browser test failed with "Target
# crashed". The module lifts that one deny and keeps the rest. No runner is started (registering
# needs github.com); only the unit is inspected.
#
# What it checks:
#   - capset may be called by the runners;
#   - the other entries of nixpkgs' deny list are still there.
{ ... }:
{
  name = "github-runner-syscalls";

  nodes.machine =
    { lib, ... }:
    {
      imports = [ ../modules/github-repo-runners.nix ];

      services.githubRepoRunners = {
        enable = true;
        owner = "Avunu";
        tokenFile = "/etc/fake-runner-token";
        runners.bench.repo = "bench";
        dockerSocket = false;
      };
      systemd.services.github-runner-bench.wantedBy = lib.mkForce [ ];
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    with subtest("capset is allowed, so Chromium's renderer can start"):
        filt = machine.succeed("systemctl show -p SystemCallFilter --value github-runner-bench.service")
        assert "capset" not in filt, filt

    # systemctl expands the groups (@clock, @module, @mount, @reboot) into their system calls.
    with subtest("the rest of the deny list stays"):
        for entry in ["clock_settime", "create_module", "pivot_root", "kexec_load", "setdomainname", "sethostname"]:
            assert entry in filt, (entry, filt)
  '';
}
