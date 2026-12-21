---
name: aramid-consensus
description: Check the consensus parameters of the latest stable algod against the Aramid chain's consensus file and propose the next Aramid consensus version (aramidmain-v1.0/N). Use when a new algod release arrives, when an Aramid node on a new algod build cannot follow the chain, for "is the Aramid consensus file up to date?", and for "propose new Aramid consensus parameters".
---

# Aramid consensus parameters

The Aramid chain runs on unmodified algod. What makes it Aramid is
`docker/algod-relay/aramidmain/context-aramid/consensus.json`: it defines the protocols
`aramidmain-v1.0/1`, `/2`, ... Each is one Algorand protocol (its base) plus a few Aramid
differences (large notes, upgrade voting, proposers, payouts), and each approves the upgrade to
the next.

algod reads a parameter that is missing in the file as zero. So a new algod build can break the
chain without any change on Aramid's side: algod 5.0 split the note limit into
`MaxTxnNoteBytes` and the new hard limit `MaxAbsoluteTxnNoteBytes`, the file did not have the
new one, and 5.x refused Aramid's notes (issue #10). This skill is the routine that finds and
closes such gaps and prepares the next version.

Everything is in `docker/algod-relay/aramidmain/consensus/`:

| File | What it is |
|---|---|
| `dump-protocols.sh` | prints the built-in protocols of an official algod release (`goal protocols`) |
| `propose-consensus.py` | the check and the generator; its header states the rules |
| `lineage.json` | the base of every Aramid version, and the algod build the file was last generated for |
| `README.md` | generated report: every difference of every version, and what a proposed upgrade changes |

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

Exit 0 and "Nothing to do": stop here and say so. Exit 1 names what is due:

- **parameters not defined** or **hard limits below their limit**: this algod build knows
  parameters the Aramid versions lack. Nodes on this build may refuse valid Aramid blocks or
  transactions. Generate (step 2); `--no-new-version` gives this fix alone.
- **Algorand has a newer protocol**: a new Aramid version can be proposed.

## 2. Generate

`N` is the number of the newest version in the current file, `ref` the `algod` value of
`lineage.json` (the build the current file was generated for), and the label is the name of
the new base in `protocol/consensus.go` of go-algorand (`ConsensusV43` is `v43`).

```bash
git mv context-aramid/consensus.json context-aramid/consensus$N.json
bash consensus/dump-protocols.sh "$ref" > /tmp/protocols-$ref.json
python3 consensus/propose-consensus.py --upstream /tmp/protocols-$ver.json --algod-version "$ver" \
  --reference /tmp/protocols-$ref.json --reference-version "$ref" \
  --current context-aramid/consensus$N.json --lineage consensus/lineage.json \
  --base-label v43 \
  --out context-aramid/consensus.json --lineage-out consensus/lineage.json --report consensus/README.md
```

What the generator guarantees (and asserts on its result):

- No value an existing version defines changes, and nothing is removed. Only the newest
  version's `ApprovedUpgrades` gets the upgrade to the proposed one.
- A parameter an existing version lacks is added with the value its base has in this algod
  build (algod's own way of keeping an old protocol unchanged), or with zero when the reference
  build already knew it, because that is what the nodes have been running with.
- A hard limit is never below the limit it belongs to (`LIMIT_PAIRS` in the script).
- The proposed version is the newest Algorand protocol plus the differences of the newest
  Aramid version from its own base. Its name is the next number. The upgrade delay is the one
  of the previous upgrade unless `--upgrade-delay` says otherwise.

## 3. Read what the generator cannot know

The generator works on names and numbers. Read `consensus/README.md` and, for the points below,
the go-algorand sources at the tag `v<ver>-stable`:

1. **Every parameter that is new in algod** (the "Added, new in algod" tables and lists). Find
   where it is used (`git grep <Name>`; `config/consensus.go` including `checkSetAllocBounds`,
   and the `WellFormed` functions). If it limits something an Aramid difference raises, the
   limit has to follow the Aramid value: add the pair to `LIMIT_PAIRS` and generate again. If it
   replaces a removed parameter, check that the value of the base expresses what the removed
   one meant on Aramid.
2. **"What changes on the chain with the upgrade"**: for each row, what it does and whether it
   meets an Aramid difference (a fee rule and Aramid's payouts, a size rule and Aramid's notes)
   or a transaction pattern of the Aramid bridge. Say so in the pull request, also when the
   answer is "no effect".
3. **"To decide"** rows (Algorand changed a parameter Aramid sets itself) and rows marked
   **check** (a removed parameter differed from the base): these are the owner's decisions.
   Describe the choice, do not make it.
4. **A difference that should end or a new one that should start** is the owner's decision too.
   The generator only carries the existing ones over.

## 4. Test with the real build

Run the algod of the new version, from the release archive, with the generated file against
the Aramid network. A local node that only follows is enough; it changes nothing on the chain.
Data directory: `genesis/aramidmain/genesis.json` as `genesis.json`, the generated file as
`consensus.json`, and a `config.json` with `DNSBootstrapID` `aramidmain.a-wallet.net`.

- **From the first block** past round 1740428, the first block with a note above 4096 bytes
  (about half an hour). This is the test for the existing versions.
- **Fast catchup** (`goal node catchup <last-catchpoint of a public node>`), then follow the
  tip for some minutes: `goal node status` shows the newest version and
  `Next consensus protocol supported: true`.
- The same fast catchup with the reference build, when the file may reach nodes that still run
  it.

Stop the nodes you started and say in the pull request what was run and how far it got. What
this cannot test is the upgrade itself (the vote and the first block of the new version): say
that as well. It needs a private network with the same file, or the owner's decision to rely
on the review.

## 5. Pull request

One pull request: the renamed old file, the new `consensus.json`, `lineage.json`, `README.md`,
and a changed `LIMIT_PAIRS` if step 3 needed it. The description says which algod build, what
was added to the existing versions and why that changes nothing for them, what the proposed
version changes on the chain, what is left for the owner to decide, and the test results.

**Do not merge a pull request that proposes a new version without the owner's answer in the
conversation.** The definition of a version must be final before it is distributed: the next
relay release builds the file into the Aramid images, and two nodes with different definitions
under one name split the chain at the upgrade. A pull request made with `--no-new-version`
follows the usual rule of `AGENTS.md`.

After the owner agreed, and only then, the file goes to its other copies (`AGENTS.md`,
"Working notes"): the indexer and conduit contexts in this repository and the participation
image in `scholtz/AlgorandKMDServer`. The participation nodes are the ones that vote: when
their image carries the new file, the upgrade vote starts. Nodes that do not have the new
version by the upgrade round stop there, so every operator needs the new images first.

## Never

- Edit a `consensus*.json` by hand, or change a value of a version that is on the chain.
- Rename, renumber or reuse a version name; publish two definitions under one name.
- Drop an Aramid difference, or add one, without the owner's decision.
- Take the algod binary from anywhere but the official release that `dump-protocols.sh`
  verifies.
