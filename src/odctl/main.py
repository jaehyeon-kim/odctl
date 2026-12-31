import functools
import logging
from pathlib import Path
from typing import Callable, List, Optional, Tuple

import typer
from rich.markup import escape
from typer.core import TyperGroup

from odctl import config, reports, ui
from odctl.image_versions import ImageVersionError, version_for
from odctl.docker import (
    compose_project,
    compose_service,
    find_unpublished_images,
    get_declared_volumes,
    get_managed_containers,
    get_project_name,
    get_stack_details,
    get_volume_names,
    is_docker_running,
    launch_stack,
    pull_stack_images,
    resolve_image_tag,
    stop_stack,
)
from odctl.logs import LogsError, UnknownServiceError, get_managed_logs
from odctl.projects import recreate_managed_containers, restart_managed_containers
from odctl.planner import (
    build_execution_plan,
    expand_plan_dependencies,
    warn_unreachable_profiles,
)
from odctl.workspace import (
    check_workspace_path,
    get_cli_version,
    get_workspace_dir,
    init_workspace,
    default_tag_to_cli_version,
    stale_workspace_tag,
)

_JSON_HELP = "Print the output as JSON, for scripts and AI assistants."


def _stops_on_input_errors(command: Callable) -> Callable:
    """
    Make a command report a file it cannot read, or an image version it cannot use, and exit 1.

    `load_registry` and `read_compose` raise UnreadableFileError with a message that
    names the file and the reason, and `version_for` raises ImageVersionError with one
    that names the key, such as DESFLOW_VERSION, so the command prints that message instead of a
    traceback. Any other exception raises as itself.
    The MCP server calls the command functions directly, and gets the same exit.

    Args:
        command (Callable): The command function.

    Returns:
        Callable: The command, with the same signature for Typer.
    """

    @functools.wraps(command)
    def run(*args, **kwargs):
        try:
            return command(*args, **kwargs)
        except (config.UnreadableFileError, ImageVersionError) as e:
            ui.print_error(str(e))
            raise typer.Exit(1)

    return run


class _OdctlGroup(TyperGroup):
    """
    The command group of odctl.

    The `main` callback prints the stale-workspace warning before Click parses a
    command's own options, so the group looks for `--json` in the command's arguments
    first and sends warnings and errors to stderr when it finds it. It does the same
    for `mcp`, whose stdout carries the protocol: a warning printed there would reach
    the client as a line that is not a message.
    """

    def resolve_command(self, ctx, args):
        """
        Choose where warnings and errors go, then resolve the command.

        Args:
            ctx (click.Context): The context of the group.
            args (List[str]): The arguments that follow the group's own options.

        Returns:
            The command name, the command and the arguments left for the command.
        """
        ui.set_json_output("--json" in args or args[:1] == ["mcp"])
        ctx.call_on_close(lambda: ui.set_json_output(False))
        return super().resolve_command(ctx, args)


app = typer.Typer(
    cls=_OdctlGroup,
    name="odctl",
    help="""
[bold cyan]odctl[/bold cyan]: run an open data stack on your machine, with its services
already connected, from one command.

Commands list the profiles, start and stop them with Docker Compose, and show
what is running.
""",
    no_args_is_help=True,
    rich_markup_mode="rich",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# View all profiles and exposed ports[/dim]\n
  $ [bold cyan]odctl list -d[/bold cyan]\n\n
  [dim]# See exactly what the kafka-lite profile provisions[/dim]\n
  $ [bold cyan]odctl explain kafka-lite[/bold cyan]\n\n
  [dim]# Launch specific profiles and their dependencies[/dim]\n
  $ [bold cyan]odctl up flink-lite kafka-lite spark-lite[/bold cyan]\n\n
  [dim]# Complete teardown and wipe all data[/dim]\n
  $ [bold cyan]odctl down --all --volumes[/bold cyan]
""",
)


@app.callback(invoke_without_command=True)
def main(
    ctx: typer.Context,
    verbose: bool = typer.Option(
        False,
        "--verbose",
        help="Enable debug-level logging across all commands.",
        rich_help_panel="Global Options",
    ),
    workspace: Optional[Path] = typer.Option(
        None,
        "--workspace",
        "-w",
        help="Path to the odctl workspace directory (default: ./.odctl).",
        rich_help_panel="Global Options",
    ),
):
    """
    Set up logging and the workspace before any command runs.

    It also sets TAG to the CLI version when no workspace sets it, and warns when the
    workspace was made by another odctl version.
    \f
    Args:
        ctx (typer.Context): The Typer context; its `obj` gets the global options.
        verbose (bool): Log at debug level instead of warning level.
        workspace (Optional[Path]): The workspace folder to use instead of `./.odctl`.
    """
    logging.basicConfig(
        level=logging.DEBUG if verbose else logging.WARNING,
        format="%(levelname)s %(name)s: %(message)s",
        force=True,
    )
    config.set_workspace_override(workspace)
    ctx.obj = {"verbose": verbose, "workspace": workspace}
    default_tag_to_cli_version()

    # Every command except init reads the workspace, so an old one changes what
    # list, explain and info show as well as what up starts. init is how it is fixed.
    if ctx.invoked_subcommand not in (None, "init"):
        stale = stale_workspace_tag()
        if stale:
            ui.print_info(
                f"⚠️  .odctl/.env sets TAG={stale}, but this is odctl {get_cli_version()}. "
                "The workspace keeps the old profiles, images and compose files. Run "
                "`odctl init --force` to move it to this version (it resets local edits).",
                style="yellow",
            )


def _require_docker() -> None:
    """
    Stop the command when Docker is not reachable.

    Raises:
        typer.Exit: With code 1, after the error, when Docker does not answer.
    """
    if not is_docker_running():
        ui.print_error("Docker is not reachable.")
        raise typer.Exit(1)


@app.command(
    name="list",
    rich_help_panel="Inspection & Info",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# View all basic profiles[/dim]\n
  $ [bold cyan]odctl list[/bold cyan]\n\n
  [dim]# View profiles, underlying services, and ports[/dim]\n
  $ [bold cyan]odctl list -d[/bold cyan]
""",
)
@app.command(name="ls", hidden=True)
def list_profiles(
    details: bool = typer.Option(
        False,
        "--details",
        "-d",
        help="Inspect docker-compose files to show exact services and exposed host ports.",
    ),
    json_output: bool = typer.Option(False, "--json", help=_JSON_HELP),
):
    """
    List all available profiles and their capabilities.

    A [bold]profile[/bold] is a specific capability or technology (for example, `kafka-lite`, `spark-lite`, `airflow`)
    provided by the Open Data Stack. This command lists them alongside their parent stack.
    \f
    Args:
        details (bool): Also read the compose files to show each profile's services and host ports.
        json_output (bool): Print the profiles as JSON, always with their services and ports.

    Raises:
        typer.Exit: With code 1 when the registry cannot be read, when a compose file
            cannot be read with `--details` or `--json`, or, with `--json`, when the
            registry lists an unknown dependency.
    """
    try:
        profiles = reports.build_profiles(
            with_starts=json_output, with_services=details or json_output
        )
        if json_output:
            ui.print_json(sorted(profiles, key=lambda p: p.profile))
        else:
            ui.print_profile_table(profiles, details)
    except Exception as e:
        ui.print_error(str(e))
        raise typer.Exit(1)


