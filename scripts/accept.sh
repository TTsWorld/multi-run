#!/bin/zsh
set -uo pipefail
unsetopt BG_NICE
cd "${0:A:h}/.."
repository=$PWD
old_version=0.0.1
new_version=0.0.2
marker=MULTIRUN-PROBE-ENABLED
steps=(build unit update probe focus e2e window update-window real-claude real-codex)
parts=(window create menus pages panel launch language)
typeset -A selected results elapsed counts workers ended
typeset -a only window_parts
selected=() results=() elapsed=() counts=() workers=() ended=()
only=() window_parts=()
ui=0
real=0
usage() {
    print -u2 -- '用法：scripts/accept.sh [--ui] [--real] [--only 步骤]（window:menus 等可只跑一段）'
    exit 1
}
while (( $# )); do
    case "$1" in
        --ui) ui=1; shift ;;
        --real) real=1; shift ;;
        --only) (( $# >= 2 )) || usage; only+=("$2"); shift 2 ;;
        *) usage ;;
    esac
done
if (( ${#only} )); then
    for name in "${only[@]}"; do
        case "$name" in
            window:*)
                part=${name#window:}
                (( ${parts[(Ie)$part]} )) || usage
                selected[window]=1
                window_parts+=("$part") ;;
            build|unit|update|e2e|window|update-window|real-claude|real-codex)
                selected[$name]=1
                [[ "$name" != window ]] || window_parts=("${parts[@]}") ;;
            *) usage ;;
        esac
    done
else
    selected[build]=1 selected[unit]=1 selected[update]=1
    if (( ui )); then selected[e2e]=1 selected[window]=1 selected[update-window]=1; fi
    if (( real )); then selected[real-claude]=1 selected[real-codex]=1; fi
fi
for name in update e2e window update-window real-claude real-codex; do
    [[ -z ${selected[$name]:-} ]] || selected[build]=1
done
[[ -z ${selected[window]:-} ]] || selected[probe]=1
for name in build unit update; do
    [[ -z ${selected[$name]:-} ]] || selected[focus]=1
done
for name in "${steps[@]}"; do
    results[$name]=没有选
    elapsed[$name]='-'
    counts[$name]='-'
    [[ -z ${selected[$name]:-} ]] || results[$name]=没有运行
done
mkdir -p "$repository/build/accept" || exit 1
logs=$(mktemp -d "$repository/build/accept/$(date +%Y%m%d-%H%M%S).XXXXXX") || exit 1
work=$(mktemp -d /private/tmp/mraccept.XXXXXX) || exit 1
copy="$work/source"
unit_copy="$work/unit-source"
signer="$work/update-sign"
key="$work/keys/update.key"
old="$work/old/MultiRun.app"
probe="$work/probe/MultiRun.app"
watch_pid=''
child=''
child_kind=''
active_step=''
finished=0
built=0
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export MACOSX_DEPLOYMENT_TARGET=14.0
export LC_ALL=C
export MR_ACCEPT_ROOTS="$work/test-roots"
zmodload zsh/datetime
started=$EPOCHREALTIME

stop_watch() {
    if [[ -n "$watch_pid" ]]; then
        touch "$work/watch.stop"
        wait "$watch_pid"
        local code=$?
        watch_pid=''
        return $code
    fi
    return 1
}
cleanup() {
    [[ -z "$watch_pid" ]] || stop_watch
    if (( finished )); then
        rm -rf "$work"
    else
        print -- "工作目录保留：$work"
    fi
    print -- "验收日志：$logs"
}
stop_child() {
    local sig=$1
    if [[ -n "$child" ]]; then
        if [[ "$child_kind" == python ]]; then
            kill -s "$sig" "$child" 2>/dev/null || true
        else
            kill -s "$sig" -- "-$child" 2>/dev/null || kill -s "$sig" "$child" 2>/dev/null || true
        fi
        wait "$child" 2>/dev/null || true
        child=''
    fi
}
interrupted() {
    trap '' INT TERM
    local name
    # 后台 shell 可能继承忽略 INT 的设置，统一以 TERM 请求清理。
    for name in "${(@k)workers}"; do
        kill -TERM "${workers[$name]}" 2>/dev/null || true
    done
    stop_child "$1"
    for name in "${(@k)workers}"; do
        collect "$name"
        [[ "$name" != update-* ]] || results[update]=失败
    done
    [[ -z "$active_step" ]] || results[$active_step]=失败
    print -- '验收被中断，已等待当前步骤清理。'
    report
    exit 130
}
report() {
    printf '\n%-18s %-12s %-12s %s\n' 步骤 结果 用时 项数
    for name in "${steps[@]}"; do
        printf '%-18s %-12s %-12s %s\n' "$name" "${results[$name]}" "${elapsed[$name]}" "${counts[$name]}"
    done
    printf '%-18s %-12s %0.1f 秒\n' 总用时 '' $((EPOCHREALTIME - started))
}
trap cleanup EXIT
trap 'interrupted INT' INT
trap 'interrupted TERM' TERM

# 只复制 Git 列出的现存文件，包含尚未提交的工作区改动。
mkdir -p "$copy" "$work/keys" "$work/old" "$work/probe" "$work/tmp" || exit 1
export TMPDIR="$work/tmp/"
export PYTHONDONTWRITEBYTECODE=1
if ! git ls-files -co --exclude-standard -z | python3 -c '
import os, shutil, sys
from pathlib import Path
destination = Path(sys.argv[1])
for name in set(sys.stdin.buffer.read().split(b"\0")):
    if not name:
        continue
    source = Path(os.fsdecode(name))
    if source.is_file():
        target = destination / source
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
' "$copy"; then
    print -u2 -- '复制工作区失败。'
    report
    exit 1
fi
if [[ -n ${selected[unit]:-} ]]; then
    cp -R "$copy" "$unit_copy" || exit 1
fi
cd "$copy" || exit 1
cache="$copy/.build"
mkdir -p "$cache"/{cache,config,security,clang}
export CLANG_MODULE_CACHE_PATH="$cache/clang" SWIFTPM_MODULECACHE_OVERRIDE="$cache/clang"
archive="$copy/build/MultiRun-$new_version.zip"
public_key="$copy/Resources/update-public-key.txt"
tool=''

# 每条命令有自己的进程组，Python 验收脚本收到信号后负责执行 finally。
execute() {
    local logfile=$1
    shift
    child_kind=group
    [[ "$1" != python3 ]] || child_kind=python
    python3 -c 'import os, signal, sys; os.setsid(); signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' "$@" >> "$logfile" 2>&1 &
    child=$!
    wait "$child"
    local code=$?
    child=''
    return $code
}
warnings_clean() {
    if grep -E '(^warning:|: warning:)' "$1"; then
        print -- '失败：编译日志中有警告' >> "$1"
        return 1
    fi
    print -- '通过：编译日志无警告' >> "$1"
}
build_step() {
    local logfile=$1
    rm -f "$public_key"
    execute "$logfile" scripts/update-key.sh "$key" || return 1
    execute "$logfile" scripts/build-app.sh --version "$old_version" || return 1
    mv build/MultiRun.app "$old" >> "$logfile" 2>&1 || return 1
    execute "$logfile" env "UPDATE_PRIVATE_KEY=$key" scripts/release.sh "$new_version" --local || return 1
    [[ -s "$archive" && -s "$archive.sig" ]] || { print -- '失败：发布包或签名缺失' >> "$logfile"; return 1; }
    print -- '通过：旧版及本地发布包和签名已生成' >> "$logfile"
    for executable in build/MultiRun.app/Contents/MacOS/MultiRun build/MultiRun.app/Contents/Helpers/multirun; do
        [[ -x "$executable" ]] || return 1
        if grep -aq "$marker" "$executable"; then
            print -- "失败：发布版含探针（${executable:t}）" >> "$logfile"
            return 1
        fi
        print -- "通过：发布版不含探针（${executable:t}）" >> "$logfile"
    done
    built=1
    warnings_clean "$logfile"
}
unit_step() {
    local logfile=$1 code=0
    cd "$unit_copy" || return 1
    export CLANG_MODULE_CACHE_PATH="$unit_copy/.build/clang" SWIFTPM_MODULECACHE_OVERRIDE="$unit_copy/.build/clang"
    execute "$logfile" scripts/test.sh -j 3 || code=1
    warnings_clean "$logfile" || code=1
    local number=$(awk '/Executed [0-9]+ tests?/ { for(i=1;i<=NF;i++) if($i=="Executed" && $(i+1)+0>n) n=$(i+1)+0 } END {print n+0}' "$logfile")
    counts[unit]=$number
    print -- "单元测试：$number 个用例" >> "$logfile"
    (( number > 0 && code == 0 ))
}
update_step() {
    local logfile=$1 case_name=$2
    execute "$logfile" python3 Tests/Acceptance/update.py --old "$old" --zip "$archive" --sig "$archive.sig" \
        --key "$key" --public-key "$public_key" --signer "$signer" --case "$case_name"
}
probe_build() {
    local logfile=$1 sdk products
    sdk=$(xcrun --sdk macosx --show-sdk-version 2>> "$logfile") || return 1
    local -a args=(build --scratch-path .build/probe --disable-sandbox --cache-path "$cache/cache"
        --config-path "$cache/config" --security-path "$cache/security" -j 3 -Xswiftc -DMULTIRUN_PROBE
        -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk")
    execute "$logfile" swift "${args[@]}" || return 1
    products=$(swift "${args[@]}" --show-bin-path 2>> "$logfile") || return 1
    cp -R "$old" "$probe" >> "$logfile" 2>&1 || return 1
    cp "$products/MultiRunApp" "$probe/Contents/MacOS/MultiRun" >> "$logfile" 2>&1 || return 1
    cp "$products/multirun" "$probe/Contents/Helpers/multirun" >> "$logfile" 2>&1 || return 1
    if ! grep -aq "$marker" "$probe/Contents/MacOS/MultiRun"; then
        print -- '失败：探针标记未进入测试构建' >> "$logfile"
        return 1
    fi
    print -- '通过：探针标记进入测试构建' >> "$logfile"
    local plist="$probe/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "dev.multirun.probe.$(uuidgen)" "$plist" >> "$logfile" 2>&1 || return 1
    plutil -remove CFBundleURLTypes "$plist" >> "$logfile" 2>&1 || return 1
    plutil -remove MRUpdatePublicKey "$plist" >> "$logfile" 2>&1 || return 1
    execute "$logfile" codesign --force --sign - --identifier dev.multirun.cli "$probe/Contents/Helpers/multirun" || return 1
    execute "$logfile" codesign --force --sign - --entitlements Resources/MultiRun.entitlements "$probe" || return 1
    execute "$logfile" codesign --verify --deep --strict "$probe"
}
window_step() {
    local logfile=$1
    local -a args=()
    if (( ${#window_parts} )); then args=(--part "${(u)window_parts[@]}"); fi
    execute "$logfile" python3 Tests/Acceptance/window.py --app "$probe" "${args[@]}"
}
idle_time() {
    ioreg -c IOHIDSystem | awk '/"HIDIdleTime"/ {print $NF / 1000000000; exit}'
}
screen_unlocked() {
    local locked
    locked=$("$tool" lock) || return 1
    if [[ "$locked" != unlocked ]]; then
        print -- "失败：屏幕锁定或无法判断锁屏状态（$locked）。" >> "$logs/$1.log"
        return 1
    fi
    return 0
}
prepare_window() {
    local name=$1 estimate
    case "$name" in
        e2e) estimate='几分钟' ;;
        window) estimate='约 5 分钟（单段较短）' ;;
        update-window) estimate='约 2 分钟' ;;
        *) estimate='约 2 分钟' ;;
    esac
    screen_unlocked "$name" || return 1
    print -- "$name 将运行真实窗口或客户端验收，预计$estimate；期间请勿操作键盘和鼠标。"
    if [[ -t 0 ]]; then
        print -n -- '准备好后按回车继续：'
        read -r || return 1
    fi
    screen_unlocked "$name"
}
run_step() {
    local name=$1 logfile="$logs/$1.log" code=0 began=${EPOCHREALTIME} input_during=0
    active_step=$name
    : > "$logfile"
    print -- "开始：$name"
    case "$name" in
        build) build_step "$logfile" || code=$? ;;
        unit) unit_step "$logfile" || code=$? ;;
        update-normal|update-rollback|update-hang) update_step "$logfile" "${name#update-}" || code=$? ;;
        probe) probe_build "$logfile" || code=$? ;;
        focus)
            if stop_watch; then
                execute "$logfile" python3 Tests/Acceptance/support.py watch-result "$logs/watch.jsonl" "$MR_ACCEPT_ROOTS" "$work" || code=$?
            else
                print -- '失败：焦点记录工具没有正常结束' >> "$logfile"
                cat "$logs/tool.log" >> "$logfile"
                code=1
            fi ;;
        *)
            if (( ! built )); then
                print -- '没有运行：构建未通过' >> "$logfile"
                active_step=''
                return 0
            fi
            if [[ "$name" == window && ${results[probe]} != 通过 ]]; then
                print -- '没有运行：探针版构建未通过' >> "$logfile"
                active_step=''
                return 0
            elif [[ -z "$tool" ]] || ! prepare_window "$name"; then
                print -- '失败：窗口验收的前置条件未满足' >> "$logfile"
                code=1
            else
                began=$EPOCHREALTIME
                case "$name" in
                    e2e) execute "$logfile" python3 Tests/FakeClient/e2e.py || code=$? ;;
                    window) window_step "$logfile" || code=$? ;;
                    update-window) update_step "$logfile" window || code=$? ;;
                    real-claude|real-codex)
                        local script="Tests/Acceptance/${name//-/_}.py"
                        execute "$logfile" python3 "$script" --app "$copy/build/MultiRun.app" \
                            --backup "$repository/build/accept/native-hosts-backup" || code=$? ;;
                esac
                local idle=$(idle_time)
                if [[ -n "$idle" ]] && (( idle < EPOCHREALTIME - began )); then
                    input_during=1
                    print -- '期间有人用过电脑，失败可能是被打断' >> "$logfile"
                fi
            fi ;;
    esac
    elapsed[$name]=$(printf '%0.1f 秒' $((EPOCHREALTIME - began)))
    if [[ "$name" != unit ]]; then
        # 每条断言一行，跨段汇总不重复计算。
        counts[$name]=$(awk '/^通过：|^失败：/ {n++} END {print n+0}' "$logfile")
    fi
    case $code in
        0) results[$name]=通过 ;;
        75) results[$name]=没有运行 ;;
        *) results[$name]=失败 ;;
    esac
    print -r -- "${results[$name]}|${elapsed[$name]}|${counts[$name]}|$built|$EPOCHREALTIME" > "$work/$name.status"
    print -- "$name：${results[$name]}（${elapsed[$name]}，${counts[$name]} 项）"
    if (( code )); then
        if [[ "$name" == focus ]]; then cat "$logfile"; else tail -n 15 "$logfile"; fi
    fi
    if (( input_during && ! code )); then print -- '期间有人用过电脑，失败可能是被打断'; fi
    active_step=''
}


