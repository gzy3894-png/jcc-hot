#!/system/bin/sh
# CLOUD_LOG_V1 — marker for hot shell upgrade / re-exec
export PATH=/system/bin:/system/xbin:/system/bin/toybox:$PATH
T=/data/local/tmp
PKG=com.tencent.jkchess
APP=/data/user/0/$PKG
LOG=$APP/files/log.txt
HOT=$T/jcc_hot
ME="$0"

log() {
  mkdir -p "$APP/files" 2>/dev/null
  echo "[wrap] $*" >> "$LOG" 2>/dev/null
  echo "[wrap] $*"
}

# 给 Controller 界面 log 面板看（中文提示，不是静默）
tip() {
  mkdir -p "$APP/files" 2>/dev/null
  echo "[热更] $*" >> "$LOG" 2>/dev/null
  echo "[热更] $*"
  # 尽量弹系统通知（有的 ROM 无 cmd notification 则忽略）
  cmd notification post -t "JCC热更" "jcc_hot" "$*" >/dev/null 2>&1 || true
}

http_get() {
  # $1=url $2=out  (GitHub raw 需要 UA，否则偶发 403)
  U="$1"; O="$2"
  UA="JCC-Hot/1.0"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL -A "$UA" --connect-timeout 8 --max-time 120 -o "$O" "$U" && return 0
  fi
  if command -v wget >/dev/null 2>&1; then
    wget -q -T 60 -U "$UA" -O "$O" "$U" && return 0
  fi
  if command -v toybox >/dev/null 2>&1; then
    toybox wget -q -U "$UA" -O "$O" "$U" 2>/dev/null && return 0
  fi
  return 1
}

# POST/PUT 文件到可写接口（局域网 receive-log 等）
http_upload() {
  # $1=url $2=file $3=filename
  U="$1"; F="$2"; N="$3"
  [ -f "$F" ] || return 1
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --connect-timeout 8 --max-time 90 \
      -F "file=@${F};filename=${N}" \
      -F "kernel=$(cat $HOT/VERSION 2>/dev/null | tr -d '\r\n ')" \
      -F "src=jcc_device" \
      "$U" && return 0
    curl -fsS --connect-timeout 8 --max-time 90 -X PUT --data-binary @"$F" \
      -H "Content-Type: text/plain; charset=utf-8" \
      -H "X-JCC-Log-Name: $N" \
      "$U" && return 0
  fi
  return 1
}

