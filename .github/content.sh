#!/bin/sh
# Obsah image pro porovnani kandidata s vydanym (spousti se v kontejneru): verze balicku, rozsireni PHP (i PECL)
# a /usr/local/bin (composer, cachetool, frankenphp). Datum buildu ani digest ne - stejny obsah neni duvod k vydani.
dpkg-query -W -f '${Package} ${Version}\n'
if command -v php > /dev/null; then
	php -r 'foreach (get_loaded_extensions() as $e) { echo $e, " ", phpversion($e), "\n"; }'
fi
# nginx varianty -phpfpm neni z balicku
[ ! -x /usr/sbin/nginx ] || find /usr/sbin/nginx /etc/nginx -type f -exec sha256sum {} + | sort -k 2
sha256sum /usr/sbin/dma /usr/sbin/sendmail /usr/local/bin/* 2> /dev/null || true
