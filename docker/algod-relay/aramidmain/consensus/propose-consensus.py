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
 2. An existing version gets a parameter added only when leaving it out would change how
    this algod build reads the version: the parameter is new in algod and its value in the
    version's base is not zero (algod reads a missing parameter as zero). It gets the value
    of the base. A parameter that an earlier build already knew and the file never defined
    stays out, also where the base has a value: the nodes have been reading zero, and that
    is kept. lineage.json lists those ("zero") so that later runs know them; --reference,
    the build the file is known to work with, is needed once to find them. A hard limit of
    LIMIT_PAIRS always gets the value of the base: zero never was a working value for it.
 3. A hard limit is never below the limit it belongs to (LIMIT_PAIRS). This is what keeps
    Aramid's large notes valid when algod adds a second limit such as
    MaxAbsoluteTxnNoteBytes. Only a hard limit added by rule 2 or 4 is raised; one that the
    file or a decision sets too low is an error, not a silent change.
 4. The proposed version is the newest Algorand protocol with the differences of the newest
    Aramid version to its own base carried over, then "decisions" of lineage.json, then
    rule 3.
 5. Protocols of the file that are not Aramid's (copies of Algorand's) are kept as they are.
 6. A parameter a version defines and this algod build no longer knows (removed or renamed
    in algod) stops the run until someone has read what replaced it: --removed-ok NAME
    records that in lineage.json ("removed"). With --reference, parameters that build did
    not know either, or that had the value of the base there, are recorded without asking.

lineage.json
  "versions"   per Aramid version: its base, the algod build it needs, its state ("proposed"
               until its upgrade round has passed, then set to "on-chain" by hand), "added"
               (parameters this script added to a version of the file), "zero"
               (parameters left out although the base has a value, see rule 2) and
               "removed" (parameters the version defines and algod no longer knows).
  "algod"      the build consensus.json was generated for.
  "decisions"  what the owner decided differently from the rules, per version, for example
               {"aramidmain-v1.0/4": {"SomeParameter": 1, "Payouts": {"Percent": 80}}}.
               A decision can set any parameter of a version this run proposes, and of a
               version in the file only parameters the file does not define.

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
HARD_LIMITS = {hard: free for free, hard in LIMIT_PAIRS}
# Parameters algod renamed (new name: old name). An old version of the file that sets the old
# name does not set the new one; the report says so next to the parameter.
RENAMED = {
    "EnableLedgerDataUpdateRound": "EnableAccountDataResourceSeparation",
    "EnableProperExtraPageAccounting": "EnableExtraPagesOnAppUpdate",
}
MISSING = object()


class Problem(Exception):
    """An input the script must not guess around."""


class Bug(Exception):
    """The result breaks a promise of the rules: nothing is written."""


def ensure(condition, *what):
    """Not an assert statement: those disappear under python -O."""
    if not condition:
        raise Bug(" ".join(str(item) for item in what))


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


def lookup(entry, dotted, default=None):
    for part in dotted.split("."):
        if not isinstance(entry, dict) or part not in entry:
            return default
        entry = entry[part]
    return entry


def put(entry, dotted, value):
    parts = dotted.split(".")
    for part in parts[:-1]:
        entry = entry.setdefault(part, {})
    entry[parts[-1]] = copy.deepcopy(value)


def leaves(entry, prefix=""):
    """Dotted names of the parameters of a version (groups such as Payouts are opened)."""
    names = []
    for key in sorted(entry):
        if key == UPGRADES:
            continue
        if isinstance(entry[key], dict):
            names.extend(leaves(entry[key], prefix + key + "."))
        else:
            names.append(prefix + key)
    return names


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


