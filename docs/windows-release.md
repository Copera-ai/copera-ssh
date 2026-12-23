# Releasing the Windows app

Installer and updates are made with [Velopack](https://velopack.io) and hosted on one GitHub release with a fixed tag,
`windows-feed`. The app reads it 30 seconds after launch and then every hour, downloads a new version in the background, and
installs it when the user clicks "Restart to update" or closes the app.

**Both apps always come out together, with the same version number**, also when only one of them changed. First the Mac
(`make publish`, see [design.md](design.md)), then Windows, whose installer is also attached to the `v<version>` release. The
updates of the two stay apart, so one rule matters
above all: **`windows-feed` must never be "latest"**. Sparkle reads `releases/latest/download/appcast.xml`; if "latest" were
the Windows release, every Mac would stop updating. The release is therefore a prerelease created with `--latest=false`, and
`publish.sh` checks before and after that "latest" is the same release and that this address gives the same bytes.

## What is published

`<id>` is `bundleId` and `<Name>` is `name` with dashes for spaces, both from `brand/brand.json`.

| Asset of `windows-feed` | Rule |
| --- | --- |
| `updates.win-x64.signed` | The signed feed. Replaced each time; always lists every version that was not withdrawn |
| `<id>-<v>-win-x64-delta.nupkg` | Never replaced, never deleted: a client that skipped versions needs them all |
| `<id>-<v>-win-x64-full.nupkg` | Never replaced. The current and the previous one stay |
| `<Name>-Windows-Setup.exe` | The download for users. Replaced each time |
| `<Name>-Windows-checksums.txt` | SHA-256 of the files of the newest version. Replaced each time |

The download link never changes, so the README and the site can point to it:
`https://github.com/Copera-ai/copera-ssh/releases/download/windows-feed/Copera-SSH-Windows-Setup.exe`.
A copy of Setup.exe with the version in its name is attached to each `v<version>` release, so that every version has the files for
both systems. The app never reads that copy.

Keep GitHub's "immutable releases" setting off: it would freeze this release. Never reuse a version number, not even for a
release that was withdrawn or never finished: installed apps patch from their own copy of it. Never change `bundleId` or
`repo` after the first release: installed apps look for that package id at that address. Never change the update key either:
installed apps accept no other.

## The signed feed

Apps believe only `updates.win-x64.signed`. Whoever can write to this GitHub release, but does not have the key, can stop
updates and cannot change what they install.

- **The key** is the Ed25519 key of the macOS updates: Sparkle's `sign_update` reads it from the owner's login keychain. The
  public half is a constant in the app (`UpdateKey.cs`). **Signing needs the owner's yes every time**, and only
  `publish.sh --publish` does it. If the key is lost, no installed app can ever update again, on either system.
- **The file:** the first line is the base64 signature of all the bytes after it. Those are JSON:

  | Field | Meaning |
  | --- | --- |
  | `format` | 1. It grows only for a change that older apps must not ignore; they then say that they cannot update |
  | `kind`, `app`, `channel` | `windows-updates`, the bundle id and `win-x64`: nothing else signed with this key passes for a feed |
  | `release` | The number of this feed. Every publication and withdrawal has a higher one |
  | `feed` | The feed as Velopack writes it: name, version, size and SHA-256 of every package |
  | `contents` | For each version, one SHA-256 over the sorted list of all files in its full package, with path, size and SHA-256 |

  Apps ignore fields they do not know, so new ones can be added without a new `format`.
- **What the app checks:** the signature; then the size and SHA-256 of each download, full or delta, before it is opened; then,
  after the download and again just before installing, that the package is the published one or has exactly its files. The
  second form is for updates made from deltas: Velopack builds that package on the user's computer, and its bytes differ from the
  published ones. Extra, missing, duplicate or oddly named entries are refused.
- **When a check fails**, nothing is installed, Settings › Updates says why, and the installed version goes on working.
- **Old feeds:** the app keeps the newest feed it has seen in `updates.signed`, in its data folder, and does not believe a lower
  number again. So nobody can bring a withdrawn version back by putting back an old, genuine file. A missing or damaged
  `updates.signed` counts as none.

- **The scripts remember too:** `publish.sh` keeps the newest feed it published on the owner's Mac, in
  `~/.config/<id>/updates.win-x64.signed`. `pack.sh` and `publish.sh`, also with `--withdraw`, stop when the live feed is older.
  Otherwise they would sign an old feed again with a new number, with the withdrawn versions in it. The message says how to put the
  newest one back from that copy; that needs no key. Right after a publication GitHub may still give the old file: wait a few
  minutes. **On a new Mac** there is no copy, so the scripts cannot notice this: copy the file from the old Mac, or check that
  the versions they print are the ones you expect.

What remains: an app that has not seen the newer feed yet, such as a fresh installation, believes an old genuine one. It can then
be offered a withdrawn version, but never a lower one than it has, nor changed files. The package is locked from the last check
until the app has closed; in the moment before the updater opens it, a program of the same user could replace it, but such a
program can replace the installed app as well.

**A number that is much too high** needs no repair. The number is the time in seconds since 1970, or one more than the live
number if that is higher, so a wrong clock only makes the next ones go on from there. It becomes a problem only if the live file is
then lost as well. Put it back from the copy on the owner's Mac (above). Without that copy, take the folder
`build/windows-<version>` of the version that was live, set `after` in its `contents.win-x64.json` to at least the highest number that
was ever published, and run `publish.sh` on it with `--publish --finish-upload`. For a single PC, deleting
`updates.signed` is enough.

## Set up a Mac once

```bash
brew install azure-cli jsign osslsigncode jq gh
# .NET SDK in the version of windows/global.json, also for the scripts' own checks
dotnet tool install -g vpk --version <the Velopack version in windows/Directory.Packages.props>
az login        # a user with the role "Artifact Signing Certificate Profile Signer"
gh auth login   # a user who can write releases
```

The Sparkle key must be in the login keychain, as for a macOS release. Then write the gitignored `.azure-signing` in the
repository root. The top of `windows/scripts/pack.sh` lists its three keys.

## A normal release

Windows only builds. Signing, packing and publishing happen on the owner's Mac, so no signing credential reaches GitHub or a
Windows machine.

1. Commit everything to `main` and push, then release the Mac app with the same version. Wait until it is "latest".
2. GitHub › Actions › **Windows build** › Run workflow, on `main`, with the version. It tests, then keeps the unsigned app
   folder as the artifact `windows-build-<version>` (14 days).
3. On the Mac, sign and pack it:

   ```bash
   gh run download <run-id> --name windows-build-<version> --dir build/windows-build-<version>
   windows/scripts/pack.sh build/windows-build-<version>          # result in build/windows-<version>
   ```

4. Try that Setup.exe on a Windows PC.
5. Publish **those same files**:

   ```bash
   windows/scripts/publish.sh build/windows-<version>             # dry run, the default
   windows/scripts/publish.sh build/windows-<version> --publish   # signs with the real key: only with the owner's yes
   ```

6. Attach the installer to the release of this version, next to the Mac files:

   ```bash
   v=<version>; d=build/windows-$v; s=Copera-SSH-$v-Windows-Setup.exe
   cp $d/Copera-SSH-Windows-Setup.exe "$d/$s"
   (cd $d && shasum -a 256 "$s" > Copera-SSH-$v-Windows-checksums.txt)
   gh release upload v$v "$d/$s" $d/Copera-SSH-$v-Windows-checksums.txt
   ```

7. On a PC with the previous version, wait 30 seconds after opening the app and check that the update arrives.

Keep `build/windows-<version>` of the last versions: a rollback needs the previous Setup.exe.

`publish.sh` uploads in an order that is safe to stop at any point: packages under new names, verified through the public
URL; then the signed feed, which is the moment the version goes live; then Setup.exe and the checksums; then old full packages are
deleted. If it stops, run it again with the same folder; it asks for `--finish-upload` when packages are there but the feed does
not list them yet. Never use that flag for a version that was withdrawn. While the feed file is being replaced it is missing
for a moment; apps that check right then find no update and try again an hour later.

The notes of each version are the `## Windows <version>` sections of `CHANGELOG.md`. The word "Windows" matters: the macOS
scripts take the section named only by a number.

Do not publish a macOS and a Windows release at the same time: `publish.sh` would see "latest" change and stop.

## The first release

The same, with `--first-release` for both `pack.sh` and `publish.sh`. That creates `windows-feed`. Without the flag, a missing
feed is an error, because starting a new one by accident would drop every older version.

## Signing

Program files and Setup.exe are signed with **Azure Artifact Signing**. The key never leaves Azure.

- `sign.sh` signs only what has no signature. The .NET and Windows App SDK files keep Microsoft's.
- The certificate lasts three days and Azure renews it. Every signature is timestamped, so it stays valid afterwards.
- `pack.sh` opens the finished package and stops if any program file has no signature, or if one of ours has another publisher
  or was changed. Windows has the last word: `Get-AuthenticodeSignature <file>` must say `Valid`.
- The app does not look at these signatures: the signed feed covers every file, also those that are not programs. Setup.exe is
  not in the feed. Whoever can write to this GitHub release can replace it, so protect that access like the signing account.
- SmartScreen also looks at reputation, which a publisher builds over time, so it can still warn about a signed installer.
  Always sign with the same certificate profile, because reputation belongs to the publisher.

## Building without GitHub

On Windows, with the .NET SDK of `windows/global.json`:

```powershell
./windows/scripts/build.ps1 -Version 0.1.1        # windows/artifacts/build/0.1.1
```

Copy that folder to the Mac and continue with `pack.sh`. For a public release prefer the GitHub build: it starts from a clean
machine and a known commit.

## Rollback

Apps never go back to a lower version. The fix for people who already have the bad version is always **a new, higher
version** made from the old code (`git revert`, then a normal release). To stop more people from getting the bad one
meanwhile, take it out of the feed. This signs a new feed with the real key, so it needs the owner's yes:

```bash
windows/scripts/publish.sh --withdraw 0.1.2             # dry run
windows/scripts/publish.sh --withdraw 0.1.2 --publish
```

The only version of a feed cannot be withdrawn: publish a fixed one instead.

Then put back the previous Setup.exe and checksums from that version's `build/windows-<version>`, with the same
`gh release upload ... --clobber`. Leave the bad version's packages alone. An app that already
downloaded the bad version and did not install it yet drops it at its next check: at once when it opens, 30 seconds later, and
then hourly, also when the user turned automatic checks off. It still installs the bad version if it is closed before the
answer arrives, or if it cannot read the feed. That is known and accepted.

The next release must have a number above the bad one, even though the feed no longer lists it.

## Install and uninstall

Setup needs no administrator rights and asks nothing. It installs to `%LOCALAPPDATA%\<id>`, adds a Start menu shortcut and an
entry in Settings › Apps, and opens the app. Uninstalling removes those three. The app data, in `%LOCALAPPDATA%\<name> Data`,
stays. Nothing may be stored in the program folder: every update replaces it.

## Rehearsals

- `windows/scripts/test-publish.sh` runs `publish.sh` against a stand-in for GitHub.
- A rehearsal never uses the real key. Make a test key, and build an app that trusts it:

  ```bash
  dotnet run --project windows/tools/CoperaSSH.FeedTool -- test-key build/test.key    # prints the public key
  ./windows/scripts/build.ps1 -Version 0.0.1 -UpdateTestKey <public key>              # on Windows
  export UPDATE_TEST_KEY_FILE=build/test.key FEED_URL=http://127.0.0.1:<port>
  windows/scripts/pack.sh <build> --out <folder>                                      # also signs the feed, with the test key
  ```

  For the next version, serve that folder with `python3 -m http.server <port> --bind 127.0.0.1` while packing. `pack.sh` and
  `publish.sh` read the key inside the app and refuse such a build for a release.
- `CoperaSSH.exe --update-feed http://127.0.0.1:<port>` makes that one launch read updates from a server on the same machine.
  Only plain `http` to a loopback address is accepted, and it is neither stored nor passed on when the app restarts. It opens
  no door: whoever can start the app with arguments as that user can already replace its files.
