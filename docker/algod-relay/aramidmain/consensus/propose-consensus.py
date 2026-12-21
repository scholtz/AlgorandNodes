#!/usr/bin/env python3
"""Check the Aramid consensus file against an algod build and propose the next one.

The Aramid chain runs on unmodified algod with its own protocols in consensus.json
(aramidmain-v1.0/1, /2, ...). Each of them is one Algorand protocol (its "base", recorded
in lineage.json) plus a few Aramid differences. This script reads the built-in protocols of
an algod build (the output of "goal protocols", see dump-protocols.sh) and

  --check   says whether the current file is complete for that build and whether Algorand
            has a newer protocol than the base of the newest Aramid version;
  --out     writes the proposed consensus file, the updated lineage and the report.

Rules (the report README.md says for every value which rule produced it):

 1. Nothing an existing Aramid version defines is changed or removed. The only exception is
    ApprovedUpgrades of the newest version, which gets the upgrade to the proposed one.
 2. A parameter the algod build knows and an existing Aramid version does not define is
    added: with the value of the version's base when the parameter is new in algod, with
    zero when --reference (the build the current file is known to work with) already knew
    it, because that build read the missing parameter as zero. A hard limit of LIMIT_PAIRS
    always gets the value of the base: zero never was a working value for it.
 3. A hard limit is never below the limit it belongs to (LIMIT_PAIRS). This is what keeps
    Aramid's large notes valid when algod adds a second limit such as
    MaxAbsoluteTxnNoteBytes. Only an added hard limit is raised; one the file defines too
    low is an error, not a silent change.
 4. The proposed version is the newest Algorand protocol with the differences of the newest
    Aramid version to its own base carried over, then "decisions" of lineage.json, then
    rule 3.
 5. Protocols of the file that are not Aramid's (copies of Algorand's) are kept as they are.

lineage.json: "versions" gives every Aramid version its base, the algod build it needs and
its state ("proposed" until its upgrade round has passed, then set to "on-chain" by hand).
"decisions" holds what the owner decided differently from these rules, per version:
{"aramidmain-v1.0/4": {"SomeParameter": value}}. A decision can set any parameter of a
version this run proposes, and of a version in the file only parameters the file does not
define.

Only the Python standard library is used.
"""
import argparse
import copy
import json
import re
import sys

PREFIX = "aramidmain-"
UPGRADES = "ApprovedUpgrades"
# (limit that is free of charge, hard limit): the hard limit must not be the lower one.
LIMIT_PAIRS = [
    ("MaxTxnNoteBytes", "MaxAbsoluteTxnNoteBytes"),
    ("MaxAppTotalArgLen", "MaxAbsoluteTotalArgLen"),
    ("MaxExtraAppProgramPages", "MaxAbsoluteExtraProgramPages"),
    ("LogicSigMaxSize", "MaxAbsoluteLogicSigProgramSize"),
]
HARD_LIMITS = {hard for _, hard in LIMIT_PAIRS}


class Problem(Exception):
    """An input the script must not guess around."""


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def zero(value):
    """The value algod reads for a parameter that is missing in the file."""
    if isinstance(value, bool):
        return False
    if isinstance(value, (int, float)):
        return 0
    if isinstance(value, str):
        return ""
    if isinstance(value, dict):
        return {key: zero(item) for key, item in value.items()}
    if isinstance(value, list):
        return []
    return None


def differences(entry, base):
    """What entry sets differently from base, for parameters both have (nested)."""
    out = {}
    for key, value in entry.items():
        if key == UPGRADES or key not in base or value == base[key]:
            continue
        if isinstance(value, dict) and isinstance(base[key], dict):
            nested = differences(value, base[key])
            if nested:
                out[key] = nested
        else:
            out[key] = value
    return out


def overlay(target, changes):
    for key, value in changes.items():
        if isinstance(value, dict) and isinstance(target.get(key), dict):
            overlay(target[key], value)
        else:
            target[key] = copy.deepcopy(value)


def flat(changes, prefix=""):
    """{'Payouts': {'Percent': 90}} -> [('Payouts.Percent', 90)]"""
    out = []
    for key, value in changes.items():
        if isinstance(value, dict) and value:
            out.extend(flat(value, prefix + key + "."))
        else:
            out.append((prefix + key, value))
    return out


