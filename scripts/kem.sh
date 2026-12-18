#!/bin/bash
# ML-KEM-768 key exchange between R1 and R2 -> 32-byte secret for the WireGuard preshared key
R1=clab-pqvpn-r1; R2=clab-pqvpn-r2
sz() { docker exec "$1" sh -c "wc -c < $2"; }
echo "1. R2 makes an ML-KEM-768 key pair and shares the public key"
docker exec $R2 sh -c 'umask 077; openssl genpkey -algorithm ML-KEM-768 -out /root/kem.key && openssl pkey -in /root/kem.key -pubout -out /root/kem.pub'
docker exec $R2 cat /root/kem.pub | docker exec -i $R1 sh -c 'umask 077; cat > /root/peer_kem.pub'
echo "2. R1 locks a random secret with R2's public key"
docker exec $R1 sh -c 'umask 077; openssl pkeyutl -encap -pubin -inkey /root/peer_kem.pub -out /root/kem.ct -secret /root/kem.ss'
echo "   ciphertext: $(sz $R1 /root/kem.ct) bytes (safe to send in the open)"
echo "   secret kept on R1: $(sz $R1 /root/kem.ss) bytes"
docker exec $R1 cat /root/kem.ct | docker exec -i $R2 sh -c 'umask 077; cat > /root/kem.ct'
echo "3. R2 unlocks the ciphertext with its private key"
docker exec $R2 sh -c 'umask 077; openssl pkeyutl -decap -inkey /root/kem.key -in /root/kem.ct -secret /root/kem.ss'
echo "   secret on R2: $(sz $R2 /root/kem.ss) bytes"
a=$(docker exec $R1 sh -c 'sha256sum /root/kem.ss | cut -c1-16')
b=$(docker exec $R2 sh -c 'sha256sum /root/kem.ss | cut -c1-16')
echo "4. Fingerprints:  R1 $a   R2 $b"
if [ "$a" = "$b" ]; then echo "   MATCH: both routers now share the same secret"; else echo "   MISMATCH"; exit 1; fi
# housekeeping: WireGuard key files (base64 of the secret) and one wrong key for the failure test
for n in $R1 $R2; do docker exec $n sh -c 'umask 077; base64 /root/kem.ss > /root/psk'; done
docker exec $R2 sh -c 'umask 077; wg genpsk > /root/psk_bad'
