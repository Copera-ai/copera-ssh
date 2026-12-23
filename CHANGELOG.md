# Changelog

What changed for the people who use the apps. From 0.2.1 on, the Mac and the Windows app always come out together with the same
number, also when only one of them changed. A section named only by a number is for the Mac, and the release script takes its text
from here, so keep each point on one line.

## 0.2.1

This version makes sync and file transfers more reliable and more secure. We recommend it to everyone, especially if you share vaults.

**Sync and shared vaults**

- Changes that cannot be synced, for example because you lost access to a vault, are kept on this Mac. You can send, copy or discard them.
- Changes the server refuses show the reason, and you can try again, copy or discard them.
- Items this Mac cannot read are listed, and you can restore or delete them.
- A change that conflicts with someone else's newer edit no longer overwrites it. It waits for your choice.
- Moving items to another vault deletes the originals only after the other vault has accepted all of them.
- An edit made during a sync, or just before the connection drops, is no longer lost or applied twice.
- One vault or item with a problem no longer stops the others from syncing.
- Switching vaults, or a save that fails, no longer replaces newer content on screen.
- If a change of the recovery key could not be confirmed, the app says which key works.
- Members' security keys are checked more strictly. A key that changed must be verified, and you can forget a security key.
- "Sign in to sync" deletes the vaults on this Mac only after your account has received every item, and tells you which ones did not arrive.
- Items you were moving to another vault when you updated from 0.2.0 stay in the old vault until the new one has them.
- Vaults that are still only on this Mac are offered with "Move them here" when you are signed in.
- Vaults on this Mac move only into a vault that is yours and not shared. If that changed meanwhile, or another account began the move, the app asks first.
- Moving the vaults on this Mac into your account never replaces an item that the account has in another version. Yours is added next to it as "(from this Mac)". For known hosts, the account's version stays.
- Items with unusual field names from another app open and keep every field.
- Verifying a member continues after a lost connection instead of starting over.
- A verification counts as complete only if you compared the code yourself. "Start over" works after a failed verification.
- Items that cannot be read are kept when a vault gets a new key.
- Changes that were waiting or refused in 0.2.0 are kept by the update, and you can send them.

**File transfers**

- Copying a file onto itself no longer empties it.
- Two transfers to the same place no longer mix their contents. The second one gets another name.
- Files in `/sys` on Linux servers can be downloaded.
- Replacing a folder with a file is a separate question that names the folder. "Do the same for the rest" never covers it.
- Stopping an overwrite, or losing the connection during one, keeps the old file in most cases. When it cannot, the question says so first.
- A download that ends early now fails instead of looking complete.
- Items that cannot be copied are counted as skipped.
- Deleting a folder on a Windows server no longer deletes the contents of folders that a junction inside it leads to. Version 0.2.0 has this problem.
- Junctions on Windows servers are treated as links: they are not copied, and nothing is written through them. Where a server does not tell them apart from folders, copies still follow them.
- Copying a folder no longer crashes when two file names differ only in how an accent is written.
- Two files whose names differ only in upper and lower case both arrive on the Mac. The second one gets a number, and the transfer lists what it renamed.
- Stricter handling of file names and links.

**Account and keys**

- Signing in with another account asks first when the previous account has unsynced changes.
- Stricter handling of account requests, sign-out and switching accounts.
- Private keys saved with a byte order mark (UTF-8 or UTF-16) can be imported.
- Key files that would take an extreme amount of work to unlock are refused instead of freezing the app.
- Devices that run the Windows app appear as Windows in Settings › Account.
- A port outside 1 to 65535 counts as not set.

## Windows 0.2.1

- The Windows app now has the same version number as the Mac app.
- Closing the app no longer leaves an error in the Windows event log. Nothing was lost: everything was already saved at that point.

## Windows 0.1.0

The first version of Copera SSH for Windows 11.

- Hosts and nested groups with inherited settings, tags and search.
- Sessions in tabs with a full terminal, the same themes as on the Mac, and reconnect with one key.
- SSH keys: import, paste or generate Ed25519, ECDSA and RSA keys, with or without a passphrase. PuTTY keys can be imported.
- SFTP in two panes, between your PC and a server or between two servers, with a transfer queue.
- Sign in with Copera to sync end-to-end encrypted vaults with your other devices and share them, or work without an account.
- Installs without administrator rights and updates itself.

Not available yet: jump hosts, port forwarding and the use of your own SSH agent.