def lookup(entry, dotted):
    for part in dotted.split("."):
        if not isinstance(entry, dict) or part not in entry:
            return None
        entry = entry[part]
    return entry


def short(name):
    """A protocol name for the report: the first 8 characters of a spec commit."""
    match = re.search(r"/tree/([0-9a-f]{8})[0-9a-f]*$", name)
    return match.group(1) if match else name


def aramid_versions(consensus):
    """Aramid versions of the file, oldest first, following their upgrade path."""
    names = [name for name in consensus if name.startswith(PREFIX)]
    if not names:
        raise Problem("the consensus file has no %s* protocol" % PREFIX)
    targets = {t for name in names for t in consensus[name].get(UPGRADES) or {}}
    first = [name for name in names if name not in targets]
    if len(first) != 1:
        raise Problem("no single first Aramid version: %s" % first)
    order = [first[0]]
    while True:
        nxt = list(consensus[order[-1]].get(UPGRADES) or {})
        if not nxt:
            break
        if len(nxt) != 1 or nxt[0] not in names or nxt[0] in order:
            raise Problem("%s: the upgrade path is not one line: %s" % (order[-1], nxt))
        order.append(nxt[0])
    if len(order) != len(names):
        raise Problem("Aramid versions outside the upgrade path: %s"
                      % sorted(set(names) - set(order)))
    return order


def next_name(name):
    match = re.match(r"^(.*/)(\d+)$", name)
    if not match:
        raise Problem("cannot derive the next version name from %r" % name)
    return "%s%d" % (match.group(1), int(match.group(2)) + 1)


def newest_upstream(upstream, start):
    """Follow Algorand's own upgrade path from start to its end."""
    name, seen = start, {start}
    while True:
        nxt = list(upstream[name].get(UPGRADES) or {})
        if not nxt:
            return name
        if len(nxt) != 1 or nxt[0] not in upstream or nxt[0] in seen:
            raise Problem("Algorand's upgrade path from %s is not one line at %s: %s; "
                          "name the protocol with --base" % (short(start), short(name), nxt))
        name = nxt[0]
        seen.add(name)


def complete(entry, base, reference_fields, added, prefix=""):
    """Rule 2: add every parameter of base that entry lacks. Returns nothing, fills added."""
    for key in sorted(base):
        value = base[key]
        if key not in entry:
            known_before = reference_fields is not None and prefix + key in reference_fields
            if known_before and prefix + key not in HARD_LIMITS:
                entry[key] = zero(value)
                source = "zero" if value == zero(value) else "zero-differs"
            else:
                entry[key] = copy.deepcopy(value)
                source = "base"
            added.append({"name": prefix + key, "value": entry[key], "source": source,
                          "base": value})
        elif isinstance(value, dict) and isinstance(entry[key], dict) and key != UPGRADES:
            complete(entry[key], value, reference_fields, added, prefix + key + ".")


def field_names(entry, prefix=""):
    names = set()
    for key, value in entry.items():
        names.add(prefix + key)
        if isinstance(value, dict) and key != UPGRADES:
            names |= field_names(value, prefix + key + ".")
    return names


def raise_limits(entry, raised, defined=(), name=""):
    """Rule 3. defined: the parameters the file defines for this version."""
    for free, hard in LIMIT_PAIRS:
        if free in entry and hard in entry and entry[hard] < entry[free]:
            if hard in defined:
                raise Problem("%s defines %s = %s below %s = %s: nothing in the file is "
                              "changed silently, decide what it should be"
                              % (name, hard, entry[hard], free, entry[free]))
            raised.append({"name": hard, "from": entry[hard], "to": entry[free], "limit": free})
            entry[hard] = entry[free]


def agrees(defined, decided):
    """A decision may name some parameters of a group (Payouts): compare those only."""
    if isinstance(defined, dict) and isinstance(decided, dict):
        return all(key in defined and agrees(defined[key], item)
                   for key, item in decided.items())
    return defined == decided


