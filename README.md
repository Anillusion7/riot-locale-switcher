# Riot Locale Switcher (LOL & 独立版 TFT)

用于在国际服（如 OC1 / SG2 / NA1 等）自动将 **英雄联盟 (League of Legends)** 与 **独立版云顶之弈 (Teamfight Tactics)** 客户端切换为简体中文（`zh_CN`）或其他语言，并锁定配置文件防止 Riot Client 启动时自动重置。

## 原理说明

脚本会修改以下路径下对应产品的配置文件：

- LOL：`C:\ProgramData\Riot Games\Metadata\league_of_legends.live\league_of_legends.live.product_settings.yaml`
- TFT：`C:\ProgramData\Riot Games\Metadata\teamfighttactics.live\teamfighttactics.live.product_settings.yaml`

执行步骤：
1. 若存在锁定，先移除文件上的 NTFS 拒绝写入权限并取消只读属性。
2. 在 `locale_data.available_locales` 中补充目标语言代码（如 `"zh_CN"`），并将 `settings.locale` 设为目标语言（以无 BOM UTF-8 写回）。
3. 重新设置文件为 **只读（ReadOnly）**，并添加仅针对写入的 NTFS 拒绝规则 `(WD,AD,WEA,WA)`（不附加 `Synchronize`，确保客户端可正常读取但无法覆写）。

## 快速使用

### 方式一：双击运行（推荐）
直接双击 [`run.bat`](run.bat)，会自动请求管理员权限并打开交互式菜单：
- `1`：将 LOL + TFT 设为 `zh_CN` 并锁定（推荐）
- `2`：将 LOL + TFT 设为 `zh_MY` 且不锁定
- `3`：自定义产品与语言代码
- `4`：解锁 LOL + TFT 配置文件
- `5`：查看当前语言与锁定状态

### 方式二：PowerShell 命令行
以**管理员身份**打开 PowerShell 后执行：

```powershell
# 查看当前状态（无需管理员权限）
.\Set-RiotLocale.ps1 -Action Status

# 将 LOL 和 TFT 切换为简体中文 (zh_CN) 并锁定
.\Set-RiotLocale.ps1 -Action Set -Products lol,tft -Locale zh_CN

# 切换的同时自动关闭正在运行的 Riot Client / 游戏客户端
.\Set-RiotLocale.ps1 -Action Set -Products lol,tft -Locale zh_CN -CloseRiotClient

# 仅切换为 zh_MY 且不锁定（适用于客户端原本列表已支持的语言）
.\Set-RiotLocale.ps1 -Action Set -Products tft -Locale zh_MY -NoLock

# 解锁配置文件，恢复 Riot Client 默认写入能力
.\Set-RiotLocale.ps1 -Action Unlock -Products lol,tft
```

## 参数说明

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `-Action` | `Set` | `Set`（设置语言）、`Unlock`（解锁配置）、`Status`（查看状态） |
| `-Products` | `lol, tft` | 支持 `lol`、`tft`、`lol-pbe`、`tft-pbe`、`all` |
| `-Locale` | `zh_CN` | 目标语言代码（例如 `zh_CN`、`zh_MY`、`zh_TW`、`en_US`） |
| `-NoLock` | `false` | 使用 `-Action Set` 时不重新锁定文件 |
| `-CloseRiotClient` | `false` | 执行前关闭运行中的 Riot Client 与游戏进程 |
| `-Interactive` | `false` | 启动交互式菜单 |

## 注意事项

- **修改后请彻底重启 Riot Client**：如果托盘区（桌面右下角）仍有 Riot 图标在后台运行，必须右键完全退出后再重新打开，客户端才会重新读取语言配置并下载/应用对应资源包。
- **TFT 备选方案**：`teamfighttactics.live` 官方默认列表中已包含 `zh_MY`（简体中文）。如果个别大区/版本在 `zh_CN` 下出现无法拉取语言包的问题，可改用 `zh_MY`。
- **恢复默认**：执行 `.\Set-RiotLocale.ps1 -Action Unlock`（或选菜单项 `4`）即可解除只读与权限锁定。
