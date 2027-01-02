#!/usr/bin/env bash
# tests/app.sh <image> <frankenphp|phpfpm> - chovani variant -frankenphp a -phpfpm s app.yml (tests/app). Obe musi na stejny
# pozadavek odpovedet stejne, vyjimky mezi variantami tu nejsou. Kontejner bezi jako na platforme: neroot, bez
# capabilities, read-only.
set -euo pipefail
image=$1 server=$2
cd "$(dirname "$0")"
dir=$(mktemp -d)
prefix=app-test-$$
trap 'docker rm -f $(docker ps -aq --filter "name=^$prefix-") > /dev/null 2>&1; rm -rf "$dir"' EXIT
failed=

cp -R app "$dir/app"
version=$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$image" | sed -n 's/^PHP_VERSION=\([0-9]*\.[0-9]*\).*/\1/p')
sed -i.bak "s/SERVER/$server/; s/VERSION/$version/" "$dir/app/app.yml"
mkdir -p "$dir/app/soubory" "$dir/app/www/assets" "$dir/public/files" "$dir/public/private-files" "$dir/tls" "$dir/empty/www"
head -c 3000 /dev/zero | tr '\0' a > "$dir/app/www/style.css"
echo gz > "$dir/app/www/style.css.gz"
echo '{}' > "$dir/app/www/x.webmanifest"
echo tajne > "$dir/app/www/.env"
echo js > "$dir/app/www/assets/a.js"
echo '<b>' > "$dir/app/www/data/nahrany.html"
echo txt > "$dir/app/www/data/nahrany.txt"
echo 0123456789 > "$dir/app/soubory/dokument č?.txt"
echo obrazek > "$dir/public/files/a.png"
echo '<svg/>' > "$dir/public/files/a.svg"
echo '<?php echo "SPUSTENO";' > "$dir/public/files/a.php"
echo obrazek > "$dir/public/private-files/a.png"
cp app/www/index.php "$dir/empty/www/"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test -keyout "$dir/tls/selfsigned.key" -out "$dir/tls/selfsigned.crt" 2> /dev/null
chmod -R a+rX "$dir"
# uzivatel "test", heslo "heslo"
password='test:$2y$05$b4BuiPm2K64rWXkhb4Ou4.7icrDSPRR4u1mHqsoowyoBGtdmxHARm'

