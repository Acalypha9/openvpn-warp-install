#!/bin/bash
#
# Copyright (c) 2013 Nyr.
# Copyright (c) 2026 Acalypha9.
# Released under the MIT License.

# Auto mode
AUTO_INSTALL=""
AUTO_REMOVE=""
WARP=""

# Connection settings
PROTOCOL=""
PORT=""
DNS=""
PROFILE_NAME=""
MAX_PROFILE=""

# Optional
USERNAME=""
SSH_KEY_NAME=""

err() { echo "ERROR: $*" >&2; exit 1; }

# Auto mode validation
if [[ "$AUTO_INSTALL" == "y" ]]; then
  [[ "$PROTOCOL" =~ ^[12]$ ]] \
    || err "PROTOCOL must be 1 (UDP) or 2 (TCP)"

  [[ "$PORT" =~ ^[0-9]+$ && "$PORT" -ge 1 && "$PORT" -le 65535 ]] \
    || err "PORT must be between 1 and 65535"

  [[ "$DNS" =~ ^[1-8]$ ]] \
    || err "DNS must be 1–8"

  [[ -n "$PROFILE_NAME" ]] \
    || err "PROFILE_NAME cannot be empty"

  if [[ -n "$MAX_PROFILE" ]]; then
    [[ "$MAX_PROFILE" =~ ^[1-9][0-9]*$ ]] \
    || err "MAX_PROFILE must be blank or a positive integer"
  fi

  MAX_PROFILE="${MAX_PROFILE:-1}"
fi

if [[ -n "$USERNAME" || -n "$SSH_KEY_NAME" ]]; then
  [[ -n "$USERNAME" && -n "$SSH_KEY_NAME" ]] \
    || err "Set both USERNAME and SSH_KEY_NAME"
fi

if command -v warp-cli >/dev/null 2>&1; then
  echo "Disconnecting Cloudflare WARP..."
  warp-cli --accept-tos disconnect
fi

# Discard stdin (needed when running from a one-liner which includes a newline)
read -N 999999 -t 0.001

# Detect OS
# $os_version variables aren't always in use, but are kept here for convenience
if grep -qs "ubuntu" /etc/os-release; then
  os="ubuntu"
  os_version=$(grep 'VERSION_ID' /etc/os-release | cut -d '"' -f 2 | tr -d '.')
  group_name="nogroup"
elif [[ -e /etc/debian_version ]]; then
  os="debian"
  os_version=$(grep -oE '[0-9]+' /etc/debian_version | head -1)
  group_name="nogroup"
elif [[ -e /etc/almalinux-release || -e /etc/rocky-release || -e /etc/centos-release ]]; then
  os="centos"
  os_version=$(grep -shoE '[0-9]+' /etc/almalinux-release /etc/rocky-release /etc/centos-release | head -1)
  group_name="nobody"
elif [[ -e /etc/fedora-release ]]; then
  os="fedora"
  os_version=$(grep -oE '[0-9]+' /etc/fedora-release | head -1)
  group_name="nobody"
else
  echo "This installer seems to be running on an unsupported distribution.
Supported distros are Ubuntu, Debian, AlmaLinux, Rocky Linux, CentOS and Fedora."
  exit
fi

if [[ "$os" == "ubuntu" && "$os_version" -lt 2204 ]]; then
  echo "Ubuntu 22.04 or higher is required to use this installer.
This version of Ubuntu is too old and unsupported."
  exit
fi

if [[ "$os" == "debian" ]]; then
  if grep -q '/sid' /etc/debian_version; then
    echo "Debian Testing and Debian Unstable are unsupported by this installer."
    exit
  fi
  if [[ "$os_version" -lt 11 ]]; then
    echo "Debian 11 or higher is required to use this installer.
This version of Debian is too old and unsupported."
    exit
  fi
fi

if [[ "$os" == "centos" && "$os_version" -lt 9 ]]; then
  os_name=$(sed 's/ release.*//' /etc/almalinux-release /etc/rocky-release /etc/centos-release 2>/dev/null | head -1)
  echo "$os_name 9 or higher is required to use this installer.
This version of $os_name is too old and unsupported."
  exit
fi

# Detect environments where $PATH does not include the sbin directories
if ! grep -q sbin <<< "$PATH"; then
  echo '$PATH does not include sbin. Try using "su -" instead of "su".'
  exit
fi

if [[ "$EUID" -ne 0 ]]; then
  echo "This installer needs to be run with superuser privileges."
  exit
fi

if [[ ! -e /dev/net/tun ]] || ! (exec 7<>/dev/net/tun) 2>/dev/null; then
  echo "The system does not have the TUN device available.
TUN needs to be enabled before running this installer."
  exit
fi

