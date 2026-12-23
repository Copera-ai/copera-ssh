using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Ssh.Tests;

/// <summary>
/// The sign-in part of an SSH server (RFC 4252 to 4254) with the users of <c>test_servers.py</c>, for machines without Python,
/// Windows above all. Its shell says one line and ignores the rest. One key exchange per connection, and only what the tests need:
/// not a server to learn from.
/// </summary>
internal sealed class ScriptedServer : IDisposable
{
    private readonly TcpListener _listener;
    private readonly bool _legacy;
    private readonly ECDsa _hostKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    private readonly RSA _legacyHostKey = RSA.Create(2048);

    /// <summary>Each password as it came in, with its method.</summary>
    internal System.Collections.Concurrent.ConcurrentQueue<string> Passwords { get; } = new();

    internal int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

    /// <param name="port">On the loopback address; 0 for a free one.</param>
    /// <param name="legacy">Only SHA-1 key exchange and signatures, and CBC.</param>
    internal ScriptedServer(int port, bool legacy = false)
    {
        _legacy = legacy;
        _listener = new TcpListener(IPAddress.Loopback, port);
        _listener.Start();
        _ = Task.Run(AcceptAsync);
    }

    public void Dispose()
    {
        _listener.Dispose();
        _hostKey.Dispose();
        _legacyHostKey.Dispose();
    }

    private async Task AcceptAsync()
    {
        while (true)
        {
            TcpClient client;
            try
            {
                client = await _listener.AcceptTcpClientAsync();
            }
            catch (Exception exception) when (exception is SocketException or ObjectDisposedException or InvalidOperationException)
            {
                return;
            }

            _ = Task.Run(async () =>
            {
                using (client)
                {
                    try
                    {
                        await new Connection(client.GetStream(), this).RunAsync();
                    }
                    catch (Exception exception) when (exception is IOException or SocketException or ObjectDisposedException or CryptographicException)
                    {
                        // The client left, which many tests do on purpose.
                    }
                }
            });
        }
    }

    private sealed class Connection(NetworkStream stream, ScriptedServer server)
    {
        private const int BlockSize = 16;
        private const string Version = "SSH-2.0-Scripted";

        /// <summary>Group 14 of RFC 3526.</summary>
        private static readonly BigInteger Prime = new(Convert.FromHexString(
            "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD"
            + "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
            + "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F"
            + "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
            + "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510"
            + "15728E5A8AACAA68FFFFFFFFFFFFFFFF"), isUnsigned: true, isBigEndian: true);

        private uint _sent;
        private uint _received;
        private Cipher? _outgoing;
        private Cipher? _incoming;

        private HashAlgorithmName Hash => server._legacy ? HashAlgorithmName.SHA1 : HashAlgorithmName.SHA256;

        internal async Task RunAsync()
        {
            await stream.WriteAsync(Encoding.ASCII.GetBytes(Version + "\r\n"));
            await ExchangeKeysAsync(await ReadLineAsync());
            await SignInAsync();
            await ServeAsync();
        }

