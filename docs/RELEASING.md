# Releasing TMacs

`scripts/make-dmg.sh` and `.github/workflows/release.yml` build a DMG. The workflow runs when a `v*` tag is pushed
(or manually) and always produces a DMG; whether it is trusted by Gatekeeper depends on the secrets below.

## One-time setup (needs the owner's Apple Developer account)

1. **Bundle identifier.** `project.yml` still uses the placeholder `com.tmacs.TMacs`. Pick the final reverse-DNS id
   before the first public release (changing it later resets users' preferences and Keychain items).
2. **Developer ID Application certificate.** Create it in the Apple Developer portal, export it with its private key as
   a `.p12`, and add these repository secrets:
   - `DEVELOPER_ID_CERT_P12`: the `.p12`, base64 encoded (`base64 -i cert.p12 | pbcopy`)
   - `DEVELOPER_ID_CERT_PASSWORD`: the export password
3. **Notarization.** Create an app-specific password at appleid.apple.com and add:
   - `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID`, `NOTARY_APP_PASSWORD`

Without the secrets the workflow signs ad hoc and skips notarization.

## Releasing

```bash
# bump CFBundleShortVersionString in App/TMacs/Info.plist, commit, then
git tag v0.2.0 && git push origin v0.2.0
```

The workflow attaches `TMacs.dmg` to the GitHub release.

## Not done yet

- **Sparkle updates.** Needs an EdDSA key pair (`generate_keys`), the Sparkle package added to `project.yml`,
  `SUFeedURL`/`SUPublicEDKey` in Info.plist and a hosted `appcast.xml` (GitHub Pages or release assets).
- **Hardened runtime / entitlements review** for the signed build (the app launches `/usr/bin/ssh` and a Perl helper
  from `~/.tmacs`; both are allowed with the current entitlements, but verify on a signed build).
- The release workflow has not been run yet: expect to iterate on it the first time.