def decide(entry, decisions, upstream_fields, defined, name):
    """Apply the owner's decisions of lineage.json to one version. Returns report rows."""
    rows = []
    for key, value in decisions.items():
        if key not in upstream_fields or key == UPGRADES:
            raise Problem("decision for %s: %s is not a parameter of this algod build"
                          % (name, key))
        if key in defined:
            if not agrees(defined[key], value):
                raise Problem("decision for %s: %s is defined in the file as %s and cannot "
                              "become %s; to change a proposed version, generate again from "
                              "the file before the proposal (consensus<N>.json)"
                              % (name, key, json.dumps(defined[key]), json.dumps(value)))
            continue
        before = copy.deepcopy(entry.get(key))
        if isinstance(value, dict) and isinstance(entry.get(key), dict):
            overlay(entry[key], value)
        else:
            entry[key] = copy.deepcopy(value)
        rows.append({"name": key, "value": entry[key], "rule": before})
    return rows


def missing_fields(entry, base, prefix=""):
    out = []
    for key in sorted(base):
        if key not in entry:
            out.append(prefix + key)
        elif isinstance(base[key], dict) and isinstance(entry[key], dict) and key != UPGRADES:
            out.extend(missing_fields(entry[key], base[key], prefix + key + "."))
    return out


def ordered_like(entry, model):
    """entry with the key order of model, keys model lacks appended in sorted order."""
    out = {}
    for key in model:
        if key in entry:
            out[key] = entry[key]
    for key in sorted(entry):
        if key not in out:
            out[key] = entry[key]
    return out