@app.command(
    rich_help_panel="Inspection & Info",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# See what the Spark profile provisions[/dim]\n
  $ [bold cyan]odctl explain spark-lite[/bold cyan]
""",
)
def explain(
    profile: str = typer.Argument(
        ...,
        help="The target profile to inspect (for example, 'airflow', 'kafka-lite').",
    ),
    json_output: bool = typer.Option(False, "--json", help=_JSON_HELP),
):
    """
    Explain the details, services, images, and dependencies of a profile.

    Displays a detailed breakdown of what a profile provisions, its container images,
    exposed host ports, and any prerequisite profiles it depends on.
    \f
    Args:
        profile (str): The profile to describe.
        json_output (bool): Print the details as JSON.

    Raises:
        typer.Exit: With code 1 when the registry has no such profile or lists an unknown
            dependency, or when the compose file cannot be read.
    """
    try:
        details = reports.build_profile_details(profile)
    except reports.UnknownProfileError:
        ui.print_error(f"Profile '{profile}' not found in registry.")
        raise typer.Exit(1)
    except ValueError as e:
        ui.print_error(str(e))
        raise typer.Exit(1)

    if json_output:
        ui.print_json(details)
    else:
        ui.print_explain_panel(details)


@app.command(
    rich_help_panel="Workspace",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Initialize a new workspace in ./.odctl/[/dim]\n
  $ [bold cyan]odctl init[/bold cyan]\n\n
  [dim]# Recreate workspace, overwriting any local changes[/dim]\n
  $ [bold cyan]odctl init --force[/bold cyan]\n\n
  [dim]# The same, without the prompt, as in a script[/dim]\n
  $ [bold cyan]odctl init --force --yes[/bold cyan]
""",
)
def init(
    force: bool = typer.Option(
        False,
        "--force",
        "-f",
        help="Wipe out the existing workspace and recreate it from scratch.",
    ),
    yes: bool = typer.Option(
        False,
        "--yes",
        "-y",
        help="Answer yes to the confirmation prompt, for scripts and CI.",
    ),
):
    """
    Initialize a local .odctl workspace for custom configurations.

    Copies the bundled docker-compose files, configs, and `.env` template into a
    local `./.odctl/` directory. You can then edit these files directly to customize the stack.
    \f
    Args:
        force (bool): Replace an existing workspace with a fresh copy, which resets local edits.
        yes (bool): Skip the confirmation prompt of `--force`.

    Raises:
        typer.Exit: With code 1 when the workspace path is a file, or a folder that
            holds files and no `registry.yml`.
    """
    workspace = get_workspace_dir()
    try:
        check_workspace_path(workspace)
    except ValueError as e:
        ui.print_error(str(e))
        raise typer.Exit(1)
    if force and not yes and workspace.exists():
        typer.confirm(
            f"⚠️  This will remove {workspace}/ and wipe out local modifications. Are you sure?",
            abort=True,
        )
    init_workspace(force=force)
    ui.print_success(
        f"Workspace initialized! You can now edit any file in {get_workspace_dir()}/"
    )


