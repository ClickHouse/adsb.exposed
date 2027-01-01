#!/usr/bin/env python3
"""
Splits the Morton curve into ranges with about the same number of rows, for copy.sh.

The distribution of the rows is taken from the 1% sample (planes_mercator_sample100), by cells of zoom level 10
(the Morton code divided by 2^44). Consecutive cells are joined into a range until it has `--rows` rows of the sample.
A cell with more rows than that gets ranges of its own, split by time at the percentiles of its rows: the cell of
the coordinates (0, 0) alone contains about 5% of the dataset (the positions that were not known), in a few distinct
values of the Morton code, so it cannot be split by the Morton code.

Writes ranges.tsv: id, Morton lo, Morton hi (inclusive), time lo, time hi (exclusive), the number of rows of the sample.
The ids follow the Morton order. The ranges cover the whole curve without gaps and overlaps.

Usage: ./ranges.py [--rows 4000000] [--table planes_mercator_sample100] > ranges.tsv
The connection is configured as for clickhouse-client (its config file or CLICKHOUSE_HOST, CLICKHOUSE_USER,
CLICKHOUSE_PASSWORD); CLICKHOUSE_CLIENT overrides the command.
"""

import argparse
import math
import os
import shlex
import subprocess
import sys

CELL_SHIFT = 44  # Zoom level 10: 2^20 cells.
T0, T1 = '1970-01-01 00:00:00.000', '2200-01-01 00:00:00.000'


def query(sql):
    client = shlex.split(os.environ.get('CLICKHOUSE_CLIENT', 'clickhouse-client'))
    result = subprocess.run(client + ['--max_execution_time', '1800', '--format', 'TSV', '--query', sql],
                            check=True, capture_output=True, text=True)
    return [line.split('\t') for line in result.stdout.splitlines() if line]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--rows', type=int, default=4_000_000,
                        help='rows of the sample per range: 4 million of the 1%% sample is about 400 million rows of the full table')
    parser.add_argument('--table', default='planes_mercator_sample100')
    args = parser.parse_args()

    cell = f'intDiv(mortonEncode(mercator_x, mercator_y), bitShiftLeft(toUInt64(1), {CELL_SHIFT}))'
    cells = [(int(c), int(n)) for c, n in query(f'SELECT {cell} AS cell, count() FROM {args.table} GROUP BY cell ORDER BY cell')]

    hot = [c for c, n in cells if n > args.rows]
    percentiles = {}
    if hot:
        levels = ', '.join(str(i / 100) for i in range(1, 100))
        for c, qs in query(f"SELECT {cell} AS cell, arrayStringConcat(arrayMap(x -> toString(x), quantilesExact({levels})(time)), ',') "
                           f"FROM {args.table} WHERE cell IN ({', '.join(map(str, hot))}) GROUP BY cell"):
            percentiles[int(c)] = qs.split(',')

    def upper(next_cell):
        return (1 << 64) - 1 if next_cell is None else (next_cell << CELL_SHIFT) - 1

    ranges = []
    start, rows = 0, 0
    for i, (c, n) in enumerate(cells):
        next_cell = cells[i + 1][0] if i + 1 < len(cells) else None
        if n > args.rows:
            if rows:
                ranges.append((start << CELL_SHIFT, (c << CELL_SHIFT) - 1, T0, T1, rows))
            parts = math.ceil(n / args.rows)
            cuts = sorted(set(percentiles[c][round(j * 100 / parts) - 1] for j in range(1, parts)))
            bounds = [T0] + cuts + [T1]
            for t_lo, t_hi in zip(bounds, bounds[1:]):
                ranges.append((c << CELL_SHIFT, upper(next_cell), t_lo, t_hi, n // (len(bounds) - 1)))
            start, rows = (next_cell or 0), 0
            continue
        rows += n
        if rows >= args.rows or next_cell is None:
            ranges.append((start << CELL_SHIFT, upper(next_cell), T0, T1, rows))
            start, rows = (next_cell or 0), 0

    # The ranges cover the curve without gaps: every range starts right after the previous one,
    # or repeats it with the next range of time.
    assert ranges[0][0] == 0 and ranges[-1][1] == (1 << 64) - 1
    for a, b in zip(ranges, ranges[1:]):
        assert b[0] == a[1] + 1 or (b[:2] == a[:2] and b[2] == a[3]), (a, b)

    for i, r in enumerate(ranges):
        print('\t'.join(map(str, (i,) + r)))
    print(f'{len(ranges)} ranges, up to {max(r[4] for r in ranges)} rows of the sample', file=sys.stderr)


if __name__ == '__main__':
    main()
