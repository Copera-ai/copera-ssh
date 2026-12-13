# Disposable OpenSSH test server for the transport spikes and integration tests.
# Local development only: bound to 127.0.0.1, fixed dev-only credentials, no real keys.
#
#   pw   password auth only
#   key  publickey only (public keys pushed at run time with `authorize`)
#   kbd  keyboard-interactive only: PAM password, then a TOTP "Verification code"
#
# The same image runs a second sshd config (sshd_config.legacy) that only offers
# ssh-rsa / diffie-hellman-group14-sha1 / aes128-cbc for the legacy-server spike.
FROM debian:trixie-slim

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      openssh-server libpam-google-authenticator oathtool procps coreutils \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /run/sshd /etc/ssh/authorized_keys

ARG TEST_PASSWORD=termio-dev-pw
# Dev-only TOTP secret (base32) for the kbd user. Not a real credential.
ARG TOTP_SECRET=JBSWY3DPEHPK3PXP

RUN useradd -m -s /bin/bash pw  && echo "pw:${TEST_PASSWORD}"  | chpasswd \
 && useradd -m -s /bin/bash key && passwd -d key >/dev/null && usermod -p '*' key \
 && useradd -m -s /bin/bash kbd && echo "kbd:${TEST_PASSWORD}" | chpasswd \
 && printf '%s\n" TOTP_AUTH\n" WINDOW_SIZE 17\n' "${TOTP_SECRET}" > /home/kbd/.google_authenticator \
 && chown kbd:kbd /home/kbd/.google_authenticator && chmod 400 /home/kbd/.google_authenticator \
 && dd if=/dev/urandom of=/home/key/blob.bin bs=1M count=8 status=none && chown key:key /home/key/blob.bin

COPY sshd_config sshd_config.legacy /etc/ssh/
COPY pam-sshd /etc/pam.d/sshd
COPY authorize rotate-hostkeys entrypoint /usr/local/bin/
RUN chmod 755 /usr/local/bin/authorize /usr/local/bin/rotate-hostkeys /usr/local/bin/entrypoint \
 && rm -f /etc/ssh/ssh_host_* && ssh-keygen -A >/dev/null \
 && ssh-keygen -q -t rsa -b 3072 -N '' -f /etc/ssh/legacy_host_rsa_key

EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrypoint"]
CMD ["/etc/ssh/sshd_config"]
