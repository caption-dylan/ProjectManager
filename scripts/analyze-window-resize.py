#!/usr/bin/env python3
"""Summarize complete live-resize intervals without printing project or file names."""
import argparse
import json
from collections import defaultdict
from pathlib import Path
from statistics import median


def intervals(lines):
    start = None
    pending = None
    for line in lines:
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            # A rotated file or a live writer can leave an incomplete line.
            start = None
            if pending:
                yield pending
                pending = None
            continue
        kind = event.get("event")
        if pending:
            elapsed = event.get("uptime", 0) - end_time
            if kind in ("diagnostics_started", "window_resize_started") or not 0 <= elapsed <= 2:
                yield pending
                pending = None
            elif kind == "main_runloop_phase":
                after["peak"] = max(after["peak"], event.get("duration_ms", 0))
            elif kind == "window_resize_sample" and (event.get("width"), event.get("height")) != end_size:
                after["resized"] = True
        if kind == "diagnostics_started":
            start = None
        elif kind == "window_resize_started":
            start = event
            grids = 0
        elif start is not None and kind == "dashboard_grid_body_build":
            grids += 1
        elif start is not None and kind == "window_resize_ended":
            if event.get("duration_ms", 0) > 0 and "resize_events" in event:
                sizes = sorted((item["width"], item["height"]) for item in (start, event))
                screen = event.get("context", {}).get("screen", "unknown")
                end_time = event["uptime"]
                end_size = event["width"], event["height"]
                after = {"peak": 0, "resized": False}
                pending = (screen, *sizes), (event["duration_ms"], event["resize_events"],
                                             event.get("max_event_gap_ms"), grids, after)
            start = None
    if pending:
        yield pending


def summarize(path):
    groups = defaultdict(list)
    with path.open(encoding="utf-8") as lines:
        for key, sample in intervals(lines):
            groups[key].append(sample)
    print(path.name)
    if not groups:
        print("没有完整的窗口缩放样本，请使用包含 resize_events 的新版日志。")
    for (screen, small, large), samples in sorted(groups.items()):
        durations, counts, _, grids, after = zip(*samples)
        gaps = [gap for _, count, gap, _, _ in samples if count >= 2 and gap is not None]
        gap_text = f"{median(gaps):.1f} ms" if gaps else "无有效间隔"
        peak = max(item["peak"] for item in after)
        peak_text = f"{peak:.1f} ms" if peak else "无记录"
        print(f"  {screen} {small[0]}×{small[1]} ↔ {large[0]}×{large[1]}  "
              f"{len(samples)} 次，耗时中位数 {median(durations):.1f} ms，"
              f"最长 {max(durations):.1f} ms，通知次数中位数 {median(counts):g}，"
              f"最大通知间隔中位数 {gap_text}（{len(gaps)} 次有效），"
              f"缩放期间网格累计重建 {sum(grids)} 次")
        print(f"    结束后 2 秒内，主线程事件阶段最长 {peak_text}，"
              f"再次捕获到尺寸变化的样本 {sum(item['resized'] for item in after)} 个")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="*", type=Path)
    args = parser.parse_args()
    for log in args.logs or [Path.home() / "Library/Application Support/ProjectManager/Diagnostics/performance.jsonl"]:
        summarize(log)
