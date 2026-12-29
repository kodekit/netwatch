#!/bin/bash
# For disposable CI machines: loads packet filter rules, runs the clients, restores everything.
set -u; cd "$(dirname "$0")"; [[ ${CI:-} == true ]] || exit 1
clang -O2 -Wno-deprecated-declarations -o hold hold.c && for n in allowme blockme askme; do clang -o $n client.c; done || exit 1
csrutil status; sudo pfctl -s info 2>/dev/null | head -1; ifconfig | grep "inet6 2" | head -2
speed() { curl -s -o /dev/null -w "$1: %{speed_download} B/s, connect %{time_connect}s\n" -m 20 "https://speed.cloudflare.com/__down?bytes=80000000"; }
echo "== before"; for n in allowme blockme askme; do ./$n tcp 1.1.1.1 80; done; ./allowme udp 1.1.1.1 53; speed before
sudo ./hold > hold.log 2>&1 & sleep 1; T=$(cat utun.name); echo "tunnel $T"
(sleep 100; sudo pfctl -f /etc/pf.conf 2>/dev/null; sudo pkill -x hold) & # safety net
{ echo "set skip on lo0"; cat /etc/pf.conf; cat <<R
pass out quick on $T all no state
pass out quick inet proto tcp all flags S/SA tos 0x0c no state
pass out quick inet proto udp all tos 0x0c keep state
pass out quick inet proto udp from any to { 224.0.0.0/4, 255.255.255.255 } no state
pass out quick inet proto udp from any port { 67, 68 } to any no state
pass out quick route-to ($T 10.255.77.2) inet proto tcp all flags S/SA no state
pass out quick route-to ($T 10.255.77.2) inet proto udp all no state
R
} > rules.conf
sudo pfctl -E -f rules.conf 2>&1 | grep -v ALTQ; sudo pfctl -s rules 2>/dev/null
echo "== held"; ./allowme tcp 1.1.1.1 80; ./blockme tcp 1.1.1.1 80; ./askme tcp 1.1.1.1 80
./allowme udp 1.1.1.1 53; ./askme udp 1.1.1.1 53; ./blockme udp 1.1.1.1 53
speed after; curl -s -m 10 -o /dev/null -w "apple.com %{http_code}\n" https://www.apple.com
osascript -l JavaScript -e 'ObjC.import("Foundation"); const d = $.NSData.dataWithContentsOfURL($.NSURL.URLWithString("https://www.apple.com")); "URLSession bytes " + d.length'
echo "== log"; sudo cat hold.log | head -70; ps -axo time,comm | grep '[h]old$'
sudo pfctl -f /etc/pf.conf 2>/dev/null; sudo pkill -x hold; echo done
