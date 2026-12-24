$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs `
        -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'RemoteSigned', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath))
    exit
}

# Set DPI awareness before WinForms creates any native controls. A hosting
# process may already have a DPI context, so set the UI thread context too.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class WordSproutDpi {
    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")]
    private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();

    public static void Enable() {
        try {
            SetProcessDpiAwarenessContext(new IntPtr(-4));
        } catch (EntryPointNotFoundException) {
            SetProcessDPIAware();
        }
        try {
            if (SetThreadDpiAwarenessContext(new IntPtr(-4)) == IntPtr.Zero)
                SetThreadDpiAwarenessContext(new IntPtr(-3));
        } catch (EntryPointNotFoundException) {}
    }
}
'@
[WordSproutDpi]::Enable()
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$program = Join-Path $env:ProgramFiles 'WordSprout Sync\wordsprout-syncd.exe'
$statusPath = Join-Path $env:ProgramData 'WordSprout\Sync\endpoint.json'
$form = [Windows.Forms.Form]::new()
$form.Text = '词芽 · 设备配对'
$form.StartPosition = 'CenterScreen'
$systemFont = [Drawing.SystemFonts]::MessageBoxFont
$chineseFont = [Drawing.Font]::new('Microsoft YaHei UI', $systemFont.SizeInPoints, $systemFont.Style)
$form.Font = if ($chineseFont.Name -eq 'Microsoft YaHei UI') { $chineseFont } else { $systemFont }
$form.AutoScaleDimensions = [Drawing.SizeF]::new(96, 96)
$form.AutoScaleMode = [Windows.Forms.AutoScaleMode]::Dpi
$form.ClientSize = [Drawing.Size]::new(520, 320)
$form.MinimumSize = [Drawing.Size]::new(480, 310)

$layout = [Windows.Forms.TableLayoutPanel]::new()
$layout.Dock = [Windows.Forms.DockStyle]::Fill
$layout.ColumnCount = 1
$layout.RowCount = 5
$layout.Padding = [Windows.Forms.Padding]::new(18)
$layout.AutoScroll = $true
[void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, 100))
for ($i = 0; $i -lt 5; $i++) {
    [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::AutoSize))
}

function Add-PairLabel($text, $row) {
    $label = [Windows.Forms.Label]::new()
    $label.AutoSize = $true
    $label.Dock = [Windows.Forms.DockStyle]::Fill
    $label.Margin = [Windows.Forms.Padding]::new(0, 4, 0, 8)
    $label.Text = $text
    $layout.Controls.Add($label, 0, $row)
    return $label
}

$instructions = Add-PairLabel "在 Mac 或手机的词芽里打开「多设备同步」。`r`n选择这台电脑，输入下面的配对码。" 0
$code = [Windows.Forms.TextBox]::new()
$code.ReadOnly = $true
$code.TabStop = $false
$code.TextAlign = [Windows.Forms.HorizontalAlignment]::Center
$code.Dock = [Windows.Forms.DockStyle]::Fill
$codeFont = [Drawing.Font]::new('Consolas', 23, [Drawing.FontStyle]::Bold)
$code.Font = $codeFont
$code.Margin = [Windows.Forms.Padding]::new(0, 6, 0, 9)
$layout.Controls.Add($code, 0, 1)
$endpoint = Add-PairLabel '' 2
$validity = Add-PairLabel '' 3

$actions = [Windows.Forms.FlowLayoutPanel]::new()
$actions.Dock = [Windows.Forms.DockStyle]::Fill
$actions.AutoSize = $true
$actions.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowAndShrink
$actions.FlowDirection = [Windows.Forms.FlowDirection]::RightToLeft
$actions.Margin = [Windows.Forms.Padding]::new(0, 8, 0, 0)
$layout.Controls.Add($actions, 0, 4)

$refresh = [Windows.Forms.Button]::new()
$refresh.AutoSize = $true
$refresh.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowAndShrink
$refresh.Padding = [Windows.Forms.Padding]::new(7, 4, 7, 4)
$refresh.Text = '换一个配对码'
$actions.Controls.Add($refresh)

$expiry = [long]0
function UpdateValidity {
    if ($script:expiry -eq 0) { return }
    $left = [Math]::Ceiling(($script:expiry - [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) / 1000)
    if ($left -le 0) {
        $code.Clear()
        $validity.Text = '配对码已过期，请换一个。'
        $script:expiry = 0
    } else {
        $validity.Text = ('仅可使用一次 · {0}:{1:00} 后过期' -f [Math]::Floor($left / 60), ($left % 60))
    }
}

function New-PairCode {
    try {
        $output = (& $program pair-code | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { throw '无法生成配对码。' }
        $info = $output | ConvertFrom-Json
        $code.Text = $info.code
        $endpoint.Text = '手动连接地址  ' + $info.address
        $script:expiry = [long]$info.expires_at
        UpdateValidity
    } catch {
        $code.Clear()
        $script:expiry = 0
        $endpoint.Text = if (Test-Path -LiteralPath $statusPath) {
            '手动连接地址  ' + (Get-Content -Raw -LiteralPath $statusPath | ConvertFrom-Json).address
        } else { '' }
        $validity.Text = '暂时无法生成配对码，请确认词库同步服务器正在运行后重试。'
    }
}

function Fit-PairingCode {
    if ($code.TextLength -eq 0 -or !$code.IsHandleCreated -or $code.ClientSize.Width -le 0) { return }
    $graphics = $code.CreateGraphics()
    $font = $codeFont
    try {
        $flags = [Windows.Forms.TextFormatFlags]::SingleLine -bor [Windows.Forms.TextFormatFlags]::NoPrefix
        $measureBounds = [Drawing.Size]::new([int]::MaxValue, [int]::MaxValue)
        # Leave space for the margins of the native single-line edit control.
        $width = $code.ClientSize.Width - [Math]::Ceiling(8 * $graphics.DpiX / 96)
        while ($font.SizeInPoints -gt 6 -and
               [Windows.Forms.TextRenderer]::MeasureText($graphics, $code.Text, $font, $measureBounds, $flags).Width -gt $width) {
            $size = $font.SizeInPoints - 1
            if ($font -ne $codeFont) { $font.Dispose() }
            $font = [Drawing.Font]::new($codeFont.FontFamily, $size, $codeFont.Style)
        }
        if ($code.Font.SizeInPoints -ne $font.SizeInPoints) {
            $previous = $code.Font
            $code.Font = $font
            if ($previous -ne $codeFont) { $previous.Dispose() }
        } elseif ($font -ne $codeFont) {
            $font.Dispose()
        }
    } finally {
        $graphics.Dispose()
    }
}

function Fit-PairingDialog {
    $layout.PerformLayout()
    Fit-PairingCode
    $preferred = $layout.GetPreferredSize([Drawing.Size]::new($form.ClientSize.Width, 0))
    $frame = $form.Height - $form.ClientSize.Height
    $available = [Windows.Forms.Screen]::FromControl($form).WorkingArea.Height - $frame
    $height = [Math]::Min($available, $preferred.Height + $layout.Padding.Bottom)
    if ($height -gt $form.ClientSize.Height) {
        $form.ClientSize = [Drawing.Size]::new($form.ClientSize.Width, $height)
    }
}

$refresh.Add_Click({
    New-PairCode
    Fit-PairingDialog
})
$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 1000
$timer.Add_Tick({ UpdateValidity })
$form.Controls.Add($layout)
$codeClientWidth = $code.ClientSize.Width
$code.Add_ClientSizeChanged({
    if ($code.ClientSize.Width -ne $script:codeClientWidth) {
        $script:codeClientWidth = $code.ClientSize.Width
        Fit-PairingCode
    }
})
$form.Add_DpiChanged({
    [void]$form.BeginInvoke([Action]{ Fit-PairingDialog })
})
$form.Add_Shown({
    New-PairCode
    Fit-PairingDialog
    $timer.Start()
})
try {
    [void]$form.ShowDialog()
} finally {
    $timer.Dispose()
    $lastCodeFont = $code.Font
    $form.Dispose()
    $chineseFont.Dispose()
    if ($lastCodeFont -ne $codeFont) { $lastCodeFont.Dispose() }
    $codeFont.Dispose()
}