@app.command(
    rich_help_panel="Cluster Lifecycle",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Pre-fetch images for all profiles[/dim]\n
  $ [bold cyan]odctl pull --all[/bold cyan]\n\n
  [dim]# Pre-fetch images just for Flink and Kafka[/dim]\n
  $ [bold cyan]odctl pull flink-lite kafka-lite[/bold cyan]
""",
)
@_stops_on_input_errors
def pull(
    profiles: Optional[List[str]] = typer.Argument(
        None, help="Specific profiles to pull images for."
    ),
    all: bool = typer.Option(
        False,
        "--all",
        "-a",
        help="Pull images for ALL available profiles in the registry.",
    ),
):
    """
    Pre-fetch Docker images without starting the containers.

    Useful for downloading heavy images (like Spark, Flink, Kafka) ahead of time,
    or for fetching a tag that changed in the registry before launching.
    \f
    Args:
        profiles (Optional[List[str]]): The profiles whose images to pull, with their dependencies.
        all (bool): Pull the images of every profile in the registry.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable, a pull fails, or a
            desflow or ag-ui-kit profile has no usable version.
    """
    _require_docker()

    execution_plan = build_execution_plan(profiles, all, resolve_deps=True)
    ui.print_info("📥 Pre-fetching Docker images...")

    with version_for(execution_plan, pull=True):
        for file, profs in execution_plan.items():
            ui.print_info(
                f"Fetching images for [yellow]{escape(file)}[/yellow]...", style="white"
            )
            try:
                pull_stack_images(file, profs)
            except Exception as e:
                ui.print_error(
                    f"Failed to pull images for {file}",
                    details=ui.format_docker_error(e),
                )
                raise typer.Exit(1)
    ui.print_success("All images pulled successfully!")


@app.command(
    rich_help_panel="Cluster Lifecycle",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Launch Clickhouse, Flink, and their dependencies[/dim]\n
  $ [bold cyan]odctl up ch-lite flink-lite[/bold cyan]\n\n
  [dim]# Preview what would be launched for Airflow[/dim]\n
  $ [bold cyan]odctl up airflow --dry-run[/bold cyan]\n\n
  [dim]# Pull the images again before launching[/dim]\n
  $ [bold cyan]odctl up kafka-lite --pull[/bold cyan]
""",
)
@_stops_on_input_errors
def up(
    profiles: List[str] = typer.Argument(
        ...,
        help="One or more profiles to launch (for example, 'ch-lite', 'kafka-lite').",
    ),
    dry_run: bool = typer.Option(
        False,
        "--dry-run",
        help="Preview the execution plan without actually starting anything.",
    ),
    pull: bool = typer.Option(
        False,
        "--pull",
        help="Pull the images again before starting, to fetch a tag that changed in the registry.",
    ),
):
    """
    Launch Open Data profiles.

    Resolves dependencies for the requested profiles and brings up the required
    Docker Compose stacks in the correct topological order.

    Refuses to start if the images for the resolved TAG are not published,
    naming the tag rather than leaving Docker to report a missing manifest.
    Warns about any service whose declared profile belongs to another compose
    file, since the planner will never start it.
    \f
    Args:
        profiles (List[str]): The profiles to start; their dependencies start first.
        dry_run (bool): Print the plan without starting anything.
        pull (bool): Pull the images again before starting each compose file.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable, an image for TAG is not
            published, a desflow or ag-ui-kit profile has no usable version, or a
            compose file fails to start.
    """
    if not dry_run:
        _require_docker()

    plan = build_execution_plan(profiles, resolve_deps=True)
    # A profile resolves to one file. A service elsewhere declaring it is never
    # started and nothing else says so, which is how fluss ran with no ZooKeeper.
    warn_unreachable_profiles()
    if dry_run:
        ui.print_dry_run(plan)
        return

    # odctl tags the images it builds with its own version, so a CLI version
    # whose images are not published cannot start anything. Say that here, where
    # the expected tag can be named, rather than leaving Docker to report a
    # missing manifest for one service.
    unpublished = find_unpublished_images(plan)
    if unpublished:
        listed = "\n".join(f"  {reference}" for reference in unpublished)
        ui.print_error(
            f"No published image for TAG={resolve_image_tag()}.",
            details=(
                f"Absent from the registry:\n{listed}\n\n"
                "odctl builds these images at its own version. "
                "Set TAG to a published version in .odctl/.env, "
                "or move the CLI to a version whose images exist."
            ),
        )
        raise typer.Exit(1)

    with version_for(plan, pull=pull):
        for file, profs in plan.items():
            is_base = any(x in profs for x in ui.INFRASTRUCTURE_PROFILES)
            prefix = "🧱 Infrastructure" if is_base else "🚀 Target"

            if pull:
                ui.print_info(
                    f"📥 Pulling images for {prefix} ([cyan]{escape(', '.join(profs))}[/cyan])..."
                )
                try:
                    pull_stack_images(file, profs)
                except Exception as e:
                    ui.print_error(
                        f"Failed to pull images for {file}",
                        details=ui.format_docker_error(e),
                    )
                    raise typer.Exit(1)

            ui.print_info(
                f"⚙️  Launching {prefix} ([cyan]{escape(', '.join(profs))}[/cyan])..."
            )
            try:
                launch_stack(file, profs)
            except Exception as e:
                ui.print_error(
                    f"Failed to start {file}",
                    details=ui.format_docker_error(e),
                    show_tip=True,
                )
                raise typer.Exit(1)

    ui.print_success("All requested profiles successfully started!")


