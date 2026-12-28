# Dotazy na Docker Hub, ktere se nepocitaji do limitu stahovani (HEAD manifestu, API webu) - GET manifestu
# (docker pull, docker manifest inspect, imagetools inspect) ano a limit uctu je spolecny pro vsechny buildy.
# shellcheck shell=bash

hub_digest() { # <repo>:<tag>
  local repo=${1%%:*} tag=${1#*:} token
  case $repo in */*) ;; *) repo=library/$repo ;; esac
  token=$(curl -fsS "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$repo:pull" | jq -r .token)
  curl -fsSI -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
    "https://registry-1.docker.io/v2/$repo/manifests/$tag" | tr -d '\r' | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: //p'
}

hub_tag_exists() { # <repo>:<tag>, jina chyba nez 404 skript ukonci
  local code
  code=$(curl -sS -o /dev/null -w '%{http_code}' "https://hub.docker.com/v2/repositories/${1%%:*}/tags/${1#*:}")
  case $code in 200) return 0 ;; 404) return 1 ;; *) echo "Docker Hub: $1 HTTP $code" >&2; exit 1 ;; esac
}

release_date() { # <datum> <repo>:<tag s DATE misto data>... - datum vydani, ktere jeste zadny z tagu nema: 20261228, druhe vydani dne 20261228-2
  local day=$1 date=$1 n=1 tag used; shift
  while :; do
    used=
    for tag in "$@"; do
      if hub_tag_exists "${tag/DATE/$date}"; then used=1; break; fi
    done
    [ -n "$used" ] || { echo "$date"; return; }
    n=$((n + 1)); date="$day-$n"
  done
}
