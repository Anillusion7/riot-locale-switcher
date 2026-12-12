<#
.SYNOPSIS
    切换并锁定英雄联盟 (LOL) 与云顶之弈独立客户端 (TFT) 的语言设置。

.DESCRIPTION
    通过修改 C:\ProgramData\Riot Games\Metadata\<product>\<product>.product_settings.yaml
    中的 locale_data.available_locales 与 settings.locale，并配合只读属性及 NTFS
    拒绝写入权限 (WD,AD,WEA,WA)，防止 Riot Client 启动时将语言重置回默认地区语言。
#>
[CmdletBinding()]
param(
    [ValidateSet('Set', 'Unlock', 'Status')]
    [string]$Action = 'Set',

    [string[]]$Products = @('lol', 'tft'),

    [string]$Locale = 'zh_CN',

    [switch]$NoLock,

    [switch]$CloseRiotClient,

    [switch]$Interactive,

    [string]$MetadataRoot = (Join-Path $env:ProgramData 'Riot Games\Metadata')
)

$ErrorActionPreference = 'Stop'

$script:ProductMap = [ordered]@{
    'lol'     = 'league_of_legends.live'
    'tft'     = 'teamfighttactics.live'
    'lol-pbe' = 'league_of_legends.pbe'
    'tft-pbe' = 'teamfighttactics.pbe'
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-RequiresAdmin {
    param([string]$RootPath)

    $fullRoot = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\')
    $fullProgramData = [System.IO.Path]::GetFullPath($env:ProgramData).TrimEnd('\')
    return $fullRoot.StartsWith($fullProgramData, [StringComparison]::OrdinalIgnoreCase)
}

function Assert-ValidLocale {
    param([string]$Value)

    if ($Value -notmatch '^[a-z]{2}_[A-Z]{2}$') {
        throw "语言代码格式无效: '$Value'。请使用类似 zh_CN、zh_MY、zh_TW、en_US 的格式。"
    }
}

function Resolve-ProductList {
    param([string[]]$InputProducts)

    $resolved = New-Object System.Collections.Generic.List[string]
    foreach ($rawItem in $InputProducts) {
        if ([string]::IsNullOrWhiteSpace($rawItem)) { continue }
        $tokens = $rawItem -split '[,\s]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        foreach ($token in $tokens) {
            $key = $token.Trim().ToLowerInvariant()
            if ($key -eq 'all') {
                foreach ($allKey in $script:ProductMap.Keys) {
                    if (-not $resolved.Contains($allKey)) {
                        [void]$resolved.Add($allKey)
                    }
                }
            }
            elseif ($script:ProductMap.Contains($key)) {
                if (-not $resolved.Contains($key)) {
                    [void]$resolved.Add($key)
                }
            }
            else {
                throw "未知的产品标识: '$token'。支持的值: lol, tft, lol-pbe, tft-pbe, all"
            }
        }
    }

    if ($resolved.Count -eq 0) {
        throw '未指定任何有效的产品。'
    }
    return $resolved.ToArray()
}

function Get-ProductSettingsPath {
    param(
        [string]$RootPath,
        [string]$ProductId
    )

    return Join-Path (Join-Path $RootPath $ProductId) ($ProductId + '.product_settings.yaml')
}

function Stop-RiotProcesses {
    $names = @(
        'RiotClientServices',
        'RiotClientUx',
        'RiotClientCrashHandler',
        'LeagueClient',
        'LeagueClientUx',
        'TFTClient'
    )
    $stoppedAny = $false
    foreach ($name in $names) {
        $procs = Get-Process -Name $name -ErrorAction SilentlyContinue
        if ($procs) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            $stoppedAny = $true
        }
    }
    if ($stoppedAny) {
        Start-Sleep -Seconds 2
        Write-Host '[INFO] 已关闭运行中的 Riot Client / 游戏客户端进程。' -ForegroundColor Cyan
    }
}

