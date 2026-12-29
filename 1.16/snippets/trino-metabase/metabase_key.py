"""Print an API key for Metabase, and connect Metabase to PostgreSQL.

On a new Metabase it first creates the admin account below. On one that has an
account already, set MB_EMAIL and MB_PASSWORD to an admin's.
"""

import json
import os
import time
import urllib.request

URL = "http://127.0.0.1:3000"
EMAIL = os.environ.get("MB_EMAIL", "user@example.com")
PASSWORD = os.environ.get("MB_PASSWORD", "odctl-password-1")
ADMINISTRATORS = 2  # the id of the built-in group Administrators


def call(path, body=None, session=None):
    headers = {"Content-Type": "application/json"}
    if session:
        headers["X-Metabase-Session"] = session
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(URL + path, data=data, headers=headers)
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


properties = call("/api/session/properties")
if not properties["has-user-setup"]:
    call(
        "/api/setup",
        {
            "token": properties["setup-token"],
            "user": {"first_name": "odctl", "last_name": "user", "email": EMAIL, "password": PASSWORD},
            "prefs": {"site_name": "odctl", "allow_tracking": False},
        },
    )
session = call("/api/session", {"username": EMAIL, "password": PASSWORD})["id"]

if "odctl" not in [database["name"] for database in call("/api/database", session=session)["data"]]:
    details = {"host": "postgres", "port": 5432, "dbname": "odctl", "user": "user", "password": "password"}
    call("/api/database", {"name": "odctl", "engine": "postgres", "details": details}, session)

name = f"mb {time.strftime('%Y-%m-%d %H:%M:%S')}"  # a key's name must be unique
key = call("/api/api-key", {"name": name, "group_id": ADMINISTRATORS}, session)
print(key["unmasked_key"])
