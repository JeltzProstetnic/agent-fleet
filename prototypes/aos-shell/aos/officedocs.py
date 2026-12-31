"""Which documents the embedded office opens, and how a new one is made (CFG-1507 C4/C5, the server half; design
docs/design/cfg1507-collabora-in-afos.md §2 "Where files come from"; the owner's Q-1507-RETIRE, Q-1507-PCFILES, Q-1507-NAME).

The WOPI host (aos/wopi.py) serves any file it was handed; THIS module decides what it may be handed:
- a Z8 path only under the allowed roots — the registry's project checkouts (under his home), the AFOS inbox afos-remote.sh's `put`
  fills, the office state dir (the PC copies, new documents) — by realpath, so a climb or a symlink that leaves them is refused
  before anything is read; an office document by extension, one the editor has an edit action for;
- a PC path (`C:\\…`, Q-1507-PCFILES) through aos/officepc.py: fetched once over the hop, written straight back on every save;
- a NEW document (Q-1507-NAME): a name and a folder first — the folder defaults to the project's docs/ and must lie under a root
  (made when its parent exists), the name becomes <name>.<ext> of the app (aos/blankdocs.py), nothing is ever overwritten.
Every answer carries the page's record: id, name, place, project, token and ttl for the form post, wopisrc, and `editor` — the
editor's address relative to the page (aos/officeproxy.py). No path and no token appear in the view or any log."""
import os
import time

from . import blankdocs, office, officeproxy, wopi

CHAT = wopi.CHAT
NOT_OFFICE = "not an office document"
NO_EDITOR = "the editor has no edit mode for this kind of document"
OUTSIDE = "not a file AFOS may open: it lies outside the project checkouts and the AFOS folders"
NO_PC = "no PC on this installation: a C:\\ document needs the remote-windows platform"
NO_PROJECT = "the project's checkout is not on this machine"
EXISTS = "a document of that name is already there"
NO_FOLDER = "a folder under a project checkout, please (its parent must exist)"
NO_BLANK = "a new document is made as docx, xlsx, pptx, odt, ods, odp or odg"


def _real(path):
    if not isinstance(path, str) or not path or "\x00" in path or not os.path.isabs(path):
        return None
    return os.path.realpath(path)


