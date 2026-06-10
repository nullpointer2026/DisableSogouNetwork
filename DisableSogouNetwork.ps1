#Requires -Version 5.1
<#
.SYNOPSIS
    DisableSogouNetwork - 搜狗输入法联网行为彻底阻断工具（自动探测 + 实时监控完整版）

.DESCRIPTION
    自动扫描系统进程，定位所有搜狗输入法（拼音 SogouPY / 五笔 SogouWB / 任意 Sogou*）的
    安装目录，对目录下所有可执行文件创建出站+入站防火墙阻断规则。支持实时监控，搜狗更新后
    自动补建规则。仅在网络层阻断，绝不删除/修改文件，本地打字与词库切换永久可用。

.NOTES
    兼容 PowerShell 5.1 / 7。脚本可在任何目录下运行。
#>

[CmdletBinding(DefaultParameterSetName = 'GUI')]
param(
    [Parameter(ParameterSetName = 'Enable')]          [switch]$Enable,
    [Parameter(ParameterSetName = 'Disable')]         [switch]$Disable,
    [Parameter(ParameterSetName = 'Status')]          [switch]$Status,
    [Parameter(ParameterSetName = 'SetupAutoStart')]  [switch]$SetupAutoStart,
    [Parameter(ParameterSetName = 'RemoveAutoStart')] [switch]$RemoveAutoStart,
    [Parameter(ParameterSetName = 'Monitor')]         [switch]$Monitor,

    [Parameter(ParameterSetName = 'Enable')]
    [Parameter(ParameterSetName = 'SetupAutoStart')]
    [Parameter(ParameterSetName = 'Monitor')]
    [Parameter(ParameterSetName = 'GUI')]
    [switch]$DeepBlock,

    [Parameter(ParameterSetName = 'Monitor')]
    [int]$Interval = 10,

    [Parameter(ParameterSetName = 'Enable')]
    [Parameter(ParameterSetName = 'Disable')]
    [Parameter(ParameterSetName = 'Status')]
    [Parameter(ParameterSetName = 'SetupAutoStart')]
    [Parameter(ParameterSetName = 'Monitor')]
    [Parameter(ParameterSetName = 'GUI')]
    [string]$Path
)

# ========== 让脚本在任何目录下运行都正常 ==========
$Script:ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot }
    elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path }
    else { (Get-Location).Path }
try { Set-Location -Path $Script:ScriptRoot -ErrorAction SilentlyContinue } catch {}

#region ============================ 全局常量 ============================

$Script:AppName         = 'DisableSogouNetwork'
$Script:RulePrefix      = '[DisableSogouNetwork]'
$Script:TaskName        = 'DisableSogouNetwork-Auto'
$Script:MonitorTaskName = 'DisableSogouNetwork-Monitor'

$Script:ScriptPath = if ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path }
    else { Join-Path $Script:ScriptRoot 'DisableSogouNetwork.ps1' }

$Script:DataDir      = Join-Path $env:ProgramData $Script:AppName
$Script:LogFile      = Join-Path $Script:DataDir "$($Script:AppName).log"
$Script:StopFlagFile = Join-Path $Script:DataDir 'monitor.stop'

# 判定"是否属于搜狗"的关键字
$Script:SogouKeywords = @('Sogou', '搜狗')

# 已知搜狗安装/系统目录（拼音 + 五笔 + 系统 IME + 数据目录）
$Script:KnownPaths = @(
    'C:\Program Files (x86)\SogouInput',
    'C:\Program Files\SogouInput',
    'C:\Windows\SysWOW64\IME\SogouWB',
    'C:\Windows\System32\IME\SogouWB',
    'C:\Windows\SysWOW64\IME\SogouPY',
    'C:\Windows\System32\IME\SogouPY',
    "$env:ProgramData\Sogou",
    "$env:ProgramData\SogouInput",
    "$env:LOCALAPPDATA\Sogou",
    "$env:APPDATA\Sogou"
)

# 深度模式阻断的扩展名
$Script:DeepBlockExtensions = @('*.exe', '*.com', '*.scr', '*.cpl', '*.bat', '*.cmd')

# 搜狗相关服务名关键字
$Script:RelatedServiceKeywords = @('Sogou', 'PinyinUp', 'SogouUpdate')

$Script:GuiLogBox = $null

#endregion

#region ============================ 日志系统 ============================

