"""
Check that containers reach the model server on the host.

`odctl check llm` runs one short-lived container, on the network the stack uses, that
requests `<LLM_BASE_URL>/models` the way a service of the stack would. The container
runs BusyBox `wget` from `alpine:3.24`, which odctl already pulls for the analytics
profile, and its error messages tell the causes apart.
"""

import ipaddress
import json
from typing import List, Optional, Tuple
from urllib.parse import urlsplit

from python_on_whales.exceptions import DockerException

from odctl import docker
from odctl.models import LlmCheck

DEFAULT_LLM_BASE_URL = "http://host.docker.internal:11434/v1"
CHECK_IMAGE = "alpine:3.24"
NETWORK = "odctl"
TIMEOUT_SECONDS = 5
# wget's -T resets on every read that returns data, so a server that keeps sending
# without finishing the reply is stopped by BusyBox `timeout` after this long.
# `timeout` ends wget with SIGTERM, so wget prints nothing on stderr.
TOTAL_SECONDS = 30

# BusyBox 1.37.0, the version in alpine:3.24, prints these on stderr and exits 1:
# "bad address '<host>'" when the name does not resolve (libbb/xconnect.c,
# str2sockaddr); "can't connect to remote host (<ip>): <strerror>" when connect()
# fails (libbb/xconnect.c, xconnect); "download timed out" when -T passes during the
# connect or a read (networking/wget.c, alarm_handler); and "server returned error:
# <status line>" for a reply other than 2xx (networking/wget.c, download_one_url).
_NOT_RESOLVED = "bad address"
_CANNOT_CONNECT = "can't connect to remote host"
_REFUSED = "Connection refused"
_TIMED_OUT = "download timed out"
_HTTP_ERROR = "server returned error: "


def llm_base_url() -> str:
    """
    Read LLM_BASE_URL as the compose files get it.

    Returns:
        str: The value from the shell, then `.env`, then the default the compose
        files use.
    """
    return docker.interpolation_env().get("LLM_BASE_URL") or DEFAULT_LLM_BASE_URL


def _points_at_the_container(url: str) -> bool:
    """
    Tell whether a URL names the loopback address, which a container reads as itself.

    Args:
        url (str): The base URL that was checked.

    Returns:
        bool: True for `localhost` and any loopback IP address.
    """
    host = urlsplit(url).hostname or ""
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def explain_failure(stderr: str, url: str) -> str:
    """
    Turn BusyBox `wget`'s error into its cause and the change that fixes it.

    Args:
        stderr (str): What `wget` printed on stderr.
        url (str): The base URL that was checked.

    Returns:
        str: The cause, in one or two sentences.
    """
    if not stderr.strip():
        return (
            f"No complete reply within {TOTAL_SECONDS} seconds. The server kept the "
            "connection open without finishing the model list."
        )
    if _NOT_RESOLVED in stderr:
        host = urlsplit(url).hostname or ""
        if host != "host.docker.internal":
            # ODCTL_HOST_GATEWAY adds only host.docker.internal, so it cannot fix
            # another name.
            return (
                f"The host name {host} does not resolve in a container. Correct "
                "LLM_BASE_URL in .odctl/.env, or use a name or address that a "
                "container can resolve."
            )
        return (
            "The host name does not resolve in a container. On Docker Engine on "
            "Linux or inside WSL2, set ODCTL_HOST_GATEWAY=true in .odctl/.env and "
            "run `odctl recreate` for the profiles that call the server."
        )
    if _CANNOT_CONNECT in stderr and _points_at_the_container(url):
        return (
            "LLM_BASE_URL names localhost, which in a container is the container "
            "itself, not your machine. Use host.docker.internal in its place."
        )
    if _CANNOT_CONNECT in stderr and _REFUSED in stderr:
        return (
            "The connection was refused: nothing listens at that address as the "
            "containers see it. Start the server, and make it listen on 0.0.0.0 "
            "rather than 127.0.0.1, for Ollama with OLLAMA_HOST=0.0.0.0:11434."
        )
    if _CANNOT_CONNECT in stderr:
        # The system's reason follows the last ": ", after the address.
        reason = stderr.strip().rsplit(": ", 1)[-1]
        return (
            f"The container cannot connect to the server ({reason}). A firewall on "
            "the host may block connections from Docker's network."
        )
    if _TIMED_OUT in stderr:
        return (
            f"No reply within {TIMEOUT_SECONDS} seconds. A firewall on the host may "
            "drop connections from Docker's network."
        )
    if _HTTP_ERROR in stderr:
        status = stderr.split(_HTTP_ERROR, 1)[1].strip()
        return (
            f"The server answered {status} for {url}/models. LLM_BASE_URL should "
            "be the server's OpenAI-compatible base URL, which usually ends in /v1."
        )
    return f"The request failed: {stderr.strip()}"


