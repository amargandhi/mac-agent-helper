#!/bin/zsh
# Sends the app at $1 to the Mac with the SSH name $2 and runs its installer there. $3 and the options are as for deploy.sh.
# --also NAME gives another SSH name of the same Mac, tried only when the one before it does not answer.
# --id ID gives the hardware ID of the Mac that is meant. A name that leads to another one counts as no answer, and nothing is sent there.
# It uses the SSH access that is there already. It never asks for a password and never accepts a new host key.
set -euo pipefail
source "${0:A:h}/service.sh"
path=(/usr/bin /bin /usr/sbin /sbin $path)
[[ $# -ge 3 && $2 =~ $sshName && $3 == (yes|no|auto) ]] || { warn 'Usage: send.sh APP SSH-NAME yes|no|auto [--json] [--replace-newer]'; exit 2; }
sourceApp=${1:a}
mac=$2
launch=$3
report_options "${@:4}"
host=$2
sshArgs=(-o 'KexAlgorithms=^mlkem768x25519-sha256,sntrup761x25519-sha512' -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o ForwardAgent=no -o ClearAllForwardings=yes)
folder=''
folderName='^/tmp/agenthelper\.[a-zA-Z0-9]{8}$'
clear_there() { within $lookSeconds ssh $sshArgs "$host" "rm -rf -- $folder" </dev/null >/dev/null 2>&1 || warn "Could not clear $folder on that Mac."; }
gone() {
    trap '' INT TERM HUP
    if [[ -z $problem ]]; then ( broken 'Sending was cut off. Run it again.' other ) || true; fi
    if [[ -n $folder ]]; then clear_there; fi
    total unchanged
}
trap gone EXIT
trap 'exit 130' INT TERM HUP

begin connect
check_bundle "$sourceApp"
[[ -f $sourceApp/Contents/Resources/install/deploy.sh ]] || fail 'This copy has no installer in it. Build a newer one first.' signature
toBuild=$(build_of "$sourceApp")
size=$(du -sk "$sourceApp" | awk '{print $1}')
# Everything that can be known before a single file is sent, in one question. It only looks, and makes one empty folder.
look='PATH=/usr/bin:/bin:/usr/sbin:/sbin
print "os $(sw_vers -productVersion) $(uname -m)"
print "id $(ioreg -rd1 -c IOPlatformExpertDevice | awk -F\" "/IOPlatformUUID/ {print \$4}")"
launchctl print gui/$UID >/dev/null 2>&1 && print desktop
[[ -x /usr/bin/jq && -x /usr/bin/lockf ]] && print tools
for a in {/Applications,$HOME/Applications}/{Mac\ Agent\ Helper,Agent\ Helper}.app; do [[ -d $a ]] && print "build $(plutil -extract CFBundleVersion raw $a/Contents/Info.plist)" &&
    print "commit $(plutil -extract AgentHelperCommit raw $a/Contents/Info.plist 2>/dev/null) $(plutil -extract AgentHelperCommitTime raw $a/Contents/Info.plist 2>/dev/null)"; done
print "free $(df -k /tmp | awk "NR == 2 {print \$4}")"
print "folder $(mktemp -d /tmp/agenthelper.XXXXXXXX)"
true'
answer=''
typeset -A there
for host in "$host" $also; do
    if answer=$(within $lookSeconds ssh $sshArgs "$host" "/bin/zsh -fc ${(qq)look}" </dev/null 2>/dev/null); then
        there=()
        for item in ${(f)answer}; do there[${item%% *}]=${item#* }; done
        if [[ ${there[folder]:-} =~ $folderName ]]; then folder=$there[folder]; fi
        if [[ -z $wantedID || ${(U)there[id]:-} == ${(U)wantedID} ]]; then break; fi
        if [[ -n $folder ]]; then clear_there; folder=''; fi       # an address was given to another Mac
    fi
    answer=''
done
[[ -n $answer ]] ||
    fail "That Mac did not answer over SSH. Check that it is awake and that ssh $mac works without a password." unreachable
os=${there[os]:-}
[[ ${os%%.*} == <26-> && $os == *' arm64' ]] || fail 'Mac Agent Helper needs macOS 26 or later on Apple silicon. Update that Mac first.' old_macos
[[ -n ${there[id]:-} && $there[id] != "$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F\" '/IOPlatformUUID/ {print $4}')" ]] ||
    fail 'That name leads to this Mac. Give the SSH name of the other one.' in_the_way
[[ -n ${there[desktop]:-} ]] || fail 'Nobody is signed in on that Mac. Sign in at its desktop first.' signed_out
[[ -n ${there[tools]:-} ]] || fail 'That Mac is missing jq or lockf, which macOS 26 has. Update it first.' old_macos
fromBuild=${there[build]:-}
if (( ! replaceNewer )) && newer_there "$fromBuild" "$toBuild" "${there[commit]:-}" "$(commit_of "$sourceApp")"; then
    [[ $newerBy == commit ]] && fail "The app installed there was built from a later commit than this one, so nothing was sent. Use the newer one, or add --replace-newer." newer
    fail "A newer version is installed there, $fromBuild. This one is $toBuild, so nothing was sent. Use the newer one, or add --replace-newer." newer
fi
[[ -n $folder && ${there[free]:-} == <-> ]] && (( there[free] > size * 4 + 51200 )) || fail "Not enough free space on that Mac. Free about $((size * 4 / 1024 + 50)) MB there." space
ended 'Connected. That Mac is ready.'

begin send
rsync -a --timeout=30 -e "ssh $sshArgs" "$sourceApp" "$host:$folder/" </dev/null >/dev/null 2>&1 ||
    fail 'The app could not be sent. Check the connection, then run it again.' unreachable
ended 'Sent the app.'

begin check
since $startedAt
passed=(--mac "$mac" --before "$REPLY")
if [[ $reporting == json ]]; then passed+=(--json); fi
if (( replaceNewer )); then passed+=(--replace-newer); fi
if (( released )); then passed+=(--released); fi
if (( heedHolds )); then passed+=(--after-holds); fi
# From here the other Mac reports for itself and clears the folder, also when this connection drops.
copy="$folder/${sourceApp:t}"
remote=$folder
folder=''
code=0
within $sendSeconds ssh $sshArgs "$host" "/bin/zsh -f ${(qq)copy}/Contents/Resources/install/deploy.sh ${(qq)copy} $launch ${passed[*]}; code=\$?; rm -rf -- $remote; exit \$code" </dev/null >&$lines || code=$?
trap - EXIT
if (( code == 255 || code == 124 )); then
    report_failure() { ( broken "$1" "$2" ) || true; }
    report_failure 'The connection was lost, and the installer there goes on by itself. Look again in a minute.' unreachable
    total unfinished
    exit 5
fi
exit $code
