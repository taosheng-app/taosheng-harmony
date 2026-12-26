import base64
import json
import unittest
from unittest.mock import patch

import verify as v


@patch.dict("os.environ", GITHUB_SHA="b" * 40)
class TestCLA(unittest.TestCase):
    def setUp(self):
        self.ids = [111]
        self.pr = dict(state="open", number=7, commits=1, base=dict(ref="community"),
                       head=dict(sha="a" * 40))
        self.file = None
        self.writes = 0
        p = patch.object(v, "api", self.api)
        p.start()
        self.addCleanup(p.stop)

    def api(self, path, body=None, **kwargs):
        if path.startswith(v.FILE + "?"):
            return self.file
        if path == v.FILE:
            self.writes += 1
            self.file = dict(content=body["content"], sha="stored")
        elif path == "pulls/7":
            return self.pr
        elif path.startswith("pulls/7/commits"):
            return [dict(author=dict(id=i) if i else None, sha="a" * 40) for i in self.ids]
        elif path.startswith("statuses/"):
            self.state = body["state"]
        else:
            self.fail(path)

    def check(self, expected, actor=None, text=v.SIGN):
        self.state = None
        comment = dict(user=dict(id=actor, type="User", login="example"), body=text,
                       issue_url=f"https://api.github.com/repos/{v.REPO}/issues/7",
                       created_at="2026-01-01T00:00:00Z", id=42) if actor else None
        v.check(self.pr, comment)
        self.assertEqual(self.state, expected)

    def test_identity_and_persistence(self):
        self.check("failure")
        self.check("failure", 222)
        self.check("failure", 111, "recheck")
        self.check("failure", 111, v.SIGN + " edited")
        self.assertEqual(self.writes, 0)
        self.check("success", 111)
        self.check("success", 111)
        self.pr["base"]["ref"] = "main"
        self.check("success")
        self.assertEqual(self.writes, 1)
        entry = json.loads(base64.b64decode(self.file["content"]))["signedContributors"][0]
        self.assertEqual((entry["id"], entry["document"]), (111, v.DOC))

    def test_multiple(self):
        self.ids = [111, 222]
        self.pr["commits"] = 2
        self.check("failure", 111)
        self.check("success", 222)
        self.ids.append(None)
        self.pr["commits"] += 1
        self.check("failure")

    def test_exempt_and_incomplete(self):
        self.ids = [v.OWNER]
        self.check("success")
        self.pr["commits"] = 256
        self.check("failure")
        self.pr["state"] = "closed"
        self.check(None)
        self.assertEqual(self.writes, 0)


if __name__ == "__main__":
    unittest.main()
