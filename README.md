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
9. [Troubleshooting and challenges](#troubleshooting-and-challenges)
10. [What stage 3 does and does not give you](#what-stage-3-does-and-does-not-give-you)
11. [Clean up](#clean-up)
12. [Resources](#resources)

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
