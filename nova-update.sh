#!/bin/bash
# Nova 星语输入法 macOS 更新脚本。
#
# Nova 本身不联网。这个脚本由你自己（或你的 agent）运行，用来检查、下载、安装新版本。
# 它只访问 GitHub：
#   https://api.github.com/repos/nova-ime/nova-macos/releases/latest   读最新版本号和下载地址
#   https://api.github.com/repos/nova-ime/nova-macos/releases          （只在 --beta 时）读最近的版本列表
#   https://github.com/nova-ime/nova-macos/releases/download/...       下载安装包和 SHA256SUMS
#   （GitHub 会把下载跳转到 release-assets.githubusercontent.com 或 objects.githubusercontent.com）
# 不发送任何统计信息，不读你的词库和设置。
#
# 用法：
#   nova-update.sh [check]        只检查。已是最新退出码 0，有新版本退出码 10，出错退出码 1
#   nova-update.sh download       有新版本就下载到 ~/Downloads，并校验 SHA-256、签名和公证
#   nova-update.sh install        download 之后打开安装包；以 root 运行时直接用 installer 安装
#   加 --json：在标准输出打印一行 JSON，方便 agent 读
#   加 --force：已是最新也照样下载、安装（用于重装）
#   加 --beta：也考虑测试版（GitHub 上标成 prerelease 的版本），在全部版本里取版本号最高的那个。
#              不加时只看正式版，行为和以前一样
set -euo pipefail

REPO="nova-ime/nova-macos"
APP="/Library/Input Methods/NovaSquirrel.app"
TEAM_ID="26H6NRHWR6"   # Nova 安装包的 Developer ID Installer 证书所属团队
DEST="${NOVA_UPDATE_DIR:-$HOME/Downloads}"

cmd="check"; json=0; force=0; beta=0
for a in "$@"; do
  case "$a" in
    check|download|install) cmd="$a" ;;
    --json) json=1 ;;
    --force) force=1 ;;
    --beta) beta=1 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "未知参数：$a" >&2; exit 1 ;;
  esac
done

say() { [ "$json" = 1 ] || echo "$@"; }
fail() {
  if [ "$json" = 1 ]; then printf '{"status":"error","message":"%s"}\n' "${1//\"/\\\"}"; else echo "错误：$1" >&2; fi
  exit 1
}
emit() {  # emit 状态 [文件]
  [ "$json" = 1 ] || return 0
  printf '{"status":"%s","installed":"%s","latest":"%s","url":"%s","file":"%s"}\n' \
    "$1" "$installed" "$latest" "$page" "${2:-}"
}

