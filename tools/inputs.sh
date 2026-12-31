# What a build may take from this folder. Shared by tools/bundle.sh and tools/rbuild.sh, so nothing else can travel by accident.
agentFiles=(README.md rules-line.md hook.sh codex.rules claude-settings.json codex-hooks.json
            skill/agent-history-accounts-and-macs/SKILL.md)
# The installer and the remover that travel inside the app, in Resources/install.
installerFiles=(deploy.sh send.sh service.sh uninstall.sh)
# The WireGuard program and its sandbox rules, in Resources/engine. The helper runs them only when they are the very files it was built for.
engineFiles=(engine engine.sb)
# The licences of what others made, in Resources/notices.
noticeFiles=(ThirdPartyNotices.md packaging/engine-licences.txt)
# Other files and folders that a test reads by their path in the project.
testInputs=(docs/REVIEW-DATA.md packaging/Info.plist ThirdPartyNotices.md docs/journeys/menubar packaging/Symbols.xcassets packaging/icons/Helper.icon Engine/tunnel/engine Engine/tunnel/engine.sb)

# Every agent file has to be there as an ordinary, readable file. Anything else in that folder is named and left out.
check_agent_files() {
    local item unsafe
    local -a others
    [[ -d packaging/agent && ! -L packaging && ! -L packaging/agent ]] ||
        { print -u2 'Missing packaging/agent. Add the agent resources before building.'; return 1; }
    unsafe=$(find packaging/agent \( -type l -o -iname auth.json -o -iname '.credentials*' -o -iname '*token*' -o -iname secrets -o -iname '*.key' \) -prune -print)
    [[ -z $unsafe ]] || { print -u2 'Remove links or sensitive files from the agent resources.'; return 1; }
    for item in $agentFiles; do
        [[ -f packaging/agent/$item && -r packaging/agent/$item && -s packaging/agent/$item ]] ||
            { print -ru2 -- "Missing packaging/agent/$item. The app needs it to set up agents."; return 1; }
    done
    others=(packaging/agent/**/*(DN.))
    others=(${(@)others#packaging/agent/})
    for item in ${others:|agentFiles}; do
        [[ ${item:t} == .DS_Store ]] || print -ru2 -- "Left out packaging/agent/$item. It is not in the list in tools/inputs.sh."
    done
}

# Sets `inputs` to what Swift needs to compile and test the package.
list_inputs() {
    local item
    local -a others links read_by_tests
    check_agent_files || return 1
    links=({Sources,Tests}(N@) {Sources,Tests}/**/*(DN@))
    (( ! $#links )) || { print -ru2 -- "$links[1] is a link. Builds take ordinary files only."; return 1; }
    inputs=(Package.swift packaging/agent/$^agentFiles {Sources,Tests}/**/*.(swift|xcstrings|mahfilm)(DN.) Sources/CZstd/**/*.(c|h)(DN.) Sources/CZstd/(LICENSE|README.md|SHA256SUMS)(N.))      # CZstd: Zstandard's compressor, in C
    for item in $testInputs; do
        if [[ -d $item && ! -L $item ]]; then
            others=($item/**/*(N.))
            (( $#others )) || { print -ru2 -- "$item is empty. A test needs its files."; return 1; }
            inputs+=($others)
        else
            inputs+=($item)
        fi
    done
    # A file that a test finds through its own place in the project has to travel too, or that test fails there for no clear reason.
    read_by_tests=(${(fu)"$(grep -rhoE --include='*.swift' '#filePath.*appending\((path|component): "[^"]+"' Tests | sed 's/.*"\([^"]*\)"$/\1/')"})
    for item in $read_by_tests; do
        (( ${inputs[(Ie)$item]} )) || [[ -n ${(M)inputs:#${(b)item}/*} ]] ||
            { print -ru2 -- "A test reads $item, which is not sent. Add it to testInputs in tools/inputs.sh."; return 1; }
    done
    if [[ -e Package.resolved ]]; then inputs+=(Package.resolved); fi
    for item in $inputs; do
        [[ -f $item && ! -L $item && $item != *$'\n'* && $item != *\\* ]] || { print -ru2 -- "$item is missing or is not an ordinary file."; return 1; }
    done
    others=({Sources,Tests}/**/*(DN.))
    for item in ${others:|inputs}; do
        [[ ${item:t} == .DS_Store ]] || print -ru2 -- "Left out $item. Only Swift files, languages and the C of Sources/CZstd are sent."
    done
}
