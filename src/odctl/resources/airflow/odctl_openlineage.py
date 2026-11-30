"""OpenLineage event transformer for sending Airflow's lineage to OpenMetadata.

OpenMetadata 2.0.8 answers 400 "Invalid request format" to an event whose eventTime
has a numeric offset, as Airflow writes it (2026-11-30T19:24:35.672683+00:00), and
accepts the same time written with Z. The compose file mounts this module into
/opt/airflow/config, which Airflow puts on sys.path, so a transport of type
`transform` names it as `odctl_openlineage.UtcEventTime`.
"""

from datetime import datetime, timezone

from openlineage.client.transport.transform import EventTransformer


class UtcEventTime(EventTransformer):
    """Rewrite an event's eventTime in UTC, ending in Z."""

    def transform(self, event):
        """Return the event with its eventTime in UTC and ending in Z.

        Args:
            event: The event to send. The transform transport passes a copy.

        Returns:
            The same event, changed in place.
        """
        time = getattr(event, "eventTime", None)
        if time:
            utc = datetime.fromisoformat(time).astimezone(timezone.utc)
            event.eventTime = utc.strftime("%Y-%m-%dT%H:%M:%S.%fZ")
        return event
