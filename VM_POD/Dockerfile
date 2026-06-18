# Parameterizable base: --build-arg SOURCE=<apt-based ubuntu image>
ARG SOURCE=runpod/pytorch:1.0.2-cu1281-torch280-ubuntu2404
FROM ${SOURCE}

ENV PERSISTENT_DIR="/root"
ENV DEBIAN_FRONTEND=noninteractive
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8

# Thai mirror + official fallback
RUN sed -i 's|URIs: http://archive.ubuntu.com/ubuntu/|URIs: http://mirror.kku.ac.th/ubuntu/ http://archive.ubuntu.com/ubuntu/|g' /etc/apt/sources.list.d/ubuntu.sources || true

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
RUN apt-mark showmanual | sort > /usr/local/etc/pkg-baseline.txt

# apt persistence hooks (runtime only; placed after build installs)
# 01: .deb cache -> PVC
RUN printf "Dir::Cache::Archives \"${PERSISTENT_DIR}/apt-cache\";\n" > /etc/apt/apt.conf.d/01-persistent-cache
# 02: keep downloaded .debs
RUN printf 'Binary::apt::APT::Keep-Downloaded-Packages "true";\n' > /etc/apt/apt.conf.d/02-keep-debs
# 03: record user-added packages (current manual minus baseline)
RUN printf "DPkg::Post-Invoke { \"apt-mark showmanual | sort > /tmp/_pkg.now && comm -23 /tmp/_pkg.now /usr/local/etc/pkg-baseline.txt > ${PERSISTENT_DIR}/installed.manifest.new && mv ${PERSISTENT_DIR}/installed.manifest.new ${PERSISTENT_DIR}/installed.manifest; rm -f /tmp/_pkg.now\" };\n" > /etc/apt/apt.conf.d/03-manifest-hook
# 04: download as root (cache is under /root 700; _apt can't traverse it)
RUN printf 'APT::Sandbox::User "root";\n' > /etc/apt/apt.conf.d/04-no-sandbox

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

WORKDIR /root
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["sleep", "infinity"]
