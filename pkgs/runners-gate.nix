# `github-runners-gate -- COMMAND...`: run COMMAND while no GitHub Actions job is running.
#
# The gate modules/github-repo-runners.nix sets up for garbage collection, for anything else that must
# not run under a job: each job's started hook takes the lock shared and marks itself in the jobs
# directory, and its completed hook removes the mark. This takes the lock exclusively, so a job that
# starts meanwhile waits in its hook, and runs COMMAND once no job is marked:
#
#   - a moment with no job marked is waited for for `--idle-wait` minutes, without holding anyone up;
#   - then the lock is held and the running jobs are waited for, for `--drain-wait` minutes; if they do
#     not finish, COMMAND is not run and the exit status is 1;
#   - COMMAND runs holding the lock, so a job that starts while it runs waits in its hook until it ends.
#
# A marked job whose Runner.Worker has gone is a dead runner's mark and is dropped. A machine with no
# jobs directory (no runners) runs COMMAND at once.
#
# The defaults are the gc options' defaults (services.githubRepoRunners.gc.idleWait and drainWait).
{ pkgs }:
pkgs.writeShellApplication {
  name = "github-runners-gate";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.findutils
    pkgs.procps
    pkgs.util-linux
  ];
  text = ''
    lock=/run/github-runners-gc/lock
    jobs=/run/github-runners-gc/jobs
    idle_wait=60
    drain_wait=180

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --lock) lock=$2; shift 2 ;;
        --jobs) jobs=$2; shift 2 ;;
        --idle-wait) idle_wait=$2; shift 2 ;;
        --drain-wait) drain_wait=$2; shift 2 ;;
        --) shift; break ;;
        *) echo "github-runners-gate: unknown option $1" >&2; exit 2 ;;
      esac
    done
    if [ "$#" -eq 0 ]; then
      echo "usage: github-runners-gate [--lock FILE] [--jobs DIR] [--idle-wait MIN] [--drain-wait MIN] -- COMMAND..." >&2
      exit 2
    fi

    # Not a runner host: nothing to wait for.
    if [ ! -d "$jobs" ]; then
      exec "$@"
    fi

    exec 9>"$lock"

    # Call with the lock held, so no job is between its Runner.Worker starting and its mark being
    # written. With no Runner.Worker on the machine, any mark left is from a runner that died mid-job.
    jobs_running() {
      if ! pgrep -f 'Runner\.Worker' >/dev/null; then
        find "$jobs" -mindepth 1 -delete
        return 1
      fi
      [ -n "$(ls -A "$jobs")" ]
    }

    idle_until=$((SECONDS + idle_wait * 60))
    while :; do
      flock 9
      if ! jobs_running; then
        break
      fi
      if [ "$SECONDS" -ge "$idle_until" ]; then
        echo "github-runners-gate: no idle moment in $idle_wait minutes: holding new jobs back until the running ones finish" >&2
        drain_until=$((SECONDS + drain_wait * 60))
        while jobs_running; do
          if [ "$SECONDS" -ge "$drain_until" ]; then
            echo "github-runners-gate: jobs still running after $drain_wait minutes: not running the command" >&2
            exit 1
          fi
          sleep 30
        done
        break
      fi
      flock -u 9
      sleep 30
    done

    # The lock is held (fd 9 survives exec): no job starts until COMMAND ends.
    exec "$@"
  '';
}
