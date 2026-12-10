import json

from aos import weights
from aos.seeds import SeedStore, default_seed

DAY = 86400.0


def test_decay_usage_recent_counts_more():
    now = 100 * DAY
    assert weights.decay_usage([now], now) == 1.0
    assert abs(weights.decay_usage([now - 7 * DAY], now) - 0.5) < 1e-9
    assert weights.decay_usage([], now) == 0.0
    assert weights.decay_usage([now, now - 1 * DAY], now) > weights.decay_usage([now - 1 * DAY], now)


def test_importance_from_priority():
    assert weights.importance(1) > weights.importance(2) > weights.importance(3) > weights.importance(5) > 0
    assert weights.importance(None) == weights.DEFAULT_IMPORTANCE


def test_compute_weights_usage_times_importance_times_learned():
    items = [
        {"id": "a", "usage": 10.0, "importance": 1.0},
        {"id": "b", "usage": 10.0, "importance": 0.5},
        {"id": "c", "usage": 0.0, "importance": 1.0},
    ]
    w = weights.compute_weights(items, learned={})
    assert w["a"] > w["b"] > 0
    assert w["c"] > 0  # unused but important stays visible
    assert w["a"] > w["c"]
    w2 = weights.compute_weights(items, learned={"b": 3.0})
    assert w2["b"] > w2["a"]


def test_size_classes_rank_based():
    w = {f"i{n}": float(n) for n in range(10)}
    s = weights.size_classes(w)
    assert s["i9"] == "xl"
    assert s["i0"] == "s"
    order = ["s", "m", "l", "xl"]
    assert order.index(s["i8"]) >= order.index(s["i5"]) >= order.index(s["i1"])
    assert weights.size_classes({}) == {}


def test_apply_signal_grow_shrink_bounded():
    learned = {}
    for _ in range(30):
        learned = weights.apply_signal(learned, {"a": 1.0}, "a", "grow")
    assert learned["a"] == weights.MAX_LEARNED
    for _ in range(60):
        learned = weights.apply_signal(learned, {"a": 1.0}, "a", "shrink")
    assert learned["a"] == weights.MIN_LEARNED


def test_apply_signal_place_before_overtakes_target():
    w = {"a": 1.0, "b": 4.0}
    learned = weights.apply_signal({}, w, "a", "place", before="b")
    assert 1.0 * learned["a"] > 4.0


def test_apply_signal_hide_and_show():
    learned = weights.apply_signal({}, {"a": 1.0}, "a", "hide")
    assert learned["__hidden__"] == ["a"]
    learned = weights.apply_signal(learned, {"a": 1.0}, "a", "show")
    assert learned["__hidden__"] == []


def test_apply_signal_pin_freezes_size_grow_steps_it_unpin_releases():
    learned = weights.apply_signal({}, {"a": 1.0}, "a", "pin", size="m")
    assert learned["__pinned__"] == {"a": "m"}
    learned = weights.apply_signal(learned, {"a": 1.0}, "a", "grow")
    assert learned["__pinned__"]["a"] == "l" and learned["a"] > 1.0
    for _ in range(5):
        learned = weights.apply_signal(learned, {"a": 1.0}, "a", "grow")
    assert learned["__pinned__"]["a"] == "xl"
    for _ in range(9):
        learned = weights.apply_signal(learned, {"a": 1.0}, "a", "shrink")
    assert learned["__pinned__"]["a"] == "s"
    learned = weights.apply_signal(learned, {"a": 1.0}, "a", "unpin")
    assert learned["__pinned__"] == {}


def test_pins_keep_their_order_and_an_unknown_size_pins_as_m():
    learned = weights.apply_signal({}, {}, "b", "pin", size="s")
    learned = weights.apply_signal(learned, {}, "a", "pin", size="huge")
    assert list(learned["__pinned__"].items()) == [("b", "s"), ("a", "m")]


def test_apply_signal_unknown_op_is_noop():
    assert weights.apply_signal({"a": 2.0}, {"a": 1.0}, "a", "explode") == {"a": 2.0}


def test_default_seed_is_stable_and_distinct():
    assert default_seed("project:x") == default_seed("project:x")
    assert default_seed("project:x") != default_seed("project:y")


def test_seed_store_reseed_persists_and_reset(tmp_path):
    path = tmp_path / "seeds.json"
    s = SeedStore(str(path))
    base = s.get("k")
    assert base == default_seed("k")
    new = s.reseed("k")
    assert new != base
    assert SeedStore(str(path)).get("k") == new
    assert json.loads(path.read_text())["k"] == new
    s.reset("k")
    assert SeedStore(str(path)).get("k") == base


def test_seed_store_survives_corrupt_file(tmp_path):
    path = tmp_path / "seeds.json"
    path.write_text("{not json")
    assert SeedStore(str(path)).get("k") == default_seed("k")
