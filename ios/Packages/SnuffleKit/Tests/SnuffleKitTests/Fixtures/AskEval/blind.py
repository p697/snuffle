#!/usr/bin/env python3
"""Pair private AskEval recordings by conversation, then reveal signed outcomes after grading."""
import argparse
import json
import random
import secrets
import statistics
from collections import Counter, defaultdict
from pathlib import Path


def load(path):
    return json.loads(path.read_text())


def save(path, data):
    with path.open("x") as file:
        json.dump(data, file, ensure_ascii=False, indent=2)
        file.write("\n")


def recording(path, config):
    rows = [row for row in load(path) if not config or row["config"] == config]
    if len({row["config"] for row in rows}) != 1 or len({row["id"] for row in rows}) != len(rows):
        raise ValueError(f"{path}: select one configuration and one run per file")
    return rows[0]["config"], {row["id"]: row for row in rows}


def side(rows, turns):
    """Replace provider-dependent tool IDs with local names. Preserve cross-turn chart and card references."""
    names, answers, items = {}, [], {"review": {}, "image": {}}

    def anonymous(value, key=""):
        if isinstance(value, dict):
            return {k: anonymous(v, k) for k, v in value.items()}
        if isinstance(value, list):
            return [anonymous(v, key) for v in value]
        if not isinstance(value, str):
            return value
        if key.lower().endswith("callid") or key == "charts":
            return names.get(value, "?")
        if key in ("review", "image", "images"):
            return items["review" if key == "review" else "image"].get(value, "?")
        if value in names:
            return names[value]
        return value

    def tool_output(raw):
        try:
            data = json.loads(raw)
        except json.JSONDecodeError:
            return raw
        return json.dumps(anonymous(data), ensure_ascii=False, separators=(",", ":"))

    for turn, words in turns:
        row = rows.get(turn)
        if not row and answers and not answers[-1]["answer"].get("answer"):
            # A failed first turn stops AskEval. Keep the failed session in the denominator.
            answers.append(dict(answer={}, evidence=[]))
            continue
        if not row or row["question"] != words:
            raise ValueError(f"{turn}: missing or different prompt")
        evidence = []
        for step in row["steps"]:
            name = f"r{len(names) + 1}"
            names[step["callId"]] = name
            listed = step.get("listed") or {}
            kind = listed.get("kind")
            if kind in items:
                for i, local in enumerate(listed.get("ids", []), 1):
                    items[kind][local] = f"{name}.{i}"
            evidence.append(dict(ref=name, tool=step["name"], arguments=anonymous(step["arguments"]),
                                 output=tool_output(step["output"]), visual=anonymous(step.get("visual"))))
        answer = {k: v for k, v in (row.get("answer") or {}).items() if k not in ("remember", "forget", "mood")}
        answers.append(dict(answer=anonymous(answer), evidence=evidence))
    return answers


def pair(args):
    if len(args.left) != len(args.right):
        raise ValueError("Supply matching left and right recordings for each repeat")
    questions = load(args.questions)
    if not questions or len({q["id"] for q in questions}) != len(questions):
        raise ValueError("Supply distinct questions")
    rng = random.SystemRandom()
    packets, key, configs = [], {}, set()
    for left, right in zip(args.left, args.right):
        old, baseline = recording(left, args.config)
        new, candidate = recording(right, args.config)
        configs.add((old, new))
        if len(configs) > 1:
            raise ValueError("Use a separate comparison for each configuration pair")
        if old != new and not args.product:
            raise ValueError("Different model configurations require a separate --product comparison")
        for q in questions:
            turns = [(q["id"], q["question"])] + [
                (f"{q['id']}.{i}", words) for i, words in enumerate(q.get("then", []), 2)]
            first, second = side(baseline, turns), side(candidate, turns)
            flipped = rng.choice([True, False])
            if flipped:
                first, second = second, first
            token = secrets.token_hex(8)
            packets.append(dict(pair=token, project=q.get("project"), truth=q["truth"],
                                turns=[dict(question=words, A=a, B=b) for (_, words), a, b in zip(turns, first, second)]))
            key[token] = dict(session=q["id"], domain=q.get("domain", "other"),
                              candidate="A" if flipped else "B", left=old, right=new, assessSupport=True,
                              missingA=any(not t["answer"].get("answer") for t in first),
                              missingB=any(not t["answer"].get("answer") for t in second))
    rng.shuffle(packets)
    args.out.mkdir(parents=True, exist_ok=False)
    save(args.out / "key.json", key)
    save(args.out / "pairs.json", packets)
    save(args.out / "votes.json", [dict(pair=p["pair"], severeA=None, severeB=None, supportA=None, supportB=None,
                                        prefer=None, reason="") for p in packets])


def score(key, votes):
    if not key or len(votes) != len(key) or {v["pair"] for v in votes} != set(key):
        raise ValueError("Grade every pair exactly once")
    sessions = defaultdict(list)
    counts = Counter()
    for vote in votes:
        record = key[vote["pair"]]
        a, b = vote["severeA"], vote["severeB"]
        if not isinstance(a, bool) or not isinstance(b, bool):
            raise ValueError("Decide severity for both sides before revealing identities")
        a, b = a or record.get("missingA"), b or record.get("missingB")
        # Older packets only asked for severity and preference. New ones also distinguish a checked answer
        # from missing evidence. A neutral score keeps the pair in the denominator without awarding either side.
        support = (vote.get("supportA"), vote.get("supportB"))
        if record.get("assessSupport") or support != (None, None):
            if any(value not in ("verified", "unknown", "not_needed") for value in support):
                raise ValueError("Grade support for each side: verified, unknown or not_needed")
        if a and b:
            outcome = "both_failed"
        elif (not a and support[0] == "unknown") or (not b and support[1] == "unknown"):
            outcome = "inconclusive"
        elif not a and not b and vote["prefer"] == "tie":
            outcome = "tie"
        else:
            winner = "B" if a else "A" if b else vote["prefer"]
            if winner not in ("A", "B"):
                raise ValueError("Expected A, B or tie")
            outcome = "win" if winner == record["candidate"] else "loss"
        sessions[record["domain"], record["session"]].append({"win": 1, "loss": -1}.get(outcome, 0))
        counts[outcome] += 1

    # Repeats get one conversation's weight. Resample the same number of conversations within each domain.
    groups = defaultdict(list)
    for (domain, _), values in sorted(sessions.items()):
        groups[domain].append(statistics.mean(values))
    rng = random.Random(2026)
    samples = sorted(sum(sum(rng.choices(g, k=len(g))) for g in groups.values()) / len(sessions) for _ in range(10000))
    return dict(pairs=dict(counts), sessions=len(sessions),
                net=sum(map(sum, groups.values())) / len(sessions), interval95=[samples[249], samples[9749]],
                domains={name: dict(n=len(g), net=statistics.mean(g)) for name, g in groups.items()})


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    modes = cli.add_subparsers(dest="command", required=True)
    prepare = modes.add_parser("pair")
    for flag in ("left", "right"):
        prepare.add_argument("--" + flag, type=Path, action="append", required=True)
    prepare.add_argument("--config")
    prepare.add_argument("--product", action="store_true")
    prepare.add_argument("--questions", type=Path, required=True)
    prepare.add_argument("--out", type=Path, required=True)
    reveal = modes.add_parser("score")
    reveal.add_argument("--key", type=Path, required=True)
    reveal.add_argument("--votes", type=Path, required=True)
    options = cli.parse_args()
    if options.command == "pair":
        pair(options)
    else:
        print(json.dumps(score(load(options.key), load(options.votes)), indent=2))