# Cloudflare WARP bootstrap
if [[ "$WARP" =~ ^[yY]$ ]]; then
  set -e

  # Detect SSH client IP
  SSH_IP=$(echo "$SSH_CONNECTION" | awk '{print $1}')

  if [[ -z "$SSH_IP" ]]; then
    echo "ERROR: Unable to detect SSH IP. Aborting to avoid lockout."
    exit 1
  fi
  echo "Detected SSH IP: $SSH_IP"

  # Install WARP if missing
  if ! command -v warp-cli >/dev/null 2>&1; then
    echo "Cloudflare WARP not found. Installing..."

    set +e

    case "$os" in
      ubuntu|debian)
        # Ensure prerequisites (lsb_release is used by Cloudflare’s repo instructions)
        apt-get update
        apt-get install -y --no-install-recommends ca-certificates curl gnupg lsb-release

        # Add Cloudflare GPG key
        curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg \
          | gpg --yes --dearmor --output /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg

        # Add repo using distro codename (jammy/noble/bookworm/etc.)
        codename="$(lsb_release -cs 2>/dev/null)"
        if [[ -z "$codename" && -r /etc/os-release ]]; then
          # Fallback if lsb_release is unavailable for some reason
          . /etc/os-release
          codename="${VERSION_CODENAME:-$UBUNTU_CODENAME}"
        fi

        echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ ${codename} main" \
          | tee /etc/apt/sources.list.d/cloudflare-client.list >/dev/null

        apt-get update
        systemctl mask warp-taskbar.service
        apt-get install -y cloudflare-warp

        # Try to ensure the service is up (non-fatal if service name differs)
        systemctl enable --now warp-svc.service 2>/dev/null
        ;;

      centos|fedora)
        # Cloudflare provides RPM repo instructions via a .repo file
        rpm -e 'gpg-pubkey(4fa1c3ba-61abda35)' 2>/dev/null
        rpm --import https://pkg.cloudflareclient.com/pubkey.gpg

        # Add repo
        curl -fsSl https://pkg.cloudflareclient.com/cloudflare-warp-ascii.repo \
          | tee /etc/yum.repos.d/cloudflare-warp.repo >/dev/null

        # Install using available package manager
        if command -v dnf >/dev/null 2>&1; then
          dnf -y makecache
          dnf -y install cloudflare-warp
        else
          yum -y makecache
          yum -y install cloudflare-warp
        fi

        systemctl enable --now warp-svc.service 2>/dev/null
        ;;

      *)
        echo "Cloudflare WARP install: unsupported OS '$os'. Skipping."
        ;;
    esac

    install_rc=$?
    set -e

    if [[ $install_rc -ne 0 ]] || ! command -v warp-cli >/dev/null 2>&1; then
      echo "WARNING: Cloudflare WARP install failed (or warp-cli not found)."
      exit 1
    else
      warp-cli --accept-tos registration new
      warp-cli --accept-tos tunnel ip add "$SSH_IP"
    fi

  else
    echo "Cloudflare WARP already installed."
  fi
  set +e

  # MASQUERADE OpenVPN subnet out through WARP
  RULE=(-s 10.8.0.0/24 -o CloudflareWARP -j MASQUERADE)

  while iptables -t nat -C POSTROUTING "${RULE[@]}" 2>/dev/null; do
    iptables -t nat -D POSTROUTING "${RULE[@]}"
  done

  iptables -t nat -I POSTROUTING 1 "${RULE[@]}"

  echo "Cloudflare WARP bootstrap completed."
  set +e
fi

