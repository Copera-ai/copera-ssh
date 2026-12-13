# dev-sshd

Disposable OpenSSH servers for the transport spikes and live integration tests.
Local only (127.0.0.1), dev-only credentials, no private keys in the image or repo.

```sh
docker compose -f deploy/compose.dev.yml up -d --build sshd sshd-legacy
```

| Service       | Port             | Offers                                                                                   |
| ------------- | ---------------- | ---------------------------------------------------------------------------------------- |
| `sshd`        | `127.0.0.1:2222` | Debian trixie OpenSSH, defaults (ed25519/ECDSA/RSA host keys)                            |
| `sshd-legacy` | `127.0.0.1:2223` | only `ssh-rsa` host key/pubkey, `diffie-hellman-group14-sha1`, `aes128-cbc`, `hmac-sha1` |

| User  | Auth                                                                                                                                                                                  |
| ----- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pw`  | password `termio-dev-pw`                                                                                                                                                              |
| `key` | publickey only; push public keys: `docker exec -i termio-dev-sshd-1 authorize key < keys.pub`                                                                                         |
| `kbd` | keyboard-interactive: `Password:` (`termio-dev-pw`), then `Verification code:` (TOTP, secret `JBSWY3DPEHPK3PXP`; `docker exec termio-dev-sshd-1 oathtool --totp -b JBSWY3DPEHPK3PXP`) |

`rotate-hostkeys` (inside the container) replaces the host keys to simulate a changed host.
Run it only on a throwaway instance (`docker run --rm -d -p 127.0.0.1:2224:22 termio-dev-sshd:local`)
so other tests keep their known hosts.
