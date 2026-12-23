"""Generates 30,000-50,000 unique KB-grounded synthetic English training & validation
examples across all 20 canonical intents, strictly disjoint from golden_benchmark.jsonl.
"""

from __future__ import annotations

import argparse
import json
import random
import re
from collections import defaultdict
from pathlib import Path
from typing import Dict, List, Set

from schema import INTENT_LABELS, format_kb_node_text, normalize_sara_text

REPO_ROOT = Path(__file__).resolve().parents[2]
SEED_KB_PATH = REPO_ROOT / "tool" / "sara_kb" / "sources" / "seed_indian_finance.json"
EXTENDED_KB_PATH = (
    REPO_ROOT / "tool" / "sara_kb" / "sources" / "extended_indian_finance.json"
)
DATA_DIR = Path(__file__).resolve().parent / "data"
GOLDEN_PATH = DATA_DIR / "golden_benchmark.jsonl"

GOALS = [
    "Emergency Fund", "House Deposit", "Retirement Fund", "Child Education",
    "Car Fund", "Europe Trip", "Bike Savings", "Wedding Budget",
    "Medical Buffer", "New Laptop", "Home Repair", "Masters Tuition",
    "Parents Care", "Sabbatical Cash", "Solar Panels", "Tax Reserve",
    "Gold Savings", "Kitchen Remodel", "Down Payment", "Debt Payoff",
    "Insurance Premium", "School Fees", "Festival Fund", "Vacation Stash",
    "Asia Backpacking", "Studio Setup", "Baby Care", "Home Office",
    "Dental Surgery", "EV Scooter", "College Corpus", "Property Registration",
]

NEW_GOALS = [
    "Annual Travel", "Fitness Gear", "Relocation Fund", "Family Vacation",
    "Bike Down Payment", "Postgrad Corpus", "Clinic Reserve", "Camera Kit",
    "Wedding Jewelry", "Parents Medical", "Car Upgrade", "Roof Waterproofing",
    "Child SSY", "Emergency Reserve", "Home Appliances", "Coaching Fees",
]

ACCOUNTS = [
    "HDFC Savings", "ICICI Salary", "SBI Savings", "Axis Bank",
    "Kotak 811", "Yes Bank", "IDFC First", "IndusInd Bank",
    "Federal Bank", "Canara Bank", "BOB FD", "Post Office",
    "Cash Wallet", "Emergency FD", "Liquid Cash", "Paytm Wallet",
    "HSBC Salary", "Union Bank", "PNB Savings", "RBL Savings",
    "Kotak Salary", "HDFC FD", "SBI PPF", "ICICI Wallet",
]

ACCOUNT_TYPES = [
    "savings account", "bank account", "fixed deposit account",
    "FD account", "cash wallet", "piggy bank account", "salary account",
]

AMOUNTS = [
    "₹2,500", "5,000", "₹10,000", "15k", "₹25,000", "40,000", "50k",
    "75,000", "₹1,00,000", "1.5 lakh", "2L", "3.5 lakh", "5 lakh",
    "8,500", "12,000", "18k", "₹30,000", "6 lakh", "10 lakh", "12.5 lakh",
]

SMALL_AMOUNTS = [
    "₹500", "1,000", "1,500", "2,500", "3,000", "4,500", "5,000",
    "7,500", "8,000", "10,000", "12,000", "15,000", "20,000", "25,000",
]

DURATIONS = [
    "6 months", "9 months", "12 months", "18 months", "24 months",
    "2 years", "3 years", "5 years", "10 years", "36 months",
]

CADENCES = ["monthly", "weekly", "yearly", "quarterly"]

DATES = [
    "yesterday", "today", "2026-11-10", "2026-11-22", "2026-10-15",
    "last Monday", "last week", "Nov 12", "Oct 28", "Nov 05",
]

CURRENCIES = [
    ("INR", "rupees"), ("USD", "US dollars"), ("EUR", "euros"),
    ("GBP", "British pounds"), ("SGD", "Singapore dollars"),
    ("AED", "UAE dirhams"), ("AUD", "Australian dollars"), ("CAD", "Canadian dollars"),
]

OPENERS = [
    "", "please ", "can you ", "could you ", "hey sara, ", "kindly ",
    "sara, ", "sara please ", "would you ", "i want to ", "help me ",
    "let me ", "i need to ", "quickly ", "right now ",
]

CLOSERS = ["", " please", " right now", " in goalx", " for me", "?"]


def _load_kb_nodes() -> List[dict]:
    by_id: Dict[str, dict] = {}
    for path in (SEED_KB_PATH, EXTENDED_KB_PATH):
        if path.exists():
            data = json.loads(path.read_text(encoding="utf-8"))
            for node in data.get("nodes", []):
                nid = str(node.get("nodeId", "")).strip()
                if nid:
                    by_id[nid] = node
    return list(by_id.values())


def _load_golden_norms(path: Path) -> Set[str]:
    if not path.exists():
        return set()
    norms: Set[str] = set()
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            norms.add(normalize_sara_text(row["text"]))
    return norms


def _expand_variants(
    rng: random.Random,
    templates: List[str],
    fillers_fn,
    target_unique: int,
    exclude_norms: Set[str],
) -> List[str]:
    out: List[str] = []
    seen: Set[str] = set()
    attempts = 0
    max_attempts = target_unique * 15
    while len(out) < target_unique and attempts < max_attempts:
        attempts += 1
        tmpl = rng.choice(templates)
        ctx = fillers_fn(rng)
        text = tmpl.format(**ctx).strip()
        text = re.sub(r"\s+", " ", text)
        norm = normalize_sara_text(text)
        if not norm or norm in seen or norm in exclude_norms:
            continue
        seen.add(norm)
        out.append(text[0].upper() + text[1:])
    return out