def complete(entry, base, reference_fields, left_out, fact, prefix=""):
    """Rule 2 for one version of the file.

    left_out: the "zero" list of lineage.json, or None when the version has none yet (then
    reference_fields, the parameter names of the reference build, decide).
    fact["added"] gets what was written, fact["zero"] what stays out although the base has
    a value.
    """
    for key in sorted(base):
        value, dotted = base[key], prefix + key
        if key == UPGRADES:
            continue
        if isinstance(value, dict):
            had = isinstance(entry.get(key), dict)
            group = entry[key] if had else {}
            complete(group, value, reference_fields, left_out, fact, dotted + ".")
            if not had and group and key not in entry:
                entry[key] = group
            continue
        if key in entry or value == zero(value):
            continue  # defined, or missing and read as the same zero
        if dotted not in HARD_LIMITS:
            if left_out is not None:
                known_before = dotted in left_out
            elif reference_fields is None:
                raise Problem("%s is not defined and lineage.json has no \"zero\" list for "
                              "this version yet: give --reference, the 'goal protocols' "
                              "output of the build the file is known to work with" % dotted)
            else:
                known_before = dotted in reference_fields
            if known_before:
                fact["zero"].append(dotted)
                continue
        entry[key] = copy.deepcopy(value)
        fact["added"].append(dotted)


def effective(entry, dotted, sample):
    """The value algod reads: the one of the file, or zero for a missing parameter."""
    value = lookup(entry, dotted, MISSING)
    return zero(lookup(sample, dotted)) if value is MISSING else value


def field_names(entry, prefix=""):
    names = set()
    for key, value in entry.items():
        names.add(prefix + key)
        if isinstance(value, dict) and key != UPGRADES:
            names |= field_names(value, prefix + key + ".")
    return names


def raise_limits(entry, raised, fixed, name, known):
    """Rule 3. fixed: names the file or a decision sets; those are never changed.
    known: parameter names of the algod build; a pair it does not have is skipped."""
    for free, hard in LIMIT_PAIRS:
        if free not in known or hard not in known:
            continue
        low, high = entry.get(hard, 0), entry.get(free, 0)
        if low < high:
            if hard in fixed:
                raise Problem("%s: %s = %s is below %s = %s, and it is set by the file or by "
                              "a decision: nothing of those is changed silently, decide what "
                              "it should be" % (name, hard, low, free, high))
            raised.append(hard)
            entry[hard] = high


