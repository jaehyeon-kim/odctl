"""A Python aggregate function for Flink SQL: the approximate 95th percentile.

It keeps a sketch of the values it has seen, a few kilobytes however many there are.
"""

from pyflink.common import Row
from pyflink.table import AggregateFunction, DataTypes
from pyflink.table.udf import udaf


def sketches():
    # Imported here and not at the top: the SQL client reads this file too, and
    # Flink installs requirements.txt only where the function runs
    from datasketches import kll_doubles_sketch

    return kll_doubles_sketch


class Percentile95(AggregateFunction):
    def create_accumulator(self):
        return Row(sketches()().serialize())

    def accumulate(self, accumulator, value):
        if value is not None:
            sketch = sketches().deserialize(accumulator[0])
            sketch.update(value)
            accumulator[0] = sketch.serialize()

    def get_value(self, accumulator):
        sketch = sketches().deserialize(accumulator[0])
        return None if sketch.is_empty() else sketch.get_quantile(0.95)


percentile_95 = udaf(
    Percentile95(),
    result_type=DataTypes.DOUBLE(),
    accumulator_type=DataTypes.ROW([DataTypes.FIELD("sketch", DataTypes.BYTES())]),
)
