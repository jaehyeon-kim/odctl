from datetime import timedelta
from feast import Entity, FeatureView, Field
from feast.types import Float32
from feast.value_type import ValueType
from feast.infra.offline_stores.contrib.trino_offline_store.trino_source import TrinoSource

driver = Entity(name="driver", join_keys=["driver_id"], value_type=ValueType.INT64)
src = TrinoSource(
    name="driver_stats", table="demo.driver_stats", timestamp_field="event_timestamp",
)
fv = FeatureView(
    name="driver_stats", entities=[driver], ttl=timedelta(days=365),
    schema=[Field(name="conv_rate", dtype=Float32)], source=src, online=True,
)
