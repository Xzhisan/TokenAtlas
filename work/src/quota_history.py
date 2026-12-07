"""Numeric quota observations. Preserve each account and allowance window independently."""
from collections import defaultdict
from math import isfinite

DAY = 86400


def observations(rows, daily=False):
    for row in rows:
        if row.get('unit') != '%':
            continue
        for account in row.get('accounts') or [row]:
            periods = account.get('windows')
            if not periods:
                label = row.get('primaryWindow', '当前额度')
                if row['id'] == 'codex/accounts-10080':
                    label = '周'
                # Old Codex deadlines could be local cache expirations.
                reset = None if row['provider'] == 'codex' else account.get('reset')
                periods = [dict(label=label, value=account['value'], reset=reset)]
            for window in periods:
                at, value, reset = account.get('observed'), window.get('value'), window.get('reset')
                if not all(isinstance(n, (float, int)) and isfinite(n) for n in (at, value)) or not 0 <= value <= 100:
                    continue
                point = dict(at=at, value=value)
                if isinstance(reset, (float, int)) and isfinite(reset) and reset > at:
                    point['reset'] = reset
                if daily:
                    point['daily'] = True
                yield (row['id'], account.get('slot', 0), window['label']), point


def track_map(points):
    result = defaultdict(list)
    for (ring, slot, label), values in sorted(points.items()):
        result[ring].append(dict(slot=slot, label=label, points=sorted(values, key=lambda p:p['at'])))
    return dict(result)


def record(state, rows, daily_history, now, load, save):
    path = state / 'quota-intraday-v1.json'
    saved = load(path, {})
    buckets = defaultdict(dict)

    def insert(key, point):
        age = now - point['at']
        if not -300 <= age <= 7 * DAY:
            return
        width = 60 if age < DAY else 300
        bucket = (int(point['at'] // width) * width, point.get('reset'))
        previous = buckets[key].get(bucket)
        if previous is None or point['at'] >= previous['at']:
            buckets[key][bucket] = point

    for ring, tracks in saved.items():
        for tr in tracks:
            for point in tr['points']:
                insert((ring, tr['slot'], tr['label']), point)
    for key, point in observations(rows):
        insert(key, point)
    fine = {key:list(group.values()) for key, group in buckets.items()}
    packed = track_map(fine)
    if packed != saved:
        save(path, packed)
    # A retained official daily checkpoint is one point, never an invented series.
    samples = defaultdict(dict)
    for bucket in daily_history.values():
        for key, point in observations(bucket.values(), daily=True):
            samples[key][point['at']] = point
    for key, values in fine.items():
        for point in values:
            samples[key][point['at']] = point
    return track_map({key:list(group.values()) for key, group in samples.items()})
