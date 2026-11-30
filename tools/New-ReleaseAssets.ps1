# Copyright (c) 2026 Neil Colvin. MIT with Commons Clause; see LICENSE.
[CmdletBinding()]
param(
    [string]$Version,
    [string]$OutputDirectory = 'artifacts/release',
    [string]$DriverPackagePath,
    [switch]$ForReleaseFreeze
)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
if (!$Version) { $Version = (& "$PSScriptRoot/Get-DriverReleaseVersion.ps1" -ManifestPath "$root/RainPointCrestronDriver/RainPointCrestronDriver.json").PackageVersion }
$config = Get-Content -LiteralPath "$root/build/driver-release.json" -Raw | ConvertFrom-Json
$packageConfig = $config.packages[0]
Push-Location $root
try{
    & ./tools/Test-ReleaseMetadata.ps1 -Version $Version
    $output=[IO.Path]::GetFullPath($OutputDirectory, $root)
    if(Test-Path $output){if(@(Get-ChildItem $output -Force).Count){throw 'Choose an empty output directory; existing release assets are never overwritten.'}}
    New-Item -ItemType Directory -Path $output -Force|Out-Null
    if ($DriverPackagePath) {
        $package = (Get-Item -LiteralPath $DriverPackagePath).FullName
        & ./tools/Assert-DriverPackageVersion.ps1 -PackagePath $package -ManifestPath $packageConfig.manifest -ReleaseVersion $Version
    } else {
        & ./tools/Build-Package.ps1 -Version $Version
        $package = Join-Path $root 'RainPointCrestronDriver/bin/Release/net472/RainPointCrestronDriver.pkg'
    }

    $staging = Join-Path $output ('.nuget-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $staging
    $packEnvironment = @{
        DRIVER_REPOSITORY = $root
        DRIVER_PROJECT = $packageConfig.project
        DRIVER_PACKAGE = $package
        DRIVER_VERSION = $Version
        DRIVER_NUGET_ID = $packageConfig.id
        DRIVER_DISPLAY_NAME = $packageConfig.displayName
        DRIVER_VENDOR = $packageConfig.vendor
        DRIVER_CATEGORY = $packageConfig.category
        DRIVER_NOTES = Join-Path $root 'RELEASE-NOTES.md'
        DRIVER_MANIFEST_NAME = 'crestron-driver-package.json'
        RUNNER_TEMP = $staging
        GITHUB_OUTPUT = $null
    }
    $previousEnvironment = @{}
    try {
        foreach ($item in $packEnvironment.GetEnumerator()) {
            $previousEnvironment[$item.Key] = [Environment]::GetEnvironmentVariable($item.Key)
            [Environment]::SetEnvironmentVariable($item.Key, $item.Value)
        }
        & ./build/Invoke.ps1 -Task pack-driver-nuget -SharedDriverPackaging
        $wrapperName = "$($packageConfig.id).$Version.nupkg"
        Move-Item -LiteralPath (Join-Path $staging "nuget-package/$wrapperName") -Destination $output
    } finally {
        foreach ($item in $previousEnvironment.GetEnumerator()) {
            [Environment]::SetEnvironmentVariable($item.Key, $item.Value)
        }
        $resolvedStaging = (Resolve-Path -LiteralPath $staging).Path
        if ([IO.Path]::GetDirectoryName($resolvedStaging) -eq [IO.Path]::TrimEndingDirectorySeparator($output)) {
            Remove-Item -LiteralPath $resolvedStaging -Recurse -Force
        }
    }
    $nupkg = Join-Path $output $wrapperName
    $archive=[IO.Compression.ZipFile]::OpenRead($nupkg)
    try{
        foreach($name in @('RainPointCrestronDriver.pkg','crestron-driver-package.json','RainPointCrestronDriver.json','README.md','RELEASE-NOTES.md','LICENSE','THIRD-PARTY-NOTICES.md')){
            if(!$archive.GetEntry($name)){throw "Missing package entry: $name"}
        }
        $rootPayloads=@($archive.Entries|Where-Object { $_.FullName -notmatch '[/\\]' -and $_.FullName.EndsWith('.pkg') })
        if($rootPayloads.Count -ne 1){throw 'Expected exactly one root driver payload.'}
        $reader=[IO.StreamReader]::new($archive.GetEntry('crestron-driver-package.json').Open())
        try{$delivery=$reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose()}
        $expectedDelivery = @{
            standardVersion = '1.0'
            packageType = 'CrestronHomeDriver'
            driverPlatform = 'Crestron Home'
            payloadType = 'pkg'
            payloadFile = 'RainPointCrestronDriver.pkg'
            packageId = 'CrestronHomeDriver.RainPoint.Irrigation'
            packageVersion = $Version
            displayName = 'RainPoint Irrigation'
            vendor = 'RainPoint'
            driverCategory = 'Irrigation'
        }
        foreach ($key in $expectedDelivery.Keys) {
            if ($delivery.$key -cne $expectedDelivery[$key]) { throw "Packaged delivery manifest mismatch: $key" }
        }
        if ($delivery.containsManagedDllPayload -isnot [bool] -or $delivery.containsManagedDllPayload) { throw 'Delivery must not expose managed DLL payloads.' }
        if($delivery.packageVersion -cne $Version -or $delivery.payloadFile -cne $rootPayloads[0].FullName){throw 'Delivery manifest payload/version mismatch.'}
        $specs=@($archive.Entries|Where-Object FullName -Like '*.nuspec')
        if($specs.Count -ne 1){throw 'Expected one NuGet manifest.'}
        $reader=[IO.StreamReader]::new($specs[0].Open())
        try{$spec=[xml]$reader.ReadToEnd()}finally{$reader.Dispose()}
        if($spec.package.metadata.id -cne 'CrestronHomeDriver.RainPoint.Irrigation' -or $spec.package.metadata.version -cne $Version){throw 'NuGet identity mismatch.'}
        foreach($tag in @('crestron','crestron-home','driver','pkg')){if($tag -cnotin ($spec.package.metadata.tags -split '[; ]+')){throw "Missing packaged feed tag: $tag"}}
        if($spec.package.metadata.packageTypes.packageType.name -cne 'CrestronHomeDriver'){throw 'Unexpected NuGet package type.'}
        if($spec.SelectNodes('//*[local-name()="dependency"]').Count){throw 'Driver archive must have no NuGet runtime dependency declarations.'}
        $entry=$archive.GetEntry('RainPointCrestronDriver.pkg').Open()
        try{$hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($entry))}finally{$entry.Dispose()}
        if($hash -cne (Get-FileHash $package).Hash){throw 'Embedded driver package differs.'}
        if(@($archive.Entries|Where-Object FullName -match '^(lib|runtimes)/').Count){throw 'Driver distribution must not expose application assemblies.'}
    }finally{$archive.Dispose()}
    Copy-Item -LiteralPath $package -Destination $output
    $documents = @('README.md', 'RELEASE-NOTES.md', 'CHANGELOG.md', 'LICENSE')
    if (!$ForReleaseFreeze) { $documents += 'THIRD-PARTY-NOTICES.md' }
    foreach ($name in $documents) { Copy-Item -LiteralPath "$root/$name" -Destination $output }
    if (!$ForReleaseFreeze) {
        $lines = @(Get-ChildItem $output -File | Sort-Object Name | ForEach-Object {
            (Get-FileHash $_.FullName).Hash.ToLowerInvariant() + '  ' + $_.Name
        })
        [IO.File]::WriteAllLines((Join-Path $output 'SHA256SUMS.txt'), $lines, [Text.UTF8Encoding]::new($false))
    }
    Write-Output "Release assets validated: $output"
}finally{Pop-Location}
