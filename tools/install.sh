#!/bin/zsh
# Builds the app if it is missing or older than its sources, installs it here or on another Mac, and opens it.
set -euo pipefail
cd "${0:A:h:h}"
source packaging/service.sh
source tools/inputs.sh
usage='Usage: tools/install.sh [--on SSH-NAME] [--open] [--replace-newer] [--json] [--ad-hoc]'
host=''
launch=auto
passed=()
build=()
while (( $# )); do
    case $1 in
        --open) launch=yes; shift ;;
        --json|--replace-newer) passed+=("$1"); shift ;;
        --ad-hoc) build+=("$1"); shift ;;
        --on)
            [[ -z $host && ${2:-} =~ $sshName ]] || { warn 'Give one SSH host name after --on.'; exit 2; }
            host=$2
            shift 2 ;;
        *) warn "$usage"; exit 2 ;;
    esac
done
app=$PWD/dist/$name

# What the app is made of. A file saved while the last build ran counts as newer, because the build number is written first.
stale() {
    local info=$app/Contents/Info.plist
    local -a newer
    [[ -f $info ]] || return 0
    newer=({Sources,packaging/agent,packaging/icons,packaging/Symbols.xcassets}/**/*(DN.e['[[ $REPLY -nt $info ]]'])
           Package.swift(N.e['[[ $REPLY -nt $info ]]']) packaging/{Info.plist,Icon.swift,Helper.entitlements}(N.e['[[ $REPLY -nt $info ]]'])
           packaging/$^installerFiles(N.e['[[ $REPLY -nt $info ]]']) tools/{bundle,inputs}.sh(N.e['[[ $REPLY -nt $info ]]']))
    newer=(${newer:#*/.DS_Store})
    (( $#newer ))
}
if stale; then
    (
        if (( ${passed[(Ie)--json]} )); then report_options --json; else report_options; fi
        begin build
        if ! tools/bundle.sh $build >&2; then
            fail 'The app was not built, so nothing was installed. Look at the last lines above and run it again.'
        fi
        ended 'Built the app.'
    ) || { code=$?; exit $code; }
fi
# The app's own installer, so this is the same as opening the app or using MacAgentHelper.
installer=$app/Contents/Resources/install
if [[ -n $host ]]; then
    if [[ $launch == auto ]]; then launch=no; fi
    exec /bin/zsh -f "$installer/send.sh" "$app" "$host" $launch $passed
fi
exec /bin/zsh -f "$installer/deploy.sh" "$app" $launch $passed
