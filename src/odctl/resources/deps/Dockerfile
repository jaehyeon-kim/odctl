# ==========================================
# Stage 1: Source Builder (Aiven Connectors)
# ==========================================
FROM debian:bookworm-slim AS source-builder
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y openjdk-17-jdk git curl maven unzip && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY build_connectors.sh .
# Each Gradle stage has its own cache id. Stages 1 and 1b run at the same time,
# and with one shared cache the second waited for the first's journal lock and
# failed with "Timeout waiting to lock journal cache".
RUN --mount=type=cache,id=gradle-connectors,target=/root/.gradle \
    chmod +x build_connectors.sh && ./build_connectors.sh

# ==========================================
# Stage 1b: Source Builder (Iceberg REST catalog and Kafka Connect sink)
# ==========================================
# Apache publishes neither artifact for current releases: the REST fixture image
# stopped at 1.10.1, and the Kafka Connect runtime zip is not on Maven Central.
# Both are built from the Iceberg release tag that ICEBERG_V names, so they
# always match the client libraries the other stages fetch. version.txt is how
# Iceberg's own release builds set the version; without it a tag checkout is
# labelled as the next minor's SNAPSHOT.
FROM debian:bookworm-slim AS iceberg-builder
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y openjdk-17-jdk-headless git curl unzip && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY versions.env .
RUN --mount=type=cache,id=gradle-iceberg,target=/root/.gradle \
    . ./versions.env \
    && git clone --branch "apache-iceberg-${ICEBERG_V}" --depth 1 https://github.com/apache/iceberg.git \
    && cd iceberg \
    && echo "${ICEBERG_V}" > version.txt \
    && ./gradlew --no-daemon \
        :iceberg-open-api:shadowJar \
        :iceberg-kafka-connect:iceberg-kafka-connect-runtime:distZip \
    && mkdir -p /build/dist/iceberg-rest /build/dist/connect/iceberg-sink \
    && cp "open-api/build/libs/iceberg-open-api-test-fixtures-runtime-${ICEBERG_V}.jar" /build/dist/iceberg-rest/iceberg-rest-adapter.jar \
    && unzip -qq "kafka-connect/kafka-connect-runtime/build/distributions/iceberg-kafka-connect-runtime-${ICEBERG_V}.zip" -d /build/dist/connect/iceberg-sink

# ==========================================
# Stage 2: Gradle Resolver (Schema Converters & Flink Parquet)
# ==========================================
FROM gradle:9.9-jdk17 AS gradle-resolver
WORKDIR /app
COPY build.gradle versions.env ./
# Let Gradle do the heavy transitive lifting for both Connect and Flink, using the
# same pins the fetch scripts read so the two cannot drift. See issue #5.
RUN --mount=type=cache,target=/home/gradle/.gradle \
    . ./versions.env \
    && gradle copyAllDependencies --no-daemon \
        -PflinkMinor="${FLINK_MINOR}" -PhadoopVersion="${HADOOP_V}"

# ==========================================
# Stage 3: Direct Downloader (Uber JARs & ZIPs)
# ==========================================
FROM debian:bookworm-slim AS downloader
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y curl tar unzip && rm -rf /var/lib/apt/lists/*
WORKDIR /downloads
# Copy the standalone fetch scripts
COPY versions.env .
COPY fetch_standalone_plugins.sh .
COPY fetch_flink_dependencies.sh .
COPY fetch_spark_dependencies.sh .
# Execute the direct downloads
RUN chmod +x *.sh \
    && ./fetch_standalone_plugins.sh \
    && ./fetch_flink_dependencies.sh \
    && ./fetch_spark_dependencies.sh

# ==========================================
# Stage 4: Final Ephemeral Runtime
# ==========================================
FROM debian:bookworm-slim
WORKDIR /workspace

# Metadata Bindings for GHCR
LABEL org.opencontainers.image.source="https://github.com/jaehyeon-kim/odctl"
LABEL org.opencontainers.image.description="Ephemeral dependency initializer for the Open Data Stack. Automatically runs to populate the shared Docker volume with standalone plugins, Spark runtimes, Kafka converters, and Flink/Hadoop JARs before exiting."

# Grab source-built Aiven JARs
COPY --from=source-builder /build/dist/ /workspace/connect/

# Grab the source-built Iceberg REST catalog jar and Kafka Connect sink
COPY --from=iceberg-builder /build/dist/ /workspace/

# Grab perfectly resolved Schema Converters
COPY --from=gradle-resolver /app/build/confluent-converters/ /workspace/connect/confluent-converters/

# Grab Gradle-resolved Flink Parquet & Hadoop JARs (Hadoop is what the Iceberg
# catalog needs for org.apache.hadoop.conf.Configuration)
COPY --from=gradle-resolver /app/build/flink-jars/ /workspace/flink/2.x/

# Grab standalone Uber JARs & ZIPs (Docker safely merges flink/2.x/ folders)
COPY --from=downloader /downloads/connect /workspace/connect/
COPY --from=downloader /downloads/flink /workspace/flink/
COPY --from=downloader /downloads/spark /workspace/spark/
COPY --from=downloader /downloads/shared /workspace/shared/
COPY --from=downloader /downloads/agents /workspace/agents/

# Final cleanup (hadoop-client replaces legacy hadoop-core, so this delete is perfectly safe)
RUN find /workspace -type f -name "*hadoop-core*" -delete

RUN echo "✅ Open Data Stack Dependencies populated."

# Satisfies JSONArgsRecommended while allowing globbing/chaining
CMD ["/bin/sh", "-c", "cp -r /workspace/* /mnt/shared-deps/ && echo '✅ Open Data Stack Dependencies populated.'"]
