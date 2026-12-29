# Contributing to NativeAgent

How to find the owner of a change, build it, and prepare a contribution without publishing private
state.

## Find the owner

Start from [AGENTS.md](AGENTS.md), the [North Star](docs/NORTHSTAR.md), and the [Architecture
Blueprint](docs/ARCHITECTURE_BLUEPRINT.md). Trace the entry point through `NativeAgentEngine` and
the owner that holds the operation. Follow [Turn anatomy](docs/ANATOMY_OF_A_TURN.md) for the shared
`Turn`, [One door](docs/ONE_DOOR.md) for `AppActions`, and the [experience
contract](docs/EXPERIENCE.md) for durable outcomes. Check sibling surfaces where they use the same
owner.

Update every current doc that states a changed rule. See the [one-structure
law](docs/NORTHSTAR.md#first-law--one-structure).

## Install from source

Use Xcode with Swift tools 6.2, XcodeGen and Python 3. Choose a signing mode before
installing. The installer creates local data and workspace directories, builds and signs
the app, replaces the copy in `~/Applications` and opens it. It can fetch the embedding
model if absent.

```sh
brew install xcodegen gitleaks
git clone https://github.com/embwl0x/native-agent.git
cd native-agent
bash script/hooks/install.sh
```

- For a local installation with iCloud off, run
  `NATIVEAGENT_SIGNING_MODE=adhoc ./script/install_app.sh`.
- For development signing (the default), first configure an Apple Development identity,
  matching profile and entitlements under [Signing and products](docs/release_setup.md#local-signing-and-products).
  Then run `./script/install_app.sh`.

`script/build_inputs.txt` owns the source and resource inventory used for build identity.
`script/install_app.sh` verifies the installed app's authenticated readiness against that identity.
Follow the repository's [build, install, and check rule](AGENTS.md#how-we-work) for code changes and
read back documentation-only changes.

## Review and publication

The installed hook scans the entire staged diff for secrets and checks
`script/identity_pins.tsv` against staged files. Source and policy changes also run
the relevant architecture, timer and Swift shape checks. The shape check counts
lines in changed Swift files with additions and flags added line comments except
Blueprint and Swift tools version lines. Follow the full [source conventions](AGENTS.md#how-we-work)
when reviewing a change.

`script/check_shape.sh` reads working changes and unignored new Swift files without
changing the index. Its `--staged` mode checks staged Swift changes. The hook supplies
the staged policy. `script/check_tracked_privacy.sh` scans current tracked files and
unignored additions before publication. Keep personal state and credentials out of changes.

In a contribution, name the owning behavior, any shared paths affected, and the verification
performed. Use the public noreply identity for an authorized public release, and follow [Release
setup](docs/release_setup.md) for the public source export and distribution checks.
