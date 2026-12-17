"""Per-item seeds for generated artwork (UN-031). Default = hash of the item key; a reseed is stored locally."""
import hashlib
import json
import os
import random
import tempfile


def default_seed(key):
    return int(hashlib.sha256(key.encode()).hexdigest()[:8], 16)


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return default


def save_json(path, data):
    """One complete write, atomically in place. Each writer has a temp file of its own (CFG-1494 found two threads saving
    desktops.json at once: with one shared `<path>.tmp` the second rename found no file, the request handler died and the page
    saw "Failed to fetch"); the last rename wins, and a writer that fails leaves no temp file behind."""
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=os.path.basename(path) + ".", suffix=".tmp", dir=os.path.dirname(path) or ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=1, sort_keys=True)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


class SeedStore:
    def __init__(self, path):
        self.path = path
        data = load_json(path, {})
        self.seeds = data if isinstance(data, dict) else {}

    def get(self, key):
        return int(self.seeds.get(key, default_seed(key)))

    def reseed(self, key):
        old = self.get(key)
        new = old
        while new == old:
            new = random.SystemRandom().randrange(1, 2**32)
        self.seeds[key] = new
        save_json(self.path, self.seeds)
        return new

    def reset(self, key):
        self.seeds.pop(key, None)
        save_json(self.path, self.seeds)
