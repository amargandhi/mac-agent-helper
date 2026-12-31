#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
source packaging/service.sh
source tools/inputs.sh

scratch=${SCRATCH_PATH:-.scratch/packaging/out}
adhoc=0 feed='' key=''
kind='Development build'
while (( $# )); do
    case $1 in
        --scratch-path) scratch=${2:?Give a Swift build folder}; shift 2 ;;
        --ad-hoc) adhoc=1; shift ;;
        --for-release) kind=''; adhoc=1; shift ;;      # for release/build.sh, which signs again
        --feed) feed=${2:?Give an address after --feed}; shift 2 ;;      # for a test copy. A release takes both from packaging/Info.plist
        --feed-key) key=${2:?Give the public key after --feed-key}; shift 2 ;;
        *) print -u2 'Usage: tools/bundle.sh [--scratch-path folder] [--ad-hoc] [--feed address --feed-key public-key]'; exit 2 ;;
    esac
done
check_agent_files || exit 1
app='dist/Mac Agent Helper.app'
# An earlier build that was changed by hand is somebody's work. Better to hear that before the long part.
if exists "$app"; then check_bundle "$app"; fi

base=$PWD/.scratch/packaging
export CLANG_MODULE_CACHE_PATH=$base/clang TMPDIR=$base/tmp
mkdir -p "$base"/{cache,conf,sec,clang,tmp} "$scratch" dist
build=(swift build --disable-sandbox -j 4 --scratch-path "${scratch:a}" --cache-path "$base/cache"
       --config-path "$base/conf" --security-path "$base/sec" -c release -debug-info-format none --arch arm64)
