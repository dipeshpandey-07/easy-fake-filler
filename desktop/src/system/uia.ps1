# Reads and fills form fields of the window in front, using Windows UI Automation.
# -Mode scan  : prints { window, fields } as JSON.
# -Mode apply : reads { window, answers } as JSON from standard input and writes the answers in.
# Rules: only EMPTY fields with a question are touched, password boxes are never read or filled,
# and no Enter key or button is ever pressed.
param(
  [Parameter(Mandatory = $true)][ValidateSet("scan", "apply")][string]$Mode,
  [int]$SkipProcessId = 0,
  [long]$WindowHandle = 0   # used by the automatic test; 0 = the window in front
)
$ErrorActionPreference = "Stop"
$utf8 = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type -Namespace Eff -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr hWnd, out uint processId);
'@

$AE = [System.Windows.Automation.AutomationElement]
$CT = [System.Windows.Automation.ControlType]
$ValueP = [System.Windows.Automation.ValuePattern]::Pattern
$SelectP = [System.Windows.Automation.SelectionItemPattern]::Pattern
$ExpandP = [System.Windows.Automation.ExpandCollapsePattern]::Pattern
$Walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
$MaxFields = 40

function Out-Json($value) { [Console]::Out.Write((ConvertTo-Json -InputObject $value -Depth 6 -Compress)) }
function Format-Text($text) { return (([string]$text) -replace "\s+", " ").Trim() }
function Get-Pattern($el, $pattern) {
  $found = $null
  if ($el.TryGetCurrentPattern($pattern, [ref]$found)) { return $found }
  return $null
}
function Get-Id($el) { return ($el.GetRuntimeId() -join ".") }

function Get-Target {
  if ($WindowHandle -ne 0) { return [System.IntPtr]$WindowHandle }
  return [Eff.Win]::GetForegroundWindow()
}
function Test-StillInFront($handle) {
  return ($WindowHandle -ne 0) -or ([Eff.Win]::GetForegroundWindow() -eq $handle)
}

# Every control that matters, in the order it appears in the window.
function Get-Elements($root) {
  $conditions = [System.Windows.Automation.Condition[]]@(
    foreach ($type in @($CT::Edit, $CT::Document, $CT::ComboBox, $CT::RadioButton, $CT::Text)) {
      New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $type)
    }
  )
  $any = New-Object System.Windows.Automation.OrCondition -ArgumentList (, $conditions)
  return $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $any)
}

function Get-Label($el) {
  $name = Format-Text $el.Current.Name
  if (-not $name -and $el.Current.LabeledBy) { $name = Format-Text $el.Current.LabeledBy.Current.Name }
  return $name
}

function Get-ListItems($combo) {
  $condition = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::ListItem)
  return @($combo.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition))
}

# Returns the fields, each with the live element(s) it belongs to.
function Find-Fields($root) {
  $fields = New-Object System.Collections.ArrayList
  $radios = [ordered]@{}
  $lastText = ""
  foreach ($el in (Get-Elements $root)) {
    try {
      $info = $el.Current
      $type = $info.ControlType
      if ($type -eq $CT::Text) { $t = Format-Text $info.Name; if ($t) { $lastText = $t }; continue }
      if ($info.IsOffscreen -or -not $info.IsEnabled -or $info.IsPassword) { $lastText = ""; continue }

      if ($type -eq $CT::RadioButton) {
        $parent = $Walker.GetParent($el)
        $key = Get-Id $parent
        if (-not $radios.Contains($key)) {
          $question = Format-Text $parent.Current.Name
          if (-not $question -or $parent.Current.ControlType -eq $CT::Window) { $question = $lastText }
          $radios[$key] = @{ question = $question; elements = New-Object System.Collections.ArrayList }
        }
        [void]$radios[$key].elements.Add($el)
        continue
      }

      $label = Get-Label $el
      $near = $lastText
      $lastText = ""
      $question = $label
      if ($near -and $near -ne $label) { $question = Format-Text ("$near - $label".Trim(" -".ToCharArray())) }
      if (-not $question) { continue }
      # Address bars and search boxes are not form questions.
      if ($label -match "(?i)address and search|address bar|^search\b|search or enter") { continue }

      $value = Get-Pattern $el $ValueP

      if ($type -eq $CT::ComboBox) {
        if ($value -and (Format-Text $value.Current.Value) -and (Format-Text $value.Current.Value) -notmatch "(?i)^(-{2,}|select|choose|please|pick)") { continue }
        $expand = Get-Pattern $el $ExpandP
        if (-not $expand) { continue }
        $expand.Expand(); Start-Sleep -Milliseconds 150
        $options = @(Get-ListItems $el | ForEach-Object { Format-Text $_.Current.Name } | Where-Object { $_ })
        $expand.Collapse()
        if ($options.Count -eq 0) { continue }
        [void]$fields.Add(@{ id = (Get-Id $el); kind = "choice"; question = $question; options = $options; elements = @($el) })
        continue
      }

      if (-not $value -or $value.Current.IsReadOnly -or (Format-Text $value.Current.Value)) { continue }
      $kind = "text"
      if ($el.Current.BoundingRectangle.Height -ge 60) { $kind = "long" }
      [void]$fields.Add(@{ id = (Get-Id $el); kind = $kind; question = $question; elements = @($el) })
    } catch { continue }  # a control that vanished or cannot be read is skipped
  }

  foreach ($key in $radios.Keys) {
    $group = $radios[$key]
    try {
      $chosen = @($group.elements | Where-Object { $p = Get-Pattern $_ $SelectP; $p -and $p.Current.IsSelected })
      if ($chosen.Count -gt 0 -or -not $group.question) { continue }
      $options = @($group.elements | ForEach-Object { Format-Text $_.Current.Name })
      [void]$fields.Add(@{ id = "radio:$key"; kind = "choice"; question = $group.question; options = $options; elements = @($group.elements) })
    } catch { continue }
  }
  return , @($fields | Select-Object -First $MaxFields)
}

