# Windows: SSH, SFTP and terminal

How `CoperaSSH.Ssh`, `CoperaSSH.Sftp` and `CoperaSSH.Terminal` in `windows/src` work, what was measured before choosing them,
and which behaviour of the libraries must not be forgotten. The product behaviour is that of
[transport.md](transport.md); this page only covers what differs. Releases are in [windows-release.md](windows-release.md).

All three are plain `net10.0`: they build and test on a Mac. WebView2 and WinUI types stay in the app.

## Choices

| Part | Choice | Why |
| --- | --- | --- |
| SSH and SFTP | SSH.NET 2026.0.1, in process | Keys stay in memory: no helper, no agent, no key files. Windows' own `ssh.exe` has no working ControlMaster, so shell and SFTP could not share a sign-in anyway |
| Terminal | xterm.js 6.0.0 in WebView2 | The renderer is mature, and WebView2 is part of Windows 11 |
| Connections | One per terminal tab, one per SFTP pane | As on the Mac: a tab that ends takes nothing with it |

| Package | Version |
| --- | --- |
| SSH.NET | 2026.0.1 |
| @xterm/xterm | 6.0.0 |
| @xterm/addon-fit, unicode11, webgl, web-links | 0.11.0, 0.9.0, 0.19.0, 0.12.0 |
| WebView2 runtime used in the tests | 159.0.4402.78 |

The scripts in `windows/src/CoperaSSH.Terminal/terminal` are the unmodified files of the npm packages. A test pins their
SHA-256; an update changes the test and `THIRD-PARTY-LICENSES.txt` with them.

## Requirements and where they stand

"Mac" and "Windows" say where the live tests ran: against a real OpenSSH server and, for sign-in methods and old algorithms, a
scripted server: asyncssh on the Mac, `ScriptedServer` (a small one in the test project) on both.

| Requirement | Solution | Proven on |
| --- | --- | --- |
| Ed25519, ECDSA 256/384/521 and RSA keys, with and without passphrase | The Keys project decrypts, SSH.NET signs | Mac, Windows |
| Password, keyboard-interactive with several rounds | Stored password answers its first question, then the user is asked | Mac, Windows |
| Closing works while a slow key is being decrypted | `DecryptAsync` of the Keys project; what is still computed is thrown away | Mac, Windows |
| Unknown host key: reject, once, save | The first connection is refused, the user is asked, a second one accepts only that key | Mac, Windows |
| Changed host key blocks | Checked before any secret is sent | Mac, Windows |
| Old servers | The legacy toggle adds SHA-1 key exchange, CBC and `ssh-rsa`; never offered otherwise | Mac, Windows |
| Dead connection noticed | Our own keepalive, 30 s and 3 misses by default | Mac, Windows |
| Connect timeout, and cancel at any point | 15 s by default, for each connection attempt. Time spent on a question does not count | Mac, Windows |
| Slow reader does not fill the memory | The receive thread stops at 4 MB, so TCP slows the server | Mac |
| Exit status of a shell | Read from the channel request; SSH.NET drops it | Mac. Windows' sshd always reports 0 |
| Files up, down and between servers; cancel; conflicts; folders | `TransferManager` | Mac, Windows |
| Names Windows refuses | `WindowsFileNames` | Mac (rules), Windows (file system) |
| Terminal page: typing, shortcuts, copy, paste, resize, reload, blocked connections and `eval` | `TerminalBridge` and `page.js` | Windows, in WebView2 with a small test host |
| Paths over 260 characters | .NET handles them without a manifest entry | Windows |

## Traps of SSH.NET 2026.0.1

All but the keepalive (6) have a test. Read this list before an update of the package.

1. **Closing a shell can deadlock.** `ShellStream.Dispose` takes the stream's lock and then the channel's; the receive thread
   takes them the other way round when the server closes. So one place closes, always in this order: the connection (which
   ends the receive thread), then the stream. When the server closes first, wait for `ShellStream.Closed`.
