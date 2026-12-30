#!/bin/bash
# Starts Komga, Kavita and Suwayomi with a small generated comic library, for the contract tests.
# Writes connection details to servers.env. Everything here is throwaway test data.
set -euo pipefail
work=${1:-/tmp/servers}; mkdir -p "$work/library" "$work/suwayomi/local" "$work/kavita"
user=tester; password="Test-$(openssl rand -hex 8)"
for series in "Harbor Lights" "Paper Foxes"; do
  mkdir -p "$work/library/$series"
  for chapter in 1 2; do
    pages=$(mktemp -d)
    for page in 1 2 3; do convert -size 300x450 -background white -fill black -gravity center label:"$chapter-$page" "$pages/00$page.png"; done
    (cd "$pages" && zip -q "$work/library/$series/$series Ch.00$chapter.cbz" ./*.png)
  done
done
cp -r "$work/library/." "$work/suwayomi/local/"; chmod -R a+rwX "$work"

docker run -d --name komga -p 25600:25600 -v "$work/library:/data:ro" gotson/komga:1.30.3 >/dev/null
docker run -d --name kavita -p 5000:5000 -v "$work/library:/manga:ro" -v "$work/kavita:/kavita/config" jvmilazz0/kavita:0.9.2 >/dev/null
docker run -d --name suwayomi -p 4567:4567 -v "$work/suwayomi:/home/suwayomi/.local/share/Tachidesk" \
  -e AUTH_MODE=ui_login -e AUTH_USERNAME=$user -e AUTH_PASSWORD="$password" ghcr.io/suwayomi/suwayomi-server:v2.4.2373 >/dev/null
docker run -d --name suwayomi-basic -p 4568:4567 -e AUTH_MODE=basic_auth -e AUTH_USERNAME=$user -e AUTH_PASSWORD="$password" \
  ghcr.io/suwayomi/suwayomi-server:v2.4.2373 >/dev/null
docker run -d --name suwayomi-simple -p 4569:4567 -e AUTH_MODE=simple_login -e AUTH_USERNAME=$user -e AUTH_PASSWORD="$password" \
  ghcr.io/suwayomi/suwayomi-server:v2.4.2373 >/dev/null

wait_for() { # name, url: any HTTP answer below 500 means it's up
  for _ in $(seq 90); do
    code=$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$2" || true)
    [ "$code" -gt 0 ] && [ "$code" -lt 500 ] && { echo "$1 is up ($code)"; return; }
    sleep 2
  done
  echo "$1 did not start"; docker logs --tail 60 "$1"; return 1
}
wait_for komga http://localhost:25600/api/v1/claim
wait_for kavita http://localhost:5000/api/health
for name in suwayomi:4567 suwayomi-basic:4568 suwayomi-simple:4569; do wait_for "${name%:*}" "http://localhost:${name#*:}/api/graphql"; done

json() { curl -sS --fail-with-body -H 'Content-Type: application/json' "$@"; }
email=tester@example.com
curl -sS --fail-with-body -X POST http://localhost:25600/api/v1/claim -H "X-Komga-Email: $email" -H "X-Komga-Password: $password" >/dev/null
komga_key=$(json -u "$email:$password" -d '{"comment":"tests"}' http://localhost:25600/api/v2/users/me/api-keys | jq -r .key)
json -u "$email:$password" http://localhost:25600/api/v1/libraries -d '{"name":"Comics","root":"/data","importComicInfoBook":true,
  "importComicInfoSeries":true,"importComicInfoCollection":true,"importComicInfoReadList":true,"importComicInfoSeriesAppendVolume":true,
  "importEpubBook":true,"importEpubSeries":true,"importMylarSeries":true,"importLocalArtwork":true,"importBarcodeIsbn":false,
  "scanForceModifiedTime":false,"scanInterval":"DISABLED","scanOnStartup":false,"scanCbx":true,"scanPdf":true,"scanEpub":true,
  "scanDirectoryExclusions":[],"repairExtensions":false,"convertToCbz":false,"emptyTrashAfterScan":false,"seriesCover":"FIRST",
  "hashFiles":false,"hashPages":false,"hashKoreader":false,"analyzeDimensions":true,"oneshotsDirectory":null}' >/dev/null

json http://localhost:5000/api/Account/register -d "{\"username\":\"$user\",\"email\":\"$email\",\"password\":\"$password\"}" > "$work/kavita-user.json"
token=$(jq -r .token "$work/kavita-user.json")
kavita_key=$(json -H "Authorization: Bearer $token" http://localhost:5000/api/Account/create-auth-key -d '{"keyLength":32,"name":"tests","expiresUtc":null}' | jq -r .key)
# Which metadata provider a manga library accepts isn't documented, and it doesn't matter here.
for provider in 3 4 2; do
  json -H "Authorization: Bearer $token" http://localhost:5000/api/Library/create -d '{"id":0,"name":"Manga","type":0,"folders":["/manga"],
  "folderWatchMode":0,"includeInDashboard":true,"includeInSearch":true,"manageCollections":false,"manageReadingLists":false,"allowScrobbling":false,
  "allowMetadataMatching":false,"enableMetadata":true,"removePrefixForSortName":false,"inheritWebLinksFromFirstChapter":false,"defaultLanguage":"",
  "metadataProvider":'$provider',"fileGroupTypes":[1,2,3,4],"excludePatterns":[]}' >/dev/null 2>&1 && break
done

for _ in $(seq 60); do
  a=$(curl -s -u "$email:$password" "http://localhost:25600/api/v1/books?media_status=READY" | jq -r '.totalElements // 0')
  b=$(json -H "Authorization: Bearer $token" "http://localhost:5000/api/Series/all-v2?PageNumber=1&PageSize=20" \
    -d '{"id":0,"name":"","statements":[],"combination":1,"limitTo":0,"entityType":0,"sortOptions":{"sortField":1,"isAscending":true}}' | jq 'length' || echo 0)
  [ "$a" = 4 ] && [ "$b" = 2 ] && break
  sleep 2
done
echo "Scanned: Komga $a books, Kavita $b series"
cat > "$work/servers.env" <<EOF
TEST_USER=$user
TEST_EMAIL=$email
TEST_PASSWORD=$password
KOMGA_KEY=$komga_key
KAVITA_KEY=$kavita_key
EOF
