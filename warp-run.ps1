param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('3', '4')]
    [int]$Count
)

$ErrorActionPreference = 'Stop'
$Image = 'minio/warp@sha256:72ae1b02216b51bd102b73a6923b597c092a5acc7a655c936c2f31bee897a7c5'
$OutDir = Join-Path $PSScriptRoot "warp-results/$Count-nodes"
if (Test-Path -LiteralPath $OutDir) {
    throw "Results already exist: $OutDir. Move the folder aside before retrying."
}

$NodeJson = & kubectl --context=docker-desktop get nodes -l node-role.kubernetes.io/control-plane -o json
if ($LASTEXITCODE -ne 0) { throw 'Cannot read Docker Desktop nodes.' }
$ControlPlanes = @(($NodeJson | ConvertFrom-Json).items)
if ($ControlPlanes.Count -ne 1) { throw 'Expected exactly one Docker Desktop control-plane node.' }
$ControlPlane = $ControlPlanes[0].metadata.name
$Running = & docker inspect --format '{{.State.Running}}' $ControlPlane
if ($LASTEXITCODE -ne 0 -or $Running -ne 'true') { throw "Cannot use network of $ControlPlane. Enable Show system containers and check Docker context." }

$PodJson = & kubectl --context=docker-desktop -n silo-lab get pods -l app=silo --field-selector=status.phase=Running -o json
if ($LASTEXITCODE -ne 0) { throw 'Cannot read Silo pods.' }
$Pods = @(($PodJson | ConvertFrom-Json).items | Where-Object {
    -not $_.metadata.deletionTimestamp -and $_.status.podIP -and
    ($_.status.conditions | Where-Object { $_.type -eq 'Ready' -and $_.status -eq 'True' })
})
if ($Pods.Count -ne $Count) { throw "Expected $Count Ready Silo pods; found $($Pods.Count)." }
$Hosts = ($Pods | ForEach-Object { '{0}:9000' -f $_.status.podIP }) -join ','

$null = New-Item -ItemType Directory -Path $OutDir
$Pods | ForEach-Object { '{0} {1} {2}' -f $_.metadata.name, $_.spec.nodeName, $_.status.podIP } |
    Tee-Object -FilePath (Join-Path $OutDir 'targets.txt')
[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') | Tee-Object -FilePath (Join-Path $OutDir 'start-utc.txt')

$User = if ($env:WARP_ACCESS_KEY) { $env:WARP_ACCESS_KEY } else { 'labadmin' }
$Secret = if ($env:WARP_SECRET_KEY) { $env:WARP_SECRET_KEY } else { 'lab-password-2026' }
# Warp clears this disposable bucket. Do not point it at lab-files.
$DockerArgs = @(
    'run', '--rm', '--network', "container:$ControlPlane",
    '--mount', "type=bind,src=$OutDir,dst=/results",
    '-e', "WARP_ACCESS_KEY=$User", '-e', "WARP_SECRET_KEY=$Secret",
    $Image, 'mixed', '--no-color', "--host=$Hosts", '--host-select=roundrobin',
    '--bucket=warp-silo-benchmark', '--lookup=path', '--concurrent=8', '--duration=45s',
    '--objects=128', '--obj.size=256KiB', '--get-distrib=70', '--put-distrib=20',
    '--stat-distrib=0', '--delete-distrib=10', '--full', '--analyze.v', '--benchdata=/results/mixed'
)
& docker @DockerArgs | Tee-Object -FilePath (Join-Path $OutDir 'warp.log')
if ($LASTEXITCODE -ne 0) { throw "Warp exited with code $LASTEXITCODE. Check Docker output and move the partial results before retrying." }
if (-not (Test-Path -LiteralPath (Join-Path $OutDir 'mixed.csv.zst'))) { throw 'Warp did not create mixed.csv.zst.' }
[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') | Tee-Object -FilePath (Join-Path $OutDir 'end-utc.txt')