_DEPS_FILE = "compose-deps.yml"


def _shared_deps_are_idle(
    torn_down: dict, deps_stopped: Optional[List[str]] = None
) -> bool:
    """Report whether the shared deps project is safe to remove.

    The deps project owns the ``odctl`` network and the shared JAR volume, so it
    may only go once no other profile has a container left. Containers are listed
    including exited ones, so a stopped-but-present service still counts as in
    use, and deps itself is excluded because its init container always exits.

    The services of ``torn_down`` do not count, so the answer is the same before
    their containers are removed, as in a dry run, and after. A container of another
    profile of the deps file, such as a deps-shared a workspace adds, counts unless
    the teardown stops that profile too.

    Args:
        torn_down (dict): The plan being stopped, or just stopped. Its services are
            not counted, and its files are not consulted.
        deps_stopped (Optional[List[str]]): The deps file's profiles other than deps
            that the teardown stops; None is none.

    Returns:
        bool: True when nothing outside deps, ``torn_down`` and ``deps_stopped``
        has a container.
    """
    if _DEPS_FILE in torn_down:
        return False

    # Why: a service is named within its project, and two files can share a name
    stopping = {
        (get_project_name(file), service)
        for file, profs in torn_down.items()
        for service in get_stack_details(file, profs).names
    }
    declared = build_execution_plan(None, True, resolve_deps=False)
    others = {file: profs for file, profs in declared.items() if file != _DEPS_FILE}
    deps_running = [
        p
        for p in declared.get(_DEPS_FILE, [])
        if p != "deps" and p not in (deps_stopped or [])
    ]
    if deps_running:
        others[_DEPS_FILE] = deps_running
    for container in get_managed_containers(others):
        if (compose_project(container), compose_service(container)) not in stopping:
            return False
    return True


def _teardown_of_all(plan: dict, volumes: bool) -> dict:
    """Keep the profiles of an `--all` plan that a teardown has something to remove for.

    Args:
        plan (dict): The plan of every profile, compose file to profiles.
        volumes (bool): The teardown also removes volumes, so a profile that declares
            named volumes stays even with no container.

    Returns:
        dict: Compose file to the profiles that have a container, or named volumes
            when `volumes` is set.
    """
    existing_services = set()
    for c in get_managed_containers(plan):
        svc = compose_service(c)
        if svc:
            existing_services.add(svc)

    active_plan = {}
    for file, profs in plan.items():
        active_profs = []
        for p in profs:
            details = get_stack_details(file, [p])
            if any(s in existing_services for s in details.names) or (
                volumes and details.volumes
            ):
                active_profs.append(p)
        if active_profs:
            active_plan[file] = active_profs
    return active_plan


def removes_everything(profiles: List[str]) -> bool:
    """Tell whether a named teardown with `--volumes` removes all that `--all --volumes` does.

    `odctl down --all --volumes` asks before it removes the data of every profile.
    `odctl down <profiles> --volumes` asks the same question when this holds, and a
    caller that cannot ask, such as the MCP server, refuses the call.

    The deps profile is left out of both sides. `--all` always keeps it, because it
    declares the shared jar volume, while a named teardown with `--volumes` removes
    it anyway once no other profile has a container. Another profile of the deps
    file, such as a deps-extra a workspace adds, counts when it owns something of its
    own: a container, or a named volume other than deps', by Docker name.

    Args:
        profiles (List[str]): The profiles the teardown names.

    Returns:
        bool: True when the named profiles, with their dependencies, include every
            profile `--all --volumes` would stop, other than deps, and that is at
            least one.

    Raises:
        typer.Exit: With code 1 when a profile is unknown.
    """
    every = _teardown_of_all(build_execution_plan(None, True, resolve_deps=False), True)
    named = expand_plan_dependencies(
        build_execution_plan(profiles, False, resolve_deps=False)
    )
    left_out = {"deps"}
    others = [p for p in every.get(_DEPS_FILE, []) if p != "deps"]
    if others:
        declared = get_declared_volumes(_DEPS_FILE)

        def volume_names(profs: List[str]) -> set:
            keys = get_stack_details(_DEPS_FILE, profs).volumes
            return {declared.get(k, k) for k in keys}

        shared = volume_names(["deps"])
        left_out |= {
            p
            for p in others
            if volume_names([p]) <= shared
            and not get_managed_containers({_DEPS_FILE: [p]})
        }
    every_profile = {p for profs in every.values() for p in profs if p not in left_out}
    named_profiles = {p for profs in named.values() for p in profs if p not in left_out}
    return bool(every_profile) and every_profile <= named_profiles


# A dry run without Docker cannot tell whether other profiles still use the shared jar
# volume, so the deps file's line says so.
_DEPS_UNCHECKED = ", only if no other profile has a container (Docker is not reachable, so this was not checked)"


