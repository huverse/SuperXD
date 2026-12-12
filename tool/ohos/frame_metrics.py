"""Match Dart VM events and RenderService surface timestamps on the device clock."""

from collections import defaultdict
from math import ceil
import re
from statistics import median


def surface_times(output):
    # Surface records are in ns. Zero means there is no presentation timestamp.
    return sorted({
        int(end) // 1000
        for _, end in re.findall(r"(?m)^\s*(\d+):(\d+)\s*$", output)
        if int(end) > 0
    })


def spans(events):
    """Yield complete synchronous slices without pairing different threads."""
    stacks = defaultdict(list)
    for event in sorted(events, key=lambda e: e.get("ts", 0)):
        phase = event["ph"]
        if phase not in ("B", "E", "X"):
            continue
        stack = stacks[event["pid"], event["tid"]]
        if phase == "B":
            stack.append(event)
        elif phase == "X" and "dur" in event:
            yield event["name"], event["ts"], event["dur"]
        elif phase == "E" and stack:
            start = stack.pop()
            if event.get("name") and start["name"] != event["name"]:
                stack.clear()
                continue
            yield start["name"], start["ts"], event["ts"] - start["ts"]


def distribution(us):
    if not us:
        return None
    values = sorted(us)
    return {
        "count": len(values),
        "median_ms": round(median(values) / 1000, 3),
        "p95_ms": values[ceil(len(values) * .95) - 1] / 1000,
        "max_ms": values[-1] / 1000,
    }


def measure(events, presented, origin, end):
    """Keep raw durations for offline checks, never persist timeline arguments."""
    motion = sorted((e["ts"], e["name"]) for e in events
                    if e.get("name") in ("SuperXD.motion.start", "SuperXD.motion.end")
                    and origin <= e["ts"] <= end)
    names = {"Animator::BeginFrame": "ui", "GPURasterizer::Draw": "raster",
             "BUILD": "build", "LAYOUT": "layout", "FINALIZE TREE": "finalize"}
    costs = {kind: [] for kind in names.values()}
    for name, start, duration in spans(events):
        if name in names and origin <= start <= end:
            costs[names[name]].append(duration)
    stamps = sorted({ts for ts in presented if origin <= ts <= end})
    result = {
        **{key: distribution(values) for key, values in costs.items()},
        "durations_us": costs,
        "sample_us": end - origin,
        "presented_us": [t - origin for t in stamps],
        "markers": [[ts - origin, name.rsplit(".", 1)[1]] for ts, name in motion],
        "animation": None,
    }
    if len(motion) != 2 or not motion[0][1].endswith(".start") or not motion[1][1].endswith(".end"):
        return result
    begin, finish = motion[0][0], motion[1][0]
    within = [ts for ts in stamps if begin <= ts < finish]
    # Include the first presentation at/after completion, including its full gap.
    after = next((ts for ts in stamps if ts >= finish), None)
    if len(within) < 2 or after is None or not costs["ui"] or not costs["raster"]:
        return result
    intervals = [b - a for a, b in zip(within, within[1:] + [after])]
    result["animation"] = {
        **distribution(intervals),
        "duration_ms": (finish - begin) / 1000,
        "first_present_ms": (within[0] - begin) / 1000,
        "over_12_5_ms": sum(gap > 12500 for gap in intervals),
        "over_25_ms": sum(gap > 25000 for gap in intervals),
        "gaps_us": intervals,
    }
    return result
