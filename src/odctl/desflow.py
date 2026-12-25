"""The version of the desflow image, which odctl does not pin in the compose file.

DESFLOW_VERSION, in the shell or in `.odctl/.env`, fixes the version. Without it, a
command that creates desflow's containers or pulls their image asks PyPI for the newest
release, and one that creates containers falls back to the newest image on the machine.
The image is never `latest`: Docker does not pull a tag it already has, so a cached
`latest` would keep running an old release.
"""

import http.client
import json
import os
import re
import urllib.request
from contextlib import contextmanager
from typing import Dict, Iterator, List, Optional, Tuple

from rich.markup import escape

from odctl import ui
from odctl.docker import interpolation_env, local_image_tags, read_compose

VERSION_KEY = "DESFLOW_VERSION"
IMAGE = "ghcr.io/jaehyeon-kim/desflow"
PYPI_URL = "https://pypi.org/pypi/desflow/json"
# Seconds without an answer from PyPI, for the connection and for each read.
LOOKUP_TIMEOUT = 5
# The first release with a server image on ghcr.io.
MINIMUM_VERSION = (1, 6, 0)

_MINIMUM_TEXT = ".".join(str(part) for part in MINIMUM_VERSION)
_HOW_TO_FIX = f"Set {VERSION_KEY} in .odctl/.env or in the shell"
_VERSION_PATTERN = re.compile(r"(\d+)\.(\d+)\.(\d+)((a|b|rc|\.post|\.dev)\d+)*")
# A version without a suffix ranks 0: pre-releases come before it, a post-release after.
_SUFFIX_RANK = {".dev": -4, "a": -3, "b": -2, "rc": -1, ".post": 1}
_USES_VERSION = re.compile(rf"\$\{{?{VERSION_KEY}\b")


class DesflowVersionError(ValueError):
    """No usable desflow version. The message names the reason and DESFLOW_VERSION."""


class DesflowLookupError(DesflowVersionError):
    """PyPI gave no version. `reason` is the cause alone, without the advice."""

    def __init__(self, reason: str):
        super().__init__(
            f"{reason}. {_HOW_TO_FIX}, for example {VERSION_KEY}={_MINIMUM_TEXT}."
        )
        self.reason = reason


def _is_supported(version: str) -> bool:
    """Tell whether a release has a server image, from its first three numbers."""
    match = _VERSION_PATTERN.fullmatch(version)
    if match is None:
        return False
    return tuple(int(part) for part in match.groups()[:3]) >= MINIMUM_VERSION


def newest_version() -> str:
    """
    Ask PyPI for the newest desflow release that has a server image.

    PyPI's `info.version` is the newest release that is neither yanked nor a
    pre-release (warehouse legacy/api/json.py, `latest_release_factory`). desflow
    uploads to PyPI only after its image is published, so the image of that version
    exists.

    Returns:
        str: The version, such as `1.6.0`.

    Raises:
        DesflowLookupError: When PyPI does not answer in time or its answer holds no
            version.
        DesflowVersionError: When the newest release has no server image.
    """
    request = urllib.request.Request(PYPI_URL, headers={"User-Agent": "odctl"})
    try:
        with urllib.request.urlopen(request, timeout=LOOKUP_TIMEOUT) as response:
            version = json.load(response)["info"]["version"]
    except (OSError, http.client.HTTPException) as e:
        # Why: a URLError holds the cause, such as a DNS failure, in `reason`
        reason = getattr(e, "reason", None) or str(e) or type(e).__name__
        raise DesflowLookupError(
            f"PyPI did not give the newest desflow version: {reason}"
        ) from e
    except (ValueError, KeyError, TypeError) as e:
        raise DesflowLookupError("PyPI's answer names no desflow version") from e
    if not isinstance(version, str) or not _is_supported(version):
        raise DesflowVersionError(
            f"The newest desflow release on PyPI is {version}, and the desflow "
            f"profiles need {_MINIMUM_TEXT} or later, the first with a server image. "
            f"{_HOW_TO_FIX} once that version is released."
        )
    return version