# 子 shell 单独处理信号、回收当前命令，父进程只读状态文件。
worker_interrupted() {
    trap '' INT TERM
    local name=$1 began=$2 sig=$3
    stop_child "$sig"
    local number=0
    if [[ -f "$logs/$name.log" ]]; then
        number=$(awk '/^通过：|^失败：/ {n++} END {print n+0}' "$logs/$name.log")
    fi
    local duration=$(printf '%0.1f 秒' $((EPOCHREALTIME - began)))
    print -r -- "失败|$duration|$number|$built|$EPOCHREALTIME" > "$work/$name.status"
    exit 130
}
start_step() {
    local name=$1
    (
        trap - EXIT
        local worker_began=$EPOCHREALTIME
        trap 'worker_interrupted "$name" "$worker_began" TERM' TERM
        trap 'worker_interrupted "$name" "$worker_began" INT' INT
        run_step "$name"
    ) &
    local pid=$!
    workers[$name]=$pid
}
collect() {
    local name=$1 result duration number artifact ended_at
    wait "${workers[$name]}" 2>/dev/null || true
    unset "workers[$name]"
    if [[ -f "$work/$name.status" ]]; then
        IFS='|' read -r result duration number artifact ended_at < "$work/$name.status"
        results[$name]=$result elapsed[$name]=$duration counts[$name]=$number ended[$name]=$ended_at
        [[ "$name" != build ]] || built=$artifact
    else
        results[$name]=失败
        counts[$name]=0 elapsed[$name]='-' ended[$name]=$EPOCHREALTIME
    fi
}

