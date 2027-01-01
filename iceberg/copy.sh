#!/bin/bash
# Copies the history of a MergeTree table into an Iceberg table: step 4 of setup.sql.
#
# Usage: ./copy.sh <Iceberg table> <MergeTree table> <block number> [parallel INSERTs, default 8] [max bytes of a data file, default 6 GiB]
# e.g.   ./copy.sh planes_mercator_iceberg planes_mercator 21355967 24
#
# Runs copy.sql for every range of ranges.tsv (see ranges.py), a few at a time, in the Morton order. Every range is one
# INSERT and one Iceberg commit; a failed INSERT commits nothing, and is retried up to 3 times. The finished ranges are
# appended to done-<table>.txt, and the failures to errors-<table>.txt, so the script can be run again to copy
# the ranges that are left.
#
# The connection is configured as for clickhouse-client (its config file or CLICKHOUSE_HOST, CLICKHOUSE_USER,
# CLICKHOUSE_PASSWORD); CLICKHOUSE_CLIENT overrides the command.
#
# The copy of the whole table (400 billion rows) took 7 hours with 24 parallel INSERTs in ClickHouse Cloud. Every INSERT
# takes about 6 GB of memory; more INSERTs at a time ran some servers into the memory limit.

T=$1 S=$2 N=$3 P=${4:-8} MB=${5:-6442450944}
[ -n "$N" ] || { sed -n '2,16p' "$0"; exit 1; }
cd "$(dirname "$(readlink -f "$0")")"
[ -f ranges.tsv ] || { echo "ranges.tsv is missing: run ./ranges.py > ranges.tsv"; exit 1; }
touch "done-$T.txt"
mkdir -p log

one() {
    local id=$1 lo=$2 hi=$3 tlo=$4 thi=$5
    for attempt in 1 2 3; do
        local start=$(date +%s)
        if ${CLICKHOUSE_CLIENT:-clickhouse-client} --param_target "$T" --param_source "$S" --param_n "$N" \
            --param_lo "$lo" --param_hi "$hi" --param_t_lo "$tlo" --param_t_hi "$thi" --param_max_bytes "$MB" \
            --queries-file copy.sql > "log/$T-$id.$attempt.txt" 2>&1; then
            echo "$id	$(( $(date +%s) - start ))	$attempt	$(date -u +%FT%TZ)" >> "done-$T.txt"
            return 0
        fi
        echo "$(date -u +%FT%TZ) range $id attempt $attempt failed: $(grep -m1 -o 'Code: [0-9]*.*' "log/$T-$id.$attempt.txt" | cut -c1-300)" >> "errors-$T.txt"
        sleep 30
    done
    return 1
}
export -f one
export T S N MB

# In the Morton order (by id): the compaction merges files of neighboring commits, and if the commits follow the curve,
# neighboring commits are neighboring areas of the map.
awk -F'\t' -v donefile="done-$T.txt" 'BEGIN { while ((getline l < donefile) > 0) { split(l, a, "\t"); done[a[1]] = 1 } } !($1 in done)' ranges.tsv \
    | cut -f1-5 | tr '\t' '\037' \
    | xargs -P "$P" -d '\n' -I{} bash -c 'IFS=$'"'"'\037'"'"' read -r id lo hi tlo thi <<< "{}"; one "$id" "$lo" "$hi" "$tlo" "$thi"'

echo "$(wc -l < "done-$T.txt") of $(wc -l < ranges.tsv) ranges done"