        private async Task ExchangeKeysAsync(string clientVersion)
        {
            var (kex, key, cipher, mac) = server._legacy
                ? ("diffie-hellman-group14-sha1", "ssh-rsa", "aes128-cbc", "hmac-sha1")
                : ("diffie-hellman-group14-sha256", "ecdsa-sha2-nistp256", "aes128-ctr", "hmac-sha2-256");
            var offer = new Writer().Byte(20).Raw(RandomNumberGenerator.GetBytes(16))
                .Text(kex).Text(key).Text(cipher).Text(cipher).Text(mac).Text(mac)
                .Text("none").Text("none").Text("").Text("").Byte(0).Number(0).ToArray();
            await SendAsync(offer);
            var clientOffer = await ReceiveAsync(20);
            var e = new Reader(await ReceiveAsync(30)).Integer();

            var secret = new BigInteger(RandomNumberGenerator.GetBytes(32), isUnsigned: true);
            var f = BigInteger.ModPow(2, secret, Prime);
            var shared = new Writer().Integer(BigInteger.ModPow(e, secret, Prime)).ToArray();
            var hostKey = HostKeyBlob();
            var hash = Digest(new Writer().Text(clientVersion).Text(Version).Blob(clientOffer).Blob(offer).Blob(hostKey)
                .Integer(e).Integer(f).Raw(shared).ToArray());
            await SendAsync(new Writer().Byte(31).Blob(hostKey).Integer(f).Blob(Sign(hash)).ToArray());
            await SendAsync([21]);
            _outgoing = new Cipher(Derive('B'), Derive('D'), Derive('F'), server._legacy, encrypt: true);
            await ReceiveAsync(21);
            _incoming = new Cipher(Derive('A'), Derive('C'), Derive('E'), server._legacy, encrypt: false);

            byte[] Derive(char letter) => Digest([.. shared, .. hash, (byte)letter, .. hash]);
        }

        private async Task SignInAsync()
        {
            await ReceiveAsync(5);
            await SendAsync(new Writer().Byte(6).Text("ssh-userauth").ToArray());
            while (true)
            {
                var request = new Reader(await ReceiveAsync(50));
                var (user, _, method) = (request.Text(), request.Text(), request.Text());
                switch (user)
                {
                    case "flood":
                        for (var count = 0; count < 20_000; count++)
                        {
                            await SendAsync(new Writer().Byte(53).Text(new string('x', 200)).Text("").ToArray());
                        }

                        break;
                    case "hangup" or "hangup-kbd" when method == "none":
                        // Long enough for the client to ask its user.
                        _ = Task.Delay(1500).ContinueWith(_ => stream.Dispose(), TaskScheduler.Default);
                        break;
                    default:
                        break;
                }

                var accepted = (user, method) switch
                {
                    ("none", "none") => true,
                    ("both", "password") => request.Byte() == 0 && Refuse("password " + request.Text()),
                    ("both", "keyboard-interactive") => Refuse("interactive " + (await AskAsync(("Password: ", false)))[0]),
                    ("pw" or "multi", "password") => request.Byte() == 0 && request.Text() == Live.LiveServers.Password,
                    ("hangup-kbd", "keyboard-interactive") => await AskAsync(("Password: ", false)) is [],
                    ("kbd", "keyboard-interactive") =>
                        await AskAsync(("Password: ", false), ("Verification code: ", true)) is [Live.LiveServers.Password, Live.LiveServers.Code],
                    ("kbd2", "keyboard-interactive") => await AskAsync(("Password: ", false)) is [Live.LiveServers.Password]
                        && await AskAsync(("Verification code: ", false)) is [Live.LiveServers.Code],
                    _ => false,
                };
                if (accepted)
                {
                    await SendAsync([52]);
                    return;
                }

                var methods = user switch
                {
                    "pw" or "flood" or "hangup" => "password",
                    "multi" => "password,publickey",
                    "both" => "keyboard-interactive,password",
                    _ => "keyboard-interactive",
                };
                await SendAsync(new Writer().Byte(51).Text(methods).Byte(0).ToArray());
            }
        }

        private bool Refuse(string password)
        {
            server.Passwords.Enqueue(password);
            return false;
        }

        private async Task<string[]> AskAsync(params (string Text, bool Echo)[] prompts)
        {
            var question = new Writer().Byte(60).Text("Login").Text("").Text("").Number((uint)prompts.Length);
            foreach (var (text, echo) in prompts)
            {
                question.Text(text).Byte(echo ? (byte)1 : (byte)0);
            }

            await SendAsync(question.ToArray());
            var response = new Reader(await ReceiveAsync(61));
            return [.. Enumerable.Range(0, (int)response.Number()).Select(_ => response.Text())];
        }

