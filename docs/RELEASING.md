# Releasing TMacs

`scripts/make-dmg.sh` and `.github/workflows/release.yml` build a DMG. The workflow runs when a `v*` tag is pushed
(or manually) and always produces a DMG; whether it is trusted by Gatekeeper depends on the secrets below.

## One-time setup (needs the owner's Apple Developer account)

1. **Bundle identifier.** `io.github.t0mrg.TMacs` (set in `project.yml`). Do not change it after release: it keys users'
   preferences.
2. **Developer ID Application certificate.** Create it in the Apple Developer portal, export it with its private key as
   a `.p12`, and add these repository secrets:
   - `DEVELOPER_ID_CERT_P12`: the `.p12`, base64 encoded (`base64 -i cert.p12 | pbcopy`)
   - `DEVELOPER_ID_CERT_PASSWORD`: the export password
3. **Notarization.** Create an app-specific password at appleid.apple.com and add:
   - `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, `NOTARY_APP_PASSWORD`

Without the secrets a manual workflow run signs ad hoc and skips notarization; a tag build fails instead, so an unsigned DMG is never published.

Pitfalls met when setting this up: the `.p12` must be exported from Keychain Access (My Certificates) for the *Developer ID Application* certificate, with its private key (an "Apple Development" certificate or a downloaded `.cer` is rejected); `NOTARY_APPLE_ID` must be the real Apple ID address, not a relay address; `NOTARY_TEAM_ID` is the ten-character code in the certificate name.

## Releasing

```bash
# bump CFBundleShortVersionString in App/TMacs/Info.plist, commit, then
git tag v0.2.0 && git push origin v0.2.0
```

The workflow builds a universal app signed with the Developer ID certificate, notarizes and staples it, packs it into
a DMG, signs, notarizes and staples that too, checks with `spctl`/`stapler` that Gatekeeper accepts both, and attaches
`TMacs.dmg` to the GitHub release. `scripts/notarize.sh` submits to Apple and fails (printing Apple's log) unless the
result is "Accepted". A manual run of the workflow (Actions > Release > Run workflow) on a branch is a dry run that
uploads the DMG as a build artifact only.

## Not done yet

- **Sparkle updates.** Needs an EdDSA key pair (`generate_keys`), the Sparkle package added to `project.yml`,
  `SUFeedURL`/`SUPublicEDKey` in Info.plist and a hosted `appcast.xml` (GitHub Pages or release assets).

## Homebrew

The cask lives in the tap repository (`t0mrg/homebrew-tap`, `Casks/tmacs.rb`). After a release, update `version` and
`sha256` there:

```bash
shasum -a 256 TMacs.dmg      # or: gh release download vX.Y.Z -p TMacs.dmg && shasum -a 256 TMacs.dmg
```

Releases from 0.5.2 are notarized, so the cask needs no `postflight` step. Users install with
`brew install --cask t0mrg/tap/tmacs`.