run() { # <jmeno> <docker argumenty> -- <prikaz>
	local name=$1 args=(); shift
	while [ $# -gt 0 ] && [ "$1" != -- ]; do args+=("$1"); shift; done
	[ $# = 0 ] || shift
	docker run -d --name "$prefix-$name" --user 65534:65534 --cap-drop ALL --security-opt no-new-privileges --read-only \
		--tmpfs /tmp:noexec,nosuid -v "$dir/public:/var/tmp/public:ro" "${args[@]}" "$image" "$@" > /dev/null
}
equals() { # <nazev> <ocekavano> <skutecnost>
	if [ "$2" = "$3" ]; then echo "OK   $1"; else echo "FAIL $1: '$3', ma byt '$2'"; failed=1; fi
}
port() { docker port "$prefix-$1" "$2" | head -1 | sed 's/.*://'; }
url=
status() { curl -sk -o /dev/null -w '%{http_code}' "$@"; }
header() { local name=$1; shift; curl -sk -o /dev/null -D - "$@" | tr -d '\r' | awk -v n="$name" 'BEGIN { IGNORECASE = 1 } { i = index($0, ":") } tolower(substr($0, 1, i - 1)) == tolower(n) { printf "%s%s", s, substr($0, i + 2); s = "|" }'; }
value() { local name=$1; shift; curl -sk "$@" | sed -n "s/^$name=//p"; }
body() { curl -sk "$@"; }

app=(-e "WEB_PASSWORD=$password" -v "$dir/app:/var/www/html:ro" -p 127.0.0.1::8080)
run main "${app[@]}" -e STAGE=main &
# bez app.yml, proxy na jine adrese (nas pozadavek je tedy od ciziho) a lokalni HTTPS
run plain -v "$dir/empty:/var/www/html:ro" -v "$dir/tls:/etc/app/tls:ro" -e STAGE=ci -e TRUSTED_PROXIES=10.9.9.9 \
	-p 127.0.0.1::8080 -p 127.0.0.1::443 -p 127.0.0.1::1420 &
run web "${app[@]}" -e APP_ROLE=web &
run worker "${app[@]}" -e APP_ROLE=worker -e WORKERS_QUEUE=3 &
sed 's/^  threads:.*/  command: server.php start/' "$dir/app/app.yml" > "$dir/command.yml"
sed 's/^  threads/  treads/' "$dir/app/app.yml" > "$dir/preklep.yml"
sed "s/^server: .*/server: $([ "$server" = phpfpm ] && echo frankenphp || echo phpfpm)/" "$dir/app/app.yml" > "$dir/server.yml"
chmod a+r "$dir"/*.yml
run bad-key "${app[@]}" -v "$dir/preklep.yml:/app.yml:ro" -e APP_CONFIG=/app.yml &
run bad-server "${app[@]}" -v "$dir/server.yml:/app.yml:ro" -e APP_CONFIG=/app.yml &
if [ "$server" = frankenphp ]; then
	run command "${app[@]}" -v "$dir/command.yml:/app.yml:ro" -e APP_CONFIG=/app.yml &
	run command-web "${app[@]}" -v "$dir/command.yml:/app.yml:ro" -e APP_CONFIG=/app.yml -e APP_ROLE=web &
else
	run bad-command "${app[@]}" -v "$dir/command.yml:/app.yml:ro" -e APP_CONFIG=/app.yml &
fi
run bad-password "${app[@]}" -e WEB_PASSWORD= &
wait

for name in main plain web worker $([ "$server" != frankenphp ] || echo command command-web); do
	for _ in $(seq 60); do
		health=$(docker inspect -f '{{.State.Health.Status}}' "$prefix-$name")
		[ "$health" = starting ] || break
		sleep 1
	done
	equals "$name: healthcheck" healthy "$health"
	[ "$health" = healthy ] || docker logs --tail 30 "$prefix-$name"
done
for name in bad-key bad-server bad-password $([ "$server" = frankenphp ] || echo bad-command); do
	equals "$name: nenastartuje" 'exited 1' "$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$prefix-$name")"
	docker logs "$prefix-$name" 2>&1 | tail -1
done

url=http://127.0.0.1:$(port main 8080)
proxy=(-H 'X-Real-IP: 203.0.113.7' -H 'X-Forwarded-For: 203.0.113.7' -H 'X-Forwarded-Proto: https' -H 'X-Forwarded-Ssl: on')
preprod=("${proxy[@]}" -H 'X-Forwarded-Port: 4434')
proxy+=(-H 'X-Forwarded-Port: 443')
equals 'homepage' /index.php "$(value SCRIPT_NAME "$url/")"
equals 'cesta aplikace' '/cs/a%20b?x=1' "$(value REQUEST_URI "$url/cs/a%20b?x=1")"
equals 'cesta s lomitkem' /index.php "$(value SCRIPT_NAME "$url/cs/")"
equals 'adresar webu' /index.php "$(value SCRIPT_NAME "$url/assets/")"
equals 'IP klienta od proxy' 203.0.113.7 "$(value REMOTE_ADDR "${proxy[@]}" "$url/")"
equals 'podvrzena IP v X-Forwarded-For' 203.0.113.7 "$(value REMOTE_ADDR -H 'X-Real-IP: 203.0.113.7' -H 'X-Forwarded-For: 1.2.3.4, 203.0.113.7' "$url/")"
equals 'HTTPS od proxy' on "$(value HTTPS "${proxy[@]}" "$url/")"
equals 'port od proxy' 443 "$(value SERVER_PORT "${proxy[@]}" "$url/")"
equals 'domena bez portu' web.test "$(value HTTP_HOST "${proxy[@]}" -H 'Host: web.test' "$url/")"
equals 'nezverejnena verze ma port v domene' web.test:4434 "$(value HTTP_HOST "${preprod[@]}" -H 'Host: web.test' "$url/")"
equals 'ladici rezim od proxy' 1 "$(value HTTP_X_APP_DEBUG_ALLOWED "${proxy[@]}" -H 'X-App-Debug-Allowed: 1' "$url/")"
equals 'jiny .php' 404 "$(status "$url/jiny.php")"
equals 'nahrany .php' 404 "$(status "$url/data/nahrany.php")"
equals 'nahrany .php v locations' 404 "$(status "$url/files/a.php")"
equals 'skryty soubor' 404 "$(status "$url/.env")"
equals 'cesta za korenem' 0 "$(body --path-as-is "$url/../../../../etc/passwd" "$url/%2e%2e/%2e%2e/%2e%2e/%2e%2e/etc/passwd" "$url/files/..%2f..%2f..%2f..%2fetc/passwd" | grep -c ^root: || true)"
equals 'css' 'text/css; charset=utf-8' "$(header Content-Type "$url/style.css")"
equals 'manifest' application/manifest+json "$(header Content-Type "$url/x.webmanifest")"
equals 'cache statiky' max-age=31536000 "$(header Cache-Control "$url/style.css")"
equals 'predkomprimovany soubor' gz "$(body -H 'Accept-Encoding: gzip' "$url/style.css")"
equals 'chybejici soubor dostane aplikace' /index.php "$(value SCRIPT_NAME "$url/chybi.jpg")"
equals 'chybejici soubor bez cache' '' "$(header Cache-Control "$url/chybi.jpg")"
equals 'nosniff' nosniff "$(header X-Content-Type-Options "$url/")"
equals 'nosniff statiky' nosniff "$(header X-Content-Type-Options "$url/style.css")"
equals 'hlavicka aplikace jen jednou' no-referrer "$(header Referrer-Policy "$url/own-headers")"
equals 'cache aplikace' no-store "$(header Cache-Control "$url/own-headers")"
equals 'data: sandbox' 'sandbox;' "$(header Content-Security-Policy "$url/data/nahrany.txt" | cut -d' ' -f1)"
equals 'data: html ke stazeni' attachment "$(header Content-Disposition "$url/data/nahrany.html")"
equals 'data: txt k zobrazeni' '' "$(header Content-Disposition "$url/data/nahrany.txt")"
equals 'data: chybejici dostane aplikace' /index.php "$(value SCRIPT_NAME "$url/data/chybi.html")"
equals 'X-Accel' 0123456789 "$(body "$url/accel")"
equals 'X-Accel typ' application/x-test "$(header Content-Type "$url/accel")"
equals 'X-Accel nazev' 'attachment; filename="x.txt"' "$(header Content-Disposition "$url/accel")"
equals 'X-Accel cast' '206 234' "$(status -r 2-4 "$url/accel") $(body -r 2-4 "$url/accel")"
equals 'X-Accel neprozradi cestu' '' "$(header X-Accel-Redirect "$url/accel")"
equals 'X-Accel zvenku' 404 "$(status "$url/_x_accel/bin/console")"
equals 'locations: soubor' obrazek "$(body "$url/files/a.png")"
equals 'locations: cache' max-age=31536000 "$(header Cache-Control "$url/files/a.png")"
equals 'locations: svg ke stazeni' attachment "$(header Content-Disposition "$url/files/a.svg")"
equals 'locations: sandbox' 'sandbox;' "$(header Content-Security-Policy "$url/files/a.png" | cut -d' ' -f1)"
equals 'locations: chybejici dostane aplikace' /index.php "$(value SCRIPT_NAME "$url/files/chybi.png")"
equals 'locations: fallback none' '200 404' "$(status "$url/private-files/a.png") $(status "$url/private-files/chybi.png")"
equals 'locations: expires' max-age=2592000 "$(header Cache-Control "$url/assets/a.js")"
head -c 3000000 /dev/zero > "$dir/3M"; head -c 6000000 /dev/zero > "$dir/6M"
send() { status -H 'Expect:' -H 'Content-Type: application/octet-stream' --data-binary "@$dir/$1" "$url$2"; }
equals 'telo nad limitem' 413 "$(send 3M /formular)"
equals 'telo v limitu cesty' 200 "$(send 3M /api/upload/1)"
equals 'telo v limitu cesty bez lomitka' 3000000 "$(value body -H 'Content-Type: application/octet-stream' --data-binary "@$dir/3M" "$url/api/upload")"
equals 'telo nad limitem cesty' 413 "$(send 6M /api/upload/1)"
equals 'cesta s limitem jde do aplikace' '/api/upload/1 /index.php' "$(value REQUEST_URI "$url/api/upload/1") $(value SCRIPT_NAME "$url/api/upload/1")"
equals 'presmerovani domeny' '301 https://new.test/cs' "$(status -H 'Host: www.old.test' "$url/x") $(header Location -H 'Host: www.old.test' "$url/x")"
equals 'presmerovani domeny s cestou' '301 https://new.test/a%20b/c?d=1&e=%2F' "$(status -H 'Host: stary.test' "$url/a%20b/c?d=1&e=%2F") $(header Location -H 'Host: stary.test' "$url/a%20b/c?d=1&e=%2F")"
equals 'presmerovani domeny s cestou: koren' https://new.test/ "$(header Location -H 'Host: stary.test' "$url")"
equals 'presmerovani domeny s cestou: pred cestou cile' https://new.test/cs/a "$(header Location -H 'Host: stary-cs.test' "$url/a")"
equals 'presmerovani domeny s cestou ne na nezverejnene verzi' 200 "$(status "${preprod[@]}" -H 'Host: stary.test' "$url/x")"
equals 'presmerovani domeny ne na nezverejnene verzi' 200 "$(status "${preprod[@]}" -H 'Host: old.test' "$url/x")"
equals 'presmerovani cesty' '/a/b?c=1' "$(header Location "$url/1/a/b?c=1")"
equals 'presmerovani korene cesty' / "$(header Location "$url/1")"
equals 'presmerovani jedne cesty' '/cs/kontakt?a=1' "$(header Location "$url/kontakt?a=1")"
equals 'presmerovani cesty na jiny web' 'https://new.test/a' "$(header Location "$url/ven/a")"
equals 'presmerovani nevede na cizi web' /cizi.test "$(header Location --path-as-is "$url/1//cizi.test")"
equals 'presmerovani nevede na cizi web (zpetne lomitko)' /cizi.test "$(header Location --path-as-is "$url/1/\\cizi.test")"
equals 'podobna cesta se nepresmeruje' 200 "$(status "$url/10")"
equals 'heslo' '401 401 200' "$(status -H 'Host: secret.test' "$url/") $(status -u test:spatne -H 'Host: secret.test' "$url/") $(status -u test:heslo -H 'Host: secret.test' "$url/")"
equals 'heslo: jiny zapis domeny' '401 401 401' "$(status -H 'Host: secret.test.' "$url/") $(status -H 'Host: SECRET.test' "$url/") $(status -H 'Host: secret.test:8080' "$url/")"
equals 'heslo chrani i soubory' 401 "$(status -H 'Host: secret.test' "$url/style.css")"
equals 'heslo jen na sve domene' 200 "$(status "$url/")"
equals 'php ini' '300M 10' "$(value memory "$url/") $(value proc_open "$url/")"
equals 'php ini v konzoli' 300M "$(docker exec "$prefix-main" php -r 'echo ini_get("memory_limit");')"

# FastCGI (9000 = 0x2328) ani healthcheck (8081 = 0x1F91) nesmi byt dostupne ze site kontejneru
equals 'ze site je dostupny jen web' '' "$(docker exec "$prefix-main" cat /proc/net/tcp /proc/net/tcp6 | awk '$4 == "0A" && $2 !~ /^(0100007F|0B00007F):/ && $2 !~ /:1F90$/ { print $2 }')"

programs() { # supervisor hlasi web jako STARTING prvnich startsecs (5 s)
	local list
	for _ in $(seq 10); do
		list=$(docker exec "$prefix-$1" supervisorctl -c /etc/supervisor/supervisord.conf status | awk '{print $1, $2}' | sort | tr '\n' ' ')
		case $list in *STARTING*) sleep 1 ;; *) break ;; esac
	done
	echo "$list"
}
web=$([ "$server" = phpfpm ] && echo 'nginx RUNNING php-fpm RUNNING' || echo 'frankenphp RUNNING')
equals 'role all' "$(printf '%s\n' "$web" 'queue:queue_00 RUNNING queue:queue_01 RUNNING' | tr '\n' ' ')" "$(programs main)"
equals 'role web' "$web " "$(programs web)"
equals 'role worker, pocet z prostredi' 'queue:queue_00 RUNNING queue:queue_01 RUNNING queue:queue_02 RUNNING ' "$(programs worker)"
equals 'prikaz workeru' 'worker queue:consume' "$(docker logs "$prefix-worker" 2>&1 | grep -m1 '^worker')"
equals 'padajici worker se nepousti hned' ano "$(docker exec -e SUPERVISOR_PROCESS_NAME=test "$prefix-main" sh -c \
	's=$(date +%s); app-worker false; app-worker false; [ $(($(date +%s) - s)) -lt 4 ] || echo ano')"

workers=$(docker exec -e WORKERS_QUEUE=5 "$prefix-main" app-config workers | grep -E '^(\[|numprocs|command)' | tr '\n' ' ')
equals 'workery pro platformu' '[program:queue] command=/usr/local/bin/app-worker /usr/local/bin/php /var/www/html/bin/console queue:consume numprocs=5 ' "$workers"
equals 'json pro platformu' '*/5 * * * * queue:process --limit=10 postgres' "$(docker run --rm -i --user 65534:65534 --entrypoint app-config "$image" json - < "$dir/app/app.yml" | jq -r '.crons[0].schedule + " " + .crons[0].command + " " + .relationships.database')"

if [ "$server" = frankenphp ]; then
	url=http://127.0.0.1:$(port command 8080)
	equals 'command: pozadavek dostane proces' 'start GET /cs/a?x=1 HTTP/1.1' "$(value argument "$url/") $(value request "$url/cs/a?x=1")"
	equals 'command: index.php dostane proces' start "$(value argument "$url/index.php")"
	equals 'command: domena a IP klienta' 'web.test 203.0.113.7' "$(value Host -H 'Host: web.test' "$url/") $(value X-Real-Ip "${proxy[@]}" "$url/")"
	equals 'command: soubor webu vydava web' 'text/css; charset=utf-8' "$(header Content-Type "$url/style.css")"
	equals 'command: chybejici soubor dostane proces' start "$(value argument "$url/chybi.jpg")"
	equals 'command: skryty soubor a jiny .php' '404 404' "$(status "$url/.env") $(status "$url/jiny.php")"
	equals 'command: heslo' 401 "$(status -H 'Host: secret.test' "$url/")"
	equals 'command: WebSocket' 'echo ahoj' "$(python3 - "$(port command 8080)" <<-'E'
		import socket, sys
		s = socket.create_connection(('127.0.0.1', int(sys.argv[1])), 5)
		s.sendall(b'GET /ws HTTP/1.1\r\nHost: web.test\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGVzdHRlc3R0ZXN0dGVzdA==\r\n\r\n')
		data = b''
		while b'\r\n\r\n' not in data: data += s.recv(1000)
		s.sendall(b'ahoj\n')
		print((data.split(b'\r\n\r\n', 1)[1] + s.recv(1000)).decode().strip() if b' 101 ' in data else data)
	E
	)"
	equals 'command: programy' 'frankenphp RUNNING queue:queue_00 RUNNING queue:queue_01 RUNNING web RUNNING ' "$(programs command)"
	url=http://127.0.0.1:$(port command-web 8080)
	equals 'command: bez workeru proces nebezi, soubory ano' '502 200' "$(status "$url/") $(status "$url/style.css")"
fi

url=http://127.0.0.1:$(port plain 8080)
equals 'cizi: IP je adresa spojeni' ne "$(value REMOTE_ADDR "${proxy[@]}" "$url/" | sed 's/^203.0.113.7$/podvrzena/; /podvrzena/!s/.*/ne/')"
equals 'cizi: hlavicky proxy se neveri' '' "$(value HTTPS "${proxy[@]}" "$url/")$(value HTTP_X_APP_DEBUG_ALLOWED -H 'X-App-Debug-Allowed: 1' "$url/")$(value HTTP_X_APP_PREPROD_ALLOWED -H 'X-App-Preprod-Allowed: 1' "$url/")$(value HTTP_X_FORWARDED_PORT "${proxy[@]}" "$url/")"
equals 'cizi: port z vlastniho spojeni' web.test:8080 "$(value HTTP_HOST "${proxy[@]}" -H 'Host: web.test' "$url/")"
equals 'vychozi limit tela' 200 "$(send 6M /)"
url=https://127.0.0.1:$(port plain 443)
equals 'lokalni HTTPS' 'on 443 web.test' "$(value HTTPS "$url/") $(value SERVER_PORT "$url/") $(value HTTP_HOST -H 'Host: web.test' "$url/")"
equals 'testovaci rezim ne na 443' ne "$(value APP_TEST "$url/" | sed 's/^0*$/ne/')"
url=https://127.0.0.1:$(port plain 1420)
equals 'testovaci rezim na 1420' '1 web.test:1420' "$(value APP_TEST "$url/") $(value HTTP_HOST -H 'Host: web.test' "$url/")"
docker exec "$prefix-plain" php -r 'var_dump(mail("a@example.com", "predmet", "text"));' > "$dir/mail" 2>&1 || true
equals 'mail v CI se nedoruci, jen ulozi' '1 1' "$(grep -c 'bool(true)' "$dir/mail") $(docker exec "$prefix-plain" sh -c 'grep -l predmet /tmp/mail/*.eml | wc -l')"
equals 'dma ma vsechny knihovny' 0 "$(docker exec "$prefix-plain" ldd /usr/sbin/dma | grep -c 'not found' || true)"
[ -z "$failed" ]