def build(current, upstream, lineage, reference, args):
    """Returns (proposed consensus, proposed lineage, facts for the report)."""
    order = aramid_versions(current)
    known = lineage.get("versions", {})
    for name in order:
        if name not in known:
            raise Problem("lineage.json has no base for %s" % name)
        if known[name]["base"] not in upstream:
            raise Problem("the base of %s is not a protocol of this algod build: %s"
                          % (name, known[name]["base"]))
    upstream_fields = field_names(next(iter(upstream.values())))
    reference_fields = None
    if reference is not None:
        reference_fields = field_names(next(iter(reference.values())))

    decisions = lineage.get("decisions", {})
    for name in decisions:
        if name not in order and name != next_name(order[-1]):
            raise Problem("lineage.json has decisions for %s, which is neither in the file "
                          "nor the next version" % name)
    proposed = copy.deepcopy(current)
    facts = {"versions": [], "new": None}

    for name in order:
        base_name = known[name]["base"]
        base = upstream[base_name]
        entry = proposed[name]
        fact = {"name": name, "base": base_name, "label": known[name].get("label", ""),
                "differences": flat(differences(current[name], base)),
                "added": [], "raised": [], "obsolete": []}
        complete(entry, base, reference_fields, fact["added"])
        if fact["added"] and reference is None:
            # without the reference every missing parameter would count as new in algod and
            # get the value of the base, also where the nodes have been reading zero
            raise Problem("%s lacks parameters of this algod build: give --reference, the "
                          "'goal protocols' output of the build the current file works with "
                          "(algod %s in lineage.json)" % (name, lineage.get("algod", "?")))
        fact["decided"] = decide(entry, decisions.get(name, {}), upstream_fields,
                                 current[name], name)
        raise_limits(entry, fact["raised"], current[name], name)
        # the report shows what is in the file, also for a parameter raised after it was added
        for added in fact["added"]:
            added["value"] = lookup(entry, added["name"])
        fact["state"] = known[name].get("state", "on-chain")
        fact["algod"] = known[name].get("algod", "")
        for key in current[name]:
            if key in upstream_fields:
                continue
            item = {"name": key, "value": current[name][key], "state": "ignored-before"}
            if reference is not None and key in reference_fields:
                ref_base = reference.get(base_name, {})
                same = key in ref_base and ref_base[key] == current[name][key]
                item["state"] = "same-as-base" if same else "check"
            fact["obsolete"].append(item)
        facts["versions"].append(fact)

    last = order[-1]
    last_base_name = known[last]["base"]
    new_base_name = args.base or newest_upstream(upstream, last_base_name)
    if new_base_name not in upstream:
        raise Problem("--base is not a protocol of this algod build: %s" % new_base_name)
    facts["newest_upstream"] = new_base_name
    facts["last"] = last

    new_lineage = copy.deepcopy(lineage)
    new_lineage["algod"] = args.algod_version
    new_lineage.setdefault("decisions", {})
    for name in order:
        new_lineage["versions"][name].setdefault("state", "on-chain")

    if not args.no_new_version and new_base_name != last_base_name:
        new_name = next_name(last)
        if new_name in current or new_name in upstream:
            raise Problem("%s exists already" % new_name)
        last_base, new_base = upstream[last_base_name], upstream[new_base_name]
        carried = differences(current[last], last_base)
        new = copy.deepcopy(new_base)
        overlay(new, carried)
        new[UPGRADES] = {}
        decided = decide(new, decisions.get(new_name, {}), upstream_fields, {}, new_name)
        raised = []
        raise_limits(new, raised)
        carried_names = {name for name, _ in flat(carried)}
        adopted, both_changed = [], []
        for dotted in sorted(field_names(new_base)):
            if dotted == UPGRADES or isinstance(lookup(new_base, dotted), dict):
                continue
            old, now = lookup(last_base, dotted), lookup(new_base, dotted)
            if old != now and dotted in carried_names:
                both_changed.append({"name": dotted, "from": old, "to": now,
                                     "aramid": lookup(new, dotted)})
            # what the upgrade changes on the chain: the completed newest version
            # against the proposed one, whatever the reason
            before, after = lookup(proposed[last], dotted), lookup(new, dotted)
            if before != after:
                adopted.append({"name": dotted, "from": before, "to": after})
        delay = args.upgrade_delay
        if delay is None:
            previous = [d for name in order for d in (current[name].get(UPGRADES) or {}).values()]
            if not previous:
                raise Problem("no earlier upgrade to take the delay from: give --upgrade-delay")
            delay = previous[-1]
        low, high = proposed[last]["MinUpgradeWaitRounds"], proposed[last]["MaxUpgradeWaitRounds"]
        # algod checks the range before it reads 0 as "default", and a node that proposes a
        # block with a delay outside the range stops: 0 gets no exception here either
        if not low <= delay <= high:
            raise Problem("upgrade delay %d is outside %d..%d (MinUpgradeWaitRounds.."
                          "MaxUpgradeWaitRounds) of %s" % (delay, low, high, last))
        if len(new_name) > proposed[last]["MaxVersionStringLen"]:
            raise Problem("%s is longer than MaxVersionStringLen of %s" % (new_name, last))
        proposed[last][UPGRADES] = {new_name: delay}
        new = ordered_like(new, current[last])
        # the new version goes right after the newest existing one
        rebuilt = {}
        for key, value in proposed.items():
            rebuilt[key] = value
            if key == last:
                rebuilt[new_name] = new
        proposed = rebuilt
        new_lineage["versions"][new_name] = {"base": new_base_name, "label": args.base_label or "",
                                             "algod": args.algod_version, "state": "proposed"}
        facts["new"] = {"name": new_name, "base": new_base_name, "label": args.base_label or "",
                        "previous": last, "previous_base": last_base_name,
                        "carried": flat(carried), "adopted": adopted,
                        "both_changed": both_changed, "raised": raised, "delay": delay,
                        "decided": decided, "algod": args.algod_version,
                        "differences": flat(differences(new, new_base))}

    verify(current, proposed, upstream, order, facts)
    return proposed, new_lineage, facts


def verify(current, proposed, upstream, order, facts):
    """The promises of the rules, checked on the result. A failure is a bug of this script."""
    last = order[-1]
    for name in order:
        for key, value in current[name].items():
            if key == UPGRADES and name == last and facts["new"]:
                continue
            if isinstance(value, dict) and key != UPGRADES:
                for sub, item in value.items():
                    assert proposed[name][key][sub] == item, (name, key, sub)
            else:
                assert proposed[name][key] == value, (name, key)
    for name in proposed:
        if name.startswith(PREFIX):
            sample = next(iter(upstream.values()))
            assert not missing_fields(proposed[name], sample), (name, "incomplete")
            for free, hard in LIMIT_PAIRS:
                assert proposed[name][hard] >= proposed[name][free], (name, hard)
        else:
            assert proposed[name] == current[name], (name, "changed")
    assert set(current) <= set(proposed)
    aramid_versions(proposed)