# 真·云回传：GitHub Contents API 写私有仓 logs/（token 只在手机 jcc_hot，不下发 SO）
# 配置（setup-log-mailbox.ps1 一次写好）：
#   $HOT/LOG_GH_TOKEN  或 $T/jcc_log_gh_token
#   $HOT/LOG_GH_REPO   默认 gzy3894-png/jcc-device-logs
#   $HOT/LOG_GH_BRANCH 默认 main
http_upload_github() {
  # $1=local file $2=remote path under repo (e.g. logs/log_xxx.txt)
  F="$1"; RPATH="$2"
  [ -f "$F" ] || return 1
  command -v curl >/dev/null 2>&1 || return 1
  TOK=""
  [ -f "$HOT/LOG_GH_TOKEN" ] && TOK=$(cat "$HOT/LOG_GH_TOKEN" 2>/dev/null | tr -d '\r\n ')
  [ -z "$TOK" ] && [ -f "$T/jcc_log_gh_token" ] && TOK=$(cat "$T/jcc_log_gh_token" 2>/dev/null | tr -d '\r\n ')
  [ -z "$TOK" ] && [ -n "$JCC_LOG_GH_TOKEN" ] && TOK="$JCC_LOG_GH_TOKEN"
  [ -z "$TOK" ] && return 1
  REPO="gzy3894-png/jcc-device-logs"
  [ -f "$HOT/LOG_GH_REPO" ] && REPO=$(cat "$HOT/LOG_GH_REPO" 2>/dev/null | tr -d '\r\n ')
  [ -n "$JCC_LOG_GH_REPO" ] && REPO="$JCC_LOG_GH_REPO"
  BR="main"
  [ -f "$HOT/LOG_GH_BRANCH" ] && BR=$(cat "$HOT/LOG_GH_BRANCH" 2>/dev/null | tr -d '\r\n ')
  [ -n "$JCC_LOG_GH_BRANCH" ] && BR="$JCC_LOG_GH_BRANCH"
  # API content = base64(file)；base64 字符安全进 JSON，免转义 log 正文
  PAY="$T/jcc_gh_payload.json"
  MSG="device log $(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo now) k=$(cat $HOT/VERSION 2>/dev/null | tr -d '\r\n ')"
  {
    printf '%s' '{"message":"'
    printf '%s' "$MSG" | tr -d '"\\'
    printf '%s' '","branch":"'
    printf '%s' "$BR" | tr -d '"\\'
    printf '%s' '","content":"'
    if base64 -w0 "$F" >/dev/null 2>&1; then
      base64 -w0 "$F"
    else
      base64 "$F" | tr -d '\n\r'
    fi
    printf '%s' '"}'
  } > "$PAY" 2>/dev/null
  [ -s "$PAY" ] || return 1
  # 路径 URL 编码简单处理：只允许 logs/ 下安全名
  API="https://api.github.com/repos/${REPO}/contents/${RPATH}"
  HTTP=$(curl -sS -o "$T/jcc_gh_resp.json" -w "%{http_code}" --connect-timeout 10 --max-time 120 \
    -X PUT \
    -H "Authorization: Bearer ${TOK}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    -H "Content-Type: application/json" \
    -H "User-Agent: JCC-LogPush/1.0" \
    --data-binary @"$PAY" \
    "$API" 2>/dev/null)
  rm -f "$PAY" 2>/dev/null
  case "$HTTP" in
    200|201)
      log "github upload ok $REPO $RPATH http=$HTTP"
      return 0
      ;;
  esac
  log "github upload fail http=$HTTP body=$(head -c 200 $T/jcc_gh_resp.json 2>/dev/null)"
  return 1
}

# 日志落地 + 云回传（优先 GitHub 私有仓，其次 LOG_UPLOAD_URL）
try_log_push() {
  mkdir -p "$HOT" 2>/dev/null
  TS=$(date +%Y%m%d_%H%M%S 2>/dev/null || echo now)
  SN=$(getprop ro.serialno 2>/dev/null || echo dev)
  SN=$(echo "$SN" | tr -cd 'A-Za-z0-9._-' | head -c 24)
  [ -z "$SN" ] && SN=dev
  KV=$(cat "$HOT/VERSION" 2>/dev/null | tr -d '\r\n ' )
  [ -z "$KV" ] && KV=unknown
  FN="log_${TS}_k${KV}_${SN}.txt"

  if [ -f "$LOG" ]; then
    cp -f "$LOG" "$HOT/last_log.txt" 2>/dev/null
    cp -f "$LOG" "$T/jcc_last_log.txt" 2>/dev/null
    cp -f "$LOG" "$HOT/log_$TS.txt" 2>/dev/null
    tip "日志已落地 $HOT/last_log.txt"
  else
    tip "无日志文件 $LOG"
    return 0
  fi

  # 1) GitHub 私有仓（推荐：一次 setup，以后自动）
  HAS_TOK=0
  [ -f "$HOT/LOG_GH_TOKEN" ] && HAS_TOK=1
  [ -f "$T/jcc_log_gh_token" ] && HAS_TOK=1
  [ -n "$JCC_LOG_GH_TOKEN" ] && HAS_TOK=1
  if [ "$HAS_TOK" = "1" ]; then
    tip "云回传 GitHub logs/$FN ..."
    if http_upload_github "$LOG" "logs/$FN"; then
      tip "云回传成功 logs/$FN"
      echo "$FN" > "$HOT/LAST_UPLOAD.txt" 2>/dev/null
      return 0
    fi
    tip "云回传失败，试备用通道"
  fi

  # 2) 局域网 / 自定义 HTTP
  UP=""
  [ -n "$JCC_LOG_UPLOAD" ] && UP="$JCC_LOG_UPLOAD"
  [ -z "$UP" ] && [ -f "$HOT/LOG_UPLOAD_URL" ] && UP=$(cat "$HOT/LOG_UPLOAD_URL" 2>/dev/null | tr -d '\r\n ')
  [ -z "$UP" ] && [ -f "$T/jcc_log_upload" ] && UP=$(cat "$T/jcc_log_upload" 2>/dev/null | tr -d '\r\n ')
  if [ -n "$UP" ]; then
    tip "上传日志 -> $UP"
    if http_upload "$UP" "$LOG" "$FN"; then
      tip "日志上传成功 $FN"
      log "log upload ok $FN"
      return 0
    fi
    tip "HTTP 上传失败"
    log "log upload fail"
    return 1
  fi

  if [ "$HAS_TOK" = "0" ]; then
    tip "未配云回传：PC 跑 setup-log-mailbox.ps1 一次即可"
  fi
  return 0
}

