import hashlib
import json
import os
import re
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any, Dict, List, NamedTuple, Optional, Set, Tuple

from python_on_whales import DockerClient
from python_on_whales.client_config import ClientNotFoundError, ParsingError
from python_on_whales.exceptions import DockerException

from odctl.config import (
    UnreadableFileError,
    expand,
    get_active_dir,
    get_compose_path,
    read_env_file,
    read_yaml,
)


def create_client(
    compose_file: str | None = None, profiles: List[str] | None = None
) -> DockerClient:
    """
    Create a Docker client that naturally honors the system's Docker context.

    A client for a compose file runs it as the project `get_project_name` names, so
    a COMPOSE_PROJECT_NAME in the shell or in `.env` cannot merge every file into one
    project: `--project-name` takes precedence over it (Docker docs, "Specify a
    project name").

    Args:
        compose_file (str, optional): The name of the compose file, such as
            'compose-kafka.yml'. Defaults to None, for a client with no project.
        profiles (List[str], optional): A list of compose profiles to activate. Defaults to None.

    Returns:
        DockerClient: An initialized python-on-whales Docker client.

    Raises:
        ValueError: If the compose file cannot be read.
    """
    kwargs: Dict[str, Any] = {}

    if "DOCKER_HOST" in os.environ:
        kwargs["host"] = os.environ["DOCKER_HOST"]

    if compose_file:
        kwargs["compose_files"] = [str(get_compose_path(compose_file))]
        override = host_gateway_override(compose_file)
        if override:
            kwargs["compose_files"].append(str(override))
        kwargs["compose_project_name"] = get_project_name(compose_file)

    if profiles:
        kwargs["compose_profiles"] = profiles

    return DockerClient(**kwargs)


# Global client used for basic checks
client = create_client()

# What a python-on-whales call raises when Docker cannot answer it (0.81.0): each runs
# the docker binary and parses its JSON. DockerException is a non-zero exit,
# ClientNotFoundError a missing binary and OSError one that cannot run (utils.run,
# client_config.py); ValueError is JSON or a pydantic model that does not parse, and
# ParsingError the same for an inspect result.
_DOCKER_ERRORS = (
    DockerException,
    ClientNotFoundError,
    OSError,
    ValueError,
    ParsingError,
)


def is_docker_running() -> bool:
    """
    Check if the Docker daemon is reachable.

    Returns:
        bool: True if the Docker engine responds to system info requests, False otherwise.
    """
    try:
        # Why: python-on-whales has no ping call; info needs a reply from the daemon
        client.system.info()
        return True
    except _DOCKER_ERRORS:
        return False


def read_compose(compose_filename: str) -> Dict[str, Any]:
    """
    Read a compose file of the active directory.

    Args:
        compose_filename (str): The name of the compose file, such as 'compose-kafka.yml'.

    Returns:
        Dict[str, Any]: The file's content. Its `services` entry, when present, maps
        each service name to a mapping.

    Raises:
        UnreadableFileError: As `Cannot read <file>: <reason>`, when the file is missing, is not
            valid YAML, or its top level, its services or one of them is not a mapping.
    """
    compose = read_yaml(get_compose_path(compose_filename), compose_filename)
    if not isinstance(compose, dict):
        raise UnreadableFileError(
            f"Cannot read {compose_filename}: its top level is not a mapping."
        )
    services = compose.get("services")
    if services is None:
        services = {}
    if not isinstance(services, dict):
        raise UnreadableFileError(
            f"Cannot read {compose_filename}: its services are not a mapping."
        )
    for name, service in services.items():
        if not isinstance(service, dict):
            raise UnreadableFileError(
                f"Cannot read {compose_filename}: the service '{name}' is not a mapping."
            )
    return compose


# The service key that marks a service as one that calls a model server on the host,
# and the entry Docker Engine needs to resolve host.docker.internal for it. Compose
# accepts an `x-` key in a service and ignores it.
HOST_GATEWAY_MARKER = "x-odctl-host-gateway"
HOST_GATEWAY_ENTRY = "host.docker.internal:host-gateway"


