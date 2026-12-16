"""The planner can use an element number or its advertised screenshot point."""

import pytest

from freefall.brain.prompt import build_context
from freefall.commands import NORM1000, Command, Rejected, parse_all
from freefall.elements import parse_table
from freefall.types import Frame


@pytest.mark.parametrize(
    "size, rect, expected",
    [
        ((128, 96), (105, 18, 1, 1), (105, 18)),
        ((1280, 720), (643, 126, 1, 1), (643, 126)),
        ((3840, 2160), (3839, 2159, 1, 1), (3839, 2159)),
        # The nearest available x positions are 1292 and 1295. Only 1295 hits.
        ((2560, 1440), (1293, 711, 3, 18), (1295, 720)),
        # The centre at x=4 is equally far from 3 and 5. Only 3 hits.
        ((1280, 720), (3, 0, 2, 1), (3, 0)),
        ((641, 379), (-1, -2, 3, 4), (0, 0)),
        ((1, 1), (0, 0, 1, 1), (0, 0)),
    ],
)
def test_grid_hint_lands_inside_the_numbered_control(size, rect, expected):
    x, y, w, h = rect
    row = dict(n=7, role="AXButton", title="Sample", x=x, y=y, w=w, h=h)
    table = parse_table(dict(table="t", frame_seq=1, frame=list(size), elements=[row]))
    cx, cy = x + w // 2, y + h // 2
    assert table.lines() == [f'#7 button "Sample" @{cx},{cy}']
    lines = table.lines(NORM1000)
    point = lines[0].split("@")[-1].replace(",", " ")
    ctx = build_context(
        task="Find Sample",
        frame=Frame(b"", *size, 0),
        turn=1,
        max_turns=1,
        held="none",
        confirmed=[],
        feedback=[],
        space=NORM1000,
        cursor_px=(cx, cy),
        elements=lines,
    )
    assert lines[0] in ctx.splitlines() and f"Cursor at: {point}" in ctx.splitlines()
    press, click = parse_all(f"press #7\nclick {point}", width=size[0], height=size[1], space=NORM1000, elements=table)
    assert press.verb == "el_press" and press.args["table"] == "t" and press.args["el"] == 7
    assert isinstance(click, Command) and click.as_written == f"click {point}"
    assert (click.args["x"], click.args["y"]) == expected
    assert x <= expected[0] < x + w and y <= expected[1] < y + h


def test_pixel_mode_and_element_references_are_unchanged():
    row = dict(n=7, role="AXButton", title="Sample", x=105, y=18, w=1, h=1)
    table = parse_table(dict(table="t", frame_seq=1, frame=[128, 96], elements=[row]))
    press, click = parse_all("press #7\nclick 105 18", width=128, height=96, elements=table)
    assert press.verb == "el_press" and press.args["table"] == "t" and press.args["el"] == 7
    assert isinstance(click, Command) and click.as_written == "click 105 18"
    assert (click.args["x"], click.args["y"]) == (105, 18)


def test_grid_points_on_exact_pixel_boundaries():
    # 145/1000 of 800 and 175/1000 of 720 are exactly 116 and 126.
    cmd, edge, bad = parse_all("click 145 175\npoint 1000 1000\nmove 1001 0", width=800, height=720, space=NORM1000)
    assert cmd.raw == "click 116 126 left"
    assert edge.raw == "point 799 719"
    assert isinstance(bad, Rejected)


def test_drag_and_drawing_reach_the_last_pixel_on_large_frames():
    drag, arrow = parse_all("drag 0 0 1000 1000\narrow 0 0 1000 1000", width=3840, height=2160, space=NORM1000)
    assert drag.raw == "drag 0 0 3839 2159"
    assert arrow.raw == "arrow 0 0 3839 2159"
