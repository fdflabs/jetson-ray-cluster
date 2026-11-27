# jetson-ray-cluster

**One Ray cluster across Raspberry Pi 5 boards and an NVIDIA Jetson.** The Pis do the CPU
work, the Jetson's GPU does the PyTorch work, and your Python code sees a single cluster.
Built on [k3s](https://k3s.io) and [KubeRay](https://github.com/ray-project/kuberay), with setup
scripts, a Jetson worker image, a cluster manifest, and an end-to-end check, all tested on
real hardware.

```
             your Python code  (ray.remote / ray.get)
                         │
       ┌─────────────────┼──────────────────────┐
       │                 │                      │
  ┌────┴─────┐     ┌─────┴────┐          ┌──────┴───────┐
  │  Pi 5 #1 │     │  Pi 5 #2 │   ...    │ Jetson Orin  │
  │ k3s      │     │ k3s      │          │ k3s agent    │
  │ server   │     │ agent    │          │ (tainted)    │
  │ Ray head │     │ Ray CPU  │          │ Ray CPU+GPU  │
  │ Ray CPU  │     │ worker   │          │ worker       │
  └──────────┘     └──────────┘          └──────────────┘
        CPU: NumPy, parsing, I/O           GPU: PyTorch / CUDA
```

## Who this is for

- **People who own a Jetson and a few Pis** and want them working as one machine pool instead
  of separate boxes you SSH into one by one.
- **Robotics and edge teams** prototyping pipelines where cheap boards gather and prepare data
  and one GPU board runs the models: camera frames, sensor streams, batch inference.
- **Teachers and learners** who want real distributed computing (scheduling, data movement,
  heterogeneous hardware) on a desk, for the price of a few boards.

**Not for:** raw speed. A single desktop GPU will outrun this cluster. The value is low
power (tens of watts), always-on, and the same Ray code you would run on a big cluster.
It is also not a production, high-availability setup (see [Limitations](#limitations)).

## What already exists, and what this adds

Every piece exists already: Ray publishes ARM64 builds, NVIDIA's community
[jetson-containers](https://github.com/dusty-nv/jetson-containers) ships PyTorch for the Jetson,
and KubeRay supports mixed node types. What we could not find was the combination **tested
and written down**: a Jetson Ray image whose versions match the Pis, a manifest that keeps the
Jetson's other workloads safe, and the specific traps that break this setup (each one below
cost us a failed run). That is what this repo is.

## Measured on the reference cluster

Two Raspberry Pi 5 (16 GB) on Wi-Fi + one Jetson AGX Orin 64 GB on Ethernet, one home LAN.
The last full `./check.sh` pass with the Jetson was on 2026-11-27 (commit `28dc5c3`); the Jetson
has since gone back to other work, so later changes (the DNS fix in trap 10) were tested on
the Pis only. `./check.sh` output:

| Check | Result |
|---|---|
| CPU fan-out, 64 tasks | 4.4–4.6 s on 15 CPUs vs ~22 s on one core (×4.7–5.2); tasks on every board |
| GPU: fp32 matmul 4096×4096 on the Jetson | 2.0–2.4 TFLOPS on the GPU vs 0.023 on the Jetson's CPU (×88–103) |
| Pipeline: Pis preprocess, Jetson classifies | 2,048 images in 35–44 s (47–59 images/s); see below |
| Versions across node images | Ray 2.60.1 / Python 3.10 / NumPy 1.26.4 everywhere |

**Where the pipeline's time goes.** Timed in isolation, the Pis prepare all 32 batches in 2.4 s
and the GPU classifies them in 2.7 s; moving them from the Pis to the Jetson takes ~48 s. Raw
TCP from our Pis to the Jetson measured 5–11 MB/s over Wi-Fi, so **on Wi-Fi the network is the
bottleneck, not the boards.** Two consequences: send compact data (the example ships uint8 and
converts to float on the GPU; float32 from the Pis ran at 13 images/s), and put the boards on
wired gigabit Ethernet if throughput matters. One run during a Wi-Fi bad patch took 366 s.

## How it works

- **k3s** runs Kubernetes on every board. One Pi is the server (the control plane); the other
  Pis and the Jetson join as agents.
- **KubeRay** runs a Ray cluster on top: a Ray head on the server Pi, one CPU worker per Pi,
  and one worker on the Jetson that offers its CPU cores *and* its GPU.
- **The Jetson is reserved.** `join.sh --jetson` labels it `accelerator=jetson` and taints it,
  so only pods that explicitly ask for it land there. Anything else the Jetson runs outside
  Kubernetes (a web UI, a model server) keeps its remaining cores and memory.
- **The GPU reaches the container through NVIDIA's container runtime** (k3s detects
  `nvidia-container-runtime` and registers a `nvidia` RuntimeClass). Jetsons expose the GPU
  through CSV-mounted device files rather than the usual Kubernetes device plugin, so the
  manifest tells Ray `num-gpus: 1` directly.
- **Your code picks the board.** Ray 2.60 schedules by labels:
  `label_selector={"ray.io/node-group": "pi"}` or `"jetson"`, plus `num_gpus=1` for GPU work.

## Hardware and software tested

| | Version |
|---|---|
| Raspberry Pi 5, 16 GB | Raspberry Pi OS (Debian 13 "trixie"), 64-bit |
| Jetson AGX Orin Developer Kit, 64 GB | JetPack 6 (L4T R36.5), Ubuntu 22.04 |
| k3s | v1.37.2+k3s1 |
| KubeRay operator | 1.7.3 |
| Ray | 2.60.1 |
| PyTorch (Jetson) | 2.7.0, from `dustynv/pytorch:2.7-r36.4.0` |

Other Pi 5 / Pi 4 (64-bit) and Orin Nano/NX boards should work with smaller CPU and memory
numbers in the manifest; they are untested.

## Quick start

You need: the boards on one network, SSH to each, and **a fixed IP for every board** (a DHCP
reservation on your router, or a static address). k3s pins each node to its IP, and an
address change breaks the cluster. The example IPs below are placeholders.

Clone this repo on every board:

```bash
git clone https://github.com/fdflabs/jetson-ray-cluster.git && cd jetson-ray-cluster
```

**1. Prepare each Pi** (memory cgroup + Wi-Fi power save; reboots if needed):

```bash
sudo ./scripts/prep-pi.sh     # then: sudo reboot   if it says so
```

**2. Install the server on one Pi** (k3s server + Helm + KubeRay operator):

```bash
sudo ./scripts/install-server.sh 192.168.1.10
sudo cat /var/lib/rancher/k3s/server/node-token     # the join token; keep it secret
```

**3. Join the other Pis:**

```bash
sudo K3S_TOKEN=<token> ./scripts/join.sh 192.168.1.10 192.168.1.11
```

**4. Join the Jetson** (needs `nvidia-container-toolkit` and Docker, both part of JetPack):

```bash
sudo K3S_TOKEN=<token> ./scripts/join.sh 192.168.1.10 192.168.1.20 --jetson
sudo ./scripts/build-jetson-image.sh      # ~20 GB image, built and loaded into k3s locally
```

**5. Start Ray** (on the server Pi). Set the `pi` group's `replicas` to your number of Pis
and adjust CPU/memory to your boards first:

```bash
kubectl create namespace ray
kubectl apply -f manifests/raycluster.yaml
kubectl -n ray get pods -o wide            # wait until all are Running
```

**6. Prove it works:**

```bash
./check.sh
```

It checks that every node is Ready and every Ray pod Running, that versions match across
images, that CPU work lands on every board group, that PyTorch runs CUDA on the Jetson, and
that a Pi → Jetson pipeline completes. It exits non-zero on any failure.

## Running your own jobs

Run Python inside the head pod (that is what `check.sh` does), or forward the dashboard and
submit jobs from your laptop:

```bash
# on your laptop: forward the Ray dashboard through the server Pi
ssh -L 8265:localhost:8265 <user>@192.168.1.10 \
  'kubectl -n ray port-forward svc/edge-head-svc 8265:8265'
# then open http://localhost:8265, or:
ray job submit --address http://localhost:8265 --working-dir . -- python my_job.py
```

Patterns (see `examples/pipeline.py`):

```python
@ray.remote(num_cpus=1, label_selector={"ray.io/node-group": "pi"})
def prepare(chunk): ...              # NumPy / parsing / I/O on the Pis

@ray.remote(num_gpus=1, label_selector={"ray.io/node-group": "jetson"})
class Model:                          # PyTorch on the Jetson GPU
    def predict(self, batch): ...
```

**Return plain Python or NumPy values from GPU tasks.** The head and the Pis have no PyTorch,
so a result containing a torch object cannot be unpickled there. That includes
`torch.__version__` (a `TorchVersion`), which broke our own first GPU check.

## The traps (and the fixes in this repo)

Each of these broke a run while we built this:

1. **k3s will not start on a Pi.** The Raspberry Pi kernel boots with the memory cgroup off.
   `prep-pi.sh` adds `cgroup_memory=1 cgroup_enable=memory` to `/boot/firmware/cmdline.txt`.
2. **Pi workers restart every few minutes over Wi-Fi.** Log: *"Exiting because this node manager
   has mistakenly been marked as dead by the GCS: GCS failed to check the health of this node
   for 5 times"*. Wi-Fi power save delays packets to an idle Pi past Ray's health check. With
   it on, ping between our Pis peaked at 96 ms; with it off, 14 ms. `prep-pi.sh` turns it off.
3. **Everything drops when the server Pi's Wi-Fi roams.** When the server re-associated with
   the access point, every agent lost the API server for ~40 s and Ray restarted the workers.
   **Put at least the server on Ethernet.** Wi-Fi works for learning, but it is the weakest
   link in this setup.
4. **k3s network policy fails on the Jetson.** The stock L4T kernel is built without the iptables
   `physdev` match (`CONFIG_NETFILTER_XT_MATCH_PHYSDEV` unset), so k3s's network-policy controller
   fails on every sync. `install-server.sh` sets `disable-network-policy: true`. The trade-off:
   Kubernetes `NetworkPolicy` objects are not enforced.
5. **The Jetson worker exits with "Version mismatch … Python: 3.10.22 / 3.10.12".** Ray compares
   the Python *patch* version by default, and the two images can never agree (conda's 3.10.22 in
   the Ray image, Ubuntu's 3.10.12 under NVIDIA's PyTorch). The manifest sets Ray's own
   `RAY_DEFAULT_PYTHON_VERSION_MATCH_LEVEL=minor`: it still refuses a 3.10/3.11 mix and logs a
   warning about the patch difference (you will see it in job output; it is expected).
6. **Arrays sent from a Pi fail on the Jetson: `No module named 'numpy._core.numeric'`.** The
   Ray image ships NumPy 2, NVIDIA's Jetson PyTorch is built against NumPy 1 and refuses NumPy 2
   (`RuntimeError: Numpy is not available`), and NumPy 2 pickles cannot be read by NumPy 1. The
   Jetson image pins **NumPy 1.26.4**, and each Pi pod installs the same version before Ray
   starts (see the `command`/`args` in the manifest), so a Pi pod needs PyPI when it starts. Newer Jetson PyTorch builds that accept NumPy 2 need libraries we
   could not install cleanly on JetPack 6; revisit on JetPack 7.
7. **k3s cannot see the Jetson image.** k3s has its own containerd and does not see Docker's
   images. `build-jetson-image.sh` builds with Docker, then imports into k3s
   (`k3s ctr -n k8s.io images import`). The manifest uses `imagePullPolicy: Never` for it.
8. **Ray's object store falls back to disk.** Containers get a 64 MB `/dev/shm` by default; the
   manifest mounts a memory-backed `/dev/shm` for every Ray pod.
9. **The k3s download fails halfway on a home connection.** The scripts retry the install
   three times before giving up.
10. **After a power cut, pods cannot resolve any name.** The server Pi came back before the
    main router and joined a fallback Wi-Fi network first. CoreDNS takes its upstream
    DNS server from the board's `resolv.conf` when its pod starts, so it kept the fallback network's
    server after the Pi moved back, and every Pi pod failed its start-up NumPy download.
    `install-server.sh` and `join.sh` point k3s at fixed upstream servers (`UPSTREAM_DNS`,
    default `1.1.1.1 8.8.8.8`). Also give your main network the highest NetworkManager
    `connection.autoconnect-priority` on every board.
11. **After a power cut, Ray crashes with `ValueError: bad marshal data`.** An unclean power loss
    corrupted the Ray image cached on the server Pi's SD card. Delete it
    (`sudo k3s crictl rmi rayproject/ray:2.60.1-aarch64`) and let k3s pull it again. A UPS, or
    booting from an SSD, avoids it.

## Limitations

- **One server.** If the server Pi dies, the cluster stops until it is back. k3s supports a
  multi-server setup; this repo does not configure it.
- **SD cards wear out** under Kubernetes' constant writes. For a long-lived cluster, boot at
  least the server from an SSD or NVMe.
- **Pi pods need internet when they start**: they run the official Ray image and install the
  NumPy pin (~14 MB from PyPI) at every start (trap 6).
- **The Jetson image is big** (~20 GB on disk, ~7 GB base download) and is built on the Jetson,
  not pulled from a registry.
- **No GPU sharing across jobs.** The Jetson worker offers one GPU to Ray; Ray serializes
  `num_gpus=1` tasks on it. Fractional `num_gpus` works if your jobs fit together in memory.
- **The Jetson's GPU shares system RAM.** Memory you give the Ray worker is memory a model on
  the GPU cannot use, and the reverse.
- **No network policies** (see trap 4).

## Remove it

```bash
# on each agent (Pis and Jetson)
sudo /usr/local/bin/k3s-agent-uninstall.sh
# on the server
sudo /usr/local/bin/k3s-uninstall.sh
```

`prep-pi.sh` leaves a timestamped backup of `cmdline.txt` next to the original; restore it to
turn the memory cgroup back off.

## Repository layout

```
scripts/prep-pi.sh             Pi prerequisites (memory cgroup, Wi-Fi power save)
scripts/install-server.sh      k3s server + Helm + KubeRay operator
scripts/join.sh                join a Pi, or a Jetson with --jetson
scripts/build-jetson-image.sh  build the Jetson Ray image and load it into k3s
image/jetson/Dockerfile        Jetson worker: NVIDIA PyTorch base + Ray + NumPy pin
manifests/raycluster.yaml      the Ray cluster: head, Pi workers, Jetson GPU worker
examples/                      versions, spread, gpu_check, pipeline
check.sh                       end-to-end proof; run on the server
```

## License

Apache License 2.0, the same as Ray, KubeRay and k3s. See [LICENSE](LICENSE).

Built by [FDF Labs](https://fdflabs.com). Thanks to the Ray, KubeRay, k3s and
jetson-containers projects, which do the hard parts.
