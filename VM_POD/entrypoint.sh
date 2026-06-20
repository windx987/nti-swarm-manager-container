#!/bin/sh
# Restore packages from the manifest and set up PVC persistence.
set -e

DATA_DIR="${PERSISTENT_DIR:-/data}"
MANIFEST="$DATA_DIR/installed.manifest"

mkdir -p "$DATA_DIR/apt-cache"
chmod 711 "$DATA_DIR"
chown -R _apt:root "$DATA_DIR/apt-cache"

log() { printf '[entrypoint] %s\n' "$*"; }

# persist_path <abs-path>: move a file/dir onto the PVC and symlink it back.
# Idempotent. Refuses system roots; atomic swap restores the original on failure.
persist_path() {
	src="$1"
	[ -n "$src" ] || return 0
	case "$src" in
		/*) ;;
		*) log "persist_path: '$src' not absolute, skipping"; return 1 ;;
	esac
	# strip trailing slashes
	norm=$src
	while [ "$norm" != "/" ]; do
		case "$norm" in */) norm=${norm%/} ;; *) break ;; esac
	done
	# refuse system roots (deeper paths like /etc/apt/... are fine)
	case "$norm" in
		/|/bin|/boot|/dev|/etc|/lib|/lib32|/lib64|/libx32|/proc|/root|/run|/sbin|/sys|/usr|/var)
			log "persist_path: refusing system root '$norm'"; return 1 ;;
	esac
	[ -L "$norm" ] && return 0
	tmp=$(printf '%s' "$norm" | tr '/' '_')
	safe=${tmp#_}
	dst="$DATA_DIR/persist/$safe"
	# seed the PVC copy on first run
	if [ ! -e "$dst" ]; then
		mkdir -p "$(dirname "$dst")"
		if [ -d "$norm" ]; then
			mkdir -p "$dst"
			cp -a "$norm/." "$dst/" 2>/dev/null || true
		elif [ -f "$norm" ]; then
			cp -a "$norm" "$dst" 2>/dev/null || true
		else
			mkdir -p "$dst"
		fi
	fi
	# swap: move aside -> symlink -> cleanup (restore on failure)
	aside="${norm}.persist-swap.$$"
	rm -rf "$aside" 2>/dev/null
	if mv "$norm" "$aside" 2>/dev/null; then
		if ln -s "$dst" "$norm"; then
			rm -rf "$aside"
		else
			rm -rf "$norm" 2>/dev/null
			mv "$aside" "$norm" 2>/dev/null || true
			log "persist_path: symlink failed for '$src', restored original"; return 1
		fi
	else
		# can't move aside -> symlink directly
		ln -s "$dst" "$norm" 2>/dev/null || { log "persist_path: cannot persist '$src'"; return 1; }
	fi
}

# Paths to persist (add via ENV PERSIST_PATHS). Only needed outside /root.
PERSIST_PATHS="${PERSIST_PATHS:-/etc/apt/sources.list.d /etc/apt/keyrings /etc/apt/preferences.d /usr/share/postgresql-common}"
log "Persisting paths: $PERSIST_PATHS"
for p in $PERSIST_PATHS; do persist_path "$p" || true; done

# Persistent .bashrc
PVC_BASHRC="$DATA_DIR/system_persist_bashrc"
if [ ! -f "$PVC_BASHRC" ]; then
	log "Initializing persistent .bashrc..."
	if [ -f /root/.bashrc ] && [ ! -L /root/.bashrc ]; then
		cp /root/.bashrc "$PVC_BASHRC"
	else
		cp /etc/skel/.bashrc "$PVC_BASHRC"
	fi
	# Re-add ENV PATHs so they survive the wrapper's .bashrc rewrite
	echo 'export PATH="/opt/conda/bin:/usr/local/cuda/bin:$PATH"' >> "$PVC_BASHRC"
	echo 'export LD_LIBRARY_PATH="/usr/local/cuda/lib64:$LD_LIBRARY_PATH"' >> "$PVC_BASHRC"
	echo 'export CONDA_ENVS_PATH="/root/miniconda3/envs"' >> "$PVC_BASHRC"
	echo 'export CONDA_PKGS_DIRS="/root/miniconda3/pkgs"' >> "$PVC_BASHRC"
