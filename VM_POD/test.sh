#!/usr/bin/env bash
# VM_POD persistence test.
# Usage: ./test.sh setup   (before recreate)
#        ./test.sh verify  (after recreate)
# Keep at /root/ (survives recreate). Override: MARKER_PKG=.. MARKER_NVM_VERSION=..
set -u

MARKER_PKG="${MARKER_PKG:-sl}"                 # apt pkg to install + restore
MARKER_NVM_VERSION="${MARKER_NVM_VERSION:-20}" # node version != baked 22
MARKER_FILE="/root/.persist-test-marker"
MANIFEST="/root/installed.manifest"
NVM_DIR="/root/.nvm"
CONDA_ENV="${CONDA_ENV:-py3.13}"          # conda env to create (with uv) + verify

c_green=$'\033[32m'; c_red=$'\033[31m'; c_end=$'\033[0m'
ok(){   printf "  ${c_green}PASS${c_end} %s\n" "$*"; }
fail(){ printf "  ${c_red}FAIL${c_end} %s\n" "$*"; FAILS=$((FAILS+1)); }
section(){ printf "\n== %s ==\n" "$*"; }
FAILS=0

load_nvm(){ [ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh" >/dev/null 2>&1 || true; }
load_conda(){ export PATH="/opt/conda/bin:$PATH"; export CONDA_ENVS_PATH="/root/miniconda3/envs"; export CONDA_PKGS_DIRS="/root/miniconda3/pkgs"; [ -f /opt/conda/etc/profile.d/conda.sh ] && . /opt/conda/etc/profile.d/conda.sh >/dev/null 2>&1 || true; }

case "${1:-}" in

setup)
  echo "### SETUP (run on the container BEFORE recreate) ###"
  section "1. apt install '$MARKER_PKG' (triggers the manifest hook)"
  if apt-get update -qq && apt-get install -y -qq "$MARKER_PKG"; then
    ok "installed $MARKER_PKG"
  else
    fail "could not install $MARKER_PKG"
  fi
  section "2. nvm + node $MARKER_NVM_VERSION (user-installed at runtime)"
  load_nvm
  if ! command -v nvm >/dev/null 2>&1; then
    export NVM_DIR="$NVM_DIR"
    curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash >/dev/null 2>&1
    . "$NVM_DIR/nvm.sh"
  fi
  if command -v nvm >/dev/null 2>&1 && nvm install "$MARKER_NVM_VERSION" >/dev/null 2>&1; then
    ok "nvm installed node $MARKER_NVM_VERSION"
  else
    fail "nvm install failed"
  fi
  section "3. write home marker file"
  echo "persist-test-$$-$(date -u +%Y%m%dT%H%M%SZ)" > "$MARKER_FILE"
  ok "wrote $MARKER_FILE: $(cat "$MARKER_FILE")"
  section "4. conda: create env '$CONDA_ENV' (py3.13) + install uv in it"
  load_conda
  if command -v conda >/dev/null 2>&1; then
    conda create -y -n "$CONDA_ENV" python=3.13 >/dev/null 2>&1
    conda run -n "$CONDA_ENV" python -m pip install --quiet uv >/dev/null 2>&1
    if conda run -n "$CONDA_ENV" uv --version >/dev/null 2>&1; then
      ok "conda env '$CONDA_ENV' with uv created"
    else
      fail "conda env/uv setup failed"
    fi
  else
    fail "conda not available (is Miniconda baked?)"
  fi
  section "5. snapshot"
  echo "  manifest lines now: $(wc -l < "$MANIFEST" 2>/dev/null || echo 0)"
  echo "  $MARKER_PKG in manifest: $([ -f "$MANIFEST" ] && grep -qx "$MARKER_PKG" "$MANIFEST" && echo yes || echo no)"
  printf "\n>>> Now STOP/START or RECREATE the container, then run:\n    %s verify\n" "$0"
  ;;

verify)
  echo "### VERIFY (run on the container AFTER recreate) ###"

  section "1. apt package '$MARKER_PKG' restored from manifest"
  if dpkg-query -W -f='${Status}' "$MARKER_PKG" 2>/dev/null | grep -q "install ok installed"; then
    ok "$MARKER_PKG is installed (manifest restore worked)"
  else
    fail "$MARKER_PKG NOT installed (manifest restore failed)"
  fi

  section "2. nvm node version persisted under /root/.nvm"
  if [ -d "$NVM_DIR/versions/node" ] && [ -n "$(ls -A "$NVM_DIR/versions/node" 2>/dev/null)" ]; then
    ok "node versions present: $(ls "$NVM_DIR/versions/node" | tr '\n' ' ')"
    if ls -d "$NVM_DIR/versions/node/v${MARKER_NVM_VERSION}"* >/dev/null 2>&1; then
      ok "user-installed v$MARKER_NVM_VERSION survived ($(ls "$NVM_DIR/versions/node" | grep "^v${MARKER_NVM_VERSION}" | tr '\n' ' '))"
    else
      fail "v$MARKER_NVM_VERSION did not survive recreate"
    fi
  else
    fail "no node versions under $NVM_DIR/versions/node"
  fi

  section "3. home marker file + .bashrc persisted"
  [ -f "$MARKER_FILE" ] && ok "marker present: $(cat "$MARKER_FILE")" || fail "$MARKER_FILE missing"
  [ -f /root/.bashrc ] && ok ".bashrc exists" || fail ".bashrc missing"

  section "4. PERSIST_PATHS symlinks (system dirs -> PVC)"
  for d in /etc/apt/sources.list.d /etc/apt/keyrings /etc/apt/preferences.d; do
    if [ -L "$d" ]; then ok "$d -> $(readlink "$d")"; else fail "$d is not a symlink"; fi
  done

  section "5. manifest = user additions only (baseline-diff)"
  if [ -f "$MANIFEST" ]; then
    grep -qx "$MARKER_PKG" "$MANIFEST" && ok "$MARKER_PKG recorded" || fail "$MARKER_PKG missing from manifest"
    if grep -qxE '^(build-essential|git|ca-certificates)$' "$MANIFEST"; then
      fail "manifest contains baked packages (baseline-diff NOT working)"
    else
      ok "baked packages excluded (baseline-diff OK)"
    fi
    n=$(wc -l < "$MANIFEST")
    [ "$n" -lt 50 ] && ok "manifest is lean ($n lines)" || fail "manifest bloated ($n lines -- baseline-diff suspect)"
  else
    fail "no manifest at $MANIFEST"
  fi

  section "6. Oh My Posh"
  [ -x /root/.local/bin/oh-my-posh ] && ok "binary present" || fail "oh-my-posh binary missing"
  grep -q "oh-my-posh init bash" /root/.bashrc 2>/dev/null && ok "eval wired into .bashrc" || fail "eval not in .bashrc"

  section "7. conda env '$CONDA_ENV' + uv persisted"
  load_conda
  if [ -d "/root/miniconda3/envs/$CONDA_ENV" ] && conda run -n "$CONDA_ENV" uv --version >/dev/null 2>&1; then
    ok "env + uv survived: $(conda run -n "$CONDA_ENV" uv --version 2>&1 | head -1)"
  else
    fail "conda env '$CONDA_ENV' or uv missing after recreate"
  fi

  printf "\n"
  if [ "$FAILS" -eq 0 ]; then printf "${c_green}=== ALL CHECKS PASSED ===${c_end}\n"
  else printf "${c_red}=== %d CHECK(S) FAILED ===${c_end}\n" "$FAILS"; fi
  exit "$FAILS"
  ;;

*) echo "Usage: $0 {setup|verify}" >&2; exit 2 ;;
esac