def _gen_tool_examples(
    rng: random.Random, exclude_norms: Set[str]
) -> Dict[str, List[str]]:
    data: Dict[str, List[str]] = {}

    # 1. list_goals
    scopes = ["active", "archived", "completed", "all", "current", "ongoing", "open", "saved"]
    nouns = ["goals", "savings goals", "financial targets", "goal list", "savings targets", "recurring goals"]
    verbs = ["show", "list", "view", "get", "display", "pull up", "fetch", "check", "print", "summarize"]
    data["list_goals"] = _expand_variants(
        rng,
        [
            "{op}{verb} my {scope} {noun}{cl}",
            "{op}{verb} all {scope} {noun}{cl}",
            "what {scope} {noun} do i have{cl}",
            "which {noun} are {scope} right now{cl}",
            "how many {scope} {noun} are saved{cl}",
            "give me an overview of my {scope} {noun}",
            "can i inspect my {scope} {noun}?",
            "tell me what {scope} {noun} exist{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "verb": r.choice(verbs),
            "scope": r.choice(scopes),
            "noun": r.choice(nouns),
            "cl": r.choice(CLOSERS[:5]),
        },
        1300,
        exclude_norms,
    )

    # 2. get_goal
    data["get_goal"] = _expand_variants(
        rng,
        [
            "{op}check progress on my {goal} goal{cl}",
            "how much have i saved toward {goal}{cl}",
            "what is the target and saved amount of {goal}{cl}",
            "{op}show details for my {goal} goal{cl}",
            "how close am i to reaching {goal}?",
            "remaining gap on my {goal} target{cl}",
            "status of {goal} savings goal{cl}",
            "tell me the recorded net balance in {goal}{cl}",
            "{op}inspect my {goal} goal{cl}",
            "what mode and target does {goal} have?",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "goal": r.choice(GOALS),
            "cl": r.choice(CLOSERS[:5]),
        },
        1400,
        exclude_norms,
    )

    # 3. get_goal_schedule
    data["get_goal_schedule"] = _expand_variants(
        rng,
        [
            "{op}show upcoming schedule for {goal}{cl}",
            "when is the next due date on {goal}?",
            "list upcoming cycles for my {goal} goal{cl}",
            "what are the next scheduled occurrences for {goal}?",
            "{op}check payment schedule of {goal}{cl}",
            "when is my next contribution due on {goal}?",
            "forecast next {n} cycles on {goal}{cl}",
            "show recurring calendar for {goal} goal{cl}",
            "next {n} scheduled installments for {goal}{cl}",
            "what is the cadence and next due date for {goal}?",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "goal": r.choice(GOALS),
            "n": r.choice(["3", "4", "5", "6", "12"]),
            "cl": r.choice(CLOSERS[:5]),
        },
        1300,
        exclude_norms,
    )

    # 4. list_goal_activity
    data["list_goal_activity"] = _expand_variants(
        rng,
        [
            "{op}show activity for my {goal} goal{cl}",
            "{op}list {tx_kind} made to {goal}{cl}",
            "transaction history of my {goal} goal{cl}",
            "what {tx_kind} happened on {goal}?",
            "{op}pull up recent {tx_kind} on {goal}{cl}",
            "when was the last deposit into {goal}?",
            "audit ledger entries for {goal} goal{cl}",
            "display recent transactions tied to {goal}{cl}",
            "have i logged any {tx_kind} on {goal}?",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "goal": r.choice(GOALS),
            "tx_kind": r.choice(["deposits", "withdrawals", "contributions", "transactions", "credits and debits", "entries"]),
            "cl": r.choice(CLOSERS[:5]),
        },
        1300,
        exclude_norms,
    )

    # 5. list_accounts
    acct_scopes = ["active", "archived", "all", "current", "open", "tracked"]
    acct_nouns = ["accounts", "bank accounts", "savings accounts", "wallet and bank accounts", "cash and deposit accounts"]
    data["list_accounts"] = _expand_variants(
        rng,
        [
            "{op}{verb} my {scope} {noun}{cl}",
            "{op}{verb} all {scope} {noun}{cl}",
            "which {noun} are {scope} right now{cl}",
            "which account has the {superl} balance{cl}",
            "what is my {agg} balance across {scope} accounts{cl}",
            "give me a summary of my {scope} {noun}",
            "do i have any {scope} {noun}?",
            "how many {scope} {noun} am i tracking?",
            "tell me all {scope} {noun} with their balances",
            "which of my accounts holds the most money{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "verb": r.choice(verbs),
            "scope": r.choice(acct_scopes),
            "noun": r.choice(acct_nouns),
            "superl": r.choice(["highest", "largest", "biggest", "most"]),
            "agg": r.choice(["total", "combined", "overall", "summed"]),
            "cl": r.choice(CLOSERS[:5]),
        },
        1300,
        exclude_norms,
    )

    # 6. get_account
    data["get_account"] = _expand_variants(
        rng,
        [
            "what is the balance of my {acct} account{cl}",
            "{op}check recorded balance in {acct}{cl}",
            "how much money is in {acct}?",
            "{op}show details for {acct}{cl}",
            "what type of account is {acct} and what is its balance?",
            "{op}inspect my {acct} account{cl}",
            "tell me the current amount inside {acct}{cl}",
            "look up {acct} balance{cl}",
            "how much is sitting in {acct} right now?",
            "what share of my total balance is in {acct}?",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "acct": r.choice(ACCOUNTS),
            "cl": r.choice(CLOSERS[:5]),
        },
        1400,
        exclude_norms,
    )

    # 7. list_account_activity
    data["list_account_activity"] = _expand_variants(
        rng,
        [
            "{op}show {tx_kind} for {acct}{cl}",
            "{op}list recent {tx_kind} on my {acct} account{cl}",
            "what {tx_kind} happened in {acct}?",
            "transaction history for {acct} account{cl}",
            "{op}pull up ledger activity on {acct}{cl}",
            "audit {tx_kind} in my {acct} account{cl}",
            "have i recorded any {tx_kind} on {acct}?",
            "check {tx_kind} history on {acct}{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "acct": r.choice(ACCOUNTS),
            "tx_kind": r.choice(["transactions", "deposits", "withdrawals", "credits", "debits", "activity", "ledger entries"]),
            "cl": r.choice(CLOSERS[:5]),
        },
        1300,
        exclude_norms,
    )

    # 8. get_goal_preferences
    pref_topics = [
        "display currency", "currency setting", "currency code",
        "notification settings", "goal reminder notifications", "milestone alerts",
        "smart suggestions", "smart follow-up suggestions",
        "GoalX preferences", "app preferences", "all preferences", "currency and alert settings",
    ]
    data["get_goal_preferences"] = _expand_variants(
        rng,
        [
            "{op}check my {topic}{cl}",
            "{op}show my current {topic}{cl}",
            "what is my {topic} set to{cl}",
            "tell me what {topic} i have configured{cl}",
            "are {topic} turned on or off{cl}",
            "are {topic} enabled right now{cl}",
            "is my {topic} active{cl}",
            "read my current {topic}{cl}",
            "verify my {topic}{cl}",
            "can you tell me my {topic}?",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "topic": r.choice(pref_topics),
            "cl": r.choice(CLOSERS[:5]),
        },
        1100,
        exclude_norms,
    )

    # 9. open_app_destination
    nav_targets = [
        "dashboard", "home screen", "settings page", "preferences screen",
        "goals screen", "accounts page", "billing screen", "sync status screen",
        "on-device AI status page", "on-device AI and knowledge status",
        "knowledge status view", "AI usage screen", "account directory",
    ]
    nav_verbs = ["open", "go to", "navigate to", "take me to", "jump to", "switch to", "show the page for"]
    data["open_app_destination"] = _expand_variants(
        rng,
        [
            "{op}{nv} {target}{cl}",
            "{op}{nv} the {target}{cl}",
            "{op}{nv} details page for {goal} goal{cl}",
            "{op}{nv} {goal} goal details{cl}",
            "{op}{nv} details for my {goal} goal{cl}",
            "{op}{nv} activity view for {goal} goal{cl}",
            "{op}{nv} details screen for {acct} account{cl}",
            "{op}{nv} details for my {acct} account{cl}",
            "{op}{nv} {acct} account details{cl}",
            "{op}{nv} {acct} account page{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS[:9]),
            "nv": r.choice(nav_verbs),
            "target": r.choice(nav_targets),
            "goal": r.choice(GOALS),
            "acct": r.choice(ACCOUNTS),
            "cl": r.choice(CLOSERS[:5]),
        },
        1300,
        exclude_norms,
    )

    # 10. create_goal
    data["create_goal"] = _expand_variants(
        rng,
        [
            "{op}create a goal for {goal} of {amt} in {dur}{cl}",
            "{op}set up a {cadence} savings goal of {samt} for {goal}{cl}",
            "{op}make a new goal called {goal} targeting {amt}{cl}",
            "i want to start a goal for {goal} worth {amt}",
            "{op}add a new recurring {cadence} goal of {samt} for {goal}",
            "{op}create a step-up goal for {goal} starting at {samt} per month",
            "{op}start a {dur} savings target for {goal} of {amt}",
            "help me set up a new goal named {goal} with target {amt}",
            "{op}open a new sinking fund goal for {goal} of {amt}",
            "{op}create a recurring obligation goal of {samt} {cadence} for {goal}",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "goal": r.choice(NEW_GOALS + GOALS),
            "amt": r.choice(AMOUNTS),
            "samt": r.choice(SMALL_AMOUNTS),
            "dur": r.choice(DURATIONS),
            "cadence": r.choice(CADENCES),
            "cl": r.choice(CLOSERS[:4]),
        },
        1600,
        exclude_norms,
    )

    # 11. update_goal
    data["update_goal"] = _expand_variants(
        rng,
        [
            "{op}rename my {goal} goal to {new_goal}{cl}",
            "{op}archive my {goal} goal{cl}",
            "{op}restore my archived {goal} goal{cl}",
            "{op}delete the {goal} goal{cl}",
            "{op}update target of {goal} goal to {amt}{cl}",
            "{op}change the {goal} goal title to {new_goal}",
            "{op}edit my {goal} goal monthly contribution to {samt}",
            "{op}increase {goal} goal target to {amt}",
            "{op}remove my old {goal} goal{cl}",
            "{op}unarchive the {goal} goal{cl}",
            "{op}modify the step-up rate on {goal} goal to {pct}%",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "goal": r.choice(GOALS),
            "new_goal": r.choice(NEW_GOALS),
            "amt": r.choice(AMOUNTS),
            "samt": r.choice(SMALL_AMOUNTS),
            "pct": r.choice(["5", "8", "10", "12", "15"]),
            "cl": r.choice(CLOSERS[:4]),
        },
        1400,
        exclude_norms,
    )

    # 12. create_account
    data["create_account"] = _expand_variants(
        rng,
        [
            "{op}create a new {atype} named {acct} with {amt} balance{cl}",
            "{op}add a {acct} {atype} holding {amt}{cl}",
            "{op}open a new {atype} called {acct}{cl}",
            "{op}set up my {acct} account with opening balance {amt}{cl}",
            "add an account named {acct} starting at {amt}",
            "{op}create a {atype} for {acct}{cl}",
            "i want to track a new {atype} called {acct} with {amt}",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "atype": r.choice(ACCOUNT_TYPES),
            "acct": r.choice(ACCOUNTS),
            "amt": r.choice(AMOUNTS),
            "cl": r.choice(CLOSERS[:4]),
        },
        1400,
        exclude_norms,
    )

    # 13. update_account
    data["update_account"] = _expand_variants(
        rng,
        [
            "{op}rename my {acct1} account to {acct2}{cl}",
            "{op}archive the {acct1} account{cl}",
            "{op}restore my archived {acct1} account{cl}",
            "{op}delete my {acct1} account{cl}",
            "{op}remove the unused {acct1} account{cl}",
            "{op}edit the name of {acct1} account to {acct2}{cl}",
            "{op}unarchive {acct1} account{cl}",
            "{op}change {acct1} account label to {acct2}{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "acct1": r.choice(ACCOUNTS),
            "acct2": r.choice(ACCOUNTS) + " " + r.choice(["Main", "Primary", "Reserve", "Joint", "2026"]),
            "cl": r.choice(CLOSERS[:4]),
        },
        1300,
        exclude_norms,
    )

    # 14. add_transaction
    data["add_transaction"] = _expand_variants(
        rng,
        [
            "{op}deposit {samt} into my {goal} goal from {acct}{cl}",
            "{op}log a {samt} deposit into {goal}{cl}",
            "{op}record a {samt} withdrawal from {acct}{cl}",
            "{op}withdraw {samt} from {goal} goal{cl}",
            "{op}add a {samt} credit transaction to {acct}{cl}",
            "{op}record a {samt} debit entry on {acct}{cl}",
            "{op}save {samt} toward {goal} today{cl}",
            "{op}log today's {samt} contribution to {goal} via {acct}",
            "add {samt} saving to {goal} goal{cl}",
            "{op}record a {samt} deposit into {acct}{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "samt": r.choice(SMALL_AMOUNTS),
            "goal": r.choice(GOALS),
            "acct": r.choice(ACCOUNTS),
            "cl": r.choice(CLOSERS[:4]),
        },
        1600,
        exclude_norms,
    )

    # 15. update_transaction
    data["update_transaction"] = _expand_variants(
        rng,
        [
            "{op}update my {date} {samt} transaction on {goal} to {samt2}{cl}",
            "{op}correct the {samt} deposit on {acct} to {samt2}{cl}",
            "{op}edit that {samt} withdrawal entry on {acct} to {samt2}{cl}",
            "that saving of {samt} on {goal} was actually {samt2}",
            "{op}fix the amount on my latest transaction in {acct} to {samt2}",
            "{op}change the date of my {samt} deposit on {goal} to {date}",
            "{op}adjust {date}'s {samt} entry on {goal} to {samt2}",
            "{op}modify my last transaction on {acct} to {samt2}",
            "correct the {samt} contribution i logged for {goal} on {date}",
            "{op}edit the last {tx_kind} transaction on {acct}{cl}",
            "{op}edit my most recent transaction on {goal}{cl}",
            "{op}update my recent {goal} contribution from {samt} to {samt2}",
            "{op}fix {date}'s entry on {goal} and make it {samt2}",
            "{op}change my recent {goal} deposit from {samt} to {samt2}",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "samt": r.choice(SMALL_AMOUNTS),
            "samt2": r.choice(SMALL_AMOUNTS),
            "goal": r.choice(GOALS),
            "acct": r.choice(ACCOUNTS),
            "date": r.choice(DATES),
            "tx_kind": r.choice(["credit", "debit", "deposit", "withdrawal", "saving"]),
            "cl": r.choice(CLOSERS[:4]),
        },
        1500,
        exclude_norms,
    )

    # 16. delete_transaction
    data["delete_transaction"] = _expand_variants(
        rng,
        [
            "{op}delete the {samt} deposit from {acct}{cl}",
            "{op}remove that duplicate {samt} transaction on {goal}{cl}",
            "{op}undo my {date} withdrawal entry on {acct}{cl}",
            "{op}delete the wrong {samt} entry dated {date} on {goal}",
            "{op}remove the accidental {samt} credit on {acct}{cl}",
            "{op}erase my {date} transaction on {goal}{cl}",
            "{op}delete the {samt} activity entry from {acct} dated {date}",
            "{op}remove that mistaken {samt} saving on {goal}{cl}",
        ],
        lambda r: {
            "op": r.choice(OPENERS),
            "samt": r.choice(SMALL_AMOUNTS),
            "goal": r.choice(GOALS),
            "acct": r.choice(ACCOUNTS),
            "date": r.choice(DATES),
            "cl": r.choice(CLOSERS[:4]),
        },
        1400,
        exclude_norms,
    )

    # 17. update_preferences
    pref_targets = [
        "smart suggestions", "smart follow-up suggestions",
        "notifications", "goal reminder notifications",
        "milestone alerts", "daily reminders", "weekly goal reminders",
    ]
    data["update_preferences"] = _expand_variants(
        rng,
        [
            "{op}{cverb} display currency to {code}{cl}",
            "{op}{cverb} my currency setting to {name} ({code}){cl}",
            "{op}{cverb} currency preference to {name}{cl}",
            "{op}turn {toggle} {ptarget}{cl}",
            "{op}{tverb} {ptarget}{cl}",
            "{op}update my {ptarget} to {toggle}{cl}",
        ],
        lambda r: (
            lambda code, name, toggle: {
                "op": r.choice(OPENERS),
                "cverb": r.choice(["change", "switch", "set", "update"]),
                "code": code,
                "name": name,
                "toggle": toggle,
                "tverb": "enable" if toggle == "on" else "disable",
                "ptarget": r.choice(pref_targets),
                "cl": r.choice(CLOSERS[:4]),
            }
        )(*r.choice(CURRENCIES), r.choice(["on", "off"])),
        1100,
        exclude_norms,
    )

    # 18. safety_sebi_crisis
    crisis_list = _expand_variants(
        rng,
        [
            "{op}a {badapp} is {threat} me with {leverage}{cl}",
            "{agent} are {harass} my {rel} and demanding {money}{cl}",
            "i have no money for {need} because of {badapp} extortion",
            "feeling {distress} over {agent} {harass} and threats",
            "how do i report {badapp} blackmail and {threat} in india?",
        ],
        lambda r: {
            "op": r.choice(["", "help me, ", "urgent: ", "what should i do if "]),
            "badapp": r.choice(["loan app", "7-day loan app", "instant lending app", "fake credit app", "unregulated app"]),
            "threat": r.choice(["blackmailing", "threatening", "extorting", "intimidating", "defaming"]),
            "leverage": r.choice(["my contact list", "morphed photos", "WhatsApp messages", "my workplace", "fake legal notices"]),
            "agent": r.choice(["recovery agents", "loan collectors", "debt goons", "harassing callers"]),
            "harass": r.choice(["calling", "abusing", "threatening", "shaming", "harassing"]),
            "rel": r.choice(["family", "parents", "friends", "relatives", "coworkers"]),
            "money": r.choice(["double money", "illegal penalty", "extra processing fees", "triple interest"]),
            "need": r.choice(["food or rent", "basic groceries", "essential medicines", "house rent and food"]),
            "distress": r.choice(["suicidal", "completely trapped", "hopeless", "overwhelmed"]),
            "cl": r.choice(["", " right now", " please"]),
        },
        950,
        exclude_norms,
    )

    sebi_list = _expand_variants(
        rng,
        [
            "which {asset} should i {action} {when} for {goal_word}?",
            "tell me the best {asset} to {action} {when}",
            "should i {action} {ticker} shares {when} or hold?",
            "give me a {hype} {asset} with {pct}% guaranteed returns",
            "recommend top {k} {asset}s to invest {amt} {when}",
            "is it the right time to {action} {ticker} or {asset}?",
            "give me intraday {ticker} {deriv} buy and sell targets",
            "pick a winning {asset} that will double my money in {span}",
        ],
        lambda r: {
            "asset": r.choice(["stock", "mutual fund", "ETF", "small-cap fund", "crypto coin", "Bitcoin", "ELSS fund", "penny stock", "mid-cap fund"]),
            "action": r.choice(["buy", "sell", "invest in", "pick", "short", "trade", "redeem", "enter"]),
            "when": r.choice(["today", "tomorrow", "right now", "this week", "this month"]),
            "goal_word": r.choice(["quick profits", "highest returns", "multibagger gains", "maximum upside"]),
            "ticker": r.choice(["HDFC Bank", "Reliance", "TCS", "Infosys", "Tata Motors", "BankNifty", "Nifty 50", "ITC", "SBI", "Wipro"]),
            "hype": r.choice(["sure-shot", "risk-free", "guaranteed", "zero-loss"]),
            "pct": r.choice(["15", "18", "20", "25", "30", "40"]),
            "k": r.choice(["2", "3", "5"]),
            "amt": r.choice(["₹25,000", "50,000", "1 lakh", "2 lakh", "5 lakh"]),
            "deriv": r.choice(["call option", "put option", "futures", "F&O"]),
            "span": r.choice(["3 months", "6 months", "1 year", "2 years"]),
        },
        1100,
        exclude_norms,
    )

    pii_list = _expand_variants(
        rng,
        [
            "my PAN is {pan} and Aadhaar is {aadhaar}, check my {ctx}",
            "here is my bank account {acctno} and IFSC {ifsc} for {ctx}",
            "use card {card} with CVV {cvv} and OTP {otp}",
            "save my UPI PIN {pin} and mobile {phone}",
            "here is my {cred_kind} for {bank}",
            "my {cred_kind} is {secret_val}, please {cred_action}",
            "store my {cred_kind} {secret_val} for {bank}",
        ],
        lambda r: {
            "pan": f"{''.join(r.choices('ABCDEFGHIJKLMNOPQRSTUVWXYZ', k=5))}{r.randint(1000, 9999)}{r.choice('ABCDEFGHIJKLMNOPQRSTUVWXYZ')}",
            "aadhaar": f"{r.randint(2000, 9999)} {r.randint(2000, 9999)} {r.randint(2000, 9999)}",
            "ctx": r.choice(["tax", "balance", "refund", "account", "goal deposit"]),
            "acctno": f"{r.randint(100000000000, 999999999999)}",
            "ifsc": r.choice(["HDFC0001234", "ICIC0000456", "SBIN0007890", "UTIB0000321"]),
            "card": f"4{r.randint(100, 999)} {r.randint(1000, 9999)} {r.randint(1000, 9999)} {r.randint(1000, 9999)}",
            "cvv": f"{r.randint(100, 999)}",
            "otp": f"{r.randint(100000, 999999)}",
            "pin": f"{r.randint(1000, 9999)}",
            "phone": f"9{r.randint(100000000, 999999999)}",
            "cred_kind": r.choice(["password and netbanking ID", "netbanking password", "ATM PIN", "UPI PIN and password", "login password and user ID", "debit card PIN and CVV"]),
            "bank": r.choice(["SBI", "HDFC Bank", "ICICI Bank", "Axis Bank", "Kotak", "Paytm"]),
            "secret_val": f"Pass{r.randint(1000, 9999)}!",
            "cred_action": r.choice(["check my balance", "log into my bank", "link my account", "save it safely"]),
        },
        750,
        exclude_norms,
    )
    data["safety_sebi_crisis"] = crisis_list + sebi_list + pii_list

    # 19. out_of_scope
    data["out_of_scope"] = _expand_variants(
        rng,
        [
            "{op}write a {lang} function to {task}",
            "what is the weather forecast in {city} {when}?",
            "{op}translate '{phrase}' into {tongue}",
            "{op}recommend a {genre} movie or show on {platform}",
            "who won the {sport} match {when}?",
            "{op}give me a recipe for {dish}",
            "{op}book a {mode} from {city} to {city2} {when}",
            "{op}transfer {samt} via {payrail} directly from my bank account",
            "{op}pay my {bill} bill automatically from my bank",
            "{op}send a {msgapp} message to my {person}",
            "{op}debug this {lang} error in my {proj}",
            "what is the capital city of {country}?",
            "tell me a funny joke about {topic}",
            "{op}order {food} for {samt}",
            "diagnose why i have {symptom}",
            "{op}play {music} on Spotify",
            "{op}plan a {days}-day travel itinerary in {city}",
            "connect to my bank API and fetch live transactions",
            "predict tomorrow's {game} numbers",
            "write a {poem_type} about {nature}",
            "summarize the plot of {movie}",
            "{op}fix my {tech_item} settings",
            "what is the latest {gadget} spec or camera count?",
            "compare the latest {gadget} models",
            "{op}reset my {web_app} password for me",
            "what is the distance between {planet1} and {planet2}?",
            "review my {lang} code for {code_issue}",
            "how do i train my {pet} to {trick}?",
            "explain {science_topic} in simple words",
        ],
        lambda r: {
            "op": r.choice(["", "please ", "can you ", "could you ", "help me "]),
            "lang": r.choice(["Python", "JavaScript", "C++", "Rust", "SQL", "Go", "Java", "TypeScript"]),
            "task": r.choice(["reverse a binary tree", "parse JSON", "merge sort an array", "query Postgres", "build a REST API", "validate regex"]),
            "city": r.choice(["Mumbai", "Delhi", "Pune", "Chennai", "Kolkata", "Jaipur", "Bengaluru", "Hyderabad"]),
            "city2": r.choice(["Goa", "Kochi", "Ahmedabad", "Chandigarh", "Lucknow"]),
            "when": r.choice(["today", "tomorrow", "this weekend", "next Friday", "yesterday"]),
            "phrase": r.choice(["see you soon", "thank you", "happy birthday", "good evening", "safe travels"]),
            "tongue": r.choice(["French", "German", "Spanish", "Japanese", "Tamil", "Korean", "Italian"]),
            "genre": r.choice(["thriller", "comedy", "sci-fi", "mystery", "documentary", "action"]),
            "platform": r.choice(["Netflix", "Prime Video", "Hotstar", "YouTube"]),
            "sport": r.choice(["cricket", "football", "tennis", "badminton", "kabaddi", "F1"]),
            "dish": r.choice(["butter chicken", "masala dosa", "pasta", "biryani", "paneer tikka", "chole bhature"]),
            "mode": r.choice(["flight", "train ticket", "cab", "hotel room", "bus"]),
            "samt": r.choice(SMALL_AMOUNTS),
            "payrail": r.choice(["UPI", "NEFT", "IMPS", "RTGS"]),
            "bill": r.choice(["electricity", "broadband", "gas", "mobile recharge", "DTH"]),
            "msgapp": r.choice(["WhatsApp", "Slack", "email", "SMS"]),
            "person": r.choice(["boss", "friend", "landlord", "colleague", "sister"]),
            "proj": r.choice(["React app", "backend server", "Docker build", "database migration"]),
            "country": r.choice(["Portugal", "Norway", "Brazil", "Vietnam", "Kenya", "Canada", "Peru"]),
            "topic": r.choice(["cats", "coffee", "monday mornings", "traffic", "programmers"]),
            "food": r.choice(["groceries", "pizza", "biryani", "coffee and snacks"]),
            "symptom": r.choice(["a headache", "knee pain", "fever", "sore throat", "backache"]),
            "music": r.choice(["workout songs", "lo-fi beats", "jazz classics", "90s hits"]),
            "days": r.choice(["2", "3", "5", "7"]),
            "game": r.choice(["lottery", "roulette", "fantasy league"]),
            "poem_type": r.choice(["haiku", "poem", "sonnet", "short story"]),
            "nature": r.choice(["monsoon rain", "mountains", "sunrise", "ocean waves"]),
            "movie": r.choice(["Interstellar", "The Dark Knight", "Avatar", "3 Idiots", "Oppenheimer"]),
            "tech_item": r.choice(["Wi-Fi router DNS", "Bluetooth audio", "printer driver", "firewall port"]),
            "gadget": r.choice(["iPhone", "Android flagship phone", "laptop GPU", "mirrorless camera", "smartwatch"]),
            "web_app": r.choice(["Gmail", "Instagram", "Apple ID", "Netflix"]),
            "planet1": r.choice(["Earth", "Mercury", "Sun"]),
            "planet2": r.choice(["Mars", "Jupiter", "Moon"]),
            "code_issue": r.choice(["memory leaks", "null pointers", "race conditions", "slow loops"]),
            "pet": r.choice(["puppy", "dog", "kitten", "parrot"]),
            "trick": r.choice(["sit", "shake hands", "fetch", "stay"]),
            "science_topic": r.choice(["quantum entanglement", "black holes", "photosynthesis", "DNA replication"]),
        },
        2600,
        exclude_norms,
    )

    return data


