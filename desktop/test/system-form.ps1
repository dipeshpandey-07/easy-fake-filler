# A small Windows form for the test. It writes what it contains to a file every 300 ms.
param([string]$StateFile)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = "EFF test form"; $form.Width = 420; $form.Height = 420; $form.TopMost = $true
function Add-Control($control, $x, $y, $w) { $control.Left = $x; $control.Top = $y; $control.Width = $w; $form.Controls.Add($control); return $control }
function Add-Label($text, $y) { $l = New-Object System.Windows.Forms.Label; $l.Text = $text; [void](Add-Control $l 10 $y 160) }
Add-Label "Full name" 10;     $name = Add-Control (New-Object System.Windows.Forms.TextBox) 180 10 200
Add-Label "City" 45;          $city = Add-Control (New-Object System.Windows.Forms.TextBox) 180 45 200
$city.Text = "Keep me"
Add-Label "Password" 80;      $pass = Add-Control (New-Object System.Windows.Forms.TextBox) 180 80 200
$pass.UseSystemPasswordChar = $true
$group = Add-Control (New-Object System.Windows.Forms.GroupBox) 10 120 370
$group.Text = "Which planet is closest to the Sun?"; $group.Height = 90
$venus = New-Object System.Windows.Forms.RadioButton; $venus.Text = "Venus"; $venus.Left = 10; $venus.Top = 25; $group.Controls.Add($venus)
$mercury = New-Object System.Windows.Forms.RadioButton; $mercury.Text = "Mercury"; $mercury.Left = 10; $mercury.Top = 55; $group.Controls.Add($mercury)
$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 300
$timer.Add_Tick({
  $state = @{ handle = $form.Handle.ToInt64(); name = $name.Text; city = $city.Text; password = $pass.Text; mercury = $mercury.Checked }
  Set-Content -Path $StateFile -Value (ConvertTo-Json $state -Compress) -Encoding UTF8
})
$timer.Start()
[void]$form.ShowDialog()
