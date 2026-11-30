# Copyright (c) 2026 Neil Colvin. MIT with Commons Clause; see LICENSE.
[CmdletBinding()]
param([string]$Version = $env:RELEASE_VERSION)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$config=Get-Content -Raw (Join-Path $root 'build/driver-release.json') | ConvertFrom-Json
if($Version -cne $config.version){throw 'Requested version differs from the reviewed driver release'}
if (@($config.packages).Count -ne 1) { throw 'Expected one RainPoint driver package in the release configuration.' }
$package = $config.packages[0]
$out=Join-Path $root 'artifacts/release'
if(Test-Path $out){if(@(Get-ChildItem $out -Force).Count){throw 'Existing frozen assets must not be overwritten'}}
New-Item -ItemType Directory -Force $out | Out-Null
$toolRoot=Join-Path $HOME '.nuget/packages/crestron.devicedrivers.manifestutil/29.0.10/tools/net8.0/any'
if(-not(Test-Path (Join-Path $toolRoot 'ManifestUtil.dll'))){
 $tools=Join-Path $root 'artifacts/manifestutil-29.0.10'
 if(Test-Path $tools){throw 'Inspect incomplete ManifestUtil tool cache before retrying'}
 New-Item -ItemType Directory -Force $tools | Out-Null
 $archive=Join-Path $tools 'tool.zip'
 Invoke-WebRequest 'https://api.nuget.org/v3-flatcontainer/crestron.devicedrivers.manifestutil/29.0.10/crestron.devicedrivers.manifestutil.29.0.10.nupkg' -OutFile $archive
 [IO.Compression.ZipFile]::ExtractToDirectory($archive,(Join-Path $tools 'package'))
 $toolRoot=Join-Path $tools 'package/tools/net8.0/any'
}
$manifestUtil=Join-Path $toolRoot 'ManifestUtil.exe'
foreach($file in @('ManifestUtil.exe','ManifestUtil.dll','Newtonsoft.Json.Compact.dll')){if(-not(Test-Path (Join-Path $toolRoot $file))){throw 'Incomplete pinned packaging tool'}}
# Older RAD projects resolve this platform-provided build reference beside the solution.
Copy-Item (Join-Path $toolRoot 'Newtonsoft.Json.Compact.dll') (Join-Path $root 'Newtonsoft.Json.Compact.dll') -Force
Push-Location $root
try {
    $versions = @([regex]::Matches((Get-Content -LiteralPath $package.manifest -Raw), '"DriverVersion"\s*:\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    if ($versions.Count -ne 1 -or ([version]$versions[0]).ToString(3) -cne $Version -or ([version]$versions[0]).Revision -ne 0) {
        throw 'Driver manifest version differs'
    }
    $arguments = @('build', $package.project, '-c', 'Release', '-p:BuildForTests=false', '-p:DeployAfterBuild=false',
        '-p:SkipDriverPackaging=false', '-p:SkipDriverVersionBump=true', '-p:MergeDependenciesContinueOnError=false',
        '-p:PackageDriverContinueOnError=false', '-p:PackageDriverIgnoreExitCode=false', "-p:ManifestUtilExe=$manifestUtil",
        "-p:CompactJsonPath=$toolRoot/Newtonsoft.Json.Compact.dll", "-p:DriverReleaseVersion=$Version")
    & dotnet @arguments
    if ($LASTEXITCODE) { throw 'Production driver packaging failed' }
    $payload = Join-Path (Split-Path -Parent $package.project) "bin/Release/net472/$($package.payload)"
    & ./tools/New-ReleaseAssets.ps1 -Version $Version -OutputDirectory $out -DriverPackagePath $payload -ForReleaseFreeze
    & ./tools/Assert-PublicDriverArtifacts.ps1 -Path @($out)
} finally {Pop-Location}
