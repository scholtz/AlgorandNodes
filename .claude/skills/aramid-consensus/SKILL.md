---
name: aramid-consensus
description: Check the consensus parameters of the latest stable algod against the Aramid chain's consensus file and propose the next Aramid consensus version (aramidmain-v1.0/N). Use when a new algod release arrives, when an Aramid node on a new algod build cannot follow the chain, for "is the Aramid consensus file up to date?", and for "propose new Aramid consensus parameters".
---

# Aramid consensus parameters

The Aramid chain runs on unmodified algod. What makes it Aramid is
`docker/algod-relay/aramidmain/context-aramid/consensus.json`: it defines the protocols
`aramidmain-v1.0/1`, `/2`, ... Each is one official Algorand protocol (its base) plus a few
Aramid differences (large notes, upgrade voting, proposers, payouts), and each approves the
upgrade to the next.

algod reads a parameter that is missing in the file as zero. So a new algod build can break the
chain without any change on Aramid's side: algod 5.0 split the note limit into
`MaxTxnNoteBytes` and the new hard limit `MaxAbsoluteTxnNoteBytes`, the file did not have the
new one, and 5.x refused Aramid's notes (issue #10). This skill is the routine that finds and
closes such gaps and prepares the next version.

**The versions that are on the chain stay as they were.** No value is changed, none removed.
The only things ever added to them are parameters algod introduced later whose absence (zero)
would change the version's rules, such as the hard limits above, and the approval of the next
upgrade in the newest version. Everything new that Algorand brings goes into the next version.

Everything is in `docker/algod-relay/aramidmain/consensus/`:

| File | What it is |
|---|---|
| `dump-protocols.sh` | prints the built-in protocols of an official algod release (`goal protocols`) |
| `propose-consensus.py` | the check and the generator; its header states the rules |
| `lineage.json` | per Aramid version: its base, the algod build it needs, its state (`proposed` / `on-chain`), what the generator added to it (`added`) and what it leaves undefined on purpose (`zero`); `algod`, the build `consensus.json` was generated for; the owner's `decisions` |
| `README.md` | generated report: every difference of every version from its official Algorand base, and what a proposed upgrade changes |

In `context-aramid/`, `consensus.json` is the file in use and `consensus<N>.json` is the file
as it was when `/<N>` was the newest version. Never edit any of them by hand.

## 1. Check

```bash
cd docker/algod-relay/aramidmain
ver=$(bash ../../latest-relay-version.sh)        # latest stable algod, e.g. 5.1.2
bash consensus/dump-protocols.sh "$ver" > /tmp/protocols-$ver.json
python3 consensus/propose-consensus.py --check --upstream /tmp/protocols-$ver.json \
  --algod-version "$ver" --current context-aramid/consensus.json --lineage consensus/lineage.json
```

Exit 0 and "Nothing to do": stop here and say so. Exit 2 is an error of the check itself. Exit 1
names what is due:

- **not defined although the base has a value** or **hard limits below their limit**: this
  algod build knows parameters the Aramid versions lack and would read as zero. Nodes on this
  build may refuse valid Aramid blocks or transactions. Generate (step 2); the fix alone is
  possible without a new version.
- **defined, but this build no longer knows them**: algod removed or renamed a parameter a
  version sets. The generator stops on these until you have read what replaced it (step 3)
  and pass `--removed-ok <Name>`.
- **Algorand has a newer protocol**: a new Aramid version can be proposed.

## 2. Generate

**A new version.** `N` is the number of the newest version in `consensus.json` (3 while
`aramidmain-v1.0/3` is the newest), and the label is the name of the new base in
`protocol/consensus.go` of go-algorand (`ConsensusV43` is `v43`). The current file becomes
`consensus<N>.json` first:

```bash
git mv context-aramid/consensus.json context-aramid/consensus$N.json
python3 consensus/propose-consensus.py --upstream /tmp/protocols-$ver.json --algod-version "$ver" \
  --current context-aramid/consensus$N.json --lineage consensus/lineage.json \
  --base-label v43 \
  --out context-aramid/consensus.json --lineage-out consensus/lineage.json --report consensus/README.md
```

**The fix alone** (`--no-new-version`: add what the versions of the file need for this build,
propose nothing). No file is renamed:

```bash
python3 consensus/propose-consensus.py --no-new-version --upstream /tmp/protocols-$ver.json \
  --algod-version "$ver" --current context-aramid/consensus.json --lineage consensus/lineage.json \
  --out /tmp/consensus.json --lineage-out consensus/lineage.json --report consensus/README.md \
  && mv /tmp/consensus.json context-aramid/consensus.json
```

