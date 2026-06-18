# MANUAL — How to manually test persistence (`test.sh`)

A step-by-step guide to proving VM_POD's persistence with `test.sh`: what to type,
what the script does at each step, and what the output should look like.

---

## Why it's two phases

Persistence can only be proven by **recreating** the container. So `test.sh` has two
modes:

- **`setup`** — run *before* recreate. Drops "markers" (a package, an nvm version, a
  conda env, a file) that should survive.
- **`verify`** — run *after* recreate. Re-checks every marker is still there.

The output is driven by three helpers:
```
section() → prints a "== N. title ==" header
ok()      → prints a green PASS
fail()    → prints a red FAIL and bumps a counter
```
At the end it prints `=== ALL CHECKS PASSED ===` (or `N CHECK(S) FAILED`) and exits
with the failure count, so you can script around it (`./test.sh verify && echo good`).

---

## Phase 1 — `setup` (before recreate)

Put the script on the volume (so it survives too), then run setup:

```bash
docker cp test.sh vm-pod-test:/root/test.sh
docker exec vm-pod-test chmod +x /root/test.sh
docker exec -e MARKER_NVM_VERSION=20 vm-pod-test /root/test.sh setup
```

What setup does, section by section:

| # | What it does | Why (what it tests) |
|---|---|---|
| 1 | `apt install sl` | triggers the manifest hook → records `sl`; tests **apt package restore** |
| 2 | installs nvm (if missing) + `nvm install 20` | a user-added node version; tests **nvm persistence** |
| 3 | writes `/root/.persist-test-marker` | tests **home file persistence** |
| 4 | `conda create -n py3.13 python=3.13` + `pip install uv` in it | tests **conda env persistence** |
| 5 | prints a manifest snapshot | shows the manifest state before recreate |

Sample output:
```
### SETUP (run on the container BEFORE recreate) ###

== 1. apt install 'sl' (triggers the manifest hook) ==
  PASS installed sl
== 2. nvm + node 20 (user-installed at runtime) ==
  PASS nvm installed node 20
== 3. write home marker file ==
  PASS wrote /root/.persist-test-marker: persist-test-106-...
== 4. conda: create env 'py3.13' (py3.13) + install uv in it ==
  PASS conda env 'py3.13' with uv created
== 5. snapshot ==
  manifest lines now: 1
  sl in manifest: yes

>>> Now STOP/START or RECREATE the container, then run:
    /root/test.sh verify
```

---

## Phase 2 — recreate (the actual persistence test)

Remove the container and start a **new one with the same volume** — this is what
swarm-manager does on recreate:

```bash
docker rm -f vm-pod-test
docker run -d --name vm-pod-test -v vm-pod-root:/root vm-pod:test
sleep 30    # IMPORTANT: let the entrypoint finish (it restores packages)
```

> The `sleep 30` matters. The entrypoint runs `apt-get update` + restores packages
> before it's "ready". `docker ps` shows "Up" immediately on start — **that does not
> mean the entrypoint is done.** Wait ~30s before verifying.

---

## Phase 3 — `verify` (after recreate)

```bash
docker exec -e MARKER_NVM_VERSION=20 vm-pod-test /root/test.sh verify
```

It re-checks every marker from setup, plus the always-on mechanisms:

| # | Check | What "PASS" means |
|---|---|---|
| 1 | `sl` installed? | manifest restore reinstalled it from the cached `.deb` |
| 2 | nvm `v20` under `/root/.nvm`? | user-installed node survived |
| 3 | marker file + `.bashrc` present? | home files persisted |
| 4 | `/etc/apt/...` are symlinks → `/root/persist/...`? | `persist_path` re-linked them |
| 5 | manifest has `sl`, excludes baked pkgs, ≤50 lines? | baseline-diff working |
| 6 | oh-my-posh binary + eval in `.bashrc`? | prompt wired up |
| 7 | conda env `py3.13` + `uv --version` works? | conda env + uv survived |

Expected output (the goal):
```
### VERIFY (run on the container AFTER recreate) ###

== 1. apt package 'sl' restored from manifest ==
  PASS sl is installed (manifest restore worked)
== 2. nvm node version persisted under /root/.nvm ==
  PASS node versions present: v20.20.2
  PASS user-installed v20 survived (v20.20.2)
== 3. home marker file + .bashrc persisted ==
  PASS marker present: persist-test-106-...
  PASS .bashrc exists
== 4. PERSIST_PATHS symlinks (system dirs -> PVC) ==
  PASS /etc/apt/sources.list.d -> /root/persist/etc_apt_sources.list.d
  PASS /etc/apt/keyrings -> /root/persist/etc_apt_keyrings
  PASS /etc/apt/preferences.d -> /root/persist/etc_apt_preferences.d
== 5. manifest = user additions only (baseline-diff) ==
  PASS sl recorded
  PASS baked packages excluded (baseline-diff OK)
  PASS manifest is lean (1 lines)
== 6. Oh My Posh ==
  PASS binary present
  PASS eval wired into .bashrc
== 7. conda env 'py3.13' + uv persisted ==
  PASS env + uv survived: uv 0.9.0

=== ALL CHECKS PASSED ===
```

---

## Reading a failure

Any red `FAIL` names exactly what didn't survive. The most common one:

```
== 1. apt package 'sl' restored from manifest ==
  FAIL sl NOT installed (manifest restore failed)
```

This is almost always the **timing gotcha** — you ran `verify` before the entrypoint
finished restoring. Re-run `verify` after ~30s and it goes green. (If it stays red,
the restore genuinely failed — check `docker logs <container>` for the entrypoint's
restore output.)

---

## Cleanup

```bash
docker rm -f vm-pod-test
docker volume rm vm-pod-root
```

---

## Tweaks

Override the markers via env vars (e.g., a different apt package or node version):

```bash
docker exec -e MARKER_PKG=cowsay -e MARKER_NVM_VERSION=22 vm-pod-test /root/test.sh setup
```

| Var | Default | Purpose |
|---|---|---|
| `MARKER_PKG` | `sl` | apt package to install + restore |
| `MARKER_NVM_VERSION` | `20` | node version (pick one != what you already have) |
| `CONDA_ENV` | `py3.13` | conda env name to create + verify |
