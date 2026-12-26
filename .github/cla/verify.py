"""Read GitHub metadata only. Never consume files, caches or artifacts from a PR."""
import base64
import json
import os
import re
import subprocess
import time
from pathlib import Path

REPO = "taosheng-app/taosheng-harmony"
DOC = "87761c3bea993d3228f7c4dba4833a2c282c6349"
SIGN = "I agree to the TaoSheng HarmonyOS CLA v2.1 and its copyright assignment terms"
BRANCH = "cla-signatures"
FILE = "contents/signatures/harmony-v2.1/cla.json"
OWNER = 24619544
CONTEXT = "CLA v2.1"


def api(path, body=None, *, pages=False, missing=False):
    cmd = ["gh", "api", f"repos/{REPO}/{path}"]
    if pages:
        cmd += ["--paginate", "--slurp"]
    if body is not None:
        cmd += ["--input", "-", "-X", "PUT" if path == FILE else "POST"]
    result = subprocess.run(cmd, input=json.dumps(body) if body else None,
                            text=True, capture_output=True)
    if result.returncode:
        if missing and "(HTTP 404)" in result.stderr:
            return None
        raise RuntimeError(f"GitHub API request failed: {path}")
    data = json.loads(result.stdout)
    return [item for page in data for item in page] if pages else data


def records():
    file = api(f"{FILE}?ref={BRANCH}", missing=True)
    if file is None:
        return None, []
    return file["sha"], json.loads(base64.b64decode(file["content"]))["signedContributors"]


def register(comment, authors, number, head):
    actor = comment["user"]
    if (actor["type"] != "User" or actor["id"] not in authors or
            actor["id"] == OWNER or comment["body"] != SIGN or
            comment["issue_url"] != f"https://api.github.com/repos/{REPO}/issues/{number}"):
        return
    for attempt in range(4):
        sha, rows = records()
        if any(r["id"] == actor["id"] and r["document"] == DOC for r in rows):
            return
        rows.append(dict(id=actor["id"], name=actor["login"], document=DOC,
                         comment_id=comment["id"], created_at=comment["created_at"],
                         pullRequestNo=number, head=head, statement=SIGN))
        content = json.dumps({"signedContributors": rows}, indent=2).encode()
        payload = dict(branch=BRANCH, message=f"Record CLA v2.1 for PR #{number}",
                       content=base64.b64encode(content).decode())
        if sha:
            payload["sha"] = sha
        try:
            api(FILE, payload)
            return
        except RuntimeError:
            if attempt == 3:
                raise
            time.sleep(attempt + 1)


def check(pr, comment=None):
    number, head = pr["number"], pr["head"]["sha"]
    if pr["state"] != "open" or pr["base"]["ref"] not in ("main", "community"):
        return
    if not re.fullmatch("[0-9a-f]{40}", head):
        raise ValueError("Invalid commit")
    commits = api(f"pulls/{number}/commits?per_page=100", pages=True)
    authors = {c["author"]["id"] for c in commits if c["author"]}
    complete = (len(commits) == pr["commits"] and bool(commits)
                and commits[-1]["sha"] == head and all(c["author"] for c in commits))
    if comment:
        register(comment, authors, number, head)
    _, rows = records()
    signed = {r["id"] for r in rows if r["document"] == DOC and r["statement"] == SIGN}
    if not complete:
        state, message = "failure", "Check commit attribution and PR size before merging"
    elif authors - signed - {OWNER}:
        state, message = "failure", "Unsigned author(s). Read CLA.md and reply on this PR."
    else:
        state, message = "success", "All identified commit authors signed or are exempt"
    if api(f"pulls/{number}")["head"]["sha"] != head:
        return
    print(f"PR #{number}: {state} - {message}")
    api(f"statuses/{head}", dict(state=state, context=CONTEXT, description=message,
        target_url=f"https://github.com/{REPO}/blob/{os.environ['GITHUB_SHA']}/CLA.md"))


def main():
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    if os.environ["GITHUB_REPOSITORY"] != REPO or event["repository"]["id"] != 1512274651:
        raise ValueError("Unexpected repository")
    if api("contents/CLA.md?ref=" + os.environ["GITHUB_SHA"])["sha"] != DOC:
        raise ValueError("CLA changed. Review and version the signature policy.")
    if os.environ["GITHUB_EVENT_NAME"] == "issue_comment":
        number = int(event["issue"]["number"])
        comment = api("issues/comments/" + str(int(event["comment"]["id"])))
        if comment["body"] == event["comment"]["body"] and comment["user"]["id"] == event["sender"]["id"]:
            check(api(f"pulls/{number}"), comment)
    else:
        run = event["workflow_run"]
        for item in api("pulls?state=open&per_page=100", pages=True):
            if (item["head"]["sha"] == run["head_sha"] and item["head"]["repo"]
                    and item["head"]["repo"]["id"] == run["head_repository"]["id"]):
                check(api("pulls/" + str(int(item["number"]))))


if __name__ == "__main__":
    main()
