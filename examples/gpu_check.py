"""Prove the Jetson's GPU is usable from Ray: run a PyTorch matmul on it and compare
against the same matmul on the Jetson's CPU. Exits non-zero if CUDA is unavailable."""
import sys

import ray

ray.init(address="auto", logging_level="ERROR")


@ray.remote(num_gpus=1)
def matmul_benchmark(size=4096, reps=10):
    import time

    import torch

    if not torch.cuda.is_available():
        return {"cuda": False}

    def tflops(device):
        a = torch.randn(size, size, device=device)
        b = torch.randn(size, size, device=device)
        (a @ b).sum().item()  # warm-up, and forces CUDA init outside the timed loop
        if device == "cuda":
            torch.cuda.synchronize()
        t = time.time()
        for _ in range(reps):
            c = a @ b
        if device == "cuda":
            torch.cuda.synchronize()
        return 2 * size**3 * reps / (time.time() - t) / 1e12

    # Only plain Python values go back: the head (and the Pis) have no torch installed, so a
    # torch object in the result (even torch.__version__, a TorchVersion) cannot be unpickled.
    return {
        "cuda": True,
        "device": torch.cuda.get_device_name(0),
        "torch": str(torch.__version__),
        "gpu_tflops": tflops("cuda"),
        "cpu_tflops": tflops("cpu"),
    }


if not ray.cluster_resources().get("GPU"):
    sys.exit("FAIL: the cluster advertises no GPU (is the jetson worker running?)")
r = ray.get(matmul_benchmark.remote(), timeout=600)
if not r["cuda"]:
    sys.exit("FAIL: Ray scheduled the GPU task but torch.cuda.is_available() is False")
print(f"GPU task ran on: {r['device']} (torch {r['torch']})")
print(f"fp32 matmul 4096x4096: GPU {r['gpu_tflops']:.2f} TFLOPS vs CPU {r['cpu_tflops']:.3f} TFLOPS "
      f"(x{r['gpu_tflops'] / r['cpu_tflops']:.0f})")