function Find-Option($options, $wanted) {
  $w = (Format-Text $wanted).ToLower()
  if (-not $w) { return -1 }
  for ($i = 0; $i -lt $options.Count; $i++) { if ($options[$i].ToLower() -eq $w) { return $i } }
  for ($i = 0; $i -lt $options.Count; $i++) { if ($options[$i].ToLower().StartsWith($w)) { return $i } }
  return -1
}

# Types the text key by key. Used only when the app does not allow setting the value directly.
function Send-Text($el, $text) {
  $el.SetFocus(); Start-Sleep -Milliseconds 80
  if ((Get-Id $AE::FocusedElement) -ne (Get-Id $el)) { return $false }
  $oneLine = $text -replace "[\r\n\t]+", " "   # never send Enter or Tab
  $escaped = [regex]::Replace($oneLine, "[+^%~(){}\[\]]", '{$0}')
  [System.Windows.Forms.SendKeys]::SendWait($escaped)
  return $true
}

function Set-Answer($field, $answer) {
  $el = $field.elements[0]
  if ($field.kind -eq "choice") {
    $index = Find-Option $field.options (@($answer)[0])
    if ($index -lt 0) { return $false }
    if ($field.id.StartsWith("radio:")) {
      (Get-Pattern $field.elements[$index] $SelectP).Select()
      return $true
    }
    $expand = Get-Pattern $el $ExpandP
    $expand.Expand(); Start-Sleep -Milliseconds 150
    $item = @(Get-ListItems $el | Where-Object { (Format-Text $_.Current.Name) -eq $field.options[$index] })[0]
    $ok = $false
    if ($item) { (Get-Pattern $item $SelectP).Select(); $ok = $true }
    $expand.Collapse()
    return $ok
  }
  $text = [string]$answer
  if (-not $text.Trim()) { return $false }
  try { (Get-Pattern $el $ValueP).SetValue($text); return $true }
  catch { return (Send-Text $el $text) }
}

try {
  if ($Mode -eq "apply") {
    $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), $utf8)
    $request = $reader.ReadToEnd() | ConvertFrom-Json
    $handle = [System.IntPtr][long]$request.window.handle
    if (-not (Test-StillInFront $handle)) { Out-Json @{ ok = $false; error = "You switched windows, so nothing was typed." }; exit 0 }
  } else {
    $handle = Get-Target
  }

  $owner = [uint32]0
  [void][Eff.Win]::GetWindowThreadProcessId($handle, [ref]$owner)
  if ($handle -eq [System.IntPtr]::Zero -or ($SkipProcessId -ne 0 -and $owner -eq $SkipProcessId)) {
    Out-Json @{ ok = $true; window = $null; fields = @(); filled = 0 }; exit 0
  }
  $root = $AE::FromHandle($handle)
  $fields = Find-Fields $root
  # Browsers switch their accessibility tree on at the first request, so look once more.
  if ($fields.Count -eq 0 -and $Mode -eq "scan") { Start-Sleep -Milliseconds 700; $fields = Find-Fields $root }

  if ($Mode -eq "scan") {
    $list = @($fields | ForEach-Object {
      $f = @{ id = $_.id; kind = $_.kind; question = $_.question }
      if ($_.options) { $f.options = @($_.options) }
      $f
    })
    Out-Json @{ ok = $true; window = @{ handle = $handle.ToInt64(); title = (Format-Text $root.Current.Name) }; fields = $list }
    exit 0
  }

  $filled = 0
  foreach ($field in $fields) {
    $answer = $request.answers.($field.id)
    if ($null -eq $answer) { continue }
    if (-not (Test-StillInFront $handle)) { break }
    try { if (Set-Answer $field $answer) { $filled++ } } catch { continue }
    if ($request.delayMs -gt 0) { Start-Sleep -Milliseconds ([int]$request.delayMs) }
  }
  Out-Json @{ ok = $true; filled = $filled }
} catch {
  Out-Json @{ ok = $false; error = $_.Exception.Message }
}