function Unlock-ProductSettings {
    param([string]$FilePath)

    # 必须先移除拒绝写入 ACE（包括可能误加的 Synchronize），再取消 ReadOnly
    $acl = Get-Acl -LiteralPath $FilePath
    $denyRules = @($acl.Access | Where-Object {
        $_.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny -and -not $_.IsInherited
    })
    if ($denyRules.Count -gt 0) {
        foreach ($rule in $denyRules) {
            [void]$acl.RemoveAccessRuleSpecific($rule)
        }
        Set-Acl -LiteralPath $FilePath -AclObject $acl
    }

    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $null = & icacls $FilePath /remove:d "*S-1-5-18" "*S-1-5-32-544" "*S-1-5-32-545" "*$currentSid" 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "icacls 解除拒绝权限失败 (退出码 $LASTEXITCODE): $FilePath"
    }

    $item = Get-Item -LiteralPath $FilePath
    if ($item.IsReadOnly) {
        $item.IsReadOnly = $false
    }
}

function Lock-ProductSettings {
    param([string]$FilePath)

    $item = Get-Item -LiteralPath $FilePath
    $item.IsReadOnly = $true

    # 仅拒绝写入权限 (WD,AD,WEA,WA)，避免使用 :W 导致附加 Synchronize 拒绝位从而阻断读取
    $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $icaclsOutput = & icacls $FilePath `
        /deny "*S-1-5-18:(WD,AD,WEA,WA)" `
        /deny "*S-1-5-32-544:(WD,AD,WEA,WA)" `
        /deny "*S-1-5-32-545:(WD,AD,WEA,WA)" `
        /deny "*${currentSid}:(WD,AD,WEA,WA)" 2>&1

    if ($LASTEXITCODE -ne 0) {
        throw "icacls 锁定失败 (退出码 $LASTEXITCODE): $($icaclsOutput -join '; ')"
    }
}

