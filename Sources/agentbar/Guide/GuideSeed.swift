/// The entries the app ships with. `tested` says where the fix was tried on a real Mac. One nobody has tried has `tried: false`, and the answer says so.
let guideSeed = #"""
[
 {
  "id": "drive",
  "title": "A network drive is mounted but does not answer",
  "words": [
   "network drive",
   "unas",
   "nas",
   "smb",
   "hangs",
   "stuck",
   "drive hangs",
   "share hangs",
   "drive does not answer"
  ],
  "check": [
   "MacAgentHelper can drives",
   "Do not test it by hand. df can answer from memory, and a dead drive held stat for 90 seconds, though it was told to stop after 8."
  ],
  "fix": [
   "Do not ls, cd, find or lsof there. Work on a local copy, or wait for a fresh yes from MacAgentHelper can drives on this Mac."
  ],
  "worked": "MacAgentHelper can drives says yes for that drive.",
  "tested": "A real mounted drive whose server was frozen, macOS 27.3, 26 December 2026",
  "owner": "to reconnect it. Do not unmount it yourself: other work may have files open on it."
 },
 {
  "id": "not-permitted",
  "title": "Operation not permitted, though the file's permissions look right",
  "words": [
   "operation not permitted",
   "eperm",
   "full disk access",
   "tcc"
  ],
  "check": [
   "MacAgentHelper can sandbox, in the same shell that was refused",
   "Check the original path, the operation and the app. Compare the path with the folders this task may use. No check here can tell which rule refused the file."
  ],
  "fix": [
   "Keep working within the access already given. Save new work in a folder the task may use.",
   "To read a file from somewhere else, use a copy in the project folder. Changing the file's permissions, or asking another program to open it, does not make it allowed."
  ],
  "worked": "the work goes on with a file the task may use.",
  "tested": "The refusal was seen on macOS 27.2.1, 26 December 2026. The advice is to stay within the access given.",
  "tried": false,
  "owner": "“Can you put a copy of this file in the project folder?” Say which file and why."
 },
 {
  "id": "port",
  "title": "The address is already in use",
  "words": [
   "address already in use",
   "eaddrinuse",
   "port in use"
  ],
  "check": [
   "Is the address a path ending in .sock, and not a number? Then skip the steps for ports. Another program has that name, or the path is longer than 103 bytes.",
   "lsof -nP -iTCP:3000 -sTCP:LISTEN -Fp, with your own port. Empty output proves nothing: the program may be hidden from this shell."
  ],
  "fix": [
   "Leave the listener running. Give this job and its client another free port.",
   "For a .sock path: set the same short new name at both ends, in a private folder this task may use. Leave the old one where it is."
  ],
  "worked": "your client reaches your own server on the new address.",
  "tested": "A port held by another program, macOS 27.3, 26 December 2026. It went on running and the second server answered on another port. Paths ending in .sock were not tried.",
  "owner": "if the port is fixed: “Can you free the port, or approve another one?”"
 },
 {
  "id": "path",
  "title": "command not found, but it is installed",
  "words": [
   "command not found",
   "homebrew path",
   "brew not found"
  ],
  "check": [
   "ls /opt/homebrew/bin/NAME ~/.local/bin/NAME",
   "A shell started by an app or by ssh may not read the owner's profile, so its PATH is short."
  ],
  "fix": [
   "Use the full path, or for this shell only: eval \"$(/opt/homebrew/bin/brew shellenv)\"",
   "Do not edit the owner's shell files for this."
  ],
  "worked": "command -v NAME prints a path.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "xcode-select",
  "title": "xcodebuild requires Xcode, but the Command Line Tools are selected",
  "words": [
   "active developer directory",
   "command line tools instance",
   "xcode-select",
   "requires xcode"
  ],
  "check": [
   "xcode-select -p prints /Library/Developer/CommandLineTools",
   "ls -d /Applications/Xcode*.app"
  ],
  "fix": [
   "Put the choice in front of the command that failed, and of nothing else: DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer COMMAND"
  ],
  "worked": "that command now runs, and xcode-select -p still prints what it did before.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026",
  "owner": "before changing it for the whole Mac: every other build would follow."
 },
 {
  "id": "simulator-booted",
  "title": "Unable to boot device in current state: Booted",
  "words": [
   "unable to boot",
   "simulator",
   "booted",
   "code=405",
   "current state booted"
  ],
  "check": [
   "xcrun simctl list devices | grep Booted"
  ],
  "fix": [
   "It is already running, so this is not a fault. Wait until that same device is ready: xcrun simctl bootstatus UDID"
  ],
  "worked": "bootstatus ends with Finished. It took 29 seconds on a new simulator.",
  "tested": "A new iOS 27.2 simulator, macOS 27.3, 26 December 2026, with -b added. Without it the command only waits, says its own help.",
  "owner": "before you shut down a simulator you did not start."
 },
 {
  "id": "simulator-off",
  "title": "Unable to lookup in current state: Shutdown",
  "words": [
   "unable to lookup",
   "simulator not booted",
   "shutdown",
   "current state shutdown"
  ],
  "check": [
   "xcrun simctl list devices | grep UDID says Shutdown"
  ],
  "fix": [
   "xcrun simctl bootstatus UDID -b starts it and waits until it is ready.",
   "When you have finished: xcrun simctl shutdown UDID, only if this job started it and nobody else uses it."
  ],
  "worked": "the list says Booted.",
  "tested": "A new iOS 27.2 simulator, macOS 27.3, 26 December 2026"
 },
 {
  "id": "codesign",
  "title": "resource fork, Finder information, or similar detritus not allowed",
  "words": [
   "resource fork",
   "finder information",
   "codesign detritus",
   "similar detritus",
   "sealed resource is missing",
   "code object is not signed"
  ],
  "check": [
   "Only for this exact signing error, on your own build. List the names, without following links: xattr -rs APP.app",
   "Look for com.apple.FinderInfo or com.apple.ResourceFork."
  ],
  "fix": [
   "Make each file it names again from your own source, in a fresh copy of the build. Leave the original as it is.",
   "If the resource fork holds data you need, stop. Sign only in the way the project already has approval for.",
   "Another signing error, such as a missing resource: codesign --verify --deep --strict --verbose=2 APP.app names it. A failed check is never a reason to sign again."
  ],
  "worked": "both names are gone from the new build, its files match your source, and the project's own signing passes.",
  "tested": "A made-up app, macOS 27.3, 26 December 2026: the name was listed, and gone after the file was made again with the same contents. Nothing was signed.",
  "owner": "if a resource must keep that data, or if you did not build the app: “Could you provide a fresh signed build from the maker?”"
 },
 {
  "id": "quarantine",
  "title": "macOS says an app is damaged, or cannot check who made it",
  "words": [
   "quarantine",
   "malicious software",
   "developer cannot be verified",
   "unidentified developer",
   "gatekeeper",
   "is damaged",
   "will damage your computer",
   "cannot be opened because",
   "can't be opened because",
   "cannot check it for malicious software"
  ],
  "check": [
   "Read the exact words of the warning. Damage and an unknown developer are two different things.",
   "The download mark (com.apple.quarantine) only says where a file came from. With or without it, the file may be unsafe."
  ],
  "fix": [
   "Leave the download closed and unchanged. If a tool already trusted here can do the task, use that.",
   "It says damaged, or will damage your computer: stop. Get a verified fresh copy from the maker.",
   "It says the developer cannot be verified: leave the decision to the owner.",
   "Do not get round the warning, even for a file you think you know."
  ],
  "worked": "the task works with a trusted tool, or a fresh copy opens without the warning.",
  "tested": "Taken from Apple's page support.apple.com/en-gb/102445, read on 26 December 2026.",
  "tried": false,
  "owner": "“Could you supply the maker's signed and notarised Mac release?” Say where the file came from."
 },
 {
  "id": "pip",
  "title": "externally-managed-environment",
  "words": [
   "pip install",
   "externally managed",
   "pep 668",
   "python packages",
   "externally managed environment"
  ],
  "check": [
   "The message says externally-managed-environment. Is there already an environment for this project? test -x .venv/bin/python"
  ],
  "fix": [
   "If there is one that works, use it. Leave existing folders as they are.",
   "If not, and your task lets you install things: python3 -m venv .venv",
   "  .venv/bin/python -m pip install NAME",
   "Do not use --break-system-packages: other programs on this Mac use that Python."
  ],
  "worked": "the tool you needed runs from .venv/bin. The name you install and the name you import can differ.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "open-files",
  "title": "Too many open files",
  "words": [
   "too many open files",
   "emfile",
   "enfile",
   "file table overflow",
   "ulimit"
  ],
  "check": [
   "Which operation failed, and with which code? EMFILE means this process has too many files open. ENFILE, or the words “in system”, means the whole Mac has. Watching a folder can say EMFILE for another reason.",
   "ulimit -Sn prints this shell's limit. It does not count what is open."
  ],
  "fix": [
   "EMFILE on open: close each file after use, and run fewer workers at once.",
   "EMFILE on watch: make one pass over the files instead of watching them.",
   "ENFILE: start no new workers and close what your job holds. Go on with one worker when files open again."
  ],
  "worked": "every file is still processed, and the error is gone.",
  "tested": "A limit of 40 and 200 files, macOS 27.3, 26 December 2026: all at once stopped after 22, one at a time read all 200. Watching and ENFILE were not tried.",
  "owner": "if ENFILE goes on: “Could you save your work and close an app you are not using?”"
 },
 {
  "id": "timeout",
  "title": "timeout: command not found",
  "words": [
   "timeout: command not found",
   "command not found: timeout",
   "gtimeout"
  ],
  "check": [
   "command -v timeout gtimeout prints nothing"
  ],
  "fix": [
   "perl -e 'alarm shift; exec @ARGV' 30 COMMAND",
   "It ends with code 142 when time ran out."
  ],
  "worked": "a test with 1 sleep 5 comes back after 1 second.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "lock",
  "title": "flock: command not found",
  "words": [
   "flock: command not found",
   "command not found: flock",
   "lock file",
   "lockfile",
   "flock"
  ],
  "check": [
   "command -v flock prints nothing"
  ],
  "fix": [
   "lockf -t 0 LOCKFILE COMMAND runs it, or stops at once with code 75 if another copy is running."
  ],
  "worked": "a second copy says already locked.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "sed",
  "title": "sed: invalid command code",
  "words": [
   "sed -i",
   "invalid command code",
   "extra characters at the end",
   "undefined label"
  ],
  "check": [
   "sed --version says illegal option, so this is the Mac's own sed"
  ],
  "fix": [
   "sed -i '' 's/old/new/' FILE, with the empty quotes as a word of their own."
  ],
  "worked": "git diff shows only your change, and no new file ending in -e or -E is left behind.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "date",
  "title": "date: illegal option -- d",
  "words": [
   "date -d",
   "illegal option -- d"
  ],
  "check": [
   "date --version says illegal option, so this is the Mac's own date"
  ],
  "fix": [
   "Yesterday: date -v-1d +%F",
   "Read a date: date -j -f %Y-%m-%d 2026-12-26 +%s",
   "Seconds to a date: date -r SECONDS"
  ],
  "worked": "it prints the date you expect.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "bash",
  "title": "declare: -A: invalid option",
  "words": [
   "declare -a",
   "mapfile",
   "bad substitution",
   "associative array",
   "bash 3",
   "readarray"
  ],
  "check": [
   "/bin/bash --version says 3.2, from 2007"
  ],
  "fix": [
   "Use zsh: typeset -A names; names[key]=value",
   "In zsh lower case is ${(L)x}, not ${x,,}."
  ],
  "worked": "the script runs under #!/bin/zsh.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "rsync",
  "title": "rsync: unrecognized option",
  "words": [
   "rsync",
   "info=progress2",
   "openrsync"
  ],
  "check": [
   "rsync --version says openrsync"
  ],
  "fix": [
   "Use --progress instead of --info=progress2. rsync --help lists what this one has."
  ],
  "worked": "it copies and ends with code 0.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "case",
  "title": "A file renamed only in capitals does not show in git",
  "words": [
   "case sensitive",
   "case insensitive",
   "renamed in capitals"
  ],
  "check": [
   "ls readme.md finds README.md: most Mac drives treat the two as one name"
  ],
  "fix": [
   "git mv Readme.md README.md",
   "On Linux the two names are different, so check imports use the exact spelling."
  ],
  "worked": "git status --short shows R  Readme.md -> README.md.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026"
 },
 {
  "id": "dot-files",
  "title": "Files called ._name turn up in an archive",
  "words": [
   "._",
   "ds_store",
   "appledouble",
   "tar"
  ],
  "check": [
   "python3 -c \"import tarfile,sys; print([n for n in tarfile.open(sys.argv[1]).getnames() if n.split('/')[-1].startswith('._')])\" A.tar",
   "tar on a Mac hides them from you, so tar tf does not show them."
  ],
  "fix": [
   "Keep A.tar as it is. It may hold the only copy of something. Make a second archive in a new folder outside FOLDER:",
   "  out=$(mktemp -d) && COPYFILE_DISABLE=1 tar -cf \"$out/clean.tar\" FOLDER && echo \"$out/clean.tar\"",
   "If it prints no path, it failed: do not use what it wrote.",
   "Files in FOLDER whose own names start with ._ still go in."
  ],
  "worked": "the same Python line prints [] for clean.tar, and clean.tar holds every other name that A.tar holds.",
  "tested": "macOS 27.3, 26 December 2026",
  "owner": "before you delete or replace A.tar."
 },
 {
  "id": "ssh",
  "title": "ssh hangs or waits for a password",
  "words": [
   "ssh",
   "password prompt",
   "ssh connect to host",
   "host key verification failed",
   "ssh hangs"
  ],
  "check": [
   "MacAgentHelper can macs says when one of the owner's Macs last replied. It does not try ssh.",
   "ssh -o BatchMode=yes -o ConnectTimeout=5 HOST true, where HOST is one your task already gave you"
  ],
  "fix": [
   "Batch mode suppresses prompts. Set a separate deadline for the whole command.",
   "Never turn host key checks off."
  ],
  "worked": "the check ends with code 0.",
  "tested": "macOS 27.2.1 and 27.3, 26 December 2026",
  "owner": "if the Mac is asleep, its key is new, or a password app needs unlocking."
 },
 {
  "id": "copy-check",
  "title": "A copy stopped or the bytes differ",
  "words": [
   "interrupted copy",
   "partial copy",
   "cmp differs",
   "files differ",
   "copy safely",
   "same size different contents",
   "unexpected end of file during copy",
   "verify copy",
   "checksum mismatch",
   "copy failed",
   "safe copy"
  ],
  "check": [
   "Use absolute paths to two finished regular files. Skip links and placeholders. If SMB stalls, stop and see MacAgentHelper guide drive before any read.",
   "cmp -s \"${src:?}\" \"${copy:?}\"",
   "0 means equal contents, 1 a difference, 2 a failed check. Equal sizes can hide damage. Stop on read errors."
  ],
  "fix": [
   "Keep both files. Set src to the stable original and dest to a private, permitted local folder with room.",
   "d=$(mktemp -d \"${dest:?}/copy.XXXXXXXX\") && cp -n \"${src:?}\" \"$d/${src##*/}\" && cmp -s \"$src\" \"$d/${src##*/}\""
  ],
  "worked": "the whole line exits 0 and the original stayed unchanged. Keep the new folder. This checks file contents only.",
  "tested": "macOS 27.3, 26 December 2026. Local MP4. Two fresh copies matched. A short copy and one changed byte gave 1, missing file 2. No SMB. https://manp.gs/mac/1/cmp",
  "owner": "If the original is uncertain, “The copies differ. Which is the finished original?”"
 },
 {
  "id": "export-exists",
  "title": "FFmpeg says the output already exists",
  "words": [
   "already exists. exiting",
   "already exists. overwrite",
   "overwrite? [y/n]",
   "not overwriting",
   "ffmpeg overwrite",
   "output already exists",
   "unable to choose an output format for",
   "mp4.part"
  ],
  "check": [
   "Check for “already exists” on the rejected local path. FFmpeg can leave an old file and exit 0. For a failed hardware test with zero frames see MacAgentHelper guide vt-session.",
   "stat -f \"%z %m\" \"${out:?}\""
  ],
  "fix": [
   "Keep it. Set dest to a private, permitted local folder with room. Stop if this fails.",
   "d=$(mktemp -d \"${dest:?}/export.XXXXXXXX\")",
   "Remove -y. Use -nostdin -n and a fresh path such as \"${d:?}/new.part.mp4\" in this shell. For “Unable to choose an output format”, check the final extension. Use .part.mp4 for MP4."
  ],
  "worked": "the new file closes without errors and ffprobe shows the requested tracks and duration. The old file stays unchanged.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1 refused with exit 0. Unchanged bytes. Fresh .part.mp4 worked, .mp4.part failed. 9.1 source differs. https://ffmpeg.org/doxygen/8.0/ffmpeg__opt_8c_source.html",
  "owner": "If the name is fixed, “That name is taken. Which new name may I use?”"
 },
 {
  "id": "vt-session",
  "title": "FFmpeg cannot start a VideoToolbox encoder",
  "words": [
   "cannot create compression session",
   "-12908",
   "-12915",
   "hardware encoder may be busy",
   "h264_videotoolbox",
   "hevc_videotoolbox",
   "hardware encoding",
   "videotoolbox encode failed",
   "ffmpeg cannot start a videotoolbox encoder",
   "unknown encoder 'h264_videotoolbox'",
   "unknown encoder 'hevc_videotoolbox'",
   "frame=0 progress=end"
  ],
  "check": [
   "ffmpeg -hide_banner -encoders",
   "Unknown encoder means this build lacks that name. For listed VideoToolbox encoders test three frames here. Substitute hevc_videotoolbox for HEVC.",
   "ffmpeg -v error -nostdin -f lavfi -i color=s=640x360:r=30 -frames:v 3 -c:v h264_videotoolbox -allow_sw 0 -progress pipe:1 -f null -",
   "With these options -12908 means no matching encoder was found. -12915 means unavailable now. Neither proves another job is responsible."
  ],
  "fix": [
   "For temporary unavailability let your own encodes finish before one retry. If hardware works, check the requested dimensions, format and profile too.",
   "If software is allowed and listed, replace the encoder with libx264 for H.264 or libx265 for HEVC. Drop VideoToolbox options and retest. Preserve the required quality and format."
  ],
  "worked": "the test exits 0 without errors and ends on frame=3. Check the real export too. Software success leaves hardware unverified.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1. Both hardware requests gave -12908 and frame=0 despite progress=end. Both software encoders reached 3. No hardware success. https://ffmpeg.org/doxygen/8.0/videotoolboxenc_8c_source.html",
  "owner": "If hardware is essential, “Which Mac may I use for the hardware encode?”"
 },
 {
  "id": "media-sha256",
  "title": "The shell cannot find sha256sum",
  "words": [
   "command not found: sha256sum",
   "sha256sum: command not found",
   "sha256 checksum",
   "sha-256 digest",
   "verify sha256",
   "shasum",
   "sha256sum missing"
  ],
  "check": [
   "command -v sha256sum",
   "command -v shasum",
   "If this shell lacks sha256sum, use shasum if present. Its default is SHA-1. Use a finished, downloaded local file."
  ],
  "fix": [
   "shasum -a 256 -b < \"${src:?}\"",
   "Compare the first field with a trusted SHA-256 for this version, or repeat on the copy. Stop on any read error."
  ],
  "worked": "the reads exit 0 and all 64 hex digits match. Keep both files if they differ.",
  "tested": "macOS 27.3, 26 December 2026. Isolated missing command returned 127. shasum matched Python on local media and detected a one-byte change. https://perldoc.perl.org/shasum",
  "owner": "If origin matters, “Can you send the source’s SHA-256 for this exact file?”"
 },
 {
  "id": "mp4-index",
  "title": "FFprobe reports moov atom not found",
  "words": [
   "moov atom not found",
   "unfinished mp4",
   "truncated mov",
   "missing moov",
   "mp4 interrupted",
   "moov atom missing",
   "damaged mp4",
   "damaged mov",
   "damaged video"
  ],
  "check": [
   "Check the finished local movie. A ._ file can be a metadata companion. An interrupted MOV or MP4 may lack its index. A damage warning alone cannot establish the cause.",
   "ffprobe -v error -show_entries format=duration,size -of json \"${src:?}\""
  ],
  "fix": [
   "Wait for the writer to close the file. If the finished original opens, use MacAgentHelper guide copy-check. Otherwise keep the partial file and render again from intact media into a new folder.",
   "+faststart moves an existing index. For a new movie, set out to its path and check the first video track and all audio through to the end.",
   "ffmpeg -v error -nostdin -xerror -i \"${out:?}\" -map 0:V:0 -map '0:a?' -abort_on empty_output_stream -f null -"
  ],
  "worked": "a copy matches the finished original, or the new render has the expected tracks and duration and decodes without errors.",
  "tested": "macOS 27.3, 26 December 2026. FFprobe 8.0.1 rejected an MP4 cut before moov. The intact two-second clip decoded all 50 frames. https://ffmpeg.org/ffmpeg-formats.html",
  "owner": "If only a partial file remains, “Do you have the finished recording or a backup?”"
 },
 {
  "id": "vt-decode",
  "title": "VideoToolbox fails while reading the video",
  "words": [
   "failed setup for format videotoolbox_vld",
   "hwaccel initialisation returned error",
   "videotoolbox decoder",
   "hardware decoding failed",
   "hwaccel videotoolbox",
   "kiosurfacemethodsetcorevideobridgedkeys failed"
  ],
  "check": [
   "Hardware setup can fail even on exit 0. Use a local movie and select video explicitly. This tests one frame only.",
   "ffmpeg -v error -nostdin -hwaccel videotoolbox -i \"${src:?}\" -map 0:V:0 -frames:v 1 -progress pipe:1 -f null -"
  ],
  "fix": [
   "If ordinary decoded frames are allowed, try the same frame on the CPU.",
   "ffmpeg -v error -nostdin -hwaccel none -i \"${src:?}\" -map 0:V:0 -frames:v 1 -progress pipe:1 -f null -",
   "Keep the output encoder separate. Check the actual filters on a short sample."
  ],
  "worked": "CPU decoding exits 0 with frame=1 and no errors. That leaves hardware decoding unverified.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1 gave a hardware setup error, exit 0 and one frame. The CPU test decoded one clean frame. https://ffmpeg.org/ffmpeg.html",
  "owner": "If hardware frames are essential, “Which Mac may I use to decode this clip with VideoToolbox?”"
 },
 {
  "id": "optional-audio",
  "title": "An FFmpeg audio map matches no streams",
  "words": [
   "matches no streams",
   "stream map",
   "trailing '?' to the map",
   "no audio stream",
   "optional audio",
   "map 0:a:0",
   "no matches found: 0:a:0?",
   "no matches found: 0:a?"
  ],
  "check": [
   "ffprobe -v error -show_entries stream=index,codec_type -of csv=p=0 \"${src:?}\"",
   "A required map fails when there is no audio track. If there is one, check the input number. In zsh an unquoted ? can fail before FFmpeg runs."
  ],
  "fix": [
   "Only when sound is optional, use -map 0:V:0 -map '0:a:0?' for the first video and first available audio on input 0.",
   "For all available audio use -map 0:V:0 -map '0:a?' instead. Keep other required maps. Write to a fresh file with -n."
  ],
  "worked": "the result has the intended video and every required track. An audio track can contain silence.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1. Required audio failed on video alone. Optional maps passed with and without AAC. zsh rejected a bare ?. https://ffmpeg.org/ffmpeg.html",
  "owner": "If sound is required and missing, “Which recording has the soundtrack for this clip?”"
 },
 {
  "id": "filter-copy",
  "title": "FFmpeg cannot filter copied video",
  "words": [
   "filtering and streamcopy cannot be used together",
   "codec copy was selected",
   "filtergraph",
   "-vf -c copy",
   "scale streamcopy"
  ],
  "check": [
   "Filters need decoded frames. Check the command for -vf and -c copy or -c:v copy on the same video. List the finished local input’s streams.",
   "ffprobe -v error -show_entries stream=index,codec_type,codec_name -of csv=p=0 \"${src:?}\""
  ],
  "fix": [
   "Remove an unintended filter. For an approved H.264 resize, replace video copy with -c:v libx264 if available. Keep -c:a copy only for compatible, unfiltered audio.",
   "Map the required tracks explicitly. Use -nostdin -n and a fresh path."
  ],
  "worked": "the new file decodes and ffprobe lists the requested dimensions and tracks.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1 failed with scale and copy. libx264 produced 160×90 video with the original AAC track. https://ffmpeg.org/ffmpeg.html",
  "owner": "If requirements conflict, “Should I keep the original video bytes or make a filtered version?”"
 },
 {
  "id": "video-even",
  "title": "H.264 width or height is not divisible by 2",
  "words": [
   "width not divisible by 2",
   "height not divisible by 2",
   "odd dimensions",
   "odd width",
   "odd height",
   "yuv420p"
  ],
  "check": [
   "libx264 with yuv420p needs even dimensions. Check the local input and the output of any crop or scale.",
   "ffprobe -v error -select_streams V:0 -show_entries stream=width,height,pix_fmt -of csv=p=0 \"${src:?}\""
  ],
  "fix": [
   "If padding is allowed, use -vf 'pad=ceil(iw/2)*2:ceil(ih/2)*2:0:0' or append that pad filter to the existing chain. Keep the required pixel format. Write a fresh file with -n."
  ],
  "worked": "the new file shows even dimensions and the required pixel format. Check the bottom and right edges.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1. RGB 641×361 and 640×361 failed for yuv420p. Padding yielded 642×362 and 640×362. https://ffmpeg.org/ffmpeg-filters.html",
  "owner": "If size is fixed, “May I add one pixel on each odd dimension?”"
 },
 {
  "id": "mp4-pipe",
  "title": "MP4 cannot write to this pipe",
  "words": [
   "muxer does not support non seekable output",
   "non-seekable output",
   "mp4 pipe",
   "pipe:1",
   "could not write header mp4"
  ],
  "check": [
   "Ordinary MP4 needs to seek back. If libx264 is available, reproduce the pipe error with a generated frame.",
   "ffmpeg -v error -nostdin -f lavfi -i color=s=320x180 -frames:v 1 -c:v libx264 -f mp4 pipe:1 > /dev/null"
  ],
  "fix": [
   "If the receiver accepts files, replace -f mp4 pipe:1 with a fresh .mp4 path on a permitted local disk with room. Use -nostdin -n. Wait for the file to close."
  ],
  "worked": "the finished file has the expected streams and duration. Confirm the receiver reads it before claiming delivery.",
  "tested": "macOS 27.3, 26 December 2026. FFmpeg 8.0.1 rejected ordinary MP4 on a pipe. A fresh file probed at 0.04 s. No live receiver. https://ffmpeg.org/ffmpeg-protocols.html",
  "owner": "If live input is required, “Which streaming format does the receiving program accept?”"
 },
 {
  "id": "stale-file",
  "title": "The file may have changed since it was read",
  "words": [
   "file unchanged",
   "stale read",
   "changed on disk"
  ],
  "check": [
   "Before writing, open the path again. Compare the contents with what you first read."
  ],
  "fix": [
   "If they differ, read the file again and make your changes to the new version. If you cannot compare them, save a new copy."
  ],
  "worked": "your changes and the other edits are both in the result.",
  "tested": "Local temporary files, Python, 26 December 2026. Same-size rewrite, replacement and missing file."
 }
]
"""#
