# devHost.performance: a machine with the toggles on boots with them in effect, and one
# without has none of them. What the kernel makes of each is read back, since it ignores a
# parameter it does not know. The disk's toggle is checked by evaluation (flake.nix,
# performance-eval): a test VM has no disk of its own for /nix.
{ ... }:
let
  common =
    { pkgs, ... }:
    {
      imports = [
        ../modules/options.nix
        ../modules/performance.nix
      ];
      boot.kernelPackages = pkgs.linuxPackages_latest;
      virtualisation.cores = 2;
      # The kernel also holds each service to its share of the vm.dirty_* limits, and
      # with the default 1 GB that is less than the file lateWriteback is tested with.
      virtualisation.memorySize = 3072;
    };
in
{
  name = "performance";

  nodes.plain = common;
  nodes.fast = {
    imports = [ common ];
    devHost.performance = {
      mitigationsOff = true;
      iommuPassthrough = true;
      watchdogsOff = true;
      preemption = "full";
      trustTsc = true;
      maxIdleState = 1;
      isolatedCores = "1";
      lateWriteback = true;
    };
  };

  testScript = ''
    start_all()
    names = [
        "mitigations=", "iommu=", "nowatchdog", "preempt=", "tsc=", "processor.max_cstate=",
        "intel_idle.max_cstate=", "isolcpus=", "nohz_full=", "rcu_nocbs=",
    ]
    for machine in [plain, fast]:
        machine.wait_for_unit("multi-user.target")
    words = {m.name: m.succeed("cat /proc/cmdline").split() for m in [plain, fast]}

    def preemption(machine):
        # The one in effect is in brackets.
        said = machine.succeed("cat /sys/kernel/debug/sched/preempt")
        print(machine.name, said)
        return said.split("(")[1].split(")")[0]

    with subtest("off: none of them"):
        for name in names:
            assert not [w for w in words["plain"] if w.startswith(name)], (name, words["plain"])
        assert preemption(plain) == "lazy"
        assert plain.succeed("cat /sys/devices/system/cpu/isolated").strip() == ""

    with subtest("lateWriteback: a file deleted after 45 seconds never gets to the disk"):
        def dirty(machine):
            return int(machine.succeed("awk '/^Dirty:/ {print $2}' /proc/meminfo"))

        def written(machine):
            """MB written to the disk since the boot."""
            return int(machine.succeed("awk '$3 == \"vda\" {print $10 * 512 / 1000000}' /proc/diskstats | cut -d. -f1"))

        before = {}
        for machine in [plain, fast]:
            machine.succeed("sync")
            before[machine.name] = written(machine)
            machine.succeed("head -c 30M /dev/urandom > /var/tmp/file")
            assert dirty(machine) > 25000, (machine.name, dirty(machine))
        plain.succeed("sleep 45")
        kept = {m.name: dirty(m) for m in [plain, fast]}
        assert kept["plain"] < 5000 and kept["fast"] > 25000, kept
        for machine in [plain, fast]:
            machine.succeed("rm /var/tmp/file; sync")
        wrote = {m.name: written(m) - before[m.name] for m in [plain, fast]}
        print("MB written:", wrote)
        assert wrote["plain"] >= 30 and wrote["fast"] < 15, wrote

    with subtest("on: each is there and does something"):
        for name in names:
            assert [w for w in words["fast"] if w.startswith(name)], (name, words["fast"])
        assert preemption(fast) == "full"
        assert fast.succeed("cat /sys/devices/system/cpu/isolated").strip() == "1"
        assert fast.succeed("cat /sys/devices/system/cpu/nohz_full").strip() == "1"
        assert fast.succeed("cat /proc/sys/kernel/watchdog").strip() == "0"
        flaws = "grep -h . /sys/devices/system/cpu/vulnerabilities/*"
        print(plain.succeed(flaws), fast.succeed(flaws))
        assert "Mitigation: usercopy" in plain.succeed(flaws)
        assert "Mitigation: usercopy" not in fast.succeed(flaws)
        unknown = fast.succeed("dmesg | grep -i 'unknown kernel command line' || true")
        assert not [n for n in names if n in unknown], unknown
  '';
}