# 版本号：数字.数字… 后面可以跟 -alpha.N、-beta.N、-rc.N（测试版）。
VER_RE='^[0-9]+(\.[0-9]+)*(-(alpha|beta|rc)(\.?[0-9]+)?)?$'
# newer a b 为真表示 a 比 b 新。先逐段比数字（少的段当 0）；数字一样时
# alpha < beta < rc < 正式版，再比后面的序号：1.0.6.3-beta.2 < 1.1.0-rc.1 < 1.1.0 < 1.1.0.1。
# 和 Nova 里的 NovaPluginCheck.compareVersions、nova-update.ps1 一样。
newer() {
  local a=${1#v} b=${2#v} pa="" pb="" ra=3 rb=3 na=0 nb=0
  case "$a" in *-*) pa=${a#*-}; a=${a%%-*} ;; esac
  case "$b" in *-*) pb=${b#*-}; b=${b%%-*} ;; esac
  local IFS=.; local -a x=($a) y=($b); local i
  for ((i = 0; i < ${#x[@]} || i < ${#y[@]}; i++)); do
    local p=${x[i]:-0} q=${y[i]:-0}
    ((10#$p > 10#$q)) && return 0
    ((10#$p < 10#$q)) && return 1
  done
  stage() { case "$1" in alpha*) echo 0 ;; beta*) echo 1 ;; rc*) echo 2 ;; *) echo 3 ;; esac; }
  num() { local d=${1//[!0-9]/}; echo $((10#${d:-0})); }
  [ -n "$pa" ] && { ra=$(stage "$pa"); na=$(num "$pa"); }
  [ -n "$pb" ] && { rb=$(stage "$pb"); nb=$(num "$pb"); }
  ((ra > rb)) && return 0
  ((ra < rb)) && return 1
  ((na > nb))
}

installed=""
if [ -f "$APP/Contents/Info.plist" ]; then
  installed=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist" 2>/dev/null || true)
  # 测试版：CFBundleVersion 只放数字部分（1.1.0），后缀在 NovaPrerelease（beta.2）
  pre=$(/usr/libexec/PlistBuddy -c "Print NovaPrerelease" "$APP/Contents/Info.plist" 2>/dev/null || true)
  [ -n "$installed" ] && [ -n "$pre" ] && installed="$installed-$pre"
fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
if [ "$beta" = 1 ]; then
  # 在最近的版本里取号码最高的（按 newer 的规则）：1.1.0-beta.3 之后出了 1.1.0 就拿 1.1.0。
  curl -fsSL --proto '=https' -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$REPO/releases?per_page=30" -o "$tmp/releases.json" || fail "读不到 GitHub 上的版本列表"
  best=""; best_i=""
  # plutil 取不到顶层数组的长度，逐个往后读，读不到 tag_name 就是到头了
  for ((i = 0; i < 100; i++)); do
    t=$(plutil -extract "$i.tag_name" raw -o - "$tmp/releases.json" 2>/dev/null) || break
    t=${t#v}
    [ "$(plutil -extract "$i.draft" raw -o - "$tmp/releases.json" 2>/dev/null)" = true ] && continue
    [[ "$t" =~ $VER_RE ]] || continue
    if [ -z "$best" ] || newer "$t" "$best"; then best=$t; best_i=$i; fi
  done
  [ -n "$best_i" ] || fail "GitHub 上没有可用的版本"
  plutil -extract "$best_i" json -o "$tmp/release.json" "$tmp/releases.json" || fail "读不到版本 $best 的信息"
else
  curl -fsSL --proto '=https' -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$REPO/releases/latest" -o "$tmp/release.json" || fail "读不到 GitHub 上的最新版本"
fi

get() { plutil -extract "$1" raw -o - "$tmp/release.json" 2>/dev/null || true; }
tag=$(get tag_name); latest=${tag#v}; page=$(get html_url)
[ -n "$latest" ] || fail "GitHub 返回的数据里没有版本号"
[[ "$latest" =~ $VER_RE ]] || fail "看不懂的版本号：$latest"
[[ -z "$installed" || "$installed" =~ $VER_RE ]] || installed=""
channel=正式版; [ "$(get prerelease)" = true ] && channel=测试版

pkg_name=""; pkg_url=""; sums_url=""
n=$(plutil -extract assets raw -o - "$tmp/release.json" 2>/dev/null || echo 0)
for ((i = 0; i < n; i++)); do
  name=$(get "assets.$i.name"); url=$(get "assets.$i.browser_download_url")
  case "$name" in
    Nova-*.pkg) pkg_name=$name; pkg_url=$url ;;
    SHA256SUMS) sums_url=$url ;;
  esac
done

if [ -z "$installed" ]; then say "本机没有安装 Nova。最新版本：$latest"
else say "已安装：$installed  最新：$latest（$channel）"; fi

if [ -n "$installed" ] && ! newer "$latest" "$installed" && [ "$force" = 0 ]; then
  say "已是最新版本。"; emit up-to-date; exit 0
fi
if [ "$cmd" = check ]; then
  say "有新版本：$page"; emit update-available; exit 10
fi

# ---- 下载并校验 ----
[ -n "$pkg_name" ] || fail "这个版本没有 .pkg 安装包"
case "$pkg_url" in https://github.com/$REPO/releases/download/*) ;; *) fail "下载地址不是 ${REPO} 的 Release：$pkg_url" ;; esac

mkdir -p "$DEST"
out="$DEST/$pkg_name"
say "下载 $pkg_name ..."
progress=--progress-bar; [ "$json" = 1 ] && progress=-s
curl -fL --proto '=https' "$progress" "$pkg_url" -o "$tmp/$pkg_name" || fail "下载失败"

# SHA-256：优先用 Release 里的 SHA256SUMS 文件；没有的话，从 Release 说明里找这个文件的校验值。
want=""
if [ -n "$sums_url" ]; then
  curl -fsSL --proto '=https' "$sums_url" -o "$tmp/SHA256SUMS" || fail "下载 SHA256SUMS 失败"
  want=$(awk -v f="$pkg_name" '$2 == f || $2 == "*"f {print $1}' "$tmp/SHA256SUMS")
else
  want=$(get body | grep -Eo '[0-9a-f]{64}' | sort -u)
  [ "$(printf '%s\n' "$want" | grep -c .)" = 1 ] || want=""
fi
[ -n "$want" ] || fail "找不到 ${pkg_name} 的 SHA-256"
got=$(shasum -a 256 "$tmp/$pkg_name" | awk '{print $1}')
[ "$got" = "$want" ] || fail "SHA-256 不符：应为 ${want}，实际 ${got}"
say "SHA-256 一致。"

# 签名：必须是 Nova 的 Developer ID Installer 证书签的，并且通过 Apple 公证。
sig=$(pkgutil --check-signature "$tmp/$pkg_name" 2>&1) || fail "安装包没有有效签名"
printf '%s' "$sig" | grep -q "($TEAM_ID)" || fail "签名不是 Nova 的开发者证书（团队 ${TEAM_ID}）"
spctl -a -vv -t install "$tmp/$pkg_name" >/dev/null 2>&1 || fail "安装包没有通过 Gatekeeper / 公证检查"
say "签名和公证检查通过（团队 ${TEAM_ID}）。"

mv -f "$tmp/$pkg_name" "$out"
say "已保存：$out"

if [ "$cmd" = download ]; then emit downloaded "$out"; exit 0; fi

# ---- 安装 ----
if [ "$(id -u)" = 0 ]; then
  say "以 root 安装 ..."
  installer -pkg "$out" -target / || fail "installer 安装失败"
  say "安装完成。注销并重新登录后生效。"
  emit installed "$out"
else
  open "$out"
  say "已打开安装包，请在安装器里点完安装。结束时会要求注销，注销并重新登录后生效。"
  emit installer-opened "$out"
fi