**Changing or withdrawing a proposal** (the owner decided something else, or a newer algod
arrived before the upgrade). A proposed version that is in `consensus.json` counts as defined:
its values are not changed. A later run can still add to it what a newer algod needs, exactly
as for the versions on the chain; the run then prints a WARNING, the report lists the
additions in the "Proposed" section and "Needs algod" moves to the new build. That is a
changed definition: it is only acceptable while no image or node has the proposed version.
To change values, start again from the file before the proposal, which is the
`consensus<N>.json` with the number of the newest version **on the chain** (`consensus3.json`
for a proposed `/4`): run the "new version" command without the `git mv`. To withdraw, run it
with `--no-new-version` instead, then remove that `consensus<N>.json` (`git rm`; its content is
the previous commit of `consensus.json`) and the withdrawn version's entry in `decisions`, so
that the next proposal starts clean. Both are allowed only while no image or node has the
proposed version; afterwards a change is a further version.

What the generator guarantees (and asserts on its result):

- No value an existing version defines changes, and nothing is removed. Only the newest
  version's `ApprovedUpgrades` gets the upgrade to the proposed one.
- An existing version gets a parameter added only when the parameter is new in algod and its
  value in the version's base is not zero, with that value. A hard limit is never below the
  limit it belongs to (`LIMIT_PAIRS` in the script): an added one is raised to it, one that
  the file or a decision sets too low stops the generator.
- Parameters the file never defined although an earlier algod knew them stay undefined (the
  nodes have been reading zero). They are listed in `lineage.json` (`zero`) and in the report.
- The proposed version is the newest Algorand protocol, complete, plus the differences of the
  newest Aramid version from its own base. Its name is the next number. The upgrade delay is
  the one of the previous upgrade unless `--upgrade-delay` says otherwise; it must lie within
  `MinUpgradeWaitRounds`..`MaxUpgradeWaitRounds` of the newest version (0 is not "default"
  here: a node that proposes a block with a delay outside the range stops).

`--reference` (with `--reference-version`) is needed only for a version that has no `zero`
list in `lineage.json` yet, that is a version this generator never processed: it is the
`goal protocols` output of the build the file is known to work with, and tells parameters that
build already read as zero from parameters that are new.

**The owner's decisions** go into `decisions` of `lineage.json`, never into the consensus file:

```json
"decisions": { "aramidmain-v1.0/4": { "EnforceAuthAddrSenderDiff": false, "Payouts": { "Percent": 80 } } }
```

A decision can set any parameter of the version being proposed, and for a version already in
the file only a parameter the file does not define. Names and value types are checked against
the algod build; a decision that puts a hard limit below its limit is refused. The report marks
every decided value. Write a decision only after the owner made it in the conversation.

## 3. Read what the generator cannot know

The generator works on names and numbers. Read `consensus/README.md` and, for the points below,
the go-algorand sources at the tag `v<ver>-stable`:

1. **Every parameter that is new in this algod build** (compare the two `goal protocols`
   outputs, or `git diff` `config/consensus.go` between the tags). Find where it is used
   (`git grep <Name>`; `config/consensus.go` including `checkSetAllocBounds`, and the
   `WellFormed` functions). If it limits something an Aramid difference raises, the limit has
   to follow the Aramid value: add the pair to `LIMIT_PAIRS` and generate again.