class Docs:
    def __init__(self, host, code, roots, projects, state_dir, pc=None, clock=time.time):
        """host: wopi.Host. code: officeproxy.Code (configured, alive, editor). roots: callable → the allowed Z8 root dirs.
        projects: callable → {project name: checkout path}. pc: officepc.PcFiles or None (no PC here)."""
        self.host, self.code, self.roots, self.projects, self.state_dir, self.pc, self.clock = host, code, roots, projects, state_dir, pc, clock

    # ---- the roots ----
    def _roots(self):
        out = [os.path.realpath(r) for r in (self.roots() or []) if isinstance(r, str) and r]
        out.append(os.path.realpath(os.path.join(self.state_dir, "office")))
        return out

    def inside(self, real):
        return any(real == r or real.startswith(r + os.sep) for r in self._roots())

    def _gate(self):
        """(status, body) when no document can open now — the office unconfigured or not answering — else None."""
        if not self.code.configured():
            return 503, {"ok": False, "error": officeproxy.UNCONFIGURED}
        if not self.code.alive():
            return 503, {"ok": False, "error": officeproxy.UNREACHABLE}
        return None

    # ---- the view ----
    def view(self):
        return {"configured": self.code.configured(), "alive": self.code.alive(), "docs": self.host.view(),
                "pending": self.pc.pending() if self.pc is not None else []}

    def close(self, fid):
        return (200, {"ok": True}) if self.host.close(fid) else (404, {"ok": False, "error": "no such document"})

    def flush(self):
        r = self.pc.flush() if self.pc is not None else {"written": [], "conflicts": [], "waiting": []}
        return 200, dict(r, ok=True)

    # ---- opening ----
    def _answer(self, rec, **extra):
        return 200, {"ok": True, "doc": dict(rec, editor=self.code.editor(rec["name"], rec["wopisrc"])), **extra}

    def open_path(self, path, place, project, write=True):
        """A Z8 document by its absolute path → (status, body)."""
        gate = self._gate()
        if gate:
            return gate
        real = _real(path)
        if real is None or not os.path.isfile(real):
            return 404, {"ok": False, "error": wopi.NO_FILE}
        if not self.inside(real) or os.path.islink(path):
            return 403, {"ok": False, "error": OUTSIDE}
        if not office.is_office(real):
            return 400, {"ok": False, "error": NOT_OFFICE}
        if not self.code.editor(os.path.basename(real), "x"):
            return 400, {"ok": False, "error": NO_EDITOR}
        rec, why = self.host.open(real, place=place or CHAT, project=project, write=write)
        if rec is None:
            return 400, {"ok": False, "error": why}
        return self._answer(rec)

    def open_pc(self, win, place, project):
        """A PC document by its Windows path (C:\\…) → (status, body): fetched over the hop, saved straight back (aos/officepc.py)."""
        gate = self._gate()
        if gate:
            return gate
        if self.pc is None:
            return 400, {"ok": False, "error": NO_PC}
        if not self.code.editor(os.path.basename(str(win).replace("\\", "/")), "x"):
            return 400, {"ok": False, "error": NO_EDITOR if office.is_office(str(win)) else NOT_OFFICE}
        local, why = self.pc.fetch(win)
        if local is None:
            return (503 if "PC off" in why else 400), {"ok": False, "error": why}
        box = {}
        rec, why = self.host.open(local, place=place or CHAT, project=project, sink=self.pc.sink(win, lambda: box.get("id"), self.host))
        if rec is None:
            return 400, {"ok": False, "error": why}
        box["id"] = rec["id"]
        return self._answer(rec)

    # ---- a new document ----
    def default_folder(self, project):
        p = (self.projects() or {}).get(project) if isinstance(project, str) else None
        return os.path.join(p, "docs") if p and os.path.isdir(p) else None

    def new(self, body, place):
        """{kind, name, folder?, project?} → (status, body): 400 with `need` while the name is missing (the page asks him, Q-1507-NAME),
        409 when the name is taken, else the record of the new document."""
        if not isinstance(body, dict):
            return 400, {"ok": False, "error": "a kind and a name, please"}
        gate = self._gate()
        if gate:
            return gate
        kind, project = body.get("kind"), body.get("project") if isinstance(body.get("project"), str) else None
        if blankdocs.ext_for(kind) is None:
            return 400, {"ok": False, "error": "a kind, please: writer, calc, impress or draw"}
        folder = body.get("folder") if isinstance(body.get("folder"), str) and body.get("folder") else self.default_folder(project)
        if folder is None:
            return 404, {"ok": False, "error": NO_PROJECT if project else NO_FOLDER}
        if not isinstance(body.get("name"), str) or not body["name"].strip():
            return 400, {"ok": False, "need": ["name"], "folder": folder, "error": "a name for the new document, please"}
        name = blankdocs.file_name(body["name"], kind)
        if name is None:
            return 400, {"ok": False, "error": "a plain file name, please (no folder in it)"}
        data = blankdocs.blank(name.rsplit(".", 1)[-1])
        if data is None:
            return 400, {"ok": False, "error": NO_BLANK}
        real = self._folder(folder)
        if real is None:
            return 403, {"ok": False, "error": NO_FOLDER}
        path = os.path.join(real, name)
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            return 409, {"ok": False, "exists": True, "error": EXISTS, "folder": real}
        except OSError as e:
            return 500, {"ok": False, "error": f"could not create it: {e.strerror or e}"}
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        st, out = self.open_path(path, place, project)
        return st, (dict(out, folder=real) if st == 200 else out)

    def _folder(self, folder):
        """The folder's realpath when it lies under a root — made when it is missing but its parent exists — else None."""
        real = _real(folder)
        if real is None or not self.inside(real):
            return None
        if os.path.isdir(real):
            return real
        if os.path.isdir(os.path.dirname(real)) and self.inside(os.path.dirname(real)):
            os.mkdir(real, 0o700)
            return real
        return None