function Update-ProductSettingsYaml {
    param(
        [string]$FilePath,
        [string]$TargetLocale
    )

    $rawText = [System.IO.File]::ReadAllText($FilePath)
    $newline = if ($rawText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $hasTrailingNewline = $rawText.EndsWith("`n")

    $splitLines = $rawText -split "\r?\n"
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $splitLines) {
        [void]$lines.Add($line)
    }
    if ($hasTrailingNewline -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
        $lines.RemoveAt($lines.Count - 1)
    }

    # 1. 确保 available_locales 中包含目标语言
    $availIndex = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*available_locales:\s*(\[\s*\])?\s*$') {
            $availIndex = $i
            break
        }
    }
    if ($availIndex -lt 0) {
        throw "未在文件中找到 available_locales 节点: $FilePath"
    }

    $hasTargetLocale = $false
    $lastItemIndex = $availIndex
    $itemIndent = '    '
    for ($i = $availIndex + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^(\s*)-\s*"([^"]+)"\s*$') {
            $itemIndent = $matches[1]
            $lastItemIndex = $i
            if ($matches[2] -eq $TargetLocale) {
                $hasTargetLocale = $true
            }
        }
        elseif ($lines[$i] -match '^\s*$') {
            continue
        }
        else {
            break
        }
    }

    if (-not $hasTargetLocale) {
        if ($lines[$availIndex] -match '^(\s*)available_locales:\s*\[\s*\]\s*$') {
            $lines[$availIndex] = "$($matches[1])available_locales:"
        }
        $lines.Insert($lastItemIndex + 1, "${itemIndent}- `"$TargetLocale`"")
    }

    # 2. 更新 settings.locale
    $settingsIndex = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^settings:\s*$') {
            $settingsIndex = $i
            break
        }
    }
    if ($settingsIndex -lt 0) {
        throw "未在文件中找到 settings 节点: $FilePath"
    }

    $localeUpdated = $false
    $settingsEndIndex = $settingsIndex
    $settingsIndent = '    '
    for ($i = $settingsIndex + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\S') {
            break
        }
        if ($lines[$i] -match '^(\s+)\S') {
            $settingsIndent = $matches[1]
            $settingsEndIndex = $i
        }
        if ($lines[$i] -match '^(\s+)locale:\s*"[^"]*"\s*$') {
            $lines[$i] = "$($matches[1])locale: `"$TargetLocale`""
            $localeUpdated = $true
            break
        }
    }

    if (-not $localeUpdated) {
        $lines.Insert($settingsEndIndex + 1, "${settingsIndent}locale: `"$TargetLocale`"")
    }

    $outputText = [string]::Join($newline, $lines)
    if ($hasTrailingNewline) {
        $outputText += $newline
    }

    # Riot YAML 配置文件使用无 BOM 的 UTF-8
    [System.IO.File]::WriteAllText($FilePath, $outputText, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-ProductStatusInfo {
    param(
        [string]$ProductKey,
        [string]$ProductId,
        [string]$FilePath,
        [string]$CheckLocale
    )

    $content = [System.IO.File]::ReadAllText($FilePath)
    $currentLocale = '(未找到)'
    if ($content -match '(?ms)^settings:\s*\r?\n(?:[ \t]+.*\r?\n)*?[ \t]+locale:\s*"([^"]+)"') {
        $currentLocale = $matches[1]
    }

    $hasLocaleInList = [regex]::IsMatch($content, "(?m)^[ \t]*-[ \t]*`"$([regex]::Escape($CheckLocale))`"\s*$")
    $item = Get-Item -LiteralPath $FilePath
    $acl = Get-Acl -LiteralPath $FilePath
    $denyRules = @($acl.Access | Where-Object {
        $_.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny -and -not $_.IsInherited
    })

    return [PSCustomObject]@{
        Product      = $ProductKey
        ProductId    = $ProductId
        Locale       = $currentLocale
        HasTargetLoc = $hasLocaleInList
        ReadOnly     = $item.IsReadOnly
        DenyWrite    = ($denyRules.Count -gt 0)
        Path         = $FilePath
    }
}

function Invoke-RiotLocaleAction {
    param(
        [string]$TargetAction,
        [string[]]$TargetProducts,
        [string]$TargetLocale,
        [bool]$SkipLock,
        [bool]$ShouldCloseRiot,
        [string]$RootPath
    )

    $resolvedProducts = Resolve-ProductList -InputProducts $TargetProducts
    if ($TargetAction -eq 'Set') {
        Assert-ValidLocale -Value $TargetLocale
    }

    if ($TargetAction -in @('Set', 'Unlock') -and (Test-RequiresAdmin -RootPath $RootPath) -and -not (Test-IsAdministrator)) {
        Write-Host '[ERROR] 修改 ProgramData 下的 Riot 配置文件及其 NTFS 权限需要管理员权限。' -ForegroundColor Red
        Write-Host '        请右键以管理员身份运行 PowerShell，或直接双击 run.bat。' -ForegroundColor Yellow
        return 1
    }

    if ($TargetAction -in @('Set', 'Unlock') -and $ShouldCloseRiot) {
        Stop-RiotProcesses
    }

    $changedAny = $false
    foreach ($key in $resolvedProducts) {
        $productId = $script:ProductMap[$key]
        $filePath = Get-ProductSettingsPath -RootPath $RootPath -ProductId $productId

        if (-not (Test-Path -LiteralPath $filePath)) {
            Write-Host "[SKIP] $key ($productId): 未找到配置文件 ($filePath)" -ForegroundColor DarkYellow
            continue
        }

        switch ($TargetAction) {
            'Status' {
                $info = Read-ProductStatusInfo -ProductKey $key -ProductId $productId -FilePath $filePath -CheckLocale $TargetLocale
                Write-Host ("[{0}] ({1})  locale={2}  ReadOnly={3}  DenyWrite={4}  包含'{5}'={6}" -f `
                    $info.Product.ToUpperInvariant(), $info.ProductId, $info.Locale, $info.ReadOnly, $info.DenyWrite, $TargetLocale, $info.HasTargetLoc)
            }
            'Unlock' {
                Unlock-ProductSettings -FilePath $filePath
                Write-Host "[OK] 已解锁 $key ($productId): 移除拒绝写入权限并取消只读。" -ForegroundColor Green
            }
            'Set' {
                Unlock-ProductSettings -FilePath $filePath
                Update-ProductSettingsYaml -FilePath $filePath -TargetLocale $TargetLocale
                if (-not $SkipLock) {
                    Lock-ProductSettings -FilePath $filePath
                    Write-Host "[OK] 已设置 $key ($productId) 为 `"$TargetLocale`" 并锁定 (只读 + Deny Write)。" -ForegroundColor Green
                }
                else {
                    Write-Host "[OK] 已设置 $key ($productId) 为 `"$TargetLocale`" (未锁定)。" -ForegroundColor Green
                }
                $changedAny = $true
            }
        }
    }

    if ($TargetAction -eq 'Set' -and $changedAny -and -not $ShouldCloseRiot) {
        $rcRunning = Get-Process -Name 'RiotClientServices' -ErrorAction SilentlyContinue
        if ($rcRunning) {
            Write-Host ''
            Write-Host '[提示] 检测到 Riot Client 正在运行，请先彻底退出（包括右下角托盘图标）后再重新打开，新语言才会生效。' -ForegroundColor Yellow
        }
        else {
            Write-Host ''
            Write-Host '[提示] 如果后台仍有 Riot 托盘图标运行，请彻底退出后重新启动 Riot Client 以拉取/应用语言包。' -ForegroundColor Cyan
        }
    }

    return 0
}

function Start-InteractiveMenu {
    while ($true) {
        Write-Host ''
        Write-Host '============================================' -ForegroundColor Cyan
        Write-Host '  Riot 客户端语言切换工具 (LOL / 独立版 TFT)' -ForegroundColor Cyan
        Write-Host '============================================' -ForegroundColor Cyan
        Write-Host '  1. 将 LOL + TFT 设为简体中文 (zh_CN) 并锁定 [推荐]'
        Write-Host '  2. 将 LOL + TFT 设为简体中文 (zh_MY) 且不锁定'
        Write-Host '  3. 自定义选择产品与语言代码'
        Write-Host '  4. 解锁 LOL + TFT 配置文件 (恢复默认可写)'
        Write-Host '  5. 查看当前配置与锁定状态'
        Write-Host '  0. 退出'
        Write-Host ''

        $choice = Read-Host '请输入选项编号'
        try {
            switch ($choice.Trim()) {
                '1' {
                    $null = Invoke-RiotLocaleAction -TargetAction 'Set' -TargetProducts @('lol', 'tft') -TargetLocale 'zh_CN' -SkipLock $false -ShouldCloseRiot ([bool]$CloseRiotClient) -RootPath $MetadataRoot
                }
                '2' {
                    $null = Invoke-RiotLocaleAction -TargetAction 'Set' -TargetProducts @('lol', 'tft') -TargetLocale 'zh_MY' -SkipLock $true -ShouldCloseRiot ([bool]$CloseRiotClient) -RootPath $MetadataRoot
                }
                '3' {
                    $prodInput = Read-Host '输入产品 (lol, tft, lol-pbe, tft-pbe, all；多个用逗号分隔，默认 lol,tft)'
                    if ([string]::IsNullOrWhiteSpace($prodInput)) { $prodInput = 'lol,tft' }
                    $locInput = Read-Host '输入语言代码 (如 zh_CN, zh_MY, zh_TW, en_US，默认 zh_CN)'
                    if ([string]::IsNullOrWhiteSpace($locInput)) { $locInput = 'zh_CN' }
                    $lockInput = Read-Host '修改后是否锁定防止被重置？(Y/n，默认 Y)'
                    $skipLock = ($lockInput.Trim().ToLowerInvariant() -eq 'n')
                    $null = Invoke-RiotLocaleAction -TargetAction 'Set' -TargetProducts @($prodInput) -TargetLocale $locInput.Trim() -SkipLock $skipLock -ShouldCloseRiot ([bool]$CloseRiotClient) -RootPath $MetadataRoot
                }
                '4' {
                    $null = Invoke-RiotLocaleAction -TargetAction 'Unlock' -TargetProducts @('lol', 'tft') -TargetLocale $Locale -SkipLock $false -ShouldCloseRiot $false -RootPath $MetadataRoot
                }
                '5' {
                    $null = Invoke-RiotLocaleAction -TargetAction 'Status' -TargetProducts @('all') -TargetLocale $Locale -SkipLock $false -ShouldCloseRiot $false -RootPath $MetadataRoot
                }
                '0' {
                    return
                }
                default {
                    Write-Host '[WARN] 无效选项，请重新输入。' -ForegroundColor Yellow
                }
            }
        }
        catch {
            Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

if ($Interactive) {
    Start-InteractiveMenu
    exit 0
}

try {
    $exitCode = Invoke-RiotLocaleAction `
        -TargetAction $Action `
        -TargetProducts $Products `
        -TargetLocale $Locale `
        -SkipLock ([bool]$NoLock) `
        -ShouldCloseRiot ([bool]$CloseRiotClient) `
        -RootPath $MetadataRoot
    exit $exitCode
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
