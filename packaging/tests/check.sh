#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h:h}"
packaging/tests/rbuild.sh
packaging/tests/measure.sh
base=$PWD/.scratch/packaging
export CLANG_MODULE_CACHE_PATH=$base/clang TMPDIR=$base/tmp
mkdir -p "$base"/{clang,tmp,cache,conf,sec}
root=$(mktemp -d "$TMPDIR/check.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
export AGENTHELPER_HOME="$root/data"
export TEST_ROOT=$root
here=$PWD
fixture="$root/Example project"
mkdir -p "$fixture"/{tools,packaging/agent,Tests/PackagingTests,Sources/AppUI,Sources/ProxyKit,Engine/tunnel}
cp Engine/tunnel/engine{,.sb} "$fixture/Engine/tunnel/"
git show bfd21fb6:Engine/tunnel/engine > "$root/two-key-engine"      # 1.0.0's, which cannot use a pre-shared key
cp Sources/ProxyKit/{EngineSum,Keys}.swift "$fixture/Sources/ProxyKit/"      # Keys.swift: the allowed keys, which make bundle.sh refuse the two-key engine
cp tools/language.py "$fixture/tools/"
cp -R Sources/AppUI/Languages "$fixture/Sources/AppUI/"
mkdir "$fixture/Sources/AppUI/Films"; print film > "$fixture/Sources/AppUI/Films/hello.mahfilm"
print "public let appUI = 1" > "$fixture/Sources/AppUI/One.swift"
cp tools/{install,uninstall,bundle,inputs,check-mac}.sh "$fixture/tools/"
cp packaging/{service,deploy,send,uninstall}.sh "$fixture/packaging/"
cp packaging/{Icon.swift,Info.plist,Helper.entitlements,engine-licences.txt} "$fixture/packaging/"
cp ThirdPartyNotices.md "$fixture/"
cp -R packaging/{icons,Symbols.xcassets,door} "$fixture/packaging/"
cp packaging/tests/*.swift "$fixture/Tests/PackagingTests/"
cp packaging/tests/Command.fixture "$fixture/"
cat packaging/tests/SimulatedMac.sh >> "$fixture/packaging/service.sh"
cd "$fixture"
source tools/inputs.sh
for item in $agentFiles; do
    mkdir -p "packaging/agent/${item:h}"
    print "Fixture for the bundle check" > "packaging/agent/$item"
done
print private > packaging/agent/settings.json      # must never reach the app
cat > Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "AgentHelper", defaultLocalization: "en-GB", platforms: [.macOS("26.0")], targets: [
    .target(name: "AppUI", resources: [.process("Languages"), .copy("Films")]),
    .executableTarget(name: "AgentHelperApp", dependencies: ["AppUI"]),
    .executableTarget(name: "agent-helperd"),
    .executableTarget(name: "agentbar"),
    .testTarget(name: "PackagingTests")
])
SWIFT
for target in AgentHelperApp agent-helperd agentbar; do
    mkdir -p "Sources/$target"
    print 'print("Packaging test")' > "Sources/$target/main.swift"
done
cp Command.fixture Sources/agentbar/main.swift
# "remove SCRIPT" runs the remover as the app does, and stays until it has ended.
print 'import Foundation; if CommandLine.arguments.dropFirst().first == "remove" { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f"] + CommandLine.arguments.dropFirst(2); try p.run(); p.waitUntilExit(); exit(p.terminationStatus) }; if CommandLine.arguments.contains("stubborn") { signal(SIGTERM, SIG_IGN) }; if CommandLine.arguments.contains("stay") { sleep(120) }' > Sources/AgentHelperApp/main.swift
tools/bundle.sh --scratch-path "$root/out" --ad-hoc
"$here/packaging/tests/bundle.sh" "$root/out"
# That touched the sources. Without a new build the installer would make its own while the tests run, and look for a signing identity.
tools/bundle.sh --scratch-path "$root/out" --ad-hoc
print 'print -u2 "Nothing is built during the tests."; exit 1' > tools/bundle.sh
touch -r packaging/Info.plist tools/bundle.sh
export TEST_APP="$PWD/dist/Mac Agent Helper.app"
# The same app as it was built before the rename, and an earlier build of that.
for build in 202602010000 202601010000; do
    old="$root/old/$build/Agent Helper.app"
    mkdir -p "${old:h}"
    ditto "$TEST_APP" "$old"
    plutil -replace CFBundleName -string 'Agent Helper' "$old/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string 'Agent Helper' "$old/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$build" "$old/Contents/Info.plist"
    rm "$old/Contents/MacOS/MacAgentHelper"      # its command had one name
    codesign --force --options runtime --timestamp=none --sign - "$old"
done
export TEST_PLIST="$root/mac-Test & user/job.plist"
mkdir -p "${TEST_PLIST:h}"
(
    HOME=${TEST_PLIST:h}
    source packaging/service.sh
    systemApps=$HOME/Applications
    select_app
    write_agent "$TEST_PLIST"
)
swift test --disable-sandbox -j 4 --scratch-path "$root/out" --cache-path "$base/cache" \
    --config-path "$base/conf" --security-path "$base/sec" --filter PackagingTests

# A source saved after the build means a new build first, and without one nothing is installed.
mkdir "$root/mac-stale"
touch Sources/agentbar/main.swift
said=$(HOME=$root/mac-stale /bin/zsh -f tools/install.sh --json 2>/dev/null) && { print -u2 'install: installed an app older than its sources'; exit 1; }
[[ $said == *'"stage":"build"'*'"failed"'* && ! -e $root/mac-stale/Applications ]] || { print -u2 "install: $said"; exit 1; }
print 'Install checks passed.'
