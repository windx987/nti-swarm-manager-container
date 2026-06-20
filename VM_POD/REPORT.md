# VM_POD — Report & How-To

A report on the **VM_POD** image: a persistent, "VM-like" dev container, and a
step-by-step guide to build, test, deploy, and use it.

---

## 1. What this is

VM_POD turns a disposable container into a **persistent development environment**.
Install packages, create conda envs, edit your shell config, start projects — all
of it survives container **stop/start and full recreation**.

- **Base:** `runpod/pytorch` (PyTorch + CUDA + ubuntu) — parameterizable.
- **Persistence:** one volume at `/root` + an apt manifest/cache + a `persist_path` helper.
- **Python:** Miniconda (conda-forge), envs/pkg-cache redirected to `/root`.
- **Node:** nvm (runtime install), persists under `/root/.nvm`.
- **Shell:** Oh My Posh, wired into the persisted `.bashrc`.

---

## 2. What was built (architecture)

```
Volume at /root  ←  persists: home, .bashrc, conda envs, apt cache, oh-my-posh, projects
   │
   ├── apt manifest + .deb cache   → packages restored on recreate (no re-download)
   ├── persist_path()              → symlink arbitrary system dirs into the volume
   ├── Miniconda at /opt/conda     → envs + pkg cache live under /root (persist)
   └── /root itself                → all home dotfiles/config persist
```

Key files: `Dockerfile`, `entrypoint.sh`, `test.sh`, `README.md`.

---

## 3. Validation results

`test.sh` — **7/7 PASS** (setup → recreate → verify):

| # | Check | Result |
|---|---|---|
| 1 | apt `sl` restored from manifest (from cached `.deb`) | ✅ |
| 2 | nvm `v20` persisted under `/root/.nvm` | ✅ |
| 3 | home marker + `.bashrc` persisted | ✅ |
| 4 | `PERSIST_PATHS` symlinks (`/etc/apt/...` → PVC) | ✅ |
| 5 | manifest = user additions only (baseline-diff, 1 line) | ✅ |
| 6 | Oh My Posh (binary + eval in `.bashrc`) | ✅ |
| 7 | **conda env `py3.13` + uv persisted** (`uv 0.9.0`) | ✅ |

---

## 4. Issues found & fixed (worth knowing if reproducing)

| Issue | Root cause | Fix |
|---|---|---|
| `brew` source-build failures (in the earlier `EXAMPLE/` approach) | non-default brew prefix → no bottles | switched to this apt-based approach; default prefix if using brew |
| `_apt` sandbox warning on the apt cache | `/root` is `700`, `_apt` can't traverse it | `chmod 711 /root` in entrypoint + `chown _apt:root` on the cache dir |
| nvm/node lost on recreate | `NVM_DIR` was `/usr/local/nvm` (off the volume) | install at runtime → defaults to `/root/.nvm` |
| `CondaToSNonInteractiveError` on `conda create` | Anaconda's `defaults` channels now require ToS acceptance | switched to **conda-forge** via `conda config --system` (system condarc) |
| manifest listed the whole base image | `apt-mark showmanual` included baked packages | baseline-diff (`comm -23` vs build-time snapshot) |
| `verify` reported `sl` missing right after start | `docker ps` "Up" ≠ entrypoint done; restore was still running | wait ~30s after start (or strip the slow deadsnakes PPA) |
| `comm: file 2 is not in sorted order` on manifest | build-time `sort` used `en_US.UTF-8`, runtime used `C.UTF-8` (swarm wrapper resets locale) | `LC_ALL=C sort` in Dockerfile baseline and manifest hook |
| conda env lost after recreate | swarm wrapper clears `CONDA_ENVS_PATH` → env created at `/opt/conda/envs` (not on PVC) | export `CONDA_ENVS_PATH` and `CONDA_PKGS_DIRS` in persistent `.bashrc` |
| `conda` not found in SSH sessions | swarm wrapper resets `PATH`, dropping `/opt/conda/bin` | export full `PATH` (incl. conda + CUDA) in persistent `.bashrc` |

---

## 5. Step-by-step how-to

### 5.1 Build the image