2. **A read of a `ShellStream` never returns after the connection dropped.** The stream must be disposed.
3. **Open SFTP requests never complete after the connection ended.** `RemoteFileSystem` cancels them itself.
4. **`SftpClient` resolves links in every path**, the last part included: `DeleteFile("/a/link")` deletes the file behind the link.
   Deleting and renaming go through the entries of a listing, which act on the link.
5. **An upload that ends with an exception leaves the file open on the server**, and a Windows server then refuses to delete it.
   `UploadSource` ends the input early instead, so SSH.NET closes the file.
6. **The built-in keepalive never reports a dead link**: it sends and does not wait for the answer.
7. **The host key callback runs inside the connect timeout**, so the user cannot be asked there.
8. **It acknowledges output before anyone read it.** Without `OutputGate` a fast server fills the memory.
9. **A send on a dead link can block** until TCP gives up, and closing waits for it. After 1 second `Link.CloseAsync` closes the
   socket under it.
10. **A keyboard-interactive question that ends after its method was disposed ends the whole process**, on a thread of SSH.NET.
    `Authentication` never disposes that method.
11. **No authentication method runs when the server asks for none**, so the session must be read from the client.
12. **An open question blocks two threads of the pool**, which starts with one per core and adds about one a second: on four
    cores the eighth question at once appeared after 13 seconds. `SshTransport` raises the minimum of the pool to 100 threads,
    enough for 40 questions. Later: ask without blocking a thread.

Four members are reached with `UnsafeAccessor`, all in `Internal/SshNetInternals.cs`: sending a message and building a global request
(for the keepalive), the socket (9) and the session (11). `SshNetTests` fails when an update moves them.

## Traps of servers

- **OpenSSH 9.8 and later punish** addresses that connect without trying to sign in. The refused first connection to a new
  host counts as one. By default it costs 1 second, and nothing is blocked before 15 add up.
- **Windows' OpenSSH as a server** does not say where a link leads, so the pane shows the link without its target. A link to a
  folder must be removed there like a folder, which the app does. It lists junctions as folders: see *Files* below.
- **Windows' `sshd -t` never ends** when its output is redirected.

## Files

- Names from a server are untrusted. `<>:"/\|?*`, control characters, a final dot or space, and device names (`CON`, `aux.c`,
  `COM¹`) are replaced, two names that differ only in case get a number, and the transfer lists what it renamed. `Join`
  also checks that the result is inside the folder.
- Links inside a copied folder are skipped and listed. When folders merge, a link is never written through: a file replaces it, and a
  folder stops the copy. Before each file of a merge the server is asked what is there, because it may take `F` and `f` for one name.
- **Junctions:** Windows' OpenSSH lists them as plain folders. Only its answer to READLINK, which SSH.NET cannot send, tells them apart:
  "bad message" for a junction, "failure" for a folder (OpenSSH for Windows 9.5). `SshNetInternals.ReadLinkAsync` asks it, and
  they are links everywhere in the app: skipped in a copy, and in the way of a merge. **Limit:** other Windows servers, and versions before
  9.5, may show them as folders, and copies then follow them. `IFileSystem.MayHideLinks` is true there and the question before a merge
  says so (`TransferConflict.MayLeadElsewhere`). A download from such a server copies what its junctions lead to, without a question.
- **Deleting a folder on a server** first tries to remove it as it is. That takes a junction without what it leads to. The app goes in only
  when the answer is a plain "failure", as OpenSSH says for a folder that is not empty. "Permission denied" or anything else ends it.
- A download is written beside the old file and then moved over it. A cancelled one leaves the old file as it was.
- An upload onto an existing file does the same where it can (the Mac app does not): it goes to `.<random>.part` beside the file,
  gets the owner, group and mode of the old one, and then takes its place with OpenSSH's `posix-rename`. The path is the one a link
  leads to, so the link stays. A lost connection leaves the `.part` file behind.
- **It writes over the old file directly**, so that stopping it loses the old file, when the folder takes no new files, the owner or
  group cannot be kept, the server has no `posix-rename`, or the server runs on Windows. There, who may read a file is in
  its access list, which SFTP does not show: in a test a private file became readable by every user. All this is found out
  before anything is sent. `TransferConflict.StoppingLosesExisting` tells the app, which must say so in its question.
