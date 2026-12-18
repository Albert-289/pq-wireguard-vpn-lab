#!/usr/bin/env bash
# pi-r2.sh up|down - build or remove R2's tunnel to the Pi (wg1)
SECRETS=~/pq-lab-secrets/pi
R2=clab-pqvpn-r2
PI_PUB='VyUCgYubmJLGQEiXfncxqzxsJMC9DeyGeYNg/1nJXys='

case "$1" in
  up)
    [ -r "$SECRETS/r2.key" ] && [ -r "$SECRETS/psk" ] || { echo "missing keys in $SECRETS"; exit 1; }
    sudo docker exec "$R2" ip link del wg1 2>/dev/null
    sudo docker exec "$R2" ip link add wg1 type wireguard || exit 1
    sudo docker exec -i "$R2" wg set wg1 listen-port 51830 private-key /dev/stdin < "$SECRETS/r2.key"
    sudo docker exec "$R2" ip addr add 10.255.1.1/30 dev wg1
    sudo docker exec "$R2" ip link set wg1 up
    sudo docker exec -i "$R2" wg set wg1 peer "$PI_PUB" preshared-key /dev/stdin allowed-ips 10.255.1.2/32 < "$SECRETS/psk"
    echo "wg1 up on R2 (10.255.1.1/30, UDP 51830)" ;;
  down)
    sudo docker exec "$R2" ip link del wg1 2>/dev/null
    echo "wg1 removed" ;;
  *) echo "usage: $0 up|down" ;;
esac
