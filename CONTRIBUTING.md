# Contributing to Gauge

Thanks for helping! Bug reports, ideas and pull requests are all welcome.

## Ground rules

- **Every change goes through a pull request into `main`.** Nobody pushes to `main` directly.
- **A pull request is merged only when both of these are true:**
  1. **A maintainer has reviewed and approved it.** The maintainers are listed in [`.github/CODEOWNERS`](.github/CODEOWNERS); only they can approve and merge.
  2. **CI passes**: the `Build & test` check builds the app and runs the whole unit-test suite. CI posts a test report on the PR.
- **New behaviour comes with tests.** A change to sampling, grouping, process control, the CPU limiter, memory limits, Optimize or any other logic needs unit tests that cover it. UI-only changes should come with before/after screenshots (`Gauge --snapshot <dir>` renders them).
- Merging the PR is up to the maintainers, and approval isn't guaranteed. Opening an issue first for anything big saves everyone time.

## Getting set up

You need macOS 13 or later and Xcode 14 or later.

```bash
git clone https://github.com/lone-necromancer/Gauge.git
cd Gauge
swift build          # debug build
swift test           # unit tests: must pass before you open a PR
scripts/build_app.sh # build/Gauge.app
open build/Gauge.app
```

Useful extras:

- `scripts/profile.sh` measures Gauge's own CPU use per view. Gauge should stay light, so check it if you touch sampling or UI.
- `scripts/test_report.py build/test.log` turns `swift test 2>&1 | tee build/test.log` output into the same report CI posts.

## Making a change

1. Fork the repo and create a branch from `main` (`fix/…`, `feature/…`, `docs/…`).
2. Make your change, with tests.
3. Run `swift test` locally.
4. Open a pull request and fill in the template. Link the issue it fixes (`Fixes #123`).
5. Address review feedback by pushing more commits to the same branch. CI re-runs automatically.

### Code style

- Follow the existing style: Swift API design guidelines, 4-space indentation, small focused types.
- Keep platform calls (`libproc`, IOKit, signals) in `Sampling/` and `Control/`, and UI in `UI/`.
- Anything that changes another process must go through `ProcessControl` so the safety checks apply (only the user's own processes, never protected system processes).

## Releases

Every merge into `main` publishes a release automatically: tests run, a universal `Gauge.zip` is built and the commit is tagged.

| In the merge commit message | Effect (from v0.1.3) |
|---|---|
| nothing | v0.1.4 (patch) |
| `[minor]` | v0.2.0 |
| `[major]` | v1.0.0 |
| `[skip release]` | no release (docs-only changes, for example) |

Maintainers choose these when merging. Contributors don't need to do anything.

## Reporting bugs and asking for features

Use the [issue forms](https://github.com/lone-necromancer/Gauge/issues/new/choose). For bugs, include your macOS version, your Mac's chip, Gauge's version and steps to reproduce.

**Security problems** shouldn't go in a public issue. See [SECURITY.md](SECURITY.md).

## Code of conduct

Be kind and constructive. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