def host_gateway_enabled() -> bool:
    """
    Tell whether ODCTL_HOST_GATEWAY is true, in the shell or in `.env`.

    The value is read as Compose reads the compose files' variables
    (`interpolation_env`), so the shell overrides `.env`.

    Returns:
        bool: True when the value is `true`, in any case.
    """
    return interpolation_env().get("ODCTL_HOST_GATEWAY", "").strip().lower() == "true"


def host_gateway_override(compose_file: str) -> Optional[Path]:
    """
    Write the compose override that maps host.docker.internal to the host.

    Docker Desktop and OrbStack resolve host.docker.internal in every container.
    Docker Engine on Linux resolves it only for a container started with
    `extra_hosts: host.docker.internal:host-gateway`. On an engine inside a virtual
    machine, host-gateway is an address in that machine, so the entry could replace
    a working built-in name with one that never reaches the host. So the entry is
    added only when ODCTL_HOST_GATEWAY is true, to the services the file marks with
    `x-odctl-host-gateway: true`, through a second compose file that Compose merges
    over the first.

    The override lives in the user's cache folder, `$XDG_CACHE_HOME/odctl` or
    `~/.cache/odctl`, which other users cannot write to, as they can to a shared
    `/tmp`. Its subfolder is named after the workspace path, so two workspaces never
    share one, and the file takes only the compose file's name, so an absolute
    path in the registry cannot point it at the compose file itself. The file is
    written whole to a new name and then renamed over the old one, so a Compose
    call that reads it at the same time never sees part of it.

    Args:
        compose_file (str): The name of the compose file, such as 'compose-orch.yml'.

    Returns:
        Optional[Path]: The override file, or None when the flag is off or no
        service of the file is marked.

    Raises:
        UnreadableFileError: If the compose file cannot be read, or the override
            file cannot be written, as `Cannot write <file>: <reason>`.
    """
    if not host_gateway_enabled():
        return None
    services = read_compose(compose_file).get("services") or {}
    marked = sorted(
        name for name, spec in services.items() if spec.get(HOST_GATEWAY_MARKER) is True
    )
    if not marked:
        return None
    compose_path = get_compose_path(compose_file)
    # The XDG Base Directory spec says to ignore a relative XDG_CACHE_HOME.
    xdg_cache = os.environ.get("XDG_CACHE_HOME", "")
    cache = Path(xdg_cache) if os.path.isabs(xdg_cache) else Path.home() / ".cache"
    folder = hashlib.sha256(str(compose_path.parent.resolve()).encode()).hexdigest()
    override = cache / "odctl" / "host-gateway" / folder[:12] / compose_path.name
    # JSON is valid YAML, so the file needs no YAML writer.
    text = json.dumps(
        {"services": {name: {"extra_hosts": [HOST_GATEWAY_ENTRY]} for name in marked}},
        indent=2,
    )
    temporary = None
    try:
        override.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(
            "w", dir=override.parent, prefix=".override-", delete=False
        ) as new:
            temporary = new.name
            new.write(text)
        os.replace(temporary, override)
    except OSError as error:
        if temporary:
            Path(temporary).unlink(missing_ok=True)
        raise UnreadableFileError(
            f"Cannot write {override}: {error.strerror or error}"
        ) from error
    return override


def get_project_name(compose_filename: str) -> str:
    """
    Name the Compose project a compose file runs as, as Compose names it.

    That is the file's top-level `name:`, interpolated, or without one the name of
    the folder that holds the file. Compose then lower-cases it, keeps only a-z,
    0-9, `_` and `-`, and trims `_` and `-` from the start (compose-go
    loader/loader.go, `projectName` and `NormalizeProjectName`).

    Args:
        compose_filename (str): The name of the compose file.

    Returns:
        str: The project name.

    Raises:
        ValueError: If the compose file cannot be read.
    """
    compose = read_compose(compose_filename)
    name = expand(str(compose.get("name") or ""), interpolation_env())
    name = name or get_compose_path(compose_filename).parent.name
    return re.sub(r"[^a-z0-9_-]", "", name.lower()).lstrip("_-")