function Write-Log {
    param([Parameter(Mandatory)][string]$Message,
          [ValidateSet('INFO','WARN','ERROR','SUCCESS')][string]$Level='INFO')
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts][$Level] $Message"
    $color = switch ($Level) { 'INFO'{'Gray'} 'WARN'{'Yellow'} 'ERROR'{'Red'} 'SUCCESS'{'Green'} }
    Write-Host $line -ForegroundColor $color
    try {
        if (-not (Test-Path $Script:DataDir)) { New-Item -ItemType Directory -Path $Script:DataDir -Force | Out-Null }
        Add-Content -Path $Script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {}
    if ($Script:GuiLogBox) {
        try {
            $Script:GuiLogBox.AppendText("$line`r`n")
            $Script:GuiLogBox.SelectionStart = $Script:GuiLogBox.Text.Length
            $Script:GuiLogBox.ScrollToCaret()
            [System.Windows.Forms.Application]::DoEvents()
        } catch {}
    }
}

#endregion

#region ============================ 管理员权限 ============================

function Test-Administrator {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object System.Security.Principal.WindowsPrincipal($id)).IsInRole(
        [System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-AsAdministrator {
    Write-Log "当前未以管理员身份运行，正在提权重启..." -Level WARN
    $psExe = (Get-Process -Id $PID).Path
    if (-not $psExe) { $psExe = if ($PSVersionTable.PSVersion.Major -ge 6) {'pwsh.exe'} else {'powershell.exe'} }
    $a = New-Object System.Collections.Generic.List[string]
    $a.Add('-NoProfile'); $a.Add('-ExecutionPolicy'); $a.Add('Bypass')
    $a.Add('-File'); $a.Add("`"$Script:ScriptPath`"")
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [switch]) { if ($kv.Value.IsPresent) { $a.Add("-$($kv.Key)") } }
        else { $a.Add("-$($kv.Key)"); $a.Add("`"$($kv.Value)`"") }
    }
    try { Start-Process -FilePath $psExe -ArgumentList $a -Verb RunAs -ErrorAction Stop }
    catch { Write-Log "提权失败：$($_.Exception.Message)" -Level ERROR; Read-Host "按回车退出" }
    exit
}

#endregion

#region ============================ 自动探测搜狗目录 ============================

function Test-IsSogouPath {
    param([string]$PathStr)
    if ([string]::IsNullOrWhiteSpace($PathStr)) { return $false }
    foreach ($kw in $Script:SogouKeywords) { if ($PathStr -like "*$kw*") { return $true } }
    return $false
}

function Get-SogouDirsFromProcesses {
    Write-Log "正在扫描所有进程，查找搜狗输入法相关进程..." -Level INFO
    $dirs = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        $path = $null
        try { $path = $p.Path } catch {}
        if (-not $path) { continue }
        if ((Test-IsSogouPath $path) -or (Test-IsSogouPath $p.ProcessName)) {
            $procDir = Split-Path $path -Parent
            Write-Log "发现搜狗进程：$($p.ProcessName) (PID $($p.Id)) -> $path" -Level SUCCESS
            $rootDir = $procDir; $cur = $procDir
            while ($cur -and (Test-IsSogouPath (Split-Path $cur -Leaf))) {
                $rootDir = $cur; $cur = Split-Path $cur -Parent
            }
            [void]$dirs.Add($rootDir)
        }
    }
    if ($dirs.Count -gt 0) { Write-Log "通过进程探测到 $($dirs.Count) 个搜狗目录。" -Level SUCCESS }
    else { Write-Log "未发现正在运行的搜狗进程（输入法可能未启动）。" -Level WARN }
    return @($dirs)
}

function Get-SogouDirsFromRegistry {
    $dirs = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    $regs = @('HKLM:\SOFTWARE\Sogou\SogouInput','HKLM:\SOFTWARE\WOW6432Node\Sogou\SogouInput',
              'HKLM:\SOFTWARE\Sogou','HKLM:\SOFTWARE\WOW6432Node\Sogou')
    foreach ($r in $regs) {
        if (Test-Path $r) {
            try {
                $item = Get-ItemProperty -Path $r -ErrorAction SilentlyContinue
                foreach ($prop in @('InstallDir','InstallPath','Path','InstallLocation')) {
                    $v = $item.$prop
                    if ($v -and (Test-Path $v)) { [void]$dirs.Add($v.TrimEnd('\')) }
                }
            } catch {}
        }
    }
    $uninst = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    foreach ($u in $uninst) {
        try {
            $apps = Get-ItemProperty -Path $u -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -like '*搜狗*' -or $_.DisplayName -like '*Sogou*' }
            foreach ($app in $apps) {
                if ($app.InstallLocation -and (Test-Path $app.InstallLocation)) {
                    [void]$dirs.Add($app.InstallLocation.TrimEnd('\'))
                }
            }
        } catch {}
    }
    if ($dirs.Count -gt 0) { Write-Log "注册表探测到 $($dirs.Count) 个搜狗目录。" -Level INFO }
    return @($dirs)
}

function Get-AllSogouDirectories {
    param([string]$UserPath)
    $all = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    if ($UserPath -and (Test-Path $UserPath)) {
        [void]$all.Add($UserPath.TrimEnd('\'))
        Write-Log "已加入手动指定目录：$UserPath" -Level INFO
    }
    foreach ($d in (Get-SogouDirsFromProcesses)) { [void]$all.Add($d) }
    foreach ($d in (Get-SogouDirsFromRegistry))  { [void]$all.Add($d) }
    foreach ($p in $Script:KnownPaths) { if (Test-Path $p) { [void]$all.Add($p.TrimEnd('\')) } }

    $result = @($all)
    if ($result.Count -gt 0) {
        Write-Log "================ 共定位到 $($result.Count) 个搜狗目录 ================" -Level SUCCESS
        foreach ($r in $result) { Write-Log "  -> $r" -Level INFO }
    } else {
        Write-Log "未能定位任何搜狗目录！请确认已安装搜狗输入法，或用 -Path 指定。" -Level ERROR
    }
    return $result
}

#endregion

#region ============================ 防火墙规则 ============================

function Get-ExecutablesInDirs {
    param([Parameter(Mandatory)][string[]]$Directories, [switch]$Deep)
    $set = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    $exts = if ($Deep) { $Script:DeepBlockExtensions } else { @('*.exe') }
    if ($Deep) { Write-Log "【深度模式】枚举 .exe/.com/.scr/.cpl/.bat/.cmd 全部组件。" -Level WARN }
    foreach ($dir in $Directories) {
        if (-not (Test-Path $dir)) { continue }
        foreach ($ext in $exts) {
            try {
                $files = Get-ChildItem -Path $dir -Filter $ext -Recurse -File -ErrorAction SilentlyContinue |
                         Select-Object -ExpandProperty FullName
                foreach ($f in $files) { [void]$set.Add($f) }
            } catch {}
        }
    }
    $arr = @($set)
    Write-Log "共发现 $($arr.Count) 个需阻断的可执行文件。" -Level INFO
    return $arr
}

function Remove-SogouFirewallRules {
    Write-Log "正在清理所有 $($Script:RulePrefix) 前缀的防火墙规则..." -Level INFO
    $c = 0
    try {
        $rules = Get-NetFirewallRule -ErrorAction SilentlyContinue |
                 Where-Object { $_.DisplayName -like "$($Script:RulePrefix)*" }
        foreach ($r in $rules) { Remove-NetFirewallRule -Name $r.Name -ErrorAction SilentlyContinue; $c++ }
    } catch { Write-Log "清理出错：$($_.Exception.Message)" -Level WARN }
    Write-Log "已清理 $c 条旧规则。" -Level SUCCESS
    return $c
}

function New-SogouFirewallRules {
    param([Parameter(Mandatory)][string[]]$Executables)
    $created = 0
    foreach ($exe in $Executables) {
        $fn = Split-Path $exe -Leaf
        $base = "$($Script:RulePrefix) $fn"
        try {
            New-NetFirewallRule -DisplayName "$base (Outbound)" -Direction Outbound -Program $exe `
                -Action Block -Profile Any -Enabled True `
                -Description "由 $($Script:AppName) 创建，阻断搜狗出站。" -ErrorAction Stop | Out-Null
            New-NetFirewallRule -DisplayName "$base (Inbound)" -Direction Inbound -Program $exe `
                -Action Block -Profile Any -Enabled True `
                -Description "由 $($Script:AppName) 创建，阻断搜狗入站。" -ErrorAction Stop | Out-Null
            $created += 2
            Write-Log "已阻断：$fn (出站+入站)" -Level INFO
        } catch { Write-Log "为 $fn 创建规则失败：$($_.Exception.Message)" -Level ERROR }
    }
    Write-Log "本次创建 $created 条规则。" -Level SUCCESS
    return $created
}

function Block-SogouServices {
    Write-Log "【深度模式】查找并阻断搜狗相关服务..." -Level INFO
    $blocked = 0
    try {
        $svcs = Get-ChildItem -Path 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue |
                Where-Object { $n=$_.PSChildName; foreach($k in $Script:RelatedServiceKeywords){if($n -like "*$k*"){return $true}}; return $false }
        foreach ($s in $svcs) {
            try {
                $img = (Get-ItemProperty -Path $s.PSPath -Name ImagePath -ErrorAction SilentlyContinue).ImagePath
                if (-not $img) { continue }
                $exe = $img
                if ($exe -match '"([^"]+\.exe)"') { $exe = $Matches[1] }
                elseif ($exe -match '([A-Za-z]:\\[^ ]+\.exe)') { $exe = $Matches[1] }
                if ((Test-Path $exe) -and (Test-IsSogouPath $exe)) {
                    New-SogouFirewallRules -Executables @($exe) | Out-Null
                    Write-Log "已阻断服务：$($s.PSChildName) -> $exe" -Level INFO
                    $blocked++
                }
            } catch {}
        }
    } catch { Write-Log "查找服务出错：$($_.Exception.Message)" -Level WARN }
    Write-Log "服务阻断完成，共 $blocked 个。" -Level $(if($blocked){'SUCCESS'}else{'INFO'})
    return $blocked
}

function Enable-SogouBlock {
    param([string]$UserPath, [switch]$Deep)
    Write-Log "==================== 开始启用阻断 ====================" -Level INFO
    Write-Log "运行模式：$(if($Deep){'深度阻断（连手动更新也阻断）'}else{'标准阻断'})" -Level $(if($Deep){'WARN'}else{'INFO'})
    $dirs = Get-AllSogouDirectories -UserPath $UserPath
    if (-not $dirs -or $dirs.Count -eq 0) { Write-Log "无法定位任何搜狗目录，操作终止。" -Level ERROR; return $false }
    $exes = Get-ExecutablesInDirs -Directories $dirs -Deep:$Deep
    if (-not $exes -or $exes.Count -eq 0) { Write-Log "目录下未发现任何可阻断文件。" -Level ERROR; return $false }
    Remove-SogouFirewallRules | Out-Null
    $created = New-SogouFirewallRules -Executables $exes
    if ($Deep) { Block-SogouServices | Out-Null }
    if ($created -gt 0) {
        Write-Log "✅ 阻断已启用！所有搜狗输入法（拼音/五笔）联网已被拦截。" -Level SUCCESS
        Write-Log "提示：本地打字、词库切换完全不受影响。" -Level SUCCESS
        Write-Log "==================== 完成 ====================" -Level INFO
        return $true
    }
    Write-Log "未能创建任何规则。" -Level ERROR
    return $false
}

function Disable-SogouBlock {
    Write-Log "==================== 解除阻断 ====================" -Level INFO
    Remove-SogouFirewallRules | Out-Null
    Write-Log "✅ 阻断已解除，所有规则已彻底清理。" -Level SUCCESS
    return $true
}

function Get-SogouBlockStatus {
    param([string]$UserPath)
    Write-Log "==================== 当前状态 ====================" -Level INFO
    $rules = Get-NetFirewallRule -ErrorAction SilentlyContinue |
             Where-Object { $_.DisplayName -like "$($Script:RulePrefix)*" }
    $rc = ($rules | Measure-Object).Count
    $dirs = Get-AllSogouDirectories -UserPath $UserPath
    $exeCount = 0
    foreach ($d in $dirs) {
        $exeCount += ((Get-ChildItem -Path $d -Filter '*.exe' -Recurse -File -ErrorAction SilentlyContinue)|Measure-Object).Count
    }
    $task = $null -ne (Get-ScheduledTask -TaskName $Script:TaskName -ErrorAction SilentlyContinue)
    $monTask = $null -ne (Get-ScheduledTask -TaskName $Script:MonitorTaskName -ErrorAction SilentlyContinue)
    $state = if ($rc -gt 0) {'已阻断'} else {'未阻断'}
    Write-Log "阻断状态     : $state" -Level $(if($rc){'SUCCESS'}else{'WARN'})
    Write-Log "防火墙规则数 : $rc 条" -Level INFO
    Write-Log "搜狗目录数   : $($dirs.Count) 个" -Level INFO
    Write-Log "发现 .exe 数 : $exeCount 个" -Level INFO
    Write-Log "开机自启任务 : $(if($task){'已配置'}else{'未配置'})" -Level INFO
    Write-Log "实时监控任务 : $(if($monTask){'已配置'}else{'未配置'})" -Level INFO
    Write-Log "=================================================" -Level INFO
    return [PSCustomObject]@{ BlockState=$state; RuleCount=$rc; DirCount=$dirs.Count; ExeCount=$exeCount; TaskExists=$task; MonitorExists=$monTask }
}

#endregion

#region ============================ 实时监控 ============================

function Get-AlreadyBlockedPrograms {
    $set = New-Object System.Collections.Generic.HashSet[string] ([System.StringComparer]::OrdinalIgnoreCase)
    try {
        $rules = Get-NetFirewallRule -ErrorAction SilentlyContinue |
                 Where-Object { $_.DisplayName -like "$($Script:RulePrefix)*" }
        foreach ($r in $rules) {
            $af = $r | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue
            if ($af -and $af.Program) { [void]$set.Add($af.Program) }
        }
    } catch {}
    return $set
}

function Invoke-MonitorScanOnce {
    param([string]$UserPath, [switch]$Deep)
    $dirs = Get-AllSogouDirectories -UserPath $UserPath
    if (-not $dirs -or $dirs.Count -eq 0) { return 0 }
    $shouldBlock = Get-ExecutablesInDirs -Directories $dirs -Deep:$Deep
    if (-not $shouldBlock -or $shouldBlock.Count -eq 0) { return 0 }
    $already = Get-AlreadyBlockedPrograms
    $newOnes = @($shouldBlock | Where-Object { -not $already.Contains($_) })
    if ($newOnes.Count -gt 0) {
        Write-Log "🔔 监控发现 $($newOnes.Count) 个未阻断的新搜狗文件，正在补建规则..." -Level WARN
        New-SogouFirewallRules -Executables $newOnes | Out-Null
        if ($Deep) { Block-SogouServices | Out-Null }
        Write-Log "✅ 已为新文件补建阻断规则。" -Level SUCCESS
    }
    return $newOnes.Count
}

function Start-SogouMonitor {
    param([string]$UserPath, [switch]$Deep, [int]$IntervalSec = 10)
    if ($IntervalSec -lt 3) { $IntervalSec = 3 }
    if (Test-Path $Script:StopFlagFile) { Remove-Item $Script:StopFlagFile -Force -ErrorAction SilentlyContinue }
    Write-Log "==================== 实时监控已启动 ====================" -Level SUCCESS
    Write-Log "监控模式：$(if($Deep){'深度'}else{'标准'}) | 轮询间隔：$IntervalSec 秒" -Level INFO
    Write-Log "发现搜狗新进程/新文件会自动补建阻断规则。停止：Ctrl+C 或 GUI 关闭。" -Level INFO
    Enable-SogouBlock -UserPath $UserPath -Deep:$Deep | Out-Null
    $round = 0
    try {
        while ($true) {
            if (Test-Path $Script:StopFlagFile) {
                Write-Log "检测到停止标记，监控正在退出..." -Level WARN
                Remove-Item $Script:StopFlagFile -Force -ErrorAction SilentlyContinue
                break
            }
            $round++
            $added = Invoke-MonitorScanOnce -UserPath $UserPath -Deep:$Deep
            if ($added -eq 0) {
                Write-Host ("[{0}] 第 {1} 轮检查完成，无新增搜狗文件。" -f (Get-Date -Format 'HH:mm:ss'), $round) -ForegroundColor DarkGray
            }
            Start-Sleep -Seconds $IntervalSec
        }
    } catch { Write-Log "监控循环异常：$($_.Exception.Message)" -Level ERROR }
    finally { Write-Log "==================== 实时监控已停止 ====================" -Level WARN }
}

function Stop-SogouMonitor {
    try {
        if (-not (Test-Path $Script:DataDir)) { New-Item -ItemType Directory -Path $Script:DataDir -Force | Out-Null }
        Set-Content -Path $Script:StopFlagFile -Value (Get-Date).ToString() -Force
        Write-Log "已发送停止信号，监控将在下一轮退出。" -Level INFO
    } catch { Write-Log "发送停止信号失败：$($_.Exception.Message)" -Level ERROR }
}

#endregion

#region ============================ 开机自启 / 监控常驻任务 ============================

function Set-AutoStartTask {
    param([string]$UserPath, [switch]$Deep)
    Write-Log "正在创建开机自启任务：$($Script:TaskName)" -Level INFO
    try {
        if (Get-ScheduledTask -TaskName $Script:TaskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $Script:TaskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        $psExe = if ($PSVersionTable.PSVersion.Major -ge 6) {'pwsh.exe'} else {'powershell.exe'}
        $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$($Script:ScriptPath)`" -Enable"
        if ($UserPath) { $arg += " -Path `"$UserPath`"" }
        if ($Deep)     { $arg += " -DeepBlock" }
        $action    = New-ScheduledTaskAction -Execute $psExe -Argument $arg
        $trigger   = New-ScheduledTaskTrigger -AtStartup
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                        -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1)
        Register-ScheduledTask -TaskName $Script:TaskName -Action $action -Trigger $trigger `
            -Principal $principal -Settings $settings `
            -Description "$($Script:AppName) 开机自动阻断搜狗联网$(if($Deep){'（深度）'})。" -Force -ErrorAction Stop | Out-Null
        Write-Log "✅ 开机自启任务创建成功！" -Level SUCCESS
        return $true
    } catch {
        Write-Log "创建失败，尝试 schtasks 兜底：$($_.Exception.Message)" -Level WARN
        try {
            $psExe = if ($PSVersionTable.PSVersion.Major -ge 6) {'pwsh.exe'} else {'powershell.exe'}
            $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \`"$($Script:ScriptPath)\`" -Enable"
            if ($UserPath) { $arg += " -Path \`"$UserPath\`"" }
            if ($Deep)     { $arg += " -DeepBlock" }
            schtasks /Create /TN $Script:TaskName /TR "$psExe $arg" /SC ONSTART /RU SYSTEM /RL HIGHEST /F | Out-Null
            Write-Log "schtasks 创建成功。" -Level SUCCESS; return $true
        } catch { Write-Log "schtasks 也失败：$($_.Exception.Message)" -Level ERROR; return $false }
    }
}

function Remove-AutoStartTask {
    Write-Log "正在删除开机自启任务..." -Level INFO
    try {
        if (Get-ScheduledTask -TaskName $Script:TaskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $Script:TaskName -Confirm:$false -ErrorAction Stop
            Write-Log "✅ 已删除。" -Level SUCCESS
        } else { Write-Log "未发现自启任务。" -Level INFO }
        return $true
    } catch { schtasks /Delete /TN $Script:TaskName /F 2>$null | Out-Null; return $true }
}

function Set-MonitorAutoStartTask {
    param([string]$UserPath, [switch]$Deep, [int]$IntervalSec = 10)
    Write-Log "正在创建【实时监控】开机常驻任务：$($Script:MonitorTaskName)" -Level INFO
    try {
        if (Get-ScheduledTask -TaskName $Script:MonitorTaskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $Script:MonitorTaskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        $psExe = if ($PSVersionTable.PSVersion.Major -ge 6) {'pwsh.exe'} else {'powershell.exe'}
        $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$($Script:ScriptPath)`" -Monitor -Interval $IntervalSec"
        if ($UserPath) { $arg += " -Path `"$UserPath`"" }
        if ($Deep)     { $arg += " -DeepBlock" }
        $action    = New-ScheduledTaskAction -Execute $psExe -Argument $arg
        $trigger   = New-ScheduledTaskTrigger -AtStartup
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                        -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
        Register-ScheduledTask -TaskName $Script:MonitorTaskName -Action $action -Trigger $trigger `
            -Principal $principal -Settings $settings `
            -Description "$($Script:AppName) 开机常驻实时监控，自动补阻断搜狗新文件$(if($Deep){'（深度）'})。" -Force -ErrorAction Stop | Out-Null
        Write-Log "✅ 实时监控常驻任务创建成功！开机后自动后台运行。" -Level SUCCESS
        return $true
    } catch { Write-Log "创建监控常驻任务失败：$($_.Exception.Message)" -Level ERROR; return $false }
}

function Remove-MonitorAutoStartTask {
    Write-Log "正在删除实时监控常驻任务..." -Level INFO
    try {
        Stop-SogouMonitor
        if (Get-ScheduledTask -TaskName $Script:MonitorTaskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $Script:MonitorTaskName -Confirm:$false -ErrorAction Stop
            Write-Log "✅ 监控常驻任务已删除。" -Level SUCCESS
        } else { Write-Log "未发现监控常驻任务。" -Level INFO }
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -like "*$($Script:ScriptPath)*-Monitor*" } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        return $true
    } catch { schtasks /Delete /TN $Script:MonitorTaskName /F 2>$null | Out-Null; return $true }
}

#endregion

#region ============================ GUI ============================

function Show-GUI {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "$($Script:AppName) - 搜狗输入法联网阻断（自动探测+实时监控）"
    $form.Size = New-Object System.Drawing.Size(660, 640)
    $form.StartPosition = 'CenterScreen'; $form.FormBorderStyle = 'FixedSingle'; $form.MaximizeBox = $false
    $form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

    $lblT = New-Object System.Windows.Forms.Label
    $lblT.Text = "搜狗输入法联网阻断工具"
    $lblT.Font = New-Object System.Drawing.Font('Microsoft YaHei UI',14,[System.Drawing.FontStyle]::Bold)
    $lblT.Location='20,12'; $lblT.Size='600,30'; $form.Controls.Add($lblT)

    $lblD = New-Object System.Windows.Forms.Label
    $lblD.Text = "自动扫描进程定位目录，拼音/五笔通杀，实时监控自动补规则。仅阻断联网，不影响打字。"
    $lblD.ForeColor=[System.Drawing.Color]::DimGray; $lblD.Location='20,44'; $lblD.Size='620,20'; $form.Controls.Add($lblD)

    $lblP = New-Object System.Windows.Forms.Label
    $lblP.Text="附加路径(可选)："; $lblP.Location='20,76'; $lblP.Size='110,23'; $form.Controls.Add($lblP)
    $txtP = New-Object System.Windows.Forms.TextBox
    $txtP.Location='130,74'; $txtP.Size='390,23'; if($Path){$txtP.Text=$Path}; $form.Controls.Add($txtP)
    $btnB = New-Object System.Windows.Forms.Button
    $btnB.Text='浏览...'; $btnB.Location='530,73'; $btnB.Size='90,25'
    $btnB.Add_Click({ $f=New-Object System.Windows.Forms.FolderBrowserDialog; if($f.ShowDialog() -eq 'OK'){$txtP.Text=$f.SelectedPath} })
    $form.Controls.Add($btnB)

    $chk = New-Object System.Windows.Forms.CheckBox
    $chk.Text="深度阻断模式（连手动更新、组件、服务也阻断）"; $chk.Location='20,104'; $chk.Size='600,22'
    $chk.ForeColor=[System.Drawing.Color]::FromArgb(180,60,0); if($DeepBlock){$chk.Checked=$true}; $form.Controls.Add($chk)

    $bE=New-Object System.Windows.Forms.Button; $bE.Text='✅ 启用阻断'; $bE.Location='20,134'; $bE.Size='145,42'; $bE.BackColor=[System.Drawing.Color]::FromArgb(220,245,220); $form.Controls.Add($bE)
    $bD=New-Object System.Windows.Forms.Button; $bD.Text='❌ 解除阻断'; $bD.Location='175,134'; $bD.Size='145,42'; $bD.BackColor=[System.Drawing.Color]::FromArgb(245,220,220); $form.Controls.Add($bD)
    $bS=New-Object System.Windows.Forms.Button; $bS.Text='🔍 查看状态'; $bS.Location='330,134'; $bS.Size='145,42'; $form.Controls.Add($bS)
    $bA=New-Object System.Windows.Forms.Button; $bA.Text='⚙ 开机自启'; $bA.Location='485,134'; $bA.Size='135,42'; $form.Controls.Add($bA)

    $bMon=New-Object System.Windows.Forms.Button; $bMon.Text='▶ 开启实时监控常驻'; $bMon.Location='20,184'; $bMon.Size='210,30'; $bMon.BackColor=[System.Drawing.Color]::FromArgb(220,235,250); $form.Controls.Add($bMon)
    $bMonStop=New-Object System.Windows.Forms.Button; $bMonStop.Text='⏹ 关闭实时监控'; $bMonStop.Location='240,184'; $bMonStop.Size='160,30'; $form.Controls.Add($bMonStop)
    $bR=New-Object System.Windows.Forms.Button; $bR.Text='🗑 删开机自启'; $bR.Location='410,184'; $bR.Size='130,30'; $form.Controls.Add($bR)

    $lblS=New-Object System.Windows.Forms.Label; $lblS.Text='状态：未知'
    $lblS.Font=New-Object System.Drawing.Font('Microsoft YaHei UI',10,[System.Drawing.FontStyle]::Bold)
    $lblS.Location='20,222'; $lblS.Size='620,25'; $form.Controls.Add($lblS)

    $log=New-Object System.Windows.Forms.TextBox; $log.Multiline=$true; $log.ScrollBars='Vertical'; $log.ReadOnly=$true
    $log.BackColor=[System.Drawing.Color]::FromArgb(30,30,30); $log.ForeColor=[System.Drawing.Color]::FromArgb(220,220,220)
    $log.Font=New-Object System.Drawing.Font('Consolas',9); $log.Location='20,252'; $log.Size='620,340'; $form.Controls.Add($log)
    $Script:GuiLogBox=$log

    $upd={ $st=Get-SogouBlockStatus -UserPath $txtP.Text
        if($st.BlockState -eq '已阻断'){ $lblS.Text="状态：✅ 已阻断 (规则$($st.RuleCount)/目录$($st.DirCount)/exe$($st.ExeCount)/自启$(if($st.TaskExists){'有'}else{'无'})/监控$(if($st.MonitorExists){'有'}else{'无'}))"; $lblS.ForeColor=[System.Drawing.Color]::Green }
        else { $lblS.Text="状态：⚠ 未阻断 (目录$($st.DirCount)/exe$($st.ExeCount)/自启$(if($st.TaskExists){'有'}else{'无'})/监控$(if($st.MonitorExists){'有'}else{'无'}))"; $lblS.ForeColor=[System.Drawing.Color]::DarkOrange } }

    $bE.Add_Click({ $form.Cursor='WaitCursor'; Enable-SogouBlock -UserPath $txtP.Text -Deep:($chk.Checked)|Out-Null; & $upd; $form.Cursor='Default' })
    $bD.Add_Click({ $form.Cursor='WaitCursor'; Disable-SogouBlock|Out-Null; & $upd; $form.Cursor='Default' })
    $bS.Add_Click({ $form.Cursor='WaitCursor'; & $upd; $form.Cursor='Default' })
    $bA.Add_Click({ $form.Cursor='WaitCursor'; Set-AutoStartTask -UserPath $txtP.Text -Deep:($chk.Checked)|Out-Null; & $upd; $form.Cursor='Default' })
    $bR.Add_Click({ $form.Cursor='WaitCursor'; Remove-AutoStartTask|Out-Null; & $upd; $form.Cursor='Default' })
    $bMon.Add_Click({ $form.Cursor='WaitCursor'
        Set-MonitorAutoStartTask -UserPath $txtP.Text -Deep:($chk.Checked) -IntervalSec 10 | Out-Null
        Start-ScheduledTask -TaskName $Script:MonitorTaskName -ErrorAction SilentlyContinue
        Write-Log "实时监控已开启并设为开机常驻，后台持续自动补阻断。" -Level SUCCESS
        & $upd; $form.Cursor='Default' })
    $bMonStop.Add_Click({ $form.Cursor='WaitCursor'; Remove-MonitorAutoStartTask|Out-Null; Write-Log "实时监控已关闭。" -Level WARN; & $upd; $form.Cursor='Default' })

    $form.Add_Shown({ Write-Log "欢迎使用 $($Script:AppName)（自动探测+实时监控完整版）！" -Level INFO; & $upd })
    [void]$form.ShowDialog(); $Script:GuiLogBox=$null
}

#endregion

#region ============================ 主流程 ============================

function Invoke-Main {
    if (-not (Test-Administrator)) { Restart-AsAdministrator; return }
    Write-Log "$($Script:AppName) 已以管理员运行 (PowerShell $($PSVersionTable.PSVersion))。" -Level INFO

    switch ($PSCmdlet.ParameterSetName) {
        'Enable'          { Enable-SogouBlock -UserPath $Path -Deep:$DeepBlock | Out-Null }
        'Disable'         { Disable-SogouBlock | Out-Null }
        'Status'          { Get-SogouBlockStatus -UserPath $Path | Out-Null }
        'SetupAutoStart'  { Set-AutoStartTask -UserPath $Path -Deep:$DeepBlock | Out-Null }
        'RemoveAutoStart' { Remove-AutoStartTask | Out-Null }
        'Monitor'         { Start-SogouMonitor -UserPath $Path -Deep:$DeepBlock -IntervalSec $Interval }
        default           { Show-GUI }
    }
}

Invoke-Main

#endregion