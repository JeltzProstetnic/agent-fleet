"""Playback controls for Entertainment (UN-068): previous / play-pause / next for whatever is playing.

Windows: the system media keys (they reach the current media session — YouTube in Chrome, VLC, …); KDE and other
XDG desktops: MPRIS through `playerctl`. Only these three operations exist; the browser sends one of their names.
"""
import subprocess

WIN_KEYS = {"play": 179, "next": 176, "prev": 177}
PLAYERCTL = {"play": "play-pause", "next": "next", "prev": "previous"}


def command(op, platform):
    if op not in WIN_KEYS:
        return None
    if platform == "windows":
        return ["powershell.exe", "-NoProfile", "-Command", f"(New-Object -ComObject WScript.Shell).SendKeys([char]{WIN_KEYS[op]})"]
    if platform in ("kde", "linux"):
        return ["playerctl", PLAYERCTL[op]]
    return None


def _run(argv):
    try:
        subprocess.Popen(argv, cwd="/mnt/c" if argv[0].endswith(".exe") else None, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
        return True
    except OSError:
        return False


class Media:
    def __init__(self, platform, runner=_run):
        self.platform, self.runner = platform, runner

    def send(self, op):
        argv = command(op, self.platform)
        return self.runner(argv) if argv else False