# Store the absolute path of the directory where the script is located
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -e /etc/openvpn/server/server.conf ]]; then
  # Detect some Debian minimal setups where neither wget nor curl are installed
  if ! hash wget 2>/dev/null && ! hash curl 2>/dev/null; then
    echo "Wget is required to use this installer."
    read -n1 -r -p "Press any key to install Wget and continue..."
    apt-get update
    apt-get install -y wget
  fi

  clear
  if [[ "$AUTO_INSTALL" =~ ^[yY]$ ]]; then
    echo "AUTO INSTALL enabled"
  fi

  echo "Welcome to this OpenVPN road warrior installer!"

  # If system has a single IPv4, it is selected automatically. Else, ask the user
  if [[ $(ip -4 addr | grep inet | grep -vEc '127(\.[0-9]{1,3}){3}') -eq 1 ]]; then
    ip=$(ip -4 addr | grep inet | grep -vE '127(\.[0-9]{1,3}){3}' | cut -d '/' -f 1 | grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}')
  else
    number_of_ip=$(ip -4 addr | grep inet | grep -vEc '127(\.[0-9]{1,3}){3}')
    echo
    echo "Which IPv4 address should be used?"
    ip -4 addr | grep inet | grep -vE '127(\.[0-9]{1,3}){3}' | cut -d '/' -f 1 | grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' | nl -s ') '
    read -p "IPv4 address [1]: " ip_number
    until [[ -z "$ip_number" || ( "$ip_number" =~ ^[0-9]+$ && "$ip_number" -le "$number_of_ip" ) ]]; do
      echo "$ip_number: invalid selection."
      read -p "IPv4 address [1]: " ip_number
    done
    [[ -z "$ip_number" ]] && ip_number="1"
    ip=$(ip -4 addr | grep inet | grep -vE '127(\.[0-9]{1,3}){3}' | cut -d '/' -f 1 | grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' | sed -n "${ip_number}p")
  fi

  # If $ip is a private IP address, the server must be behind NAT
  if echo "$ip" | grep -qE '^(10\.|172\.1[6789]\.|172\.2[0-9]\.|172\.3[01]\.|192\.168)'; then
    echo
    echo "This server is behind NAT. What is the public IPv4 address or hostname?"

    # Get public IP and sanitize with grep
    get_public_ip=$(grep -m 1 -oE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' <<< "$(
      wget -T 10 -t 1 -4qO- "http://ip1.dynupdate.no-ip.com/" 2>/dev/null \
        || curl -m 10 -4Ls "http://ip1.dynupdate.no-ip.com/" 2>/dev/null
    )")

    if [[ "$AUTO_INSTALL" == "y" ]]; then
      public_ip="$get_public_ip"
      if [[ -z "$public_ip" ]]; then
        echo "Could not determine public IPv4 address automatically."
        exit 1
      fi
      echo "Public IPv4 address / hostname: $public_ip"
    else
      read -p "Public IPv4 address / hostname [$get_public_ip]: " public_ip
      until [[ -n "$get_public_ip" || -n "$public_ip" ]]; do
        echo "Invalid input."
        read -p "Public IPv4 address / hostname: " public_ip
      done
      [[ -z "$public_ip" ]] && public_ip="$get_public_ip"
    fi
  fi

  # If system has a single IPv6, it is selected automatically
  if [[ $(ip -6 addr | grep -c 'inet6 [23]') -eq 1 ]]; then
    ip6=$(ip -6 addr | grep 'inet6 [23]' | cut -d '/' -f 1 | grep -oE '([0-9a-fA-F]{0,4}:){1,7}[0-9a-fA-F]{0,4}')
  fi

  # If system has multiple IPv6, ask the user to select one
  if [[ $(ip -6 addr | grep -c 'inet6 [23]') -gt 1 ]]; then
    number_of_ip6=$(ip -6 addr | grep -c 'inet6 [23]')
    echo
    echo "Which IPv6 address should be used?"
    ip -6 addr | grep 'inet6 [23]' | cut -d '/' -f 1 | grep -oE '([0-9a-fA-F]{0,4}:){1,7}[0-9a-fA-F]{0,4}' | nl -s ') '
    read -p "IPv6 address [1]: " ip6_number
    until [[ -z "$ip6_number" || ( "$ip6_number" =~ ^[0-9]+$ && "$ip6_number" -le "$number_of_ip6" ) ]]; do
      echo "$ip6_number: invalid selection."
      read -p "IPv6 address [1]: " ip6_number
    done
    [[ -z "$ip6_number" ]] && ip6_number="1"
    ip6=$(ip -6 addr | grep 'inet6 [23]' | cut -d '/' -f 1 | grep -oE '([0-9a-fA-F]{0,4}:){1,7}[0-9a-fA-F]{0,4}' | sed -n "${ip6_number}p")
  fi

  echo
  echo "Which protocol should OpenVPN use?"
  echo "   1) UDP (recommended)"
  echo "   2) TCP"

  if [[ "$AUTO_INSTALL" == "y" ]]; then
    protocol="$PROTOCOL"
    echo "Protocol:" $protocol
  else
    read -p "Protocol [1]: " protocol
  fi

  until [[ -z "$protocol" || "$protocol" =~ ^[12]$ ]]; do
    echo "$protocol: invalid selection."
    read -p "Protocol [1]: " protocol
  done

  case "$protocol" in
    1|"") protocol=udp ;;
    2)    protocol=tcp ;;
  esac

  echo
  echo "What port should OpenVPN listen on?"

  if [[ "$AUTO_INSTALL" == "y" ]]; then
    port="$PORT"
    echo "Port:" $port
  else
    read -p "Port [1194]: " port
  fi

  until [[ -z "$port" || ( "$port" =~ ^[0-9]+$ && "$port" -le 65535 ) ]]; do
    echo "$port: invalid port."
    read -p "Port [1194]: " port
  done
  [[ -z "$port" ]] && port="1194"

  echo
  echo "Select a DNS server for the clients:"
  echo "   1) Default system resolvers"
  echo "   2) Google"
  echo "   3) 1.1.1.1"
  echo "   4) OpenDNS"
  echo "   5) Quad9"
  echo "   6) Gcore"
  echo "   7) AdGuard"
  echo "   8) Specify custom resolvers"

  if [[ "$AUTO_INSTALL" == "y" ]]; then
    dns="$DNS"
    echo "DNS server:" $dns
  else
    read -p "DNS server [1]: " dns
  fi

  until [[ -z "$dns" || "$dns" =~ ^[1-8]$ ]]; do
    echo "$dns: invalid selection."
    read -p "DNS server [1]: " dns
  done

  # If the user selected custom resolvers, handle that here
  if [[ "$dns" == "8" ]]; then
    echo
    until [[ -n "$custom_dns" ]]; do
      echo "Enter DNS servers (one or more IPv4 addresses, separated by commas or spaces):"
      read -p "DNS servers: " dns_input
      dns_input=$(echo "$dns_input" | tr ',' ' ')

      for dns_ip in $dns_input; do
        if [[ "$dns_ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
          if [[ -z "$custom_dns" ]]; then
            custom_dns="$dns_ip"
          else
            custom_dns="$custom_dns $dns_ip"
          fi
        fi
      done

      if [[ -z "$custom_dns" ]]; then
        echo "Invalid input."
      fi
    done
  fi

  echo
  echo "Enter a name for the first client:"

  if [[ "$AUTO_INSTALL" == "y" ]]; then
    unsanitized_client="$PROFILE_NAME"
    echo "Name:" $unsanitized_client
  else
    read -p "Name [client]: " unsanitized_client
  fi

  # Allow a limited set of characters to avoid conflicts
  client=$(sed 's/[^0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_-]/_/g' <<< "$unsanitized_client")
  [[ -z "$client" ]] && client="client"

  echo
  echo "OpenVPN installation is ready to begin."

  # Install a firewall if firewalld or iptables are not already available
  if ! systemctl is-active --quiet firewalld.service && ! hash iptables 2>/dev/null; then
    if [[ "$os" == "centos" || "$os" == "fedora" ]]; then
      firewall="firewalld"
      echo "firewalld, which is required to manage routing tables, will also be installed."
    elif [[ "$os" == "debian" || "$os" == "ubuntu" ]]; then
      firewall="iptables"
    fi
  fi

  if [[ "$AUTO_INSTALL" != "y" ]]; then
    read -n1 -r -p "Press any key to continue..."
  fi

  # If running inside a container, disable LimitNPROC to prevent conflicts
  if systemd-detect-virt -cq; then
    mkdir /etc/systemd/system/openvpn-server@server.service.d/ 2>/dev/null
    echo "[Service]
LimitNPROC=infinity" > /etc/systemd/system/openvpn-server@server.service.d/disable-limitnproc.conf
  fi

  if [[ "$os" == "debian" || "$os" == "ubuntu" ]]; then
    apt-get update
    apt-get install -y --no-install-recommends openvpn openssl ca-certificates $firewall
  elif [[ "$os" == "centos" ]]; then
    dnf install -y epel-release
    dnf install -y openvpn openssl ca-certificates tar $firewall
  else
    dnf install -y openvpn openssl ca-certificates tar $firewall
  fi

  # If firewalld was just installed, enable it
  if [[ "$firewall" == "firewalld" ]]; then
    systemctl enable --now firewalld.service
  fi

  # Get easy-rsa
  easy_rsa_url="https://github.com/OpenVPN/easy-rsa/releases/download/v3.2.5/EasyRSA-3.2.5.tgz"
  mkdir -p /etc/openvpn/server/easy-rsa/
  { wget -qO- "$easy_rsa_url" 2>/dev/null || curl -sL "$easy_rsa_url"; } \
    | tar xz -C /etc/openvpn/server/easy-rsa/ --strip-components 1
  chown -R root:root /etc/openvpn/server/easy-rsa/
  cd /etc/openvpn/server/easy-rsa/

  # Create the PKI, set up the CA and create TLS key
  ./easyrsa --batch init-pki
  ./easyrsa --batch build-ca nopass
  ./easyrsa gen-tls-crypt-key

  # Create the DH parameters file using the predefined ffdhe2048 group
  cat > /etc/openvpn/server/dh.pem <<'EOF'
-----BEGIN DH PARAMETERS-----
MIIBCAKCAQEA//////////+t+FRYortKmq/cViAnPTzx2LnFg84tNpWp4TZBFGQz
+8yTnc4kmz75fS/jY2MMddj2gbICrsRhetPfHtXV/WVhJDP1H18GbtCFY2VVPe0a
87VXE15/V8k1mE8McODmi3fipona8+/och3xWKE2rec1MKzKT0g6eXq8CrGCsyT7
YdEIqUuyyOP7uWrat2DX9GgdT0Kj3jlN9K5W7edjcrsZCwenyO4KbXCeAvzhzffi
7MA0BM0oNC9hkXL+nOmFg/+OTxIy7vKBg8P+OxtMb61zO7X8vC7CIAXFjvGDfRaD
ssbzSibBsu/6iGtCOGEoXJf//////////wIBAg==
-----END DH PARAMETERS-----
EOF

  # Make easy-rsa aware of our external DH file (prevents a warning)
  ln -s /etc/openvpn/server/dh.pem pki/dh.pem

  # Create certificates and CRL
  ./easyrsa --batch --days=3650 build-server-full server nopass
  if [[ "$AUTO_INSTALL" == "y" && "$MAX_PROFILE" -ge 2 ]]; then
    for ((i=1; i<=MAX_PROFILE; i++)); do
      ./easyrsa --batch --days=3650 build-client-full "${client}${i}" nopass
    done
  else
    ./easyrsa --batch --days=3650 build-client-full "$client" nopass
  fi
  ./easyrsa --batch --days=3650 gen-crl

  # Move the stuff we need
  cp pki/ca.crt pki/private/ca.key pki/issued/server.crt pki/private/server.key pki/crl.pem /etc/openvpn/server
  cp pki/private/easyrsa-tls.key /etc/openvpn/server/tc.key

  # CRL is read with each client connection, while OpenVPN is dropped to nobody
  chown nobody:"$group_name" /etc/openvpn/server/crl.pem

  # Without +x in the directory, OpenVPN can't run a stat() on the CRL file
  chmod o+x /etc/openvpn/server/

  # Generate server.conf
  cat > /etc/openvpn/server/server.conf <<EOF
local $ip
port $port
proto $protocol
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
auth SHA512
tls-crypt tc.key
topology subnet
server 10.8.0.0 255.255.255.0
EOF

  # IPv6
  if [[ -z "$ip6" ]]; then
    echo 'push "redirect-gateway def1 bypass-dhcp"' >> /etc/openvpn/server/server.conf
  else
    echo 'server-ipv6 fddd:1194:1194:1194::/64' >> /etc/openvpn/server/server.conf
    echo 'push "redirect-gateway def1 ipv6 bypass-dhcp"' >> /etc/openvpn/server/server.conf
  fi
  echo 'ifconfig-pool-persist ipp.txt' >> /etc/openvpn/server/server.conf

  # DNS
  case "$dns" in
    1|"")
      # Locate the proper resolv.conf (needed for systems running systemd-resolved)
      if grep '^nameserver' "/etc/resolv.conf" | grep -qv '127.0.0.53'; then
        resolv_conf="/etc/resolv.conf"
      else
        resolv_conf="/run/systemd/resolve/resolv.conf"
      fi

      grep -v '^#\|^;' "$resolv_conf" \
        | grep '^nameserver' \
        | grep -v '127.0.0.53' \
        | grep -oE '[0-9]{1,3}(\.[0-9]{1,3}){3}' \
        | while read -r line; do
            echo "push \"dhcp-option DNS $line\"" >> /etc/openvpn/server/server.conf
          done
      ;;
    2)
      echo 'push "dhcp-option DNS 8.8.8.8"' >> /etc/openvpn/server/server.conf
      echo 'push "dhcp-option DNS 8.8.4.4"' >> /etc/openvpn/server/server.conf
      ;;
    3)
      echo 'push "dhcp-option DNS 1.1.1.1"' >> /etc/openvpn/server/server.conf
      echo 'push "dhcp-option DNS 1.0.0.1"' >> /etc/openvpn/server/server.conf
      ;;
    4)
      echo 'push "dhcp-option DNS 208.67.222.222"' >> /etc/openvpn/server/server.conf
      echo 'push "dhcp-option DNS 208.67.220.220"' >> /etc/openvpn/server/server.conf
      ;;
    5)
      echo 'push "dhcp-option DNS 9.9.9.9"' >> /etc/openvpn/server/server.conf
      echo 'push "dhcp-option DNS 149.112.112.112"' >> /etc/openvpn/server/server.conf
      ;;
    6)
      echo 'push "dhcp-option DNS 95.85.95.85"' >> /etc/openvpn/server/server.conf
      echo 'push "dhcp-option DNS 2.56.220.2"' >> /etc/openvpn/server/server.conf
      ;;
    7)
      echo 'push "dhcp-option DNS 94.140.14.14"' >> /etc/openvpn/server/server.conf
      echo 'push "dhcp-option DNS 94.140.15.15"' >> /etc/openvpn/server/server.conf
      ;;
    8)
      for dns_ip in $custom_dns; do
        echo "push \"dhcp-option DNS $dns_ip\"" >> /etc/openvpn/server/server.conf
      done
      ;;
  esac

  echo 'push "block-outside-dns"' >> /etc/openvpn/server/server.conf

  cat >> /etc/openvpn/server/server.conf <<EOF
