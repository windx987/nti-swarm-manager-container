# nti-swarm-manager-container

Container images and tooling for **swarm-manager** GPU pods.

---

## Components

| Component | Status | Description |
|---|---|---|
| [`VM_POD/`](VM_POD/) | ✅ Ready | Persistent "VM-like" dev container — packages, envs, and config survive recreation |
| `BREW_POD/` | 🔜 Coming soon | — |

---

## Requirements

**Host**
- Docker Engine 20.10+ with volume support
- NVIDIA GPU + drivers (for CUDA workloads)
- NVIDIA Container Toolkit (`nvidia-docker2`) — required for GPU passthrough

**Base image**
- apt-based Ubuntu image (22.04 or 24.04); CUDA/PyTorch stack optional but expected for GPU pods
- Default: `runpod/pytorch:1.0.2` (PyTorch 2.8 + CUDA 12.8.1 + Ubuntu 24.04)

**swarm-manager deployment**
- A volume attached at `/root` — mandatory for persistence
- SSH access is handled by the swarm-manager wrapper (not bundled here)

**Local dev** (without swarm-manager)
- Any Docker host; create a named volume and mount it at `/root` manually
