import pytest
from pydantic import ValidationError

from odctl.registry import Registry, load_registry


def test_registry_pydantic_validation(mock_registry_data):
    """Ensures a populated Pydantic model instantiates flawlessly with correct types."""
    assert "infra" in mock_registry_data.stacks
    assert mock_registry_data.stacks["infra"].file == "compose-infra.yml"


def test_registry_from_before_1_0_still_loads():
    """A workspace registry.yml written by 0.10.0 or earlier keeps its capacities
    sections. They are no longer read, and must not stop the registry loading."""
    old = {
        "capacities": {"messaging": "event delivery pub sub"},
        "stacks": {
            "kafka": {
                "file": "compose-kafka.yml",
                "description": "Kafka",
                "profiles": ["kafka-lite"],
                "capacities": ["messaging"],
            }
        },
    }
    registry = Registry(**old)
    assert registry.stacks["kafka"].profiles == ["kafka-lite"]


def test_registry_validation_missing_fields():
    """Should catch formatting errors if critical keys are dropped from configuration."""
    bad_data = {
        "stacks": {
            "broken-stack": {
                # missing 'file' and 'profiles'
                "description": "Invalid stack configuration"
            }
        }
    }
    with pytest.raises(ValidationError):
        Registry(**bad_data)


def test_load_registry_file_not_found(mock_workspace, monkeypatch):
    """A missing registry file gives the one error every command reports."""
    path = mock_workspace / "ghost_registry.yml"
    monkeypatch.setattr("odctl.registry.get_registry_path", lambda: path)
    with pytest.raises(
        ValueError, match=f"^Cannot read {path}: the file does not exist"
    ):
        load_registry()


class TestUsageTextMatchesCompose:
    """
    registry.yml usage text is what `odctl explain` prints, so a wrong port is
    wrong advice. Nothing compared it against the compose files, which is how a
    wrong MLflow port shipped once and how the Alertmanager port stayed wrong
    from the day it was written.
    """

    @staticmethod
    def _resources():
        from pathlib import Path

        import odctl.config as config

        return Path(config.__file__).parent / "resources"

    def _load(self):
        from odctl.config import read_yaml

        root = self._resources()
        registry = read_yaml(root / "registry.yml", "registry.yml")
        composes = {p.name: read_yaml(p, p.name) for p in root.glob("compose-*.yml")}
        return root, registry, composes

    @staticmethod
    def _usage_entries(stack: dict) -> list:
        """Each usage text with the profiles it is for; a string is for every profile."""
        usage = stack.get("usage")
        if isinstance(usage, str):
            return [(list(stack.get("profiles") or []), usage)]
        if isinstance(usage, dict):
            return [([profile], text) for profile, text in usage.items()]
        return []

    @staticmethod
    def _published_ports(compose: dict, profile: str) -> set:
        """Host ports the compose file publishes for services in this profile."""
        ports = set()
        for svc in (compose.get("services") or {}).values():
            if not isinstance(svc, dict) or profile not in (svc.get("profiles") or []):
                continue
            for entry in svc.get("ports") or []:
                if isinstance(entry, str):
                    # Why: a port with no host part is published on a random port
                    parts = entry.split(":")
                    host = parts[-2] if len(parts) > 1 else ""
                elif isinstance(entry, dict):
                    host = str(entry.get("published", ""))
                else:
                    continue
                if host.isdigit():
                    ports.add(int(host))
        return ports

    def test_every_host_port_in_usage_text_is_published(self):
        import re

        _, registry, composes = self._load()
        wrong = []
        for stack in registry["stacks"].values():
            compose = composes.get(stack["file"])
            if compose is None:
                continue
            # Why: `odctl explain` prints a string usage for every profile of its
            # stack, so each profile must publish every port it names
            for profiles, text in self._usage_entries(stack):
                for profile in profiles:
                    published = self._published_ports(compose, profile)
                    for port in re.findall(r"127\.0\.0\.1:(\d+)", text or ""):
                        if int(port) not in published:
                            wrong.append(f"{profile}: usage says 127.0.0.1:{port}")
        assert not wrong, (
            "usage text names ports the profile does not publish: " + "; ".join(wrong)
        )

    def test_every_internal_hostname_in_usage_text_resolves(self):
        import re

        _, registry, composes = self._load()
        names = set()
        for compose in composes.values():
            for svc_name, svc in (compose.get("services") or {}).items():
                names.add(svc_name)
                if not isinstance(svc, dict):
                    continue
                if svc.get("container_name"):
                    names.add(svc["container_name"])
                networks = svc.get("networks")
                if isinstance(networks, dict):
                    for net in networks.values():
                        if isinstance(net, dict):
                            names.update(net.get("aliases") or [])

        unknown = []
        for stack in registry["stacks"].values():
            for profiles, text in self._usage_entries(stack):
                profile = ", ".join(profiles)
                for host in re.findall(
                    # A letter after the digits makes it a model, such as qwen3.5:4b
                    r"(?:https?://)?([a-z][a-z0-9.-]*):\d+(?![\da-z])",
                    text or "",
                ):
                    # Docker's own name for the machine it runs on
                    if host in ("127.0.0.1", "host.docker.internal"):
                        continue
                    if host not in names:
                        unknown.append(f"{profile}: {host}")
        assert not unknown, (
            "usage text names hosts no container provides: " + "; ".join(unknown)
        )