def decide(entry, decisions, sample, defined, name):
    """Apply the owner's decisions of lineage.json to one version. Returns report rows.

    sample: any protocol of the algod build (names and types of the parameters);
    defined: what the file defines for this version ({} for a version this run proposes).
    """
    rows = []
    for dotted, value in flat(decisions):
        expected = lookup(sample, dotted, MISSING)
        if dotted.split(".")[0] == UPGRADES or expected is MISSING or isinstance(expected, dict):
            raise Problem("decision for %s: %s is not a parameter of this algod build"
                          % (name, dotted))
        if type(value) is not type(expected):
            raise Problem("decision for %s: %s must be of the type of %s, not %s"
                          % (name, dotted, json.dumps(expected), json.dumps(value)))
        existing = lookup(defined, dotted, MISSING)
        if existing is not MISSING:
            if existing != value:
                raise Problem("decision for %s: %s is defined in the file as %s and cannot "
                              "become %s; to change a proposed version, generate again from "
                              "the file before the proposal (consensus<N>.json)"
                              % (name, dotted, json.dumps(existing), json.dumps(value)))
            continue
        put(entry, dotted, value)
        rows.append(dotted)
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
    sample = next(iter(upstream.values()))
    upstream_fields = field_names(sample)
    reference_fields = None
    if reference is not None:
        if not args.reference_version:
            raise Problem("--reference needs --reference-version")
        reference_fields = field_names(next(iter(reference.values())))

    decisions = lineage.get("decisions", {})
    for name in decisions:
        if name not in order and name != next_name(order[-1]):
            raise Problem("lineage.json has decisions for %s, which is neither in the file "
                          "nor the next version" % name)
    proposed = copy.deepcopy(current)
    facts = {"versions": []}

    for name in order:
        base_name = known[name]["base"]
        base = upstream[base_name]
        entry = proposed[name]
        fact = {"name": name, "added": [], "zero": [], "raised": []}
        left_out = known[name].get("zero")
        complete(entry, base, reference_fields, left_out, fact)
        if left_out is None and reference is not None \
                and args.reference_version == args.algod_version \
                and (fact["added"] or fact["zero"]):
            # every missing parameter would count as known before and be left at zero
            raise Problem("%s lacks parameters of algod %s, so that build cannot be the "
                          "reference, the build the current file works with"
                          % (name, args.algod_version))
        fact["decided"] = decide(entry, decisions.get(name, {}), sample, current[name], name)
        fixed = set(current[name]) | set(fact["decided"])
        raise_limits(entry, fact["raised"], fixed, name, upstream_fields)
        accepted = set(known[name].get("removed", [])) | set(args.removed_ok or [])
        fact["removed"] = []
        for key in current[name]:
            if key in upstream_fields:
                continue
            if key not in accepted:
                ref_base = reference.get(base_name, {}) if reference is not None else {}
                harmless = reference is not None and (
                    key not in reference_fields or ref_base.get(key, MISSING) == current[name][key])
                if not harmless:
                    raise Problem("%s defines %s = %s, which algod %s no longer knows (removed "
                                  "or renamed). Read in go-algorand what replaced it and "
                                  "whether the version still means the same, then run again "
                                  "with --removed-ok %s"
                                  % (name, key, json.dumps(current[name][key]),
                                     args.algod_version, key))
            fact["removed"].append(key)
        # a decision may define what was left out
        fact["zero"] = [dotted for dotted in fact["zero"] if dotted not in fact["decided"]]
        facts["versions"].append(fact)

    last = order[-1]
    last_base_name = known[last]["base"]
    new_base_name = args.base or newest_upstream(upstream, last_base_name)
    if new_base_name not in upstream:
        raise Problem("--base is not a protocol of this algod build: %s" % new_base_name)

    new_lineage = {"algod": args.algod_version,
                   "decisions": copy.deepcopy(decisions),
                   # only versions of the result: a withdrawn proposal leaves no trace here
                   "versions": {name: copy.deepcopy(known[name]) for name in order}}
    for fact in facts["versions"]:
        record = new_lineage["versions"][fact["name"]]
        record.setdefault("state", "on-chain")
        record["added"] = sorted(set(record.get("added", [])) | set(fact["added"])
                                 | set(fact["raised"]))
        defined = {dotted for dotted, _ in flat_all(proposed[fact["name"]])}
        record["zero"] = sorted((set(record.get("zero", [])) | set(fact["zero"])) - defined)
        record["removed"] = sorted(fact["removed"])
        record.pop("check", None)
        if record["state"] == "proposed" and (fact["added"] or fact["raised"] or fact["decided"]):
            # the definition of a proposed version changed: it now needs this build
            record["algod"] = args.algod_version
            facts.setdefault("changed_proposals", []).append(fact["name"])

    waiting = decisions.get(next_name(last))
    if args.base and args.base == last_base_name:
        raise Problem("--base is the base of %s already: a new version on the same Algorand "
                      "protocol is not something this script proposes" % last)
    if waiting and not args.no_new_version and new_base_name == last_base_name:
        raise Problem("lineage.json has decisions for %s, but Algorand has no newer protocol "
                      "than the base of %s, so no version is proposed and they would be "
                      "ignored" % (next_name(last), last))
    if waiting and args.no_new_version:
        facts["ignored_decisions"] = next_name(last)
    if not args.no_new_version and new_base_name != last_base_name:
        new_name = next_name(last)
        if new_name in current or new_name in upstream:
            raise Problem("%s exists already" % new_name)
        new = copy.deepcopy(upstream[new_base_name])
        overlay(new, differences(current[last], upstream[last_base_name]))
        new[UPGRADES] = {}
        decided = decide(new, decisions.get(new_name, {}), sample, {}, new_name)
        raised = []
        raise_limits(new, raised, set(decided), new_name, upstream_fields)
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
        # a version made by this script is complete: nothing was added later, nothing is
        # left out, and whatever a later algod adds to it is new
        new_lineage["versions"][new_name] = {"base": new_base_name, "label": args.base_label or "",
                                             "algod": args.algod_version, "state": "proposed",
                                             "added": [], "zero": [], "removed": []}
        facts["created"] = new_name

    verify(current, proposed, upstream, order, facts, decisions)
    return proposed, new_lineage, facts


