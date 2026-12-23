#!/usr/bin/env bash
# Exercise the embedded client against real TLS, QUIC and HTTP connections.
set -Eeuo pipefail
bin=${STATS_CORE:?set STATS_CORE}
work=$(mktemp -d)
trap 'kill ${web:-} ${server:-} ${client:-} 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/web"
echo success > "$work/web/index.html"
python3 -m http.server 19678 --bind 127.0.0.1 --directory "$work/web" >"$work/http.log" 2>&1 & web=$!
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/key" -out "$work/cert" -days 1 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost' 2>/dev/null
for proto in anytls hysteria2 http; do
  jq -n --arg proto "$proto" --arg dir "$work" '
    {log:{level:"warn"},experimental:{v2ray_api:{listen:"127.0.0.1:19847",stats:{enabled:true,sbctl_by_inbound:true,users:["dGVzdA==:dGVzdGVy"]}}},
     inbounds:[({type:$proto,tag:"test",listen:"127.0.0.1",listen_port:19676} +
       if $proto=="http" then {users:[{username:"tester",password:"pw"}]}
       else {users:[{name:"tester",password:"pw"}],tls:{enabled:true,certificate_path:($dir+"/cert"),key_path:($dir+"/key")}} end)],
     outbounds:[{type:"direct",tag:"direct"}]}' >"$work/server"
  jq -n --arg proto "$proto" --arg dir "$work" '
    {log:{level:"warn"},inbounds:[{type:"socks",listen:"127.0.0.1",listen_port:19677}],
     outbounds:[({type:$proto,server:"127.0.0.1",server_port:19676,password:"pw"} +
       if $proto=="http" then {username:"tester"}
       else {tls:{enabled:true,server_name:"localhost",certificate_path:($dir+"/cert")}} end)]}' >"$work/client"
  "$bin" run -c "$work/server" & server=$!
  "$bin" run -c "$work/client" & client=$!
  sleep 0.6
  curl -fsS --max-time 6 --noproxy "" --proxy socks5://127.0.0.1:19677 http://127.0.0.1:19678/ | grep -q success
  "$bin" sbctl-stats | jq -e '.["user>>>dGVzdA==:dGVzdGVy>>>traffic>>>uplink"]>0 and .["user>>>dGVzdA==:dGVzdGVy>>>traffic>>>downlink"]>0'
  "$bin" sbctl-stats | jq -e 'all(.[]; .==0)'
  echo "$proto stats passed"
  kill "$server" "$client"
  wait "$server" "$client" || true
  server=""; client=""
done
