$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Configuration
$rootDir = $PSScriptRoot
$repoOwner = "ELowry"
$repoName = "LanguageToolServer"
$branch = "main"

$versionFile = "$rootDir\commit_date.txt"
$updateLog = "$rootDir\update.log"
$apiUrl = "https://api.github.com/repos/$repoOwner/$repoName/commits/$branch"

# Read local commit date or default to epoch
$localDate = [datetimeoffset]::Parse("1970-01-01T00:00:00Z", [System.Globalization.CultureInfo]::InvariantCulture)

if (Test-Path $versionFile) {
	$rawLocal = Get-Content -Path $versionFile -Raw -ErrorAction SilentlyContinue
	if (-not [string]::IsNullOrWhiteSpace($rawLocal)) {
		$parsedLocal = [datetimeoffset]::MinValue
		if ([datetimeoffset]::TryParse(
				$rawLocal.Trim(),
				[System.Globalization.CultureInfo]::InvariantCulture,
				[System.Globalization.DateTimeStyles]::AssumeUniversal,
				[ref]$parsedLocal
			)) {
			$localDate = $parsedLocal
		}
	}
}

# Update scripts if GitHub has a newer commit
try {
	$headers = @{
		"User-Agent" = "LanguageToolServer-Updater"
		"Accept"     = "application/vnd.github+json"
	}

	$commitInfo = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec 10 -ErrorAction Stop
	$commitSha = $commitInfo.sha
	$rawRemoteDate = $commitInfo.commit.committer.date

	if ($rawRemoteDate -is [datetime]) {
		$remoteDate = [datetimeoffset]$rawRemoteDate.ToUniversalTime()
	}
	else {
		$remoteDate = [datetimeoffset]::Parse("$rawRemoteDate", [System.Globalization.CultureInfo]::InvariantCulture)
	}

	if ($remoteDate -gt $localDate) {
		Write-Output "Newer commit found ($commitSha). Updating scripts..."

		$rawBase = "https://raw.githubusercontent.com/$repoOwner/$repoName/$commitSha"
		$filesToUpdate = @(
			"start-languagetoolserver.ps1",
			"update.ps1"
		)

		foreach ($file in $filesToUpdate) {
			$tempFile = "$rootDir\$file.tmp"
			$destFile = "$rootDir\$file"

			Invoke-WebRequest -Uri "$rawBase/$file" -OutFile $tempFile -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
			if ((Get-Item $tempFile).Length -gt 0) {
				Move-Item -Path $tempFile -Destination $destFile -Force
			}
			else {
				Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue
				throw "Downloaded empty file for $file"
			}
		}

		# Download default server.properties only if missing
		if (-not (Test-Path "$rootDir\server.properties")) {
			try {
				Invoke-WebRequest -Uri "$rawBase/server.properties" -OutFile "$rootDir\server.properties" -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
			}
			catch {
				Write-Verbose "No remote server.properties found."
			}
		}

		$isoUtc = $remoteDate.UtcDateTime.ToString("o")
		Set-Content -Path $versionFile -Value $isoUtc -Encoding Ascii -NoNewline
		"$(Get-Date -Format 'o') - Updated to $commitSha ($isoUtc)" | Out-File -FilePath $updateLog -Append -Encoding utf8
	}
	else {
		Write-Output "Scripts are already up to date ($($localDate.UtcDateTime.ToString('o')))."
	}
}
catch {
	Get-ChildItem -Path $rootDir -Filter "*.tmp" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
	"$(Get-Date -Format 'o') - Update check skipped: $($_.Exception.Message)" | Out-File -FilePath $updateLog -Append -Encoding utf8
	Write-Warning "Self-update check failed: $($_.Exception.Message). Running existing local scripts."
}

# Start main server script
$mainScript = "$rootDir\start-languagetoolserver.ps1"
if (Test-Path $mainScript) {
	& $mainScript
	exit $LASTEXITCODE
}
else {
	Write-Error "Missing $mainScript. Cannot start LanguageTool Server."
	exit 1
}