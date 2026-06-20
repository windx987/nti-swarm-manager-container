# VM_POD — a persistent "VM-like" dev container

A Docker image that turns a disposable container into a **persistent development
environment**: installed packages, tools, shell config, and data all survive
container stop/start and full recreation.

Designed for [swarm-manager](../) (GPU pods) but works on any Docker host.

## Documentation

| File | What it's for |
|---|---|
| **README.md** | This file — reference: the persistence model, config, limitations |
| **REPORT.md** | Project report + step-by-step how-to + goal-vs-status |
| **MANUAL.md** | How to manually test persistence with `test.sh` (setup → recreate → verify) |
| `Dockerfile` / `entrypoint.sh` / `test.sh` | The image + its entrypoint + its test |

---

## The persistence model

The container's writable layer is ephemeral — anything installed into it is lost
on recreation. VM_POD solves this with **one volume mounted at `/root`** plus
four mechanisms:

```
┌─────────────────────────────────────────────────────────────────────┐
│  Volume at /root  ←── persists: home, .bashrc, tools, data, apt cache │
└─────────────────────────────────────────────────────────────────────┘
        │
        ├── 1. apt manifest + .deb cache  → user packages restored on recreate
        ├── 2. persist_path()             → arbitrary system dirs symlinked in
        ├── 3. runtime installs → /root   → conda envs, nvm, oh-my-posh persist
        └── 4. /root itself               → all home dotfiles/config persist
```