- Not kept by a replacement, because SFTP does not show them: POSIX access lists, extended attributes and hard links.
- When a file replaces a folder or a link, or the other way round, the copy is made beside the old item under a hidden name. Once it is
  complete the two change places and the old item is deleted. An "apply to all" answer never counts for these.
- A file is never written over itself, which would empty it while it is read. One server can be open in both panes, under two names, show
  a file through links, or run on this PC. Replacing a file is harmless then, so only a direct write asks, just before it begins: a source
  of the same size and time is compared by moving the time of the destination back 2 seconds for a moment and looking at the source, one
  such test at a time in the app. If they are one file, or it cannot be told, that file fails and is not touched. If the connection
  is lost during the test, or another program reads the time then, it is 2 seconds off.
- Two transfers of the app never write to one file of a server at the same time, over any connection: the second waits. They are told
  apart by host key and by the path the server resolves. Hard links, and links on a Windows server, are not recognised as one file here.
- The size is checked after every copy in both directions: a file cut short by the server is a failure and replaces nothing. The
  exception is `/sys` of Linux, where every file says 4096 bytes and holds fewer.
- What a folder copy skips is in `TransferNotes`: links in `SkippedLinks`, devices and everything without a known type in
  `SkippedOthers`. A listing without types is completed by asking about each file.
- An "apply to all" answer to a conflict is kept as long as its `TransferManager` lives.

## Terminal page

The host and the page exchange JSON messages with a type in `t` (`Internal/Messages.cs` and `terminal/page.js` change together).
Output carries its size and the page answers when it has drawn it. The bridge stops at 512 KB that are not drawn, the
session then stops reading, and in the end the server waits.

When another session follows in the same tab (`next`), the bridge first waits until the page has drawn everything, and the page
then moves the used lines of the screen to the scrollback. Both kinds of server need it: Windows begins by clearing the screen,
and a Unix shell writes from wherever the cursor is. Do not send `ESC[?1049l` to be safe: xterm.js moves the cursor to the top
even when the alternate screen is off, and the new session then overwrites the old text.

The page is not trusted: it can only send the messages listed in `TerminalBridge.Handle`. Its content security policy allows its own
files and no connections. Links are reported to the host, which accepts only `http` and `https`. A program may set the clipboard
(OSC 52, up to 1 MB) but never read it. Control characters are removed from pasted text, because a hidden "end of paste"
would let the rest run as a command. The Mac app has no warning before pasting several lines, so there is none here.

### What the app must do

1. Create the WebView2 environment with a user data folder of its own. The default is beside the exe, where Velopack replaces files.
2. Turn off browser accelerator keys, default context menus, developer tools, the status bar, zoom, host objects, password saving
   and autofill.
3. Map `TerminalPage.HostName` to `TerminalPage.Folder` with `CoreWebView2HostResourceAccessKind.Deny`, then open `TerminalPage.Address`.
4. Cancel every other navigation, mark `NewWindowRequested` as handled, and deny every permission request.
5. In `WebMessageReceived`, check `TerminalPage.IsPage(args.Source)` and pass `WebMessageAsJson` to `TerminalBridge.Receive`. `ITerminalPage.Post` is
   `PostWebMessageAsJson`. All of it on the UI thread.
6. On `ProcessFailed`, load the page again. The bridge goes on with the session; the scrollback is lost.
7. `controller.SessionStarted += bridge.Attach`, and pass `bridge.Size` as the terminal size of the request.
8. Give the control the focus before `bridge.Focus()`.

Ctrl with a letter belongs to the shell. The app's shortcuts use Ctrl+Shift, Ctrl+Alt with a digit, Ctrl+Tab and F11
(`TerminalShortcuts`). Ctrl+C copies only when something is selected.

## Stored vaults

The app keeps its vaults in two SQLite files with the same tables. The items in them are encrypted. The
number of the format is `SyncCache.SchemaVersion`, stored in the file as `user_version`.

