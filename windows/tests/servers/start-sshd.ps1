# usage: powershell -File start-sshd.ps1 <work dir>. A second, private sshd on 127.0.0.1:8122 with temporary keys. Never touches C:\ProgramData\ssh or ~\.ssh.
param([Parameter(Mandatory)][string]$Dir, [int]$Port = 8122)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force "$Dir\remote" | Out-Null
$bin = 'C:\Windows\System32\OpenSSH'
function Gen($name, $type, $bits, $pass) {
  if (Test-Path "$Dir\$name") { return }
  $extra = @(); if ($bits) { $extra = @('-b', $bits) }
  # Start-Process keeps an empty passphrase; PowerShell 5.1 drops empty native arguments.
  $a = "-q -C test -t $type $($extra -join ' ') -N `"$pass`" -f `"$Dir\$name`""
  $p = Start-Process "$bin\ssh-keygen.exe" $a -Wait -PassThru -NoNewWindow; if ($p.ExitCode) { throw "ssh-keygen $name" }
}
Gen host ed25519 $null ''; Gen ed25519 ed25519 $null ''; Gen rsa rsa 3072 ''; Gen ecdsa256 ecdsa 256 ''; Gen ecdsa384 ecdsa 384 ''; Gen ecdsa521 ecdsa 521 ''
Gen ed25519_enc ed25519 $null 'test pass'; Gen rsa_enc rsa 3072 'test pass'
Get-Content "$Dir\*.pub" | Set-Content -Encoding ascii "$Dir\authorized_keys"
& "$bin\ssh-keygen.exe" -lf "$Dir\host.pub" | Set-Content -Encoding ascii "$Dir\host.fingerprint"
$f = $Dir -replace '\\', '/'
# Known since OpenSSH 9.8. Asking sshd -t does not work: with its output redirected it never ends.
$version = (Get-Item "$bin\sshd.exe").VersionInfo
$penalties = if ([version]"$($version.FileMajorPart).$($version.FileMinorPart)" -ge [version]'9.8') { 'PerSourcePenalties no' }
@"
Port $Port
ListenAddress 127.0.0.1
HostKey $f/host
AuthorizedKeysFile $f/authorized_keys
PidFile $f/sshd.pid
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
Subsystem sftp sftp-server.exe
$penalties
LogLevel VERBOSE
"@ | Set-Content -Encoding ascii "$Dir\sshd_config"
foreach ($k in 'host') { icacls "$Dir\$k" /inheritance:r /grant "${env:USERNAME}:F" /grant 'SYSTEM:F' | Out-Null }
& "$bin\sshd.exe" -t -f "$Dir\sshd_config"; if ($LASTEXITCODE) { throw 'bad config' }
# With the rights of an ordinary user: an administrator's session ignores that something may not be deleted.
runas /trustlevel:0x20000 "$bin\sshd.exe -D -f $Dir\sshd_config -E $Dir\sshd.log" | Out-Null
foreach ($i in 1..20) {
  Start-Sleep -Milliseconds 500
  $p = Get-CimInstance Win32_Process -Filter "Name='sshd.exe'" | Where-Object { $_.CommandLine -like "* -D -f $Dir\sshd_config *" } | Select-Object -First 1
  if ($p) { break }
}
if (-not $p) { throw 'sshd did not start' }
Set-Content "$Dir\sshd.main.pid" $p.ProcessId
"sshd pid $($p.ProcessId)"