# 预编译共用工具和签名器，避免更新用例运行中再启动 Swift 编译。
tools_ready=1
if execute "$logs/tool.log" python3 Tests/Acceptance/support.py tool; then
    tool=$(tail -n 1 "$logs/tool.log")
else
    tools_ready=0
fi
if [[ -n ${selected[update]:-} || -n ${selected[window]:-} || -n ${selected[update-window]:-} ]]; then
    execute "$logs/tool.log" python3 Tests/Acceptance/support.py fake-client || tools_ready=0
fi
if [[ -n ${selected[update]:-} ]]; then
    execute "$logs/tool.log" xcrun swiftc -module-cache-path "$cache/clang" scripts/update-sign.swift -o "$signer" || signer=''
fi
if [[ -n "$tool" && -n ${selected[focus]:-} ]]; then
    "$tool" watch "$logs/watch.jsonl" "$work/watch.stop" >> "$logs/tool.log" 2>&1 &
    watch_pid=$!
    for attempt in {1..40}; do
        [[ ! -e "$logs/watch.jsonl" ]] || break
        sleep 0.1
    done
fi
for name in build unit; do
    [[ -z ${selected[$name]:-} ]] || start_step "$name"
done
[[ -z ${workers[build]:-} ]] || collect build

update_began=$EPOCHREALTIME
if [[ -n ${selected[update]:-} ]]; then
    if (( built && tools_ready )) && [[ -n "$signer" ]]; then
        for case_name in normal rollback hang; do start_step "update-$case_name"; done
    else
        print -- '没有运行：构建或签名器未就绪' > "$logs/update.log"
    fi