def check(current, upstream, lineage):
    """Returns the lines of the check and whether a proposal is due."""
    order = aramid_versions(current)
    known = lineage.get("versions", {})
    lines, due = [], False
    sample = next(iter(upstream.values()))
    for name in order:
        if name not in known:
            raise Problem("lineage.json has no base for %s" % name)
        missing = missing_fields(current[name], sample)
        low = [hard for free, hard in LIMIT_PAIRS
               if free in current[name] and current[name].get(hard, 0) < current[name][free]]
        if missing or low:
            due = True
        lines.append("%s: %d parameters of this algod build are not defined%s%s" % (
            name, len(missing), ": " + ", ".join(missing) if missing else "",
            "; hard limits below their limit (algod would refuse valid transactions): "
            + ", ".join(low) if low else ""))
    last_base = known[order[-1]]["base"]
    if last_base not in upstream:
        raise Problem("the base of %s is not a protocol of this algod build" % order[-1])
    newest = newest_upstream(upstream, last_base)
    if newest != last_base:
        due = True
        lines.append("Algorand has a newer protocol than the base of %s: %s -> %s"
                     % (order[-1], short(last_base), short(newest)))
    else:
        lines.append("%s is based on the newest Algorand protocol of this build (%s)"
                     % (order[-1], short(newest)))
    return lines, due


def cell(value):
    return "`%s`" % json.dumps(value, sort_keys=True)


def table(header, rows):
    out = ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
    out.extend("| " + " | ".join(row) + " |" for row in rows)
    return out


def base_text(name, label):
    return "%s (`%s`)" % (label, short(name)) if label else "`%s`" % short(name)


