<p align="center">
  <img src="Resources/AppIcon/AppIcon-1024.png" width="160" alt="HanaLima icon: a plumeria with five petals">
</p>

# HanaLima

A native macOS app, built on the open-source [Lima](https://lima-vm.io/), for managing virtual machines and their networks from a GUI: pick CPUs, memory, disk and network interfaces, then start, stop and use your VMs, and build virtual NAT, host-only and bridged networks. With Lima alone, host-only and bridged networks need socket_vmnet installed as root and a sudoers entry; HanaLima runs them without root. HanaLima's own Virtualization.framework driver adds isolated VMs, pause and hibernate, a serial console, and USB devices from the Mac passed to a VM, and you can sort VMs into groups and start or stop a whole group at once. A network map shows which VMs are on which networks and checks the traffic from inside the guests, and on a guest-only network you can watch and record every frame and add a delay, a loss rate or a block. On macOS 27, a VM can also have a disk that fails when you say so, simulated Wi-Fi with a signal you control, and simulated I2C sensors and GPIO, for testing how your software copes. An Ubuntu or Fedora guest can run on a slower clock, which makes the CPU, disk and network look faster to it. As an experiment (since v0.15), an AI client can drive HanaLima through MCP: describe a lab in a sentence or a sketch, and it builds the networks and VMs and checks the traffic.

**Website: [hanalima.org](https://hanalima.org/)** · [日本語版 README](README.ja.md)

*Hana lima* is Hawaiian for "handmade" — *hana*, to make; *lima*, hand (and five). The icon is a plumeria, Hawaii's five-petaled flower, whose petals are VMs you build by hand around one network.

> [!IMPORTANT]
> **HanaLima is an unofficial, independent project.** It is not affiliated with, endorsed by, or supported by the Lima project or the Cloud Native Computing Foundation (CNCF). "Lima" is used only to describe what this app works with. Please report HanaLima problems here, not to the Lima project.

To find out how to do something in HanaLima, ask your AI assistant: “Read `https://raw.githubusercontent.com/izawa/HanaLima/main/ASSISTANTS.md` and tell me how to … in HanaLima <version>.” `ASSISTANTS.md` is a guide for AI assistants: it points them to a map of the app's screens (every button and menu, in English and Japanese) and to the design notes. Your version is in About HanaLima. From 0.24, Help › User Guide… gives you this request with your version filled in, ready to copy.

This guide conforms to [the ASSISTANTS.md spec 1.1](https://github.com/izawa/assistants.md/blob/v1.1/SPEC.md). The author checked it against version 0.33.0, for the GUI in Japanese and English. The entry file is `https://raw.githubusercontent.com/izawa/HanaLima/main/ASSISTANTS.md`, and the record of the check is [docs/26](docs/26-assistants-self-check.md) (in Japanese). Of the recommended requirements, it meets R1 to R6 and R8 to R10.

> [!WARNING]
> HanaLima is in early development. Builds signed with Developer ID and notarized by Apple are on the [Releases](https://github.com/izawa/HanaLima/releases/latest) page; you can also build it from source.

## Features

- **VM list and lifecycle**: create from Lima's templates — grouped by distribution with readable names such as “Ubuntu 24.04 LTS” — then start, stop, restart and delete, with live status from `limactl watch` and image download progress (percent, speed and time left). With QEMU you can choose the guest's architecture, aarch64 or x86_64 (emulated when it isn't the Mac's, so much slower). **Prevent Deletion** on the Overview tab turns on Lima's deletion protection (`limactl protect`), which also refuses `limactl delete --force`.
- **Groups**: gather VMs into groups in the sidebar and fold them like folders. Make a group from the ＋ menu or a right-click (New Group), with Move to Group on a VM, or by dropping one ungrouped VM onto another. Drag to reorder: an insertion line shows where a VM will go, wherever it is dropped. **Start All, Stop All and Hibernate All** act on a whole group: one sheet shows the VMs and their order first, along with the ones left out and why, then they run one at a time. Starting follows the group's order and stopping and hibernating go in reverse, so a gateway VM placed first starts first and stops last. Only VMs on HanaLima's driver (below) can hibernate; the others are skipped. Lima has no notion of groups, so HanaLima keeps them in each VM's record: a VM renamed with `limactl rename` stays in its group, and a `limactl clone` copy lands right after its source ([docs/12](docs/12-vm-groups-design.md), in Japanese).
- **Console**: a terminal (`limactl shell`) inside the app that waits until the VM is actually ready. Open up to eight shell tabs per VM (⌘T); they keep running while you switch tabs or VMs.
- **Send and fetch files**: send files or folders from the Mac to a running VM one at a time, or fetch them from the guest to the Mac the same way (`limactl copy`, over scp). Start from the Files section of the Overview tab, the VM's right-click menu, or by dropping a file onto the VM's view. HanaLima checks the guest first: it asks before overwriting (a folder merges with the one already there) and before sending what symlinks point to, never overwrites anything on the Mac, and leaves folders shared with the Mac to Finder. It works for isolated VMs too, since their SSH goes over vsock.
- **Disposable mode**: every stop returns the VM's disk to the state it was in before the start. Turn it on in the Settings tab of a VM on HanaLima's driver: each start runs on a copy of the disk (an APFS clone), and the copy is discarded at stop, so the disk itself never changes. Use it to try something suspicious and get a clean VM back. Since a stop throws the run's changes away, HanaLima asks before stopping or restarting. Writes to shared folders that allow writing and to USB devices passed to the VM stay, as do files fetched to the Mac. While it is on, the VM can't hibernate, use a rescue boot, restore a snapshot, or move its disk. To keep the changes of a run, turn it off before starting it.
- **Performance graphs**: the Overview tab’s Performance section plots a running VM’s CPU, the memory used inside the guest, and disk reads and writes over the last five minutes. It measures only while the section’s switch “Measure CPU, Memory and Disk” is on and that VM’s Overview tab is open (off by default). CPU and disk are measured on the Mac; memory is measured inside a Linux guest. Nothing is saved.
- **Export and import**: export a stopped VM to one file (`.hanalima`) and import it as a new VM, on the same Mac or another Mac with HanaLima. Choose Export… from the sidebar’s context menu, or use the File menu. It works for Linux guests for Apple silicon on HanaLima’s driver or Lima’s vz. The file holds the disk and settings such as CPU, memory and the guest user. NICs other than NIC 0, shared folders, port forwards, provisioning and snapshots are left out. The file isn’t encrypted, so the disk’s contents travel as they are; the exporting Mac’s public key and the guest’s SSH host keys also stay in the guest. Importing on another Mac hasn’t been tested yet.
- **Settings editor**: CPUs, memory, disk size, NICs, shared folders and port forwards through a form, or the full `lima.yaml` with Lima's validation. Only the fields you change are written back. While a VM runs, its settings stay viewable (read-only), provisioning scripts included. Ready-made provisioning examples can be added in one click: basic tools, your dotfiles and public key, Docker Engine, an XDP development toolchain, Japanese locale and time zone, no automatic updates, a swap file, development languages (Go, Node.js, uv, rustup), a one-shot full upgrade, console auto-login, clipboard sharing for desktop guests, a Wi-Fi access point and a Wi-Fi client (for the simulated Wi-Fi below), and a gateway with an allow list (for the VM a guest-only network names as its router: NAT and DNS for the VMs behind it, letting through only the listed hosts) (tested on Ubuntu, Fedora and, where it applies, Alpine; the first four on Debian too; the gateway on Ubuntu and Alpine only; clipboard sharing and the two Wi-Fi examples on Ubuntu 26.04 only).
- **Keep the Mac's files out of reach**: Lima shares your home folder with every VM (read-only) by default, so a VM can read credentials such as `~/.ssh`. When creating a VM you can turn that off (`--mount-none`) — useful when the VM runs something you don't fully trust, such as an AI coding agent — and share just one work folder instead, writable or read-only, at the same path inside the VM. This hides files, not the network: through Lima's built-in user-mode network the VM can still reach the internet, your LAN and services listening on the Mac's `127.0.0.1` ([docs/06](docs/06-isolation-investigation.md), in Japanese). To cut the network off too, use the isolation profile of HanaLima's own driver (below).
- **Additional disks**: create, resize, delete and attach (`limactl disk`).
- **Disks on an external drive**: move a VM's disk (its largest file) to another drive to save space on your Mac, or choose that place when creating the VM. HanaLima checks the destination first (another volume, APFS, enough free space), keeps the disk sparse, refuses to start the VM while the drive is away or holds a different disk than the one that was moved, and deletes the moved disk along with the VM. Move it back anytime.
- **Storage usage**: where Lima keeps VMs, disks and downloaded images, the space each actually uses, which VM uses each downloaded image, cleanup of the images no VM uses (or the whole cache with `limactl prune`), each VM's snapshots, and the snapshots and moved disks left behind by VMs deleted with `limactl` directly, ready to delete.
- **Virtual networks without root**: NAT and host-only networks with your own subnet and DHCP reservations (fixed IPs), **bridged** networks to a host interface (e.g. `en0`), and **guest-only** networks: VMs only, with the Mac not on the segment at all (the helper switches frames between the VMs itself, with no vmnet, and its own DHCP names the helper as the DNS server, with the search domain `hanalima`, and hands out a default route only when the network names a “router”, a VM on that network, which then also comes second in the DNS list, for putting isolated VMs behind one VM that reaches the outside; the helper answers only for the VMs on that network (`lima-<name>`, bare or with `.hanalima`) and for the DNS aliases below, and refuses everything else, so a VM that also has NIC 0 keeps resolving the internet through Lima's user-mode network. Ubuntu, with systemd-resolved, resolves per link; Alpine with NIC 0 keeps cloud-init's resolv.conf, which lists only the user-mode DNS, so query the helper directly there, while an isolated Alpine VM uses the helper as its resolver. For the isolated VMs below, this is how they talk to each other). All served by a small helper (`hanalima-netd`), the first three on macOS 26 vmnet. No `sudo` and no socket_vmnet needed. A guest-only network can also be **Guest-only (L2)**: the helper only switches frames and answers no DHCP, no DNS and no ARP for an address of its own, so addresses come from a DHCP server in one of the VMs, from a device behind a USB Ethernet adapter passed to a VM, or from the guests' own settings. A guest-only network whose helper serves DHCP can limit the addresses it hands out to a range, such as `.100`–`.199`, leaving the rest of the subnet free for devices you set up by hand; fixed IPs may lie outside the range. Such a network can also have **DNS aliases**: bind a name to a MAC address, and the helper's DNS answers that name with the address the MAC currently leases, or with no address (not a refusal) while it has none. This names devices that don't announce a host name, and editing the MAC moves a name between a real device and a VM standing in for it. Real names such as `api.example.com` work too, but only for clients that ask the helper. Changing only the aliases takes effect without disconnecting the VMs. After you change or delete a network, VMs using it are told what to do: a running VM shows a Restart button, and a NIC left pointing at a deleted network is offered for removal before the next start. VMs whose helper is still an older build get the same restart mark when a network is saved or deleted.
- **Lima's classic networks**: VMs that use `lima:shared`, `lima:host` or `lima:bridged` (socket_vmnet, installed by following Lima's instructions) keep working and can be edited as usual. HanaLima itself doesn't install socket_vmnet; its own networks need no root.
- **Network map**: switch the Networks screen from the list to a map, with each network as a vertical line, each VM as a row, and a dot with its address wherever a NIC is on a network. **Check Traffic** in the toolbar pings from inside the running VMs over each NIC (to the gateway, the router, the other VMs and outside), and the results appear as marks on the dots ([docs/16](docs/16-network-map-design.md), in Japanese).
- **Watch a guest-only network and add faults**: see the frames on a guest-only network from the network's side, since HanaLima's helper relays every frame between its VMs. Select the network on the map for each NIC's frames per second and the frames dropped, by reason; **Record Packets…** saves all of its traffic to a pcap file (up to 64 MiB or 5 minutes; it holds the traffic's full contents). While it records, **View in Wireshark** streams the capture from its start into Wireshark on the Mac and keeps up as it grows (Wireshark.app needed; no names are looked up). **Start Mirror…** sends a copy of every frame on the network to one VM's NIC, so Wireshark, Zeek or Suricata in that VM can watch the traffic live; while mirroring, that NIC only receives. Where the helper serves DHCP, the map also lists each client's recent DHCP exchanges with the helper's answers, so a VM stuck at OFFER stands out. **Add a Fault…** puts a delay, a loss rate or a block on one VM's NIC or the whole network, for up to 30 minutes. Delay and loss apply to the frames delivered to the VM; a block drops frames both ways without sending any rejection, and the guest's link stays up. Use it to see how a program running in a guest handles a slow network or a peer that doesn't answer ([docs/17](docs/17-guest-only-observation.md), [docs/18](docs/18-guest-only-faults.md), in Japanese).
- **Simulated Wi-Fi** (macOS 27, since v0.31; [docs/35](docs/35-wireless-design.md), in Japanese): try weak signals and a busy channel without any Wi-Fi hardware. Make a Wi-Fi network on the Networks screen and connect VMs to it in their Settings tab. Each VM gets a wireless NIC that works with Linux's own driver and ordinary hostapd and wpa_supplicant.
  - Signal: in the **Adjust Signal…** window, a slider for each client changes the signal loss while the VMs stay connected. More loss makes the link slower, and then drops it. You can change one direction only, save the values, and see the signal and rate between each pair of VMs.
  - Shared air: the clients of a network take turns on one channel. When two send at once, each gets about half the speed.
  - Standards: 802.11a, b, g, n, ac and ax. One access point can send at 2.4 GHz and 5 GHz under one name, with a standard for each band. For a client, you set the bands and the newest standard it can use. Linux in the guest decides which signal it connects to. 5 GHz arrives weaker than 2.4 GHz. With clients of different standards in one network, take the speeds as a rough guide.
  - Who is connected how: the network's window lists the clients of each access point and band with their standards. A client's *Overview* tab shows the access point it uses and the other signals that reach it.
  - Over time: write losses and times in a YAML scenario, for example for a client that walks away and comes back, with small random changes if you like. A chart shows what you wrote, and a line across it shows where a scenario started in the app is. *Records of Scenarios* keeps when clients connected and disconnected, and exports to CSV.
  - Roaming: with two or more access points, a client can move from one to another while it keeps talking. The records show how long data stopped at each move, separately for each direction. That includes time in which there was nothing to send, so keep a ping or the like going; without data before or after the move, it says *Not measured*. Put all access point VMs on the same guest-only network, name their NIC on it (such as `lima0`) as `UPLINK` in the example, and give them the same SSID and password. Don't put the client VM on that network. For 802.11r, set `FAST_ROAMING=on` in the examples of both the access points and the client. Don't name a NIC on a bridged network as `UPLINK`: that would connect the simulated Wi-Fi to the Mac's LAN.
  - Setup: the provisioning examples *Wi-Fi Access Point* and *Wi-Fi Client* prepare the VMs. The access point is a VM too.

  In the terminal, `hanalima-wireless`, a command that comes with the app, does the same. As the examples come, the networks don't reach the Mac or real Wi-Fi, and the Mac's CPU limits the top speed. For 802.11n and newer, the bit rates and retries that `iw` shows in the guest are wrong; read them in HanaLima's window. A VM with a wireless NIC can't hibernate. It needs a Linux VM on HanaLima's driver, and is verified on Ubuntu 26.04 only.
- **Menu bar item**: every VM with its state, start/stop, and quick access to the console. Groups become submenus with their group-wide actions. HanaLima keeps running in the menu bar when the window is closed.
- **Check for updates**: when you are ready to update, choose Check for Updates… in the HanaLima menu or the menu bar item to see the newest release on GitHub and its notes. HanaLima never checks on its own or nags you. Download fetches the DMG and checks its SHA-256, Developer ID signature and notarization; Install and Relaunch replaces the app, starts the new one, and moves the old one to the Trash. The swap waits while VMs run on HanaLima's driver (the driver lives inside the app); Lima's vz and QEMU VMs can keep running. Only a copy in the Applications folder can update itself.
- **Start at login**: per-VM switch using `limactl autostart`.
- **Snapshots**: save the state of a stopped VM and return to it at any time. VZ VMs, which Lima can't snapshot (still the case in 2.3), use HanaLima's own snapshots: APFS clones of the disk, instant and taking space only as the disk changes. QEMU VMs use Lima's. On a VM running on HanaLima's driver, `limactl snapshot` (create, apply, delete, list) works on the same snapshots too, while the VM is stopped and with one-word tags. A snapshot can also become a new VM.
- **Create from an installer ISO**: Lima only boots cloud images, but HanaLima can start from a Linux installer ISO (arm64): it creates the VM with a blank disk, has HanaLima's driver (below) run the installer in its own window right into that disk (the installer is a separate process, so it carries on if you quit the app, which reconnects when reopened), and after a one-line fix-up in the installed OS hands the VM to Lima, which configures it like any other (user, SSH key, guest agent, shared folders, provisioning). Tested with Ubuntu Server 26.04; the install must end with cloud-init installed (the fix-up takes care of it on Ubuntu, Debian, Fedora and Alpine). Creates VZ (Lima) VMs; not for QEMU.
- **Rescue boot**: when Lima (SSH) can no longer reach a VM, say after a bad sshd change, HanaLima's driver (below) boots it with a screen and keyboard. Log in on the screen console, repair it, and hand it back with “Start with Lima”. The NIC is Lima's own user-mode network, so the internet and name resolution work (you can reinstall packages). An isolated VM stays isolated: since v0.31 its rescue boot has no network either. The VM keeps running if you quit the app, which reconnects when reopened. VZ Linux guests only. Lima locks the user’s password, so do this **before SSH breaks**, as insurance:
  1. In the Settings tab, under Provisioning, “Add from Examples…” → “Log In Automatically on the Consoles (Screen and Serial)”, then save.
  2. Start the VM once as usual (provisioning runs at Lima’s boot, which is when the auto-login lands in the guest).
  3. From then on, with the VM stopped, press the first-aid kit (Rescue Boot) in the toolbar and a logged-in shell appears on the screen.
- **HanaLima's own VM driver** (the default for new VMs): besides Lima's `vz` and `qemu`, a VM can run on `hanalima`, a [Lima external driver](docs/09-external-driver-investigation.md) (in Japanese) that HanaLima ships. Only the virtual machine itself runs in the driver's process; images, cloud-init, SSH, port forwarding and `limactl` stay Lima's. `vz` and QEMU remain a choice, and switching an existing VZ VM either way is one step in the Settings tab (the disk and EFI store are shared). Before switching to `vz`, remove what only this driver has: the fault disk, virtual I2C and GPIO, and simulated Wi-Fi.
  - **A two-way serial console**: the Console tab gets a “Serial” mode next to the shell, for reading and typing, a second way into a VM whose sshd is broken, besides the rescue boot (steps below).
  - **A screen window that can be closed and reopened** (“Open Screen” on the overview), and thumbnails without `limactl screenshot`. Desktop guests can share the Mac's clipboard (a setting in the Settings tab; the guest needs spice-vdagent), and the screen's menu can resize the guest's display to the window. The screen window goes full screen with the green button or Ctrl-Cmd-F (Globe-F), which stay with the Mac even when Mac shortcuts are sent to the guest; unless the display is resized to the window, the guest keeps 1920×1200 with black bars at the sides. To paste into a text console, use the Console tab.
  - **SSH over vsock**, with no network in between: built into guests with systemd 256 or later (Ubuntu 24.10+, Fedora 41+); on Alpine and older systemd, one boot with NIC 0 on lets HanaLima's boot script install a socat relay.
  - **Isolation profile**: turn off “NIC 0: Lima's user-mode NAT” and the VM loses its route through Lima to the internet, your LAN and the Mac's `127.0.0.1`; it reaches only what the NICs you add lead to (a HanaLima host-only or guest-only network). SSH, the guest agent and port forwarding work over vsock. “Create as an isolated VM” in the create sheet sets all of this with one switch, and “Boot with NIC 0 only the first time” removes NIC 0 at the first stop. Under isolation the driver turns off hostResolver and containerd (in memory only), marks eth0 optional and uses the guest-only network's DNS; the Settings and Overview tabs say so. apt/dnf can't get out, so provisioning is skipped.
  - **Pause and hibernate** ([docs/11](docs/11-pause-resume-investigation.md), in Japanese): stop a running VM and carry on later from where it was. Pause stops only the CPUs and keeps the memory, so it resumes at once. Hibernate saves the memory into the VM's folder and powers off, so the Mac gets the memory back and the driver's process ends; the next start resumes where the VM was, also after a Mac restart and from start at login. Either way the guest doesn't reboot, and Lima's time sync corrects its clock. Resuming from hibernation runs Lima's per-boot work (provisioning included) again. If the VM's settings or disks changed after it hibernated, it refuses to resume rather than pair the old memory with a changed disk, and asks whether to discard the saved state. A copy made with `limactl clone` while hibernated, and a VM renamed with `limactl rename` while hibernated, discard the saved state and boot afresh. The first hibernation on a Mac needs its screen unlocked (the key for the saved state is made then). Lima's `vz` has no way to pause, so `vz` VMs can't do either. Verified end to end on Alpine and Ubuntu LTS.
  - **USB devices from the Mac** (macOS 27, since v0.19; [docs/19](docs/19-usb-passthrough-investigation.md), in Japanese): pass a USB device plugged into the Mac, such as a USB memory stick, to a VM as a device, not as shared files. The guest finds it on its USB bus and gets `/dev/sdX`, so it can partition, format or read it raw. Give the device to HanaLima in the menu bar's **Virtual Machine Accessories** (“Use with HanaLima” for VMs started from HanaLima; VMs started from Terminal or at login show as “Unknown Application”, assigned again after each login), then choose which VM gets it on the **USB Devices** page in the sidebar (since v0.20): one VM for devices without a rule, and a VM per device, told apart by serial number or by the port it is plugged into. Changing a device's VM moves it while both VMs run (you are asked first if it is in use); a device whose VM is stopped is held, not given to another VM. While it is passed through the Mac can't use it; give it back with “Use with This Mac” (unmount it in the guest first) and the Mac mounts it again as if plugged in. The first time, macOS asks for access to removable volumes. The VM keeps the device across a pause and lets it go when it stops or hibernates. Apple devices and devices that stream video or audio (webcams, audio interfaces) can't be passed through: macOS's Virtualization.framework doesn't support them. Needs the released build: a build of your own (ad hoc) can't claim USB devices, which takes Apple's entitlement and provisioning profile. Verified with a USB stick on Ubuntu 26.04 and Alpine. USB Ethernet and Wi-Fi adapters have worked too, on the models we tried.
  - **A disk you can make fail** (macOS 27, since v0.27; [docs/27](docs/27-fault-disk-design.md) and [docs/28](docs/28-fault-disk-replay-design.md), in Japanese): an extra disk for finding out whether a database or a file system survives disk failures and sudden power loss. Add one to a VM in the Settings tab's *Fault Disk*; a Linux guest sees an ordinary virtio disk (you format and mount it in the guest). Then, in the **Faults** tab, choose what goes wrong:
    - Timed faults: I/O errors, a hang, or a delay of 1 to 10,000 ms per request. They end by themselves when their time is up.
    - A power cut: writes not yet flushed that are still in the disk's cache (up to 64 MiB) are dropped, and the whole VM is forcibly stopped. The disk can also lie until then, reporting flushes as successful without saving the writes, and you can set the chance that each 4 KiB block survives.
    - Bad sectors: unreadable, writes that are lost, or repaired when rewritten. Pick them by sector number or by the path of a file on ext4 in the guest. They stay across restarts.
    - Repeating a power cut (since v0.28): record which 4 KiB blocks in the cache were written back or dropped (their positions and the cut's conditions, not the guest's data), compare two records, and export or import them. Name the blocks to drop, or replay a record: the cut happens only if the same sectors are waiting in the cache; otherwise it is called off, and the VM and its writes stay. You can also keep the disk as the cut left it, before any recovery, and make test disks with the same contents from it. The VM must have been started with the driver of v0.28 or later. Since v0.29, the blocks of one file can also be decided by their place in the file, so a rewritten file that lands elsewhere on the disk gets the same decisions. This needs a VM started with the driver of v0.29 or later, and is set only through the driver's control socket, not in the app's form or MCP ([docs/28, chapter 10](docs/28-fault-disk-replay-design.md), in Japanese).

    A timed fault or a power cut starts at once, or after a number of successful writes or flushes. A scenario in YAML runs faults and waits in order, and what happened is kept in a record. A power cut can also lose unsaved changes on the boot disk, so use a VM you can afford to break. A VM set up with this disk can't hibernate, take or restore snapshots, be exported or be disposable. Verified on Alpine and Ubuntu LTS.
  - **Virtual I2C and GPIO** (macOS 27, since v0.30; [docs/30](docs/30-virtual-i2c-gpio-design.md), in Japanese): try Linux programs that use sensors and GPIO, without any hardware. *Virtual I2C and GPIO* in the Settings tab gives a VM simulated temperature sensors (TMP117) and GPIO lines; the guest sees an I2C bus and a GPIO chip, and uses them with Linux's own drivers. In the **Board** tab, while the VM runs:
    - Values: change a sensor's temperature, and set input lines high or low.
    - Traffic: see each I2C transfer and each change of a line, in a list and on a timeline. Pick a transfer to see its SDA and SCL waveforms (calculated, not measured). Export them all as JSON Lines or VCD.
    - Record and replay: a replay gives the recorded answers without any sensor. If the guest asks for something else, it stops and shows the difference.
    - Faults: failed transfers, replaced values and flipped bits, and lines that are stuck, inverted or bouncing.
    - Your own parts (since v0.31; [docs/33](docs/33-defined-i2c-parts-design.md), in Japanese): simulate another I2C part by writing its address, registers and measurements in a YAML file. A BME280 (temperature, humidity and pressure) comes with the app. Sliders change the measurements while the VM runs. Anything the definition doesn't cover fails, and the traffic list says why. When the real part arrives, keep the definition and switch to *Use Real Part*; **Compare with Simulation…** shows where a recording of the real part differs. Since v0.33 a definition can also describe a part that has no registers and takes commands instead, with the time a measurement takes: read too early and you get the value from before, as with the real part. A BH1750 (light) comes with the app. Verified on Ubuntu LTS.

    Real parts work too. Write the firmware that comes with the app to a Waveshare RP2040-Zero, wire I2C parts and GPIO lines to it, and connect it to the Mac with USB. Simulated sensors and real parts can share one bus, at different addresses. [docs/31](docs/31-usb-board-guide.md) (in Japanese) has the parts list and the steps. The RP2040-Zero is the only board supported.

    A VM with virtual I2C and GPIO can't hibernate, be exported or be disposable, and one that uses the board can't be paused either. On some Linux versions, stopping a program with Ctrl-C or kill while it waits for a real part can corrupt the guest's memory. Verified on Alpine and Ubuntu LTS; for real parts, with a second RP2040-Zero acting as the sensor (both guests) and a BME280 temperature, humidity and pressure sensor (Ubuntu LTS).
  - **A slower clock for a guest** (since v0.33; [docs/36](docs/36-slow-clock-design.md), in Japanese): run a guest's clock, timers and sleeps at 0.5, 0.25, 0.2 or 0.1 times the Mac's speed. Its CPU, disk and network keep their real speed, so to the guest they look 2 to 10 times faster. Use it to see how a program behaves on faster hardware, or whether a timeout comes from slow work or from waiting. Stop the VM and pick a *Clock Speed* in the Settings tab; it changes at the next start, and *Same as the Mac* undoes it.

    For Ubuntu and Fedora guests that have started once. Starting and stopping take longer. Time sync is off, so the guest's date falls behind the Mac's, and HTTPS can fail over certificate dates. The VM can't hibernate. Verified on macOS 27 with Ubuntu LTS and Fedora.
  - **Works as with Lima**: Rosetta (if the Mac has none, the VM boots without it and the driver's log says what to run; never installed for you), `lima:` networks (socket_vmnet shared/host/bridged, and user-v2 as NIC 0), and `limactl snapshot` (create, apply, delete, list; the same APFS-clone snapshots as the app; stopped VMs only, one-word tags).
  - **From the terminal's `limactl` too**: at every launch HanaLima places a link to its driver where Lima looks for drivers (`/opt/homebrew/lib/lima/` with Homebrew), when HanaLima is in an Applications folder. No `LIMA_DRIVERS_PATH`, no sudo. The driver exits on its own once no VM runs and the Lima process that started it is gone.
  - A Mac without HanaLima can't start these VMs (switch them to VZ first before moving them). Verified end to end on Alpine, Ubuntu LTS, Fedora and Debian.
  - To log in from the serial console:
    1. Add the “Log In Automatically on the Consoles (Screen and Serial)” example in the Settings tab, as for the rescue boot, and start the VM once — the images put no login on the serial port (`hvc0`), so without it the serial stays silent.
    2. Choose HanaLima's driver for the VM (at creation, or in the Settings tab while it is stopped).
    3. Start the VM and open the Console tab → “Serial”: a logged-in shell, with no SSH involved.
- **Copies**: copy a stopped VM in a moment (`limactl clone`, APFS clones). The copy gets a new name, host name, MAC addresses and SSH keys; a disk on an external drive is cloned on that drive. Each VM shows where it came from, its copies and a note.
- **Guest OS**: the Overview tab shows which OS a VM runs and its version, as read in the guest when the VM last became ready (Linux from os-release, macOS from `sw_vers`, FreeBSD from `freebsd-version`), with when it was read. **Check Now** reads it again, say after upgrading the OS in the guest. For VMs created from now on, the origin also shows the version the template had then (“template:ubuntu-lts (Ubuntu 24.04 LTS when created)”). A copy, and a VM whose snapshot was restored, start as not checked ([docs/20](docs/20-guest-os-design.md), in Japanese).
- **Rename**: rename a stopped VM. Its fixed IPs, snapshots, group, note and start at login carry over (HanaLima writes the NICs' current MAC addresses into `lima.yaml` first, since Lima derives them from the VM's folder); the host name becomes `lima-<new name>` at the next start ([docs/15](docs/15-rename-design.md), in Japanese).
- **Screen thumbnails** (VZ VMs with a display, and VMs on HanaLima's driver, through the driver): a live view of the VM's screen on the overview.
- **Logs**: the host agent log and serial consoles, followed live, with search.
- **When a start goes wrong** (since v0.33): Lima waits up to 10 minutes for a VM to get ready. If the VM stops meanwhile, or its boot doesn't seem to move, HanaLima says so and offers **Start Over**. If the wait runs out while the VM is still booting, HanaLima shows that it is still getting ready, and what it waits for, instead of an error. A VM with one CPU, a QEMU VM and a guest other than Linux aren't checked for a boot that doesn't move.
- **Provisioning**: edit the scripts and data files Lima applies on every boot. **Run now** runs an entry or an example in the running VM without saving and shows the output. **Run only once** turns a script into a one-shot: it leaves a stamp on success and later starts skip it (a failure retries at the next start; “Run Again” resets it).
- **Ansible from your Mac**: pick a playbook for a VM and run it from the Settings tab; the output streams into a sheet. HanaLima writes an inventory that sends ssh through Lima's `ssh.config` (group `[hanalima]`, host `lima-<name>`) and runs your `ansible-playbook` (`brew install ansible` or `pip install ansible`) in the playbook's folder, so roles and `ansible.cfg` next to it apply. `become` works without setup (Lima gives you passwordless sudo). The same inventory works from the terminal: `ansible-playbook -i ~/Library/Application\ Support/HanaLima/ansible/inventory.ini …`.
- **AI through MCP** (experimental, since v0.15): HanaLima offers its operations to AI as eleven MCP tools (`inspect`, `plan`, `apply`, `vm`, `exec`, `job`, `capture`, `usb`, `fault`, `wireless`, `delete`). Turn on *Accept Operations from AI* in Settings, load `~/.hanalima/mcp.json` (HanaLima writes it at every launch) in your MCP client, and ask for a lab in a sentence or a sketch. The AI keeps what you wrote, decides what you didn't (an OS, sizes, names, a free subnet) and lists those choices, and asks you when something can't be built, with a way that can. `plan` checks the declaration and changes nothing; `apply` creates guest-only networks and new VMs (or attaches new VMs to a guest-only network that exists, by DHCP), starts them in order, and checks from inside the guests what applies: that the default route goes to the router, and that the router, the neighbours by name and (if you name a host) the outside answer. A declaration can also give a VM bundled provisioning examples and port forwards from the Mac's `127.0.0.1` to a guest TCP port. Planning the same declaration again reuses a VM or network only when it still matches the declaration and its settings are as they were when it was made. Since v0.18 the AI can also read the network map, your last reachability checks and a guest-only network's frame counters and faults, read a VM's logs from its last start to find out why it didn't start, and copy a stopped VM. Since v0.33 it can set how fast a stopped VM's clock runs. Since v0.26 the AI can see the USB devices you gave to HanaLima and ask to send one to a VM, or to detach it and attach it again; start and stop a packet capture on a guest-only network (it gets only the counts); and give a VM in a declaration a script that runs as root at every boot. For example, after you give a USB Wi-Fi adapter to HanaLima, you can ask for a captive portal lab and join it from your iPhone. Since v0.27 the AI can build a VM with a disk you can make fail, start faults on it and read the results from the record: ask it, for example, to test whether a database survives a power cut. Since v0.28 it can also record a power cut, replay it and compare two records. Since v0.32 the AI can build a simulated Wi-Fi network with its access points and clients, change the signal loss, run a signal scenario and read from the record when a client moved and for how long data stopped: ask it, for example, to test whether your program survives a phone moving between two access points. On a Wi-Fi network that is yours, or that one of your VMs uses, every change waits for you in the app. The AI can't connect an existing VM to a Wi-Fi network. Every USB change and every capture start waits for you in the app, also for VMs the AI made, as does starting a power cut on a VM with a USB device attached; and giving a device to HanaLima in Virtual Machine Accessories stays your step. HanaLima calls no AI and holds no API key. VMs the AI made it may run on its own, with two exceptions that wait for you in the app: every build that makes a VM with NIC 0 (Lima's user-mode network, which reaches your Mac and your LAN), and every operation on a VM you have since given a shared folder or another network. Operations on your VMs, attaching to your networks, and snapshot restores wait until you allow them in the app (a copy of your VM stays yours), and the AI can't delete what it didn't make. No sudo, and no bridges from AI. Design in [docs/14](docs/14-mcp-design.md) (in Japanese).
- **English and Japanese UI**: follows your macOS language.

## Requirements

- macOS 26 or later (developed on macOS 27). The released app is for Apple Silicon only
- [Lima](https://lima-vm.io/) 2.3 or later, from Homebrew
- To build: Xcode 27 or later (the driver uses the macOS 27 SDK), including the Metal Toolchain (required by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm))

## Quick Start

1. Install Lima and the additional guest agents:

   ```bash
   brew install lima lima-additional-guestagents
   ```

2. Download `HanaLima-<version>.dmg` from [Releases](https://github.com/izawa/HanaLima/releases/latest), open it, drag **HanaLima** into **Applications**, and launch it. It is signed with Developer ID and notarized, so it opens without a warning. To build it yourself instead, see [Building from source](#building-from-source).

3. Click **＋ New VM** at the bottom of the sidebar and create a VM. The template is preset to Ubuntu LTS (`ubuntu-lts`); you can pick another, such as `alpine`. New VMs run on HanaLima's driver by default. The first start downloads the OS image.

To use a fixed IP or a bridged network, open **Networks** in the sidebar, create a network with **＋**, then choose **Add NIC** in the Network section of the VM's **Settings** tab. The buttons at the top of the Networks screen switch between the list and the map.

### Building from source

1. Install the Metal Toolchain for Xcode, if you haven't already:

   ```bash
   xcodebuild -downloadComponent MetalToolchain
   ```

2. Clone and build. The script builds `build/HanaLima.app` and signs it ad hoc for your Mac (everything works except passing USB devices to a VM, which needs the released build):

   ```bash
   git clone https://github.com/izawa/HanaLima.git
   cd HanaLima
   scripts/build-app.sh release
   ```

3. Launch it:

   ```bash
   open build/HanaLima.app
   ```

   Or install it into `/Applications` (quits a running HanaLima first) and launch it from there:

   ```bash
   scripts/make-app.sh --install --open
   ```

### Language

HanaLima shows its UI in Japanese when Japanese is your preferred language, and in English otherwise. To use a different language for HanaLima only, choose it under System Settings → General → Language & Region → Applications, or launch it once with:

```bash
open -a HanaLima --args -AppleLanguages '(en)'
```

## How it works

HanaLima does not link Lima's Go code. It drives the `limactl` CLI, Lima's public interface, and reads its JSON output (`limactl list --format json`, `limactl watch --json`). Changes to `lima.yaml` go through `limactl edit`, so Lima validates them.

Virtual networks are provided by `hanalima-netd`, a helper bundled in the app. Each network is registered as a per-user LaunchAgent with socket activation. A VM attaches with Lima's `networks: - socket: <path>` (the socket_vmnet protocol), and the helper relays its frames to a vmnet network (NAT/host-only) or a bridged vmnet interface, or, for a guest-only network, switches frames between the VMs itself with no vmnet. For a simulated Wi-Fi network, the same helper works out whether each frame arrives and how long it takes. The helper needs no root, only the `com.apple.security.virtualization` entitlement, which `scripts/build-app.sh` applies. Networks keep working when the app is not running, including for VMs started with plain `limactl start`. A guest-only network's helper also counts each VM's frames, records packet captures and applies faults, told what to do over a second socket (`<name>.ctl.sock`, your user only); it keeps its DHCP leases in a file and reads them back when it restarts.

| Path | Purpose |
|---|---|
| `Sources/LimaKit` | `limactl` wrapper (no UI dependencies) |
| `Sources/NetworkKit` | Virtual network definitions, LaunchAgent management, DHCP helpers |
| `Sources/hanalima-netd` | Network helper (Lima socket ⇄ vmnet relay / guest-only switch / the air of simulated Wi-Fi) |
| `Sources/WirelessKit` | Making and changing simulated Wi-Fi networks and connecting VMs, shared by the app and the command |
| `Sources/hanalima-wireless` | The command for simulated Wi-Fi networks (in the app's `Contents/Helpers`) |
| `Sources/AgentKit` | The parts of the MCP tools that need no UI: reading a lab's declaration and planning it, and the network map |
| `Sources/MCPKit` | MCP: JSON-RPC, the tool catalog, the socket to the app |
| `Sources/hanalima-mcp` | The helper an MCP client starts; it relays tool calls to the app |
| `Sources/HanaLima` | SwiftUI app |
| `Driver/` | Lima external driver `lima-driver-hanalima` (vmType `hanalima`) |
| `Firmware/` | Firmware for the RP2040-Zero that connects real I2C parts and GPIO |
| `Resources/I2CParts/` | The I2C part definitions that come with the app (YAML) |
| `Prototypes/` | Experiments, including reproductions of macOS bugs |
| `docs/` | Design notes and investigation logs (in Japanese) |

Files HanaLima creates:

- `~/Library/Application Support/HanaLima/` — `networks.json`, the installed helper, network sockets and DHCP leases, packet captures (`Captures/`), simulated Wi-Fi networks (`wireless/`), the order of VM groups (`groups.json`), which VM gets which USB device (`usb-routes.json`), the Ansible inventory (`ansible/`)
- `~/Library/LaunchAgents/org.izawa.HanaLima.net.<name>.plist` — one per virtual network; `org.izawa.HanaLima.wireless.<UUID>.plist` for simulated Wi-Fi
- `~/Library/Logs/HanaLima/` — helper logs
- `~/.hanalima/` — MCP: the socket to the app, `mcp.json`, the record of what the AI made and its jobs, and a log of the calls (the arguments and results themselves are not kept)
- `<prefix>/lib/lima/lima-driver-hanalima` (`/opt/homebrew/lib/lima/` with Homebrew) — a link to the VM driver in the app, placed at every launch

Lima's own files (`~/.lima`, the image cache in `~/Library/Caches/lima`, and `~/Library/LaunchAgents/io.lima-vm.autostart.<name>.plist` for start at login) are managed by `limactl`. **Storage → Usage** in the sidebar shows them.

## Known issues

- macOS 27's vmnet (27.0.1 and 27.2.1) has bugs that HanaLima works around. In particular, reusing a vmnet network after its interface stopped can take over a bridged interface's `bridge100` and remove the Mac's own IPv4 address (reported to Apple as FB25122122). HanaLima never reuses networks, but other virtualization tools running at the same time might. The address doesn't come back on its own, and `ipconfig getifaddr en0` keeps showing the old one, so check with `ifconfig en0`. If your Mac has lost its IPv4 address, renew DHCP in System Settings (or run `sudo ipconfig set en0 DHCP`) or restart. Details: [docs/02-networking-investigation.md](docs/02-networking-investigation.md).
- Lima limits two features: Lima's snapshots work only for QEMU VMs, still in 2.3 (HanaLima operates on them while the VM is stopped, because live snapshots fail silently with 9p shares; VZ VMs get HanaLima's own), and HanaLima shows screen thumbnails only for VZ VMs with a display whose window is open. Lima 2.3 can also capture a QEMU VM's screen, which HanaLima doesn't use yet. VMs on HanaLima's driver are not limited this way: `limactl snapshot` and thumbnails work through the driver.
- Bridging to Wi-Fi works on our network (tested with a VM getting a LAN address over `en1`), but some access points refuse frames from more than one MAC address per client; if a VM on a Wi-Fi bridge gets no address, try a wired interface.

## Uninstalling

In the app, first switch any VMs on HanaLima's driver to VZ in the Settings tab (they can't start without the driver) and delete the HanaLima networks and the simulated Wi-Fi networks (this unregisters their LaunchAgents), then remove the app, its data and the link to the driver (`/opt/homebrew/lib/lima/` with Homebrew):

```bash
rm -rf ~/Library/Application\ Support/HanaLima ~/Library/Logs/HanaLima ~/.hanalima /opt/homebrew/lib/lima/lima-driver-hanalima
```

If a network's LaunchAgent is still registered, unload it with `launchctl bootout gui/$(id -u)/org.izawa.HanaLima.net.<name>` (`org.izawa.HanaLima.wireless.<UUID>` for simulated Wi-Fi) and delete its plist from `~/Library/LaunchAgents`. Your Lima VMs in `~/.lima` are not touched.

## Development

```bash
scripts/build-app.sh                                  # debug build of build/HanaLima.app
swift test --skip EndToEnd --skip DaemonTermination   # unit tests (no VMs, a few seconds)
HANALIMA_E2E=1 swift test --filter <Suite>            # end-to-end tests with real VMs
```

End-to-end tests create VMs named `hanalima-e2e-*` and temporary networks, and remove them afterwards. Run `scripts/build-app.sh` first for the network tests (they need the entitlement-signed helper). `BridgeEndToEndTests` puts a host interface into a bridge, so it only runs when you name the interface: `HANALIMA_E2E_BRIDGE=en0`.

If the build fails because `metal` cannot be found after a restart, run `swift package clean` and build again.

`scripts/release.sh` builds the notarized DMG for a release (maintainers only: it needs the Developer ID certificate and notarytool credentials in the keychain; `--no-notarize` stops after signing). The whole release procedure, up to GitHub Releases, is in [docs/13](docs/13-release.md) (in Japanese).

### Localization

The UI is available in English and Japanese. Source strings are Japanese; the English translations live in the String Catalog `Resources/Localizable.xcstrings` (Xcode can open it). Since the app is built with SwiftPM, strings are extracted by the Swift compiler through a script:

```bash
scripts/update-strings.sh    # extract strings from Sources/ and merge them into the catalog
scripts/check-strings.py     # list Japanese literals that won't be translated
```

Text passed to SwiftUI as a literal (`Text("…")`, `Button("…")`) is localized automatically. Strings built in code need `String(localized: "…")`. `LabeledContent(_:value:)` takes a plain String; use `LabeledContent("…") { Text("…") }` instead.

Design decisions and their reasons are in [docs/04-design.md](docs/04-design.md).

## Contributing

Issues and pull requests are welcome, in English or Japanese. For larger changes, please open an issue first to discuss the approach.

## License

HanaLima is released under the [MIT License](LICENSE).

It uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) and [Yams](https://github.com/jpsim/Yams) (MIT). Lima (Apache License 2.0) is not included; HanaLima runs the `limactl` installed on your Mac.

## Author

Yukimitsu IZAWA — [izawa@izawa.org](mailto:izawa@izawa.org)
