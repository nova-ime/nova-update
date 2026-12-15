# nova-update

Nova 星语输入法的更新脚本。

Nova 本身不联网，不检查更新，也不会自己下载任何东西。想及时用上新版本的话，可以自己运行这里的脚本，或者交给你的 agent 定时运行。

脚本是公开的，每个只有一个文件，一百多行，建议运行前先读一遍。

| 平台 | 脚本 | 需要 |
|---|---|---|
| macOS | `nova-update.sh` | 系统自带的 bash、curl |
| Windows | `nova-update.ps1` | 系统自带的 PowerShell 5.1，或者 PowerShell 7 |

## 它做什么，不做什么

- 只访问 GitHub 上 Nova 的 Release：
  - `api.github.com/repos/nova-ime/<仓库>/releases/latest`：读最新版本号和下载地址
  - `github.com/nova-ime/<仓库>/releases/download/…`：下载安装包和 `SHA256SUMS`
  - 下载时 GitHub 会跳转到 `release-assets.githubusercontent.com` 或 `objects.githubusercontent.com`，这是 GitHub 存放 Release 文件的地址
- 不发送任何统计信息，不读你的词库和设置。
- 默认只检查。下载和安装要你明确加上 `download`、`install`。
- 不会自己定时运行。要定时，用下面的办法设置。

## 用法

macOS：

```sh
curl -fsSLO https://raw.githubusercontent.com/nova-ime/nova-update/main/nova-update.sh
less nova-update.sh               # 先读一遍
bash nova-update.sh               # 检查
bash nova-update.sh download      # 下载并校验
bash nova-update.sh install       # 下载、校验，然后打开安装包
```

Windows（PowerShell）：

```powershell
Invoke-WebRequest https://raw.githubusercontent.com/nova-ime/nova-update/main/nova-update.ps1 -OutFile nova-update.ps1
notepad nova-update.ps1           # 先读一遍
powershell -ExecutionPolicy Bypass -File nova-update.ps1             # 检查
powershell -ExecutionPolicy Bypass -File nova-update.ps1 download    # 下载并校验
powershell -ExecutionPolicy Bypass -File nova-update.ps1 install     # 下载、校验，然后运行安装程序
```

两个脚本的选项相同：

| 选项 | 作用 |
|---|---|
| `--json`（Windows：`-Json`） | 在标准输出打印一行 JSON，方便程序或 agent 读 |
| `--force`（`-Force`） | 已经是最新版本也照样下载、安装，用于重装 |
| `--beta`（`-Beta`） | 也接收测试版（版本号形如 `1.0.6.3-beta.2`，GitHub 上标为 prerelease）。加了以后在最近的版本里选最新的一个，正式版也算：`1.0.6.3-beta.2` 早于 `1.0.6.3`。不加就只看正式版 |
| `-Silent`（只有 Windows） | 静默安装，沿用上次选的输入方式 |

退出码：

| 退出码 | 含义 |
|---|---|
| 0 | 已是最新；或者下载、安装完成 |
| 10 | 有新版本（只在 `check` 时出现） |
| 1 | 出错 |

JSON 的格式：

```json
{"status":"update-available","installed":"1.0.5.4","latest":"1.0.5.5","url":"https://github.com/…","file":""}
```

`status` 的取值：`up-to-date`、`update-available`、`downloaded`、`installer-opened`、`installed`、`error`。

`download` 默认存到「下载」文件夹。要换地方，设环境变量 `NOVA_UPDATE_DIR`。

下载很慢时，脚本会走系统代理：macOS 用 curl，认 `https_proxy` 环境变量；Windows 认「设置 → 网络 → 代理」。

## 安全检查

| | macOS | Windows |
|---|---|---|
| 下载地址必须是 nova-ime 的 Release | ✓ | ✓ |
| SHA-256 和 Release 里的 `SHA256SUMS` 一致 | ✓ | ✓ |
| 安装包由 Nova 的 Developer ID 证书签名（团队 `26H6NRHWR6`） | ✓ | — |
| 通过 Apple 公证（Gatekeeper） | ✓ | — |

Windows 安装包没有代码签名，原因是证书要钱，而 Nova 是免费的。所以在 Windows 上，脚本能发现下载损坏或被中途篡改。但如果 GitHub 上的 Release 本身被换掉，脚本发现不了。

## 让 agent 定时检查

把下面这段话交给你的 agent（Claude Code、Codex 等），按需要改一改：

> 每天检查一次 Nova 星语输入法有没有新版本。用 https://github.com/nova-ime/nova-update 里我这个平台的脚本，先读一遍脚本，确认它只访问 GitHub。运行 `check --json`：
> - 退出码 10 时，告诉我新版本号和 Release 链接，问我要不要装。我同意后再运行 `install`。
> - 退出码 1 时，把错误告诉我。
>
> 不要在我没同意的情况下安装。

## 自己设定时任务

macOS 可以用 launchd，每天 10 点检查一次，有新版本时弹一条通知：

```sh
mkdir -p ~/bin && cp nova-update.sh ~/bin/
cat > ~/Library/LaunchAgents/im.nova.update-check.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>im.nova.update-check</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>-c</string>
    <string>"\$HOME/bin/nova-update.sh" >/dev/null; [ \$? = 10 ] &amp;&amp; osascript -e 'display notification "有新版本" with title "Nova 星语"'</string>
  </array>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>10</integer></dict>
</dict></plist>
EOF
launchctl load ~/Library/LaunchAgents/im.nova.update-check.plist
```

Windows 可以用计划任务，每天 10 点检查一次：

```powershell
Copy-Item nova-update.ps1 "$env:USERPROFILE\nova-update.ps1"
schtasks /Create /SC DAILY /ST 10:00 /TN "Nova update check" /TR "powershell -NoProfile -ExecutionPolicy Bypass -File `"$env:USERPROFILE\nova-update.ps1`""
```

计划任务只负责检查，结果看退出码。想要通知，可以让 agent 帮你在脚本外面再包一层。

## 交流群

QQ 群「星语输入法交流群1」，群号 **1130358110**。用法交流、方案和插件分享都可以在群里聊；bug 和功能建议请提到 issues，方便跟进。

<img src="https://raw.githubusercontent.com/nova-ime/.github/main/profile/qq-group.png" width="220" alt="星语输入法交流群1 二维码，群号 1130358110">

## 许可

MIT
