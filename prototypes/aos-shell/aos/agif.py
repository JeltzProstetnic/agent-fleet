"""A live session shows its project as an animated GIF, only while live (UN-099, CFG-1236, the DEV 2026-12-03).

The map project → file is tracked (assets/active-gifs.json, names only). The GIFs themselves (1–14 MB each, the user's
own collection) live in a local folder outside git (assets/agif/, gitignored); a
mapped file that is not there simply means no GIF.

CFG-1392 (the DEV 2026-12-09: "thats a lot of gpu for a few animated spinners and gifs"): the files are 300–540 px at ~30 frames
a second and the page draws them at 16–92 px, but Chrome decodes every frame at the file's size — on a fixture desk ~9 s of
image decoding per minute. With a cache folder and a size, read() serves each one shrunk to at most that many pixels on its
longer side, every frame with its own duration and the loop kept; made once (Pillow), kept in the cache folder until the
file changes (its name carries the source's size and time). A GIF already that small, one Pillow cannot read, or no Pillow:
the file as it is.
"""
import io
import json
import os
import re
import threading

try:
    from PIL import Image, ImageSequence
except ImportError:   # no Pillow: the files as they are
    Image = ImageSequence = None

NAME = re.compile(r"^[A-Za-z0-9_-][A-Za-z0-9._-]*\.gif$")   # a plain file name: no folders, no "..", no hidden files


def shrink(data, px):
    """The GIF in data with its longer side at most px — every frame scaled, its duration and the loop kept — or None when
    it is already that small or cannot be read."""
    if Image is None:
        return None
    try:
        im = Image.open(io.BytesIO(data))
        w, h = im.size
        if max(w, h) <= px:
            return None
        k = px / max(w, h)
        size = (max(1, round(w * k)), max(1, round(h * k)))
        frames, durations = [], []
        for fr in ImageSequence.Iterator(im):
            durations.append(fr.info.get("duration", im.info.get("duration", 100)))
            frames.append(fr.convert("RGBA").resize(size, Image.LANCZOS))
        out = io.BytesIO()
        frames[0].save(out, "GIF", save_all=True, append_images=frames[1:], duration=durations, loop=im.info.get("loop", 0),
                       disposal=2, optimize=False)
        return out.getvalue()
    except Exception:   # a file Pillow cannot read or write: served as it is
        return None


def first_frame(data, px):
    """The GIF's first frame as a PNG, its longer side at most px — or None when it cannot be read (no Pillow either)."""
    if Image is None:
        return None
    try:
        im = Image.open(io.BytesIO(data))
        im.seek(0)
        fr = im.convert("RGBA")
        if px and max(fr.size) > px:
            k = px / max(fr.size)
            fr = fr.resize((max(1, round(fr.size[0] * k)), max(1, round(fr.size[1] * k))), Image.LANCZOS)
        out = io.BytesIO()
        fr.save(out, "PNG")
        return out.getvalue()
    except Exception:
        return None


class Agif:
    def __init__(self, map_file, folder, cache=None, px=None):
        self.map_file, self.folder, self.cache, self.px = map_file, folder, cache, px
        self.lock = threading.Lock()

    def _file(self, project):
        try:
            with open(self.map_file, encoding="utf-8") as fh:
                name = json.load(fh).get(project)
        except (OSError, ValueError, AttributeError):
            return None
        if not isinstance(name, str) or not NAME.match(name) or ".." in name:
            return None
        path = os.path.join(self.folder, name)
        return path if os.path.isfile(path) else None

    def url_for(self, project):
        return f"/api/agif/{project}.gif" if self._file(project) else None

    def read(self, project):
        path = self._file(project)
        if not path:
            return None
        with open(path, "rb") as fh:
            data = fh.read()
        return self._small(path, data, "gif", shrink) if self.cache and self.px else data

    def still(self, project):
        """CFG-1392 (the DEV: "Animate only while busy"): the GIF's first frame as a PNG, shrunk like the GIF and kept the same
        way — what a tile shows while its session does not work. None without the file, or when no still can be made."""
        path = self._file(project)
        if not path:
            return None
        with open(path, "rb") as fh:
            data = fh.read()
        if not self.cache:
            return first_frame(data, self.px)
        png = self._small(path, data, "png", first_frame)
        return png if png is not data else None

    def _small(self, path, data, ext, make):
        """data made into a smaller .gif (shrink) or a still .png (first_frame), from the cache folder or made now (one at a
        time: several tiles ask at once); data itself when nothing could be made"""
        st, stem = os.stat(path), os.path.basename(path)[:-4]
        name = f"{stem}-{self.px}-{st.st_size}-{int(st.st_mtime)}.{ext}"
        out = os.path.join(self.cache, name)
        with self.lock:
            try:
                with open(out, "rb") as fh:
                    return fh.read()
            except OSError:
                pass
            small = make(data, self.px)
            if small is None:
                return data
            try:
                os.makedirs(self.cache, exist_ok=True)
                for old in os.listdir(self.cache):   # the copy of an older version of this file (of the same kind)
                    if old.startswith(f"{stem}-{self.px}-") and old.endswith("." + ext) and old != name:
                        os.remove(os.path.join(self.cache, old))
                tmp = out + ".part"
                with open(tmp, "wb") as fh:
                    fh.write(small)
                os.replace(tmp, out)
            except OSError:
                pass
            return small
