#!/usr/bin/env python3
"""열린 PR 을 조율할 때 실수하면 되돌리기 어려운 일을 맡는다. 조율할 저장소 안에서 실행한다.

  coordinate.py scan                               열린 PR · 충돌 · 번호 겹침을 JSON 으로 출력 (fetch 만 한다)
  coordinate.py lock | unlock                      이 저장소의 조율을 한 세션만 하게 한다
  coordinate.py push <PR>                          지금 worktree 의 HEAD 를 PR 브랜치에 올린다 (force 없음)
  coordinate.py hold <PR> --reason-file <파일>      보류 이유를 PR 에 남긴다
  coordinate.py merge <PR> --sha <검증한 커밋> [--local-checks <파일>]

통합 브랜치가 원격 기본 브랜치가 아니면 모든 명령에 --base <브랜치> 를 붙인다.
exit: 0 성공 · 1 git/gh 실패이거나 머지가 끝나지 않음 · 2 조건이 맞지 않아 아무것도 하지 않음 · 3 머지했지만 다시 확인해야 함
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time

QUIET_MINUTES = 30
LIST_LIMIT = 200
MARK = "<!-- pr-coordinator:held"
FAILED = {"FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "ERROR"}
PASSED = {"SUCCESS", "NEUTRAL", "SKIPPED"}
LONG_LIVED = {"main", "master", "develop"}
VIEW = ("number,title,url,state,headRefName,headRefOid,baseRefName,isDraft,author,isCrossRepository,"
        "additions,deletions,statusCheckRollup")


class Stop(Exception):
    def __init__(self, message, code=2):
        super().__init__(message)
        self.code = code


def run(*cmd, ok=(0,)):
    # 훅 안에서 불려도 상속된 GIT_DIR 가 아니라 지금 디렉터리의 저장소를 본다.
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")}
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                       encoding="utf-8", errors="replace")
    if p.returncode not in ok:
        raise Stop("%s 실패(exit %d)\n%s" % (" ".join(cmd[:4]), p.returncode, p.stderr.strip()), 1)
    return p


def git(*args, ok=(0,)):
    return run("git", *args, ok=ok).stdout.rstrip("\n")


def git_ok(*args):
    return run("git", *args, ok=(0, 1)).returncode == 0


def gh_json(*args):
    return json.loads(run("gh", *args).stdout)


def common(name):
    return os.path.join(git("rev-parse", "--path-format=absolute", "--git-common-dir"), name)


def me():
    return run("gh", "api", "user", "--jq", ".login").stdout.strip()


# ---------------------------------------------------------------- 잠금

def proc(pid, field):
    try:
        p = subprocess.run(["ps", "-o", field + "=", "-p", str(pid)], stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, encoding="utf-8", errors="replace",
                           env=dict(os.environ, LC_ALL="C", TZ="UTC"))
    except OSError as e:
        raise Stop("ps 를 실행할 수 없음(%s). 샌드박스 밖에서 실행한다" % e)
    return p.stdout.strip()


def owner():
    """이 명령을 부른 Claude Code · Codex 프로세스. 셸은 명령마다 바뀌므로 조상에서 찾는다."""
    pid = os.environ.get("PR_COORDINATOR_PID")   # 테스트용
    if not pid:
        pid = str(os.getppid())
        while pid not in ("", "0", "1"):
            if os.path.basename(proc(pid, "comm")).lower() in ("claude", "codex"):
                break
            pid = proc(pid, "ppid")
        else:
            raise Stop("잠금 주인으로 쓸 Claude Code · Codex 프로세스를 찾지 못함")
    # Codex 는 한 프로세스가 여러 대화를 돌릴 수 있다.
    return {"pid": pid, "started": proc(pid, "lstart"), "thread": os.environ.get("CODEX_THREAD_ID", "")}


def read_lock():
    try:
        with open(common("pr-coordinator.lock"), encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return None


def alive(lock):
    return bool(lock["started"]) and proc(lock["pid"], "lstart") == lock["started"]


def lock():
    path, mine = common("pr-coordinator.lock"), owner()
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(mine, f)
    try:
        try:
            os.link(tmp, path)   # 내용까지 한 번에 생긴다
        except FileExistsError:
            held = read_lock()
            if held and held != mine and alive(held):
                raise Stop("다른 세션이 조율 중 (pid %s, 시작 %s UTC)" % (held["pid"], held["started"]))
            os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    need_lock()
    print("잠금 확보: pid %s" % mine["pid"])


def need_lock():
    if read_lock() != owner():
        raise Stop("이 세션이 잠금을 갖고 있지 않음. 먼저 lock 을 실행한다")


def unlock():
    if read_lock() is None:
        return
    need_lock()
    os.unlink(common("pr-coordinator.lock"))


# ---------------------------------------------------------------- 조회

def default_branch():
    return gh_json("repo", "view", "--json", "defaultBranchRef")["defaultBranchRef"]["name"]


def base_branch(given):
    return given or default_branch()


def long_lived(base_name):
    """PR 의 head 여도 고치거나 지우지 않는 브랜치."""
    return LONG_LIVED | {base_name, default_branch()}


def fetch():
    git("fetch", "--quiet", "--prune", "origin")


def has(sha):
    return run("git", "cat-file", "-e", sha + "^{commit}", ok=(0, 1, 128)).returncode == 0


def check_name(c):
    return " / ".join(filter(None, [c.get("workflowName"), c.get("name") or c.get("context")]))


def check_result(c):
    return (c.get("conclusion") or c.get("state") or "").upper()


def latest(rollup):
    """다시 돌린 검사는 마지막 것만 본다. 실패는 같은 실행을 다시 돌렸을 때만 지운다:
    push 와 pull_request 처럼 따로 돈 실행의 성공이 다른 쪽의 실패를 가리면 안 된다."""
    def run_id(c):
        m = re.search(r"/runs/(\d+)", c.get("detailsUrl") or "")
        return m and m.group(1)

    def replaces(new, old):
        return (check_name(new) == check_name(old) and check_result(new) not in ("SKIPPED", "NEUTRAL")
                and (check_result(old) not in FAILED or (run_id(new) and run_id(new) == run_id(old))))

    kept = []
    for c in sorted(rollup or [], key=lambda c: c.get("startedAt") or ""):
        kept = [k for k in kept if not replaces(c, k)] + [c]
    return kept


def checks(rollup):
    """failed · pending · passed · none. 취소됐거나 전부 건너뛴 검사는 결과가 없으므로 pending 이다."""
    results = [check_result(c) for c in latest(rollup)]
    if not results:
        return "none"
    if any(r in FAILED for r in results):
        return "failed"
    return "passed" if "SUCCESS" in results and all(r in PASSED for r in results) else "pending"


def merge_conflicts(a, b):
    p = run("git", "merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", a, b, ok=(0, 1))
    return [f for f in p.stdout.split("\0")[1:] if f] if p.returncode else []


def worktrees():
    found, path = {}, None
    for line in git("worktree", "list", "--porcelain").splitlines():
        if line.startswith("worktree "):
            path = line[9:]
        elif line.startswith("branch refs/heads/"):
            found[line[18:]] = (path, False)
        elif line == "detached" and os.path.exists(os.path.join(path, ".git")):
            # rebase 중에는 브랜치가 풀려 있다. update-refs 는 함께 옮길 아래 브랜치들이다.
            for state in ("rebase-merge/head-name", "rebase-apply/head-name", "rebase-merge/update-refs"):
                name = git("-C", path, "rev-parse", "--path-format=absolute", "--git-path", state)
                if os.path.exists(name):
                    with open(name, encoding="utf-8") as f:
                        for ref in re.findall(r"^refs/heads/(.+)$", f.read(), re.M):
                            found[ref] = (path, True)
    return found


def pushed_by_us():
    try:
        with open(common("pr-coordinator.pushed"), encoding="utf-8") as f:
            return set(f.read().split())
    except FileNotFoundError:
        return set()


def busy(branch, sha, trees, ours):
    """다른 세션이 아직 이 브랜치에서 일하고 있다는 흔적."""
    why, (path, rebasing) = [], trees.get(branch, (None, False))
    if rebasing:
        why.append("rebase 중: " + path)
    elif path and os.path.exists(os.path.join(path, ".git")):
        if git("-C", path, "status", "--porcelain", "--untracked-files=normal"):
            why.append("커밋하지 않은 변경: " + path)
    if git_ok("show-ref", "--verify", "--quiet", "refs/heads/" + branch):
        ahead = int(git("rev-list", "--count", sha + "..refs/heads/" + branch))
        if ahead:
            why.append("push 하지 않은 커밋 %d개" % ahead)
    minutes = int((time.time() - int(git("log", "-1", "--format=%ct", sha))) / 60)
    if sha not in ours and minutes < QUIET_MINUTES:
        why.append("%d분 전에 커밋됨" % max(minutes, 0))
    return why


def held(comments, login, sha):
    for c in reversed(comments or []):
        body = c.get("body") or ""
        if (c.get("author") or {}).get("login") == login and body.startswith(MARK):
            first, _, rest = body.partition("\n")
            m = re.search(r"head=(\w+) base=(\w+)", first)
            if m:
                return {"head": m.group(1), "base": m.group(2), "head_unchanged": m.group(1) == sha,
                        "reason": rest.strip()}
    return None


def numbered(path):
    """011_x.sql 처럼 순서를 파일 이름의 번호로 정하는 파일. 날짜(8자리, 2026-01-02)는 뺀다."""
    folder, name = os.path.split(path)
    m = re.match(r"(\d{2,})[_-](?!\d)", name)
    return (folder, int(m.group(1))) if m and len(m.group(1)) != 8 else None


def migration(path):
    """003_a.up.sql 과 003_a.down.sql 은 한 마이그레이션이다."""
    return re.sub(r"([._](up|down))?(\.\w+)?$", "", path, flags=re.I)


def number_collisions(base, prs):
    """이름이 달라 git 은 충돌로 보지 않지만 번호가 같은 파일."""
    where = {}
    for path in git("ls-tree", "-r", "--full-tree", "-z", "--name-only", base).split("\0"):
        if numbered(path):
            where.setdefault(numbered(path), {}).setdefault(path, set()).add("base")
    in_base = {k: set(v) for k, v in where.items()}
    for pr in prs:
        added = git("diff", "-z", "--no-renames", "--no-relative", "--name-only", "--diff-filter=A", base + "..." + pr["sha"])
        for path in added.split("\0"):
            if numbered(path):
                where.setdefault(numbered(path), {}).setdefault(path, set()).add("#%d" % pr["number"])
    return [{"number": n, "files": {p: sorted(w) for p, w in sorted(files.items())}}
            for (_, n), files in sorted(where.items())
            if len({migration(f) for f in files}) > 1 and set(files) != in_base.get((_, n))]


def scan(given):
    base_name, login = base_branch(given), me()
    raw = gh_json("pr", "list", "--state", "open", "--limit", str(LIST_LIMIT), "--json", VIEW + ",comments")
    fetch()
    base = git("rev-parse", "refs/remotes/origin/%s^{commit}" % base_name)
    trees, ours, keep = worktrees(), pushed_by_us(), long_lived(base_name)
    branches = {p["headRefName"]: p["number"] for p in raw if p["headRefName"] not in keep}
    prs, skipped = [], []
    for p in sorted(raw, key=lambda p: p["number"]):
        author = (p.get("author") or {}).get("login")
        entry = {"number": p["number"], "title": p["title"]}
        if p["isCrossRepository"] or author != login:
            skipped.append(dict(entry, why="fork 이거나 다른 사람(%s)의 PR" % author))
            continue
        if p["headRefName"] in keep:
            skipped.append(dict(entry, why="오래 쓰는 브랜치 %s 의 PR" % p["headRefName"]))
            continue
        sha = p["headRefOid"]
        if not has(sha):
            raise Stop("#%d 가 스캔 중에 바뀜. 다시 실행한다" % p["number"], 1)
        if len(p.get("comments") or []) >= 100:   # 목록은 오래된 것부터 100개만 준다
            p["comments"] = gh_json("pr", "view", str(p["number"]), "--json", "comments")["comments"]
        on_base = p["baseRefName"] == base_name
        if not on_base and p["baseRefName"] not in branches:
            skipped.append(dict(entry, why="base 가 %s" % p["baseRefName"]))
            continue
        prs.append(dict(entry, url=p["url"], branch=p["headRefName"], sha=sha, draft=p["isDraft"],
                        stacked_on=None if on_base else branches[p["baseRefName"]],
                        additions=p["additions"], deletions=p["deletions"], checks=checks(p["statusCheckRollup"]),
                        check_results=["%s: %s" % (check_name(c), check_result(c) or "대기")
                                       for c in latest(p["statusCheckRollup"])],
                        up_to_date=git_ok("merge-base", "--is-ancestor", base, sha),
                        conflicts_with_base=merge_conflicts(base, sha),
                        busy=busy(p["headRefName"], sha, trees, ours), held=held(p.get("comments"), login, sha)))
    pairs = []
    for i, a in enumerate(prs):
        for b in prs[i + 1:]:
            files = merge_conflicts(a["sha"], b["sha"])
            if files:
                pairs.append({"prs": [a["number"], b["number"]], "files": files})
    json.dump({"base": {"branch": base_name, "sha": base}, "prs": prs, "conflicts": pairs,
               "number_collisions": number_collisions(base, prs), "skipped": skipped,
               "truncated": len(raw) >= LIST_LIMIT}, sys.stdout, ensure_ascii=False, indent=1)
    print()


# ---------------------------------------------------------------- 변경

def view(number, base_name, login, merged_sha=None):
    p = gh_json("pr", "view", str(number), "--json", VIEW)
    author = (p.get("author") or {}).get("login")
    resume = p["state"] == "MERGED" and p["headRefOid"] == merged_sha
    if p["state"] != "OPEN" and not resume:
        raise Stop("#%d 는 열려 있지 않음: %s" % (number, p["state"]))
    if p["isCrossRepository"] or author != login:
        raise Stop("#%d 는 fork 이거나 다른 사람(%s)의 PR" % (number, author))
    if p["headRefName"] in long_lived(base_name):
        raise Stop("#%d 의 브랜치 %s 는 오래 쓰는 브랜치라 다루지 않음" % (number, p["headRefName"]))
    return p


def comment(number, body):
    with tempfile.NamedTemporaryFile("w", suffix=".md", encoding="utf-8") as f:
        f.write(body)
        f.flush()
        run("gh", "pr", "comment", str(number), "--body-file", f.name)


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read().strip()
    except OSError as e:
        raise Stop("읽을 수 없음: %s" % e)
    if not text:
        raise Stop("비어 있음: " + path)
    return text


def push(number, given):
    need_lock()
    p = view(number, base_branch(given), me())
    fetch()
    if git("status", "--porcelain", "--untracked-files=normal"):
        raise Stop("커밋하지 않은 변경이 있음")
    head = git("rev-parse", "HEAD")
    if head == p["headRefOid"]:
        raise Stop("올릴 커밋이 없음")
    if not has(p["headRefOid"]) or not git_ok("merge-base", "--is-ancestor", p["headRefOid"], head):
        raise Stop("HEAD 가 #%d 의 최신 커밋 %s 위에 있지 않음" % (number, p["headRefOid"]))
    git("push", "--quiet", "origin", "%s:refs/heads/%s" % (head, p["headRefName"]))
    with open(common("pr-coordinator.pushed"), "a", encoding="utf-8") as f:
        f.write(head + "\n")
    print(head)


def hold(number, reason_file, given):
    need_lock()
    reason, base_name = read_text(reason_file), base_branch(given)
    p = view(number, base_name, me())
    fetch()
    base = git("rev-parse", "refs/remotes/origin/" + base_name)
    comment(number, "%s head=%s base=%s -->\n%s\n" % (MARK, p["headRefOid"], base, reason))
    print("#%d 보류" % number)


def ready(number, p, sha, base_name, has_note):
    """머지해도 되는 상태가 아니면 멈춘다."""
    base = git("rev-parse", "refs/remotes/origin/" + base_name)
    if p["isDraft"]:
        raise Stop("#%d 는 draft" % number)
    if p["headRefOid"] != sha:
        raise Stop("검증한 커밋은 %s 인데 #%d 는 이제 %s" % (sha, number, p["headRefOid"]))
    if not git_ok("merge-base", "--is-ancestor", base, sha):
        raise Stop("%s 가 최신 %s(%s)를 담고 있지 않음. 합친 뒤 다시 검증한다" % (sha, base_name, base))
    state = checks(p["statusCheckRollup"])
    if state == "failed":
        raise Stop("#%d 의 CI 가 실패함" % number)
    if state != "passed" and not has_note:
        raise Stop("CI 결과가 없음(%s). 같은 검사를 직접 돌리고 --local-checks 로 결과를 준다" % state)


def merge(number, sha, local_checks, given):
    need_lock()
    base_name = base_branch(given)
    note = read_text(local_checks) if local_checks else None
    p = view(number, base_name, me(), merged_sha=sha)
    if p["baseRefName"] != base_name:
        raise Stop("#%d 의 base 가 %s 가 아니라 %s" % (number, base_name, p["baseRefName"]))
    fetch()
    if p["state"] == "OPEN":   # 아니면 지난번에 머지만 되고 끊긴 것이다. 뒤처리를 이어서 한다.
        ready(number, p, sha, base_name, bool(note))
        allowed = gh_json("repo", "view", "--json", "mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed")
        how = next(k for k in ("merge", "squash", "rebase")
                   if k == "rebase" or allowed["mergeCommitAllowed" if k == "merge" else "squashMergeAllowed"])
        run("gh", "pr", "merge", str(number), "--" + how, "--match-head-commit", sha)
    after = gh_json("pr", "view", str(number), "--json", "state,mergeCommit")
    if after["state"] != "MERGED":
        raise Stop("#%d 가 아직 머지되지 않음(%s). merge queue 나 필수 검사를 확인한다" % (number, after["state"]), 1)
    print("#%d 머지됨: %s" % (number, after["mergeCommit"]["oid"]))

    # 여기부터는 이미 머지된 뒤다. 하나가 실패해도 나머지를 마저 하고 3 으로 알린다.
    problems = []

    def step(what, action):
        try:
            action()
        except Stop as e:
            problems.append("%s: %s" % (what, e))

    def same_tree():
        fetch()
        if git("rev-parse", after["mergeCommit"]["oid"] + "^{tree}") != git("rev-parse", sha + "^{tree}"):
            raise Stop("머지 직전에 %s 가 움직여 검증한 내용과 다름. %s 를 다시 검증한다" % (base_name, base_name))

    def clean_branch():
        branch = p["headRefName"]
        # staging 처럼 이름으로는 알 수 없는 오래 쓰는 브랜치. 다른 PR 을 받은 적이 있으면 건드리지 않는다.
        if gh_json("pr", "list", "--state", "merged", "--base", branch, "--limit", "1", "--json", "number"):
            print("브랜치 %s 는 다른 PR 을 머지받은 적이 있어 남김. 그 위의 PR 도 base 를 바꾸지 않음" % branch)
            return
        for child in gh_json("pr", "list", "--state", "open", "--base", branch, "--json", "number"):
            run("gh", "pr", "edit", str(child["number"]), "--base", base_name)
            print("#%d 의 base 를 %s 로 바꿈" % (child["number"], base_name))
        # 브랜치를 지우면 같은 브랜치로 연 다른 PR 이 닫힌다.
        others = [o for o in gh_json("pr", "list", "--state", "open", "--head", branch,
                                     "--json", "number,isCrossRepository") if not o["isCrossRepository"]]
        if others:
            print("브랜치 %s 는 #%d 도 써서 남김" % (branch, others[0]["number"]))
        # 저장소 설정이 이미 지웠을 수 있다. 머지 뒤에 새 커밋이 올라왔으면 지우지 않는다.
        elif git("ls-remote", "--heads", "origin", "refs/heads/" + branch):
            git("push", "--quiet", "--force-with-lease=refs/heads/%s:%s" % (branch, sha),
                "origin", ":refs/heads/" + branch)

    def leave_note():
        first = "CI 대신 직접 돌린 검사 (`%s`)" % sha
        old = gh_json("pr", "view", str(number), "--json", "comments")["comments"]
        if not any((c.get("body") or "").startswith(first) for c in old):
            comment(number, "%s\n\n%s\n" % (first, note))

    step("머지 결과 확인", same_tree)
    if note:
        step("검사 결과 코멘트", leave_note)
    step("브랜치 정리", clean_branch)
    if problems:
        raise Stop("\n".join(problems), 3)


def main():
    top = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = top.add_subparsers(dest="cmd", required=True)
    cmds = {c: sub.add_parser(c) for c in ("scan", "lock", "unlock", "push", "hold", "merge")}
    for c in ("scan", "push", "hold", "merge"):
        cmds[c].add_argument("--base")
    for c in ("push", "hold", "merge"):
        cmds[c].add_argument("number", type=int)
    cmds["hold"].add_argument("--reason-file", required=True)
    cmds["merge"].add_argument("--sha", required=True)
    cmds["merge"].add_argument("--local-checks")
    a = top.parse_args()
    try:
        if a.cmd == "scan":
            scan(a.base)
        elif a.cmd == "lock":
            lock()
        elif a.cmd == "unlock":
            unlock()
        elif a.cmd == "push":
            push(a.number, a.base)
        elif a.cmd == "hold":
            hold(a.number, a.reason_file, a.base)
        else:
            merge(a.number, a.sha, a.local_checks, a.base)
    except Stop as e:
        print("pr-coordinator: %s" % e, file=sys.stderr)
        sys.exit(e.code)


if __name__ == "__main__":
    main()
