"""The ingestion container of the metadata profile copies custom connectors from S3.

It runs the image's own entrypoint, which installs `_METADATA_PIP_DEPS`, and then a
bash command that runs `connector_sync.py` before Airflow starts and again in the
background. These checks pin what that relies on. Nothing here needs Docker.
"""

import re

import yaml

from odctl.config import get_internal_resources_dir


def _compose(name):
    return yaml.safe_load((get_internal_resources_dir() / name).read_text())


def _ingestion():
    return _compose("compose-metadata.yml")["services"]["openmetadata-ingestion"]


def test_the_server_and_ingestion_images_run_the_same_release():
    """OpenMetadata's server and ingestion run only as the same release. Renovate's
    group can still move them to different versions when one is published first."""
    services = _compose("compose-metadata.yml")["services"]
    tags = {
        services[name]["image"].rsplit(":", 1)[1]
        for name in ("openmetadata-server", "openmetadata-ingestion")
    }
    assert len(tags) == 1, tags


# The Elasticsearch image of docker/docker-compose-quickstart/docker-compose.yml in
# open-metadata/OpenMetadata at tag 2.1.1-release. Renovate does not update
# Elasticsearch, so a new OpenMetadata release is checked against its quickstart.
QUICKSTART_ELASTICSEARCH = "docker.elastic.co/elasticsearch/elasticsearch:9.3.0"


def test_elasticsearch_is_the_version_the_openmetadata_quickstart_runs():
    services = _compose("compose-metadata.yml")["services"]
    assert services["openmetadata-server"]["image"].endswith(":2.1.1")
    assert services["openmetadata-es"]["image"] == QUICKSTART_ELASTICSEARCH


def test_no_metadata_service_sets_the_airflow_lineage_backend():
    """Airflow 3, which the ingestion image runs, has no lineage backend, so the
    AIRFLOW__LINEAGE__* settings did nothing. Lineage goes over OpenLineage."""
    for name, service in _compose("compose-metadata.yml")["services"].items():
        env = service.get("environment") or {}
        keys = env if isinstance(env, dict) else [e.split("=", 1)[0] for e in env]
        assert not [k for k in keys if k.startswith("AIRFLOW__LINEAGE__")], name


def _command():
    return _ingestion()["command"][-1]


def test_ingestion_runs_the_image_entrypoint_then_a_bash_command():
    service = _ingestion()
    assert "entrypoint" not in service
    assert service["command"][:2] == ["bash", "-c"]


def test_connectors_are_copied_before_airflow_starts_and_the_loop_stays_behind():
    lines = _command().splitlines()
    once = lines.index("python /opt/odctl/connector_sync.py --once")
    loop = lines.index("python /opt/odctl/connector_sync.py &")
    start = lines.index("exec bash /opt/airflow/ingestion_dependency.sh")
    assert once < loop < start


def test_the_sync_script_is_mounted_from_the_workspace():
    mount = "./openmetadata/connector_sync.py:/opt/odctl/connector_sync.py:ro"
    assert _ingestion()["volumes"] == [mount]
    assert (
        get_internal_resources_dir() / "openmetadata" / "connector_sync.py"
    ).is_file()


def test_command_does_not_look_like_an_airflow_component_to_the_entrypoint():
    """The entrypoint waits for the Airflow database when this command names a
    component. The database settings only exist inside ingestion_dependency.sh."""
    component = r"(^|\s)(exec\s+)?airflow\s+(scheduler|dag-processor|triggerer|api-server)(\s|$)"
    assert not re.search(component, _command())


def test_connectors_folder_is_added_after_the_images_own_python_path():
    assert (
        'export PYTHONPATH="$${PYTHONPATH:+$$PYTHONPATH:}/opt/airflow/connectors"'
        in _command()
    )


def test_extra_packages_and_s3_settings_come_from_the_environment():
    env = _ingestion()["environment"]
    assert env["_PIP_ADDITIONAL_REQUIREMENTS"] == "${_METADATA_PIP_DEPS:-}"
    assert env["AWS_ACCESS_KEY_ID"] == "${AWS_ACCESS_KEY_ID:-user}"
    assert env["AWS_SECRET_ACCESS_KEY"] == "${AWS_SECRET_ACCESS_KEY:-password}"