def _deps_join_note(
    plan: dict, all: bool, reachable: bool, deps_stopped: Optional[List[str]] = None
) -> Optional[str]:
    """Decide whether a dry run of a teardown with `--volumes` adds the deps file.

    A named teardown also removes the shared jar volume once no other profile has a
    container. When Docker is not reachable the answer is not known, and since a
    dry run of a named teardown needs no Docker, the deps file is added with that
    said.

    Args:
        plan (dict): The teardown plan, without the deps file unless `all` is set.
        all (bool): True for `--all`, whose plan already holds the deps file.
        reachable (bool): Whether Docker answers.
        deps_stopped (Optional[List[str]]): The deps file's profiles other than deps
            that the teardown stops, as `_shared_deps_are_idle` takes them.

    Returns:
        Optional[str]: None when the deps file does not join, "" when it does, and
            the note to print beside deps when it might.
    """
    if all or _DEPS_FILE in plan:
        return None
    if not reachable:
        return _DEPS_UNCHECKED
    return "" if _shared_deps_are_idle(plan, deps_stopped) else None


def _own_volume_profiles(deps_others: List[str], rest: List[str]) -> List[str]:
    """Pick the deps file's other profiles that are stopped with their volumes.

    `down --volumes` removes only the volumes of the active profiles' services
    (Compose v5, `WithoutUnnecessaryResources`), so for such profiles, such as a
    deps-extra a workspace adds, it never removes the shared jar volume. They are
    stopped by a call of their own, which Compose refuses when a profile in it
    depends on one left out of it, or one left out depends on it.

    Args:
        deps_others (List[str]): Profiles of the deps file other than deps.
        rest (List[str]): The profiles of the deps file the other call stops.

    Returns:
        List[str]: Those of `deps_others` that mount no volume, by Docker name, that
        deps or a profile of the other call mounts, since Docker keeps a volume a
        container still holds, and that no profile outside them depends on or is
        needed by.
    """

    def needs(profiles: List[str]) -> set:
        if not profiles:
            return set()
        return set(expand_plan_dependencies({_DEPS_FILE: profiles})[_DEPS_FILE])

    declared = get_declared_volumes(_DEPS_FILE)

    def names(profiles: List[str]) -> set:
        keys = get_stack_details(_DEPS_FILE, profiles).volumes
        return {declared.get(key, key) for key in keys}

    shared = names(["deps"])
    own = {p for p in deps_others if not names([p]) & shared}
    while True:
        others = rest + [p for p in deps_others if p not in own]
        held = names(others) if others else set()
        kept = {
            p
            for p in own
            if needs([p]) <= own and p not in needs(others) and not names([p]) & held
        }
        if kept == own:
            return [p for p in deps_others if p in own]
        own = kept


def _dry_run_volumes(
    plan: dict,
    reachable: bool,
    deps_groups: Optional[List[Tuple[List[str], str]]] = None,
) -> dict:
    """List the volumes a teardown with `--volumes` removes, for the dry run.

    These are the named volumes of the plan's services, which `stop_stack` removes
    for each file, and the unnamed volumes of the containers it stops, which
    `docker compose down --volumes` removes too. Docker names each container's
    mounts, so a container with unnamed volumes gets one line with their number; in
    the deps file these are the containers of `deps_groups`. Only the named volumes
    that exist are listed. When Docker is not reachable, each file with containers
    to stop says its unnamed volumes were not checked.

    Args:
        plan (dict): The teardown plan, with the deps file when the teardown stops it.
        reachable (bool): Whether Docker answers.
        deps_groups (Optional[List[Tuple[List[str], str]]]): The deps file's profiles
            whose volumes go, each group with the note printed after its volumes,
            such as `_DEPS_UNCHECKED`; None lists none of the deps file's volumes.

    Returns:
        dict: Compose file to the volumes to remove, each as the text printed after
            `Remove Volume:`.
    """
    existing = get_volume_names() if reachable else None
    removed = {}
    for file, profs in plan.items():
        # Services mount a volume by its key, and Docker lists it by its name.
        declared = get_declared_volumes(file)
        groups = (deps_groups or []) if file == _DEPS_FILE else [(profs, "")]
        lines: List[str] = []
        for group, suffix in groups:
            keys = get_stack_details(file, group).volumes
            names = [declared.get(key, key) for key in keys]
            if existing is not None:
                names = [name for name in names if name in existing]
            lines += [f"{n}{suffix}" for n in names if f"{n}{suffix}" not in lines]
        # Why: Compose removes the unnamed volumes of every container it removes
        # with `--volumes`, which in the deps file are those of the groups
        stopped = list(dict.fromkeys(p for group, _ in groups for p in group))
        if stopped and not reachable:
            lines.append(
                "the unnamed volumes of the stopped containers, if any "
                "(Docker is not reachable, so this was not checked)"
            )
        elif stopped:
            for container in sorted(
                get_managed_containers({file: stopped}), key=lambda c: c.name
            ):
                unnamed = [
                    m
                    for m in container.mounts
                    if m.type == "volume" and m.name not in declared.values()
                ]
                if unnamed:
                    lines.append(
                        f"{len(unnamed)} unnamed volume(s) of {container.name}"
                    )
        removed[file] = lines
    return removed