def verify(current, proposed, upstream, order, facts, decisions):
    """The promises of the rules, checked on the result. A failure is a bug of this script
    and raises Bug before anything is written."""
    last = order[-1]
    sample = next(iter(upstream.values()))
    known = field_names(sample)
    by_name = {fact["name"]: fact for fact in facts["versions"]}
    for name in order:
        fact = by_name[name]
        allowed = set(fact["added"]) | set(fact["raised"]) | set(fact["decided"])
        was, now = dict(flat_all(current[name])), dict(flat_all(proposed[name]))
        for dotted, value in was.items():
            if dotted.split(".")[0] == UPGRADES and name == last and facts.get("created"):
                continue
            ensure(now.get(dotted, MISSING) == value, name, dotted, "changed")
        for dotted in now:
            if dotted not in was and dotted.split(".")[0] != UPGRADES:
                ensure(dotted in allowed, name, dotted, "added without a rule")
    for name in proposed:
        if name.startswith(PREFIX):
            for free, hard in LIMIT_PAIRS:
                if free in known and hard in known:
                    ensure(proposed[name].get(hard, 0) >= proposed[name].get(free, 0), name, hard)
            for dotted, value in flat(decisions.get(name, {})):
                ensure(lookup(proposed[name], dotted, MISSING) == value, name, dotted)
            if name not in order:
                # a version this run proposes is complete and holds nothing algod does not know
                ensure(not missing_fields(proposed[name], sample), name, "incomplete")
                ensure(field_names(proposed[name]) - {UPGRADES} <= known, name, "unknown")
        else:
            ensure(proposed[name] == current[name], name, "changed")
    ensure(set(current) <= set(proposed), "a protocol of the file is gone")
    aramid_versions(proposed)


def flat_all(entry, prefix=""):
    """Every value of a version by dotted name, the entries of ApprovedUpgrades included."""
    out = []
    for key, value in entry.items():
        if isinstance(value, dict):
            if not value:
                out.append((prefix + key, {}))
            out.extend(flat_all(value, prefix + key + "."))
        else:
            out.append((prefix + key, value))
    return out


def unexplained(entry, base, left_out, prefix=""):
    """Parameters a version lacks although its base has a value and no rule keeps them out."""
    out = []
    for key in sorted(base):
        value, dotted = base[key], prefix + key
        if key == UPGRADES:
            continue
        if isinstance(value, dict):
            group = entry.get(key) if isinstance(entry.get(key), dict) else {}
            out.extend(unexplained(group, value, left_out, dotted + "."))
        elif key not in entry and value != zero(value) and dotted not in left_out:
            out.append(dotted)
    return out


def check(current, upstream, lineage):
    """Returns the lines of the check and whether a proposal is due."""
    order = aramid_versions(current)
    known = lineage.get("versions", {})
    lines, due = [], False
    fields = field_names(next(iter(upstream.values())))
    for name in order:
        if name not in known:
            raise Problem("lineage.json has no base for %s" % name)
        if known[name]["base"] not in upstream:
            raise Problem("the base of %s is not a protocol of this algod build" % name)
        missing = unexplained(current[name], upstream[known[name]["base"]],
                              set(known[name].get("zero", [])))
        low = [hard for free, hard in LIMIT_PAIRS if free in fields and hard in fields
               and current[name].get(hard, 0) < current[name].get(free, 0)]
        gone = [key for key in current[name]
                if key not in fields and key not in known[name].get("removed", [])]
        if missing or low or gone:
            due = True
            parts = []
            if missing:
                parts.append("not defined although the base has a value in this build: "
                             + ", ".join(missing))
            if low:
                parts.append("hard limits below their limit (algod would refuse valid "
                             "transactions): " + ", ".join(low))
            if gone:
                parts.append("defined, but this build no longer knows them (removed or "
                             "renamed in algod): " + ", ".join(gone))
            lines.append("%s: %s" % (name, "; ".join(parts)))
        else:
            lines.append("%s: reads on this algod build as before" % name)
    last_base = known[order[-1]]["base"]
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


