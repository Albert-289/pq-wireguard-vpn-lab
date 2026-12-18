# Post-Quantum WireGuard VPN Lab

CSN 150 final project. A small, self-contained lab that builds **one VPN tunnel three different ways** and asks one question at every stage:

> **What can an outside observer, such as the ISP, see?**

| Stage | Tunnel | What the ISP can see |
|---|---|---|
| 1 | **GRE** (wrapped, not encrypted) | The whole conversation, in clear text, including a login |
| 2 | **WireGuard** (encrypted) | Only UDP packets: who talks to whom, and when, but no content |
| 3 | **WireGuard + ML-KEM key** (encrypted, with a post-quantum key added) | The same as stage 2. The difference is not on the wire: recorded traffic is meant to stay protected even if today's public-key cryptography is broken later |

Stage 3 is described as **quantum-resistant**, never "quantum-proof". Read [What stage 3 does and does not give you](#what-stage-3-does-and-does-not-give-you) before relying on it.

A fourth part shows the idea on real hardware: a **Raspberry Pi 3 B+** acts as a travel-VPN box for a laptop that has no VPN software. See [docs/pi-travel-vpn.md](docs/pi-travel-vpn.md).

> **Fake credentials only.** Every login in this repository and in the demos is the made-up `user=albert password=letmein`. No real keys, passwords or home addresses are stored here.

---

## Contents

1. [The lab](#the-lab)
2. [What is in this repository](#what-is-in-this-repository)
3. [Requirements](#requirements)
4. [Step 0: build the image and deploy the lab](#step-0-build-the-image-and-deploy-the-lab)
5. [Stage 1: GRE](#stage-1-gre-wrapped-not-encrypted)
6. [Stage 2: WireGuard](#stage-2-wireguard-encrypted)
7. [Stage 3: WireGuard with an ML-KEM key](#stage-3-wireguard-with-an-ml-kem-key)
8. [Part 4: the Raspberry Pi travel-VPN box](#part-4-the-raspberry-pi-travel-vpn-box)
9. [Part 5: the same three jobs on Cisco and Arista](#part-5-the-same-three-jobs-on-cisco-and-arista)
10. [Troubleshooting and challenges](#troubleshooting-and-challenges)
11. [What stage 3 does and does not give you](#what-stage-3-does-and-does-not-give-you)
12. [Clean up](#clean-up)
13. [Resources](#resources)

---

## The lab

Two private networks, each behind its own router, joined by a third router that stands in for the internet. The ISP router is the **observer**: every capture in this project is taken on its link to R1 (`isp:eth1`). Its setup never changes between stages.

```mermaid
flowchart LR
  HA["Host A<br/>192.168.10.10"] --- R1["R1<br/>192.168.10.1<br/>WAN 203.0.113.1/30"]
  R1 --- ISP["ISP (observer)<br/>203.0.113.2 / 198.51.100.1"]
  ISP --- R2["R2<br/>WAN 198.51.100.2/30<br/>LAN 192.168.20.1"]
  R2 --- HB["Host B<br/>192.168.20.10"]
```

| Node | Interface | Address |
|---|---|---|
| Host A | eth1 | 192.168.10.10/24 (gateway 192.168.10.1) |
| R1 | eth1 / eth2 | 192.168.10.1/24 / 203.0.113.1/30 |
| ISP | eth1 / eth2 | 203.0.113.2/30 / 198.51.100.1/30 (no default route) |
| R2 | eth1 / eth2 | 192.168.20.1/24 / 198.51.100.2/30 |
| Host B | eth1 | 192.168.20.10/24 (gateway 192.168.20.1) |
| Tunnel (all stages) | R1 / R2 | 10.255.0.1/30 / 10.255.0.2/30 |

The two WAN links use the reserved documentation ranges `203.0.113.0/24` and `198.51.100.0/24`, and the LANs use RFC 1918 private addresses, so nothing in the lab collides with a real network.

## What is in this repository

```
lab/        Dockerfile, containerlab topology (topology.clab.yml) and its diagram layout
scripts/    kem.sh (ML-KEM exchange), show.sh (status table), pi-door.sh and pi-r2.sh (Pi part)
configs/    wglab.conf.TEMPLATE (Pi side, placeholders only)
docs/       pi-travel-vpn.md (the Raspberry Pi write-up) and docs/images (screenshots)
```

| Script | What it does |
|---|---|
| `scripts/show.sh` | Prints one table with every node's addresses, default gateway, tunnel interface and route. In stage 3 it adds **+KEM key** when both routers hold the same preshared key, or **+wrong key** when they do not. `show.sh.stage1` and `show.sh.stage2` are the simpler versions used while recording those stages |
| `scripts/kem.sh` | R2 makes an ML-KEM-768 key pair, R1 encapsulates a random secret to R2's public key, R2 decapsulates it, and both routers end up with the same 32-byte secret. It writes that secret, base64-encoded, to `/root/psk` on both routers, and creates one deliberately wrong key (`/root/psk_bad`) for the failure test |

## Requirements

Everything in stages 1 to 3 runs on one Linux machine. This lab was built on an Ubuntu VM in VirtualBox.

- Docker and [containerlab](https://containerlab.dev/) (built with 0.83.0)
- Wireshark, optional. The captures here use Wireshark through the Containerlab VS Code extension, but `tcpdump` inside the ISP container gives the same view
- OpenSSL **3.5 or newer** inside the lab image, because ML-KEM was added in 3.5. The `Dockerfile` uses `debian:trixie-slim`, which ships a new enough OpenSSL. Check with `docker run --rm pq-lab:1.0 openssl version`

## Step 0: build the image and deploy the lab

The `Dockerfile` installs the few tools the routers and hosts need (`iproute2`, `tcpdump`, `netcat-openbsd`, `wireguard-tools`, `openssl`, `iputils-ping`, `traceroute`).

```bash
docker build -t pq-lab:1.0 lab/
sudo containerlab deploy -t lab/topology.clab.yml
```

The topology sets every address and route when the lab starts. Containers are named `clab-pqvpn-<node>`, for example `clab-pqvpn-r1`.

Open a shell in each node you need. This is a good point to give each one a short prompt so a screenshot shows which node you are in:

```bash
docker exec -it clab-pqvpn-r1 sh        # then: PS1='R1# '
docker exec -it clab-pqvpn-r2 sh        # then: PS1='R2# '
docker exec -it clab-pqvpn-hosta sh
docker exec -it clab-pqvpn-hostb sh
```

**To capture as the ISP**, either use Wireshark on `isp:eth1` or run this in a fifth terminal:

```bash
docker exec clab-pqvpn-isp tcpdump -i eth1 -n -A
```

> The tunnel configuration in the next sections lives **only inside the running containers**. There are no bind mounts, so redeploying the lab wipes it. If you redeploy, run the stage commands again.

---

## Stage 1: GRE (wrapped, not encrypted)

**Goal:** show what the ISP sees when the VPN only wraps packets and does not encrypt them.

### 1. Before any tunnel, nothing crosses

From Host A:

```bash
ping -c 4 192.168.20.10
```

The replies are `Destination Net Unreachable`, sent by the ISP (`203.0.113.2`). The ISP has no route to either private network, which is how a real internet behaves with private addresses.

![Stage 1: no tunnel yet, the ISP answers "Destination Net Unreachable"](docs/images/01-stage1-no-tunnel.png)

### 2. Build the GRE tunnel

On **R1**:

```bash
ip link add gre1 type gre local 203.0.113.1 remote 198.51.100.2 ttl 64
ip addr add 10.255.0.1/30 dev gre1
ip link set gre1 mtu 1476 up
ip route add 192.168.20.0/24 via 10.255.0.2
```

On **R2** (the mirror image):

```bash
ip link add gre1 type gre local 198.51.100.2 remote 203.0.113.1 ttl 64
ip addr add 10.255.0.2/30 dev gre1
ip link set gre1 mtu 1476 up
ip route add 192.168.10.0/24 via 10.255.0.1
```

The MTU is 1476 because GRE adds a 24-byte header on top of the 1500-byte Ethernet frame (20 bytes of outer IP and 4 bytes of GRE).

### 3. Check it

```bash
scripts/show.sh.stage1                   # from the VM: both routers should list gre1 and the route
docker exec clab-pqvpn-hosta ping -c 3 192.168.20.10
```

The ping now works. In the ISP capture (display filter `gre`) each ICMP packet appears inside a **Generic Routing Encapsulation** packet from `203.0.113.1` to `198.51.100.2`. The ISP can still read the inner packet: `192.168.10.10` to `192.168.20.10`.

![Stage 1: the ping crosses the GRE tunnel, and the ISP can read the inner addresses](docs/images/02-stage1-gre-ping-through-tunnel.png)

### 4. Send a (fake) login

On **Host B**, start a listener. It exits after one connection, so restart it before every try:

```bash
nc -l 5000
```

On **Host A**:

```bash
echo 'user=albert password=letmein' | nc -N 192.168.20.10 5000
```

Host B prints the login. In Wireshark on `isp:eth1`, filter on `tcp.port == 5000`, right-click a packet and choose **Follow, TCP Stream**. The ISP reads the whole login in clear text.

![Stage 1: following the TCP stream at the ISP shows the login in clear text](docs/images/03-stage1-gre-cleartext-login.png)

**Result:** GRE is a tunnel, not a secure tunnel. Anyone on the path reads everything.

---

## Stage 2: WireGuard (encrypted)

**Goal:** same networks, same test, but with an encrypted tunnel.

### 1. Remove the GRE tunnel

On **R1** and on **R2**:

```bash
ip link del gre1
```

Deleting the interface also removes its address and route.

### 2. Create a key pair on each router

These are ordinary WireGuard keys (Curve25519). On **R1** and on **R2**:

```bash
umask 077
wg genkey | tee /root/wg.key | wg pubkey > /root/wg.pub
```

Then give each router the other one's **public** key, from the VM:

```bash
docker exec clab-pqvpn-r2 cat /root/wg.pub | docker exec -i clab-pqvpn-r1 sh -c 'cat > /root/peer.pub'
docker exec clab-pqvpn-r1 cat /root/wg.pub | docker exec -i clab-pqvpn-r2 sh -c 'cat > /root/peer.pub'
```

Only public keys travel between the routers. The private key never leaves its router.

### 3. Build the WireGuard tunnel

On **R1**:

```bash
ip link add wg0 type wireguard
ip addr add 10.255.0.1/30 dev wg0
wg set wg0 listen-port 51820 private-key /root/wg.key peer $(cat /root/peer.pub) endpoint 198.51.100.2:51820 allowed-ips 10.255.0.2/32,192.168.20.0/24
ip link set wg0 mtu 1420 up
ip route add 192.168.20.0/24 dev wg0
```

On **R2**:

```bash
ip link add wg0 type wireguard
ip addr add 10.255.0.2/30 dev wg0
wg set wg0 listen-port 51820 private-key /root/wg.key peer $(cat /root/peer.pub) endpoint 203.0.113.1:51820 allowed-ips 10.255.0.1/32,192.168.10.0/24
ip link set wg0 mtu 1420 up
ip route add 192.168.10.0/24 dev wg0
```

`allowed-ips` does two jobs in WireGuard: it is the list of addresses accepted from the peer, and the list that decides which packets are sent to it. The MTU is 1420, WireGuard's usual default.

### 4. Check it and send the same login

```bash
scripts/show.sh.stage2                    # both routers list wg0 and the route
docker exec clab-pqvpn-r1 wg show wg0     # peer, endpoint, allowed ips and latest handshake
```

Start `nc -l 5000` on Host B again and send the same login from Host A. At the ISP, filter on `udp.port == 51820`. The capture now shows a **Handshake Initiation**, a **Handshake Response**, then **Transport Data** packets.

![Stage 2: the ISP sees WireGuard handshakes and transport data](docs/images/04-stage2-wireguard-handshake.png)

Follow the UDP stream and the payload is scrambled bytes. The login is nowhere in it.

![Stage 2: the same login, now unreadable at the ISP](docs/images/05-stage2-wireguard-scrambled.png)

**Result:** the content is protected. The ISP still sees *metadata*: the two endpoints, the port, packet sizes and timing.

---

## Stage 3: WireGuard with an ML-KEM key

**Goal:** add a post-quantum key on top of the stage 2 tunnel, and show that a wrong key breaks it.

WireGuard has an optional **preshared key** that is mixed into every handshake, on top of the normal Curve25519 key exchange. Here that key is not typed in by hand. It comes out of an **ML-KEM-768** key exchange (the NIST standard FIPS 203), done with OpenSSL.

### 1. Run the ML-KEM exchange between R1 and R2

From the VM:

```bash
scripts/kem.sh
```

What the script does, in the order it prints it:

1. R2 makes an ML-KEM-768 key pair and shares the **public** key.
2. R1 "locks" a random secret with that public key. This produces a ciphertext (1088 bytes), which is safe to send in the open, and a 32-byte secret that R1 keeps.
3. R2 unlocks the ciphertext with its private key and recovers the same 32-byte secret.
4. Both routers print a short fingerprint of the secret. They must match (`MATCH: both routers now share the same secret`).

Finally it saves the secret, base64-encoded, as `/root/psk` on both routers (that is the format WireGuard expects), and creates `/root/psk_bad` on R2 with `wg genpsk`, a random key that does not match, for the next step.

The underlying OpenSSL commands are `openssl genpkey -algorithm ML-KEM-768`, then `openssl pkeyutl -encap` and `openssl pkeyutl -decap`.

### 2. Prove that a wrong key breaks the tunnel

First load the real key on **R1**:

```bash
wg set wg0 peer $(cat /root/peer.pub) preshared-key /root/psk
```

Then load the **wrong** key on **R2**:

```bash
wg set wg0 peer $(cat /root/peer.pub) preshared-key /root/psk_bad
```

The two routers no longer agree. From Host A, `ping -c 3 -W 2 192.168.20.10` gets **no replies**. At the ISP the handshake initiation and response packets keep repeating, but the handshake never completes and no transport data follows. `scripts/show.sh` shows **+wrong key**.

![Stage 3: mismatched keys, so the handshake never completes and no traffic flows](docs/images/06-stage3-key-mismatch.png)

### 3. Load the matching key

On **R2**:

```bash
wg set wg0 peer $(cat /root/peer.pub) preshared-key /root/psk
```

Both routers now hold the same ML-KEM-derived key. A new handshake completes, pings are answered, and `scripts/show.sh` shows **+KEM key** on both. In the ISP capture the traffic looks the same as stage 2: UDP packets with unreadable contents.

![Stage 3: matching ML-KEM key, tunnel up, traffic flowing](docs/images/07-stage3-kem-key-working.png)

You can also check the last handshake time on each router:

```bash
docker exec clab-pqvpn-r1 wg show wg0 latest-handshakes
docker exec clab-pqvpn-r2 wg show wg0 latest-handshakes
```

> Do not run `wg show wg0 preshared-keys` or `wg showconf` on a screen you share or record: they print the secret. `scripts/show.sh` only *compares* the keys and prints the result.

---

## Part 4: the Raspberry Pi travel-VPN box

The same idea on real hardware. A Windows 11 laptop with **no VPN software** plugs into the Ethernet port of a Raspberry Pi 3 B+. The Pi holds a WireGuard tunnel to lab router R2, and the tunnel uses an ML-KEM-768 secret as its preshared key. The laptop reaches Host B through the Pi without knowing there is a VPN.

![The Raspberry Pi and the laptop, with the lab running on the PC](docs/images/10-pi-physical-lab.png)

On the Pi's two sides, the same connection looks very different:

| Cable side (laptop to Pi, before the tunnel) | Wi-Fi side (Pi to R2, inside the tunnel) |
|---|---|
| ![Cable side: the login is readable](docs/images/08-pi-cable-side-cleartext.png) | ![Wi-Fi side: scrambled bytes only](docs/images/09-pi-wifi-side-scrambled.png) |

The full build, with every command, the config template and its own troubleshooting table, is in **[docs/pi-travel-vpn.md](docs/pi-travel-vpn.md)**. The two helper scripts are `scripts/pi-door.sh` (opens and closes the UDP 51830 path from the Pi into R2) and `scripts/pi-r2.sh` (builds or removes R2's `wg1` interface for the Pi). `configs/wglab.conf.TEMPLATE` shows the Pi's config with placeholders instead of keys.

---

## Part 5: the same three jobs on Cisco and Arista

The three stages are three jobs: **carry the traffic** (GRE), **encrypt it**, and **add a post-quantum key**. This part shows how each job looks on Cisco and on Arista, for both ends of the same lab (R1 and R2). The Linux version is stages 1 to 3 above.

> **Read this first.** I did not run these configs on real Cisco or Arista equipment. Each one is built from the vendor's own documentation (linked below) and rewritten with this lab's addresses, so it can be compared line by line with the Linux commands. Pre-shared keys are placeholders. Interface names, the default routes and the routes into the tunnel are my additions, because the vendor examples don't include them. Checked on 18 December 2026; vendor software changes quickly.

| | Stage 1: carry it | Stage 2: encrypt it | Stage 3: post-quantum key |
|---|---|---|---|
| **Linux (this lab, tested)** | `ip link add gre1 type gre` | WireGuard (`wg0`) | ML-KEM secret loaded as WireGuard's preshared key |
| **Cisco** | `tunnel mode gre ip` | IKEv2 + IPsec profile on a tunnel interface | `pqc mlkem768 optional` in the IKEv2 proposal (IOS XE 26.1 and newer) |
| **Arista** | `tunnel mode gre` | `tunnel ipsec profile` (GRE-over-IPsec) | not found for IPsec (see below) |

The lab's underlay is the same for every stage: R1 has WAN `203.0.113.1/30` and LAN `192.168.10.1/24`, R2 has WAN `198.51.100.2/30` and LAN `192.168.20.1/24`, the ISP is `203.0.113.2` and `198.51.100.1`, and the tunnel is `10.255.0.0/30`.

### Cisco (IOS XE)

What the documentation supports:

- **GRE:** `tunnel source`, `tunnel destination` and `tunnel mode gre ip` are in Cisco's IOS XE interface command reference.
- **Encryption:** the IKEv2 keyring, proposal, policy, profile, IPsec transform set and IPsec profile, applied to a tunnel with `tunnel protection ipsec profile`, follow Cisco DevNet's IPsec series, Part 9.
- **Post-quantum:** from IOS XE 26.1, one line in the IKEv2 proposal (`pqc mlkem768 optional`) adds ML-KEM-768 next to the classical group 20 exchange. `optional` means the tunnel falls back to classical if the peer can't do ML-KEM, so check that the IKEv2 SA output shows `PQC Key Exchange: ML-KEM-768`. A tunnel that is already up must renegotiate before the new setting shows. Cisco's walkthrough runs on Cisco 8000 Series Secure Routers (C8235-G2); I did not check other Cisco platforms.
- **Authentication stays classical** (a pre-shared key) in this config. IOS XE 26.2 adds ML-DSA signatures for IKEv2 (Part 10).

<details>
<summary><b>Underlay, R1 and R2</b> (interface names are examples)</summary>

R1:

```text
interface GigabitEthernet1
 description WAN toward the ISP
 ip address 203.0.113.1 255.255.255.252
 no shutdown
interface GigabitEthernet2
 description LAN (Host A)
 ip address 192.168.10.1 255.255.255.0
 no shutdown
ip route 0.0.0.0 0.0.0.0 203.0.113.2
```

R2:

```text
interface GigabitEthernet1
 description WAN toward the ISP
 ip address 198.51.100.2 255.255.255.252
 no shutdown
interface GigabitEthernet2
 description LAN (Host B)
 ip address 192.168.20.1 255.255.255.0
 no shutdown
ip route 0.0.0.0 0.0.0.0 198.51.100.1
```

</details>

<details>
<summary><b>Cisco stage 1: GRE</b></summary>

R1:

```text
interface Tunnel0
 ip address 10.255.0.1 255.255.255.252
 tunnel source 203.0.113.1
 tunnel destination 198.51.100.2
 tunnel mode gre ip
ip route 192.168.20.0 255.255.255.0 10.255.0.2
```

R2:

```text
interface Tunnel0
 ip address 10.255.0.2 255.255.255.252
 tunnel source 198.51.100.2
 tunnel destination 203.0.113.1
 tunnel mode gre ip
ip route 192.168.10.0 255.255.255.0 10.255.0.1
```

</details>

<details>
<summary><b>Cisco stage 2: IKEv2 + IPsec on a tunnel interface</b></summary>

Remove the stage 1 tunnel first (`no interface Tunnel0`), then on R1:

```text
crypto ikev2 keyring LAB-KEYRING
 peer R2
  address 198.51.100.2
  pre-shared-key <your-pre-shared-key>
crypto ikev2 proposal LAB-PROPOSAL
 encryption aes-cbc-256
 integrity sha512
 group 20
crypto ikev2 policy LAB-POLICY
 proposal LAB-PROPOSAL
crypto ikev2 profile LAB-PROFILE
 match identity remote address 198.51.100.2 255.255.255.255
 authentication remote pre-share
 authentication local pre-share
 keyring local LAB-KEYRING
crypto ipsec transform-set LAB-TS esp-gcm 256
 mode tunnel
crypto ipsec profile LAB-IPSEC
 set transform-set LAB-TS
 set ikev2-profile LAB-PROFILE
interface Tunnel0
 ip address 10.255.0.1 255.255.255.252
 tunnel source 203.0.113.1
 tunnel destination 198.51.100.2
 tunnel mode ipsec ipv4
 tunnel protection ipsec profile LAB-IPSEC
ip route 192.168.20.0 255.255.255.0 10.255.0.2
```

R2 (same names, addresses swapped):

```text
crypto ikev2 keyring LAB-KEYRING
 peer R1
  address 203.0.113.1
  pre-shared-key <your-pre-shared-key>
crypto ikev2 proposal LAB-PROPOSAL
 encryption aes-cbc-256
 integrity sha512
 group 20
crypto ikev2 policy LAB-POLICY
 proposal LAB-PROPOSAL
crypto ikev2 profile LAB-PROFILE
 match identity remote address 203.0.113.1 255.255.255.255
 authentication remote pre-share
 authentication local pre-share
 keyring local LAB-KEYRING
crypto ipsec transform-set LAB-TS esp-gcm 256
 mode tunnel
crypto ipsec profile LAB-IPSEC
 set transform-set LAB-TS
 set ikev2-profile LAB-PROFILE
interface Tunnel0
 ip address 10.255.0.2 255.255.255.252
 tunnel source 198.51.100.2
 tunnel destination 203.0.113.1
 tunnel mode ipsec ipv4
 tunnel protection ipsec profile LAB-IPSEC
ip route 192.168.10.0 255.255.255.0 10.255.0.1
```

</details>

<details>
<summary><b>Cisco stage 3: add the ML-KEM key exchange</b></summary>

On both R1 and R2, add these lines to the stage 2 config. The proposal name is the one from stage 2.

```text
crypto ikev2 fragmentation mtu 1400
crypto ikev2 proposal LAB-PROPOSAL
 pqc mlkem768 optional
```

The fragmentation line is there because post-quantum key exchange messages are larger than a normal IKE packet. Cisco's walkthrough enables it together with ML-KEM.

</details>

### Arista (AWE-7200R and CloudEOS routers)

What the documentation supports:

- **GRE and GRE-over-IPsec:** Arista's IPsec page for the AWE-7200R and CloudEOS routers shows `tunnel mode gre` on a tunnel interface, and `tunnel ipsec profile` to encrypt it, with an IKE policy, an SA policy and an IPsec profile under `ip security`.
- **Post-quantum for IPsec: not found.** That page does not mention post-quantum, ML-KEM or Kyber. I read the first 100,000 of its 127,417 characters, so a mention in the unread part can't be ruled out, and I did not find an Arista page that offers ML-KEM for IPsec tunnels. Not finding it is not proof that it doesn't exist, so there is no stage 3 config below.
- **What Arista does document:** ML-KEM for management-plane TLS, in the EOS Control Plane Security manual. That is a different job from a VPN tunnel, and I only found it for TLS, not SSH.

<details>
<summary><b>Underlay, R1 and R2</b> (interface names are examples)</summary>

On the AWE-7200R and CloudEOS, Arista's own procedure puts the underlay port in routed mode (`no routerport` in its example); use whatever your platform needs.

R1:

```text
interface Ethernet1
   description WAN toward the ISP
   ip address 203.0.113.1/30
interface Ethernet2
   description LAN (Host A)
   ip address 192.168.10.1/24
ip route 0.0.0.0/0 203.0.113.2
```

R2:

```text
interface Ethernet1
   description WAN toward the ISP
   ip address 198.51.100.2/30
interface Ethernet2
   description LAN (Host B)
   ip address 192.168.20.1/24
ip route 0.0.0.0/0 198.51.100.1
```

</details>

<details>
<summary><b>Arista stage 1: GRE</b></summary>

R1:

```text
interface Tunnel0
   ip address 10.255.0.1/30
   tunnel mode gre
   tunnel source 203.0.113.1
   tunnel destination 198.51.100.2
ip route 192.168.20.0/24 10.255.0.2
```

R2:

```text
interface Tunnel0
   ip address 10.255.0.2/30
   tunnel mode gre
   tunnel source 198.51.100.2
   tunnel destination 203.0.113.1
ip route 192.168.10.0/24 10.255.0.1
```

</details>

<details>
<summary><b>Arista stage 2: GRE-over-IPsec</b></summary>

Remove the stage 1 tunnel first (`no interface Tunnel0`). The `ip security` block is the same on R1 and R2, including the pre-shared key. The algorithm choices (AES-256, SHA-256, DH groups 24 and 14) are copied as written in Arista's example, not tuned. As far as I could read Arista's example, its `shared-key` line sits under a different profile than the one applied to the tunnel. Pre-shared-key authentication needs the key in the profile you actually use, so it is included here; confirm that against the manual for your EOS version. The `mtu 1394` value is also from Arista's example.

Both routers:

```text
ip security
   ike policy LAB-IKE
      encryption aes256
      integrity sha256
      dh-group 24
      version 2
   sa policy LAB-SA
      esp encryption aes256
      esp integrity sha256
      pfs dh-group 14
   profile LAB-PROFILE
      ike-policy LAB-IKE
      sa-policy LAB-SA
      shared-key <your-pre-shared-key>
      dpd 10 50 clear
      connection add
      mode transport
```

R1:

```text
interface Tunnel0
   ip address 10.255.0.1/30
   tunnel mode gre
   mtu 1394
   tunnel source 203.0.113.1
   tunnel destination 198.51.100.2
   tunnel ipsec profile LAB-PROFILE
ip route 192.168.20.0/24 10.255.0.2
```

R2:

```text
interface Tunnel0
   ip address 10.255.0.2/30
   tunnel mode gre
   mtu 1394
   tunnel source 198.51.100.2
   tunnel destination 203.0.113.1
   tunnel ipsec profile LAB-PROFILE
ip route 192.168.10.0/24 10.255.0.1
```

</details>

<details>
<summary><b>Arista management-plane TLS with ML-KEM</b> (not a tunnel)</summary>

This protects the connection to the router's own management interface, not the traffic through a VPN. It is the post-quantum feature that Arista documents. The command is in the EOS Control Plane Security manual, where an SSL profile lists key-establishment groups with the hybrid X25519MLKEM768 first; the surrounding lines here are my minimal wrapper around it.

```text
management security
   ssl profile MGMT-TLS
      tls versions 1.3
      key-establishment-group X25519MLKEM768:ecdh_x25519:secp256r1
```

</details>

### Where these standards stand

ML-KEM in IKEv2 builds on RFC 9370 (multiple key exchanges in IKEv2, published May 2023). The IETF draft that defines ML-KEM for IKEv2, `draft-ietf-ipsecme-ikev2-mlkem`, was in the RFC Editor queue when I checked (revision 09, July 2026). Vendors are shipping ahead of the final RFC.

## Troubleshooting and challenges

| Problem | Cause | Fix |
|---|---|---|
| `containerlab deploy` fails because the image `pq-lab:1.0` is missing | The topology uses a locally built image | Run `docker build -t pq-lab:1.0 lab/` first |
| Host A's ping returns `Destination Net Unreachable` | Expected before a tunnel exists: the ISP has no route to the private networks (the topology deletes its default route on purpose) | Build the tunnel for the stage you are on |
| The tunnel is gone after redeploying the lab | Tunnel configuration is only inside the running containers (no bind mounts) | Re-run the stage commands |
| Host B prints nothing on the second test | `nc -l 5000` exits after one connection | Restart the listener before each try |
| Stage 3 ping fails after loading a key | Only one router has the new preshared key, or the keys differ | Load the same `/root/psk` on **both** routers. `scripts/show.sh` shows **+wrong key** when they differ |
| Wireshark shows packets but you cannot tell which belong to the tunnel | Everything on `isp:eth1` is mixed together | Filter on `gre` (stage 1) or `udp.port == 51820` (stages 2 and 3), or on `tcp.port == 5000` for the test login |
| Pi-side problems (no route, no reply, laptop gets no address) | See the table in [docs/pi-travel-vpn.md](docs/pi-travel-vpn.md) | Same document |

**Challenges worth mentioning**

- The lab has to look the same to the ISP at every stage, so only the tunnel changes between stages. The addresses, routes and the capture point stay fixed.
- WireGuard's tunnel is invisible on the hosts: Host A and Host B only ever see their own private addresses, so the proof has to come from the capture on the ISP link.
- Getting a post-quantum key into WireGuard without touching WireGuard itself: the preshared key slot is the supported place for it, and OpenSSL 3.5 can now produce the key material.
- Keeping real keys and home addresses out of anything recorded or published, which is why all demo logins are fake and the Pi's capture output masks addresses.

## What stage 3 does and does not give you

**What it adds.** The preshared key is mixed into WireGuard's handshake. An attacker who records traffic today and later gets a quantum computer that breaks Curve25519 would still be missing the preshared key, so the recorded traffic should stay unreadable. This is the "harvest now, decrypt later" problem, and a preshared key is the mechanism WireGuard's own documentation points to for post-quantum resistance.

**What it does not do.**

- **Authentication is still classical.** The routers still prove who they are with Curve25519 keys. A hybrid key exchange does not make authentication post-quantum.
- **The key exchange in this lab is not authenticated.** `kem.sh` moves the public key and the ciphertext between the routers with `docker exec`. A real deployment would have to authenticate that exchange.
- **The key is static.** It does not change on its own. Changing it means running the exchange again and reloading the key on both ends.
- **It is a lab.** It shows the idea and what the ISP can and cannot see. It is not a production VPN design.

## Clean up

```bash
sudo containerlab destroy -t lab/topology.clab.yml --cleanup
```

This removes the containers and everything inside them, including the keys on R1 and R2. If you did the Raspberry Pi part, also see the clean-up list at the end of [docs/pi-travel-vpn.md](docs/pi-travel-vpn.md). Keep any key files you made outside this repository; `.gitignore` blocks the usual names (`*.key`, `psk`, `wglab.conf`, `clab-pqvpn/`).

## Resources

- [WireGuard protocol and cryptography, including the optional preshared key](https://www.wireguard.com/protocol/)
- [WireGuard whitepaper: "WireGuard: Next Generation Kernel Network Tunnel"](https://www.wireguard.com/papers/wireguard.pdf)
- [NIST FIPS 203: Module-Lattice-Based Key-Encapsulation Mechanism Standard (ML-KEM)](https://csrc.nist.gov/pubs/fips/203/final)
- [OpenSSL 3.5: ML-KEM key types](https://docs.openssl.org/3.5/man7/EVP_PKEY-ML-KEM/)
- [containerlab](https://containerlab.dev/)
- [Rosenpass: post-quantum key exchange that supplies preshared keys to WireGuard](https://rosenpass.eu/)

**Vendors (Part 5)**

- Cisco: [IOS XE interface command reference, `tunnel mode`](https://www.cisco.com/en/US/docs/ios-xml/ios/interface/command/ir-t2.html)
- Cisco DevNet: [Post-Quantum Key Exchange on Cisco Routers, IPsec Series Part 9](https://blogs.cisco.com/cisco-devnet/post-quantum-key-exchange-on-cisco-routers-ipsec-series-part-9/)
- Cisco DevNet: [ML-DSA Certificates on Cisco Routers, IPsec Series Part 10](https://blogs.cisco.com/cisco-devnet/ml-dsa-certificates-on-cisco-routers-ipsec-series-part-10)
- Arista: [IPsec Support for AWE-7200R and CloudEOS routers](https://www.arista.com/en/cg-veos-router/veos-router-ipsec-support)
- Arista: [EOS Control Plane Security (TLS key-establishment groups)](https://www.arista.com/en/um-eos/eos-control-plane-security)
- IETF: [RFC 9370, Multiple Key Exchanges in IKEv2](https://www.rfc-editor.org/info/rfc9370)
- IETF: [draft-ietf-ipsecme-ikev2-mlkem, ML-KEM in IKEv2](https://datatracker.ietf.org/doc/draft-ietf-ipsecme-ikev2-mlkem/)
