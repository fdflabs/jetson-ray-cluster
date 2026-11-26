"""The pattern this cluster is for: cheap boards do the CPU work, the Jetson does the GPU work.

The Pis decode and crop image batches (NumPy, CPU), the Jetson normalizes them and runs a
convolutional network over them (PyTorch, GPU). Ray moves the arrays between boards. Random
images and an untrained network keep it self-contained: no downloads, no datasets; the point
is the flow and the throughput, not the predictions.

Ship bytes, not floats: the boards talk over the LAN (often Wi-Fi), so a batch travels as
uint8 (9.6 MB) and becomes float32 on the GPU. Sending float32 from the Pis makes it 4x larger,
and on our Wi-Fi that made the network, not the GPU, the bottleneck (13 images/s).
"""
import time

import numpy as np
import ray

ray.init(address="auto", logging_level="ERROR")

BATCHES, BATCH, SRC, DST = 32, 64, 320, 224


# label_selector pins each step to a worker group (the group names in raycluster.yaml).
@ray.remote(num_cpus=1, label_selector={"ray.io/node-group": "pi"})
def preprocess(seed):
    rng = np.random.default_rng(seed)
    raw = rng.integers(0, 256, size=(BATCH, SRC, SRC, 3), dtype=np.uint8)  # stand-in for JPEG decode
    off = (SRC - DST) // 2
    crop = raw[:, off:off + DST, off:off + DST, :]
    return np.ascontiguousarray(crop.transpose(0, 3, 1, 2))  # uint8 NCHW for PyTorch


@ray.remote(num_gpus=1, label_selector={"ray.io/node-group": "jetson"})
class Classifier:
    def __init__(self):
        import torch
        import torch.nn as nn

        def block(i, o):
            return nn.Sequential(nn.Conv2d(i, o, 3, padding=1), nn.BatchNorm2d(o), nn.ReLU(), nn.MaxPool2d(2))

        self.torch = torch
        self.model = nn.Sequential(
            block(3, 32), block(32, 64), block(64, 128), block(128, 256), block(256, 512),
            nn.AdaptiveAvgPool2d(1), nn.Flatten(), nn.Linear(512, 1000),
        ).eval().cuda()

    def predict(self, batch):
        with self.torch.inference_mode():
            # Arrays from the object store are read-only; torch.tensor copies into a writable one.
            x = self.torch.tensor(batch).cuda(non_blocking=True).float().div_(255).sub_(0.45).div_(0.225)
            return self.model(x).argmax(1).cpu().numpy()


clf = Classifier.remote()
ray.get(clf.predict.remote(ray.get(preprocess.remote(0))))  # warm-up: model load + CUDA init

t0 = time.time()
batches = [preprocess.remote(i) for i in range(1, BATCHES + 1)]
labels = ray.get([clf.predict.remote(b) for b in batches])
wall = time.time() - t0

images = sum(len(x) for x in labels)
print(f"{images} images: preprocessed on the Pis, classified on the Jetson GPU in {wall:.1f}s "
      f"({images / wall:.0f} images/s end to end)")