class ServiceDetails(NamedTuple):
    """
    One service of a compose file, as `get_stack_details` reads it.

    Attributes:
        name (str): The service name.
        image (Optional[str]): The image with compose variables expanded, or None
            when the service has no `image`.
        ports (List[str]): Its host port mappings as the file writes them, sorted,
            such as `${KAFKA_PORT:-9092}:9092`; a long-form entry is written as
            `published:target[/protocol]`.
    """

    name: str
    image: Optional[str]
    ports: List[str]


class StackDetails(NamedTuple):
    """
    The services and named volumes of some profiles of a compose file.

    Attributes:
        services (List[ServiceDetails]): The services, sorted by name.
        volumes (List[str]): The named volumes they mount, sorted, without the
            ones the file declares as external.
    """

    services: List[ServiceDetails]
    volumes: List[str]

    @property
    def names(self) -> List[str]:
        """The service names, sorted."""
        return [service.name for service in self.services]


def get_stack_details(compose_filename: str, profiles: List[str]) -> StackDetails:
    """
    Resolve services, host port mappings, images, and volumes via direct YAML parsing.

    A service with no `profiles` belongs to every profile of its file, because
    Compose starts it whatever profiles are active.

    Args:
        compose_filename (str): The name of the compose file to parse.
        profiles (List[str]): The active profiles to filter services by.

    Returns:
        StackDetails: The services, each with its image and ports, and the named
            volumes they mount.

    Raises:
        ValueError: If the compose file cannot be read.
    """
    compose_dict = read_compose(compose_filename)
    env = interpolation_env(compose_filename)

    services = []
    volumes = []

    # Parse the raw dictionary directly
    for svc_name, svc_data in (compose_dict.get("services") or {}).items():
        svc_profiles = svc_data.get("profiles")

        # Check if this service belongs to the profiles we are querying
        if svc_profiles and not any(p in profiles for p in svc_profiles):
            continue

        # Shown as it will run: `${TAG:-latest}` resolves the way compose
        # resolves it, which is the CLI version without a workspace.
        image = expand(svc_data["image"], env) if "image" in svc_data else None

        ports = []
        if "ports" in svc_data:
            for p in svc_data["ports"]:
                if isinstance(p, str):
                    ports.append(p)
                elif isinstance(p, dict) and "published" in p:
                    target = p.get("target", p["published"])
                    protocol = f"/{p['protocol']}" if p.get("protocol") else ""
                    ports.append(f"{p['published']}:{target}{protocol}")

        if "volumes" in svc_data:
            for v in svc_data["volumes"]:
                if isinstance(v, str):
                    # Compose interpolates the entry before it splits it, so
                    # `${PG_VOLUME:-pgdata}:/data` mounts the volume `pgdata`.
                    vol_name = expand(v, env).split(":")[0]
                    # Only track named volumes, ignore local host bind mounts (./, / or ~)
                    if not vol_name.startswith((".", "/", "~")):
                        volumes.append(vol_name)
                elif isinstance(v, dict) and v.get("type") == "volume":
                    source = v.get("source")
                    source = expand(source, env) if isinstance(source, str) else ""
                    if source:
                        volumes.append(source)

        services.append(ServiceDetails(svc_name, image, sorted(set(ports))))

    # Drop volumes the file declares as external. Compose never removes
    # those, so mounting one is not a reason to tear a profile down. Counting
    # them made `odctl down --all --volumes` select `catalog` purely because
    # it mounts the shared dependency volume, even when nothing of it ran.
    declared = compose_dict.get("volumes") or {}
    external = {
        name
        for name, spec in declared.items()
        if isinstance(spec, dict) and spec.get("external")
    }
    volumes = [v for v in volumes if v not in external]

    return StackDetails(
        sorted(services, key=lambda service: service.name), sorted(set(volumes))
    )


