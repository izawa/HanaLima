import Foundation

/// Ready-made provisioning entries offered in the Settings tab ("Add from Examples…").
///
/// Lima runs provisioning at every boot, so each script checks whether its work is done and
/// exits early. Scripts use /bin/sh (Alpine has no bash) and pick the package manager they find.
/// Titles and descriptions live in the app (they are localized); this holds what goes into
/// lima.yaml.
public struct ProvisionExample: Identifiable, Sendable {
    public enum ID: String, CaseIterable, Sendable {
        case basicTools, dotfiles, containerEngine, xdp, japan, noAutoUpdates, swap, devLanguages, fullUpgrade, consoleLogin, gateway, clipboard, wifiAccessPoint, wifiStation
    }

    public let id: ID
    /// Distributions the scripts were tested on.
    public let distributions: [String]
    public let entries: [ProvisionConfig]
}

public enum ProvisionExamples {
    public static let all: [ProvisionExample] = [basicTools, dotfiles, containerEngine, xdp, japan, noAutoUpdates, swap, devLanguages, fullUpgrade, consoleLogin, gateway, clipboard, wifiAccessPoint, wifiStation]

    public static func example(_ id: ProvisionExample.ID) -> ProvisionExample {
        all.first { $0.id == id }!
    }

    static let basicTools = ProvisionExample(id: .basicTools, distributions: ["Ubuntu", "Debian", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: everyday command-line tools.
        set -eu
        command -v jq >/dev/null 2>&1 && command -v htop >/dev/null 2>&1 && exit 0
        if command -v apt-get >/dev/null 2>&1; then
          export DEBIAN_FRONTEND=noninteractive
          apt-get update
          apt-get install -y git curl wget jq vim htop tmux unzip ca-certificates
        elif command -v dnf >/dev/null 2>&1; then
          # Fedora's cloud image has curl-minimal, which provides curl.
          dnf install -y git wget jq vim-enhanced htop tmux unzip
        elif command -v apk >/dev/null 2>&1; then
          apk add --no-cache git curl wget jq vim htop tmux unzip
        else
          echo "HanaLima example: no apt, dnf or apk found" >&2
          exit 1
        fi
        """#),
    ])

    static let dotfiles = ProvisionExample(id: .dotfiles, distributions: ["Ubuntu", "Debian", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .data, path: "{{.Home}}/.config/hanalima/shell.sh", content: #"""
        # HanaLima example: your shell settings, read by ~/.profile and ~/.bashrc.
        # Edit to taste.
        alias ll='ls -alF'
        export EDITOR=vim
        """#, owner: "{{.User}}"),
        ProvisionConfig(mode: .user, script: #"""
        #!/bin/sh
        # HanaLima example: read ~/.config/hanalima/shell.sh from your shell startup files,
        # add your public key, and clone your dotfiles.
        set -eu
        line='[ -f "$HOME/.config/hanalima/shell.sh" ] && . "$HOME/.config/hanalima/shell.sh"'
        for rc in "$HOME/.profile" "$HOME/.bashrc"; do
          touch "$rc"
          grep -qxF "$line" "$rc" || echo "$line" >> "$rc"
        done

        # Your public key, to ssh in from elsewhere (on the Mac: cat ~/.ssh/id_ed25519.pub).
        # Added to authorized_keys, never replacing it: Lima's own key is there too.
        KEY=''
        if [ -n "$KEY" ]; then
          mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
          touch "$HOME/.ssh/authorized_keys" && chmod 600 "$HOME/.ssh/authorized_keys"
          grep -qxF "$KEY" "$HOME/.ssh/authorized_keys" || echo "$KEY" >> "$HOME/.ssh/authorized_keys"
        fi

        # Your dotfiles repository (needs git), cloned once; its install.sh runs once.
        REPO=''
        if [ -n "$REPO" ] && [ ! -d "$HOME/dotfiles" ]; then
          git clone --depth 1 "$REPO" "$HOME/dotfiles"
          if [ -x "$HOME/dotfiles/install.sh" ]; then "$HOME/dotfiles/install.sh"; fi
        fi
        """#),
    ])

    static let containerEngine = ProvisionExample(id: .containerEngine, distributions: ["Ubuntu", "Debian", "Fedora"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: Docker Engine (run by root, as on a server), with the VM's user in
        # the docker group. Lima's "docker" template is the rootless alternative.
        set -eu
        if ! command -v docker >/dev/null 2>&1; then
          if command -v apt-get >/dev/null 2>&1 || command -v dnf >/dev/null 2>&1; then
            curl -fsSL https://get.docker.com | sh
          else
            echo "HanaLima example: Ubuntu, Debian or Fedora only" >&2
            exit 1
          fi
        fi
        systemctl enable --now docker
        usermod -aG docker "$LIMA_CIDATA_USER"
        """#),
    ])

