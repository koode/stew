# Releasing stew

Releases are served from the R2 bucket `stew-releases` at `https://releases.stewcli.com`:

| Object | Cache | Changes |
|---|---|---|
| `v<version>/Stew-<version>.zip` | `public, max-age=31536000, immutable` | Never. A version folder is written once. |
| `latest.json` | `no-store` | Every release. It is the only object that moves. |
| `install.sh` | `public, max-age=300` | When `scripts/install-release.sh` changes. |

A release runs in GitHub Actions when an annotated `v*` tag is pushed (`.github/workflows/release.yml`). It runs `scripts/release.sh`, which builds, signs, notarizes, signs the zip for the updater and uploads; the same script still releases from a Mac when the workflow cannot (see [Releasing from a Mac](#releasing-from-a-mac)).

## Once: the update signing key

The updater installs a zip only when it carries an Ed25519 signature from the release key. The public half is compiled into stew; the private half lives in 1Password, and in the `STEW_UPDATE_SIGNING_KEY` secret of the `release` environment for the release workflow.

1. Run `scripts/release.sh keygen`. It makes the key pair and stores the private key as "stew release signing key" in your Private vault (1Password asks for Touch ID). The private key goes from stew to `op` through a pipe: it is never written to disk or printed. The command refuses to run when that item already exists.
2. Paste the public key it prints into `Sources/stew/Updater.swift`:
   ```swift
   static let embeddedPublicKey = "<public key>"
   ```
3. Commit that change. `scripts/release.sh` refuses to run while the constant is empty.

Replacing the key later breaks updates for every installed copy that trusts the old key: those users have to reinstall with the install script. Keep the 1Password item.

## Every release

1. Bump `VERSION` (for example `0.2.0`) and `"version"` in `plugin/.claude-plugin/plugin.json` to the same value, and commit. Claude Code updates the plugin only when that version changes; a unit test fails while the two differ. The build number is the commit count of `HEAD`, so it grows on its own; keep `main` linear.
2. Merge that commit to `main` and wait for CI. The workflow releases only a commit that is on `main`.
3. Optional: `scripts/release.sh --dry-run` on your Mac. It builds, signs ad hoc with a throwaway update key and writes everything to `build/dist`, without notarizing or uploading. Inspect `build/release/Stew.app`, `build/dist/latest.json` and `build/dist/stew.rb`. Pull requests that change the release scripts or workflows run the same dry run in CI (`.github/workflows/release-dry-run.yml`).
4. Write the release notes to a file, `notes.md`. They become the GitHub release notes as they are, so use the format of earlier releases: one bullet per change, written for users, then the install line and the changelog link:
   ```markdown
   - What changed, and what it means for the user.
   - The next change.

   Install: `brew trust --cask koode/apps/stew && brew install --cask koode/apps/stew`, or `curl -fsSL https://releases.stewcli.com/install.sh | bash`. stew keeps itself up to date.

   Full changelog: https://stewcli.com/changelog#0.2.0
   ```
5. Tag the commit with the notes as the tag message, and push the tag:
   ```bash
   git tag -a v0.2.0 --cleanup=verbatim -F notes.md <sha>
   git push origin v0.2.0
   ```
   The tag must be annotated (`-a`): the workflow refuses a lightweight tag. `--cleanup=verbatim` keeps every line of the notes; without it, git drops lines that start with `#`.
6. Watch the Release workflow in the Actions tab. It:
   1. checks the tag: annotated, on a commit that is on `main`, `VERSION` equal to the tag without `v`, and a message with a bullet and the changelog link for this version;
   2. builds and runs every test, as CI does, in a job with no secrets;
   3. in the `release` environment: imports the Developer ID identity into a temporary keychain, writes the provisioning profile to a temporary file, and stores the notary credentials (an App Store Connect API key) in that keychain;
   4. runs `scripts/release.sh --signing-key-stdin --tap-dir <a clone of the tap>`: it checks that `v<version>/` does not exist in the bucket yet, builds a universal binary (arm64 and x86_64) and assembles `Stew.app`, signs it with `Developer ID Application: Koode (PXD36584ME)` (hardened runtime, secure timestamp), notarizes and staples it, zips it with `ditto -c -k --keepParent`, signs the zip with the update key (piped in on stdin), checks that signature against the public key in the build, writes `latest.json`, `install.sh` and the Homebrew cask, uploads the zip, then `install.sh`, then `latest.json` last, and writes the cask into the tap clone;
   5. commits `Casks/stew.rb` in the tap as "stew 0.2.0" and pushes it with the tap's deploy key;
   6. keeps `build/dist` as a workflow artifact for 30 days, and deletes the temporary keychain and key files, also when a step failed;
   7. checks that the live `latest.json` names this version with the zip's sha256 and size, and that the published zip has that sha256;
   8. creates the GitHub release "stew 0.2.0" from the tag, with the tag message as its notes, and marks it latest.
7. Verify on a Mac:
   ```bash
   stew update --check     # on a Mac with the previous version: exit 10, "is available"
   stew update             # installs it and restarts the daemon
   stew version
   brew update && brew info --cask koode/apps/stew   # the tap names the new version
   ```

When a run fails before the upload step, nothing is published: fix the cause and run the failed jobs again (or delete the tag, tag again and push). When it fails after the upload, the version is published and a new run stops at "already exists"; finish the remaining steps by hand: the cask is in the run's artifact (`stew.rb`, copy it to `Casks/stew.rb` in the tap), and the GitHub release is `gh release create v0.2.0 --verify-tag --latest --title "stew 0.2.0" --notes-file notes.md`.

## Once: the release workflow

The workflow needs these settings and secrets in `github.com/koode/stew`. Only the `release` environment gets secrets; the build and test job and pull request runs have none.

**Environment `release`** (Settings › Environments › New environment):
- Deployment branches and tags: "Selected branches and tags", with one rule of type Tag, `v*`. No branch can deploy to it, so a workflow on a branch or a pull request never gets its secrets.
- Optional: a required reviewer. Then every release waits for a click on "Approve and deploy".

**Tag ruleset** (Settings › Rules › Rulesets › New tag ruleset): target `v*` (include by pattern), enforcement Active, rules "Restrict creations", "Restrict updates", "Restrict deletions" and "Block force pushes", bypass list "Repository admin". Only an admin can then create, move or delete a release tag.

**Secrets of the `release` environment.** Set each one from a pipe, so the value is never on a command line or in the shell history, and delete the files afterwards:

| Name | Content | How to make it |
|---|---|---|
| `DEVELOPER_ID_P12_BASE64` | The "Developer ID Application: Koode (PXD36584ME)" certificate with its private key, as a .p12, base64 | Keychain Access › login › My Certificates › the certificate › Export, as .p12 with a long random password. `base64 -i stew-developer-id.p12 \| gh secret set DEVELOPER_ID_P12_BASE64 --env release --repo koode/stew` |
| `DEVELOPER_ID_P12_PASSWORD` | The password of that .p12 | `gh secret set DEVELOPER_ID_P12_PASSWORD --env release --repo koode/stew` (prompts) |
| `DEVELOPER_ID_PROFILE_BASE64` | The Developer ID provisioning profile for `nl.koode.stew`, base64 | The profile `STEW_PROVISIONING_PROFILE` points at (Certificates, Identifiers & Profiles › Profiles). `base64 -i stew-developer-id.provisionprofile \| gh secret set DEVELOPER_ID_PROFILE_BASE64 --env release --repo koode/stew`. It has to list the certificate in `DEVELOPER_ID_P12_BASE64`. |
| `NOTARY_API_KEY` | The contents of an App Store Connect API key, `AuthKey_<id>.p8` | App Store Connect › Users and Access › Integrations › App Store Connect API › Team Keys › +, name "stew notarization", access "Developer" (the lowest role that can notarize). Download it (only once possible). `gh secret set NOTARY_API_KEY --env release --repo koode/stew < AuthKey_<id>.p8` |
| `NOTARY_API_KEY_ID` | That key's Key ID | Shown next to the key |
| `NOTARY_API_ISSUER_ID` | The team's Issuer ID | Shown above the keys |
| `STEW_UPDATE_SIGNING_KEY` | The Ed25519 update signing key (base64), the same value as the 1Password item | `op read "op://Private/stew release signing key/private key" \| gh secret set STEW_UPDATE_SIGNING_KEY --env release --repo koode/stew` |
| `R2_ACCESS_KEY_ID` | The id of a Cloudflare API token limited to the `stew-releases` bucket | Cloudflare › Manage account › Account API tokens › Create token › Custom: permissions Workers R2 Storage Bucket Item Write and Bucket Item Read, resource: the `stew-releases` bucket only. The token's id is the S3 access key id. `gh secret set R2_ACCESS_KEY_ID --env release --repo koode/stew` (prompts) |
| `R2_SECRET_ACCESS_KEY` | The SHA-256 of that token's value, in hex: R2's S3 secret access key for it | `printf '%s' "$TOKEN" \| shasum -a 256 \| cut -d' ' -f1 \| gh secret set R2_SECRET_ACCESS_KEY --env release --repo koode/stew`. R2's REST API, which wrangler uses, refuses a token limited to one bucket, so the workflow uploads through the S3 API with curl. |
| `HOMEBREW_TAP_DEPLOY_KEY` | The private half of an SSH deploy key for `koode/homebrew-apps` | `ssh-keygen -t ed25519 -N '' -C "stew release" -f stew-tap-key`, then add `stew-tap-key.pub` to `koode/homebrew-apps` › Settings › Deploy keys with "Allow write access", and `gh secret set HOMEBREW_TAP_DEPLOY_KEY --env release --repo koode/stew < stew-tap-key`. If the tap's default branch has a ruleset, add "Deploy keys" to its bypass list. |

**Variable of the `release` environment:** `CLOUDFLARE_ACCOUNT_ID`, the id of the Cloudflare account that holds `stew-releases` (`gh variable set CLOUDFLARE_ACCOUNT_ID --env release --repo koode/stew --body <id>`). It is not a secret.

Why a deploy key for the tap: it can push to that one repository and nothing else, belongs to no user, and cannot call the GitHub API. A personal access token would be tied to a user and, even fine-grained, expire on a schedule.

Rotating: replace a secret with `gh secret set` as above. A new Developer ID certificate also needs a new provisioning profile. A new update signing key breaks updates for every installed copy (see above); never rotate it for the workflow alone.

## Releasing from a Mac

When the workflow cannot run, the owner releases from a Mac as before. It needs Xcode, the 1Password CLI (`op`), pnpm, a wrangler login, `CLOUDFLARE_ACCOUNT_ID` set to the Cloudflare account that holds the `stew-releases` bucket, the Developer ID identity in the login keychain and a `notarytool store-credentials` profile named `stew-notary`.

1. From a clean checkout of the commit to release, run `scripts/release.sh --tap-dir ~/code/homebrew-apps` (a checkout of the tap). It does what step 4 of the workflow does, with the update key from `op read "op://Private/stew release signing key/private key"` (`STEW_SIGNING_KEY_REF`) and the notary profile `stew-notary` (`STEW_NOTARY_PROFILE`, in the keychain `STEW_NOTARY_KEYCHAIN` when set). `scripts/release.sh --help` lists every option.
2. Commit `Casks/stew.rb` in the tap and push it (the script prints the commands). Until the tap has the new cask, `brew install --cask koode/apps/stew` installs the previous version, which then updates itself.
3. Tag and push as in step 5 above. The tag starts the workflow, which stops at "already exists" because the version is published; that failed run is expected and publishes nothing. Then create the GitHub release by hand: `gh release create v<version> --verify-tag --latest --title "stew <version>" --notes-file notes.md`.

## The Homebrew tap

The cask lives in the tap `koode/apps`, the public repository `github.com/koode/homebrew-apps`, as `Casks/stew.rb` with the token `stew`. Users install with `brew trust --cask koode/apps/stew && brew install --cask koode/apps/stew`: Homebrew 7 loads a cask from a tap other than its own only once it is trusted. Never edit `Casks/stew.rb` by hand: change `packaging/homebrew/stew.rb.template` here and let the next release write it.

What the cask does:

| Stanza | What it does |
|---|---|
| `installer script:` | Runs `stew _cask-install` from the app Homebrew unzipped into its Caskroom. It copies that app to `~/Applications/Stew.app` (the folder the install script uses) and swaps it in with two renames, like the updater; removes a copy of stew in `#{appdir}` (`/Applications`), where casks before 0.3.1 put it, or says to drag it to the Trash when it cannot; then runs `stew setup` from the installed app (see below) |
| `binary`, `*_completion` | Link `stew` into Homebrew's `bin`, and the completion scripts the app carries (see below), from `~/Applications/Stew.app` |
| `auto_updates true` | stew updates itself, so `brew upgrade` skips it unless `--greedy`, and `brew outdated` still lists it |
| `depends_on macos: :sonoma` | macOS 14, the same minimum as `LSMinimumSystemVersion` |
| (no `postflight`) | Homebrew has deprecated `postflight` blocks, so the installer runs `stew setup` itself: the LaunchAgent, the daemon and the skill; it removes the completion files an install from the script wrote, which would block the completion links, and points stew hooks that call a copy of stew that moved or is gone (such as `/Applications/Stew.app/Contents/MacOS/stew`) at this one. No hooks of its own, no `~/.local/bin` link, no completion files |
| `uninstall launchctl:`, `script:` | Stops the daemon and removes the LaunchAgent, then runs `stew _cask-uninstall` from the Caskroom copy, which removes `~/Applications/Stew.app` and the `.Stew.app.*` and `.stew-update` folders next to it. Homebrew runs this on `brew upgrade` too; the new version's installer puts everything back |
| `zap` | Runs `stew uninstall --keep-app` from the Caskroom copy (hooks, skill, stored approvals, iPhone pairings), then trashes `~/.config/stew`, the support folder, the caches and the log |

Why not an `app` stanza: Homebrew moves the app into `/Applications` and runs `sudo chgrp -R admin` on it. macOS refuses to change the files of an app that has run once (the cask runs the unzipped app before that) unless the terminal has the App Management permission (System Settings › Privacy & Security › App Management), so the install failed with "Operation not permitted" in a terminal without it. The installer stanza needs no sudo and never changes a file inside an app: a new version is a fresh copy moved into place whole, and an old one is removed whole, which macOS allows without that permission. The scripts run the copy in the Caskroom, which Homebrew keeps until the cask is uninstalled, so they work whatever happened to the app in `~/Applications`.

Homebrew links the command only after the installer, so `stew _cask-install` runs setup with `STEW_SETUP_HOMEBREW_CASK=1`. Run on its own later, `stew setup` knows a cask install by two things together: a `Caskroom/stew` folder under a Homebrew prefix (`HOMEBREW_PREFIX`, `/opt/homebrew`, `/usr/local`), and that prefix's `bin/stew` link leading to the running app's tool. The link is what Homebrew provides in place of `~/.local/bin/stew`, so it is also the reason setup adds no link and no completion files.

## How updates work

- The daemon checks `latest.json` one minute after it starts, then whenever a day has passed since the last check, while "Install updates automatically" is on (`"autoUpdate": true`, the default). `stew update` checks and installs now; `stew update --check` only reports. Settings ▸ General shows the version, the last check and a Check now button.
- "Check now" in Settings only checks; "Install now" next to the result installs. Only an app signed with the Koode Developer ID installs updates at all; a build from source checks and reports, and Settings tells the user to rebuild.
- A newer version wins; for the same version, the higher build wins. A release whose `minimumMacOS` is newer than the Mac's is skipped.
- The zip must match the size and SHA-256 in `latest.json` and carry a valid Ed25519 signature from the release key. The unzipped app must be `nl.koode.stew` with the version and build from the manifest, and pass `codesign --verify --deep --strict` with a Developer ID from team PXD36584ME.
- The updater replaces the app it runs from: `~/Applications/Stew.app` from the script or the cask, `/Applications/Stew.app` from a cask before 0.3.1, or wherever the user moved it. It never puts a second copy in `~/Applications`. If this user cannot write to the app's folder, the update is reported as available (exit 10) with what to do instead: `brew upgrade --cask stew` for a cask install, otherwise the folder it cannot write to. Settings shows the same and hides Install now.
- The download and unzip happen in `.stew-update` next to the app (`~/Applications/.stew-update` for the script's install). The app is swapped only while no request is open in the panel: the installed app moves to `.stew-update/backup`, the new one moves in, and the backup moves back if that fails. Then `launchctl kickstart -k` restarts the daemon on the new binary, and the new daemon removes `.stew-update`.
- Every step is logged to `~/Library/Logs/stew.log` with the prefix `update:`.

## Rolling back a bad release

Version folders never change, so the previous zip is still published. Point `latest.json` back at it:

1. Fetch the previous release's manifest values: its version, build, zip URL, sha256, size and ed25519 signature. Keep each release's `build/dist/latest.json`, or recompute sha256 and size from the published zip; the signature can be made again with `op read "$STEW_SIGNING_KEY_REF" | stew _sign-update Stew-<version>.zip`.
2. Copies that already installed the bad version do not go back on their own, because the updater only moves forward. To move them on, release a fixed version with a higher version number (or the same version with a higher build).
3. To stop new installs and pending updates from getting the bad version right away, upload the previous manifest:
   ```bash
   pnpm dlx wrangler r2 object put \
     stew-releases/latest.json --file previous-latest.json \
     --content-type application/json --cache-control no-store --remote
   ```
4. Never delete or overwrite a `v<version>/` folder. Release the fix as a new version.

## Shell completion in a Homebrew cask

The cask does not call `stew completions install`, which writes files Homebrew does not know about. Instead, `scripts/build-app.sh` puts the generated scripts in the app, in `Contents/Resources/completions` (`_stew`, `stew.fish` and `stew` for bash), and the cask links them with its completion stanzas, the way the Docker cask does:

```ruby
binary "#{Dir.home}/Applications/Stew.app/Contents/MacOS/stew"
zsh_completion "#{Dir.home}/Applications/Stew.app/Contents/Resources/completions/_stew"
fish_completion "#{Dir.home}/Applications/Stew.app/Contents/Resources/completions/stew.fish"
bash_completion "#{Dir.home}/Applications/Stew.app/Contents/Resources/completions/stew"
```

Homebrew links them into its `share/zsh/site-functions`, `share/fish/vendor_completions.d` and `etc/bash_completion.d`, which zsh (through `brew shellenv`) and fish load, and removes the links on `brew uninstall`. The links point into the app, so a new version of the app brings its own scripts. Do not run `stew completions install` from the cask: it writes copies into the user's home that `brew uninstall` would leave behind. For the same reason, `stew setup` writes no completion files for a cask install.
