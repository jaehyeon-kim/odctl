"""The versions of the desflow and ag-ui-kit images, which odctl does not pin.

A key in the shell or in `.odctl/.env`, such as DESFLOW_VERSION, fixes the version.
Without it, a command that creates the package's containers or pulls their image asks
PyPI for the newest release, and one that creates containers falls back to the newest
image on the machine. The image is never `latest`: Docker does not pull a tag it already
has, so a cached `latest` would keep running an old release.
"""

import http.client
import json
import os
import re
import urllib.request
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Dict, Iterator, List, Optional, Tuple

from rich.markup import escape

from odctl import ui
from odctl.docker import interpolation_env, local_image_tags, read_compose

# Seconds without an answer from PyPI, for the connection and for each read.
LOOKUP_TIMEOUT = 5
_VERSION_PATTERN = re.compile(r"(\d+)\.(\d+)\.(\d+)((a|b|rc|\.post|\.dev)\d+)*")
# A version without a suffix ranks 0: pre-releases come before it, a post-release after.
_SUFFIX_RANK = {".dev": -4, "a": -3, "b": -2, "rc": -1, ".post": 1}


class ImageVersionError(ValueError):
    """No usable version of an image. The message names the reason and the key."""


class VersionLookupError(ImageVersionError):
    """PyPI gave no version. `reason` is the cause alone, without the advice."""

    def __init__(self, reason: str, advice: str):
        super().__init__(f"{reason}. {advice}")
        self.reason = reason


def _numbers(version: str) -> Optional[Tuple[int, ...]]:
    """Return the first three numbers of a version, or None when it is not one."""
    match = _VERSION_PATTERN.fullmatch(version)
    return tuple(map(int, match.groups()[:3])) if match else None


def _order(version: str) -> Tuple[Optional[Tuple[int, ...]], List[Tuple[int, int]]]:
    suffixes = re.findall(r"(a|b|rc|\.post|\.dev)(\d+)", version)
    ranks = [(_SUFFIX_RANK[name], int(number)) for name, number in suffixes]
    return _numbers(version), [*ranks, (0, 0)]


