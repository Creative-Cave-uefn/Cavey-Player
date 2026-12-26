param([string]$Runner = 'windows/runner/Runner.rc')

# Flutter generates VERSIONINFO from the Dart package name. Explorer and
# Task Manager use FileDescription for the process's friendly display name.
# Keep InternalName / OriginalFilename and the executable path unchanged.
$rc = Get-Content -LiteralPath $Runner -Raw
foreach ($key in @('FileDescription', 'ProductName')) {
    $pattern = '(?m)(VALUE\s+"' + $key + '"\s*,\s*)"[^"\r\n]*"(?:[ \t]*"[^"\r\n]*")*'
    if ($rc -notmatch $pattern) { throw "Windows resource is missing $key" }
    $rc = [regex]::Replace($rc, $pattern, '${1}"Cavey\0"')
}
[IO.File]::WriteAllText((Resolve-Path -LiteralPath $Runner).Path, $rc, (New-Object Text.UTF8Encoding($false)))
Write-Output 'Windows VERSIONINFO: FileDescription and ProductName = Cavey'