        private async Task ServeAsync()
        {
            uint channel = 0;
            while (true)
            {
                var message = await ReceiveAsync();
                var reader = new Reader(message.AsMemory(1));
                switch (message[0])
                {
                    case 1: // disconnect
                        return;
                    case 80: // a global request, such as a keepalive
                        reader.Text();
                        if (reader.Byte() != 0)
                        {
                            await SendAsync([82]);
                        }

                        break;
                    case 90: // open a channel
                        reader.Text();
                        channel = reader.Number();
                        await SendAsync(new Writer().Byte(91).Number(channel).Number(0).Number(1 << 20).Number(1 << 15).ToArray());
                        break;
                    case 98: // a request in it
                        reader.Number();
                        var type = reader.Text();
                        if (reader.Byte() != 0)
                        {
                            await SendAsync(new Writer().Byte(99).Number(channel).ToArray());
                        }

                        if (type == "shell")
                        {
                            await SendAsync(new Writer().Byte(94).Number(channel).Text("ready\r\n").ToArray());
                        }

                        break;
                    case 97: // close it
                        await SendAsync(new Writer().Byte(97).Number(channel).ToArray());
                        break;
                    default:
                        break;
                }
            }
        }

        private byte[] HostKeyBlob()
        {
            if (server._legacy)
            {
                var rsa = server._legacyHostKey.ExportParameters(false);
                return new Writer().Text("ssh-rsa").Integer(Unsigned(rsa.Exponent!)).Integer(Unsigned(rsa.Modulus!)).ToArray();
            }

            var point = server._hostKey.ExportParameters(false).Q;
            return new Writer().Text("ecdsa-sha2-nistp256").Text("nistp256").Blob([4, .. point.X!, .. point.Y!]).ToArray();
        }

        private byte[] Sign(byte[] hash)
        {
            if (server._legacy)
            {
                return new Writer().Text("ssh-rsa")
                    .Blob(server._legacyHostKey.SignData(hash, HashAlgorithmName.SHA1, RSASignaturePadding.Pkcs1)).ToArray();
            }

            var signature = server._hostKey.SignData(hash, HashAlgorithmName.SHA256);
            return new Writer().Text("ecdsa-sha2-nistp256")
                .Blob(new Writer().Integer(Unsigned(signature[..32])).Integer(Unsigned(signature[32..])).ToArray()).ToArray();
        }

        private byte[] Digest(byte[] data) => CryptographicOperations.HashData(Hash, data);

        private async Task<string> ReadLineAsync()
        {
            List<byte> line = [];
            var one = new byte[1];
            while (one[0] != '\n')
            {
                await stream.ReadExactlyAsync(one);
                line.Add(one[0]);
            }

            return Encoding.ASCII.GetString([.. line]).TrimEnd('\r', '\n');
        }

        private async Task SendAsync(byte[] payload)
        {
            var padding = BlockSize - ((payload.Length + 5) % BlockSize);
            padding += padding < 4 ? BlockSize : 0;
            var packet = new Writer().Number((uint)(payload.Length + padding + 1)).Byte((byte)padding).Raw(payload)
                .Raw(new byte[padding]).ToArray();
            await stream.WriteAsync(_outgoing is null ? packet : [.. _outgoing.Transform(packet), .. _outgoing.Mac(_sent, packet)]);
            _sent++;
        }

        private async Task<byte[]> ReceiveAsync(byte expected)
        {
            while (true)
            {
                var message = await ReceiveAsync();
                if (message[0] == expected)
                {
                    return message[0] is 20 ? message : message[1..];
                }

                if (message[0] is not (2 or 3 or 4 or 7))
                {
                    throw new IOException($"Message {message[0]} instead of {expected}");
                }
            }
        }