    static let xdp = ProvisionExample(id: .xdp, distributions: ["Ubuntu", "Debian", "Fedora"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: build and load XDP programs. The distribution's kernel already
        # supports XDP and BPF; this adds the compiler, libraries, headers and tools.
        set -eu
        command -v clang >/dev/null 2>&1 && command -v bpftool >/dev/null 2>&1 && command -v xdp-loader >/dev/null 2>&1 && exit 0
        if command -v apt-get >/dev/null 2>&1; then
          export DEBIAN_FRONTEND=noninteractive
          apt-get update
          apt-get install -y clang llvm make pkg-config libbpf-dev libxdp-dev xdp-tools \
            libelf-dev zlib1g-dev linux-headers-"$(uname -r)" bpftool \
            || apt-get install -y clang llvm make pkg-config libbpf-dev libxdp-dev xdp-tools \
                 libelf-dev zlib1g-dev linux-headers-"$(uname -r)" linux-tools-common linux-tools-"$(uname -r)"
        elif command -v dnf >/dev/null 2>&1; then
          dnf install -y clang llvm make pkgconf libbpf-devel libxdp-devel xdp-tools bpftool \
            elfutils-libelf-devel zlib-devel kernel-headers kernel-devel-"$(uname -r)"
        else
          echo "HanaLima example: Ubuntu, Debian or Fedora only" >&2
          exit 1
        fi
        """#),
    ])

    static let japan = ProvisionExample(id: .japan, distributions: ["Ubuntu", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: Japan: the Asia/Tokyo time zone and the ja_JP.UTF-8 locale (LANG stays as it is).
        set -eu
        ZONE=Asia/Tokyo
        case "$(readlink -f /etc/localtime 2>/dev/null || true)" in
          */"$ZONE") ;;
          *)
            # timedatectl needs D-Bus, which may not be up yet; fall back to the plain symlink.
            if ! { command -v timedatectl >/dev/null 2>&1 && [ -d /run/systemd/system ] && timedatectl set-timezone "$ZONE"; }; then
              if [ ! -e "/usr/share/zoneinfo/$ZONE" ] && command -v apk >/dev/null 2>&1; then apk add --no-cache tzdata; fi
              ln -sfn "/usr/share/zoneinfo/$ZONE" /etc/localtime
              if command -v apt-get >/dev/null 2>&1; then echo "$ZONE" > /etc/timezone; fi
            fi ;;
        esac

        # The locale, so that ja_JP.UTF-8 can be chosen in a shell (LANG=ja_JP.UTF-8). Alpine's musl
        # has no locale files; the time zone alone applies there.
        has_locale() { locale -a 2>/dev/null | grep -qi '^ja_JP\.utf-\?8$'; }
        if command -v apt-get >/dev/null 2>&1; then
          if ! has_locale; then
            export DEBIAN_FRONTEND=noninteractive
            dpkg -s locales >/dev/null 2>&1 || { apt-get update; apt-get install -y locales; }
            sed -i 's/^# *ja_JP\.UTF-8 UTF-8/ja_JP.UTF-8 UTF-8/' /etc/locale.gen
            grep -q '^ja_JP\.UTF-8 UTF-8' /etc/locale.gen || echo 'ja_JP.UTF-8 UTF-8' >> /etc/locale.gen
            locale-gen
            has_locale || { echo "HanaLima example: ja_JP.UTF-8 was not generated" >&2; exit 1; }
          fi
        elif command -v dnf >/dev/null 2>&1; then
          has_locale || dnf install -y glibc-langpack-ja
        elif command -v apk >/dev/null 2>&1; then
          :
        else
          echo "HanaLima example: no apt, dnf or apk found" >&2
          exit 1
        fi
        """#),
    ])