def newest_local_version() -> Optional[str]:
    """
    Find the newest desflow server image on the Docker host.

    Returns:
        Optional[str]: Its version, or None when the host has no image with a version
        tag of 1.6.0 or later. A pre-release is older than its release, and a
        post-release is newer.
    """

    def order(version: str) -> Tuple[Tuple[int, ...], List[Tuple[int, int]]]:
        match = _VERSION_PATTERN.fullmatch(version)
        assert match is not None
        suffixes = re.findall(r"(a|b|rc|\.post|\.dev)(\d+)", version)
        ranks = [(_SUFFIX_RANK[name], int(number)) for name, number in suffixes]
        return tuple(map(int, match.groups()[:3])), [*ranks, (0, 0)]

    return max(filter(_is_supported, local_image_tags(IMAGE)), key=order, default=None)


def check_version(version: str) -> None:
    """
    Refuse a DESFLOW_VERSION that names no server image, before Docker tries to pull it.

    Args:
        version (str): The value from the shell or `.env`.

    Raises:
        DesflowVersionError: When it is not a version such as `1.6.0`, or is below the
            first release with a server image.
    """
    if not _VERSION_PATTERN.fullmatch(version):
        raise DesflowVersionError(
            f"{VERSION_KEY}={version} is not a desflow version such as {_MINIMUM_TEXT}. "
            "Leave it empty to use the newest release."
        )
    if not _is_supported(version):
        raise DesflowVersionError(
            f"{VERSION_KEY}={version} has no server image. The desflow profiles need "
            f"{_MINIMUM_TEXT} or later. Leave it empty to use the newest release."
        )


def _uses_version(execution_plan: Dict[str, List[str]]) -> bool:
    """Tell whether an image of the plan is tagged with DESFLOW_VERSION.

    A workspace made before the desflow profiles, or one that names its own image, has
    no such service, so its commands ask PyPI nothing.
    """
    for file, profiles in execution_plan.items():
        for service in (read_compose(file).get("services") or {}).values():
            active = service.get("profiles")
            if active and not set(active) & set(profiles):
                continue
            if _USES_VERSION.search(str(service.get("image") or "")):
                return True
    return False


@contextmanager
def version_for(
    execution_plan: Dict[str, List[str]], pull: bool = False
) -> Iterator[None]:
    """
    Set DESFLOW_VERSION for the Compose calls of one command.

    Compose inherits the environment, so the variable reaches the compose file. It is
    set only while the command runs: the MCP server runs many commands in one process,
    and each looks the newest release up again. A plan without a desflow service
    changes nothing and asks PyPI nothing.

    Args:
        execution_plan (Dict[str, List[str]]): A mapping of compose files to target
            profiles.
        pull (bool): The command pulls the image, so without an answer from PyPI it
            fails. Otherwise it uses the newest image on the machine, with a warning.

    Yields:
        None: While the variable is set.

    Raises:
        DesflowVersionError: When the version set is not usable, or none is set and
            neither PyPI nor, without `pull`, the machine gives one.
        UnreadableFileError: When a compose file of the plan cannot be read.
    """
    if not _uses_version(execution_plan):
        yield
        return
    version = interpolation_env().get(VERSION_KEY, "")
    if version:
        check_version(version)
    else:
        try:
            version = newest_version()
            ui.print_info(f"desflow {version} is the newest release on PyPI.")
        except DesflowLookupError as e:
            local = None if pull else newest_local_version()
            if local is None:
                raise
            version = local
            ui.print_info(
                f"⚠️  {escape(e.reason)}. Using desflow {version}, the newest image on "
                "this machine.",
                style="yellow",
            )
    before = os.environ.get(VERSION_KEY)
    os.environ[VERSION_KEY] = version
    try:
        yield
    finally:
        if before is None:
            del os.environ[VERSION_KEY]
        else:
            os.environ[VERSION_KEY] = before
