param([string]$Runner = 'windows/runner/Runner.rc')

# Flutter generates VERSIONINFO from the Dart package name. Explorer and
# Task Manager use FileDescription for the process's friendly display name.
# ProductName is NOT cosmetic: path_provider_windows uses it with CompanyName
# to locate the existing AppData profile (accounts, settings, and caches).
# Restore the legacy value explicitly, including on previously generated runners.
# Keep InternalName / OriginalFilename and the executable path unchanged.
$rc = Get-Content -LiteralPath $Runner -Raw
$values = @{ FileDescription = 'Cavey'; ProductName = 'cave_player' }
foreach ($key in @('FileDescription', 'ProductName')) {
    $pattern = '(?m)(VALUE\s+"' + $key + '"\s*,\s*)"[^"\r\n]*"(?:[ \t]*"[^"\r\n]*")*'
    if ($rc -notmatch $pattern) { throw "Windows resource is missing $key" }
    $rc = [regex]::Replace($rc, $pattern, ('${1}"' + $values[$key] + '\0"'))
}
[IO.File]::WriteAllText((Resolve-Path -LiteralPath $Runner).Path, $rc, (New-Object Text.UTF8Encoding($false)))
Write-Output 'Windows VERSIONINFO: FileDescription = Cavey; ProductName = cave_player (profile identity)'