# Images this project builds and publishes itself. They carry the CLI version as
# their tag, so a version whose build has not finished has no image to pull.
# Every other image in the compose files is a third-party one pinned to an exact
# upstream version, and those are never checked here.
ODCTL_IMAGE_PREFIX = "ghcr.io/jaehyeon-kim/odctl/"

# Registry replies that mean the tag is genuinely absent. Anything else, a DNS
# failure, a refused connection or a missing credential helper for instance,
# leaves the answer unknown, and an unknown answer must not stop a launch.
_ABSENT_MARKERS = ("manifest unknown", "no such manifest")


def interpolation_env(compose_filename: Optional[str] = None) -> Dict[str, str]:
    """
    Build the variable mapping compose uses to interpolate the compose files.

    Compose reads `.env` from the project directory, which is the directory
    holding the compose file, and lets the shell environment override it. For
    the values of a file, it also sets `COMPOSE_PROJECT_NAME` to the project the
    file runs as, over any value in the shell (compose-go loader/loader.go,
    `projectName`).

    Args:
        compose_filename (str, optional): The compose file whose values are
            expanded. Defaults to None, for a value that belongs to no file.

    Returns:
        Dict[str, str]: Variables from the active directory's `.env`, overridden
        by the current process environment.

    Raises:
        UnreadableFileError: If the compose file cannot be read.
    """
    env = read_env_file(get_active_dir() / ".env")
    env.update(os.environ)
    if compose_filename:
        env["COMPOSE_PROJECT_NAME"] = get_project_name(compose_filename)
    return env


def resolve_image_tag() -> str:
    """
    Resolve the tag the compose files will put on the images odctl builds.

    Returns:
        str: The value of TAG as compose resolves it, or 'latest' when unset.
    """
    return expand("${TAG:-latest}", interpolation_env())


def get_versioned_images(execution_plan: Dict[str, List[str]]) -> List[str]:
    """
    List the version-coupled image references an execution plan needs.

    Args:
        execution_plan (Dict[str, List[str]]): A mapping of compose files to target profiles.

    Returns:
        List[str]: Sorted, deduplicated references to images built by this
        project, with their variables already substituted.
    """
    references = set()

    for file, profiles in execution_plan.items():
        for service in get_stack_details(file, profiles).services:
            if service.image and service.image.startswith(ODCTL_IMAGE_PREFIX):
                references.add(service.image)

    return sorted(references)


def image_is_local(reference: str) -> bool:
    """
    Report whether an image is already on the Docker host.

    Args:
        reference (str): A full image reference.

    Returns:
        bool: True when the local daemon holds the image.
    """
    try:
        return bool(client.image.exists(reference))
    except _DOCKER_ERRORS:
        return False


def local_image_tags(repository: str) -> List[str]:
    """
    List the tags of a repository's images that are on the Docker host.

    Args:
        repository (str): An image name without a tag, such as
            `ghcr.io/jaehyeon-kim/desflow`.

    Returns:
        List[str]: The tags, in no order. Empty when there is none, or when Docker
        cannot answer.
    """
    try:
        images = client.image.list(repository)
        references = [tag for image in images for tag in image.repo_tags or []]
    except _DOCKER_ERRORS:
        return []
    prefix = f"{repository}:"
    return [ref.removeprefix(prefix) for ref in references if ref.startswith(prefix)]


def _registry_has_image(reference: str) -> Optional[bool]:
    """
    Ask the registry whether an image tag is published.

    Args:
        reference (str): A full image reference.

    Returns:
        Optional[bool]: True when the registry serves a manifest for it, False
        when the registry says the tag is absent, and None when the question
        could not be answered, which is what an offline machine returns.
    """
    try:
        client.manifest.inspect(reference)
        return True
    except _DOCKER_ERRORS as exc:
        text = f"{getattr(exc, 'stderr', '') or ''} {exc}".lower()
        if any(marker in text for marker in _ABSENT_MARKERS):
            return False
        return None