### 1. apt packages survive recreation (manifest + cache)
Three apt hooks (`/etc/apt/apt.conf.d/*`, baked at build):
- **persistent-cache** redirects the `.deb` cache to `/root/apt-cache` (on the volume).
- **keep-debs** keeps downloaded `.debs`.
- **manifest-hook** records **only user-added packages** to `/root/installed.manifest`
  (current `apt-mark showmanual` **minus a build-time baseline**, so baked
  packages aren't listed).

The entrypoint runs `chmod 711 /root` so the `_apt` user can traverse into
`/root/apt-cache` without disabling the apt sandbox.

On each container start, the entrypoint reinstalls any manifest package missing
from the fresh writable layer — **from the cached `.debs`, no re-download.**

### 2. `persist_path()` — symlink any path into the volume
A reusable, guarded function (see `entrypoint.sh`) moves a path to
`/root/persist/<safe>` and symlinks it back. Driven by `PERSIST_PATHS` (env var,
space-separated). Guards: refuses system roots (`/`, `/usr`, `/etc`, …) and uses
an atomic move-aside → symlink → cleanup so a failure restores the original.

### 3. Python via Miniconda (baked); Node via nvm (runtime)
- **Miniconda** — baked at `/opt/conda` (Python 3.13), on the **conda-forge**
  channel (Anaconda's `defaults` requires a ToS). The entrypoint wires
  `PATH`, `CONDA_ENVS_PATH`, and `CONDA_PKGS_DIRS` into the persistent
  `.bashrc` so they survive the swarm-manager wrapper's env reset.
  `conda activate` works (hook wired into `.bashrc`). User envs + pkg cache are
  redirected to `/root/miniconda3/{envs,pkgs}` so they persist.
- **nvm/Node** — not pre-installed; install at runtime, persists under `/root/.nvm`.
- **Oh My Posh** — installed by the entrypoint to `/root/.local/bin`, eval wired into the persisted `.bashrc`.

> **PyTorch note:** conda's `python` shadows the base image's. The runpod PyTorch
> is still at `/usr/bin/python3` (`/usr/bin/python3 -c "import torch"` → 2.8.0+cu128).
> Drop the `ENV PATH="/opt/conda/bin:..."` line in the Dockerfile to keep PyTorch as the default `python`.

### 4. Home persistence
`/root` *is* the volume, so `.gitconfig`, `.ssh/`, `.config/`, `.vimrc`,
`projects/`, `.bash_history`, etc. all persist with no special handling. The
wrapper-rewritten `.bashrc`/`.bash_profile` are symlinked to PVC copies.

---

## Files

| File | Purpose |
|---|---|
| `Dockerfile` | Builds the image: `ARG SOURCE` base, system packages, Miniconda, apt hooks, baseline |
| `entrypoint.sh` | Restores manifest packages, `persist_path()`, conda dirs + activate hook, Oh My Posh, `.bashrc`/`.bash_profile` |
| `test.sh` | Two-phase test: `setup` (before recreate) → `verify` (after) |

---

## Build

The base image is parameterizable — point it at any apt-based Ubuntu image with
CUDA/PyTorch:

```bash
# default base (runpod/pytorch:1.0.2 — PyTorch 2.8 + CUDA 12.8.1 + ubuntu 24.04)
docker build -t vm-pod:test .

# a different base
docker build --build-arg SOURCE=runpod/pytorch:2.4.0-py3.11-cuda12.4.1-devel-ubuntu22.04 \
             -t vm-pod:240 .
```

> Changing `SOURCE` rebuilds every layer (new base). The base must be apt-based
> Ubuntu; if it lacks CUDA/PyTorch you lose the GPU stack.

---

## Deploy in swarm-manager

1. **Import / register** the image (tar import or registry ref), osType `DEBIAN`.
2. **Build the SSH variant** — swarm-manager layers sshd on top. VM_POD's
   `/usr/local/bin/entrypoint.sh` becomes `ORIGINAL_ENTRYPOINT`, which the
   platform wrapper execs after starting sshd.
3. **Create a container**, assign GPU(s), and **attach a volume at `/root`**.

> The `/root` volume is mandatory — without it nothing persists and packages
> reinstall (re-download) every recreation.

---

## Using it

SSH in (interactive login shell → conda/nvm/oh-my-posh on PATH):

```bash
apt install postgresql-client-16 mongodb-org    # recorded in manifest, restored on recreate
nvm install 20                                   # persists under /root/.nvm
conda create -n myenv python=3.13                # env persists under /root/miniconda3/envs
conda run -n myenv pip install fastapi           # package persists inside the env
echo "alias ll='ls -la'" >> ~/.bashrc            # persists (.bashrc is on the volume)
mkdir ~/projects && cd ~/projects                # persists
```

Stop / start / **recreate** the container — on next start the entrypoint restores
the apt packages from cache and everything under `/root` is intact.

---

## Persisting more paths

Anything **under `/root`** persists automatically. For paths **outside `/root`**
(third-party configs, tool data dirs), add them to `PERSIST_PATHS`:

```dockerfile
ENV PERSIST_PATHS="/etc/apt/sources.list.d /etc/apt/keyrings /etc/apt/preferences.d /var/lib/redis"
```

Or call the function directly in a custom entrypoint extension:
`persist_path /etc/myapp`. See the "Limitations" below for what it can't do.

---

## Verifying it works

Drop `test.sh` onto the volume (it survives recreate there), then:

```bash
docker cp test.sh <container>:/root/test.sh
docker exec <container> chmod +x /root/test.sh

/root/test.sh setup        # before recreate: installs markers
#  …stop/start or recreate the container…
/root/test.sh verify       # after: checks all 7 persistence mechanisms
```

Checks: apt restore, nvm version, **conda env + uv**, home marker, `PERSIST_PATHS`
symlinks, manifest baseline-diff (lean + baked excluded), Oh My Posh.

---

## Configuration reference

| Variable | Default | Purpose |
|---|---|---|
| `SOURCE` (build-arg) | `runpod/pytorch:1.0.2-cu1281-torch280-ubuntu2404` | Base image |
| `PERSISTENT_DIR` | `/root` | Where the volume is mounted |
| `PERSIST_PATHS` | apt sources/keyrings/preferences + pg-common | Extra paths to symlink into the volume |
| `CONDA_ENVS_PATH` | `/root/miniconda3/envs` | Where conda creates envs (on the volume → persists) |
| `CONDA_PKGS_DIRS` | `/root/miniconda3/pkgs` | conda package cache (on the volume → persists) |

---

## Limitations & caveats

- **Volume beats image on first seed.** `persist_path` copies the image's content
  into the volume only when the volume is fresh; afterwards the **volume's copy
  wins** — image updates to those paths don't propagate.
- **`/root` is `711`** (entrypoint sets this for `_apt` traversal), so non-root
  daemons can traverse but not list `/root`. Databases that refuse root
  (postgres, mysql) aren't auto-started in-pod — run them as **separate
  containers** instead. (mongodb installs via apt fine; its repo/keyring persist.)
- **`persist_path` only handles regular files/dirs**, symlinks-as-source are
  skipped, and `/etc` symlinks can occasionally confuse dpkg conffiles.
- **The swarm-manager wrapper resets `PATH` and env vars** each boot. The
  entrypoint wires `PATH` (conda, CUDA), `CONDA_ENVS_PATH`, `CONDA_PKGS_DIRS`,
  and `LD_LIBRARY_PATH` into the persistent `.bashrc` so they survive. The
  manifest hook uses `LC_ALL=C sort` to avoid locale mismatch between build and
  runtime.
- **`.deb` cache grows** over time; `apt-get autoclean` if disk matters.
- **First start is slow (~20–40s)** — the entrypoint runs `apt-get update`, which
  times out on an unreachable deadsnakes PPA baked into the runpod base. Strip that
  PPA, or wait ~30s before expecting packages restored.
- **Convenience, not reproducibility.** The manifest is name-only and best-effort
  (versions can drift). For bit-for-bit reproducibility, pin `pkg=version` in the
  Dockerfile or run stateful services as separate pinned containers.

---

## TL;DR

One volume at `/root` + an apt manifest/cache + a `persist_path` helper = a dev
container where `apt install`, `conda envs`, `nvm install`, your shell config, and
your projects all survive a full recreate.