fi
[[ -z ${workers[unit]:-} ]] || collect unit
if [[ -n ${selected[probe]:-} && -d "$old" ]]; then
    start_step probe
fi
if [[ -n ${workers[update-normal]:-} ]]; then
    results[update]=通过
    counts[update]=0
    update_ended=$update_began
    : > "$logs/update.log"
    for case_name in normal rollback hang; do
        name="update-$case_name"
        collect "$name"
        cat "$logs/$name.log" >> "$logs/update.log"
        [[ "${results[$name]}" == 通过 ]] || results[update]=失败
        (( counts[update] += ${counts[$name]:-0} ))
        (( ${ended[$name]:-$EPOCHREALTIME} <= update_ended )) || update_ended=${ended[$name]:-$EPOCHREALTIME}
    done
    elapsed[update]=$(printf '%0.1f 秒' $((update_ended - update_began)))
    print -r -- "${results[update]}|${elapsed[update]}|${counts[update]}|$built" > "$work/update.status"
fi
[[ -z ${workers[probe]:-} ]] || collect probe
# 窗口更新自身不需要签名器生成坏版本。
[[ -x "$signer" ]] || signer=scripts/update-sign.swift
for name in focus e2e window update-window real-claude real-codex; do
    [[ -z ${selected[$name]:-} ]] || run_step "$name"
done
report
for name in "${steps[@]}"; do
    if [[ -n ${selected[$name]:-} && ${results[$name]} != 通过 ]]; then exit 1; fi
done
finished=1
