# Pinned to 2.2, the newest minor with Kafka and JDBC connector releases. Keep it
# equal to FLINK_MINOR in deps/versions.env. See issue #9.
FROM flink:2.2.2-java17 AS build

USER root

RUN apt-get update \
    && apt-get install -y --no-install-recommends python3-dev python3-venv gcc g++

# PyFlink publishes no Linux arm64 wheel, so pip compiles it from source there. The
# version is that of the Flink in the base image, because the two must be equal.
#
# apache-flink-libraries brings a second copy of Flink's own jars, over 300 MB.
# PyFlink uses the Flink at FLINK_HOME, which the base image sets, so the jars are
# removed. The package stays, because it shares files with apache-flink.
RUN --mount=type=cache,target=/root/.cache/pip \
    FLINK_V="$(basename "$(ls /opt/flink/lib/flink-dist-*.jar)" .jar)" \
    && python3 -m venv /opt/python \
    && /opt/python/bin/pip install "apache-flink==${FLINK_V#flink-dist-}" \
    && cd /opt/python/lib/python3*/site-packages/pyflink \
    && rm -r lib opt plugins \
    && find /opt/python -name __pycache__ -prune -exec rm -rf {} +

FROM flink:2.2.2-java17

# Metadata Bindings for GHCR
LABEL org.opencontainers.image.source="https://github.com/jaehyeon-kim/odctl"
LABEL org.opencontainers.image.description="Flink for the Open Data Stack, with PyFlink."

USER root

# Flink loads libpython when a job sets python.execution-mode to thread.
RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 python3-venv libpython3.12t64 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build --chown=flink:flink /opt/python /opt/python

# Flink runs `python` for its Python functions, which this makes the one with PyFlink.
ENV PATH="/opt/python/bin:${PATH}"

# Revert to the user of the official Flink image
USER flink