def report(facts, lineage, args, current):
    new = facts["new"]
    out = ["# Aramid consensus parameters", "",
           "Generated by `propose-consensus.py` for algod %s%s. Do not edit: change the "
           "inputs and generate again (skill `aramid-consensus`)."
           % (args.algod_version,
              ", reference algod %s" % args.reference_version if args.reference_version else ""),
           "",
           "The Aramid chain runs on unmodified algod. Its protocols are defined in "
           "`../context-aramid/consensus.json`; each one is an Algorand protocol (the base) "
           "with the differences listed here. `lineage.json` records the bases.", "",
           "## Versions", ""]
    rows = []
    words = {"on-chain": "on the chain", "proposed": "**proposed**"}
    pending = []
    for fact in facts["versions"]:
        rows.append(["`%s`" % fact["name"], base_text(fact["base"], fact["label"]),
                     str(len(fact["differences"])), fact["algod"] or "",
                     words.get(fact["state"], fact["state"])])
        if fact["state"] == "proposed":
            pending.append((fact["name"], fact["algod"]))
    if new:
        rows.append(["`%s`" % new["name"], base_text(new["base"], new["label"]),
                     str(len(new["differences"])), new["algod"], words["proposed"]])
        pending.append((new["name"], new["algod"]))
    out += table(["Aramid version", "Algorand base", "Differences", "Needs algod", "State"],
                 rows)
    out += ["", "Files in `../context-aramid/`: `consensus.json` is the current file, "
            "`consensus<N>.json` the file as it was when `/<N>` was the newest version."]
    for name, algod in pending:
        out += ["", "**`%s` is proposed, not on the chain.** Its definition is not final "
                "until the owner agreed to it. A node that proposes blocks with this file "
                "votes for the upgrade, and after the upgrade a node without `%s` stops. "
                "The file must not reach a block-proposing node on a build older than algod "
                "%s: an older build accepts the name too, votes for it, and would run the "
                "version with other rules than the newer builds." % (name, name, algod or "?")]

    if new:
        out += ["", "## Proposed: `%s`" % new["name"], "",
                "Base: %s, the newest protocol of algod %s. `%s` approves the upgrade with a "
                "delay of %d rounds after the vote passed."
                % (base_text(new["base"], new["label"]), args.algod_version, new["previous"],
                   new["delay"]), "",
                "### Differences from the base", "",
                "Carried over from `%s` (its differences from its own base)." % new["previous"],
                ""]
        out += table(["Parameter", "Aramid", "Algorand base"],
                     [["`%s`" % name, cell(value), cell(lookup_base(args, new["base"], name))]
                      for name, value in new["carried"]])
        if new["raised"]:
            out += ["", "Hard limits raised to the limit they belong to, so that what is "
                    "valid on Aramid today stays valid:", ""]
            out += table(["Parameter", "Aramid", "Algorand base", "Follows"],
                         [["`%s`" % r["name"], cell(r["to"]), cell(r["from"]),
                           "`%s`" % r["limit"]] for r in new["raised"]])
        if new["decided"]:
            out += ["", "Decided by the owner (`decisions` in `lineage.json`):", ""]
            out += table(["Parameter", "Aramid", "By the rules it would be"],
                         [["`%s`" % d["name"], cell(d["value"]), cell(d["rule"])]
                          for d in new["decided"]])
        out += ["", "### What changes on the chain with the upgrade", "",
                "Every parameter with another value in `%s` than in `%s`: what Algorand "
                "changed between the two bases." % (new["name"], new["previous"]),
                ""]
        out += table(["Parameter", "`%s`" % new["previous"], "`%s`" % new["name"]],
                     [["`%s`" % a["name"], cell(a["from"]), cell(a["to"])]
                      for a in new["adopted"]]) if new["adopted"] else ["None."]
        if new["both_changed"]:
            out += ["", "**To decide**: Algorand changed these too, Aramid keeps its own "
                    "value.", ""]
            out += table(["Parameter", "Algorand before", "Algorand now", "Aramid keeps"],
                         [["`%s`" % b["name"], cell(b["from"]), cell(b["to"]), cell(b["aramid"])]
                          for b in new["both_changed"]])

    out += ["", "## Versions on the chain", "",
            "No value these versions defined is changed. Added are only parameters they did "
            "not define."]
    for fact in facts["versions"]:
        out += ["", "### `%s`" % fact["name"], "",
                "Base: %s." % base_text(fact["base"], fact["label"]), ""]
        if fact["differences"]:
            out += table(["Parameter", "Aramid", "Algorand base"],
                         [["`%s`" % name, cell(value),
                           cell(lookup_base(args, fact["base"], name))]
                          for name, value in fact["differences"]])
        else:
            out += ["No differences."]
        from_base = [a for a in fact["added"] if a["source"] == "base"]
        zeros = [a for a in fact["added"] if a["source"] == "zero"]
        differs = [a for a in fact["added"] if a["source"] == "zero-differs"]
        raised = {r["name"]: r for r in fact["raised"]}
        if from_base:
            out += ["", "Added, new in algod, value of the base (what algod itself gives "
                    "the base so that it behaves as before):", ""]
            rows = []
            for a in from_base:
                if a["name"] in raised:
                    r = raised[a["name"]]
                    rows.append(["`%s`" % a["name"], cell(r["to"]),
                                 "base has %s; raised to `%s`" % (cell(r["from"]), r["limit"])])
                elif a["value"] != zero(a["value"]):
                    rows.append(["`%s`" % a["name"], cell(a["value"]), "base"])
            if rows:
                out += table(["Parameter", "Value", "From"], rows)
            plain = [a["name"] for a in from_base
                     if a["name"] not in raised and a["value"] == zero(a["value"])]
            if plain:
                out += ["", "Added with zero or false, as in the base: "
                        + ", ".join("`%s`" % name for name in plain) + "."]
        if fact["decided"]:
            out += ["", "Decided by the owner (`decisions` in `lineage.json`):", ""]
            out += table(["Parameter", "Value", "By the rules it would be"],
                         [["`%s`" % d["name"], cell(d["value"]), cell(d["rule"])]
                          for d in fact["decided"]])
        if differs:
            out += ["", "Added as zero although the base has a value: the file never defined "
                    "them and the reference algod already read them as zero, so the nodes "
                    "that follow the chain today run with zero. Kept that way; whether the "
                    "base value is the right one is a separate question:", ""]
            out += table(["Parameter", "Written", "Algorand base"],
                         [["`%s`" % a["name"], cell(a["value"]), cell(a["base"])]
                          for a in differs])
        if zeros:
            out += ["", "Added as zero or false, missing before and read as such: "
                    + ", ".join("`%s`" % a["name"] for a in zeros) + "."]
        if fact["obsolete"]:
            out += ["", "Kept although algod %s no longer knows them (an older build that "
                    "loads the file reads this version as before):" % args.algod_version, ""]
            words = {"ignored-before": "the reference algod ignored it too",
                     "same-as-base": "same value as the base had in the reference algod",
                     "check": "**differs from the base in the reference algod: check what "
                              "replaced it**"}
            out += table(["Parameter", "Value", "Note"],
                         [["`%s`" % o["name"], cell(o["value"]), words[o["state"]]]
                          for o in fact["obsolete"]])
    others = [name for name in current if not name.startswith(PREFIX)]
    out += ["", "## Other protocols in the file", "",
            "The file also holds %d protocols that are not Aramid's: copies of Algorand's "
            "from the algod build the file was first made with. They replace the built-in "
            "protocols of the same name and are kept unchanged. The chain never ran under "
            "them (its genesis protocol is `%s`)." % (len(others), facts["versions"][0]["name"]),
            ""]
    return "\n".join(out)