@app.command(
    rich_help_panel="Cluster Lifecycle",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Stop specific profile(s)[/dim]\n
  $ [bold cyan]odctl down kafka-lite[/bold cyan]\n\n
  [dim]# Stop all running profiles[/dim]\n
  $ [bold cyan]odctl down --all[/bold cyan]\n\n
  [dim]# Complete teardown and wipe all data[/dim]\n
  $ [bold cyan]odctl down --all -v[/bold cyan]\n\n
  [dim]# The same, without the prompt, as in a script[/dim]\n
  $ [bold cyan]odctl down --all -v --yes[/bold cyan]
""",
)
@_stops_on_input_errors
def down(
    profiles: Optional[List[str]] = typer.Argument(
        None, help="Specific profiles to stop."
    ),
    all: bool = typer.Option(False, "--all", "-a", help="Stop ALL running profiles."),
    volumes: bool = typer.Option(
        False,
        "--volumes",
        "-v",
        help="Also remove the volumes of the stopped containers, named and unnamed, and the shared jar volume once no other profile uses it.",
    ),
    dry_run: bool = typer.Option(
        False,
        "--dry-run",
        help="Preview the teardown plan, with the volumes `--volumes` would remove, without stopping anything.",
    ),
    yes: bool = typer.Option(
        False,
        "--yes",
        "-y",
        help="Answer yes to the confirmation prompt, for scripts and CI.",
    ),
):
    """
    Stop and remove profile containers and networks.

    Tears down the requested profiles. Data kept inside a container is removed with it.
    Unnamed volumes stay on disk, unused.
    Use [bold red]--volumes[/bold red] to also remove the volumes, such as the shared jar volume.
    \f
    Args:
        profiles (Optional[List[str]]): The profiles to stop.
        all (bool): Stop every running profile.
        volumes (bool): Also remove the volumes of the stopped services.
        dry_run (bool): Print the teardown plan, with the volumes `--volumes`
            would remove, without stopping anything.
        yes (bool): Skip the confirmation prompt of `--all --volumes`, and of
            `--volumes` with profiles that cover every profile with data.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable, except for a dry run of
            named profiles, or a compose file fails to stop.
    """
    # `--all` needs Docker to know which profiles have containers, so its dry run
    # does too.
    needs_docker = not dry_run or all
    if needs_docker:
        _require_docker()

    # Naming every profile with `--volumes` removes the same data as `--all --volumes`.
    if (
        volumes
        and not dry_run
        and not yes
        and (all or removes_everything(profiles or []))
    ):
        typer.confirm(
            "⚠️  This will destroy ALL profiles and WIPE ALL DATA. Are you sure?",
            abort=True,
        )

    plan = build_execution_plan(profiles, all, resolve_deps=False)

    if all:
        plan = _teardown_of_all(plan, volumes)

    # Widen after the running-state filter, not inside it, so a teardown that
    # names profiles directly is validated the same way `--all` is. Without
    # this, `odctl down catalog` hands compose a project where catalog's
    # depends_on points at a postgres that the profile filter removed.
    plan = expand_plan_dependencies(plan)

    plan = dict(reversed(list(plan.items())))

    # A named deps follows the rule of a named teardown below: its shared jar volume
    # goes only once no other profile has a container. Another profile a workspace
    # adds to the deps file, such as deps-extra, has its own volumes removed, because
    # `down --volumes` removes only the volumes of the profiles it is given; it
    # follows deps' rule only when it mounts one of deps' volumes.
    deps_profiles: List[str] = [] if all else plan.pop(_DEPS_FILE, [])
    deps_named = "deps" in deps_profiles
    deps_others = [p for p in deps_profiles if p != "deps"]
    own = (
        _own_volume_profiles(deps_others, ["deps"] if deps_named else [])
        if volumes and deps_others
        else []
    )
    shared_others = [p for p in deps_others if p not in own]

    if dry_run:
        removed = None
        if volumes:
            reachable = is_docker_running()
            note = _deps_join_note(plan, all, reachable, deps_others)
            groups: List[Tuple[List[str], str]] = []
            if all:
                groups.append((plan.get(_DEPS_FILE, []), ""))
            if note is not None:
                # A named deps is stopped in every case, so only its volume carries
                # the note.
                plan[_DEPS_FILE] = ["deps"] if deps_named else [f"deps{note}"]
                groups.append((["deps"] + shared_others, note))
            if own:
                groups.append((own, ""))
            if own and _DEPS_FILE not in plan:
                plan[_DEPS_FILE] = ["deps"] if deps_named else []
            removed = _dry_run_volumes(plan, reachable, groups)
        if deps_named and _DEPS_FILE not in plan:
            plan[_DEPS_FILE] = ["deps"]
        if deps_others:
            plan[_DEPS_FILE] = plan.get(_DEPS_FILE, []) + deps_others
        ui.print_dry_run(plan, is_teardown=True, volumes=removed)
        return

    for file, profs in plan.items():
        ui.print_info(f"🛑 Stopping [cyan]{escape(', '.join(profs))}[/cyan]...")
        try:
            stop_stack(file, profs, remove_volumes=volumes)
        except Exception as e:
            ui.print_error(f"Failed to stop {file}", details=ui.format_docker_error(e))
            raise typer.Exit(1)

    # `--all` already carries deps in its plan. A named teardown does not, so
    # `odctl down kafka-lite -v` used to leave the init container, the odctl
    # network and the shared JAR volume behind: a wipe that did not wipe. Remove
    # them here, but only once nothing else is running, since every other profile
    # attaches to that network and mounts that volume.
    idle = volumes and not all and _shared_deps_are_idle(plan, deps_others)
    if idle or deps_profiles:
        calls = []
        if own and not idle:
            calls.append((own, True))
            rest = (["deps"] if deps_named else []) + shared_others
        else:
            rest = (["deps"] if idle or deps_named else []) + deps_others
        if rest:
            calls.append((rest, idle))
        for stopped, remove in calls:
            ui.print_info(f"🛑 Stopping [cyan]{escape(', '.join(stopped))}[/cyan]...")
            try:
                stop_stack(_DEPS_FILE, stopped, remove_volumes=remove)
            except Exception as e:
                ui.print_error("Failed to stop deps", details=ui.format_docker_error(e))
                raise typer.Exit(1)
        if volumes and not idle:
            ui.print_info(
                "The shared jar volume odctl-shared-deps stays, because other "
                "profiles still have containers that use it.",
                style="yellow",
            )

    ui.print_success("Teardown complete.")


@app.command(
    name="ps",
    rich_help_panel="Inspection & Info",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Show all running containers managed by odctl[/dim]\n
  $ [bold cyan]odctl ps --all[/bold cyan]\n\n
  [dim]# Show containers just for specific profiles[/dim]\n
  $ [bold cyan]odctl ps kafka-lite spark-lite[/bold cyan]
""",
)
@_stops_on_input_errors
def ps(
    profiles: Optional[List[str]] = typer.Argument(
        None, help="Specific profiles to inspect."
    ),
    all: bool = typer.Option(
        False, "--all", "-a", help="Show all containers managed by odctl."
    ),
    json_output: bool = typer.Option(False, "--json", help=_JSON_HELP),
):
    """
    List Docker containers managed by the Open Data Stack.

    Filters out system containers and only shows those belonging to requested profiles.
    \f
    Args:
        profiles (Optional[List[str]]): The profiles whose containers to show.
        all (bool): Show every container that odctl manages.
        json_output (bool): Print the containers and active profiles as JSON.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable.
    """
    _require_docker()

    report = reports.build_ps(profiles, all)
    if json_output:
        ui.print_json(report)
    else:
        ui.print_ps_table(report)