keepalive 10 120
user nobody
group $group_name
persist-key
persist-tun
verb 3
crl-verify crl.pem
EOF

  if [[ "$protocol" == "udp" ]]; then
    echo "explicit-exit-notify" >> /etc/openvpn/server/server.conf
  fi

  # Enable net.ipv4.ip_forward for the system
  echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-openvpn-forward.conf
  echo 1 > /proc/sys/net/ipv4/ip_forward

  if [[ -n "$ip6" ]]; then
    echo "net.ipv6.conf.all.forwarding=1" >> /etc/sysctl.d/99-openvpn-forward.conf
    echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
  fi

  if systemctl is-active --quiet firewalld.service; then
    firewall-cmd --add-port="$port"/"$protocol"
    firewall-cmd --zone=trusted --add-source=10.8.0.0/24
    firewall-cmd --permanent --add-port="$port"/"$protocol"
    firewall-cmd --permanent --zone=trusted --add-source=10.8.0.0/24

    firewall-cmd --direct --add-rule ipv4 nat POSTROUTING 0 -s 10.8.0.0/24 ! -d 10.8.0.0/24 -j SNAT --to "$ip"
    firewall-cmd --permanent --direct --add-rule ipv4 nat POSTROUTING 0 -s 10.8.0.0/24 ! -d 10.8.0.0/24 -j SNAT --to "$ip"

    if [[ -n "$ip6" ]]; then
      firewall-cmd --zone=trusted --add-source=fddd:1194:1194:1194::/64
      firewall-cmd --permanent --zone=trusted --add-source=fddd:1194:1194:1194::/64
      firewall-cmd --direct --add-rule ipv6 nat POSTROUTING 0 -s fddd:1194:1194:1194::/64 ! -d fddd:1194:1194:1194::/64 -j SNAT --to "$ip6"
      firewall-cmd --permanent --direct --add-rule ipv6 nat POSTROUTING 0 -s fddd:1194:1194:1194::/64 ! -d fddd:1194:1194:1194::/64 -j SNAT --to "$ip6"
    fi
  else
    # Create a service to set up persistent iptables rules
    iptables_path=$(command -v iptables)
    ip6tables_path=$(command -v ip6tables)

    # Use iptables-legacy in OVZ with nft backend when available
    if [[ $(systemd-detect-virt) == "openvz" ]] \
      && readlink -f "$(command -v iptables)" | grep -q "nft" \
      && hash iptables-legacy 2>/dev/null; then
      iptables_path=$(command -v iptables-legacy)
      ip6tables_path=$(command -v ip6tables-legacy)
    fi

    cat > /etc/systemd/system/openvpn-iptables.service <<EOF