def difference_rows(entry, base, lineage_version, decisions, previous_entry=None,
                    previous_name=""):
    """Every parameter a version sets differently from its base, with the reason."""
    decided = {dotted for dotted, _ in flat(decisions)}
    added = set(lineage_version.get("added", []))
    rows = []
    for dotted, value in flat(differences(entry, base)):
        if dotted in decided:
            why = "decided by the owner"
        elif dotted in HARD_LIMITS and value == entry.get(HARD_LIMITS[dotted]):
            why = "follows `%s`" % HARD_LIMITS[dotted]
            if dotted in added:
                why += ", added by the generator"
        elif previous_entry is not None and effective(previous_entry, dotted, base) == value:
            why = "carried over from `%s`" % previous_name
        elif previous_entry is not None:
            why = "**not explained by the rules: check**"
        else:
            why = "Aramid"
        rows.append({"name": dotted, "value": value, "base": lookup(base, dotted), "why": why})
    return rows


def describe(proposed, upstream, lineage):
    """Everything the report says, read from the result and the lineage alone, so that a
    later run on the same result writes the same report."""
    order = aramid_versions(proposed)
    out = []
    for index, name in enumerate(order):
        record = lineage["versions"][name]
        base = upstream[record["base"]]
        entry = proposed[name]
        decisions = lineage.get("decisions", {}).get(name, {})
        item = {"name": name, "base": record["base"], "label": record.get("label", ""),
                "state": record.get("state", "on-chain"), "algod": record.get("algod", ""),
                "previous": order[index - 1] if index else None,
                "added": [(dotted, lookup(entry, dotted), lookup(base, dotted))
                          for dotted in record.get("added", [])],
                "zero": [(dotted, lookup(base, dotted)) for dotted in record.get("zero", [])],
                "obsolete": [(key, entry[key]) for key in entry if key not in base],
                "decided": [(dotted, value, lookup(base, dotted))
                            for dotted, value in flat(decisions)],
                "changes": [], "to_decide": [], "delay": None}
        proposed_state = item["state"] == "proposed" and item["previous"]
        previous = proposed[item["previous"]] if proposed_state else None
        item["differences"] = difference_rows(entry, base, record, decisions, previous,
                                              item["previous"] or "")
        if proposed_state:
            previous_base = upstream[lineage["versions"][item["previous"]]["base"]]
            item["delay"] = (previous.get(UPGRADES) or {}).get(name)
            for dotted in leaves(base):
                before = effective(previous, dotted, base)
                after = effective(entry, dotted, base)
                if before != after:
                    item["changes"].append((dotted, before, after))
            for row in item["differences"]:
                old, now = lookup(previous_base, row["name"]), lookup(base, row["name"])
                if row["why"].startswith("carried over") and old != now:
                    item["to_decide"].append((row["name"], old, now, row["value"]))
        out.append(item)
    return out


