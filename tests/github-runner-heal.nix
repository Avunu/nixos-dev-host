# A job cancelled while git fetched submodules leaves one half cloned, and git then
# fails on it for good. No runner is started (registering needs github.com): the
# test runs the runner's real started hook, as its user and in a sandbox like its
# unit's, on a checkout damaged by hand.
#
# What it checks:
#   - git really can't recover by itself, or this whole thing is not needed;
#   - after the hook it can: the damaged submodule, one nested in another, and one
#     with a lock file left behind;
#   - healthy submodules are not cloned again, and a healthy checkout is untouched;
#   - no checkout, or one outside the runner's workDir, is left alone, and the hook
#     succeeds and marks the job all the same.
{ ... }:
let
  gate = "/run/github-runners-gc";
  root = "/var/lib/github-runner";
  work = "${root}/work-bench";
  repo = "${work}/top/top";
in
{
  name = "github-runner-heal";

  nodes.machine =
    { lib, pkgs, ... }:
    {
      imports = [ ../modules/github-repo-runners.nix ];

      environment.systemPackages = [ pkgs.git ];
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
    import re

    machine.wait_for_unit("multi-user.target")

    env = machine.succeed("systemctl show -p Environment github-runner-bench.service")
    started = re.findall(r"ACTIONS_RUNNER_HOOK_JOB_STARTED=(\S+)", env)[0]

    def user(command):
        return machine.succeed(f"su github-runner -s /bin/sh -c '{command}' 2>&1")

    def hook(workspace):
        """As the runner runs a hook: bash -e, as its user, in its sandbox."""
        machine.succeed("rm -f ${gate}/jobs/bench")
        setenv = f"-E GITHUB_WORKSPACE={workspace}" if workspace else ""
        out = machine.succeed(
            f"systemd-run --wait --pipe --collect -p User=github-runner {setenv}"
            " -p ProtectSystem=strict -p ReadWritePaths='${gate} ${root}'"
            f" /run/current-system/sw/bin/bash -e {started} 2>&1"
        )
        machine.succeed("test -e ${gate}/jobs/bench")
        return out

    def break_clone(name, checkout="${repo}"):
        """What a killed clone leaves: a HEAD that names no commit, and no files."""
        clone = f"{checkout}/.git/modules/{name}"
        user(
            f"rm -rf {clone}/refs/heads/* {clone}/refs/remotes/* {clone}/packed-refs"
            f" && echo ref: refs/heads/none > {clone}/HEAD"
        )

    update = "cd ${repo} && git submodule update --init --recursive --force"

    machine.succeed(
        "install -d -o github-runner ${work}/top ${root}/work-other /srv/git",
        "su github-runner -s /bin/sh -c '"
        "git config --global protocol.file.allow always &&"
        "git config --global user.name test && git config --global user.email test@example.com &&"
        "git config --global init.defaultBranch main'",
    )
    machine.succeed("chown github-runner /srv/git")
    for name in ["inner", "good", "bad", "locked", "outer", "top"]:
        user(f"git init -q /srv/git/{name} && cd /srv/git/{name} && echo {name} > file && git add file && git commit -qm one")
    user("cd /srv/git/outer && git submodule --quiet add /srv/git/inner deep/inner && git commit -qm two")
    for name in ["good", "bad", "locked", "outer"]:
        user(f"cd /srv/git/top && git submodule --quiet add /srv/git/{name} modules/{name}")
    user("cd /srv/git/top && git commit -qm two")
    user("git clone -q /srv/git/top ${repo} && " + update)

    with subtest("a healthy checkout is left as it is"):
        assert "Removing" not in hook("${repo}")
        machine.succeed("test -f ${repo}/modules/outer/deep/inner/file")
        assert user("cd ${repo} && git status --porcelain").strip() == ""

    with subtest("git can't recover from a clone cut off half way"):
        break_clone("modules/bad")
        user("touch ${repo}/.git/modules/modules/good/kept")
        out = machine.fail(f"su github-runner -s /bin/sh -c '{update}' 2>&1")
        assert "Unable to find current revision" in out, out
        user("cd ${repo} && git clean -ffdxq && git reset -q --hard")
        machine.fail(f"su github-runner -s /bin/sh -c '{update}' 2>&1")

    with subtest("after the hook it can, and clones only what was damaged"):
        break_clone("modules/outer/modules/deep/inner")
        user("touch ${repo}/.git/modules/modules/locked/index.lock")
        out = hook("${repo}")
        assert out.count("Removing the unfinished submodule clone") == 2, out
        user(update)
        for path in ["good", "bad", "locked", "outer", "outer/deep/inner"]:
            machine.succeed(f"test -f ${repo}/modules/{path}/file")
        assert user("cd ${repo} && git status --porcelain").strip() == ""
        machine.succeed("test -e ${repo}/.git/modules/modules/good/kept")

    with subtest("a first job has no checkout, and another runner's is not this one's"):
        hook(None)
        hook("${work}/new/new")
        user("git clone -q /srv/git/top ${root}/work-other/top && cd ${root}/work-other/top && git submodule update --init")
        break_clone("modules/bad", "${root}/work-other/top")
        assert "Removing" not in hook("${root}/work-other/top")
        machine.succeed("test -d ${root}/work-other/top/.git/modules/modules/bad")
  '';
}