```bash
cd VM_POD

# default base (runpod/pytorch:1.0.2 — PyTorch 2.8 + CUDA 12.8.1 + ubuntu 24.04)
docker build -t vm-pod:test .

# or a different apt-based Ubuntu base
docker build --build-arg SOURCE=runpod/pytorch:2.4.0-py3.11-cuda12.4.1-devel-ubuntu22.04 \
             -t vm-pod:240 .
```

### 5.2 Test it locally (plain Docker, no swarm-manager)

This mirrors what swarm-manager does (volume at `/root` + recreate) and runs the
built-in test:

```bash
# 1. fresh volume + container
docker volume create vm-pvc
docker run -d --name vm-pod -v vm-pvc:/root vm-pod:test

# 2. put the test script on the volume (survives recreate) + run SETUP
docker cp test.sh vm-pod:/root/test.sh
docker exec vm-pod chmod +x /root/test.sh
docker exec -e MARKER_NVM_VERSION=20 vm-pod /root/test.sh setup

# 3. RECREATE: remove the container, start a new one with the SAME volume
docker rm -f vm-pod
docker run -d --name vm-pod -v vm-pvc:/root vm-pod:test

# 4. wait for the entrypoint to finish (~30s; it restores packages), then VERIFY
sleep 30
docker exec -e MARKER_NVM_VERSION=20 vm-pod /root/test.sh verify
# expect: === ALL CHECKS PASSED ===
```

Cleanup when done:
```bash
docker rm -f vm-pod && docker volume rm vm-pvc
```

### 5.3 Deploy in swarm-manager

1. **Export the image** for the tar import:
   ```bash
   docker save vm-pod:test -o vm-pod.tar
   ```
2. **Import** the tar in swarm-manager (Images → import), osType `DEBIAN`.
3. **Build the SSH variant** — swarm-manager layers sshd on top. VM_POD's
   `/usr/local/bin/entrypoint.sh` becomes `ORIGINAL_ENTRYPOINT`, which the platform
   wrapper execs after starting sshd.
4. **Create a container** from it, assign GPU(s), and **attach a volume at `/root`**.

> The `/root` volume is mandatory — without it nothing persists.

### 5.4 Day-to-day usage

SSH in (interactive login shell → conda/oh-my-posh on PATH):

```bash
# Python: conda envs persist under /root/miniconda3/envs
conda create -n myenv python=3.13
conda activate myenv
pip install fastapi            # persists inside the env

# System packages: recorded + cached, restored on recreate
apt install postgresql-client-16

# Node: install nvm at runtime (persists under /root/.nvm)
curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash
nvm install 20

# Everything under /root persists: configs, projects, data
echo "alias ll='ls -la'" >> ~/.bashrc
mkdir ~/projects
```

Stop / start / **recreate** the container — the entrypoint restores apt packages
from the cache, and your conda envs, nvm versions, `.bashrc`, projects, and data
are all intact.

---

## 6. Databases: what persists vs what doesn't

VM_POD persists only what's **under `/root`** (the volume). DB binaries and DB data
behave very differently:

| DB | Data location | Persists on recreate? |
|---|---|---|
| **DuckDB / SQLite** (file-based) | a file under `/root` (e.g. `/root/data/main.db`) | ✅ yes |
| **mongodb** (server, can run as root) | `--dbpath /root/data/mongo`, started manually | ✅ yes (if pointed at `/root`) |
| **postgres / mysql** (server, refuse root) | default `/var/lib/postgresql`, `/var/lib/mysql` | ❌ **no** — lost on recreate |

**Why postgres/mysql data is lost:**
1. Their data lives in `/var/lib/...` — **outside `/root`**, so not on the volume.
2. You can't symlink those dirs into `/root` via `PERSIST_PATHS`, because postgres/mysql
   run as **non-root users** that can't traverse `/root` (mode 700) to reach the data.
3. They **refuse to run as root**, so you can't put data under `/root` and run as root.

**Net:** the DB *binary* is always restored (`apt install` → manifest), but the *data*
survives only for file-based DBs (under `/root`) or mongodb-configured-to-/root.

**Recommended:** run stateful server DBs (postgres, mysql) as **separate containers**
with their own volumes + restart policy, and connect from VM_POD as a client. That's
the idiomatic Swarm pattern and the data persists natively.

