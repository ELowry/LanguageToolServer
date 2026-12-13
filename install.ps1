param (
	[string]$TargetDir = "$env:LOCALAPPDATA\LanguageToolServer",
	[string]$TargetUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
)

$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Configuration
$repoRoot = "https://raw.githubusercontent.com/ELowry/LanguageToolServer/main"
$taskName = "LanguageTool Local Server"

# Request Admin privileges if needed, preserving the original user and install path
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
	Write-Host "Requesting Admin privileges..." -ForegroundColor Yellow

	$selfPath = "$env:TEMP\lt_install.ps1"
	Invoke-WebRequest -Uri "$repoRoot/install.ps1" -OutFile $selfPath -UseBasicParsing -ErrorAction Stop

	$elevatedArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$selfPath`" -TargetDir `"$TargetDir`" -TargetUser `"$TargetUser`""

	try {
		Start-Process "wt.exe" -ArgumentList "powershell.exe $elevatedArgs" -Verb RunAs -ErrorAction Stop
	}
	catch {
		Start-Process "powershell.exe" -Verb RunAs -ArgumentList $elevatedArgs
	}
	exit
}

# Create installation folder
Write-Host "Installing LanguageTool Server to: $TargetDir" -ForegroundColor Cyan
if (-not (Test-Path $TargetDir)) {
	New-Item -Path $TargetDir -ItemType Directory -Force | Out-Null
}

# Download scripts from GitHub
try {
	Write-Host "Downloading scripts from GitHub..."

	Invoke-WebRequest -Uri "$repoRoot/update.ps1" -OutFile "$TargetDir\update.ps1" -UseBasicParsing -ErrorAction Stop
	Invoke-WebRequest -Uri "$repoRoot/start-languagetoolserver.ps1" -OutFile "$TargetDir\start-languagetoolserver.ps1" -UseBasicParsing -ErrorAction Stop

	if (-not (Test-Path "$TargetDir\server.properties")) {
		try {
			Invoke-WebRequest -Uri "$repoRoot/server.properties" -OutFile "$TargetDir\server.properties" -UseBasicParsing -ErrorAction Stop
		}
		catch {
			Write-Warning "Custom server.properties not found on GitHub. Using defaults."
		}
	}
}
catch {
	Write-Error "Failed to download scripts. Check the URL in install.ps1."
	Read-Host "Press Enter to exit"
	exit 1
}

# Create hidden VBS launcher and scheduled task
Write-Host "Creating invisible launcher..."
$vbsPath = "$TargetDir\launch.vbs"
$updaterPath = "$TargetDir\update.ps1"

$vbsContent = @"
Set WshShell = CreateObject("WScript.Shell")
WshShell.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""$updaterPath""", 0, False
"@
Set-Content -Path $vbsPath -Value $vbsContent -Encoding Ascii

Write-Host "Creating Scheduled Task..."
$action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "`"$vbsPath`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $TargetUser
$principal = New-ScheduledTaskPrincipal -UserId $TargetUser -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)

Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $taskName -Trigger $trigger -Action $action -Principal $principal -Settings $settings | Out-Null

# Start the task right away under the target user's context
Write-Host "Installation Complete! Starting server in the background..." -ForegroundColor Green
Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 3
exit 0