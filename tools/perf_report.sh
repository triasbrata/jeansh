#!/usr/bin/env bash
# Reads the dev build's performance log (#1306) and prints three tables: by
# kind of screen, the worst minutes, and memory over time.
#
#   perf_report.sh [folder]   the folder holding perf.log; without one, the
#                             newest under ~/Library/Application Support
set -euo pipefail

folder="${1:-}"
if [ -z "$folder" ]; then
  newest="$(ls -t "$HOME/Library/Application Support"/*/perf/perf.log 2>/dev/null | head -n 1 || true)"
  [ -n "$newest" ] || { echo "no perf.log found: give its folder" >&2; exit 1; }
  folder="$(dirname "$newest")"
fi

exec python3 -I - "$folder" <<'PY'
import json, os, sys

folder = sys.argv[1]
lines = []
# Oldest first: the highest number, then down to perf.log itself.
for name in ['perf.log.%d' % n for n in range(9, 0, -1)] + ['perf.log']:
    path = os.path.join(folder, name)
    if not os.path.exists(path):
        continue
    with open(path, errors='replace') as log:
        for text in log:
            try:
                line = json.loads(text)
                line['t'], line['event'], line['screen']
                lines.append(line)
            except (ValueError, KeyError, TypeError):
                pass  # A line cut short by a kill, or not one of these.
if not lines:
    raise SystemExit('no lines in ' + folder)

ticks = [l for l in lines if l['event'] == 'tick']
slow = [l for l in lines if l['event'] == 'slow']
jumps = [l for l in lines if l['event'] == 'memory']


def table(title, head, rows):
    print('\n## %s\n' % title)
    print('| ' + ' | '.join(head) + ' |')
    print('|' + '---|' * len(head))
    for row in rows:
        print('| ' + ' | '.join(str(cell) for cell in row) + ' |')


def most(values, default=0):
    return max((v for v in values if v is not None), default=default)


def mean(values):
    values = [v for v in values if v is not None]
    return round(sum(values) / len(values), 1) if values else '-'


rows = []
for screen in sorted({l['screen'] for l in ticks + slow}):
    mine = [l for l in ticks if l['screen'] == screen]
    frames = [l for l in slow if l['screen'] == screen]
    rows.append([
        screen, len(mine), sum(l['frames'] for l in mine),
        most(l['build_ms'][1] for l in mine), most(l['raster_ms'][1] for l in mine),
        sum(l['missed'] for l in mine), len(frames), most(l['total_ms'] for l in frames),
        mean(l['cpu_pct'] for l in mine), most(l['footprint_mb'] for l in mine),
    ])
table('By kind of screen', ['screen', 'lines', 'frames', 'build p99 ms', 'raster p99 ms',
      'missed', 'slow frames', 'slowest ms', 'cpu % mean', 'memory MB max'], rows)

minutes = {}
for l in ticks + slow:
    minutes.setdefault(l['t'][:16], []).append(l)
rows = []
for minute, mine in minutes.items():
    frames = [l for l in mine if l['event'] == 'slow']
    steady = [l for l in mine if l['event'] == 'tick']
    rows.append([
        minute, ', '.join(sorted({l['screen'] for l in mine})), len(frames),
        most(l['total_ms'] for l in frames), sum(l['missed'] for l in steady),
        most(l['cpu_pct'] for l in steady),
    ])
rows.sort(key=lambda r: (r[2], r[3], r[4], r[5]), reverse=True)
table('Worst minutes (UTC)', ['minute', 'screens', 'slow frames', 'slowest ms', 'missed',
      'cpu % max'], rows[:10])

tens = {}
for l in ticks:
    tens.setdefault(l['t'][:15] + '0', []).append(l)
table('Memory over time (UTC, ten minutes a row)',
      ['from', 'footprint MB max', 'peak MB', 'dart MB', 'pictures MB', 'tabs', 'ssh'], [
          [when, most(l['footprint_mb'] for l in mine), most(l['peak_mb'] for l in mine),
           most(l['dart_mb'] for l in mine), most(l['images_mb'] for l in mine),
           most(l['tabs'] for l in mine), most(l['ssh'] for l in mine)]
          for when, mine in sorted(tens.items())
      ])

if jumps:
    table('Jumps in memory', ['at (UTC)', 'screen', 'opened', 'grew MB', 'footprint MB',
          'peak MB', 'tabs'], [
              [l['t'][:19], l['screen'], ', '.join(l['opened']) or '-', l['grew_mb'],
               l['footprint_mb'], l['peak_mb'], l['tabs']]
              for l in jumps
          ])
PY
