"""Fit one device boot's clock to independently measured reference timestamps.
CSV: device_us,reference_us,uncertainty_us,split (fit or validation).
Never use BLE receipt time as reference_us. No result enables app confirmation.
"""
import argparse
import csv
import json
import math
from pathlib import Path


def calibrate(rows, tolerance_us=20000, minimum_span_us=60000000):
    if tolerance_us <= 0 or minimum_span_us <= 0:
        raise ValueError('Positive tolerance and minimum span required')
    groups = {'fit': [], 'validation': []}
    previous = None
    for row in rows:
        x, y, u = (float(row[k]) for k in ('device_us', 'reference_us', 'uncertainty_us'))
        if not all(math.isfinite(v) for v in (x, y, u)) or x < 0 or u < 0:
            raise ValueError('Invalid timestamp or uncertainty')
        if previous is not None and x <= previous:
            raise ValueError('Device clock reset, wrap or unordered samples; separate boot sessions')
        previous = x
        if row['split'] not in groups:
            raise ValueError('split must be fit or validation')
        groups[row['split']].append((x, y, u))
    fit, validation = groups['fit'], groups['validation']
    if len(fit) < 3 or len(validation) < 2:
        raise ValueError('Need at least three fit and two independent validation pairs')
    origin_x, origin_y, _ = fit[0]
    xs = [x - origin_x for x, _, _ in fit]
    ys = [y - origin_y for _, y, _ in fit]
    mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
    variance = sum((x - mx) ** 2 for x in xs)
    if variance == 0 or fit[-1][0] - origin_x < minimum_span_us:
        raise ValueError('Calibration interval too short to estimate drift')
    slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / variance
    if slope <= 0:
        raise ValueError('Reference clock must advance with device clock')
    reference_at_origin = origin_y + my - slope * mx
    def error(pair):
        x, y, u = pair
        return abs(reference_at_origin + slope * (x - origin_x) - y) + u
    fit_bound = max(map(error, fit))
    validation_bound = max(map(error, validation))
    return {
        'device_origin_us': origin_x, 'reference_at_origin_us': reference_at_origin,
        'scale': slope, 'drift_ppm': (slope - 1) * 1e6,
        'fit_error_bound_us': fit_bound, 'validation_error_bound_us': validation_bound,
        'tolerance_us': tolerance_us,
        'meets_supplied_error_budget': max(fit_bound, validation_bound) <= tolerance_us,
        'valid_device_interval_us': [rows_min(fit + validation), max(x for x, _, _ in fit + validation)],
        'limitations': 'Only supplied reference pairs and this boot/interval; no physical truth or future drift guarantee.',
    }


def rows_min(rows):
    return min(x for x, _, _ in rows)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('csv', type=Path)
    parser.add_argument('--tolerance-us', type=float, default=20000)
    parser.add_argument('--minimum-span-us', type=float, default=60000000)
    args = parser.parse_args()
    try:
        with args.csv.open(newline='') as stream:
            result = calibrate(list(csv.DictReader(stream)), args.tolerance_us, args.minimum_span_us)
        print(json.dumps(result, indent=2, allow_nan=False))
        raise SystemExit(0 if result['meets_supplied_error_budget'] else 2)
    except (ValueError, KeyError) as error:
        parser.error(str(error))