| File | What | When its format is not the current one |
| --- | --- | --- |
| `local.sqlite` | The vaults of someone without an account | Never rebuilt or deleted. It is their only copy: no server has another |
| `sync.sqlite` | The copy of an account's vaults, and the changes not sent yet | Rebuilt from the server only when nothing waits in it. Else it stays, and the app says so |

**From the first release on, any change of this format needs a migration** that opens every released version, for both files, with a
test that starts from a file of each of them. Raising the number without one locks people out of their only copy. The same goes for
what the values contain and for the keys that seal them. Before the first release there is nothing to migrate from.

A change of the format also means that an older version of the app cannot open the file any more. It leaves the file alone and says so.

The local store is deleted in two cases only: the server has every item of it ("Sign in to sync", checked with
`GetArrivalAsync`), or the user chooses to start over.

## Moving the vaults of a PC into an account

"Sign in to sync" (`LocalVaultMove`) follows the same rules as the Mac app:

- The account's version of an item is never replaced, unless this move wrote it. Another version under the same id stays, and the one
  of this PC goes next to it with a new id. A known host that was changed or removed in the account is not added again.
- Nothing is saved into a vault that was not pulled, except one made in this run.
- Before the first write of each pass into a shared vault, the server is asked whose it is and who sees it. If someone else has access, or
  owns it, the person chooses.
- `move.json` says how far it got: ids and versions, never the content of an item.

**Known limit:** an item that was refused and that the person discards under *Needs attention* comes back with "Try again", because its
original is still on this PC. After the copy of the account on this PC was lost before the refusal was noted, it comes back by itself.
Nothing is lost.

## Running the live tests

They are skipped unless `COPERA_SSH_LIVE` names the folder given to the start script. Every key and account is made for the run.

```bash
windows/tests/servers/start.sh /tmp/ssh-live python3   # a python with asyncssh
COPERA_SSH_LIVE=/tmp/ssh-live dotnet test windows/tests/CoperaSSH.Ssh.Tests
COPERA_SSH_LIVE=/tmp/ssh-live dotnet test windows/tests/CoperaSSH.Sftp.Tests
windows/tests/servers/stop.sh /tmp/ssh-live
```

Without a Python the tests start the servers they need themselves, except SFTP on a second kind of server and on servers that lie.

On Windows, `start-sshd.ps1 <folder>` starts a second sshd on 127.0.0.1:8122 and does not touch the system's one. It runs
with the rights of an ordinary user, as an administrator's session ignores that a file may not be deleted. The SFTP tests and
`ConnectLiveTests` run there as they are. Of `SessionLiveTests`, those that type into a Unix shell do not.

`COPERA_SSH_BROWSER`, the path of Chrome or Edge, adds the tests of the reconnect in the real terminal page.

## Measured

On one Mac and one virtual machine, the SFTP numbers with the prototype. Orders of magnitude, not promises.

| What | Mac | Windows |
| --- | --- | --- |
| SFTP over loopback | 350 to 395 MB/s | 226 to 263 MB/s |
| SFTP with 50 ms round trip | 35 MB/s up, 104 MB/s down | not measured |
| Terminal, 50 MB of output, final page and bridge | not measured | 10 MB/s, longest pause of the window 31 ms |

## Not proven

- **Device key in a TPM.** The virtual machine has none. With software keys, both the raw secret and the HMAC form of the key
  derivation gave the expected result; a TPM may allow only one of them.
- **Firewall question** during sign-in through the loopback address, on a PC with default settings.
- **Emoji** with skin tone or joined from several (👩‍💻) take the wrong width in xterm.js with its Unicode 11 table.
- **A key pressed within about 60 ms after clicking into the terminal** was lost once in the prototype.
- The page inside the real app window: focus, high DPI, several tabs, and real keys with other keyboard layouts and input methods.
- Full Unix shells were tested from the Mac only, not from Windows. Uploads onto existing files were not tested against a Linux server.
- Servers other than OpenSSH and asyncssh. No jump hosts, port forwarding, agent, certificates or FIDO keys: not offered.
