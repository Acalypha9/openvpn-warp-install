# openvpn-warp-install

OpenVPN installer for Ubuntu, Debian, AlmaLinux/Rocky/CentOS, and Fedora based on fork of [Nyr](https://github.com/Nyr/openvpn-install) works with two main additions:

- Auto mode
- Cloudflare WARP

It keeps the original goal: set up and manage your own OpenVPN server in minutes and generate `.ovpn` profiles for your devices.


## What is this?

This script is meant to be run on your own server (VPS / dedicated / home server). Once installed, you can generate client configuration files (`.ovpn`) and connect from any OpenVPN client.

Each client can route its internet traffic through the server, fully encrypted.

```mermaid
graph LR
    D[Devices] -->|Encrypted| S
    S[OpenVPN Server] -->|Blocked| I[Internet]
    S -->|Encrypted| W[Cloudflare WARP]
    W --> I
```

## Why OpenVPN + WARP?

Often, many websites block IP addresses associated with certain providers, especially cloud servers, VPS providers, or specific dedicated server ranges. Some websites also block VPN or proxy traffic.

To regain access, the server can route outbound traffic through Cloudflare’s VPN service (WARP), allowing requests to exit from Cloudflare’s network and helping bypass provider-based blocks.

This approach can be useful when access is denied due to IP reputation, automated anti-bot rules, or ASN-based filtering commonly applied to data center networks. However, it is not guaranteed, and some websites may also block Cloudflare/WARP.

## Features
### OpenVPN
same as the original works from [Nyr](https://github.com/Nyr/openvpn-install)

### Auto mode
- **Auto install**: prefill variables (protocol/port/dns/profile name)
- **Batch profiles**: generate multiple profiles in one run using `MAX_PROFILE`
- **Auto remove**: uninstall OpenVPN and remove all profiles in directories

### Cloudflare WARP
- Installs WARP if missing (`warp-cli`)
- Attempts to reduce SSH lockout risk by:
    - Detecting your SSH_IP from `SSH_CONNECTION`
    - Adding it to WARP tunnel allow rules (`warp-cli tunnel ip add <SSH_IP>`)
- Adds a NAT rule so VPN clients (`10.8.0.0/24`) can route via the WARP interface (`CloudflareWARP`)

> [!WARNING]
>  WARP modifies routing behavior. If you do this over SSH, you may no longer be able to connect to the server over SSH.
> Split tunneling is necessary to keep SSH access. But don’t worry, split tunneling settings have been set in the script.

## Compatibility

This fork supports these Linux distributions:

| Distro                        | Support |
|-------------------------------|-------|
| Ubuntu >= 22.04               | ✅     |
| Debian >= 11                  | ✅     |
| AlmaLinux / Rocky / CentOS >= 9 | ⍰      |
| Fedora                        | ⍰      |

Notes:
- ⍰: Never been tested
- Requires **systemd**
- Must be run as **root**

## Usage

### Download & run

```bash
curl -O https://raw.githubusercontent.com/Acalypha9/openvpn-warp-install/main/openvpn-warp-install.sh
chmod +x openvpn-warp-install.sh
sudo ./openvpn-warp-install.sh
```

After install, the first client profile is generated in the same directory as the script: `./<PROFILE_NAME>.ovpn`. Download it to your device using `scp` for example.

## Auto mode

Auto mode is controlled by variables at the top of the script:

```bash
# Auto mode set 'y' to enable
AUTO_INSTALL=""
AUTO_REMOVE=""
WARP=""

# Connection settings (used only if AUTO_INSTALL is enabled)
PROTOCOL=""          # 1=UDP, 2=TCP
PORT=""              # 1-65535
DNS=""               # 1-8 (see menu)
PROFILE_NAME=""      # client profile name
MAX_PROFILE=""       # positive integer; leave blank for 1 profile

# Optional: both must be set to print scp 
USERNAME=""          # ssh username
SSH_KEY_NAME=""      # private key file (e.g., .pem)
```

### Example: auto install + WARP + 5 profiles

```bash
# SSH client IP 216.239.38.120
AUTO_INSTALL="y"
WARP="y"
AUTO_REMOVE=""

PROTOCOL="1"
PORT="1194"
DNS="1"
PROFILE_NAME="client"
MAX_PROFILE="5"

USERNAME="ubuntu"
SSH_KEY_NAME="my-vps-key.pem"
```
> [!WARNING]
> If you enable WARP, the script uses `SSH_CONNECTION` to detect your SSH client IP.
Some systems strip this variable under `sudo`.

To preserve it:

```bash
echo 'Defaults env_keep += "SSH_CONNECTION"' | sudo tee -a /etc/sudoers >/dev/null
```

Then run:
```bash
sudo ./openvpn-warp-install.sh
```

**Output profiles:**
- `./client1.ovpn ... ./client5.ovpn`
- `scp -i "my-vps-key.pem" ubuntu@216.239.38.120:/home/ubuntu/*.ovpn .`

## Fetching profiles with SCP

If you set both `USERNAME` and `SSH_KEY_NAME`, the script prints an `scp` command at the end.

Examples:

```bash
# Single profile
scp -i "<SSH_KEY_NAME>" <USERNAME>@<SSH_IP>:/path/to/script/<PROFILE_NAME>.ovpn .

# Batch profiles
scp -i "<SSH_KEY_NAME>" <USERNAME>@<SSH_IP>:/path/to/script/*.ovpn .
```

## Notes

- The script disconnects WARP briefly to update tunnel rules and NAT, then reconnects WARP at the end.
- The OpenVPN client subnet is `10.8.0.0/24`.
- Route via WARP is done by NAT MASQUERADE out the `CloudflareWARP` interface.

## Credits & License

Thanks to the [Nyr and all contributors](https://github.com/Nyr/openvpn-install) (MIT).

The project is under the [MIT Licence](https://github.com/Acalypha9/openvpn-warp-install)