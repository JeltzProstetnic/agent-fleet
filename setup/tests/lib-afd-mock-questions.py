#!/usr/bin/env python3
# lib-afd-mock-questions.py — the two READ-ONLY afd verbs a hook binds a late Telegram answer from (CFG-1784), served
# from fixture rows in a directory: one notifications-table row per `<id>.json` file ($AFD_MOCK_ROWS, else $HOME/notifs,
# else $HOME/server). A suite's mock `afd` delegates to it:
#     message|questions) exec python3 "$AFD_MOCK_PY" "$@" ;;
# Semantics mirror afd/server/fleet.js listQuestions and `GET /api/notifications/:id`, so the suites prove the hooks
# against what the server answers; the server itself is proven by afd/tests/test-afd-questions-api.sh.
#   message --id N                      the row, as `afd message --id` prints it; exit 4 when there is none
#   questions [--project P] [--until M] {"until": {"id", "at"}, "horizon_days", "questions": [...], "reasks": [...],
#                                       "inbound": [...]} — questions: outgoing (source != telegram) type permission rows
#                                       with a leading "[project]" tag (fleet_questions), of P when given, with id < M;
#                                       reasks: the "[P] Re-ask of #Q …" info rows the same way; inbound: the user's
#                                       Telegram rows (source telegram, type message) with id <= M, from the earliest
#                                       question returned; at = M's tg_date, else its created_at. Exit 4 when M is no row.
# A fixture-rows directory that does not exist is an empty server (every verb answers "no such row").
import json, os, re, sys

ROWS = os.environ.get("AFD_MOCK_ROWS") or next((d for d in (os.path.expanduser("~/notifs"), os.path.expanduser("~/server")) if os.path.isdir(d)), os.path.expanduser("~/notifs"))
ORIGIN = re.compile(r"^\[([^\]\s]+)\]")
REASK = re.compile(r"^\[[^\]\s]+\] Re-ask of #[0-9]+(?![0-9])")


def rows():
    out = {}
    try:
        names = os.listdir(ROWS)
    except OSError:
        return out
    for n in names:
        m = re.fullmatch(r"([0-9]+)\.json", n)
        if not m:
            continue
        try:
            d = json.load(open(os.path.join(ROWS, n)))
        except (OSError, ValueError):
            continue
        if isinstance(d, dict):
            out[int(m.group(1))] = d
    return out


def arg(name):
    a = sys.argv
    return a[a.index(name) + 1] if name in a and a.index(name) + 1 < len(a) else None


def tag(r):
    m = ORIGIN.match(str(r.get("message") or ""))
    return m.group(1).lower() if m else None


def main():
    verb = sys.argv[1] if len(sys.argv) > 1 else ""
    if verb == "message":
        i = arg("--id")
        if not (i and re.fullmatch(r"[1-9][0-9]{0,14}", i)):
            print("Usage: afd message --id <N>", file=sys.stderr); sys.exit(2)
        r = rows().get(int(i))
        if r is None:
            print("afd message: there is no notification #%s on the server" % i, file=sys.stderr); sys.exit(4)
        print(json.dumps(r)); return
    if verb != "questions":
        sys.exit(0)
    project, until = arg("--project"), arg("--until")
    if until is not None and not re.fullmatch(r"[1-9][0-9]{0,14}", until):
        print("Usage: afd questions [--project <P>] [--until <M>]", file=sys.stderr); sys.exit(2)
    all_rows = rows()
    m = None
    if until is not None:
        m = all_rows.get(int(until))
        if m is None:
            print("afd questions: there is no notification #%s on the server" % until, file=sys.stderr); sys.exit(4)
    mid = int(until) if m else None
    p = project.strip().lower() if project else None

    def outgoing(r, typ):
        return r.get("type") == typ and r.get("source") != "telegram" and tag(r) and (p is None or tag(r) == p) and (mid is None or int(r["id"]) < mid)

    def q_row(r):
        return {"id": r["id"], "project": tag(r), "message": r.get("message"), "type": r.get("type"), "status": r.get("status"),
                "response": r.get("response"), "acknowledged_at": r.get("acknowledged_at"), "created_at": r.get("created_at"),
                "asked_at": r.get("created_at")}

    qs_all = sorted((q_row(r) for r in all_rows.values() if outgoing(r, "permission")), key=lambda x: x["id"])
    qs = qs_all[-200:]
    reasks_all = sorted(({"id": r["id"], "project": tag(r), "message": r.get("message"), "created_at": r.get("created_at")}
                         for r in all_rows.values() if outgoing(r, "info") and REASK.match(str(r.get("message") or ""))), key=lambda x: x["id"])
    reasks = reasks_all[-200:]
    since = qs[0]["created_at"] if qs else None
    inbound_all = []
    if since is not None:
        inbound_all = sorted(({"id": r["id"], "message": r.get("message"), "reply_to": r.get("reply_to"), "tg_date": r.get("tg_date"), "created_at": r.get("created_at")}
                              for r in all_rows.values() if r.get("source") == "telegram" and r.get("type") == "message"
                              and str(r.get("created_at") or "") >= str(since) and (mid is None or int(r["id"]) <= mid)), key=lambda x: x["id"])
    inbound = inbound_all[-500:]
    # the server's truncated flags (fleet.js listQuestions): the caps are 200 questions / 200 re-asks / 500 inbound rows
    print(json.dumps({"until": ({"id": m["id"], "at": m.get("tg_date") or m.get("created_at")} if m else None), "horizon_days": 30,
                      "truncated": {"questions": len(qs_all) > 200, "reasks": len(reasks_all) > 200, "inbound": len(inbound_all) > 500},
                      "questions": qs, "reasks": reasks, "inbound": inbound}))


main()
