"""Fail fast if the node images disagree on the versions that must match for objects to move
between boards (Ray, Python minor, NumPy). Prints one line per worker group."""
import sys

import ray

ray.init(address="auto", logging_level="ERROR")


def versions():
    import platform

    import numpy

    return {"ray": ray.__version__, "python": platform.python_version(), "numpy": numpy.__version__}


groups = sorted({n["Labels"].get("ray.io/node-group") for n in ray.nodes() if n["Alive"]} - {"headgroup", None})
found = {"head (driver)": versions()}
for g in groups:
    remote = ray.remote(num_cpus=0, label_selector={"ray.io/node-group": g})(versions)
    found[g] = ray.get(remote.remote(), timeout=120)

for name, v in found.items():
    print(f"  {name:14} ray {v['ray']:8} python {v['python']:8} numpy {v['numpy']}")

problems = []
for key, norm in (("ray", lambda s: s), ("numpy", lambda s: s), ("python", lambda s: s.rsplit(".", 1)[0])):
    if len({norm(v[key]) for v in found.values()}) > 1:
        problems.append(key)
if problems:
    sys.exit(f"FAIL: images disagree on {problems}; rebuild them with matching versions")
print("versions match")
