"""Uploads a shop to desflow, runs it with two and with three packers, and prints how
long an order waited in each run.

Start the server with `odctl up desflow-lite` or `odctl up desflow-full` first, then run
`python3 example.py`. It uses only the Python standard library.
"""

import base64
import json
import sys
import time
import urllib.request

API = "http://127.0.0.1:8090/api/v1"
LOGIN = base64.b64encode(b"user:password").decode()
ENDED = ("finished", "failed", "stopped", "cancelled", "lost")
BLUEPRINT = """
simulation: {sim_id: Shop}
resources:
  packers: {current_cap: 2, max_cap: 5}
services:
  packing: {dist: normal, mean: 3 s, std: 0.5 s}
arrivals:
  orders: {dist: exponential, rate: 0.5, spawn: pack}
tasks:
  pack: {service: packing, resource: packers, payload: {status: packed}}
"""


def call(method, path, body=None, content_type="application/json"):
    """Send one request to the desflow API and return its JSON answer."""
    request = urllib.request.Request(
        API + path,
        method=method,
        data=body,
        headers={"Authorization": f"Basic {LOGIN}", "Content-Type": content_type},
    )
    with urllib.request.urlopen(request) as response:
        return json.load(response)


def wait(path, key, ended):
    """Read a path every half second, for a minute at most, until its key has ended."""
    for _ in range(120):
        answer = call("GET", path)
        if answer[key] in ended:
            return answer
        time.sleep(0.5)
    sys.exit(f"{path} still has the {key} {answer[key]}")


# A simulation is one or more files, sent as a form
form = (
    '--file\r\nContent-Disposition: form-data; name="files"; filename="main.yaml"\r\n\r\n'
    f"{BLUEPRINT}\r\n--file--\r\n"
)
call("PUT", "/sims/example", form.encode(), "multipart/form-data; boundary=file")
simulation = wait("/sims/example", "parse_status", ("ok", "error"))
if simulation["parse_status"] != "ok":
    sys.exit(simulation["parse_error"])

for packers in (2, 3):
    request = {
        "simulation": "example",
        "params": {"Shop.resources.packers.current_cap": packers},
        "until": 3600,
        "factor": 0,
        "seed": 7,
    }
    run_id = call("POST", "/runs", json.dumps(request).encode())["run_id"]
    run = wait(f"/runs/{run_id}", "status", ENDED)
    if run["status"] != "finished":
        sys.exit(f"the run {run['status']}: {run['error']}")
    series = call("GET", f"/runs/{run_id}/telemetry")["series"]
    # The last point of a series is the reading at the end of the run
    waited = series["Shop.stats.tasks.pack.wait_mean"]["points"][-1][1]
    print(f"{packers} packers: an order waited {waited:.2f} seconds on average")
