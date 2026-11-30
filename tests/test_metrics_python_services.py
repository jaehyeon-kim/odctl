"""Metrics settings for Spark, MLflow, Feast and Airflow.

Each service exposes metrics to the telemetry profile without an extra container:
Spark through its PrometheusServlet sink, MLflow and Feast through their own
Prometheus endpoints, and Airflow by pushing OTLP to the telemetry collector.
These checks pin the settings in the compose files. Nothing here needs Docker.
"""

import yaml

from odctl.config import get_internal_resources_dir

RESOURCES = get_internal_resources_dir()


def _services(name):
    return yaml.safe_load((RESOURCES / name).read_text())["services"]


def test_spark_mounts_the_prometheus_servlet_config():
    for name, service in _services("compose-spark.yml").items():
        assert (
            "./spark/metrics.properties:/opt/spark/conf/metrics.properties:ro"
            in service["volumes"]
        ), name
    config = (RESOURCES / "spark" / "metrics.properties").read_text()
    assert (
        "*.sink.prometheusServlet.class=org.apache.spark.metrics.sink.PrometheusServlet"
        in config
    )
    assert "master.sink.prometheusServlet.path=/metrics/master/prometheus" in config
    assert (
        "applications.sink.prometheusServlet.path=/metrics/applications/prometheus"
        in config
    )


def test_mlflow_exposes_prometheus_metrics():
    assert (
        "--expose-prometheus" in _services("compose-mlops.yml")["mlflow"]["command"][-1]
    )


def test_feast_serve_enables_its_metrics_server():
    assert "--metrics" in _services("compose-mlops.yml")["feast-serve"]["command"]


def test_feast_vector_is_scraped_and_on_the_feast_dashboard():
    """feast-vector serves the same metrics as feast-serve; feast-registry has none,
    because Feast 0.68.0's serve_registry has no --metrics option (cli/serve.py)."""
    assert "--metrics" in _services("compose-mlops.yml")["feast-vector"]["command"]
    config = yaml.safe_load((RESOURCES / "prometheus" / "prometheus.yml").read_text())
    jobs = {job["job_name"]: job for job in config["scrape_configs"]}
    assert jobs["feast-vector"]["static_configs"] == [
        {"targets": ["feast-vector:8000"]}
    ]
    assert "feast-registry" not in jobs
    dashboard = (RESOURCES / "grafana" / "dashboards" / "feast.json").read_text()
    assert 'job=\\"feast-serve\\"' not in dashboard
    assert 'job=~\\"$job\\"' in dashboard
    assert '"allValue": "feast-serve|feast-vector"' in dashboard


def test_airflow_pushes_otlp_to_the_telemetry_collector():
    env = _services("compose-orch.yml")["airflow"]["environment"]
    assert env["AIRFLOW__METRICS__OTEL_ON"] == "True"
    assert (
        env["OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"] == "http://otel-lgtm:4318/v1/metrics"
    )
    assert "AIRFLOW__METRICS__OTEL_HOST" not in env


def test_airflow_quiets_the_otlp_exporter_through_its_logging_config():
    service = _services("compose-orch.yml")["airflow"]
    module = "odctl_log_config"
    assert (
        service["environment"]["AIRFLOW__LOGGING__LOGGING_CONFIG_CLASS"]
        == f"{module}.LOGGING_CONFIG"
    )
    assert (
        f"./airflow/{module}.py:/opt/airflow/config/{module}.py:ro"
        in service["volumes"]
    )
    source = (get_internal_resources_dir() / "airflow" / f"{module}.py").read_text()
    assert '"opentelemetry.exporter.otlp.proto.http.metric_exporter"' in source
