# Go code (opsctl)

Rules for Go work in `internal/` and `cmd/`. `cmd/AGENTS.md` and both `CLAUDE.md` files are symlinks to this file. Commands and the custom linter are in the root `CLAUDE.md`.

Go tests test opsctl behaviour with fixtures. They never read `kubernetes/` YAML (`just check-no-manifest-tests` fails if one does); manifest invariants belong in `policy/`.

## Tests

Tests show how a unit works and how it fails. Write each one to be read.

- Every test guards a behaviour a regression could break, or a bug that already happened. Test through the entry point a caller uses and assert outcomes (the findings, the error), not the calls made inside. A test that restates the implementation proves nothing.
- No smoke tests ("it runs") and no tests only for coverage. One test per behaviour: extend an existing test before adding one.
- A new test must fail when you remove the code it guards. Check that once before you commit.
- The name states the behaviour as a sentence (`TestVerifyKubeletConfigMapsRenamedFlags`). The input, action and expected outcome are visible without opening another file. A short comment says why the behaviour matters.
- Use `testify` (`require` for preconditions, `assert` for checks). Fake a dependency at its port (a small interface fake, `httptest`), not with a mock that returns fixed values.
- Use a fuzz test (`func FuzzX`) for code that parses untrusted bytes, and a property test where one example would miss the breaking input. Assert the property, not a copy of the code. Commit a found failure as a named example test.
- Run `go test -shuffle=on` to surface order dependence. Reproduce a failure on `master` before you call it pre-existing.

## Mutation testing

Before you report Go work as done, run gremlins on each changed package: `just test-mutation ./internal/<pkg>` (diffs against `origin/master`; it sees only committed changes, so commit first or run `gremlins unleash ./internal/<pkg>` and read the changed lines). `.gremlins.yaml` also enables `invert-logical` and `invert-loopctrl`. A change is well tested when:

1. No `NOT COVERED` mutant sits on a changed line.
2. A test kills each `LIVED` mutant on a changed line, or the commit names it and says why none can (equivalent mutant, or it needs a drill, not a unit test).
3. A test asserts each value the change produces. Gremlins swaps operators but never drops an assignment.
4. Efficacy is a signal, not a target: do not add a test that only asserts the mutated operator.

## opsctl scope

opsctl holds only custom actions no existing tool can express. Do not move justfile or shell logic into it.
