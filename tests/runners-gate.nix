# pkgs/runners-gate.nix, the gate `system-upgrade` runs its switch under. The runners' jobs are stood in
# for by transient units whose process is named Runner.Worker, and their marks by files in the jobs
# directory, as the runners' hooks write them.
#
# What it checks:
#   - with no jobs directory (no runners) the command runs at once;
#   - with no job running it runs at once;
#   - a job marked as running, with no drain time, is not waited for: the command is not run, exit 1;
#   - a Runner.Worker with no mark (it is waiting in its started hook) does not hold the gate;
#   - a job that finishes while the gate waits is waited for, and then the command runs;
#   - while the command runs the lock is held, so a job starting now waits in its hook.
{ ... }:
{
  name = "runners-gate";

  nodes.machine =
    { pkgs, ... }:
    {
      environment.systemPackages = [
        (import ../pkgs/runners-gate.nix { inherit pkgs; })
        pkgs.procps
      ];
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    gate = "github-runners-gate --lock /run/gate/lock --jobs /run/gate/jobs"

    def worker(unit):
        # A transient unit gets a minimal PATH, so the system's binaries are named in it. The process is
        # a bash loop renamed with exec -a: coreutils' sleep is a multicall binary and would not run
        # under a name that is not one of its programs.
        machine.succeed(
            f"systemd-run --unit={unit} --collect --setenv=PATH=/run/current-system/sw/bin bash -c 'exec -a \"Runner.Worker {unit}\" bash -c \"while :; do sleep 1; done\"'"
        )
        # systemd-run returns before the process exists, and a gate that sees no worker drops the marks.
        machine.wait_until_succeeds(f"pgrep -f 'Runner[.]Worker {unit}'", timeout=60)

    machine.succeed("install -d /run/gate/jobs")

    with subtest("no jobs directory: no runners, so the command runs at once"):
        machine.succeed("github-runners-gate --jobs /nonexistent -- touch /tmp/ran-none")
        machine.succeed("test -e /tmp/ran-none")

    with subtest("no job running: the command runs at once"):
        machine.succeed(f"{gate} --idle-wait 0 --drain-wait 0 -- touch /tmp/ran-idle")
        machine.succeed("test -e /tmp/ran-idle")

    with subtest("a job marked as running is not waited for when there is no drain time"):
        worker("fake-job-1")
        machine.succeed("touch /run/gate/jobs/job-1")
        status, out = machine.execute(f"{gate} --idle-wait 0 --drain-wait 0 -- touch /tmp/ran-busy")
        assert status == 1, (status, out)
        machine.fail("test -e /tmp/ran-busy")
        machine.succeed("systemctl stop fake-job-1")
        machine.succeed("rm -f /run/gate/jobs/job-1")

    with subtest("a Runner.Worker without a mark is waiting in its hook, and holds nothing"):
        worker("fake-hook-1")
        machine.succeed(f"{gate} --idle-wait 0 --drain-wait 0 -- touch /tmp/ran-hook")
        machine.succeed("test -e /tmp/ran-hook")
        machine.succeed("systemctl stop fake-hook-1")

    with subtest("a job that finishes while the gate waits is waited for"):
        worker("fake-job-2")
        machine.succeed("touch /run/gate/jobs/job-2")
        machine.succeed(f"systemd-run --unit=gate-waiting --collect {gate} --idle-wait 2 --drain-wait 2 -- touch /tmp/ran-waited")
        machine.sleep(10)
        machine.fail("test -e /tmp/ran-waited")
        machine.succeed("rm -f /run/gate/jobs/job-2 && systemctl stop fake-job-2")
        machine.wait_until_succeeds("test -e /tmp/ran-waited", timeout=180)

    with subtest("while the command runs, the lock is held and a new job waits in its hook"):
        machine.succeed(
            f"systemd-run --unit=gate-holding --collect --setenv=PATH=/run/current-system/sw/bin {gate} --idle-wait 0 --drain-wait 0 -- sh -c 'touch /tmp/started-holding; sleep 40; touch /tmp/ran-holding'"
        )
        machine.wait_until_succeeds("test -e /tmp/started-holding", timeout=60)
        machine.fail("flock -s -n /run/gate/lock true")
        machine.wait_until_succeeds("test -e /tmp/ran-holding", timeout=120)
  '';
}
