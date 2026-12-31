"""Waits until the examples of the gallery have their data, and prints each app.

Start the gallery with `odctl up ag-ui-kit desflow-lite` first, then run
`python3 example.py`. It uses only the Python standard library.
"""

import base64
import json
import sys
import time
import urllib.request

API = "http://127.0.0.1:8091/api/apps"
LOGIN = base64.b64encode(b"user:password").decode()


def apps():
    """Return the apps of the gallery."""
    request = urllib.request.Request(API, headers={"Authorization": f"Basic {LOGIN}"})
    with urllib.request.urlopen(request) as response:
        return json.load(response)["apps"]


examples = []
for _ in range(120):
    try:
        found = apps()
    except ConnectionError:  # the gallery is still starting
        time.sleep(1)
        continue
    examples = [app for app in found if app["group"] == "examples"]
    if all(app["status"] in ("ready", "running") for app in examples):
        break
    time.sleep(1)
else:
    # The reason names the service that does not answer
    sys.exit("\n".join(f"{app['title']}: {app['reason']}" for app in examples))

for app in found:
    print(f"{app['title']}, {app['model']}: {app['status']}")
