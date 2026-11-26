# Ray image for the Raspberry Pi head and workers: the official aarch64 Ray image with NumPy
# pinned to the version the Jetson image needs (see image/jetson/Dockerfile for why).
ARG RAY_VERSION=2.60.1
FROM rayproject/ray:${RAY_VERSION}-aarch64

ARG NUMPY_VERSION=1.26.4
RUN pip install --no-cache-dir "numpy==${NUMPY_VERSION}" \
 && python -c "import numpy, pandas, pyarrow, ray; print('ray', ray.__version__, 'numpy', numpy.__version__, 'pandas', pandas.__version__, 'pyarrow', pyarrow.__version__)"