[Unit]
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$iptables_path -w 5 -t nat -A POSTROUTING -s 10.8.0.0/24 ! -d 10.8.0.0/24 -j SNAT --to $ip
ExecStart=$iptables_path -w 5 -I INPUT -p $protocol --dport $port -j ACCEPT
ExecStart=$iptables_path -w 5 -I FORWARD -s 10.8.0.0/24 -j ACCEPT
ExecStart=$iptables_path -w 5 -I FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
ExecStop=$iptables_path -w 5 -t nat -D POSTROUTING -s 10.8.0.0/24 ! -d 10.8.0.0/24 -j SNAT --to $ip
ExecStop=$iptables_path -w 5 -D INPUT -p $protocol --dport $port -j ACCEPT
ExecStop=$iptables_path -w 5 -D FORWARD -s 10.8.0.0/24 -j ACCEPT
ExecStop=$iptables_path -w 5 -D FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
EOF

    if [[ -n "$ip6" ]]; then
      cat >> /etc/systemd/system/openvpn-iptables.service <<EOF
ExecStart=$ip6tables_path -w 5 -t nat -A POSTROUTING -s fddd:1194:1194:1194::/64 ! -d fddd:1194:1194:1194::/64 -j SNAT --to $ip6
ExecStart=$ip6tables_path -w 5 -I FORWARD -s fddd:1194:1194:1194::/64 -j ACCEPT
ExecStart=$ip6tables_path -w 5 -I FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
ExecStop=$ip6tables_path -w 5 -t nat -D POSTROUTING -s fddd:1194:1194:1194::/64 ! -d fddd:1194:1194:1194::/64 -j SNAT --to $ip6
ExecStop=$ip6tables_path -w 5 -D FORWARD -s fddd:1194:1194:1194::/64 -j ACCEPT
ExecStop=$ip6tables_path -w 5 -D FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT
EOF
    fi

    cat >> /etc/systemd/system/openvpn-iptables.service <<EOF
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

    systemctl enable --now openvpn-iptables.service
  fi

  # If SELinux is enabled and a custom port was selected, we need this
  if sestatus 2>/dev/null | grep "Current mode" | grep -q "enforcing" && [[ "$port" != 1194 ]]; then
    if ! hash semanage 2>/dev/null; then
      dnf install -y policycoreutils-python-utils
    fi
    semanage port -a -t openvpn_port_t -p "$protocol" "$port"
  fi

  # If the server is behind NAT, use the correct IP address
  [[ -n "$public_ip" ]] && ip="$public_ip"

  # client-common.txt is created as a template to add further users later
  cat > /etc/openvpn/server/client-common.txt <<EOF