stage=$(mktemp -d dist/.bundle.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Mac Agent Helper.app"
bin=$bundle/Contents/MacOS
resources=$bundle/Contents/Resources
mkdir -p "$bin" "$resources"

# The build number stays the time of the build, yyyyMMddHHmm in UTC: 1.0.0 takes a larger plain number as an update (UpdateBuild.isNewer).
# The commit and the commit's time go in beside it, for the newer-build checks in deploy.sh and send.sh. Changes not yet committed mark the
# commit -dirty. A copy without history, as release/public.sh makes, has both in packaging/Info.plist already. Otherwise there is no commit.
version=$(date -u +%Y%m%d%H%M)
commit='' committed=''
if [[ $(git rev-parse --show-toplevel 2>/dev/null) == "${PWD:A}" ]]; then
    if commit=$(git rev-parse --verify -q 'HEAD^{commit}') && committed=$(git log -1 --format=%ct HEAD); then
        state=$(git status --porcelain 2>/dev/null) && [[ -z $state ]] || commit+=-dirty      # a state that cannot be read is not clean
    else commit='' committed=''; fi
else
    commit=$(plutil -extract AgentHelperCommit raw packaging/Info.plist 2>/dev/null) || commit=''
    committed=$(plutil -extract AgentHelperCommitTime raw packaging/Info.plist 2>/dev/null) || committed=''
fi
info=$bundle/Contents/Info.plist
plutil -replace CFBundleVersion -string "$version" -o "$info" packaging/Info.plist
plutil -remove AgentHelperCommit "$info" 2>/dev/null || true
plutil -remove AgentHelperCommitTime "$info" 2>/dev/null || true
if [[ $commit =~ '^[0-9a-f]{40}(-dirty)?$' && $committed == <-> ]]; then
    plutil -insert AgentHelperCommit -string "$commit" "$info"
    plutil -insert AgentHelperCommitTime -string "$committed" "$info"
fi
# For the owner's own Macs, from here or over SSH. A download would need a Developer ID and Apple's check, which these scripts never do.
if [[ -n $kind ]]; then plutil -insert AgentHelperBuildKind -string "$kind" "$info"; fi
if [[ -n $feed ]]; then plutil -replace SUFeedURL -string "$feed" "$info"; plutil -replace SUPublicEDKey -string "$key" "$info"; fi
helper=$PWD/$stage/Helper.plist
plutil -replace CFBundleIdentifier -string com.agenthelper.helper -o "$helper" "$info"
plutil -replace CFBundleExecutable -string agent-helperd "$helper"
for field in AppIconIdea CFBundleIconFile CFBundleIconName CFBundlePackageType LSUIElement; do
    plutil -remove "$field" "$helper"
done
plutil -lint -s "$helper" "$info"

products=$("${build[@]}" --show-bin-path)
for product in AgentHelperApp agentbar agent-helperd; do
    flags=()
    if [[ $product == agent-helperd ]]; then
        flags=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$helper")
    fi
    "${build[@]}" --product "$product" "${flags[@]}"
    install -m 755 "$products/$product" "$bin/$product"
    # A third of each program was the names of its own functions, which macOS never reads. The one with the names stays in the build folder, with the same UUID,
    # and `atos -o` reads a crash report or a sample with it.
    strip "$bin/$product" 2>> "$stage/strip.log" || { cat "$stage/strip.log" >&2; exit 1; }
    [[ $(dwarfdump --uuid "$bin/$product" | cut -d' ' -f2) == "$(dwarfdump --uuid "$products/$product" | cut -d' ' -f2)" ]] || fail "$product is not the one that was built."
done
# Sparkle and the door to it. The app opens them only for a person's click on Update. Swift takes the pinned file and checks its sum.
# The file is public, so nobody's sign-in is looked for: without a screen that ends the build.
frameworks=$bundle/Contents/Frameworks sparkle=$bundle/Contents/Frameworks/Sparkle.framework
mkdir "$frameworks"
door=("${build[@]}" --disable-keychain --disable-netrc --package-path packaging/door --scratch-path "${scratch:a}/door" --product UpdateDoor)
"${door[@]}"
made=$("${door[@]}" --show-bin-path)
install -m 755 "$made/libUpdateDoor.dylib" "$frameworks/libUpdateDoor.dylib"
ditto --norsrc --arch arm64 "$made/Sparkle.framework" "$sparkle"
# Not needed here: what only a sandboxed app uses, what only a compiler reads, and languages the app does not have.
rm -rf "$sparkle"/{XPCServices,Headers,PrivateHeaders,Modules} "$sparkle"/Versions/B/{XPCServices,Headers,PrivateHeaders,Modules}
for item in "$sparkle"/Versions/B/Resources/*.lproj(N) "$sparkle"/Versions/B/Updater.app/Contents/Resources/*.lproj(N); do
    [[ ${item:t:r} == (Base|en|ja|zh_CN|zh-Hans) ]] || rm -rf "$item"
done
[[ -x $sparkle/Versions/B/Autoupdate && -x $sparkle/Versions/B/Updater.app/Contents/MacOS/Updater && $(otool -l "$frameworks/libUpdateDoor.dylib") == *'path @loader_path (offset'* ]] || fail 'Sparkle is not whole. Retry with a fresh scratch folder.'
otool -X -P "$bin/agent-helperd" > "$stage/embedded.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$stage/embedded.plist") == com.agenthelper.helper &&
   $(plutil -extract CFBundleVersion raw "$stage/embedded.plist") == "$version" ]] ||
    { print -u2 'The helper metadata is missing or stale. Retry with a fresh scratch folder.'; exit 1; }
for item in $agentFiles; do
    mkdir -p "$resources/agent/${item:h}"
    cp -p "packaging/agent/$item" "$resources/agent/$item"
    cmp -s "packaging/agent/$item" "$resources/agent/$item" || fail "Could not verify $item. Check free space and try again."
done
# The app installs itself with these. The signature below covers them, and every copy is checked against it before use.
mkdir "$resources/install"
for item in $installerFiles; do
    zsh -n "packaging/$item"
    install -m 755 "packaging/$item" "$resources/install/$item"
    cmp -s "packaging/$item" "$resources/install/$item" || fail "Could not verify $item. Check free space and try again."
done
mkdir "$resources/notices"
for item in $noticeFiles; do
    install -m 644 "$item" "$resources/notices/${item:t}"
    cmp -s "$item" "$resources/notices/${item:t}" || fail "Could not verify $item. Check free space and try again."
done
if [[ -f LICENSE ]]; then install -m 644 LICENSE "$resources/notices/LICENSE"; fi      # our own, once the source is public
mkdir "$resources/engine"
# The engine of 1.0.0 takes two keys only. A source whose VPN file allows a pre-shared key must not be built with it (release/steps.sh says the same).
if grep -qsE '"\[Peer\]": \[[^]]*"PresharedKey"' Sources/ProxyKit/Keys.swift &&
    [[ $(shasum -a 256 Engine/tunnel/engine | cut -c1-64) == f8b048fd2163052d7ec7fa496831a51c7f7864c625edc127fa2f88d4eb32fff5 ]]; then
    fail 'The app takes pre-shared keys, but the VPN engine is still the one that cannot. Build the engine again and pin it first.'
fi
for item in $engineFiles; do
    sum=$(shasum -a 256 "Engine/tunnel/$item" | cut -c1-64)
    grep -q "\"$sum\"" Sources/ProxyKit/EngineSum.swift || fail "Engine/tunnel/$item is not the one the helper was written for."
    install -m $([[ $item == engine ]] && print 755 || print 644) "Engine/tunnel/$item" "$resources/engine/$item"
    cmp -s "Engine/tunnel/$item" "$resources/engine/$item" || fail "Could not verify $item. Check free space and try again."
done
# The languages. The build has made one folder for each file in Sources/AppUI/Languages. Only a language that has every text goes in,
# and macOS offers exactly those. The reasons in its permission questions are texts called Info.… in the same files.
languages=($(tools/language.py complete))
(( ${languages[(Ie)en-GB]} )) || fail 'The English texts are not complete. Run tools/language.py check en-GB.'
plutil -replace CFBundleDevelopmentRegion -string en-GB "$info"
plutil -replace CFBundleLocalizations -json "[\"${(j:",":)languages}\"]" "$info"
for language in $languages; do
    made=$products/AgentHelper_AppUI.bundle/Contents/Resources/$language.lproj
    [[ -f $made/$language.strings ]] || fail "The build has no texts for $language. Retry with a fresh scratch folder."
    ditto --norsrc "$made" "$resources/$language.lproj"
    # The compiler writes them as XML in UTF-16. The same texts in Apple's binary form are less than half of that, and open in half the time.
    plutil -convert binary1 "$resources/$language.lproj/$language.strings" "$resources/$language.lproj"/*.stringsdict(N)
    plutil -convert json -o - "$made/$language.strings" | jq -c 'with_entries(select(.key | startswith("Info.")) | .key |= ltrimstr("Info."))' > "$stage/reasons.json"
    plutil -convert binary1 -o "$resources/$language.lproj/InfoPlist.strings" "$stage/reasons.json"
    if [[ $language == en-GB ]]; then
        jq -r 'to_entries[] | "\(.key)\t\(.value)"' "$stage/reasons.json" | while IFS=$'\t' read -r reason words; do plutil -replace "$reason" -string "$words" "$info"; done
    fi
done
# The films of the set-up, made by tools/setup-film.
films=$products/AgentHelper_AppUI.bundle/Contents/Resources/Films
[[ -s $films/hello.mahfilm ]] || fail 'The build has no set-up films. Retry with a fresh scratch folder.'
ditto --norsrc "$films" "$resources/Films"
# AppIconIdea in packaging/Info.plist names the app icon in packaging/icons. packaging/icons/draw.py draws it.
idea=$(plutil -extract AppIconIdea raw "$info")
[[ $idea =~ '^[A-Za-z]+$' && -f packaging/icons/$idea.icon/icon.json ]] ||
    { print -u2 "There is no app icon called $idea in packaging/icons."; exit 1; }
ditto --norsrc "packaging/icons/$idea.icon" "$stage/AppIcon.icon"   # the document's name becomes the icon's name
mkdir "$stage/assets"
# Full paths: actool hands the work to a service that may be running in another folder.
xcrun actool "$PWD/$stage/AppIcon.icon" "$PWD/packaging/Symbols.xcassets" --compile "$PWD/$stage/assets" --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 26.0 --output-partial-info-plist "$PWD/$stage/icon.plist" --output-format human-readable-text > "$stage/actool.log" 2>&1 &&
    [[ -s $stage/assets/Assets.car && $(plutil -extract CFBundleIconName raw "$stage/icon.plist") == AppIcon ]] ||
    { cat "$stage/actool.log" >&2; print -u2 'The app icon did not compile. Use Xcode 26 or later and try again.'; exit 1; }
install -m 644 "$stage/assets/Assets.car" "$resources/Assets.car"
swift packaging/Icon.swift "$stage/AppIcon.icon" "$resources/AppIcon.icns"

identity=''
if (( !adhoc )); then
    identity=$(security find-identity -v -p codesigning |
        awk '/"Apple Development: / && !seen++ {print $2}') ||
        fail 'Could not check signing identities. Check Keychain access or choose --ad-hoc.'
fi
if [[ -z $identity ]]; then
    print -u2 'Warning: using ad hoc signing. macOS may ask again for permissions after an update.'
    identity=-
fi
sign=(codesign --force --options runtime --timestamp=none --sign "$identity")
for item in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle" "$frameworks/libUpdateDoor.dylib"; do "${sign[@]}" "$item"; done
# The hardened runtime keeps an app from asking for Location without this. Only the helper asks, for a rule that names a Wi-Fi network.
"${sign[@]}" -i com.agenthelper.helper --entitlements packaging/Helper.entitlements "$bin/agent-helperd"
"${sign[@]}" -i com.agenthelper.agentbar "$bin/agentbar"
# The name that people type is a second name of that program, and the signature of the app covers where it leads.
ln -s agentbar "$bin/MacAgentHelper"
"${sign[@]}" "$bundle"
codesign --verify --deep --strict "$bundle"

# One build at a time saves its app. The earlier one stays beside it until the new one is in place and checked.
zmodload zsh/system
: >> dist/.bundle.lock
zsystem flock -t 60 -f publishing dist/.bundle.lock || fail 'Another build is saving the app. Wait for it to finish.'
kept=''
if exists "$app"; then
    (check_bundle "$app") || exit 1
    kept=$(mktemp -d dist/.earlier.XXXXXXXX)
    mv "$app" "$kept/"
fi
built=$(identity "$bundle")
if put "$bundle" "$app" && (check_bundle "$app"); then
    if [[ -n $kept ]] && verified "$kept/${app:t}"; then
        rm -rf "$kept"
    elif [[ -n $kept ]]; then
        warn "Somebody changed the earlier build, so it was kept. It is $kept/${app:t}."
    fi
    if [[ -n $kind ]]; then print "Built and verified $app. It is a development build, for your own Macs."
    else print "Built and verified $app. It is not signed for others yet."; fi
    exit 0
fi
if [[ -n $kept ]]; then
    if [[ $(identity "$app") == "$built" ]]; then mv "$app" "$stage/refused.app"; fi
    if put "$kept/${app:t}" "$app"; then rmdir "$kept"; else print -ru2 -- "The earlier build is safe at $kept/${app:t}."; fi
fi
fail 'Could not save the new build. Check free space in dist and try again.'
