"""Offline contract tests for a built AskEval. No simulator, model, credentials or network needed."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import blind


HERE = Path(__file__).resolve().parent
BUILD = HERE.parents[3] / ".build"


def step(ref, data, **extra):
    return dict(callId=ref, name="read", arguments={}, output=json.dumps(data), **extra)


def row(turn, text, steps, **answer):
    return dict(id=turn, config="synthetic", question=turn, answer=dict(answer=text, **answer),
                steps=steps, checkFailures=["stale"])


class Replay(unittest.TestCase):
    def check(self, checks, results, failure=None, follow=None):
        question = dict(id="T", project="Lumen Notes", question="T", truth="test", checks=checks)
        if follow:
            question.update(then=["T.2"], followUpChecks=[follow])
        with tempfile.TemporaryDirectory(dir=BUILD) as folder:
            path = Path(folder)
            (path / "questions").write_text(json.dumps([question]))
            (path / "raw").write_text(json.dumps(results))
            run = subprocess.run([BUILD / "debug/AskEval", f"--questions={path}/questions",
                                  f"--replay={path}/raw", f"--out={path}"],
                                 env={}, capture_output=True, text=True, timeout=15)
            self.assertEqual(run.returncode, 1 if failure else 0, run.stderr)
            if failure:
                self.assertIn(failure, run.stderr)
            else:
                self.assertTrue(all(item["failures"] == [] for item in blind.load(path / "checks.json")))
            self.assertFalse((path / "results.json").exists())

    def test_first_sentence_and_rank(self):
        check = dict(firstMatches=["^Beta", "1234[.]5%"], maxSentences=2)
        self.check(check, [row("T", "Beta 1,234.5%[1]。Alpha 10%。", [])])
        self.check(check, [row("T", "Alpha 10%。Beta 1,234.5%。", [])], "First sentence")
        self.check(check, [row("T", "Beta 1,234.5%。OK. Next.", [])], "Too many sentences")

    def test_equivalent_reads_must_match_whole_rows(self):
        check = dict(evidence=[dict(anyOf=[dict(includes={"rows": [{"name": "foo", "count": 5}]}),
                                           dict(output={"summary.foo": 5})])])
        data = dict(rows=[dict(name="foo", count=2), dict(name="bar", count=5)])
        self.check(check, [row("T", "5", [step("x", data)])], "Missing evidence")
        data["rows"][0]["count"] = 5
        self.check(check, [row("T", "5", [step("x", data)])])
        self.check(check, [row("T", "5", [step("x", dict(summary=dict(foo=5)))])])
        self.check(dict(invalid=True), [row("T", "5", [])], "discarded field")

    def test_card_requires_own_evidence(self):
        fields = dict(value=5.2, field="rate", source="posthog", format="percent")
        check = dict(cards=[dict(fields=fields, read=dict(output=dict(rate=5.2, eligible=1000)))])
        reads = [step("x", dict(rate=5.2, eligible=1000, unrelated=5.2)), step("y", dict(rate=5.2, eligible=20))]
        card = dict(fields, callId="x")
        turn = row("T", "5.2%[1]", reads, cards=[card])
        self.check(check, [turn])
        for key, wrong in dict(field="unrelated", callId="y", source="web", format="count").items():
            card[key] = wrong
            self.check(check, [turn], "Card 1")
            card[key] = dict(fields, callId="x")[key]
        reads[0]["source"] = "stripe"
        self.check(check, [turn], "Card 1")
        reads[0]["projectId"] = "another-project"
        self.check(check, [turn], "outside the expected project")

    def test_previous_value_is_independent(self):
        check = dict(cards=[dict(fields=dict(value=42, previous=8), read=dict(output=dict(day=2, n=42)),
                                 previousRead=dict(output=dict(day=1, n=8)))])
        card = dict(callId="x", field="n", value=42, previous=8, previousField="n", previousCallId="y")
        turn = row("T", "42 vs 8", [step("x", dict(n=42, day=2)), step("y", dict(n=8, day=1))], cards=[card])
        self.check(check, [turn])
        del card["previousCallId"]
        self.check(check, [turn], "Card 1")

    def test_same_window_not_same_filter(self):
        first = step("x", dict(current={"from": 2}, previous={"from": 1}))
        second = step("y", dict(current={"from": 1}))
        first["arguments"] = {"from": 2}
        second["arguments"] = {"from": 1}
        turn = row("T", "42", [second, first])
        self.check(dict(noRedundantReads=True), [turn], "Repeated read")
        second["arguments"]["platform"] = "ios"
        self.check(dict(noRedundantReads=True), [turn])
        second["arguments"] = first["arguments"]
        self.check(dict(noRedundantReads=True), [turn], "Repeated read")

    def test_follow_up_resolves_retained_visual_only(self):
        check = dict(maxSteps=0, chart=dict(read=dict(turn=1), fields=dict(kind="bars", unit="minutes"), points=dict(a=11.8)))
        visual = dict(kind="bars", money=False, partialLast=False, unit="minutes",
                      points=[dict(label="a", value=11.8), dict(label="b", value=6.4)])
        prior = row("T", "11.8", [step("x", {}, visual=visual)])
        turn = dict(row("T.2", "[[chart1]]", [], charts=["x"]), availableCharts=["x"])
        self.check({}, [turn, prior], follow=check)
        self.check({}, [prior], "Missing or mismatched", follow=check)
        self.check({}, [prior, dict(turn, availableCharts=[])], "No resolvable", follow=check)
        self.check({}, [prior, dict(turn, steps=prior["steps"])], "Excess tool calls", follow=check)
        for key, wrong in dict(points=[], money=None, unit="count").items():
            visual[key], before = wrong, visual[key]
            self.check({}, [prior, turn], "No resolvable", follow=check)
            visual[key] = before
        visual["points"][0]["value"] = 12
        self.check({}, [prior, turn], "No resolvable", follow=check)

    def test_retention_eligibility(self):
        check = dict(chart=dict(read={}, retentionDay=30))
        facts = dict(averageOverPeople=dict(day30=100), returnedPeople=dict(day30=10))
        cohort = dict(label="old", size=100, rates=[1] + [None]*29 + [0.1])
        recent = dict(label="new", size=500, rates=[1])
        data = dict(period="Day", rows=[cohort, recent], mean=cohort["rates"][:])
        visual = dict(kind="retention", points=[], money=False, partialLast=False, retention=data)
        turn = row("T", "D30", [step("x", facts, visual=visual)], charts=["x"])
        self.check(check, [turn])
        recent["rates"] = cohort["rates"]
        self.check(check, [turn], "No resolvable")
        data["mean"] = data["mean"][:15]
        self.check(check, [turn], "No resolvable")

    def test_mutation_scope_and_error(self):
        turn = dict(row("T", "Saved", []), memory=["saved: example"], memoryScopes=["*"])
        self.check(dict(memoryScopes=["*"]), [turn])
        self.check(dict(memoryScopes=[]), [turn], "memory scope")
        self.check(dict(memoryScopes=["Lumen Notes"]), [turn], "memory scope")
        self.check({}, [dict(turn, error="failed")], "No answer")


class Blind(unittest.TestCase):
    def test_incomplete_session_cannot_win(self):
        turns = blind.side({"T": row("T", "", [])}, [("T", "T"), ("T.2", "T.2")])
        self.assertEqual(len(turns), 2)
        key = {1: dict(domain="growth", session="T", candidate="A", missingA=True)}
        votes = [dict(pair=1, severeA=False, severeB=False, prefer="A")]
        self.assertEqual(blind.score(key, votes)["net"], -1)

    def test_strip_provider_and_group_repeats(self):
        data = row("T", "5", [step("model-id", {})], cards=[dict(callId="model-id")], charts=["model-id"])
        packet = json.dumps(blind.side({"T": data}, [("T", "T")]))
        self.assertNotIn("synthetic", packet)
        self.assertNotIn("model-id", packet)
        key = {i: dict(domain="growth", session=i // 2, candidate="A") for i in range(3)}
        votes = [dict(pair=i, severeA=(i == 2), severeB=True, prefer="B") for i in range(3)]
        scores = blind.score(key, votes)
        self.assertEqual(scores["sessions"], 2)
        self.assertEqual(scores["pairs"], {"win": 2, "both_failed": 1})
        self.assertEqual(scores["net"], 0.5)
        with self.assertRaises(ValueError):
            blind.score(key, votes[:-1])


if __name__ == "__main__":
    unittest.main()
