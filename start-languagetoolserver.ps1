$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Configuration
$rootDir = $PSScriptRoot
$serverDir = "$rootDir\server"
$serverProps = "$rootDir\server.properties"
$remoteUrlSource = "https://raw.githubusercontent.com/ELowry/LanguageToolServer/main/download_url.txt"
$fallbackZipUrl = "https://internal1.languagetool.org/snapshots/LanguageTool-latest-snapshot.zip"
$zipPath = "$rootDir\LanguageTool-latest-snapshot.zip"
$extractPath = "$rootDir\temp_extract"
$port = 8081

# Fetch download URL
try {
	$zipUrl = (Invoke-WebRequest -Uri$remoteUrlSource -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop).Content.Trim()
	if ([string]::IsNullOrWhiteSpace($zipUrl)) {
		throw "Empty URL"
	}
}
catch {
	Write-Warning "Could not fetch remote URL from GitHub. Using fallback."
	$zipUrl = $fallbackZipUrl
}

# Stop existing server instance
try {
	$runningInstances = Get-CimInstance Win32_Process -Filter "Name = 'javaw.exe'" | Where-Object {
		$_.CommandLine -like "*languagetool-server.jar*"
	}
	if ($runningInstances) {
		Write-Output "Stopping existing LanguageTool server instances..."
		foreach ($instance in$runningInstances) {
			Stop-Process -Id $instance.ProcessId -Force -ErrorAction SilentlyContinue
			Wait-Process -Id $instance.ProcessId -Timeout 10 -ErrorAction SilentlyContinue
		}
	}
}
catch {
	Write-Warning "Could not query running processes. Skipping stop step."
}

# Find or install Java 17+
Write-Output "Scanning system for Java 17 or newer..."

$javaInstallRoots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs") | Where-Object { $_ }$discoveredJavas = foreach ($root in$javaInstallRoots) {
	Get-ChildItem -Path "$root\Eclipse Adoptium\*\bin\javaw.exe", "$root\Java\*\bin\javaw.exe", "$root\Microsoft\jdk-*\bin\javaw.exe" -ErrorAction SilentlyContinue |
	Select-Object -ExpandProperty FullName
}

