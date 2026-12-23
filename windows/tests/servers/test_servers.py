"""SSH servers for the live tests (asyncssh). Loopback only, generated host keys, fictitious users.
  8022 modern   8023 legacy algorithms only   8024 accepts TCP and stays silent
  8025 proxy to --target; the file <dir>/freeze stops all forwarding   8026 proxy with 25 ms each way
  8027 modern server with a different host key
  8028 its SFTP ends every file after 500,000 bytes   8029 its SFTP lists files without their type
  8030 its SFTP drops what is written after 500,000 bytes and says nothing
  8031 its SFTP shows <dir>/says as /, where every file says 4096 bytes and holds fewer, as Linux does in /sys
  8032 its SFTP is an old one for Windows: links to folders look like folders, and what is named locked* may not be removed
  8033 its SFTP lists every name twice
"""
import asyncio, os, stat, sys
import asyncssh

DIR, TARGET = sys.argv[1], int(sys.argv[2])
PW, CODE = "test-password", "246810"

class Server(asyncssh.SSHServer):
    def begin_auth(self, user): self.user = user; return True
    def password_auth_supported(self): return self.user in ("pw", "multi")
    def validate_password(self, user, password): return password == PW
    def public_key_auth_supported(self): return self.user in ("key", "multi")
    def validate_public_key(self, user, key):
        with open(DIR + "/authorized_keys") as f:
            return key.export_public_key().split()[1].decode() in f.read()
    def kbdint_auth_supported(self): return self.user in ("kbd", "kbd2")
    def get_kbdint_challenge(self, user, lang, sub):
        self.step = 0
        if user == "kbd": return ("Login", "Two fields", "", [("Password: ", False), ("Verification code: ", True)])
        return ("Login", "Round one", "", [("Password: ", False)])
    def validate_kbdint_response(self, user, responses):
        if user == "kbd": return responses == [PW, CODE]
        if self.step == 0:
            self.step = 1
            return ("Login", "Round two", "", [("Verification code: ", False)]) if responses == [PW] else False
        return responses == [CODE]

class EarlyEnd(asyncssh.SFTPServer):
    def read(self, file, offset, size):
        return super().read(file, offset, min(size, 500000 - offset)) if offset < 500000 else b""

class SilentlyFull(asyncssh.SFTPServer):
    def write(self, file, offset, data):
        super().write(file, offset, data[:max(0, 500000 - offset)])
        return len(data)

class NoTypes(asyncssh.SFTPServer):
    async def scandir(self, path):
        async for entry in super().scandir(path):
            entry.attrs, entry.longname = asyncssh.SFTPAttrs(size=entry.attrs.size), b""
            yield entry

class SaysMore(asyncssh.SFTPServer):
    def __init__(self, chan): super().__init__(chan, chroot=(DIR + "/says").encode())
    def says(self, attrs):
        attrs = asyncssh.SFTPAttrs.from_local(attrs)
        if stat.S_ISREG(attrs.permissions): attrs.size = 4096
        return attrs
    def stat(self, path): return self.says(super().stat(path))
    def lstat(self, path): return self.says(super().lstat(path))
    def fstat(self, file): return self.says(super().fstat(file))

class OldWindows(asyncssh.SFTPServer):
    def realpath(self, path): return path
    def readlink(self, path): raise asyncssh.SFTPFailure("Failure")
    def lstat(self, path): return super().stat(path)
    async def scandir(self, path):
        async for entry in super().scandir(path):
            if entry.filename not in (b".", b".."):
                entry.attrs = asyncssh.SFTPAttrs.from_local(os.stat(os.path.join(path, entry.filename)))
            yield entry
    def rmdir(self, path):
        if os.path.basename(path).startswith(b"locked"): raise asyncssh.SFTPPermissionDenied("Permission denied")
        if os.path.islink(path): os.unlink(path)
        elif os.listdir(path): raise asyncssh.SFTPFailure("Failure")
        else: os.rmdir(path)

class Twice(asyncssh.SFTPServer):
    async def scandir(self, path):
        async for entry in super().scandir(path):
            yield entry
            yield entry

async def shell(process):
    process.stdout.write("ready %s\r\n" % (process.term_type,))
    try:
        async for line in process.stdin:
            line = line.strip()
            if line.startswith("exit"): process.exit(int(line.split()[1])); return
            process.stdout.write("got:" + line + "\r\n")
    except (asyncssh.BreakReceived, asyncssh.TerminalSizeChanged): pass

async def pump(r, w, delay):
    queue = asyncio.Queue(2000)
    async def reader():
        while True:
            data = await r.read(65536)
            await queue.put((asyncio.get_running_loop().time() + delay, data))
            if not data: return
    task = asyncio.create_task(reader())
    try:
        while True:
            due, data = await queue.get()
            wait = due - asyncio.get_running_loop().time()
            if wait > 0: await asyncio.sleep(wait)
            while delay == 0 and os.path.exists(DIR + "/freeze"): await asyncio.sleep(0.05)
            if not data: break
            w.write(data); await w.drain()
    except ConnectionError: pass
    finally:
        task.cancel(); w.close()

def proxy(delay):
    async def handle(r, w):
        r2, w2 = await asyncio.open_connection("127.0.0.1", TARGET, limit=2**20)
        await asyncio.gather(pump(r, w2, delay), pump(r2, w, delay))
    return handle

async def main():
    for folder in ("sys", "home"):
        os.makedirs(DIR + "/says/" + folder, exist_ok=True)
        with open(DIR + "/says/" + folder + "/value", "w") as f: f.write("1500\n")
    keys = [asyncssh.generate_private_key("ssh-ed25519"), asyncssh.generate_private_key("ecdsa-sha2-nistp256")]
    common = dict(server_factory=Server, process_factory=shell, sftp_factory=True, line_editor=False)
    await asyncssh.listen("127.0.0.1", 8022, server_host_keys=keys, **common)
    await asyncssh.listen("127.0.0.1", 8027, server_host_keys=[asyncssh.generate_private_key("ssh-ed25519")], **common)
    for port, sftp in ((8028, EarlyEnd), (8029, NoTypes), (8030, SilentlyFull), (8031, SaysMore), (8033, Twice)):
        await asyncssh.listen("127.0.0.1", port, server_host_keys=keys, **{**common, "sftp_factory": sftp})
    await asyncssh.listen("127.0.0.1", 8032, server_host_keys=keys, server_version="OpenSSH_for_Windows_8.1",
        **{**common, "sftp_factory": OldWindows})
    await asyncssh.listen("127.0.0.1", 8023, server_host_keys=[asyncssh.generate_private_key("ssh-rsa")],
        kex_algs=["diffie-hellman-group14-sha1"], encryption_algs=["aes128-cbc"], mac_algs=["hmac-sha1"],
        signature_algs=["ssh-rsa"], **common)
    async def silent(r, w): await asyncio.sleep(3600)
    await asyncio.start_server(silent, "127.0.0.1", 8024)
    await asyncio.start_server(proxy(0), "127.0.0.1", 8025)
    await asyncio.start_server(proxy(0.025), "127.0.0.1", 8026, limit=2**20)
    print("ready", flush=True)
    await asyncio.sleep(1e9)
asyncio.run(main())
