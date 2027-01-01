-- One range of the copy of the history into an Iceberg table, run by copy.sh (see the comments there and in setup.sql).
-- A range is a contiguous range of the Morton curve {lo}..{hi}, and, for the few cells of the map with too many rows
-- for one range, also a range of time {t_lo}..{t_hi}. Every INSERT is a single Iceberg commit.

INSERT INTO {target:Identifier}
SELECT mercator_x, mercator_y, bitShiftRight(mortonEncode(mercator_x, mercator_y), 2) AS mercator_morton, * REPLACE (
    ['A0', 'A1', 'A2', 'A3', 'A4', 'A5', 'A6', 'A7', 'B0', 'B1', 'B2', 'B3', 'B4', 'B5', 'B6', 'B7',
     'C0', 'C1', 'C2', 'C3', 'C4', 'C5', 'C6', 'C7', 'D0', 'D1', 'D2', 'D3', 'D4', 'D5', 'D6', 'D7', ''][CAST(aircraft_category, 'Int8')] AS aircraft_category,
    ['', 'none', 'general', 'downed', 'lifeguard', 'minfuel', 'nordo', 'unlawful', 'reserved'][CAST(aircraft_emergency, 'Int8')] AS aircraft_emergency,
    arrayFilter(x -> x != '', arrayMap(x -> ['althold', 'approach', 'autopilot', 'lnav', 'tcas', 'vnav'][CAST(x, 'Int8')], aircraft_nav_modes)) AS aircraft_nav_modes,
    ['', 'adsb.lol', 'adsbexchange', 'airplanes.live'][CAST(data_source, 'Int8')] AS data_source)
FROM {source:Identifier}
WHERE _block_number <= {n:UInt64}
    AND mortonEncode(mercator_x, mercator_y) BETWEEN {lo:UInt64} AND {hi:UInt64}
    AND time >= {t_lo:DateTime64(3)} AND time < {t_hi:DateTime64(3)}
ORDER BY mortonEncode(mercator_x, mercator_y), time
SETTINGS
    allow_insert_into_iceberg = 1,
    max_insert_threads = 1, -- A single writer: one commit, so the range is atomic, and files of consecutive Morton ranges.
    iceberg_insert_max_rows_in_data_file = 100000000000, -- The files are limited by their size.
    iceberg_insert_max_bytes_in_data_file = {max_bytes:UInt64}, -- Uncompressed; 6 GiB gives files of about 90 MB, and about 6 GB of memory per INSERT.
    max_execution_time = 0,
    enable_parallel_replicas = 0 -- The remote readers time out waiting for the single writer on the largest ranges.
