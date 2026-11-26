"""Fan CPU work out over every Ray worker and show which group of boards ran it.

Run inside the head pod (see check.sh). Exits non-zero if any worker group got no tasks.
"""
import collections
import sys
import time

import ray

ray.init(address="auto", logging_level="ERROR")


def burn(n):
    s = 0
    for i in range(n):
        s += i * i
    return s


@ray.remote(num_cpus=1)
def task(n):
    burn(n)
    return ray.get_runtime_context().get_node_id()


N, TASKS = 3_000_000, 64
group_of = {n["NodeID"]: n["Labels"].get("ray.io/node-group", "?") for n in ray.nodes() if n["Alive"]}

t0 = time.time()
burn(N)
single = time.time() - t0

t0 = time.time()
node_ids = ray.get([task.remote(N) for _ in range(TASKS)])
wall = time.time() - t0

per_group = collections.Counter(group_of.get(n, "?") for n in node_ids)
print(f"cluster: {ray.cluster_resources().get('CPU', 0):.0f} CPUs, "
      f"{ray.cluster_resources().get('GPU', 0):.0f} GPU, {len(group_of)} Ray nodes")
for group, count in sorted(per_group.items()):
    print(f"  {group}: {count} tasks")
print(f"{TASKS} tasks: {wall:.1f}s on the cluster vs ~{single * TASKS:.0f}s on one core "
      f"(x{single * TASKS / wall:.1f})")

missing = set(group_of.values()) - set(per_group)
if missing:
    sys.exit(f"FAIL: no tasks ran on {sorted(missing)}")
