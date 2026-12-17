"""aos/seeds.py save_json under concurrent writers (found by CFG-1494): the page's `saveTabs` (POST /api/desktops/tabs) and the
server's own `pane_returned` both saved desktops.json at the same moment; each wrote `<path>.tmp` and renamed it, so the second
rename found no file (FileNotFoundError), the handler died, the connection dropped, and the page saw "TypeError: Failed to fetch".
A save must never fail because another thread saves the same file: each writer has a temp file of its own, the rename stays
atomic, and the file is always one complete write."""
import json
import os
import threading

from aos.seeds import load_json, save_json


def test_many_threads_saving_the_same_file_never_fail_and_leave_one_complete_write(tmp_path):
    path = str(tmp_path / "state" / "desktops.json")
    errors, n_threads, n_saves = [], 8, 60
    start = threading.Barrier(n_threads)

    def writer(i):
        try:
            start.wait(timeout=10)
            for j in range(n_saves):
                save_json(path, {"writer": i, "n": j, "pad": "x" * 2000})
        except Exception as e:  # noqa: BLE001 — the test reports every kind
            errors.append(repr(e))

    threads = [threading.Thread(target=writer, args=(i,)) for i in range(n_threads)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=60)
    assert errors == [], errors[:5]
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
    assert data["n"] == n_saves - 1 and data["writer"] in range(n_threads) and data["pad"] == "x" * 2000, {k: data[k] for k in ("writer", "n")}
    assert load_json(path, None) == data
    left = [f for f in os.listdir(tmp_path / "state") if f != "desktops.json"]
    assert left == [], f"temp files left behind: {left}"