def find_unpublished_images(execution_plan: Dict[str, List[str]]) -> List[str]:
    """
    Find images an execution plan needs that neither Docker nor the registry has.

    An image already on the host is accepted without a registry call, so a
    machine with no network can still start a stack it has pulled before. A
    registry that cannot be reached leaves the answer unknown, and an unknown
    answer is treated as present so the launch proceeds and Docker reports
    whatever it finds.

    Args:
        execution_plan (Dict[str, List[str]]): A mapping of compose files to target profiles.

    Returns:
        List[str]: References the registry reported as absent, in sorted order.
    """
    candidates = [
        reference
        for reference in get_versioned_images(execution_plan)
        if not image_is_local(reference)
    ]
    if not candidates:
        return []

    # Each registry call is a network round trip of a second or more, so ask
    # about every image at once rather than one after another.
    with ThreadPoolExecutor(max_workers=len(candidates)) as pool:
        answers = list(pool.map(_registry_has_image, candidates))

    return [
        reference for reference, answer in zip(candidates, answers) if answer is False
    ]


def pull_stack_images(compose_filename: str, profiles: List[str]):
    """
    Pull required images for a specific stack.

    Args:
        compose_filename (str): The compose file defining the target stack.
        profiles (List[str]): The profiles indicating which services to pull.
    """
    stack_client = create_client(compose_filename, profiles)
    stack_client.compose.pull()


# Containers that do one job and exit, such as creating the SeaweedFS buckets.
# `docker compose up --wait` fails when a container it finds running exits during
# the wait, even with code 0. `recreate storage` returns while seaweed-init is
# still creating buckets, so an `up` straight after it failed until it finished.
_ONE_SHOT_CONTAINERS = ("seaweed-init",)


def wait_for_one_shot_containers():
    """Block until any one-shot container that is still running has exited."""
    for name in _ONE_SHOT_CONTAINERS:
        if (
            client.container.exists(name)
            and client.container.inspect(name).state.running
        ):
            client.container.wait(name)


def check_exit_codes(stack_client: DockerClient) -> None:
    """
    Fail when a container of an attached `compose up` exited with a code other than 0.

    Attached, Compose returns 0 whatever code a container exits with, unless it is
    told to abort on an exit (docker/compose v5.8.0 pkg/compose/up.go: the exit code
    is set only by the listeners of `--abort-on-container-exit`,
    `--abort-on-container-failure` and `--exit-code-from`). Those flags stop every
    other container of the file when the first one exits, so the exit codes are read
    from the containers instead.

    Args:
        stack_client (DockerClient): The client of the compose file just started.

    Raises:
        RuntimeError: Naming the container and its exit code.
    """
    for container in stack_client.compose.ps(all=True):
        state = container.state
        if not state.running and state.exit_code:
            raise RuntimeError(f"{container.name} exited with code {state.exit_code}.")


def launch_stack(compose_filename: str, profiles: List[str]):
    """
    Start the stack via docker compose up.

    If the 'deps' profile is active, this blocks until the ephemeral init container
    finishes. Otherwise, it detaches and waits for healthchecks.

    Args:
        compose_filename (str): The compose file defining the target stack.
        profiles (List[str]): The profiles to launch.
    """
    stack_client = create_client(compose_filename, profiles)

    # The 'deps' profile contains an ephemeral container that exits after copying files.
    # Docker Compose's --wait flag fails if it sees a container exit (even with code 0).
    if "deps" in profiles:
        # detach=False blocks until the init container gracefully finishes its job
        stack_client.compose.up(detach=False)
        check_exit_codes(stack_client)
    else:
        # For all other long-running services, we detach and wait for healthchecks
        wait_for_one_shot_containers()
        stack_client.compose.up(detach=True, wait=True)