2. **Every parameter algod removed or renamed** that a version of the file sets (the generator
   stops and names them). Find the commit (`git log -S<Name> -- config/consensus.go`) and what
   took its place. A renamed parameter is the dangerous case: the version keeps the old name,
   which the new build ignores, and reads the new name as zero. That is how `/1` and `/2` lost
   `EnableLedgerDataUpdateRound` and `EnableProperExtraPageAccounting` (report, "Not defined,
   and left that way"). Add a rename to `RENAMED` in the script so the report shows it, tell
   the owner, and enter the value under the new name only as the owner's decision. Then
   `--removed-ok <Name>`.
3. **"What changes on the chain with the upgrade"**: for each row, what it does and whether it
   meets an Aramid difference (a fee rule and Aramid's payouts, a size rule and Aramid's notes)
   or a transaction pattern of the Aramid bridge. Say so in the pull request, also when the
   answer is "no effect".
4. **"To decide"** rows (Algorand changed a parameter Aramid sets itself) and rows marked
   **check**: these are the owner's decisions. Describe the choice, do not make it.
5. **A difference that should end or a new one that should start** is the owner's decision too.
   The generator only carries the existing ones over; the answer goes into `decisions`.

## 4. Test with the real build

Run the algod of the new version, from the release archive, with the generated file against
the Aramid network. A local node that only follows is enough; it changes nothing on the chain.
Data directory: `genesis/aramidmain/genesis.json` as `genesis.json`, the generated file as
`consensus.json`, and a `config.json` with `DNSBootstrapID` `aramidmain.a-wallet.net`.

- **Fast catchup** (`goal node catchup <last-catchpoint of a public node>`; repeat it when the
  first attempt ends in a catchpoint hash mismatch), then follow the tip: `goal node status`
  shows the newest version on the chain and `Next consensus protocol supported: true`. Look
  for blocks with notes above 4096 bytes among those the node accepted; they are frequent.
- **From the first block** past round 1740428, the first block with such a note (more than an
  hour). This is the test for the oldest versions.
- **A control** with the previous file on the new build shows what the new file fixes.
- The same fast catchup with the previous build shows that a relay or follower on the old
  build still follows the chain with the file. It does not make the file safe for an old
  build: see "Who may get the file" below.

Stop the nodes you started and say in the pull request what was run and how far it got. What
this cannot test is the upgrade itself (the vote and the first block of the new version): say
that as well. It needs a private network with the same file, or the owner's decision to rely
on the review.

## 5. Pull request

One pull request: the renamed old file, the new `consensus.json`, `lineage.json`, `README.md`,
and a changed `LIMIT_PAIRS` if step 3 needed it. The description contains, as tables taken from
the report:

- for the proposed version, **every parameter that differs from the official Algorand
  protocol** it is based on, with the reason;
- what the upgrade changes on the chain;
- what was added to the versions on the chain (it should be hard limits only) and that nothing
  else of them changed;
- what is left for the owner to decide, and the test results.

**Do not merge a pull request that proposes a new version without the owner's answer in the
conversation.** The definition of a version must be final before it is distributed: the next
relay release builds the file into the Aramid images, and two nodes with different definitions
under one name split the chain at the upgrade. A pull request made with `--no-new-version`
follows the usual rule of `AGENTS.md`.

## Who may get the file

**A file with a proposed version must only reach nodes on the algod build the version was
made for, or a later one** ("Needs algod" in the report): the file and the build go together,
on relays and followers too. An older build does not reject the name: it loads the version
without the parameters it does not know and counts it as supported. If it proposes blocks it
votes for the upgrade, and after the upgrade any older node runs the version with other rules
than the newer builds instead of stopping: it stalls on the first block that uses something
new, or, with enough stake behind old builds, splits the chain like two definitions under one
name. So before the vote may start, every participation node runs the new build; if that
cannot be said for certain, ship the fix alone first and propose the version later.

After the owner agreed, and only then, the file goes to its other copies. They are all in this
repository (`git ls-files | grep consensus`):

- `docker/algod-participation/mainnet/context-kmd/aramid/consensus.json`: the file of the
  **participation nodes, the ones that vote**. The participation image of
  `scholtz/AlgorandKMDServer` is built on the image that carries it. Note that
  `run-participation-aramid*.sh` copy it into the data directory only when the node is new
  (`genesis.json` missing): **an existing participation node keeps the file of its data
  volume through an image upgrade.** Say in the pull request how the running nodes get the
  file (put into the volume, or a change of the start script), otherwise they neither vote nor
  survive the upgrade round.
- `docker/indexer/aramidmain/context-indexer/` and `context-conduit/` (also their
  `genesis/aramidmain/` copies), `docker/indexer/mainnet/context-indexer/genesis/aramidmain/`
  and `kubernetes/indexer/aramid-indexer/de-2-aramid-indexer/conduit/consensus.json`.
  Indexer and conduit read the file with their own, older copy of the consensus code: test
  them with it before the upgrade. The images of the `aramid-indexer` chart
  (`scholtz2/aramid-indexer`, `scholtz2/aramid-conduit`) take the file from
  `context-aramid` when they are built: run the `Release aramid indexer` workflow after the
  merge, as for the node images (`Rebuild aramid node images`).
- Not a copy but a second reader: on `s-01-de` conduit takes `consensus.json` out of the
  **node image** with an init container (`kubernetes/indexer/aramid-indexer/s-01-de/i1.yaml`).
  There conduit gets the new file as soon as the pinned node image tag moves to an image built
  after the merge, without a further decision: test conduit with the file before that tag
  moves.

Nodes that do not have the new version by the upgrade round stop there, so every operator
needs the new file, on the build it needs, first. When the upgrade round has passed, set the
version's `state` in `lineage.json` to `on-chain` (the one hand edit) and generate the report
again (the fix-alone command; the consensus file does not change).

## Never

- Edit a `consensus*.json` by hand, or change a value of a version that is on the chain.
- Rename, renumber or reuse a version name; publish two definitions under one name.
- Drop an Aramid difference, or add one, without the owner's decision.
- Take the algod binary from anywhere but the official release on GitHub that
  `dump-protocols.sh` downloads (its checksum comparison catches a broken download, it does
  not prove where the release came from).
- Let a file with a proposed version reach a node on an older algod build. This includes
  images: every versioned build script builds from the same `context-aramid/`, so after a
  proposal is on `main`, do not rebuild the Aramid image of an older algod version from
  `main`.
