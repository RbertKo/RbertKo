#!/usr/bin/env python3
"""pr-coordinator 테스트용 가짜 gh. PR 은 $FAKE_GH/prs.json, 원격은 지금 저장소의 origin(로컬 bare 저장소)이다."""
import json
import os
import subprocess
import sys
import tempfile

HOME = os.environ["FAKE_GH"]
STORE = os.path.join(HOME, "prs.json")


def git(*a, check=True, **kw):
    return subprocess.run(("git",) + a, check=check, stdout=subprocess.PIPE, text=True, **kw).stdout.strip()


def load():
    with open(STORE, encoding="utf-8") as f:
        return json.load(f)


def save(prs):
    with open(STORE, "w", encoding="utf-8") as f:
        json.dump(prs, f, ensure_ascii=False, indent=1)


def opt(args, *names):
    for i, a in enumerate(args):
        if a in names:
            return args[i + 1]
        for n in names:
            if a.startswith(n + "="):
                return a[len(n) + 1:]
    return None


def head(origin, pr):
    return git("-C", origin, "rev-parse", "refs/heads/" + pr["headRefName"], check=False) if pr["state"] == "OPEN" \
        else pr["headRefOid"]


def full(origin, pr):
    sha = head(origin, pr)
    pr = dict({"url": "https://example.invalid/pull/%d" % pr["number"], "isDraft": False, "body": "",
               "isCrossRepository": False, "author": {"login": "me"}, "additions": 0, "deletions": 0,
               "statusCheckRollup": [], "comments": [], "mergeCommit": None}, **pr)
    # CI 결과는 그 커밋의 것이다. 새 커밋이 올라오면 아직 결과가 없다.
    if pr.get("checkedOid", sha) != sha:
        pr["statusCheckRollup"] = [{"status": "QUEUED", "conclusion": ""}]
    return dict(pr, headRefOid=sha)


def out(value, args):
    q = opt(args, "--jq", "-q")
    text = json.dumps(value, ensure_ascii=False)
    if q:
        text = subprocess.run(["jq", "-r", q], input=text, stdout=subprocess.PIPE, text=True, check=True).stdout.strip()
    print(text)


def fields(pr, args):
    want = opt(args, "--json")
    return {k: pr[k] for k in want.split(",")} if want else pr


def main(args):
    with open(os.path.join(HOME, "calls"), "a", encoding="utf-8") as f:
        f.write(" ".join(args) + "\n")
    if args[:2] == ["api", "user"]:
        return out({"login": "me"}, args)
    if args[:2] == ["repo", "view"]:
        return out({"defaultBranchRef": {"name": "main"}, "nameWithOwner": "me/toy", "squashMergeAllowed": True,
                    "rebaseMergeAllowed": True, "mergeCommitAllowed": not os.environ.get("FAKE_SQUASH")}, args)
    if args[:1] != ["pr"]:
        sys.exit("fake gh: 지원하지 않음: " + " ".join(args))
    cmd, args, prs = args[1], args[2:], load()
    origin = git("remote", "get-url", "origin")
    if cmd == "list":
        state, base = (opt(args, "--state", "-s") or "open").upper(), opt(args, "--base", "-B")
        branch = opt(args, "--head", "-H")
        found = [full(origin, p) for p in prs if state in ("ALL", p["state"])
                 and base in (None, p["baseRefName"]) and branch in (None, p["headRefName"])]
        return out([fields(p, args) for p in found], args)
    pr = next(p for p in prs if str(p["number"]) == args[0].rsplit("/", 1)[-1])
    if cmd == "view":
        if os.environ.get("FAKE_LOST_VIEW") and pr["state"] == "MERGED":
            sys.exit("HTTP 502")
        return out(fields(full(origin, pr), args), args)
    if cmd == "diff":
        base = git("-C", origin, "merge-base", pr["baseRefName"], head(origin, pr))
        return print(git("-C", origin, "diff", *(["--name-only"] if "--name-only" in args else []),
                         base, head(origin, pr)))
    if cmd == "checks":
        return out(full(origin, pr)["statusCheckRollup"], args)
    if cmd == "comment":
        path, body = opt(args, "--body-file", "-F"), opt(args, "--body", "-b")
        if path:
            body = sys.stdin.read() if path == "-" else open(path, encoding="utf-8").read()
        pr.setdefault("comments", []).append({"author": {"login": "me"}, "body": body})
        return save(prs)
    if cmd == "edit":
        pr["baseRefName"] = opt(args, "--base", "-B") or pr["baseRefName"]
        pr["body"] = opt(args, "--body", "-b") or pr.get("body", "")
        return save(prs)
    if cmd == "merge":
        sha = head(origin, pr)
        if opt(args, "--match-head-commit") not in (None, sha):
            sys.exit("Head branch was modified. Review and try the merge again.")
        if os.environ.get("FAKE_BEFORE_MERGE"):   # 확인과 머지 사이에 끼어든 다른 세션
            subprocess.run(os.environ["FAKE_BEFORE_MERGE"], shell=True, check=True)
        if os.environ.get("FAKE_QUEUE"):
            return None
        with tempfile.TemporaryDirectory() as tmp:
            ident = ("-c", "user.name=gh", "-c", "user.email=gh@example.invalid")
            git("clone", "-q", "-b", pr["baseRefName"], origin, tmp, stderr=subprocess.DEVNULL)
            if "--squash" in args or "-s" in args:
                git("-C", tmp, *ident, "merge", "-q", "--squash", sha)
                git("-C", tmp, *ident, "commit", "-qm", "%s (#%d)" % (pr["title"], pr["number"]))
            else:
                git("-C", tmp, *ident, "merge", "-q", "--no-ff", "-m", "Merge pull request #%d" % pr["number"], sha)
            git("-C", tmp, "push", "-q", "origin", "HEAD:" + pr["baseRefName"])
            pr.update(state="MERGED", headRefOid=sha, mergeCommit={"oid": git("-C", tmp, "rev-parse", "HEAD")})
        if os.environ.get("FAKE_AFTER_MERGE"):
            subprocess.run(os.environ["FAKE_AFTER_MERGE"], shell=True, check=True)
        return save(prs)
    sys.exit("fake gh: 지원하지 않음: pr " + cmd)


main(sys.argv[1:])