    static let clipboard = ProvisionExample(id: .clipboard, distributions: ["Ubuntu", "Fedora"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: for a desktop guest, spice-vdagent (shares the Mac's clipboard) and a visible pointer.
        set -eu
        if ! command -v spice-vdagentd >/dev/null 2>&1; then
          if command -v apt-get >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get update
            apt-get install -y spice-vdagent
          elif command -v dnf >/dev/null 2>&1; then
            dnf install -y spice-vdagent
          else
            echo "HanaLima example: no apt or dnf found" >&2
            exit 1
          fi
        fi
        # A resume from hibernation reopens the port: the daemon fails and systemd restarts it, but the
        # session agent ends cleanly and would stay gone. Restart it while the port exists.
        dropin=/etc/systemd/user/spice-vdagent.service.d/hanalima.conf
        if [ ! -f "$dropin" ]; then
          mkdir -p "${dropin%/*}"
          printf '[Unit]\nConditionPathExists=/dev/virtio-ports/com.redhat.spice.0\n\n[Service]\nRestart=always\nRestartSec=3\n' > "$dropin"
          # A session already logged in (Run Now) reads it only after its manager reloads.
          for user in $(loginctl list-users --no-legend 2>/dev/null | awk '{print $2}'); do
            systemctl --user -M "$user@" daemon-reload 2>/dev/null || true
          done
        fi
        # GNOME (Mutter) draws the pointer on a hardware cursor plane, which the VM's screen doesn't
        # show. Not in /etc/environment: Lima rewrites that file at every boot.
        cursor=/etc/environment.d/90-hanalima-cursor.conf
        [ -f "$cursor" ] || { mkdir -p "${cursor%/*}"; echo MUTTER_DEBUG_DISABLE_HW_CURSORS=1 > "$cursor"; }
        # udev starts the daemon when the agent's port appears; on the boot that installs it, start it here.
        if [ -e /dev/virtio-ports/com.redhat.spice.0 ] && ! systemctl is-active --quiet spice-vdagentd; then
          systemctl start spice-vdagentd
        fi
        """#),
    ])

    static let noAutoUpdates = ProvisionExample(id: .noAutoUpdates, distributions: ["Ubuntu", "Fedora"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: no automatic package updates, so they never compete with your work after a boot.
        set -eu
        if command -v apt-get >/dev/null 2>&1; then
          patterns='apt-daily* unattended-upgrades*'
        elif command -v dnf >/dev/null 2>&1; then
          # dnf 4 names them dnf-…, dnf 5 names them dnf5-….
          patterns='dnf*automatic* dnf*makecache*'
        else
          echo "HanaLima example: Ubuntu, Debian or Fedora only" >&2
          exit 1
        fi
        # shellcheck disable=SC2086
        units="$(systemctl list-unit-files --no-legend $patterns 2>/dev/null | awk '{print $1}' || true)"
        for u in $units; do
          case "$(systemctl is-enabled "$u" 2>/dev/null || true)" in masked*) continue ;; esac
          systemctl stop "$u" >/dev/null 2>&1 || true
          systemctl mask --now "$u"
        done
        """#),
    ])

    static let swap = ProvisionExample(id: .swap, distributions: ["Ubuntu", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: a 2 GiB swap file (/swapfile), active from every boot.
        set -eu
        SIZE_MIB=2048
        if [ ! -f /swapfile ]; then
          rm -f /swapfile.tmp
          # Fedora's root is btrfs: a swap file there must not be copy-on-write (elsewhere +C just fails).
          : > /swapfile.tmp
          chattr +C /swapfile.tmp 2>/dev/null || true
          chmod 600 /swapfile.tmp
          fallocate -l "${SIZE_MIB}M" /swapfile.tmp 2>/dev/null \
            || dd if=/dev/zero of=/swapfile.tmp bs=1M count="$SIZE_MIB" 2>/dev/null
          mkswap /swapfile.tmp >/dev/null
          mv /swapfile.tmp /swapfile
          if command -v restorecon >/dev/null 2>&1; then restorecon /swapfile || true; fi
        fi
        grep -q '^/swapfile[[:space:]]' /etc/fstab 2>/dev/null || echo '/swapfile none swap sw 0 0' >> /etc/fstab
        grep -q '^/swapfile[[:space:]]' /proc/swaps || swapon /swapfile
        # Alpine turns on the swap in fstab from the "swap" service.
        if command -v rc-update >/dev/null 2>&1 && ! rc-update show boot | grep -qw swap; then rc-update add swap boot; fi
        """#),
    ])

    /// A one-shot example: wrapped with `ProvisionOnce` (the sheet gives it a fresh stamp id when added).
    static let fullUpgrade = ProvisionExample(id: .fullUpgrade, distributions: ["Ubuntu", "Debian", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .system, script: ProvisionOnce.wrap(body: #"""
        # HanaLima example: upgrade every installed package once (run again from the editor when you want).
        set -eu
        if command -v apt-get >/dev/null 2>&1; then
          export DEBIAN_FRONTEND=noninteractive
          apt-get update
          apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
          apt-get -y autoremove
        elif command -v dnf >/dev/null 2>&1; then
          dnf -y upgrade --refresh
        elif command -v apk >/dev/null 2>&1; then
          apk update
          apk upgrade
        else
          echo "HanaLima example: no apt, dnf or apk found" >&2
          exit 1
        fi
        """#, mode: .system, id: "example")),
    ])

    static let devLanguages = ProvisionExample(id: .devLanguages, distributions: ["Ubuntu", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: Go (the official build, in /usr/local/go) and Node.js with npm (the distribution's packages).
        set -eu
        if command -v apt-get >/dev/null 2>&1; then
          export DEBIAN_FRONTEND=noninteractive
          if ! { command -v curl && command -v node && command -v npm; } >/dev/null 2>&1; then
            apt-get update
            apt-get install -y curl ca-certificates nodejs npm
          fi
        elif command -v dnf >/dev/null 2>&1; then
          # Fedora's cloud image has curl-minimal, which provides curl.
          if ! { command -v node && command -v npm; } >/dev/null 2>&1; then dnf install -y nodejs npm; fi
        elif command -v apk >/dev/null 2>&1; then
          if ! { command -v curl && command -v node && command -v npm; } >/dev/null 2>&1; then
            apk add --no-cache curl ca-certificates nodejs npm
          fi
        else
          echo "HanaLima example: no apt, dnf or apk found" >&2
          exit 1
        fi

        # Go: the newest stable release, as go.dev lists it. Nothing is downloaded once it is there.
        if [ ! -x /usr/local/go/bin/go ]; then
          case "$(uname -m)" in
            aarch64|arm64) arch=arm64 ;;
            x86_64) arch=amd64 ;;
            *) echo "HanaLima example: unsupported architecture $(uname -m)" >&2; exit 1 ;;
          esac
          version="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -n 1)"
          curl -fsSL "https://go.dev/dl/${version}.linux-${arch}.tar.gz" -o /tmp/go.tar.gz
          rm -rf /usr/local/go
          tar -C /usr/local -xzf /tmp/go.tar.gz
          rm -f /tmp/go.tar.gz
        fi
        for tool in go gofmt; do ln -sfn "/usr/local/go/bin/$tool" "/usr/local/bin/$tool"; done
        """#),
        ProvisionConfig(mode: .user, script: #"""
        #!/bin/sh
        # HanaLima example: uv (Python) and rustup (Rust) in your home, from their official installers.
        set -eu
        fetch() {
          if command -v curl >/dev/null 2>&1; then curl -fsSL --proto '=https' --tlsv1.2 "$1"
          else wget -qO- "$1"; fi
        }
        # Both installers add their bin directory to your shell's PATH (takes effect at the next login).
        if [ ! -x "$HOME/.local/bin/uv" ]; then
          fetch https://astral.sh/uv/install.sh | sh
        fi
        if [ ! -x "$HOME/.cargo/bin/cargo" ]; then
          fetch https://sh.rustup.rs | sh -s -- -y --profile minimal
        fi
        """#),
    ])

    /// For HanaLima's rescue boot (the VM's screen, see docs/04): Lima locks the user's password
    /// (`lock_passwd: true`), so without this nobody can log in at the screen's console.
    static let consoleLogin = ProvisionExample(id: .consoleLogin, distributions: ["Ubuntu", "Debian", "Fedora", "Alpine"], entries: [
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: log the user in without a password on the screen console (tty1: the
        # rescue boot's window, or the VM's screen) and on the serial console (hvc0: the console
        # tab's "serial" with HanaLima's driver). Anyone who can open the screen or the serial
        # gets the user's shell (with passwordless sudo), as anyone with Lima's SSH key does.
        set -eu
        USER_NAME='{{.User}}'
        if command -v systemctl >/dev/null 2>&1; then
          changed=0
          for unit in getty@tty1 serial-getty@hvc0; do
            d=/etc/systemd/system/$unit.service.d
            f=$d/hanalima-autologin.conf
            grep -qs -- "--autologin $USER_NAME " "$f" && continue
            mkdir -p "$d"
            case $unit in
              getty@*) start="ExecStart=-/sbin/agetty --autologin $USER_NAME --noclear %I \$TERM" ;;
              *) start="ExecStart=-/sbin/agetty --autologin $USER_NAME --keep-baud 115200,57600,38400,9600 %I \$TERM" ;;
            esac
            printf '[Service]\nExecStart=\n%s\n' "$start" > "$f"
            changed=1
          done
          [ "$changed" = 1 ] || exit 0
          systemctl daemon-reload
          systemctl enable serial-getty@hvc0.service >/dev/null 2>&1 || true
          systemctl restart getty@tty1.service serial-getty@hvc0.service || true
        elif [ -f /etc/inittab ] && command -v apk >/dev/null 2>&1; then
          # Alpine: busybox getty can't log a user in by itself; util-linux's agetty can.
          changed=0
          for tty in tty1 hvc0; do
            line="$tty::respawn:/sbin/agetty --autologin $USER_NAME --noclear $tty linux"
            grep -qxF "$line" /etc/inittab && continue
            command -v agetty >/dev/null 2>&1 || apk add --no-cache agetty
            if grep -q "^$tty::" /etc/inittab; then
              sed -i "s|^$tty::.*|$line|" /etc/inittab
            else
              echo "$line" >> /etc/inittab
            fi
            changed=1
          done
          [ "$changed" = 1 ] && kill -HUP 1
          exit 0
        else
          echo "HanaLima example: no systemd or Alpine inittab found" >&2
          exit 1
        fi
        """#),
    ])

    /// A gateway for a guest-only network: name this VM's address as the network's router, and
    /// the VMs behind it get NAT and DNS through it, limited to an allow list.
    static let gateway = ProvisionExample(id: .gateway, distributions: ["Ubuntu", "Alpine"], entries: [
        ProvisionConfig(mode: .data, path: "/etc/hanalima/gateway.conf", content: #"""
        # HanaLima gateway: what the VMs behind this one may reach. One entry per line.
        #   a host name  - allowed once a VM resolves it through this gateway (every address it has)
        #   *.a.name     - that name and every name below it
        #   an address or CIDR, e.g. 10.9.8.7 or 203.0.113.0/24
        #   *            - everything
        # Only these names resolve through this gateway. The VMs can always reach the gateway
        # itself and the others on their own network; list the CIDR of another network that
        # this gateway is on to let them reach that one too. Save, then run this
        # example's script again ("Run now"), or just reboot the gateway.
        dl-cdn.alpinelinux.org
        archive.ubuntu.com
        security.ubuntu.com
        ports.ubuntu.com
        deb.debian.org
        api.anthropic.com

        """#),   // the blank line keeps a trailing newline, so appending a line works
        ProvisionConfig(mode: .system, script: #"""
        #!/bin/sh
        # HanaLima example: make this VM the gateway of a guest-only network. Name this VM's
        # address on that network as the network's "router": the VMs behind it then route
        # through it (NAT to this VM's own way out) and use it as their DNS, and reach only what
        # /etc/hanalima/gateway.conf allows. Host names are learned as the VMs resolve them here
        # (dnsmasq's nftset), addresses and CIDRs go straight in, "*" allows everything. Other
        # names don't resolve: a query alone could carry data out. Dropped packets are logged with
        # the prefix "hanalima-gateway". Runs at every boot: it installs once, then rewrites the
        # rules only when the allow list or the interfaces changed. Nothing is forwarded before
        # the rules are in place.
        set -eu
        CONF=/etc/hanalima/gateway.conf
        [ -f "$CONF" ] || { echo "HanaLima example: $CONF is missing (the data entry of this example)" >&2; exit 1; }
        rm -f /etc/sysctl.d/90-hanalima-gateway.conf   # earlier versions turned forwarding on at boot
        nft list table inet hanalima >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=0 >/dev/null

        # The allow list, checked: "all", "net <CIDR>", "name <host>" or "under <host>" a line.
        LIST=$(awk '
          { gsub(/\r/, "") }
          /^[ \t]*#/ || !NF { next }
          $1 == "*" { print "all"; next }
          $1 ~ /^[0-9.\/]+$/ {
            slash = split($1, part, "/"); ok = (split(part[1], octet, ".") == 4) && slash <= 2
            if (slash == 2 && (part[2] !~ /^[0-9]+$/ || part[2] + 0 > 32)) ok = 0
            for (i = 1; i <= 4; i++) if (octet[i] !~ /^[0-9]+$/ || octet[i] + 0 > 255) ok = 0
            print (ok ? "net " : "bad ") $1; next
          }
          {
            name = tolower($1); kind = sub(/^\*\./, "", name) ? "under " : "name "
            print ((name ~ /^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/ && name !~ /\.\./) ? kind name : "bad " $1)
          }' "$CONF")
        printf '%s\n' "$LIST" | sed -n 's/^bad /HanaLima example: skipped, neither a host name nor an IPv4 address or CIDR: /p' >&2
        all=0; printf '%s\n' "$LIST" | grep -qx all && all=1

        # The way out: the interface of the default route (Lima's NIC 0, or a bridged NIC).
        WAN=$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}')
        # Where the VMs are: every other interface with an IPv4 address.
        LANS=$(ip -4 -o addr show scope global | awk -v wan="$WAN" '$2 != wan { print $2 }' | sort -u)
        # Upstream DNS for the VMs' queries: the resolvers this VM uses itself.
        UPSTREAM=$(awk '/^nameserver/ && $2 !~ /^127\./ && $2 !~ /:/ { print $2 }' /etc/resolv.conf 2>/dev/null || true)
        if [ -z "$UPSTREAM" ] && [ -n "$WAN" ] && command -v resolvectl >/dev/null 2>&1; then
          UPSTREAM=$(resolvectl dns "$WAN" 2>/dev/null | sed 's/^[^:]*: *//' | tr ' ' '\n' | grep -v ':' | grep . || true)
        fi
        [ -n "$UPSTREAM" ] || UPSTREAM=192.168.5.2

        # dnsmasq listens on the VMs' side only (not on lo, where systemd-resolved may be, nor on
        # the way out). Written before the packages are installed so the first start is right.
        mkdir -p /etc/dnsmasq.d
        DNSCONF=/etc/dnsmasq.d/hanalima-gateway.conf
        {
          echo "# Written by HanaLima's gateway example at every boot; edit $CONF instead."
          echo "bind-dynamic"
          echo "except-interface=lo"
          [ -n "$WAN" ] && echo "except-interface=$WAN"
          echo "no-resolv"
          if [ "$all" = 1 ]; then
            for s in $UPSTREAM; do echo "server=$s"; done
          else
            # Other names have no server, so they are refused; nor do those in /etc/hosts resolve.
            echo "no-hosts"
            printf '%s\n' "$LIST" | sort -u | while read -r kind name; do
              case $kind in name | under) ;; *) continue ;; esac
              for s in $UPSTREAM; do echo "server=/$name/$s"; done
              echo "nftset=/$name/4#inet#hanalima#allowed"
              # dnsmasq takes the names below along; this keeps them out, unless "*." allows them.
              printf '%s\n' "$LIST" | awk -v name=".$name" '
                $1 == "under" && substr(name, length(name) - length($2)) == "." $2 { found = 1 }
                END { exit !found }' || echo "local=/*.$name/"
            done
          fi
        } > "$DNSCONF.new"

        if ! command -v nft >/dev/null 2>&1 || ! command -v dnsmasq >/dev/null 2>&1; then
          mv "$DNSCONF.new" "$DNSCONF"
          if command -v apt-get >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get update
            apt-get install -y nftables dnsmasq
          elif command -v dnf >/dev/null 2>&1; then
            dnf install -y nftables dnsmasq
          elif command -v apk >/dev/null 2>&1; then
            apk add --no-cache nftables dnsmasq-dnssec-nftset dnsmasq-openrc
          else
            echo "HanaLima example: no apt, dnf or apk found" >&2
            exit 1
          fi
          dns_changed=1
        elif cmp -s "$DNSCONF.new" "$DNSCONF"; then
          rm -f "$DNSCONF.new"
          dns_changed=0
        else
          mv "$DNSCONF.new" "$DNSCONF"
          dns_changed=1
        fi
        grep -q '^conf-dir=/etc/dnsmasq.d' /etc/dnsmasq.conf 2>/dev/null || echo 'conf-dir=/etc/dnsmasq.d,*.conf' >> /etc/dnsmasq.conf

        # With the old names it would add addresses to the new rules.
        if [ "$dns_changed" = 1 ]; then
          systemctl stop dnsmasq 2>/dev/null || rc-service dnsmasq stop >/dev/null 2>&1 || true
        fi

        # The rules: one table, replaced as a whole when something changed (the learned
        # addresses start over then; the VMs re-learn them with their next lookup).
        NFT=/etc/hanalima/gateway.nft
        nets=$(printf '%s\n' "$LIST" | awk '$1 == "net" { printf "%s%s", sep, $2; sep = ", " }')
        {
          echo "# Written by HanaLima's gateway example at every boot; edit $CONF instead."
          # A name that left the list takes the addresses learned for it along.
          echo "# names: $(printf '%s\n' "$LIST" | awk '$1 == "name" || $1 == "under" { print }' | sort -u | tr '\n' ' ')"
          echo "table inet hanalima"
          echo "delete table inet hanalima"
          echo "table inet hanalima {"
          echo "  set allowed { type ipv4_addr; }"
          [ -n "$nets" ] && echo "  set allowed_net { type ipv4_addr; flags interval; auto-merge; elements = { $nets } }"
          echo "  chain forward {"
          echo "    type filter hook forward priority filter; policy drop;"
          echo "    ct state established,related accept"
          echo "    ct state invalid drop"
          if [ -n "$WAN" ]; then
            echo "    iifname \"$WAN\" drop"
            # Whichever interface it leaves by: another one may be on a LAN, whose machines
            # must not reach the VMs, nor the VMs them.
            if [ "$all" = 1 ]; then
              echo "    accept"
            else
              echo "    ip daddr @allowed accept"
              [ -z "$nets" ] || echo "    ip daddr @allowed_net accept"
            fi
          fi
          echo "    limit rate 10/second log prefix \"hanalima-gateway drop: \""
          echo "  }"
          if [ -n "$WAN" ]; then
            echo "  chain postrouting {"
            echo "    type nat hook postrouting priority srcnat;"
            echo "    oifname \"$WAN\" masquerade"
            echo "  }"
          fi
          echo "}"
        } > "$NFT.new"
        if ! cmp -s "$NFT.new" "$NFT" || ! nft list table inet hanalima >/dev/null 2>&1; then
          nft -f "$NFT.new"
          mv "$NFT.new" "$NFT"
        else
          rm -f "$NFT.new"
        fi
        sysctl -w net.ipv4.ip_forward=1 >/dev/null

        # dnsmasq: on at boot, restarted when its config changed or it isn't running.
        if command -v systemctl >/dev/null 2>&1; then
          systemctl enable dnsmasq >/dev/null 2>&1 || true
          if [ "$dns_changed" = 1 ] || ! systemctl is-active --quiet dnsmasq; then systemctl restart dnsmasq; fi
        elif command -v rc-service >/dev/null 2>&1; then
          rc-update -q add dnsmasq default 2>/dev/null || true
          if [ "$dns_changed" = 1 ] || ! rc-service -q dnsmasq status >/dev/null 2>&1; then rc-service dnsmasq restart; fi
        fi
        echo "HanaLima gateway: out via ${WAN:-none}, VMs on ${LANS:-no interface yet}, DNS upstream $UPSTREAM"
        """#),
    ])

    /// Whether the gateway's allow list takes `entry`; its script skips others.
    public static func isGatewayEntry(_ entry: String) -> Bool {
        if entry == "*" { return true }
        if let match = entry.wholeMatch(of: /([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(?:\/([0-9]{1,2}))?/) {
            return [match.1, match.2, match.3, match.4].allSatisfy { Int($0) ?? 256 < 256 } && match.5.map { Int($0) ?? 33 <= 32 } != false
        }
        return entry.utf8.count <= 253 && entry.wholeMatch(of: /(?:\*\.)?(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)*[A-Za-z](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?/) != nil
    }

    /// The two ends of a simulated Wi-Fi network (docs/35), with networkd for the addresses: its
    /// DHCP server needs no other package. A guest without the radio only gets the settings file.
    static let wifiAccessPoint = ProvisionExample(id: .wifiAccessPoint, distributions: ["Ubuntu 26.04"], entries: [
        ProvisionConfig(mode: .data, path: "/etc/hanalima/wifi-ap.conf", content: #"""
        # The Wi-Fi network of this access point, read as shell variables. Written at every boot
        # from the VM's settings in HanaLima: change it there.
        SSID="HanaLima"
        # 8 to 63 characters
        PASSWORD="hanalima-wifi"
        # The newest standard it offers in each band. A station picks the band by itself.
        # 2.4 GHz: off, b, g, n or ax
        BAND24=ax
        # 5 GHz: off, a, n, ac or ax
        BAND5=ax
        COUNTRY=JP
        # Its own address; the stations get .100 to .199
        ADDRESS=10.77.0.1
        # For several access points with one name, between which the stations move:
        # the NIC of a guest-only network they all have, such as lima0. The stations then get their
        # addresses from that network, ADDRESS isn't used, and the NIC is the access point's alone.
        UPLINK=
        # 1 to 13. Neighbors don't disturb each other with 1, 6 and 11.
        CHANNEL24=1
        # on: also 802.11r, with which a station moves faster. The same on every access point.
        FAST_ROAMING=off

        """#),
        ProvisionConfig(mode: .system, script: wifiScript(conf: "wifi-ap.conf", what: "an access point (hostapd) that gives its stations addresses", packages: "hostapd iw wireless-regdb") + #"""

        # One radio for each band, so that both can be on at once.
        band() {
          case " $3 " in *" $2 "*) ;; *) echo "HanaLima example: $1 must be one of: $3" >&2; exit 1 ;; esac
        }
        band BAND5 "$BAND5" "off a n ac ax"
        band BAND24 "$BAND24" "off b g n ax"
        : "${UPLINK=}" "${CHANNEL24=1}" "${FAST_ROAMING=off}"
        case $CHANNEL24 in
          [1-9] | 1[0-3]) ;;
          *) echo "HanaLima example: CHANNEL24 must be from 1 to 13" >&2; exit 1 ;;
        esac
        case $UPLINK in
          "") ;;
          eth0 | wlan* | br-*) echo "HanaLima example: UPLINK must be the NIC of a guest-only network, not $UPLINK" >&2; exit 1 ;;
          *) [ -d "/sys/class/net/$UPLINK" ] || { echo "HanaLima example: there is no NIC $UPLINK (UPLINK)" >&2; exit 1; } ;;
        esac
        # What the access points need of each other's keys goes between them encrypted with this.
        between=$(printf '%s\n%s' "$SSID" "$PASSWORD" | sha256sum | cut -d ' ' -f 1)
        case $FAST_ROAMING in
          on) keys="WPA-PSK SAE FT-PSK FT-SAE" ;;
          off) keys="WPA-PSK SAE" ;;
          *) echo "HanaLima example: FAST_ROAMING must be on or off" >&2; exit 1 ;;
        esac
        configs=
        # radio INTERFACE HW_MODE CHANNEL: the rest of hostapd's settings come from stdin
        radio() {
          case $(readlink -f "/sys/class/net/$1/device/driver" 2>/dev/null) in
            */mac80211_hwsim) ;;
            *) echo "HanaLima example: $1 isn't a simulated Wi-Fi NIC" >&2; exit 1 ;;
          esac
          settings=$(
            echo "interface=$1"
            echo "bridge=br-wifi"
            echo "driver=nl80211"
            echo "ssid=$SSID"
            echo "country_code=$COUNTRY"
            echo "hw_mode=$2"
            echo "channel=$3"
            # WPA2 and WPA3
            echo "wpa=2"
            echo "wpa_key_mgmt=$keys"
            echo "rsn_pairwise=CCMP"
            echo "ieee80211w=1"
            echo "wpa_passphrase=$PASSWORD"
            if [ "$FAST_ROAMING" = on ]; then
              echo "mobility_domain=4a4c"
              echo "nas_identifier=$(tr -d : < "/sys/class/net/$1/address")"
              echo "ft_over_ds=0"
              echo "ft_psk_generate_local=1"
              echo "r0kh=ff:ff:ff:ff:ff:ff * $between"
              echo "r1kh=00:00:00:00:00:00 00:00:00:00:00:00 $between"
            fi
            cat
          )
          put 600 "/etc/hanalima/hostapd-$1.conf" <<END
        $settings
        END
          configs="$configs /etc/hanalima/hostapd-$1.conf"
        }
        if [ "$BAND5" != off ]; then
          {
            case $BAND5 in n | ac | ax) printf '%s\n' wmm_enabled=1 ieee80211n=1 'ht_capab=[HT40+][SHORT-GI-20][SHORT-GI-40]' ;; esac
            case $BAND5 in ac | ax) printf '%s\n' ieee80211ac=1 vht_oper_chwidth=1 vht_oper_centr_freq_seg0_idx=42 ;; esac
            case $BAND5 in ax) printf '%s\n' ieee80211ax=1 he_oper_chwidth=1 he_oper_centr_freq_seg0_idx=42 ;; esac
          } > /run/hanalima-wifi-radio
          radio wlan0 a 36 < /run/hanalima-wifi-radio
        fi
        if [ "$BAND24" != off ]; then
          {
            case $BAND24 in n | ax) printf '%s\n' wmm_enabled=1 ieee80211n=1 'ht_capab=[SHORT-GI-20]' ;; esac
            case $BAND24 in ax) echo ieee80211ax=1 ;; esac
          } > /run/hanalima-wifi-radio
          if [ "$BAND24" = b ]; then mode=b; else mode=g; fi
          radio wlan1 $mode "$CHANNEL24" < /run/hanalima-wifi-radio
        fi
        rm -f /run/hanalima-wifi-radio
        [ -n "$configs" ] || { echo "HanaLima example: BAND24 and BAND5 are both off" >&2; exit 1; }
        put 644 /etc/systemd/system/hanalima-wifi-ap.service <<END
        [Unit]
        Description=Access point of a simulated Wi-Fi network
        After=network.target

        [Service]
        # networkd makes the bridge that joins the two bands to one network.
        ExecStartPre=/bin/sh -c 'until [ -d /sys/class/net/br-wifi ]; do sleep 0.1; done'
        ExecStart=/usr/sbin/hostapd$configs
        Restart=on-failure
        RestartSec=2
        END
        # In /run, so that nothing of it is left at a boot without the simulated NIC.
        mkdir -p /run/systemd/network
        put 644 /run/systemd/network/20-hanalima-wifi.netdev <<'END'
        [NetDev]
        Name=br-wifi
        Kind=bridge
        END
        if [ -n "$UPLINK" ]; then
          network="LinkLocalAddressing=no"
        else
          network="Address=$ADDRESS/24
        DHCPServer=yes

        [DHCPServer]
        PoolOffset=100
        PoolSize=100
        EmitDNS=no
        EmitRouter=no"
        fi
        put 644 /run/systemd/network/20-hanalima-wifi.network <<END
        [Match]
        Name=br-wifi

        [Link]
        RequiredForOnline=no

        [Network]
        ConfigureWithoutCarrier=yes
        $network
        END
        # Before Lima's own file for the NIC, which asks for an address.
        uplink=/run/systemd/network/05-hanalima-wifi-uplink.network
        if [ -n "$UPLINK" ]; then
          put 644 $uplink <<END
        [Match]
        Name=$UPLINK

        [Link]
        RequiredForOnline=no

        [Network]
        Bridge=br-wifi
        LinkLocalAddressing=no
        END
        elif [ -e $uplink ]; then
          rm $uplink
          changed=1
        fi
        run hanalima-wifi-ap.service
        """#),
    ])

    static let wifiStation = ProvisionExample(id: .wifiStation, distributions: ["Ubuntu 26.04"], entries: [
        ProvisionConfig(mode: .data, path: "/etc/hanalima/wifi.conf", content: #"""
        # The Wi-Fi network to join, read as shell variables: as in the access point's wifi-ap.conf.
        # Written at every boot from the VM's settings in HanaLima: change it there.
        SSID="HanaLima"
        PASSWORD="hanalima-wifi"
        COUNTRY=JP
        # What this device can do. Which band and access point it uses is up to Linux.
        # 2.4, 5 or both (GHz)
        BANDS=both
        # The newest standard: g (802.11a at 5 GHz), n or ax
        MAX_STANDARD=ax
        # on: looks for a better signal while connected. off: stays until the signal is lost.
        ROAMING=on
        # How often it looks while the signal is weak (below -65 dBm), in seconds
        SCAN_INTERVAL=30
        # on: moves with 802.11r where the access points have it
        FAST_ROAMING=off

        """#),
        ProvisionConfig(mode: .system, script: wifiScript(conf: "wifi.conf", what: "a station (wpa_supplicant) that connects by itself", packages: "wpasupplicant iw wireless-regdb") + #"""

        wrong() { echo "HanaLima example: $1" >&2; exit 1; }
        # The radio's channels from $1 to $2 MHz. What isn't in the list isn't even looked at.
        channels() {
          echo "freq_list=$(iw phy "$(cat /sys/class/net/wlan0/phy80211/name)" info |
            awk -v from="$1" -v to="$2" '$1 == "*" && $3 == "MHz" && $2 >= from && $2 <= to { printf "%d ", $2 }')"
        }
        case $BANDS in
          both) bands= ;;
          2.4) bands=$(channels 2400 2500) ;;
          5) bands=$(channels 5000 5900) ;;
          *) wrong "BANDS must be 2.4, 5 or both" ;;
        esac
        # wpa_supplicant can't leave out 802.11ax alone, so there is no "ac" here.
        case $MAX_STANDARD in
          ax) limit= ;;
          n) limit="disable_vht=1" ;;
          a | g) limit="disable_ht=1" ;;
          *) wrong "MAX_STANDARD must be g, n or ax" ;;
        esac
        : "${SCAN_INTERVAL=30}" "${FAST_ROAMING=off}"
        case $SCAN_INTERVAL in
          "" | 0* | *[!0-9]* | ????*) wrong "SCAN_INTERVAL must be from 1 to 300" ;;
        esac
        [ "$SCAN_INTERVAL" -le 300 ] || wrong "SCAN_INTERVAL must be from 1 to 300"
        # With a good signal, every 5 minutes. The address and the known neighbors outlast the
        # moment without a connection.
        case $ROAMING in
          on) roaming="bgscan=\"simple:$SCAN_INTERVAL:-65:300\"" keep=IgnoreCarrierLoss=10s evict=0 ;;
          off) roaming= keep= evict=1 ;;
          *) wrong "ROAMING must be on or off" ;;
        esac
        case $FAST_ROAMING in
          on) keys="FT-SAE FT-PSK SAE WPA-PSK" ;;
          off) keys="SAE WPA-PSK" ;;
          *) wrong "FAST_ROAMING must be on or off" ;;
        esac
        sysctl -qw net.ipv4.conf.wlan0.arp_evict_nocarrier=$evict
        put 600 /etc/hanalima/wpa_supplicant.conf <<END
        ctrl_interface=/run/wpa_supplicant
        country=$COUNTRY
        $bands
        network={
          ssid="$SSID"
          psk="$PASSWORD"
          key_mgmt=$keys
          ieee80211w=1
          # Again: above it is where to look, here what to take of what was seen a while ago.
          $bands
          $limit
          $roaming
        }
        END
        put 644 /etc/systemd/system/hanalima-wifi.service <<'END'
        [Unit]
        Description=Station of a simulated Wi-Fi network
        After=network.target

        [Service]
        ExecStart=/usr/sbin/wpa_supplicant -c /etc/hanalima/wpa_supplicant.conf -D nl80211 -i wlan0
        Restart=on-failure
        RestartSec=2
        END
        # No default route or DNS from here: the VM keeps its way to the Internet.
        # In /run, so that nothing of it is left at a boot without the simulated NIC.
        mkdir -p /run/systemd/network
        put 644 /run/systemd/network/20-hanalima-wifi.network <<END
        [Match]
        Name=wlan0
        Driver=mac80211_hwsim

        [Link]
        RequiredForOnline=no

        [Network]
        DHCP=ipv4
        IPv6AcceptRA=no
        $keep

        [DHCPv4]
        # So that the address stays the same from the first boot on
        ClientIdentifier=mac
        UseDNS=no
        UseRoutes=no
        UseGateway=no
        END
        run hanalima-wifi.service
        """#),
    ])

    /// What both start with: leaves a VM without the simulated radio alone, installs, and defines
    /// `put` (writes a file when it differs) and `run` (starts the service, anew after a change).
    private static func wifiScript(conf: String, what: String, packages: String) -> String {
        #"""
        #!/bin/sh
        # HanaLima example: make this VM \#(what)
        # in a simulated Wi-Fi network. /etc/hanalima/\#(conf) has the settings. Runs at every
        # boot and starts the service, which isn't enabled: without the simulated NIC, wlan0 may
        # be a real one some day.
        set -eu
        case $(readlink -f /sys/class/net/wlan0/device/driver 2>/dev/null) in
          */mac80211_hwsim) ;;
          *) echo "HanaLima example: no simulated Wi-Fi NIC (wlan0); nothing to do"; exit 0 ;;
        esac
        . /etc/hanalima/\#(conf)
        dpkg -s \#(packages) >/dev/null 2>&1 || {
          export DEBIAN_FRONTEND=noninteractive
          apt-get update
          apt-get install -y \#(packages)
        }
        changed=0
        put() {
          (umask 077; cat > "$2.new")
          if cmp -s "$2.new" "$2"; then rm "$2.new"; else chmod "$1" "$2.new"; mv "$2.new" "$2"; changed=1; fi
        }
        run() {
          if [ $changed = 1 ]; then
            systemctl daemon-reload
            networkctl reload
            systemctl restart "$1"
          fi
          systemctl start "$1"
        }
        """#
    }
}
