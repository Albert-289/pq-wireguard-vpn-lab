#!/usr/bin/env bash
# pi-door.sh up|down - open or close the UDP 51830 path from the Pi to R2
PORT=51830
IFACE=enp0s3
IP=$(sudo docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' clab-pqvpn-r2 2>/dev/null)
[ -n "$IP" ] || { echo "R2 is not running - deploy the lab first"; exit 1; }

remove() {
  sudo iptables -t nat -D PREROUTING -i "$IFACE" -p udp --dport $PORT -j DNAT --to-destination "$IP:$PORT" 2>/dev/null
  sudo iptables -t nat -D POSTROUTING -d "$IP" -p udp --dport $PORT -j MASQUERADE 2>/dev/null
  sudo iptables -D DOCKER-USER -p udp -d "$IP" --dport $PORT -j ACCEPT 2>/dev/null
  return 0
}

case "$1" in
  up)
    remove
    sudo iptables -t nat -A PREROUTING -i "$IFACE" -p udp --dport $PORT -j DNAT --to-destination "$IP:$PORT"
    sudo iptables -t nat -A POSTROUTING -d "$IP" -p udp --dport $PORT -j MASQUERADE
    sudo iptables -I DOCKER-USER -p udp -d "$IP" --dport $PORT -j ACCEPT
    echo "door open: Pi -> VM:$PORT -> R2 ($IP)" ;;
  down) remove; echo "door closed" ;;
  *) echo "usage: $0 up|down" ;;
esac
