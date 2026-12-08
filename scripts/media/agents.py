#!/usr/bin/env python3
"""Sample agent sessions for filming, through the engine's generic agent API
(/v1/agents, docs/agents.md): the same reports Claude Code and Codex hooks
send, with invented projects and titles, so nothing from this machine shows.

    agents.py setup            report the sessions once
    agents.py feed SECONDS     keep them busy: activity and token use, so the
                               pulse, radar and burn pages have a heartbeat

The control config comes from GLANCE_CONTROL_CONFIG.
"""
import json
import os
import random
import sys
import time
import urllib.request

control = json.load(open(os.environ["GLANCE_CONTROL_CONFIG"]))
base = control["url"].rstrip("/")


def report(body):
    req = urllib.request.Request(base + "/v1/agents/report", method="POST", data=json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + control["token"], "Content-Type": "application/json"})
    return json.loads(urllib.request.urlopen(req, timeout=5).read())


SESSIONS = [
    # agent, session, project, machine, title, model, activities
    ("claude", "c1", "gateway", "studio", "Add rate limiting to the API", "claude-sonnet",
     ["running tests", "editing limiter.ts", "reading middleware.ts", "thinking"]),
    ("codex", "x1", "web", "studio", "Fix the flaky checkout test", "gpt-6",
     ["editing checkout.spec.ts", "running npm test", "reading cart.ts"]),
    ("opencode", "o1", "ml-pipeline", "buildbox", "Speed up feature extraction", "anthropic/claude-sonnet",
     ["python bench.py", "editing features.py", "profiling"]),
    ("claude", "c2", "docs", "studio", "Write the 0.3 release notes", "claude-haiku",
     ["reading CHANGELOG.md", "writing", "thinking"]),
    ("codex", "x2", "infra", "buildbox", "Tidy the deploy pipeline", "gpt-6",
     ["editing deploy.yml", "running terraform plan"]),
]


def base_report(s):
    agent, sid, project, machine, title, model, _ = s
    return {"agent": agent, "session": sid, "directory": "/srv/work/" + project, "machine": machine,
            "title": title, "model": model, "ttl": 7200}


def setup():
    t = time.time()
    for s in SESSIONS:
        r = base_report(s)
        report(dict(r, event="start", at=t - 600))
        report(dict(r, event="tool", activity=s[6][0], at=t))
        if s[0] != "codex":
            report(dict(r, event="update", cost=round(random.uniform(0.2, 4.8), 2)))


def feed(seconds):
    end = time.time() + seconds
    n = 0
    while time.time() < end:
        for s in SESSIONS[:3]:
            r = base_report(s)
            report(dict(r, event="tool", activity=random.choice(s[6]),
                        tokens={"input": random.randint(100, 400), "output": random.randint(10, 50),
                                "messages": ["m%d-%s" % (n, s[1])]}))
        n += 1
        time.sleep(1.0)


if __name__ == "__main__":
    if sys.argv[1] == "setup":
        setup()
    else:
        feed(float(sys.argv[2]))
