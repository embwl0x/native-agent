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

Use Xcode and XcodeGen on the Mac. `Package.swift` declares Swift tools 6.2. `project.yml` declares
the Mac app targets and `project.widget.yml` adds the optional widget. The installer builds,
signs, installs to `~/Applications`, and opens the app through LaunchServices.

```sh
brew install xcodegen gitleaks
git clone https://github.com/embwl0x/native-agent.git
cd native-agent
bash script/hooks/install.sh
./script/install_app.sh
```

Development signing requires a matching development identity, profile and entitlements. For an
explicit local ad-hoc build, use `NATIVEAGENT_SIGNING_MODE=adhoc ./script/install_app.sh`. Ad-hoc
installs have iCloud off. [Signing and products](docs/release_setup.md#local-signing-and-products)

`script/build_inputs.txt` owns the source and resource inventory used for build identity.
`script/install_app.sh` verifies the installed app's authenticated readiness against that identity.
Follow the repository's [build, install, and check rule](AGENTS.md#how-we-work) for code changes and
read back documentation-only changes.

## Review and publication

The pre-commit hook checks staged content for secrets and private material, and that the agent's
pinned identity lines (`script/identity_pins.tsv`) are unchanged. For staged Swift it also checks
timer ownership, each file's blueprint row and the agent-ready shape (`script/check_shape.sh`: no
file past 1,000 lines, no comment but the blueprint row, no personal names); run that script in a
worktree to check a change before handing it over. `script/check_tracked_privacy.sh` checks the
tracked and unignored source snapshot before publication. Keep personal runtime state, workspace
files, credentials, provisioning inputs, and local receipts outside public changes.

In a contribution, name the owning behavior, any shared paths affected, and the verification
performed. Use the public noreply identity for an authorized public release, and follow [Release
setup](docs/release_setup.md) for the public source export and distribution checks.