client
dev tun
proto $protocol
remote $ip $port
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
auth SHA512
ignore-unknown-option block-outside-dns
verb 3
EOF

  # Enable and start the OpenVPN service
  systemctl enable --now openvpn-server@server.service

  # Build the $client.ovpn file, stripping comments from easy-rsa in the process
  if [[ "$AUTO_INSTALL" == "y" && "$MAX_PROFILE" -ge 2 ]]; then
    for ((i=1; i<=MAX_PROFILE; i++)); do
    client_name="${client}${i}"
    grep -vh '^#' \
      /etc/openvpn/server/client-common.txt \
      /etc/openvpn/server/easy-rsa/pki/inline/private/"${client_name}".inline \
      > "$script_dir/${client_name}.ovpn"
    done
  else
    grep -vh '^#' \
      /etc/openvpn/server/client-common.txt \
      /etc/openvpn/server/easy-rsa/pki/inline/private/"$client".inline \
      > "$script_dir/$client.ovpn"
  fi

  echo
  echo "Finished!"
  echo
  if [[ "$AUTO_INSTALL" == "y" && "$MAX_PROFILE" -ge 2 ]]; then
    echo "Generated $MAX_PROFILE client configurations in: $script_dir"
    for ((i=1; i<=MAX_PROFILE; i++)); do
      echo " - $script_dir/${client}${i}.ovpn"
    done
  else
    echo "The client configuration is available in: $script_dir/$client.ovpn"
  fi

  if [[ "$AUTO_REMOVE" =~ ^[yY]$ ]]; then
    :
  else
    echo "New clients can be added by running this script again."
  fi

  if [[ "$WARP" =~ ^[yY]$ ]]; then
    echo "Connecting Cloudflare WARP..."
    warp-cli --accept-tos connect
  fi

  if [[ -n "$USERNAME" && -n "$SSH_KEY_NAME" ]]; then
      if [[ "$AUTO_INSTALL" == "y" && "$MAX_PROFILE" -ge 2 ]]; then
        echo "Run these to fetch your OpenVPN profiles: scp -i \"$SSH_KEY_NAME\" ${USERNAME}@${public_ip:-$ip}:$script_dir/*.ovpn ."
      else
        echo "Run this to fetch your OpenVPN profile: scp -i \"$SSH_KEY_NAME\" ${USERNAME}@${public_ip:-$ip}:$script_dir/$client.ovpn ."
      fi
  fi