def report(proposed, upstream, lineage, args):
    items = describe(proposed, upstream, lineage)
    out = ["# Aramid consensus parameters", "",
           "Generated by `propose-consensus.py` for algod %s. Do not edit: change the inputs "
           "and generate again (skill `aramid-consensus`)." % args.algod_version, "",
           "The Aramid chain runs on unmodified algod. Its protocols are defined in "
           "`../context-aramid/consensus.json`; each one is an official Algorand protocol "
           "(the base) with the differences listed here, and nothing else. `lineage.json` "
           "records the bases.", "",
           "## Versions", ""]
    words = {"on-chain": "on the chain", "proposed": "**proposed**"}
    out += table(["Aramid version", "Algorand base", "Differences", "Needs algod", "State"],
                 [["`%s`" % item["name"], base_text(item["base"], item["label"]),
                   str(len(item["differences"])), item["algod"] or "",
                   words.get(item["state"], item["state"])] for item in items])
    out += ["", "Files in `../context-aramid/`: `consensus.json` is the current file, "
            "`consensus<N>.json` the file as it was when `/<N>` was the newest version."]
    pending = [item for item in items if item["state"] == "proposed"]
    for item in pending:
        out += ["", "**`%s` is proposed, not on the chain.** Its definition is not final "
                "until the owner agreed to it. A node that proposes blocks with this file "
                "votes for the upgrade, and after the upgrade a node without `%s` stops. "
                "**Every node that gets this file must run algod %s or later**, relays and "
                "followers too: an older build does not reject the name. One that proposes "
                "blocks votes for it, and any older node runs the version after the upgrade "
                "with other rules than the newer builds instead of stopping."
                % (item["name"], item["name"], item["algod"] or "?")]

    for item in pending:
        out += ["", "## Proposed: `%s`" % item["name"], "",
                "Base: %s. `%s` approves the upgrade with a delay of %s rounds after the vote "
                "passed." % (base_text(item["base"], item["label"]), item["previous"],
                             item["delay"]),
                "", "### Differences from the official Algorand protocol", "",
                "Every parameter of `%s` that differs from %s. All other parameters are "
                "Algorand's." % (item["name"], base_text(item["base"], item["label"])), ""]
        out += table(["Parameter", "Aramid", "Algorand", "Why"],
                     [["`%s`" % d["name"], cell(d["value"]), cell(d["base"]), d["why"]]
                      for d in item["differences"]]) if item["differences"] else ["None."]
        out += ["", "### What changes on the chain with the upgrade", "",
                "Every parameter that algod reads differently in `%s` than in `%s`."
                % (item["name"], item["previous"]), ""]
        out += table(["Parameter", "`%s`" % item["previous"], "`%s`" % item["name"]],
                     [["`%s`" % name, cell(before), cell(after)]
                      for name, before, after in item["changes"]]) \
            if item["changes"] else ["None."]
        if item["to_decide"]:
            out += ["", "**To decide**: Algorand changed these between the two bases, Aramid "
                    "keeps its own value.", ""]
            out += table(["Parameter", "Algorand before", "Algorand now", "Aramid keeps"],
                         [["`%s`" % name, cell(old), cell(now), cell(value)]
                          for name, old, now, value in item["to_decide"]])
        out += decided_lines(item)
        if item["added"]:
            out += ["", "**Added by the generator after the version was proposed** (its "
                    "definition changed; an image built before does not have these):", ""]
            out += table(["Parameter", "Value", "Algorand base"],
                         [["`%s`" % name, cell(value), cell(base)]
                          for name, value, base in item["added"]])
        out += obsolete_lines(item, args.algod_version)

    out += ["", "## Versions on the chain", "",
            "These versions are kept as they were: no value is changed and none is removed. "
            "The only additions are the parameters listed as \"added by the generator\": "
            "parameters that algod introduced later and reads as zero when they are missing, "
            "which would change the version's rules (so far the hard limits of algod 5), "
            "written with the value that keeps the rules as they were. The newest version "
            "also gets the approval of the proposed upgrade."]
    for item in items:
        if item["state"] == "proposed":
            continue
        out += ["", "### `%s`" % item["name"], "",
                "Base: %s. Differences from it:" % base_text(item["base"], item["label"]), ""]
        out += table(["Parameter", "Aramid", "Algorand", "Why"],
                     [["`%s`" % d["name"], cell(d["value"]), cell(d["base"]), d["why"]]
                      for d in item["differences"]]) if item["differences"] else ["None."]
        if item["added"]:
            out += ["", "Added by the generator (not defined before):", ""]
            out += table(["Parameter", "Value", "Algorand base"],
                         [["`%s`" % name, cell(value), cell(base)]
                          for name, value, base in item["added"]])
        out += decided_lines(item)
        if item["zero"]:
            out += ["", "Not defined, and left that way: the nodes read them as zero, "
                    "although the base has a value. Whether the base value would be the "
                    "right one is the owner's decision (`decisions`):", ""]
            rows = []
            for name, base in item["zero"]:
                old = RENAMED.get(name)
                note = ""
                if old and old in proposed[item["name"]]:
                    note = ("algod renamed `%s` to this; the version sets the old name to %s, "
                            "which current builds ignore"
                            % (old, cell(proposed[item["name"]][old])))
                rows.append(["`%s`" % name, cell(zero(base)), cell(base), note])
            out += table(["Parameter", "Read as", "Algorand base", "Note"], rows)
        out += obsolete_lines(item, args.algod_version)
    others = [name for name in proposed if not name.startswith(PREFIX)]
    out += ["", "## Other protocols in the file", "",
            "The file also holds %d protocols that are not Aramid's: copies of Algorand's "
            "from the algod build the file was first made with. They replace the built-in "
            "protocols of the same name and are kept unchanged. The chain never ran under "
            "them (its genesis protocol is `%s`)." % (len(others), items[0]["name"]),
            ""]
    return "\n".join(out)


