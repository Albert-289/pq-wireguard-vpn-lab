#!/bin/bash
printf '%-6s %-34s %-14s %s\n' NODE ADDRESSES 'DEFAULT GW' TUNNEL
for n in hosta r1 isp r2 hostb; do
  c=clab-pqvpn-$n
  a=$(docker exec $c ip -4 -o addr show | awk '$2 ~ /^eth[12]/ {printf "%s ", $4}')
  g=$(docker exec $c ip route show default | awk '{print $3}')
  t=$(docker exec $c ip -4 -o addr show | awk '$2 ~ /^(gre1|wg0)/ {n=$2; sub(/@.*/,"",n); printf "%s %s ", n, $4}')
  r=$(docker exec $c ip route | awk '/dev (gre1|wg0)/ && $1 !~ /^10\.255\./ {if ($2=="via") printf "| %s via %s", $1, $3; else printf "| %s dev %s", $1, $3}')
m=$(docker exec $c sh -c 'k=$(wg show wg0 preshared-keys 2>/dev/null | cut -f2); if [ -z "$k" ] || [ "$k" = "(none)" ]; then :; elif [ "$k" = "$(cat /root/psk 2>/dev/null)" ]; then echo "+KEM key"; else echo "+wrong key"; fi'); [ -n "$r" ] && [ -n "$m" ] && r="$r $m"
  printf '%-6s %-34s %-14s %s\n' "$n" "$a" "${g:-none}" "${t:--}$r"
done