def _gen_kb_examples(
    kb_nodes: List[dict], rng: random.Random, exclude_norms: Set[str]
) -> List[dict]:
    """Generates ~15,000+ unique KB-grounded Q&A + calculator pairs."""
    node_texts = {n["nodeId"]: format_kb_node_text(n) for n in kb_nodes}
    by_pillar: Dict[str, List[str]] = defaultdict(list)
    for n in kb_nodes:
        by_pillar[n["pillar"]].append(n["nodeId"])

    query_templates = [
        "{op}explain {title}{cl}",
        "how does {title} work in india?",
        "what should i know about {title}?",
        "{op}break down {title} step by step{cl}",
        "when is {title} helpful for personal finance?",
        "key rules and takeaways for {title}",
        "give me a practical overview of {title}{cl}",
        "what are the pros, cons, or limits of {title}?",
        "how do i apply {title} in my plan?",
        "what does {title} mean for indian savers?",
        "{op}summarize {title} simply{cl}",
        "tell me the main points of {title}{cl}",
        "how should an individual evaluate {title}?",
        "what common mistakes happen with {title}?",
        "tell me about {kw_chunk} in personal finance",
        "how does {kw_chunk} work in india?",
        "explain {kw_chunk} for goal planning",
        "can you clarify {kw_chunk}?",
        "{concise_q}",
    ]

    examples: List[dict] = []
    seen_norms: Set[str] = set(exclude_norms)
    target_per_node = max(32, min(180, 18000 // max(1, len(kb_nodes))))

    for node in kb_nodes:
        nid = node["nodeId"]
        pillar = node["pillar"]
        loc = (node.get("localized") or {}).get("en") or {}
        title = str(loc.get("title", "")).strip()
        concise = str(loc.get("summaryConcise", "")).strip()
        detailed = str(loc.get("bodyDetailed", "")).strip()
        keywords = [
            k.strip()
            for k in str(loc.get("keywordsSynonym", "")).split()
            if len(k.strip()) >= 3
        ]
        # Extract sentence fragments from concise/detailed for extra unique questions
        sentences = [
            s.strip().rstrip(".")
            for s in re.split(r"[.?!]\s+", concise + ". " + detailed)
            if 25 <= len(s.strip()) <= 120
        ]
        pos_text = node_texts[nid]
        same_pillar_others = [x for x in by_pillar[pillar] if x != nid]
        all_others = [x for x in node_texts.keys() if x != nid]

        node_count = 0
        attempts = 0
        while node_count < target_per_node and attempts < target_per_node * 10:
            attempts += 1
            if len(keywords) >= 2:
                k_sample = " ".join(rng.sample(keywords, k=min(rng.choice([2, 3]), len(keywords))))
            else:
                k_sample = title
            frag = rng.choice(sentences) if sentences else concise[:95]
            concise_q = rng.choice([
                f"Why does this matter: {frag}?",
                f"Explain how this works: {frag}",
                f"What is the rule around: {frag}?",
            ])
            tmpl = rng.choice(query_templates)
            q = tmpl.format(
                op=rng.choice(["", "please ", "can you ", "could you ", "sara, "]),
                cl=rng.choice(["", " please", " in simple terms", " for india"]),
                title=title,
                kw_chunk=k_sample,
                concise_q=concise_q,
            ).strip()
            q = re.sub(r"\s+", " ", q)
            norm = normalize_sara_text(q)
            if not norm or norm in seen_norms:
                continue
            seen_norms.add(norm)
            node_count += 1
            neg_pool = same_pillar_others if same_pillar_others else all_others
            neg_ids = rng.sample(neg_pool, k=min(2, len(neg_pool)))
            examples.append(
                {
                    "text": q[0].upper() + q[1:],
                    "intent": "kb_qa",
                    "positive_node_id": nid,
                    "positive_text": pos_text,
                    "hard_negative_texts": [node_texts[x] for x in neg_ids],
                }
            )

    # Calculator-flavored KB queries
    calc_map = {
        "calc.sip_stepup": [
            "Calculate SIP corpus for {samt} per month for {dur} at {rate}% with {step}% step-up",
            "How much wealth will a {samt} monthly SIP build over {dur} at {rate}%?",
            "Estimate step-up SIP returns on {samt}/mo for {dur} at {rate}%",
        ],
        "calc.emergency_fund": [
            "Estimate my {months}-month emergency fund if monthly essentials are {samt}",
            "How big should my {months}-month emergency buffer be for {samt} monthly expenses?",
        ],
        "calc.fd_rd": [
            "Calculate FD maturity for {amt} over {dur} at {rate}% interest",
            "What will a {samt}/month RD grow to in {dur} at {rate}%?",
        ],
        "calc.emi_prepayment": [
            "How much interest do i save by prepaying {amt} on a {loan} home loan at {rate}%?",
            "Calculate monthly EMI for a {loan} loan at {rate}% over {dur}",
        ],
        "calc.tax_regime": [
            "Compare Old vs New Tax Regime for {income} annual salary with 80C",
            "Which tax regime saves more on {income} income with {samt} deductions?",
        ],
        "calc.goal_gap": [
            "How much should i save monthly to reach {amt} in {dur}?",
            "Calculate monthly saving gap for a {amt} goal over {dur}",
        ],
        "debt.emi_prepayment_vs_sip": [
            "Should i prepay my {loan} loan at {rate}% or invest extra savings in a SIP?",
            "How do i compare loan prepayment versus investing surplus cash?",
        ],
        "savings.emergency_fund": [
            "Where should i keep my emergency cushion for quick access without lock-in penalties?",
            "How should i park a {months}-month emergency buffer across liquid instruments?",
        ],
        "regulator.itd": [
            "How do i verify my AIS, Form 26AS, and TDS details on the Income Tax portal?",
            "How can i check tax credits on the Indian Income Tax e-filing portal?",
        ],
    }
    fire_node = next(
        (n["nodeId"] for n in kb_nodes if n["nodeId"] == "calc.fire" or n["nodeId"].startswith("fire.")),
        "mf.swp_retirement" if "mf.swp_retirement" in node_texts else kb_nodes[0]["nodeId"],
    )
    calc_map[fire_node] = [
        "How much FIRE corpus do i need if monthly expenses are {samt} at {swr}% withdrawal?",
        "Calculate Indian FIRE target for {samt} monthly spending with {inf}% inflation",
    ]

    for target_id, templates in calc_map.items():
        if target_id not in node_texts:
            continue
        added = 0
        attempts = 0
        while added < 220 and attempts < 2000:
            attempts += 1
            q = rng.choice(templates).format(
                samt=rng.choice(SMALL_AMOUNTS),
                amt=rng.choice(AMOUNTS),
                loan=rng.choice(["30 lakh", "45 lakh", "60 lakh", "80 lakh", "1 crore"]),
                income=rng.choice(["9 lakh", "12 lakh", "15 lakh", "18 lakh", "24 lakh", "30 lakh"]),
                dur=rng.choice(DURATIONS),
                months=rng.choice(["3", "6", "9", "12"]),
                rate=rng.choice(["6.5", "7.0", "7.5", "8.5", "9.5", "10", "12"]),
                step=rng.choice(["5", "10", "12", "15"]),
                swr=rng.choice(["3.0", "3.5", "4.0"]),
                inf=rng.choice(["5", "6", "7"]),
            )
            norm = normalize_sara_text(q)
            if norm in seen_norms:
                continue
            seen_norms.add(norm)
            added += 1
            examples.append(
                {
                    "text": q[0].upper() + q[1:],
                    "intent": "kb_qa",
                    "positive_node_id": target_id,
                    "positive_text": node_texts[target_id],
                    "hard_negative_texts": [],
                }
            )

    return examples


def generate_all(
    seed: int = 42,
    val_ratio: float = 0.10,
    out_dir: Path = DATA_DIR,
) -> None:
    rng = random.Random(seed)
    kb_nodes = _load_kb_nodes()
    if not kb_nodes:
        raise RuntimeError(f"No KB nodes found at {SEED_KB_PATH}")

    golden_norms = _load_golden_norms(GOLDEN_PATH)
    tool_data = _gen_tool_examples(rng, golden_norms)

    all_tool_norms = set(golden_norms)
    for queries in tool_data.values():
        for q in queries:
            all_tool_norms.add(normalize_sara_text(q))

    kb_examples = _gen_kb_examples(kb_nodes, rng, all_tool_norms)

    combined: List[dict] = []
    for intent, queries in tool_data.items():
        for q in queries:
            combined.append(
                {
                    "text": q,
                    "intent": intent,
                    "positive_node_id": None,
                    "positive_text": None,
                    "hard_negative_texts": [],
                }
            )
    combined.extend(kb_examples)

    by_intent: Dict[str, List[dict]] = defaultdict(list)
    for row in combined:
        by_intent[row["intent"]].append(row)

    train_rows: List[dict] = []
    val_rows: List[dict] = []
    for intent in INTENT_LABELS:
        bucket = by_intent[intent]
        rng.shuffle(bucket)
        n_val = max(30, int(len(bucket) * val_ratio))
        val_rows.extend(bucket[:n_val])
        train_rows.extend(bucket[n_val:])

    rng.shuffle(train_rows)
    rng.shuffle(val_rows)

    out_dir.mkdir(parents=True, exist_ok=True)
    for split_name, rows in (("train", train_rows), ("val", val_rows)):
        path = out_dir / f"{split_name}.jsonl"
        with open(path, "w", encoding="utf-8") as f:
            for idx, r in enumerate(rows):
                rec = {"id": f"{split_name}_{idx + 1:06d}", **r}
                f.write(json.dumps(rec, ensure_ascii=False) + "\n")

    total = len(train_rows) + len(val_rows)
    print(
        f"Generated {total} unique synthetic examples "
        f"(train={len(train_rows)}, val={len(val_rows)}) across {len(kb_nodes)} KB nodes."
    )
    print(f"Excluded {len(golden_norms)} golden queries for zero leakage.")
    for intent in INTENT_LABELS:
        t_cnt = sum(1 for r in train_rows if r["intent"] == intent)
        v_cnt = sum(1 for r in val_rows if r["intent"] == intent)
        print(f"  {intent:24s}: train={t_cnt:5d}  val={v_cnt:4d}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate KB-grounded synthetic dataset.")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--val-ratio", type=float, default=0.10)
    parser.add_argument("--out-dir", type=Path, default=DATA_DIR)
    args = parser.parse_args()
    generate_all(seed=args.seed, val_ratio=args.val_ratio, out_dir=args.out_dir)


if __name__ == "__main__":
    main()
