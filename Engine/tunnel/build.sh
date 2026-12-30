#!/bin/sh
set -eu
umask 077
case "${1-}" in
    /*) go=$1 ;;
    *) echo 'Usage: ./build.sh /absolute/path/to/go' >&2; exit 2 ;;
esac
cd "$(dirname "$0")"
export LC_ALL=C GOMAXPROCS=2
# Go compiles whatever lies in this folder and follows links, so only the known plain files may be here.
known='.DS_Store SECURITY.md SHA256SUMS USE.md build.sh build_test.sh engine engine.sb go.mod go.sum main.go policy.go policy_test.go repair_test.go tunnel_test.go vendor.patch wire.go'
odd=$(find . ! -type f ! -type d; find . -mindepth 1 -path ./vendor -prune -o -type d ! -name . -print; for f in $(find . -maxdepth 1 -type f | sed 's|^\./||'); do case " $known " in (*" $f "*) ;; (*) echo "$f" ;; esac; done)
test -z "$odd" || { echo "These do not belong here, so nothing was built:" "$odd" >&2; exit 1; }
export CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 GOARM64=v8.0
export GOENV=off GOFLAGS='-mod=vendor -p=2' GOWORK=off GOTOOLCHAIN=local
export GOPROXY=off GOSUMDB=off GOTELEMETRY=off
export GOPATH="$PWD/../.gopath" GOCACHE="$PWD/../.gocache" GOTMPDIR="$PWD/../.gotmp"
export TMPDIR="$GOTMPDIR"
mkdir -p "$GOPATH" "$GOCACHE" "$GOTMPDIR"
dir=$(mktemp -d "$PWD/.build.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
"$go" version
test "$(cat main.go policy.go wire.go | wc -l)" -le 505
# vendor must be the supplied tree plus vendor.patch and nothing else.
echo "807b1419dc46d23b4e2b5b42c52a424ef2e3e3a6880a3823119c4c71313e88b3  vendor.patch" | shasum -a 256 -c
cp -R vendor "$dir/vendor"
patch -R -s -p1 -d "$dir" < vendor.patch
(cd "$dir" && find vendor -type f | sort | tr '\n' '\0' | xargs -0 shasum -a 256) > "$dir/names"
test "$(shasum -a 256 < "$dir/names")" = "dcd104fa5310e4bedb5af0f3f10f1604cc75153444a2bb62abcffe8d90bfc4ca  -" || {
    echo "vendor differs from the supplied tree plus vendor.patch" >&2
    exit 1
}
rm -rf "$dir/vendor"
./build_test.sh
"$go" vet ./...
"$go" build -trimpath -buildvcs=false -o "$dir/audit" .
"$go" tool nm "$dir/audit" > "$dir/names"
if grep -E ' (net\.(Dial|Listen|socket|internetSocket|\(\*Dialer\)\.Dial|\(\*Resolver\)\.lookup)|((syscall|golang.org/x/sys/unix)\.(Socket|Bind|Listen|Connect|Accept))|golang.zx2c4.com/wireguard/(conn\.\(\*StdNetBind\)|tun\.CreateTUN|device\.\(\*Device\)\.Ipc(Get|Handle)))' "$dir/names"; then
    echo "Unexpected network or control path" >&2
    exit 1
fi
build() {
    "$go" build -a -trimpath -buildvcs=false -ldflags='-s -w -buildid=' -o "$1" .
}
build "$dir/first"
build "$dir/second"
cmp "$dir/first" "$dir/second"
nm -u "$dir/first" > "$dir/names"
if grep -E '_(socket|socketpair|connect|connectx|listen|accept|bind|sendto|sendmsg|getaddrinfo)([$].*)?$' "$dir/names"; then
    echo "Unexpected host socket import" >&2
    exit 1
fi
export ENGINE="$dir/first"
"$go" test -count=1 -v -parallel 12 -timeout 270s ./...
for target in FuzzSettings FuzzRequest; do
    "$go" test -run '^$' -fuzz "^$target\$" -fuzztime=3s -parallel=1 .
done
mv "$dir/first" engine
shasum -a 256 engine engine.sb go.mod go.sum vendor.patch main.go policy.go wire.go build.sh build_test.sh *_test.go USE.md SECURITY.md > "$dir/sums"
mv "$dir/sums" SHA256SUMS
wc -c engine
codesign -dvvv engine 2>&1 | grep '^CDHash='
cat SHA256SUMS
