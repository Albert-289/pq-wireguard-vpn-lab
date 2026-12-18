# Part 4: Using it for real - a Raspberry Pi as a travel-VPN box

> **Fake credentials only.** Every login in this section is the made-up `user=albert password=letmein`.
> No real keys, passwords or home addresses belong in this repo (see [Security notes](#security-notes)).

## What this shows

A Windows 11 laptop with **no VPN software** plugs into the Ethernet port of a Raspberry Pi 3 B+.
The Pi holds a WireGuard tunnel to lab router R2. The tunnel is keyed with an **ML-KEM-768** secret that is
loaded as WireGuard's preshared key. The laptop reaches Host B (`192.168.20.10`) through the Pi.
On the Pi's Wi-Fi side only scrambled UDP is visible.

```mermaid
flowchart LR
  L["Laptop<br/>10.42.0.x"] -- "Ethernet" --> P["Raspberry Pi<br/>eth0 10.42.0.1<br/>wglab 10.255.1.2"]
  P -- "Wi-Fi: WireGuard UDP<br/>+ ML-KEM key" --> PC["PC<br/>VirtualBox NAT forward"]
  PC --> VM["Lab VM<br/>DNAT"]
  VM --> R2["R2<br/>wg1 10.255.1.1"]
  R2 --> HB["Host B<br/>192.168.20.10"]
```

| Item | Pi | R2 |
|---|---|---|
| WireGuard interface | `wglab` | `wg1` |
| Tunnel address | `10.255.1.2/30` | `10.255.1.1/30` |
| UDP port | random (no `ListenPort` set) | `51830` |
| Allowed IPs | `10.255.1.1/32`, `192.168.20.0/24` | `10.255.1.2/32` |
| Keepalive | every 25 s | - |

The lab's own tunnel (`wg0`, UDP 51820) is not touched. This tunnel uses a separate interface, port, subnet and keys.

**Path of the Pi's packets:** Pi (Wi-Fi) -> PC UDP 51830 (VirtualBox NAT port forward `pi-lab`) -> lab VM UDP 51830
-> `iptables` DNAT -> R2 `172.20.20.4:51830`. A MASQUERADE rule makes R2 see the VM's bridge address, so its replies
leave through its management interface instead of its WAN default route.

## Requirements

- The lab from the earlier parts (containerlab lab `pqvpn`) deployed and running.
- Raspberry Pi 3 B+ with Raspberry Pi OS Lite 64-bit (Debian 13 "trixie"). Tested with OpenSSL 3.5.10 (lists ML-KEM-512/768/1024) and `wireguard-tools` 1.0.20210914.
- A laptop with an Ethernet port (tested: Windows 11).
- The PC that hosts the lab VM, with permission to add one VirtualBox port-forward and one Windows Firewall rule.

## One-time setup

1. **Pi:** flash the OS, enable SSH, set hostname `pi-lab`, join Wi-Fi, then `sudo apt install wireguard-tools`.
   Confirm OpenSSL lists ML-KEM before going further.
2. **PC, VirtualBox:** on the lab VM (NAT adapter) add a port-forward rule named `pi-lab`:
   protocol UDP, Host IP blank, Host Port `51830`, Guest Port `51830`.
3. **PC, Windows Firewall** (PowerShell as Administrator). Replace the subnet with your home LAN:
   ```powershell
   New-NetFirewallRule -DisplayName "PQ lab WireGuard 51830" -Direction Inbound -Protocol UDP -LocalPort 51830 -Action Allow -Profile Private -RemoteAddress <home-LAN-subnet>
   ```
4. **Key pairs** (one on the Pi, one on R2):
   ```bash
   wg genkey | tee lab.key | wg pubkey > lab.pub
   ```
5. **ML-KEM exchange.** R2 makes the key pair and sends its public key to the Pi. The Pi encapsulates and sends the
   ciphertext back. R2 decapsulates. Both sides now hold the same 32-byte secret:
   ```bash
   # R2
   openssl genpkey -algorithm ML-KEM-768 -out kem.key
   openssl pkey -in kem.key -pubout -out kem.pub
   # Pi (needs R2's kem.pub)
   openssl pkeyutl -encap -pubin -inkey r2_kem.pub -out kem.ct -secret kem.ss
   # R2 (needs the Pi's kem.ct, 1088 bytes)
   openssl pkeyutl -decap -inkey kem.key -in kem.ct -secret kem.ss
   # both sides: the WireGuard preshared key is the secret in base64
   base64 -w0 kem.ss > psk
   ```
6. **Save R2's keys outside the repo** so a lab redeploy cannot lose them:
   copy `r2.key` and `psk` to `~/pq-lab-secrets/pi/` on the VM (`chmod 700` the folder, `chmod 600` the files).
7. **Pi tunnel config**, `/etc/wireguard/wglab.conf`, mode 600 (replace the placeholders; never commit this file):
   ```ini
   [Interface]
   Address = 10.255.1.2/30
   PrivateKey = <Pi private key>

   [Peer]
   PublicKey = <R2 public key>
   PresharedKey = <contents of psk>
   AllowedIPs = 10.255.1.1/32, 192.168.20.0/24
   Endpoint = <PC-LAN-IP>:51830
   PersistentKeepalive = 25
   ```
   `wg-quick` adds the route to `192.168.20.0/24` from `AllowedIPs`. It is deliberately **not** enabled at boot.
8. **Laptop gateway on the Pi:** NetworkManager "shared" mode gives the laptop an address by DHCP and masquerades its
   traffic:
   ```bash
   sudo nmcli connection add type ethernet ifname eth0 con-name lab-lan ipv4.method shared ipv6.method ignore
   sudo nmcli connection modify lab-lan connection.autoconnect-priority 10
   sudo nmcli connection up lab-lan
   ```
   The Pi's `eth0` becomes `10.42.0.1/24`.

## Quick start (every session)

Order matters: the Pi goes last, so it connects to an R2 that is already ready.

```bash
# lab VM, from ~/pq-vpn-lab
./pi-door.sh up      # DNAT + MASQUERADE + DOCKER-USER accept for UDP 51830 (looks up R2's IP itself)
./pi-r2.sh up        # builds wg1 on R2 from the saved keys
```
```bash
# Pi
sudo wg-quick up wglab
```

Check:
```bash
# Pi
ping -c 2 -W 2 192.168.20.10
```
```powershell
# laptop
ping -n 2 -w 1000 192.168.20.10
```

**Send the fake login** from the laptop to Host B. Start a one-shot listener on the VM first:
```bash
sudo docker exec -it clab-pqvpn-hostb sh -c 'nc -l -p 9000 || nc -l 9000'
```
Then in laptop PowerShell, as one line:
```powershell
$c=[Net.Sockets.TcpClient]::new("192.168.20.10",9000);$w=[IO.StreamWriter]::new($c.GetStream());$w.WriteLine("user=albert password=letmein");$w.Flush();$c.Close()
```
Host B prints `user=albert password=letmein`. The listener exits after one connection, so restart it before each try.

## See it on the wire

Two windows on the Pi, started just before the laptop sends:
```bash
# cable side: the login is readable
sudo tcpdump -i eth0 -n -A -c 10 tcp port 9000
# Wi-Fi side: the same connection, scrambled
sudo tcpdump -i wlan0 -n -A -c 10 udp port 51830
```
The cable side shows `user=albert password=letmein` in clear text. The Wi-Fi side shows only WireGuard UDP packets
whose sizes match WireGuard framing, with no readable text. Encryption hides the message, not who is talking,
when, or how much.

## Teardown (end of a session)

```bash
# Pi
sudo wg-quick down wglab
# lab VM
./pi-r2.sh down
./pi-door.sh down
```
With the tunnel down, the laptop can no longer reach Host B (its ping times out).

## Full cleanup (undo everything this part added)

| Where | What |
|---|---|
| Pi | `sudo wg-quick down wglab`, then remove `/etc/wireguard/wglab.conf`, `lab-pi.key`, `lab-pi.pub`, `lab-pi.psk` |
| Pi | `shred -u /tmp/kem.ct /tmp/kem.ss /tmp/r2_kem.pub` |
| Pi | `sudo nmcli connection delete lab-lan` |
| Lab VM | `./pi-r2.sh down` and `./pi-door.sh down` (the three `iptables` rules and `wg1` are removed) |
| Lab VM | delete `~/pq-lab-secrets` |
| PC, VirtualBox | delete the `pi-lab` port-forward rule |
| PC, Windows | `Remove-NetFirewallRule -DisplayName "PQ lab WireGuard 51830"` |

## Troubleshooting and challenges

| Symptom | Cause | Fix |
|---|---|---|
| Packets from the Pi never reached the lab VM, although the port forward existed | Windows Firewall blocked inbound UDP 51830 on the Private network profile | Added the inbound rule above. `tcpdump -i enp0s3 -n udp port 51830` on the VM then showed the Pi's packets. |
| A packet from the PC itself reached the VM but looked like it came from `10.0.2.2` | That is the VirtualBox NAT address used only for the PC's own loopback test | LAN traffic arrives with its real source. Use the Pi, not the PC, for the real test. |
| R2 could not reply to the Pi | R2's default route points out its WAN interface | MASQUERADE on the VM so R2 sees `172.20.20.1` and replies out its management interface. Confirmed with `tcpdump` on the bridge and the veth. |
| Pi `eth0` had no IPv4 after creating `lab-lan` | A competing `netplan-eth0` DHCP profile won | `connection.autoconnect-priority 10` on `lab-lan`, then `nmcli connection up lab-lan` |
| Laptop got no address at first | The DHCP lease had not been requested yet | Replug the cable or renew the lease. It received `10.42.0.34`. |
| PowerShell: "You cannot call a method on a null-valued expression" | A typo in `System.Net.Sockets.TcpClient` and three commands run together without `;` | Use the one-line version above |
| `Test-NetConnection` showed `TcpTestSucceeded : False` while ping worked | No listener on Host B (and a probe would use up the one-shot listener) | Start the `nc` listener first, then send the login |
| Laptop ping times out and `wg show wglab` says `Unable to access interface: No such device` | The tunnel was never brought up (or was torn down) | Follow the Quick start order |
| Everything above vanished after a reboot | The `iptables` rules and WireGuard interfaces live in memory | `pi-door.sh`, `pi-r2.sh` and `wg-quick` rebuild them in three commands |
| Pi tunnel silent after R2's `wg1` was rebuilt | The Pi still held the old session | Restart the Pi's tunnel: `sudo wg-quick down wglab && sudo wg-quick up wglab` |
| First ping replies were lost right after recreating the tunnel (the "after" ping showed 3 of 4 replies) | The tunnel had only just been recreated and started passing traffic while the ping was already running | Wait a few seconds after bringing the tunnel up, then ping again |

## Security notes

- The ML-KEM-768 secret is loaded as WireGuard's preshared key, so the session keys also depend on a quantum-resistant secret.
  **Peer authentication is still classical (Curve25519).**
- The secret is created once and reused until you re-key by hand. There is no automatic rotation. Rosenpass is the
  natural next step. It runs alongside WireGuard and refreshes the preshared key regularly.
- Never commit private keys, preshared keys, `wglab.conf`, `~/pq-lab-secrets`, or the generated `clab-pqvpn/` folder.
  Add them to `.gitignore`.
- Never run `wg showconf` or `wg show <interface> preshared-keys` on camera or in screenshots. Plain `wg show` hides
  private and preshared keys but still prints the endpoint address.