ver_int() {
  # 1.2.10 -> 001002010 padded digits for string compare
  echo "$1" | tr -cd '0-9.' | awk -F. '{printf "%03d%03d%03d\n", $1+0,$2+0,$3+0}'
}

# 默认传输仓：GitHub raw（公开、无说明页，只放热更文件）
# 覆盖：环境变量 JCC_HOT_REPO 或文件 REPO_URL / jcc_hot_repo
DEFAULT_HOT_REPO="https://raw.githubusercontent.com/gzy3894-png/jcc-hot/main"

# --- remote hot update (GitHub / 任意 HTTP) ---
try_repo_pull() {
  URL=""
  [ -n "$JCC_HOT_REPO" ] && URL="$JCC_HOT_REPO"
  [ -z "$URL" ] && [ -f "$HOT/REPO_URL" ] && URL=$(cat "$HOT/REPO_URL" 2>/dev/null | tr -d '\r\n ')
  [ -z "$URL" ] && [ -f "$T/jcc_hot_repo" ] && URL=$(cat "$T/jcc_hot_repo" 2>/dev/null | tr -d '\r\n ')
  [ -z "$URL" ] && URL="$DEFAULT_HOT_REPO"
  # strip trailing slash
  URL=${URL%/}
  mkdir -p "$HOT"
  # 记住本次使用的仓（方便排障；不覆盖用户手写的 REPO_URL）
  [ ! -f "$HOT/REPO_URL" ] && echo "$URL" > "$HOT/REPO_URL" 2>/dev/null
  tip "检查仓库更新: $URL"
  log "repo=$URL"
  TMPV=$T/jcc_hot_ver_remote
  rm -f "$TMPV"
  if ! http_get "$URL/VERSION" "$TMPV"; then
    tip "仓库连不上(无网/墙?)，用本地热更或内嵌"
    log "repo VERSION fetch fail (offline?)"
    return 0
  fi
  RVER=$(tr -d '\r\n ' < "$TMPV" 2>/dev/null)
  LVER=""
  [ -f "$HOT/VERSION" ] && LVER=$(tr -d '\r\n ' < "$HOT/VERSION" 2>/dev/null)
  tip "远端=$RVER 本地=$LVER"
  log "remote=$RVER local=$LVER"
  if [ -z "$RVER" ]; then
    tip "仓库 VERSION 空"
    log "repo VERSION empty"
    return 0
  fi
  NEED=0
  if [ -z "$LVER" ]; then NEED=1
  elif [ "$(ver_int "$RVER")" != "$(ver_int "$LVER")" ]; then
    # pull if remote differs (newer or different build id)
    if [ "$(ver_int "$RVER")" \> "$(ver_int "$LVER")" ] || [ "$RVER" != "$LVER" ]; then
      NEED=1
    fi
  fi
  # force if SO missing
  [ ! -f "$HOT/libJCC.so" ] || [ ! -f "$HOT/jcc_inject" ] && NEED=1
  if [ "$NEED" -eq 1 ]; then
    tip "发现新内核 $RVER，下载中..."
    log "pulling hot payload..."
    TMPTAR=$T/jcc_hot_dl.tar
    rm -f "$TMPTAR"
    if http_get "$URL/jcc_hot.tar" "$TMPTAR"; then
      mkdir -p "$HOT"
      tar -xf "$TMPTAR" -C "$HOT" 2>/dev/null
      echo "$RVER" > "$HOT/VERSION"
      chmod 755 "$HOT/libJCC.so" "$HOT/jcc_inject" 2>/dev/null
      tip "下载完成，已热更到 $RVER"
      log "hot pulled ver=$RVER"
    else
      if http_get "$URL/libJCC.so" "$HOT/libJCC.so.new" && http_get "$URL/jcc_inject" "$HOT/jcc_inject.new"; then
        mv -f "$HOT/libJCC.so.new" "$HOT/libJCC.so"
        mv -f "$HOT/jcc_inject.new" "$HOT/jcc_inject"
        echo "$RVER" > "$HOT/VERSION"
        chmod 755 "$HOT/libJCC.so" "$HOT/jcc_inject"
        tip "下载完成(散装)，已热更到 $RVER"
        log "hot pulled loose ver=$RVER"
      else
        tip "下载失败，回退本地/内嵌"
        log "repo payload fetch fail"
        rm -f "$HOT/libJCC.so.new" "$HOT/jcc_inject.new"
      fi
    fi
    rm -f "$TMPTAR"
  else
    tip "已是最新 kernel=$LVER"
    log "hot up-to-date"
  fi
  # 壳脚本可独立升级（kernel 不变也拉）→ 云回传等
  if http_get "$URL/JCC.sh" "$T/JCC.sh.new"; then
    if grep -q 'CLOUD_LOG_V1\|http_upload_github' "$T/JCC.sh.new" 2>/dev/null; then
      cp -f "$T/JCC.sh.new" "$HOT/JCC.sh" 2>/dev/null
      chmod 755 "$HOT/JCC.sh" 2>/dev/null
      # 不直接覆盖正在跑的 $0；注入前 re-exec 会切
      if [ ! -f "$T/JCC.sh" ] || ! grep -q 'CLOUD_LOG_V1' "$T/JCC.sh" 2>/dev/null; then
        cp -f "$T/JCC.sh.new" "$T/JCC.sh"
        chmod 755 "$T/JCC.sh" 2>/dev/null
        tip "注入脚本已更新（含云回传）"
        log "JCC.sh hot-updated"
      fi
    fi
  fi
  rm -f "$TMPV" "$T/JCC.sh.new"
}

