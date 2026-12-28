# `stopLeftovers`: the processes that finished jobs left running in a runner's unit. No runner is
# started (registering needs github.com): the unit's process is a stand-in that starts what it is
# told to, as the listener starts a job's worker, and the worker is one named Runner.Worker.
#
# What it checks:
#   - with no job running, an old process in the unit is stopped, and the listener is not;
#   - one that ignores SIGTERM is killed;
#   - a process younger than a minute is left alone;
#   - with a job running, what is older than its worker is stopped, and the job is not;
#   - a process outside the runners' units is left alone.
{ ... }:
{
  name = "github-runner-leftovers";

  nodes.machine =
    { lib, pkgs, ... }:
    let
      # Runs each line written to the pipe in the background, in the unit's cgroup.
      listener = pkgs.writeShellScript "fake-listener" ''
        [ -p /run/fake/pipe ] || ${pkgs.coreutils}/bin/mkfifo /run/fake/pipe
        while :; do
          while read -r line; do eval "$line" & done </run/fake/pipe
        done
      '';
      # Named by its file, as /proc/<pid>/comm has it.
      program =
        name:
        pkgs.runCommandCC name { } ''
          mkdir -p $out/bin
          echo '#include <unistd.h>
          #include <signal.h>
          int main(int c, char **v) { if (c > 1) signal(SIGTERM, SIG_IGN); for (;;) pause(); }' > p.c
          $CC -o "$out/bin/${name}" p.c
        '';
    in
    {
      imports = [ ../modules/github-repo-runners.nix ];

      environment.systemPackages = map program [
        "Runner.Worker"
        "job-step"
        "leftover"
        "outsider"
        "stubborn"
      ];

      services.githubRepoRunners = {
        enable = true;
        owner = "Avunu";
        tokenFile = "/etc/fake-runner-token";
        runners.bench.repo = "bench";
        dockerSocket = false;
      };
      # By hand here, not by the clock.
      systemd.timers.github-runners-stop-leftovers.wantedBy = lib.mkForce [ ];
      systemd.services.github-runner-bench = {
        serviceConfig = lib.mkForce {
          RuntimeDirectory = "fake";
          ExecStart = listener;
        };
      };
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("github-runner-bench.service")
    machine.wait_until_succeeds("test -p /run/fake/pipe")
    bin = "/run/current-system/sw/bin"
    listener = machine.succeed("systemctl show -p MainPID --value github-runner-bench").strip()

    def start(name, args=""):
        machine.succeed(f"echo '{bin}/{name} {args}' > /run/fake/pipe")
        machine.wait_until_succeeds(f"pgrep -x {name}")

    def running(name):
        return machine.execute(f"pgrep -x {name}")[0] == 0

    def stop_leftovers():
        machine.succeed("systemctl start github-runners-stop-leftovers.service")
        now = machine.succeed("systemctl show -p MainPID --value github-runner-bench").strip()
        assert now == listener, (listener, now)

    with subtest("no job: old processes are stopped, a new one and one of another unit are not"):
        machine.succeed(f"systemd-run --unit=other {bin}/outsider")
        start("leftover")
        start("stubborn", "ignore-term")
        machine.sleep(65)
        start("job-step")
        stop_leftovers()
        assert not running("leftover")
        assert not running("stubborn")
        assert running("job-step")
        assert running("outsider")

    with subtest("a job: what is older than its worker is stopped, and the job is not"):
        start("Runner.Worker")
        start("leftover")
        # The job's own, however old; job-step is from before the worker.
        machine.sleep(65)
        stop_leftovers()
        assert not running("job-step")
        assert running("Runner.Worker")
        assert running("leftover")

    with subtest("the job is over: what it left is stopped"):
        machine.succeed("pkill -x Runner.Worker")
        stop_leftovers()
        assert not running("leftover")
        assert running("outsider")
  '';
}