        private async Task<byte[]> ReceiveAsync()
        {
            var first = await ReadBlocksAsync(_incoming is null ? 8 : BlockSize);
            var length = BinaryPrimitives.ReadInt32BigEndian(first);
            if (length is < 1 or > 1 << 18)
            {
                throw new IOException("Bad packet length");
            }

            byte[] packet = [.. first, .. await ReadBlocksAsync(length + 4 - first.Length)];
            if (_incoming is not null)
            {
                var expected = _incoming.Mac(_received, packet);
                var mac = new byte[expected.Length];
                await stream.ReadExactlyAsync(mac);
                if (!mac.SequenceEqual(expected))
                {
                    throw new IOException("Bad MAC");
                }
            }

            _received++;
            return packet[5..^packet[4]];
        }

        private async Task<byte[]> ReadBlocksAsync(int count)
        {
            var data = new byte[count];
            await stream.ReadExactlyAsync(data);
            return _incoming?.Transform(data) ?? data;
        }

        private static BigInteger Unsigned(byte[] bigEndian) => new(bigEndian, isUnsigned: true, isBigEndian: true);
    }

    /// <summary>One direction: AES-128 in counter or, for the legacy server, CBC mode, and the MAC of the plain packet.</summary>
    private sealed class Cipher(byte[] iv, byte[] key, byte[] macKey, bool legacy, bool encrypt)
    {
        private readonly byte[] _state = iv[..16];

        internal byte[] Transform(byte[] data)
        {
            using var aes = Aes.Create();
            aes.Key = key[..16];
            if (legacy)
            {
                var result = encrypt ? aes.EncryptCbc(data, _state, PaddingMode.None) : aes.DecryptCbc(data, _state, PaddingMode.None);
                (encrypt ? result : data).AsSpan()[^Math.Min(16, data.Length)..].CopyTo(_state);
                return result;
            }

            var output = new byte[data.Length];
            for (var start = 0; start < data.Length; start += 16)
            {
                var mask = aes.EncryptEcb(_state, PaddingMode.None);
                for (var index = 0; index < 16; index++)
                {
                    output[start + index] = (byte)(data[start + index] ^ mask[index]);
                }

                for (var index = 15; index >= 0 && ++_state[index] == 0; index--)
                {
                }
            }

            return output;
        }

        internal byte[] Mac(uint sequence, byte[] packet)
        {
            byte[] data = [.. new Writer().Number(sequence).ToArray(), .. packet];
            return CryptographicOperations.HmacData(legacy ? HashAlgorithmName.SHA1 : HashAlgorithmName.SHA256, macKey, data);
        }
    }

    private sealed class Writer
    {
        private readonly List<byte> _data = [];

        internal byte[] ToArray() => [.. _data];

        internal Writer Raw(byte[] data)
        {
            _data.AddRange(data);
            return this;
        }

        internal Writer Byte(byte value) => Raw([value]);

        internal Writer Number(uint value)
        {
            var data = new byte[4];
            BinaryPrimitives.WriteUInt32BigEndian(data, value);
            return Raw(data);
        }

        internal Writer Blob(byte[] data) => Number((uint)data.Length).Raw(data);

        internal Writer Text(string text) => Blob(Encoding.UTF8.GetBytes(text));

        internal Writer Integer(BigInteger value) => Blob(value.ToByteArray(isBigEndian: true));
    }

    private sealed class Reader(ReadOnlyMemory<byte> data)
    {
        private int _position;

        internal byte Byte() => Take(1)[0];

        internal uint Number() => BinaryPrimitives.ReadUInt32BigEndian(Take(4));

        internal string Text() => Encoding.UTF8.GetString(Take((int)Number()));

        internal BigInteger Integer() => new(Take((int)Number()), isBigEndian: true);

        private ReadOnlySpan<byte> Take(int count)
        {
            if (count < 0 || count > data.Length - _position)
            {
                throw new IOException("The message is too short");
            }

            _position += count;
            return data.Span.Slice(_position - count, count);
        }
    }
}