@dataclass(frozen=True)
class PackageImage:
    """
    A package on PyPI whose releases also publish an image with the same version.

    Attributes:
        name (str): The name on PyPI.
        version_key (str): The key in `.env` or the shell that fixes the version.
        image (str): The repository of the image, without a tag.
        minimum (str): The first release whose image the profiles can run.
        needs (str): The start of the sentence about `minimum`, up to the verb.
        kind (str): What a release below `minimum` does not have, for messages.
        article (str): The word before the name in a sentence, `a` or `an`.
    """

    name: str
    version_key: str
    image: str
    minimum: str
    needs: str
    kind: str
    article: str = "a"

    @property
    def _how_to_fix(self) -> str:
        return f"Set {self.version_key} in .odctl/.env or in the shell"

    def _lookup_error(self, reason: str) -> VersionLookupError:
        example = f"{self.version_key}={self.minimum}"
        return VersionLookupError(reason, f"{self._how_to_fix}, for example {example}.")

    def _is_supported(self, version: str) -> bool:
        """Tell whether a release has an image, from its first three numbers."""
        numbers, minimum = _numbers(version), _numbers(self.minimum)
        return numbers is not None and minimum is not None and numbers >= minimum

    def newest_version(self) -> str:
        """
        Ask PyPI for the newest release that has an image.

        PyPI's `info.version` is the newest release that is neither yanked nor a
        pre-release (warehouse legacy/api/json.py, `latest_release_factory`). Both
        packages upload to PyPI only after their image is published, so the image of
        that version exists.

        Returns:
            str: The version, such as `1.6.0`.

        Raises:
            VersionLookupError: When PyPI does not answer in time or its answer holds
                no version.
            ImageVersionError: When the newest release has no image.
        """
        request = urllib.request.Request(
            f"https://pypi.org/pypi/{self.name}/json", headers={"User-Agent": "odctl"}
        )
        try:
            with urllib.request.urlopen(request, timeout=LOOKUP_TIMEOUT) as response:
                version = json.load(response)["info"]["version"]
        except (OSError, http.client.HTTPException) as e:
            # Why: a URLError holds the cause, such as a DNS failure, in `reason`
            reason = getattr(e, "reason", None) or str(e) or type(e).__name__
            raise self._lookup_error(
                f"PyPI did not give the newest {self.name} version: {reason}"
            ) from e
        except (ValueError, KeyError, TypeError) as e:
            raise self._lookup_error(
                f"PyPI's answer names no {self.name} version"
            ) from e
        if not isinstance(version, str) or not self._is_supported(version):
            raise ImageVersionError(
                f"The newest {self.name} release on PyPI is {version}, and {self.needs} "
                f"{self.minimum} or later, the first with {self.kind}. "
                f"{self._how_to_fix} once that version is released."
            )
        return version

    def newest_local_version(self) -> Optional[str]:
        """
        Find the newest image of the package on the Docker host.

        Returns:
            Optional[str]: Its version, or None when the host has no image with a
            version tag of `minimum` or later. A pre-release is older than its release,
            and a post-release is newer.
        """
        supported = filter(self._is_supported, local_image_tags(self.image))
        return max(supported, key=_order, default=None)

    def check_version(self, version: str) -> None:
        """
        Refuse a version that names no image, before Docker tries to pull it.

        Args:
            version (str): The value from the shell or `.env`.

        Raises:
            ImageVersionError: When it is not a version such as `1.6.0`, or is below the
                first release with an image.
        """
        if _numbers(version) is None:
            raise ImageVersionError(
                f"{self.version_key}={version} is not {self.article} {self.name} version such as "
                f"{self.minimum}. Leave it empty to use the newest release."
            )
        if not self._is_supported(version):
            sentence = self.needs[0].upper() + self.needs[1:]
            raise ImageVersionError(
                f"{self.version_key}={version} has no {self.kind.split(' ', 1)[1]}. "
                f"{sentence} {self.minimum} or later. Leave it empty to use the newest "
                "release."
            )

    def _is_used_by(self, execution_plan: Dict[str, List[str]]) -> bool:
        """Tell whether an image of the plan is tagged with the package's key.

        A workspace made before the package's profiles, or one that names its own
        image, has no such service, so its commands ask PyPI nothing.
        """
        uses_key = re.compile(rf"\$\{{?{self.version_key}\b")
        for file, profiles in execution_plan.items():
            for service in (read_compose(file).get("services") or {}).values():
                active = service.get("profiles")
                if active and not set(active) & set(profiles):
                    continue
                if uses_key.search(str(service.get("image") or "")):
                    return True
        return False

    def choose_version(self, pull: bool = False) -> str:
        """
        Choose the version that one command runs, and print where it came from.

        Args:
            pull (bool): The command pulls the image, so without an answer from PyPI it
                fails. Otherwise it uses the newest image on the machine, with a warning.

        Returns:
            str: The version that is set, or else the newest release.

        Raises:
            ImageVersionError: When the version set is not usable, or none is set and
                neither PyPI nor, without `pull`, the machine gives one.
        """
        version = interpolation_env().get(self.version_key, "")
        if version:
            self.check_version(version)
            return version
        try:
            version = self.newest_version()
        except VersionLookupError as e:
            local = None if pull else self.newest_local_version()
            if local is None:
                raise
            ui.print_info(
                f"⚠️  {escape(e.reason)}. Using {self.name} {local}, the newest image on "
                "this machine.",
                style="yellow",
            )
            return local
        ui.print_info(f"{self.name} {version} is the newest release on PyPI.")
        return version


DESFLOW = PackageImage(
    name="desflow",
    version_key="DESFLOW_VERSION",
    image="ghcr.io/jaehyeon-kim/desflow",
    minimum="1.6.0",
    needs="the desflow profiles need",
    kind="a server image",
)
AG_UI_KIT = PackageImage(
    name="ag-ui-kit",
    version_key="AG_UI_KIT_VERSION",
    image="ghcr.io/jaehyeon-kim/ag-ui-kit",
    minimum="0.7.0",
    needs="the ag-ui-kit profile needs",
    kind="a gallery settings file",
    article="an",
)
PACKAGES = (DESFLOW, AG_UI_KIT)


@contextmanager
def version_for(
    execution_plan: Dict[str, List[str]], pull: bool = False
) -> Iterator[None]:
    """
    Set the version keys for the Compose calls of one command.

    Compose inherits the environment, so the variables reach the compose files. They are
    set only while the command runs: the MCP server runs many commands in one process,
    and each looks the newest release up again. A plan without a service of either
    package changes nothing and asks PyPI nothing.

    Args:
        execution_plan (Dict[str, List[str]]): A mapping of compose files to target
            profiles.
        pull (bool): The command pulls the images (`PackageImage.choose_version`).

    Yields:
        None: While the variables are set.

    Raises:
        ImageVersionError: When a package of the plan has no usable version.
        UnreadableFileError: When a compose file of the plan cannot be read.
    """
    versions = {
        package.version_key: package.choose_version(pull)
        for package in PACKAGES
        if package._is_used_by(execution_plan)
    }
    before = {key: os.environ.get(key) for key in versions}
    os.environ.update(versions)
    try:
        yield
    finally:
        for key, value in before.items():
            if value is None:
                del os.environ[key]
            else:
                os.environ[key] = value