else
  clear
  echo "OpenVPN is already installed."

  # Auto remove
  if [[ "$AUTO_REMOVE" =~ ^[yY]$ ]]; then
    echo "AUTO REMOVE enabled"
    remove=y
    option=3
  else
    echo
    echo "Select an option:"
    echo "   1) Add a new client"
    echo "   2) Revoke an existing client"
    echo "   3) Remove OpenVPN"
    echo "   4) Exit"
    read -p "Option: " option
  fi

  until [[ "$option" =~ ^[1-4]$ ]]; do
    echo "$option: invalid selection."
    read -p "Option: " option
  done

  case "$option" in
    1)
      echo
      echo "Provide a name for the client:"
      read -p "Name: " unsanitized_client
      client=$(sed 's/[^0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_-]/_/g' <<< "$unsanitized_client")
      while [[ -z "$client" || -e /etc/openvpn/server/easy-rsa/pki/issued/"$client".crt ]]; do
        echo "$client: invalid name."
        read -p "Name: " unsanitized_client
        client=$(sed 's/[^0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_-]/_/g' <<< "$unsanitized_client")
      done

      cd /etc/openvpn/server/easy-rsa/
      ./easyrsa --batch --days=3650 build-client-full "$client" nopass

      grep -vh '^#' \
        /etc/openvpn/server/client-common.txt \
        /etc/openvpn/server/easy-rsa/pki/inline/private/"$client".inline \
        > "$script_dir/$client.ovpn"

      echo
      echo "$client added. Configuration available in: $script_dir/$client.ovpn"
      exit
      ;;

    2)
      number_of_clients=$(tail -n +2 /etc/openvpn/server/easy-rsa/pki/index.txt | grep -c "^V")
      if [[ "$number_of_clients" == 0 ]]; then
        echo
        echo "There are no existing clients!"
        exit
      fi

      echo
      echo "Select the client to revoke:"
      tail -n +2 /etc/openvpn/server/easy-rsa/pki/index.txt | grep "^V" | cut -d '=' -f 2 | nl -s ') '
      read -p "Client: " client_number
      until [[ "$client_number" =~ ^[0-9]+$ && "$client_number" -le "$number_of_clients" ]]; do
        echo "$client_number: invalid selection."
        read -p "Client: " client_number
      done

      client=$(tail -n +2 /etc/openvpn/server/easy-rsa/pki/index.txt | grep "^V" | cut -d '=' -f 2 | sed -n "${client_number}p")
      echo
      read -p "Confirm $client revocation? [y/N]: " revoke
      until [[ "$revoke" =~ ^[yYnN]*$ ]]; do
        echo "$revoke: invalid selection."
        read -p "Confirm $client revocation? [y/N]: " revoke
      done

      if [[ "$revoke" =~ ^[yY]$ ]]; then
        cd /etc/openvpn/server/easy-rsa/
        ./easyrsa --batch revoke "$client"
        ./easyrsa --batch --days=3650 gen-crl

        rm -f /etc/openvpn/server/crl.pem
        rm -f /etc/openvpn/server/easy-rsa/pki/reqs/"$client".req
        rm -f /etc/openvpn/server/easy-rsa/pki/private/"$client".key

        cp /etc/openvpn/server/easy-rsa/pki/crl.pem /etc/openvpn/server/crl.pem
        chown nobody:"$group_name" /etc/openvpn/server/crl.pem

        echo
        echo "$client revoked!"
      else
        echo
        echo "$client revocation aborted!"
      fi
      exit
      ;;

    3)
      if [[ "$remove" =~ ^[yY]$ ]]; then
        :
      else
        echo
        read -p "Confirm OpenVPN removal? [y/N]: " remove
      fi

      until [[ "$remove" =~ ^[yYnN]*$ ]]; do
        echo "$remove: invalid selection."
        read -p "Confirm OpenVPN removal? [y/N]: " remove
      done

      if [[ "$remove" =~ ^[yY]$ ]]; then
        clients_to_remove=$(tail -n +2 /etc/openvpn/server/easy-rsa/pki/index.txt 2>/dev/null \
          | awk -F= '/^V/ {print $2}')

        while iptables -t nat -C POSTROUTING "${RULE[@]}" 2>/dev/null; do
          iptables -t nat -D POSTROUTING "${RULE[@]}"
        done

        port=$(grep '^port ' /etc/openvpn/server/server.conf | cut -d " " -f 2)
        protocol=$(grep '^proto ' /etc/openvpn/server/server.conf | cut -d " " -f 2)

        if systemctl is-active --quiet firewalld.service; then
          ip=$(firewall-cmd --direct --get-rules ipv4 nat POSTROUTING \
            | grep '\-s 10.8.0.0/24 '"'"'!'"'"' -d 10.8.0.0/24' \
            | grep -oE '[^ ]+$')

          firewall-cmd --remove-port="$port"/"$protocol"
          firewall-cmd --zone=trusted --remove-source=10.8.0.0/24
          firewall-cmd --permanent --remove-port="$port"/"$protocol"
          firewall-cmd --permanent --zone=trusted --remove-source=10.8.0.0/24

          firewall-cmd --direct --remove-rule ipv4 nat POSTROUTING 0 -s 10.8.0.0/24 ! -d 10.8.0.0/24 -j SNAT --to "$ip"
          firewall-cmd --permanent --direct --remove-rule ipv4 nat POSTROUTING 0 -s 10.8.0.0/24 ! -d 10.8.0.0/24 -j SNAT --to "$ip"

          if grep -qs "server-ipv6" /etc/openvpn/server/server.conf; then
            ip6=$(firewall-cmd --direct --get-rules ipv6 nat POSTROUTING \
              | grep '\-s fddd:1194:1194:1194::/64 '"'"'!'"'"' -d fddd:1194:1194:1194::/64' \
              | grep -oE '[^ ]+$')

            firewall-cmd --zone=trusted --remove-source=fddd:1194:1194:1194::/64
            firewall-cmd --permanent --zone=trusted --remove-source=fddd:1194:1194:1194::/64

            firewall-cmd --direct --remove-rule ipv6 nat POSTROUTING 0 -s fddd:1194:1194:1194::/64 ! -d fddd:1194:1194:1194::/64 -j SNAT --to "$ip6"
            firewall-cmd --permanent --direct --remove-rule ipv6 nat POSTROUTING 0 -s fddd:1194:1194:1194::/64 ! -d fddd:1194:1194:1194::/64 -j SNAT --to "$ip6"
          fi
        else
          systemctl disable --now openvpn-iptables.service
          rm -f /etc/systemd/system/openvpn-iptables.service
        fi

        if sestatus 2>/dev/null | grep "Current mode" | grep -q "enforcing" && [[ "$port" != 1194 ]]; then
          semanage port -d -t openvpn_port_t -p "$protocol" "$port"
        fi

        systemctl disable --now openvpn-server@server.service
        rm -f /etc/systemd/system/openvpn-server@server.service.d/disable-limitnproc.conf
        rm -f /etc/sysctl.d/99-openvpn-forward.conf

        if [[ "$os" == "debian" || "$os" == "ubuntu" ]]; then
          rm -rf /etc/openvpn/server
          apt-get remove --purge -y openvpn
        else
          dnf remove -y openvpn
          rm -rf /etc/openvpn/server
        fi

        echo
        echo "OpenVPN removed!"
        if [[ "$AUTO_REMOVE" =~ ^[yY]$ ]]; then
          echo
          echo "Removing the profiles:"
          if [[ -n "$clients_to_remove" ]]; then
            for client_name in $clients_to_remove; do
              echo "$client_name"
              rm -f "$script_dir/${client_name}.ovpn"
            done
          fi
          echo
          echo "All profiles has been removed!"
        fi

        if command -v warp-cli >/dev/null 2>&1; then
          echo "Disconnecting Cloudflare WARP..."
          warp-cli --accept-tos disconnect
        fi

      else
        echo
        echo "OpenVPN removal aborted!"
      fi

      exit
      ;;
    4)
      exit
      ;;
  esac
fi