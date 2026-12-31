#!/bin/zsh
# Saving and signing in tools/bundle.sh, run in the fixture folder after its first build. Give the Swift build folder.
set -euo pipefail
[[ -n ${TEST_ROOT:-} && $PWD == "$TEST_ROOT/Example project" ]] || exit 75
out=$1
log=$TEST_ROOT/bundle.log
app='dist/Mac Agent Helper.app'
bad() { print -u2 "bundle: $1"; cat "$log" >&2; exit 1; }
build() { code=0; tools/bundle.sh --scratch-path "$out" "$@" > "$log" 2>&1 || code=$?; }
only_app() { [[ $(print -rl dist/*(DN:t) | grep -v lock) == 'Mac Agent Helper.app' && ! -e $app/${app:t} ]] || bad "$1: $(ls -A dist)"; }

# 9. Each agent file is needed, and that is known before Swift starts.
source tools/inputs.sh
for item in $agentFiles; do
    mv "packaging/agent/$item" held
    build --ad-hoc
    (( code )) && grep -q "${item:t}" "$log" && ! grep -q Compiling "$log" || bad "built without $item"
    mv held "packaging/agent/$item"
done

# The VPN program goes in only as the helper knows it, and stays the same through signing.
cp Engine/tunnel/engine.sb held; print '(allow default)' >> Engine/tunnel/engine.sb
build --ad-hoc
(( code )) && grep -q 'engine.sb is not the one' "$log" || bad 'took a VPN program the helper does not know'
mv held Engine/tunnel/engine.sb
# The engine of 1.0.0 never goes into an app that takes pre-shared keys, even when the helper is pinned to it.
cp Engine/tunnel/engine held; cp Sources/ProxyKit/EngineSum.swift held.sum
cp "$TEST_ROOT/two-key-engine" Engine/tunnel/engine; print -r -- "// \"$(shasum -a 256 Engine/tunnel/engine | cut -c1-64)\"" >> Sources/ProxyKit/EngineSum.swift
build --ad-hoc
(( code )) && grep -q 'still the one that cannot' "$log" || bad 'took the two-key engine into an app that takes pre-shared keys'
mv held Engine/tunnel/engine; mv held.sum Sources/ProxyKit/EngineSum.swift
for item in $engineFiles; do cmp -s "Engine/tunnel/$item" "$app/Contents/Resources/engine/$item" || bad "$item is not in the app as it was made"; done

# 6. An earlier build changed by hand stays as it is.
file="$app/Contents/Resources/agent/rules-line.md"
cp "$file" held; print edited > "$file"
build --ad-hoc
(( code )) && [[ $(<"$file") == edited ]] || bad 'lost a build that was changed by hand'
cp held "$file"; rm held

# An edit that comes after the earlier build was checked, just as it leaves its place, is kept too.
mkdir -p boundary
print '#!/bin/sh\ncase "$2" in dist/.earlier.*) echo edited > "dist/Mac Agent Helper.app/Contents/Resources/agent/rules-line.md" ;; esac\nexec /usr/bin/mktemp "$@"' > boundary/mktemp
chmod +x boundary/mktemp
(
    path=("$PWD/boundary" $path)
    [[ $(whence -p mktemp) == "$PWD/boundary/mktemp" ]] || bad 'the stand-in for mktemp would not run'
    build --ad-hoc
)
[[ $(cat dist/.earlier.*/*.app/Contents/Resources/agent/rules-line.md) == edited && $(<"$file") != edited ]] || bad 'lost an edit made as the earlier build left its place'
grep -q 'It is dist/.earlier' "$log" || bad 'did not say where the changed build is'
rm -r dist/.earlier.* boundary

# 25. A failed look for signing identities is not the same as finding none. Stand-ins only: no real identity is used.
mkdir -p stand-ins
print '#!/bin/sh\necho "$1" >> "$TEST_ROOT/asked-security"; exit "${SECURITY_SAYS:-0}"' > stand-ins/security
chmod +x stand-ins/security
(
    path=("$PWD/stand-ins" $path)
    [[ $(whence -p security) == "$PWD/stand-ins/security" ]] || bad 'the stand-in for security would not run'
    before=$(stat -f %i "$app")
    SECURITY_SAYS=1 build
    (( code )) && [[ $(stat -f %i "$app") == "$before" ]] || bad 'signed after a failed look for identities'
    build
    (( code == 0 )) && grep -q 'Warning: using ad hoc' "$log" || bad 'an empty search should only warn'
    rm "$TEST_ROOT/asked-security"
    build --ad-hoc
    (( code == 0 )) && [[ ! -e $TEST_ROOT/asked-security ]] || bad 'looked for identities although ad hoc was chosen'
)

# 6. Two builds finishing together leave one app. Neither goes inside the other.
tools/bundle.sh --scratch-path "$out" --ad-hoc > "$log" 2>&1 & first=$!
tools/bundle.sh --scratch-path "$out" --ad-hoc > "$log.2" 2>&1 & second=$!
wait $first || bad 'the first of two builds failed'
wait $second || { cat "$log.2" >&2; bad 'the second of two builds failed'; }
only_app 'two builds left more than one app'
codesign --verify --deep --strict "$app"

# 6. If the new app cannot be saved, the earlier one is back.
before=$(stat -f %i "$app")
print '\nput() { if [[ $1 == */.bundle.* ]]; then return 1; fi; command mv "$1" "$2"; }' > held
cp packaging/service.sh service.held
{ sed "/^if \[\[ \${ZSH_ARGZERO/,\$d" service.held; cat held; } > packaging/service.sh
build --ad-hoc
(( code )) && [[ $(stat -f %i "$app") == "$before" ]] || bad 'the earlier build did not come back'
only_app 'a failed save left something behind'
sed 's/return 1; fi; command.*/return 1; fi; return 1; }/' held > held2
{ sed "/^if \[\[ \${ZSH_ARGZERO/,\$d" service.held; cat held2; } > packaging/service.sh
build --ad-hoc
kept=(dist/.earlier.*/"${app:t}"(N))
(( code && $#kept == 1 )) && [[ $(stat -f %i "$kept[1]") == "$before" ]] && grep -q 'earlier build is safe' "$log" || bad 'lost the earlier build when it could not go back'
mv "$kept[1]" "$app"; rmdir dist/.earlier.*
mv service.held packaging/service.sh
rm -r held held2 stand-ins

# The commit and its time go in beside the build number, which stays the time of the build. Made-up commits with set times, in a history of this folder alone.
info() { plutil -extract "$1" raw "$app/Contents/Info.plist" 2>/dev/null; }
embedded() { otool -X -P "$app/Contents/MacOS/agent-helperd" | plutil -extract "$1" raw - 2>/dev/null; }
repo=(env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name='Example Builder' -c user.email=builder@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null)
$repo init -q .
print 'dist/\n.scratch/' > .gitignore
$repo add -A
GIT_AUTHOR_DATE=2026-01-02T03:04:05Z GIT_COMMITTER_DATE=2026-01-02T03:04:05Z $repo commit -q -m past
past=$($repo rev-parse HEAD)
before=$(date -u +%Y%m%d%H%M)
build --ad-hoc
(( code == 0 )) && [[ $(info AgentHelperCommit) == "$past" && $(info AgentHelperCommitTime) == 1767323045 ]] || bad 'the app does not say its commit'
[[ $(info CFBundleVersion) == <-> ]] && (( $(info CFBundleVersion) >= before )) || bad 'the build number is no longer the time of the build'
[[ $(embedded AgentHelperCommit) == "$past" && $(embedded CFBundleVersion) == "$(info CFBundleVersion)" ]] || bad 'the helper does not know its commit'
# Changes not yet committed are marked.
print change >> ThirdPartyNotices.md
build --ad-hoc
(( code == 0 )) && [[ $(info AgentHelperCommit) == "$past-dirty" && $(info AgentHelperCommitTime) == 1767323045 ]] || bad 'a build with changes not yet committed is not marked'
$repo checkout -q -- ThirdPartyNotices.md
# A copy without history, as release/public.sh makes it, takes both from packaging/Info.plist.
rm -rf .git .gitignore
cp packaging/Info.plist held
plutil -insert AgentHelperCommit -string "$past" packaging/Info.plist
plutil -insert AgentHelperCommitTime -string 1767323045 packaging/Info.plist
build --ad-hoc
(( code == 0 )) && [[ $(info AgentHelperCommit) == "$past" && $(info AgentHelperCommitTime) == 1767323045 ]] || bad 'a copy without history lost its commit'
# Without either, no commit, as before.
mv held packaging/Info.plist
build --ad-hoc
(( code == 0 )) && [[ $(info CFBundleVersion) == <-> && -z $(info AgentHelperCommit) && -z $(info AgentHelperCommitTime) ]] || bad 'a build without a commit claims one'
print 'Bundle checks passed.'
