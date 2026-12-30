#!/bin/sh
# build.sh must refuse anything that does not belong here before it runs Go. Go is a stand-in that only notes that it was reached.
set -eu
cd "$(dirname "$0")"
t=$(mktemp -d "${TMPDIR:-/tmp}/build-test.XXXXXXXX")
trap 'rm -rf "$t"' EXIT
printf '#!/bin/sh\ntouch "%s/reached"\nexit 7\n' "$t" > "$t/go"
chmod 700 "$t/go"
mkdir -p "$t/w/tunnel/vendor/golang.org/x/net"
for f in *; do test "$f" = vendor || cp "$f" "$t/w/tunnel/"; done
echo 'package evil' > "$t/evil.go"
# expect name reached|refused
expect() {
    rm -f "$t/reached"
    "$t/w/tunnel/build.sh" "$t/go" > "$t/said" 2>&1 && { echo "FAIL $1: build.sh ended well" >&2; exit 1; }
    if test -e "$t/reached"; then got=reached; else got=refused; fi
    test "$got" = "$2" || { echo "FAIL $1: $got" >&2; cat "$t/said" >&2; exit 1; }
    echo "ok   $1: $got"
}
cd "$t/w/tunnel"
expect 'the folder as supplied' reached
ln -s "$t/evil.go" vendor/golang.org/x/net/evil.go; expect 'a linked .go file in vendor' refused; rm vendor/golang.org/x/net/evil.go
ln -s "$t" vendor/golang.org/x/more; expect 'a linked folder in vendor' refused; rm vendor/golang.org/x/more
cp "$t/evil.go" extra.go; expect 'an extra .go file' refused; rm extra.go
cp "$t/evil.go" extra.s; expect 'an extra .s file' refused; rm extra.s
mv policy.go "$t/policy.go"; ln -s "$t/policy.go" policy.go; expect 'a linked source file' refused; rm policy.go; mv "$t/policy.go" .
mkdir more; expect 'an extra folder' refused; rmdir more
expect 'the folder as supplied, again' reached
