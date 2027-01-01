# Avunu NixOS Development Environment Host Configuration

A headless development and build host, as a single NixOS module plus every
way to (re)deploy it.

The target is a bare-metal box on a LAN: no screen, no battery, nobody in
front of it. People reach it over SSH, run containers on it, and build things
on it. That last part drives most of the non-obvious choices here — this is
the machine that does the compiling, so where a workstation configuration
would throttle a build to keep a desktop responsive, this one leaves the
build alone and protects the SSH session you would need in order to stop it.

## What you get

|  |  |
| --- | --- |
| Storage | btrfs root with forced zstd compression, a swap partition with zswap in front of it, disko-declared |
| Boot | systemd-boot, systemd initrd, quiet, 10 generations |
| Containers | podman with Docker compatibility (CLI alias and socket), btrfs storage driver |
| Networking | systemd-networkd, Avahi publishing `<hostname>.local`, sshd (keys only), optional Samba |
| Nix | [Determinate Nix](https://docs.determinate.systems/determinate-nix/), through its NixOS module: `determinate-nixd` runs the daemon, and the upgrade script and timers use the same Nix |
| Toolchain | Python, Node, Bun, cmake, ccache, gh, direnv + nix-direnv, nix-ld |
| Upgrades | one daily timer that only rebuilds when something actually moved — a local flake's lock, or the host repository's revision |
| Secrets | agenix, decrypting with a pre-provisioned identity at `/etc/agenix/key` — not the SSH host key, so a redeploy never needs a re-key |
| Deployment | [nixos-install-helper](https://github.com/Avunu/nixos-install-helper): nixos-anywhere, an unattended offline ISO, a guided ISO |

## Install and update

### A new machine

Make an empty directory, run the wizard in it, and let it create the machine's
repository:

```sh
mkdir my-host && cd my-host
nix run github:Avunu/nixos-dev-host
```

It asks the settings questions (host name, user, disk, SSH keys, features), then
offers **Create a GitHub-managed repository here**. That does the following, and
then carries on into the new repository's own `nix run`:

- writes `flake.nix`, `host.nix` and `devHost-settings.json` (the answers, now
  tracked), plus a `secrets.nix` and a README;
- generates the host's agenix identity and stores it as `secrets/key.age`,
  encrypted to your SSH key (and any in the settings' `sshKeys`);
- for a private repository, asks for a read-only GitHub token and stores it as
  `secrets/github-token.age`, encrypted to you and to the host identity, so the
  machine can fetch its own configuration;
- runs `nix flake lock`, commits, and offers `gh repo create --private --push`.

The machine then tracks `github:<owner>/<repo>#default` (`lib.mkHost`'s
`repo`): push to the default branch and its next upgrade switches to it. Choosing **Continue without one** instead skips all of that and
builds the generic template, whose `/etc/nixos` holds the machine's settings
(the "local" style below). Both end at the same choice of network install,
unattended ISO or guided ISO. `nix run github:Avunu/nixos-dev-host#bootstrap`
runs the repository step on its own.

The bootstrap, the template it writes and `lib.mkHost` itself come from
[nixos-install-helper](https://github.com/Avunu/nixos-install-helper)
(`lib.mkHost`, documented in its `docs/integration.md`); this flake's
`lib.mkHost` is that function with `devHost` filled in.

### An existing checkout

From a checkout (the apps build `.`):

```sh
nix run                             # wizard: settings, then network / unattended ISO / guided ISO
nix run .#deploy -- root@<ip>       # nixos-anywhere onto a box booted into any Linux with SSH
nix build --impure .#installerIso   # offline ISO that installs this exact host, unattended
nix build .#guidedIso               # generic offline ISO: asks hostname, user, disk and key on the box
```

In this repository (the generic template), per-host answers (`nix run
.#configure`) land in `installer/devHost-settings.json`, which is gitignored;
the wizard and `deploy` read it by path. A host installed from it gets
`/etc/nixos` as a small flake that imports `devHost` from this repository and
reads those settings, plus a `local.nix` for anything else.

On the machine itself, `system-upgrade` rebuilds from `devHost.upgradeFlake`
when something moved, and a daily timer runs it (`features.autoUpgrade`).

### Moving an existing host to Determinate Nix

Determinate Nix comes from `install.determinate.systems`, not `cache.nixos.org`,
and a host still on nixpkgs' Nix does not know that cache yet. Do the first
switch by hand with it named, so the daily timer does not compile Nix on its own:

```sh
sudo nixos-rebuild switch --flake <flake> \
  --option extra-substituters https://install.determinate.systems \
  --option extra-trusted-public-keys cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM=
```

`<flake>` is `devHost.upgradeFlake`: `/etc/nixos`, or the host repository's
`github:Owner/repo#default`. Afterwards `determinate-nixd` adds the cache itself,
so nothing more is needed, including for later Determinate Nix upgrades. A
checkout of this repository needs the same two options for `nix run` and
`nix build` until its own Nix is Determinate's; the flake's `nixConfig` offers
them (accept with `--accept-flake-config`).

`determinate-nixd login` is only for FlakeHub Cache and private flakes.

## Secrets

agenix on a dev host decrypts with `/etc/agenix/key`, a key made for the host
and carried into every install, rather than the SSH host key every install
generates afresh. Secrets are encrypted to it (and to the operators) once.

The key itself lives in the host's repository as `secrets/key.age`, encrypted to
the operators only. Enter that repository's devShell (`direnv allow`, via
`use flake`) and it is decrypted into `$agenix__key`; `deploy`, the
wizard and `installerIso` all pick it up from there and write it to
`/etc/agenix/key` on the target. Outside the devShell (a fresh checkout, before
`direnv allow`) the wizard decrypts `secrets/key.age` itself with the same SSH
identities. A missing key stops the install rather than
producing a machine that cannot decrypt anything. The devShell tries
`$AGENIX_IDENTITY`, then `~/.ssh/id_ed25519` and `~/.ssh/id_rsa` (`lib.mkHost`'s
`identityPaths`).

`devHost.githubTokenFile` (an alias of nixos-install-helper's
`installHelper.githubTokenFile`, which a host repo sets from
`secrets/github-token.age`) points at a secret holding the token, bare or as
the nix.conf line `access-tokens = github.com=<token>`. nix `!include`s it and
git gets the same token through a credential helper — both at runtime, so the
token never enters the store.

### GitHub Apps instead of stored tokens

A stored token lasts until someone rotates it. `devHost.githubApp` replaces it
with tokens minted from GitHub Apps, which last an hour; the only thing stored is
each App's private key (an agenix secret, owner root, mode 0400).

```nix
devHost.githubApp = {
  # Reading: what nix and git fetch private repositories with.
  reader = {
    appId = 123456;
    privateKeyFile = config.age.secrets.github-app-reader-key.path;
    # owner = "Avunu";                       # the default
    # repositories = [ "a" "b" ];            # default null: all it is installed on
    # permissions = { contents = "read"; };  # the default
  };
  # Writing: what flakeAutoUpdate pushes and opens pull requests with.
  writer = {
    appId = 654321;
    privateKeyFile = config.age.secrets.github-app-writer-key.path;
  };
};
users.groups.github-token.members = [ "alice" ];  # who else may fetch with it
```

- **reader**: a root service, `github-app-reader-token`, runs at boot and every
  45 minutes (its timer). It signs a JWT (RS256) with the key, finds the App's
  installation on `owner`, asks for a token narrowed to `permissions` and
  `repositories`, and writes it atomically to `/run/github-app/token` as
  `access-tokens = github.com=<token>`, mode 0440, group `github-token`.
  `githubTokenFile` points there (over the `secrets/github-token.age` that
  `lib.mkHost` wires up, though not over a `mkForce`), so nix and git read it
  as they read a stored token, and the group's members get it too.
- **writer**: each flakeAutoUpdate run mints its own token, narrowed to the
  repository it updates and to `contents` and `pull_requests` write, and pushes
  and runs `gh` with it. The App needs no `workflows` permission, and has to be
  installed on every repository it updates. Without a writer the shared token
  is used, as before.

Both are off by default. Nothing secret is ever put on a command line, and the
tokens are never logged. `pkgs/github-app-token.nix` is the minting itself, and
`tests/github-app.nix` runs all of it against a fake GitHub API.

## A specific machine

A machine with its own repository calls `lib.mkHost` and gets all of the above.
This is the `flake.nix` the bootstrap writes:

```nix
{
  # Where Determinate Nix is fetched from when this flake is built on a machine
  # that is not on Determinate yet (an installer ISO, `nix run`).
  nixConfig = {
    extra-substituters = [ "https://install.determinate.systems" ];
    extra-trusted-public-keys = [ "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM=" ];
  };

  inputs.nixos-dev-host.url = "github:Avunu/nixos-dev-host";
  inputs.nixpkgs.follows = "nixos-dev-host/nixpkgs";

  outputs = { self, nixpkgs, nixos-dev-host, ... }@inputs:
    let
      host = nixos-dev-host.lib.mkHost {
        inherit self nixpkgs;
        # The host rebuilds straight from its repository; nothing in /etc/nixos.
        repo = "github:Owner/my-host";
        modules = [ ./host.nix ];   # anything beyond devHost-settings.json
        specialArgs = { inherit inputs; };
      };
    in
    { inherit (host) nixosModules nixosConfigurations packages apps devShells; };
}
```

`lib.mkHost` reads `devHost-settings.json`, `secrets/key.age` and
`secrets/github-token.age` from the repository by path. The repository's
`flake.lock` decides every version: `system-upgrade` rebuilds when the
repository's revision differs from the running one, and never updates a lock of
its own. Update the lock in the repository.

### GitHub Actions runners

`nixosModules.githubRepoRunners` is not part of devHost. A host that runs
self-hosted runners imports it beside devHost (`modules = [
nixos-dev-host.nixosModules.githubRepoRunners ./host.nix ]`) and names the
repositories:

```nix
services.githubRepoRunners = {
  enable = true;
  owner = "Owner";
  tokenFile = config.age.secrets.runner-token.path;  # a PAT that administers them
  repos = { quiet-repo = 1; busy-repo = 8; };        # runners per repository
};
```

Or for the whole organisation, registered through a GitHub App with the
organisation permission "Self-hosted runners" read and write instead of a PAT:

```nix
services.githubRepoRunners = {
  enable = true;
  owner = "Owner";
  githubApp = {
    appId = 123456;
    privateKeyFile = config.age.secrets.github-app-reader-key.path;
  };
  extraLabels = [ "nixos" ];
  orgRunners = 8;                                  # one pool, any repository's jobs
  runners.bench.extraLabels = [ "bench" ];         # no `repo`: organisation-wide
};
```

Each organisation runner gets a registration token minted just before it
starts, so every start registers it afresh (under the same name). Its jobs come
from every repository the runner group allows, so a label is what keeps one
repository's jobs on its own runners, and `runnerGroup` (a group restricted to
some repositories) is what keeps everyone else's off them. Repository runners
keep using `tokenFile`.

The module also brings what the runners need to be useful: the `github-runner`
user (trusted in `nix.settings.trusted-users`, with a home that keeps Nix's git
cache between jobs), the packages a workflow written for GitHub's hosted Ubuntu
image expects, the nix-ld libraries that the `setup-*` actions' downloads need,
and access to podman's Docker socket (root-equivalent; `dockerSocket = false`
turns it off). The host owns the token's secret. See
[modules/github-repo-runners.nix](modules/github-repo-runners.nix) for every
option.

Garbage collection waits for the jobs, because one during a job deletes store
paths its later steps need. It runs when less than `gc.minFreePercent` of the
store's disk is free, not by the calendar: it deletes whatever nothing refers to,
which is also what the next job would have found already built.

nix-gc looks for a moment with no job running (`gc.idleWait`), then holds new jobs
back while the running ones finish (`gc.drainWait`). If they don't finish, it gives
up, nix-gc.service fails, and it tries again within the hour. Then it deletes, for
at most `gc.maxHold` minutes and `gc.maxFreed` GB, and lets the jobs go. Nix's pass
over the store's hard links comes last, and can take hours with jobs running: until
it is through, `df` shows little of the space.

determinate-nixd's own disk-pressure collector can't be made to wait, so it is
turned off. That setting reaches a running daemon only after `systemctl restart
nix-daemon`, so do that while no job is running, or reboot. Run a manual collection
with `systemctl start nix-gc`, not `nix-collect-garbage`.

`nix.gc.options` takes `--delete-older-than` in whole days, written like `7d`.
Nix refuses anything else (`1w` was this module's default once, and every
collection on every host failed at once), so the module asserts it at evaluation.

Checkouts stay between jobs, so a job cancelled while git was fetching submodules
can leave one half cloned, which git and actions/checkout can't recover from. Before
each job, the runner's started hook removes such clones from that job's checkout, and
git clones them again. The healthy ones stay.

A runner's workDir is also its `HOME`, and nothing bounds what builds up in it.
Two settings do:

- `toolCache` points `XDG_CACHE_HOME` (uv, yarn, npm, prek…) at one directory
  shared by every runner instead of a copy in each workDir, and empties it every
  `resetAfter` days while no job is running anywhere. Nix's own cache stays
  `nixCache`.
- `sweep` removes the checkouts a runner has not used for `maxAge` days, and
  when less than `minFreePercent` of the disk is free, the stalest ones first
  until `targetFreePercent` is, keeping anything used in the last `protectHours`.
  It runs hourly, only touches a runner that has no job (the same lock and job
  marks the collection above uses), and `systemctl start github-runners-sweep`
  runs it now. `SWEEP_MAX_AGE_DAYS`, `SWEEP_MIN_FREE_PERCENT` and friends
  override the settings for one run: `systemd-run --wait --pipe -E
  SWEEP_MAX_AGE_DAYS=1 $(systemctl show -p ExecStart --value
  github-runners-sweep | grep -o 'path=[^ ]*' | cut -d= -f2)`.

## Configuration

Everything is under `devHost.*`. See [modules/options.nix](modules/options.nix),
which carries the reasoning for each one.

| Option | Type | Default |
| --- | --- | --- |
| hostName | string | "nix-dev-host" — a placeholder for the guided ISO |
| username | string | "dev" — likewise |
| initialPassword | string | "password" — change it |
| diskDevice | string | /dev/sda |
| nixDiskDevice | string or null | null — a second disk holding only `/nix`, wiped at install. Prefer a `/dev/disk/by-id/` path |
| nixDiskCompression | string | zstd:6 — btrfs compression of that disk (the root is zstd:3); see the measurements in `modules/options.nix` |
| swapSizeGiB | int | 96 — 0 omits the partition. Install-time |
| sshKeys | list of strings | [ ] |
| timeZone / locale | string | America/New_York / en_US.UTF-8 |
| stateVersion | string | "25.11" |
| extraPackages | list of packages | [ ] |
| upgradeFlake | string | /etc/nixos — or a `github:` ref (set for a host repo) |
| githubTokenFile | string or null | null — runtime path of a GitHub token (alias of `installHelper.githubTokenFile`); the reader's token when `githubApp.reader` is set |
| githubApp.reader | App or null | null — `{ appId, privateKeyFile, owner ? "Avunu", repositories ? null, permissions ? { contents = "read"; } }`; see above |
| githubApp.writer | App or null | null — `{ appId, privateKeyFile }`, what flakeAutoUpdate pushes with |

| features.* | Default |  |
| --- | --- | --- |
| autoUpgrade | on | the daily upgrade timer; `system-upgrade` works either way |
| buildGuards | on | cgroup limits protecting sshd and containers from a build storm |
| consoleMonitor | on | btop on tty1 in place of a login prompt (tty2–6 still log in) |
| containers | on | podman + Docker compatibility |
| firmwareUpdates | off | fwupd — a daemon and ~200 MB for something you do deliberately |
| networkDiscovery | on | Avahi, **publishing** — reaching a new box as `<hostname>.local` depends on it |
| networkTuning | on | bpftune |
| sambaShares | off | home directories to the LAN; opens 139/445 |

| performance.* | Default | Kernel parameter, and what it costs |
| --- | --- | --- |
| mitigationsOff | off | `mitigations=off` — no guards against CPU flaws between programs |
| iommuPassthrough | off | `iommu=pt` — devices are not kept to their own buffers |
| watchdogsOff | off | `nowatchdog` — a hung CPU is not reported |
| preemption | null | `preempt=lazy` or `full` — `full` is for latency, and costs throughput |
| trustTsc | off | `tsc=reliable` — only where the kernel wrongly gives the clock up |
| maxIdleState | null | `processor.max_cstate`, `intel_idle.max_cstate` — power and heat |
| isolatedCores | null | `isolcpus`, `nohz_full`, `rcu_nocbs` — nothing else runs on those CPUs |
| lateWriteback | off | `vm.dirty_*` — a crash can lose the last five minutes of files, on every disk |
| relaxedNixDisk | off | rarer flushes on `nixDiskDevice` — a power cut can mean making /nix again |

The kernel parameters need a reboot. Each one's reasoning is in `modules/options.nix`.

## Repository layout

`nixosModules.devHost` is one module, assembled from `modules/`:

|  |  |
| --- | --- |
| modules/options.nix | every devHost.* option |
| modules/boot.nix | kernel, command line, sysctls, bootloader |
| modules/performance.nix | the `devHost.performance` toggles |
| modules/storage.nix | disko table, btrfs profile, swap, zswap, block layer |
| modules/nix.nix | Determinate Nix, nix settings, the build resource guards, the upgrade timer |
| modules/networking.nix | networkd, Avahi, ssh, firewall, Samba |
| modules/services.nix | the remaining daemons |
| modules/containers.nix | podman and container storage |
| modules/packages.nix | what is installed |
| modules/system.nix | console, locale, users, documentation |
| modules/secrets.nix | the agenix identity and GitHub access |
| modules/github-app.nix | the reader App's token service (`devHost.githubApp.reader`) |
| modules/github-repo-runners.nix | self-hosted GitHub Actions runners, per repository or organisation-wide — opt-in, `nixosModules.githubRepoRunners` |
| pkgs/ | the derivations more than one module needs |
| tests/ | the GitHub App VM test and its fake API |

## Verifying a change

The root flake exports a configuration and a check, so an eval error is
caught before a host tries to boot on it. This matters here more than most
places: the machine tracks `nixos-unstable` on a timer and applies what it
finds, so an option rename upstream arrives unattended.

```sh
nix build .#checks.x86_64-linux.eval          # full eval, no system build
nix build --dry-run .#nixosConfigurations.example.config.system.build.toplevel
nix build .#checks.x86_64-linux.offline-install-guided   # slow: installs from the ISO in a VM
nix fmt
```

Watch stderr for `evaluation warning:` lines, not just for success — that is
how the deprecated scripted initrd was found.

## Positions, not defaults

All reversible, and each argued where it is set:

- **Determinate Nix, not nixpkgs' Nix.** Its module replaces `nix.package` and
  runs the daemon as `determinate-nixd`, which owns `/etc/nix/nix.conf`; what
  NixOS generates from `nix.settings` lands in `nix.custom.conf`, which it
  includes. The Nix version therefore follows the `determinate` input's lock,
  not nixpkgs'. Anything here that runs `nix` uses `config.nix.package` rather
  than `pkgs.nix` for that reason. `determinate.enable = false` turns it off.
- **The build is not throttled.** `max-jobs` and `cores` stay at their
  defaults; capping parallelism on the machine whose job is compiling is the
  wrong end of the problem. What is bounded is `nix-daemon`'s share of memory
  (`MemoryHigh` 70%), with `MemoryLow` reserved for sshd and `machine.slice`.
- **Store deduplication runs on a timer, not inline.** `auto-optimise-store`
  is off and `nix.optimise` weekly is on, so the hashing happens when nobody
  is waiting on a build.
- **The nixpkgs source is not pinned into the closure** (210 MB). The flake
  registry is pinned to the same revision as a github ref instead, so
  `nix shell nixpkgs#foo` still resolves to what this system was built from.
  Offline evaluation is what is given up.
- **The latest kernel, and redistributable firmware.** `boot.kernelPackages`
  is `linuxPackages_latest`, the kernel the NixOS installer boots, so a machine
  that boots the installer boots the same kernel once installed. The cost is
  regressions arriving unattended; a host sets `pkgs.linuxPackages` for the LTS.
  `hardware.enableRedistributableFirmware` is on, because a host repository has
  no `hardware-configuration.nix` to set it, and without it an AMD GPU boots to a
  dead display.
- **Man pages and dev headers are on.** The NixOS manual is not — it would be
  rebuilt on every upgrade.
- **The upgrade timer is daily and does not reboot.** It tracks unstable HEAD
  with no staging and no rollback gate; an unattended reboot in the small
  hours kills whatever was running.
- **logrotate and fstrim are off.** journald bounds itself, and the root
  filesystem carries `discard=async`.
- **`trusted-users` includes `@wheel`**, which is root-equivalent. Intended
  on a shared dev box, but it is a posture.
- **`initialPassword` defaults to `password`** and is a console credential
  only — SSH password authentication is off.
- **`allowUnfree` is on.**

Most non-obvious choice in this repository carries its reasoning in a comment
next to it. If something here looks wrong, the argument for it is probably in
the file.
