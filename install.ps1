param (
	[string]$TargetDir = "$env:LOCALAPPDATA\LanguageToolServer",
	[string]$TargetUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
)

$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Configuration
$repoOwner = "ELowry"
$repoName = "LanguageToolServer"
$branch = "main"
$taskName = "LanguageTool Local Server"

# Resolve latest commit SHA so GitHub raw URLs never serve cached files
try {
	$headers = @{ "User-Agent" = "LanguageToolServer-Installer"; "Accept" = "application/vnd.github+json" }
	$latestSha = (Invoke-RestMethod -Uri "https://api.github.com/repos/$repoOwner/$repoName/commits/$branch" -Headers $headers -TimeoutSec 10 -ErrorAction Stop).sha
	$repoRoot = "https://raw.githubusercontent.com/$repoOwner/$repoName/$latestSha"
}
catch {
	$repoRoot = "https://raw.githubusercontent.com/$repoOwner/$repoName/$branch"
}

# Request Admin privileges if needed, keeping local script path if run locally
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
	Write-Host "Requesting Admin privileges..." -ForegroundColor Yellow

	if (-not [string]::IsNullOrWhiteSpace($PSCommandPath) -and (Test-Path -LiteralPath $PSCommandPath)) {
		$selfPath = (Resolve-Path -LiteralPath $PSCommandPath).Path
	}
	else {
		$selfPath = "$env:TEMP\lt_install.ps1"
		Invoke-WebRequest -Uri "$repoRoot/install.ps1" -OutFile $selfPath -UseBasicParsing -ErrorAction Stop
	}

	# Encode command in Base64 so wt.exe and UAC never mangle quotes or spaces
	$escapedSelf = $selfPath.Replace("'", "''")
	$escapedDir = $TargetDir.Replace("'", "''")
	$escapedUser = $TargetUser.Replace("'", "''")
	$cmd = "& '$escapedSelf' -TargetDir '$escapedDir' -TargetUser '$escapedUser'"
	$encodedCmd = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))

	try {
		Start-Process "wt.exe" -ArgumentList "-- powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encodedCmd" -Verb RunAs -ErrorAction Stop
	}
	catch {
		Start-Process "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $encodedCmd" -Verb RunAs
	}
	exit
}

# Create installation folder
Write-Host "Installing LanguageTool Server to: $TargetDir" -ForegroundColor Cyan
if (-not (Test-Path $TargetDir)) {
	New-Item -Path $TargetDir -ItemType Directory -Force | Out-Null
}

# Copy local scripts when run from a local repo folder, otherwise download from GitHub
try {
	$localSourceDir = if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) { Split-Path -Parent $PSCommandPath } else { $null }

	if ($localSourceDir -and ($localSourceDir -ne $env:TEMP) -and (Test-Path "$localSourceDir\update.ps1") -and (Test-Path "$localSourceDir\start-languagetoolserver.ps1")) {
		Write-Host "Copying scripts from local folder: $localSourceDir"
		Copy-Item -Path "$localSourceDir\update.ps1" -Destination "$TargetDir\update.ps1" -Force
		Copy-Item -Path "$localSourceDir\start-languagetoolserver.ps1" -Destination "$TargetDir\start-languagetoolserver.ps1" -Force

		if ((-not (Test-Path "$TargetDir\server.properties")) -and (Test-Path "$localSourceDir\server.properties")) {
			Copy-Item -Path "$localSourceDir\server.properties" -Destination "$TargetDir\server.properties" -Force
		}

		# Stamp current UTC time so unpushed local testing isn't overwritten by older GitHub commits
		$nowUtc = (Get-Date).ToUniversalTime().ToString("o")
		Set-Content -Path "$TargetDir\commit_date.txt" -Value $nowUtc -Encoding Ascii -NoNewline
	}
	else {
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

		if (Test-Path "$TargetDir\commit_date.txt") {
			Remove-Item -Path "$TargetDir\commit_date.txt" -Force -ErrorAction SilentlyContinue
		}
	}
}
catch {
	Write-Error "Failed to install scripts: $($_.Exception.Message)"
	Read-Host "Press Enter to exit"
	exit 1
}

# Create scheduled task using native headless conhost
Write-Host "Creating Scheduled Task..."
$updaterPath = "$TargetDir\update.ps1"
$legacyVbs = "$TargetDir\launch.vbs"
if (Test-Path $legacyVbs) {
	Remove-Item -Path $legacyVbs -Force -ErrorAction SilentlyContinue
}

$psArgs = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$updaterPath`""
$action = New-ScheduledTaskAction -Execute "conhost.exe" -Argument $psArgs -WorkingDirectory $TargetDir
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $TargetUser
$principal = New-ScheduledTaskPrincipal -UserId $TargetUser -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)

Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $taskName -Trigger $trigger -Action $action -Principal $principal -Settings $settings | Out-Null

# Start the task right away
Write-Host "Installation Complete! Starting server in the background..." -ForegroundColor Green
Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 5
exit 0