def test_storage_creates_the_openmetadata_bucket():
    init = next(
        s
        for s in _compose("compose-infra.yml")["services"].values()
        if "BUCKETS=" in str(s.get("entrypoint", ""))
    )
    buckets = re.search(r"BUCKETS='([^']*)'", init["entrypoint"]).group(1).split()
    assert "openmetadata" in buckets


def test_metadata_starts_storage_with_it():
    registry = yaml.safe_load(
        (get_internal_resources_dir() / "registry.yml").read_text()
    )
    assert registry["stacks"]["metadata"]["depends_on"]["metadata"] == [
        "postgres",
        "storage",
    ]


def test_ingestion_is_healthy_only_once_the_openmetadata_plugin_answers():
    check = _ingestion()["healthcheck"]
    # The server deploys agents through the plugin, which can answer after Airflow.
    assert (
        "curl -fs http://localhost:8080/pluginsv2/api/v2/openmetadata/health"
        in check["test"][-1]
    )
    # 60 seconds of first copy, the pip install and the Airflow start.
    assert int(check["start_period"].rstrip("s")) >= 120


def test_a_one_shot_service_sets_autopilot_from_the_env_key():
    service = _compose("compose-metadata.yml")["services"]["openmetadata-init"]
    assert (
        service["environment"]["METADATA_AUTOPILOT"] == "${METADATA_AUTOPILOT:-false}"
    )
    assert service["profiles"] == ["metadata"]
    assert (
        service["depends_on"]["openmetadata-server"]["condition"] == "service_healthy"
    )
    assert service["image"] == _ingestion()["image"]
    assert "restart" not in service
    assert service["volumes"] == [
        "./openmetadata/openmetadata_init.py:/opt/odctl/openmetadata_init.py:ro"
    ]
    assert (
        get_internal_resources_dir() / "openmetadata" / "openmetadata_init.py"
    ).is_file()


def test_ingestion_waits_for_the_one_shot_service_to_complete():
    """Without a service that depends on it, `up --wait` fails when it exits."""
    depends = _ingestion()["depends_on"]
    assert depends["openmetadata-init"]["condition"] == "service_completed_successfully"


def test_the_server_adds_the_users_who_are_not_admins_once_then_starts():
    """The 2.1 server image runs as user 65532, who cannot write to conf/, so an
    edit in place (`sed -i`) fails there and the two users are never created."""
    server = _compose("compose-metadata.yml")["services"]["openmetadata-server"]
    flag, script = server["command"]
    assert flag == "-c"
    assert "sed -i" not in script
    # The image's entrypoint is /bin/bash. The copy is made from the image's file on
    # every start, so the line is added once, and the server starts with the copy.
    add, start = script.split(" && ")
    # $$ is a literal $ for Compose, so the server reads the variable itself.
    assert add == (
        "sed '/^  adminPrincipals:/a\\  testPrincipals: $${AUTHORIZER_TEST_PRINCIPALS:-[]}'"
        " conf/openmetadata.yaml > /tmp/openmetadata.yaml"
    )
    assert start == "exec ./bin/openmetadata-server-start.sh /tmp/openmetadata.yaml"


def test_the_four_logins_are_two_admins_and_two_users_who_are_not_admins():
    """OpenMetadata 2.1 takes each adminPrincipals entry whole as a user name, so
    "admin:password" created a user named "admin:password", and admin@odctl.io could
    not log in. A bare name gets the password "admin", which openmetadata-init
    changes to Passw0rd!. testPrincipals still reads name:password."""
    env = _compose("compose-metadata.yml")["services"]["openmetadata-server"][
        "environment"
    ]
    admins = env["AUTHORIZER_ADMIN_PRINCIPALS"]
    assert ":" not in admins
    assert admins == "[admin,user]"
    assert env["AUTHORIZER_TEST_PRINCIPALS"] == "[steward:Passw0rd!,viewer:Passw0rd!]"