UPSTREAM = {}


def lookup_base(args, base, dotted):
    return lookup(UPSTREAM[base], dotted)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--upstream", required=True,
                        help="output of 'goal protocols' of the algod build to follow")
    parser.add_argument("--algod-version", required=True, help="version of that build, e.g. 5.1.2")
    parser.add_argument("--current", required=True, help="the consensus file in use")
    parser.add_argument("--lineage", required=True, help="lineage.json")
    parser.add_argument("--reference",
                        help="output of 'goal protocols' of the build the current file is "
                             "known to work with; required when an Aramid version lacks a "
                             "parameter of the new build")
    parser.add_argument("--reference-version", default="")
    parser.add_argument("--check", action="store_true",
                        help="only report; exit 1 when a proposal is due")
    parser.add_argument("--out", help="write the proposed consensus file here")
    parser.add_argument("--lineage-out", help="write the updated lineage here")
    parser.add_argument("--report", help="write the report (markdown) here")
    parser.add_argument("--no-new-version", action="store_true",
                        help="only complete the existing versions, propose no upgrade")
    parser.add_argument("--base", help="Algorand protocol for the new version "
                                       "(default: the end of Algorand's upgrade path)")
    parser.add_argument("--base-label", help="its short name, e.g. v43 (protocol/consensus.go)")
    parser.add_argument("--upgrade-delay", type=int,
                        help="rounds between approval and the upgrade "
                             "(default: as for the previous upgrade)")
    args = parser.parse_args()
    try:
        current, upstream, lineage = load(args.current), load(args.upstream), load(args.lineage)
        UPSTREAM.update(upstream)
        if args.check:
            lines, due = check(current, upstream, lineage)
            print("\n".join(lines))
            print("A proposal is due." if due else "Nothing to do.")
            return 1 if due else 0
        if not args.out:
            raise Problem("give --check or --out")
        reference = load(args.reference) if args.reference else None
        proposed, new_lineage, facts = build(current, upstream, lineage, reference, args)
    except Problem as problem:
        print("error: %s" % problem, file=sys.stderr)
        return 2
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as problem:
        # an unreadable or malformed input must not look like "a proposal is due" (exit 1)
        print("error: cannot process the inputs: %s: %s" % (type(problem).__name__, problem),
              file=sys.stderr)
        return 2
    with open(args.out, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(json.dumps(proposed, indent=2))
    if args.lineage_out:
        with open(args.lineage_out, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(json.dumps(new_lineage, indent=2) + "\n")
    if args.report:
        with open(args.report, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(report(facts, new_lineage, args, current) + "\n")
    new = facts["new"]
    for fact in facts["versions"]:
        print("%s: %d parameters added, %d hard limits raised"
              % (fact["name"], len(fact["added"]), len(fact["raised"])))
    if new:
        print("%s proposed on %s: %d differences carried, %d parameters change with the upgrade, "
              "%d to decide" % (new["name"], short(new["base"]), len(new["carried"]),
                                len(new["adopted"]), len(new["both_changed"])))
    else:
        print("no new version proposed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
