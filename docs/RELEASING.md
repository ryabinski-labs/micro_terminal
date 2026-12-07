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
| `APPLE_ID` | Apple ID used for notarization |
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `APPLE_APP_PASSWORD` | app-specific password for notarization |

The alternative for local notarization is a keychain profile:

```sh
xcrun notarytool store-credentials micro_terminal-notary \
  --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD"
CODESIGN_IDENTITY="Developer ID Application: ..." \
NOTARY_PROFILE=micro_terminal-notary \
./scripts/make-dmg.sh --universal
```

## Release checklist

1. All P0/P1 TDD scenarios are green, or a product decision records the exception.
2. `swift test` and the acceptance suite pass on the release commit.
3. `./scripts/memtest.sh` passes.
4. Tag the commit and push the tag:

   ```sh
   git tag -s v1.0.1 -m "micro_terminal 1.0.1"
   git push origin v1.0.1
   ```

5. The release workflow builds and signs the app, creates and notarizes the DMG, staples
   it, verifies `spctl`/`stapler`/`lipo`, attaches provenance, and publishes the draft.
6. Verify the published DMG on a clean Mac:

   ```sh
   spctl -a -vv -t open --context context:primary-signature micro_terminal.dmg
   xcrun stapler validate micro_terminal.dmg
   lipo -archs micro_terminal.app/Contents/MacOS/micro_terminal   # x86_64 arm64
   ```

7. Update `packaging/homebrew/micro-terminal.rb` with the DMG SHA-256 and submit the cask
   to `homebrew/cask`.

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

v1.0.7 (2026-12-07) was also built and notarized locally with
`Developer ID Application: VectraSEO LLC (22VB9YF83M)` and the `micro_terminal-notary`
keychain profile. The repository Actions signing secrets are still unset, so the
tag-driven Release workflow would fail at the Developer ID import. Configure the seven
secrets above to make the next tag publish through CD.


## Local unsigned DMG

`./scripts/make-dmg.sh --universal` without `CODESIGN_IDENTITY` produces
`build/micro_terminal.dmg` for inspection. It is **not** shippable and fails SC-011-a.