# 仅热更：App「检查更新」按钮调用  JCC.sh hot-only
if [ "$1" = "hot-only" ] || [ "$1" = "update" ] || [ "$JCC_HOT_ONLY" = "1" ]; then
  tip "==== 联网检查更新（不注入） ===="
  try_repo_pull
  if [ -f "$HOT/libJCC.so" ] && [ -f "$HOT/jcc_inject" ]; then
    HVER=$(cat "$HOT/VERSION" 2>/dev/null | tr -d '\r\n ')
    SZ=$(wc -c < "$HOT/libJCC.so" 2>/dev/null | tr -d ' ')
    tip "热更就绪 ver=$HVER size=$SZ"
    tip "点「一键启动」才会注入新内核"
    echo "[+] HOT_OK ver=$HVER"
    exit 0
  fi
  tip "热更目录仍无有效内核，将用APK内嵌"
  echo "[-] HOT_NONE"
  exit 1
fi

tip "==== 注入开始，检查热更 ===="
try_repo_pull
# 热更仓的 JCC.sh 比 App 内嵌新时，切过去再跑（免每次重装 APK）
if [ -f "$HOT/JCC.sh" ] && grep -q 'CLOUD_LOG_V1' "$HOT/JCC.sh" 2>/dev/null; then
  if ! grep -q 'CLOUD_LOG_V1' "$ME" 2>/dev/null; then
    cp -f "$HOT/JCC.sh" "$T/JCC.sh" 2>/dev/null
    chmod 755 "$T/JCC.sh" "$HOT/JCC.sh" 2>/dev/null
    tip "切换热更壳 CLOUD_LOG_V1"
    log "re-exec hot JCC.sh"
    exec "$T/JCC.sh" "$@"
  fi
fi

# --- resolve inject + so: hot > embedded ---
INJ=""
SO=""
SRC=""

