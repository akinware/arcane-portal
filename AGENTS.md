# Arcane Portal — agent guidance

Arcane Portal is a macOS SwiftUI game library, a fork of [Arcane](https://github.com/Bium23/NxLibrary) (MIT) that adds Windows games through GamePortKit ([akinware/gameport](https://github.com/akinware/gameport), PolyForm Noncommercial; its own `AGENTS.md` governs changes there) and keeps Arcane's front-end for upstream [nxnative](https://github.com/seedds/nxnative). Product name, bundle IDs and data folders: `AppIdentity`, `AppDataProfile` and `scripts/build_app.sh`. Internal names (`NXLibrary`, `NXLibraryCore`, `ArcanePorting`) stay as they are. Before changing behavior, read in this order: this file, `docs/README.md` (what each docs folder is for), `docs/how-it-works/architecture.md` (how each area works), `docs/working-on-it/conventions.md` (where new code goes and how it is built), `docs/how-it-works/flows.md` (end-to-end paths), the area's own document if it has one (for example `docs/how-it-works/steam.md`), then the files through `docs/working-on-it/file-map.md`.

## Documentation

The documentation is how the next session understands the structure. Keep it exact.

- **Build on the existing structure.** Every new piece follows a recipe in `docs/working-on-it/conventions.md` and its named example. If no recipe fits, propose one to the maintainer; once approved, add it to `conventions.md` before or with the code. Never invent a second way to do something the codebase already does.
- **Same commit, same truth.** A change updates, in the same commit:
  - its row in `docs/working-on-it/file-map.md`, placed in its area section, and the total;
  - its area in `docs/how-it-works/architecture.md` (or the area's own document);
  - `docs/how-it-works/flows.md`, if a flow changed;
  - `docs/working-on-it/validation.md`, if something new awaits validation or the maintainer confirmed something.
- **Present tense only.** `architecture.md`, `conventions.md`, `flows.md` and area documents describe what the code does now. Put history in `CHANGELOG.md`, dated notes (`docs/history/engine-upgrades/`, `docs/history/reviews/`) or git. Keep the *why* of a choice next to it in one sentence. Move measurements and probe evidence to a dated note in `docs/history/reviews/` and link it.
- **One validation list.** Validation status lives only in `docs/working-on-it/validation.md`. A row becomes validated only on the maintainer's confirmation.
- **No appended sections.** New features go into the section of their area, never into a dated section at the end of a guide or of the file map. If an area grows a document of its own, add it to the reading order above.
- **Designs and plans stay private.** Design notes, plans, research, product ideas and future intentions live in `docs/private/` (git-ignored) and are never moved into the repository. Public documents state current behavior and the one-sentence *why*; they never name private files or reveal planned features, sources, product or business ideas.
- **Readable docs.** Use short paragraphs, lists and tables; avoid single lines of thousands of characters. Name real types and files. Verify every claim against the code before writing it.

## Non-negotiables

- Use upstream nxnative in place. Never patch `~/nxnative`; engine updates are manual and re-pinned in `AppViewModel.pinnedEngineCommit`.
- No Nintendo assets, keys, ROMs, or game content in the repository.
- Sources are symlinked, never copied. New builds install to the selected **Game apps** folder (default `~/Applications`); rebuilds replace the existing app atomically in its current location. Changing the folder never moves installed apps.
- Keys stay mode `0600`; never log key values.
- The Metal gate blocks new builds unless the toolchain is certified or the explicit untested override is enabled. An override records `toolchainVerified=false`.
- Play remains available for an existing app even when a new build is blocked.

## Product value and human validation

These principles apply in every session, including work based on research, community suggestions or competitor features.

- Every feature must address a concrete user need and provide a clear benefit. State the problem, expected value and smallest coherent scope before implementation, with detail proportionate to the change. Improving an existing flow may be the right solution.
- Research and competitor features are inputs to evaluate, not an implementation checklist. Verify capabilities against the official engine and existing app behavior; defer ideas whose value or prerequisites are unproven.
- Give each feature time and attention through the complete user flow: discoverability, visual consistency, concise copy, keyboard/controller navigation, persistence, errors, cancellation and recovery where relevant. Keep the experience simple and preserve existing behavior outside the agreed scope.
- Optimize in response to a demonstrated problem. Establish a baseline and verify the benefit and tradeoffs; passing tests alone does not establish a performance improvement.
- Every added feature requires human review and manual validation by the maintainer (the user). Automated tests, successful compilation and agent reviews support that decision; they do not replace it.
- Complete the implementation and appropriate automated checks, then provide a concrete build and focused manual checks covering the intended behavior, relevant failure triggers and regressions. Until the user confirms the outcome, report the feature as **awaiting human validation**, not complete or release-ready. Preserve that status in handoffs so another session cannot assume approval.
- Finish and evaluate the current feature before expanding its scope or starting unrelated additions. Any research backlog remains a set of proposals until deliberately selected for work.
- For each substantial milestone, compare plausible approaches and record the chosen responsibilities, data contracts, tradeoffs and acceptance checks before implementation. Keep abstractions proportionate to verified needs; do not grow a central coordinator or invent a universal framework merely to finish a feature quickly.
- Diagnose failures before patching them and fix the cause at the responsible layer. A workaround must have an explicit reason, limits and regression evidence; do not rely on incidental redraws, state resets or swallowed errors to make a flow appear to work.
- Verify integration assumptions against current primary documentation and focused probes. Distinguish confirmed behavior from inference, preserve useful research/decision evidence, and bring consequential product or architecture choices back to the maintainer. Never claim maximum performance, scalability or accuracy without appropriate evidence.

## Upstream engine upgrade

Every re-pin is a product decision, not just a hash change. Before changing the pin:

1. Fetch and list the delta:
   ```bash
   git -C ~/nxnative fetch origin
   git -C ~/nxnative log --oneline <pinned>..origin/main
   git -C ~/nxnative diff --stat <pinned>..origin/main
   ```
2. Read the engine's current `scripts/build_ipa_from_nsp.py -h`, `docs/env_switches.tsv`, `dm/games/*/README.md`, and the changed docs.
3. Classify each change: shader/pipeline, host/runtime, input/display/audio, game profiles, build/extraction, CLI/env, docs/tests.
4. For each user-visible capability decide **UI**, **backend only**, or **not adopted**, and say why.
5. Wire any new engine flag that maps to an existing Arcane Portal control. Example: nxnative 4f24ce6 added `--allow-other-metal`; it must be passed when the app's untested-toolchain override is on.
6. If the engine's README `pip install` line names a new package, add its wheel (and its dependencies) to `runtime.lock`, rebuild with `scripts/bundle_runtime.sh`, and update `NOTICE`; a GPL package also ships its source in `Runtime/sources/`. `EngineRuntimeRequirementsTests` fails until it is there.
7. If the engine's `dm/gfx/tools/dmsh_chain.lock` certifies a new Metal compiler, add it to `ToolchainRequirements.current.metalAssets` with Apple's asset build from `xcodebuild -showComponent MetalToolchain -json` (`buildVersion`), so the Setup check can download exactly that compiler. Raise `minimumXcode` when the new compiler needs it.
8. Re-pin only after tests, the compatibility gate, a certified build, and a smoke launch. Update `README.md` and the design spec.
9. Write a dated note in `docs/history/engine-upgrades/` using the checklist there.

Never follow `main` automatically. A commit that is newer is not automatically a commit that is tested with this Mac's toolchain.

The only exception is the player's own choice in **Settings → Setup and engine → Newest engine**: it moves the checkout to upstream `main` on request, turns the untested override on and records builds as untested, and is refused when `main` certifies a different Metal compiler. Setup keeps installing the pinned commit and never treats that choice as an error. Do not add any automatic path to `main`.

## Branches

Name a branch after its topic (for example `storage-move` or `0.3.0`). Never name a branch after an agent or tool (`codex/`, `claude/`). Contributors work on forks and open pull requests (see `CONTRIBUTING.md`).

## Verification

The user performs interactive app and game checks. Never use computer-use tools or other UI automation. Agents run automated tests and build/install the app, then report any manual checks that remain.

```bash
actionlint .github/workflows/ci.yml
ruff check scripts/ Tests/
for script in scripts/*.sh; do bash -n "$script"; done
shellcheck scripts/*.sh
python3 scripts/check_publication.py
python3 scripts/check_localizations.py
python3 -m unittest discover -s Tests/PublicationChecks
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --build-system swiftbuild
failed=()
for check in Tests/CatalogAppChecks/run_*.py; do
  python3 "$check" || failed+=("$check")
done
(( ${#failed[@]} == 0 )) || { printf 'Failed: %s\n' "${failed[@]}"; false; }
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc \
  Sources/NXLibrary/Views/Components/SeleneExpandableText.swift \
  scripts/check_metadata_text_layout.swift \
  -o /tmp/nxlibrary-text-layout
/tmp/nxlibrary-text-layout
bash scripts/build_app.sh
codesign --verify --deep --strict "$HOME/Applications/Arcane Portal Dev.app"
```

Run `actionlint .github/workflows/ci.yml` and `pre-commit run --all-files` (or install hooks with `pre-commit install`) to validate GitHub Actions workflows alongside the Python, shell, and file-hygiene checks locally before committing.

Development builds install as **Arcane Portal Dev** (`~/Applications/Arcane Portal Dev.app`), the maintainer's test copy. Never build over, replace or test in a released copy (`~/Applications/Arcane Portal.app`), which is installed from GitHub and updates itself, or in the upstream Arcane app.

Then verify the gate in **Settings → Setup and engine**, build one real game, and launch it to a visible screen. Do not claim a build or game is working from compilation alone.

Releases go through `scripts/release.sh` only: it refuses a dirty tree, so commit or stash local changes first. Never publish (`--publish`) without the user asking.