$searchPaths = @(
	(Get-Command javaw -All -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
	$discoveredJavas
) | Where-Object { $_ } | Select-Object -Unique

$bestJavaw = $searchPaths | ForEach-Object {
	$verString = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($_).ProductVersion
	$parsedVer = [version]'0.0'
	if ($verString -match '(\d+(\.\d+){1,3})') {
		[void][version]::TryParse($Matches[1], [ref]$parsedVer)
	}
	elseif ($verString -match '^(\d+)') {
		[void][version]::TryParse("$($Matches[1]).0", [ref]$parsedVer)
	}
	[PSCustomObject]@{ Path = $_; Version = $parsedVer }
} | Where-Object { $_.Version -ge [version]'17.0' } |
Sort-Object Version -Descending |
Select-Object -ExpandProperty Path -First 1

if ($bestJavaw) {
	Write-Output "Selected Java Executable: $bestJavaw"
}
else {
	Write-Warning "Java 17+ not found. Attempting to install Eclipse Adoptium (JRE 25) via Winget..."
	try {
		$wingetCmd = Get-Command winget -ErrorAction Stop
		& $wingetCmd.Source install -e --id EclipseAdoptium.Temurin.25.JRE --accept-package-agreements --accept-source-agreements --silent
		if ($LASTEXITCODE -ne 0) {
			throw "Winget exited with code $LASTEXITCODE"
		}

		$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
		$bestJavaw = Get-ChildItem "$env:ProgramFiles\Eclipse Adoptium\*\bin\javaw.exe", "$env:LOCALAPPDATA\Programs\Eclipse Adoptium\*\bin\javaw.exe" -ErrorAction SilentlyContinue |
		Sort-Object FullName -Descending |
		Select-Object -ExpandProperty FullName -First 1

		if (-not $bestJavaw) {
			throw "Java binary not found after Winget install."
		}
		Write-Output "Java installed successfully: $bestJavaw"
	}
	catch {
		Write-Error "Failed to install Java automatically. Please install Java 17+ manually."
		exit 1
	}
}

# Ensure config file exists
if (-not (Test-Path $serverProps)) {
	New-Item $serverProps -ItemType File | Out-Null
}

# Update LanguageTool if a newer snapshot exists
try {
	Write-Output "Checking if a new LanguageTool version is available..."
	$forceDownload = $false$remoteDateUtc = [datetime]::MaxValue

	try {
		$headResponse = Invoke-WebRequest -Uri$zipUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
		$rawLastModified = $headResponse.Headers['Last-Modified'] | Select-Object -First 1
		if (-not [string]::IsNullOrWhiteSpace($rawLastModified)) {
			$remoteDateUtc = [datetimeoffset]::Parse($rawLastModified, [System.Globalization.CultureInfo]::InvariantCulture).UtcDateTime
		}
		else {
			$forceDownload = $true
		}
	}
	catch {
		Write-Warning "Server didn't respond to HEAD request. Forcing download."
		$forceDownload = $true
	}

	$localDateUtc = if (Test-Path$serverDir) {
		(Get-Item $serverDir).LastWriteTimeUtc
	}
	else {
		[datetime]::MinValue
	}

	if ($forceDownload -or ($remoteDateUtc -gt $localDateUtc) -or -not (Test-Path "$serverDir\languagetool-server.jar")) {
		Write-Output "Downloading LanguageTool..."
		Invoke-WebRequest -Uri $zipUrl -OutFile$zipPath -UseBasicParsing -ErrorAction Stop

		if (Test-Path $extractPath) {
			Remove-Item -Recurse -Force $extractPath
		}
		New-Item -ItemType Directory -Force -Path $extractPath | Out-Null
		Expand-Archive -Path $zipPath -DestinationPath$extractPath -Force

		$subFolder = Get-ChildItem -Path$extractPath -Directory | Select-Object -First 1
		if (-not $subFolder) {
			throw "Extracted archive did not contain a server folder."
		}

		$backupDir = "$rootDir\server_old"
		if (Test-Path $backupDir) {
			Remove-Item -Recurse -Force $backupDir
		}
		if (Test-Path $serverDir) {
			Move-Item -Path $serverDir -Destination$backupDir -Force
		}

		try {
			Move-Item -Path $subFolder.FullName -Destination$serverDir -Force
			if (-not $forceDownload) {
				(Get-Item $serverDir).LastWriteTimeUtc = $remoteDateUtc
			}
			if (Test-Path $backupDir) {
				Remove-Item -Recurse -Force $backupDir -ErrorAction SilentlyContinue
			}
		}
		catch {
			if ((-not (Test-Path $serverDir)) -and (Test-Path$backupDir)) {
				Move-Item -Path $backupDir -Destination$serverDir -Force
			}
			throw
		}

		Write-Output "Update successful."
	}
	else {
		Write-Output "You are already on the latest version. Skipping download."
	}
}
catch {
	Write-Warning "Download failed: $($_.Exception.Message). Proceeding with existing version."
}
finally {
	if (Test-Path $extractPath) {
		Remove-Item -Recurse -Force $extractPath -ErrorAction SilentlyContinue
	}
	if (Test-Path $zipPath) {
		Remove-Item -Force $zipPath -ErrorAction SilentlyContinue
	}
}

# Start server
if (-not (Test-Path $serverDir)) {
	Write-Error "Server directory missing. Cannot start."
	exit 1
}

$jarFile = Get-ChildItem -Path$serverDir -Filter "languagetool-server.jar" | Select-Object -First 1

if ($jarFile) {
	Write-Host "Starting LanguageTool Server..." -ForegroundColor Cyan

	$startArgs = '-cp "languagetool-server.jar;libs/*" org.languagetool.server.HTTPServer --config "' + $serverProps + '" --port ' + $port + ' --allow-origin "*"'

	$process = Start-Process -FilePath $bestJavaw -ArgumentList$startArgs -WorkingDirectory $serverDir -RedirectStandardError "$rootDir\error.log" -WindowStyle Hidden -PassThru

	Write-Host "Waiting for server to initialize..." -NoNewline
	Start-Sleep -Seconds 5
	Write-Host " Done."

	if ($process.HasExited) {
		Write-Error "Server process crashed immediately. Check the 'error.log' file in your folder for the exact Java error."
		exit 1
	}

	try {
		Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop | Out-Null
		Write-Host "SUCCESS: Server is up and listening on port $port" -ForegroundColor Green
	}
	catch {
		Write-Warning "Server process is running, but port $port is not yet responding."
	}
}
else {
	Write-Error "Could not find languagetool-server.jar in $serverDir"
	exit 1
}
exit 0