if [ -f "$HOT/libJCC.so" ] && [ -f "$HOT/jcc_inject" ]; then
  # sanity: size > 1k
  SZ=$(wc -c < "$HOT/libJCC.so" 2>/dev/null | tr -d ' ')
  if [ -n "$SZ" ] && [ "$SZ" -gt 10000 ]; then
    INJ="$HOT/jcc_inject"
    SO="$HOT/libJCC.so"
    HVER=$(cat "$HOT/VERSION" 2>/dev/null | tr -d '\r\n ')
    SRC="hot:$HVER"
    tip "使用热更内核 ver=$HVER （非APK内嵌）"
    log "using hot dir $HOT ver=$HVER"
  fi
fi

if [ -z "$SO" ]; then
  N=$(grep -n '^__END__$' "$ME" | head -1 | cut -d: -f1)
  if [ -z "$N" ]; then log "no payload"; exit 1; fi
  N=$((N + 1))
  rm -rf "$APP/jcc_pay" "$T/jcc_pay"
  mkdir -p "$APP/jcc_pay" "$APP/files"
  tail -n +$N "$ME" > "$APP/jcc_payload.tar" 2>/dev/null
  tar -xf "$APP/jcc_payload.tar" -C "$APP/jcc_pay" 2>/dev/null
  INJ="$APP/jcc_pay/jcc_inject"
  SO="$APP/jcc_pay/libJCC.so"
  if [ ! -f "$INJ" ] || [ ! -f "$SO" ]; then
    mkdir -p "$T/jcc_pay"
    tail -n +$N "$ME" > "$T/jcc_payload.tar" 2>/dev/null
    tar -xf "$T/jcc_payload.tar" -C "$T/jcc_pay" 2>/dev/null
    cp -f "$T/jcc_pay/jcc_inject" "$INJ" 2>/dev/null
    cp -f "$T/jcc_pay/libJCC.so" "$SO" 2>/dev/null
  fi
  if [ ! -f "$INJ" ] || [ ! -f "$SO" ]; then
    tip "提取失败，无内核可注"
    log "extract fail"
    exit 1
  fi
  SRC="embedded"
  tip "无热更目录，用APK内嵌内核"
  log "using embedded payload"
fi

chmod 755 "$INJ" "$SO"
chcon u:object_r:system_file:s0 "$INJ" 2>/dev/null
chcon u:object_r:app_data_file:s0 "$INJ" 2>/dev/null
# stage copies for maps / game private
mkdir -p "$APP/jcc_pay" 2>/dev/null
cp -f "$SO" "$APP/jcc_pay/libJCC.so" 2>/dev/null
cp -f "$INJ" "$APP/jcc_pay/jcc_inject" 2>/dev/null
chmod 755 "$APP/jcc_pay/libJCC.so" "$APP/jcc_pay/jcc_inject" 2>/dev/null

PID=""
i=0
while [ $i -lt 90 ]; do
  PID=$(pidof "$PKG" 2>/dev/null)
  if [ -n "$PID" ]; then break; fi
  PID=$(ps -A 2>/dev/null | grep -F "$PKG" | grep -v grep | head -1 | awk '{print $2}')
  if [ -n "$PID" ]; then break; fi
  i=$((i + 1))
  sleep 1
done
if [ -z "$PID" ]; then log "no pid"; exit 1; fi
log "pid=$PID src=$SRC"
tip "已见游戏进程 pid=$PID"

# 延迟注入：等 maps 出现 libil2cpp（引擎起来）再交给 jcc_inject 二次 settle
# 环境变量：JCC_WAIT_IL2CPP(默认120) JCC_SETTLE(默认5) — 与 jcc_inject 一致
WAIT_IL2CPP=${JCC_WAIT_IL2CPP:-120}
SETTLE=${JCC_SETTLE:-5}
tip "延迟注入：等 libil2cpp 进 maps（最多 ${WAIT_IL2CPP}s）+ settle ${SETTLE}s"
found=-1
wi=0
while [ $wi -lt "$WAIT_IL2CPP" ]; do
  if [ ! -d "/proc/$PID" ]; then
    tip "等待中游戏进程已退出"
    log "pid gone while wait il2cpp"
    exit 1
  fi
  if [ -r "/proc/$PID/maps" ] && grep -q 'libil2cpp\.so' "/proc/$PID/maps" 2>/dev/null; then
    found=$wi
    break
  fi
  if [ $((wi % 5)) -eq 0 ]; then
    tip "等引擎中… ${wi}/${WAIT_IL2CPP}s"
  fi
  wi=$((wi + 1))
  sleep 1
