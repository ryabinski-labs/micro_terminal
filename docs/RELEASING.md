# Releasing

Releases are tag-driven and produce a universal (arm64 + x86_64), Developer ID signed,
notarized, stapled DMG with SLSA provenance. The workflow is
`.github/workflows/release.yml`; it uses `scripts/make-dmg.sh`.

## One-time setup

Create a Developer ID Application certificate (Apple Developer Program, R-003) and store
these repository secrets:

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE` | base64 of the exported `.p12` (certificate + private key) |
| `MACOS_CERTIFICATE_PASSWORD` | password for the `.p12` |
| `KEYCHAIN_PASSWORD` | any random password for the temporary CI keychain |
| `CODESIGN_IDENTITY` | `Developer ID Application: Name (TEAMID)` |
| `APPSTORE_PRIVATE_KEY` | base64 of the App Store Connect API key (`.p8`) |
| `APPSTORE_KEY_ID` | App Store Connect key ID (the `AuthKey_<id>.p8` filename) |
| `APPSTORE_ISSUER_ID` | App Store Connect issuer ID |
| `TAP_DEPLOY_KEY` | private half of a write deploy key on `ryabinski-labs/homebrew-tap` |

Create the tap deploy key once, add the public half to the tap repository with write
access, and store the private half as `TAP_DEPLOY_KEY`:

```sh
ssh-keygen -t ed25519 -C "micro_terminal release" -f tap_deploy_key -N ""
gh repo deploy-key add tap_deploy_key.pub \
  --repo ryabinski-labs/homebrew-tap --title "micro_terminal release" --allow-write
gh secret set TAP_DEPLOY_KEY --repo ryabinski-labs/micro_terminal < tap_deploy_key
```

The alternative for local notarization is a keychain profile:

```sh
xcrun notarytool store-credentials micro_terminal-notary \
  --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD"
CODESIGN_IDENTITY="Developer ID Application: ..." \
NOTARY_PROFILE=micro_terminal-notary \
./scripts/make-dmg.sh --universal
```

Or pass an App Store Connect API key directly:

```sh
CODESIGN_IDENTITY="Developer ID Application: ..." \
NOTARY_KEY="$HOME/.appstoreconnect/private_keys/AuthKey_XXXX.p8" \
NOTARY_KEY_ID=XXXX NOTARY_ISSUER=00000000-0000-0000-0000-000000000000 \
./scripts/make-dmg.sh --universal
```

## Release checklist

1. All P0/P1 TDD scenarios are green, or a product decision records the exception.
2. `swift test` and the acceptance suite pass on the release commit.
3. `./scripts/memtest.sh` passes.
4. Patch releases are continuous. Any merge to `main` that changes the shipped app
   (`Sources/**`, `Resources/**`, `Package.swift`, or the build scripts) without a
   version bump is deployed automatically: `.github/workflows/tag-release.yml` computes
   the next patch version and build number, records it with `scripts/release-bump.py`
   (the `APP_VERSION`/`APP_BUILD` defaults, the same defaults named in
   `scripts/make-dmg.sh`, and the new `## [X.Y.Z]` CHANGELOG heading) in a release
   commit on top of `main`, tags that release commit, and dispatches the Release
   workflow. Because `main` protection requires a pull request and checks, the release
   commit is not pushed to `main`; it is reachable through its tag, and the Release
   workflow verifies that it branches from a `main` commit and changes only
   `scripts/build-app.sh`, `scripts/make-dmg.sh`, and `CHANGELOG.md`. Docs, tests, and
   CI-only changes do not release.
5. Major/minor releases: open a release PR that bumps `APP_VERSION` and `APP_BUILD` in
   `scripts/build-app.sh`, updates the same defaults named in the `scripts/make-dmg.sh`
   comment, and moves the CHANGELOG entries under a `## [X.Y.Z]` heading. Merging tags
   that version; the auto-bump leaves an already-bumped version alone. If the tag
   already exists the workflow does nothing. A tag created by the workflow token does
   not fire tag-push workflows, which is why the workflow dispatches the release
   instead. Pushing a `vX.Y.Z` tag by hand still works.
6. The release workflow builds and signs the app, creates and notarizes the DMG, staples
   it, verifies `spctl`/`stapler`/`lipo`, attaches the `.dmg`, `.sha256`, and provenance
   assets, publishes the release, and updates the Homebrew tap cask.
7. To re-run a tag without moving it, run the Release workflow manually with the tag name
   (`workflow_dispatch`). Published releases are immutable: the re-run keeps the existing
   assets and only reconciles the tap to the published SHA. It never replaces a published
   DMG. Set `dry_run` to build, sign, notarize, and attest from the dispatch ref without
   publishing or touching the tap.
8. Verify the published DMG on a clean Mac:

   ```sh
   spctl -a -vv -t open --context context:primary-signature micro_terminal.dmg
   xcrun stapler validate micro_terminal.dmg
   lipo -archs micro_terminal.app/Contents/MacOS/micro_terminal   # x86_64 arm64
   ```

9. The workflow updates the tap cask. For the official `homebrew/cask` submission, sync
   `packaging/homebrew/micro-terminal.rb` after the release.

## v1.0.4, v1.0.5, and v1.0.6 notes

The signed releases were built locally with
`Developer ID Application: VectraSEO LLC (22VB9YF83M)` and an App Store Connect API key
notary profile, because the CI signing secrets were not yet configured. The tags were
created while the Release workflow was disabled; the workflow remains available for
later tags once the secrets above are configured. v1.0.5 adds the vttest fixes and the
100 MB throughput work on top of v1.0.4. v1.0.6 is the drainPTY monotonic-timing crash
fix (SIGTRAP on backwards clock steps) on top of v1.0.5, built and notarized locally the
same way.

## v1.0.7 note

v1.0.7 (2026-12-07) was built and notarized locally with
`Developer ID Application: VectraSEO LLC (22VB9YF83M)` and the `micro_terminal-notary`
keychain profile, then published as an **immutable** release. The release and its tag
cannot be rebuilt or moved. The release secrets above are now configured, so the next
tag (`v1.0.8` or later) publishes through the Release workflow; the tap cask is updated
by the same job.


## v1.0.8 note

v1.0.8 (2026-12-07) was the first release built, signed, notarized, and published
entirely by CI. Merging the release PR made `tag-release.yml` tag the commit and start
the Release workflow; the tap cask was updated by the same run.

## Local unsigned DMG

`./scripts/make-dmg.sh --universal` without `CODESIGN_IDENTITY` produces
`build/micro_terminal.dmg` for inspection. It is **not** shippable and fails SC-011-a.