def stop_stack(
    compose_filename: str, profiles: List[str], remove_volumes: bool = False
):
    """
    Stop and remove containers and networks for a stack.

    Args:
        compose_filename (str): The compose file defining the target stack.
        profiles (List[str]): The profiles to stop.
        remove_volumes (bool, optional): If True, destroys the named volumes of the
                                         stack and the unnamed volumes of its
                                         containers. Defaults to False.
    """
    stack_client = create_client(compose_filename, profiles)
    # volumes=True removes the named volumes defined in the compose file and the
    # unnamed volumes of the containers it stops.
    # remove_orphans catches containers whose service no longer exists in the
    # compose file, which teardown would otherwise leave running forever: an
    # upgrade that drops or renames a service (ch-init-lite in 0.2.0, the
    # flink1-* services in 0.3.0) leaves the old container holding its name.
    stack_client.compose.down(volumes=remove_volumes, remove_orphans=True)


def get_declared_volumes(compose_filename: str) -> Dict[str, str]:
    """
    Map each volume a compose file declares, external ones too, to its Docker name.

    A service mounts a volume by its key, and Docker lists it by its name. A mount
    of one of these is a named volume. Any other volume a container mounts is an
    unnamed one, which Docker creates from the image's `VOLUME` line.

    The name is the entry's `name:`, interpolated as Compose does, because a
    workspace file can build it from variables. Without `name:`, Compose names the
    volume `<project>_<key>`, from the project name `get_project_name` gives, or
    `<key>` when the volume is external.

    Args:
        compose_filename (str): The name of the compose file to parse.

    Returns:
        Dict[str, str]: Each volume's key to its Docker name.

    Raises:
        ValueError: If the compose file cannot be read.
    """
    compose = read_compose(compose_filename)
    env = interpolation_env(compose_filename)
    project = get_project_name(compose_filename)
    names = {}
    for key, spec in (compose.get("volumes") or {}).items():
        name = spec.get("name") if isinstance(spec, dict) else None
        external = isinstance(spec, dict) and spec.get("external")
        if name:
            names[key] = expand(str(name), env)
        elif external or not project:
            names[key] = key
        else:
            names[key] = f"{project}_{key}"
    return names


def get_volume_names() -> set:
    """
    Fetch the names of the volumes that exist, as `docker volume ls` lists them.

    Returns:
        set: The volume names.
    """
    return {volume.name for volume in client.volume.list()}


def _labels(container: Any) -> Dict[str, str]:
    """A container's labels; python-on-whales gives `config` or `labels` as None when absent."""
    config = container.config
    return config.labels if config and config.labels else {}


def compose_service(container: Any) -> str:
    """
    Name the Compose service a container runs.

    Args:
        container (Any): A python-on-whales container.

    Returns:
        str: Its `com.docker.compose.service` label, or "" when it has none.
    """
    return _labels(container).get("com.docker.compose.service", "")


def compose_project(container: Any) -> str:
    """
    Name the Compose project a container belongs to.

    Args:
        container (Any): A python-on-whales container.

    Returns:
        str: Its `com.docker.compose.project` label, or "" when it has none.
    """
    return _labels(container).get("com.docker.compose.project", "")


def get_managed_containers(execution_plan: Dict[str, List[str]]) -> List[Any]:
    """
    Fetch Docker containers matching the requested execution plan.

    Args:
        execution_plan (Dict[str, List[str]]): A mapping of compose files to target profiles.

    A container counts when its Compose project is the project of one of the plan's
    files, as `get_project_name` names it, and its service is one of that file's. A
    workspace file can set its own `name:`, so the project need not start with
    `odctl-`.

    Returns:
        List[Any]: A list of python-on-whales Container objects managed by the ODCTL stack.

    Raises:
        ValueError: If a compose file of the plan cannot be read.
    """
    targets: Set[Tuple[str, str]] = set()
    for file, profs in execution_plan.items():
        project = get_project_name(file)
        # Re-using your existing parser to know exactly which services to look for
        services = get_stack_details(file, profs).names
        targets.update((project, service) for service in services)

    all_containers = client.container.list(all=True)
    managed_containers = []

    for c in all_containers:
        # The project and the service must both be those of one file of the plan.
        if (compose_project(c), compose_service(c)) in targets:
            managed_containers.append(c)

    return managed_containers