done
if [ "$found" -ge 0 ] 2>/dev/null; then
  tip "maps 已有 libil2cpp +${found}s，再稳 ${SETTLE}s"
else
  tip "警告: ${WAIT_IL2CPP}s 内未见 libil2cpp，仍 settle ${SETTLE}s 后注入"
  log "libil2cpp maps timeout"
fi
si=0
while [ $si -lt "$SETTLE" ]; do
  if [ ! -d "/proc/$PID" ]; then
    tip "settle 中游戏进程已退出"
    exit 1
  fi
  si=$((si + 1))
  sleep 1
done
tip "开始 ptrace 注入 src=$SRC"
log "delay-inject done wait=${found} settle=$SETTLE"

cp -f "$SO" "$APP/libJCC.so" 2>/dev/null
cp -f "$SO" /data/data/$PKG/libJCC.so 2>/dev/null
cp -f "$SO" "$T/libJCC.so" 2>/dev/null
chmod 755 "$APP/libJCC.so" "$T/libJCC.so" 2>/dev/null

# 壳已 wait+settle：inject 只短复检。热更只推 inject（旧壳无此逻辑）时 inject 自带默认 120+5
export JCC_WAIT_IL2CPP=20
export JCC_SETTLE=2

setenforce 0 2>/dev/null
EC=1
if [ -x "$INJ" ]; then
  "$INJ" "$PID" "$SO" >> "$LOG" 2>&1
  EC=$?
  log "direct inject=$EC"
fi
if [ "$EC" -ne 0 ] && [ -x /system/bin/linker64 ]; then
  /system/bin/linker64 "$INJ" "$PID" "$SO" >> "$LOG" 2>&1
  EC=$?
  log "linker64 inject=$EC"
fi
if [ "$EC" -ne 0 ]; then
  cp -f "$INJ" "$T/jcc_inject" 2>/dev/null
  chmod 755 "$T/jcc_inject" 2>/dev/null
  if [ -x /system/bin/linker64 ]; then
    /system/bin/linker64 "$T/jcc_inject" "$PID" "$SO" >> "$LOG" 2>&1
    EC=$?
    log "tmp+linker64 inject=$EC"
  else
    "$T/jcc_inject" "$PID" "$SO" >> "$LOG" 2>&1
    EC=$?
    log "tmp inject=$EC"
  fi
fi

sleep 2
# 校验：maps 里是否真有 libJCC；log 是否写出 BOOT
if [ -n "$PID" ] && [ -r /proc/$PID/maps ]; then
  if grep -q 'libJCC\.so' /proc/$PID/maps 2>/dev/null; then
    tip "maps 已有 libJCC.so"
  else
    tip "警告: maps 无 libJCC — handle 可能是假成功"
    log "maps missing libJCC"
  fi
fi
SO_SZ=$(wc -c < "$SO" 2>/dev/null | tr -d ' ')
tip "内核文件 size=$SO_SZ src=$SRC"
if [ -n "$SO_SZ" ] && [ "$SO_SZ" -gt 3000000 ]; then
  tip "警告: SO 过大(>$SO_SZ) 未strip易闪退，请重装 strip 后的 HOT 包"
fi

sleep 2
if [ $EC -eq 0 ]; then
  tip "注入成功 src=$SRC"
  echo "[+] OK ($SRC)"
  log "ok src=$SRC"
  # 等构造线程写 BOOT
  sleep 1
  if grep -q 'BOOT' "$LOG" 2>/dev/null; then
    tip "已见 BOOT 日志 — 内核在跑"
  else
    tip "未见 BOOT：若大厅闪退=内核构造崩溃；把完整 log 发回"
    log "no BOOT line after inject"
  fi
else
  tip "注入失败 code=$EC src=$SRC"
  echo "[-] FAIL ($SRC)"
  log "fail=$EC src=$SRC"
fi
# 注入结束顺带归档/上传日志
try_log_push
exit $EC
__END__