> In-pod postgres/mysql IS possible — service users + `chmod o+x /root` + data under
> `/root/data`, started manually — and was built/tested earlier as "scope 2", then
> scratched in favor of separate containers. It can be re-added if needed.

---

## 7. Known caveats

- **`/root` volume required.** Without it, packages re-download every recreation
  and nothing persists.
- **First start is slow-ish (~20–40s).** The entrypoint runs `apt-get update`
  (times out on an unreachable deadsnakes PPA baked into the runpod base) before
  restoring. Strip that PPA, or just wait ~30s before expecting packages restored.
- **PyTorch shadowing.** conda's `python` is the default (`ENV PATH=/opt/conda/bin`).
  The runpod PyTorch is still at `/usr/bin/python3`. Drop the `ENV PATH` line to
  keep PyTorch as the default `python`.
- **Not a reproducibility guarantee.** The manifest is a *convenience* (best-effort
  restore, name-only). For bit-for-bit reproducibility, declare `pkg=version` in the
  Dockerfile or run databases as separate pinned containers.
- **The swarm-manager wrapper coexistence** (`.bashrc` symlink vs the wrapper's
  `sed` rewrite each boot) is the one path covered by the local test only
  approximately — verify on your first real deploy.

---

## 8. Goal vs. status

The original goal: an **Ubuntu 24.04 GPU container, volume at `/root`**, where config
survives stop/start, Oh My Posh loads, Python/pip/uv/Node/nvm are available, DB
services survive recreation, user packages auto-restore, and data/config persist.

| # | Goal | Status |
|---|---|---|
| — | Ubuntu 24.04 GPU container, volume at `/root` | ✅ runpod/pytorch (24.04 + CUDA + PyTorch) |
| 1 | No config loss on stop/start | ✅ `/root` volume + symlinked `.bashrc`/`.bash_profile` |
| 2 | Oh My Posh loads after restart | ✅ entrypoint wires eval into `.bashrc` (7/7 test) |
| 3 | Python 3.13, pip, uv, Node, nvm | ✅ *mechanism changed* — Python/pip via **Miniconda**; uv in a conda env; **nvm at runtime**. All available, just delivered differently than the original standalone-uv + baked-nvm plan |
| 4 | DB services survive recreation | ⚠️ **partial** — **binaries** persist (apt manifest); postgres/mysql **data + in-pod autostart do not** → deferred to **separate containers** |
| 5 | Packages restored automatically | ✅ apt manifest + cached `.debs`, no re-download (name-only, best-effort) |
| 6 | Data & config persist | ✅ home config/data; ⚠️ server-DB data does not (in-pod) |

**Two honest deviations:**
1. **Tool delivery evolved** — original plan was standalone **uv** + baked **nvm/node**;
   we landed on **Miniconda** (standard for ML) + **nvm at runtime**. Same tools, different mechanism.
2. **In-pod databases scoped out** — postgres/mysql refuse to run as root and `/root`
   is `700`, so in-pod data persistence + autostart (scope 2) was **scratched** in favor
   of **separate DB containers**. That's the one place the goal is only partially met —
   by design (it's the robust architecture).

**Net:** VM_POD fully delivers the **persistent dev environment** (7/7 verified). The
only gap is **in-pod server-DB data/autostart**, which is intentionally handled via
separate containers. Re-adding scope 2 (in-pod DBs) is possible if that matters.

---

## 9. Files

| File | Purpose |
|---|---|
| `Dockerfile` | Builds the image: `ARG SOURCE` base, system packages, Miniconda (conda-forge), apt hooks, baseline |
| `entrypoint.sh` | Restores manifest packages, `persist_path()`, Miniconda dirs + activate hook, Oh My Posh, `.bashrc`/`.bash_profile` |
| `test.sh` | Two-phase test: `setup` (before recreate) → `verify` (after). 7/7 green. |
| `README.md` | Reference docs: method, config reference, limitations |
| `MANUAL.md` | How to manually test persistence with `test.sh` (setup → recreate → verify) |
| `REPORT.md` | This file — report + how-to + goal-vs-status |
