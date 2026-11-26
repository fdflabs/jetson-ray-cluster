# Ray worker image for NVIDIA Jetson (JetPack 6 / L4T R36, aarch64) with CUDA PyTorch.
#
# Every library whose objects travel between nodes must be the same version on the Pis and
# the Jetson, or unpickling fails on the receiving side:
#   - Ray: same version everywhere (RAY_VERSION).
#   - Python: same minor version (3.10 here; see the manifest for the patch-level setting).
#   - NumPy: 1.26.4 everywhere. NVIDIA's Jetson PyTorch builds for JetPack 6 are compiled
#     against NumPy 1.x and refuse NumPy 2, so the Pi image is pinned down to match.
ARG BASE_IMAGE=dustynv/pytorch:2.7-r36.4.0
FROM ${BASE_IMAGE}

ARG RAY_VERSION=2.60.1
ARG NUMPY_VERSION=1.26.4

# KubeRay's liveness/readiness probes shell out to wget.
RUN apt-get update \
 && apt-get install -y --no-install-recommends wget \
 && rm -rf /var/lib/apt/lists/*

# The base image points pip at a Jetson-specific index; Ray comes from PyPI.
RUN pip3 install --no-cache-dir --index-url https://pypi.org/simple \
      "ray[default]==${RAY_VERSION}" "numpy==${NUMPY_VERSION}" \
 && python3 -c "import numpy, ray, torch; assert torch.from_numpy(numpy.zeros(1)) is not None; print('ray', ray.__version__, 'torch', torch.__version__, 'numpy', numpy.__version__)"

WORKDIR /home/ray