@app.command(name="info", rich_help_panel="Inspection & Info")
def info(
    json_output: bool = typer.Option(False, "--json", help=_JSON_HELP),
):
    """
    Show the odctl version, whether Docker is reachable and, with `--json`, the image tag, the workspace and odctl's own images.
    \f

    Args:
        json_output (bool): Print the report as JSON, with the tag, the workspace and the images.

    Raises:
        typer.Exit: With code 1 when `--json` is set and the registry or a compose file
            cannot be read.
    """
    try:
        report = reports.build_info(include_images=json_output)
    except config.UnreadableFileError as e:
        ui.print_error(str(e))
        raise typer.Exit(1)
    if json_output:
        ui.print_json(report)
    else:
        ui.print_package_info(report)


@app.command(
    name="logs",
    rich_help_panel="Management",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Tail the last 50 lines of all Flink containers and follow live[/dim]\n
  $ [bold cyan]odctl logs flink-lite -n 50 -f[/bold cyan]\n\n
  [dim]# View logs strictly for the JobManager service[/dim]\n
  $ [bold cyan]odctl logs flink-lite -s jobmanager[/bold cyan]\n\n
  [dim]# Show logs with timestamps for the last 10 minutes[/dim]\n
  $ [bold cyan]odctl logs kafka-lite --since 10m -t[/bold cyan]
""",
)
@_stops_on_input_errors
def logs(
    profiles: List[str] = typer.Argument(..., help="Profiles to fetch logs for."),
    service: Optional[str] = typer.Option(
        None,
        "--service",
        "-s",
        help="Filter to a specific compose service (Use 'odctl ps' to find names).",
    ),
    follow: bool = typer.Option(
        False, "--follow", "-f", help="Follow log output in real-time."
    ),
    tail: str = typer.Option(
        "all", "--tail", "-n", help="Number of lines to show from the end of the logs."
    ),
    timestamps: bool = typer.Option(
        False, "--timestamps", "-t", help="Show timestamps."
    ),
    since: Optional[str] = typer.Option(
        None,
        "--since",
        help="Show logs since timestamp or relative (for example '42m').",
    ),
    until: Optional[str] = typer.Option(
        None, "--until", help="Show logs before a timestamp or relative."
    ),
):
    """
    Fetch the logs of containers managed by specific profiles.
    \f

    Args:
        profiles (List[str]): The profiles whose logs to show.
        service (Optional[str]): Show only this compose service.
        follow (bool): Keep streaming new lines until Ctrl+C.
        tail (str): How many lines to show from the end of each log.
        timestamps (bool): Show a timestamp on each line.
        since (Optional[str]): Show lines after this time, absolute or relative such as `42m`.
        until (Optional[str]): Show lines before this time, absolute or relative.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable, no compose file of the
            profiles defines `service`, or `docker compose logs` fails.
    """
    _require_docker()

    plan = expand_plan_dependencies(build_execution_plan(profiles, resolve_deps=False))
    try:
        get_managed_logs(
            execution_plan=plan,
            follow=follow,
            tail=tail,
            timestamps=timestamps,
            since=since,
            until=until,
            service=service,
        )
    except UnknownServiceError as e:
        ui.print_error(str(e))
        raise typer.Exit(1)
    except LogsError as e:
        ui.print_error(str(e), details=ui.format_docker_error(e.error))
        raise typer.Exit(1)


@app.command(name="restart", rich_help_panel="Management")
@_stops_on_input_errors
def restart(profiles: List[str] = typer.Argument(..., help="Profiles to restart.")):
    """
    Restart one or more specific profiles.
    \f

    Args:
        profiles (List[str]): The profiles whose containers to restart.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable or a compose file fails
            to restart.
    """
    _require_docker()

    plan = expand_plan_dependencies(build_execution_plan(profiles, resolve_deps=False))
    ui.print_step("Restarting containers...")
    for file, profs in plan.items():
        ui.print_info(f"Restarting [yellow]{escape(file)}[/yellow]...", style="white")
        try:
            restart_managed_containers({file: profs})
        except Exception as e:
            ui.print_error(
                f"Failed to restart {file}", details=ui.format_docker_error(e)
            )
            raise typer.Exit(1)
    ui.print_success("Restart complete.")


@app.command(name="recreate", rich_help_panel="Management")
@_stops_on_input_errors
def recreate(
    profiles: List[str] = typer.Argument(..., help="Profiles to recreate."),
    pull: bool = typer.Option(False, "--pull", help="Pull images before recreating."),
):
    """
    Replace one or more profiles' containers, applying compose file changes.
    \f

    Args:
        profiles (List[str]): The profiles whose containers to replace.
        pull (bool): Pull the images again before replacing the containers.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable, a desflow or ag-ui-kit
            profile has no usable version, or a compose file fails to recreate. The files printed
            before it were already replaced.
    """
    _require_docker()

    plan = expand_plan_dependencies(build_execution_plan(profiles, resolve_deps=False))
    ui.print_step("Recreating containers...")
    ui.print_info(
        "Recreating replaces the containers. Data inside them is lost; PostgreSQL, SeaweedFS, ClickHouse with its Keeper, and Fluss's ZooKeeper keep their volumes, Label Studio keeps its files in label-studio-data, and ag-ui-kit its apps and conversations in ag-ui-kit-data.",
        style="yellow",
    )
    with version_for(plan, pull=pull):
        for file, profs in plan.items():
            ui.print_info(
                f"Recreating [yellow]{escape(file)}[/yellow]...", style="white"
            )
            try:
                recreate_managed_containers({file: profs}, pull=pull)
            except Exception as e:
                ui.print_error(
                    f"Failed to recreate {file}", details=ui.format_docker_error(e)
                )
                raise typer.Exit(1)
    ui.print_success("Recreate complete.")


check_app = typer.Typer(
    help="Check that the stack's containers reach what they depend on.",
    no_args_is_help=True,
)
app.add_typer(check_app, name="check", rich_help_panel="Inspection & Info")


@check_app.command(
    name="llm",
    epilog="""
[bold underline]Examples:[/bold underline]\n
  [dim]# Check the model server at LLM_BASE_URL from a container[/dim]\n
  $ [bold cyan]odctl check llm[/bold cyan]
""",
)
def check_llm(
    json_output: bool = typer.Option(False, "--json", help=_JSON_HELP),
):
    """
    Check that containers reach the model server at LLM_BASE_URL, and list its models.
    \f

    A short-lived `alpine:3.24` container on the `odctl` network requests
    `<LLM_BASE_URL>/models`, with `host.docker.internal:host-gateway` when
    ODCTL_HOST_GATEWAY is true, as the services that call the server get it.

    Args:
        json_output (bool): Print the URL, the result, the cause and the models as JSON.

    Raises:
        typer.Exit: With code 1 when Docker is not reachable, cannot start the
            container, or the server cannot be reached.
    """
    from python_on_whales.exceptions import DockerException

    from odctl.llm import check_llm as run_check

    _require_docker()
    try:
        report = run_check()
    except DockerException as e:
        ui.print_error(
            "Docker could not pull the check image or start its container.",
            details=ui.format_docker_error(e),
        )
        raise typer.Exit(1)
    if json_output:
        ui.print_json(report)
    elif report.ok:
        ui.print_success(
            f"{escape(report.url)} answered with {len(report.models)} models: "
            f"{escape(', '.join(report.models)) or 'none'}"
        )
    else:
        ui.print_error(f"{report.url} cannot be reached from a container.")
        ui.print_info(escape(report.cause or ""), style="yellow")
    if not report.ok:
        raise typer.Exit(1)


@app.command(name="mcp", rich_help_panel="Management")
def mcp(
    allow_changes: bool = typer.Option(
        False,
        "--allow-changes",
        help="Also serve `up` and `down`, which start and stop profiles.",
    ),
):
    """
    Serve odctl's commands to an AI agent as MCP tools over stdio.
    \f

    The tools `list`, `explain`, `ps`, `info` and `logs` only read. `up` and `down`
    change what runs, so they are served only with `--allow-changes`, an option that
    shows in the client's configuration. An environment variable left set in a shell
    could allow changes with nobody seeing it.

    Args:
        allow_changes (bool): Also serve the tools `up` and `down`.

    Raises:
        typer.Exit: With code 1 when the `mcp` extra is not installed.
    """
    try:
        from odctl.mcp_server import build_server
    except ImportError:
        ui.print_error(
            'The MCP server needs the mcp extra: uv tool install "odctl[mcp]"'
        )
        raise typer.Exit(1)

    build_server(allow_changes).run()


if __name__ == "__main__":
    app()