fi
rm -f /root/.bashrc
ln -s "$PVC_BASHRC" /root/.bashrc

# Restore missing manifest packages
if [ -f "$MANIFEST" ]; then
	MISSING=""
	while read -r pkg; do
		[ -z "$pkg" ] && continue
		case "$pkg" in \#*) continue;; esac
		if ! dpkg-query -W -f='${db:Status-Abbrev}' "$pkg" 2>/dev/null | grep -q '^ii'; then
			MISSING="$MISSING $pkg"
		fi
	done < "$MANIFEST"

	if [ -n "$MISSING" ]; then
		log "restoring from manifest:$MISSING"
		apt-get update
		set +e
		# shellcheck disable=SC2086
		if ! apt-get install -y --no-install-recommends $MISSING; then
			log "bulk install failed, trying one by one..."
			for pkg in $MISSING; do
				if ! apt-get install -y --no-install-recommends "$pkg"; then
					log "failed to install $pkg, removing from manifest"
					sed -i "/^${pkg}$/d" "$MANIFEST"
				fi
			done
		fi
		set -e
		rm -rf /var/lib/apt/lists/*
		log "restore complete"
	else
		log "all manifest packages already present"
	fi
else
	log "no manifest yet (fresh) -- nothing to restore"
fi

# Refresh manifest (user additions only)
{ apt-mark showmanual | LC_ALL=C sort > /tmp/_ent.now 2>/dev/null \
    && comm -23 /tmp/_ent.now /usr/local/etc/pkg-baseline.txt > "$MANIFEST.new" 2>/dev/null \
    && mv "$MANIFEST.new" "$MANIFEST"; rm -f /tmp/_ent.now; } || true

# Persistent bin dir
LOCAL_BIN_DIR="$DATA_DIR/.local/bin"
mkdir -p "$LOCAL_BIN_DIR" /root/miniconda3/envs /root/miniconda3/pkgs

# Oh My Posh (on PVC)
OMP_THEME_DIR="$DATA_DIR/.config/oh-my-posh"
OMP_THEME_FILE="$OMP_THEME_DIR/catppuccin_frappe.omp.json"
if [ ! -x "$LOCAL_BIN_DIR/oh-my-posh" ]; then
	log "Installing Oh My Posh..."
	curl -s https://ohmyposh.dev/install.sh | bash -s -- -d "$LOCAL_BIN_DIR"
fi
if [ ! -f "$OMP_THEME_FILE" ]; then
	log "Downloading Oh My Posh theme..."
	mkdir -p "$OMP_THEME_DIR"
	curl -sL https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes/catppuccin_frappe.omp.json -o "$OMP_THEME_FILE"
fi
# Wire oh-my-posh into the persistent .bashrc
if ! grep -q "oh-my-posh init bash" "$PVC_BASHRC"; then
	log "Adding Oh My Posh to .bashrc..."
	{
		echo ""
		echo '# ---- Oh My Posh ----'
		echo "export PATH=\"$LOCAL_BIN_DIR:\$PATH\""
		echo "eval \"\$($LOCAL_BIN_DIR/oh-my-posh init bash --config $OMP_THEME_FILE)\""
	} >> "$PVC_BASHRC"
fi

# conda activate hook (re-added each boot; the wrapper rewrites .bashrc tail)
if ! grep -q "profile.d/conda.sh" "$PVC_BASHRC"; then
	echo '. /opt/conda/etc/profile.d/conda.sh 2>/dev/null' >> "$PVC_BASHRC"
fi

# Persistent .bash_profile (sources profile then bashrc, for SSH logins)
PVC_BASH_PROFILE="$DATA_DIR/system_persist_bash_profile"
if [ ! -f "$PVC_BASH_PROFILE" ]; then
	log "Initializing persistent .bash_profile..."
	{
		echo '# Load Swarm/system profile first'
		echo 'if [ -f ~/.profile ]; then'
		echo '    . ~/.profile'
		echo 'fi'
		echo ''
		echo '# Load custom bashrc SECOND to override Swarm PATH resets'
		echo 'if [ -f ~/.bashrc ]; then'
		echo '    . ~/.bashrc'
		echo 'fi'
	} > "$PVC_BASH_PROFILE"
fi
rm -f /root/.bash_profile
ln -s "$PVC_BASH_PROFILE" /root/.bash_profile

exec "$@"
