# Parameterizable base: --build-arg SOURCE=<apt-based ubuntu image>
ARG SOURCE=runpod/pytorch:1.0.2-cu1281-torch280-ubuntu2404
FROM ${SOURCE}

ENV PERSISTENT_DIR="/root"
ENV DEBIAN_FRONTEND=noninteractive
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8

# System packages (CUDA/PyTorch already in the base)
RUN apt-get update && apt-get install -y --no-install-recommends \
	iputils-ping iproute2 net-tools dnsutils traceroute nmap \
	wget curl vim nano htop tmux screen tree less build-essential \
	git git-lfs openssh-client jq zip rsync ffmpeg cmake sudo \
	ca-certificates gnupg locales procps unzip fonts-thai-tlwg file \
	&& locale-gen en_US.UTF-8 \
	&& rm -rf /var/lib/apt/lists/*

# Miniconda (conda at /opt/conda; user envs + pkg cache persist under /root).
# NOTE: PATH puts conda's python first -> `python` is conda base. The base image's
# PyTorch python is /usr/bin/python3. Drop the PATH line to keep PyTorch as default.
RUN wget -qO /tmp/mc.sh https://repo.anaconda.com/miniconda/Miniconda3-latest-Linux-x86_64.sh && \
	bash /tmp/mc.sh -b -p /opt/conda && rm /tmp/mc.sh
ENV PATH="/opt/conda/bin:$PATH"
# use conda-forge, drop `defaults` (Anaconda's defaults channels require a ToS).
# --system writes /opt/conda/.condarc so it applies regardless of $HOME / the /root volume.
RUN conda config --system --add channels conda-forge && (conda config --system --remove channels defaults || true)
ENV CONDA_ENVS_PATH="/root/miniconda3/envs"
ENV CONDA_PKGS_DIRS="/root/miniconda3/pkgs"

# (nvm/Node not pre-installed — install at runtime; persists under /root/.nvm)

# Baseline: manual packages after baked installs (so the hook records only user additions)
RUN apt-mark showmanual | LC_ALL=C sort > /usr/local/etc/pkg-baseline.txt

# ---- Persistence: redirect apt cache, keep .debs, auto-record manifest ----
RUN mkdir -p ${PERSISTENT_DIR}/apt-cache && \
	echo "Dir::Cache::Archives \"${PERSISTENT_DIR}/apt-cache\";" > /etc/apt/apt.conf.d/persistent-cache && \
	echo 'Binary::apt::APT::Keep-Downloaded-Packages "true";' > /etc/apt/apt.conf.d/keep-debs && \
	echo "DPkg::Post-Invoke { \"apt-mark showmanual | LC_ALL=C sort > /tmp/_pkg.now && comm -23 /tmp/_pkg.now /usr/local/etc/pkg-baseline.txt > ${PERSISTENT_DIR}/installed.manifest.new && mv ${PERSISTENT_DIR}/installed.manifest.new ${PERSISTENT_DIR}/installed.manifest; rm -f /tmp/_pkg.now\" };" > /etc/apt/apt.conf.d/manifest-hook

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /root
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["sleep", "infinity"]