def decided_lines(item):
    if not item["decided"]:
        return []
    out = ["", "Decided by the owner (`decisions` in `lineage.json`):", ""]
    return out + table(["Parameter", "Value", "Algorand base"],
                       [["`%s`" % name, cell(value), cell(base)]
                        for name, value, base in item["decided"]])


def obsolete_lines(item, algod_version):
    if not item["obsolete"]:
        return []
    old_names = {old: new for new, old in RENAMED.items()}
    out = ["", "Defined in the file but unknown to algod %s (removed or renamed in algod; "
           "kept, an older build still reads them):" % algod_version, ""]
    return out + table(["Parameter", "Value", "Note"],
                       [["`%s`" % name, cell(value),
                         "renamed in algod to `%s`" % old_names[name] if name in old_names
                         else ""] for name, value in item["obsolete"]])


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
    parser.add_argument("--reference-version", default="", help="version of that build")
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
    parser.add_argument("--removed-ok", action="append", metavar="NAME",
                        help="a parameter a version defines and this build no longer knows "
                             "has been looked into (rule 6); repeat for several")
    parser.add_argument("--upgrade-delay", type=int,
                        help="rounds between approval and the upgrade "
                             "(default: as for the previous upgrade)")
    args = parser.parse_args()
    try:
        current, upstream, lineage = load(args.current), load(args.upstream), load(args.lineage)
        if not isinstance(upstream, dict) or not upstream:
            raise Problem("--upstream holds no protocols")
        if args.check:
            lines, due = check(current, upstream, lineage)
            print("\n".join(lines))
            print("A proposal is due." if due else "Nothing to do.")
            return 1 if due else 0
        if not args.out:
            raise Problem("give --check or --out")
        reference = load(args.reference) if args.reference else None
        proposed, new_lineage, facts = build(current, upstream, lineage, reference, args)
        text = report(proposed, upstream, new_lineage, args)
        items = describe(proposed, upstream, new_lineage)
    except Problem as problem:
        print("error: %s" % problem, file=sys.stderr)
        return 2
    except Bug as problem:
        print("error: the result breaks a rule of this script (a bug, nothing was written): "
              "%s" % problem, file=sys.stderr)
        return 2
    except Exception as problem:  # pylint: disable=broad-except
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
            handle.write(text + "\n")
    added = {fact["name"]: fact["added"] + fact["raised"] for fact in facts["versions"]}
    for item in items:
        line = "%s: %d differences from %s" % (item["name"], len(item["differences"]),
                                               short(item["base"]))
        if added.get(item["name"]):
            line += "; added: " + ", ".join(sorted(set(added[item["name"]])))
        if item["state"] == "proposed":
            line += "; proposed%s, %d parameters change with the upgrade, %d to decide" % (
                " by this run" if facts.get("created") == item["name"] else "",
                len(item["changes"]), len(item["to_decide"]))
        print(line)
    for name in facts.get("changed_proposals", []):
        print("WARNING: the definition of the proposed version %s changed in this run. An "
              "image built before has another %s: see the report." % (name, name))
    if facts.get("ignored_decisions"):
        print("note: decisions for %s are kept in lineage.json and not applied "
              "(--no-new-version)" % facts["ignored_decisions"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