def parse_models(body: str) -> Optional[List[str]]:
    """
    Read the model IDs from an OpenAI-compatible `/models` reply.

    Args:
        body (str): The reply body.

    Returns:
        Optional[List[str]]: The IDs in the reply's order, or None when the body is
        not a model list, including a list with an entry that has no ID. An empty
        list is a model list.
    """
    try:
        data = json.loads(body).get("data")
    except (ValueError, AttributeError):
        return None
    if not isinstance(data, list):
        return None
    if not all(
        isinstance(m, dict) and isinstance(m.get("id"), str) and m["id"] for m in data
    ):
        return None
    return [m["id"] for m in data]


def _run_wget(models_url: str) -> Tuple[bool, str]:
    """
    Request the URL from a container, as a service of the stack would.

    The container joins the `odctl` network when it exists, and the default bridge
    otherwise, and gets `host.docker.internal:host-gateway` when ODCTL_HOST_GATEWAY
    is true, as the marked services do.

    Args:
        models_url (str): The URL to request.

    Returns:
        Tuple[bool, str]: Whether `wget` succeeded, and its stdout on success or
        its stderr on failure.

    Raises:
        DockerException: When Docker cannot pull the image, or cannot start the
            container, with exit code 125.
    """
    client = docker.client
    # network.inspect rather than network.exists, which python-on-whales 0.70.0,
    # the floor in pyproject.toml, does not have.
    try:
        client.network.inspect(NETWORK)
        networks = [NETWORK]
    except DockerException:
        networks = []
    add_hosts = (
        [tuple(docker.HOST_GATEWAY_ENTRY.split(":", 1))]
        if docker.host_gateway_enabled()
        else []
    )
    # Pulled here with its output captured: run() would print the pull on stdout,
    # ahead of the document that `--json` prints.
    try:
        client.image.inspect(CHECK_IMAGE)
    except DockerException:
        client.image.pull(CHECK_IMAGE, quiet=True)
    # Streamed, because a plain run() leaves stderr on the terminal, and the cause
    # of a failure is read from wget's stderr. The stream raises once the
    # container exits non-zero, with all of stderr.
    stdout = b""
    try:
        for source, line in client.run(
            CHECK_IMAGE,
            [
                "timeout",
                str(TOTAL_SECONDS),
                "wget",
                "-q",
                "-T",
                str(TIMEOUT_SECONDS),
                "-O",
                "-",
                models_url,
            ],
            remove=True,
            networks=networks,
            add_hosts=add_hosts,
            pull="never",
            stream=True,
        ):
            if source == "stdout":
                stdout += line
    except DockerException as e:
        if e.return_code == 125:
            raise
        return False, e.stderr or ""
    return True, stdout.decode(errors="replace")


def check_llm() -> LlmCheck:
    """
    Check that a container reaches the model server at LLM_BASE_URL.

    Returns:
        LlmCheck: The URL, whether it answered with a model list, the cause of a
        failure and the model IDs.

    Raises:
        DockerException: When Docker cannot start the check container.
    """
    url = llm_base_url().rstrip("/")
    ok, output = _run_wget(f"{url}/models")
    if not ok:
        return LlmCheck(
            url=url, ok=False, cause=explain_failure(output, url), models=[]
        )
    models = parse_models(output)
    if models is None:
        return LlmCheck(
            url=url,
            ok=False,
            cause=(
                f"{url}/models answered, but not with an OpenAI model list. "
                "LLM_BASE_URL should be the server's OpenAI-compatible base URL."
            ),
            models=[],
        )
    return LlmCheck(url=url, ok=True, cause=None, models=models)
